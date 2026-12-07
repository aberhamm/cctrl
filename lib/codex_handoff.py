"""Plan 123 P2: start a Codex worker in the daemon, then hand the chat to the desktop app.

cctrl can only drive the shared daemon, so the chat is created there. The
desktop app is the only host with phone remote control and the browser tool,
so the chat is then handed over, all on the connection that created it:

  1. bootstrap: one fixed, harmless turn. An empty chat is never written to
     disk and can be neither queued nor woken once released (P0 run 1).
  2. release:   thread/unsubscribe, then wait for the daemon to let go of the
     writer lock (every 2 s, up to 120 s).
  3. queue:     the first message, with daemon thread/queue/add (never
     thread/resume, never turn/start).
  4. wake:      app_host.wake_app: `open -g -b <bundle> codex://threads/wake/<id>`,
     only when the desktop app is already running. cctrl never launches it.
  5. confirm:   the lock holder is the desktop app (and, with a first message,
     the queue drained), polled every 2 s up to 60 s. The shell adds its own
     live tmux owner / argv checks before it records the result.

Result `handoff`: confirmed | unconfirmed | app-not-running | bootstrap-failed |
release-timeout | not-requested | confirmed-bootstrap-unqueued (the app took the
chat but the first message failed or was ambiguous to queue; exit 75), plus two refusals Matthew folded in on
2026-12-04: archived (the chat is archived, nothing is queued or woken) and
foreign-writer (a CLI or tmux session holds the chat). `app_host` is the value
the shell records: daemon only when the chat never left the daemon
(bootstrap-failed, release-timeout, release-failed: thread/unsubscribe returned an error); desktop in every other case, so the
daemon never resumes it.

`wake-app` (cctrl session wake-app) is steps 4 and 5 for an existing
app-hosted chat. Nothing here runs thread/resume.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import secrets
import sys
import time
from pathlib import Path
from typing import Any, Callable

sys.path.insert(0, str(Path(__file__).resolve().parent))
import app_host  # noqa: E402

BOOTSTRAP_TEXT = ("cctrl app-hosted start: this chat was created by cctrl and is being handed to the "
                  "desktop app. Reply with the single word READY and do nothing else.")

BOOTSTRAP_TIMEOUT = 60.0
BOOTSTRAP_POLL = 1.0
RELEASE_TIMEOUT = 120.0
RELEASE_POLL = 2.0
CONFIRM_TIMEOUT = 60.0
CONFIRM_POLL = 2.0

HANDOFF_STATES = ("confirmed", "unconfirmed", "app-not-running", "bootstrap-failed", "release-timeout",
                  "not-requested", "archived", "foreign-writer", "confirmed-bootstrap-unqueued",
                  "release-failed")


def _env_seconds(name: str, default: float) -> float:
    try:
        value = float(os.environ.get(name, ""))
    except ValueError:
        return default
    return value if value >= 0 else default


def settings_from_env() -> dict[str, float]:
    """Timing knobs; the environment overrides exist for tests (fakes, no real waits)."""
    return {
        "bootstrap_timeout": _env_seconds("CCTRL_CODEX_HANDOFF_BOOTSTRAP_TIMEOUT", BOOTSTRAP_TIMEOUT),
        "bootstrap_poll": _env_seconds("CCTRL_CODEX_HANDOFF_BOOTSTRAP_POLL", BOOTSTRAP_POLL),
        "release_timeout": _env_seconds("CCTRL_CODEX_HANDOFF_RELEASE_TIMEOUT", RELEASE_TIMEOUT),
        "release_poll": _env_seconds("CCTRL_CODEX_HANDOFF_RELEASE_POLL", RELEASE_POLL),
        "confirm_timeout": _env_seconds("CCTRL_CODEX_HANDOFF_CONFIRM_TIMEOUT", CONFIRM_TIMEOUT),
        "confirm_poll": _env_seconds("CCTRL_CODEX_HANDOFF_CONFIRM_POLL", CONFIRM_POLL),
    }


def _error(exc: Exception) -> dict[str, Any]:
    as_dict = getattr(exc, "as_dict", None)
    return as_dict() if callable(as_dict) else {"reason": str(exc) or exc.__class__.__name__}


def _int(value: Any) -> int | None:
    return value if type(value) is int else None


def daemon_pid(client: Any) -> int | None:
    version = getattr(client, "daemon_version", None)
    return _int(version.get("pid")) if isinstance(version, dict) else None


def own_pids(client: Any) -> tuple[int, ...]:
    """This process and the `app-server proxy` child cctrl started: never the app."""
    pids = [os.getpid()]
    process = getattr(client, "process", None)
    pid = _int(getattr(process, "pid", None)) or _int(getattr(client, "pid", None))
    if pid is not None:
        pids.append(pid)
    return tuple(pids)


def lock_path(codex_home: str, thread_id: str) -> str:
    return os.path.join(codex_home, "thread-writer-locks", thread_id + ".lock")


def archived(thread_id: str, codex_home: str | None, path: Any = None) -> bool | None:
    """Archived state from the Codex state db (read-only), else the rollout path; None is unknown."""
    try:
        import bridge_codex
        return bridge_codex._archived(thread_id, path, codex_home)
    except Exception:
        return None


def state_db_archived(thread_id: str, codex_home: str | None) -> bool | None:
    """The Codex state db's archived flag only (read-only, no rollout fallback). None is unknown,
    including a threads table with no `archived` column."""
    if not (isinstance(codex_home, str) and os.path.isabs(codex_home)):
        return None
    try:
        import peer_doctor_messaging as pdm
        states = pdm.thread_archive_states(pdm.codex_state_db({"CODEX_HOME": codex_home}), [thread_id], strict=True)
    except Exception:
        return None
    value = states.get(thread_id) if states is not None else None
    return value if isinstance(value, bool) else None


def bootstrap(client: Any, thread_id: str, *, options: dict[str, Any], timeout: float, poll: float,
              sleep: Callable[[float], None], clock: Callable[[], float]) -> dict[str, Any]:
    """Run the bootstrap turn on the creating connection; wait for completed, idle and a rollout file."""
    try:
        response = client.turn_start(thread_id, [{"type": "text", "text": BOOTSTRAP_TEXT}], **options)
    except Exception as exc:
        return {"status": "failed", "reason": "bootstrap turn/start failed", "error": _error(exc)}
    turn = response.get("turn") if isinstance(response, dict) else None
    turn_id = turn.get("id") if isinstance(turn, dict) and isinstance(turn.get("id"), str) else None
    deadline = clock() + timeout
    last = "no thread/read answer yet"
    while True:
        try:
            value = client.thread_read(thread_id, include_turns=True)
            thread = value.get("thread") if isinstance(value, dict) else None
        except Exception as exc:
            thread, last = None, "thread/read failed: " + str(exc)
        if isinstance(thread, dict) and thread.get("id") == thread_id:
            status = thread.get("status")
            kind = status.get("type") if isinstance(status, dict) else None
            turns = [t for t in thread.get("turns") or [] if isinstance(t, dict)]
            mine = [t for t in turns if turn_id is not None and t.get("id") == turn_id] or turns[-1:]
            turn_status = mine[0].get("status") if mine else None
            if turn_status in {"failed", "interrupted"}:
                return {"status": "failed", "reason": f"bootstrap turn {turn_status}", "turn_id": turn_id}
            path = thread.get("path")
            has_rollout = isinstance(path, str) and os.path.isabs(path) and os.path.isfile(path)
            if kind == "idle" and turn_status == "completed" and has_rollout:
                return {"status": "completed", "turn_id": turn_id, "rollout_path": path}
            last = f"thread {kind or 'unknown'}, bootstrap turn {turn_status or 'not seen'}" + ("" if has_rollout else ", no rollout file yet")
        if clock() >= deadline:
            return {"status": "timeout", "reason": f"bootstrap did not finish within {int(timeout)} s ({last})", "turn_id": turn_id}
        sleep(poll)


def release(client: Any, thread_id: str, codex_home: str, *, timeout: float, poll: float,
            sleep: Callable[[float], None], clock: Callable[[], float], run: Any = None,
            app_bundle: str | None = None) -> dict[str, Any]:
    """thread/unsubscribe, then wait until nobody (or already the app) holds the writer lock."""
    try:
        client.request("thread/unsubscribe", {"threadId": thread_id})
    except Exception as exc:
        return {"status": "failed", "reason": "thread/unsubscribe failed", "error": _error(exc)}
    lock = lock_path(codex_home, thread_id)
    dpid, mine = daemon_pid(client), own_pids(client)
    start = clock()
    while True:
        holder = app_host.classify_lock_holder(lock, daemon_pid=dpid, own_pids=mine, app_bundle=app_bundle, run=run)
        if holder["status"] in {"none", "app"}:
            return {"status": "released", "waited": round(clock() - start, 1), "holder": holder["status"]}
        pid = holder.get("pid")
        if holder["status"] == "other" and dpid is not None and pid is not None and pid != dpid and pid not in mine:
            # A CLI or tmux writer holds the chat: never queue or wake over it.
            return {"status": "foreign-writer", "reason": holder.get("reason"), "holder_pid": pid}
        if clock() - start >= timeout:
            return {"status": "timeout", "reason": f"the daemon did not release the chat within {int(timeout)} s",
                    "holder": holder}
        sleep(poll)


def confirm(thread_id: str, codex_home: str, *, client: Any = None, client_id: str | None = None,
            timeout: float, poll: float, sleep: Callable[[float], None], clock: Callable[[], float],
            run: Any = None, app_bundle: str | None = None) -> dict[str, Any]:
    """Did the desktop app take the chat? Only the lock holder decides (plus the queue drain with a first message)."""
    lock = lock_path(codex_home, thread_id)
    dpid = daemon_pid(client) if client is not None else None
    mine = own_pids(client) if client is not None else (os.getpid(),)
    start = clock()
    holder: dict[str, Any] = {"status": "unknown"}
    drained: bool | None = None
    while True:
        holder = app_host.classify_lock_holder(lock, daemon_pid=dpid, own_pids=mine, app_bundle=app_bundle, run=run)
        if client is not None and client_id:
            try:
                import bridge_codex
                ids = bridge_codex.queued_client_ids(thread_id, client=client)
                drained = None if ids is None else client_id not in ids
            except Exception:
                drained = None
        if holder["status"] == "app" and (not client_id or drained is True):
            out = {"status": "confirmed", "holder_pid": holder.get("pid"), "waited": round(clock() - start, 1)}
            if client_id:
                out["queue_drained"] = True
            return out
        if holder["status"] == "other" and holder.get("pid") is not None and holder.get("pid") != dpid:
            # A CLI or tmux writer took the chat: waiting longer will not make it the app's.
            return {"status": "foreign-writer", "reason": holder.get("reason"), "holder_pid": holder.get("pid")}
        if clock() - start >= timeout:
            out = {"status": "unconfirmed", "reason": f"the desktop app did not take the chat within {int(timeout)} s",
                   "holder": holder.get("status"), "holder_reason": holder.get("reason")}
            if client_id:
                out["queue_drained"] = drained
            return out
        sleep(poll)


def _not_loaded(client: Any, thread_id: str) -> bool | None:
    """Diagnostic only: daemon thread/read says notLoaded. Never proof the app holds the chat."""
    try:
        thread = client.thread_read(thread_id, include_turns=False).get("thread")
        return (thread.get("status") or {}).get("type") == "notLoaded"
    except Exception:
        return None


def wake_and_confirm(thread_id: str, codex_home: str, *, client: Any = None, client_id: str | None = None,
                     settings: dict[str, float], run: Any = None, open_bin: str | None = None,
                     app_bundle: str | None = None, state_dir: str | None = None,
                     sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.time,
                     enabled: bool | None = None) -> dict[str, Any]:
    """Steps 4 and 5. Returns {handoff, wake, confirm}; handoff is a HANDOFF_STATES value."""
    out: dict[str, Any] = {}
    wake = app_host.wake_app(thread_id, codex_home=codex_home, run=run, open_bin=open_bin, app_bundle=app_bundle,
                             state_dir=state_dir, clock=clock, sleep=sleep, confirm_seconds=0.0, enabled=enabled,
                             daemon_pid=daemon_pid(client) if client is not None else None)
    out["wake"] = wake
    reason = wake.get("reason")
    if wake.get("status") == "skipped":
        if reason == "archived":
            return {**out, "handoff": "archived", "reason": "the chat is archived; nothing was woken"}
        if reason in {"app-not-running", "no-gui-login"}:
            return {**out, "handoff": "app-not-running",
                    "reason": "the desktop app is not running; cctrl never starts it. The chat runs its queue when it is opened in the app."}
        if reason == "foreign-writer":
            return {**out, "handoff": "foreign-writer", "reason": wake.get("detail") or "another Codex process holds the chat"}
        if reason == "wake-disabled":
            return {**out, "handoff": "unconfirmed", "reason": "the app wake is switched off (codex.appHosted.wakeApp is false)"}
    elif wake.get("status") == "failed":
        return {**out, "handoff": "unconfirmed", "reason": "the app wake failed: " + str(reason)}
    checked = confirm(thread_id, codex_home, client=client, client_id=client_id, timeout=settings["confirm_timeout"],
                      poll=settings["confirm_poll"], sleep=sleep, clock=clock, run=run, app_bundle=app_bundle)
    out["confirm"] = checked
    if client is not None:
        checked["daemon_not_loaded"] = _not_loaded(client, thread_id)
    if checked["status"] == "confirmed":
        return {**out, "handoff": "confirmed"}
    if checked["status"] == "foreign-writer":
        return {**out, "handoff": "foreign-writer", "reason": checked.get("reason")}
    return {**out, "handoff": "unconfirmed", "reason": checked.get("reason")}


def handoff_on_client(client: Any, thread_id: str, *, message: str | None, options: dict[str, Any],
                      settings: dict[str, float] | None = None, run: Any = None, open_bin: str | None = None,
                      app_bundle: str | None = None, state_dir: str | None = None,
                      sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.time,
                      enabled: bool | None = None) -> dict[str, Any]:
    """Steps 1-5 on the connection that created the chat. Never raises, never resumes."""
    settings = settings or settings_from_env()
    result: dict[str, Any] = {"handoff": "bootstrap-failed", "app_host": "daemon"}
    try:
        facts = getattr(client, "runtime_facts", None) or {}
        codex_home = facts.get("codexHome") if isinstance(facts, dict) else None
        if not isinstance(codex_home, str) or not os.path.isabs(codex_home):
            result["reason"] = "the daemon did not report its Codex home"
            return result
        boot = bootstrap(client, thread_id, options=options, timeout=settings["bootstrap_timeout"],
                         poll=settings["bootstrap_poll"], sleep=sleep, clock=clock)
        result["bootstrap"] = boot
        if boot["status"] != "completed":
            result["reason"] = boot.get("reason") or "bootstrap failed"
            return result
        rel = release(client, thread_id, codex_home, timeout=settings["release_timeout"],
                      poll=settings["release_poll"], sleep=sleep, clock=clock, run=run, app_bundle=app_bundle)
        result["release"] = rel
        if rel["status"] == "foreign-writer":
            # The daemon let go but a CLI or tmux writer holds the chat: refuse, never resume it here.
            result.update(handoff="foreign-writer", app_host="desktop", reason=rel.get("reason"))
            return result
        if rel["status"] == "failed":
            # thread/unsubscribe itself returned an error: the daemon may still hold the chat.
            err = rel.get("error") or {}
            detail = err.get("reason") if isinstance(err, dict) else None
            result.update(handoff="release-failed", reason=(rel.get("reason") or "thread/unsubscribe failed")
                          + (": " + str(detail) if detail else ""), release_error=err)
            return result
        if rel["status"] != "released":
            result.update(handoff="release-timeout", reason=rel.get("reason"))
            return result
        # From here the daemon has let go: the record says desktop whatever happens next,
        # so the daemon never resumes it.
        result["app_host"] = "desktop"
        if archived(thread_id, codex_home, boot.get("rollout_path")) is True:
            result.update(handoff="archived", reason="the chat is archived; nothing was queued or woken")
            return result
        client_id = None
        if message is not None:
            import bridge_codex
            client_id = "start-" + secrets.token_hex(12)
            queued = bridge_codex.enqueue(thread_id, message, client_id, client=client)
            result["queue"] = {k: queued[k] for k in ("status", "queued_submission_id", "reason", "error") if k in queued}
            result["queue"]["client_id"] = client_id
            if queued.get("status") != "queued":
                # Never resent here: an ambiguous queue may have landed.
                client_id = None
        else:
            result["queue"] = {"status": "not-requested"}
        result.update(wake_and_confirm(thread_id, codex_home, client=client, client_id=client_id, settings=settings,
                                       run=run, open_bin=open_bin, app_bundle=app_bundle, state_dir=state_dir,
                                       sleep=sleep, clock=clock, enabled=enabled))
        if result["handoff"] == "confirmed" and result["queue"].get("status") not in {"queued", "not-requested"}:
            # The app took the chat but the first message never queued (failed or ambiguous):
            # keep the wake, but this is not a confirmed start (exit 75 in the shell).
            result["handoff"] = "confirmed-bootstrap-unqueued"
            result["queue_note"] = ("the chat moved to the desktop app, but the first message was not queued (queue "
                                    + str(result["queue"].get("status")) + "); check the chat in the app before "
                                    "sending it again: an ambiguous queue may have landed")
        return result
    except Exception as exc:  # never raise into the launch: the chat exists either way
        result.setdefault("reason", "handoff failed: " + (str(exc) or exc.__class__.__name__))
        return result


def handoff_report(*, executable_override: str | None, timeouts: Any, cwd: str, model: str | None,
                   reasoning_effort: str | None, sandbox: str | None, approval_policy: str | None,
                   message: str | None, receipt_file: str) -> tuple[dict[str, Any], int]:
    """`codex_app_server.py handoff`: create in the daemon, then hand over on the same connection."""
    import codex_app_server
    options: dict[str, Any] = {}
    if model is not None:
        options["model"] = model
    if reasoning_effort is not None:
        options["effort"] = reasoning_effort
    if approval_policy is not None:
        options["approvalPolicy"] = approval_policy

    def after_create(client: Any, thread_id: str) -> dict[str, Any]:
        return handoff_on_client(client, thread_id, message=message, options=options)

    report, code = codex_app_server.launch_report(
        executable_override=executable_override, timeouts=timeouts, cwd=cwd, model=model,
        reasoning_effort=reasoning_effort, sandbox=sandbox, approval_policy=approval_policy,
        message=None, receipt_file=receipt_file, after_create=after_create)
    if "handoff" not in report:
        # The handoff never ran: the launch failed before or right after thread/start.
        # A created chat stays on the daemon (empty chats are not even persisted).
        report["handoff"] = "bootstrap-failed" if report.get("provider_task_id") else "not-requested"
        report["app_host"] = "daemon"
    report["turn_outcome"] = "queued" if (report.get("queue") or {}).get("status") == "queued" else (
        "not-requested" if message is None else "not-started")
    return report, code


def wake_app_report(thread_id: str, *, codex_home: str | None = None, settings: dict[str, float] | None = None,
                    run: Any = None, open_bin: str | None = None, app_bundle: str | None = None,
                    state_dir: str | None = None, sleep: Callable[[float], None] = time.sleep,
                    clock: Callable[[], float] = time.time, enabled: bool | None = None) -> dict[str, Any]:
    """`cctrl session wake-app`: steps 4 and 5 for an existing app-hosted chat. No daemon connection."""
    settings = settings or settings_from_env()
    home = codex_home or os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")
    result: dict[str, Any] = {"schema_version": 1, "provider_task_id": thread_id}
    if archived(thread_id, home) is True:
        result.update(handoff="archived", reason="the chat is archived; nothing was woken")
        return result
    result.update(wake_and_confirm(thread_id, home, settings=settings, run=run, open_bin=open_bin,
                                   app_bundle=app_bundle, state_dir=state_dir, sleep=sleep, clock=clock,
                                   enabled=enabled))
    return result


def archive_state_report(thread_id: str, *, codex_home: str | None = None) -> dict[str, Any]:
    """`codex_handoff.py archive-state`: the Codex state db's archived flag, read-only (no rollout path).

    The shell asks this when its registry says archived, so a chat Matthew unarchived in
    the app becomes deliverable again. archived is true, false, or null (db unreadable, the
    chat not in it, or no `archived` column); only false may lift the registry's archived
    mark, so a schema without the column is unknown here, never a silent false.
    """
    home = codex_home or os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")
    value = state_db_archived(thread_id, home)
    return {"schema_version": 1, "provider_task_id": thread_id, "archived": value,
            "archive_state": "archived" if value is True else ("active" if value is False else "unknown")}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="App-hosted Codex chats (plan 123 P2).")
    sub = parser.add_subparsers(dest="command", required=True)
    wake = sub.add_parser("wake-app", help="wake the running desktop app for an app-hosted chat and confirm it took it")
    wake.add_argument("thread_id")
    wake.add_argument("--codex-home")
    state = sub.add_parser("archive-state", help="read-only: does the Codex state db mark the chat archived?")
    state.add_argument("thread_id")
    state.add_argument("--codex-home")
    args = parser.parse_args(argv)
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", args.thread_id):
        print(json.dumps({"schema_version": 1, "handoff": "unconfirmed", "reason": "invalid thread id"}))
        return 64
    if args.command == "archive-state":
        print(json.dumps(archive_state_report(args.thread_id, codex_home=args.codex_home)))
        return 0
    result = wake_app_report(args.thread_id, codex_home=args.codex_home)
    print(json.dumps(result))
    return 0 if result.get("handoff") == "confirmed" else 75


if __name__ == "__main__":
    sys.exit(main())
