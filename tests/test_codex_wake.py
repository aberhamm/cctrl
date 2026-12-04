"""Wake on send: a queued message to an idle, daemon-owned Codex app thread is woken; nothing else is.

Everything runs against a fake app server in temp HOME / CODEX_HOME directories.
No real Codex process, daemon, queue or bridge is touched.
"""
import json
import os
from pathlib import Path
import sys
import shutil
import sqlite3
import tempfile
import time
import unittest
from unittest.mock import patch

import no_real_tmux  # noqa: F401

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
import app_host
import bridge_codex
import native_bridge as bridge
from codex_app_server import AdapterError, EXIT_REQUEST_TIMEOUT, EXIT_SERVER_ERROR

THREAD = "thread-recipient"


class FakeServer:
    """Scripted app server: thread/read, thread/resume, thread/queue/add and thread/queue/list."""

    def __init__(self, codex_home, status="notLoaded", source="vscode", path="default",
                 lie_archived=None, resume_error=None, queue_ids=(), on_add=None, hang=()):
        self.runtime_facts = {"codexHome": codex_home}
        self.status, self.source = status, source
        # The real Codex Thread has a rollout path and NO archived field. path="default" is a
        # rollout under <codexHome>/sessions; None is the null path of an unloaded thread.
        self.path = str(Path(codex_home) / "sessions/2026/11/26/rollout-x.jsonl") if path == "default" else path
        self.lie_archived = lie_archived  # a field the real server never sends; code must ignore it
        self.resume_error = resume_error
        self.queue_ids = list(queue_ids)
        self.on_add = on_add      # called when thread/queue/add runs (changes the world mid-send)
        self.hang = set(hang)     # methods that never answer: they raise a request timeout
        self.calls = []
        self.timeouts = {}

    def methods(self):
        return [m for m, _ in self.calls]

    def request(self, method, params, timeout=None):
        self.calls.append((method, params))
        self.timeouts.setdefault(method, []).append(timeout)
        if method in self.hang:
            raise AdapterError(EXIT_REQUEST_TIMEOUT, "request", "timed out")
        if method == "thread/read":
            status = {"type": self.status}
            thread = {"id": params["threadId"], "status": status, "source": self.source, "path": self.path}
            if self.lie_archived is not None:
                thread["archived"] = self.lie_archived
            return {"thread": thread}
        if method == "thread/resume":
            if self.resume_error:
                raise self.resume_error
            self.status = "idle"
            return {"thread": {"id": params["threadId"]}}
        if method == "thread/queue/add":
            if self.on_add:
                self.on_add(self)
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
        # These tests are about the state gates, so the registry says app_host: daemon;
        # the registry gate itself is covered in tests/test_app_host_gate.py.
        self.registry = patch.object(app_host, "daemon_resume_allowed", return_value=(True, "test record says daemon"))
        self.registry.start()
        self.addCleanup(self.registry.stop)
        self.store = bridge.Store(Path(self.temp.name) / "ledger")
        self.daemon = bridge.Daemon.__new__(bridge.Daemon)
        self.daemon.store, self.daemon.who = self.store, "codex:sender"

    def tearDown(self):
        self.temp.cleanup()

    def server(self, **kw):
        server = FakeServer(str(self.codex_home), **kw)
        server.connections = 0

        def with_client(action, runtime, client):
            if client is None:  # a call that hands in a connection opens no new one
                server.connections += 1
            return action(client or server)
        patcher = patch.object(bridge_codex, "_with_client", with_client)
        patcher.start()
        self.addCleanup(patcher.stop)
        return server

    def state_db(self, archived):
        """A Codex state db (read by the code mode=ro) with this thread's archived column."""
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)")
        con.execute("INSERT INTO threads (id, archived) VALUES (?, ?)", (THREAD, int(archived)))
        con.commit()
        con.close()

    def assert_skipped_archived(self, server, row, known=True):
        """known: archived is known true (sender note, no wake attempt); else unknown (wake skipped)."""
        self.assertEqual("queued", row["status"])
        self.assertNotIn("thread/resume", server.methods())
        if known:
            self.assertEqual("archived", row["recipient_state"])
            self.assertIn("archived", row["note"])
        else:
            self.assertEqual("skipped", row["wake"]["status"])
            self.assertIn("archived", row["wake"]["reason"])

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
        self.state_db(True)
        server = self.server()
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
        def broken(method, params, timeout=None):
            if method == "thread/read":
                raise AdapterError(EXIT_SERVER_ERROR, "request", "no", details={"code": -32603})
            return server.request_orig(method, params, timeout)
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


class WakeRecheckTests(WakeBase):
    """The last check inside wake(), just before thread/resume, catches a change the first state read could not see.

    Each test changes the world while thread/queue/add runs: the pre-queue
    state read saw a wakeable thread, only wake()'s own re-check can still stop the resume.
    """

    def assert_not_resumed(self, server, row, reason_part):
        self.assertEqual("queued", row["status"])
        self.assertNotIn("thread/resume", server.methods())
        self.assertEqual("skipped", row["wake"]["status"])
        self.assertIn(reason_part, row["wake"]["reason"])
        # read, queue, then the wake's own re-read: the second check ran and said no.
        self.assertEqual(["thread/read", "thread/queue/add", "thread/read"], server.methods())

    def test_writer_lock_appearing_after_the_state_read_blocks_the_resume(self):
        lock = self.codex_home / "thread-writer-locks" / (THREAD + ".lock")
        server = self.server(on_add=lambda srv: lock.write_text(""))
        self.assert_not_resumed(server, self.send(), "writer lock")

    def test_thread_becoming_archived_after_the_state_read_blocks_the_resume(self):
        server = self.server(on_add=lambda srv: self.state_db(True))
        self.assert_not_resumed(server, self.send(), "archived")

    def test_source_changing_after_the_state_read_blocks_the_resume(self):
        def change(srv):
            srv.source = "cli"
        server = self.server(on_add=change)
        self.assert_not_resumed(server, self.send(), "not a desktop-app thread")

    def test_thread_loading_after_the_state_read_blocks_the_resume(self):
        def load(srv):
            srv.status = "idle"
        server = self.server(on_add=load)
        self.assert_not_resumed(server, self.send(), "nothing to wake")


class WakeFailClosedTests(WakeBase):
    def test_missing_lock_folder_means_no_wake(self):
        shutil.rmtree(self.codex_home / "thread-writer-locks")
        server = self.server()
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertNotIn("thread/resume", server.methods())
        self.assertEqual("skipped", row["wake"]["status"])
        self.assertIn("cannot be checked", row["wake"]["reason"])
        # Not a foreign writer: the sender is told it is idle and not loaded.
        self.assertEqual("queued; recipient idle and not loaded, runs when it is opened or woken", row["note"])

    def test_lock_folder_that_is_a_file_means_no_wake(self):
        folder = self.codex_home / "thread-writer-locks"
        shutil.rmtree(folder)
        folder.write_text("")
        server = self.server()
        self.send()
        self.assertNotIn("thread/resume", server.methods())

    def test_the_thread_object_has_no_archived_field(self):
        server = self.server()
        self.assertNotIn("archived", server.request("thread/read", {"threadId": THREAD})["thread"])


class ArchivedStateTests(WakeBase):
    """Archived state comes from the state db, then the rollout path; the Thread has no such field."""

    def test_db_says_not_archived_wakes(self):
        self.state_db(False)
        server = self.server(path=None)  # the db decides, even with a null path
        self.assertEqual("woken", self.send()["wake"]["status"])
        self.assertIn("thread/resume", server.methods())

    def test_db_says_archived_skips(self):
        self.state_db(True)
        server = self.server()  # the path alone would say not archived
        self.assert_skipped_archived(server, self.send())

    def test_no_db_and_a_sessions_path_wakes(self):
        server = self.server()
        self.assertEqual("woken", self.send()["wake"]["status"])
        self.assertIn("thread/resume", server.methods())

    def test_no_db_and_an_archived_sessions_path_skips(self):
        server = self.server(path=str(self.codex_home / "archived_sessions/rollout-x.jsonl"))
        self.assert_skipped_archived(server, self.send())

    def test_no_db_and_a_null_path_skips(self):
        server = self.server(path=None)
        row = self.send()
        self.assert_skipped_archived(server, row, known=False)
        self.assertIn("cannot tell", row["wake"]["reason"])

    def test_path_outside_the_sessions_folder_skips(self):
        server = self.server(path="/elsewhere/rollout-x.jsonl")
        self.assert_skipped_archived(server, self.send(), known=False)

    def test_a_thread_row_missing_from_the_db_falls_back_to_the_path(self):
        self.state_db(True)
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("UPDATE threads SET id = 'someone-else'")
        con.commit()
        con.close()
        self.server()
        self.assertEqual("woken", self.send()["wake"]["status"])

    def test_an_unreadable_db_falls_back_to_the_path(self):
        (self.codex_home / "state_5.sqlite").write_text("not a database")
        self.server()
        self.assertEqual("woken", self.send()["wake"]["status"])

    def test_an_archived_field_in_the_response_is_never_read(self):
        # A fake that claims archived: false on a thread the db says is archived must still skip,
        # and one claiming archived: true on a live thread must still wake.
        self.state_db(True)
        server = self.server(lie_archived=False)
        self.assert_skipped_archived(server, self.send())
        self.assertIsNone(bridge_codex.probe(THREAD, client=server, codex_home=str(self.codex_home))["archived"] and None)

    def test_a_lying_archived_true_does_not_block_a_live_thread(self):
        self.server(lie_archived=True)
        self.assertEqual("woken", self.send()["wake"]["status"])


class ReceiptTests(WakeBase):
    def test_a_receipt_never_wakes_and_only_queues(self):
        server = self.server()
        mid, _ = self.store.create("codex:" + THREAD, "codex:sender", "original work", message_id="00000000-0000-4000-8000-0000000000a1")
        self.daemon.notify_receipt(self.store.get(mid, "codex:sender"))
        self.assertEqual(["thread/queue/add"], server.methods())
        self.assertTrue(any(e["kind"] == "receipt-queued" for e in self.store.get(mid, "codex:sender")["events"]))

    def test_receipt_text_never_wakes_even_with_wake_enabled(self):
        server = self.server()
        result = self.daemon.deliver("codex:" + THREAD, bridge.RECEIPT_PREFIX + "message=x status=received]", "00000000-0000-4000-8000-0000000000a2")
        self.assertEqual("queued", result["status"])
        self.assertNotIn("wake", result)
        self.assertEqual(["thread/queue/add"], server.methods())


class TimeoutBudgetTests(WakeBase):
    def fake_clock(self):
        clock = {"t": 1000.0}
        patcher = patch.object(bridge_codex, "_now", lambda: clock["t"])
        patcher.start()
        self.addCleanup(patcher.stop)
        return clock

    def test_one_connection_serves_the_state_read_the_queue_and_the_wake(self):
        server = self.server()
        row = self.send()
        self.assertEqual("woken", row["wake"]["status"])
        self.assertEqual(1, server.connections)

    def test_probe_and_wake_requests_carry_short_timeouts(self):
        server = self.server()
        self.send()
        self.assertEqual([bridge_codex.PROBE_TIMEOUT, bridge_codex.WAKE_READ_TIMEOUT], server.timeouts["thread/read"])
        self.assertEqual([bridge_codex.WAKE_RESUME_TIMEOUT], server.timeouts["thread/resume"])
        self.assertEqual([None], server.timeouts["thread/queue/add"])
        self.assertLess(bridge_codex.SEND_BUDGET, 45)

    def test_hanging_state_read_does_not_block_the_send(self):
        server = self.server(hang={"thread/read"})
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertTrue(row["id"])
        self.assertNotIn("thread/resume", server.methods())
        self.assertLessEqual(max(t for t in server.timeouts["thread/read"]), bridge_codex.PROBE_TIMEOUT)

    def test_hanging_resume_leaves_the_message_queued_with_its_id(self):
        server = self.server(hang={"thread/resume"})
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertTrue(row["id"])
        self.assertEqual("failed", row["wake"]["status"])
        self.assertIn("wake failed", row["note"])
        self.assertEqual(1, server.methods().count("thread/resume"))

    def test_spent_budget_skips_the_wake_as_a_timeout(self):
        clock = self.fake_clock()

        def slow_queue(srv):
            clock["t"] += bridge_codex.SEND_BUDGET - 2  # the queue call used nearly the whole budget
        server = self.server(on_add=slow_queue)
        row = self.send()
        self.assertEqual("queued", row["status"])
        self.assertTrue(row["id"])
        self.assertEqual({"status": "skipped", "reason": "timeout"}, row["wake"])
        self.assertIn("wake skipped: timeout", row["note"])
        self.assertEqual(["thread/read", "thread/queue/add"], server.methods())

    def test_remaining_budget_caps_the_wake_request_timeouts(self):
        clock = self.fake_clock()

        def some(srv):
            clock["t"] += bridge_codex.SEND_BUDGET - 12  # 12 s left: enough to try, not for the full caps
        server = self.server(on_add=some)
        row = self.send()
        self.assertEqual("woken", row["wake"]["status"])
        self.assertLessEqual(server.timeouts["thread/resume"][0], 12)

    def test_cli_reports_the_message_id_when_the_daemon_times_out(self):
        import io, contextlib

        def rpc(row, request):
            raise TimeoutError("timed out")
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as root, patch.object(bridge, "own_actor", return_value="codex:sender"), \
                patch.object(bridge, "ensure_daemon", return_value={"actor": "codex:sender"}), \
                patch.object(bridge, "check_daemon"), patch.object(bridge, "rpc", rpc), \
                patch.object(bridge, "own_identity", return_value={}), patch.object(bridge, "own_registry", return_value=None), \
                patch.object(bridge, "sender_envelope", return_value={}), contextlib.redirect_stdout(out):
            code = bridge.main(["--root", root, "send", "codex:t", "hi"])
        self.assertEqual(1, code)
        message = json.loads(out.getvalue())["error"]["message"]
        self.assertRegex(message, r"queued as [0-9a-f-]{36}")
        self.assertIn("do not resend", message)


class NoWakePersistenceTests(WakeBase):
    def test_no_wake_survives_a_daemon_restart_before_dispatch(self):
        server = self.server()
        mid, _ = self.store.create("codex:sender", "codex:" + THREAD, "hello", message_id="00000000-0000-4000-8000-0000000000b1")
        self.store.note(mid, "no-wake")  # what send(wake=False) records before dispatch
        restarted = bridge.Daemon.__new__(bridge.Daemon)
        restarted.store, restarted.who = self.store, "codex:sender"
        result = restarted.deliver("codex:" + THREAD, "hello", mid)
        self.assertEqual({"status": "skipped", "reason": "--no-wake"}, result["wake"])
        self.assertNotIn("thread/resume", server.methods())

    def test_send_with_wake_false_records_it_in_the_ledger(self):
        self.server()
        row = self.send(wake=False)
        self.assertTrue(self.store.has_event(row["id"], "no-wake"))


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

    def test_a_stuck_row_is_listed_behind_hundreds_of_old_consumed_rows(self):
        for n in range(250):
            self.make("10000000-0000-4000-8000-%012d" % n, 16 * 60 + n)  # consumed long ago: in the ledger, not in the queue
        stuck = self.make("20000000-0000-4000-8000-000000000001", 30)
        server = FakeServer(str(self.codex_home), queue_ids=[stuck])
        result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual([stuck], [i["id"] for i in result["still_queued"]])
        self.assertEqual(0, result["unchecked"])

    def test_an_old_stuck_row_is_listed_behind_newer_consumed_rows(self):
        stuck = self.make("20000000-0000-4000-8000-000000000002", 3 * 24 * 60)
        for n in range(250):
            self.make("30000000-0000-4000-8000-%012d" % n, 20 + n % 100)
        server = FakeServer(str(self.codex_home), queue_ids=[stuck])
        result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual([stuck], [i["id"] for i in result["still_queued"]])

    def test_handled_rows_are_left_out_in_sql(self):
        mid = self.make("40000000-0000-4000-8000-000000000001", 30)
        with self.store.db() as db:
            db.execute("UPDATE messages SET received=? WHERE id=?", (time.time(), mid))
        server = FakeServer(str(self.codex_home), queue_ids=[mid])
        result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual([], result["still_queued"])
        self.assertEqual([], server.methods())

    def test_recipient_threads_beyond_the_cap_are_counted_not_checked(self):
        for n in range(3):
            self.make("50000000-0000-4000-8000-%012d" % n, 30 + n, recipient="codex:thread-%d" % n)
        server = FakeServer(str(self.codex_home))
        with patch.object(bridge, "STALE_MAX_THREADS", 2):
            result = bridge.stale_queued(self.store, "codex:sender", client=server)
        self.assertEqual(1, result["threads_not_checked"])
        self.assertEqual(2, server.methods().count("thread/queue/list"))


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
