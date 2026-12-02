# shellcheck shell=bash

# ── Plan 058: provider-neutral task records ──────────────────────────

test_task_record_host_id_is_stable_exclusive_and_private() {
    local root="$TMPDIR/task-host-id" host_file="$TMPDIR/task-host-id/host-id" outputs="$TMPDIR/task-host-id/outputs"
    rm -rf "$root"; mkdir -p "$root" "$outputs"
    local -a pids=()
    local i pid
    for i in 1 2 3 4 5 6 7 8; do
        (CCTRL_DATA_DIR="$root" CCTRL_HOST_ID_FILE="$host_file" cctrl_source_eval '_cctrl_host_id' > "$outputs/$i") &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "$pid" || fail "concurrent host-id creator failed"
    done
    [[ "$(cat "$outputs"/* | sort -u | wc -l | tr -d ' ')" == "1" ]] || fail "host-id creators did not converge on one winner"
    [[ "$(cat "$outputs/1")" =~ ^[0-9a-f]{32}$ ]] || fail "host id has wrong format"
    local mode
    mode="$(stat -f %Lp "$host_file" 2>/dev/null || stat -c %a "$host_file")"
    [[ "$mode" == "600" ]] || fail "host-id mode is $mode, expected 600"

    local bad="$TMPDIR/task-host-id-bad"
    printf 'malformed\n' > "$bad"
    if CCTRL_HOST_ID_FILE="$bad" cctrl_source_eval '_cctrl_host_id' >/dev/null 2>&1; then
        fail "malformed host id was accepted"
    fi
    rm -f "$bad"; ln -s "$host_file" "$bad"
    if CCTRL_HOST_ID_FILE="$bad" cctrl_source_eval '_cctrl_host_id' >/dev/null 2>&1; then
        fail "symlink host-id file was accepted"
    fi
    echo "ok: durable host id has exclusive winner semantics, stable value, mode 0600, and rejects malformed/symlink inputs"
}

test_task_record_schema_v2_and_provisional_promotion() {
    local root="$TMPDIR/task-v2" meta="$TMPDIR/task-v2/meta" data="$TMPDIR/task-v2/data"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--task-v2" "/same/cwd" directory "/same/cwd" "same title" "purpose" "prompt" "cmd" "" codex "" ""'
    local provisional record canonical
    provisional="$(session_record_path "TMUX--task-v2" "$meta")"
    [[ "${provisional##*/}" == launch-*.json ]] || fail "fresh launch was not provisional: $provisional"
    record="$(cat "$provisional")"
    printf '%s' "$record" | jq -e '
        .schema_version == 2 and .provider == "codex" and .provider_task_id == null and
        .origin == "cctrl" and (.host_id|type == "string") and
        .registered_by_cctrl == true and .launched_by_cctrl == true and
        .execution_runtime == "tmux" and .control_owner == "cctrl" and
        .lifecycle_state == "provisional" and .restore_strategy == "tmux" and
        (.last_observed_at|type == "string") and .tmux_session == "TMUX--task-v2" and
        .lineage == {forked_from_id:null,parent_thread_id:null,derived_root_id:null,derived_root_basis:null} and
        (.ownership_evidence|length == 1)
    ' >/dev/null || fail "new launch does not satisfy schema-v2 shape"

    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_update_metadata_field "TMUX--task-v2" conversation_id "provider/task:id?raw"'
    canonical="$(session_record_path "TMUX--task-v2" "$meta")"
    [[ "${canonical##*/}" =~ ^task-[0-9a-f]{64}\.json$ ]] || fail "promotion did not use a fixed digest key: $canonical"
    [[ "${canonical##*/}" != *provider* && "${canonical##*/}" != *raw* ]] || fail "canonical filename leaked provider id"
    [[ ! -e "$provisional" ]] || fail "provisional source was not retired after canonical commit"
    jq -e '.provider_task_id == "provider/task:id?raw" and .conversation_id == "provider/task:id?raw" and .lifecycle_state == "active"' "$canonical" >/dev/null \
        || fail "promotion did not persist stable identity"

    local host_id key_alias_a key_alias_b key_other
    host_id="$(jq -r '.host_id' "$canonical")"
    # shellcheck disable=SC2016 # evaluated deliberately inside cctrl_source_eval
    key_alias_a="$(CCTRL_HOST_PREFIX=alias-a CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_key codex "$(_cctrl_host_id)" "same-id"')"
    # shellcheck disable=SC2016 # evaluated deliberately inside cctrl_source_eval
    key_alias_b="$(CCTRL_HOST_PREFIX=alias-b CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_key codex "$(_cctrl_host_id)" "same-id"')"
    # shellcheck disable=SC2016 # evaluated deliberately inside cctrl_source_eval
    key_other="$(CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_key codex "$(_cctrl_host_id)" "different-id"')"
    [[ "$key_alias_a" == "$key_alias_b" ]] || fail "mutable host alias changed task identity"
    [[ "$key_alias_a" != "$key_other" ]] || fail "different provider ids collided despite matching cwd/title"
    [[ "$host_id" =~ ^[0-9a-f]{32}$ ]] || fail "record host_id is malformed"
    local other_data="$root/other-data" other_key
    mkdir -p "$other_data"
    # shellcheck disable=SC2016 # evaluated deliberately inside cctrl_source_eval
    other_key="$(CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$other_data/host-id" cctrl_source_eval '_task_record_key codex "$(_cctrl_host_id)" "same-id"')"
    [[ "$key_alias_a" != "$other_key" ]] || fail "different durable hosts produced the same task key"

    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--claude-v2" /tmp directory /tmp label purpose prompt cmd "" claude "claude-session-id" ""'
    jq -e '.provider == "claude" and .provider_task_id == "claude-session-id" and .origin == "cctrl" and .execution_runtime == "tmux"' \
        "$(session_record_path "TMUX--claude-v2" "$meta")" >/dev/null || fail "Claude launch did not use provider-neutral v2 record"
    echo "ok: schema-v2 launch is provisional, promotes atomically to digest identity, and ignores aliases/cwd/title"
}

test_task_record_legacy_validation_and_lazy_promotion() {
    local root="$TMPDIR/task-legacy" meta="$TMPDIR/task-legacy/meta" data="$TMPDIR/task-legacy/data" legacy="$TMPDIR/task-legacy/meta/TMUX--legacy.json"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    cat > "$legacy" <<'JSON'
{"name":"TMUX--legacy","agent":"codex","cctrl_managed":true,"control_surface":"app","conversation_id":"legacy-id","created_at":"2026-09-16T10:00:00Z","cwd":"/same","purpose":"same"}
JSON
    local before normalized canonical
    before="$(shasum -a 256 "$legacy" | awk '{print $1}')"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    normalized="$(CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_normalize_json "$1"' "$legacy")"
    printf '%s' "$normalized" | jq -e '
        .schema_version == 2 and .provider == "codex" and .provider_task_id == "legacy-id" and
        .control_owner == "unknown" and .execution_runtime == "unknown" and
        .restore_strategy == null and .origin == "cctrl"
    ' >/dev/null || fail "legacy app-intent record was not normalized conservatively"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    canonical="$(CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_promote_legacy "$1"' "$legacy")"
    [[ -f "$canonical" ]] || fail "legacy promotion did not create canonical record"
    [[ "$before" == "$(shasum -a 256 "$legacy" | awk '{print $1}')" ]] || fail "legacy compatibility input changed"
    [[ "$(CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_session_metadata_file "TMUX--legacy"')" == "$canonical" ]] \
        || fail "canonical-first lookup did not prefer promoted record"

    printf '%s\n' '{"schema_version":3}' > "$meta/future.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_normalize_json "$1"' "$meta/future.json" >/dev/null 2>&1; then
        fail "future schema version was accepted"
    fi
    jq '.schema_version="2"' "$canonical" > "$meta/wrong-type.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_normalize_json "$1"' "$meta/wrong-type.json" >/dev/null 2>&1; then
        fail "wrong-type schema version was accepted"
    fi
    jq '.lineage.derived_root_id="root" | .lineage.derived_root_basis="provider-root"' "$canonical" > "$meta/bad-root.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_normalize_json "$1"' "$meta/bad-root.json" >/dev/null 2>&1; then
        fail "provider-looking derived root basis was accepted"
    fi
    jq '(.ownership_evidence[0]) as $e | .ownership_evidence = [range(0;33) as $i | $e + {source:("source-" + ($i|tostring))}]' "$canonical" > "$meta/too-much-evidence.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_record_normalize_json "$1"' "$meta/too-much-evidence.json" >/dev/null 2>&1; then
        fail "unbounded ownership evidence was accepted"
    fi
    cat > "$meta/TMUX--no-id.json" <<'JSON'
{"name":"TMUX--no-id","agent":"codex","cctrl_managed":true,"control_surface":"tmux","conversation_id":null,"created_at":"2026-09-16T10:00:00Z"}
JSON
    local no_id_before
    no_id_before="$(shasum -a 256 "$meta/TMUX--no-id.json" | awk '{print $1}')"
    if CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_session_update_metadata_field "TMUX--no-id" purpose changed' >/dev/null 2>&1; then
        fail "legacy mutation without stable provider identity succeeded"
    fi
    [[ "$no_id_before" == "$(shasum -a 256 "$meta/TMUX--no-id.json" | awk '{print $1}')" ]] || fail "identity-less legacy record was modified"
    echo "ok: legacy normalization is conservative/read-only, promotion is lazy/canonical-first, and malformed/future schemas fail closed"
}

test_task_record_merge_conflict_preserves_evidence() {
    local root="$TMPDIR/task-conflict" meta="$TMPDIR/task-conflict/meta" data="$TMPDIR/task-conflict/data"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--canonical" /tmp directory /tmp label purpose prompt cmd "" codex "shared-id" ""'
    local canonical incoming
    canonical="$(session_record_path "TMUX--canonical" "$meta")"
    incoming="$meta/launch-interrupted.json"
    jq '
        .name="APP--observation" | .tmux_session=null | .origin="codex-app" |
        .registered_by_cctrl=false | .launched_by_cctrl=false |
        .execution_runtime="app-server" | .control_owner="app" | .restore_strategy="provider-managed" |
        .ownership_evidence=[{source:"app-server",source_instance:"connection-1",source_cursor:"cursor-1",authority_class:"authoritative",observed_owner:"app",observed_runtime:"app-server",observed_state:"active",observed_at:"2026-09-16T11:00:00Z",reason:"thread response on app connection"}]
    ' "$canonical" > "$incoming"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_record_promote_legacy "$1" "shared-id" >/dev/null' "$incoming"
    jq -e '
        .origin == "cctrl" and .provider_task_id == "shared-id" and
        .execution_runtime == "conflict" and .control_owner == "conflict" and
        .registered_by_cctrl == true and .launched_by_cctrl == true and
        ([.ownership_evidence[].source] | index("cctrl-launch") != null) and
        ([.ownership_evidence[].source] | index("app-server") != null)
    ' "$canonical" >/dev/null || fail "no-clobber merge did not preserve canonical identity/origin and competing evidence"
    [[ ! -e "$incoming" ]] || fail "committed interrupted-promotion source was not retired"
    echo "ok: canonical merge is no-clobber, provenance-strengthening, and preserves authoritative conflicts"
}

test_task_record_relaunch_moves_terminal_anchors() {
    # Resuming an existing task into a different tmux session must move the
    # record's terminal anchors (and name index) to the new session; an older
    # launch receipt promoted late must not move them back.
    local root="$TMPDIR/task-relaunch" meta="$TMPDIR/task-relaunch/meta" data="$TMPDIR/task-relaunch/data"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--old" /tmp directory /tmp label purpose prompt cmd "" claude "shared-id" ""'
    local canonical
    canonical="$(session_record_path "TMUX--old" "$meta")"
    jq '.pane_id="%1" | .pane_pid="100" | .wrapper_pid="100" | .pane_started="old"' "$canonical" > "$canonical.tmp" && mv "$canonical.tmp" "$canonical"

    jq '
        .name="TMUX--new" | .tmux_session="TMUX--new" | .provider_task_id=null | .conversation_id=null |
        .lifecycle_state="provisional" | .provisional_launch_id="11111111-2222-3333-4444-555555555555" |
        .created_at="2999-01-01T00:00:00Z" | .pane_id="%9" | .pane_pid="900" | .wrapper_pid="900" | .pane_started="new" |
        .ownership_evidence=[]
    ' "$canonical" > "$meta/launch-11111111-2222-3333-4444-555555555555.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_record_promote_legacy "$1" "shared-id" >/dev/null' "$meta/launch-11111111-2222-3333-4444-555555555555.json"
    jq -e '.name == "TMUX--new" and .tmux_session == "TMUX--new" and .pane_id == "%9" and .pane_pid == "900" and .provider_task_id == "shared-id"' \
        "$canonical" >/dev/null || fail "relaunch under a new tmux session kept the previous terminal anchors"
    [[ "$(CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_session_metadata_file "TMUX--new"')" == "$canonical" ]] \
        || fail "new tmux session name does not resolve to the relaunched task"

    jq '.ownership_evidence += [{source:"cctrl-launch",source_instance:"TMUX--new",source_cursor:null,authority_class:"authoritative",observed_owner:"cctrl",observed_runtime:"tmux",observed_state:"provisional",observed_at:"2999-01-01T00:00:00Z",reason:"cctrl launched the terminal writer"}]' \
        "$canonical" > "$canonical.tmp" && mv "$canonical.tmp" "$canonical"
    jq '
        .name="TMUX--stale" | .tmux_session="TMUX--stale" | .provider_task_id=null | .conversation_id=null |
        .lifecycle_state="provisional" | .provisional_launch_id="66666666-7777-8888-9999-000000000000" |
        .created_at="2000-01-01T00:00:00Z" | .ownership_evidence=[]
    ' "$canonical" > "$meta/launch-66666666-7777-8888-9999-000000000000.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_record_promote_legacy "$1" "shared-id" >/dev/null' "$meta/launch-66666666-7777-8888-9999-000000000000.json"
    jq -e '.tmux_session == "TMUX--new"' "$canonical" >/dev/null || fail "an older launch receipt moved the terminal anchors back"
    echo "ok: relaunching a task moves its terminal anchors; older receipts cannot roll them back"
}

test_task_record_relaunch_moves_profile_identity() {
    # Plan 071 phase 6: resuming a task under a different profile must carry
    # that profile (and the backend/model/config-dir it implies) forward --
    # the stored record describes an earlier execution and would otherwise
    # mislabel the session now actually running under it (same reasoning as
    # the terminal-anchor move above).
    local root="$TMPDIR/task-relaunch-profile" meta="$TMPDIR/task-relaunch-profile/meta" data="$TMPDIR/task-relaunch-profile/data"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    # shellcheck disable=SC2016 # literal args belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--old" /tmp directory /tmp label purpose prompt cmd "" claude "shared-id-2" "" "profile-a" "explicit" "subscription" "sonnet" "" "/profiles/a.json"'
    local canonical
    canonical="$(session_record_path "TMUX--old" "$meta")"
    jq -e '.profile == "profile-a" and .profile_source == "explicit"' "$canonical" >/dev/null \
        || fail "expected the initial record to carry profile-a"

    jq '
        .name="TMUX--new" | .tmux_session="TMUX--new" | .provider_task_id=null | .conversation_id=null |
        .lifecycle_state="provisional" | .provisional_launch_id="22222222-3333-4444-5555-666666666666" |
        .created_at="2999-01-01T00:00:00Z" |
        .profile="profile-b" | .profile_source="default" | .auth_backend="bedrock" |
        .requested_model="opus" | .claude_config_dir="/custom" | .profile_file="/profiles/b.json" |
        .ownership_evidence=[]
    ' "$canonical" > "$meta/launch-22222222-3333-4444-5555-666666666666.json"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_record_promote_legacy "$1" "shared-id-2" >/dev/null' "$meta/launch-22222222-3333-4444-5555-666666666666.json"
    jq -e '.profile == "profile-b" and .profile_source == "default" and .auth_backend == "bedrock" and .requested_model == "opus" and .claude_config_dir == "/custom" and .profile_file == "/profiles/b.json"' \
        "$canonical" >/dev/null || fail "resuming under profile-b did not update the stored profile identity"
    echo "ok: relaunching a task under a new profile updates its stored profile identity"
}

test_task_record_relaunch_reclaims_and_reopens() {
    # Plan 070 S4: a cctrl terminal relaunch that is newer than the handoff to
    # the app (or than the recorded end) takes ownership back instead of
    # merging into `conflict`; an older one keeps the conservative conflict.
    local root="$TMPDIR/task-reclaim" meta="$TMPDIR/task-reclaim/meta" data="$TMPDIR/task-reclaim/data"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    export_env() { CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$@"; }
    canonical_for() { # name task-id agent -> canonical path, handed off to the app at 2026-09-20T10:00:00Z
        # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
        export_env cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" "$3" "$2" ""' "$1" "$2" "$3"
        local file; file="$(session_record_path "$1" "$meta")"
        jq '.control_owner="app" | .execution_runtime="app-server" | .restore_strategy="provider-managed" |
            .pane_id="%1" | .pane_pid="100" | .wrapper_pid="100" | .pane_started="old" |
            .ownership_evidence=[{source:"cctrl-launch",source_instance:"x",source_cursor:null,authority_class:"authoritative",observed_owner:"cctrl",observed_runtime:"tmux",observed_state:"active",observed_at:"2026-09-20T08:00:00Z",reason:"launch"}] |
            .ownership_observations=[{source:"cctrl-handoff",source_instance_id:"h",authority_class:"authoritative",proposed_owner:"app",proposed_runtime:"app-server",proposed_state:"active",observed_at:"2026-09-20T10:00:00Z",basis_record_digest:"d",event_fingerprint:"f",source_sequence:1,source_cursor:null}]' \
            "$file" > "$file.tmp" && mv "$file.tmp" "$file"
        printf '%s' "$file"
    }
    relaunch() { # canonical-file uuid created_at -> promote a newer/older launch receipt
        local receipt="$meta/launch-$2.json"
        jq --arg id "$2" --arg at "$3" '
            .provider_task_id=null | .conversation_id=null | .lifecycle_state="provisional" |
            .provisional_launch_id=$id | .created_at=$at | .control_owner="cctrl" | .execution_runtime="tmux" |
            .control_surface="tmux" | .restore_strategy="tmux" | .launched_by_cctrl=true | .origin="cctrl" |
            .pane_id="%9" | .pane_pid="900" | .wrapper_pid="900" | .pane_started="new" |
            .ownership_evidence=[] | del(.ownership_observations)' "$1" > "$receipt"
        # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
        export_env cctrl_source_eval '_task_record_promote_legacy "$1" "$2" >/dev/null' "$receipt" "$(jq -r '.provider_task_id' "$1")"
    }

    local newer older closed
    newer="$(canonical_for TMUX--reclaim reclaim-id codex)"
    relaunch "$newer" 11111111-2222-3333-4444-555555555555 "2026-09-23T16:33:00Z"
    jq -e '.control_owner=="cctrl" and .execution_runtime=="tmux" and .lifecycle_state=="active" and
           .restore_strategy=="tmux" and .pane_id=="%9" and any(.ownership_evidence[]; .source=="cctrl-reclaim")' \
        "$newer" >/dev/null || fail "a relaunch newer than the app handoff did not reclaim the task: $(jq -c '{control_owner,execution_runtime,lifecycle_state,restore_strategy}' "$newer")"

    older="$(canonical_for TMUX--older older-id codex)"
    relaunch "$older" 22222222-3333-4444-5555-666666666666 "2026-09-20T09:00:00Z"
    jq -e '.control_owner=="conflict" and .execution_runtime=="conflict"' "$older" >/dev/null \
        || fail "a relaunch older than the app handoff silently took ownership: $(jq -c '{control_owner,execution_runtime}' "$older")"

    # A task ended on purpose (plan 070 S3) is reopened by a newer relaunch.
    closed="$(canonical_for TMUX--closed closed-id claude)"
    jq '.control_owner="cctrl" | .execution_runtime="tmux" | .restore_strategy="tmux" | .ownership_observations=[]' \
        "$closed" > "$closed.tmp" && mv "$closed.tmp" "$closed"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    export_env cctrl_source_eval '_task_record_transition_file "$1" TMUX--closed unknown unknown closed "" cctrl-terminate authoritative "killed"' "$closed" \
        || fail "could not record the fixture task closed"
    [[ "$(jq -r '.lifecycle_state' "$closed")" == closed ]] || fail "fixture task was not closed"
    relaunch "$closed" 33333333-4444-5555-6666-777777777777 "2999-01-01T00:00:00Z"
    jq -e '.lifecycle_state=="active" and .control_owner=="cctrl" and .execution_runtime=="tmux"' "$closed" >/dev/null \
        || fail "a newer relaunch did not reopen a closed task: $(jq -c '{control_owner,execution_runtime,lifecycle_state}' "$closed")"

    # A pane-anchor receipt never promotes a legacy name-keyed record: that
    # would give an older conversation the live pane's anchor.
    cat > "$meta/TMUX--legacy.json" <<'JSON'
{"name":"TMUX--legacy","agent":"claude","cctrl_managed":true,"conversation_id":"legacy-conv","dir":"/tmp","created_at":"2026-09-06T10:00:00Z"}
JSON
    local rc=0 receipt='{"control_surface":"tmux","tmux_session":"TMUX--legacy","pane_id":"%5","pane_pid":"500","wrapper_pid":"500","pane_started":"now"}'
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    export_env cctrl_source_eval '_session_update_metadata_field TMUX--legacy _terminal_anchor_receipt "$1"' "$receipt" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "an anchor receipt was applied to a legacy record"
    [[ ! -e "$(export_env cctrl_source_eval '_task_record_file claude "$(_cctrl_host_id)" legacy-conv')" ]] \
        || fail "an anchor receipt promoted a legacy conversation to a canonical record"
    echo "ok: newer terminal relaunches reclaim app-handed-off or closed tasks; anchor receipts never promote legacy records"
}

test_task_resolve_conflicts_digest_guarded() {
    # Plan 070 S5: resolve-conflicts is dry-run by default, writes only what a
    # fresh evidence pass still supports, and every write is digest-guarded.
    local root="$TMPDIR/resolve-conflicts" meta="$TMPDIR/resolve-conflicts/meta" data="$TMPDIR/resolve-conflicts/data"
    local sessions="$TMPDIR/resolve-conflicts/claude-sessions" codex_id="01a0bde7-4a5f-7ba0-bbfb-a1e4e4df4af4"
    local started="Wed Sep 23 17:40:22 2026" out before rc
    rm -rf "$root"; mkdir -p "$meta" "$data" "$sessions"
    resolve_env() {
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
            CCTRL_CLAUDE_SESSIONS_DIR="$sessions" CCTRL_RESOLVE_PANES_FILE="$root/panes.json" \
            CCTRL_RESOLVE_PROCESS_FILE="$root/process.json" CCTRL_RESOLVE_CODEX_EVIDENCE_FILE="$root/codex.json" "$@"
    }
    anchored() { # name task-id agent pane_id pane_pid [owner runtime state]
        # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
        resolve_env cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" "$3" "$2" ""' "$1" "$2" "$3"
        local file; file="$(resolve_env cctrl_source_eval '_task_record_file "$1" "$(_cctrl_host_id)" "$2"' "$3" "$2")"
        jq --arg p "$4" --arg pid "$5" --arg s "$started" --arg o "${6:-cctrl}" --arg r "${7:-tmux}" --arg l "${8:-active}" \
            '.pane_id=$p | .pane_pid=$pid | .pane_started=$s | .control_owner=$o | .execution_runtime=$r | .lifecycle_state=$l' \
            "$file" > "$file.tmp" && mv "$file.tmp" "$file"
        printf '%s' "$file"
    }
    local f_live f_old f_stale f_codex
    f_live="$(anchored TMUX--homelab live-id claude %0 100)"
    f_old="$(anchored TMUX--homelab old-id claude %0 100)"
    f_stale="$(anchored TMUX--homelab stale-id claude %47 700)"
    f_codex="$(anchored TMUX--cctrl "$codex_id" codex %15 3338 conflict conflict active)"
    cat > "$root/panes.json" <<'JSON'
{"status":"available","panes":[{"session_name":"TMUX--homelab","pane_id":"%0","pane_pid":"100"},{"session_name":"TMUX--cctrl","pane_id":"%15","pane_pid":"3338"}]}
JSON
    jq -n --arg s "$started" --arg id "$codex_id" '{status:"available",source_cursor:"c",processes:[
        {pid:100,ppid:1,started:$s,command:"bash session-wrapper.sh claude"},
        {pid:101,ppid:100,started:$s,command:"claude --resume live-id"},
        {pid:3338,ppid:1,started:$s,command:"bash session-wrapper.sh codex"},
        {pid:3339,ppid:3338,started:$s,command:("codex resume --yolo " + $id)}]}' > "$root/process.json"
    printf '{"pid":101,"sessionId":"live-id"}\n' > "$sessions/101.json"
    jq -n --arg id "$codex_id" '{records:[{provider_task_id:$id,sources:{app_server:{status:"confirmed-absence"}}}]}' > "$root/codex.json"

    before="$(cat "$f_old" "$f_stale" "$f_codex" | shasum -a 256)"
    out="$(resolve_env "$ROOT/cctrl" task resolve-conflicts --json)" || fail "resolve-conflicts dry run failed: $out"
    jq -e '.apply==false and .counts.close==2 and .counts.own==1 and
           any(.rows[]; .provider_task_id=="old-id" and .reason=="superseded-by live-id") and
           any(.rows[]; .provider_task_id=="stale-id" and .reason=="stale-anchor") and
           any(.rows[]; .provider_task_id=="live-id" and .action=="none")' <<< "$out" >/dev/null \
        || fail "resolve-conflicts dry run planned the wrong actions: $out"
    [[ "$before" == "$(cat "$f_old" "$f_stale" "$f_codex" | shasum -a 256)" ]] || fail "resolve-conflicts dry run wrote the registry"

    out="$(resolve_env "$ROOT/cctrl" task resolve-conflicts --apply --json)" || fail "resolve-conflicts --apply failed: $out"
    jq -e '[.applied[].apply_status] == ["applied","applied","applied"]' <<< "$out" >/dev/null \
        || fail "resolve-conflicts did not apply every supported action: $(jq -c '.applied' <<< "$out")"
    jq -e '.lifecycle_state=="closed" and any(.ownership_evidence[]; .source=="cctrl-resolve")' "$f_old" >/dev/null \
        || fail "superseded record was not closed"
    [[ "$(jq -r '.lifecycle_state' "$f_stale")" == closed ]] || fail "stale-anchor record was not closed"
    jq -e '.control_owner=="cctrl" and .execution_runtime=="tmux" and .lifecycle_state=="active"' "$f_codex" >/dev/null \
        || fail "live Codex owner was not restored: $(jq -c '{control_owner,execution_runtime,lifecycle_state}' "$f_codex")"
    jq -e '.control_owner=="cctrl" and .lifecycle_state=="active"' "$f_live" >/dev/null || fail "the live record was changed"

    # Without App Server evidence a Codex conflict is left alone.
    local f_codex2; f_codex2="$(anchored TMUX--cctrl2 01a0bde3-91f6-7643-8593-bdca02fb5f7d codex %17 5429 conflict conflict active)"
    printf '{"records":[]}\n' > "$root/codex.json"
    jq '.panes += [{"session_name":"TMUX--cctrl2","pane_id":"%17","pane_pid":"5429"}]' "$root/panes.json" > "$root/p.tmp" && mv "$root/p.tmp" "$root/panes.json"
    out="$(resolve_env "$ROOT/cctrl" task resolve-conflicts --apply --json)" || true
    [[ "$(jq -r '.control_owner' "$f_codex2")" == conflict ]] || fail "a Codex conflict was resolved without App Server evidence"

    # The digest guard: a transition decided against an older digest is refused.
    rc=0
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    resolve_env cctrl_source_eval '_task_record_transition_file "$1" TMUX--homelab unknown unknown closed "" cctrl-resolve authoritative stale "$2"' \
        "$f_live" "0000000000000000000000000000000000000000000000000000000000000000" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a digest-mismatched transition was not refused with 75 (rc=$rc)"
    [[ "$(jq -r '.lifecycle_state' "$f_live")" == active ]] || fail "a digest-mismatched transition wrote the record"
    echo "ok: resolve-conflicts is dry-run by default, evidence-gated, and digest-guarded"
}

test_task_record_identity_independent_close_continues() {
    local root="$TMPDIR/task-close-no-id" meta="$TMPDIR/task-close-no-id/meta" data="$TMPDIR/task-close-no-id/data" bin="$TMPDIR/task-close-no-id/bin" log="$TMPDIR/task-close-no-id/tmux.log"
    rm -rf "$root"; mkdir -p "$meta" "$data" "$bin"
    make_fake_tmux "$bin/tmux"
    : > "$log"
    cat > "$meta/TMUX--no-provider-id.json" <<'JSON'
{"name":"TMUX--no-provider-id","agent":"codex","cctrl_managed":true,"control_surface":"tmux","conversation_id":null,"created_at":"2026-09-16T10:00:00Z"}
JSON
    local before out
    before="$(shasum -a 256 "$meta/TMUX--no-provider-id.json" | awk '{print $1}')"
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION=1 CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" session close TMUX--no-provider-id --now)"
    assert_contains "$out" "Closed session: TMUX--no-provider-id"
    assert_contains "$out" "Provider metadata was not updated"
    grep -q 'kill-session' "$log" || fail "identity-independent tmux close did not run"
    [[ "$before" == "$(shasum -a 256 "$meta/TMUX--no-provider-id.json" | awk '{print $1}')" ]] || fail "close rewrote identity-less legacy metadata"
    echo "ok: identity-dependent provider archive refuses missing identity while identity-independent tmux close continues"
}

test_task_registry_atomic_concurrent_updates() {
    local root="$TMPDIR/task-registry-concurrent" meta="$TMPDIR/task-registry-concurrent/meta" data="$TMPDIR/task-registry-concurrent/data"
    rm -rf "$root"; mkdir -p "$meta" "$data"
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--registry" /tmp directory /tmp label purpose prompt cmd "" codex "registry-id" ""'
    local record key host event_a="$root/a.json" event_b="$root/b.json" p1 p2 rc1=0 rc2=0
    record="$(session_record_path "TMUX--registry" "$meta")"; key="${record##*/}"; key="${key%.json}"
    host="$(jq -r '.host_id' "$record")"
    jq -n --arg host "$host" '{version:1,event_id:"field-a",event_type:"observe",provider:"codex",provider_task_id:"registry-id",host_id:$host,source:"cctrl-metadata",source_instance_id:"writer-a",source_sequence:1,source_cursor:null,expected_record_digest:null,observed_at:"2026-09-16T10:00:00Z",payload:{authority_class:"authoritative",set:{purpose:"atomic-purpose"}}}' > "$event_a"
    jq -n --arg host "$host" '{version:1,event_id:"field-b",event_type:"observe",provider:"codex",provider_task_id:"registry-id",host_id:$host,source:"cctrl-metadata",source_instance_id:"writer-b",source_sequence:1,source_cursor:null,expected_record_digest:null,observed_at:"2026-09-16T10:00:01Z",payload:{authority_class:"authoritative",set:{transcript_path:"/tmp/atomic-rollout.jsonl"}}}' > "$event_b"

    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$event_a" & p1=$!
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$event_b" & p2=$!
    wait "$p1" || rc1=$?
    wait "$p2" || rc2=$?
    [[ "$rc1" -eq 0 && "$rc2" -eq 0 ]] || fail "concurrent registry writers failed: $rc1/$rc2"
    jq -e '.purpose == "atomic-purpose" and .transcript_path == "/tmp/atomic-rollout.jsonl" and
        (.registry_event_ids | index("field-a") != null) and (.registry_event_ids | index("field-b") != null)' "$record" >/dev/null \
        || fail "locked concurrent registry writers lost an update"
    [[ ! -e "$meta/.task-registry-locks/$key.lock" ]] || fail "registry lock leaked after concurrent writers"
    echo "ok: registry lock serializes the whole read-reduce-write cycle without losing different-field updates"
}

test_task_registry_replay_order_and_guards() {
    local root="$TMPDIR/task-registry-order" seed data a b
    seed="$root/seed"; data="$root/data"; a="$root/a"; b="$root/b"
    rm -rf "$root"; mkdir -p "$seed" "$data" "$a" "$b"
    CCTRL_SESSION_METADATA_DIR="$seed" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--order" /tmp directory /tmp label purpose prompt cmd "" codex "<THREAD_ID>" ""'
    local seed_record key host basis terminal="$root/terminal.json" app="$root/app.json" filtered_a filtered_b before bad="$root/bad.json" out
    seed_record="$(session_record_path "TMUX--order" "$seed")"; key="${seed_record##*/}"; key="${key%.json}"
    cp "$seed_record" "$a/$key.json"; cp "$seed_record" "$b/$key.json"
    host="$(jq -r '.host_id' "$seed_record")"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    basis="$(CCTRL_SESSION_METADATA_DIR="$seed" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_record_digest "$1"' "$seed_record")"
    jq --arg host "$host" --arg basis "$basis" '.host_id=$host | .expected_record_digest=$basis' \
        "$ROOT/tests/fixtures/codex-lifecycle/registry-events/terminal-claim.json" > "$terminal"
    jq --arg host "$host" --arg basis "$basis" '.host_id=$host | .expected_record_digest=$basis' \
        "$ROOT/tests/fixtures/codex-lifecycle/registry-events/app-claim.json" > "$app"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$terminal"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$app"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$b" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$app"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$b" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$terminal"
    filtered_a="$(jq -S '{control_owner,execution_runtime,lifecycle_state,restore_strategy,ownership_observations,registry_event_ids,registry_source_high_water,ownership_evidence,last_observed_at}' "$a/$key.json")"
    filtered_b="$(jq -S '{control_owner,execution_runtime,lifecycle_state,restore_strategy,ownership_observations,registry_event_ids,registry_source_high_water,ownership_evidence,last_observed_at}' "$b/$key.json")"
    [[ "$filtered_a" == "$filtered_b" ]] || fail "same-basis ownership conflict depended on arrival order"
    jq -e --slurpfile expected "$ROOT/tests/fixtures/codex-lifecycle/registry-events/conflict-expected.json" '
        .control_owner == $expected[0].control_owner and .execution_runtime == $expected[0].execution_runtime and
        .lifecycle_state == $expected[0].lifecycle_state and .restore_strategy == null and
        (.ownership_observations | length) == $expected[0].ownership_observation_count
    ' "$a/$key.json" >/dev/null || fail "canonical conflict state did not match fixture"

    before="$(shasum -a 256 "$a/$key.json" | awk '{print $1}')"
    jq '.event_id="weak-owner" | .payload.authority_class="diagnostic" | .expected_record_digest="bad"' "$terminal" > "$bad"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$bad" 2>/dev/null; then
        fail "weak diagnostic evidence changed ownership"
    fi
    jq -n --arg host "$host" '{version:1,event_id:"immutable-attack",event_type:"observe",provider:"codex",provider_task_id:"<THREAD_ID>",host_id:$host,source:"cctrl-metadata",source_instance_id:"attack",source_sequence:null,source_cursor:null,expected_record_digest:null,observed_at:"2026-09-16T10:00:02Z",payload:{authority_class:"diagnostic",set:{origin:"codex-app",launched_by_cctrl:false}}}' > "$bad"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$bad" 2>/dev/null; then
        fail "observer downgraded immutable provenance"
    fi
    [[ "$before" == "$(shasum -a 256 "$a/$key.json" | awk '{print $1}')" ]] || fail "rejected registry event modified the record"

    jq -n --arg host "$host" '{version:1,event_id:"cursor-10",event_type:"observe",provider:"codex",provider_task_id:"<THREAD_ID>",host_id:$host,source:"cctrl-metadata",source_instance_id:"cursor-source",source_sequence:10,source_cursor:null,expected_record_digest:null,observed_at:"2026-09-16T10:00:03Z",payload:{authority_class:"authoritative",set:{purpose:"cursor-new"}}}' > "$bad"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$bad"
    jq '.event_id="cursor-9" | .source_sequence=9 | .payload.set.purpose="cursor-old"' "$bad" > "$root/stale.json"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    out="$(CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2"' "$key" "$root/stale.json")"
    [[ "$(jq -r '.status' <<< "$out")" == "stale" && "$(jq -r '.purpose' "$a/$key.json")" == "cursor-new" ]] \
        || fail "source cursor below the high-water mark was not rejected"

    before="$(shasum -a 256 "$a/$key.json" | awk '{print $1}')"
    jq '.event_id="fail-before-rename" | .source_sequence=11 | .payload.set.purpose="must-not-commit"' "$bad" > "$root/failpoint.json"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    if CCTRL_TASK_REGISTRY_FAIL_BEFORE_RENAME=1 CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$root/failpoint.json" 2>/dev/null; then
        fail "injected pre-rename termination unexpectedly succeeded"
    fi
    [[ "$before" == "$(shasum -a 256 "$a/$key.json" | awk '{print $1}')" ]] || fail "pre-rename failure modified the canonical record"

    printf '%s\n' '{not-json' > "$a/$key.json"
    before="$(shasum -a 256 "$a/$key.json" | awk '{print $1}')"
    # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval '_task_registry_apply_event "$1" "$2" >/dev/null' "$key" "$terminal" 2>/dev/null; then
        fail "malformed registry record was accepted"
    fi
    [[ "$before" == "$(shasum -a 256 "$a/$key.json" | awk '{print $1}')" ]] || fail "malformed registry record was touched"
    echo "ok: replay order converges; cursors, CAS, provenance, malformed input, and pre-rename failure all fail closed"
}

test_task_registry_lock_stale_timeout_and_release_token() {
    local root="$TMPDIR/task-registry-lock" meta data key lock token rc=0
    meta="$root/meta"; data="$root/data"; key="task-$(printf 'a%.0s' {1..64})"
    rm -rf "$root"; mkdir -p "$meta/.task-registry-locks" "$data"; chmod 700 "$meta/.task-registry-locks"
    lock="$meta/.task-registry-locks/$key.lock"
    printf '999999\t1\t%s\n' "$(printf 'b%.0s' {1..32})" > "$lock"
    # shellcheck disable=SC2016 # registry token variables belong to the sourced shell
    CCTRL_TASK_REGISTRY_LOCK_GRACE=0 CCTRL_TASK_REGISTRY_LOCK_TIMEOUT=1 CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_registry_lock_acquire "$1"; _task_registry_lock_release "$TASK_REGISTRY_LOCK_FILE" "$TASK_REGISTRY_LOCK_TOKEN"' "$key" \
        || fail "dead stale registry lock was not reclaimed"
    printf '%s\t%s\t%s\n' "$$" "$(date +%s)" "$(printf 'c%.0s' {1..32})" > "$lock"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_TASK_REGISTRY_LOCK_GRACE=0 CCTRL_TASK_REGISTRY_LOCK_TIMEOUT=1 CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_registry_lock_acquire "$1"' "$key" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 ]] || fail "live registry lock did not time out closed (rc=$rc)"
    token="$(awk -F '\t' '{print $3}' "$lock")"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    if CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        cctrl_source_eval '_task_registry_lock_release "$1" deadbeefdeadbeefdeadbeefdeadbeef' "$lock" >/dev/null 2>&1; then
        fail "registry lock released with a non-owner token"
    fi
    [[ -f "$lock" && "$token" == "$(awk -F '\t' '{print $3}' "$lock")" ]] || fail "token mismatch disturbed live registry lock"
    rm -f "$lock"
    echo "ok: task registry locks reclaim dead owners after grace, time out on live owners, and require the owner token"
}

test_task_registry_structural_boundary() {
    grep -Eq '^_task_registry_apply_event\(\)' "$ROOT/cctrl" || fail "registry apply boundary is missing"
    grep -Eq '^_task_registry_reduce_files\(\)' "$ROOT/cctrl" || fail "pure registry reducer boundary is missing"
    local update transition direct_rewrite
    update="$(awk '/^_session_update_metadata_field\(\)/,/^}/' "$ROOT/cctrl")"
    transition="$(awk '/^_task_record_transition\(\)/,/^}/' "$ROOT/cctrl")"
    [[ "$transition" == *'_task_record_transition_file'* ]] || fail "session-name transition bypasses the exact-file transition"
    transition="$(awk '/^_task_record_transition_file\(\)/,/^}/' "$ROOT/cctrl")"
    [[ "$update" == *'_task_registry_apply_event'* && "$transition" == *'_task_registry_apply_event'* ]] \
        || fail "schema-v2 metadata writers bypass the task registry boundary"
    direct_rewrite="mv \"\$tmp\" \"\$file\""
    [[ "$update" != *"$direct_rewrite"* && "$transition" != *"$direct_rewrite"* ]] \
        || fail "ad-hoc schema-v2 rewrite remains outside the registry"
    echo "ok: schema-v2 metadata and transition writers route through the single registry API"
}

test_codex_reconcile_ownership_evidence() {
    local root="$TMPDIR/codex-reconcile" data="$TMPDIR/codex-reconcile/data"
    local meta_a="$TMPDIR/codex-reconcile/meta-a" meta_b="$TMPDIR/codex-reconcile/meta-b"
    local codex_home="$TMPDIR/codex-reconcile/codex" app="$TMPDIR/codex-reconcile/app.json"
    local tmux_snapshot="$TMPDIR/codex-reconcile/tmux.json" process_snapshot="$TMPDIR/codex-reconcile/process.json"
    local host="11111111111111111111111111111111" before after dry default invalid rc=0
    rm -rf "$root"; mkdir -p "$data" "$meta_a" "$codex_home/thread-writer-locks"
    printf '%s\n' "$host" > "$data/host-id"

    python3 - "$meta_a" "$host" <<'PY'
import hashlib,json,sys
from pathlib import Path
root,host=Path(sys.argv[1]),sys.argv[2]
def add(task, owner="unknown", runtime="unknown", *, tmux=None, launched=False, origin="unknown", lineage=None, anchored=True):
    record={
      "schema_version":2,"provider":"codex","provider_task_id":task,"origin":origin,"host_id":host,
      "registered_by_cctrl":True,"launched_by_cctrl":launched,"execution_runtime":runtime,
      "control_owner":owner,"lifecycle_state":"active" if owner != "unknown" else "unknown",
      "restore_strategy":"tmux" if runtime == "tmux" else "provider-managed" if runtime == "app-server" else None,
      "last_observed_at":"2026-09-16T09:00:00Z","tmux_session":tmux,
      "lineage":lineage or {"forked_from_id":None,"parent_thread_id":None,"derived_root_id":None,"derived_root_basis":None},
      "ownership_evidence":[],"conversation_id":task,"control_surface":"tmux" if runtime == "tmux" else "app" if runtime == "app-server" else "unknown"
    }
    if tmux and anchored:
        record.update({"pane_id":"%1","pane_pid":"4100" if task == "tmux-task" else "4200"})
    raw=("codex\0"+host+"\0"+task).encode()
    key="task-"+hashlib.sha256(raw).hexdigest()
    (root/(key+".json")).write_text(json.dumps(record,sort_keys=True,indent=2)+"\n")
add("tmux-task",tmux="TMUX--one",launched=True,origin="cctrl")
add("unanchored-task",tmux="TMUX--legacy",launched=True,origin="cctrl",anchored=False)
add("app-task",origin="codex-app")
add("conflict-task",tmux="TMUX--two",launched=True,origin="cctrl")
add("ambiguous-task",owner="cctrl",runtime="tmux",origin="cctrl")
add("unavailable-task",owner="app",runtime="app-server",origin="codex-app")
add("direct-task",origin="external-cli")
add("stale-lock-task",origin="unknown")
add("fork-task",origin="codex-app",lineage={"forked_from_id":"fork-parent","parent_thread_id":None,"derived_root_id":"fork-root","derived_root_basis":"forked-from-traversal"})
PY
    cp -R "$meta_a" "$meta_b"
    : > "$codex_home/thread-writer-locks/stale-lock-task.lock"
    cat > "$app" <<'JSON'
{"schema_version":1,"status":"available","complete":true,"observed_at":"2026-09-17T10:00:00Z","source_cursor":"app-cursor-1","threads":[{"id":"unanchored-task","control_owner":"app"},{"id":"tmux-task","source":"appServer"},{"id":"app-task","control_owner":"app"},{"id":"conflict-task","control_owner":"app"},{"id":"ambiguous-task","source":"appServer"},{"id":"fork-task","executionRuntime":"app-server","runtimeState":"active"}],"task_errors":{"unavailable-task":{"reason":"thread/read timed out"}},"errors":[]}
JSON
    cat > "$tmux_snapshot" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:00Z","source_cursor":"tmux-cursor-1","panes":[{"session":"TMUX--one","pane_id":"%1","pane_pid":"4100","start_command":"codex","current_command":"codex"},{"session":"TMUX--two","pane_id":"%1","pane_pid":"4200","start_command":"codex","current_command":"codex"},{"session":"TMUX--legacy","pane_id":"%9","pane_pid":"4900","start_command":"codex","current_command":"codex"}],"error":null}
JSON
    cat > "$process_snapshot" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:00Z","source_cursor":"process-cursor-1","processes":[{"pid":5000,"ppid":1,"started":"Wed Sep 17 10:00:00 2026","command":"codex resume direct-task"}],"error":null}
JSON

    tree_hash() {
        python3 - "$1" <<'PY'
import hashlib,sys
from pathlib import Path
root=Path(sys.argv[1]); h=hashlib.sha256()
for p in sorted(root.rglob("*")):
    if p.is_file() and not p.is_symlink(): h.update(str(p.relative_to(root)).encode()+b"\0"+p.read_bytes())
print(h.hexdigest())
PY
    }
    before="$(tree_hash "$meta_a")"
    dry="$(CCTRL_SESSION_METADATA_DIR="$meta_a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CODEX_HOME="$codex_home" CCTRL_CODEX_RECONCILE_APP_SERVER_FILE="$app" \
        CCTRL_CODEX_RECONCILE_TMUX_FILE="$tmux_snapshot" CCTRL_CODEX_RECONCILE_PROCESS_FILE="$process_snapshot" \
        CCTRL_CODEX_RECONCILE_PASS_ID="fixture-pass-0001" CCTRL_CODEX_RECONCILE_OBSERVED_AT="2026-09-17T10:00:00Z" \
        "$ROOT/cctrl" session reconcile-codex --dry-run --json)"
    after="$(tree_hash "$meta_a")"
    [[ "$before" == "$after" ]] || fail "reconcile-codex --dry-run wrote registry state"

    default="$(CCTRL_SESSION_METADATA_DIR="$meta_b" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CODEX_HOME="$codex_home" CCTRL_CODEX_RECONCILE_APP_SERVER_FILE="$app" \
        CCTRL_CODEX_RECONCILE_TMUX_FILE="$tmux_snapshot" CCTRL_CODEX_RECONCILE_PROCESS_FILE="$process_snapshot" \
        CCTRL_CODEX_RECONCILE_PASS_ID="fixture-pass-0001" CCTRL_CODEX_RECONCILE_OBSERVED_AT="2026-09-17T10:00:00Z" \
        "$ROOT/cctrl" session reconcile-codex --json)"
    [[ "$dry" == "$default" ]] || fail "dry-run and default proposed documents differ"
    jq -e '
      .schema_version == 1 and .kind == "codex_reconcile_result_v1" and .pass_id == "fixture-pass-0001" and
      ([.records[] | select(.provider_task_id == "tmux-task")][0].chosen_outcome.control_owner == "cctrl") and
      ([.records[] | select(.provider_task_id == "unanchored-task")][0].chosen_outcome.control_owner == "unknown") and
      ([.records[] | select(.provider_task_id == "unanchored-task")][0].sources.tmux.status == "ambiguous") and
      ([.records[] | select(.provider_task_id == "unanchored-task")][0].sources.app_server.status == "claimed") and
      ([.records[] | select(.provider_task_id == "tmux-task")][0].sources.app_server.status == "ambiguous") and
      ([.records[] | select(.provider_task_id == "app-task")][0].sources.tmux.status == "confirmed-absence") and
      ([.records[] | select(.provider_task_id == "app-task")][0].chosen_outcome.control_owner == "app") and
      ([.records[] | select(.provider_task_id == "conflict-task")][0].chosen_outcome.control_owner == "conflict") and
      ([.records[] | select(.provider_task_id == "ambiguous-task")][0].chosen_outcome.control_owner == "unknown") and
      ([.records[] | select(.provider_task_id == "unavailable-task")][0].chosen_outcome.control_owner == "app") and
      ([.records[] | select(.provider_task_id == "direct-task")][0].chosen_outcome.control_owner == "unknown") and
      ([.records[] | select(.provider_task_id == "stale-lock-task")][0].chosen_outcome.control_owner == "unknown") and
      ([.records[] | .expected_record_digest] | all(test("^[0-9a-f]{64}$"))) and
      ([.records[].sources | keys] | all(. == ["app_server","process_table","registry","tmux","writer_locks"]))
    ' <<< "$default" >/dev/null || fail "reconcile-codex truth table/result schema is wrong: $default"

    python3 - "$meta_b" <<'PY'
import json,sys
from pathlib import Path
records={}
for path in Path(sys.argv[1]).glob("task-*.json"):
    value=json.loads(path.read_text()); records[value["provider_task_id"]]=value
assert (records["tmux-task"]["control_owner"],records["tmux-task"]["execution_runtime"]) == ("cctrl","tmux")
assert (records["app-task"]["origin"],records["app-task"]["control_owner"],records["app-task"]["execution_runtime"]) == ("codex-app","app","app-server")
assert records["conflict-task"]["control_owner"] == "conflict"
assert records["unanchored-task"]["control_owner"] == "unknown"
assert records["ambiguous-task"]["control_owner"] == "unknown"
assert records["unavailable-task"]["control_owner"] == "app"
assert records["fork-task"]["origin"] == "codex-app"
assert records["fork-task"]["lineage"] == {"forked_from_id":"fork-parent","parent_thread_id":None,"derived_root_id":"fork-root","derived_root_basis":"forked-from-traversal"}
for value in records.values():
    evidence=value["last_reconcile"]
    assert evidence["pass_id"] == "fixture-pass-0001"
    assert evidence["expected_record_digest"]
    assert evidence["sources"]
PY
    [[ -e "$codex_home/thread-writer-locks/stale-lock-task.lock" ]] || fail "reconciliation removed a diagnostic writer lock"

    # A malformed source aborts before the first registry event is applied.
    invalid="$root/invalid.json"; printf '[]\n' > "$invalid"
    before="$(tree_hash "$meta_a")"; rc=0
    CCTRL_SESSION_METADATA_DIR="$meta_a" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CODEX_HOME="$codex_home" CCTRL_CODEX_RECONCILE_APP_SERVER_FILE="$app" \
        CCTRL_CODEX_RECONCILE_TMUX_FILE="$invalid" CCTRL_CODEX_RECONCILE_PROCESS_FILE="$process_snapshot" \
        CCTRL_CODEX_RECONCILE_PASS_ID="fixture-pass-0002" CCTRL_CODEX_RECONCILE_OBSERVED_AT="2026-09-17T10:01:00Z" \
        "$ROOT/cctrl" session reconcile-codex --json >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 65 ]] || fail "invalid complete snapshot did not exit 65 (rc=$rc)"
    [[ "$before" == "$(tree_hash "$meta_a")" ]] || fail "failed snapshot partially mutated registry"
    echo "ok: Codex reconciliation is exact-id, single-snapshot, non-destructive, CAS-guarded, and dry-run identical"
}

test_task_inventory_provider_neutral_readonly() {
    local root="$TMPDIR/task-inventory" data="$TMPDIR/task-inventory/data" meta="$TMPDIR/task-inventory/meta"
    local codex_home="$TMPDIR/task-inventory/codex" bin="$TMPDIR/task-inventory/bin"
    local host="22222222222222222222222222222222" before after out apps all_apps unavailable rc=0
    rm -rf "$root"; mkdir -p "$data" "$meta" "$codex_home/thread-writer-locks" "$bin"
    printf '%s\n' "$host" > "$data/host-id"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
  list-sessions)
    printf '$1\037TMUX--owned\0371770000000\n$2\037TMUX--shared\0371770000001\n$3\037TMUX--recycled\0371770000002\n$4\037plain-shell\0371770000003\n$5\037TMUX--unanchored\0371770000004\n'
    ;;
  list-panes)
    if [[ "$*" == *pane_current_path* ]]; then printf '/tmp/shared\n'; else printf '%%1\037100\n'; fi
    ;;
  *) exit 0 ;;
esac
SH
    chmod +x "$bin/tmux"
    python3 - "$meta" "$codex_home/state_5.sqlite" "$host" <<'PY'
import hashlib,json,sqlite3,sys
from pathlib import Path
root,db,host=Path(sys.argv[1]),sys.argv[2],sys.argv[3]
def add(name, task, owner="unknown", runtime="unknown", state="unknown", *, tmux=None, pane=None, pid=None, archived=False, launch=None):
    record={"schema_version":2,"provider":"codex","provider_task_id":task,"origin":"cctrl","host_id":host,
      "registered_by_cctrl":True,"launched_by_cctrl":True,"execution_runtime":runtime,"control_owner":owner,
      "lifecycle_state":state,"restore_strategy":"tmux" if runtime=="tmux" else "provider-managed" if runtime=="app-server" else None,
      "last_observed_at":"2026-09-17T10:00:00Z","tmux_session":tmux,"provisional_launch_id":launch,
      "lineage":{"forked_from_id":None,"parent_thread_id":None,"derived_root_id":None,"derived_root_basis":None},
      "ownership_evidence":[],"cwd":"/tmp/shared","display_label":name,"name":tmux,"pane_id":pane,"pane_pid":pid}
    if task:
        filename="task-"+hashlib.sha256(("codex\0"+host+"\0"+task).encode()).hexdigest()+".json"
    else:
        filename="launch-"+launch+".json"
    (root/filename).write_text(json.dumps(record,sort_keys=True)+"\n")
add("owned","owned-task","cctrl","tmux","active",tmux="TMUX--owned",pane="%1",pid="100")
add("app","app-task","app","app-server","released")
add("unknown","unknown-task")
add("locked","lock-task")
add("archive","archive-task","app","app-server","archived")
add("conflict-a","conflict-a","cctrl","tmux","active",tmux="TMUX--shared",pane="%1",pid="100")
add("conflict-b","conflict-b","cctrl","tmux","active",tmux="TMUX--shared",pane="%1",pid="100")
add("stale","stale-task","cctrl","tmux","active",tmux="TMUX--recycled",pane="%9",pid="900")
add("unanchored","unanchored-task","cctrl","tmux","active",tmux="TMUX--unanchored")
add("provisional",None,"cctrl","tmux","provisional",tmux="TMUX--not-live",launch="launch-064")
con=sqlite3.connect(db)
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY,title TEXT,cwd TEXT,archived INTEGER,updated_at TEXT)")
for task,title,archived in [
 ("owned-task","Owned",0),("app-task","App",0),("unknown-task","Unknown",0),("lock-task","Locked",0),
 ("archive-task","Archived",1),("conflict-a","Conflict A",0),("conflict-b","Conflict B",0),
 ("stale-task","Stale",0),("unanchored-task","Unanchored",0),("discovery-a","Discovery A",0),("discovery-b","Discovery B",0)]:
    con.execute("INSERT INTO threads VALUES (?,?,?,?,?)",(task,title,"/tmp/shared",archived,"2026-09-17T11:00:00Z"))
con.commit(); con.close()

bad_task="invalid-schema-task"
bad={"schema_version":2,"provider":"codex","provider_task_id":bad_task,"origin":"cctrl","host_id":host,
  "registered_by_cctrl":True,"launched_by_cctrl":True,"execution_runtime":"tmux","control_owner":"definitely-not-an-owner",
  "lifecycle_state":"active","restore_strategy":"tmux","last_observed_at":"2026-09-17T10:00:00Z","tmux_session":None,
  "lineage":{"forked_from_id":None,"parent_thread_id":None,"derived_root_id":None,"derived_root_basis":None},"ownership_evidence":[]}
bad_name="task-"+hashlib.sha256(("codex\0"+host+"\0"+bad_task).encode()).hexdigest()+".json"
(root/bad_name).write_text(json.dumps(bad)+"\n")
PY
    cat > "$meta/TMUX--legacy-owned.json" <<'JSON'
{"name":"TMUX--legacy-owned","agent":"codex","conversation_id":"owned-task","cctrl_managed":true,"created_at":"2026-09-16T10:00:00Z","cwd":"/tmp/wrong-alias"}
JSON
    cat > "$meta/legacy-dup-a.json" <<'JSON'
{"name":"legacy-a","agent":"codex","conversation_id":"legacy-dup-task","cctrl_managed":false,"created_at":"2026-09-16T10:00:00Z","cwd":"/tmp/one"}
JSON
    cat > "$meta/legacy-dup-b.json" <<'JSON'
{"name":"legacy-b","agent":"codex","conversation_id":"legacy-dup-task","cctrl_managed":false,"created_at":"2026-09-16T10:00:01Z","cwd":"/tmp/two"}
JSON
    : > "$codex_home/thread-writer-locks/lock-task.lock"
    printf '{bad json\n' > "$meta/malformed.json"

    tree_hash() {
        python3 - "$1" <<'PY'
import hashlib,sys
from pathlib import Path
root=Path(sys.argv[1]); digest=hashlib.sha256()
for path in sorted(root.rglob("*")):
    if path.is_file() and not path.is_symlink():
        digest.update(str(path.relative_to(root)).encode()+b"\0"+path.read_bytes())
print(digest.hexdigest())
PY
    }
    before="$(tree_hash "$root")"
    out="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" CCTRL_CODEX_STATE_DB="$codex_home/state_5.sqlite" \
        "$ROOT/cctrl" task ls --json)"
    after="$(tree_hash "$root")"
    [[ "$before" == "$after" ]] || fail "task inventory mutated metadata or provider state"
    jq -e '
      .schema_version == 2 and .host_id_initialized == false and
      (.capabilities.handoff == {supported:false,reason:"not-implemented"}) and
      (.capabilities.cctrl_restore == {supported:false,reason:"not-implemented"}) and
      ([.rows[] | select(.provider_task_id=="owned-task")][0].action_capabilities.tmux_attach == {supported:true,reason:"available"}) and
      ([.rows[] | select(.provider_task_id=="owned-task")][0].action_capabilities.app_open == {supported:false,reason:"owned-by-cctrl"}) and
      ([.rows[] | select(.provider_task_id=="app-task")][0].action_capabilities.app_open == {supported:true,reason:"available"}) and
      ([.rows[] | select(.provider_task_id=="archive-task")][0].action_capabilities.app_open == {supported:false,reason:"archived"}) and
      ([.rows[] | select(.provider_task_id=="discovery-a")][0].registered_by_cctrl == false) and
      ([.rows[] | select(.provider_task_id=="discovery-a")][0].lifecycle_state == "unknown") and
      ([.rows[] | select(.provider_task_id=="discovery-a")][0].action_capabilities.app_open == {supported:false,reason:"unknown"}) and
      ([.rows[] | select(.provider_task_id=="lock-task")][0].control_owner == "unknown") and
      ([.rows[] | select(.provider_task_id=="lock-task")][0].diagnostic_evidence | any(.source=="codex-writer-lock")) and
      ([.rows[] | select(.provider_task_id=="conflict-b")][0].lifecycle_state == "conflict") and
      ([.rows[] | select(.provider_task_id=="stale-task")][0].lifecycle_state == "conflict") and
      ([.rows[] | select(.provider_task_id=="legacy-dup-task")][0].lifecycle_state == "conflict") and
      ([.rows[] | select(.provider_task_id=="invalid-schema-task")] | length == 0) and
      ([.rows[] | select(.provider_task_id=="unanchored-task")][0].action_capabilities.tmux_attach.supported == false) and
      ([.rows[] | select(.provider_task_id=="unanchored-task")][0].diagnostic_evidence | any(.reason=="unanchored-explicit-link")) and
      ([.rows[] | select(.task_key | startswith("launch:"))] | length == 1) and
      ([.rows[] | select(.task_key | startswith("tmux:"))] | length == 3) and
      ([.rows[] | select(.cwd=="/tmp/shared" and .provider_task_id != null)] | length >= 10) and
      (.source_errors | any(.source=="registry" and (.error|startswith("invalid-json:")))) and
      (.source_errors | any(.source=="registry" and .error=="invalid-control-owner")) and
      (all(.rows[]; has("title"))) and
      ([.rows[].action_capabilities | keys] | all(. == ["app_open","cctrl_restore","handoff","tmux_attach"]))
    ' <<< "$out" >/dev/null || fail "task inventory schema, fusion, state, or capability truth table is wrong: $out"

    apps="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" CCTRL_CODEX_STATE_DB="$codex_home/state_5.sqlite" \
        "$ROOT/cctrl" session app-ls --json)"
    all_apps="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" CCTRL_CODEX_STATE_DB="$codex_home/state_5.sqlite" \
        "$ROOT/cctrl" session app-ls --all --json)"
    jq -e 'all(.[]; .registered_by_cctrl == true and .lifecycle_state != "archived") and (any(.[]; .session_id=="app-task"))' <<< "$apps" >/dev/null \
        || fail "app-ls default is not the registered Codex task filter"
    jq -e 'any(.[]; .session_id=="discovery-a") and any(.[]; .session_id=="archive-task")' <<< "$all_apps" >/dev/null \
        || fail "app-ls --all omitted discovery-only or archived tasks"
    local human_apps human_all_apps
    human_apps="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" CCTRL_CODEX_STATE_DB="$codex_home/state_5.sqlite" \
        "$ROOT/cctrl" session app-ls)"
    human_all_apps="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" CCTRL_CODEX_STATE_DB="$codex_home/state_5.sqlite" \
        "$ROOT/cctrl" session app-ls --all)"
    [[ "$human_apps" == *"app-owned"* && "$human_apps" == *"cctrl-owned"* && "$human_apps" == *"conflict"* && "$human_apps" == *"unknown"* ]] \
        || fail "app-ls human mode did not render ownership-derived states: $human_apps"
    [[ "$human_all_apps" == *"archived"* ]] || fail "app-ls --all human mode omitted archived state"

    rm -f "$codex_home/state_5.sqlite"
    unavailable="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" CCTRL_CODEX_STATE_DB="$codex_home/state_5.sqlite" \
        "$ROOT/cctrl" task ls --json)"
    jq -e '(.rows|length)>0 and .source_status.codex_provider=="unavailable" and ([.rows[]|select(.provider_task_id=="app-task")][0].action_capabilities.app_open.reason=="provider-unavailable")' <<< "$unavailable" >/dev/null \
        || fail "provider source failure erased healthy rows or did not close capabilities"

    local first_data="$root/first-data" first_meta="$root/first-meta" first_codex="$root/first-codex"
    mkdir -p "$first_meta" "$first_codex"
    PATH="$bin:$PATH" CCTRL_DATA_DIR="$first_data" CCTRL_HOST_ID_FILE="$first_data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$first_meta" CODEX_HOME="$first_codex" CCTRL_CODEX_STATE_DB="$first_codex/missing.sqlite" \
        "$ROOT/cctrl" task ls --json > "$root/first.json"
    [[ -f "$first_data/host-id" ]] || fail "task inventory did not initialize durable host id"
    jq -e '.host_id_initialized==true' "$root/first.json" >/dev/null || fail "host-id initialization was not reported"

    local bad_meta="$root/not-a-directory" failbin="$root/failbin"
    printf x > "$bad_meta"; mkdir -p "$failbin"
    cat > "$failbin/tmux" <<'SH'
#!/usr/bin/env bash
exit 9
SH
    chmod +x "$failbin/tmux"
    rc=0
    PATH="$failbin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$bad_meta" CODEX_HOME="$first_codex" CCTRL_CODEX_STATE_DB="$first_codex/missing.sqlite" \
        "$ROOT/cctrl" task ls --json >/dev/null || rc=$?
    [[ "$rc" -eq 69 ]] || fail "total source failure should exit 69, got $rc"
    rc=0
    PATH="$failbin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$bad_meta" CODEX_HOME="$first_codex" CCTRL_CODEX_STATE_DB="$first_codex/missing.sqlite" \
        "$ROOT/cctrl" session app-ls --json >/dev/null || rc=$?
    [[ "$rc" -eq 69 ]] || fail "app-ls JSON swallowed total source failure (rc=$rc)"
    rc=0
    PATH="$failbin:$PATH" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_SESSION_METADATA_DIR="$bad_meta" CODEX_HOME="$first_codex" CCTRL_CODEX_STATE_DB="$first_codex/missing.sqlite" \
        "$ROOT/cctrl" session app-ls >/dev/null || rc=$?
    [[ "$rc" -eq 69 ]] || fail "app-ls human mode swallowed total source failure (rc=$rc)"
    echo "ok: task inventory is provider-neutral, stable-identity fused, capability explicit, partial, and read-only"
}
