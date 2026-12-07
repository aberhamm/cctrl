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

    def test_queue_failure_still_wakes_and_reports_it(self):
        system = self.system()
        client = FakeClient(system, self.codex_home, queue_fails=True)
        result = self.handoff(client, message="x")
        self.assertEqual("ambiguous", result["queue"]["status"])
        self.assertEqual("confirmed", result["handoff"])
        self.assertIn("queue_note", result)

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
        env = dict(os.environ, CCTRL_NO_MAIN="1", CCTRL_DATA_DIR=scratch, CCTRL_SESSION_METADATA_DIR=sessions,
                   TEST_SCRATCH=scratch, CCTRL_CODEX_OPEN_BIN="/usr/bin/false")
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
    jq -nc --arg h "$FAKE_HANDOFF" --arg a "${FAKE_APP_HOST:-desktop}" '{schema_version:1,task_creation_outcome:"created",
      provider_task_id:"thread-new",launch_receipt_persisted:true,turn_outcome:"queued",errors:[],
      handoff:$h,app_host:$a,queue:{status:"queued"},wake:{status:"requested"},confirm:{status:$h}}'
}
'''


class StartFlowShellTests(unittest.TestCase):
    def start(self, handoff, app_host="desktop", extra=""):
        code = ADAPTER_FAKE + extra + '''
rc=0; out="$(_launch_app_owned_codex --agent codex --app-hosted "$TEST_SCRATCH" -m "first task" --json)" || rc=$?
rec="$(_task_record_file codex "$host_id" thread-new)"
jq -nc --argjson out "$out" --argjson rc "$rc" --slurpfile rec "$rec" --rawfile args "$TEST_SCRATCH/adapter-args" \
   '{out:$out, rc:$rc, rec:$rec[0], args:$args}'
'''
        result = shell(code, {"FAKE_HANDOFF": handoff, "FAKE_APP_HOST": app_host})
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
    jq -nc --arg h "$FAKE_HANDOFF" '{schema_version:1,provider_task_id:"thread-a",handoff:$h,reason:"fake"}'
    [[ "$FAKE_HANDOFF" == confirmed ]]
}
_task_register_app_owned_launch thread-a /tmp daemon || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
'''


class WakeAppShellTests(unittest.TestCase):
    def run_wake(self, handoff, extra=""):
        code = WAKE_FAKE + extra + '''
rc=0; out="$(_session_wake_app thread-a --json)" || rc=$?
jq -nc --argjson out "$out" --argjson rc "$rc" --slurpfile rec "$rec" '{out:$out, rc:$rc, rec:$rec[0]}'
'''
        result = shell(code, {"FAKE_HANDOFF": handoff})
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
        self.assertEqual("daemon", got["rec"]["app_host"])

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
        events:[.registry_event_ids[] | select(startswith("codex-archived:"))] | length,
        observed:[.lifecycle_observations[]? | select(.event_name=="codex-archived-observed")] | length}' "$rec"
'''
        result = shell(code)
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual({"state": "archived", "owner": "app", "runtime": "app-server", "app_host": "desktop",
                          "events": 1, "observed": 1}, json.loads(result.stdout))

    def test_reapplying_the_same_event_is_a_duplicate(self):
        code = '''
_task_register_app_owned_launch thread-a /tmp desktop || exit 40
rec="$(_task_record_file codex "$host_id" thread-a)"
_task_mark_codex_archived thread-a "first sighting" || exit 41
# Force the writer past its "already archived" shortcut: the reducer itself must call a
# later sighting (other reason) a duplicate.
jq '.lifecycle_state="active"' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
_task_mark_codex_archived thread-a "second sighting" || exit 42
jq -r '.lifecycle_state' "$rec"
'''
        result = shell(code)
        self.assertEqual((0, "active\n"), (result.returncode, result.stdout), result.stderr)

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
