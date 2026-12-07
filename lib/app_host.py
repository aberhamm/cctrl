"""Who hosts a Codex chat: the shared daemon cctrl drives, or the desktop app.

A chat can be open in only one Codex server at a time. A resume on the daemon
(thread/resume) takes the chat away from the desktop app, which costs the
phone remote control and the browser tool. So cctrl may resume a chat on the
daemon only when its own task record says `app_host: daemon`. Every other
case, including a record without the field, no record at all, and any record
that cannot be read, is "never resume": the message stays queued.

Three helpers:
  - read_app_host / daemon_resume_allowed: the registry gate (fails closed).
  - classify_lock_holder: who holds a chat's writer lock (none, app, other,
    unknown), used to tell "loaded in the desktop app" from a CLI or tmux writer.
  - wake_app: ask the running desktop app, in the background, to take a chat
    that has mail queued. It shares no code with the daemon's thread/resume and
    never launches the app (see its docstring).
"""
from __future__ import annotations

import argparse
import getpass
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import time
from typing import Any, Callable

PROVIDER = "codex"
APP_HOST_VALUES = ("daemon", "desktop")
# The desktop app bundle that hosts the app's own app-server process. Tests and
# other installs override it with CCTRL_CODEX_APP_BUNDLE.
DEFAULT_APP_BUNDLE = "/Applications/ChatGPT.app/"

NOT_RESUMED = "app-hosted or untagged chat: never resumed on the daemon"


def _paths() -> dict[str, str]:
    import paths
    return paths.resolve()


def _read_host_id(host_id_file: str) -> str:
    if not os.path.isfile(host_id_file) or os.path.islink(host_id_file):
        raise ValueError("cctrl host id file is missing or not a regular file")
    with open(host_id_file, encoding="utf-8") as handle:
        value = handle.read().strip()
    if not re.fullmatch(r"[0-9a-f]{32}", value):
        raise ValueError("cctrl host id is malformed")
    return value


def record_path(thread_id: str, sessions_dir: str, host_id: str) -> str:
    """The registry file for one Codex task, the same key the shell derives."""
    digest = hashlib.sha256(f"{PROVIDER}\0{host_id}\0{thread_id}".encode()).hexdigest()
    return os.path.join(sessions_dir, f"task-{digest}.json")


def read_app_host(thread_id: str, *, sessions_dir: str | None = None,
                  host_id_file: str | None = None) -> tuple[str, str]:
    """(value, reason). value is daemon | desktop | unset | none | unknown.

    daemon: the record says cctrl created and hosts this chat on the daemon.
    desktop: the record says the desktop app hosts it.
    unset: a cctrl record exists but has no app_host (written before the field).
    none: no cctrl record for this chat (for example a chat made in the app).
    unknown: the record or host id could not be read; treated as not daemon.
    Never raises.
    """
    try:
        if not isinstance(thread_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", thread_id):
            return "unknown", "invalid thread id"
        if sessions_dir is None or host_id_file is None:
            resolved = _paths()
            sessions_dir = sessions_dir or resolved["sessions_dir"]
            host_id_file = host_id_file or resolved["host_id_file"]
        path = record_path(thread_id, sessions_dir, _read_host_id(host_id_file))
        if not os.path.lexists(path):
            return "none", "no cctrl record for this chat"
        if os.path.islink(path) or not os.path.isfile(path):
            return "unknown", "cctrl record is not a regular file"
        with open(path, encoding="utf-8") as handle:
            record = json.load(handle)
        if not isinstance(record, dict) or record.get("provider_task_id") != thread_id:
            return "unknown", "cctrl record does not match the chat"
        value = record.get("app_host")
        if value is None:
            return "unset", "record has no app_host"
        if value in APP_HOST_VALUES:
            return value, "record says app_host: " + value
        return "unknown", "record has an unrecognised app_host"
    except Exception as exc:  # fail closed on any read problem
        return "unknown", str(exc) or exc.__class__.__name__


def daemon_resume_allowed(thread_id: str, **kwargs: Any) -> tuple[bool, str]:
    """True only when the registry says app_host: daemon. Everything else is False."""
    value, reason = read_app_host(thread_id, **kwargs)
    if value == "daemon":
        return True, reason
    if value == "desktop":
        return False, "app-hosted chat: never resumed on the daemon"
    return False, f"{NOT_RESUMED} ({reason})"


Runner = Callable[[list[str]], "subprocess.CompletedProcess[str]"]


def _run(command: list[str]) -> "subprocess.CompletedProcess[str]":
    return subprocess.run(command, capture_output=True, text=True, timeout=5, check=False)


def lock_holders(lock_path: str, run: Runner | None = None, lsof: str = "lsof") -> list[int] | None:
    """PIDs holding the lock file open, [] if none, None if it cannot be told."""
    run = run or _run
    try:
        result = run([lsof, "-F", "p", "--", lock_path])
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode not in (0, 1):
        return None
    pids = [int(line[1:]) for line in (result.stdout or "").splitlines()
            if re.fullmatch(r"p\d+", line)]
    if result.returncode == 1 and not pids:
        # lsof exits 1 both when no process has the file open and when it hit an error. Only
        # a clean run (nothing on stdout, nothing on stderr) means "no holder".
        if (result.stdout or "").strip() or (getattr(result, "stderr", None) or "").strip():
            return None
        return []
    return pids


def _executable(pid: int, run: Runner) -> str | None:
    try:
        result = run(["ps", "-o", "command=", "-p", str(pid)])
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    line = (result.stdout or "").strip()
    return line or None


MAX_ANCESTRY = 10  # levels of parent processes to walk


def _parent(pid: int, run: Runner) -> int | None:
    try:
        result = run(["ps", "-o", "ppid=", "-p", str(pid)])
    except (OSError, subprocess.SubprocessError):
        return None
    text = (result.stdout or "").strip()
    if result.returncode != 0 or not re.fullmatch(r"\d+", text):
        return None
    return int(text)


def _ancestry(pid: int, run: Runner) -> list[int] | None:
    """pid and its parents up to PID 1 (at most MAX_ANCESTRY levels), or None if a link cannot be read."""
    chain = [pid]
    for _ in range(MAX_ANCESTRY):
        if chain[-1] <= 1:
            return chain
        parent = _parent(chain[-1], run)
        if parent is None:
            return None
        if parent in chain:
            return chain
        chain.append(parent)
    return chain


def classify_lock_holder(lock_path: str, *, daemon_pid: int | None = None,
                         own_pids: tuple[int, ...] = (), app_bundle: str | None = None,
                         run: Runner | None = None, lsof: str = "lsof") -> dict[str, Any]:
    """Who holds a chat's writer lock. status: none | app | other | unknown.

    none: no lock file, or a lock file no process holds (lsof ran cleanly and found
        no holder); nobody has the chat open.
    app: every holder runs from inside the desktop app bundle AND its parent chain
        reaches the app's main process (the app starts its own app-server from the
        bundled CLI, so the path alone cannot tell the app from a bundled CLI run
        in a terminal), and none is the daemon (by PID) or a cctrl connection.
    other: a holder is the daemon, a cctrl child, a process outside the bundle, or
        a bundled binary with no app ancestor (a CLI or tmux writer).
    unknown: the lock exists but the holder or its parent chain cannot be read.
    """
    if not os.path.lexists(lock_path):
        return {"status": "none", "reason": "no writer lock"}
    run = run or _run
    bundle = app_bundle or os.environ.get("CCTRL_CODEX_APP_BUNDLE") or DEFAULT_APP_BUNDLE
    if not bundle.endswith("/"):
        bundle += "/"
    pids = lock_holders(lock_path, run, lsof)
    if pids is None:
        return {"status": "unknown", "reason": "cannot tell who holds the writer lock (lsof failed or could not read)"}
    if not pids:
        # Lock files stay on disk after the holder exits; a clean lsof run with no holder is free.
        return {"status": "none", "reason": "writer lock file exists but no process holds it"}
    for pid in pids:
        if daemon_pid is not None and pid == daemon_pid:
            return {"status": "other", "reason": "the shared daemon holds the writer lock", "pid": pid}
        if pid in own_pids:
            return {"status": "other", "reason": "a cctrl connection holds the writer lock", "pid": pid}
        command = _executable(pid, run)
        if command is None:
            return {"status": "unknown", "reason": "cannot read the lock holder's command", "pid": pid}
        if not command.startswith(bundle):
            return {"status": "other", "reason": "another Codex process (not the desktop app) holds the writer lock", "pid": pid}
        # Inside the bundle: the app's own app-server and a bundled CLI run from the same
        # binary, so only an app ancestor tells them apart.
        chain = _ancestry(pid, run)
        if chain is None:
            return {"status": "unknown", "reason": "cannot read the lock holder's parent processes", "pid": pid}
        app_pid = app_main_pid(bundle, run)
        if app_pid is None or app_pid not in chain:
            return {"status": "other", "reason": "another Codex process (not the desktop app) holds the writer lock", "pid": pid}
    return {"status": "app", "reason": "the desktop app holds the writer lock", "pid": pids[0]}


# --- background wake of the desktop app --------------------------------------

WAKE_COOLDOWN = 60.0     # seconds: no second wake for the same chat inside this window
OPEN_TIMEOUT = 5.0       # seconds: one `open` call
CONFIRM_SECONDS = 5.0    # seconds: how long to wait for the app to take the chat
CONFIRM_POLL = 0.5
WAKE_URL = "codex://threads/wake/{}"
WAKE_REASONS = {
    "already-open-in-app": "the chat is already open in the desktop app, so it runs its queue by itself",
    "foreign-writer": "another Codex process (a CLI or tmux session) holds the chat",
    "holder-unknown": "cannot tell who holds the chat's writer lock",
    "cooldown": "the app was woken for this chat less than a minute ago",
    "app-not-running": "the ChatGPT desktop app is not running; cctrl never starts it, so the message waits",
    "no-gui-login": "nobody is logged in to the desktop on this Mac, so the app cannot be running; the message waits",
    "wake-disabled": "the app wake is switched off (codex.appHosted.wakeApp is false)",
    "archived": "the chat is archived; cctrl never wakes the app for an archived chat",
}


def thread_archived(thread_id: str, codex_home: str | None) -> bool | None:
    """Archived state from the Codex state db (read-only), else the rollout path. None is unknown.

    Imported lazily: bridge_codex imports this module.
    """
    try:
        import bridge_codex
        return bridge_codex._archived(thread_id, None, codex_home)
    except Exception:
        return None


def config_value(*path: str, default: Any = None) -> Any:
    """One value from the merged cctrl config; default if absent or unreadable."""
    try:
        import native_bridge
        return native_bridge.config_value(*path, default=default)
    except Exception:
        return default


def wake_app_enabled() -> bool:
    """codex.appHosted.wakeApp: a JSON boolean, default true. The rollback switch for the whole app wake."""
    value = config_value("codex", "appHosted", "wakeApp", default=True)
    return value if isinstance(value, bool) else True


def wake_on_send_enabled() -> bool:
    value = config_value("messaging", "codex", "wakeOnSend", default=True)
    return value if isinstance(value, bool) else True


def app_bundle_path(app_bundle: str | None = None) -> str:
    bundle = app_bundle or os.environ.get("CCTRL_CODEX_APP_BUNDLE") or DEFAULT_APP_BUNDLE
    return bundle if bundle.endswith("/") else bundle + "/"


def bundle_identifier(app_bundle: str | None = None) -> str | None:
    """CFBundleIdentifier from the bundle's Info.plist, or None."""
    try:
        with open(os.path.join(app_bundle_path(app_bundle), "Contents", "Info.plist"), "rb") as handle:
            value = plistlib.load(handle).get("CFBundleIdentifier")
    except Exception:
        return None
    return value if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9.-]{1,200}", value) else None


def app_main_pid(app_bundle: str | None = None, run: Runner | None = None) -> int | None:
    """PID of the desktop app's main binary run by this user, or None. Read-only `ps`.

    The main binary (<bundle>/Contents/MacOS/...) is what `open` would launch, so it
    is the gate. The app's bundled app-server alone does not count.
    """
    run = run or _run
    prefix = app_bundle_path(app_bundle) + "Contents/MacOS/"
    try:
        result = run(["ps", "-U", str(os.getuid()), "-o", "pid=,command="])
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    for line in (result.stdout or "").splitlines():
        match = re.match(r"\s*(\d+)\s+(.*)$", line)
        if match and match.group(2).startswith(prefix):
            return int(match.group(1))
    return None


def _diagnostics(run: Runner) -> dict[str, str]:
    """Console user and launchd session type: diagnostics only, never a gate."""
    out: dict[str, str] = {}
    for key, argv in (("console_user", ["stat", "-f", "%Su", "/dev/console"]), ("session_type", ["launchctl", "managername"])):
        try:
            result = run(argv)
            if result.returncode == 0 and (result.stdout or "").strip():
                out[key] = result.stdout.strip().splitlines()[0][:40]
        except (OSError, subprocess.SubprocessError):
            pass
    return out


def _state_dir(state_dir: str | None) -> str:
    return state_dir or os.path.join(_paths()["data_dir"], "app-wake")


def _cooldown_remaining(thread_id: str, state_dir: str, now: float) -> float:
    try:
        with open(os.path.join(state_dir, thread_id + ".json"), encoding="utf-8") as handle:
            at = float(json.load(handle).get("at"))
    except Exception:
        return 0.0
    if at > now + 5:  # clock moved back: do not trust a timestamp from the future
        return 0.0
    return max(WAKE_COOLDOWN - (now - at), 0.0)


def _stamp_cooldown(thread_id: str, state_dir: str, now: float) -> None:
    try:
        os.makedirs(state_dir, mode=0o700, exist_ok=True)
        path = os.path.join(state_dir, thread_id + ".json")
        tmp = f"{path}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as handle:
            json.dump({"at": now}, handle)
        os.replace(tmp, path)
    except OSError:
        pass


def _skip(reason: str, **extra: Any) -> dict[str, Any]:
    return {"status": "skipped", "reason": reason, "detail": WAKE_REASONS.get(reason, reason), "opened": False, **extra}


def wake_app(thread_id: str, *, codex_home: str | None = None, run: Runner | None = None,
             open_bin: str | None = None, app_bundle: str | None = None, state_dir: str | None = None,
             clock: Callable[[], float] = time.time, sleep: Callable[[float], None] = time.sleep,
             confirm_seconds: float = CONFIRM_SECONDS, enabled: bool | None = None,
             daemon_pid: int | None = None) -> dict[str, Any]:
    """Ask the RUNNING desktop app to take a chat that has mail queued. Never launches the app.

    The message is already queued before this runs; the result never changes the send.
    Shares no code with thread/resume. Each step can stop the wake, and the result
    says which (status skipped, reason a token from WAKE_REASONS):
      1. wake switched off (codex.appHosted.wakeApp false), or the chat is archived
         (state db; an unknown archive state does not stop the wake)
      2. lock holder: the app already has the chat, another process has it, or unknown
      3. cooldown: no second wake for this chat within 60 s
      4. the app's main binary is running for this user (else app-not-running, or
         no-gui-login when the console user is someone else)
      5. the same check again right before `open`, remembering the app's PID
      6. `open -g -b <bundle id> codex://threads/wake/<id>`. -b pins the app, so a
         scheme handler registered to another app is never launched.
      7. the app's PID changed: the wake launched the app (status app-launched-by-wake)
    Then it polls the lock for confirm_seconds: app-took-chat, else requested.
    status: requested | app-took-chat | app-launched-by-wake | skipped | failed.
    `opened` says whether `open` was run (it counts against the per-message wake budget).
    Never raises.
    """
    try:
        if not isinstance(thread_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", thread_id):
            return {"status": "failed", "reason": "invalid thread id", "opened": False}
        run = run or _run
        if (wake_app_enabled() if enabled is None else enabled) is False:
            return _skip("wake-disabled", switched_off=True)
        home = codex_home or os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")
        if thread_archived(thread_id, home) is True:
            return _skip("archived")
        lock = os.path.join(home, "thread-writer-locks", thread_id + ".lock")
        holder = classify_lock_holder(lock, daemon_pid=daemon_pid, own_pids=(os.getpid(),), app_bundle=app_bundle, run=run)
        if holder["status"] == "app":
            return _skip("already-open-in-app")
        if holder["status"] == "other":
            return _skip("foreign-writer", detail=holder["reason"])
        if holder["status"] == "unknown":
            return _skip("holder-unknown", detail=holder["reason"])
        now = clock()
        state = _state_dir(state_dir)
        remaining = _cooldown_remaining(thread_id, state, now)
        if remaining > 0:
            return _skip("cooldown", detail=f"the app was woken for this chat {int(WAKE_COOLDOWN - remaining)} s ago; next wake allowed in {int(remaining) + 1} s")
        before = app_main_pid(app_bundle, run)
        if before is None:
            diag = _diagnostics(run)
            me = getpass.getuser()
            console = diag.get("console_user")
            if console is not None and console != me:
                return _skip("no-gui-login", diag=diag)
            return _skip("app-not-running", diag=diag)
        bundle_id = bundle_identifier(app_bundle)
        if bundle_id is None:
            return {"status": "failed", "reason": "cannot read the desktop app's bundle id", "opened": False}
        before = app_main_pid(app_bundle, run)  # step 5: re-check right before open
        if before is None:
            return _skip("app-not-running", detail="the app quit just before the wake; nothing was opened")
        _stamp_cooldown(thread_id, state, now)
        diag = _diagnostics(run)
        try:
            result = run([open_bin or os.environ.get("CCTRL_CODEX_OPEN_BIN") or "open", "-g", "-b", bundle_id, WAKE_URL.format(thread_id)])
        except subprocess.TimeoutExpired:
            return {"status": "failed", "reason": f"open did not return within {int(OPEN_TIMEOUT)} s", "opened": True, "diag": diag}
        except (OSError, subprocess.SubprocessError) as exc:
            return {"status": "failed", "reason": f"open could not run: {exc}", "opened": True, "diag": diag}
        if result.returncode != 0:
            first = ((result.stderr or "").strip().splitlines() or [f"exit {result.returncode}"])[0][:200]
            return {"status": "failed", "reason": "open failed: " + first, "opened": True, "diag": diag}
        after = app_main_pid(app_bundle, run)
        if after != before:
            return {"status": "app-launched-by-wake", "reason": "the app was not running when open ran, so the wake launched it",
                    "detail": "the desktop app was started by the wake (it quit between the check and open); cctrl never starts it on purpose",
                    "opened": True, "diag": diag}
        waited = 0.0
        while waited < confirm_seconds:
            sleep(CONFIRM_POLL)
            waited += CONFIRM_POLL
            if classify_lock_holder(lock, daemon_pid=daemon_pid, own_pids=(os.getpid(),), app_bundle=app_bundle, run=run)["status"] == "app":
                return {"status": "app-took-chat", "opened": True, "diag": diag}
        return {"status": "requested", "opened": True, "diag": diag}
    except Exception as exc:  # a wake never raises into a send
        return {"status": "failed", "reason": str(exc) or exc.__class__.__name__, "opened": False}


def _update_receipt(path: str, wake: dict[str, Any], sender: str | None, recipient: str | None = None) -> None:
    """Record the wake result in a mailbox app-queue receipt (atomic replace)."""
    with open(path, encoding="utf-8") as handle:
        receipt = json.load(handle)
    if not isinstance(receipt, dict):
        return
    receipt["wake"] = {k: wake[k] for k in ("status", "reason", "switched_off") if k in wake}
    receipt["wake_count"] = int(receipt.get("wake_count") or 0) + (1 if wake.get("opened") else 0)
    receipt["wake_at"] = time.time()
    if sender and not receipt.get("sender"):
        receipt["sender"] = sender
    if recipient and not receipt.get("recipient"):
        receipt["recipient"] = recipient
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(receipt, handle)
    os.replace(tmp, path)


def _alert_launch(receipt_path: str) -> None:
    """The wake launched the app: tell the sender and the fleet manager at once (never raises)."""
    try:
        import app_wake_sweep
        import native_bridge
        app_wake_sweep.alert_launch_receipt(
            receipt_path, app_wake_sweep.Alerter(native_bridge.peers_json, native_bridge.mailbox_alert, native_bridge.peer_for_actor))
    except Exception:
        pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Desktop-app helpers.")
    sub = parser.add_subparsers(dest="command", required=True)
    wake = sub.add_parser("wake", help="wake the running desktop app for a chat with queued mail (never launches it)")
    wake.add_argument("thread_id")
    wake.add_argument("--receipt", help="mailbox app-queue receipt to record the result in")
    wake.add_argument("--sender", help="mailbox sender of the queued mail, kept for stuck alerts")
    wake.add_argument("--recipient", help="mailbox peer the mail is for, kept so stuck alerts never go to it")
    wake.add_argument("--confirm", type=float, default=0.0, help="seconds to wait for the app to take the chat (default 0)")
    wake.add_argument("--codex-home")
    args = parser.parse_args(argv)
    if not wake_on_send_enabled():
        result = _skip("wake-disabled", switched_off=True, detail="messaging.codex.wakeOnSend is false")
    else:
        result = wake_app(args.thread_id, codex_home=args.codex_home, confirm_seconds=max(min(args.confirm, CONFIRM_SECONDS), 0.0))
    if args.receipt:
        try:
            _update_receipt(args.receipt, result, args.sender, args.recipient)
        except (OSError, ValueError):
            result = {**result, "receipt_update": "failed"}
        else:
            if result.get("status") == "app-launched-by-wake":
                _alert_launch(args.receipt)
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
