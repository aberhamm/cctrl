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


REMOTE_B = r"""
tmp="$(jq 'if has("peers") then .peers.b.host="elsewhere" else .b.host="elsewhere" end' "$PEERS_FILE")" && printf '%s' "$tmp" > "$PEERS_FILE"
_peer_resolve_json b | jq -e '.host=="elsewhere"' >/dev/null || { echo "host not set" >&2; exit 50; }
_peer_send_and_deliver_remote_checked() { echo "remote $*" >> "$PEER_DATA_DIR/remote-log"; PEER_SD_OUTCOME=sent-and-queued; PEER_SD_RC=0; return 0; }
_peer_send_and_deliver_remote() { echo "remote-raw $*" >> "$PEER_DATA_DIR/remote-log"; return 0; }
"""
ENFORCE_BELL = r"""printf '%s' '{"enabled":false,"attestation":"enforce"}' > "$PEER_DATA_DIR/doorbell.json"
"""


class PlainSendToAppPeerTests(unittest.TestCase):
    def run_raw(self, code, env, prelude=P3_PRELUDE):
        with tempfile.TemporaryDirectory(prefix='cctrl-app-p3-') as scratch:
            e = dict(os.environ, CCTRL_NO_MAIN='1', CCTRL_DATA_DIR=scratch,
                     CCTRL_SESSION_METADATA_DIR=scratch + '/sessions', CCTRL_CODEX_OPEN_BIN='/usr/bin/false',
                     WAKE_REQUESTED='{"status":"requested","opened":true}')
            for key in ('TMUX', 'TMUX_PANE', 'CODEX_THREAD_ID', 'CODEX_SESSION_ID', 'CCTRL_PEER',
                        'PEER_PUSH_APP_DIRECT', 'CCTRL_SAY_REQUIRE_DOORBELL'):
                e.pop(key, None)
            e.update(env)
            result = subprocess.run(['bash', '-c', 'source "$1"; SCRIPT_DIR="$2"; ' + prelude + code,
                                     'test', str(ROOT / 'cctrl'), str(ROOT)], env=e, text=True, capture_output=True)
        self.assertEqual(0, result.returncode, result.stderr + result.stdout)
        return result

    def run_code(self, code, env):
        return json.loads(self.run_raw(code, env).stdout)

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


    # P3 verify F1 (mutant M3/V1): an app peer on another host is never delivered locally.
    def test_plain_send_to_a_remote_app_peer_runs_no_local_helper_and_is_not_promoted(self):
        self.run_raw(REMOTE_B + r"""
_peer_cmd_send b --from user --json -- hi > "$PEER_DATA_DIR/out" 2>"$PEER_DATA_DIR/err" || true
[[ ! -s "$PEER_DATA_DIR/helper-args" ]] || { echo "local helper ran" >&2; exit 61; }
[[ ! -s "$PEER_DATA_DIR/wake-args" ]] || { echo "local wake ran" >&2; exit 62; }
[[ ! -s "$PEER_DATA_DIR/remote-log" ]] || { echo "plain send was promoted to a remote deliver" >&2; exit 63; }
_peer_doorbell_send_defaults_deliver b && { echo "remote app peer defaults to deliver" >&2; exit 64; }
exit 0
""", {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP})

    def test_named_deliver_to_a_remote_app_peer_runs_no_local_helper(self):
        self.run_raw(REMOTE_B + r"""
_peer_cmd_send b --no-deliver --from user --json -- hi >/dev/null 2>&1 || exit 60
_peer_cmd_deliver b --json > "$PEER_DATA_DIR/out" 2>"$PEER_DATA_DIR/err" || true
[[ ! -s "$PEER_DATA_DIR/helper-args" ]] || { echo "local helper ran: $(cat "$PEER_DATA_DIR/out")" >&2; exit 61; }
[[ ! -s "$PEER_DATA_DIR/wake-args" ]] || { echo "local wake ran" >&2; exit 62; }
exit 0
""", {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP})

    # Reverify C3 (mutant W14): a send with delivery to an app peer on another host is forwarded
    # there; it never falls through to a local send and local delivery.
    def test_deliver_send_to_a_remote_app_peer_is_forwarded_to_its_host(self):
        self.run_raw(REMOTE_B + r"""
_peer_cmd_send b --deliver --from user --json -- hi > "$PEER_DATA_DIR/out" 2>"$PEER_DATA_DIR/err" || true
grep -q '^remote b hi elsewhere' "$PEER_DATA_DIR/remote-log" 2>/dev/null \
    || { echo "not forwarded to the remote host: $(cat "$PEER_DATA_DIR/remote-log" 2>&1)" >&2; exit 71; }
[[ ! -s "$PEER_DATA_DIR/helper-args" ]] || { echo "local helper ran" >&2; exit 72; }
[[ ! -s "$PEER_DATA_DIR/wake-args" ]] || { echo "local wake ran" >&2; exit 73; }
[[ ! -s "$MESSAGES_FILE" ]] || { echo "queued in the local mailbox: $(cat "$MESSAGES_FILE")" >&2; exit 74; }
exit 0
""", {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP})

    # Reverify C2 (mutant W12): say_peer from a Codex chat that is not registered and whose
    # identity cannot be resolved is refused with missing-identity; it never falls back to
    # sending as user, and the helper never runs. (With a clean environment an unregistered
    # Codex chat gets an environment-claimed external identity instead; the refusal covers the
    # cases where that fails: a stale inherited Claude id, or thread/session ids that disagree.)
    def test_say_peer_from_an_unregistered_codex_chat_is_missing_identity(self):
        for case, ids in (('inherited-claude-id', 'CLAUDE_CODE_SESSION_ID=claude-stale CODEX_SESSION_ID='),
                          ('ids-disagree', 'CLAUDE_CODE_SESSION_ID= CODEX_SESSION_ID=thread-other')):
            got = self.run_code(r"""
unset CLAUDE_CODE_SESSION_ID CODEX_SESSION_ID
rc=0; env_ids=($IDS)
for kv in "${env_ids[@]}"; do [[ -z "${kv#*=}" ]] || export "$kv"; done
CODEX_THREAD_ID=thread-unregistered _peer_cmd_say b --json -- hi > "$PEER_DATA_DIR/out" 2>/dev/null || rc=$?
unset CLAUDE_CODE_SESSION_ID CODEX_SESSION_ID
msgs=0; [[ -s "$MESSAGES_FILE" ]] && msgs="$(grep -c . "$MESSAGES_FILE")"
jq -nc --argjson rc "$rc" --rawfile out "$PEER_DATA_DIR/out" --argjson msgs "$msgs" \
   --arg helper "$(cat "$PEER_DATA_DIR/helper-args" 2>/dev/null)" \
   '{rc:$rc, out:$out, msgs:$msgs, helper:$helper}'
""", {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP, 'CCTRL_SAY_REQUIRE_DOORBELL': '1', 'IDS': ids})
            self.assertEqual(66, got['rc'], case + ': ' + got['out'])
            self.assertIn('missing-identity', got['out'], case)
            self.assertEqual((0, ''), (got['msgs'], got['helper']), case)

    # P3 verify F2 (mutant V3): the app-direct branch skips only the doorbell, never the sender check.
    def test_sender_check_is_enforced_on_the_app_direct_path(self):
        got = self.run_code(ENFORCE_BELL + r"""
_peer_cmd_send b --from user --json -- hi > "$PEER_DATA_DIR/out" 2>/dev/null || true
_peer_cmd_send b --no-deliver --from user --json -- hi2 >/dev/null 2>&1 || true
_peer_cmd_deliver b --json > "$PEER_DATA_DIR/out2" 2>/dev/null || true
jq -nc --slurpfile send "$PEER_DATA_DIR/out" --slurpfile one "$PEER_DATA_DIR/out2" \
   --arg helper "$(cat "$PEER_DATA_DIR/helper-args" 2>/dev/null)" \
   '{send:$send[0].delivered, status:$one[0].results[0].status, reason:$one[0].results[0].reason, helper:$helper}'
""", {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP})
        self.assertEqual('queued-only', got['status'])
        self.assertTrue(got['reason'].startswith('sender-'), got['reason'])
        self.assertFalse(got['send'])
        self.assertEqual('', got['helper'])

    # P3 verify F4: MCP say_peer to an app peer is a send with delivery (no doorbell needed),
    # and it still goes through the sender check.
    def test_say_peer_to_an_app_peer_delivers_and_keeps_the_sender_check(self):
        env = {'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP, 'CCTRL_SAY_REQUIRE_DOORBELL': '1'}
        say = r"""
_peer_cmd_say b --json -- hi > "$PEER_DATA_DIR/out" 2>/dev/null || true
jq -nc --arg helper "$(cat "$PEER_DATA_DIR/helper-args" 2>/dev/null)" --slurpfile msgs "$MESSAGES_FILE" \
   '{helper:$helper, msgs:($msgs | length)}'
"""
        open_got = self.run_code(say, env)
        self.assertEqual(1, open_got['msgs'])
        self.assertIn('codex_peer_delivery.py', open_got['helper'])
        enforced = self.run_code(ENFORCE_BELL + say, env)
        self.assertEqual(1, enforced['msgs'])
        self.assertEqual('', enforced['helper'])

    # P3 verify N1 (mutant V2): only an app-server peer is app-direct, even with a chat id.
    def test_a_tmux_peer_with_a_chat_id_is_not_app_direct(self):
        self.run_raw(r"""
t='{"name":"t","agent":"codex","capabilities":["tmux"],"host":"local","tmux_session":"TMUX--t","provider_task_id":"thread-t"}'
_peer_app_direct_recipient "$t" && { echo "tmux peer counted as app-direct" >&2; exit 81; }
PEER_PUSH_APP_DIRECT=1
_peer_push_allowed "$t" "[]" && { echo "tmux peer passed the push gate without a doorbell" >&2; exit 82; }
[[ "$PEER_PUSH_REASON" == recipient-not-doorbell-enabled ]] || { echo "reason: $PEER_PUSH_REASON" >&2; exit 83; }
a='{"name":"a","capabilities":["app-server"],"host":"local"}'
_peer_app_direct_recipient "$a" && { echo "app peer with no chat id counted" >&2; exit 84; }
exit 0
""", {}, prelude='_peer_init\n')

    # P3 verify N4 (mutant V7): the wake detail in the delivery reason is cut to 200 characters.
    def test_wake_detail_in_the_reason_is_capped(self):
        wake = json.dumps({'status': 'skipped', 'reason': 'app-not-running', 'detail': 'x' * 5000})
        got = self.send({'FAKE_APP_HOST': 'desktop', 'FAKE_DELIVERY': QUEUED_APP, 'FAKE_WAKE': wake})
        reason = got['json']['delivery_reason']
        self.assertIn('x' * 200, reason)
        self.assertNotIn('x' * 201, reason)

    # P3 verify N3 (mutant V9): the verify-path error is capped too, and the cap is a real total.
    def test_verify_error_is_capped_to_2000_chars_in_all(self):
        got = self.run_code(r"""
e="$(jq -nc '{error: ([range(0;20)] | map({key: ("k\(.)"), value: ("y" * 3000)}) | from_entries)}')"
o="$(_peer_app_error_from "$e")"
# Reverify C1 (mutant W3): the nested object would fit (its string is cut to 500), so a cap
# that kept nested values would keep it here; it must still be dropped.
n="$(jq -nc '{error: {code: 7, phase: "p", data: {blob: ("z" * 3000)}, a: ("y" * 3000), b: ("y" * 3000), c: ("y" * 3000)}}')"
# Reverify C1 (cap order): long fields before code/phase/method never push them out, and a
# server truncated:false never hides the cut.
r="$(jq -nc '{error: {truncated: false, a: ("y" * 3000), b: ("y" * 3000), c: ("y" * 3000), d: ("y" * 3000),
                      code: 7, phase: ("p" * 400), method: "thread/start"}}')"
jq -nc --arg o "$o" --arg n "$(_peer_app_error_from "$n")" --arg r "$(_peer_app_error_from "$r")" '{o:$o, n:$n, r:$r}'
""", {})
        capped = json.loads(got['o'])
        self.assertLessEqual(len(got['o']), 2000)
        self.assertTrue(capped['truncated'])
        self.assertTrue(capped['k0'].endswith('...[truncated]'))
        nested = json.loads(got['n'])
        self.assertLessEqual(len(got['n']), 2000)
        self.assertEqual((7, 'p', True), (nested['code'], nested['phase'], nested['truncated']))
        self.assertNotIn('data', nested)
        self.assertEqual({'a', 'b', 'c'}, {'a', 'b', 'c'} & set(nested))
        ordered = json.loads(got['r'])
        self.assertLessEqual(len(got['r']), 2000)
        self.assertEqual((7, 'p' * 400, 'thread/start', True),
                         (ordered['code'], ordered['phase'], ordered['method'], ordered['truncated']))


if __name__=='__main__': unittest.main()
