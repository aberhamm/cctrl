# shellcheck shell=bash


# ── Plan 100 phase 2: names, labels, the one-fleet-manager guard ───────────
# Same rules as phase 1: a rootcopy of cctrl, the fake tmux (TMUX_FAKE_STATE
# says which sessions are live), stdin from /dev/null. The guard's lock lives
# in the sandbox registry dir, never in a real one.

_p2_setup() {
    # args: tag shortcuts-json
    _rf_setup "$@"
    P2_STATE="$TMPDIR/p2-$1.state"; : > "$P2_STATE"; P2_N=0
    rm -rf "$CCTRL_SESSION_METADATA_DIR/.fleet-manager-codex.lock" "$CCTRL_SESSION_METADATA_DIR/.fleet-manager-claude.lock"
}
_p2_ok() {
    # args: message command... -> runs the command, its output lands in the caller's $out
    local msg="$1" rc=0
    shift
    out="$("$@")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "$msg ($rc): $out"
}
_p2_live() { local n; for n in "$@"; do P2_N=$((P2_N + 1)); printf '$%s:%s\n' "$P2_N" "$n" >> "$P2_STATE"; done; }
_p2() { TMUX_FAKE_STATE="$P2_STATE" _rf "$@"; }
_p2_new_name() { grep -o 'new-session -d -s [^ ]*' "$1" | tail -n 1 | awk '{print $NF}'; }
_p2_new_count() { grep -c 'new-session -d -s' "$RF_LOG" || true; }
_p2_record() {
    # args: session role kind agent -> a record for a session this test calls live
    CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_write_metadata "$1" /tmp @x @x @x p "" cmd "" "$4" "conv-p2-${1//[^a-z0-9]/-}" "" "" "" "" "" "" "" "$2" "$3"' "$1" "$2" "$3" "$4" \
        || fail "fixture record for $1 could not be written"
}
_p2_fleet_live() {
    # Launch a fleet manager through the real launcher, then mark it live.
    local out
    _p2_ok "first fleet manager did not launch" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    P2_FLEET="$(_rf_session "$out")"
    _p2_live "$P2_FLEET"
}
_p2_lock() {
    # args: runtime created-epoch pid-or-empty
    local d="$CCTRL_SESSION_METADATA_DIR/.fleet-manager-$1.lock"
    mkdir -p "$d"
    printf '%s\n' "$2" > "$d/created"
    [[ -n "$3" ]] && printf '%s\n' "$3" > "$d/pid"
    return 0
}
_p2_lock_dir() { printf '%s/.fleet-manager-%s.lock' "$CCTRL_SESSION_METADATA_DIR" "$1"; }

test_fleet_orchestrator_name_and_star_label() {
    _p2_setup fl1 '{"fm-orchestrator":{"dir":"@P@","role":"orchestrator","orch_kind":"fleet","agent":"codex"}}'
    local out
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    assert_contains "$(cat "$RF_LOG")" "new-session -d -s TMUX--ms--fleet-codex"
    assert_contains "$(cat "$RF_LOG")" "--name TMUX--ms--fleet-codex"
    [[ "$(_rf_field "$out" purpose)" == "★★ fleet manager (codex)" ]] || fail "label: $(_rf_field "$out" purpose)"
    # The same through the @fm-orchestrator key.
    _p2_setup fl1b '{"fm-orchestrator":{"dir":"@P@","role":"orchestrator","orch_kind":"fleet","agent":"codex"}}'
    out="$(_p2 start -d @fm-orchestrator)"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    [[ "$(_rf_field "$out" purpose)" == "★★ fleet manager (codex)" ]] || fail "key label: $(_rf_field "$out" purpose)"
    echo "ok: a fleet manager is fleet-<runtime> with the double-star label"
}

test_repo_orchestrator_name_and_star_label() {
    _p2_setup rp1 '{}'
    local out
    out="$(_p2 start -d --orch-kind repo "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-rf-rp1-proj"
    assert_contains "$(cat "$RF_LOG")" "--name TMUX--ms--orch-rf-rp1-proj"
    [[ "$(_rf_field "$out" purpose)" == "★ orchestrator: rf-rp1-proj" ]] || fail "label: $(_rf_field "$out" purpose)"
    echo "ok: a repo orchestrator is orch-<repo> with the single-star label"
}

test_repo_name_uses_dir_worker_alias_then_stripped_key_then_basename() {
    _p2_setup nm '{}'
    local a="$TMPDIR/p2-names-a" b="$TMPDIR/p2-names-b" c="$TMPDIR/p2-names-c" out
    mkdir -p "$a" "$b" "$c"
    printf '{"walias":{"dir":"%s"},"fm-viaalias":{"dir":"%s","role":"orchestrator","orch_kind":"repo"},"orch-solo":{"dir":"%s","role":"orchestrator","orch_kind":"repo"}}\n' \
        "$a" "$a" "$b" > "$RF_COPY/data/shortcuts.json"
    out="$(_p2 start -d @fm-viaalias)"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-walias"
    out="$(_p2 start -d @orch-solo)"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-solo"
    out="$(_p2 start -d --orch-kind repo "$c")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-p2-names-c"
    out="$(_p2 start -d --orch-kind repo "$a")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-walias"
    echo "ok: the repo name is the dir's worker alias, else the stripped key, else the basename"
}

test_at_legacy_orch_shortcut_launch_gets_orch_name() {
    # Plan 098 regression guard, rewritten by plan 100 phase 1 and again here:
    # an explicit `cctrl @fm-<x>` launch of a repo orchestrator is orch-<x>.
    _rf_setup atfm '{"fm-atfm":{"dir":"@P@","role":"orchestrator","orch_kind":"repo"}}'
    local out
    out="$(_rf start -d --purpose p @fm-atfm)"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-atfm"
    assert_contains "$(cat "$RF_LOG")" "new-session -d -s TMUX--ms--orch-atfm"
    assert_contains "$(cat "$RF_LOG")" "--name TMUX--ms--orch-atfm"
    echo "ok: an explicit @fm-<x> repo orchestrator launch is named orch-<x>"
}

_p2_restore_row_run() {
    # args: dir flags-json -> runs a real restore of the cctrl row with those launch_flags
    local dir="$1"
    _restore_role_fixture "$dir"
    jq --argjson f "$2" '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += $f' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    if [[ -n "${P2_ROW_TMUX:-}" ]]; then
        jq --arg n "$P2_ROW_TMUX" '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .tmux_session) = $n' \
            "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
        jq --arg n "$P2_ROW_TMUX" '(.rows[] | select(.tmux_session=="TMUX--cctrl") | .tmux_session) = $n' \
            "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
    fi
    local rrc=0
    P2_RESTORE_OUT="$(TMUX_LOG="$dir/tmux.log" CCTRL_DEVICE_TAG=ms TMUX_FAKE_STATE="${3:-}" \
        _restore_run_real "$dir" --only cctrl --yes 2>&1 </dev/null)" || rrc=$?
    [[ "$rrc" -eq 0 ]] || fail "restore failed ($rrc): $P2_RESTORE_OUT"
    P2_RESTORE_NAME="$(_p2_new_name "$dir/tmux.log")"
}

test_unknown_kind_orchestrator_keeps_worker_name() {
    local dir="$TMPDIR/p2-restore-unknown"
    P2_ROW_TMUX=TMUX--ms--work _p2_restore_row_run "$dir" '{"role":"orchestrator"}'
    [[ "$P2_RESTORE_NAME" == TMUX--ms--work ]] || fail "unknown kind must keep its recorded name, got: $P2_RESTORE_NAME"
    echo "ok: an orchestrator of unknown kind keeps its recorded name"
}

test_orchestrator_ignores_prompt_derived_label() {
    _p2_setup pl '{}'
    local out
    out="$(_p2 start -d --orch-kind repo "$RF_PROJ" -- fix the flaky login test in the billing module today)"
    [[ "$(_rf_field "$out" purpose)" == "★ orchestrator: rf-pl-proj" ]] || fail "label: $(_rf_field "$out" purpose)"
    echo "ok: an orchestrator never takes a prompt-derived label"
}

test_orchestrator_explicit_label_gets_glyph_once() {
    _p2_setup gl '{}'
    local out
    out="$(_p2 start -d --orch-kind repo -n "release train" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "★ release train" ]] || fail "plain -n: $(_rf_field "$out" purpose)"
    out="$(_p2 start -d --orch-kind repo --purpose "★ already starred" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "★ already starred" ]] || fail "starred: $(_rf_field "$out" purpose)"
    out="$(_p2 start -d --orch-kind repo --purpose "☆ hollow star" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "☆ hollow star" ]] || fail "hollow: $(_rf_field "$out" purpose)"
    out="$(_p2 start -d --agent codex --orch-kind fleet -n "the manager" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "★★ the manager" ]] || fail "fleet: $(_rf_field "$out" purpose)"
    echo "ok: an explicit orchestrator label keeps its text and gets the star once"
}

test_rename_adds_glyph_for_known_kind_only() {
    _p2_setup rn '{}'
    local out sess wsess usess
    out="$(_p2 start -d --orch-kind repo "$RF_PROJ")"; sess="$(_rf_session "$out")"
    out="$(_p2 start -d --role worker "$RF_PROJ")"; wsess="$(_rf_session "$out")"
    usess="TMUX--ms--p2-unk"
    _p2_record "$usess" orchestrator "" codex
    _p2_live "$sess" "$wsess" "$usess"
    _p2 rename "$sess" "new words" >/dev/null
    [[ "$(session_record_json "$sess" | jq -r .purpose)" == "★ new words" ]] || fail "known kind: $(session_record_json "$sess" | jq -r .purpose)"
    _p2 rename "$sess" "☆ own glyph" >/dev/null
    [[ "$(session_record_json "$sess" | jq -r .purpose)" == "☆ own glyph" ]] || fail "own glyph was changed"
    _p2 rename "$wsess" "plain worker" >/dev/null
    [[ "$(session_record_json "$wsess" | jq -r .purpose)" == "plain worker" ]] || fail "worker got a glyph"
    _p2 rename "$usess" "unknown kind" >/dev/null
    [[ "$(session_record_json "$usess" | jq -r .purpose)" == "unknown kind" ]] || fail "unknown kind got a glyph"
    echo "ok: rename adds the star for a known-kind orchestrator only"
}

test_replay_keeps_label_verbatim() {
    local dir="$TMPDIR/p2-restore-verbatim"
    P2_ROW_TMUX=TMUX--ms--fm-verbatim _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"repo"}'
    local rec
    rec="$(grep -l 'conv-aaa-111' "$dir/session-metadata"/*.json 2>/dev/null | head -n 1)"
    [[ -n "$rec" ]] || fail "no record: $(ls "$dir/session-metadata")"
    [[ "$(jq -r .purpose "$rec")" != ★* && "$(jq -r .purpose "$rec")" != ☆* ]] \
        || fail "a replayed label must stay verbatim, got: $(jq -r .purpose "$rec")"
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fm-verbatim ]] || fail "a restore keeps the recorded name, got: $P2_RESTORE_NAME"
    echo "ok: a replayed label is kept verbatim and the name is not re-derived"
}

# ── Plan 100 phase 3: label bookkeeping (D11 known names, D12) ─────────────
# Reconcile runs from the sourced script against the fake tmux, a sandbox
# registry (CCTRL_SESSION_METADATA_DIR) and a fixture transcript. Nothing here
# reaches the real tmux server, registry or ~/.claude.

_p3_setup() {
    # args: tag
    _p2_setup "p3$1" '{}'
    P3_TP="$TMPDIR/p3-$1.jsonl"; : > "$P3_TP"
}

_p3_cc() {
    # args: code args... -> code runs in the sourced script with the transcript seam
    # The live conversation is the one recorded for the session; sid-p3 when the
    # record holds no id yet.
    local code="$1"; shift
    TMUX_FAKE_STATE="$P2_STATE" TMUX_LOG="$RF_LOG" PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms P3_TP="$P3_TP" \
        cctrl_source_eval '_session_transcript_path() { printf %s "$P3_TP"; }; _session_id() { local i; i="$(_session_metadata_field "$1" conversation_id)"; echo "${i:-sid-p3}"; }; '"$code" "$@"
}

_p3_rec() {
    # args: session purpose conv(empty = fresh launch with a set) [role kind]
    CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_write_metadata "$1" /tmp @x @x @x "$2" "" cmd "" claude "$3" "" "" "" "" "" "" "" "${4:-worker}" "${5:-}"' "$1" "$2" "$3" "${4:-}" "${5:-}" \
        || fail "fixture record for $1 could not be written"
    _p2_live "$1"
}

_p3_title() {
    # args: session label [raw] -> append a custom-title line like the running process does
    local t="$2 ($1)"
    [[ -n "${3:-}" ]] && t="$2"
    jq -nc --arg t "$t" '{type:"custom-title",customTitle:$t,sessionId:"sid-p3"}' >> "$P3_TP"
}

_p3_purpose() { session_record_json "$1" | jq -r '.purpose // empty'; }
_p3_known() { session_record_json "$1" | jq -r '.label_names_known // empty'; }
_p3_rec_conv() { printf 'conv-p3-%s' "${1//[^a-z0-9]/-}"; }
_p3_reconcile() { _p3_cc '_session_reconcile_names "$@"' "$@" 2>&1; }
_p3_rename() { _p3_cc 'cmd_rename "$@"' "$1" "$2" >/dev/null 2>&1 || fail "rename $1 failed"; }
_p3_state_sum() {
    { (cd "$CCTRL_SESSION_METADATA_DIR" && find . -type f ! -path './.task-registry-locks/*' | sort | while read -r f; do echo "$f"; cat "$f"; done)
      cat "$P3_TP"; grep -c 'set-option' "$RF_LOG" || true; } | shasum | awk '{print $1}'
}

test_reconcile_names_legacy_record_without_known_names_is_not_pulled() {
    _p3_setup l1
    local s=TMUX--ms--p3-legacy out
    _p3_rec "$s" "mine" "$(_p3_rec_conv "$s")"
    _p3_title "$s" "something else"
    out="$(_p3_reconcile)"
    [[ "$(_p3_purpose "$s")" == mine ]] || fail "legacy record was pulled: $(_p3_purpose "$s") / $out"
    assert_not_contains "$(cat "$RF_LOG")" "set-option -t =$s: @cctrl_purpose"
    echo "ok: a record with no known-names set is baselined, never pulled"
}

test_reconcile_names_writes_baseline_once() {
    _p3_setup b1
    local s=TMUX--ms--p3-base out
    _p3_rec "$s" "mine" "$(_p3_rec_conv "$s")"
    _p3_title "$s" "older name"; _p3_title "$s" "latest name"
    out="$(_p3_reconcile --json)"
    [[ "$(jq '.baselines | length' <<< "$out")" == 1 ]] || fail "first run should write one baseline: $out"
    jq -e 'index("mine") != null and index("older name") != null and index("latest name") != null' <<< "$(_p3_known "$s")" >/dev/null \
        || fail "baseline must hold purpose and every title: $(_p3_known "$s")"
    local sum; sum="$(_p3_state_sum)"
    out="$(_p3_reconcile --json)"
    [[ "$(jq '.baselines | length' <<< "$out")" == 0 ]] || fail "second run wrote a baseline again: $out"
    [[ "$(_p3_state_sum)" == "$sum" ]] || fail "second run changed state"
    echo "ok: the baseline is written once"
}

test_reconcile_names_does_not_pull_launch_name_restamp() {
    _p3_setup r1
    local s=TMUX--ms--p3-restamp
    _p3_rec "$s" "launch name" ""
    _p3_title "$s" "launch name"
    _p3_rename "$s" "cctrl label"
    _p3_title "$s" "launch name"        # the running process re-stamps its in-memory name
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "cctrl label" ]] || fail "launch-name re-stamp was pulled: $(_p3_purpose "$s")"
    echo "ok: a re-stamp of the launch name is not pulled"
}

test_reconcile_names_cctrl_label_stays_after_cctrl_rename() {
    _p3_setup c1
    local s=TMUX--ms--p3-stays
    _p3_rec "$s" "first" ""
    _p3_title "$s" "first"
    _p3_rename "$s" "second"
    _p3_reconcile >/dev/null
    _p3_title "$s" "first"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == second ]] || fail "cctrl label did not stay: $(_p3_purpose "$s")"
    echo "ok: cctrl's label wins after cctrl rename"
}

test_reconcile_names_pulls_in_claude_rename_for_worker_and_orchestrator() {
    _p3_setup w1
    local w=TMUX--ms--p3-worker o=TMUX--ms--p3-orch
    _p3_rec "$w" "worker label" ""
    _p3_rec "$o" "★ orch label" "" orchestrator repo
    _p3_title "$w" "worker label"; _p3_title "$o" "★ orch label"
    _p3_reconcile >/dev/null
    _p3_title "$w" "typed in claude"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$w")" == "typed in claude" ]] || fail "worker not pulled: $(_p3_purpose "$w")"
    assert_contains "$(cat "$RF_LOG")" "set-option -t =$w: @cctrl_purpose typed\\ in\\ claude"
    # the orchestrator session uses its own transcript title
    : > "$P3_TP"; _p3_title "$o" "★ orch label"; _p3_title "$o" "orch typed in claude"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$o")" == "★ orch typed in claude" ]] || fail "orchestrator not pulled: $(_p3_purpose "$o")"
    echo "ok: a rename made inside Claude is pulled for a worker and an orchestrator"
}

test_reconcile_names_cctrl_rename_after_pull_stays() {
    _p3_setup a1
    local s=TMUX--ms--p3-afterpull
    _p3_rec "$s" "start" ""
    _p3_title "$s" "start"
    _p3_title "$s" "X from claude"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "X from claude" ]] || fail "pull failed: $(_p3_purpose "$s")"
    _p3_rename "$s" "Y from cctrl"
    _p3_title "$s" "X from claude"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "Y from cctrl" ]] || fail "Y was reverted: $(_p3_purpose "$s")"
    echo "ok: a cctrl rename after a pull stays"
}

test_reconcile_names_no_pull_when_baseline_cannot_be_written() {
    _p3_setup n1
    local s=TMUX--ms--p3-nobase out
    _p3_rec "$s" "mine" "$(_p3_rec_conv "$s")"
    _p3_title "$s" "foreign"
    out="$(_p3_cc '_session_names_known_store() { return 1; }; _session_reconcile_names --json')"
    [[ "$(_p3_purpose "$s")" == mine ]] || fail "pulled without a baseline: $(_p3_purpose "$s")"
    [[ "$(jq -r '.corrections' <<< "$out")" == 0 ]] || fail "no correction expected: $out"
    [[ -z "$(_p3_known "$s")" ]] || fail "a set appeared although the store failed"
    echo "ok: no pull when the baseline cannot be written"
}

test_restore_keeps_known_names_and_pulls_nothing() {
    local dir="$TMPDIR/p3-restore-keep" rec
    _restore_role_fixture "$dir"
    # An existing record for the restored conversation, with a known-names set.
    CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_HOST_PREFIX=ms \
        cctrl_source_eval '_session_write_metadata TMUX--cctrl /tmp @x @x @x "kept label" "" cmd "" claude conv-aaa-111 "" "" "" "" "" "" "" worker "" \
            && _session_update_metadata_field TMUX--cctrl label_names_known "[\"keep me\",\"and me\"]"' \
        || fail "could not seed a record with a set"
    local rout rrc=0
    rout="$(TMUX_LOG="$dir/tmux.log" CCTRL_DEVICE_TAG=ms _restore_run_real "$dir" --only cctrl --yes 2>&1 </dev/null)" || rrc=$?
    [[ "$rrc" -eq 0 ]] || fail "restore failed ($rrc): $(tail -n 6 <<< "$rout")"
    rec="$(grep -l 'conv-aaa-111' "$dir/session-metadata"/*.json | head -n 1)"
    [[ -n "$rec" ]] || fail "no record after restore"
    [[ "$(jq -r '.label_names_known // empty' "$rec")" == '["keep me","and me"]' ]] \
        || fail "restore changed the set: $(jq -r '.label_names_known' "$rec")"
    echo "ok: a restore keeps the known names"
}

test_reconcile_names_full_set_pulls_nothing() {
    _p3_setup f1
    local s=TMUX--ms--p3-full out names
    _p3_rec "$s" "mine" ""
    names="$(jq -nc '[range(0;33) | "name-\(.)"]')"
    _p3_cc '_session_update_metadata_field "$1" label_names_known "$2"' "$s" "$names" || fail "seed full set"
    _p3_title "$s" "brand new typed name"
    out="$(_p3_reconcile --json)"
    [[ "$(_p3_purpose "$s")" == mine ]] || fail "full set pulled: $(_p3_purpose "$s")"
    [[ "$(jq '.full | length' <<< "$out")" == 1 ]] || fail "full session not reported: $out"
    out="$(_p3_reconcile --dry-run --json)"
    [[ "$(jq '.full | length' <<< "$out")" == 1 ]] || fail "dry run must report the full session: $out"
    _p3_rename "$s" "still works"
    [[ "$(_p3_purpose "$s")" == "still works" ]] || fail "rename must keep working on a full set"
    echo "ok: a full set fails closed, is reported, and rename still works"
}

test_restore_of_record_without_known_names_gets_baseline_not_seed() {
    local dir="$TMPDIR/p3-restore-noset" rec
    _p2_restore_row_run "$dir" '{}'
    rec="$(grep -l 'conv-aaa-111' "$dir/session-metadata"/*.json | head -n 1)"
    [[ -n "$rec" ]] || fail "no record after restore"
    [[ "$(jq -r '.label_names_known // "none"' "$rec")" == none ]] || fail "a resumed launch must not seed the set: $(jq -r .label_names_known "$rec")"
    # and its first reconcile baselines instead of pulling
    _p3_setup rs
    local s=TMUX--ms--p3-resumed
    _p3_rec "$s" "kept" "$(_p3_rec_conv "$s")"
    _p3_title "$s" "claude says"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == kept ]] || fail "pulled on the first reconcile: $(_p3_purpose "$s")"
    [[ -n "$(_p3_known "$s")" ]] || fail "no baseline written"
    # a resume with no id (-r picker, -c, --resume=<id>) is not a fresh launch either
    _p3_setup rs3
    local s2=TMUX--ms--p3-picker
    CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_write_metadata "$1" /tmp @x @x @x "lbl" "" cmd "" claude "" "" "" "" "" "" "" "" worker "" "" 1' "$s2" \
        || fail "resuming fixture"
    [[ -z "$(_p3_known "$s2")" ]] || fail "a resume without an id seeded the set: $(_p3_known "$s2")"
    echo "ok: a restored record with no set is baselined, never seeded from the purpose"
}

test_reconcile_names_restamp_after_cctrl_rename_on_legacy_record_not_pulled() {
    _p3_setup lr
    local s=TMUX--ms--p3-legrename
    _p3_rec "$s" "old label" "$(_p3_rec_conv "$s")"
    _p3_title "$s" "older name"
    _p3_rename "$s" "new label"
    _p3_reconcile >/dev/null
    _p3_title "$s" "older name"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "new label" ]] || fail "legacy re-stamp reverted the label: $(_p3_purpose "$s")"
    echo "ok: legacy record, cctrl rename, baseline, re-stamp of the older name: nothing pulled"
}

test_reconcile_names_older_restamped_title_is_never_pulled() {
    _p3_setup ol
    local s=TMUX--ms--p3-older
    _p3_rec "$s" "now" ""
    _p3_title "$s" "now"; _p3_title "$s" "mid"; _p3_title "$s" "now"
    _p3_rename "$s" "latest"
    _p3_title "$s" "mid"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == latest ]] || fail "an older title was pulled: $(_p3_purpose "$s")"
    echo "ok: any title that is earlier in the transcript is never pulled"
}

test_reconcile_names_in_claude_rename_then_cctrl_rename_stays() {
    _p3_setup ic
    local s=TMUX--ms--p3-inclaude
    _p3_rec "$s" "start" ""
    _p3_title "$s" "start"
    _p3_title "$s" "X typed in claude"      # never reconciled
    _p3_rename "$s" "Y from cctrl"
    _p3_title "$s" "X typed in claude"      # re-stamped
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "Y from cctrl" ]] || fail "Y was reverted: $(_p3_purpose "$s")"
    echo "ok: in-Claude rename X, cctrl rename Y, re-stamp of X: Y stays"
}

test_reconcile_names_new_in_claude_rename_after_cctrl_rename_is_pulled() {
    _p3_setup nw
    local s=TMUX--ms--p3-newname
    _p3_rec "$s" "start" ""
    _p3_title "$s" "start"
    _p3_rename "$s" "from cctrl"
    _p3_title "$s" "a brand new name"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "a brand new name" ]] || fail "new in-Claude name not pulled: $(_p3_purpose "$s")"
    echo "ok: a name in no earlier title is pulled even after a cctrl rename"
}

test_reconcile_names_strips_old_tmux_suffix_after_restore() {
    _p3_setup sf
    local s=TMUX--ms--p3-newtmux
    _p3_rec "$s" "the label" ""
    _p3_title "TMUX--ms--p3-oldtmux" "the label"
    _p3_reconcile >/dev/null
    [[ "$(_p3_purpose "$s")" == "the label" ]] || fail "old-suffix title was pulled: $(_p3_purpose "$s")"
    assert_not_contains "$(_p3_known "$s")" "TMUX--"
    echo "ok: a title carrying an older tmux name is the same name"
}

test_reconcile_names_normalises_suffix_on_store_and_compare() {
    cctrl_source_eval '
        [[ "$(_session_name_normalise "a b (TMUX--ms--x)")" == "a b" ]] || exit 1
        [[ "$(_session_name_normalise "a b (TMUX--other--y)  ")" == "a b" ]] || exit 2
        [[ "$(_session_name_normalise "  a (b) ")" == "a (b)" ]] || exit 3
        [[ -z "$(_session_name_normalise "(TMUX--only)")" ]] || exit 4
        [[ -z "$(_session_name_normalise "TMUX--ms--bare")" ]] || exit 5
        [[ "$(_session_names_known_json "[]" "n (TMUX--a)" "m" "n (TMUX--b)")" == "[\"m\",\"n\"]" ]] || exit 6' \
        || fail "normalisation check failed at step $?"
    echo "ok: names are normalised before store and compare"
}

test_reconcile_names_dry_run_writes_nothing() {
    _p3_setup dr
    local s=TMUX--ms--p3-dry t=TMUX--ms--p3-dry2 sum
    _p3_rec "$s" "mine" "$(_p3_rec_conv "$s")"   # baseline case
    _p3_title "$s" "foreign"
    sum="$(_p3_state_sum)"
    _p3_reconcile --dry-run >/dev/null; [[ "$(_p3_state_sum)" == "$sum" ]] || fail "dry run (text, baseline) wrote"
    _p3_reconcile --dry-run --json >/dev/null; [[ "$(_p3_state_sum)" == "$sum" ]] || fail "dry run (json, baseline) wrote"
    # correction case: a record with a set and a new name
    _p3_reconcile >/dev/null
    _p3_title "$s" "typed later"
    sum="$(_p3_state_sum)"
    _p3_reconcile --json --dry-run >/dev/null; [[ "$(_p3_state_sum)" == "$sum" ]] || fail "dry run (json, correction) wrote"
    _p3_reconcile --dry-run >/dev/null; [[ "$(_p3_state_sum)" == "$sum" ]] || fail "dry run (text, correction) wrote"
    echo "ok: --dry-run writes no metadata, tmux option or transcript line"
}

test_reconcile_names_dry_run_reports_would_be_corrections() {
    _p3_setup dc
    local s=TMUX--ms--p3-would out
    _p3_rec "$s" "mine" ""
    _p3_title "$s" "mine"; _p3_reconcile >/dev/null
    _p3_title "$s" "typed in claude"
    out="$(_p3_reconcile --dry-run --json)"
    jq -e '.dry_run == true and .corrections == 1 and .details[0].new == "typed in claude" and .details[0].old == "mine"' <<< "$out" >/dev/null \
        || fail "dry-run json: $out"
    [[ "$(_p3_purpose "$s")" == mine ]] || fail "dry run changed the label"
    jq -e '.dry_run == false' <<< "$(_p3_reconcile --json)" >/dev/null || fail "real json must say dry_run false"
    echo "ok: --dry-run reports the corrections it would make"
}

test_reconcile_names_help_and_unknown_flag_write_nothing() {
    _p3_setup hf
    local s=TMUX--ms--p3-help out rc=0 sum
    _p3_rec "$s" "mine" "$(_p3_rec_conv "$s")"
    _p3_title "$s" "foreign"
    sum="$(_p3_state_sum)"
    out="$(_p3_reconcile --help)" || fail "--help must exit 0"
    assert_contains "$out" "Usage: cctrl session reconcile-names"
    out="$(_p3_reconcile -h --json)" || fail "-h must exit 0"
    [[ "$(_p3_state_sum)" == "$sum" ]] || fail "--help wrote"
    _p3_cc '_session_reconcile_names "$@"' --bogus >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "unknown flag must exit 64, got $rc"
    rc=0; _p3_cc '_session_reconcile_names "$@"' --dry-run --bogus >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "unknown flag after --dry-run must exit 64, got $rc"
    [[ "$(_p3_state_sum)" == "$sum" ]] || fail "an unknown flag wrote"
    echo "ok: --help and an unknown flag write nothing (unknown exits 64)"
}

test_rename_self_resolves_current_session() {
    _p3_setup rs1
    local s=TMUX--ms--p3-self
    _p3_rec "$s" "before" ""
    TMUX_FAKE_STATE="$P2_STATE" TMUX_LOG="$RF_LOG" PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$s" \
        "$RF_COPY/cctrl" rename --self "after self" </dev/null >/dev/null 2>&1 || fail "rename --self failed"
    [[ "$(_p3_purpose "$s")" == "after self" ]] || fail "label not changed: $(_p3_purpose "$s")"
    echo "ok: rename --self resolves the current session"
}

test_rename_self_outside_session_exits_64() {
    _p3_setup rs2
    local s=TMUX--ms--p3-noself rc=0 sum
    _p3_rec "$s" "before" ""
    sum="$(_p3_state_sum)"
    TMUX_FAKE_STATE="$P2_STATE" TMUX_LOG="$RF_LOG" PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_SESSION_NAME="$s" \
        "$RF_COPY/cctrl" rename --self "x" </dev/null >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "no CCTRL_SESSION_KIND must exit 64, got $rc"
    rc=0
    TMUX_FAKE_STATE="$P2_STATE" TMUX_LOG="$RF_LOG" PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_SESSION_KIND=codex CCTRL_SESSION_NAME="$s" \
        "$RF_COPY/cctrl" rename --self "x" </dev/null >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "a non-tmux kind must exit 64, got $rc"
    [[ "$(_p3_state_sum)" == "$sum" ]] || fail "a refused --self changed state"
    echo "ok: rename --self outside a cctrl tmux session exits 64"
}

# ── cctrl rename and the live Claude title ─────────────────────────────────
# A running Claude shows the name it holds in memory; a custom-title line
# appended to the transcript never reaches it. Fixture: a Claude session file
# whose `name` is what the UI shows, and a tmux wrapper that plays Claude: on
# Enter it applies a pasted `/rename <name>` to that file.

_rlive_setup() {
    # args: tag status [turn]
    make_fake_tmux "$TMPDIR/tmux"
    RL_DIR="$TMPDIR/rlive-$1"; RL_LOG="$RL_DIR/tmux.log"; RL_SESS="TMUX--ms--rlive-$1"
    mkdir -p "$RL_DIR/bin"; : > "$RL_LOG"
    write_claude_session_file "$RL_DIR/sessions" 12345 "$2" "" "${3:-}"
    RL_SF="$RL_DIR/sessions/12345.json"
    RL_TP="$CLAUDE_CONFIG_DIR/projects/fixture/$(jq -r .sessionId "$RL_SF").jsonl"
    cat > "$RL_DIR/bin/tmux" <<'SH'
#!/usr/bin/env bash
"$RL_FAKE" "$@" || exit $?
if [[ "${1:-}" == send-keys && "${RL_DEAF:-}" != 1 ]]; then
    n="$(cat "$TMUX_BUFFER_FILE")"
    [[ "$n" == "/rename "* ]] || exit 0
    jq --arg n "${n#/rename }" '.name = $n' "$RL_SF" > "$RL_SF.tmp" && mv "$RL_SF.tmp" "$RL_SF"
fi
exit 0
SH
    chmod +x "$RL_DIR/bin/tmux"
    RL_CAP="$(printf '%s\n' '● done.' '────────────────────' '❯ ' '────────────────────')"
    CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_write_metadata "$1" /tmp @x @x @x "before" "" cmd "" claude "" "" "" "" "" "" "" "" worker ""' "$RL_SESS" \
        || fail "fixture record for $RL_SESS could not be written"
}

_rlive() {
    # args: label [env...] -> RL_OUT (stdout and stderr) of a rename of RL_SESS.
    # Only ps is stubbed out (the pane pid is fake): the pane runs claude.
    local label="$1"; shift
    RL_OUT="$(env PATH="$RL_DIR/bin:$PATH" RL_FAKE="$TMPDIR/tmux" RL_SF="$RL_SF" TMUX_LOG="$RL_LOG" TMUX_BUFFER_FILE="$RL_DIR/buffer" \
        TMUX_FAKE_HAS_SESSION="$RL_SESS" TMUX_FAKE_CAPTURE_PANE="$RL_CAP" CCTRL_CLAUDE_SESSIONS_DIR="$RL_DIR/sessions" \
        CCTRL_HOST_PREFIX=ms CCTRL_NO_MAIN=1 "$@" \
        "$BASH" -c 'source "$0"; _session_agent_cmd() { echo claude; }; cmd_rename "$@"' "$ROOT/cctrl" "${RL_ARGS[@]:-$RL_SESS}" "$label" 2>&1)" \
        || fail "rename must exit 0: $RL_OUT"
}

_rlive_live() { jq -r .name "$RL_SF"; }
_rlive_last_title() { grep '"custom-title"' "$RL_TP" | tail -n 1 | jq -r .customTitle; }
_rlive_not_typed() {
    # args: case label -> nothing typed, honest message, transcript fallback written
    assert_not_contains "$(cat "$RL_LOG")" "paste-buffer"
    assert_not_contains "$(cat "$RL_LOG")" "send-keys"
    [[ "$(_rlive_live)" == fixture ]] || fail "$1: the live title changed"
    assert_contains "$RL_OUT" "live title NOT changed"
    assert_not_contains "$RL_OUT" "live Claude title)"
    [[ "$(_rlive_last_title)" == "$2 ($RL_SESS)" ]] || fail "$1: no transcript fallback: $(_rlive_last_title)"
}

test_rename_changes_live_claude_title() {
    local RL_DIR RL_LOG RL_SESS RL_SF RL_TP RL_CAP RL_OUT RL_ARGS=() st
    for st in idle shell; do
        _rlive_setup "ok-$st" "$st"
        _rlive "new words"
        [[ "$(_rlive_live)" == "new words ($RL_SESS)" ]] || fail "$st: the live title is still '$(_rlive_live)': $RL_OUT"
        [[ "$(cat "$RL_DIR/buffer")" == "/rename new words ($RL_SESS)" ]] || fail "$st: typed: $(cat "$RL_DIR/buffer")"
        [[ "$(grep -c 'send-keys' "$RL_LOG")" -eq 1 ]] || fail "$st: expected one Enter"
        assert_contains "$RL_OUT" "metadata + tmux + live Claude title"
        jq -e 'index("new words") != null' <<< "$(session_record_json "$RL_SESS" | jq -r .label_names_known)" >/dev/null \
            || fail "$st: the label is not in the known names"
        # The same label again: the title is already right, so nothing is typed.
        : > "$RL_LOG"
        _rlive "new words"
        assert_not_contains "$(cat "$RL_LOG")" "paste-buffer"
        assert_contains "$RL_OUT" "live Claude title"
    done
    # A leading slash is an argument of /rename, never a command of its own.
    _rlive_setup slash idle
    _rlive "  /clear now"
    [[ "$(cat "$RL_DIR/buffer")" == "/rename /clear now ($RL_SESS)" ]] || fail "slash label: $(cat "$RL_DIR/buffer")"
    echo "ok: rename of an idle Claude session changes the title the UI shows"
}

test_rename_never_types_into_unready_claude() {
    local RL_DIR RL_LOG RL_SESS RL_SF RL_TP RL_CAP RL_OUT RL_ARGS=()
    _rlive_setup busy busy; _rlive "lbl"; _rlive_not_typed busy "lbl"
    assert_contains "$RL_OUT" "claude status busy"
    _rlive_setup dialog idle
    RL_CAP="$(printf '%s\n' '│ Do you want to proceed?   │' '│ ❯ 1. Yes                  │' '│   2. No                   │')"
    _rlive "lbl"; _rlive_not_typed dialog "lbl"
    _rlive_setup draft idle
    RL_CAP="$(printf '%s\n' '────────────────────' '❯ half typed reply' '────────────────────')"
    _rlive "lbl"; _rlive_not_typed draft "lbl"
    assert_contains "$RL_OUT" "unsent draft"
    # --self runs inside the session's own turn, whatever the status file says.
    _rlive_setup self idle; RL_ARGS=(--self)
    _rlive "lbl" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$RL_SESS"; _rlive_not_typed self "lbl"
    RL_ARGS=("$RL_SESS"); : > "$RL_LOG"
    _rlive "lbl2" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$RL_SESS"; _rlive_not_typed self-by-name "lbl2"
    echo "ok: rename types nothing into a busy session, a dialog, a draft or itself, and says so"
}

test_rename_label_never_becomes_a_second_prompt() {
    local RL_DIR RL_LOG RL_SESS RL_SF RL_TP RL_CAP RL_OUT RL_ARGS=() long
    _rlive_setup nl idle
    _rlive $'one\n/clear'; _rlive_not_typed newline $'one\n/clear'
    _rlive_setup esc idle
    _rlive $'one\x1b[201~two'; _rlive_not_typed escape $'one\x1b[201~two'
    _rlive_setup cr idle
    _rlive $'one\rtwo'; _rlive_not_typed cr $'one\rtwo'
    # Claude cuts a name at about 200 characters, which would lose the
    # " (TMUX--...)" suffix: the limit counts the suffix.
    _rlive_setup long idle
    printf -v long '%0*d' "$(( 200 - ${#RL_SESS} - 3 ))" 0
    _rlive "$long"; _rlive_not_typed long "$long"
    assert_contains "$RL_OUT" "label is too long"
    assert_contains "$RL_OUT" "shorter label"
    assert_not_contains "$RL_OUT" "when it is idle"
    long="${long%0}"; : > "$RL_LOG"
    _rlive "$long"
    [[ "$(_rlive_live)" == "$long ($RL_SESS)" ]] || fail "a name of 199 characters must be typed: $RL_OUT"
    echo "ok: a label with control characters or an overlong one is never typed"
}

test_rename_unconfirmed_is_reported_honestly() {
    local RL_DIR RL_LOG RL_SESS RL_SF RL_TP RL_CAP RL_OUT RL_ARGS=()
    _rlive_setup deaf idle
    _rlive "lbl" RL_DEAF=1
    assert_contains "$RL_OUT" "not confirmed"
    [[ "$(_rlive_last_title)" == "lbl ($RL_SESS)" ]] || fail "unconfirmed: no transcript fallback"
    _rlive_setup sayfail idle
    _rlive "lbl" TMUX_FAKE_PASTE_FAIL=1
    assert_contains "$RL_OUT" "live title NOT changed: paste failed"
    [[ "$(_rlive_last_title)" == "lbl ($RL_SESS)" ]] || fail "paste failure: no transcript fallback"
    echo "ok: an unconfirmed or failed /rename is reported and the transcript still gets the title"
}

test_rename_back_to_live_title_fixes_transcript() {
    # A refused rename leaves its title last in the transcript. Renaming back
    # to what Claude already shows types nothing but must correct that.
    local RL_DIR RL_LOG RL_SESS RL_SF RL_TP RL_CAP RL_OUT RL_ARGS=() idle_cap n
    _rlive_setup back idle; idle_cap="$RL_CAP"
    _rlive "AAA"
    RL_CAP="$(printf '%s\n' '────────────────────' '❯ half typed reply' '────────────────────')"
    _rlive "BBB"
    [[ "$(_rlive_last_title)" == "BBB ($RL_SESS)" ]] || fail "setup: $(_rlive_last_title)"
    RL_CAP="$idle_cap"; : > "$RL_LOG"
    _rlive "AAA"
    assert_not_contains "$(cat "$RL_LOG")" "paste-buffer"
    assert_contains "$RL_OUT" "live Claude title"
    [[ "$(_rlive_last_title)" == "AAA ($RL_SESS)" ]] || fail "the transcript still ends with $(_rlive_last_title)"
    n="$(grep -c '"custom-title"' "$RL_TP")"
    _rlive "AAA"
    [[ "$(grep -c '"custom-title"' "$RL_TP")" == "$n" ]] || fail "a matching transcript title was appended again"
    echo "ok: renaming back to the live title also corrects the transcript"
}

test_rename_without_transcript_says_live_title_unchanged() {
    local RL_DIR RL_LOG RL_SESS RL_SF RL_TP RL_CAP RL_OUT RL_ARGS=()
    _rlive_setup notp idle
    rm -f "$RL_TP"
    _rlive "lbl"
    assert_not_contains "$(cat "$RL_LOG")" "paste-buffer"
    assert_contains "$RL_OUT" "live title NOT changed: no transcript yet"
    assert_contains "$RL_OUT" "first turn"
    [[ "$(_rlive_live)" == fixture && ! -e "$RL_TP" ]] || fail "no transcript: something was written"
    echo "ok: rename of a Claude with no turns yet says the live title did not change"
}

test_rename_live_title_real_tmux() {
    # Real tmux, ps and pane capture on the suite's private socket. The pane
    # runs a stand-in named claude that draws an empty composer, reads one line
    # and applies a /rename to its own session file.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    local dir="$TMPDIR/rlive-real" s="TMUX--ms--rlive-real-$$" out sdir i name=""
    sdir="$dir/sessions"; mkdir -p "$sdir"
    cat > "$dir/pane.sh" <<'SH'
sf="$1/$$.json"
mkdir -p "$2/fixture"
printf '%s\n' '{"message":{"role":"assistant","content":[{"type":"text","text":"Done."}]}}' > "$2/fixture/rlive-real.jsonl"
jq -n --argjson p "$$" '{pid:$p,status:"idle",name:"old",sessionId:"rlive-real"}' > "$sf"
printf '────────────────────\n❯ \n────────────────────\n'
while IFS= read -r line; do
    [[ "$line" == "/rename "* ]] || continue
    jq --arg n "${line#/rename }" '.name = $n' "$sf" > "$sf.tmp" && mv "$sf.tmp" "$sf"
done
SH
    tmux -f /dev/null new-session -d -s "$s" -x 120 -y 30 "exec -a claude '$BASH' '$dir/pane.sh' '$sdir' '$dir/projects'" \
        || fail "could not start the private tmux session"
    for (( i = 0; i < 100; i++ )); do
        [[ "$(tmux capture-pane -p -t "=$s:" 2>/dev/null)" == *❯* ]] && break
        sleep 0.1
    done
    out="$(CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$dir/projects" CCTRL_HOST_PREFIX=ms "$ROOT/cctrl" rename "$s" "real words" 2>&1)" || true
    name="$(jq -r .name "$sdir"/*.json 2>/dev/null)"
    tmux kill-session -t "=$s" 2>/dev/null || true
    [[ "$name" == "real words ($s)" ]] || fail "live title is '$name': $out"
    assert_contains "$out" "live Claude title"
    echo "ok: rename reaches a live pane through real tmux"
}

test_auto_label_for_handoff_prompt_uses_slug() {
    cctrl_source_eval '
        [[ "$(_generate_auto_purpose "resume from handoff smoke-x" myrepo)" == "myrepo: smoke-x" ]] || exit 1
        [[ "$(_generate_auto_purpose "Resume from handoff plan100-phase3. Then do more things" myrepo)" == "myrepo: plan100-phase3" ]] || exit 2
        [[ "$(CCTRL_TITLE_MODE=heuristic _generate_auto_purpose "fix the login bug" myrepo)" == "myrepo: fix the login bug" ]] || exit 3' \
        || fail "auto label check failed at step $?"
    _p2_setup hs '{}'
    local out
    out="$(CCTRL_TITLE_MODE=heuristic _p2 start -d "$RF_PROJ" -m "resume from handoff smoke-x")" || fail "launch failed: $out"
    [[ "$(_rf_field "$out" purpose)" == "${RF_PROJ##*/}: smoke-x" ]] || fail "launch label: $(_rf_field "$out" purpose)"
    echo "ok: a resume-from-handoff prompt is labelled <repo>: <slug>"
}

test_set_role_relabel_writes_canonical_label() {
    _p2_setup rl '{}'
    local out sess
    out="$(_p2 start -d --role worker --purpose "plain" "$RF_PROJ")"; sess="$(_rf_session "$out")"
    _p2_live "$sess"
    _p2 session set-role "$sess" orchestrator --orch-kind repo >/dev/null
    [[ "$(session_record_json "$sess" | jq -r .purpose)" == plain ]] || fail "set-role without --relabel must not relabel"
    _p2 session set-role "$sess" orchestrator --orch-kind repo --relabel >/dev/null
    [[ "$(session_record_json "$sess" | jq -r .purpose)" == "★ orchestrator: rf-rl-proj" ]] \
        || fail "relabel: $(session_record_json "$sess" | jq -r .purpose)"
    local rc=0
    _p2 session set-role "$sess" worker --relabel >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--relabel on a worker must exit 64, got $rc"
    assert_not_contains "$(cat "$RF_LOG")" "kill-session"
    echo "ok: set-role --relabel writes the canonical label and nothing renames the session"
}

test_codex_title_skips_repo_prefix_for_star_label() {
    local out
    out="$(cctrl_source_eval '_session_app_display_name TMUX--ms--orch-cctrl "★ orchestrator: cctrl" /x/cctrl; echo; _session_app_display_name TMUX--ms--cctrl "fix it" /x/cctrl')"
    assert_contains "$out" "★ orchestrator: cctrl (TMUX--ms--orch-cctrl)"
    assert_not_contains "$out" "cctrl: ★"
    assert_contains "$out" "cctrl: fix it (TMUX--ms--cctrl)"
    echo "ok: the Codex title skips its repo prefix for a star label"
}

test_repo_label_default_ships_no_private_names() {
    # D6a: the shipped source and default config carry no repo-label map; an
    # unmapped slug is title-cased from its basename.
    local d="$TMPDIR/repo-label-default" out
    rm -rf "$d"; mkdir -p "$d/home"
    ! grep -q "repo_labels" "$ROOT/share/config.default.json" \
        || fail "the shipped default config must not carry repo_labels"
    out="$(HOME="$d/home" CCTRL_USER_CONFIG="$d/home/.config/cctrl/config.json" CCTRL_CONFIG_LOCAL="$d/none.json" \
        cctrl_source_eval '_session_pretty_repo_label my-portal; echo; _session_pretty_repo_label cctrl; echo; _session_repo_name /x/some-repo')"
    assert_contains "$out" "My Portal"
    assert_contains "$out" "Some Repo"
    assert_not_contains "$out" "Portal"$'\n'"Portal"
    echo "ok: repo labels default to title-cased basenames with no shipped map"
}

test_repo_label_map_comes_from_config() {
    # D6a: a repo_labels object in the user config or config.local.json maps a
    # slug to a display name; local wins over user; unmapped slugs fall back.
    local d="$TMPDIR/repo-label-config" out
    rm -rf "$d"; mkdir -p "$d/home/.config/cctrl"
    printf '{"repo_labels":{"my-portal":"The Portal","alpha":"User Alpha"}}\n' > "$d/home/.config/cctrl/config.json"
    printf '{"repo_labels":{"alpha":"Local Alpha"}}\n' > "$d/local.json"
    out="$(HOME="$d/home" CCTRL_USER_CONFIG="$d/home/.config/cctrl/config.json" CCTRL_CONFIG_LOCAL="$d/local.json" \
        cctrl_source_eval '_session_pretty_repo_label my-portal; echo; _session_pretty_repo_label alpha; echo; _session_pretty_repo_label other-repo')"
    assert_contains "$out" "The Portal"
    assert_contains "$out" "Local Alpha"
    assert_not_contains "$out" "User Alpha"
    assert_contains "$out" "Other Repo"
    printf '{"repo_labels":"not-an-object"}\n' > "$d/local.json"
    out="$(HOME="$d/home" CCTRL_USER_CONFIG="$d/home/.config/cctrl/config.json" CCTRL_CONFIG_LOCAL="$d/local.json" \
        cctrl_source_eval '_session_pretty_repo_label my-portal')"
    assert_contains "$out" "The Portal"
    echo "ok: repo_labels in config maps slugs; local overrides user; bad shape is ignored"
}

test_public_hygiene_deny_list_bites() {
    # D6a: the deny-pattern file blocks a planted name, masked, standalone and
    # through the tracked/local default files; nothing private is tracked.
    local d="$TMPDIR/pub-hygiene-deny" chk="$ROOT/tests/check-public-hygiene.py" out rc
    local planted="zq""xvault"
    rm -rf "$d"; mkdir -p "$d"
    git -C "$d" init -q
    printf 'clean line\n' > "$d/clean.md"
    printf 'notes about %s here\n' "$planted" > "$d/dirty.md"
    printf '# comment\n%s\n' "$planted" > "$d/deny.txt"
    git -C "$d" add clean.md dirty.md
    rc=0; out="$(cd "$d" && python3 "$chk" --deny "$d/deny.txt" 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "deny pattern did not block a planted name (rc=$rc): $out"
    assert_contains "$out" "dirty.md:1: deny-pattern:"
    if grep -qF "$planted" <<< "$out"; then fail "deny hit printed unmasked: $out"; fi
    rc=0; out="$(cd "$d" && python3 "$chk" --deny /dev/null 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "an empty deny file blocked a clean tree (rc=$rc): $out"
    printf '(' > "$d/bad.txt"
    rc=0; (cd "$d" && python3 "$chk" --deny "$d/bad.txt" >/dev/null 2>&1) || rc=$?
    [[ "$rc" -eq 2 ]] || fail "a malformed deny pattern did not exit 2 (rc=$rc)"
    [[ -f "$ROOT/tests/public-hygiene-deny.txt" ]] || fail "tracked deny file is missing"
    echo "ok: the deny list blocks a planted name (masked), tolerates empty, rejects bad regex"
}

test_remote_orchestrator_launch_injects_no_default_purpose() {
    _remote_role_fixture p2np
    local out
    SSH_PRE_OUT='role=orchestrator orch_kind=repo' _p2_ok "remote launch failed" _remote_role @k
    assert_not_contains "$(tail -n 1 "$RR_LOG")" "--purpose"
    : > "$RR_LOG"
    SSH_PRE_OUT='role=worker orch_kind=-' _p2_ok "remote worker launch failed" _remote_role @k
    assert_contains "$(tail -n 1 "$RR_LOG")" "--purpose"
    echo "ok: a remote orchestrator launch injects no default purpose"
}

test_second_fleet_manager_same_runtime_refused_65() {
    _p2_setup g1 '{}'
    _p2_fleet_live
    local before out rc=0
    before="$(_p2_new_count)"
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected 65, got $rc: $out"
    assert_contains "$out" "$P2_FLEET"
    assert_contains "$out" "--succeeds $P2_FLEET"
    assert_contains "$out" "CCTRL_ALLOW_SECOND_FLEET_MANAGER=1"
    [[ "$(_p2_new_count)" == "$before" ]] || fail "a refused launch must not create a session"
    [[ ! -d "$(_p2_lock_dir codex)" ]] || fail "a refusal must release the lock"
    echo "ok: a second fleet manager of the same runtime is refused with 65"
}

test_fleet_launch_never_gets_index_suffix() {
    _p2_setup g2 '{}'
    local out rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    # A live NON-fleet session holds the exact name: refuse, never fleet-codex--2.
    _p2_setup g2b '{}'
    _p2_record TMUX--ms--fleet-codex worker "" codex
    _p2_live TMUX--ms--fleet-codex
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected 65, got $rc: $out"
    assert_contains "$out" "not a fleet manager"
    assert_not_contains "$(cat "$RF_LOG")" "fleet-codex--2"
    echo "ok: a fleet launch never gets an index suffix"
}

test_old_named_fleet_manager_with_role_blocks_new_one() {
    _p2_setup g3 '{}'
    _p2_record TMUX--ms--fm-orchestrator orchestrator fleet codex
    _p2_live TMUX--ms--fm-orchestrator
    local out rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected 65, got $rc: $out"
    assert_contains "$out" "TMUX--ms--fm-orchestrator"
    echo "ok: a tagged fm-orchestrator blocks a new fleet manager"
}

test_fleet_manager_other_runtime_allowed() {
    _p2_setup g4 '{}'
    _p2_record TMUX--ms--fleet-claude orchestrator fleet claude
    _p2_live TMUX--ms--fleet-claude
    local out
    _p2_ok "a codex fleet manager beside a live claude one was refused" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    echo "ok: a fleet manager of another runtime is allowed"
}

test_repo_and_unknown_kind_sessions_never_trip_guard() {
    _p2_setup g5 '{}'
    _p2_record TMUX--ms--p2-unkn orchestrator "" codex
    _p2_record TMUX--ms--orch-other orchestrator repo codex
    _p2_live TMUX--ms--p2-unkn TMUX--ms--orch-other
    local out
    _p2_ok "fleet launch tripped by repo/unknown sessions" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    _p2_ok "repo launch refused" _p2 start -d --orch-kind repo "$RF_PROJ"
    echo "ok: repo and unknown-kind orchestrators never trip the guard"
}

test_guard_runs_only_after_kind_known() {
    _p2_setup g6 '{}'
    _p2_fleet_live
    local out rc=0
    out="$(_p2 start -d --agent codex --role orchestrator "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 78 ]] || fail "an ambiguous launch must answer 78, got $rc: $out"
    echo "ok: the guard runs only after the kind is known"
}

test_concurrent_fleet_launch_refused_by_lock() {
    _p2_setup lk1 '{}'
    _p2_lock codex "$(date +%s)" "$$"
    local out rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected 65, got $rc: $out"
    assert_contains "$out" "in progress"
    [[ -d "$(_p2_lock_dir codex)" ]] || fail "the held lock must survive a refused launch"
    [[ "$(_p2_new_count)" == 0 ]] || fail "nothing may be created"
    echo "ok: a held fleet lock refuses a concurrent launch"
}

test_stale_fleet_lock_is_reclaimed() {
    _p2_setup lk2 '{}'
    local dead
    ( : ) & dead=$!; wait "$dead" 2>/dev/null || true
    _p2_lock codex "$(date +%s)" "$dead"
    local out
    _p2_ok "a dead-pid lock must be reclaimed" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    [[ ! -d "$(_p2_lock_dir codex)" ]] || fail "the lock must be released after the launch"
    echo "ok: a lock with a dead pid is reclaimed"
}

test_fleet_lock_older_than_limit_is_reclaimed_even_with_live_pid() {
    _p2_setup lk3 '{}'
    _p2_lock codex "$(( $(date +%s) - 300 ))" "$$"
    local out
    _p2_ok "an old lock must be reclaimed" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    echo "ok: a lock older than the limit is reclaimed whatever its pid"
}

test_fleet_lock_without_pid_file_is_held_only_briefly() {
    _p2_setup lk4 '{}'
    _p2_lock codex "$(date +%s)" ""
    local out rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "a fresh pid-less lock is held, got $rc: $out"
    rm -rf "$(_p2_lock_dir codex)"
    _p2_lock codex "$(( $(date +%s) - 30 ))" ""
    _p2_ok "an older pid-less lock must be reclaimed" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    echo "ok: a lock without a pid file is held only briefly"
}

test_fleet_lock_max_age_is_read_in_base_10_and_never_evaluated() {
    # CCTRL_FLEET_LOCK_MAX_AGE went into (( )) as written: "08" raised "value
    # too great for base" (so an old lock with a live pid was never stale), a
    # non-digit value such as "abc" made the command exit ("abc: unbound
    # variable" under set -u), and BASH_VERSINFO[$(cmd)0] ran cmd. Now a
    # non-digit value falls back to 120.
    local meta="$TMPDIR/lock-age-meta" err="$TMPDIR/lock-age.err" marker="$TMPDIR/lock-age-marker"
    _lk_try() { # max-age ("-" = unset) lock-age-seconds -> "rc=N" on stdout, stderr in $err
        rm -rf "$meta"; mkdir -p "$meta/.fleet-manager-codex.lock"
        printf '%s\n' "$(( $(date +%s) - $2 ))" > "$meta/.fleet-manager-codex.lock/created"
        printf '%s\n' "$$" > "$meta/.fleet-manager-codex.lock/pid"
        local body='SESSION_METADATA_DIR="$1"; rc=0; _fleet_lock_acquire codex || rc=$?; echo "rc=$rc"'
        if [[ "$1" == "-" ]]; then
            ( unset CCTRL_FLEET_LOCK_MAX_AGE; cctrl_source_eval "$body" "$meta" 2>"$err" )
        else
            CCTRL_FLEET_LOCK_MAX_AGE="$1" cctrl_source_eval "$body" "$meta" 2>"$err"
        fi
    }
    local out
    # "08" is 8: a 3 s old lock with a live pid is held, a 30 s old one is stale.
    out="$(_lk_try 08 3)"
    [[ "$out" == "rc=1" ]] || fail "max age 08: a 3 s old live lock must be held, got $out: $(cat "$err")"
    out="$(_lk_try 08 30)"
    [[ "$out" == "rc=0" ]] || fail "max age 08: a 30 s old lock must be reclaimed, got $out: $(cat "$err")"
    ! grep -q "value too great for base" "$err" || fail "max age 08 read as octal: $(cat "$err")"
    # An expression is never evaluated, and falls back to 120. BASH_VERSINFO
    # is always set, so the old code would have run the substitution and then
    # compared a number; the marker proves the injection without depending on
    # whether bash runs a subscript before raising "unbound variable".
    rm -f "$marker"
    out="$(_lk_try "BASH_VERSINFO[\$(touch $marker)0]" 30)"
    [[ ! -e "$marker" ]] || fail "CCTRL_FLEET_LOCK_MAX_AGE was evaluated as an expression"
    [[ "$out" == "rc=1" ]] || fail "an expression must fall back to 120 (30 s lock held), got $out: $(cat "$err")"
    # A non-digit value gets 120: held at 30 s, stale at 300 s.
    out="$(_lk_try abc 30)"
    [[ "$out" == "rc=1" ]] || fail "max age abc must fall back to 120 (30 s lock held), got $out: $(cat "$err")"
    out="$(_lk_try abc 300)"
    [[ "$out" == "rc=0" ]] || fail "max age abc must fall back to 120 (300 s lock stale), got $out: $(cat "$err")"
    # More than 18 significant digits falls back to 120: held at 30 s, stale at 300 s.
    out="$(_lk_try 99999999999999999999 30)"
    [[ "$out" == "rc=1" ]] || fail "a 20-digit max age must fall back to 120 (30 s lock held), got $out: $(cat "$err")"
    out="$(_lk_try 99999999999999999999 300)"
    [[ "$out" == "rc=0" ]] || fail "a 20-digit max age must fall back to 120 (300 s lock stale), got $out: $(cat "$err")"
    # Unset is 120, empty is 120, and 0 stays 0 (any lock older than 0 s is stale).
    out="$(_lk_try - 30)"
    [[ "$out" == "rc=1" ]] || fail "unset max age must be 120 (30 s lock held), got $out: $(cat "$err")"
    out="$(_lk_try - 300)"
    [[ "$out" == "rc=0" ]] || fail "unset max age must be 120 (300 s lock stale), got $out: $(cat "$err")"
    out="$(_lk_try "" 30)"
    [[ "$out" == "rc=1" ]] || fail "empty max age must be 120, got $out: $(cat "$err")"
    out="$(_lk_try 0 3)"
    [[ "$out" == "rc=0" ]] || fail "max age 0 must make a 3 s old lock stale, got $out: $(cat "$err")"
    rm -rf "$meta"
    unset -f _lk_try
    echo "ok: CCTRL_FLEET_LOCK_MAX_AGE is read in base 10 and never evaluated"
}

test_override_env_is_unset_before_tmux_new_session() {
    _p2_setup ov1 '{}'
    _p2_fleet_live
    mv "$TMPDIR/tmux" "$TMPDIR/tmux.real"
    cat > "$TMPDIR/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "new-session" ]]; then
    printf 'ENV allow=%s noinput=%s\n' "${CCTRL_ALLOW_SECOND_FLEET_MANAGER-unset}" "${CCTRL_NO_INPUT-unset}" >> "${P2_ENVLOG:?}"
fi
exec "$(dirname "$0")/tmux.real" "$@"
SH
    chmod +x "$TMPDIR/tmux"
    local envlog="$TMPDIR/p2-env.log" out
    : > "$envlog"
    P2_ENVLOG="$envlog" CCTRL_ALLOW_SECOND_FLEET_MANAGER=1 CCTRL_NO_INPUT=1 _p2_ok "override launch failed" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    assert_contains "$(cat "$envlog")" "allow=unset noinput=unset"
    echo "ok: the override and no-input variables are unset before tmux new-session"
}

test_allow_second_fleet_manager_env_override() {
    _p2_setup ov2 '{}'
    _p2_fleet_live
    local out
    CCTRL_ALLOW_SECOND_FLEET_MANAGER=1 _p2_ok "override refused" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    assert_contains "$out" "CCTRL_ALLOW_SECOND_FLEET_MANAGER=1"
    assert_contains "$out" "$P2_FLEET"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex--2"
    [[ ! -d "$(_p2_lock_dir codex)" ]] || fail "the override path must not leave a lock"
    echo "ok: CCTRL_ALLOW_SECOND_FLEET_MANAGER=1 allows a second fleet manager and says so"
}

test_succeeds_allows_one_handover_and_relabels_predecessor() {
    _p2_setup su1 '{}'
    _p2_fleet_live
    local out
    _p2_ok "handover refused" _p2 start -d --agent codex --orch-kind fleet --succeeds "$P2_FLEET" "$RF_PROJ"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex--2"
    [[ "$(_rf_field "$out" succeeds)" == "$P2_FLEET" ]] || fail "succeeds not recorded"
    [[ "$(session_record_json "$P2_FLEET" | jq -r .purpose)" == "☆ fleet manager (codex), handing over" ]] \
        || fail "predecessor label: $(session_record_json "$P2_FLEET" | jq -r .purpose)"
    assert_not_contains "$(cat "$RF_LOG")" "kill-session"
    # While both are live nothing else can become a fleet manager.
    _p2_live "$(_rf_session "$out")"
    local rc=0
    _p2 start -d --agent codex --orch-kind fleet --succeeds "$P2_FLEET" "$RF_PROJ" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 65 ]] || fail "a second handover while two are live must be refused, got $rc"
    echo "ok: --succeeds allows one handover, relabels the predecessor and closes nothing"
}

test_succeeds_wrong_session_or_two_live_refused() {
    _p2_setup su2 '{}'
    _p2_fleet_live
    local out rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet --succeeds TMUX--ms--somebody-else "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "--succeeds with the wrong session must exit 65, got $rc: $out"
    _p2_setup su3 '{}'
    rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet --succeeds TMUX--ms--fleet-codex "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "--succeeds with no live fleet manager must exit 65, got $rc: $out"
    echo "ok: --succeeds needs exactly that one live fleet manager"
}

test_dead_fleet_manager_record_does_not_block() {
    _p2_setup dd '{}'
    _p2_record TMUX--ms--fleet-codex orchestrator fleet codex
    local out
    _p2_ok "a dead record blocked the launch" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    echo "ok: a dead fleet manager's record does not block"
}

test_set_role_fleet_goes_through_guard() {
    _p2_setup sg '{}'
    _p2_fleet_live
    local out wsess rc=0
    out="$(_p2 start -d --role worker --purpose w "$RF_PROJ")"; wsess="$(_rf_session "$out")"
    _p2_live "$wsess"
    out="$(_p2 session set-role "$wsess" orchestrator --orch-kind fleet 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected 65, got $rc: $out"
    assert_contains "$out" "$P2_FLEET"
    [[ "$(session_record_json "$wsess" | jq -r .role)" == worker ]] || fail "a refused set-role must not change the role"
    # The session itself is excluded: re-tagging the live fleet manager is fine.
    _p2 session set-role "$P2_FLEET" orchestrator --orch-kind fleet >/dev/null || fail "re-tagging the live fleet manager was refused"
    echo "ok: set-role --orch-kind fleet goes through the guard"
}

test_succeeds_refused_64_unless_fleet_kind() {
    _p2_setup sk '{}'
    local out rc=0 before
    before="$(_p2_new_count)"
    out="$(_p2 start -d --agent codex --orch-kind repo --succeeds old-one --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--succeeds with a repo orchestrator must exit 64, got $rc: $out"
    rc=0
    out="$(_p2 start -d --agent codex --role worker --succeeds old-one --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--succeeds with a worker must exit 64, got $rc: $out"
    rc=0
    out="$(CCTRL_ALLOW_SECOND_FLEET_MANAGER=1 _p2 start -d --agent codex --orch-kind repo --succeeds old-one --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--succeeds with a repo orchestrator under the override must exit 64, got $rc: $out"
    assert_contains "$out" "--succeeds is only valid"
    rc=0
    out="$(CCTRL_ALLOW_SECOND_FLEET_MANAGER=1 _p2 start -d --agent codex --orch-kind fleet --succeeds old-one "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--succeeds under the override must exit 64, got $rc: $out"
    [[ "$(_p2_new_count)" == "$before" ]] || fail "a refused --succeeds must not create a session"
    echo "ok: --succeeds is refused with 64 unless the kind is fleet"
}

test_failed_health_check_leaves_predecessor_label() {
    _p2_setup hc '{}'
    _p2_fleet_live
    local out rc=0 before_label
    before_label="$(session_record_json "$P2_FLEET" | jq -r .purpose)"
    mkdir -p "$RF_COPY/lib"
    printf '_health_check_run() { return 1; }\n' > "$RF_COPY/lib/health-check.sh"
    out="$(CCTRL_NO_HEALTH_CHECK= _p2 start -d --agent codex --orch-kind fleet --succeeds "$P2_FLEET" "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "a failed health check must fail the launch, got $rc: $out"
    assert_contains "$out" "did not start"
    [[ "$(session_record_json "$P2_FLEET" | jq -r .purpose)" == "$before_label" ]] \
        || fail "predecessor relabelled on a failed launch: $(session_record_json "$P2_FLEET" | jq -r .purpose)"
    [[ ! -d "$(_p2_lock_dir codex)" ]] || fail "a failed launch must release the lock"
    echo "ok: a failed health check during --succeeds leaves the predecessor label unchanged"
}

test_empty_runtime_fleet_manager_counts_as_claude() {
    _p2_setup er '{}'
    _p2_record TMUX--ms--fleet-claude orchestrator fleet ""
    _p2_live TMUX--ms--fleet-claude
    local out rc=0
    out="$(_p2 start -d --agent claude --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "a tagged fleet manager with no agent must block a claude launch, got $rc: $out"
    # set-role --relabel never writes an empty runtime.
    out="$(_p2 start -d --role worker --purpose w "$RF_PROJ")"
    local wsess
    wsess="$(_rf_session "$out")"
    _p2_live "$wsess"
    rc=0
    out="$(CCTRL_ALLOW_SECOND_FLEET_MANAGER=1 _p2 session set-role "$wsess" orchestrator --orch-kind fleet --relabel 2>&1)" || rc=$?
    assert_not_contains "$(session_record_json "$wsess" | jq -r .purpose)" "()"
    echo "ok: an empty runtime counts as claude and is never written into a label"
}

test_set_role_fleet_takes_launch_lock() {
    _p2_setup sl '{}'
    local out wsess rc=0
    out="$(_p2 start -d --role worker --purpose w "$RF_PROJ")"; wsess="$(_rf_session "$out")"
    _p2_live "$wsess"
    _p2_lock codex "$(date +%s)" "$$"
    out="$(_p2 session set-role "$wsess" orchestrator --orch-kind fleet 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "set-role fleet with the lock held must exit 65, got $rc: $out"
    assert_contains "$out" "in progress"
    [[ "$(session_record_json "$wsess" | jq -r .role)" == worker ]] || fail "a locked-out set-role must not change the role"
    [[ -d "$(_p2_lock_dir codex)" ]] || fail "the other holder's lock must stay"
    rm -rf "$(_p2_lock_dir codex)"
    _p2 session set-role "$wsess" orchestrator --orch-kind fleet >/dev/null 2>&1 || fail "set-role fleet failed with no lock held"
    [[ ! -d "$(_p2_lock_dir codex)" ]] || fail "set-role must release the lock"
    echo "ok: set-role --orch-kind fleet takes and releases the launch lock"
}

test_set_role_relabel_repo_falls_back_to_pane_path() {
    _p2_setup rp '{}'
    _p2_live TMUX--ms--p2-bare
    local out
    out="$(_p2 session set-role TMUX--ms--p2-bare orchestrator --orch-kind repo 2>&1)" || fail "tag failed: $out"
    out="$(_p2 session set-role TMUX--ms--p2-bare orchestrator --orch-kind repo --relabel 2>&1)" || true
    assert_contains "$(cat "$RF_LOG")" "demo"
    assert_not_contains "$out" "★ orchestrator: "$'\n'
    # With no pane path either, it refuses instead of writing a nameless label.
    cp "$TMPDIR/tmux" "$TMPDIR/tmux.real"
    printf '#!/bin/bash\n[[ "$1" == list-panes ]] && exit 0\nexec "%s/tmux.real" "$@"\n' "$TMPDIR" > "$TMPDIR/tmux"
    local rc=0
    out="$(_p2 session set-role TMUX--ms--p2-bare orchestrator --orch-kind repo --relabel 2>&1)" || rc=$?
    cp "$TMPDIR/tmux.real" "$TMPDIR/tmux"
    [[ "$rc" -eq 64 ]] || fail "an unnameable repo must exit 64, got $rc: $out"
    assert_contains "$out" "cannot name the repo"
    echo "ok: --relabel for a repo orchestrator falls back to the pane path, else refuses"
}

test_fleet_lock_registry_dir_failure_has_own_message() {
    _p2_setup rd '{}'
    : > "$TMPDIR/rd-afile"
    local out rc=0
    out="$(CCTRL_SESSION_METADATA_DIR="$TMPDIR/rd-afile/sub" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 74 ]] || fail "an uncreatable registry dir must exit 74, got $rc: $out"
    assert_contains "$out" "cannot create the session registry dir"
    assert_not_contains "$out" "in progress"
    echo "ok: an uncreatable registry dir has its own exit code and message"
}

test_refusal_wording_per_caller() {
    _p2_setup wd '{}'
    _p2_fleet_live
    local out wsess rc=0
    out="$(_p2 start -d --role worker --purpose w "$RF_PROJ")"; wsess="$(_rf_session "$out")"
    _p2_live "$wsess"
    out="$(_p2 session set-role "$wsess" orchestrator --orch-kind fleet 2>&1)" || rc=$?
    assert_not_contains "$out" "Refusing to launch"
    assert_contains "$out" "Refusing to tag"
    assert_not_contains "$out" "--succeeds"
    # The exact-name refusal says what kind of session holds the name.
    _p2_setup wd2 '{}'
    _p2_record TMUX--ms--fleet-codex worker "" codex
    _p2_live TMUX--ms--fleet-codex
    rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected 65, got $rc: $out"
    assert_contains "$out" "held by a live worker session"
    echo "ok: refusal wording names the action and the holder"
}

test_restore_keeps_recorded_name_for_tagged_fleet_row() {
    local dir="$TMPDIR/p2-keep-fleet"
    P2_ROW_TMUX=TMUX--ms--fm-orchestrator _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"fleet"}'
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fm-orchestrator ]] || fail "a restore must keep the recorded fm-orchestrator name, got: $P2_RESTORE_NAME"
    echo "ok: a restored tagged fleet row keeps its recorded name"
}

test_restore_keeps_recorded_name_for_tagged_repo_row_with_index() {
    local dir="$TMPDIR/p2-keep-repo"
    P2_ROW_TMUX=TMUX--ms--fm-homelab--3 _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"repo"}'
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fm-homelab--3 ]] || fail "a restore must keep the recorded --3 name, got: $P2_RESTORE_NAME"
    echo "ok: a restored tagged repo row keeps its recorded name including the index"
}

test_restore_beside_live_session_of_same_name_gets_next_index() {
    local dir="$TMPDIR/p2-keep-live" state="$TMPDIR/p2-keep-live.state"
    printf '$1:TMUX--ms--fm-comet\n' > "$state"
    P2_ROW_TMUX=TMUX--ms--fm-comet _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"repo"}' "$state"
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fm-comet--2 ]] || fail "a collision must take the next free index, got: $P2_RESTORE_NAME"
    : > "$state"; printf '$1:TMUX--ms--fm-comet\n$2:TMUX--ms--fm-comet--2\n' > "$state"
    dir="$TMPDIR/p2-keep-live2"
    P2_ROW_TMUX=TMUX--ms--fm-comet _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"repo"}' "$state"
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fm-comet--3 ]] || fail "next free index after --2, got: $P2_RESTORE_NAME"
    echo "ok: a restore beside a live session of the same name takes the next free index"
}

test_restore_keeps_phase2_style_names() {
    local dir="$TMPDIR/p2-keep-new1"
    P2_ROW_TMUX=TMUX--ms--orch-rentkompass _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"repo"}'
    [[ "$P2_RESTORE_NAME" == TMUX--ms--orch-rentkompass ]] || fail "orch name changed on restore: $P2_RESTORE_NAME"
    dir="$TMPDIR/p2-keep-new2"
    P2_ROW_TMUX=TMUX--ms--fleet-claude _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"fleet"}'
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fleet-claude ]] || fail "fleet name changed on restore: $P2_RESTORE_NAME"
    echo "ok: a row already named orch-x / fleet-claude keeps that name on restore"
}

test_realign_of_tagged_orchestrator_keeps_recorded_name() {
    local bin="$TMPDIR/rl-p2-bin" sdir="$TMPDIR/rl-p2-sessions" log="$TMPDIR/rl-p2-tmux.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    printf '{"target":"/tmp","cwd":"/tmp","purpose":"p","role":"orchestrator","orch_kind":"repo"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json"
    : > "$log"
    PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        CCTRL_NO_HEALTH_CHECK=1 CCTRL_HOST_PREFIX=ms CCTRL_PURPOSE_PROMPT=never \
        "$ROOT/cctrl" session doctor --fix --yes --json >/dev/null 2>&1 </dev/null || true
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--portal"
    assert_not_contains "$(cat "$log")" "new-session -d -s TMUX--ms--orch-"
    assert_contains "$(cat "$log")" "@cctrl_role orchestrator"
    echo "ok: a realign of a tagged orchestrator keeps the recorded tmux name"
}

test_fresh_orchestrator_launch_still_gets_role_name() {
    _p2_setup fr '{}'
    local out
    out="$(_p2 start -d --orch-kind repo --purpose p "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--orch-"
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fleet-codex"
    echo "ok: a fresh (non-replay) orchestrator launch still gets orch-<repo> / fleet-<runtime>"
}

test_restore_bypasses_guard_and_reports_predecessor() {
    local dir="$TMPDIR/p2-restore-fleet" state="$TMPDIR/p2-restore-fleet.state"
    printf '$1:TMUX--ms--fleet-claude\n' > "$state"
    P2_ROW_TMUX=TMUX--ms--fleet-claude _p2_restore_row_run "$dir" '{"role":"orchestrator","orch_kind":"fleet"}' "$state"
    [[ "$P2_RESTORE_NAME" == TMUX--ms--fleet-claude--2 ]] || fail "restored beside a live fleet manager, got: $P2_RESTORE_NAME"
    assert_contains "$P2_RESTORE_OUT" "restored=1"
    assert_contains "$P2_RESTORE_OUT" "beside the live fleet manager TMUX--ms--fleet-claude"
    echo "ok: restore bypasses the guard and reports the live predecessor"
}

test_session_ls_warns_on_two_fleet_managers_and_unknown_kind() {
    _p2_setup ls '{}'
    _p2_record TMUX--ms--fleet-codex orchestrator fleet codex
    _p2_live TMUX--ms--fleet-codex TMUX--ms--fleet-codex--2 TMUX--ms--p2-unk2
    _p2_record TMUX--ms--p2-unk2 orchestrator "" codex
    local out
    out="$(TMUX_FAKE_STATE="$P2_STATE" PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_ls_role_footers' 2>&1)"
    assert_contains "$out" "2 codex fleet managers are live"
    assert_contains "$out" "TMUX--ms--p2-unk2"
    assert_contains "$out" "orch?"
    : > "$P2_STATE"; _p2_live TMUX--ms--fleet-codex
    out="$(TMUX_FAKE_STATE="$P2_STATE" PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_ls_role_footers' 2>&1)"
    assert_not_contains "$out" "fleet managers are live"
    echo "ok: session ls footers warn on two fleet managers and unknown kind"
}


test_role_skills_ask_rule() {
    # Plan 100 phase 4: the orchestrator skills and cctrl-spawn state the ask
    # rule (cctrl asks, never guesses the kind; exit 78 = stop and ask).
    local skill f
    [[ -f "$ROOT/skills/cctrl-repo-orchestrator/SKILL.md" ]] \
        || fail "skills/cctrl-repo-orchestrator/SKILL.md is missing"
    for skill in cctrl-fleet-manager cctrl-repo-orchestrator cctrl-spawn; do
        f="$ROOT/skills/$skill/SKILL.md"
        grep -qF "exit 78" "$f" || grep -qF "exits **78**" "$f" \
            || fail "$skill skill does not mention exit 78"
        grep -qF "Never retry with a guessed kind" "$f" \
            || fail "$skill skill does not state the ask rule"
        grep -qF "needs-user-decision: orchestrator-kind" "$f" \
            || fail "$skill skill omits the needs-user-decision marker"
    done
    for skill in cctrl-fleet-manager cctrl-repo-orchestrator; do
        grep -qF "There are two kinds" "$ROOT/skills/$skill/SKILL.md" \
            || fail "$skill skill does not open with the two-kinds statement"
    done
    echo "ok: orchestrator skills and cctrl-spawn state the ask rule and exit 78"
}


# =====================================================================
# Health check pattern table & health check tests (plan 056)
# =====================================================================

test_health_check_patterns_syntax() {
    # The shared pattern table must be valid bash and define the expected arrays.
    bash -n "$ROOT/lib/health-check-patterns.sh" \
        || fail "health-check-patterns.sh has syntax errors"
    bash -n "$ROOT/lib/health-check.sh" \
        || fail "health-check.sh has syntax errors"
    echo "ok: health check lib files have valid syntax"
}

test_health_check_pattern_matching() {
    # Source the pattern table and verify each pattern matches its intended
    # fixture text and does NOT false-match on seeded prompt text that
    # merely mentions the keywords in prose.
    source "$ROOT/lib/health-check-patterns.sh"
    _hc_patterns_for_agent claude

    # Look entries up by label: indices shift whenever a dialog is added.
    hc_pattern() {
        local i
        for i in "${!HC_LABEL[@]}"; do
            [[ "${HC_LABEL[$i]}" == "$1" ]] && { printf '%s' "${HC_PATTERN[$i]}"; return 0; }
        done
        fail "no health-check pattern labelled $1"
    }
    # Workspace trust modal (should match)
    local trust_pane
    trust_pane="$(printf '%s\n' \
        '╭──────────────────────────────────────────────────╮' \
        '│ Do you trust the files in this folder?            │' \
        '│ ❯ 1. Yes                                         │' \
        '│   2. No                                          │' \
        '╰──────────────────────────────────────────────────╯')"
    printf '%s\n' "$trust_pane" | grep -E "$(hc_pattern workspace-trust)" >/dev/null 2>&1 \
        || fail "workspace-trust pattern should match trust modal"

    # Conversation picker (should match)
    local picker_pane
    picker_pane="$(printf '%s\n' \
        'Continue from a previous conversation?' \
        '❯ 1. Start new conversation')"
    printf '%s\n' "$picker_pane" | grep -E "$(hc_pattern conversation-picker)" >/dev/null 2>&1 \
        || fail "conversation-picker pattern should match picker modal"

    # Seeded prompt text mentioning "trust" should NOT match
    local seeded_pane
    seeded_pane="$(printf '%s\n' \
        'Your task: ensure the files are trustworthy.' \
        'Continue from a previous plan and verify.')"
    ! printf '%s\n' "$seeded_pane" | grep -E "$(hc_pattern workspace-trust)" >/dev/null 2>&1 \
        || fail "workspace-trust pattern should NOT match seeded prompt prose"

    # Codex patterns
    _hc_patterns_for_agent codex
    local codex_modal
    codex_modal="$(printf '%s\n' \
        'Allow Codex to run: npm test' \
        'tell Codex what to do differently')"
    printf '%s\n' "$codex_modal" | grep -E "$(hc_pattern codex-approval-modal)" >/dev/null 2>&1 \
        || fail "codex-approval-modal pattern should match Codex modal"

    local codex_hooks
    codex_hooks="$(printf '%s\n' 'Hooks need review' 'Press t to trust')"
    printf '%s\n' "$codex_hooks" | grep -E "$(hc_pattern codex-hooks-trust)" >/dev/null 2>&1 \
        || fail "codex-hooks-trust pattern should match hooks modal"

    echo "ok: health check patterns match expected fixtures and reject prose"
}

test_health_check_transition_guard() {
    # The health check must auto-dismiss each pattern at most once. After
    # dismissal, the same pattern should not trigger another send-keys.
    # We test this by sourcing the health check in a controlled env with
    # a fake tmux that logs send-keys calls.
    local hc_bin="$TMPDIR/hcguard-bin"
    mkdir -p "$hc_bin"

    # Fake tmux: capture-pane returns the trust modal for the first 2 calls,
    # then returns a clean pane. Logs send-keys calls.
    local call_count_file="$TMPDIR/hcguard-call-count"
    local sendkeys_log="$TMPDIR/hcguard-sendkeys.log"
    echo "0" > "$call_count_file"
    : > "$sendkeys_log"

    cat > "$hc_bin/tmux" <<FAKESH
#!/usr/bin/env bash
case "\${1:-}" in
    capture-pane)
        count=\$(cat "$call_count_file")
        count=\$((count + 1))
        echo "\$count" > "$call_count_file"
        if [[ \$count -le 2 ]]; then
            printf '%s\n' '❯ 1. Yes' 'Do you trust the files in this folder?'
        else
            printf '%s\n' 'claude> ready to work'
        fi
        exit 0
        ;;
    send-keys)
        echo "SEND-KEYS \$*" >> "$sendkeys_log"
        exit 0
        ;;
    *) exit 0 ;;
esac
FAKESH
    chmod +x "$hc_bin/tmux"

    # Minimal session metadata setup
    local sdir="$TMPDIR/hcguard-sessions"
    mkdir -p "$sdir"
    echo '{"created_at":"2026-01-01T00:00:00Z"}' > "$sdir/test-session.json"

    # Source cctrl functions we need (color vars, metadata helpers, tmux wrapper)
    local fn_file="$TMPDIR/hcguard-fns.sh"
    cat > "$fn_file" <<'FNSSH'
RED="" GREEN="" YELLOW="" BOLD="" DIM="" RESET=""
_session_update_metadata_field() { :; }
_tmux_run_with_timeout() {
    TMUX_RUN_OUTPUT="$(tmux "$@" 2>/dev/null)" || return $?
}
FNSSH
    # shellcheck source=/dev/null
    source "$fn_file"

    # Source the health check
    _HC_SCRIPT_DIR="$ROOT/lib"
    _HC_PATTERNS_LOADED=""
    source "$ROOT/lib/health-check.sh"

    # Run with a short timeout and poll interval
    (
        PATH="$hc_bin:$PATH" CCTRL_HC_POLL_INTERVAL=0 CCTRL_HC_STABLE_THRESHOLD=2 \
            _health_check_run "test-session" "claude" 5
    ) 2>/dev/null

    # Count send-keys calls — should be exactly 1 (transition guard)
    local sk_count
    sk_count="$(grep -c 'SEND-KEYS' "$sendkeys_log" 2>/dev/null || echo 0)"
    [[ "$sk_count" -eq 1 ]] \
        || fail "expected exactly 1 send-keys call (transition guard), got $sk_count"

    echo "ok: transition guard fires auto-dismiss exactly once per pattern"
}

test_health_check_needs_human_path() {
    # When the pane shows a needs-human modal, the health check should detect
    # it immediately and return 0.
    local hc_bin="$TMPDIR/hcneeds-bin"
    mkdir -p "$hc_bin"

    cat > "$hc_bin/tmux" <<'FAKESH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    capture-pane)
        # Show a login-unavailable needs-human modal (no auto-dismiss match)
        printf '%s\n' 'auth is required to proceed' 'please visit the web console'
        exit 0
        ;;
    *) exit 0 ;;
esac
FAKESH
    chmod +x "$hc_bin/tmux"

    export RED="" GREEN="" YELLOW="" BOLD="" DIM="" RESET=""
    _session_update_metadata_field() { :; }
    _tmux_run_with_timeout() {
        TMUX_RUN_OUTPUT="$(tmux "$@" 2>/dev/null)" || return $?
    }
    _HC_SCRIPT_DIR="$ROOT/lib"
    _HC_PATTERNS_LOADED=""
    source "$ROOT/lib/health-check.sh"

    local rc=0
    (
        PATH="$hc_bin:$PATH" CCTRL_HC_POLL_INTERVAL=0 \
            _health_check_run "test-session" "claude" 2
    ) 2>/dev/null || rc=$?

    [[ "$rc" -eq 0 ]] \
        || fail "health check should always return 0, got $rc"

    echo "ok: health check needs-human path returns 0"
}

test_health_check_timeout_path() {
    # When the pane shows unrecognized content (no pattern match), the health
    # check should time out and still return 0.
    local hc_bin="$TMPDIR/hctimeout-bin"
    mkdir -p "$hc_bin"

    local timeout_count_file="$TMPDIR/hctimeout-count"
    echo "0" > "$timeout_count_file"
    cat > "$hc_bin/tmux" <<FAKESH
#!/usr/bin/env bash
case "\${1:-}" in
    capture-pane)
        # Always show unrecognized content — never matches any pattern
        printf '%s\n' 'Loading...' 'Please wait...'
        count=\$(cat "$timeout_count_file")
        echo "\$((count + 1))" > "$timeout_count_file"
        exit 0
        ;;
    *) exit 0 ;;
esac
FAKESH
    chmod +x "$hc_bin/tmux"

    export RED="" GREEN="" YELLOW="" BOLD="" DIM="" RESET=""
    _session_update_metadata_field() { :; }
    _tmux_run_with_timeout() {
        TMUX_RUN_OUTPUT="$(tmux "$@" 2>/dev/null)" || return $?
    }
    _HC_SCRIPT_DIR="$ROOT/lib"
    _HC_PATTERNS_LOADED=""
    source "$ROOT/lib/health-check.sh"

    local rc=0
    (
        PATH="$hc_bin:$PATH" CCTRL_HC_POLL_INTERVAL=0 \
            _health_check_run "test-session" "claude" 3
    ) 2>/dev/null || rc=$?

    [[ "$rc" -eq 0 ]] \
        || fail "health check should always return 0 on timeout, got $rc"

    echo "ok: health check timeout path returns 0"
}

_hc_readiness_fixture() {
    # Fake tmux whose visible screen comes from files: screen.N for the Nth
    # capture (last one repeats). has-session fails when $dir/gone exists.
    # Metadata writes go to $dir/meta.log.
    local dir="$1"
    mkdir -p "$dir/bin"
    echo 0 > "$dir/count"
    : > "$dir/meta.log"
    cat > "$dir/bin/tmux" <<FAKESH
#!/usr/bin/env bash
case "\${1:-}" in
    has-session) [[ ! -e "$dir/gone" ]] || { echo "can't find session: test-session" >&2; exit 1; }; exit 0 ;;
    capture-pane)
        n=\$(( \$(cat "$dir/count") + 1 )); echo "\$n" > "$dir/count"
        f="$dir/screen.\$n"
        [[ -f "\$f" ]] || f="\$(ls "$dir"/screen.* | sort -t. -k2 -n | tail -1)"
        cat "\$f"; exit 0 ;;
    *) printf '%s\n' "\$*" >> "$dir/tmux.log"; exit 0 ;;
esac
FAKESH
    chmod +x "$dir/bin/tmux"
}

_hc_readiness_run() {
    local dir="$1" agent="$2" timeout="$3"
    (
        RED="" GREEN="" YELLOW="" BOLD="" DIM="" RESET=""
        _session_update_metadata_field() { printf '%s=%s\n' "$2" "$3" >> "$dir/meta.log"; }
        _tmux_run_with_timeout() { TMUX_RUN_ERROR=""; TMUX_RUN_OUTPUT="$(tmux "$@" 2>"$dir/err")" || { local rc=$?; TMUX_RUN_ERROR="$(cat "$dir/err")"; return "$rc"; }; }
        eval "$(sed -n '/^_tmux_says_gone() {/,/^}/p' "$ROOT/cctrl")"
        _HC_SCRIPT_DIR="$ROOT/lib"; _HC_PATTERNS_LOADED=""
        source "$ROOT/lib/health-check.sh"
        PATH="$dir/bin:$PATH" CCTRL_HC_POLL_INTERVAL=0 _health_check_run "test-session" "$agent" "$timeout"
    ) 2>/dev/null
}

test_health_check_ready_requires_visible_prompt() {
    # A blank, still-booting pane is not ready; ready is reported only once
    # the composer prompt is on screen for consecutive polls.
    local dir="$TMPDIR/hcready" rc=0
    _hc_readiness_fixture "$dir"
    : > "$dir/screen.1"; : > "$dir/screen.2"; : > "$dir/screen.3"; : > "$dir/screen.4"
    printf 'Loading...\n' > "$dir/screen.5"; printf 'Loading...\n' > "$dir/screen.6"
    printf '  Claude Code\n────\n❯ \n────\n  ? for shortcuts\n' > "$dir/screen.7"
    _hc_readiness_run "$dir" claude 30 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "ready path should return 0, got $rc"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "expected health_status=ready: $(cat "$dir/meta.log")"
    (( $(cat "$dir/count") >= 7 )) || fail "declared ready before the prompt was drawn (captures: $(cat "$dir/count"))"

    # Codex's update selector ("› 1. Update now") and a composer drawn behind
    # a numbered modal are never ready.
    dir="$TMPDIR/hcready-codex"
    _hc_readiness_fixture "$dir"
    printf '  Update available!\n› 1. Update now\n  2. Skip\n› Ask Codex to do anything\n' > "$dir/screen.1"
    _hc_readiness_run "$dir" codex 4 || true
    grep -qx 'health_status=timeout' "$dir/meta.log" || fail "codex selector must not be ready: $(cat "$dir/meta.log")"

    dir="$TMPDIR/hcready-codex-idle"
    _hc_readiness_fixture "$dir"
    printf '  OpenAI Codex\n› Ask Codex to do anything\n  ? for shortcuts\n' > "$dir/screen.1"
    _hc_readiness_run "$dir" codex 10 || fail "codex idle composer should be ready"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "codex idle composer should be ready: $(cat "$dir/meta.log")"

    echo "ok: health check reports ready only when the agent prompt is visible"
}

test_health_check_waits_until_the_agent_stays_up() {
    # The prompt alone is not enough: an agent that draws it and dies a few
    # polls later is "exited", with session-wrapper's exit line as the reason.
    local dir="$TMPDIR/hclate" rc=0 i
    _hc_readiness_fixture "$dir"
    for i in 1 2 3 4 5 6 7; do printf '  Claude Code\n────\n❯ \n────\n' > "$dir/screen.$i"; done
    printf '❯ \n\ncctrl: claude exited with status 3 after 6s during startup\ncctrl: this pane closes in 10s (Enter closes now)\n' > "$dir/screen.8"
    _hc_readiness_run "$dir" claude 30 || rc=$?
    [[ "$rc" == 1 ]] || fail "a late death returned $rc: $(cat "$dir/meta.log")"
    grep -qx 'health_status=exited' "$dir/meta.log" || fail "a late death was not exited: $(cat "$dir/meta.log")"
    grep -q '^health_reason=cctrl: claude exited with status 3' "$dir/meta.log" || fail "no exit reason: $(cat "$dir/meta.log")"
    ! grep -qx 'health_status=ready' "$dir/meta.log" || fail "ready was recorded before the death: $(cat "$dir/meta.log")"

    # A healthy agent is ready once it has stayed up for the window, and a
    # timeout shorter than the window still ends in ready, not timeout.
    dir="$TMPDIR/hclate-ok"
    _hc_readiness_fixture "$dir"
    printf '  Claude Code\n────\n❯ \n────\n' > "$dir/screen.1"
    _hc_readiness_run "$dir" claude 30 || fail "a healthy agent failed"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "a healthy agent was not ready: $(cat "$dir/meta.log")"
    (( $(cat "$dir/count") >= 9 )) || fail "ready before the agent stayed up (captures: $(cat "$dir/count"))"
    dir="$TMPDIR/hclate-short"
    _hc_readiness_fixture "$dir"
    printf '  Claude Code\n────\n❯ \n────\n' > "$dir/screen.1"
    _hc_readiness_run "$dir" claude 4 || fail "a healthy agent with a short timeout failed"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "a short timeout was not ready: $(cat "$dir/meta.log")"
    echo "ok: the startup check reports ready only once the agent has stayed up, and reports a late death"
}

test_health_check_reads_leading_zero_values_in_base_10() {
    # Bash arithmetic reads "08" as octal, an error. CCTRL_HC_MIN_ALIVE_SECONDS=08
    # stretched the window to timeout-1; `--health-check-timeout 08` under
    # set -e abandoned the whole check with no health_status. The check runs
    # in its own bash process here so that set -e is live in it (an || in
    # this test would turn it off for everything below).
    local dir out rc
    _hc_lz_run() { # <dir> <timeout> [min alive]: prints the check's stderr
        local d="$1"
        cat > "$d/run.sh" <<'DRIVER'
set -e
d="$1" timeout="$2"
RED="" GREEN="" YELLOW="" BOLD="" DIM="" RESET=""
_session_update_metadata_field() { printf '%s=%s\n' "$2" "$3" >> "$d/meta.log"; }
_tmux_run_with_timeout() { TMUX_RUN_ERROR=""; TMUX_RUN_OUTPUT="$(tmux "$@" 2>"$d/err")" || { local rc=$?; TMUX_RUN_ERROR="$(cat "$d/err")"; return "$rc"; }; }
eval "$(sed -n '/^_tmux_says_gone() {/,/^}/p' "$ROOT/cctrl")"
_HC_SCRIPT_DIR="$ROOT/lib"; _HC_PATTERNS_LOADED=""
source "$ROOT/lib/health-check.sh"
PATH="$d/bin:$PATH"
_health_check_run "test-session" claude "$timeout"
echo "check-returned" >> "$d/meta.log"
DRIVER
        { ROOT="$ROOT" CCTRL_HC_POLL_INTERVAL=0 CCTRL_HC_MIN_ALIVE_SECONDS="${3:-}" \
            "$BASH" "$d/run.sh" "$d" "$2" >/dev/null; } 2>&1
    }

    # CCTRL_HC_MIN_ALIVE_SECONDS=08 is an 8 s window, not timeout-1 (29).
    dir="$(mktemp -d "$TMPDIR/hclz-alive.XXXXXX")"
    _hc_readiness_fixture "$dir"
    printf '  Claude Code\n────\n❯ \n────\n' > "$dir/screen.1"
    rc=0; out="$(_hc_lz_run "$dir" 30 08)" || rc=$?
    [[ "$rc" == 0 ]] || fail "min alive 08: the check exited $rc: $out"
    ! grep -q 'value too great' <<< "$out" || fail "min alive 08 was read as octal: $out"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "min alive 08 was not ready: $(cat "$dir/meta.log")"
    (( $(cat "$dir/count") >= 9 && $(cat "$dir/count") <= 12 )) \
        || fail "min alive 08 did not wait about 8 polls (captures: $(cat "$dir/count"))"

    # A timeout of 08 is 8 s: ready on a healthy agent (window clamps to 7),
    # timeout on a pane that never draws a prompt; the check is never abandoned.
    dir="$(mktemp -d "$TMPDIR/hclz-timeout.XXXXXX")"
    _hc_readiness_fixture "$dir"
    printf '  Claude Code\n────\n❯ \n────\n' > "$dir/screen.1"
    rc=0; out="$(_hc_lz_run "$dir" 08)" || rc=$?
    [[ "$rc" == 0 ]] || fail "timeout 08: the check exited $rc: $out"
    ! grep -q 'value too great' <<< "$out" || fail "timeout 08 was read as octal: $out"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "timeout 08 was not ready: $(cat "$dir/meta.log")"
    grep -qx 'check-returned' "$dir/meta.log" || fail "timeout 08 abandoned the check: $(cat "$dir/meta.log")"
    dir="$(mktemp -d "$TMPDIR/hclz-blank.XXXXXX")"
    _hc_readiness_fixture "$dir"
    printf 'Loading...\n' > "$dir/screen.1"
    rc=0; out="$(_hc_lz_run "$dir" 08)" || rc=$?
    [[ "$rc" == 0 ]] || fail "timeout 08 on a blank pane: the check exited $rc: $out"
    grep -qx 'health_status=timeout' "$dir/meta.log" || fail "timeout 08 on a blank pane did not time out: $(cat "$dir/meta.log")"
    grep -q 'timed out after 8s' <<< "$out" || fail "timeout 08 did not run 8 s: $out"
    echo "ok: the startup check reads leading-zero timeout and min-alive values in base 10"
}

test_health_check_timeout_that_is_not_digits_never_aborts() {
    # "8s", "1.5" and "abc" are not base-10 numbers: in the check's arithmetic
    # they raised a bash error that under set -e abandoned the launch (exit 1,
    # no health_status, the session left running). `start -d` now refuses them
    # as a usage error, and the check itself falls back to its 30 s default.
    # The check runs in its own bash process so that set -e is live in it.
    local dir out rc v
    cat > "$TMPDIR/hcnd-run.sh" <<'DRIVER'
set -euo pipefail
d="$1" timeout="$2"
RED="" GREEN="" YELLOW="" BOLD="" DIM="" RESET=""
_session_update_metadata_field() { printf '%s=%s\n' "$2" "$3" >> "$d/meta.log"; }
_tmux_run_with_timeout() { TMUX_RUN_ERROR=""; TMUX_RUN_OUTPUT="$(tmux "$@" 2>"$d/err")" || { local rc=$?; TMUX_RUN_ERROR="$(cat "$d/err")"; return "$rc"; }; }
eval "$(sed -n '/^_tmux_says_gone() {/,/^}/p' "$ROOT/cctrl")"
_HC_SCRIPT_DIR="$ROOT/lib"; _HC_PATTERNS_LOADED=""
source "$ROOT/lib/health-check.sh"
PATH="$d/bin:$PATH"
_health_check_run "test-session" claude "$timeout"
echo "check-returned" >> "$d/meta.log"
DRIVER
    for v in 8s 1.5 abc; do
        # A healthy agent: ready, and the check returns.
        dir="$(mktemp -d "$TMPDIR/hcnd-ready.XXXXXX")"
        _hc_readiness_fixture "$dir"
        printf '  Claude Code\n────\n❯ \n────\n' > "$dir/screen.1"
        rc=0; out="$( { ROOT="$ROOT" CCTRL_HC_POLL_INTERVAL=0 CCTRL_HC_MIN_ALIVE_SECONDS=2 \
            "$BASH" "$TMPDIR/hcnd-run.sh" "$dir" "$v" >/dev/null; } 2>&1)" || rc=$?
        [[ "$rc" == 0 ]] || fail "timeout $v: the check exited $rc: $out"
        grep -qx 'health_status=ready' "$dir/meta.log" || fail "timeout $v was not ready: $(cat "$dir/meta.log") $out"
        grep -qx 'check-returned' "$dir/meta.log" || fail "timeout $v abandoned the check: $out"
        # A pane that never draws a prompt: the default 30 s timeout.
        dir="$(mktemp -d "$TMPDIR/hcnd-blank.XXXXXX")"
        _hc_readiness_fixture "$dir"
        printf 'Loading...\n' > "$dir/screen.1"
        rc=0; out="$( { ROOT="$ROOT" CCTRL_HC_POLL_INTERVAL=0 \
            "$BASH" "$TMPDIR/hcnd-run.sh" "$dir" "$v" >/dev/null; } 2>&1)" || rc=$?
        [[ "$rc" == 0 ]] || fail "timeout $v on a blank pane: the check exited $rc: $out"
        grep -qx 'health_status=timeout' "$dir/meta.log" || fail "timeout $v on a blank pane did not time out: $(cat "$dir/meta.log") $out"
        grep -q 'timed out after 30s' <<< "$out" || fail "timeout $v did not fall back to 30 s: $out"
        grep -qx 'check-returned' "$dir/meta.log" || fail "timeout $v on a blank pane abandoned the check: $out"
    done

    # The flag refuses them before anything is launched.
    for v in 8s 1.5 abc; do
        _p2_setup "hcnd-${v//[^a-z0-9]/}" '{}'
        rc=0; out="$(CCTRL_NO_HEALTH_CHECK='' _p2 start -d --agent codex --health-check-timeout "$v" "$RF_PROJ")" || rc=$?
        [[ "$rc" -eq 64 ]] || fail "--health-check-timeout $v must exit 64, got $rc: $out"
        grep -qF -- "--health-check-timeout takes whole seconds" <<< "$out" || fail "--health-check-timeout $v gave no clear message: $out"
        [[ "$(_p2_new_count)" == 0 ]] || fail "--health-check-timeout $v still launched: $(cat "$RF_LOG")"
    done
    echo "ok: a health-check timeout that is not digits is refused by start -d and never aborts the check"
}

test_health_check_startup_selectors_need_human() {
    # Plan 072: unnumbered startup selectors put "❯ No, …" on screen, which
    # looks exactly like the composer line. Screens below are the real ones
    # from 2026-09-24 (folder trust, external CLAUDE.md imports) plus Codex
    # 0.153.4's directory trust. None may be ready; each is needs-human, named,
    # with the option that keeps the session; nothing is auto-answered.
    local dir screen
    assert_selector() { # agent label hint-fragment screen-text
        dir="$TMPDIR/hcsel-$2"
        _hc_readiness_fixture "$dir"
        printf '%s\n' "$4" > "$dir/screen.1"
        _hc_readiness_run "$dir" "$1" 6 || fail "$2 health check failed"
        grep -qx 'health_status=needs-human' "$dir/meta.log" || fail "$2 was not needs-human: $(cat "$dir/meta.log")"
        grep -qx "health_reason=$2" "$dir/meta.log" || fail "$2 was not named: $(cat "$dir/meta.log")"
        grep -q "^health_info=.*$3" "$dir/meta.log" || fail "$2 did not say which option keeps the session: $(cat "$dir/meta.log")"
        ! grep -q 'send-keys' "$dir/tmux.log" 2>/dev/null || fail "$2 was auto-answered: $(cat "$dir/tmux.log")"
        # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
        cctrl_source_eval '_session_pane_has_dialog "$1" "$2"' "$4" "$1" \
            || fail "_session_pane_has_dialog missed the $2 dialog"
    }

    # Folder trust (Matthew, 2026-09-25): answer it automatically, but only by
    # moving the selection to "Yes, I trust this folder" and pressing Enter
    # once the screen shows that option selected. The default "No, exit" quits.
    local trust_no trust_yes composer
    trust_no=' Accessing workspace:

 /Users/test/dev/tiktok-remotion

 Quick safety check: Is this a project you created or one you trust? (Like your own code, a well-known open
 source project, or work from your team). If not, take a moment to review what'"'"'s in this folder first.

 Claude Code'"'"'ll be able to read, edit, and execute files here.

 Security guide

 ❯ No, exit
   Yes, I trust this folder

 Enter to confirm · Esc to cancel'
    trust_yes="${trust_no/ ❯ No, exit
   Yes, I trust this folder/   No, exit
 ❯ Yes, I trust this folder}"
    composer='  Claude Code
────
❯ 
────
  ? for shortcuts'
    dir="$TMPDIR/hcsel-folder-trust"
    _hc_readiness_fixture "$dir"
    printf '%s\n' "$trust_no" > "$dir/screen.1"; printf '%s\n' "$trust_no" > "$dir/screen.2"
    printf '%s\n' "$trust_yes" > "$dir/screen.3"; printf '%s\n' "$composer" > "$dir/screen.4"
    CCTRL_HC_SELECT_DELAY=0 _hc_readiness_run "$dir" claude 10 || fail "folder-trust auto-select failed"
    [[ "$(grep -c 'send-keys' "$dir/tmux.log")" == 2 ]] \
        && grep -n 'send-keys' "$dir/tmux.log" | head -1 | grep -q 'Down$' \
        && grep -n 'send-keys' "$dir/tmux.log" | tail -1 | grep -q 'Enter$' \
        || fail "folder trust was not answered as Down then Enter: $(cat "$dir/tmux.log")"
    grep -qx 'health_status=ready' "$dir/meta.log" || fail "session after trusting the folder was not ready: $(cat "$dir/meta.log")"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    cctrl_source_eval '_session_pane_has_dialog "$1" claude' "$trust_no" || fail "_session_pane_has_dialog missed folder trust"

    # If "Yes" never becomes the selected line, nothing is confirmed.
    dir="$TMPDIR/hcsel-folder-trust-stuck"
    _hc_readiness_fixture "$dir"
    printf '%s\n' "$trust_no" > "$dir/screen.1"
    CCTRL_HC_SELECT_DELAY=0 _hc_readiness_run "$dir" claude 10 || fail "stuck folder-trust check failed"
    ! grep -q 'Enter' "$dir/tmux.log" || fail "Enter was pressed without \"Yes, I trust this folder\" selected: $(cat "$dir/tmux.log")"
    grep -qx 'health_status=needs-human' "$dir/meta.log" && grep -qx 'health_reason=folder-trust' "$dir/meta.log" \
        || fail "unselectable folder trust was not needs-human: $(cat "$dir/meta.log")"

    screen=' Allow external CLAUDE.md file imports?

 This project'"'"'s CLAUDE.md imports files outside the current working directory. Never allow this for
 third-party repositories.

 External imports:
   /Users/test/dev/notes-vault/AGENTS.md

 Important: Only use Claude Code with files you trust. Accessing untrusted files may pose security risks.

 ❯ No, disable external imports
   Yes, allow external imports

 Enter to confirm · Esc to cancel'
    assert_selector claude external-imports 'Yes, allow external imports' "$screen"

    screen='> You are in /Users/test/dev/new-project

  Do you trust the contents of this directory? Working with untrusted contents comes with higher risk of
  prompt injection. Trusting the directory allows project-local config, hooks, and exec policies to load.

› 1. Yes, continue
  2. No, quit

  Press enter to continue'
    assert_selector codex codex-directory-trust 'Yes, continue' "$screen"

    # An unrecognized selector is still never ready.
    screen=' Pick one

 ❯ Keep going
   Stop

 Enter to confirm · Esc to cancel'
    assert_selector claude startup-selector 'pick an option' "$screen"

    # The composer itself is still ready.
    hc_visible() { ( _HC_SCRIPT_DIR="$ROOT/lib"; _HC_PATTERNS_LOADED=""; source "$ROOT/lib/health-check.sh"; _hc_prompt_visible "$1" ); }
    hc_visible '  Claude Code
────
❯
────
  ? for shortcuts' || fail "plain composer is no longer ready"
    ! hc_visible '❯ No, exit
   Yes, I trust this folder
 Enter to confirm · Esc to cancel' || fail "a selector footer counted as a visible prompt"
    echo "ok: folder trust is answered Yes only after the selection is confirmed; import and Codex trust dialogs are needs-human, named, and never auto-answered"
}

test_health_check_detects_startup_exit() {
    # An agent that dies during startup fails the check (rc 1, exited) instead
    # of timing out or being reported ready.
    local dir="$TMPDIR/hcexit" rc=0
    _hc_readiness_fixture "$dir"
    printf 'Error: bad flag\n\ncctrl: claude exited with status 3 after 0s during startup\n' > "$dir/screen.1"
    _hc_readiness_run "$dir" claude 30 || rc=$?
    [[ "$rc" -eq 1 ]] || fail "startup exit should return 1, got $rc"
    grep -qx 'health_status=exited' "$dir/meta.log" || fail "expected exited: $(cat "$dir/meta.log")"

    dir="$TMPDIR/hcgone"; rc=0
    _hc_readiness_fixture "$dir"
    : > "$dir/screen.1"; touch "$dir/gone"
    _hc_readiness_run "$dir" claude 30 || rc=$?
    [[ "$rc" -eq 1 ]] || fail "vanished session should return 1, got $rc"
    grep -qx 'health_status=exited' "$dir/meta.log" || fail "expected exited for vanished session"

    echo "ok: health check fails fast when the agent exits during startup"
}

test_cctrl_partial_file_fails_before_running() {
    # A cctrl read mid-update (git checkout unlinks and then streams the new
    # file) must fail loudly without running anything. Truncated at a
    # function boundary, the old layout never reached `main` and exited 0.
    local dir="$TMPDIR/partial-cctrl" n out rc=0
    mkdir -p "$dir/lib" "$dir/data"
    cp -R "$ROOT/lib/." "$dir/lib/"
    n="$(grep -n '^_session_say() {' "$ROOT/cctrl" | cut -d: -f1)"
    head -n "$((n - 1))" "$ROOT/cctrl" > "$dir/cctrl"
    chmod +x "$dir/cctrl"
    out="$(CCTRL_DATA_DIR="$dir/data" "$dir/cctrl" peer send nobody --allow-unknown -- hi 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "truncated cctrl must not exit 0: $out"
    [[ ! -e "$dir/data/messages.jsonl" ]] || fail "truncated cctrl must not act before failing"
    [[ -z "$(ls -A "$dir/data")" ]] || fail "truncated cctrl wrote state: $(ls -A "$dir/data")"

    echo "ok: a partially written cctrl fails without running"
}

test_running_scripts_ignore_inplace_rewrite() {
    # A long-lived process must not execute bytes written into its script
    # after launch. The session wrapper lives as long as its session; cctrl
    # itself must stop reading at its final exit.
    local dir="$TMPDIR/inplace" pid
    mkdir -p "$dir/lib"
    cp "$ROOT/lib/session-wrapper.sh" "$dir/lib/session-wrapper.sh"
    # The fake agent signals "started" then blocks until released, so the
    # rewrite lands while the wrapper is provably mid-run at any machine load
    # (a fixed sleep raced a slow bash start and a short agent).
    rm -f "$dir/started" "$dir/go"
    printf '#!/usr/bin/env bash\n: > "%s"\nfor _ in $(seq 1 600); do [ -e "%s" ] && exit 0; sleep 0.1; done\nexit 0\n' \
        "$dir/started" "$dir/go" > "$dir/claude"
    chmod +x "$dir/claude" "$dir/lib/session-wrapper.sh"
    ( PATH="$dir:$PATH" CCTRL_EARLY_EXIT_WINDOW_SECONDS=0 \
        "$dir/lib/session-wrapper.sh" claude "$dir/marker" --x >/dev/null 2>&1 ) &
    pid=$!
    local _i
    for _i in $(seq 1 600); do [[ -e "$dir/started" ]] && break; sleep 0.1; done
    [[ -e "$dir/started" ]] || { : > "$dir/go"; fail "fake agent never started under the wrapper"; }
    python3 - "$dir/lib/session-wrapper.sh" "$dir/PWNED" <<'PY'
import sys
path, flag = sys.argv[1], sys.argv[2]
old = open(path).read()
with open(path, "w") as f:  # same inode, like cp or a shell redirect
    f.write("#" * len(old) + ("\ntouch %s\n" % flag) * 50)
PY
    : > "$dir/go"
    wait "$pid" || true
    [[ ! -e "$dir/PWNED" ]] || fail "running session wrapper executed bytes rewritten into its file"

    tail -n 6 "$ROOT/cctrl" | grep -q '^    exit \$?$' || fail "cctrl must exit right after main"
    [[ "$(tail -n 1 "$ROOT/cctrl")" == "}" ]] || fail "cctrl body must be a single brace group"

    echo "ok: running wrapper and cctrl never read bytes rewritten after launch"
}

test_session_wrapper_reports_startup_exit() {
    # The wrapper propagates the agent's exit status and, for a startup death,
    # prints the marker line the health check keys on.
    local bin="$TMPDIR/wrapexit-bin" out rc=0
    mkdir -p "$bin"
    printf '#!/usr/bin/env bash\necho "Error: bad flag" >&2\nexit 3\n' > "$bin/claude"
    chmod +x "$bin/claude"
    out="$(PATH="$bin:$PATH" CCTRL_EARLY_EXIT_HOLD_SECONDS=0 \
        "$ROOT/lib/session-wrapper.sh" claude "$TMPDIR/wrapexit-marker" --flag 2>&1 </dev/null)" || rc=$?
    [[ "$rc" -eq 3 ]] || fail "wrapper should exit with the agent status 3, got $rc"
    assert_contains "$out" "cctrl: claude exited with status 3 after"

    rc=0
    out="$(PATH="$bin:$PATH" CCTRL_EARLY_EXIT_WINDOW_SECONDS=0 \
        "$ROOT/lib/session-wrapper.sh" claude "$TMPDIR/wrapexit-marker" --flag 2>&1 </dev/null)" || rc=$?
    [[ "$rc" -eq 3 ]] || fail "wrapper should still propagate status outside the window, got $rc"
    assert_not_contains "$out" "during startup"

    echo "ok: session wrapper reports startup exits and propagates status"
}

test_health_check_bypass_flag() {
    # --no-health-check must be parsed by _launch_detached and skip the check.
    # We verify by checking that the flag is accepted in the arg parser.
    local fn_file="$TMPDIR/hcbypass-fn.sh"
    awk '/^_launch_detached\(\) \{/,/^}/' "$ROOT/cctrl" > "$fn_file"
    grep -q 'no_health_check=true' "$fn_file" \
        || fail "expected --no-health-check to set no_health_check=true in _launch_detached"
    grep -q 'health_check_timeout=' "$fn_file" \
        || fail "expected --health-check-timeout to be parsed in _launch_detached"
    echo "ok: --no-health-check and --health-check-timeout flags are parsed"
}

test_session_pane_has_dialog_refactored() {
    # Regression test: _session_pane_has_dialog must still detect the same
    # modals after refactoring to the shared pattern table.
    local fn_file="$TMPDIR/hcdialog-fn.sh"

    # Extract the function + the pattern table source
    cat > "$fn_file" <<FNSH
#!/usr/bin/env bash
SCRIPT_DIR="$ROOT"
_HC_SCRIPT_DIR="$ROOT/lib"
source "$ROOT/lib/health-check-patterns.sh"
$(awk '/^_session_pane_has_dialog\(\) \{/,/^}/' "$ROOT/cctrl")
FNSH

    # shellcheck source=/dev/null
    source "$fn_file"

    # Claude trust modal (should match)
    local trust_pane
    trust_pane="$(printf '%s\n' 'Do you trust the files' '❯ 1. Yes')"
    _session_pane_has_dialog "$trust_pane" \
        || fail "refactored dialog detector should match workspace trust modal"

    # Codex approval modal (should match)
    local codex_pane
    codex_pane="$(printf '%s\n' 'Allow Codex to run' 'tell Codex what to do differently')"
    _session_pane_has_dialog "$codex_pane" \
        || fail "refactored dialog detector should match Codex approval modal"

    # Codex hooks modal (should match)
    local hooks_pane
    hooks_pane="$(printf '%s\n' 'Hooks need review' 'Press t to trust')"
    _session_pane_has_dialog "$hooks_pane" \
        || fail "refactored dialog detector should match Codex hooks modal"

    # Benign text (should NOT match)
    local benign_pane
    benign_pane="$(printf '%s\n' 'Here is the plan:' '  1. First step' '  2. Second step')"
    ! _session_pane_has_dialog "$benign_pane" \
        || fail "refactored dialog detector should NOT match benign text"

    # Proceed prompt (should match — added in refactor)
    local proceed_pane
    proceed_pane="$(printf '%s\n' 'Do you want to proceed?' '❯ 1. Yes')"
    _session_pane_has_dialog "$proceed_pane" \
        || fail "refactored dialog detector should match proceed prompt"

    echo "ok: _session_pane_has_dialog regression tests pass after shared-pattern refactor"
}
