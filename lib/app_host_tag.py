"""One-off migration for plan 123 P1b: pick the Codex chats cctrl provably started on the daemon.

After P1, only a record that says `app_host: daemon` may be resumed on the daemon.
Records written before P1 carry no such field. This module decides which of them
are provably daemon-started and may be tagged. It only reads: the shell command
`cctrl session tag-daemon-hosted` does the write, through the registry reducer.

A record is tagged only when ALL of these hold:
  - provider codex, a record for this host;
  - a cctrl `--app-owned` launch receipt exists for the chat;
  - the record holds both the `app-register:` and the `app-launch:` event ids;
  - no `app_host` is set yet;
  - no release-to-app or launch-to-app handoff event is on the record;
  - the writer lock is free or held by the daemon (classify_lock_holder);
  - when an allowlist (`--ids FILE`) is given, the thread id is listed in it.
Everything else is skipped with a reason. Nothing here connects to the daemon or
the app, and nothing runs `open`.
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import re
import sys
from typing import Any

import app_host

RECEIPT_DIR = "app-owned-launch-receipts"
DAEMON_MARKER = "/app-server-daemon/"


def valid_receipt(path: str, thread_id: str) -> bool:
    """Same test as the shell's _task_find_app_owned_receipt."""
    try:
        if os.path.islink(path) or not os.path.isfile(path):
            return False
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError):
        return False
    return (isinstance(data, dict) and data.get("schema_version") == 1
            and data.get("kind") == "cctrl-app-owned-launch-receipt"
            and data.get("provider") == "codex" and data.get("provider_task_id") == thread_id
            and isinstance(data.get("cwd"), str) and data["cwd"].startswith("/"))


def has_receipt(sessions_dir: str, thread_id: str) -> bool:
    receipts = os.path.join(sessions_dir, RECEIPT_DIR)
    return any(valid_receipt(path, thread_id) for path in sorted(glob.glob(os.path.join(receipts, "receipt.*"))))


def app_hosted_receipt(sessions_dir: str, thread_id: str) -> bool:
    """A `cctrl start --app-hosted` receipt (plan 123 P2): that chat belongs to the desktop app."""
    receipts = os.path.join(sessions_dir, RECEIPT_DIR)
    for path in sorted(glob.glob(os.path.join(receipts, "receipt.*"))):
        if valid_receipt(path, thread_id):
            try:
                with open(path, encoding="utf-8") as handle:
                    if json.load(handle).get("app_hosted") is True:
                        return True
            except (OSError, ValueError, AttributeError):
                continue
    return False


def daemon_pids(run: app_host.Runner | None = None) -> list[int]:
    """PIDs of the shared daemon (read-only `ps`): commands run from an app-server-daemon package."""
    run = run or app_host._run
    try:
        result = run(["ps", "-U", str(os.getuid()), "-o", "pid=,command="])
    except Exception:
        return []
    if result.returncode != 0:
        return []
    found = []
    for line in (result.stdout or "").splitlines():
        match = re.match(r"\s*(\d+)\s+(.*)$", line)
        if match and DAEMON_MARKER in match.group(2).split(" ", 1)[0]:
            found.append(int(match.group(1)))
    return found


def lock_decision(thread_id: str, codex_home: str, run: app_host.Runner | None = None,
                  app_bundle: str | None = None) -> tuple[str, str]:
    """(kind, reason), kind is none | daemon | app | other | unknown."""
    lock = os.path.join(codex_home, "thread-writer-locks", thread_id + ".lock")
    pids = daemon_pids(run)
    holder: dict[str, Any] = app_host.classify_lock_holder(lock, daemon_pid=pids[0] if pids else None,
                                                           app_bundle=app_bundle, run=run)
    status = holder["status"]
    if status == "other" and holder.get("pid") in pids:
        return "daemon", holder["reason"]
    return status, holder["reason"]


def decide(record: dict[str, Any], host_id: str, sessions_dir: str, codex_home: str,
           run: app_host.Runner | None = None, app_bundle: str | None = None) -> tuple[str, str]:
    """(decision, reason) for one codex record. decision is tag or skip."""
    thread_id = record.get("provider_task_id")
    if record.get("app_host") is not None:
        return "skip", f"app_host already set ({record.get('app_host')})"
    events = record.get("registry_event_ids") or []
    evidence = record.get("ownership_evidence") or []
    if (any(isinstance(e, str) and e.startswith("handoff:") for e in events)
            or any(isinstance(e, dict) and e.get("source") == "cctrl-handoff" for e in evidence)):
        return "skip", "release-to-app or launch-to-app handoff on the record"
    if not has_receipt(sessions_dir, thread_id):
        return "skip", "no cctrl --app-owned launch receipt"
    if app_hosted_receipt(sessions_dir, thread_id):
        return "skip", "started with --app-hosted: the chat belongs to the desktop app"
    missing = [prefix for prefix in ("app-register:", "app-launch:")
               if f"{prefix}{host_id}:{thread_id}" not in events]
    if missing:
        return "skip", "record lacks " + " and ".join(m.rstrip(":") for m in missing) + " event"
    kind, reason = lock_decision(thread_id, codex_home, run, app_bundle)
    if kind in ("none", "daemon"):
        return "tag", ("no process holds the writer lock" if kind == "none" else "the daemon holds the writer lock")
    label = {"app": "held by the desktop app", "other": "held by another process", "unknown": "lock holder unknown"}[kind]
    return "skip", f"{label}: {reason}"


def read_ids(path: str) -> set[str]:
    """One full thread id per line; blank lines and `#` lines are ignored."""
    ids = set()
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if line and not line.startswith("#"):
                ids.add(line)
    return ids


def plan(sessions_dir: str, host_id: str, codex_home: str, only: str | None = None,
         run: app_host.Runner | None = None, app_bundle: str | None = None,
         allow: set[str] | None = None) -> list[dict[str, Any]]:
    rows = []
    seen: set[str] = set()
    for path in sorted(glob.glob(os.path.join(sessions_dir, "task-*.json"))):
        try:
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            with open(path, encoding="utf-8") as handle:
                record = json.load(handle)
        except (OSError, ValueError):
            continue
        if not isinstance(record, dict) or record.get("provider") != "codex" or record.get("host_id") != host_id:
            continue
        thread_id = record.get("provider_task_id")
        if not isinstance(thread_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", thread_id):
            continue
        if only is not None and thread_id != only:
            continue
        if os.path.basename(path) != os.path.basename(app_host.record_path(thread_id, sessions_dir, host_id)):
            continue
        seen.add(thread_id)
        decision, reason = decide(record, host_id, sessions_dir, codex_home, run, app_bundle)
        if decision == "tag" and allow is not None and thread_id not in allow:
            decision, reason = "skip", "not in allowlist"
        rows.append({
            "id": thread_id, "short_id": thread_id[:13],
            "label": str(record.get("tmux_session") or record.get("display_title") or "-"),
            "cwd": os.path.basename(str(record.get("cwd") or "").rstrip("/")) or "-",
            "record_key": os.path.basename(path)[:-len(".json")],
            "decision": decision, "reason": reason,
        })
    if allow is not None and only is None:
        for missing in sorted(allow - seen):
            rows.append({"id": missing, "short_id": missing[:13], "label": "-", "cwd": "-", "record_key": "",
                         "decision": "skip", "reason": "listed id matches no record"})
    rows.sort(key=lambda row: row["id"])
    return rows


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Select Codex records to tag as daemon-hosted (read only).")
    parser.add_argument("--sessions-dir", required=True)
    parser.add_argument("--host-id", required=True)
    parser.add_argument("--codex-home")
    parser.add_argument("--only")
    parser.add_argument("--ids", help="allowlist file: one thread id per line, # lines ignored")
    args = parser.parse_args(argv)
    home = args.codex_home or os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")
    try:
        allow = read_ids(args.ids) if args.ids else None
    except OSError as exc:
        print(f"cannot read --ids file: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(plan(args.sessions_dir, args.host_id, home, args.only, allow=allow)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
