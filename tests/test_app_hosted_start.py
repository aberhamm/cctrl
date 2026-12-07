"""Plan 123 P2: `cctrl start --app-hosted`, `cctrl session wake-app`, and the archive fix (d).

Fakes only: a fake App Server client, fake lsof/ps/open (the FakeSystem from
test_app_wake), a fake clock, temp registries. Nothing here runs the real
`open`, touches a live daemon, the desktop app or a chat.
"""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import no_real_tmux  # noqa: F401

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
sys.path.insert(0, str(ROOT / "tests"))
import codex_handoff
from test_app_wake import BUNDLED_CLI_PID, SERVER_PID, URL, WakeBase
from test_codex_wake import THREAD

DAEMON_PID = 555
PROXY_PID = 666
FAST = {"bootstrap_timeout": 3.0, "bootstrap_poll": 1.0, "release_timeout": 6.0, "release_poll": 2.0,
        "confirm_timeout": 6.0, "confirm_poll": 2.0}


class FakeClient:
    """The connection that created the chat: bootstrap turn, unsubscribe, queue."""

    def __init__(self, system, codex_home, *, turn_status="completed", release=True, app_takes=True,
                 queue_fails=False):
        self.system, self.codex_home = system, codex_home
        self.turn_status, self.release, self.app_takes, self.queue_fails = turn_status, release, app_takes, queue_fails
        self.runtime_facts = {"codexHome": str(codex_home)}
        self.daemon_version = {"pid": DAEMON_PID}
        self.pid = PROXY_PID
        self.calls = []
        self.queue = []
        self.rollout = Path(codex_home) / "sessions" / "rollout-thread.jsonl"
        system.holder = DAEMON_PID  # the daemon holds the new chat until unsubscribe
        system_open = system.__call__

        def run(argv):  # the app takes the chat (and runs its queue) when woken
            out = system_open(argv)
            if argv[0] == "open" and self.app_takes:
                system.holder = SERVER_PID
                self.queue.clear()
            return out
        self.run = run

    def methods(self):
        return [c[0] for c in self.calls]

    def turn_start(self, thread_id, inputs, **options):
        self.calls.append(("turn/start", inputs))
        if self.turn_status == "completed":
            self.rollout.parent.mkdir(parents=True, exist_ok=True)
            self.rollout.write_text("{}\n")
        return {"turn": {"id": "boot"}}

    def thread_read(self, thread_id, include_turns=False):
        self.calls.append(("thread/read", include_turns))
        return {"thread": {"id": thread_id, "status": {"type": "idle" if self.turn_status != "inProgress" else "active"},
                           "path": str(self.rollout), "turns": [{"id": "boot", "status": self.turn_status}]}}

    def request(self, method, params):
        self.calls.append((method, params))
        if method == "thread/unsubscribe":
            if self.release:
                self.system.holder = None
            return {"status": "unsubscribed"}
        if method == "thread/queue/add":
            if self.queue_fails:
                raise ValueError("queue down")
            self.queue.append(params["clientUserMessageId"])
            return {"queuedSubmission": {"id": "q1", "clientUserMessageId": params["clientUserMessageId"],
                                         "input": params["input"]}}
        if method == "thread/queue/list":
            return {"data": [{"clientUserMessageId": cid} for cid in self.queue], "nextCursor": None}
        raise AssertionError(method)


class HandoffTests(WakeBase):
    def setUp(self):
        super().setUp()
        self.lock()

    def handoff(self, client, message=None, **kw):
        clock = self.clock

        def sleep(seconds):
            clock[0] += seconds
        params = dict(message=message, options={}, settings=FAST, run=client.run, open_bin="open",
                      app_bundle=self.bundle, state_dir=self.state, sleep=sleep, clock=lambda: clock[0], enabled=True)
        params.update(kw)
        return codex_handoff.handoff_on_client(client, THREAD, **params)

    def assert_never_resumed(self, client):
        self.assertNotIn("thread/resume", client.methods())

    def test_happy_path_with_first_message_is_confirmed(self):
        system = self.system()
        client = FakeClient(system, self.codex_home)
        result = self.handoff(client, message="do the task")
        self.assertEqual(("confirmed", "desktop"), (result["handoff"], result["app_host"]))
        self.assertEqual("completed", result["bootstrap"]["status"])
        self.assertEqual("released", result["release"]["status"])
        self.assertEqual("queued", result["queue"]["status"])
        self.assertTrue(result["queue"]["client_id"].startswith("start-"))
        self.assertTrue(result["confirm"]["queue_drained"])
        methods = client.methods()
        # Order: bootstrap turn, release, then queue; the first message is never a turn/start.
        self.assertLess(methods.index("turn/start"), methods.index("thread/unsubscribe"))
        self.assertLess(methods.index("thread/unsubscribe"), methods.index("thread/queue/add"))
        self.assertEqual(1, methods.count("turn/start"))
        self.assertEqual(codex_handoff.BOOTSTRAP_TEXT, client.calls[0][1][0]["text"])
        self.assertEqual([["open", "-g", "-b", "com.fake.desk", URL]], system.opens())
        self.assert_never_resumed(client)

    def test_without_a_message_nothing_is_queued(self):
        client = FakeClient(self.system(), self.codex_home)
        result = self.handoff(client)
        self.assertEqual("confirmed", result["handoff"])
        self.assertEqual({"status": "not-requested"}, result["queue"])
        self.assertNotIn("thread/queue/add", client.methods())

    def test_app_not_running_queues_but_never_wakes(self):
        system = self.system(app_pid=None)
        client = FakeClient(system, self.codex_home)
        result = self.handoff(client, message="later")
        self.assertEqual(("app-not-running", "desktop"), (result["handoff"], result["app_host"]))
        self.assertIn("never starts it", result["reason"])
        self.assertEqual("queued", result["queue"]["status"])
        self.assertEqual([], system.opens())
        self.assert_never_resumed(client)

    def test_cli_holding_the_lock_after_release_is_refused(self):
        system = self.system()
        client = FakeClient(system, self.codex_home)
        original = client.request

        def request(method, params):
            out = original(method, params)
            if method == "thread/unsubscribe":
                system.holder = BUNDLED_CLI_PID  # a terminal CLI grabbed the chat
            return out
        client.request = request
        result = self.handoff(client, message="x")
        self.assertEqual(("foreign-writer", "desktop"), (result["handoff"], result["app_host"]))
        self.assertNotIn("thread/queue/add", client.methods())
        self.assertEqual([], system.opens())
        self.assert_never_resumed(client)

    def test_daemon_never_releasing_is_a_release_timeout_that_stays_daemon(self):
        system = self.system()
        client = FakeClient(system, self.codex_home, release=False)
        result = self.handoff(client, message="x")
        self.assertEqual(("release-timeout", "daemon"), (result["handoff"], result["app_host"]))
        self.assertNotIn("thread/queue/add", client.methods())
        self.assertEqual([], system.opens())
        # polled every 2 s up to the limit (6 s here): 4 lock reads
        self.assertEqual(4, sum(1 for c in system.calls if c[0] == "lsof"))

    def test_failed_bootstrap_never_releases(self):
        system = self.system()
        client = FakeClient(system, self.codex_home, turn_status="failed")
        result = self.handoff(client, message="x")
        self.assertEqual(("bootstrap-failed", "daemon"), (result["handoff"], result["app_host"]))
        self.assertNotIn("thread/unsubscribe", client.methods())
        self.assertEqual([], system.opens())

    def test_bootstrap_that_never_finishes_times_out(self):
        client = FakeClient(self.system(), self.codex_home, turn_status="inProgress")
        result = self.handoff(client)
        self.assertEqual("bootstrap-failed", result["handoff"])
        self.assertEqual("timeout", result["bootstrap"]["status"])

    def test_archived_target_is_refused_before_queue_or_wake(self):
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)")
        con.execute("INSERT INTO threads VALUES (?, 1)", (THREAD,))
        con.commit()
        con.close()
        system = self.system()
        client = FakeClient(system, self.codex_home)
        result = self.handoff(client, message="x")
        self.assertEqual("archived", result["handoff"])
        self.assertNotIn("thread/queue/add", client.methods())
        self.assertEqual([], system.opens())

    def test_app_that_never_takes_the_chat_is_unconfirmed(self):
        system = self.system()
        client = FakeClient(system, self.codex_home, app_takes=False)
        result = self.handoff(client, message="x")
        self.assertEqual(("unconfirmed", "desktop"), (result["handoff"], result["app_host"]))
        self.assertEqual(1, len(system.opens()))
        self.assertFalse(result["confirm"]["queue_drained"])

    def test_foreign_queue_item_does_not_block_confirmation(self):
        system = self.system()
        client = FakeClient(system, self.codex_home)
        original = client.run

        def run(argv):
            out = original(argv)
            if argv[0] == "open":
                client.queue.append("someone-else")
            return out
        client.run = run
        self.assertEqual("confirmed", self.handoff(client, message="x")["handoff"])

    def test_app_that_never_takes_the_chat_without_a_message_is_unconfirmed(self):
        system = self.system()
        client = FakeClient(system, self.codex_home, app_takes=False)
        result = self.handoff(client)
        self.assertEqual("unconfirmed", result["handoff"])
        self.assertEqual("none", result["confirm"]["holder"])

    def test_app_holding_the_lock_without_draining_our_message_is_unconfirmed(self):
        system = self.system()
        client = FakeClient(system, self.codex_home)
        original = client.run
        saved = []

        def run(argv):
            if argv[0] == "open":
                saved.extend(client.queue)
            out = original(argv)
            if argv[0] == "open":
                client.queue.extend(saved)  # the app holds the chat but never runs our queued message
            return out
        client.run = run
        result = self.handoff(client, message="x")
        self.assertEqual("unconfirmed", result["handoff"])
        self.assertFalse(result["confirm"]["queue_drained"])

    def test_queue_failure_still_wakes_but_is_not_confirmed(self):
        # Verify F1: the app took the chat, but the first message never queued (ambiguous).
        system = self.system()
        client = FakeClient(system, self.codex_home, queue_fails=True)
        result = self.handoff(client, message="x")
        self.assertEqual("ambiguous", result["queue"]["status"])
        self.assertEqual(("confirmed-bootstrap-unqueued", "desktop"), (result["handoff"], result["app_host"]))
        self.assertIn("not queued (queue ambiguous)", result["queue_note"])
        self.assertEqual(1, len(system.opens()))  # the wake is kept
        self.assertEqual("confirmed", result["confirm"]["status"])
        self.assert_never_resumed(client)
        self.assertIn("confirmed-bootstrap-unqueued", codex_handoff.HANDOFF_STATES)

    def test_failed_queue_is_not_confirmed_either(self):
        import bridge_codex
        system = self.system()
        client = FakeClient(system, self.codex_home)
        with patch.object(bridge_codex, "enqueue", lambda *a, **k: {"status": "failed", "reason": "refused"}):
            result = self.handoff(client, message="x")
        self.assertEqual("confirmed-bootstrap-unqueued", result["handoff"])
        self.assertIn("queue failed", result["queue_note"])

    def test_unreadable_queue_during_confirm_is_unconfirmed(self):
        # Verify F4: the app holds the lock, but thread/queue/list fails, so the drain is unknown.
        system = self.system()
        client = FakeClient(system, self.codex_home)
        original = client.request

        def request(method, params):
            if method == "thread/queue/list":
                raise ValueError("queue list down")
            return original(method, params)
        client.request = request
        result = self.handoff(client, message="x")
        self.assertEqual(("unconfirmed", "desktop"), (result["handoff"], result["app_host"]))
        self.assertEqual("app", result["confirm"]["holder"])
        self.assertIsNone(result["confirm"]["queue_drained"])

    def test_unsubscribe_error_is_release_failed_not_timeout(self):
        # Verify F7: a thread/unsubscribe RPC error is its own outcome and carries the error.
        system = self.system()
        client = FakeClient(system, self.codex_home)
        original = client.request

        def request(method, params):
            if method == "thread/unsubscribe":
                raise ValueError("unsubscribe refused")
            return original(method, params)
        client.request = request
        result = self.handoff(client, message="x")
        self.assertEqual(("release-failed", "daemon"), (result["handoff"], result["app_host"]))
        self.assertIn("unsubscribe refused", result["reason"])
        self.assertEqual("unsubscribe refused", result["release_error"]["reason"])
        self.assertNotIn("thread/queue/add", client.methods())
        self.assertEqual([], system.opens())

    def test_no_codex_home_stays_daemon(self):
        client = FakeClient(self.system(), self.codex_home)
        client.runtime_facts = {}
        result = self.handoff(client)
        self.assertEqual(("bootstrap-failed", "daemon"), (result["handoff"], result["app_host"]))
        self.assertEqual([], client.calls)

    def test_never_raises(self):
        client = FakeClient(self.system(), self.codex_home)
        client.turn_start = None  # TypeError inside
        result = self.handoff(client)
        self.assertEqual("bootstrap-failed", result["handoff"])


class WakeAppArchiveTests(WakeBase):
    """The P1b app wake and `session wake-app` skip an archived chat (archive fix (a))."""

    def archive(self, value=1):
        con = sqlite3.connect(self.codex_home / "state_5.sqlite")
        con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)")
        con.execute("INSERT INTO threads VALUES (?, ?)", (THREAD, value))
        con.commit()
        con.close()

    def test_wake_app_skips_an_archived_chat(self):
        self.archive()
        system = self.system()
        result = self.wake(system)
        self.assertEqual(("skipped", "archived"), (result["status"], result["reason"]))
        self.assertEqual([], system.opens())

    def test_wake_app_wakes_a_chat_that_is_not_archived(self):
        self.archive(0)
        self.assertEqual("requested", self.wake(self.system())["status"])

    def test_wake_app_report_refuses_archived(self):
        self.archive()
        system = self.system()
        result = codex_handoff.wake_app_report(THREAD, codex_home=str(self.codex_home), settings=FAST, run=system,
                                               app_bundle=self.bundle, state_dir=self.state, sleep=lambda s: None,
                                               clock=lambda: self.clock[0], enabled=True)
        self.assertEqual("archived", result["handoff"])
        self.assertEqual([], system.opens())

    def test_wake_app_report_confirms_when_the_app_takes_the_chat(self):
        system = self.system(take_chat_on_open=True)
        self.lock()
        clock = self.clock
        result = codex_handoff.wake_app_report(THREAD, codex_home=str(self.codex_home), settings=FAST, run=system,
                                               app_bundle=self.bundle, state_dir=self.state,
                                               sleep=lambda s: clock.__setitem__(0, clock[0] + s),
                                               clock=lambda: clock[0], enabled=True, open_bin="open")
        self.assertEqual("confirmed", result["handoff"])
        self.assertEqual(SERVER_PID, result["confirm"]["holder_pid"])

    def test_wake_app_report_app_not_running(self):
        system = self.system(app_pid=None)
        result = codex_handoff.wake_app_report(THREAD, codex_home=str(self.codex_home), settings=FAST, run=system,
                                               app_bundle=self.bundle, state_dir=self.state, sleep=lambda s: None,
                                               clock=lambda: self.clock[0], enabled=True)
        self.assertEqual("app-not-running", result["handoff"])
        self.assertEqual([], system.opens())


class ArchiveStateReportTests(unittest.TestCase):
    """Re-verify R2: lifting the registry mark needs a positive "not archived" from the db."""

    def report(self, schema, rows):
        with tempfile.TemporaryDirectory() as home:
            con = sqlite3.connect(Path(home) / "state_5.sqlite")
            con.execute(schema)
            con.executemany("INSERT INTO threads VALUES (?, ?)", rows)
            con.commit()
            con.close()
            return codex_handoff.archive_state_report("thread-a", codex_home=home)

    def test_missing_archived_column_is_unknown(self):
        got = self.report("CREATE TABLE threads (id TEXT PRIMARY KEY, archived_at TEXT)", [("thread-a", None)])
        self.assertEqual((None, "unknown"), (got["archived"], got["archive_state"]))

    def test_archived_column_still_answers(self):
        schema = "CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)"
        self.assertEqual("active", self.report(schema, [("thread-a", 0)])["archive_state"])
        self.assertEqual("archived", self.report(schema, [("thread-a", 1)])["archive_state"])


class AdapterTests(unittest.TestCase):
    """The `codex_app_server.py handoff` subcommand: create and hand over on one connection."""

    def test_handoff_report_runs_the_handoff_on_the_creating_connection(self):
        import codex_app_server
        seen = {}

        def fake_launch(**kwargs):
            seen.update(kwargs)
            report = {"schema_version": 1, "task_creation_outcome": "created", "provider_task_id": "thread-new",
                      "turn_outcome": "not-requested", "errors": []}
            report.update(kwargs["after_create"]("CLIENT", "thread-new"))
            return report, 0

        def fake_handoff(client, thread_id, **kwargs):
            seen["handoff"] = (client, thread_id, kwargs["message"])
            return {"handoff": "confirmed", "app_host": "desktop", "queue": {"status": "queued"}}
        with patch.object(codex_app_server, "launch_report", fake_launch), \
                patch.object(codex_handoff, "handoff_on_client", fake_handoff):
            report, code = codex_handoff.handoff_report(
                executable_override=None, timeouts=None, cwd="/tmp", model=None, reasoning_effort=None,
                sandbox=None, approval_policy=None, message="task", receipt_file="/tmp/r")
        self.assertIsNone(seen["message"])  # the first message is never a turn/start
        self.assertEqual(("CLIENT", "thread-new", "task"), seen["handoff"])
        self.assertEqual((0, "confirmed", "queued"), (code, report["handoff"], report["turn_outcome"]))

    def test_launch_failure_before_the_handoff_stays_daemon(self):
        import codex_app_server

        def fake_launch(**kwargs):
            return {"schema_version": 1, "task_creation_outcome": "created", "provider_task_id": "thread-new",
                    "errors": [{"reason": "receipt"}]}, 70
        with patch.object(codex_app_server, "launch_report", fake_launch):
            report, code = codex_handoff.handoff_report(
                executable_override=None, timeouts=None, cwd="/tmp", model=None, reasoning_effort=None,
                sandbox=None, approval_policy=None, message=None, receipt_file="/tmp/r")
        self.assertEqual((70, "bootstrap-failed", "daemon"), (code, report["handoff"], report["app_host"]))

    def test_launch_report_refuses_message_with_handoff(self):
        import codex_app_server
        with self.assertRaises(ValueError):
            codex_app_server.launch_report(executable_override=None, timeouts=None, cwd="/tmp", model=None,
                                           reasoning_effort=None, sandbox=None, approval_policy=None,
                                           message="x", receipt_file="/tmp/r", after_create=lambda c, t: {})

    def test_parser_accepts_handoff(self):
        import codex_app_server
        args = codex_app_server.build_parser().parse_args(["handoff", "--cwd", "/tmp", "--receipt-file", "/tmp/r", "--message", "m"])
        self.assertEqual(("handoff", "m"), (args.command, args.message))

    def test_receipt_marks_app_hosted_and_tag_daemon_hosted_skips_it(self):
        import app_host_tag
        import codex_app_server
        with tempfile.TemporaryDirectory() as tmp:
            receipts = Path(tmp) / app_host_tag.RECEIPT_DIR
            receipts.mkdir()
            codex_app_server._write_launch_receipt(str(receipts / "receipt.a"), "thread-new", "/tmp", app_hosted=True)
            codex_app_server._write_launch_receipt(str(receipts / "receipt.b"), "thread-old", "/tmp")
            self.assertTrue(json.loads((receipts / "receipt.a").read_text())["app_hosted"])
            self.assertNotIn("app_hosted", json.loads((receipts / "receipt.b").read_text()))
            host = "h"
            record = {"provider_task_id": "thread-new",
                      "registry_event_ids": [f"app-register:{host}:thread-new", f"app-launch:{host}:thread-new"]}
            decision, reason = app_host_tag.decide(record, host, tmp, tmp)
            self.assertEqual("skip", decision)
            self.assertIn("--app-hosted", reason)


def shell(code, extra_env=None):
    """Source cctrl (no main) in a scratch data dir and run code. Returns (result, scratch path contents)."""
    with tempfile.TemporaryDirectory(prefix="cctrl-app-hosted-") as scratch:
        sessions = scratch + "/sessions"
        os.makedirs(sessions)
        os.makedirs(scratch + "/codex")
        # CODEX_HOME in the scratch dir: the archive recheck (verify F2) never reads a real state db.
        env = dict(os.environ, CCTRL_NO_MAIN="1", CCTRL_DATA_DIR=scratch, CCTRL_SESSION_METADATA_DIR=sessions,
                   TEST_SCRATCH=scratch, CCTRL_CODEX_OPEN_BIN="/usr/bin/false", CODEX_HOME=scratch + "/codex")
        for key in ("TMUX", "TMUX_PANE", "CODEX_THREAD_ID", "CODEX_SESSION_ID", "CCTRL_PEER"):
            env.pop(key, None)
        env.update(extra_env or {})
        prelude = '''
source "$1"; SCRIPT_DIR="$2"
host_id="$(_cctrl_host_id)"
_codex_thread_has_live_tmux_owner() { [[ "${FAKE_TMUX_OWNER:-}" == "$1" ]]; }
_codex_thread_has_live_process() { [[ "${FAKE_PROCESS_OWNER:-}" == "$1" ]]; }
'''
        return subprocess.run(["bash", "-c", prelude + code, "test", str(ROOT / "cctrl"), str(ROOT)],
                              env=env, text=True, capture_output=True)


ADAPTER_FAKE = r'''
python3() {
    case "$*" in
        *codex_app_server.py\ handoff*) ;;
        *codex_app_server.py\ launch*) echo "launch must not run" >&2; return 99 ;;
        *) command python3 "$@"; return ;;
    esac
    printf '%s\n' "$*" >> "$TEST_SCRATCH/adapter-args"
    jq -nc --arg h "$FAKE_HANDOFF" --arg a "${FAKE_APP_HOST:-desktop}" --arg note "${FAKE_QUEUE_NOTE:-}" '{schema_version:1,task_creation_outcome:"created",
      provider_task_id:"thread-new",launch_receipt_persisted:true,turn_outcome:"queued",errors:[],
      handoff:$h,app_host:$a,queue:{status:"queued"},wake:{status:"requested"},confirm:{status:$h}}
      + (if $note != "" then {queue_note:$note,queue:{status:"ambiguous"},turn_outcome:"not-started"} else {} end)'
}
'''


class StartFlowShellTests(unittest.TestCase):
    def start(self, handoff, app_host="desktop", extra="", env=None):
        code = ADAPTER_FAKE + extra + '''
rc=0; out="$(_launch_app_owned_codex --agent codex --app-hosted "$TEST_SCRATCH" -m "first task" --json)" || rc=$?
rec="$(_task_record_file codex "$host_id" thread-new)"
jq -nc --argjson out "$out" --argjson rc "$rc" --slurpfile rec "$rec" --rawfile args "$TEST_SCRATCH/adapter-args" \
   '{out:$out, rc:$rc, rec:$rec[0], args:$args}'
'''
        result = shell(code, {"FAKE_HANDOFF": handoff, "FAKE_APP_HOST": app_host, **(env or {})})
        self.assertEqual(0, result.returncode, result.stderr)
        return json.loads(result.stdout)

    def test_confirmed_start_exits_zero_and_records_desktop(self):
        got = self.start("confirmed")
        self.assertEqual(0, got["rc"])
        self.assertEqual(("confirmed", "desktop", True), (got["out"]["handoff"], got["out"]["app_host"], got["out"]["app_hosted"]))
        self.assertEqual("desktop", got["rec"]["app_host"])
        self.assertIn("--message first task", got["args"])
        self.assertEqual({"status": "requested"}, got["out"]["wake"])
        self.assertEqual({"status": "queued"}, got["out"]["queue"])

    def test_unconfirmed_exits_nonzero_and_says_wake_app_not_start(self):
        got = self.start("unconfirmed")
        self.assertEqual(75, got["rc"])
        self.assertIn("Do not re-run start", got["out"]["next_step"])
        self.assertIn("cctrl session wake-app thread-new", got["out"]["next_step"])
        self.assertEqual("desktop", got["rec"]["app_host"])

    def test_app_not_running_is_a_clear_status_and_desktop(self):
        got = self.start("app-not-running")
        self.assertEqual(75, got["rc"])
        self.assertEqual("app-not-running", got["out"]["handoff"])
        self.assertEqual("desktop", got["rec"]["app_host"])

    def test_release_timeout_stays_daemon(self):
        got = self.start("release-timeout", app_host="daemon")
        self.assertEqual(75, got["rc"])
        self.assertEqual("daemon", got["rec"]["app_host"])

    def test_unqueued_first_message_exits_75_and_shows_the_queue_note(self):
        # Verify F1: the app took the chat but the first message did not queue.
        note = "the chat moved to the desktop app, but the first message was not queued (queue ambiguous)"
        got = self.start("confirmed-bootstrap-unqueued", env={"FAKE_QUEUE_NOTE": note})
        self.assertEqual(75, got["rc"])
        self.assertEqual(("confirmed-bootstrap-unqueued", "desktop"), (got["out"]["handoff"], got["rec"]["app_host"]))
        self.assertEqual(note, got["out"]["queue_note"])
        self.assertIn("Do not re-run start", got["out"]["next_step"])

    def test_unqueued_first_message_human_output_prints_the_note(self):
        code = ADAPTER_FAKE + '''
rc=0; _launch_app_owned_codex --agent codex --app-hosted "$TEST_SCRATCH" -m "first task" || rc=$?
echo "rc=$rc"
'''
        result = shell(code, {"FAKE_HANDOFF": "confirmed-bootstrap-unqueued", "FAKE_QUEUE_NOTE": "QUEUE-NOTE-TEXT"})
        self.assertIn("Handoff to the desktop app: confirmed-bootstrap-unqueued", result.stdout, result.stderr)
        self.assertIn("First message: QUEUE-NOTE-TEXT", result.stdout)
        self.assertIn("rc=75", result.stdout)

    def test_unqueued_first_message_with_a_live_tmux_owner_is_unconfirmed(self):
        got = self.start("confirmed-bootstrap-unqueued", extra="FAKE_TMUX_OWNER=thread-new\n", env={"FAKE_QUEUE_NOTE": "n"})
        self.assertEqual(("unconfirmed", 75), (got["out"]["handoff"], got["rc"]))

    def test_release_failed_stays_daemon_and_exits_75(self):
        got = self.start("release-failed", app_host="daemon")
        self.assertEqual((75, "release-failed"), (got["rc"], got["out"]["handoff"]))
        self.assertEqual("daemon", got["rec"]["app_host"])
        self.assertIn("stayed on the daemon", got["out"]["next_step"])

    def test_bootstrap_failed_next_step_follows_the_real_app_host(self):
        # Verify3 N2: an error after the release is bootstrap-failed with app_host: desktop.
        got = self.start("bootstrap-failed", app_host="daemon")
        self.assertEqual((75, "daemon"), (got["rc"], got["rec"]["app_host"]))
        self.assertIn("stayed on the daemon", got["out"]["next_step"])
        got = self.start("bootstrap-failed", app_host="desktop")
        self.assertEqual((75, "desktop"), (got["rc"], got["rec"]["app_host"]))
        self.assertNotIn("stayed on the daemon", got["out"]["next_step"])
        self.assertIn("app_host: desktop", got["out"]["next_step"])
        self.assertIn("cctrl session wake-app thread-new", got["out"]["next_step"])

    def test_refusals_exit_65(self):
        for handoff in ("archived", "foreign-writer"):
            got = self.start(handoff)
            self.assertEqual(65, got["rc"], handoff)
            self.assertEqual("desktop", got["rec"]["app_host"])

    def test_missing_app_host_fails_closed_to_desktop(self):
        got = self.start("confirmed", app_host="bogus")
        self.assertEqual("desktop", got["rec"]["app_host"])

    def test_live_tmux_owner_downgrades_confirmed(self):
        got = self.start("confirmed", extra="FAKE_TMUX_OWNER=thread-new\n")
        self.assertEqual(("unconfirmed", 75), (got["out"]["handoff"], got["rc"]))
        self.assertIn("tmux", got["out"]["handoff_reason"])

    def test_live_process_downgrades_confirmed(self):
        got = self.start("confirmed", extra="FAKE_PROCESS_OWNER=thread-new\n")
        self.assertEqual("unconfirmed", got["out"]["handoff"])

    def test_app_hosted_selects_the_app_owned_path(self):
        result = shell('_start_requests_app_owned --agent codex --app-hosted /tmp && echo yes; '
                       '_start_requests_app_owned --name --app-hosted /tmp || echo no')
        self.assertEqual("yes\nno\n", result.stdout, result.stderr)

    def test_plain_app_owned_still_records_daemon(self):
        code = r'''
python3() { case "$*" in *codex_app_server.py\ launch*) jq -nc '{schema_version:1,task_creation_outcome:"created",provider_task_id:"thread-old",launch_receipt_persisted:true,turn_outcome:"not-requested",errors:[]}' ;; *) command python3 "$@" ;; esac; }
out="$(_launch_app_owned_codex --agent codex --app-owned "$TEST_SCRATCH" --json)" || exit 9
jq -e '.app_hosted == null and .handoff == null' <<< "$out" >/dev/null || exit 8
jq -r .app_host "$(_task_record_file codex "$host_id" thread-old)"
'''
        result = shell(code)
        self.assertEqual((0, "daemon\n"), (result.returncode, result.stdout), result.stderr)


WAKE_FAKE = r'''
python3() {
    case "$*" in *codex_handoff.py\ wake-app*) ;; *) command python3 "$@"; return ;; esac
    printf 'ran\n' >> "$TEST_SCRATCH/wake-helper-ran"
    jq -nc --arg h "$FAKE_HANDOFF" '{schema_version:1,provider_task_id:"thread-a",handoff:$h,reason:"fake"}'
    [[ "$FAKE_HANDOFF" == confirmed ]]
}
# An app-hosted chat (P2 start records desktop); F5 tests pass FAKE_APP_HOST=daemon.
_task_register_app_owned_launch thread-a /tmp "${FAKE_APP_HOST:-desktop}" || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
'''


class WakeAppShellTests(unittest.TestCase):
    def run_wake(self, handoff, extra="", app_host="desktop"):
        code = WAKE_FAKE + extra + '''
rc=0; out="$(_session_wake_app thread-a --json)" || rc=$?
ran=no; [[ -s "$TEST_SCRATCH/wake-helper-ran" ]] && ran=yes
jq -nc --argjson out "$out" --argjson rc "$rc" --slurpfile rec "$rec" --arg ran "$ran" '{out:$out, rc:$rc, rec:$rec[0], helper_ran:$ran}'
'''
        result = shell(code, {"FAKE_HANDOFF": handoff, "FAKE_APP_HOST": app_host})
        self.assertEqual(0, result.returncode, result.stderr)
        return json.loads(result.stdout)

    def test_confirmed_marks_desktop_and_exits_zero(self):
        got = self.run_wake("confirmed")
        self.assertEqual((0, "desktop"), (got["rc"], got["rec"]["app_host"]))
        self.assertEqual("desktop", got["out"]["app_host"])

    def test_unconfirmed_exits_75_and_still_keeps_the_daemon_away(self):
        got = self.run_wake("unconfirmed")
        self.assertEqual((75, "desktop"), (got["rc"], got["rec"]["app_host"]))

    def test_archived_is_refused_and_recorded(self):
        got = self.run_wake("archived")
        self.assertEqual(65, got["rc"])
        self.assertEqual("archived", got["rec"]["lifecycle_state"])
        self.assertEqual("desktop", got["rec"]["app_host"])

    def test_daemon_hosted_chat_is_refused_before_any_wake(self):
        # P2 verify F5: wake-app only wakes app-hosted chats; a daemon-tagged one is refused
        # (65), the helper never runs, and the record keeps app_host: daemon.
        for handoff in ("confirmed", "unconfirmed"):
            got = self.run_wake(handoff, app_host="daemon")
            self.assertEqual((65, "not-app-hosted"), (got["rc"], got["out"]["handoff"]), handoff)
            self.assertEqual("no", got["helper_ran"], handoff)
            self.assertEqual("daemon", got["rec"]["app_host"], handoff)

    def test_daemon_hosted_refusal_human_output(self):
        code = WAKE_FAKE + '''
rc=0; _session_wake_app thread-a 2>&1 || rc=$?
echo "rc=$rc"
'''
        result = shell(code, {"FAKE_HANDOFF": "confirmed", "FAKE_APP_HOST": "daemon"})
        self.assertIn("not-app-hosted", result.stdout, result.stderr)
        self.assertIn("rc=65", result.stdout)

    def test_untagged_chat_keeps_the_p2_behaviour(self):
        code = WAKE_FAKE + '''
jq 'del(.app_host)' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
rc=0; out="$(_session_wake_app thread-a --json)" || rc=$?
echo "rc=$rc handoff=$(jq -r .handoff <<< "$out")"
'''
        result = shell(code, {"FAKE_HANDOFF": "confirmed"})
        self.assertEqual("rc=0 handoff=confirmed\n", result.stdout, result.stderr)

    def test_live_tmux_owner_downgrades(self):
        got = self.run_wake("confirmed", "FAKE_TMUX_OWNER=thread-a\n")
        self.assertEqual(("unconfirmed", 75), (got["out"]["handoff"], got["rc"]))

    def test_bad_id_is_usage(self):
        result = shell("rc=0; _session_wake_app 'bad id!' || rc=$?; echo rc=$rc")
        self.assertIn("rc=64", result.stdout)


class ArchiveRegistryMarkTests(unittest.TestCase):
    """Archive fix (d): one supported observe event, idempotent, no owner change."""

    def test_mark_is_idempotent_and_keeps_the_owner(self):
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
_task_mark_codex_archived thread-a "first" || exit 41
first="$(cat "$rec")"
_task_mark_codex_archived thread-a "second" || exit 42
[[ "$(cat "$rec")" == "$first" ]] || exit 43
jq -c '{state:.lifecycle_state, owner:.control_owner, runtime:.execution_runtime, app_host:.app_host,
        events:[.registry_event_ids[] | select(startswith("codex-archive-state:"))] | length,
        observed:[.lifecycle_observations[]? | select(.event_name=="codex-archived-observed")] | length}' "$rec"
'''
        result = shell(code)
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual({"state": "archived", "owner": "app", "runtime": "app-server", "app_host": "desktop",
                          "events": 1, "observed": 1}, json.loads(result.stdout))

    def test_event_id_is_stable_for_a_record_and_counts_transitions(self):
        # Verify F2: a repeated identical observation gets the same id (a duplicate); each
        # transition gets the next counter, so a re-archive is a new event.
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
a="$(_task_codex_archive_event_id "$rec" "$host_id" thread-a archived)"
b="$(_task_codex_archive_event_id "$rec" "$host_id" thread-a archived)"
_task_mark_codex_archived thread-a "first" || exit 41
c="$(_task_codex_archive_event_id "$rec" "$host_id" thread-a active)"
jq -nc --arg a "$a" --arg b "$b" --arg c "$c" --arg host "$host_id" '{same:($a==$b), a:($a|ltrimstr("codex-archive-state:"+$host+":")), c:($c|ltrimstr("codex-archive-state:"+$host+":"))}'
'''
        result = shell(code)
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual({"same": True, "a": "thread-a:00000001:archived", "c": "thread-a:00000002:active"},
                         json.loads(result.stdout))

    def test_active_is_never_written_over_a_closed_record(self):
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
jq '.lifecycle_state="closed"' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
rc=0; _task_mark_codex_active thread-a || rc=$?
echo "rc=$rc state=$(jq -r .lifecycle_state "$rec")"
'''
        result = shell(code)
        self.assertEqual("rc=1 state=closed\n", result.stdout, result.stderr)

    def test_closed_or_released_record_gets_no_lifecycle_write(self):
        # Re-verify R1 and M6: neither archived nor active is written over closed or released.
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
for final in closed released; do
    jq --arg s "$final" '.lifecycle_state=$s' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
    before="$(cat "$rec")"
    a=0; _task_mark_codex_archived thread-a || a=$?
    b=0; _task_mark_codex_active thread-a || b=$?
    same=no; [[ "$(cat "$rec")" == "$before" ]] && same=yes
    echo "$final archived_rc=$a active_rc=$b state=$(jq -r .lifecycle_state "$rec") unchanged=$same"
done
'''
        result = shell(code)
        self.assertEqual("closed archived_rc=0 active_rc=1 state=closed unchanged=yes\n"
                         "released archived_rc=0 active_rc=1 state=released unchanged=yes\n",
                         result.stdout, result.stderr)

    def test_a_close_between_the_read_and_the_write_is_not_overwritten(self):
        # Re-verify R4: the state is read again inside the registry lock. The event id step
        # runs between the first read and the apply; closing the record there simulates the race.
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
_task_mark_codex_archived thread-a || exit 41
eval "orig_$(declare -f _task_codex_archive_event_id)"
_task_codex_archive_event_id() {
    jq '.lifecycle_state="closed"' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
    orig__task_codex_archive_event_id "$@"
}
rc=0; _task_mark_codex_active thread-a || rc=$?
echo "rc=$rc state=$(jq -r .lifecycle_state "$rec") active_events=$(jq '[.registry_event_ids[] | select(endswith(":active"))] | length' "$rec")"
'''
        result = shell(code)
        self.assertEqual("rc=1 state=closed active_events=0\n", result.stdout, result.stderr)

    def test_apply_guard_refuses_without_writing(self):
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
key="${rec##*/}"; key="${key%.json}"
before="$(cat "$rec")"
ev="$TEST_SCRATCH/ev.json"
jq -n --arg id thread-a --arg host "$host_id" '{version:1,event_id:"guard-test",event_type:"observe",provider:"codex",
  provider_task_id:$id,host_id:$host,source:"test",source_instance_id:$id,source_sequence:null,source_cursor:null,
  expected_record_digest:null,observed_at:"2026-12-07T00:00:00Z",
  payload:{authority_class:"authoritative",lifecycle_state:"closed",lifecycle_event:"x",reason:"x"}}' > "$ev"
out="$(_task_registry_apply_event "$key" "$ev" '.lifecycle_state == "archived"')"
same=no; [[ "$(cat "$rec")" == "$before" ]] && same=yes
echo "$(jq -c . <<< "$out") unchanged=$same"
'''
        result = shell(code)
        self.assertEqual('{"status":"guard-refused","lifecycle_state":"active"} unchanged=yes\n',
                         result.stdout, result.stderr)

    def test_guard_refused_mark_that_would_still_write_fails(self):
        # Verify3 N1 (mutant V3): the lock saw a state that still needs the write, so the
        # caller must hear "not marked" (rc 1), never a silent success.
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
before="$(cat "$rec")"
_task_registry_apply_event() { printf '%s' '{"status":"guard-refused","lifecycle_state":"active"}'; }
rc=0; _task_mark_codex_archived thread-a "race" || rc=$?
same=no; [[ "$(cat "$rec")" == "$before" ]] && same=yes
echo "rc=$rc unchanged=$same"
'''
        result = shell(code)
        self.assertEqual("rc=1 unchanged=yes\n", result.stdout, result.stderr)

    def test_no_record_is_a_no_op(self):
        result = shell('_task_mark_codex_archived thread-zzz && ls "$CCTRL_SESSION_METADATA_DIR" | grep -c task- || true')
        self.assertEqual("0\n", result.stdout, result.stderr)


DELIVERY_PRELUDE = r'''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
python3() {
    case "$*" in *codex_peer_delivery.py*) ;; *) command python3 "$@"; return ;; esac
    printf '%s\n' "$*" >> "$TEST_SCRATCH/helper-args"
    if [[ "${FAKE_ARCHIVED:-}" == yes ]]; then
        printf '%s' '{"status":"failed","reason":"thread is archived","archived":true}'; return 1
    fi
    case "$*" in
        *--verify-only*|*--dry-run*) ;;
        *) if [[ "${FAKE_DELIVER_OK:-}" == yes ]]; then
               printf '%s' '{"status":"accepted","turn_id":"turn-1","archive_state":"unknown"}'; return 0
           fi ;;
    esac
    case "$*" in
        *--verify-only*) printf '%s' '{"status":"verified","reason":"exact thread and cwd checked"}' ;;
        *--dry-run*) printf '%s' '{"status":"dry-run","reason":"dry run; ready to queue for the desktop app"}' ;;
        *) printf '%s' '{"status":"failed","reason":"App Server returned a JSON-RPC error for thread/queue/add: boom","error":{"code":72,"phase":"request:thread/queue/add","reason":"boom"}}'; return 1 ;;
    esac
}
_peer_init
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false; PEER_DELIVER_ERROR=""
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp","capabilities":["mailbox","app-server"]}'
m='[{"id":"m","to":"a","from":"user","status":"queued","created_at":"2026-01-01T00:00:00Z"}]'
# The doorbell push gate and ring cap are covered elsewhere; open them here.
_peer_push_allowed() { PEER_PUSH_ELIGIBLE_IDS=""; return 0; }
_peer_doorbell_push_cap_ok() { return 0; }
'''


# Writes the scratch Codex state db: 1 archived, 0 not, garbage = unreadable, absent = no db,
# nocol = a threads table with no archived column.
STATE_DB = r'''
set_db() {
    command python3 - "$CODEX_HOME/state_5.sqlite" "$1" <<'PY'
import os, sqlite3, sys
path, value = sys.argv[1], sys.argv[2]
if os.path.exists(path):
    os.unlink(path)
if value == "garbage":
    open(path, "w").write("not a sqlite db")
elif value == "nocol":
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived_at TEXT)")
    con.execute("INSERT INTO threads VALUES ('thread-a', NULL)")
    con.commit()
    con.close()
elif value != "absent":
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, archived INTEGER NOT NULL DEFAULT 0)")
    con.execute("INSERT INTO threads VALUES ('thread-a', ?)", (int(value),))
    con.commit()
    con.close()
PY
}
state() { jq -r .lifecycle_state "$rec"; }
deliver() { _peer_app_deliver_locked "$p" "$m" body '' || true; }
'''


class ArchiveRecoveryShellTests(unittest.TestCase):
    """Verify F2: the registry archive mark is lifted only when the Codex state db says not archived."""

    def run_code(self, code):
        result = shell(DELIVERY_PRELUDE + STATE_DB + code)
        self.assertEqual(0, result.returncode, result.stderr)
        return result

    def test_archive_then_unarchive_recovers_and_delivers(self):
        result = self.run_code('''
set_db 1
a="$(FAKE_ARCHIVED=yes deliver)"
s1="$(state)"
set_db 0
b="$(FAKE_DELIVER_OK=yes deliver)"
jq -nc --argjson a "$a" --argjson b "$b" --arg s1 "$s1" --arg s2 "$(state)" \
  --slurpfile rec "$rec" '{a:$a.reason, s1:$s1, b:$b.status, s2:$s2,
  names:[$rec[0].lifecycle_observations[] | .event_name]}'
''')
        got = json.loads(result.stdout)
        self.assertEqual(("thread is archived", "archived"), (got["a"], got["s1"]))
        self.assertEqual(("nudged", "active"), (got["b"], got["s2"]), result.stderr)
        self.assertIn("codex-unarchived-observed", got["names"])

    def test_every_gate_rechecks_through_the_verify(self):
        # Register, sender binding and reachability share _peer_app_owned_verify with delivery.
        result = self.run_code('''
set_db 1
_task_mark_codex_archived thread-a || exit 41
rc=0; _peer_app_owned_verify thread-a /tmp || rc=$?
echo "archived rc=$rc flag=$PEER_APP_VERIFY_ARCHIVED state=$(state)"
set_db 0
rc=0; _peer_app_owned_verify thread-a /tmp || rc=$?
echo "unarchived rc=$rc flag=$PEER_APP_VERIFY_ARCHIVED state=$(state)"
''')
        self.assertEqual("archived rc=1 flag=true state=archived\nunarchived rc=0 flag=false state=active\n",
                         result.stdout)

    def test_archive_unarchive_rearchive_records_each_transition(self):
        result = self.run_code('''
set_db 1
FAKE_ARCHIVED=yes deliver >/dev/null
set_db 0
FAKE_DELIVER_OK=yes deliver >/dev/null
set_db 1
FAKE_ARCHIVED=yes deliver >/dev/null
FAKE_ARCHIVED=yes deliver >/dev/null
jq -c '{state:.lifecycle_state,
        ids:[.registry_event_ids[] | select(startswith("codex-archive-state:")) | split(":")[-2:] | join(":")],
        names:[.lifecycle_observations[] | select(.source=="cctrl-peer-delivery") | .event_name]}' "$rec"
''')
        got = json.loads(result.stdout)
        self.assertEqual("archived", got["state"])
        self.assertEqual(["00000001:archived", "00000002:active", "00000003:archived"], got["ids"])
        self.assertEqual(2, got["names"].count("codex-archived-observed"))
        self.assertEqual(1, got["names"].count("codex-unarchived-observed"))

    def test_unreadable_or_missing_state_keeps_archived(self):
        result = self.run_code('''
_task_mark_codex_archived thread-a || exit 41
for db in garbage absent 1; do
    set_db "$db"
    out="$(FAKE_DELIVER_OK=yes deliver)"
    echo "$db $(jq -r .reason <<< "$out") $(state) helper=$([[ -s "$TEST_SCRATCH/helper-args" ]] && echo ran || echo no)"
done
''')
        self.assertEqual("garbage thread is archived archived helper=no\n"
                         "absent thread is archived archived helper=no\n"
                         "1 thread is archived archived helper=no\n", result.stdout)

    def test_missing_archived_column_keeps_the_mark_and_says_unknown(self):
        # Re-verify R2: no archived column is unknown, so the mark stays.
        result = self.run_code('''
_task_mark_codex_archived thread-a || exit 41
set_db nocol
echo "helper=$(command python3 "$SCRIPT_DIR/lib/codex_handoff.py" archive-state thread-a --codex-home "$CODEX_HOME" | jq -r .archive_state)"
rc=0; _peer_app_owned_verify thread-a /tmp || rc=$?
echo "rc=$rc flag=$PEER_APP_VERIFY_ARCHIVED state=$(state)"
''')
        self.assertEqual("helper=unknown\nrc=1 flag=true state=archived\n", result.stdout)

    def test_closed_or_released_record_is_not_resurrected_by_archive_then_unarchive(self):
        # Re-verify R1: archived observed, then unarchived, never turns a final record active.
        result = self.run_code('''
for final in closed released; do
    jq --arg s "$final" '.lifecycle_state=$s' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
    set_db 1
    _task_mark_codex_archived thread-a "wake-app found the chat archived" || exit 41
    a="$(state)"
    set_db 0
    rc=0; _peer_app_owned_verify thread-a /tmp || rc=$?
    echo "$final after-mark=$a after-recheck=$(state) verify_rc=$rc marks=$(jq '[.registry_event_ids[] | select(startswith("codex-archive-state:"))] | length' "$rec")"
done
''')
        # closed stays refused. released keeps the result of its own, unchanged gate (the
        # verify refuses only archived and closed); neither is marked archived or lifted to active.
        self.assertEqual("closed after-mark=closed after-recheck=closed verify_rc=1 marks=0\n"
                         "released after-mark=released after-recheck=released verify_rc=0 marks=0\n",
                         result.stdout)

    def test_a_failed_active_write_keeps_the_archived_refusal(self):
        # Re-verify M2: the db says not archived but the write fails; the refusal says archived.
        result = self.run_code('''
_task_mark_codex_archived thread-a || exit 41
set_db 0
_task_mark_codex_active() { return 1; }
rc=0; _peer_app_owned_verify thread-a /tmp || rc=$?
echo "rc=$rc flag=$PEER_APP_VERIFY_ARCHIVED reason=$(jq -r .reason <<< "$PEER_APP_VERIFY_OUT") state=$(state)"
''')
        self.assertEqual("rc=1 flag=true reason=thread is archived state=archived\n", result.stdout)

    def test_unknown_archive_state_reaches_the_result_json(self):
        # Open question 6: unknown still fails open, and the result says so.
        result = self.run_code('''
FAKE_DELIVER_OK=yes deliver
''')
        got = json.loads(result.stdout)
        self.assertEqual(("nudged", "unknown"), (got["status"], got["archive_state"]))


class RecoverAppOwnedShellTests(unittest.TestCase):
    """Verify F3: recover-app-owned honours an --app-hosted receipt and never records daemon for it."""

    def recover(self, app_hosted, pre=""):
        code = r'''
python3() {
    case "$*" in *codex_app_server.py\ recover*) ;; *) command python3 "$@"; return ;; esac
    jq -nc '{schema_version:1,provider_task_id:"thread-r",verified:true,errors:[]}'
}
dir="$(_task_app_owned_receipt_dir)"; _cctrl_data_mkdir "$dir" || exit 40
jq -n --argjson hosted "$FAKE_HOSTED" '{schema_version:1,kind:"cctrl-app-owned-launch-receipt",provider:"codex",
  provider_task_id:"thread-r",cwd:"/tmp",created_at:"2026-12-07T00:00:00Z"} + (if $hosted then {app_hosted:true} else {} end)' \
  > "$dir/receipt.test"
''' + pre + '''
rc=0; _session_recover_app_owned thread-r --json >/dev/null || rc=$?
echo "rc=$rc app_host=$(jq -r .app_host "$(_task_record_file codex "$host_id" thread-r)")"
'''
        result = shell(code, {"FAKE_HOSTED": "true" if app_hosted else "false"})
        self.assertEqual(0, result.returncode, result.stderr)
        return result.stdout.strip()

    def test_app_hosted_receipt_records_desktop(self):
        self.assertEqual("rc=0 app_host=desktop", self.recover(True))

    def test_app_hosted_receipt_overrides_an_existing_daemon_record(self):
        pre = "_task_register_app_owned_launch thread-r /tmp daemon || exit 41\n"
        self.assertEqual("rc=0 app_host=desktop", self.recover(True, pre))

    def test_plain_receipt_records_daemon(self):
        self.assertEqual("rc=0 app_host=daemon", self.recover(False))

    def test_plain_receipt_keeps_an_existing_desktop_record_desktop(self):
        # Re-verify R3 (M4): a plain receipt never turns a desktop chat into a daemon one.
        pre = "_task_register_app_owned_launch thread-r /tmp desktop || exit 41\n"
        self.assertEqual("rc=0 app_host=desktop", self.recover(False, pre))

    def test_failed_desktop_write_exits_74(self):
        # Re-verify M5: a failed desktop write is a registry persistence failure.
        pre = ("_task_register_app_owned_launch thread-r /tmp daemon || exit 41\n"
               "_task_set_app_host() { return 1; }\n")
        self.assertEqual("rc=74 app_host=daemon", self.recover(True, pre))


class DeliveryShellTests(unittest.TestCase):
    def test_archived_says_so_shows_the_error_and_marks_the_registry(self):
        code = DELIVERY_PRELUDE + '''
out="$(_peer_app_deliver_locked "$p" "$m" body '' || true)"
jq -nc --argjson out "$out" --slurpfile rec "$rec" '{out:$out, state:$rec[0].lifecycle_state}'
'''
        result = shell(code, {"FAKE_ARCHIVED": "yes"})
        self.assertEqual(0, result.returncode, result.stderr)
        got = json.loads(result.stdout)
        self.assertEqual(("failed", "thread is archived"), (got["out"]["status"], got["out"]["reason"]))
        self.assertEqual("thread is archived", got["out"]["error"]["reason"])
        self.assertEqual("archived", got["state"])

    def test_registry_already_archived_refuses_without_the_helper(self):
        code = DELIVERY_PRELUDE + '''
_task_mark_codex_archived thread-a || exit 41
out="$(_peer_app_deliver_locked "$p" "$m" body '' || true)"
jq -c --arg ran "$([[ -s "$TEST_SCRATCH/helper-args" ]] && echo yes || echo no)" '. + {helper_ran:$ran}' <<< "$out"
'''
        result = shell(code)
        got = json.loads(result.stdout)
        self.assertEqual("thread is archived", got["reason"], result.stderr)
        self.assertEqual("no", got["helper_ran"])

    def test_real_error_reaches_the_result_json(self):
        code = DELIVERY_PRELUDE + '''
_peer_app_deliver_locked "$p" "$m" body '' || true
'''
        result = shell(code)
        got = json.loads(result.stdout)
        self.assertEqual("failed", got["status"])
        self.assertEqual("request:thread/queue/add", got["error"]["phase"])
        self.assertIn("thread/queue/add", got["reason"])

    def test_server_error_detail_is_bounded(self):
        # P2 verify F6: a huge JSON-RPC error object cannot bloat the `peer deliver` JSON.
        code = DELIVERY_PRELUDE + '''
python3() {
    case "$*" in *codex_peer_delivery.py*) ;; *) command python3 "$@"; return ;; esac
    case "$*" in *--verify-only*) printf '%s' '{"status":"verified"}'; return 0 ;; esac
    command python3 -c 'import json; print(json.dumps({"status":"failed","reason":"boom","error":{"code":72,
        "phase":"request:thread/queue/add","reason":"r"*5000,"details":{"data":"d"*50000,"more":["x"*900]*40}}}))'
    return 1
}
_peer_app_deliver_locked "$p" "$m" body '' || true
'''
        result = shell(code)
        got = json.loads(result.stdout)
        self.assertLess(len(result.stdout), 3000, result.stderr)
        self.assertEqual(("failed", "request:thread/queue/add", 72),
                         (got["status"], got["error"]["phase"], got["error"]["code"]))
        self.assertTrue(got["error"]["truncated"])
        self.assertNotIn("details", got["error"])
        self.assertTrue(got["error"]["reason"].endswith("...[truncated]"))

    def test_small_server_error_is_kept_whole(self):
        code = DELIVERY_PRELUDE + '''
_peer_app_deliver_locked "$p" "$m" body '' || true
'''
        got = json.loads(shell(code).stdout)
        self.assertEqual({"code": 72, "phase": "request:thread/queue/add", "reason": "boom"}, got["error"])

    def test_app_wake_detail_reaches_the_reason(self):
        code = DELIVERY_PRELUDE + '''
python3() {
    case "$*" in
        *codex_peer_delivery.py*--verify-only*) printf '%s' '{"status":"verified"}' ;;
        *codex_peer_delivery.py*) printf '%s' '{"status":"queued-app","reason":"queued"}' ;;
        *app_host.py\\ wake*) printf '%s' '{"status":"skipped","reason":"app-not-running","detail":"the ChatGPT desktop app is not running; cctrl never starts it, so the message waits"}' ;;
        *) command python3 "$@" ;;
    esac
}
_peer_app_deliver_locked "$p" "$m" body '' || true
'''
        result = shell(code)
        got = json.loads(result.stdout)
        self.assertEqual("nudged", got["status"], result.stderr)
        self.assertEqual("queued for the desktop app; wake skipped: app-not-running (the ChatGPT desktop app is not running;"
                         " cctrl never starts it, so the message waits)", got["reason"])

    def test_dry_run_runs_the_helper_checks_and_says_archived(self):
        code = DELIVERY_PRELUDE + '''
_peer_deliver_one_locked "$p" "$m" true true false false '' || true
'''
        result = shell(code, {"FAKE_ARCHIVED": "yes"})
        got = json.loads(result.stdout)
        self.assertEqual(("failed", "thread is archived"), (got["status"], got["reason"]), result.stderr)
        self.assertTrue(got["dry_run"])

    def test_dry_run_passes_with_dry_run_flag_and_writes_nothing(self):
        code = DELIVERY_PRELUDE + '''
before="$(cat "$rec")"
out="$(_peer_deliver_one_locked "$p" "$m" true true false false '' || true)"
jq -c --arg same "$([[ "$(cat "$rec")" == "$before" ]] && echo yes || echo no)" \
    --rawfile args "$TEST_SCRATCH/helper-args" '. + {record_same:$same, helper_args:$args}' <<< "$out"
'''
        result = shell(code)
        got = json.loads(result.stdout)
        self.assertEqual("dry-run", got["status"], result.stderr)
        self.assertEqual("yes", got["record_same"])
        self.assertIn("--dry-run", got["helper_args"])
        self.assertNotIn("--verify-only", got["helper_args"])


if __name__ == "__main__":
    unittest.main()
