"""Who hosts a Codex chat: the shared daemon cctrl drives, or the desktop app.

A chat can be open in only one Codex server at a time. A resume on the daemon
(thread/resume) takes the chat away from the desktop app, which costs the
phone remote control and the browser tool. So cctrl may resume a chat on the
daemon only when its own task record says `app_host: daemon`. Every other
case, including a record without the field, no record at all, and any record
that cannot be read, is "never resume": the message stays queued.

Two helpers:
  - read_app_host / daemon_resume_allowed: the registry gate (fails closed).
  - classify_lock_holder: who holds a chat's writer lock (none, app, other,
    unknown), used to tell "loaded in the desktop app" from a CLI or tmux writer.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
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


def classify_lock_holder(lock_path: str, *, daemon_pid: int | None = None,
                         own_pids: tuple[int, ...] = (), app_bundle: str | None = None,
                         run: Runner | None = None, lsof: str = "lsof") -> dict[str, Any]:
    """Who holds a chat's writer lock. status: none | app | other | unknown.

    none: no lock file, nobody has the chat open.
    app: every holder is a process whose command starts inside the desktop app
        bundle, and none is the daemon (by PID) or a connection cctrl started.
    other: a holder is the daemon, a cctrl child, or a process outside the bundle
        (a CLI or tmux writer).
    unknown: the lock exists but the holder cannot be read (lsof missing or failing).
    The daemon's own binary lives outside the bundle, so the path test alone
    already refuses it; the PID test also refuses it when the daemon was
    started from a path that looks like the bundle.
    """
    if not os.path.lexists(lock_path):
        return {"status": "none", "reason": "no writer lock"}
    run = run or _run
    bundle = app_bundle or os.environ.get("CCTRL_CODEX_APP_BUNDLE") or DEFAULT_APP_BUNDLE
    if not bundle.endswith("/"):
        bundle += "/"
    pids = lock_holders(lock_path, run, lsof)
    if not pids:
        return {"status": "unknown", "reason": "cannot tell who holds the writer lock (lsof unavailable or empty)"}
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
    return {"status": "app", "reason": "the desktop app holds the writer lock", "pid": pids[0]}
