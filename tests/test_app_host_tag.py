"""Plan 123 P1b: `cctrl session tag-daemon-hosted`, the one-off migration that tags
provably daemon-started Codex records `app_host: daemon`.

Everything runs against a fake data folder and fake `lsof` / `ps` scripts on PATH.
Nothing here touches a live daemon, the desktop app, a chat or the real `open`.
"""
import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import no_real_tmux  # noqa: F401

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
sys.path.insert(0, str(ROOT / "tests"))
import app_host

APP_SERVER_PID = 333   # the app's own app-server, a child of the app main process
DAEMON_PID = 97800
OTHER_PID = 555        # a CLI process outside the bundle
UNREADABLE_PID = 666   # ps cannot read it

FAKE_LSOF = """#!/bin/sh
# lsof -F p -- <lockfile>: the holder pid comes from $FAKE_LOCKS/<lock name>.holder
name=$(basename "$4")
f="$FAKE_LOCKS/$name.holder"
[ -f "$f" ] || exit 1
echo "p$(cat "$f")"
exit 0
"""

FAKE_PS = """#!/bin/sh
case "$*" in
  *-U*) echo " 111 ${CCTRL_CODEX_APP_BUNDLE}Contents/MacOS/Desk --flag"
        [ -n "$FAKE_NO_DAEMON" ] || echo " 97800 /fake/.codex/packages/app-server-daemon/bin/codex app-server --listen x" ;;
  *ppid=*) case "$4" in 333) echo 111 ;; *) echo 1 ;; esac ;;
  *command=*) case "$4" in
        333) echo "${CCTRL_CODEX_APP_BUNDLE}Contents/Resources/codex app-server" ;;
        97800) echo "/fake/.codex/packages/app-server-daemon/bin/codex app-server --listen x" ;;
        555) echo "/usr/local/bin/codex resume" ;;
        *) exit 1 ;; esac ;;
  *) exit 1 ;;
esac
"""

PRELUDE = '''
source "$1"; SCRIPT_DIR="$2"
host_id="$(_cctrl_host_id)"
mkdir -p "$SESSION_METADATA_DIR/app-owned-launch-receipts"
# A pre-P1 record: the real launch events, then the app_host field removed.
mkrec() {  # id [receipt|noreceipt]
    _task_register_app_owned_launch "$1" /tmp/proj || return 1
    local rec; rec="$(_task_record_file codex "$host_id" "$1")"
    jq -S 'del(.app_host)' "$rec" > "$rec.new" && mv "$rec.new" "$rec"
    if [[ "${2:-receipt}" == receipt ]]; then
        jq -n --arg id "$1" '{schema_version:1,kind:"cctrl-app-owned-launch-receipt",provider:"codex",provider_task_id:$id,cwd:"/tmp/proj"}' \\
            > "$SESSION_METADATA_DIR/app-owned-launch-receipts/receipt.$1"
    fi
}
recfile() { _task_record_file codex "$host_id" "$1"; }
holder() { printf '%s' "$2" > "$FAKE_LOCKS/$1.lock.holder"; : > "$CODEX_HOME/thread-writer-locks/$1.lock"; }
'''


class TagDaemonHostedTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="cctrl-tag-daemon-")
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.sessions = base / "sessions"
        self.sessions.mkdir()
        self.locks = base / "fake-locks"
        self.locks.mkdir()
        self.codex_home = base / "codex"
        (self.codex_home / "thread-writer-locks").mkdir(parents=True)
        self.bundle = str(base / "Desk.app") + "/"
        self.bin = base / "bin"
        self.bin.mkdir()
        for name, body in (("lsof", FAKE_LSOF), ("ps", FAKE_PS)):
            path = self.bin / name
            path.write_text(body)
            path.chmod(path.stat().st_mode | stat.S_IXUSR)
        self.env = dict(os.environ, CCTRL_NO_MAIN="1", CCTRL_DATA_DIR=str(base),
                        CCTRL_SESSION_METADATA_DIR=str(self.sessions),
                        CODEX_HOME=str(self.codex_home), CCTRL_CODEX_APP_BUNDLE=self.bundle,
                        CCTRL_CODEX_OPEN_BIN="/usr/bin/false", FAKE_LOCKS=str(self.locks),
                        PATH=f"{self.bin}:{os.environ['PATH']}")
        for key in ("TMUX", "TMUX_PANE", "CODEX_THREAD_ID", "CODEX_SESSION_ID", "CCTRL_PEER"):
            self.env.pop(key, None)

    def sh(self, code):
        return subprocess.run(["bash", "-c", PRELUDE + code, "test", str(ROOT / "cctrl"), str(ROOT)],
                              env=self.env, text=True, capture_output=True)

    def setup_chats(self):
        result = self.sh(f'''
mkrec t-prov || exit 11
mkrec t-daemon || exit 12; holder t-daemon {DAEMON_PID}
mkrec t-rel || exit 13
# Each handoff signal alone, and both together (evidence copied from a real entry so it is well formed).
mkrec t-rel-id || exit 20
jq '.registry_event_ids += ["handoff:attempt-1"]' "$(recfile t-rel-id)" > "$(recfile t-rel-id).new" && mv "$(recfile t-rel-id).new" "$(recfile t-rel-id)"
mkrec t-rel-ev || exit 21
jq '.ownership_evidence += [(.ownership_evidence[0] | .source = "cctrl-handoff")]' "$(recfile t-rel-ev)" > "$(recfile t-rel-ev).new" && mv "$(recfile t-rel-ev).new" "$(recfile t-rel-ev)"
jq '.registry_event_ids += ["handoff:attempt-1"] | .ownership_evidence += [(.ownership_evidence[0] | .source = "cctrl-handoff")]' "$(recfile t-rel)" > "$(recfile t-rel).new" && mv "$(recfile t-rel).new" "$(recfile t-rel)"
mkrec t-app || exit 14; holder t-app {APP_SERVER_PID}
mkrec t-unknown || exit 15; holder t-unknown {UNREADABLE_PID}
mkrec t-other || exit 16; holder t-other {OTHER_PID}
mkrec t-norcpt noreceipt || exit 17
mkrec t-tagged || exit 18
jq '.app_host = "desktop"' "$(recfile t-tagged)" > "$(recfile t-tagged).new" && mv "$(recfile t-tagged).new" "$(recfile t-tagged)"
mkrec t-nolaunch || exit 19
jq '.registry_event_ids |= map(select(startswith("app-launch:") | not))' "$(recfile t-nolaunch)" > "$(recfile t-nolaunch).new" && mv "$(recfile t-nolaunch).new" "$(recfile t-nolaunch)"
''')
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)

    def run_cmd(self, *args):
        result = self.sh("cmd_session tag-daemon-hosted " + " ".join(args))
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)
        return result

    def rows(self, *args):
        return {row["id"]: row for row in json.loads(self.run_cmd("--json", *args).stdout)["candidates"]}

    def snapshot(self):
        return {p.name: p.read_bytes() for p in sorted(self.sessions.glob("task-*.json"))}

    def host_value(self, thread_id):
        host_file = self.host_id_file(self.sh('printf %s "$host_id"').stdout)
        return app_host.read_app_host(thread_id, sessions_dir=str(self.sessions), host_id_file=host_file)[0]

    def host_id_file(self, host_id):
        path = Path(self.tmp.name) / "host-id-copy"
        path.write_text(host_id + "\n")
        return str(path)

    def test_a_provable_records_tagged_on_apply_and_dry_run_writes_nothing(self):
        self.setup_chats()
        before = self.snapshot()
        out = self.run_cmd().stdout
        self.assertEqual(before, self.snapshot())
        self.assertIn("Dry run: 2 of 11", out)
        rows = self.rows()
        self.assertEqual(before, self.snapshot())
        self.assertEqual({"t-prov", "t-daemon"}, {k for k, v in rows.items() if v["decision"] == "tag"})
        self.run_cmd("--apply")
        after = self.snapshot()
        changed = {name for name in after if after[name] != before[name]}
        self.assertEqual(2, len(changed))
        for thread in ("t-prov", "t-daemon"):
            self.assertEqual("daemon", self.host_value(thread), thread)
        result = self.sh('jq -e \'.app_host=="daemon" and (("app-host-tag:"+.host_id+":"+.provider_task_id) as $e | .registry_event_ids | index($e) != null) and .control_owner=="app" and .origin=="cctrl"\' "$(recfile t-prov)" >/dev/null')
        self.assertEqual(0, result.returncode, result.stderr)

    def test_b_release_to_app_record_is_skipped(self):
        self.setup_chats()
        row = self.rows()["t-rel"]
        self.assertEqual("skip", row["decision"])
        self.assertIn("handoff", row["reason"])
        self.run_cmd("--apply")
        self.assertEqual("unset", self.host_value("t-rel"))

    def test_handoff_event_id_alone_or_evidence_alone_is_skipped(self):
        self.setup_chats()
        rows = self.rows()
        for thread in ("t-rel-id", "t-rel-ev", "t-rel"):
            self.assertEqual("skip", rows[thread]["decision"], thread)
            self.assertIn("handoff", rows[thread]["reason"], thread)
        # The fixtures must be valid records, so an apply that wrongly selected them would write.
        for thread in ("t-rel-id", "t-rel-ev", "t-rel"):
            result = self.sh(f'_task_record_normalize_json "$(recfile {thread})" >/dev/null')
            self.assertEqual(0, result.returncode, thread + result.stderr)
        self.run_cmd("--apply")
        for thread in ("t-rel-id", "t-rel-ev", "t-rel"):
            self.assertEqual("unset", self.host_value(thread), thread)

    def test_daemon_held_lock_without_a_daemon_pid_is_skipped(self):
        self.setup_chats()
        self.assertEqual("tag", self.rows()["t-daemon"]["decision"])
        self.env["FAKE_NO_DAEMON"] = "1"
        row = self.rows()["t-daemon"]
        self.assertEqual("skip", row["decision"])
        self.assertIn("another process", row["reason"])
        self.run_cmd("--apply")
        self.assertEqual("unset", self.host_value("t-daemon"))

    def ids_file(self, *lines):
        path = Path(self.tmp.name) / "ids.txt"
        path.write_text("\n".join(lines) + "\n")
        return str(path)

    def test_ids_allowlist_tags_only_listed_provable_records(self):
        self.setup_chats()
        ids = self.ids_file("# reviewed list", "", "t-prov", "  t-rel  ", "t-app", "t-gone")
        rows = self.rows("--ids", ids)
        self.assertEqual("tag", rows["t-prov"]["decision"])
        self.assertEqual("skip", rows["t-daemon"]["decision"])
        self.assertEqual("not in allowlist", rows["t-daemon"]["reason"])
        self.assertEqual("skip", rows["t-rel"]["decision"])
        self.assertIn("handoff", rows["t-rel"]["reason"])
        self.assertEqual("skip", rows["t-app"]["decision"])
        self.assertIn("desktop app", rows["t-app"]["reason"])
        self.assertEqual("skip", rows["t-gone"]["decision"])
        self.assertIn("no record", rows["t-gone"]["reason"])
        self.assertIn("Dry run: 1 of", self.run_cmd("--ids", ids).stdout)
        self.run_cmd("--apply", "--ids", ids)
        self.assertEqual("daemon", self.host_value("t-prov"))
        for thread in ("t-daemon", "t-rel", "t-app"):
            self.assertEqual("unset", self.host_value(thread), thread)

    def test_apply_without_ids_warns_and_with_ids_does_not(self):
        self.setup_chats()
        self.assertIn("no allowlist", self.run_cmd("--apply").stderr)
        self.assertNotIn("no allowlist", self.run_cmd("--apply", "--ids", self.ids_file("t-prov")).stderr)
        self.assertNotIn("no allowlist", self.run_cmd().stderr)

    def test_empty_or_comment_only_ids_file_tags_nothing(self):
        self.setup_chats()
        self.assertEqual("tag", self.rows()["t-prov"]["decision"])
        for lines in ((), ("# only a comment", "", "   ", "# another")):
            path = Path(self.tmp.name) / "empty-ids.txt"
            path.write_text("\n".join(lines) + ("\n" if lines else ""))
            ids = str(path)
            for row in self.rows("--ids", ids).values():
                self.assertNotEqual("tag", row["decision"], (lines, row))
            self.assertIn("Dry run: 0 of", self.run_cmd("--ids", ids).stdout)
            self.assertIn("Tagged 0 of", self.run_cmd("--apply", "--ids", ids).stdout)
            for thread in ("t-prov", "t-daemon"):
                self.assertEqual("unset", self.host_value(thread), (lines, thread))

    def test_missing_ids_file_is_refused(self):
        result = self.sh("cmd_session tag-daemon-hosted --ids /nonexistent/ids.txt")
        self.assertEqual(64, result.returncode)

    def test_c_app_held_other_and_unknown_holders_are_skipped(self):
        self.setup_chats()
        rows = self.rows()
        self.assertEqual("skip", rows["t-app"]["decision"])
        self.assertIn("desktop app", rows["t-app"]["reason"])
        self.assertEqual("skip", rows["t-other"]["decision"])
        self.assertEqual("skip", rows["t-unknown"]["decision"])
        self.assertIn("unknown", rows["t-unknown"]["reason"])
        self.run_cmd("--apply")
        for thread in ("t-app", "t-other", "t-unknown"):
            self.assertEqual("unset", self.host_value(thread), thread)

    def test_d_record_without_a_receipt_is_skipped(self):
        self.setup_chats()
        row = self.rows()["t-norcpt"]
        self.assertEqual("skip", row["decision"])
        self.assertIn("receipt", row["reason"])
        self.run_cmd("--apply")
        self.assertEqual("unset", self.host_value("t-norcpt"))

    def test_missing_launch_event_is_skipped(self):
        self.setup_chats()
        row = self.rows()["t-nolaunch"]
        self.assertEqual("skip", row["decision"])
        self.assertIn("app-launch", row["reason"])

    def test_e_already_tagged_is_skipped_and_second_apply_writes_nothing(self):
        self.setup_chats()
        self.assertEqual("skip", self.rows()["t-tagged"]["decision"])
        self.assertEqual("desktop", self.host_value("t-tagged"))
        self.run_cmd("--apply")
        first = self.snapshot()
        out = self.run_cmd("--apply").stdout
        self.assertEqual(first, self.snapshot())
        self.assertIn("Tagged 0 of", out)
        self.assertEqual("skip", self.rows()["t-prov"]["decision"])
        self.assertIn("already set", self.rows()["t-prov"]["reason"])

    def test_f_after_the_tag_the_p1_gate_allows_the_daemon(self):
        self.setup_chats()
        host_file = self.host_id_file(self.sh('printf %s "$host_id"').stdout)
        kwargs = dict(sessions_dir=str(self.sessions), host_id_file=host_file)
        self.assertEqual("unset", app_host.read_app_host("t-prov", **kwargs)[0])
        self.assertFalse(app_host.daemon_resume_allowed("t-prov", **kwargs)[0])
        self.run_cmd("--apply")
        self.assertEqual("daemon", app_host.read_app_host("t-prov", **kwargs)[0])
        self.assertTrue(app_host.daemon_resume_allowed("t-prov", **kwargs)[0])
        self.assertFalse(app_host.daemon_resume_allowed("t-rel", **kwargs)[0])

    def test_never_runs_open(self):
        self.setup_chats()
        marker = Path(self.tmp.name) / "open-called"
        opener = self.bin / "open"
        opener.write_text(f"#!/bin/sh\ntouch {marker}\n")
        opener.chmod(0o755)
        self.run_cmd("--apply")
        self.assertFalse(marker.exists())

    def test_unknown_flag_is_refused(self):
        result = self.sh("cmd_session tag-daemon-hosted --nope")
        self.assertEqual(64, result.returncode)


if __name__ == "__main__":
    unittest.main()
