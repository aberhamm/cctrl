"""Focused app peer binding tests; no live tmux/app server is touched."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

class AppPeerShellTests(unittest.TestCase):
    def run_shell(self, code):
        with tempfile.TemporaryDirectory(prefix='cctrl-app-peer-') as scratch:
            env = dict(os.environ, CCTRL_NO_MAIN='1', CCTRL_DATA_DIR=scratch,
                       CCTRL_SESSION_METADATA_DIR=scratch+'/sessions')
            for key in ('TMUX', 'CODEX_THREAD_ID', 'CODEX_SESSION_ID', 'CCTRL_PEER'):
                env.pop(key, None)
            return subprocess.run(['bash', '-c', 'source "$1"; SCRIPT_DIR="$2"; '+code,
                                   'test', str(ROOT/'cctrl'), str(ROOT)], env=env,
                                  text=True, capture_output=True)

    def test_exact_sender_binding_and_unknown_owner(self):
        result=self.run_shell('''
_peer_app_owned_verify() { return 0; }
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp"}'
CODEX_THREAD_ID=thread-b
if _peer_sender_binding_mismatch a "$p" '' false false; then exit 10; fi
CODEX_THREAD_ID=thread-a; unset CODEX_SESSION_ID
_peer_sender_binding_mismatch a "$p" '' false false
_peer_app_owned_verify() { return 1; }
if _peer_sender_binding_mismatch a "$p" '' false false; then exit 11; fi
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_registration_whitelist_and_immutable_identity(self):
        result=self.run_shell('''
_peer_app_owned_verify() { return 0; }
_peer_derived_json() { printf '%s' '{"peers":[],"skipped":false}'; }
_peer_cmd_register a --thread-id thread-a --dir /tmp --agent codex
_peer_all_json_build | jq -e '.peers[0].provider_task_id=="thread-a" and (.peers[0].capabilities|index("app-server")!=null)'
if _peer_cmd_register a --thread-id thread-b --dir /tmp --agent codex; then exit 10; fi
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_release_preserves_identity_and_created_stamp(self):
        result=self.run_shell('''
_peer_init
printf '%s' '{"a":{"name":"a","session":"old","created_at":"2026-01-01T00:00:00Z","capabilities":["tmux"]}}' > "$PEERS_FILE"
r='{"peer":"a","provider_task_id":"thread-a","cwd":"/tmp"}'
_peer_preserve_app_binding old "$r"
jq -e '.a.provider_task_id=="thread-a" and .a.created_at=="2026-01-01T00:00:00Z" and (.a|has("session")|not)' "$PEERS_FILE"
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_delivery_persists_attempt_before_bounded_helper(self):
        result=self.run_shell('''
_peer_init
_peer_app_owned_verify() { return 0; }
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
python3() {
    jq -e '.[0].app_delivery_attempt | test("^[0-9a-f]{32}$")' "$MESSAGES_FILE" >/dev/null || return 10
    printf '%s' '{"status":"accepted","turn_id":"turn-a"}'
}
PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp"}'
m='[{"id":"msg-a","to":"a","from":"user","status":"queued","created_at":"2026-01-01T00:00:00Z"}]'
_peer_app_deliver_locked "$p" "$m" 'Read your mailbox' '' | jq -e '.status=="nudged" and .submitted==true'
jq -e '.[0] | has("app_delivery_attempt") | not' "$MESSAGES_FILE"
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_provider_pin_survives_name_reuse(self):
        result=self.run_shell('''
g="$(_peer_guard_defs)"
printf '%s' '{"recipient_provider_task_id":"old-thread","created_at":"2026-10-11T00:00:00Z"}' | jq -e "$g"'deliverable_provider("";"new-thread") | not'
printf '%s' '{"recipient_provider_task_id":"same-thread","created_at":"2026-10-11T00:00:00Z"}' | jq -e "$g"'deliverable_provider("2026-10-11T00:00:00Z";"same-thread")'
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_say_no_submit_queues_without_delivery(self):
        result=self.run_shell('''
_peer_resolve_json() { printf '%s' '{"name":"a","capabilities":["app-server"]}'; }
_peer_cmd_send() { printf '%s\\n' "$@"; }
_peer_cmd_say a --no-submit --json -- 'hello body' > "$PEER_DATA_DIR/args"
# `! cmd` never trips set -e, so the old `! grep -qF -- '--deliver'` could not
# fail. Test the exit status explicitly: the send must not be asked to deliver.
if grep -qxF -- '--deliver' "$PEER_DATA_DIR/args"; then exit 10; fi
grep -qF -- 'hello body' "$PEER_DATA_DIR/args"
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_ambiguous_retry_preserves_body_and_covered_messages(self):
        result=self.run_shell('''
_peer_init
_peer_app_owned_verify() { return 0; }
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
python3() { printf '%s' '{"status":"ambiguous","reason":"timeout"}'; }
PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp"}'
m='[{"id":"old","to":"a","status":"queued"}]'
_peer_app_deliver_locked "$p" "$m" original '' || true
m="$(jq '. + [{id:"new",to:"a",status:"queued"}]' "$MESSAGES_FILE")"
_peer_app_deliver_locked "$p" "$m" changed '' || true
jq -e '.[0].app_delivery_attempt != null and .[1].app_delivery_attempt == null' "$MESSAGES_FILE"
a="$(jq -r '.[0].app_delivery_attempt' "$MESSAGES_FILE")"
[[ "$(cat "$PEER_DATA_DIR/app-delivery/$a.body")" == original ]]
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_watch_retries_deferred_app_peer_and_reports_live(self):
        result=self.run_shell('''
_peer_init
# Plan 110 D2: app peers are pushed to only when the bell is enabled for them.
printf '%s' '{"enabled":true,"peers":["a"],"roles":[],"deliver_default_roles":[]}' > "$PEER_DATA_DIR/doorbell.json"
_peer_app_owned_verify() { return 0; }
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp","capabilities":["mailbox","app-server"]}'
_peer_resolve_json() { printf '%s' "$p"; }
[[ "$(_peer_reachability_class "$p")" == live ]]
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
_mailbox_read_json() { cat "$MESSAGES_FILE"; }
python3() { printf '%s' '{"status":"deferred","reason":"busy"}'; }
m='[{"id":"msg-a","to":"a","status":"queued"}]'
_peer_orchestrate_recipients_locked "$m" '["a"]' false false false false 3 60 true
jq -e '.[0].status=="deferred"' <<< "$PEER_ORCH_RESULTS"
python3() { printf '%s' '{"status":"accepted","turn_id":"turn-a"}'; }
_peer_orchestrate_recipients_locked "$PEER_ORCH_MESSAGES" '["a"]' false false true false 3 60 true
jq -e '.[0].status=="nudged"' <<< "$PEER_ORCH_RESULTS"
_peer_app_owned_verify() { return 1; }
[[ "$(_peer_reachability_class "$p")" == unreachable ]]
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_app_peer_not_doorbell_enabled_is_queued_only(self):
        # Plan 110 D2: no doorbell.json (or a bell for someone else) means no
        # app wake-up at all: the helper is never run, the mail stays queued.
        result=self.run_shell('''
_peer_init
_peer_app_owned_verify() { return 0; }
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp","capabilities":["mailbox","app-server"]}'
_peer_resolve_json() { printf '%s' "$p"; }
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
_mailbox_read_json() { cat "$MESSAGES_FILE"; }
python3() { echo CALLED >> "$PEER_DATA_DIR/helper.log"; printf '%s' '{"status":"accepted"}'; }
m='[{"id":"msg-a","to":"a","status":"queued"}]'
for bell in '' '{"enabled":true,"peers":["someone-else"],"roles":[]}'; do
    rm -f "$PEER_DATA_DIR/doorbell.json"
    [[ -n "$bell" ]] && printf '%s' "$bell" > "$PEER_DATA_DIR/doorbell.json"
    _peer_orchestrate_recipients_locked "$m" '["a"]' false false true false 3 60 true
    jq -e '.[0].status=="queued-only" and .[0].reason=="recipient-not-doorbell-enabled"' <<< "$PEER_ORCH_RESULTS"
done
[[ ! -e "$PEER_DATA_DIR/helper.log" ]]
''')
        self.assertEqual(result.returncode,0,result.stderr+result.stdout)

    def test_real_send_deliver_discovers_app_sender_without_as(self):
        result=self.run_shell('''
_peer_app_owned_verify() { return 0; }
_peer_derived_json() { printf '%s' '{"peers":[],"skipped":false}'; }
_peer_cmd_register a --thread-id thread-a --dir /tmp --agent codex
_peer_cmd_register b --thread-id thread-b --dir /tmp --agent codex
CODEX_THREAD_ID=thread-a
python3() { printf '%s' '{"status":"accepted","turn_id":"turn-a"}'; }
_peer_cmd_send b --deliver --json -- 'hello' > "$PEER_DATA_DIR/send-output"
jq -s -e '.[0].from=="a" and .[0].recipient_provider_task_id=="thread-b"' "$MESSAGES_FILE"
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_inline_app_delivery_never_submits_or_mutates_pending_attempt(self):
        result=self.run_shell('''
_peer_init
python3() { exit 99; }
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp","capabilities":["app-server"]}'
m='[{"id":"old","to":"a","status":"queued","app_delivery_attempt":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},{"id":"new","to":"a","status":"queued"}]'
printf '%s' "$m" > "$MESSAGES_FILE"
_peer_deliver_one_locked "$p" "$m" false true false false new | jq -e '.status=="deferred" and .reason=="app-inline-unsupported" and .submitted==false'
[[ "$(cat "$MESSAGES_FILE")" == "$m" ]]
''')
        self.assertEqual(result.returncode,0,result.stderr)

    def test_malformed_helper_keeps_attempt_ambiguous(self):
        result=self.run_shell('''
_peer_init
_peer_app_owned_verify() { return 0; }
_mailbox_rewrite_json_locked() { printf '%s' "$1" > "$MESSAGES_FILE"; }
python3() { printf '%s' 'not-json'; return 1; }
PEER_DELIVER_PEER=a; PEER_DELIVER_QUEUED=1; PEER_DELIVER_DRY_RUN=false; PEER_DELIVER_INLINE=false
p='{"name":"a","provider_task_id":"thread-a","dir":"/tmp"}'
m='[{"id":"old","to":"a","status":"queued"}]'
_peer_app_deliver_locked "$p" "$m" body '' > "$PEER_DATA_DIR/result" || true
jq -e '.status=="ambiguous"' "$PEER_DATA_DIR/result"
jq -e '.[0].app_delivery_attempt != null and .[0].status=="queued"' "$MESSAGES_FILE"
''')
        self.assertEqual(result.returncode,0,result.stderr)


# Plan 123 P3: a plain send to a Codex app-server peer tries delivery at once, with no
# doorbell entry. Fakes only: the delivery helper and the app wake are bash stubs (no daemon,
# no app, no `open`). FAKE_DELIVERY is the helper's JSON; FAKE_WAKE the wake's.
P3_PRELUDE = r"""
_peer_init
mkdir -p "$CCTRL_SESSION_METADATA_DIR"
_peer_derived_json() { printf '%s' '{"peers":[],"skipped":false}'; }
_peer_app_owned_verify() {
    PEER_APP_VERIFY_OUT=""; PEER_APP_VERIFY_ARCHIVED=false
    if [[ "${FAKE_ARCHIVED:-}" == yes && -n "${REGISTERED:-}" ]]; then
        PEER_APP_VERIFY_ARCHIVED=true
        PEER_APP_VERIFY_OUT='{"status":"failed","reason":"thread is archived","archived":true}'
        return 1
    fi
    return 0
}
_peer_cmd_register b --thread-id thread-b --dir /tmp --agent codex >/dev/null || exit 30
REGISTERED=1  # the chat is archived after it was registered
[[ -z "${FAKE_APP_HOST:-}" ]] || _task_register_app_owned_launch thread-b /tmp "$FAKE_APP_HOST" || exit 31
python3() {
    case "$*" in
        *codex_peer_delivery.py*)
            printf '%s\n' "$*" >> "$PEER_DATA_DIR/helper-args"
            printf '%s' "$FAKE_DELIVERY" ;;
        *app_host.py\ wake*)
            printf '%s\n' "$*" >> "$PEER_DATA_DIR/wake-args"
            printf '%s' "${FAKE_WAKE:-$WAKE_REQUESTED}" ;;
        *) command python3 "$@" ;;
    esac
}
"""
SEND_TAIL = r"""
rc=0; out="$(_peer_cmd_send $SEND_ARGS --from user -- 'hello' 2>"$PEER_DATA_DIR/stderr")" || rc=$?
helper="$(cat "$PEER_DATA_DIR/helper-args" 2>/dev/null || true)"
wake="$(cat "$PEER_DATA_DIR/wake-args" 2>/dev/null || true)"
jq -nc --arg out "$out" --argjson rc "$rc" --arg helper "$helper" --arg wake "$wake" \
   --rawfile err "$PEER_DATA_DIR/stderr" --slurpfile msgs "$MESSAGES_FILE" 2>/dev/null \
   '{out:$out, rc:$rc, helper:$helper, wake:$wake, err:$err, msgs:$msgs}' || { cat "$PEER_DATA_DIR/stderr" >&2; exit 2; }
"""
DELIVER_TAIL = r"""
_peer_cmd_send b --no-deliver --from user --json -- 'hello' >/dev/null || exit 40
all="$(_peer_cmd_deliver --all --json)" || true
one="$(_peer_cmd_deliver b --json)" || true
jq -nc --argjson all "$all" --argjson one "$one" --arg helper "$(cat "$PEER_DATA_DIR/helper-args" 2>/dev/null)" \
   '{all:$all.results[0].status, all_reason:$all.results[0].reason, one:$one.results[0].status, helper:$helper}'
"""
QUEUED_APP = '{"status":"queued-app","reason":"queued for the desktop app"}'
APP_NOT_RUNNING = ('{"status":"skipped","reason":"app-not-running","detail":"the ChatGPT desktop app is not running; '
                   'cctrl never starts it, so the message waits","opened":false}')


class PlainSendToAppPeerTests(unittest.TestCase):
    def run_code(self, code, env):
        with tempfile.TemporaryDirectory(prefix='cctrl-app-p3-') as scratch:
            e = dict(os.environ, CCTRL_NO_MAIN='1', CCTRL_DATA_DIR=scratch,
                     CCTRL_SESSION_METADATA_DIR=scratch + '/sessions', CCTRL_CODEX_OPEN_BIN='/usr/bin/false',
                     WAKE_REQUESTED='{"status":"requested","opened":true}')
            for key in ('TMUX', 'TMUX_PANE', 'CODEX_THREAD_ID', 'CODEX_SESSION_ID', 'CCTRL_PEER'):
                e.pop(key, None)
            e.update(env)
            result = subprocess.run(['bash', '-c', 'source "$1"; SCRIPT_DIR="$2"; ' + P3_PRELUDE + code,
                                     'test', str(ROOT / 'cctrl'), str(ROOT)], env=e, text=True, capture_output=True)
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)
        return json.loads(result.stdout)

    def send(self, env, extra='', args='b --json'):
        got = self.run_code(extra + SEND_TAIL, {**env, 'SEND_ARGS': args})
        try:
            got['json'] = json.loads(got['out'])
        except ValueError:
            got['json'] = None
        return got

    def test_desktop_recipient_is_queued_and_the_app_woken_never_resumed(self):
        got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP})
        self.assertEqual(0, got['rc'], got['err'])
        self.assertEqual(('sent-and-nudged', True), (got['json']['outcome'], got['json']['delivered']))
        self.assertTrue(got['json']['deliver_default'])
        # The helper is told the chat is app-hosted: it queues (thread/queue/add) and never
        # resumes (covered in test_app_host_gate.py); the wake follows the queue.
        self.assertIn('--app-host desktop', got['helper'])
        self.assertIn('wake thread-b', got['wake'])
        self.assertIn('queued for the desktop app; wake requested', got['json']['delivery_reason'])

    def test_daemon_recipient_is_delivered_directly_with_no_wake(self):
        got = self.send({'FAKE_APP_HOST': 'daemon', 'FAKE_DELIVERY': '{"status":"accepted","turn_id":"turn-1"}'})
        self.assertEqual(('sent-and-nudged', 0), (got['json']['outcome'], got['rc']), got['err'])
        self.assertIn('--app-host daemon', got['helper'])
        self.assertEqual('', got['wake'])

    def test_untagged_recipient_takes_the_p1b_path(self):
        got = self.send({'FAKE_DELIVERY': QUEUED_APP})
        self.assertEqual('sent-and-nudged', got['json']['outcome'], got['err'])
        self.assertIn('--app-host unknown', got['helper'])
        self.assertIn('wake thread-b', got['wake'])

    def test_archived_recipient_is_refused_with_the_real_reason(self):
        got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_ARCHIVED': 'yes', 'FAKE_DELIVERY': QUEUED_APP})
        # A plain send still exits 0 (the mail is queued; a retry would duplicate it).
        self.assertEqual(0, got['rc'], got['err'])
        self.assertEqual('sent-but-undelivered', got['json']['outcome'])
        self.assertEqual('thread is archived', got['json']['delivery_reason'])
        self.assertEqual('archived', got['json']['push_skipped_reason'])
        self.assertIn("b's Codex chat is archived", got['json']['push_notice'])
        self.assertEqual(('', ''), (got['helper'], got['wake']))
        self.assertEqual('queued', got['msgs'][0]['status'])

    def test_no_doorbell_entry_still_delivers(self):
        bell = """printf '%s' '{"enabled":true,"peers":["someone-else"],"roles":[]}' > "$PEER_DATA_DIR/doorbell.json"
"""
        for extra in ('', bell):
            got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP}, extra=extra)
            self.assertEqual('sent-and-nudged', got['json']['outcome'], got['err'])
            self.assertIn('codex_peer_delivery.py', got['helper'])

    def test_app_not_running_is_queued_with_a_clear_status(self):
        got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP, 'FAKE_WAKE': APP_NOT_RUNNING})
        self.assertEqual((0, 'sent-and-nudged'), (got['rc'], got['json']['outcome']), got['err'])
        reason = got['json']['delivery_reason']
        self.assertIn('queued for the desktop app; wake skipped: app-not-running', reason)
        self.assertIn('desktop app is not running', reason)

    def test_app_not_running_human_line_says_so(self):
        got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP, 'FAKE_WAKE': APP_NOT_RUNNING}, args='b')
        self.assertIn("Sent to b's Codex chat", got['out'])
        self.assertIn('app-not-running', got['out'])

    def test_busy_daemon_recipient_is_deferred_with_chat_wording(self):
        got = self.send({'FAKE_APP_HOST': 'daemon', 'FAKE_DELIVERY': '{"status":"deferred","reason":"thread status is active"}'})
        self.assertEqual((0, 'sent-but-deferred'), (got['rc'], got['json']['outcome']), got['err'])
        self.assertEqual(('app-deferred', 'thread status is active'),
                         (got['json']['push_skipped_reason'], got['json']['push_skipped_detail']))
        self.assertNotIn('pane', got['json']['push_notice'])

    def test_no_deliver_flag_still_only_queues(self):
        got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP}, args='b --no-deliver --json')
        self.assertEqual(('', ''), (got['helper'], got['wake']))

    def test_deliver_all_stays_doorbell_gated_but_a_named_target_delivers(self):
        got = self.run_code(DELIVER_TAIL, {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP})
        self.assertEqual(('queued-only', 'recipient-not-doorbell-enabled'), (got['all'], got['all_reason']))
        self.assertEqual('nudged', got['one'])
        self.assertEqual(1, got['helper'].count('codex_peer_delivery.py'))


if __name__=='__main__': unittest.main()
