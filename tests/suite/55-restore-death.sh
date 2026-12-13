# shellcheck shell=bash

_snapshot_fixture() {
    # args: bindir sessdir projdir metadir [launch_command]
    local bin="$1" sdir="$2" pdir="$3" meta="$4" launch_cmd="${5:-}"
    mkdir -p "$bin" "$sdir" "$pdir/proj" "$meta"
    # tmux stub: one session TMUX--snap with a known pane pid
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
target=""
for ((i=1;i<=$#;i++)); do
    if [[ "${!i}" == "-t" ]]; then j=$((i+1)); target="${!j:-}"; break; fi
done
# Pane/window-target commands (list-panes, display-message, display,
# capture-pane, ...) require the trailing ":" on tmux's exact "=NAME" match
# syntax; a bare "=NAME" (no colon) must fail to resolve, matching real tmux
# (verified against tmux 3.7c; see plan 080's review). Strip a well-formed
# "=NAME:" down to the bare name; leave a colon-less "=NAME" as a target
# nothing below will match.
if [[ "$target" == *: ]]; then
    target="${target#=}"
    target="${target%:}"
elif [[ "$target" == "="* ]]; then
    target="__cctrl_test_unmatched__"
fi
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions) for s in $TMUX_FAKE_SESSIONS; do printf '%s\n' "$s"; done; exit 0;;
    list-panes)
        if [[ "$*" == *pane_current_path* ]]; then echo /tmp/demo; exit 0; fi
        echo 8888; exit 0;;
    display-message|display)
        if [[ "$*" == *session_name* ]]; then echo "${target:-TMUX--snap}"; exit 0; fi
        if [[ "$*" == *pane_in_mode* ]]; then echo 0; exit 0; fi
        echo 0; exit 0;;
    show-option) echo 1; exit 0;;
    capture-pane) exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *8888* ]]; then echo "claude --model claude-fable-5 --remote-control"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local now_ms; now_ms=$(( $(date +%s) * 1000 ))
    cat > "$sdir/8888.json" <<JSON
{"pid":8888,"sessionId":"snap-conv-uuid","updatedAt":$now_ms,"status":"idle","bridgeSessionId":"bridge_snap"}
JSON
    # Transcript file for the session
    printf '{"type":"user","message":{"role":"user","content":"hello"}}\n' > "$pdir/proj/snap-conv-uuid.jsonl"
    # Session metadata record
    local lc
    lc="${launch_cmd:-claude --model claude-fable-5}"
    cat > "$meta/TMUX--snap.json" <<JSON
{"name":"TMUX--snap","cwd":"/tmp/demo","target":"/tmp/demo","target_kind":"dir","host":"test-host","display_label":"snap","purpose":"test snapshot","launch_command":"$lc","cctrl_managed":true,"created_at":"2026-08-01T00:00:00Z"}
JSON
}

# Durable host id shared by the ported snapshot/restore fixtures below.
_SR_HOST_ID=0123456789abcdef0123456789abcdef

_snapshot_v2_evidence() {
    # args: dir [catalogue-rows-json-array]
    # Writes the evidence a schema-v2 capture needs besides the fake tmux:
    # a schema-2 task catalogue (all mandatory sources available), a process
    # snapshot, and a durable host id. Default rows: one live cctrl/tmux row
    # owning TMUX--snap for the _snapshot_fixture conversation. Nothing is
    # exported; _snapshot_run passes every seam per command.
    local dir="$1" rows="${2:-}"
    mkdir -p "$dir"
    if [[ -z "$rows" ]]; then
        rows="$(jq -nc '[{provider:"claude",provider_task_id:"snap-conv-uuid",origin:"cctrl",execution_runtime:"tmux",control_owner:"cctrl",lifecycle_state:"active",restore_strategy:"tmux",registered_by_cctrl:true,launched_by_cctrl:true,cwd:"/tmp/demo",display_title:"snap",tmux_session:"TMUX--snap",action_capabilities:{tmux_attach:{supported:true}}}]')"
    fi
    printf '%s\n' "$_SR_HOST_ID" > "$dir/host-id"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-09-24T10:00:00Z","source_cursor":"p","processes":[],"error":null}' > "$dir/process.json"
    jq -n --arg host "$_SR_HOST_ID" --argjson rows "$rows" \
        '{schema_version:2,host_id:$host,source_status:{registry:"available",tmux:"available",codex_provider:"available"},source_errors:[],rows:($rows|map({host_id:$host}+.))}' \
        > "$dir/catalogue.json"
}

_snapshot_run() {
    # args: evidence-dir bindir sessdir projdir metadir snapdir [snapshot flags...]
    # Live sessions come from the real `session ls` path over the fake tmux
    # (TMUX--snap); the catalogue and process table are injected.
    local ev="$1" bin="$2" sdir="$3" pdir="$4" meta="$5" snapdir="$6"
    shift 6
    PATH="$bin:$PATH" CCTRL_HOST_ID_FILE="$ev/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$ev/catalogue.json" \
        CCTRL_SNAPSHOT_PROCESS_FILE="$ev/process.json" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=100 \
        TMUX_FAKE_SESSIONS="TMUX--snap" "$ROOT/cctrl" session snapshot --dir "$snapdir" "$@"
}

_snapshot_ls_json() {
    # args: evidence-dir bindir sessdir projdir metadir -- `session ls --json`
    # over the same fake tmux and host id a _snapshot_run sees.
    PATH="$2:$PATH" CCTRL_HOST_ID_FILE="$1/host-id" CCTRL_CLAUDE_SESSIONS_DIR="$3" CCTRL_CLAUDE_PROJECTS_DIR="$4" \
        CCTRL_SESSION_METADATA_DIR="$5" TMUX_FAKE_SESSIONS="TMUX--snap" "$ROOT/cctrl" session ls --json
}

test_tmux_inventory_survives_sanitized_formats() {
    # tmux 3.7 prints control characters in -F output as "_". The read-only
    # inventory must still parse every session, including names with ":".
    local bin="$TMPDIR/tmux-sanitize-bin"
    mkdir -p "$bin"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
fmt=""; target=""; cmd="$1"; shift
while [[ $# -gt 0 ]]; do
    case "$1" in
        -F) fmt="$2"; shift 2 ;;
        -t)
            # list-panes requires the trailing ":" on an exact "=NAME"
            # target; a colon-less "=NAME" must not resolve (plan 080).
            if [[ "$2" == *: ]]; then
                target="${2#=}"; target="${target%:}"
            elif [[ "$2" == "="* ]]; then
                target="__cctrl_test_unmatched__"
            else
                target="$2"
            fi
            shift 2 ;;
        *) shift ;;
    esac
done
emit() { printf '%s\n' "$1" | LC_ALL=C tr '\001-\011\013-\037' '_'; }
case "$cmd" in
    list-sessions)
        for entry in '$3|TMUX--ms--demo|1790000000' '$7|odd:name.x|1790000001'; do
            IFS='|' read -r id name activity <<< "$entry"
            out="${fmt//'#{session_id}'/$id}"; out="${out//'#{session_name}'/$name}"; out="${out//'#{session_activity}'/$activity}"
            emit "$out"
        done ;;
    list-panes)
        out="${fmt//'#{pane_id}'/%9}"; out="${out//'#{pane_pid}'/4242}"; out="${out//'#{pane_current_path}'//tmp/$target}"
        emit "$out" ;;
esac
SH
    chmod +x "$bin/tmux"
    local out
    out="$(PATH="$bin:$PATH" cctrl_source_eval '_task_tmux_rows_json_readonly')"
    jq -e '
        .status == "available" and (.errors | length) == 0 and (.rows | length) == 2 and
        (.rows[0] | .session_id == "$3" and .name == "TMUX--ms--demo" and .pane_id == "%9" and .pane_pid == "4242" and .recency != null) and
        (.rows[1] | .session_id == "$7" and .name == "odd:name.x")
    ' <<< "$out" >/dev/null || fail "tmux inventory mis-parsed sanitized -F output: $out"
    echo "ok: tmux inventory parses sanitized -F output and names containing ':'"
}

test_snapshot_header_and_session_shape() {
    local bin="$TMPDIR/sh-bin" sdir="$TMPDIR/sh-sess" pdir="$TMPDIR/sh-proj" meta="$TMPDIR/sh-meta"
    local snapdir="$TMPDIR/sh-snapshots" ev="$TMPDIR/sh-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev"

    local out
    out="$(_snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json)" || fail "snapshot failed: $out"
    jq -e --arg host "$_SR_HOST_ID" '
        .schema_version == 2 and (.generated_at | type == "string" and length > 0)
        and (.hostname | type == "string" and length > 0) and .host_id == $host
        and .session_count == 1 and .task_reference_count == 1
        and .resource_metadata.memory_free_percent == 50 and .resource_metadata.swap_used_mb == 100
        and .capture_quality.status == "complete"' <<< "$out" >/dev/null \
        || fail "snapshot header is wrong: $(jq -c 'del(.tasks)' <<< "$out")"
    jq -e --arg host "$_SR_HOST_ID" '.tasks[0] |
        .tmux_session == "TMUX--snap" and .live == true and .recovery_action == "already-live"
        and .provider == "claude" and .provider_task_id == "snap-conv-uuid" and .resume_identity == "snap-conv-uuid"
        and .resume_identity_kind == "claude-session-id" and .host_id == $host
        and .purpose == "test snapshot" and .display_label == "snap" and .cwd == "/tmp/demo"
        and .agent == "claude" and (.launch_flags | type == "object")' <<< "$out" >/dev/null \
        || fail "snapshot task shape is wrong: $(jq -c '.tasks' <<< "$out")"
    [[ -f "$snapdir/latest.json" ]] || fail "latest.json not created"
    local hcount
    hcount="$(find "$snapdir" -maxdepth 1 -type f -name '[0-9]*.json' -print | wc -l | tr -d ' ')"
    [[ "$hcount" -ge 1 ]] || fail "no history file created"
    echo "ok: snapshot header and per-session shape"
}

test_snapshot_initial_prompt_absent() {
    local bin="$TMPDIR/ip-bin" sdir="$TMPDIR/ip-sess" pdir="$TMPDIR/ip-proj" meta="$TMPDIR/ip-meta"
    local snapdir="$TMPDIR/ip-snapshots" ev="$TMPDIR/ip-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev"
    cat > "$meta/TMUX--snap.json" <<'JSON'
{"name":"TMUX--snap","cwd":"/tmp/demo","target":"/tmp/demo","target_kind":"dir","host":"test-host","display_label":"snap","purpose":"test","initial_prompt":"do the thing","launch_command":"claude","cctrl_managed":true}
JSON

    local out
    out="$(_snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json)" || fail "snapshot failed: $out"
    jq -e '.tasks | length == 1' <<< "$out" >/dev/null || fail "fixture session was not captured: $out"
    assert_not_contains "$out" 'initial_prompt'
    assert_not_contains "$out" 'do the thing'
    assert_not_contains "$(cat "$snapdir/latest.json")" 'do the thing'
    echo "ok: initial_prompt absent from snapshot"
}

test_snapshot_empty_fleet_guard_preserves() {
    local bin="$TMPDIR/eg-bin" snapdir="$TMPDIR/eg-snapshots"
    mkdir -p "$bin" "$snapdir"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions) exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$snapdir/latest.json" <<'JSON'
{"schema_version":1,"session_count":2,"sessions":[{"name":"a"},{"name":"b"}]}
JSON
    local mtime_before
    mtime_before="$(stat -f %m "$snapdir/latest.json" 2>/dev/null || stat -c %Y "$snapdir/latest.json")"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/eg-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/eg-nope" \
        CCTRL_SESSION_METADATA_DIR="$TMPDIR/eg-nope" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=100 \
        TMUX_FAKE_SESSIONS="" "$ROOT/cctrl" session snapshot --dir "$snapdir" 2>&1)"
    assert_contains "$out" 'preserving'
    local mtime_after
    mtime_after="$(stat -f %m "$snapdir/latest.json" 2>/dev/null || stat -c %Y "$snapdir/latest.json")"
    [[ "$mtime_before" == "$mtime_after" ]] || fail "latest.json was modified despite empty fleet guard"
    local preserved_sc
    preserved_sc="$(jq '.session_count' "$snapdir/latest.json")"
    [[ "$preserved_sc" == "2" ]] || fail "latest.json session_count changed; got: $preserved_sc"
    echo "ok: empty fleet guard preserves existing latest.json"
}

test_snapshot_allow_empty_overrides() {
    local bin="$TMPDIR/ae-bin" snapdir="$TMPDIR/ae-snapshots"
    mkdir -p "$bin" "$snapdir"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions) exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$snapdir/latest.json" <<'JSON'
{"schema_version":1,"session_count":2,"sessions":[{"name":"a"},{"name":"b"}]}
JSON

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/ae-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/ae-nope" \
        CCTRL_SESSION_METADATA_DIR="$TMPDIR/ae-nope" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=100 \
        TMUX_FAKE_SESSIONS="" "$ROOT/cctrl" session snapshot --dir "$snapdir" --allow-empty --json 2>&1)"
    local sc
    sc="$(jq '.session_count' "$snapdir/latest.json")"
    [[ "$sc" == "0" ]] || fail "expected session_count 0 after --allow-empty; got: $sc"
    echo "ok: --allow-empty overrides the guard"
}

test_snapshot_history_and_latest_agree() {
    local bin="$TMPDIR/ha-bin" sdir="$TMPDIR/ha-sess" pdir="$TMPDIR/ha-proj" meta="$TMPDIR/ha-meta"
    local snapdir="$TMPDIR/ha-snapshots" ev="$TMPDIR/ha-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev"

    _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --quiet || fail "snapshot failed"

    local history_file latest_hash history_hash
    history_file="$(find "$snapdir" -maxdepth 1 -type f -name '[0-9]*.json' -print | sort | head -1)"
    [[ -n "$history_file" ]] || fail "no history file found"
    latest_hash="$(shasum "$snapdir/latest.json" | awk '{print $1}')"
    history_hash="$(shasum "$history_file" | awk '{print $1}')"
    [[ "$latest_hash" == "$history_hash" ]] || fail "history and latest.json differ"
    echo "ok: history and latest.json have identical content"
}

test_snapshot_retention_pruning() {
    local bin="$TMPDIR/rp-bin" sdir="$TMPDIR/rp-sess" pdir="$TMPDIR/rp-proj" meta="$TMPDIR/rp-meta"
    local snapdir="$TMPDIR/rp-snapshots" ev="$TMPDIR/rp-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev"

    local now_epoch
    now_epoch="$(date +%s)"

    local f_recent="$snapdir/20260803T120000Z.json"
    echo '{}' > "$f_recent"
    touch -t "$(date -r $((now_epoch - 2 * 86400)) +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$((now_epoch - 2 * 86400))" +%Y%m%d%H%M.%S)" "$f_recent"

    local f_day10_first="$snapdir/20260726T080000Z.json"
    echo '{}' > "$f_day10_first"
    touch -t "$(date -r $((now_epoch - 10 * 86400)) +%Y%m%d%H%M.%S)" "$f_day10_first"

    local f_day10_second="$snapdir/20260726T120000Z.json"
    echo '{}' > "$f_day10_second"
    touch -t "$(date -r $((now_epoch - 10 * 86400)) +%Y%m%d%H%M.%S)" "$f_day10_second"

    local f_old="$snapdir/20260427T120000Z.json"
    echo '{}' > "$f_old"
    touch -t "$(date -r $((now_epoch - 100 * 86400)) +%Y%m%d%H%M.%S)" "$f_old"

    echo '{"session_count":0}' > "$snapdir/latest.json"

    _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --quiet || fail "snapshot failed"

    [[ -f "$snapdir/latest.json" ]] || fail "latest.json was deleted"
    [[ -f "$f_recent" ]] || fail "recent file was pruned"
    [[ -f "$f_day10_first" ]] || fail "first-of-day file was pruned"
    [[ ! -f "$f_day10_second" ]] || fail "second-of-day file was NOT pruned"
    [[ ! -f "$f_old" ]] || fail "100-day-old file was NOT pruned"
    echo "ok: retention keeps/prunes correct files"
}

test_snapshot_no_tmux_mutation() {
    local body
    body="$(sed -n '/_session_snapshot()/,/^}/p' "$ROOT/cctrl")"
    if grep -Eq 'send-keys|paste-buffer|load-buffer' <<<"$body"; then
        fail "_session_snapshot contains tmux mutation commands"
    fi
    echo "ok: no tmux mutation in _session_snapshot"
}

test_snapshot_tmux_absent_preserves() {
    # tmux missing from PATH: the live-session source is unavailable, so the
    # capture is degraded -- exit 69 (evidence unavailable) and latest.json is
    # preserved byte-for-byte, never replaced by an empty capture.
    local bin="$TMPDIR/ta-bin" snapdir="$TMPDIR/ta-snapshots" ev="$TMPDIR/ta-ev"
    mkdir -p "$bin" "$snapdir"
    cp "$TMPDIR/hostname" "$bin/hostname"
    _snapshot_v2_evidence "$ev"
    command -v jq >/dev/null && ln -sf "$(command -v jq)" "$bin/jq"
    cat > "$snapdir/latest.json" <<'JSON'
{"schema_version":1,"session_count":3,"sessions":[{"name":"a"},{"name":"b"},{"name":"c"}]}
JSON
    local latest_hash
    latest_hash="$(shasum "$snapdir/latest.json" | awk '{print $1}')"
    [[ ! -x /usr/bin/tmux && ! -x /bin/tmux ]] || fail "fixture invalid: tmux is on the reduced PATH"

    local out rc=0
    out="$(PATH="$(_test_path "$bin")" CCTRL_HOST_ID_FILE="$ev/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$ev/catalogue.json" \
        CCTRL_SNAPSHOT_PROCESS_FILE="$ev/process.json" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/ta-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/ta-nope" \
        CCTRL_SESSION_METADATA_DIR="$TMPDIR/ta-nope" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=100 \
        "$ROOT/cctrl" session snapshot --dir "$snapdir" 2>&1)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "snapshot with absent tmux should exit 69 (evidence unavailable); got rc=$rc: $out"
    assert_contains "$out" 'tmux'
    [[ "$latest_hash" == "$(shasum "$snapdir/latest.json" | awk '{print $1}')" ]] || fail "latest.json was modified when tmux absent"
    local hcount
    hcount="$(find "$snapdir" -maxdepth 1 -type f -name '[0-9]*.json' -print | wc -l | tr -d ' ')"
    [[ "$hcount" == 0 ]] || fail "a capture with tmux absent wrote history"
    echo "ok: tmux absent preserves existing latest.json"
}

test_snapshot_first_run_empty_writes() {
    local bin="$TMPDIR/fr-bin" snapdir="$TMPDIR/fr-snapshots"
    mkdir -p "$bin" "$snapdir"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions) exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/fr-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/fr-nope" \
        CCTRL_SESSION_METADATA_DIR="$TMPDIR/fr-nope" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=100 \
        TMUX_FAKE_SESSIONS="" "$ROOT/cctrl" session snapshot --dir "$snapdir" --json 2>&1)"
    [[ -f "$snapdir/latest.json" ]] || fail "latest.json not created on first empty run"
    local sc
    sc="$(jq '.session_count' "$snapdir/latest.json")"
    [[ "$sc" == "0" ]] || fail "expected session_count 0 on first empty run; got: $sc"
    echo "ok: first run with empty fleet writes normally"
}

test_snapshot_managed_matches_session_ls() {
    # schema-v2 successor of `managed`: the cctrl registration/launch
    # provenance the snapshot records for a live session (with no catalogue
    # row to override it) must agree with what `session ls` reports.
    local bin="$TMPDIR/mm-bin" sdir="$TMPDIR/mm-sess" pdir="$TMPDIR/mm-proj" meta="$TMPDIR/mm-meta"
    local snapdir="$TMPDIR/mm-snapshots" ev="$TMPDIR/mm-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev" '[]'

    local ls_out snap_out ls_prov snap_prov
    ls_out="$(_snapshot_ls_json "$ev" "$bin" "$sdir" "$pdir" "$meta")" || fail "session ls failed: $ls_out"
    ls_prov="$(jq -c '.[0] | [.registered_by_cctrl, .launched_by_cctrl]' <<< "$ls_out")"
    snap_out="$(_snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json)" || fail "snapshot failed: $snap_out"
    snap_prov="$(jq -c '.tasks[] | select(.tmux_session=="TMUX--snap") | [.registered_by_cctrl, .launched_by_cctrl]' <<< "$snap_out")"

    [[ "$ls_prov" == "[true,true]" ]] || fail "fixture invalid: session ls does not report cctrl provenance: $ls_prov"
    [[ "$ls_prov" == "$snap_prov" ]] || fail "cctrl provenance mismatch: ls=$ls_prov snapshot=$snap_prov"
    echo "ok: managed (cctrl provenance) matches session ls"
}

test_snapshot_launch_flags_round_trip() {
    local bin="$TMPDIR/lf-bin" sdir="$TMPDIR/lf-sess" pdir="$TMPDIR/lf-proj" meta="$TMPDIR/lf-meta"
    local snapdir="$TMPDIR/lf-snapshots" ev="$TMPDIR/lf-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta" "claude --model claude-fable-5 --permission-mode bypassPermissions --peer fleet-mgr"
    _snapshot_v2_evidence "$ev"

    local out lf_model lf_perm lf_peer
    out="$(_snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json)" || fail "snapshot failed: $out"
    lf_model="$(printf '%s' "$out" | jq -r '.tasks[0].launch_flags.model')"
    lf_perm="$(printf '%s' "$out" | jq -r '.tasks[0].launch_flags.permission_mode')"
    lf_peer="$(printf '%s' "$out" | jq -r '.tasks[0].launch_flags.peer')"
    [[ "$lf_model" == "claude-fable-5" ]] || fail "launch_flags.model should be claude-fable-5; got: $lf_model"
    [[ "$lf_perm" == "bypassPermissions" ]] || fail "launch_flags.permission_mode should be bypassPermissions; got: $lf_perm"
    [[ "$lf_peer" == "fleet-mgr" ]] || fail "launch_flags.peer should be fleet-mgr; got: $lf_peer"

    cat > "$meta/TMUX--snap.json" <<'JSON'
{"name":"TMUX--snap","cwd":"/tmp/demo","target":"/tmp/demo","target_kind":"dir","host":"test-host","cctrl_managed":true}
JSON
    local snapdir2="$TMPDIR/lf-snapshots2"
    mkdir -p "$snapdir2"
    out="$(_snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir2" --json)" || fail "snapshot failed: $out"
    local lf_keys
    lf_keys="$(printf '%s' "$out" | jq '.tasks[0].launch_flags | keys | length')"
    [[ "$lf_keys" == "0" ]] || fail "empty launch_command should produce empty launch_flags; got $lf_keys keys"
    echo "ok: launch_flags round-trip"
}

test_snapshot_conversation_id_from_session_id() {
    # The resume identity of a live session comes from its live session_id
    # (no catalogue row supplies it here) and matches `session ls`.
    local bin="$TMPDIR/ci-bin" sdir="$TMPDIR/ci-sess" pdir="$TMPDIR/ci-proj" meta="$TMPDIR/ci-meta"
    local snapdir="$TMPDIR/ci-snapshots" ev="$TMPDIR/ci-ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev" '[]'

    local ls_out snap_out ls_sid snap_cid
    ls_out="$(_snapshot_ls_json "$ev" "$bin" "$sdir" "$pdir" "$meta")" || fail "session ls failed: $ls_out"
    ls_sid="$(printf '%s' "$ls_out" | jq -r '.[0].session_id')"

    snap_out="$(_snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json)" || fail "snapshot failed: $snap_out"
    snap_cid="$(printf '%s' "$snap_out" | jq -r '.tasks[0].resume_identity')"

    [[ "$ls_sid" == "$snap_cid" ]] || fail "resume_identity ($snap_cid) should match session_id ($ls_sid)"
    [[ "$snap_cid" == "snap-conv-uuid" ]] || fail "resume_identity should be snap-conv-uuid; got: $snap_cid"
    [[ "$(jq -r '.tasks[0].provider_task_id' <<< "$snap_out")" == "snap-conv-uuid" ]] || fail "provider_task_id did not follow the live session_id"
    echo "ok: conversation_id from session_id"
}

_restore_fixture() {
    # Build a restore test environment under DIR: fake hostname/tmux/ps, a
    # schema-v2 snapshot of five tasks, and the current evidence restore joins
    # it with -- task catalogue (every task present but not live, i.e. after a
    # reboot), process table, a Codex ownership pass proving the Codex task's
    # owners absent, and the durable host id. Nothing is exported: _restore_run
    # passes every seam (including the launch log) per command, so no fixture
    # state leaks into later tests in the same shell.
    local dir="$1"
    mkdir -p "$dir/bin" "$dir/snapshots" "$dir/session-metadata"

    cat > "$dir/bin/hostname" <<'SH'
#!/usr/bin/env bash
printf 'test-host\n'
SH
    chmod +x "$dir/bin/hostname"

    cat > "$dir/bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions)
        if [[ -n "${TMUX_FAKE_SESSIONS:-}" ]]; then
            for s in $TMUX_FAKE_SESSIONS; do printf '%s\n' "$s"; done
        fi
        exit 0 ;;
    list-panes)
        if [[ "$*" == *pane_current_path* ]]; then echo /tmp/demo; exit 0; fi
        echo 99999; exit 0 ;;
    display-message) echo 0; exit 0 ;;
    display) echo 0; exit 0 ;;
    show-option) echo 1; exit 0 ;;
    new-session) exit 0 ;;
    set-option) exit 0 ;;
    has-session)
        # Live only when the target (`-t =NAME`) is in TMUX_FAKE_SESSIONS.
        target=""
        while [[ $# -gt 0 ]]; do
            if [[ "$1" == -t ]]; then target="${2:-}"; break; fi
            shift
        done
        target="${target#=}"; target="${target%:}"
        for s in ${TMUX_FAKE_SESSIONS:-}; do [[ "$s" == "$target" ]] && exit 0; done
        if [[ "${TMUX_FAKE_HAS_SESSION_ERROR:-}" == hang ]]; then exec sleep 30; fi
        if [[ -n "${TMUX_FAKE_HAS_SESSION_ERROR:-}" ]]; then echo "${TMUX_FAKE_HAS_SESSION_ERROR}" >&2; exit 1; fi
        echo "can't find session: $target" >&2
        exit 1 ;;
    *) exit 0 ;;
esac
SH
    chmod +x "$dir/bin/tmux"

    : > "$dir/launch.log"
    printf '%s\n' "$_SR_HOST_ID" > "$dir/host-id"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[],"error":null}' > "$dir/process.json"

    local now_iso
    now_iso="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    jq -n --arg host "$_SR_HOST_ID" --arg now "$now_iso" '
      def task($p; $id; $tmux; $label; $purpose; $cwd; $last; $flags):
        {provider:$p, provider_task_id:$id, host_id:$host, origin:"cctrl", execution_runtime:"tmux",
         control_owner:"cctrl", lifecycle_state:"active", restore_strategy:"tmux-resume",
         registered_by_cctrl:true, launched_by_cctrl:true,
         registration_provenance:[{source:"registry"}], launch_provenance:[{source:"launch-receipt"}],
         lineage:{forked_from_id:null,parent_thread_id:null,derived_root_id:null,derived_root_basis:null},
         tmux_session:$tmux,
         resume_identity_kind:(if $id == null then null elif $p == "claude" then "claude-session-id" else "codex-thread-id" end),
         resume_identity:$id, observed_at:$last, ownership_evidence:[], cwd:$cwd, purpose:$purpose,
         display_label:$label, agent:$p, launch_flags:$flags, transcript_path:null, transcript_bytes:null,
         last_active:$last, live:false, recovery_action:"insufficient-evidence",
         recovery_reason:"snapshot is informational until current ownership evidence is joined"};
      [ task("claude"; "conv-aaa-111"; "TMUX--cctrl"; "@cctrl"; "session management"; "/Users/test/dev/cctrl"; "2026-08-05T11:55:00Z";
             {model:"claude-sonnet-4", permission_mode:"bypassPermissions", peer:"fleet-mgr"}),
        task("claude"; "conv-bbb-222"; "TMUX--homelab"; "@homelab"; "homelab infra"; "/Users/test/dev/homelab"; "2026-08-05T12:00:00Z";
             {model:"claude-fable-5"}),
        task("claude"; null; "TMUX--nullconv"; "nullconv"; "no conversation"; "/Users/test/dev/other"; "2026-08-05T10:00:00Z"; {}),
        task("codex"; "conv-ccc-333"; "TMUX--codexproj"; "@codexproj"; "codex project"; "/Users/test/dev/codexproj"; "2026-08-05T11:00:00Z";
             {agent:"codex"}),
        task("claude"; "conv-ddd-444"; "TMUX--bigone"; "@bigone"; "big transcript test"; "/Users/test/dev/bigone"; "2026-08-05T11:30:00Z";
             {model:"claude-opus-4", no_bridge:true, profile:"deep-work"}) ] as $tasks
      | {schema_version:2, generated_at:$now, host_id:$host, hostname:"test-host",
         resource_metadata:{memory_free_percent:50,swap_used_mb:100,load_1m:null}, tasks:$tasks,
         task_reference_count:($tasks|length), catalogue_task_count:($tasks|length),
         omitted_task_references:{count:0,by_provider_state:{}},
         restore_candidate_count:([$tasks[] | select(.provider_task_id != null)] | length),
         capture_quality:{status:"complete",mandatory_sources:{registry:"available",tmux:"available",process:"available",codex_provider:"available"}},
         source_errors:[], session_count:($tasks|length)}' > "$dir/snapshots/latest.json"

    # Current catalogue: one exact row per task id, none live. The Claude rows
    # still carry their cctrl/tmux registry ownership; the Codex row's owner
    # is unknown until the Codex ownership pass below proves absence.
    jq --arg host "$_SR_HOST_ID" '
      {schema_version:2, host_id:$host,
       source_status:{registry:"available",tmux:"available",codex_provider:"available"}, source_errors:[],
       rows:[.tasks[] | select(.provider_task_id != null) |
         {task_key:("provider:" + .provider + ":" + $host + ":" + .provider_task_id),
          provider, provider_task_id, host_id:$host, origin:"cctrl",
          execution_runtime:(if .provider == "codex" then "unknown" else "tmux" end),
          control_owner:(if .provider == "codex" then "unknown" else "cctrl" end),
          lifecycle_state:(if .provider == "codex" then "inactive" else "active" end),
          restore_strategy:"tmux", registered_by_cctrl:true, launched_by_cctrl:true,
          registration_provenance:[{source:"registry"}], launch_provenance:[{source:"launch-receipt"}],
          lineage, ownership_evidence:[], cwd, display_title:.display_label, tmux_session,
          action_capabilities:{tmux_attach:{supported:false,reason:"no-live-cctrl-tmux-owner"}}}]}' \
        "$dir/snapshots/latest.json" > "$dir/catalogue.json"

    jq -n --arg host "$_SR_HOST_ID" '
      {schema_version:1, kind:"codex_reconcile_result_v1", errors:[],
       records:[{provider_task_id:"conv-ccc-333", host_id:$host,
         sources:{registry:{status:"available",source_cursor:"r1",error:null},
                  app_server:{status:"confirmed-absence",source_cursor:"a1",error:null},
                  tmux:{status:"confirmed-absence",source_cursor:"t1",error:null},
                  process_table:{status:"confirmed-absence",source_cursor:"p1",error:null}},
         chosen_outcome:{control_owner:"unknown",execution_runtime:"unknown",lifecycle_state:"inactive",restore_strategy:"tmux-resume"}}]}' \
        > "$dir/codex.json"
}

_restore_run() {
    # args: dir [restore flags...]. Runs `cctrl session restore` against the
    # _restore_fixture evidence with every seam passed per command (nothing
    # exported). Overridable through the caller's command-prefix env:
    # SR_FROM (snapshot path), SR_CATALOGUE (catalogue path; empty = real
    # inventory), CCTRL_FAKE_MEM_FREE_PCT, CCTRL_RESTORE_MAX_ACTIVE,
    # CCTRL_RESTORE_WAVE_SIZE, CCTRL_RESTORE_WAVE_PAUSE. Every run records
    # spawns to the launch log; nothing is ever really launched.
    local dir="$1"
    shift
    PATH="${SR_PATH:-$dir/bin:$PATH}" CCTRL_HOST_ID_FILE="$dir/host-id" \
        CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" \
        CCTRL_RESTORE_CATALOGUE_FILE="${SR_CATALOGUE-$dir/catalogue.json}" \
        CCTRL_RESTORE_PROCESS_FILE="$dir/process.json" \
        CCTRL_CLAUDE_SESSIONS_DIR="$dir/claude-sessions" \
        CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$dir/codex.json" CODEX_HOME="$dir/codex-home" \
        CCTRL_RESTORE_LAUNCH_LOG="$dir/launch.log" \
        CCTRL_FAKE_MEM_FREE_PCT="${CCTRL_FAKE_MEM_FREE_PCT-80}" CCTRL_FAKE_SWAP_MB="${CCTRL_FAKE_SWAP_MB:-0}" \
        CCTRL_FAKE_LOAD1="${CCTRL_FAKE_LOAD1-1}" CCTRL_FAKE_COMPRESSED_PCT="${CCTRL_FAKE_COMPRESSED_PCT-1}" CCTRL_FAKE_SWAPINS="${CCTRL_FAKE_SWAPINS-0}" \
        CCTRL_RESTORE_GATE_SAMPLE="${CCTRL_RESTORE_GATE_SAMPLE:-0}" CCTRL_DATA_DIR="$dir/data" \
        CCTRL_RESTORE_MAX_ACTIVE="${CCTRL_RESTORE_MAX_ACTIVE:-10}" \
        CCTRL_RESTORE_WAVE_SIZE="${CCTRL_RESTORE_WAVE_SIZE:-2}" CCTRL_RESTORE_WAVE_PAUSE="${CCTRL_RESTORE_WAVE_PAUSE:-0}" \
        ${SR_WRAP:+$SR_WRAP} "$ROOT/cctrl" session restore --from "${SR_FROM:-$dir/snapshots/latest.json}" "$@"
}

_restore_spawn_count() { wc -l < "$1/launch.log" | tr -d ' '; }

# ── restore after a tmux server death (the machine did not reboot) ────
_death_tmp() { # name: a fresh, private fixture directory for one test (never shared between tests)
    mktemp -d "$TMPDIR/death-$1.XXXXXX"
}

_death_fixture() {
    # dir: a restore fixture whose latest.json is a same-boot snapshot taken by
    # tmux server "main" (pid 1000), now replaced by a new server (pid 2000).
    # Four tasks were live in "main"; the catalogue says none is live now.
    local dir="$1" now gen new_start old_start
    _restore_fixture "$dir"
    now="$(date +%s)"
    gen="$(date -u -r $(( now - 300 )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( now - 300 ))" +%Y-%m-%dT%H:%M:%SZ)"
    new_start=$(( now - 120 )); old_start=$(( now - 86400 ))
    printf '%s\n' "$new_start" > "$dir/new-start"
    jq --arg gen "$gen" --argjson os "$old_start" '
      .generated_at = $gen | .boot_id = "boot-aaaa"
      | .servers = [{label:"main", socket:"/x/main", pid:1000, start_time:$os, process_started:"Mon Nov 30 08:00:00 2026", instance_id:null, sessions:4}]
      | .server_identity = "ok"
      | .tasks |= map(if .provider_task_id != null then .live = true | .tmux_server = "main" else . end)' \
        "$dir/snapshots/latest.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/snapshots/latest.json"
    jq -n --argjson ns "$new_start" '[{label:"main", socket:"/x/main", pid:2000, start_time:$ns, instance_id:null, sessions:0}]' > "$dir/servers-now.json"
    mkdir -p "$dir/data" && mv "$dir/snapshots" "$dir/data/snapshots"
    # Every listed row has what a real one has: a launch record, and a transcript (Claude) or a
    # rollout (Codex), all older than the death. A row without them cannot be proven untouched.
    local prov id name
    while IFS=$'\t' read -r prov id name; do
        jq -n --arg n "$name" --arg id "$id" '{tmux_session:$n, name:$n, provider_task_id:$id}' > "$dir/session-metadata/rec-$name.json"
        _death_touch_at "$dir/session-metadata/rec-$name.json" $(( now - 7200 ))
        if [[ "$prov" == codex ]]; then
            mkdir -p "$dir/codex-home/sessions/2026/08/05"
            : > "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-$id.jsonl"
            _death_touch_at "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-$id.jsonl" $(( now - 7200 ))
        else
            mkdir -p "$dir/claude-projects/p"
            : > "$dir/claude-projects/p/$id.jsonl"
            _death_touch_at "$dir/claude-projects/p/$id.jsonl" $(( now - 7200 ))
        fi
    done < <(jq -r '.tasks[] | select(.provider_task_id != null and .tmux_session != null) | [.provider, .provider_task_id, .tmux_session] | @tsv' "$dir/data/snapshots/latest.json")
}

_death_run() {
    # args: dir [flags]. No --from: the mode picks its own snapshot.
    local dir="$1"
    shift
    PATH="${SR_PATH:-$dir/bin:$PATH}" CCTRL_HOST_ID_FILE="$dir/host-id" \
        CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" \
        CCTRL_RESTORE_CATALOGUE_FILE="${SR_CATALOGUE-$dir/catalogue.json}" \
        CCTRL_RESTORE_PROCESS_FILE="$dir/process.json" \
        CCTRL_FAKE_SERVER_IDENTITY_FILE="${SR_SERVERS:-$dir/servers-now.json}" CCTRL_FAKE_BOOT_UUID="${SR_BOOT:-boot-aaaa}" \
        CCTRL_CLAUDE_SESSIONS_DIR="$dir/claude-sessions" CCTRL_CLAUDE_PROJECTS_DIR="$dir/claude-projects" \
        CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$dir/codex.json" CODEX_HOME="$dir/codex-home" \
        CCTRL_RESTORE_LAUNCH_LOG="$dir/launch.log" \
        CCTRL_FAKE_MEM_FREE_PCT="${CCTRL_FAKE_MEM_FREE_PCT-80}" CCTRL_FAKE_SWAP_MB="${CCTRL_FAKE_SWAP_MB-0}" \
        CCTRL_FAKE_LOAD1="${CCTRL_FAKE_LOAD1-1}" CCTRL_FAKE_COMPRESSED_PCT="${CCTRL_FAKE_COMPRESSED_PCT-1}" CCTRL_FAKE_SWAPINS="${CCTRL_FAKE_SWAPINS-0}" \
        CCTRL_RESTORE_GATE_SAMPLE="${CCTRL_RESTORE_GATE_SAMPLE:-0}" CCTRL_DATA_DIR="$dir/data" \
        CCTRL_RESTORE_WAVE_PAUSE="${CCTRL_RESTORE_WAVE_PAUSE:-0}" CCTRL_RESTORE_NOW="${SR_NOW:-}" \
        ${SR_WRAP:+$SR_WRAP} "$ROOT/cctrl" session restore --after-server-death --server "${SR_LABEL:-main}" "$@"
}

test_death_no_test_shares_a_fixture_directory_with_another() {
    # Every death test builds its fixtures under its own mktemp directory. A literal
    # $TMPDIR/<name> would be shared by two tests that pick the same name.
    local hits
    hits="$(_rt_cat | sed -n '/^_death_tmp()/,/^test_death_a_new_server_change_mid_run_stops_the_launch/p' | grep -n '\$TMPDIR/\(death\|s[a-z]*\)-[a-z]' | grep -v 'mktemp -d' || true)"
    [[ -z "$hits" ]] || fail "a death test uses a fixed fixture path: $hits"
}

test_death_list_launches_nothing_and_prints_a_digest() {
    local dir out rc=0
    dir="$(_death_tmp list)"
    _death_fixture "$dir"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    (( rc == 0 )) || fail "list must exit 0, got $rc: $out"
    assert_contains "$out" "TMUX--cctrl"
    assert_contains "$out" "--plan "
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a list must launch nothing"
}

_death_digest() { # dir: the digest a list prints
    _death_run "$1" --json </dev/null 2>/dev/null | jq -r '.digest'
}

test_death_launch_one_named_row_with_the_digest() {
    local dir out rc=0 dg
    dir="$(_death_tmp one)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    [[ -n "$dg" && "$dg" != null ]] || fail "no digest from the list"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    (( rc == 0 )) || fail "launch must exit 0, got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "exactly one launch expected: $(cat "$dir/launch.log")"
    grep -q "conv-bbb-222" "$dir/launch.log" || fail "wrong row launched: $(cat "$dir/launch.log")"
}

_death_set_snapshot() { # dir jq-filter: rewrite the fixture's latest.json
    local dir="$1"
    jq "$2" "$dir/data/snapshots/latest.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/data/snapshots/latest.json"
}

_death_expect() { # label want_rc out rc: fail unless rc matches; the launch log must still be empty
    [[ "$4" == "$2" ]] || fail "$1: want exit $2, got $4: $3"
}

_death_pick() { # dir name [extra flags]: list for a digest, then try to launch NAME; prints output, returns rc
    local dir="$1" name="$2" dg
    shift 2
    dg="$(_death_digest "$dir")"
    _death_run "$dir" --only-exact "$name" --plan "$dg" "$@" </dev/null 2>&1
}

# ---- detection ----
test_death_reboot_is_refused_with_the_boot_hint() {
    local dir out rc=0
    dir="$(_death_tmp reboot)"
    _death_fixture "$dir"
    out="$(SR_BOOT=boot-bbbb _death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect reboot 64 "$out" "$rc"
    assert_contains "$out" "--boot"
}

test_death_server_never_died_is_refused() {
    local dir out rc=0
    dir="$(_death_tmp same)"
    _death_fixture "$dir"
    jq -n --argjson s "$(jq '.servers[0].start_time' "$dir/data/snapshots/latest.json")" '[{label:"main",socket:"/x/main",pid:1000,start_time:$s,instance_id:null,sessions:4}]' > "$dir/servers-now.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect never-died 64 "$out" "$rc"
    assert_contains "$out" "never died"
}

test_death_old_server_still_running_is_69() {
    local dir out rc=0
    dir="$(_death_tmp alive)"
    _death_fixture "$dir"
    jq -n '{schema_version:1,status:"available",observed_at:"2026-11-30T10:00:00Z",source_cursor:"p",processes:[{pid:1000,ppid:1,started:"Mon Nov 30 08:00:00 2026",command:"tmux"}],error:null}' > "$dir/process.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect old-alive 69 "$out" "$rc"
    assert_contains "$out" "still running"
}

test_death_reused_pid_counts_as_gone() {
    local dir out rc=0
    dir="$(_death_tmp reuse)"
    _death_fixture "$dir"
    jq -n '{schema_version:1,status:"available",observed_at:"2026-11-30T10:00:00Z",source_cursor:"p",processes:[{pid:1000,ppid:1,started:"Tue Dec  1 09:30:00 2026",command:"vim"}],error:null}' > "$dir/process.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect reused-pid 0 "$out" "$rc"
    assert_contains "$out" "TMUX--cctrl"
}

test_death_new_server_not_started_is_69_and_never_started() {
    local dir out rc=0
    dir="$(_death_tmp nonew)"
    _death_fixture "$dir"
    jq -n '[{label:"other",socket:"/x/o",pid:3,start_time:5,instance_id:null,sessions:1}]' > "$dir/servers-now.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect not-started 69 "$out" "$rc"
    assert_contains "$out" "never starts it"
}

test_death_legacy_snapshot_without_identity_is_69() {
    local dir out rc=0
    dir="$(_death_tmp legacy)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" 'del(.servers) | del(.boot_id)'
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect legacy 69 "$out" "$rc"
    assert_contains "$out" "no server identity"
}

test_death_clock_backwards_is_69() {
    local dir out rc=0
    dir="$(_death_tmp clock)"
    _death_fixture "$dir"
    jq -n '[{label:"main",socket:"/x/main",pid:2000,start_time:5,instance_id:null,sessions:0}]' > "$dir/servers-now.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect clock 69 "$out" "$rc"
    assert_contains "$out" "not later than the old one"
}

test_death_unreadable_process_table_or_identity_is_69() {
    local dir out rc=0
    dir="$(_death_tmp unread)"
    _death_fixture "$dir"
    jq -n '{schema_version:1,status:"unavailable",processes:[],error:"x"}' > "$dir/process.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect process-unreadable 69 "$out" "$rc"
    _death_fixture "$dir"
    rc=0; out="$(SR_SERVERS="$dir/missing.json" _death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect identity-unreadable 69 "$out" "$rc"
}

test_death_other_host_snapshot_is_not_used() {
    local dir out rc=0
    dir="$(_death_tmp host)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '.host_id = "ffffffffffffffffffffffffffffffff"'
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect other-host 69 "$out" "$rc"
    assert_contains "$out" "another host"
}

test_death_unknown_server_label_is_refused() {
    local dir out rc=0
    dir="$(_death_tmp label)"
    _death_fixture "$dir"
    out="$(SR_LABEL=nope _death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect label 64 "$out" "$rc"
}

test_death_refused_flags_exit_64() {
    local dir out rc f
    dir="$(_death_tmp flags)"
    _death_fixture "$dir"
    for f in --only --yes --rerun --boot --from --stale-ok --force-host; do
        rc=0; out="$(_death_run "$dir" "$f" x </dev/null 2>&1)" || rc=$?
        _death_expect "flag $f" 64 "$out" "$rc"
        assert_contains "$out" "not allowed"
    done
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a refused flag launched something"
}

# ---- snapshot choice ----
_death_new_latest() { # dir: replace latest.json by a capture of the NEW server taken after it started; the old one moves to $2
    local dir="$1" dest="$2" gen_new
    cp "$dir/data/snapshots/latest.json" "$dest"
    gen_new="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    jq --arg g "$gen_new" --slurpfile n "$dir/servers-now.json" \
        '.generated_at = $g | .servers = $n[0] | .tasks |= map(.live = false)' "$dir/data/snapshots/latest.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/data/snapshots/latest.json"
}

test_death_picks_the_dead_servers_snapshot_not_plain_latest() {
    local dir out rc=0
    dir="$(_death_tmp pick)"
    _death_fixture "$dir"
    _death_new_latest "$dir" "$dir/data/snapshots/20261130T000000Z.json"
    out="$(_death_run "$dir" --json </dev/null 2>&1)" || rc=$?
    _death_expect pick 0 "$out" "$rc"
    jq -e '.decision.source.kind == "history" and (.rows | length) == 4' <<< "$out" >/dev/null || fail "wrong source: $(jq -c '.decision.source' <<< "$out")"
}

test_death_reads_a_preserved_deaths_copy() {
    local dir out rc=0
    dir="$(_death_tmp copy)"
    _death_fixture "$dir"
    mkdir -p "$dir/data/snapshots/deaths"
    _death_new_latest "$dir" "$dir/data/snapshots/deaths/boot-aaaa-main-1000-1.json"
    out="$(_death_run "$dir" --json </dev/null 2>&1)" || rc=$?
    _death_expect deaths-copy 0 "$out" "$rc"
    jq -e '.decision.source.kind == "deaths"' <<< "$out" >/dev/null || fail "deaths copy not used: $out"
}

test_death_ignores_a_capture_taken_after_the_new_server_started() {
    local dir out rc=0 late
    dir="$(_death_tmp late)"
    _death_fixture "$dir"
    cp "$dir/data/snapshots/latest.json" "$dir/data/snapshots/20261130T000000Z.json"
    late="$(date -u -r $(( $(date +%s) + 30 )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( $(date +%s) + 30 ))" +%Y-%m-%dT%H:%M:%SZ)"
    _death_set_snapshot "$dir" ".generated_at = \"$late\""
    out="$(_death_run "$dir" --json </dev/null 2>&1)" || rc=$?
    _death_expect late 0 "$out" "$rc"
    jq -e '.decision.source.kind == "history"' <<< "$out" >/dev/null || fail "a capture after the new start was chosen: $(jq -c .decision.source <<< "$out")"
}

test_death_gap_over_15_minutes_needs_accept_gap() {
    local dir out rc=0 gen
    dir="$(_death_tmp gap)"
    _death_fixture "$dir"
    gen="$(date -u -r $(( $(date +%s) - 2000 )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( $(date +%s) - 2000 ))" +%Y-%m-%dT%H:%M:%SZ)"
    _death_set_snapshot "$dir" ".generated_at = \"$gen\""
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect gap-no-flag 64 "$out" "$rc"
    assert_contains "$out" "--accept-gap"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --accept-gap 5)" || rc=$?
    _death_expect gap-too-small 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched without enough --accept-gap"
    # a leading zero is a decimal number, never octal: 08 is 8 minutes, too small
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --accept-gap 08)" || rc=$?
    _death_expect gap-leading-zero 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "--accept-gap 08 launched a 33 minute gap"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --accept-gap 99999999999999999999)" || rc=$?
    _death_expect gap-huge 64 "$out" "$rc"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --accept-gap 040)" || rc=$?
    _death_expect gap-040 0 "$out" "$rc"
    : > "$dir/launch.log"; rm -rf "$dir/data/restore"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --accept-gap 40)" || rc=$?
    _death_expect gap-accepted 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "accepted gap must launch one: $out"
}

test_death_gap_over_24_hours_is_refused() {
    local dir out rc=0 gen
    dir="$(_death_tmp oldgap)"
    _death_fixture "$dir"
    gen="$(date -u -r $(( $(date +%s) - 90000 )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( $(date +%s) - 90000 ))" +%Y-%m-%dT%H:%M:%SZ)"
    _death_set_snapshot "$dir" ".generated_at = \"$gen\""
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect oldgap 64 "$out" "$rc"
}

test_death_gone_before_snapshot_rows_are_information_only() {
    local dir out rc=0
    dir="$(_death_tmp gone)"
    _death_fixture "$dir"
    jq '.generated_at = "2026-11-30T00:00:00Z" | .tasks += [(.tasks[0] | .tmux_session = "TMUX--gone" | .provider_task_id = "conv-gone-9" | .live = true | .tmux_server = "main")]' \
        "$dir/data/snapshots/latest.json" > "$dir/data/snapshots/20261130T000000Z.json"
    out="$(_death_run "$dir" --json </dev/null 2>&1)" || rc=$?
    _death_expect gone 0 "$out" "$rc"
    jq -e '(.decision.gone_before_snapshot | map(.tmux_session) | index("TMUX--gone")) != null and ([.rows[].tmux_session] | index("TMUX--gone")) == null' <<< "$out" >/dev/null \
        || fail "gone-before row misreported: $(jq -c '[.decision.gone_before_snapshot, [.rows[].tmux_session]]' <<< "$out")"
    rc=0; out="$(_death_pick "$dir" TMUX--gone)" || rc=$?
    _death_expect gone-launch 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a gone-before row launched"
}

test_death_snapshot_records_server_identity_and_keeps_its_digest() {
    local bin sdir pdir meta snapdir ev out
    _death_snap_fixture sid
    out="$(CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s1.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json)" || fail "snapshot failed: $out"
    jq -e '.schema_version == 2 and .boot_id == "boot-aaaa" and .server_identity == "ok" and .servers[0].pid == 1000' <<< "$out" >/dev/null || fail "identity missing: $(jq -c 'del(.tasks)' <<< "$out")"
    python3 -I - "$ROOT/lib" "$snapdir/latest.json" <<'PY' || fail "content_digest depends on the identity fields"
import json, sys
sys.path.insert(0, sys.argv[1])
import snapshot_restore as s
doc = json.load(open(sys.argv[2]))
d = doc["content_digest"]
for k in ("servers", "boot_id", "server_identity"):
    doc.pop(k, None)
assert s.content_digest({k: v for k, v in doc.items() if k != "content_digest"}) == d, "digest moved"
PY
}

test_death_changed_server_preserves_the_old_list_once() {
    local bin sdir pdir meta snapdir ev out
    _death_snap_fixture sp
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s1.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null || fail "first snapshot failed"
    [[ ! -d "$snapdir/deaths" ]] || fail "an unchanged server must not preserve anything"
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s1.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null || fail "second snapshot failed"
    [[ ! -d "$snapdir/deaths" ]] || fail "same server twice must not preserve anything"
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s2.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null || fail "third snapshot failed"
    [[ "$(ls "$snapdir/deaths" | wc -l | tr -d ' ')" == 1 ]] || fail "one preserved copy expected: $(ls "$snapdir/deaths")"
    jq -e '.servers[0].pid == 1000' "$snapdir"/deaths/*.json >/dev/null || fail "the preserved copy is not the old list"
    [[ "$(stat -f %Lp "$snapdir"/deaths/*.json 2>/dev/null || stat -c %a "$snapdir"/deaths/*.json)" == 600 ]] || fail "preserved copy must be mode 600"
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s2.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null || fail "fourth snapshot failed"
    [[ "$(ls "$snapdir/deaths" | wc -l | tr -d ' ')" == 1 ]] || fail "the copy must be written once"
}

_death_snap_env() { # ev bin sdir pdir meta snapdir identity-file [after-identity-file]: one snapshot under a fake server identity
    local ev="$1" bin="$2" sdir="$3" pdir="$4" meta="$5" snapdir="$6" ident="$7" after="${8:-}"
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ident" CCTRL_FAKE_SERVER_IDENTITY_AFTER_FILE="$after" CCTRL_FAKE_BOOT_UUID=boot-aaaa \
        _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null
}

_death_snap_fixture() { # prefix: sets bin sdir pdir meta snapdir ev for a snapshot test with two server identities
    local p
    p="$(_death_tmp "snap-$1")"
    bin="$p/bin"; sdir="$p/sess"; pdir="$p/proj"; meta="$p/meta"; snapdir="$p/snaps"; ev="$p/ev"
    mkdir -p "$snapdir"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev"
    jq -n '[{label:"main",socket:"/x/main",pid:1000,start_time:100,instance_id:null,sessions:1}]' > "$ev/s1.json"
    jq -n '[{label:"main",socket:"/x/main",pid:2000,start_time:900,instance_id:null,sessions:1}]' > "$ev/s2.json"
}

test_death_a_newer_capture_replaces_an_early_preserved_copy() {
    # A blip (the servers differ between the two reads of one capture) may preserve the
    # list early. The real death comes later, and the list shown must be the LATER one.
    local bin sdir pdir meta snapdir ev
    _death_snap_fixture sr
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 1 failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" "$ev/s2.json" || fail "blip capture failed"
    [[ "$(ls "$snapdir/deaths" | wc -l | tr -d ' ')" == 1 ]] || fail "the blip should have kept one early copy: $(ls "$snapdir/deaths" 2>&1)"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 3 failed"
    sleep 1
    cp "$snapdir/latest.json" "$ev/last-list-of-the-old-server.json"
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s2.json" || fail "capture after the death failed"
    [[ "$(ls "$snapdir/deaths" | wc -l | tr -d ' ')" == 1 ]] || fail "one copy per death expected: $(ls "$snapdir/deaths")"
    cmp -s "$snapdir"/deaths/*.json "$ev/last-list-of-the-old-server.json" || fail "the preserved copy is not the last list of the old server"
}

test_death_a_copy_a_restore_pinned_is_never_replaced() {
    local bin sdir pdir meta snapdir ev
    _death_snap_fixture sq
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 1 failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" "$ev/s2.json" || fail "blip capture failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 3 failed"
    cp "$snapdir"/deaths/*.json "$ev/pinned-copy.json"
    mkdir -p "$ev/data/restore"
    jq -n --arg sha "$(shasum -a 256 "$ev/pinned-copy.json" | awk '{print $1}')" '{key:"x",rows:{},source:{sha256:$sha}}' > "$ev/data/restore/death-$(basename "$(ls "$snapdir"/deaths/*.json)")"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s2.json" || fail "capture after the death failed"
    cmp -s "$snapdir"/deaths/*.json "$ev/pinned-copy.json" || fail "a copy that a restore pinned was replaced"
}

test_death_a_pin_on_the_newest_list_keeps_those_bytes() {
    # An early copy exists; the server dies; a restore starts from the NEWER latest.json and pins
    # its bytes. The next capture must keep exactly those bytes (the pin), not skip the copy.
    local bin sdir pdir meta snapdir ev name
    _death_snap_fixture sk
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 1 failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" "$ev/s2.json" || fail "blip capture failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 3 failed"
    name="$(basename "$(ls "$snapdir"/deaths/*.json)")"
    cmp -s "$snapdir/deaths/$name" "$snapdir/latest.json" && fail "fixture invalid: the early copy equals the newest list"
    cp "$snapdir/latest.json" "$ev/newest.json"
    mkdir -p "$ev/data/restore"
    jq -n --arg sha "$(shasum -a 256 "$ev/newest.json" | awk '{print $1}')" '{key:"x",rows:{},source:{sha256:$sha}}' > "$ev/data/restore/death-$name"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s2.json" || fail "capture after the death failed"
    cmp -s "$snapdir/deaths/$name" "$ev/newest.json" || fail "the pinned bytes were not kept"
    # a state whose pin cannot be read keeps latest.json where it is
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 5 failed"
    cp "$snapdir/latest.json" "$ev/before.json"
    printf '{"key":"x","rows":{}}\n' > "$ev/data/restore/death-$name"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s2.json" >/dev/null 2>&1 || true
    cmp -s "$snapdir/latest.json" "$ev/before.json" || fail "latest.json was replaced although a pin could not be read"
}

test_death_the_preserved_lists_keep_the_newest_five_and_every_unfinished_one() {
    local bin sdir pdir meta snapdir ev i now f
    _death_snap_fixture sp
    mkdir -p "$snapdir/deaths" "$ev/data/restore"
    now="$(date +%s)"
    for i in 1 2 3 4 5 6 7 8; do
        f="$snapdir/deaths/boot-aaaa-main-$i-$i.json"
        jq -n --argjson i "$i" '{schema_version:2,n:$i}' > "$f"
        _death_touch_at "$f" $(( now - 1000 * i ))
    done
    printf '{"key":"k","rows":{}}\n' > "$ev/data/restore/death-boot-aaaa-main-7-7.json"
    printf '{"key":"k","rows":{},"final":{"outcome":"complete"}}\n' > "$ev/data/restore/death-boot-aaaa-main-6-6.json"
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "snapshot failed"
    for i in 1 2 3 4 5 7; do [[ -f "$snapdir/deaths/boot-aaaa-main-$i-$i.json" ]] || fail "list $i must be kept"; done
    [[ ! -e "$snapdir/deaths/boot-aaaa-main-6-6.json" ]] || fail "list 6 (finished, beyond the newest 5) must go"
    [[ ! -e "$snapdir/deaths/boot-aaaa-main-8-8.json" ]] || fail "list 8 (no restore, beyond the newest 5) must go"
}

test_death_the_state_prune_keeps_every_unfinished_state() {
    local dir now i f
    dir="$(_death_tmp stateprune)"
    _death_fixture "$dir"
    mkdir -p "$dir/data/restore"
    now="$(date +%s)"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do
        f="$dir/data/restore/death-old-$i.json"
        if (( i <= 3 )); then printf '{"key":"k","rows":{}}\n' > "$f"; else printf '{"key":"k","rows":{},"final":{"outcome":"complete"}}\n' > "$f"; fi
        _death_touch_at "$f" $(( now - 100000 + i * 100 ))
    done
    # 1..3 are the oldest and unfinished; 4 is the oldest finished
    out="$(_death_pick "$dir" TMUX--homelab)" || fail "launch failed: $out"
    for i in 1 2 3; do [[ -f "$dir/data/restore/death-old-$i.json" ]] || fail "unfinished state $i was pruned"; done
    [[ ! -e "$dir/data/restore/death-old-4.json" ]] || fail "the oldest finished state beyond 10 must be pruned"
    for i in 5 6 7 8 9 10 11 12 13; do [[ -f "$dir/data/restore/death-old-$i.json" ]] || fail "finished state $i is within the newest ten and must stay"; done
}

test_death_preserve_failure_leaves_latest_untouched() {
    local bin sdir pdir meta snapdir ev before
    _death_snap_fixture sf
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s1.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null || fail "first snapshot failed"
    : > "$snapdir/deaths"
    before="$(shasum "$snapdir/latest.json")"
    CCTRL_DATA_DIR="$ev/data" CCTRL_FAKE_SERVER_IDENTITY_FILE="$ev/s2.json" CCTRL_FAKE_BOOT_UUID=boot-aaaa _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" --json >/dev/null 2>&1 || true
    [[ "$(shasum "$snapdir/latest.json")" == "$before" ]] || fail "latest.json was replaced although the old list could not be kept"
}

test_death_old_release_reads_a_new_snapshot() {
    local dir
    dir="$(_death_tmp oldrel)"
    _death_fixture "$dir"
    # A plain restore (no new flag) ignores the additive fields and still plans.
    _restore_run "$dir" --yes --dry-run --json --from "$dir/data/snapshots/latest.json" >/dev/null 2>&1 || fail "plain restore broke on a snapshot with server identity"
    jq -e '.schema_version == 2' "$dir/data/snapshots/latest.json" >/dev/null || fail "schema must stay 2"
}

_death_touch_at() { # file epoch: set the file's mtime
    local tfile="$1" tepoch="$2" tstamp
    tstamp="$(date -r "$tepoch" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$tepoch" +%Y%m%d%H%M.%S)"
    touch -t "$tstamp" "$tfile"
}

_death_middle_server() { # dir: a snapshot saw a middle server (pid 1500) that lived and died before the current one
    local dir="$1" now new_start mid_start gen
    new_start="$(cat "$dir/new-start")"; mid_start=$(( new_start - 60 ))
    gen="$(date -u -r $(( new_start - 30 )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( new_start - 30 ))" +%Y-%m-%dT%H:%M:%SZ)"
    jq --arg g "$gen" --argjson ms "$mid_start" \
        '.generated_at = $g | .servers = [{label:"main",socket:"/x/main",pid:1500,start_time:$ms,process_started:"Mon Nov 30 09:00:00 2026",instance_id:null,sessions:0}] | .tasks |= map(.live = false)' \
        "$dir/data/snapshots/latest.json" > "$dir/data/snapshots/20261130T000000Z.json"
    echo "$mid_start"
}

test_death_a_session_used_on_a_middle_server_is_touched() {
    # A died, B lived and died, C runs. The session was resumed by hand on B and
    # closed by hand there: its transcript is newer than B's start but older than C's.
    local dir out rc=0 mid old_start key
    dir="$(_death_tmp mid)"
    _death_fixture "$dir"
    mid="$(_death_middle_server "$dir")"
    old_start="$(jq '.servers[0].start_time' "$dir/data/snapshots/latest.json")"
    key="death-boot-aaaa-main-1000-$old_start"
    mkdir -p "$dir/claude-projects/p"
    : > "$dir/claude-projects/p/conv-bbb-222.jsonl"
    _death_touch_at "$dir/claude-projects/p/conv-bbb-222.jsonl" $(( mid + 30 ))
    out="$(_death_run "$dir" --death "$key" </dev/null 2>&1)" || rc=$?
    grep -q "TMUX--homelab.*touched since the server died" <<< "$out" || fail "a session used on the middle server must be touched: $out"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --death "$key")" || rc=$?
    _death_expect middle-server 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a session used on a middle server launched"
}

test_death_a_background_launch_with_a_bad_request_refuses_in_front() {
    local dir out rc=0 dg
    dir="$(_death_tmp bgbad)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    : > "$dir/bg.log"
    out="$(CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" CCTRL_SESSION_NAME=TMUX--x _death_run "$dir" --only-exact TMUX--nosuch --plan "$dg" --background </dev/null 2>&1)" || rc=$?
    _death_expect bg-bad-name 64 "$out" "$rc"
    [[ ! -s "$dir/bg.log" ]] || fail "a bad name was detached anyway: $(cat "$dir/bg.log")"
    rc=0; out="$(CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" CCTRL_SESSION_NAME=TMUX--x _death_run "$dir" --only-exact TMUX--homelab --plan 1700000000-0123456789abcdef --background </dev/null 2>&1)" || rc=$?
    _death_expect bg-bad-digest 64 "$out" "$rc"
    [[ ! -s "$dir/bg.log" ]] || fail "a bad digest was detached anyway"
    rc=0; out="$(CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" CCTRL_SESSION_NAME=TMUX--x _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" --background </dev/null 2>&1)" || rc=$?
    _death_expect bg-good 0 "$out" "$rc"
    [[ -s "$dir/bg.log" ]] || fail "a good request was not detached"
}

test_death_a_server_label_with_odd_characters_still_lists_its_rows() {
    # servers[] holds the label with other characters turned into _; the rows keep it raw.
    local dir out rc=0 dg
    dir="$(_death_tmp oddlabel)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '.servers[0].label = "my_srv" | .tasks |= map(if .live == true then .tmux_server = "my srv" else . end)'
    jq '.[0].label = "my_srv"' "$dir/servers-now.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/servers-now.json"
    out="$(_death_run "$dir" --server my_srv </dev/null 2>&1)" || rc=$?
    grep -q "TMUX--homelab" <<< "$out" || fail "rows of a server with an odd label are missing: $out"
    grep "TMUX--homelab" <<< "$out" | grep -q "server unknown\|no current evidence" && fail "the row was not matched to its server: $out"
    return 0
}

_death_run_start() { # dir: the last run-start event of the restore log
    jq -c 'select(.event == "run-start")' "$1/data/restore/restore.log" 2>/dev/null | tail -n 1
}

_death_more_live() { # dir n: n more rows that were live in the dead server (they only count toward live-at-death)
    _death_set_snapshot "$1" ".tasks += [range(0;$2) | {provider:\"claude\", provider_task_id:(\"more-\"+tostring), tmux_session:(\"TMUX--more\"+tostring), tmux_server:\"main\", live:true}]"
}

test_death_the_run_limits_are_set_by_the_plan() {
    local dir out rc=0 rs now
    dir="$(_death_tmp limits)"
    # 4 live at death: the cap is 4 (never more than were live), waves of 2, one attempt per row
    _death_fixture "$dir"
    out="$(_death_pick "$dir" TMUX--homelab)" || fail "launch failed: $out"
    rs="$(_death_run_start "$dir")"
    [[ "$(jq -r '[.cap, .wave_size, .max_attempts, .live_at_death] | join(",")' <<< "$rs")" == "4,2,1,4" ]] || fail "limits with 4 live at death: $rs"
    # 25 live at death and a huge ceiling asked for: the cap is 20
    _death_fixture "$dir-b"
    _death_more_live "$dir-b" 21
    out="$(CCTRL_RESTORE_MAX_ACTIVE=99 _death_pick "$dir-b" TMUX--homelab)" || fail "launch failed: $out"
    rs="$(_death_run_start "$dir-b")"
    [[ "$(jq -r '.cap' <<< "$rs")" == 20 ]] || fail "the cap must stop at 20: $rs"
    # a crash loop with --again: cap 10 and one session per wave
    _death_fixture "$dir-c"
    _death_more_live "$dir-c" 21
    now="$(date +%s)"
    mkdir -p "$dir-c/data/restore"
    jq -n --argjson n "$now" '{key:"death-boot-aaaa-main-1-1",launched_at_epoch:($n-600),rows:{}}' > "$dir-c/data/restore/death-boot-aaaa-main-1-1.json"
    out="$(_death_pick "$dir-c" TMUX--homelab --again)" || fail "launch failed: $out"
    rs="$(_death_run_start "$dir-c")"
    [[ "$(jq -r '[.cap, .wave_size] | join(",")' <<< "$rs")" == "10,1" ]] || fail "--again limits: $rs"
}

test_death_a_swap_or_compressor_metric_that_cannot_be_read_holds() {
    local dir out rc=0 which
    dir="$(_death_tmp metric)"
    for which in SWAPINS COMPRESSED_PCT; do
        rc=0
        _death_fixture "$dir-$which"
        : > "$dir-$which/empty"
        _restore_sleep_stub "$dir-$which" 'exit 0'
        out="$(CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_pick_with_metric "$dir-$which" "$which" TMUX--homelab)" || rc=$?
        [[ "$rc" != 0 ]] || fail "an unreadable $which must hold the launch: $out"
        [[ "$(_restore_spawn_count "$dir-$which")" == 0 ]] || fail "launched while $which was unreadable"
    done
}

_death_pick_with_metric() { # dir WHICH name: list, then launch NAME with the WHICH metric unreadable
    local dir="$1" which="$2" name="$3" dg
    dg="$(_death_digest "$dir")"
    if [[ "$which" == SWAPINS ]]; then
        CCTRL_FAKE_SWAPINS="" CCTRL_FAKE_SWAPINS_FILE="$dir/empty" _death_run "$dir" --only-exact "$name" --plan "$dg" </dev/null 2>&1
    else
        CCTRL_FAKE_COMPRESSED_PCT="" CCTRL_FAKE_COMPRESSED_PCT_FILE="$dir/empty" _death_run "$dir" --only-exact "$name" --plan "$dg" </dev/null 2>&1
    fi
}

test_death_a_name_held_by_a_live_session_is_skipped() {
    local dir out rc=0 dg
    dir="$(_death_tmp held)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    out="$(TMUX_FAKE_SESSIONS=TMUX--homelab _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched over a live session of the same name: $out"
    assert_contains "$out" "held by another live session"
}

test_death_a_row_used_between_two_waves_is_not_launched() {
    # Checked again right before each launch: row two is used by hand while row one starts.
    local dir out rc=0 dg
    dir="$(_death_tmp between)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    mkdir -p "$dir/claude-projects/p"
    _restore_sleep_stub "$dir" "[ -s '$dir/launch.log' ] && { : > '$dir/claude-projects/p/conv-aaa-111.jsonl'; : > '$dir/claude-projects/p/conv-bbb-222.jsonl'; }; exit 0"
    out="$(CCTRL_RESTORE_WAVE_SIZE=1 CCTRL_RESTORE_WAVE_PAUSE=1 _death_run "$dir" --only-exact TMUX--homelab --only-exact TMUX--cctrl --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "the second row was used before its turn and must not launch (launched $(_restore_spawn_count "$dir")): $out"
    assert_contains "$out" "touched since the server died"
}

test_death_the_fleet_manager_obeys_the_cap_too() {
    # The cap holds for the fleet manager that goes first: at the ceiling it is not launched either.
    local dir out rc=0 dg
    dir="$(_death_tmp fmcap)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}'
    _death_live_elsewhere "$dir" 4
    dg="$(_death_digest "$dir")"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --only-exact TMUX--cctrl --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect fm-cap 75 "$out" "$rc"
    assert_contains "$out" "live ceiling"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "the fleet manager launched over the cap: $(cat "$dir/launch.log")"
    assert_contains "$out" "Deferred (2)"
}

test_death_the_fleet_manager_launches_first() {
    local dir out rc=0 dg rec
    dir="$(_death_tmp fmfirst)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}'
    # The role a snapshot captured is the record's own, so the record has it too.
    rec="$dir/session-metadata/rec-TMUX--homelab.json"
    jq '. + {role:"orchestrator",orch_kind:"fleet"}' "$rec" > "$dir/x.json" && mv "$dir/x.json" "$rec"
    _death_touch_at "$rec" $(( $(date +%s) - 7200 ))
    dg="$(_death_digest "$dir")"
    out="$(CCTRL_RESTORE_WAVE_SIZE=1 _death_run "$dir" --only-exact TMUX--cctrl --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$(_restore_spawn_count "$dir")" == 2 ]] || fail "both rows must launch: $out"
    [[ "$(sed -n 1p "$dir/launch.log")" == *conv-bbb-222* ]] || fail "the fleet manager must launch first: $(cat "$dir/launch.log")"
}

test_death_a_digest_from_the_future_is_refused() {
    local dir out rc=0 dg now
    dir="$(_death_tmp future)"
    _death_fixture "$dir"
    now="$(date +%s)"
    dg="$(SR_NOW=$(( now + 1000 )) _death_digest "$dir")"
    [[ "$dg" == "$(( now + 1000 ))-"* ]] || fail "fixture invalid: digest $dg"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect future 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a digest from the future launched"
}

test_death_a_new_server_that_started_before_the_old_one_is_refused() {
    local dir out rc=0 os
    dir="$(_death_tmp clock)"
    _death_fixture "$dir"
    os="$(jq '.servers[0].start_time' "$dir/data/snapshots/latest.json")"
    jq -n --argjson s $(( os - 5 )) '[{label:"main", socket:"/x/main", pid:2000, start_time:$s, instance_id:null, sessions:0}]' > "$dir/servers-now.json"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    _death_expect clock 69 "$out" "$rc"
    assert_contains "$out" "not later than the old one"
    ! grep -q "TMUX--homelab" <<< "$out" || fail "rows were listed for a server that cannot be later than the old one: $out"
}

test_death_a_capture_that_saw_the_servers_change_records_no_identity() {
    local bin sdir pdir meta snapdir ev
    _death_snap_fixture sc
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" "$ev/s2.json" || fail "capture failed"
    [[ "$(jq -r '.server_identity' "$snapdir/latest.json")" == changed ]] || fail "identity must read changed: $(jq -c '{server_identity,servers}' "$snapdir/latest.json")"
    [[ "$(jq '(.servers // []) | length' "$snapdir/latest.json")" == 0 ]] || fail "a capture over a changing server must not record a server identity"
}

test_death_a_partial_or_other_boot_list_is_not_preserved() {
    local bin sdir pdir meta snapdir ev how
    for how in partial otherboot; do
        _death_snap_fixture "sd-$how"
        _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 1 failed"
        if [[ "$how" == partial ]]; then
            jq '.capture_quality.status = "partial"' "$snapdir/latest.json" > "$ev/x.json" && mv "$ev/x.json" "$snapdir/latest.json"
        else
            jq '.boot_id = "boot-zzzz"' "$snapdir/latest.json" > "$ev/x.json" && mv "$ev/x.json" "$snapdir/latest.json"
        fi
        sleep 1
        _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s2.json" || fail "capture 2 failed"
        [[ -z "$(ls "$snapdir/deaths" 2>/dev/null)" ]] || fail "a $how list was preserved: $(ls "$snapdir/deaths")"
    done
}

test_death_a_codex_session_used_after_the_death_is_touched() {
    # A Codex thread keeps no Claude transcript: its rollout file is the evidence.
    local dir out rc=0 ns before after
    dir="$(_death_tmp codex)"
    _death_fixture "$dir"
    out="$(_death_run "$dir" </dev/null 2>&1)" || true
    grep -q "TMUX--codexproj" <<< "$out" || fail "fixture invalid: no codex row listed: $out"
    grep "TMUX--codexproj" <<< "$out" | grep -q "touched" && fail "fixture invalid: codex row already touched: $out"
    ns="$(cat "$dir/new-start")"
    mkdir -p "$dir/codex-home/sessions/2026/08/05"
    : > "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl"
    _death_touch_at "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl" $(( ns + 30 ))
    out="$(_death_run "$dir" </dev/null 2>&1)" || true
    grep "TMUX--codexproj" <<< "$out" | grep -q "touched since the server died: its Codex rollout changed" || fail "a codex rollout newer than the death must make the row touched: $out"
}

test_death_a_list_is_void_when_another_server_takes_over() {
    # Listed under pid 2000; before the launch pid 3000 takes over and the row is used by hand.
    local dir out rc=0 dg
    dir="$(_death_tmp swap)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    jq -n --argjson ns "$(cat "$dir/new-start")" '[{label:"main",socket:"/x/main",pid:3000,start_time:($ns+50),instance_id:null,sessions:0}]' > "$dir/servers-now.json"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect server-swap 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a list made under another server launched"
}

_death_jq_breaks_on() { # dir pattern: a jq that dies (killed, like an out-of-memory) when its arguments contain PATTERN
    local dir="$1" pattern="$2" real
    real="$(command -v jq)"
    cat > "$dir/bin/jq" <<SH
#!/bin/bash
case "\$*" in *'$pattern'*) exit 137 ;; esac
exec "$real" "\$@"
SH
    chmod +x "$dir/bin/jq"
}

test_death_a_failing_jq_launches_nothing() {
    # Every filter or parse step that decides what launches must fail closed:
    # a jq that dies (memory pressure, a full disk) never turns into "launch all".
    local pat dir out rc
    for pat in "not picked" ".gap_warn" ".crash_loop.refused" ".crash_loop.again_required" ".live_at_death" ".digest_ok" "unique" "shadowed_task_ids"; do
        dir="$(_death_tmp "jq-$(printf '%s' "$pat" | tr -c 'A-Za-z' x)")"
        _death_fixture "$dir"
        local dg
        dg="$(_death_digest "$dir")"
        _death_jq_breaks_on "$dir" "$pat"
        rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        [[ "$rc" != 0 ]] || fail "a jq that fails on '$pat' must not end in success: $out"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a jq that fails on '$pat' still launched: $(cat "$dir/launch.log")"
    done
}

_death_jq_counting() { # dir fail_at: a jq that counts its calls (one line per call in "calls", args in "args") and dies on call number FAIL_AT (0 = never)
    local dir="$1" at="$2" real
    real="$(command -v jq)"
    : > "$dir/calls"; : > "$dir/args"
    cat > "$dir/bin/jq" <<SH
#!/bin/bash
# the counter is taken under a lock: the two jq of a pipeline start at the same moment
until mkdir "$dir/lock" 2>/dev/null; do :; done
if [[ -s "$dir/launch.log" ]]; then echo post >> "$dir/calls"; else echo pre >> "$dir/calls"; fi
n=\$(wc -l < "$dir/calls" | tr -d ' ')
printf '%s: %s\\n' "\$n" "\$(printf '%s ' "\$@" | head -c 300 | tr '\\n' ' ')" >> "$dir/args"
rmdir "$dir/lock"
if [[ "$at" != 0 && "\$n" == "$at" ]]; then exit 137; fi
exec "$real" "\$@"
SH
    chmod +x "$dir/bin/jq"
}

test_death_a_jq_that_dies_at_any_point_before_the_launch_launches_nothing() {
    # A jq killed under memory pressure can hit ANY read of the launch path. Whichever
    # call dies, the named row is not launched (a refusal, a stop or a failure instead).
    local dir dg n total out rc launched=""
    dir="$(_death_tmp "jqn-base")"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    _death_jq_counting "$dir" 0
    _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null >/dev/null 2>&1 || fail "the untouched run must launch"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "the baseline run must launch exactly one row: $(cat "$dir/launch.log")"
    total="$(grep -c '^pre' "$dir/calls")"
    (( total > 20 )) || fail "too few jq calls counted before the launch: $total"
    for (( n = 1; n <= total; n++ )); do
        dir="$(_death_tmp "jqn-$n")"
        _death_fixture "$dir"
        dg="$(_death_digest "$dir")"
        _death_jq_counting "$dir" "$n"
        rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        if [[ "$(_restore_spawn_count "$dir")" != 0 ]]; then launched+=" $n"; [[ -z "${DEATH_JQ_DIAG:-}" ]] || grep "^$n: " "$dir/args" >> "$DEATH_JQ_DIAG"; fi
    done
    [[ -z "$launched" ]] || fail "a jq that died at call(s)$launched still launched the row"
}

test_death_a_name_check_that_cannot_answer_does_not_mean_the_name_is_free() {
    # A has-session that times out or fails in an unknown way is "unknown", and unknown holds the name.
    local how dir dg out rc
    for how in hang "protocol version mismatch"; do
        dir="$(_death_tmp "namechk")"
        _death_fixture "$dir"
        dg="$(_death_digest "$dir")"
        rc=0; out="$(TMUX_FAKE_HAS_SESSION_ERROR="$how" CCTRL_TMUX_TIMEOUT_SECONDS=1 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a name check that said '$how' still launched: $out"
        [[ "$out" == *"could not tell whether the recorded tmux name is held"* ]] || fail "the reason for '$how' is missing: $out"
    done
    dir="$(_death_tmp "namechk-free")"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null >/dev/null 2>&1 || fail "a name tmux says does not exist must still launch"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "the free name was not launched"
}

test_death_an_unreadable_state_file_is_never_read_as_nothing() {
    local dir out rc=0 dg key
    dir="$(_death_tmp badstate)"
    _death_fixture "$dir"
    mkdir -p "$dir/data/restore"
    printf '{broken' > "$dir/data/restore/death-boot-aaaa-main-7-7.json"
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect other-state-unreadable 64 "$out" "$rc"
    assert_contains "$out" "--again"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "an unreadable state of another death was ignored"
    rm -f "$dir/data/restore/death-boot-aaaa-main-7-7.json"
    key="death-boot-aaaa-main-1000-$(jq '.servers[0].start_time' "$dir/data/snapshots/latest.json")"
    printf '{broken' > "$dir/data/restore/$key.json"
    rc=0; out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    [[ "$rc" != 0 ]] || fail "a list must not show rows as launchable over an unreadable state: $out"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    [[ "$rc" != 0 ]] || fail "an unreadable state of this death must stop the run: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched with an unreadable state"
}

_death_pty() { # dir line: list on a real terminal and type LINE at the pick prompt; prints the terminal output
    local dir="$1" line="$2"
    PTY_LINE="$line" SR_WRAP="python3 -I $ROOT/tests/pty_drive.py Numbers 30" _death_run "$dir" 2>&1
}

test_death_a_pick_on_a_terminal_takes_only_numbers_1_to_n() {
    local dir out rc bad
    # 2 is TMUX--homelab: the one valid pick launches exactly that row
    dir="$(_death_tmp pty-ok)"; _death_fixture "$dir"
    rc=0; out="$(_death_pty "$dir" 2)" || rc=$?
    (( rc == 0 )) || fail "a valid number must launch (rc=$rc): $out"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "one row expected: $(cat "$dir/launch.log")"
    grep -q "conv-bbb-222" "$dir/launch.log" || fail "wrong row: $(cat "$dir/launch.log")"
    # 0 used to select the LAST row; anything outside 1..N, and anything that is not a plain number, launches nothing
    for bad in 0 5 -1 00 "1 0" 1x "*" 99999999999999999999; do
        dir="$(_death_tmp pty-bad)"; rm -rf "$dir"; _death_fixture "$dir"
        rc=0; out="$(_death_pty "$dir" "$bad")" || rc=$?
        [[ "$rc" == 64 ]] || fail "typing '$bad' must be refused with 64, got $rc: $out"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "typing '$bad' launched: $(cat "$dir/launch.log")"
    done
    dir="$(_death_tmp pty-empty)"; _death_fixture "$dir"
    rc=0; out="$(_death_pty "$dir" "")" || rc=$?
    (( rc == 0 )) || fail "an empty answer must exit 0, got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "an empty answer launched"
}

# ---- closed, released and touched rows are never launched ----
_death_refused_state() { # state-name
    local state="$1" dir out rc=0
    dir="$(_death_tmp "state-$1")"
    _death_fixture "$dir"
    jq --arg st "$state" '.rows |= map(if .provider_task_id == "conv-bbb-222" then .lifecycle_state = $st else . end)' "$dir/catalogue.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/catalogue.json"
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect "state $state" 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$state row launched"
    echo "$dir"
}

test_death_closed_row_is_refused() { _death_refused_state closed >/dev/null; }
test_death_archived_row_is_refused() { _death_refused_state archived >/dev/null; }
test_death_released_row_is_refused() { _death_refused_state released >/dev/null; }

test_death_unlabelled_row_is_server_unknown() {
    local dir out rc=0
    dir="$(_death_tmp unlab)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222")) |= del(.tmux_server)'
    out="$(_death_run "$dir" </dev/null 2>&1)"
    grep -q "TMUX--homelab  \[refused: server unknown" <<< "$out" || fail "an unlabelled row must be listed as server unknown: $out"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect unlabelled 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "an unlabelled row launched"
}

test_death_not_live_in_the_snapshot_is_not_listed() {
    local dir out rc=0
    dir="$(_death_tmp notlive)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222")).live = false'
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect notlive 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a not-live row launched"
}

_death_touch_case() { # dir case: break the evidence of the touch check in one way (TMUX--homelab is Claude, TMUX--codexproj is Codex)
    local dir="$1" how="$2"
    case "$how" in
        transcript-missing) rm -f "$dir/claude-projects/p/conv-bbb-222.jsonl" ;;
        transcript-renamed) mv "$dir/claude-projects/p/conv-bbb-222.jsonl" "$dir/claude-projects/p/renamed.jsonl" ;;
        project-dir-unreadable) chmod 000 "$dir/claude-projects/p" ;;
        projects-root-unreadable) chmod 000 "$dir/claude-projects" ;;
        transcript-loop) rm -f "$dir/claude-projects/p/conv-bbb-222.jsonl"; ln -s conv-bbb-222.jsonl "$dir/claude-projects/p/conv-bbb-222.jsonl" ;;
        record-missing) rm -f "$dir/session-metadata/rec-TMUX--homelab.json" ;;
        record-invalid) printf '{"tmux_session":"TMUX--homelab", ' > "$dir/session-metadata/rec-TMUX--homelab.json" ;;
        record-copy-invalid) printf '{"provider_task_id":"conv-bbb-222", ' > "$dir/session-metadata/rec-copy.json" ;;
        record-named-invalid) printf 'x{' > "$dir/session-metadata/TMUX--homelab.json" ;;
        record-other-unreadable) printf '{}' > "$dir/session-metadata/rec-other.json"; chmod 000 "$dir/session-metadata/rec-other.json" ;;
        record-dir-unreadable) chmod 000 "$dir/session-metadata" ;;
        rollout-missing) rm -f "$dir"/codex-home/sessions/2026/08/05/rollout-*-conv-ccc-333.jsonl ;;
        rollout-compressed) mv "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl" "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl.zst" ;;
        codex-dir-unreadable) chmod 000 "$dir/codex-home/sessions/2026/08/05" ;;
        *) fail "unknown case $how" ;;
    esac
}

test_death_a_touch_check_that_cannot_read_its_evidence_refuses_the_row() {
    # Unknown is not untouched: a missing or unreadable record, transcript or rollout refuses the
    # row with a plain reason, and a normal untouched row still launches.
    local how dir out rc name
    for how in transcript-missing transcript-renamed project-dir-unreadable projects-root-unreadable transcript-loop record-missing record-invalid record-copy-invalid record-named-invalid record-other-unreadable record-dir-unreadable \
               rollout-missing rollout-compressed codex-dir-unreadable; do
        dir="$(_death_tmp "touchcase")"
        _death_fixture "$dir"
        name="TMUX--homelab"; if [[ "$how" == rollout-* || "$how" == codex-* ]]; then name="TMUX--codexproj"; fi
        _death_touch_case "$dir" "$how"
        rc=0; out="$(_death_pick "$dir" "$name")" || rc=$?
        chmod -R u+rwX "$dir" 2>/dev/null || true
        [[ "$rc" == 64 ]] || fail "$how: want exit 64, got $rc: $out"
        [[ "$out" == *"cannot tell whether it was used by hand"* ]] || fail "$how: the reason is not plain: $out"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: the row launched anyway"
    done
    for name in TMUX--homelab TMUX--codexproj; do
        dir="$(_death_tmp "touchok")"
        _death_fixture "$dir"
        rc=0; out="$(_death_pick "$dir" "$name")" || rc=$?
        [[ "$rc" == 0 ]] || fail "an untouched $name must launch, got $rc: $out"
        [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "an untouched $name did not launch"
    done
}

test_death_a_transcript_under_the_records_own_config_dir_is_read() {
    # The transcript lives under the config dir the launch record names: untouched launches,
    # touched is refused (it used to be invisible).
    local dir out rc how
    for how in untouched touched; do
        dir="$(_death_tmp "cfgdir")"
        _death_fixture "$dir"
        mkdir -p "$dir/cfg/projects/q"
        mv "$dir/claude-projects/p/conv-bbb-222.jsonl" "$dir/cfg/projects/q/conv-bbb-222.jsonl"
        jq --arg c "$dir/cfg" '. + {claude_config_dir:$c}' "$dir/session-metadata/rec-TMUX--homelab.json" > "$dir/x.json" \
            && cat "$dir/x.json" > "$dir/session-metadata/rec-TMUX--homelab.json" && rm -f "$dir/x.json"
        _death_touch_at "$dir/session-metadata/rec-TMUX--homelab.json" $(( $(date +%s) - 7200 ))
        [[ "$how" == untouched ]] || touch "$dir/cfg/projects/q/conv-bbb-222.jsonl"
        rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
        if [[ "$how" == untouched ]]; then
            [[ "$rc" == 0 && "$(_restore_spawn_count "$dir")" == 1 ]] || fail "an untouched row with a config-dir transcript must launch: rc $rc $out"
        else
            [[ "$rc" == 64 && "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a touched config-dir transcript must refuse: rc $rc $out"
            [[ "$out" == *"transcript changed"* ]] || fail "the reason must name the transcript: $out"
        fi
    done
}

test_death_touched_since_death_is_refused() {
    local dir out rc=0
    dir="$(_death_tmp touched)"
    _death_fixture "$dir"
    mkdir -p "$dir/claude-projects/p"
    : > "$dir/claude-projects/p/conv-bbb-222.jsonl"
    touch "$dir/claude-projects/p/conv-bbb-222.jsonl"
    out="$(_death_run "$dir" </dev/null 2>&1)" || rc=$?
    grep -q "TMUX--homelab.*touched since the server died" <<< "$out" || fail "touched row not marked: $out"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect touched 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a touched row launched"
    # a launch record changed after the death counts the same
    _death_fixture "$dir"
    jq -n '{tmux_session:"TMUX--cctrl",provider_task_id:"conv-aaa-111"}' > "$dir/session-metadata/task-x.json"
    rc=0; out="$(_death_pick "$dir" TMUX--cctrl)" || rc=$?
    _death_expect touched-record 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a row with a fresh launch record launched"
}

# ---- double launch and confirmation ----
test_death_launch_needs_exact_name_and_digest() {
    local dir out rc=0 dg
    dir="$(_death_tmp exact)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    out="$(_death_run "$dir" --only-exact TMUX--nope --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect no-match 64 "$out" "$rc"
    rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --only-exact TMUX--nope --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect one-bad-name 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "one bad name must refuse the whole launch"
    rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab </dev/null 2>&1)" || rc=$?
    _death_expect no-digest 78 "$out" "$rc"
    rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan 1-0000000000000000 </dev/null 2>&1)" || rc=$?
    _death_expect bad-digest 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched without a valid digest"
}

test_death_digest_older_than_an_hour_is_refused() {
    local dir out rc=0 dg
    dir="$(_death_tmp old)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    out="$(SR_NOW=$(( $(date +%s) + 3700 )) _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect old-digest 64 "$out" "$rc"
    assert_contains "$out" "older than 60 minutes"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched on an old digest"
}

test_death_digest_changes_when_the_list_changes() {
    local dir out rc=0 dg
    dir="$(_death_tmp chg)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    jq '.rows |= map(if .provider_task_id == "conv-aaa-111" then .lifecycle_state = "closed" else . end)' "$dir/catalogue.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/catalogue.json"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect changed 64 "$out" "$rc"
    assert_contains "$out" "changed"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched although the list changed"
}

test_death_a_name_that_matches_two_rows_is_refused() {
    # Two different conversations carry the same tmux name: naming it is ambiguous and refuses everything.
    local dir out rc=0
    dir="$(_death_tmp two)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222")).tmux_session = "TMUX--cctrl"'
    out="$(_death_pick "$dir" "TMUX--cctrl")" || rc=$?
    _death_expect two-rows 64 "$out" "$rc"
    assert_contains "$out" "more than one row"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "an ambiguous name launched a row"
}

test_death_second_launch_of_the_same_row_is_final() {
    local dir out rc=0
    dir="$(_death_tmp twice)"
    _death_fixture "$dir"
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect first 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "first launch missing"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect second 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "the same row launched twice for one death: $(cat "$dir/launch.log")"
}

test_death_an_interrupted_launch_is_never_retried() {
    local dir out rc=0 key
    dir="$(_death_tmp intr)"
    _death_fixture "$dir"
    out="$(_death_pick "$dir" TMUX--cctrl)" || rc=$?
    set -- "$dir"/data/restore/death-*.json; key="${1##*/}"
    # Pretend the run died after marking the row launching.
    jq '.rows["conv-bbb-222"] = {result:"launching",attempts:1} | del(.final)' "$dir/data/restore/$key" > "$dir/x.json" && mv "$dir/x.json" "$dir/data/restore/$key"
    : > "$dir/launch.log"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect interrupted 64 "$out" "$rc"
    assert_contains "$out" "check by hand"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "an interrupted launch was retried"
}

test_death_a_held_lock_exits_75() {
    local dir out rc=0 dg
    dir="$(_death_tmp lock)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    mkdir -p "$dir/data/restore/.restore.lock"
    date +%s > "$dir/data/restore/.restore.lock/created"; printf '%s\n' "$$" > "$dir/data/restore/.restore.lock/pid"
    printf '3600\n' > "$dir/data/restore/.restore.lock/max_age"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect lock 75 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched while another restore held the lock"
}

test_death_pinned_snapshot_change_is_refused() {
    local dir out rc=0 key
    dir="$(_death_tmp pin)"
    _death_fixture "$dir"
    out="$(_death_pick "$dir" TMUX--cctrl)" || rc=$?
    set -- "$dir"/data/restore/death-*.json; key="${1##*/}"
    jq '.source.sha256 = "0000"' "$dir/data/restore/$key" > "$dir/x.json" && mv "$dir/x.json" "$dir/data/restore/$key"
    : > "$dir/launch.log"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect pinned 64 "$out" "$rc"
    assert_contains "$out" "pinned"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched from a changed pinned snapshot"
}

test_death_inside_a_session_a_launch_needs_background() {
    local dir out rc=0 dg
    dir="$(_death_tmp bg)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    out="$(CCTRL_SESSION_NAME=TMUX--x _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect bg 64 "$out" "$rc"
    assert_contains "$out" "--background"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched inside a session without --background"
    : > "$dir/bg.log"
    rc=0; out="$(CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" CCTRL_SESSION_NAME=TMUX--x _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" --background </dev/null 2>&1)" || rc=$?
    _death_expect bg-ok 0 "$out" "$rc"
    grep -q -- "--after-server-death" "$dir/bg.log" || fail "the detached re-run was not recorded: $(cat "$dir/bg.log")"
    grep -q -- "--background" "$dir/bg.log" && fail "the detached re-run must not carry --background"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "the front process launched"
    return 0
}

# ---- memory safety ----
test_death_cap_is_the_smaller_of_20_and_the_rows_live_at_death() {
    local dir out rc=0
    dir="$(_death_tmp cap)"
    _death_fixture "$dir"
    out="$(CCTRL_RESTORE_MAX_ACTIVE=2 CCTRL_RESTORE_WAVE_SIZE=5 _death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect cap 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "one named row, one launch"
}

_death_live_elsewhere() { # dir n: n unrelated sessions are live now (on any server)
    local dir="$1" n="$2"
    jq --arg host "$_SR_HOST_ID" --argjson n "$n" '.rows += [range(1;($n+1)) | tostring | {provider:"claude", provider_task_id:("live-" + .), host_id:$host,
        origin:"cctrl", execution_runtime:"tmux", control_owner:"cctrl", lifecycle_state:"active", restore_strategy:"tmux",
        registered_by_cctrl:true, launched_by_cctrl:true, cwd:"/tmp", tmux_session:("TMUX--live" + .),
        action_capabilities:{tmux_attach:{supported:true}}}]' "$dir/catalogue.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/catalogue.json"
}

test_death_a_failure_before_any_launch_is_not_final() {
    # The fresh evidence cannot be read just before the launch (a gate wait removes it):
    # the row never started, so a later list shows it pickable and it launches.
    local dir out rc=0
    dir="$(_death_tmp prefail)"
    _death_fixture "$dir"
    cp "$dir/process.json" "$dir/process.bak"
    _restore_sleep_stub "$dir" "rm -f '$dir/process.json'"
    out="$(CCTRL_RESTORE_GATE_SAMPLE=1 _death_pick "$dir" TMUX--homelab)" || rc=$?
    [[ "$rc" != 0 ]] || fail "unreadable fresh evidence must not end in success: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched without fresh evidence"
    cp "$dir/process.bak" "$dir/process.json"; rm -f "$dir/bin/sleep"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect retry-after-prefail 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "a row that never started must stay pickable: $out"
}

test_death_a_launch_mark_that_cannot_be_written_stops_the_row() {
    local dir out rc=0
    dir="$(_death_tmp nomark)"
    _death_fixture "$dir"
    _restore_sleep_stub "$dir" "chmod 555 '$dir/data/restore'"
    out="$(CCTRL_RESTORE_GATE_SAMPLE=1 _death_pick "$dir" TMUX--homelab)" || rc=$?
    chmod 755 "$dir/data/restore"
    [[ "$rc" != 0 ]] || fail "a launch that cannot be recorded must not succeed: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched with no record that it started: $out"
}

test_death_a_reached_cap_stops_at_once_and_leaves_the_rows_pickable() {
    # 4 sessions were live at death, 4 unrelated ones are live now: the cap (4) is reached.
    # The run stops (exit 75, nothing waited for) and the lock is free again; it does not hold.
    local dir out rc=0 dg
    dir="$(_death_tmp capstop)"
    _death_fixture "$dir"
    _death_live_elsewhere "$dir" 4
    dg="$(_death_digest "$dir")"
    _restore_sleep_stub "$dir" "echo \"\$1\" >> '$dir/slept'"
    out="$(CCTRL_RESTORE_TIMEOUT=600 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect cap-stop 75 "$out" "$rc"
    assert_contains "$out" "live ceiling"
    assert_contains "$out" "Deferred (1): TMUX--homelab"
    assert_contains "$out" "list again with: cctrl session restore --after-server-death"
    [[ ! -e "$dir/slept" ]] || fail "a reached cap must stop, not wait: slept for $(tr '\n' ' ' < "$dir/slept")"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched over the cap"
    [[ ! -d "$dir/data/restore/.restore.lock" ]] || fail "the restore lock was left held"
    # the row never started, so it is still pickable once there is room
    jq 'del(.rows[] | select(.provider_task_id | startswith("live-")))' "$dir/catalogue.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/catalogue.json"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect cap-then-room 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "the deferred row must stay pickable"
}

test_death_gates_hold_on_an_unreadable_metric() {
    local dir out rc=0
    dir="$(_death_tmp gate)"
    _death_fixture "$dir"
    : > "$dir/load.empty"
    _restore_sleep_stub "$dir" 'exit 0'
    out="$(CCTRL_FAKE_LOAD1="" CCTRL_FAKE_LOAD1_FILE="$dir/load.empty" CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_pick "$dir" TMUX--homelab)" || rc=$?
    [[ "$rc" != 0 ]] || fail "an unreadable load must hold the launch: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched while a gate metric was unreadable"
}

test_death_high_load_holds_then_stops() {
    local dir out rc=0
    dir="$(_death_tmp load)"
    _death_fixture "$dir"
    _restore_sleep_stub "$dir" 'exit 0'
    out="$(CCTRL_FAKE_LOAD1=99 CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_pick "$dir" TMUX--homelab)" || rc=$?
    [[ "$rc" != 0 ]] || fail "a held gate must not report success: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched under high load"
}

test_death_crash_loop_needs_again_and_a_third_is_refused() {
    local dir out rc=0 now
    dir="$(_death_tmp loop)"
    _death_fixture "$dir"
    now="$(date +%s)"
    mkdir -p "$dir/data/restore"
    jq -n --argjson n "$now" '{key:"death-boot-aaaa-main-1-1",launched_at_epoch:($n-600),rows:{}}' > "$dir/data/restore/death-boot-aaaa-main-1-1.json"
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect loop-one 64 "$out" "$rc"
    assert_contains "$out" "--again"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched in a crash loop without --again"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --again)" || rc=$?
    _death_expect loop-again 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "--again must allow the launch"
    jq -n --argjson n "$now" '{key:"death-boot-aaaa-main-2-2",launched_at_epoch:($n-300),rows:{}}' > "$dir/data/restore/death-boot-aaaa-main-2-2.json"
    : > "$dir/launch.log"
    rc=0; out="$(_death_pick "$dir" TMUX--cctrl --again)" || rc=$?
    _death_expect loop-three 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a third restore in 6 hours launched"
}

test_death_a_new_server_change_mid_run_stops_the_launch() {
    local dir out rc=0 dg
    dir="$(_death_tmp again)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    # Selection sees pid 2000; the re-reads during the run see a newer server.
    jq -n --argjson ns "$(cat "$dir/new-start")" '[{label:"main",socket:"/x/main",pid:3000,start_time:($ns+50),instance_id:null,sessions:0}]' > "$dir/servers-later.json"
    _restore_sleep_stub "$dir" 'exit 0'
    out="$(CCTRL_FAKE_SERVER_IDENTITY_AFTER_FILE="$dir/servers-later.json" _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$rc" == 1 ]] || fail "a changed server must stop the run with exit 1, got $rc: $out"
    assert_contains "$out" "server-died-again"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched although the server changed"
}

_death_swap_run() { # dir swap_at: two named rows, the server is replaced from re-read number swap_at on; prints "rc launches reads"
    local dir="$1" at="$2" dg rc=0
    rm -rf "$dir/reads" "$dir/data/restore"; : > "$dir/launch.log"
    jq -n --argjson ns "$(cat "$dir/new-start")" --argjson p "${SWAP_PID:-3000}" --argjson d "${SWAP_START_DELTA:-50}" \
        '[{label:"main",socket:"/x/main",pid:$p,start_time:($ns+$d),instance_id:null,sessions:0}]' > "$dir/servers-later.json"
    dg="$(_death_digest "$dir")"
    CCTRL_RESTORE_WAVE_SIZE=1 CCTRL_FAKE_SERVER_IDENTITY_AFTER_FILE="$dir/servers-later.json" CCTRL_FAKE_SERVER_IDENTITY_SWAP_AT="$at" \
        CCTRL_FAKE_SERVER_IDENTITY_COUNT_FILE="$dir/reads" _death_run "$dir" --only-exact TMUX--cctrl --only-exact TMUX--homelab --plan "$dg" </dev/null >"$dir/swap.out" 2>&1 || rc=$?
    echo "$rc $(_restore_spawn_count "$dir") $(cat "$dir/reads" 2>/dev/null || echo 0)"
}

test_death_a_server_swapped_inside_a_wave_stops_the_next_launch() {
    # The server is replaced between two launches of one run. Whatever re-read first sees the new
    # server, no row starts after it: the first row may already be out (its check came first), the
    # second never is. Each of the two checks (per row, and at the gate) must hold its own read.
    local dir r rc n reads at
    dir="$(_death_tmp swapwave)"
    _death_fixture "$dir"
    _restore_sleep_stub "$dir" 'exit 0'
    r="$(_death_swap_run "$dir" 99)"; read -r rc n reads <<< "$r"
    [[ "$rc" == 0 && "$n" == 2 ]] || fail "baseline (no swap) must launch both rows: $r"
    (( reads >= 4 )) || fail "two rows need at least two server re-reads each (gate and row): $reads"
    for (( at = 1; at <= reads; at++ )); do
        dir="$(_death_tmp swapwave)"; _death_fixture "$dir"; _restore_sleep_stub "$dir" 'exit 0'
        r="$(_death_swap_run "$dir" "$at")"; read -r rc n _ <<< "$r"
        # a launch happens only after a same-server read of its own: row k needs reads 2k-1 and 2k clean
        local want=$(( (at - 1) / 2 )); (( want <= 2 )) || want=2
        [[ "$n" == "$want" ]] || fail "swap at re-read $at: want $want launched, got $n (rc $rc): $(cat "$dir/swap.out")"
        [[ "$rc" == 1 ]] || fail "swap at re-read $at: want rc 1, got $rc: $(cat "$dir/swap.out")"
    done
}

test_death_a_reused_pid_with_another_start_is_another_server() {
    # A server that reuses the pid but started at another time is another server: swapped inside a
    # wave it stops the run, and in place of the dead one it still counts as a replacement.
    local dir r rc n
    dir="$(_death_tmp pidreuse)"
    _death_fixture "$dir"
    _restore_sleep_stub "$dir" 'exit 0'
    r="$(SWAP_PID=2000 SWAP_START_DELTA=50 _death_swap_run "$dir" 1)"; read -r rc n _ <<< "$r"
    [[ "$rc" == 1 && "$n" == 0 ]] || fail "same pid, other start, from the first re-read: want rc 1 and no launch, got $r"
    dir="$(_death_tmp pidreuse2)"; _death_fixture "$dir"
    jq -n --argjson ns "$(cat "$dir/new-start")" '[{label:"main",socket:"/x/main",pid:1000,start_time:$ns,instance_id:null,sessions:0}]' > "$dir/servers-now.json"
    local out; out="$(_death_run "$dir" --json </dev/null 2>&1)" || true
    [[ "$(jq -r '.rows | length' <<< "$out" 2>/dev/null)" -ge 1 ]] || fail "a new server that reuses the dead pid (another start) must list its rows: $out"
}

test_death_a_list_is_bound_to_the_server_it_was_made_under() {
    # The same start time, another pid: still another server, the list's digest no longer fits.
    local dir dg rc=0 out
    dir="$(_death_tmp digestpid)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    jq '.[0].pid = 2001' "$dir/servers-now.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/servers-now.json"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$rc" == 64 ]] || fail "a list made under another server pid must be refused, got rc $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched under another server"
}

_death_shim() { # dir name pattern body: a command that replaces NAME when an argument contains PATTERN (BODY runs then), else runs the real one
    local dir="$1" name="$2" pat="$3" body="$4" real
    real="$(command -v "$name")"
    cat > "$dir/bin/$name" <<SH
#!/bin/bash
for a in "\$@"; do
    case "\$a" in *$pat*) $body ;; esac
done
exec "$real" "\$@"
SH
    chmod +x "$dir/bin/$name"
}

test_death_a_prepared_file_that_is_not_what_it_should_be_launches_nothing() {
    # The three files the run builds before it launches (the filtered plan, the move that installs it,
    # the list of known ids) each stop the run when they come out wrong, even when no tool errors.
    local how dir dg rc out
    for how in check-not-two-lines plan-not-rows plan-not-moved known-ids-not-list; do
        dir="$(_death_tmp "prep-$how")"
        _death_fixture "$dir"
        dg="$(_death_digest "$dir")"
        case "$how" in
            check-not-two-lines) _death_shim "$dir" jq "'\"M:\" + '" 'exit 0' ;;
            plan-not-rows) _death_shim "$dir" jq "'not picked'" 'exit 0' ;;
            plan-not-moved) _death_shim "$dir" mv 'plan2.json' 'exit 1' ;;
            known-ids-not-list) _death_shim "$dir" jq 'shadowed_task_ids' 'echo "{}"; exit 0' ;;
        esac
        rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        [[ "$rc" == 1 ]] || fail "$how: want exit 1, got $rc: $out"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: the row launched anyway"
        case "$how" in
            check-not-two-lines) assert_contains "$out" "could not check the picked names against the plan" ;;
            plan-not-rows|plan-not-moved) assert_contains "$out" "could not mark the sessions that were not picked" ;;
            known-ids-not-list) assert_contains "$out" "could not read the known session ids" ;;
        esac
    done
}

test_death_a_codex_rollout_is_found_in_the_archive_and_the_newest_one_counts() {
    # An archived rollout counts, and so does the newest of several rollouts of one thread.
    local how dir out ns old
    for how in archived newest-of-several; do
        dir="$(_death_tmp "codexev-$how")"
        _death_fixture "$dir"
        ns="$(cat "$dir/new-start")"
        old="$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl"
        if [[ "$how" == archived ]]; then
            rm -f "$old"; mkdir -p "$dir/codex-home/archived_sessions"
            : > "$dir/codex-home/archived_sessions/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl"
            _death_touch_at "$dir/codex-home/archived_sessions/rollout-2026-08-05T11-00-00-conv-ccc-333.jsonl" $(( ns + 30 ))
        else
            mkdir -p "$dir/codex-home/sessions/2026/08/06"
            : > "$dir/codex-home/sessions/2026/08/06/rollout-2026-08-06T11-00-00-conv-ccc-333.jsonl"
            _death_touch_at "$dir/codex-home/sessions/2026/08/06/rollout-2026-08-06T11-00-00-conv-ccc-333.jsonl" $(( ns + 30 ))
        fi
        out="$(_death_run "$dir" </dev/null 2>&1)" || true
        grep "TMUX--codexproj" <<< "$out" | grep -q "its Codex rollout changed" || fail "$how: a rollout changed after the death must make the row touched: $out"
    done
}

test_death_the_gap_limits_are_inclusive() {
    # Exactly 15 minutes needs no --accept-gap; exactly 24 hours is allowed with one.
    local dir out rc how mins flag
    for how in "15:" "1440:--accept-gap 1440"; do
        mins="${how%%:*}"; flag="${how#*:}"
        dir="$(_death_tmp "gapedge-$mins")"
        _death_fixture "$dir"
        _death_set_snapshot "$dir" ".servers[0].start_time = $(( $(date +%s) - 400000 )) | .generated_at = \"$(date -u -r $(( $(cat "$dir/new-start") - mins * 60 )) +%Y-%m-%dT%H:%M:%SZ)\""
        rc=0; out="$(_death_pick "$dir" TMUX--homelab $flag)" || rc=$?
        [[ "$rc" == 0 && "$(_restore_spawn_count "$dir")" == 1 ]] || fail "a gap of exactly $mins minutes must launch ($flag): rc $rc: $out"
    done
}

test_death_the_crash_loop_window_is_six_hours() {
    # Restores 2 hours ago count: one needs --again, a second makes a third refused.
    local dir out rc=0 now
    dir="$(_death_tmp loopwin)"
    _death_fixture "$dir"
    now="$(date +%s)"
    mkdir -p "$dir/data/restore"
    jq -n --argjson n "$now" '{key:"death-boot-aaaa-main-1-1",launched_at_epoch:($n-7200),rows:{}}' > "$dir/data/restore/death-boot-aaaa-main-1-1.json"
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect loopwin-one 64 "$out" "$rc"
    assert_contains "$out" "--again"
    jq -n --argjson n "$now" '{key:"death-boot-aaaa-main-2-2",launched_at_epoch:($n-5400),rows:{}}' > "$dir/data/restore/death-boot-aaaa-main-2-2.json"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab --again)" || rc=$?
    _death_expect loopwin-two 64 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "two restores 2 hours ago must refuse a third"
}

test_death_a_touch_check_that_crashes_at_the_launch_launches_nothing() {
    # The list said launchable; at the launch the touch check itself fails: not launched.
    local dir out rc=0 dg
    dir="$(_death_tmp touchcrash)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    _death_shim "$dir" python3 'death-touched' 'exit 1'
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched although the touch check failed: $out"
    assert_contains "$out" "touch check failed"
}

test_death_a_restore_directory_that_cannot_be_prepared_launches_nothing() {
    local dir out rc=0 dg
    dir="$(_death_tmp dirinit)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    mkdir -p "$dir/data/restore"; rm -rf "$dir/data/restore/runs"; : > "$dir/data/restore/runs"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$rc" == 1 && "$(_restore_spawn_count "$dir")" == 0 ]] || fail "want rc 1 and no launch, got $rc: $out"
    assert_contains "$out" "restore directory cannot be"
}

test_death_a_stop_inside_a_wave_ends_the_wave_at_once() {
    # Three rows in one wave; the server is replaced before the second. The third row is not even
    # looked at: it is deferred, and nothing else reads the server again.
    local dir dg rc=0 out
    dir="$(_death_tmp wavebreak)"
    _death_fixture "$dir"
    _restore_sleep_stub "$dir" 'exit 0'
    jq -n --argjson ns "$(cat "$dir/new-start")" '[{label:"main",socket:"/x/main",pid:3000,start_time:($ns+50),instance_id:null,sessions:0}]' > "$dir/servers-later.json"
    dg="$(_death_digest "$dir")"
    out="$(CCTRL_RESTORE_WAVE_SIZE=3 CCTRL_FAKE_SERVER_IDENTITY_AFTER_FILE="$dir/servers-later.json" CCTRL_FAKE_SERVER_IDENTITY_SWAP_AT=3 \
        CCTRL_FAKE_SERVER_IDENTITY_COUNT_FILE="$dir/reads" _death_run "$dir" --only-exact TMUX--cctrl --only-exact TMUX--homelab --only-exact TMUX--codexproj --plan "$dg" </dev/null 2>&1)" || rc=$?
    [[ "$rc" == 1 && "$(_restore_spawn_count "$dir")" == 1 ]] || fail "want rc 1 and one launch, got rc $rc: $out"
    assert_contains "$out" "Deferred (1): TMUX--codexproj"
    [[ "$(cat "$dir/reads")" == 3 ]] || fail "the wave went on after the stop: $(cat "$dir/reads") server re-reads, want 3"
}

test_death_a_killed_read_of_the_pin_never_launches_from_a_changed_snapshot() {
    # The state file pins another snapshot. Whichever jq call of the run is killed, the named row
    # is not launched and the pin stays. (The sweep above has no state file, so no pin.)
    local dir dg n total rc out launched="" key
    _death_pinned_elsewhere() { # sets dir, key: a death with one launch whose pin is then another sha
        dir="$(_death_tmp "pinsweep")"
        _death_fixture "$dir"
        _death_pick "$dir" TMUX--cctrl >/dev/null || fail "the first launch failed"
        set -- "$dir"/data/restore/death-*.json; key="$1"
        jq -r '.source.sha256' "$key" > "$dir/true-sha"
        jq '.source.sha256 = "0000"' "$key" > "$dir/x.json" && mv "$dir/x.json" "$key"
        dg="$(_death_digest "$dir")"
        : > "$dir/launch.log"
    }
    _death_pinned_elsewhere
    _death_jq_counting "$dir" 0
    rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect pin-baseline 64 "$out" "$rc"
    total="$(grep -c '^pre' "$dir/calls")"
    (( total > 8 )) || fail "too few jq calls counted: $total"
    for (( n = 1; n <= total; n++ )); do
        _death_pinned_elsewhere
        _death_jq_counting "$dir" "$n"
        rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || launched+=" $n"
        rm -f "$dir/bin/jq"
        [[ "$(jq -r '.source.sha256' "$key")" == 0000 ]] || fail "call $n killed: the pin was replaced"
    done
    [[ -z "$launched" ]] || fail "a jq killed at call(s)$launched launched from a changed pinned snapshot"
    # the write checks the pin once more: a first read that came back wrong still changes nothing
    _death_pinned_elsewhere
    _death_shim "$dir" jq "'source.sha256 | select'" "cat '$dir/true-sha'; exit 0"
    rc=0; out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    rm -f "$dir/bin/jq"
    _death_expect pin-second-check 1 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 && "$(jq -r '.source.sha256' "$key")" == 0000 ]] || fail "the write did not check the pin: $out"
}

test_death_a_check_that_could_not_answer_is_not_final() {
    # A name check that hangs, a touch check that crashes, evidence that is unclear at the launch: the
    # row is refused this time and stays pickable. A definite answer (the name is held) is final.
    local how dir dg out rc
    for how in name touch evidence; do
        dir="$(_death_tmp "notfinal-$how")"
        _death_fixture "$dir"
        jq '.processes = [{pid:4242, ppid:1, started:"Mon Nov 30 08:00:00 2026", command:"/usr/bin/something", cwd:"/tmp"}]' "$dir/process.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/process.json"
        dg="$(_death_digest "$dir")"
        rc=0
        case "$how" in
            name) out="$(TMUX_FAKE_HAS_SESSION_ERROR=hang CCTRL_TMUX_TIMEOUT_SECONDS=1 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$? ;;
            touch) _death_shim "$dir" python3 'death-touched' 'exit 1'
                out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
                rm -f "$dir/bin/python3" ;;
            evidence) mkdir -p "$dir/claude-sessions"
                _restore_sleep_stub "$dir" "printf '{broken' > '$dir/claude-sessions/4242.json'"
                out="$(CCTRL_RESTORE_GATE_SAMPLE=1 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
                rm -f "$dir/bin/sleep" "$dir/claude-sessions/4242.json" ;;
        esac
        _death_expect "unanswered $how" 75 "$out" "$rc"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: launched on an unanswered check: $out"
        rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
        _death_expect "fresh list after $how" 0 "$out" "$rc"
        [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "$how: the row must stay pickable: $out"
    done
    dir="$(_death_tmp notfinal-held)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    rc=0; out="$(TMUX_FAKE_SESSIONS=TMUX--homelab _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect held 75 "$out" "$rc"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect "held is final" 64 "$out" "$rc"
    assert_contains "$out" "final"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a definite refusal was reopened"
}

test_death_a_gate_number_that_cannot_be_read_or_compared_holds() {
    local how dir dg out rc
    for how in awk-killed first-compressed sleep-killed memory swap; do
        if [[ "$how" == memory || "$how" == swap ]] && [[ "$(uname -s)" != Darwin ]]; then continue; fi
        dir="$(_death_tmp "gateread-$how")"
        _death_fixture "$dir"
        dg="$(_death_digest "$dir")"
        _restore_sleep_stub "$dir" 'exit 0'
        rc=0
        case "$how" in
            awk-killed) _death_shim "$dir" awk "'greater'" 'exit 137'
                out="$(CCTRL_FAKE_LOAD1=99 CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$? ;;
            first-compressed) : > "$dir/comp"
                _restore_sleep_stub "$dir" "echo 1 > '$dir/comp'"
                out="$(CCTRL_FAKE_COMPRESSED_PCT="" CCTRL_FAKE_COMPRESSED_PCT_FILE="$dir/comp" CCTRL_RESTORE_GATE_SAMPLE=1 CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$? ;;
            sleep-killed) _restore_sleep_stub "$dir" 'exit 137'
                out="$(CCTRL_RESTORE_GATE_SAMPLE=1 CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$? ;;
            memory) printf '#!/bin/bash\nexit 137\n' > "$dir/bin/memory_pressure"; cp "$dir/bin/memory_pressure" "$dir/bin/vm_stat"; chmod +x "$dir/bin/memory_pressure" "$dir/bin/vm_stat"
                out="$(CCTRL_FAKE_MEM_FREE_PCT="" CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$? ;;
            swap) _death_shim "$dir" sysctl 'vm.swapusage' 'exit 137'
                out="$(CCTRL_FAKE_SWAP_MB="" CCTRL_RESTORE_DEATH_HOLD_MAX=0 CCTRL_RESTORE_TIMEOUT=5 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$? ;;
        esac
        [[ "$rc" != 0 ]] || fail "$how: an unanswered gate must not end in success: $out"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: launched past a gate that did not answer: $out"
    done
}

test_death_a_live_session_file_that_cannot_be_read_holds() {
    # A live pid whose session file is unreadable may run the row's conversation; so may anything in a
    # directory that cannot be listed. The boot and plain restore keep ignoring both.
    local how dir out rc
    for how in file directory; do
        dir="$(_death_tmp "sessfile-$how")"
        _death_fixture "$dir"
        mkdir -p "$dir/claude-sessions"
        jq '.processes = [{pid:4242, ppid:1, started:"Mon Nov 30 08:00:00 2026", command:"/usr/bin/something", cwd:"/tmp"}]' "$dir/process.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/process.json"
        if [[ "$how" == file ]]; then printf '{broken' > "$dir/claude-sessions/4242.json"; else chmod 000 "$dir/claude-sessions"; fi
        rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
        chmod 755 "$dir/claude-sessions"
        [[ "$rc" != 0 ]] || fail "$how: want a refusal: $out"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: launched although a live session could not be read"
        rm -f "$dir/claude-sessions/4242.json"
        rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
        _death_expect "readable again ($how)" 0 "$out" "$rc"
    done
    dir="$(_death_tmp sessfile-plain)"
    _restore_fixture "$dir"
    mkdir -p "$dir/claude-sessions"
    jq '.processes = [{pid:4242, ppid:1, started:"Mon Nov 30 08:00:00 2026", command:"/usr/bin/something", cwd:"/tmp"}]' "$dir/process.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/process.json"
    printf '{broken' > "$dir/claude-sessions/4242.json"
    rc=0; out="$(_restore_run "$dir" --yes --quiet </dev/null 2>&1)" || rc=$?
    [[ "$rc" == 0 && "$(_restore_spawn_count "$dir")" == 4 ]] || fail "plain restore must be unchanged: rc $rc: $out"
}

test_death_a_corrupt_record_of_another_session_refuses_nothing() {
    local dir out rc=0
    dir="$(_death_tmp otherrec)"
    _death_fixture "$dir"
    printf 'not json{' > "$dir/session-metadata/rec-other.json"
    printf '{"tmux_session":"TMUX--homelab--2", ' > "$dir/session-metadata/rec-longer-name.json"
    : > "$dir/session-metadata/rec-empty.json"
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect other-record 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "another session's corrupt record refused the row: $out"
}

test_death_a_killed_read_of_the_lock_never_takes_a_live_lock() {
    local dir dg out rc=0 gone
    dir="$(_death_tmp lockread)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    mkdir -p "$dir/data/restore/.restore.lock"
    echo $(( $(date +%s) - 60 )) > "$dir/data/restore/.restore.lock/created"; printf '%s\n' "$$" > "$dir/data/restore/.restore.lock/pid"
    printf '3600\n' > "$dir/data/restore/.restore.lock/max_age"; printf 'boot-aaaa\n' > "$dir/data/restore/.restore.lock/boot_id"
    # Only the read of the holder's pid is killed. The age then comes from the lock's own
    # `created` file (60 s, past the 5 s grace of a lock with no readable holder), so the
    # lock LOOKS stale and only the strict re-read of the pid keeps it. Killing every read
    # of the lock would end as "busy" through the fresh directory time, with or without it.
    _death_shim "$dir" cat "'.restore.lock/pid'" 'exit 137'
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect lock-read 75 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "took the lock of a live run"
    # a lock whose holder really is gone is still taken over
    rm -f "$dir/bin/cat"
    gone="$(bash -c 'echo $$')"; printf '%s\n' "$gone" > "$dir/data/restore/.restore.lock/pid"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect lock-dead 0 "$out" "$rc"
}

_death_add_twin() { # dir how: a second conversation (conv-zzz-999) under the name TMUX--homelab that the list does not show
    local dir="$1" how="$2"
    _death_set_snapshot "$dir" '.tasks += [.tasks[] | select(.provider_task_id == "conv-bbb-222") | .provider_task_id = "conv-zzz-999" | .resume_identity = "conv-zzz-999"]'
    case "$how" in
        not-live) _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-zzz-999")).live = false' ;;
        other-server) _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-zzz-999")).tmux_server = "second"' ;;
    esac
    jq '.rows += [.rows[] | select(.provider_task_id == "conv-bbb-222") | .provider_task_id = "conv-zzz-999" | .task_key = (.task_key | sub("conv-bbb-222"; "conv-zzz-999"))]' \
        "$dir/catalogue.json" > "$dir/x.json" && mv "$dir/x.json" "$dir/catalogue.json"
    : > "$dir/claude-projects/p/conv-zzz-999.jsonl"
    _death_touch_at "$dir/claude-projects/p/conv-zzz-999.jsonl" $(( $(date +%s) - 7200 ))
}

test_death_a_name_two_conversations_carry_never_launches_the_unlisted_one() {
    # The list shows one conversation under TMUX--homelab; the snapshot holds a second one under
    # the same name (not live, or on another server). Naming the listed one must not start both.
    local how dir out rc
    for how in not-live other-server; do
        dir="$(_death_tmp "twin")"
        _death_fixture "$dir"
        _death_add_twin "$dir" "$how"
        rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
        _death_expect "$how" 64 "$out" "$rc"
        assert_contains "$out" "more than one conversation carries the name"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: a conversation launched although its name is ambiguous: $(cat "$dir/launch.log")"
        ! grep -q "conv-zzz-999" "$dir/launch.log" 2>/dev/null || fail "$how: the unlisted conversation launched"
    done
}

test_death_a_refused_ambiguous_name_refuses_in_front_and_writes_no_state() {
    # --background must refuse up front (exit 64, nothing detached), and a refused run must not
    # leave a restore state behind: that state would count as "another restore started".
    local how dir out rc dg
    for how in foreground background; do
        dir="$(_death_tmp "twinstate")"
        _death_fixture "$dir"
        _death_add_twin "$dir" not-live
        dg="$(_death_digest "$dir")"
        : > "$dir/bg.log"
        rc=0
        if [[ "$how" == background ]]; then
            out="$(CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" CCTRL_SESSION_NAME=TMUX--x _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" --background </dev/null 2>&1)" || rc=$?
        else
            out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        fi
        _death_expect "$how" 64 "$out" "$rc"
        assert_contains "$out" "more than one conversation carries the name"
        [[ ! -s "$dir/bg.log" ]] || fail "$how: a refused request was detached anyway: $(cat "$dir/bg.log")"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: a conversation launched"
        ! ls "$dir"/data/restore/death-*.json >/dev/null 2>&1 || fail "$how: a refused run wrote a restore state: $(ls "$dir"/data/restore)"
    done
}

test_death_a_pick_that_matches_no_restorable_plan_row_by_name_and_id_refuses() {
    # The listed row TMUX--homelab (conversation conv-bbb-222) has no restorable plan row of its own;
    # another row with the same id is restorable under a different name, and a different conversation
    # (conv-zzz-999) is restorable under the listed name. Only the id match keeps the wrong one from
    # starting, and a run that starts nothing must say so instead of "restored=0" with exit 0.
    local dir out rc=0
    dir="$(_death_tmp "idmatch")"
    _death_fixture "$dir"
    _death_add_twin "$dir" not-live
    _death_set_snapshot "$dir" '.tasks += [.tasks[] | select(.provider_task_id == "conv-bbb-222" and .live == true) | .tmux_session = "TMUX--homelab-old" | .live = false]'
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222" and .live == true)).cwd = "relative/dir"'
    out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect idmatch 64 "$out" "$rc"
    assert_contains "$out" "matches no row that can be restored from the plan"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "a conversation launched that is not the listed one: $(cat "$dir/launch.log")"
    ! grep -q "conv-zzz-999" "$dir/launch.log" 2>/dev/null || fail "the unlisted conversation launched"
}

test_death_a_launch_that_could_not_be_logged_stays_pickable() {
    # The mark "launching" is written before the launch line. When that line cannot be written
    # nothing starts, so the row must not stay "outcome unknown": a later list shows it again.
    local dir dg out rc=0 real
    dir="$(_death_tmp logfail)"
    _death_fixture "$dir"
    dg="$(_death_digest "$dir")"
    real="$(command -v jq)"
    cat > "$dir/bin/jq" <<SH
#!/bin/bash
for a in "\$@"; do
    [ "\$a" = launch ] && exit 137
done
exec "$real" "\$@"
SH
    chmod +x "$dir/bin/jq"
    out="$(_death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    (( rc != 0 )) || fail "a launch that could not be logged must not exit 0: $out"
    assert_contains "$out" "the launch could not be logged"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "launched although the launch line could not be written"
    rm -f "$dir/bin/jq"
    out="$(_death_run "$dir" --json </dev/null 2>&1)" || true
    [[ "$(jq -r '.rows[] | select(.tmux_session == "TMUX--homelab") | .status' <<< "$out")" == launchable ]] \
        || fail "the row is not pickable again after a launch that never started: $out"
    rc=0; out="$(_death_pick "$dir" TMUX--homelab)" || rc=$?
    _death_expect log-retry 0 "$out" "$rc"
    [[ "$(_restore_spawn_count "$dir")" == 1 ]] || fail "the retry must launch exactly once: $(cat "$dir/launch.log")"
}

test_death_the_fleet_manager_is_not_launched_when_the_live_count_is_unreadable() {
    local dir out rc=0 dg
    dir="$(_death_tmp fmlive)"
    _death_fixture "$dir"
    _death_set_snapshot "$dir" '(.tasks[] | select(.provider_task_id == "conv-bbb-222") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}'
    dg="$(_death_digest "$dir")"
    _restore_sleep_stub "$dir" "rm -f '$dir/catalogue.json'"
    out="$(CCTRL_RESTORE_GATE_SAMPLE=1 _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
    _death_expect fm-live 1 "$out" "$rc"
    assert_contains "$out" "the live session count could not be read"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "the fleet manager launched with an unreadable live count"
}

test_death_the_touch_check_reads_every_place_a_session_may_have_written() {
    # A relative config dir, a projects directory that cannot be listed or entered next to a readable
    # older transcript, and the newest of two copies of one transcript.
    local how dir out rc want
    for how in config-relative config-projects-unreadable sibling-unreadable newest-copy rollout-also-compressed; do
        dir="$(_death_tmp "touchplaces")"
        _death_fixture "$dir"
        local name=TMUX--homelab rec="$dir/session-metadata/rec-TMUX--homelab.json" cfg=""
        want="cannot tell whether it was used by hand"
        case "$how" in
            config-relative) cfg="rel/cfg" ;;
            config-projects-unreadable) cfg="$dir/cfg"; mkdir -p "$dir/cfg/projects"; chmod 000 "$dir/cfg/projects" ;;
            sibling-unreadable) mkdir -p "$dir/claude-projects/z"; chmod 000 "$dir/claude-projects/z" ;;
            newest-copy) mkdir -p "$dir/claude-projects/a"; : > "$dir/claude-projects/a/conv-bbb-222.jsonl"; want="transcript changed" ;;
            rollout-also-compressed) name="TMUX--codexproj"; : > "$dir/codex-home/sessions/2026/08/05/rollout-2026-08-05T12-00-00-conv-ccc-333.jsonl.zst" ;;
        esac
        if [[ -n "$cfg" ]]; then
            jq --arg c "$cfg" '. + {claude_config_dir:$c}' "$rec" > "$dir/x.json" && cat "$dir/x.json" > "$rec" && rm -f "$dir/x.json"
            _death_touch_at "$rec" $(( $(date +%s) - 7200 ))
        fi
        rc=0; out="$(_death_pick "$dir" "$name")" || rc=$?
        chmod -R u+rwX "$dir" 2>/dev/null || true
        _death_expect "$how" 64 "$out" "$rc"
        assert_contains "$out" "$want"
        [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "$how: the row launched anyway"
    done
}

test_death_a_list_that_is_not_the_pinned_one_never_replaces_an_earlier_copy() {
    local bin sdir pdir meta snapdir ev
    _death_snap_fixture so
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 1 failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" "$ev/s2.json" || fail "blip capture failed"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s1.json" || fail "capture 3 failed"
    cp "$snapdir"/deaths/*.json "$ev/early-copy.json"
    mkdir -p "$ev/data/restore"
    jq -n '{key:"x",rows:{},source:{sha256:"0000"}}' > "$ev/data/restore/death-$(basename "$(ls "$snapdir"/deaths/*.json)")"
    sleep 1
    _death_snap_env "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" "$ev/s2.json" || fail "capture after the death failed"
    cmp -s "$snapdir"/deaths/*.json "$ev/early-copy.json" || fail "a list that is not the pinned one replaced the copy"
}

test_restore_host_prefix_does_not_break_host_check() {
    # A host with CCTRL_HOST_PREFIX set has `hostname -s` != prefix. The check
    # compares the durable host id, so a same-host snapshot restores.
    local dir="$TMPDIR/restore-prefix"
    _restore_fixture "$dir"
    local out rc=0
    out="$(CCTRL_HOST_PREFIX=ms _restore_run "$dir" --yes --dry-run --json 2>&1)" || rc=$?
    (( rc == 0 )) || fail "prefixed host refused its own snapshot (rc=$rc): $out"
    assert_not_contains "$out" "host mismatch"
    out="$(_restore_run "$dir" --yes --dry-run --json 2>&1)" || fail "unprefixed host refused its own snapshot: $out"
    # The recorded hostname is a display label: a different label with the same host id still restores.
    jq '.hostname = "ms"' "$dir/snapshots/latest.json" > "$dir/snapshots/x.json" && mv "$dir/snapshots/x.json" "$dir/snapshots/latest.json"
    out="$(CCTRL_HOST_PREFIX=ms _restore_run "$dir" --yes --dry-run --json 2>&1)" || fail "label-only difference refused: $out"
}

test_restore_different_host_id_refused_with_clear_message() {
    local dir="$TMPDIR/restore-otherhost"
    _restore_fixture "$dir"
    jq '.host_id = "ffffffffffffffffffffffffffffffff" | .hostname = "other-box"' "$dir/snapshots/latest.json" > "$dir/snapshots/x.json" \
        && mv "$dir/snapshots/x.json" "$dir/snapshots/latest.json"
    local out rc=0
    out="$(CCTRL_HOST_PREFIX=ms _restore_run "$dir" --yes --dry-run 2>&1)" || rc=$?
    (( rc == 64 )) || fail "different host id must exit 64, got $rc: $out"
    assert_contains "$out" "other-box"
    assert_contains "$out" "test-host"
    assert_contains "$out" "--force-host"
    rc=0
    out="$(_restore_run "$dir" --yes --dry-run --json 2>&1)" || rc=$?
    (( rc == 64 )) || fail "json mismatch must exit 64, got $rc"
    jq -e '.ok == false and .snapshot_hostname == "other-box"' <<< "$out" >/dev/null || fail "json mismatch body: $out"
    _restore_run "$dir" --yes --dry-run --force-host >/dev/null 2>&1 || fail "--force-host must override the host check"
}
