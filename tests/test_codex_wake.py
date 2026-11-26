"""Wake on send: a queued message to an idle, daemon-owned Codex app thread is woken; nothing else is.

Everything runs against a fake app server in temp HOME / CODEX_HOME directories.
No real Codex process, daemon, queue or bridge is touched.
"""
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import no_real_tmux  # noqa: F401

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
import bridge_codex
import native_bridge as bridge
from codex_app_server import AdapterError, EXIT_SERVER_ERROR

THREAD = "thread-recipient"


class FakeServer:
    """Scripted app server: thread/read, thread/resume, thread/queue/add and thread/queue/list."""

    def __init__(self, codex_home, status="notLoaded", source="vscode", archived=False,
                 resume_error=None, queue_ids=()):
        self.runtime_facts = {"codexHome": codex_home}
        self.status, self.source, self.archived = status, source, archived
        self.resume_error = resume_error
        self.queue_ids = list(queue_ids)
        self.calls = []

    def methods(self):
        return [m for m, _ in self.calls]

    def request(self, method, params):
        self.calls.append((method, params))
        if method == "thread/read":
            status = {"type": self.status}
            thread = {"id": params["threadId"], "status": status, "source": self.source}
            if self.archived:
                thread["archived"] = True
            return {"thread": thread}
        if method == "thread/resume":
            if self.resume_error:
                raise self.resume_error
            self.status = "idle"
            return {"thread": {"id": params["threadId"]}}
        if method == "thread/queue/add":
            return {"queuedSubmission": {"id": "q-1", "clientUserMessageId": params["clientUserMessageId"],
                                         "input": params["input"]}}
        if method == "thread/queue/list":
            return {"data": [{"id": f"q-{i}", "clientUserMessageId": c} for i, c in enumerate(self.queue_ids)],
                    "nextCursor": None}
        raise AssertionError("unexpected call: " + method)


class WakeBase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name) / "home"
        self.codex_home = Path(self.temp.name) / "codex"
        (self.codex_home / "thread-writer-locks").mkdir(parents=True)
        self.home.mkdir()
        env = patch.dict(os.environ, {"HOME": str(self.home), "CODEX_HOME": str(self.codex_home),
                                      "CCTRL_USER_CONFIG": str(self.home / "user.json"),
                                      "CCTRL_CONFIG_LOCAL": str(self.home / "local.json")})
        env.start()
        self.addCleanup(env.stop)
        self.store = bridge.Store(Path(self.temp.name) / "ledger")
        self.daemon = bridge.Daemon.__new__(bridge.Daemon)
        self.daemon.store, self.daemon.who = self.store, "codex:sender"

    def tearDown(self):
        self.temp.cleanup()

    def server(self, **kw):
        server = FakeServer(str(self.codex_home), **kw)
        patcher = patch.object(bridge_codex, "_with_client", lambda action, runtime, client: action(server))
        patcher.start()
        self.addCleanup(patcher.stop)
        return server

    def send(self, **kw):
        return self.daemon.send("codex:" + THREAD, "hello", **kw)

    def write_config(self, value):
        (self.home / "user.json").write_text(json.dumps(value))


class WakeTests(WakeBase):
    def test_idle_daemon_owned_app_thread_is_woken(self):
        server = self.server()
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertEqual({"status": "woken"}, row["wake"])
        self.assertIn("woke it", row["note"])
        # read state, queue, then the wake re-checks and resumes once with excludeTurns.
        self.assertEqual(["thread/read", "thread/queue/add", "thread/read", "thread/resume"], server.methods())
        self.assertEqual({"threadId": THREAD, "excludeTurns": True}, server.calls[-1][1])

    def test_cli_recipient_is_never_woken(self):
        for source in ("cli", "exec", "mcp", "unknown"):
            with self.subTest(source=source):
                server = self.server(source=source)
                row = self.daemon.send("codex:" + THREAD, "hello " + source)
                self.assertEqual("queued", row["status"])
                self.assertNotIn("thread/resume", server.methods())
                self.assertNotIn("wake", row)
                self.assertEqual("queued; recipient is a CLI or tmux session that is not running, "
                                 "delivered when that session is resumed", row["note"])

    def test_archived_thread_is_not_woken(self):
        server = self.server(archived=True)
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertNotIn("thread/resume", server.methods())
        self.assertIn("archived", row["note"])

    def test_foreign_writer_lock_blocks_the_wake(self):
        (self.codex_home / "thread-writer-locks" / (THREAD + ".lock")).write_text("")
        server = self.server()
        row = self.send()
        self.assertNotIn("thread/resume", server.methods())
        self.assertIn("another running Codex process", row["note"])

    def test_unknown_codex_home_blocks_the_wake(self):
        server = self.server()
        server.runtime_facts = {}
        with patch.dict(os.environ):
            os.environ.pop("CODEX_HOME")
            row = self.send()
        self.assertNotIn("thread/resume", server.methods())
        self.assertEqual("queued", row["status"])

    def test_wake_failure_leaves_the_item_queued_and_is_reported(self):
        server = self.server(resume_error=AdapterError(EXIT_SERVER_ERROR, "request", "boom", details={"code": -32603}))
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertEqual("failed", row["wake"]["status"])
        self.assertIn("wake failed", row["note"])
        self.assertIn("stays queued", row["note"])
        self.assertEqual(1, server.methods().count("thread/queue/add"))
        self.assertEqual(1, server.methods().count("thread/resume"))

    def test_no_wake_flag_skips_the_resume_for_one_send(self):
        server = self.server()
        row = self.send(wake=False)
        self.assertEqual("queued", row["status"])
        self.assertNotIn("thread/resume", server.methods())
        self.assertEqual("skipped", row["wake"]["status"])
        self.assertEqual("queued; recipient idle and not loaded, runs when it is opened or woken", row["note"])
        # The next send is back to the default.
        again = self.daemon.send("codex:" + THREAD, "second")
        self.assertEqual("woken", again["wake"]["status"])

    def test_config_false_turns_the_wake_off(self):
        self.write_config({"messaging": {"codex": {"wakeOnSend": False}}})
        server = self.server()
        row = self.send()
        self.assertNotIn("thread/resume", server.methods())
        self.assertIn("wakeOnSend", row["wake"]["reason"])

    def test_non_boolean_config_value_is_ignored(self):
        self.write_config({"messaging": {"codex": {"wakeOnSend": "no"}}})
        self.assertTrue(bridge.wake_on_send_enabled())
        self.write_config({"messaging": {"codex": {"wakeOnSend": False}}})
        self.assertFalse(bridge.wake_on_send_enabled())

    def test_busy_recipient_wording_and_no_wake(self):
        server = self.server(status="active")
        row = self.send()
        self.assertEqual("queued; recipient busy, runs after its current turn", row["note"])
        self.assertEqual("busy", row["recipient_state"])
        self.assertNotIn("thread/resume", server.methods())

    def test_loaded_idle_recipient_gets_no_wake_and_no_note(self):
        server = self.server(status="idle")
        row = self.send()
        self.assertNotIn("thread/resume", server.methods())
        self.assertNotIn("note", row)

    def test_unreadable_recipient_state_still_queues(self):
        server = self.server()
        server.request_orig = server.request
        def broken(method, params):
            if method == "thread/read":
                raise AdapterError(EXIT_SERVER_ERROR, "request", "no", details={"code": -32603})
            return server.request_orig(method, params)
        server.request = broken
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertNotIn("note", row)

    def test_wake_gate_is_rechecked_before_resuming(self):
        # The thread got loaded between the state read and the wake: no resume.
        server = self.server(status="idle")
        result = bridge_codex.wake(THREAD, client=server)
        self.assertEqual("skipped", result["status"])
        self.assertNotIn("thread/resume", server.methods())

    def test_wake_never_starts_a_turn_or_touches_the_queue(self):
        server = self.server()
        bridge_codex.wake(THREAD, client=server)
        self.assertFalse({"turn/start", "turn/steer", "turn/interrupt", "thread/queue/add",
                          "thread/queue/start", "thread/queue/delete"} & set(server.methods()))

    def test_steer_path_is_unchanged(self):
        # bridge_codex.steer still never resumes.
        self.assertNotIn("thread/resume", Path(ROOT / "lib/bridge_codex.py").read_text().split("def steer(")[1].split("def confirm_steer")[0])


class StatusListingTests(WakeBase):
    def make(self, mid, age_minutes, recipient="codex:" + THREAD):
        mid, _ = self.store.create("codex:sender", recipient, "hello", message_id=mid)
        self.store.event(mid, "queued", {"queued_submission_id": "q", "note": "queued; recipient busy, runs after its current turn"})
        with self.store.db() as db:
            db.execute("UPDATE messages SET created=? WHERE id=?", (time.time() - age_minutes * 60, mid))
        return mid

    def test_lists_only_old_items_still_in_the_recipient_queue(self):
        old = self.make("00000000-0000-4000-8000-000000000001", 30)
        consumed = self.make("00000000-0000-4000-8000-000000000002", 45)
        self.make("00000000-0000-4000-8000-000000000003", 2)  # younger than the threshold
        server = FakeServer(str(self.codex_home), queue_ids=[old, "00000000-0000-4000-8000-000000000003"])
        result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual(10, result["threshold_minutes"])
        self.assertEqual([old], [i["id"] for i in result["still_queued"]])
        self.assertEqual(0, result["unchecked"])
        self.assertIn("busy", result["still_queued"][0]["note"])
        self.assertNotIn(consumed, [i["id"] for i in result["still_queued"]])
        self.assertEqual(["thread/queue/list"], server.methods())

    def test_unreadable_queue_is_unchecked_not_stuck(self):
        self.make("00000000-0000-4000-8000-000000000004", 30)
        server = FakeServer(str(self.codex_home))
        server.request = lambda m, p: (_ for _ in ()).throw(AdapterError(EXIT_SERVER_ERROR, "request", "no", details={"code": -32603}))
        result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual([], result["still_queued"])
        self.assertEqual(1, result["unchecked"])

    def test_threshold_is_configurable(self):
        self.write_config({"messaging": {"codex": {"queuedWarnMinutes": 60}}})
        mid = self.make("00000000-0000-4000-8000-000000000005", 30)
        server = FakeServer(str(self.codex_home), queue_ids=[mid])
        result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual(60, result["threshold_minutes"])
        self.assertEqual([], result["still_queued"])

    def test_other_senders_and_claude_recipients_are_excluded(self):
        self.store.create("codex:other", "codex:" + THREAD, "hi", message_id="00000000-0000-4000-8000-000000000006")
        self.store.event("00000000-0000-4000-8000-000000000006", "queued", {})
        result = bridge.stale_queued(self.store, "codex:sender", client=FakeServer(str(self.codex_home)))
        self.assertEqual([], result["still_queued"])


class CliTests(unittest.TestCase):
    def test_status_without_target_and_no_wake_flag_parse(self):
        import io, contextlib
        with tempfile.TemporaryDirectory() as root, patch.object(bridge, "own_actor", return_value="codex:sender"), \
                patch.object(bridge, "stale_queued", return_value={"still_queued": []}) as listing:
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = bridge.main(["--root", root, "status", "--json"])
            self.assertEqual(0, code)
            listing.assert_called_once()
            self.assertEqual({"still_queued": []}, json.loads(out.getvalue()))
            with contextlib.redirect_stdout(io.StringIO()) as out2:
                code = bridge.main(["--root", root, "status", "--reconcile"])
            self.assertEqual(1, code)

    def test_no_wake_reaches_the_daemon_request(self):
        seen = {}
        class Row(dict):
            pass
        def rpc(row, request):
            seen.update(request)
            return {"ok": True, "data": {"id": "x", "status": "queued", "recipient": "codex:t"}}
        import io, contextlib
        with tempfile.TemporaryDirectory() as root, patch.object(bridge, "own_actor", return_value="codex:sender"), \
                patch.object(bridge, "ensure_daemon", return_value={"actor": "codex:sender"}), \
                patch.object(bridge, "check_daemon"), patch.object(bridge, "rpc", rpc), \
                patch.object(bridge, "own_identity", return_value={}), patch.object(bridge, "own_registry", return_value=None), \
                patch.object(bridge, "sender_envelope", return_value={}), \
                contextlib.redirect_stdout(io.StringIO()):
            bridge.main(["--root", root, "send", "codex:t", "--no-wake", "hi"])
            self.assertIs(False, seen.get("wake"))
            seen.clear()
            bridge.main(["--root", root, "send", "codex:t", "hi"])
            self.assertNotIn("wake", seen)


if __name__ == "__main__":
    unittest.main()
