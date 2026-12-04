"""Plan 123 P1: the inverted daemon-resume gate and the app-hosted ownership check.

Only a chat whose cctrl record says `app_host: daemon` may be resumed on the
daemon. Everything runs against fakes in temp dirs: no live Codex app, daemon,
tmux, `lsof` or `open`.
"""
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import no_real_tmux  # noqa: F401

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
sys.path.insert(0, str(ROOT / "tests"))
import app_host
import bridge_codex
import codex_peer_delivery
from test_codex_wake import FakeServer, THREAD

HOST_ID = "0123456789abcdef0123456789abcdef"
BUNDLE = "/Fake/Desk.app/"


def write_record(sessions, thread_id, **fields):
    record = {"schema_version": 2, "provider": "codex", "provider_task_id": thread_id, "origin": "cctrl",
              "host_id": HOST_ID, "control_owner": "app", "execution_runtime": "app-server",
              "lifecycle_state": "active", "cwd": "/tmp", "last_observed_at": "2026-12-04T00:00:00Z",
              "registered_by_cctrl": True, "launched_by_cctrl": True}
    record.update(fields)
    digest = hashlib.sha256(f"codex\0{HOST_ID}\0{thread_id}".encode()).hexdigest()
    path = Path(sessions) / f"task-{digest}.json"
    path.write_text(json.dumps(record))
    return path


class RegistryBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = Path(self.tmp.name)
        self.sessions = base / "sessions"
        self.sessions.mkdir()
        self.host_file = base / "host-id"
        self.host_file.write_text(HOST_ID + "\n")
        env = patch.dict(os.environ, {"CCTRL_SESSION_METADATA_DIR": str(self.sessions),
                                      "CCTRL_HOST_ID_FILE": str(self.host_file),
                                      "CCTRL_CODEX_APP_BUNDLE": BUNDLE})
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(self.tmp.cleanup)


class RegistryReadTests(RegistryBase):
    def test_values(self):
        write_record(self.sessions, "t-daemon", app_host="daemon")
        write_record(self.sessions, "t-desktop", app_host="desktop")
        write_record(self.sessions, "t-unset")
        write_record(self.sessions, "t-bad", app_host="elsewhere")
        self.assertEqual("daemon", app_host.read_app_host("t-daemon")[0])
        self.assertEqual("desktop", app_host.read_app_host("t-desktop")[0])
        self.assertEqual("unset", app_host.read_app_host("t-unset")[0])
        self.assertEqual("unknown", app_host.read_app_host("t-bad")[0])
        self.assertEqual("none", app_host.read_app_host("t-missing")[0])

    def test_only_daemon_may_resume(self):
        write_record(self.sessions, "t-daemon", app_host="daemon")
        write_record(self.sessions, "t-desktop", app_host="desktop")
        write_record(self.sessions, "t-unset")
        results = {t: app_host.daemon_resume_allowed(t)[0]
                   for t in ("t-daemon", "t-desktop", "t-unset", "t-missing", "bad id!")}
        self.assertEqual({"t-daemon": True, "t-desktop": False, "t-unset": False,
                          "t-missing": False, "bad id!": False}, results)

    def test_unreadable_state_fails_closed(self):
        path = write_record(self.sessions, "t-a", app_host="daemon")
        path.write_text("{not json")
        self.assertFalse(app_host.daemon_resume_allowed("t-a")[0])
        write_record(self.sessions, "t-b", app_host="daemon", provider_task_id="other")
        self.assertFalse(app_host.daemon_resume_allowed("t-b")[0])
        write_record(self.sessions, "t-c", app_host="daemon")
        self.host_file.write_text("not a host id")
        self.assertFalse(app_host.daemon_resume_allowed("t-c")[0])
        self.host_file.unlink()
        self.assertFalse(app_host.daemon_resume_allowed("t-c")[0])

    def test_reasons_are_plain_language(self):
        write_record(self.sessions, "t-desktop", app_host="desktop")
        self.assertIn("never resumed on the daemon", app_host.daemon_resume_allowed("t-desktop")[1])
        self.assertIn("never resumed on the daemon", app_host.daemon_resume_allowed("t-missing")[1])


class BridgeGateTests(RegistryBase):
    """send_and_wake and wake never send thread/resume unless the record says daemon."""

    def setUp(self):
        super().setUp()
        self.codex_home = Path(self.tmp.name) / "codex"
        (self.codex_home / "thread-writer-locks").mkdir(parents=True)
        (self.codex_home / "sessions/2026/11/26").mkdir(parents=True)
        # Archived-ness must be knowable so the registry is the only thing that decides.
        import sqlite3
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)")
        con.execute("INSERT INTO threads (id, archived) VALUES (?, 0)", (THREAD,))
        con.commit()
        con.close()
        self.server = FakeServer(str(self.codex_home), status="notLoaded", source="appServer")

    def send(self):
        self.app_wakes = []

        def fake_wake(thread_id, **kwargs):
            self.app_wakes.append(thread_id)
            return {"status": "skipped", "reason": "app-not-running", "opened": False}
        return bridge_codex.send_and_wake(THREAD, "hello", "mid-1", client=self.server,
                                          codex_home=str(self.codex_home), app_wake=fake_wake)

    def assert_not_resumed(self, result):
        # Plan 123 P1b: never resumed on the daemon; the app wake (a fake here) is the only follow-up.
        self.assertEqual("queued", result["status"])
        self.assertNotIn("thread/resume", self.server.methods())
        self.assertNotIn("turn/start", self.server.methods())
        self.assertEqual([THREAD], self.app_wakes)
        self.assertEqual("skipped", result["wake"]["status"])
        self.assertIn("not reopened", result["note"])

    def test_daemon_record_is_woken(self):
        write_record(self.sessions, THREAD, app_host="daemon")
        result = self.send()
        self.assertEqual("woken", result["wake"]["status"])
        self.assertIn("thread/resume", self.server.methods())

    def test_app_closed_desktop_record_is_never_resumed(self):
        # The desktop app quit: no lock, notLoaded, source appServer, unarchived.
        write_record(self.sessions, THREAD, app_host="desktop")
        self.assert_not_resumed(self.send())

    def test_record_without_the_field_is_never_resumed(self):
        write_record(self.sessions, THREAD)
        self.assert_not_resumed(self.send())

    def test_chat_without_a_record_is_never_resumed(self):
        self.assert_not_resumed(self.send())

    def test_unreadable_registry_is_never_resumed(self):
        write_record(self.sessions, THREAD, app_host="daemon").write_text("{broken")
        self.assert_not_resumed(self.send())

    def test_wake_itself_rechecks_the_registry(self):
        # A stale caller that skipped wake_candidate still cannot resume.
        write_record(self.sessions, THREAD, app_host="desktop")
        result = bridge_codex.wake(THREAD, client=self.server, codex_home=str(self.codex_home))
        self.assertEqual("skipped", result["status"])
        self.assertNotIn("thread/resume", self.server.methods())

    def test_wake_gate_closes_between_probe_and_resume(self):
        write_record(self.sessions, THREAD, app_host="daemon")
        real = app_host.daemon_resume_allowed
        calls = []

        def flip(thread_id, **kw):
            calls.append(thread_id)
            return (True, "ok") if len(calls) == 1 else (False, "app-hosted chat: never resumed on the daemon")
        with patch.object(app_host, "daemon_resume_allowed", flip):
            result = bridge_codex.wake(THREAD, client=self.server, codex_home=str(self.codex_home))
        self.assertEqual("skipped", result["status"])
        self.assertNotIn("thread/resume", self.server.methods())
        self.assertIs(real, app_host.daemon_resume_allowed)


class FakeDelivery:
    def __init__(self, kind="notLoaded"):
        self.thread = {"id": "thread-a", "cwd": "/tmp/project", "status": {"type": kind}, "turns": []}
        self.calls = []
        self.pid = 4242
        self.daemon_version = {"pid": 100}

    def thread_read(self, *a, **k):
        return {"thread": self.thread}

    def request(self, method, params):
        self.calls.append(method)
        if method == "thread/loaded/list":
            return {"data": []}
        if method == "thread/queue/add":
            return {"queuedSubmission": {"id": "q-1", "clientUserMessageId": params["clientUserMessageId"],
                                         "input": params["input"]}}
        self.thread["status"] = {"type": "idle"}
        return {"thread": self.thread}

    def turn_start(self, thread_id, inputs, **opts):
        self.calls.append("turn/start")
        return {"turn": {"id": "turn"}}


class DeliveryGateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.receipt = str(Path(self.tmp.name) / "r.json")
        self.codex_home = Path(self.tmp.name) / "codex"
        (self.codex_home / "thread-writer-locks").mkdir(parents=True)

    def run_delivery(self, client, **kw):
        params = dict(thread_id="thread-a", cwd="/tmp/project", body="b", attempt_id="att",
                      receipt_file=self.receipt, app_owned=True)
        params.update(kw)
        return codex_peer_delivery.deliver(client, **params)

    def test_only_daemon_records_resume_a_not_loaded_chat(self):
        for host in (None, "unset", "none", "unknown", "desktop"):
            client = FakeDelivery("notLoaded")
            Path(self.receipt).unlink(missing_ok=True)
            result = self.run_delivery(client, app_host=host)
            # Plan 123 P1b: queued in the chat's own queue, never resumed or turn-started on the daemon.
            self.assertEqual("queued-app", result["status"], host)
            self.assertEqual(["thread/queue/add"], client.calls, host)
            self.assertEqual("queued", json.loads(Path(self.receipt).read_text())["outcome"], host)
        Path(self.receipt).unlink(missing_ok=True)
        client = FakeDelivery("notLoaded")
        self.assertEqual("accepted", self.run_delivery(client, app_host="daemon")["status"])
        self.assertEqual(["thread/resume", "turn/start"], client.calls)

    def test_app_hosted_idle_chat_never_gets_a_turn_start(self):
        client = FakeDelivery("idle")
        result = self.run_delivery(client, app_host="desktop")
        self.assertEqual("deferred", result["status"])
        self.assertIn("stays queued", result["reason"])
        self.assertEqual([], client.calls)

    def test_idle_chat_not_tagged_daemon_never_gets_a_turn(self):
        for host in (None, "unset", "none", "unknown", "desktop"):
            client = FakeDelivery("idle")
            Path(self.receipt).unlink(missing_ok=True)
            result = self.run_delivery(client, app_host=host)
            self.assertEqual("deferred", result["status"], host)
            self.assertEqual([], client.calls, host)
            self.assertFalse(Path(self.receipt).exists(), host)
        client = FakeDelivery("idle")
        self.assertEqual("accepted", self.run_delivery(client, app_host="daemon")["status"])
        self.assertIn("turn/start", client.calls)

    def test_deferred_messages_are_plain_language(self):
        result = self.run_delivery(FakeDelivery("notLoaded"), app_host="unset", dry_run=True)
        self.assertEqual("deferred", result["status"])
        result = self.run_delivery(FakeDelivery("notLoaded"), app_host="unset")
        self.assertIn("queued in the desktop app chat", result["reason"])


APP_MAIN = BUNDLE + "Contents/MacOS/ChatGPT"
APP_SERVER = BUNDLE + "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex -c features.x=true app-server"
APP_PID = 100


def lsof_runner(holders, commands, parents=None, app_running=True):
    """A fake lsof/ps: holders are PIDs, commands maps pid -> command line.

    parents maps pid -> parent pid (None = unreadable). The default tree is the app
    main process (PID 100) with every holder a child of it; pass parents to change that.
    """
    def run(command):
        if command[0] == "ps" and "-U" in command:
            line = f" {APP_PID} {APP_MAIN} --flag\n" if app_running else ""
            return SimpleNamespace(returncode=0, stdout=line)
        if command[0] == "ps" and "ppid=" in command:
            pid = int(command[-1])
            if pid == APP_PID:
                return SimpleNamespace(returncode=0, stdout="1\n")
            if parents is None:
                return SimpleNamespace(returncode=0, stdout=f"{APP_PID}\n")
            parent = parents.get(pid)
            return SimpleNamespace(returncode=1 if parent is None else 0, stdout="" if parent is None else f"{parent}\n")
        if command[0] == "lsof":
            if holders is None:
                raise OSError("lsof missing")
            out = "".join(f"p{pid}\n" for pid in holders)
            return SimpleNamespace(returncode=0 if holders else 1, stdout=out)
        if command[0] == "ps":
            pid = int(command[-1])
            return SimpleNamespace(returncode=0 if pid in commands else 1, stdout=commands.get(pid, "") + "\n")
        raise AssertionError(command)
    return run


class OwnershipCheckTests(unittest.TestCase):
    """The app-hosted branch of the verify-only check (what _peer_app_owned_verify runs)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.codex_home = Path(self.tmp.name) / "codex"
        self.locks = self.codex_home / "thread-writer-locks"
        self.locks.mkdir(parents=True)
        self.lock = self.locks / "thread-a.lock"

    def verify(self, host, runner=None, client=None):
        return codex_peer_delivery.deliver(
            client or FakeDelivery("notLoaded"), thread_id="thread-a", cwd="/tmp/project", body="",
            attempt_id="verify", receipt_file=None, app_owned=True, verify_only=True,
            codex_home=str(self.codex_home), app_host=host, lock_runner=runner)

    def test_app_holds_the_lock_passes_without_loading_it(self):
        self.lock.write_text("")
        client = FakeDelivery("notLoaded")
        run = lsof_runner([777], {777: APP_SERVER})
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            self.assertEqual("verified", self.verify("desktop", run, client)["status"])
        self.assertEqual([], client.calls)

    def test_no_lock_passes_when_the_app_is_closed(self):
        client = FakeDelivery("notLoaded")
        self.assertEqual("verified", self.verify("desktop", None, client)["status"])
        self.assertEqual([], client.calls)

    def test_cli_holder_fails(self):
        self.lock.write_text("")
        run = lsof_runner([555], {555: "/usr/local/bin/codex resume thread-a"})
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            result = self.verify("desktop", run)
        self.assertEqual("failed", result["status"])
        self.assertIn("not the desktop app", result["reason"])

    def test_bundled_cli_inside_the_app_is_not_the_app(self):
        self.lock.write_text("")
        # Same binary the app runs, started from a terminal: parents are a shell, then launchd.
        cli = BUNDLE + "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex resume thread-a"
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            result = self.verify("desktop", lsof_runner([777], {777: cli}, parents={777: 500, 500: 1}))
        self.assertEqual("failed", result["status"])
        self.assertIn("not the desktop app", result["reason"])

    def test_real_app_server_with_the_app_as_ancestor_is_the_app(self):
        self.lock.write_text("")
        # app main (100) -> helper (300) -> app-server (777)
        run = lsof_runner([777], {777: APP_SERVER}, parents={777: 300, 300: APP_PID})
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            self.assertEqual("verified", self.verify("desktop", run)["status"])

    def test_app_server_path_without_an_app_ancestor_is_other(self):
        self.lock.write_text("")
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            result = self.verify("desktop", lsof_runner([777], {777: APP_SERVER}, parents={777: 500, 500: 1}))
            self.assertEqual("failed", result["status"])
            self.assertIn("not the desktop app", result["reason"])
            # the app is not running at all: nothing to be a child of
            gone = self.verify("desktop", lsof_runner([777], {777: APP_SERVER}, parents={777: 1}, app_running=False))
            self.assertEqual("failed", gone["status"])

    def test_unreadable_parent_chain_is_unknown_never_app(self):
        self.lock.write_text("")
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            for parents in ({}, {777: 300}):  # first link unreadable; second link unreadable
                result = self.verify("desktop", lsof_runner([777], {777: APP_SERVER}, parents=parents))
                self.assertEqual("failed", result["status"], parents)
        got = app_host.classify_lock_holder(str(self.lock), app_bundle=BUNDLE,
                                            run=lsof_runner([777], {777: APP_SERVER}, parents={}))
        self.assertEqual("unknown", got["status"])

    def test_ancestry_walk_is_bounded(self):
        self.lock.write_text("")
        deep = {n: n + 1 for n in range(1000, 1030)}  # never reaches the app or PID 1
        got = app_host.classify_lock_holder(str(self.lock), app_bundle=BUNDLE,
                                            run=lsof_runner([1000], {1000: APP_SERVER}, parents=deep))
        self.assertEqual("other", got["status"])

    def test_holder_pid_equal_to_daemon_pid_fails_even_inside_the_bundle(self):
        self.lock.write_text("")
        client = FakeDelivery("notLoaded")
        client.daemon_version = {"pid": 777}
        run = lsof_runner([777], {777: APP_SERVER})
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            result = self.verify("desktop", run, client)
        self.assertEqual("failed", result["status"])
        self.assertIn("daemon", result["reason"])

    def test_holder_is_a_cctrl_connection_fails(self):
        self.lock.write_text("")
        client = FakeDelivery("notLoaded")
        client.pid = 777
        run = lsof_runner([777], {777: BUNDLE + "x"})
        with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
            self.assertEqual("failed", self.verify("desktop", run, client)["status"])

    def test_lsof_missing_fails_closed_but_a_clean_empty_run_is_free(self):
        self.lock.write_text("")
        self.assertEqual("failed", self.verify("desktop", lsof_runner(None, {}))["status"])
        self.assertEqual("verified", self.verify("desktop", lsof_runner([], {}))["status"])

    def test_every_chat_not_tagged_daemon_takes_the_app_lock_branch(self):
        # unset (record without the field), none (no record), unknown and desktop all count as
        # the app's to hold: the app holding the lock passes, no lock passes, a CLI holder fails.
        app = lsof_runner([777], {777: APP_SERVER})
        cli = lsof_runner([555], {555: "/usr/local/bin/codex resume thread-a"})
        for host in ("unset", "none", "desktop", "unknown", None):
            self.lock.write_text("")
            with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
                client = FakeDelivery("notLoaded")
                self.assertEqual("verified", self.verify(host, app, client)["status"], host)
                self.assertEqual([], client.calls, host)
                failed = self.verify(host, cli)
                self.assertEqual("failed", failed["status"], host)
                self.assertIn("not the desktop app", failed["reason"], host)
            self.lock.unlink()
            self.assertEqual("verified", self.verify(host, None)["status"], host)

    def test_delivery_to_an_app_held_untagged_chat_queues_it(self):
        app = lsof_runner([777], {777: APP_SERVER})
        for host in ("unset", "none", "desktop"):
            self.lock.write_text("")
            receipt = Path(self.tmp.name) / (host + ".json")
            client = FakeDelivery("notLoaded")
            with patch.dict(os.environ, {"CCTRL_CODEX_APP_BUNDLE": BUNDLE}):
                result = codex_peer_delivery.deliver(
                    client, thread_id="thread-a", cwd="/tmp/project", body="b", attempt_id="att-" + host,
                    receipt_file=str(receipt), app_owned=True, codex_home=str(self.codex_home),
                    app_host=host, lock_runner=app)
            self.assertEqual("queued-app", result["status"], host)
            self.assertEqual(["thread/queue/add"], client.calls, host)

    def deliver_with(self, host, run):
        client = FakeDelivery("notLoaded")
        result = codex_peer_delivery.deliver(
            client, thread_id="thread-a", cwd="/tmp/project", body="b", attempt_id="att-" + host,
            receipt_file=str(Path(self.tmp.name) / (host + ".json")), app_owned=True,
            codex_home=str(self.codex_home), app_host=host, lock_runner=run)
        return result, client

    def test_unheld_lock_file_is_free_and_the_message_is_queued(self):
        # Lock files stay on disk after the holder exits. lsof ran cleanly (exit 1, no output): free.
        self.lock.write_text("")
        clean = lambda command: SimpleNamespace(returncode=1, stdout="", stderr="")
        for host in ("unset", "none", "desktop"):
            result, client = self.deliver_with(host, clean)
            self.assertEqual("queued-app", result["status"], host)
            self.assertEqual(["thread/queue/add"], client.calls, host)
        self.assertEqual("verified", self.verify("desktop", clean)["status"])

    def test_lsof_errors_stay_unknown_and_delivery_fails(self):
        self.lock.write_text("")
        broken = {
            "exit 1 with stderr": lambda c: SimpleNamespace(returncode=1, stdout="", stderr="lsof: WARNING: can't stat()"),
            "exit 2": lambda c: SimpleNamespace(returncode=2, stdout="", stderr=""),
            "exit 1 with unparsable output": lambda c: SimpleNamespace(returncode=1, stdout="garbage\n", stderr=""),
            "lsof missing": lambda c: (_ for _ in ()).throw(OSError("no lsof")),
        }
        for name, run in broken.items():
            self.assertEqual("unknown", app_host.classify_lock_holder(str(self.lock), run=run)["status"], name)
            result, client = self.deliver_with("desktop", run)
            self.assertEqual("failed", result["status"], name)
            self.assertEqual([], client.calls, name)

    def test_daemon_records_keep_the_daemon_loaded_check(self):
        self.lock.write_text("")
        run = lsof_runner([777], {777: BUNDLE + "x"})
        result = self.verify("daemon", run, FakeDelivery("notLoaded"))
        self.assertEqual("failed", result["status"])
        self.assertIn("not loaded by connected desktop server", result["reason"])


class ClassifyTests(unittest.TestCase):
    def test_statuses(self):
        with tempfile.TemporaryDirectory() as tmp:
            lock = os.path.join(tmp, "t.lock")
            self.assertEqual("none", app_host.classify_lock_holder(lock)["status"])
            Path(lock).write_text("")
            run = lsof_runner([9, 10], {9: BUNDLE + "a", 10: BUNDLE + "b"})
            self.assertEqual("app", app_host.classify_lock_holder(lock, app_bundle=BUNDLE, run=run)["status"])
            run = lsof_runner([9, 10], {9: BUNDLE + "a", 10: "/usr/bin/codex"})
            self.assertEqual("other", app_host.classify_lock_holder(lock, app_bundle=BUNDLE, run=run)["status"])
            run = lsof_runner([], {})
            self.assertEqual("none", app_host.classify_lock_holder(lock, app_bundle=BUNDLE, run=run)["status"])
            run = lsof_runner([9], {})
            self.assertEqual("unknown", app_host.classify_lock_holder(lock, app_bundle=BUNDLE, run=run)["status"])
            # A path that merely starts with the bundle name is not inside it.
            run = lsof_runner([9], {9: "/Fake/Desk.app.evil/codex"})
            self.assertEqual("other", app_host.classify_lock_holder(lock, app_bundle=BUNDLE, run=run)["status"])


class ShellCallerTests(unittest.TestCase):
    """_peer_app_owned_verify with an app_host record, through all four callers."""

    def run_shell(self, code, host):
        with tempfile.TemporaryDirectory(prefix="cctrl-app-host-") as scratch:
            sessions = scratch + "/sessions"
            os.makedirs(sessions)
            env = dict(os.environ, CCTRL_NO_MAIN="1", CCTRL_DATA_DIR=scratch,
                       CCTRL_SESSION_METADATA_DIR=sessions, TEST_HOST=host, TEST_SCRATCH=scratch)
            for key in ("TMUX", "CODEX_THREAD_ID", "CODEX_SESSION_ID", "CCTRL_PEER"):
                env.pop(key, None)
            prelude = '''
source "$1"; SCRIPT_DIR="$2"
host_id="$(_cctrl_host_id)"
rec="$(_task_record_file codex "$host_id" thread-a)"
if [[ "$TEST_HOST" == absent ]]; then extra='{}'; else extra="$(jq -n --arg h "$TEST_HOST" '{app_host:$h}')"; fi
jq -n --arg id thread-a --arg host "$host_id" --argjson extra "$extra" '
  {schema_version:2,provider:"codex",provider_task_id:$id,origin:"cctrl",host_id:$host,
   control_owner:"app",execution_runtime:"app-server",lifecycle_state:"active",cwd:"/tmp",
   last_observed_at:"2026-12-04T00:00:00Z",registered_by_cctrl:true,launched_by_cctrl:true} + $extra' > "$rec"
# Fake helper: succeeds for a verify only when told app_host is the desktop and the
# fake holder is the app or nobody. The real helper is covered by OwnershipCheckTests.
python3() {
    case "$*" in
        *codex_peer_delivery.py*) ;;
        *) command python3 "$@"; return ;;
    esac
    printf '%s\\n' "$*" >> "$TEST_SCRATCH/helper-args"
    case "$*" in
        *--verify-only*) [[ "${HOLDER:-app}" != cli ]] ;;
        *) printf '%s' '{"status":"deferred","reason":"app-hosted"}' ;;
    esac
}
'''
            result = subprocess.run(["bash", "-c", prelude + code, "test", str(ROOT / "cctrl"), str(ROOT)],
                                    env=env, text=True, capture_output=True)
            path = Path(scratch) / "helper-args"
            return result, (path.read_text() if path.exists() else "")

    def helper_args(self, args):
        return args

    def all_callers(self, expect_ok):
        ok = "" if expect_ok else "! "
        return f'''
{ok}_peer_app_owned_verify thread-a /tmp
p='{{"name":"a","provider_task_id":"thread-a","dir":"/tmp","capabilities":["mailbox","app-server"]}}'
CODEX_THREAD_ID=thread-a; unset CODEX_SESSION_ID
if [[ "{'ok' if expect_ok else 'no'}" == ok ]]; then
    _peer_sender_binding_mismatch a "$p" '' false false || exit 21
    [[ "$(_peer_reachability_class "$p")" == live ]] || exit 22
    _peer_derived_json() {{ printf '%s' '{{"peers":[],"skipped":false}}'; }}
    _peer_cmd_register a --thread-id thread-a --dir /tmp --agent codex >/dev/null || exit 23
    _peer_init
    _mailbox_rewrite_json_locked() {{ printf '%s' "$1" > "$MESSAGES_FILE"; }}
    PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false
    m='[{{"id":"m","to":"a","from":"user","status":"queued","created_at":"2026-01-01T00:00:00Z"}}]'
    out="$(_peer_app_deliver_locked "$p" "$m" body '' || true)"
    jq -e '.status=="deferred"' <<< "$out" >/dev/null || {{ echo "$out" >&2; exit 24; }}
else
    if _peer_sender_binding_mismatch a "$p" '' false false; then exit 31; fi
    [[ "$(_peer_reachability_class "$p")" == unreachable ]] || exit 32
    _peer_derived_json() {{ printf '%s' '{{"peers":[],"skipped":false}}'; }}
    if _peer_cmd_register a --thread-id thread-a --dir /tmp --agent codex >/dev/null 2>&1; then exit 33; fi
    _peer_init
    PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false
    out="$(_peer_app_deliver_locked "$p" '[]' body '' || true)"
    jq -e '.status=="failed" and .reason=="app-ownership-unverified"' <<< "$out" >/dev/null || {{ echo "$out" >&2; exit 34; }}
fi
'''

    def test_desktop_record_passes_all_four_callers_with_app_or_no_holder(self):
        result, args = self.run_shell(self.all_callers(True), "desktop")
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)
        calls = args.splitlines()
        verifies = [c for c in calls if "--verify-only" in c]
        self.assertGreaterEqual(len(verifies), 4)
        self.assertTrue(all("--app-host desktop" in c for c in verifies), calls)

    def test_cli_holder_fails_all_four_callers(self):
        code = "HOLDER=cli\n" + self.all_callers(False)
        result, _ = self.run_shell(code, "desktop")
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)

    def test_delivery_passes_the_registry_value_to_the_helper(self):
        for host, expect in (("daemon", "daemon"), ("desktop", "desktop"), ("absent", "unset"), ("bogus", "unknown")):
            code = '''
_peer_init
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp"}'
m='[{"id":"m","to":"a","status":"queued"}]'
_peer_app_deliver_locked "$p" "$m" body '' >/dev/null || true
'''
            result, args = self.run_shell(code, host)
            self.assertEqual(0, result.returncode, result.stderr)
            delivery = [c for c in args.splitlines() if "--body-file" in c]
            self.assertEqual(1, len(delivery), (host, delivery))
            self.assertIn(f"--app-host {expect}", delivery[0])

    def test_missing_record_passes_unknown(self):
        code = '''
rm -f "$rec"
[[ "$(_peer_app_host_for_thread thread-a)" == unknown ]]
[[ "$(_peer_app_host_for_thread thread-zzz)" == unknown ]]
'''
        result, _ = self.run_shell(code, "daemon")
        self.assertEqual(0, result.returncode, result.stderr)

    def test_new_app_owned_launch_records_app_host_daemon(self):
        code = '''
_task_register_app_owned_launch thread-new /tmp || exit 41
rec="$(_task_record_file codex "$host_id" thread-new)"
jq -e '.app_host=="daemon" and .control_owner=="app" and .origin=="cctrl"' "$rec" >/dev/null || exit 42
[[ "$(_peer_app_host_of_record "$rec")" == daemon ]]
'''
        result, _ = self.run_shell(code, "absent")
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)


if __name__ == "__main__":
    unittest.main()
