#!/usr/bin/env python3
"""Run a command on a pseudo-terminal, type one line when a prompt text shows up,
print everything the command wrote and exit with its status.

usage: PTY_LINE=text pty_drive.py PROMPT_TEXT TIMEOUT_SECONDS command [args...]

Only the child it started is ever signalled (on timeout); nothing else."""
import os
import pty
import select
import signal
import sys
import time


def main() -> int:
    prompt, limit = sys.argv[1], float(sys.argv[2])
    line = os.environ.get("PTY_LINE", "")
    argv = sys.argv[3:]
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(argv[0], argv)
    deadline = time.time() + limit
    seen = b""
    sent = False
    status = None
    while time.time() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.2)
        if ready:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                chunk = b""
            if chunk:
                seen += chunk
                if not sent and prompt.encode() in seen:
                    os.write(fd, line.encode() + b"\n")
                    sent = True
                continue
        done, st = os.waitpid(pid, os.WNOHANG)
        if done:
            status = st
            break
    if status is None:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
        sys.stdout.write(seen.decode(errors="replace") + "\nTIMEOUT\n")
        return 124
    try:
        while True:
            chunk = os.read(fd, 4096)
            if not chunk:
                break
            seen += chunk
    except OSError:
        pass
    sys.stdout.write(seen.decode(errors="replace"))
    return os.waitstatus_to_exitcode(status)


sys.exit(main())
