"""Plan 123 P1b: the background app wake, the stuck sweep and the alerts.

Fakes only: a fake `open`, fake process checks (ps, stat, launchctl), a fake
lsof, a fake clock, a fake app-server and a fake mailbox. Nothing here runs the
real `open`, touches a live daemon, the desktop app or a chat.
"""
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import no_real_tmux  # noqa: F401

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
sys.path.insert(0, str(ROOT / "tests"))
import app_host
import app_wake_sweep
import bridge_codex
import native_bridge as bridge
from test_app_host_gate import RegistryBase, write_record
from test_codex_wake import FakeServer, THREAD

BUNDLE_ID = "com.fake.desk"
APP_PID = 111
BUNDLED_CLI_PID = 444  # the same binary run from a terminal: no app ancestor
SERVER_PID = 333  # the app's own app-server, a child of the app main process
URL = f"codex://threads/wake/{THREAD}"


class FakeSystem:
    """One runner for every subprocess call the wake makes."""

    def __init__(self, bundle, codex_home, *, app_pid=APP_PID, console="matthew", open_rc=0, open_stderr="",
                 holder=None, launch_on_open=False, hang_open=False, take_chat_on_open=False):
        self.bundle, self.codex_home = bundle, codex_home
        self.app_pid, self.console, self.open_rc, self.open_stderr = app_pid, console, open_rc, open_stderr
        self.holder, self.launch_on_open, self.hang_open, self.take_chat_on_open = holder, launch_on_open, hang_open, take_chat_on_open
        self.calls = []

    def opens(self):
        return [c for c in self.calls if c[0] == "open"]

    def command_of(self, pid):
        if pid == APP_PID or pid == 222:
            return self.bundle + "Contents/MacOS/Desk"
        if pid == BUNDLED_CLI_PID:
            return self.bundle + "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex resume x"
        if pid == SERVER_PID:
            return self.bundle + "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex app-server"
        return "/usr/local/bin/codex --cli"

    def __call__(self, argv):
        self.calls.append(list(argv))
        name = argv[0]
        if name == "open":
            if self.hang_open:
                raise subprocess.TimeoutExpired(argv, 5)
            if self.launch_on_open:
                self.app_pid = 222
            if self.take_chat_on_open:
                self.holder = SERVER_PID
            return SimpleNamespace(returncode=self.open_rc, stdout="", stderr=self.open_stderr)
        if name == "lsof":
            pids = [] if self.holder is None else [self.holder]
            return SimpleNamespace(returncode=0 if pids else 1, stdout="".join(f"p{p}\n" for p in pids), stderr="")
        if name == "ps" and "-U" in argv:
            line = f" {self.app_pid} {self.bundle}Contents/MacOS/Desk --flag\n" if self.app_pid else ""
            return SimpleNamespace(returncode=0, stdout=line, stderr="")
        if name == "ps" and "ppid=" in argv:
            pid = int(argv[-1])
            parent = {SERVER_PID: self.app_pid or APP_PID}.get(pid, 1)
            return SimpleNamespace(returncode=0, stdout=f"{parent}\n", stderr="")
        if name == "ps":
            pid = int(argv[-1])
            return SimpleNamespace(returncode=0, stdout=self.command_of(pid) + "\n", stderr="")
        if name == "stat":
            return SimpleNamespace(returncode=0, stdout=self.console + "\n", stderr="")
        if name == "launchctl":
            return SimpleNamespace(returncode=0, stdout="Background\n", stderr="")
        raise AssertionError(argv)


class WakeBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.bundle = str(base / "Desk.app") + "/"
        (base / "Desk.app/Contents").mkdir(parents=True)
        (base / "Desk.app/Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": BUNDLE_ID}))
        self.codex_home = base / "codex"
        (self.codex_home / "thread-writer-locks").mkdir(parents=True)
        self.state = str(base / "wake-state")
        self.clock = [1000.0]
        self.me = patch("getpass.getuser", return_value="matthew")
        self.me.start()
        self.addCleanup(self.me.stop)

    def lock(self):
        (self.codex_home / "thread-writer-locks" / (THREAD + ".lock")).write_text("")

    def system(self, **kw):
        return FakeSystem(self.bundle, self.codex_home, **kw)

    def wake(self, system, **kw):
        params = dict(codex_home=str(self.codex_home), run=system, app_bundle=self.bundle, state_dir=self.state,
                      clock=lambda: self.clock[0], sleep=lambda s: None, confirm_seconds=0.0, enabled=True, open_bin="open")
        params.update(kw)
        return app_host.wake_app(THREAD, **params)


class WakeAppTests(WakeBase):
    def test_app_running_sends_exactly_one_pinned_open(self):
        system = self.system()
        result = self.wake(system)
        self.assertEqual("requested", result["status"])
        self.assertEqual([["open", "-g", "-b", BUNDLE_ID, URL]], system.opens())

    def test_app_taking_the_chat_is_confirmed(self):
        self.lock()
        system = self.system(holder=None)
        # Lock file appears only after open: start without it.
        (self.codex_home / "thread-writer-locks" / (THREAD + ".lock")).unlink()
        system.take_chat_on_open = True
        orig = system.__call__

        def run(argv):
            out = orig(argv)
            if argv[0] == "open":
                self.lock()
            return out
        result = self.wake(system, run=run, confirm_seconds=2.0)
        self.assertEqual("app-took-chat", result["status"])

    def test_app_not_running_waits_and_never_opens(self):
        system = self.system(app_pid=None)
        result = self.wake(system)
        self.assertEqual(("skipped", "app-not-running", False), (result["status"], result["reason"], result["opened"]))
        self.assertEqual([], system.opens())

    def test_nobody_logged_in_is_reported_and_never_opens(self):
        system = self.system(app_pid=None, console="root")
        result = self.wake(system)
        self.assertEqual("no-gui-login", result["reason"])
        self.assertEqual([], system.opens())

    def test_app_launched_by_the_wake_is_detected(self):
        system = self.system(launch_on_open=True)
        result = self.wake(system)
        self.assertEqual("app-launched-by-wake", result["status"])
        self.assertTrue(result["opened"])

    def test_app_quitting_before_open_is_caught_by_the_recheck(self):
        system = self.system()
        pids = iter([APP_PID, None])
        real = system.__call__

        def run(argv):
            if argv[0] == "ps" and "-U" in argv:
                pid = next(pids, None)
                return SimpleNamespace(returncode=0, stdout=f"{pid} {self.bundle}Contents/MacOS/Desk\n" if pid else "", stderr="")
            return real(argv)
        result = self.wake(system, run=run)
        self.assertEqual("app-not-running", result["reason"])
        self.assertEqual([], system.opens())

    def test_chat_already_held_by_the_app_is_not_woken(self):
        self.lock()
        system = self.system(holder=SERVER_PID)
        result = self.wake(system)
        self.assertEqual("already-open-in-app", result["reason"])
        self.assertEqual([], system.opens())

    def test_chat_held_by_a_cli_is_not_woken(self):
        self.lock()
        system = self.system(holder=555)
        self.assertEqual("foreign-writer", self.wake(system)["reason"])
        self.assertEqual([], system.opens())

    def test_bundled_cli_run_from_a_terminal_is_not_the_app(self):
        self.lock()
        system = self.system(holder=BUNDLED_CLI_PID)
        self.assertEqual("foreign-writer", self.wake(system)["reason"])
        self.assertEqual([], system.opens())

    def test_cooldown_blocks_a_second_wake_for_a_minute(self):
        system = self.system()
        self.assertEqual("requested", self.wake(system)["status"])
        self.clock[0] += 30
        self.assertEqual("cooldown", self.wake(system)["reason"])
        self.assertEqual(1, len(system.opens()))
        self.clock[0] += 31
        self.assertEqual("requested", self.wake(system)["status"])
        self.assertEqual(2, len(system.opens()))

    def test_open_failure_is_reported_with_its_first_stderr_line(self):
        system = self.system(open_rc=1, open_stderr="no handler\nmore")
        result = self.wake(system)
        self.assertEqual("failed", result["status"])
        self.assertIn("no handler", result["reason"])
        self.assertNotIn("more", result["reason"])

    def test_open_hanging_is_a_failure_not_a_hang(self):
        result = self.wake(self.system(hang_open=True))
        self.assertEqual("failed", result["status"])

    def test_rollback_switch_turns_the_wake_off_before_any_check(self):
        system = self.system()
        result = self.wake(system, enabled=False)
        self.assertEqual(("skipped", "wake-disabled", True), (result["status"], result["reason"], result.get("switched_off")))
        self.assertEqual([], system.calls)

    def test_wake_on_send_false_switches_the_cli_wake_off(self):
        out = []
        with patch.object(app_host, "wake_on_send_enabled", return_value=False), \
                patch.object(app_host, "wake_app", side_effect=AssertionError("must not wake")), \
                patch("builtins.print", side_effect=lambda v: out.append(v)):
            app_host.main(["wake", THREAD])
        self.assertEqual("wake-disabled", json.loads(out[0])["reason"])

    def test_missing_bundle_id_fails_without_opening(self):
        Path(self.bundle, "Contents", "Info.plist").write_bytes(plistlib.dumps({"CFBundleName": "Desk"}))
        system = self.system()
        result = self.wake(system)
        self.assertEqual("failed", result["status"])
        self.assertIn("bundle id", result["reason"])
        self.assertFalse(result["opened"])
        self.assertEqual([], system.opens())
        Path(self.bundle, "Contents", "Info.plist").unlink()
        self.assertEqual("failed", self.wake(system)["status"])
        self.assertEqual([], system.opens())

    def test_unknown_lock_holder_never_opens(self):
        self.lock()
        for label, run_for in (("lsof missing", lambda real: self._lsof_raises(real)),
                               ("lsof errors", lambda real: self._lsof_error(real))):
            system = self.system()
            result = self.wake(system, run=run_for(system.__call__))
            self.assertEqual(("skipped", "holder-unknown", False), (result["status"], result["reason"], result["opened"]), label)
            self.assertEqual([], system.opens(), label)

    @staticmethod
    def _lsof_raises(real):
        def run(argv):
            if argv[0] == "lsof":
                raise OSError("lsof missing")
            return real(argv)
        return run

    @staticmethod
    def _lsof_error(real):
        def run(argv):
            if argv[0] == "lsof":
                return SimpleNamespace(returncode=1, stdout="", stderr="lsof: WARNING: can't stat() file system")
            return real(argv)
        return run

    def test_unheld_lock_file_wakes_like_no_lock_file(self):
        # A stale lock file (lsof ran cleanly, nobody holds it) is a free chat, not an unknown holder.
        self.lock()
        system = self.system()
        result = self.wake(system, run=self._lsof_empty(system.__call__))
        self.assertNotEqual("holder-unknown", result.get("reason"))
        self.assertTrue(result["opened"], result)
        self.assertEqual(1, len(system.opens()))

    @staticmethod
    def _lsof_empty(real):
        def run(argv):
            if argv[0] == "lsof":
                return SimpleNamespace(returncode=1, stdout="", stderr="")
            return real(argv)
        return run

    def test_wake_never_uses_the_resume_path(self):
        src = Path(app_host.__file__).read_text()
        body = src[src.index("def wake_app"):src.index("def _update_receipt")]
        for forbidden in ("AppServerClient", "bridge_codex", ".request(", "turn_start", "turn/start"):
            self.assertNotIn(forbidden, body)


class BridgeHookTests(WakeBase, RegistryBase):
    def setUp(self):
        RegistryBase.setUp(self)
        WakeBase.setUp(self)
        import sqlite3
        (self.codex_home / "sessions/2026/11/26").mkdir(parents=True)
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)")
        con.execute("INSERT INTO threads (id, archived) VALUES (?, 0)", (THREAD,))
        con.commit()
        con.close()
        self.server = FakeServer(str(self.codex_home), status="notLoaded", source="appServer")
        self.wakes = []

    def send(self, **kw):
        def fake(thread_id, **k):
            self.wakes.append(thread_id)
            return {"status": "requested", "opened": True}
        return bridge_codex.send_and_wake(THREAD, "hello", "mid-1", client=self.server, codex_home=str(self.codex_home),
                                          app_wake=fake, **kw)

    def test_legacy_untagged_and_unrecorded_chats_take_the_wake_path_never_resume(self):
        for tag in ("unset", "none"):
            self.wakes.clear()
            if tag == "unset":
                write_record(self.sessions, THREAD)
            result = self.send()
            self.assertEqual([THREAD], self.wakes, tag)
            self.assertEqual("requested", result["wake"]["status"], tag)
            self.assertTrue(result["app_wake"])
            self.assertNotIn("thread/resume", self.server.methods())
            self.assertNotIn("turn/start", self.server.methods())

    def test_daemon_marked_record_is_unchanged(self):
        write_record(self.sessions, THREAD, app_host="daemon")
        result = self.send()
        self.assertEqual("woken", result["wake"]["status"])
        self.assertEqual([], self.wakes)
        self.assertNotIn("app_wake", result)

    def test_chat_the_app_already_holds_gets_the_app_note_and_no_wake(self):
        self.lock()
        fake = self.system(holder=SERVER_PID)
        with patch.object(app_host, "_run", fake), patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": self.bundle}):
            result = self.send()
        self.assertEqual([], self.wakes)
        self.assertEqual("already-open-in-app", result["wake"]["reason"])
        self.assertIn("open in the desktop app", result["note"])
        self.assertNotIn("CLI or tmux", result["note"])

    def test_chat_held_by_a_cli_keeps_the_cli_wording(self):
        self.lock()
        fake = self.system(holder=555)
        with patch.object(app_host, "_run", fake), patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": self.bundle}):
            result = self.send()
        self.assertEqual([], self.wakes)
        self.assertIn("CLI or tmux", result["note"])

    def test_stale_lock_nondaemon_chat_is_queued_then_woken_without_a_cli_claim(self):
        for tag in ("unset", "none"):
            self.wakes.clear()
            if tag == "unset":
                write_record(self.sessions, THREAD)
            self.lock()
            fake = self.system(holder=None)  # lock file on disk, no process holds it
            with patch.object(app_host, "_run", fake), patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": self.bundle}):
                result = self.send()
            self.assertEqual("queued", result["status"], tag)
            self.assertEqual([THREAD], self.wakes, tag)
            self.assertTrue(result["app_wake"], tag)
            self.assertNotIn("CLI or tmux", result["note"], tag)
            self.assertNotIn("thread/resume", self.server.methods(), tag)
            self.assertNotIn("turn/start", self.server.methods(), tag)

    def test_stale_lock_daemon_chat_behaves_as_before(self):
        write_record(self.sessions, THREAD, app_host="daemon")
        self.lock()
        fake = self.system(holder=None)
        with patch.object(app_host, "_run", fake), patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": self.bundle}):
            facts = bridge_codex.probe(THREAD, client=self.server, codex_home=str(self.codex_home))
            result = self.send()
        # The holder check is never run for a daemon-tagged chat: the lock still blocks the resume.
        self.assertTrue(facts["foreign_writer"])
        self.assertNotIn("lock_holder", facts)
        self.assertEqual([], [c for c in fake.calls if c[0] == "lsof"])
        self.assertEqual([], self.wakes)
        self.assertNotIn("app_wake", result)
        self.assertNotIn("thread/resume", self.server.methods())
        self.assertIn("CLI or tmux", result["note"])

    def test_idle_nondaemon_chat_with_stale_lock_is_never_given_a_turn(self):
        self.lock()
        self.server.status = "idle"
        fake = self.system(holder=None)
        with patch.object(app_host, "_run", fake), patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": self.bundle}):
            result = self.send()
        self.assertEqual("queued", result["status"])
        self.assertEqual([], self.wakes)
        self.assertNotIn("app_wake", result)
        self.assertNotIn("turn/start", self.server.methods())
        self.assertNotIn("thread/resume", self.server.methods())

    def test_lsof_timeout_is_unknown_and_stderr_with_a_holder_still_classifies(self):
        lock = self.codex_home / "thread-writer-locks" / (THREAD + ".lock")
        lock.write_text("")

        def timeout(argv):
            raise subprocess.TimeoutExpired(argv, 5)
        got = app_host.classify_lock_holder(str(lock), app_bundle=self.bundle, run=timeout)
        self.assertEqual("unknown", got["status"])
        inner = self.system(holder=555)

        def noisy(argv):
            if argv[0] == "lsof":
                return SimpleNamespace(returncode=0, stdout="p555\n", stderr="lsof: WARNING: can't stat() fs\n")
            return inner(argv)
        got = app_host.classify_lock_holder(str(lock), app_bundle=self.bundle, run=noisy)
        self.assertEqual("other", got["status"])

    def archive(self):
        import sqlite3
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("UPDATE threads SET archived = 1 WHERE id = ?", (THREAD,))
        con.commit()
        con.close()

    def test_archived_app_chat_is_refused_and_nothing_is_queued(self):
        # Plan 123 P3: a known-archived chat the daemon does not host gets nothing queued and no wake.
        self.archive()
        for tag in ("desktop", "unset", "none"):
            self.wakes.clear()
            if tag == "unset":
                write_record(self.sessions, THREAD)
            elif tag == "desktop":
                write_record(self.sessions, THREAD, app_host="desktop")
            result = self.send()
            self.assertEqual(("failed", "definitive", True),
                             (result["status"], result["classification"], result["archived"]), tag)
            self.assertIn("archived", result["reason"], tag)
            self.assertEqual([], self.wakes, tag)
            self.assertNotIn("thread/queue/add", self.server.methods(), tag)
            self.assertEqual("failed", bridge.Daemon.outcome(result))
            for path in self.sessions.glob("task-*.json"):
                path.unlink()

    def test_archived_idle_or_busy_non_daemon_chat_is_refused_by_the_registry_fallback(self):
        # P3 verify F3: the probe sets daemon_resume only for notLoaded chats. For a chat that is
        # idle or busy on the daemon the registry decides; a desktop or unrecorded chat is refused.
        self.archive()
        for status in ("idle", "active"):
            for tag in ("desktop", "unset", "none"):
                self.server = FakeServer(str(self.codex_home), status=status, source="appServer")
                if tag == "unset":
                    write_record(self.sessions, THREAD)
                elif tag == "desktop":
                    write_record(self.sessions, THREAD, app_host="desktop")
                result = self.send()
                self.assertEqual(("failed", True), (result["status"], result.get("archived")), (status, tag))
                self.assertNotIn("thread/queue/add", self.server.methods(), (status, tag))
                for path in self.sessions.glob("task-*.json"):
                    path.unlink()
            # A daemon-hosted chat in the same state keeps the old path (queued).
            self.server = FakeServer(str(self.codex_home), status=status, source="appServer")
            write_record(self.sessions, THREAD, app_host="daemon")
            self.assertEqual("queued", self.send()["status"], status)
            for path in self.sessions.glob("task-*.json"):
                path.unlink()

    def test_archived_daemon_chat_keeps_the_old_path(self):
        self.archive()
        write_record(self.sessions, THREAD, app_host="daemon")
        result = self.send()
        self.assertEqual("queued", result["status"])
        self.assertIn("thread/queue/add", self.server.methods())

    def test_no_wake_switch_skips_the_call_but_stays_tracked(self):
        result = self.send(wake_skip="--no-wake")
        self.assertEqual([], self.wakes)
        self.assertEqual(("skipped", True), (result["wake"]["status"], result["wake"]["switched_off"]))
        self.assertTrue(result["app_wake"])

    def test_wake_failure_never_changes_the_queue_result(self):
        def boom(thread_id, **k):
            raise RuntimeError("kaput")
        result = bridge_codex.send_and_wake(THREAD, "hello", "mid-1", client=self.server, codex_home=str(self.codex_home), app_wake=boom)
        self.assertEqual("queued", result["status"])
        self.assertEqual("failed", result["wake"]["status"])


class FakeMail:
    def __init__(self, fail=False):
        self.sent, self.fail = [], fail

    def send(self, peer, subject, body):
        self.sent.append((peer, subject, body))
        return not self.fail


PEERS = [
    {"name": "fm", "role": "orchestrator", "orch_kind": "fleet", "host": "local", "provider_task_id": None},
    {"name": "stuck-chat", "provider_task_id": THREAD},
    {"name": "alice", "provider_task_id": "alice-thread"},
]


class SweepBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.store = bridge.Store(Path(self.tmp.name) / "ledger")
        self.mail = FakeMail()
        self.wakes = []
        self.queued = {THREAD: set()}

    def row(self, mid, *, age_min=0.0, sender="codex:alice-thread", wake=None):
        self.store.create(sender, "codex:" + THREAD, "body", message_id=mid)
        self.store.event(mid, "queued", {"status": "queued"})
        with self.store.db() as db:
            db.execute("UPDATE messages SET created=? WHERE id=?", (time.time() - age_min * 60, mid))
        self.queued[THREAD].add(mid)
        if wake is not None:
            app_wake_sweep.record_wake(self.store, mid, wake)

    def sweep(self, now=None, **kw):
        def wake(thread):
            self.wakes.append(thread)
            return kw.get("result", {"status": "skipped", "reason": "app-not-running", "opened": False})
        alerter = app_wake_sweep.Alerter(lambda: PEERS, self.mail.send, lambda actor: "alice")
        return app_wake_sweep.sweep(self.store, now=now or time.time(), queued_ids=lambda t: self.queued.get(t),
                                    wake=wake, alerter=alerter, alert_after_minutes=10, receipts_dir=kw.get("receipts_dir"))

    ID1 = "11111111-1111-4111-8111-111111111111"
    ID2 = "22222222-2222-4222-8222-222222222222"



class SweepTests(SweepBase):
    def test_fresh_message_is_neither_retried_nor_alerted(self):
        self.row(self.ID1, age_min=0.5, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        out = self.sweep()
        self.assertEqual((1, 0, 0), (out["stuck"], out["retried"], out["alerted"]))
        self.assertEqual([], self.wakes)

    def test_retry_happens_at_most_once_per_message(self):
        self.row(self.ID1, age_min=2, wake={"status": "requested", "opened": True})
        opened = {"status": "requested", "reason": None, "opened": True}
        self.assertEqual(1, self.sweep(result=opened)["retried"])
        self.assertEqual(0, self.sweep(result=opened)["retried"])
        self.assertEqual(0, self.sweep(result=opened)["retried"])
        self.assertEqual([THREAD], self.wakes)
        self.assertEqual(2, app_wake_sweep.latest_app_wake(self.store, self.ID1)["count"])

    def test_waiting_for_the_app_retries_every_sweep_but_costs_no_wake(self):
        self.row(self.ID1, age_min=2, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.sweep()
        self.sweep()
        self.assertEqual(2, len(self.wakes))
        self.assertEqual(0, app_wake_sweep.latest_app_wake(self.store, self.ID1)["count"])

    def test_one_alert_per_message_to_sender_and_fleet_manager_only(self):
        self.row(self.ID1, age_min=11, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        out = self.sweep()
        self.assertEqual(1, out["alerted"])
        self.assertEqual({"alice", "fm"}, {peer for peer, _, _ in self.mail.sent})
        self.assertNotIn("stuck-chat", {peer for peer, _, _ in self.mail.sent})
        self.assertIn("not running", self.mail.sent[0][2])
        self.assertIn(self.ID1, self.mail.sent[0][2])
        self.sweep()
        self.sweep()
        self.assertEqual(2, len(self.mail.sent))  # no repeat

    def test_one_mail_lists_every_newly_stuck_item(self):
        for mid in (self.ID1, self.ID2):
            self.row(mid, age_min=11, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.sweep()
        self.assertEqual(2, len(self.mail.sent))
        for _, _, body in self.mail.sent:
            self.assertIn(self.ID1, body)
            self.assertIn(self.ID2, body)

    def test_switched_off_wake_does_not_retry_but_still_alerts(self):
        self.row(self.ID1, age_min=11, wake={"status": "skipped", "reason": "wake-disabled", "switched_off": True, "opened": False})
        out = self.sweep()
        self.assertEqual([], self.wakes)
        self.assertEqual(1, out["alerted"])

    def test_alert_that_nobody_received_is_retried_not_dropped(self):
        self.row(self.ID1, age_min=11, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.mail.fail = True
        self.assertEqual(0, self.sweep()["alerted"])
        self.mail.fail = False
        self.assertEqual(1, self.sweep()["alerted"])

    def test_alerts_are_never_swept_so_they_cannot_loop(self):
        self.row(self.ID1, age_min=11, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.sweep()
        # The alert went by mailbox: it created no ledger row and no receipt for the sweep to see.
        with self.store.db() as db:
            self.assertEqual(1, db.execute("SELECT COUNT(*) FROM messages").fetchone()[0])
        before = len(self.mail.sent)
        self.sweep()
        self.assertEqual(before, len(self.mail.sent))

    def test_rows_that_left_the_queue_or_have_no_app_wake_are_ignored(self):
        self.row(self.ID1, age_min=30)  # no app-wake event (a daemon-hosted chat)
        self.row(self.ID2, age_min=30, wake={"status": "requested", "opened": True})
        self.queued[THREAD].discard(self.ID2)  # the app ran it
        out = self.sweep()
        self.assertEqual(0, out["stuck"])
        self.assertEqual([], self.mail.sent)

    def test_unreadable_queue_is_counted_never_reported_stuck(self):
        self.row(self.ID1, age_min=30, wake={"status": "requested", "opened": True})
        self.queued = {}
        out = self.sweep()
        self.assertEqual((0, 1, 0), (out["stuck"], out["unchecked"], out["alerted"]))

    def test_mailbox_receipt_retry_alert_and_drain(self):
        rdir = Path(self.tmp.name) / "app-delivery"
        rdir.mkdir()
        path = rdir / "a1.json"
        now = time.time()
        path.write_text(json.dumps({"thread_id": THREAD, "attempt_id": "a1", "outcome": "queued", "app_queue": True,
                                    "queued_at": now - 700, "sender": "alice", "recipient": "stuck-chat",
                                    "wake": {"status": "skipped", "reason": "app-not-running"}, "wake_count": 0}))
        self.queued[THREAD] = {"a1"}
        out = self.sweep(receipts_dir=str(rdir))
        self.assertEqual((1, 1), (out["stuck"], out["alerted"]))
        self.assertEqual({"alice", "fm"}, {p for p, _, _ in self.mail.sent})
        self.assertIsNotNone(json.loads(path.read_text()).get("alerted_at"))
        self.assertEqual(0, self.sweep(receipts_dir=str(rdir))["alerted"])
        # a receipt the app has run is marked drained and never read again
        path.write_text(json.dumps({"thread_id": THREAD, "attempt_id": "a2", "outcome": "queued", "app_queue": True,
                                    "queued_at": now - 700}))
        self.queued[THREAD] = set()
        self.sweep(receipts_dir=str(rdir))
        self.assertTrue(json.loads(path.read_text())["drained"])

    def test_alert_to_a_fleet_manager_that_is_the_stuck_chat_is_skipped(self):
        peers = [{"name": "fm", "role": "orchestrator", "orch_kind": "fleet", "provider_task_id": THREAD}]
        alerter = app_wake_sweep.Alerter(lambda: peers, self.mail.send, lambda a: None)
        sent = alerter.alert([{"id": "x", "thread": THREAD, "recipient": "codex:" + THREAD, "age_minutes": 11, "why": "w"}])
        self.assertEqual(set(), sent)
        self.assertEqual([], self.mail.sent)

    def test_only_one_daemon_per_host_sweeps_each_minute(self):
        state = str(Path(self.tmp.name) / "sweep" / "state")
        self.assertTrue(app_wake_sweep.sweep_due(state, 1000.0))
        self.assertFalse(app_wake_sweep.sweep_due(state, 1030.0))
        self.assertTrue(app_wake_sweep.sweep_due(state, 1061.0))


class StatusFieldTests(SweepBase):
    def test_bridge_status_shows_app_host_wake_and_alerted_at(self):
        self.row(self.ID1, age_min=11, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.sweep()
        with patch.object(bridge, "queued_warn_minutes", return_value=10), \
                patch.object(bridge_codex, "queued_client_ids", return_value={self.ID1}), \
                patch.dict(os.environ, {"CCTRL_DATA_DIR": self.tmp.name}):
            out = bridge.stale_queued(self.store, "codex:alice-thread")
        item = out["still_queued"][0]
        self.assertEqual("app", item["app_host"])
        self.assertEqual({"status": "skipped", "reason": "app-not-running", "count": 0}, item["wake"])
        self.assertIsNotNone(item["alerted_at"])


LAUNCHED = {"status": "app-launched-by-wake", "reason": "launched", "detail": "d", "opened": True}


class LaunchAlertTests(SweepBase):
    """F1: a wake that started the app alerts at once on every path, once per message."""

    def launch_mails(self):
        return [m for m in self.mail.sent if m[1] == app_wake_sweep.LAUNCH_SUBJECT]

    def test_sweep_retry_that_launches_the_app_alerts_at_once_and_only_once(self):
        self.row(self.ID1, age_min=2, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.sweep(result=LAUNCHED)  # 2 min old: far below the 10 min stuck threshold
        self.assertEqual({"alice", "fm"}, {p for p, _, _ in self.launch_mails()})
        self.assertNotIn("stuck-chat", {p for p, _, _ in self.launch_mails()})
        self.assertTrue(self.store.has_event(self.ID1, "app-launched-alert"))
        self.sweep(result=LAUNCHED)
        self.sweep(result=LAUNCHED)
        self.assertEqual(2, len(self.launch_mails()))

    def test_nobody_told_means_the_launch_alert_is_retried(self):
        self.row(self.ID1, age_min=2, wake={"status": "skipped", "reason": "app-not-running", "opened": False})
        self.mail.fail = True
        self.sweep(result=LAUNCHED)
        self.assertFalse(self.store.has_event(self.ID1, "app-launched-alert"))
        self.mail.fail = False
        self.sweep(result=LAUNCHED)
        self.assertTrue(self.store.has_event(self.ID1, "app-launched-alert"))

    def receipt(self, **extra):
        rdir = Path(self.tmp.name) / "app-delivery"
        rdir.mkdir(exist_ok=True)
        path = rdir / "a1.json"
        path.write_text(json.dumps({"thread_id": THREAD, "attempt_id": "a1", "outcome": "queued", "app_queue": True,
                                    "queued_at": time.time() - 120, "sender": "alice", "recipient": "stuck-chat",
                                    "wake": {"status": "skipped", "reason": "app-not-running"}, "wake_count": 0, **extra}))
        self.queued[THREAD] = {"a1"}
        return rdir, path

    def test_sweep_retry_of_a_mailbox_receipt_alerts_once(self):
        rdir, path = self.receipt()
        self.sweep(result=LAUNCHED, receipts_dir=str(rdir))
        self.assertEqual({"alice", "fm"}, {p for p, _, _ in self.launch_mails()})
        self.assertTrue(json.loads(path.read_text())["launch_alerted_at"])
        self.sweep(result=LAUNCHED, receipts_dir=str(rdir))
        self.assertEqual(2, len(self.launch_mails()))

    def test_mailbox_wake_command_alerts_at_once_and_only_once(self):
        import native_bridge
        _, path = self.receipt()
        peers = lambda: PEERS
        with patch.object(app_host, "wake_on_send_enabled", return_value=True), \
                patch.object(app_host, "wake_app", return_value=dict(LAUNCHED)), \
                patch.object(native_bridge, "peers_json", peers), \
                patch.object(native_bridge, "mailbox_alert", self.mail.send), \
                patch.object(native_bridge, "peer_for_actor", lambda a: None), \
                patch("builtins.print"):
            app_host.main(["wake", THREAD, "--receipt", str(path), "--sender", "alice", "--recipient", "stuck-chat"])
            app_host.main(["wake", THREAD, "--receipt", str(path), "--sender", "alice", "--recipient", "stuck-chat"])
        self.assertEqual({"alice", "fm"}, {p for p, _, _ in self.launch_mails()})
        self.assertEqual(2, len(self.launch_mails()))

    def test_mailbox_wake_that_did_not_launch_the_app_sends_no_alert(self):
        import native_bridge
        _, path = self.receipt()
        with patch.object(app_host, "wake_on_send_enabled", return_value=True), \
                patch.object(app_host, "wake_app", return_value={"status": "requested", "opened": True}), \
                patch.object(native_bridge, "peers_json", lambda: PEERS), \
                patch.object(native_bridge, "mailbox_alert", self.mail.send), \
                patch("builtins.print"):
            app_host.main(["wake", THREAD, "--receipt", str(path), "--sender", "alice"])
        self.assertEqual([], self.mail.sent)


class DaemonRecordingTests(SweepBase):
    """F2: Daemon.deliver_codex records the wake and sends the launch alert."""

    def daemon(self):
        d = bridge.Daemon.__new__(bridge.Daemon)
        d.store, d.who = self.store, "codex:alice-thread"
        return d

    def deliver(self, wake):
        mid = self.ID1
        self.store.create("codex:alice-thread", "codex:" + THREAD, "body", message_id=mid)
        result = {"status": "queued", "app_wake": True, "wake": wake}
        with patch("bridge_codex.send_and_wake", return_value=result), \
                patch.object(bridge, "peers_json", lambda: PEERS), \
                patch.object(bridge, "mailbox_alert", self.mail.send), \
                patch.object(bridge, "peer_for_actor", lambda a: "alice"):
            self.daemon().deliver_codex(THREAD, "text", mid)
            self.daemon().deliver_codex(THREAD, "text", mid)
        return mid

    def test_wake_is_recorded_so_the_sweep_can_see_the_message(self):
        mid = self.deliver({"status": "skipped", "reason": "app-not-running", "opened": False})
        self.assertEqual("app-not-running", app_wake_sweep.latest_app_wake(self.store, mid)["reason"])
        self.assertEqual([], self.mail.sent)

    def test_launch_by_the_wake_alerts_sender_and_fleet_manager_once(self):
        mid = self.deliver(dict(LAUNCHED))
        self.assertEqual({"alice", "fm"}, {p for p, _, _ in self.mail.sent})
        self.assertEqual(2, len(self.mail.sent))
        self.assertTrue(self.store.has_event(mid, "app-launched-alert"))

    def test_chats_the_daemon_hosts_record_nothing(self):
        mid = self.ID1
        self.store.create("codex:alice-thread", "codex:" + THREAD, "body", message_id=mid)
        with patch("bridge_codex.send_and_wake", return_value={"status": "queued", "wake": {"status": "woken"}}):
            self.daemon().deliver_codex(THREAD, "text", mid)
        self.assertFalse(self.store.has_event(mid, "app-wake"))


if __name__ == "__main__":
    unittest.main()
