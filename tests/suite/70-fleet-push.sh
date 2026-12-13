# shellcheck shell=bash

test_fleet_sorts_by_recency_across_hosts() {
    local bin="$TMPDIR/fleet-sort-bin"
    local root="$TMPDIR/fleet-sort-root"
    local fix="$TMPDIR/fleet-sort-fix"
    mkdir -p "$bin" "$fix"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    make_fleet_ssh "$bin/ssh"
    fleet_rootcopy "$root" '{"hA":{"hostname":"a.invalid","user":""},"hB":{"hostname":"b.invalid","user":""}}'
    printf '[{"name":"newest","dir":"/n","state":"working","attached":false,"last_active":"2026-06-30T00:00:00Z"}]\n' > "$fix/a.invalid.json"
    printf '[{"name":"older","dir":"/o","state":"idle","attached":false,"last_active":"2025-01-01T00:00:00Z"}]\n' > "$fix/b.invalid.json"

    local out first second
    out="$(PATH="$bin:$PATH" FLEET_FIXTURES="$fix" CCTRL_TEST_HOSTNAME=fleet-local.example \
        "$root/cctrl" fleet --json)"
    # Sessions with a real last_active sort first, most-recent first.
    first="$(printf '%s' "$out" | jq -r '[.[] | select(.host == "hA" or .host == "hB")][0].host')"
    second="$(printf '%s' "$out" | jq -r '[.[] | select(.host == "hA" or .host == "hB")][1].host')"
    [[ "$first" == "hA" ]] || fail "most-recent host should sort first (got $first)"
    [[ "$second" == "hB" ]] || fail "older host should sort after newer (got $second)"
    echo "ok: fleet sorts by last-active across hosts"
}

test_fleet_offline_host_non_fatal() {
    local bin="$TMPDIR/fleet-offline-bin"
    local root="$TMPDIR/fleet-offline-root"
    local fix="$TMPDIR/fleet-offline-fix"
    mkdir -p "$bin" "$fix"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    make_fleet_ssh "$bin/ssh"
    fleet_rootcopy "$root" '{"ms":{"hostname":"offline.invalid","user":""}}'

    local out rc=0
    out="$(PATH="$bin:$PATH" FLEET_FIXTURES="$fix" CCTRL_TEST_HOSTNAME=fleet-local.example \
        "$root/cctrl" fleet --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "fleet must exit 0 even when a host is unreachable (rc=$rc)"
    local offhost
    offhost="$(printf '%s' "$out" | jq -r '.[] | select(.offline == true) | .host')"
    [[ "$offhost" == "ms" ]] || fail "unreachable host should be marked offline (got '$offhost')"

    # Human table also shows the offline marker and still exits 0.
    local human
    human="$(PATH="$bin:$PATH" FLEET_FIXTURES="$fix" CCTRL_TEST_HOSTNAME=fleet-local.example \
        "$root/cctrl" fleet)" || fail "fleet (human) must exit 0 with an offline host"
    assert_contains "$human" "offline"
    echo "ok: fleet tolerates an offline host (exit 0, marked offline)"
}

test_fleet_version_skew_missing_fields() {
    local bin="$TMPDIR/fleet-skew-bin"
    local root="$TMPDIR/fleet-skew-root"
    local fix="$TMPDIR/fleet-skew-fix"
    mkdir -p "$bin" "$fix"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    make_fleet_ssh "$bin/ssh"
    fleet_rootcopy "$root" '{"hOld":{"hostname":"old.invalid","user":""}}'
    # Older cctrl: rows lack last_active AND state entirely.
    printf '[{"name":"legacy","dir":"/legacy"}]\n' > "$fix/old.invalid.json"

    local out rc=0
    out="$(PATH="$bin:$PATH" FLEET_FIXTURES="$fix" CCTRL_TEST_HOSTNAME=fleet-local.example \
        "$root/cctrl" fleet --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "fleet must not crash on version-skew rows (rc=$rc)"
    # Missing fields defaulted to null (never absent -> never crash the merge).
    local la st
    la="$(printf '%s' "$out" | jq -r '.[] | select(.host == "hOld") | .last_active')"
    st="$(printf '%s' "$out" | jq -r '.[] | select(.host == "hOld") | .state')"
    [[ "$la" == "null" ]] || fail "missing last_active should default to null (got '$la')"
    [[ "$st" == "null" ]] || fail "missing state should default to null (got '$st')"

    # Human table renders those cells as '-'.
    local human
    human="$(PATH="$bin:$PATH" FLEET_FIXTURES="$fix" CCTRL_TEST_HOSTNAME=fleet-local.example \
        "$root/cctrl" fleet)" || fail "fleet (human) must render skew rows without crashing"
    assert_contains "$human" "legacy"
    assert_contains "$human" "hOld"
    # The legacy row's state/last-active columns are '-'.
    local legacy_line
    legacy_line="$(printf '%s\n' "$human" | grep legacy || true)"
    assert_contains "$legacy_line" "-"
    echo "ok: fleet tolerates version-skew (missing last_active/state -> '-')"
}

test_fleet_v2_provider_neutral_federation() {
    local root="$TMPDIR/fleet-v2-root" bin="$TMPDIR/fleet-v2-bin" fix="$TMPDIR/fleet-v2-fix"
    local data="$TMPDIR/fleet-v2-data" meta="$TMPDIR/fleet-v2-meta" codex="$TMPDIR/fleet-v2-codex"
    rm -rf "$root" "$bin" "$fix" "$data" "$meta" "$codex"
    mkdir -p "$bin" "$fix" "$data" "$meta" "$codex"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    make_fleet_ssh "$bin/ssh"
    fleet_rootcopy "$root" '{
      "new":{"hostname":"new.invalid","user":"","federation_host_id":"fed-new","remote_host_id":"remote-new"},
      "old":{"hostname":"old.invalid","user":""},
      "bad":{"hostname":"bad.invalid","user":"","federation_host_id":"fed-bad","remote_host_id":null},
      "invalidrow":{"hostname":"invalidrow.invalid","user":"","federation_host_id":"fed-invalidrow","remote_host_id":null},
      "wrong":{"hostname":"wrong.invalid","user":"","federation_host_id":"fed-wrong","remote_host_id":null},
      "partial":{"hostname":"partial.invalid","user":"","federation_host_id":"fed-partial","remote_host_id":"remote-partial"},
      "duplicate":{"hostname":"duplicate.invalid","user":"","federation_host_id":"fed-duplicate","remote_host_id":"remote-duplicate"},
      "mismatch":{"hostname":"mismatch.invalid","user":"","federation_host_id":"fed-mismatch","remote_host_id":"expected-remote"},
      "large":{"hostname":"large.invalid","user":"","federation_host_id":"fed-large","remote_host_id":"remote-large"},
      "off":{"hostname":"offline.invalid","user":"","federation_host_id":"fed-offline","remote_host_id":null}
    }'
    cat > "$fix/new.invalid.task.stdout" <<'JSON'
{"schema_version":2,"host_id":"remote-new","capabilities":{"task_list":{"supported":true,"reason":"available"}},"source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[
 {"task_key":"provider:codex:remote-new:same-id","provider":"codex","provider_task_id":"same-id","host_id":"remote-new","origin":"codex-app","execution_runtime":"app-server","control_owner":"app","lifecycle_state":"active","registered_by_cctrl":false,"launched_by_cctrl":false,"recency":"2026-09-17T12:00:00Z","cwd":"/new","display_title":"Native app","action_capabilities":{"app_open":{"supported":true,"reason":"available"},"tmux_attach":{"supported":false,"reason":"no-live-cctrl-tmux-owner"},"handoff":{"supported":false,"reason":"not-implemented"},"cctrl_restore":{"supported":false,"reason":"not-implemented"}}},
 {"task_key":"provider:codex:remote-new:tmux-id","provider":"codex","provider_task_id":"tmux-id","host_id":"remote-new","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","registered_by_cctrl":true,"launched_by_cctrl":true,"recency":"2026-09-17T11:00:00Z","cwd":"/tmux","display_title":"Managed tmux","tmux_session":"TMUX--managed","action_capabilities":{"app_open":{"supported":false,"reason":"owned-by-cctrl"},"tmux_attach":{"supported":true,"reason":"available"},"handoff":{"supported":false,"reason":"not-implemented"},"cctrl_restore":{"supported":false,"reason":"not-implemented"}}}
]}
JSON
    sed 's/remote-new/unexpected-remote/g' "$fix/new.invalid.task.stdout" > "$fix/mismatch.invalid.task.stdout"
    python3 - "$fix/large.invalid.task.stdout" <<'PY'
import json,sys
rows=[]
for i in range(1200):
    rows.append({"task_key":f"provider:codex:remote-large:large-{i}","provider":"codex","provider_task_id":f"large-{i}","host_id":"remote-large","origin":"unknown","execution_runtime":"unknown","control_owner":"unknown","lifecycle_state":"unknown","registered_by_cctrl":False,"launched_by_cctrl":False,"recency":None,"cwd":"/large","display_title":"x"*256,"action_capabilities":{"app_open":{"supported":False,"reason":"unknown"},"tmux_attach":{"supported":False,"reason":"unknown"},"handoff":{"supported":False,"reason":"not-implemented"},"cctrl_restore":{"supported":False,"reason":"not-implemented"}}})
doc={"schema_version":2,"host_id":"remote-large","capabilities":{"task_list":{"supported":True,"reason":"available"}},"source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":rows}
open(sys.argv[1],"w",encoding="utf-8").write(json.dumps(doc)+"\n")
PY
    cat > "$fix/partial.invalid.task.stdout" <<'JSON'
{"schema_version":2,"host_id":"remote-partial","capabilities":{"task_list":{"supported":true,"reason":"available"}},"source_status":{"registry":"available","tmux":"available","codex_provider":"unavailable"},"source_errors":[{"source":"codex-provider","status":"unavailable","error":"state-db-not-found"}],"rows":[{"task_key":"tmux:remote-partial:$1","provider":"unknown","provider_task_id":null,"host_id":"remote-partial","origin":"unknown","execution_runtime":"tmux","control_owner":"unknown","lifecycle_state":"active","registered_by_cctrl":false,"launched_by_cctrl":false,"recency":null,"cwd":"/partial","display_title":"partial-tmux","action_capabilities":{"app_open":{"supported":false,"reason":"provider-unavailable"},"tmux_attach":{"supported":false,"reason":"no-live-cctrl-tmux-owner"},"handoff":{"supported":false,"reason":"not-implemented"},"cctrl_restore":{"supported":false,"reason":"not-implemented"}}}]}
JSON
    cat > "$fix/duplicate.invalid.task.stdout" <<'JSON'
{"schema_version":2,"host_id":"remote-duplicate","capabilities":{"task_list":{"supported":true,"reason":"available"}},"source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[{"task_key":"provider:codex:remote-duplicate:same-id","provider":"codex","provider_task_id":"same-id","host_id":"remote-duplicate","origin":"unknown","execution_runtime":"unknown","control_owner":"unknown","lifecycle_state":"unknown","registered_by_cctrl":false,"launched_by_cctrl":false,"recency":"not-a-standard-date","cwd":"/duplicate","display_title":"Same id, other host","action_capabilities":{"app_open":{"supported":false,"reason":"unknown"},"tmux_attach":{"supported":false,"reason":"unknown"},"handoff":{"supported":false,"reason":"not-implemented"},"cctrl_restore":{"supported":false,"reason":"not-implemented"}}}]}
JSON
    printf '[{"name":"legacy","dir":"/legacy","state":"idle","attached":false,"last_active":null,"session_id":"legacy-session"}]\n' > "$fix/old.invalid.json"
    printf '\033[31mUnknown command: task\033[0m\nUsage: cctrl <command>\n' > "$fix/old.invalid.task.stdout"
    printf '1\n' > "$fix/old.invalid.task.status"
    printf '{definitely not json\n' > "$fix/bad.invalid.task.stdout"
    printf '[{"name":"must-not-fallback"}]\n' > "$fix/bad.invalid.json"
    printf '%s\n' '{"schema_version":2,"host_id":"remote-invalid","capabilities":{},"source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[{"task_key":"bad","provider":"codex","origin":"unknown","execution_runtime":"unknown","control_owner":"app","lifecycle_state":"active","action_capabilities":{}}]}' > "$fix/invalidrow.invalid.task.stdout"
    printf '[{"name":"invalid-row-must-not-fallback"}]\n' > "$fix/invalidrow.invalid.json"
    printf 'Unknown command: task\nUsage: cctrl <command>\n' > "$fix/wrong.invalid.task.stdout"
    printf 'warning\n' > "$fix/wrong.invalid.task.stderr"
    printf '1\n' > "$fix/wrong.invalid.task.status"
    printf '[{"name":"must-not-fallback-either"}]\n' > "$fix/wrong.invalid.json"

    local before after out legacy human
    before="$(live_data_manifest)"
    out="$(PATH="$(_test_path "$bin")" FLEET_FIXTURES="$fix" CCTRL_DATA_DIR="$data" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" CODEX_HOME="$codex" \
        CCTRL_CODEX_STATE_DB="$codex/missing.sqlite" "$root/cctrl" fleet --json-v2)" || fail "fleet v2 failed"
    after="$(live_data_manifest)"
    assert_live_store_unchanged "$before" "$after" "fleet v2 tests changed the real cctrl live store" TMUX--managed
    jq -e '
      (keys == ["capabilities","error","rows","schema_version","status"]) and
      .schema_version == 2 and .status == "partial" and
      ([.rows[] | select(.host=="new" and .provider_task_id=="same-id")] | length == 1) and
      ([.rows[] | select(.host=="duplicate" and .provider_task_id=="same-id")] | length == 1) and
      ([.rows[] | select(.host=="new" and .provider_task_id=="tmux-id")][0].action_hint == "tmux-attach") and
      ([.rows[] | select(.host=="new" and .provider_task_id=="same-id")][0].action_hint == "app-open") and
      ([.rows[] | select(.host=="old")][0].remote_schema_version == 1) and
      ([.rows[] | select(.host=="old")][0].host_identity_state == "identity-uninitialized") and
      ([.rows[] | select(.host=="partial")][0].remote_status == "partial") and
      ([.rows[] | select(.host=="mismatch")][0] |
        .host_marker == true and .remote_status == "identity-conflict" and .remote_error.code == "remote-host-id-mismatch") and
      ([.rows[] | select(.host=="mismatch" and .provider_task_id!=null)] | length == 0) and
      ([.rows[] | select(.host=="bad")][0].remote_status == "malformed") and
      ([.rows[] | select(.host=="bad" and .name=="must-not-fallback")] | length == 0) and
      ([.rows[] | select(.host=="invalidrow")][0].remote_status == "malformed") and
      ([.rows[] | select(.host=="invalidrow" and .name=="invalid-row-must-not-fallback")] | length == 0) and
      ([.rows[] | select(.host=="wrong")][0].remote_status == "unavailable") and
      ([.rows[] | select(.host=="wrong" and .name=="must-not-fallback-either")] | length == 0) and
      ([.rows[] | select(.host=="large")] | length == 1200) and
      ([.rows[] | select(.host=="off")][0].offline == true) and
      (all(.rows[]; has("name") and has("host") and has("managed") and has("agent") and has("claude") and has("model") and has("dir") and has("state") and has("attached") and has("remote_control") and has("bridge") and has("session_id") and has("transcript") and has("last_active") and has("purpose") and has("created_at") and has("peer") and has("display_label")))
    ' <<< "$out" >/dev/null || fail "fleet v2 ownership, compatibility, or failure envelope is wrong: $out"

    legacy="$(PATH="$(_test_path "$bin")" FLEET_FIXTURES="$fix" CCTRL_DATA_DIR="$data" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" CODEX_HOME="$codex" \
        CCTRL_CODEX_STATE_DB="$codex/missing.sqlite" "$root/cctrl" fleet --json)"
    jq -e 'type=="array" and any(.[]; .host=="new") and any(.[]; .host=="old")' <<< "$legacy" >/dev/null \
        || fail "fleet --json no longer returns the compatibility array"
    human="$(PATH="$(_test_path "$bin")" FLEET_FIXTURES="$fix" CCTRL_DATA_DIR="$data" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" CODEX_HOME="$codex" \
        CCTRL_CODEX_STATE_DB="$codex/missing.sqlite" "$root/cctrl" fleet)"
    assert_contains "$human" "OWNER"
    assert_contains "$human" "RUNTIME"
    assert_contains "$human" "ORIGIN"
    assert_contains "$human" "app-open"
    assert_contains "$human" "tmux-attach"
    local native_line
    native_line="$(printf '%s\n' "$human" | grep 'Native app' || true)"
    assert_contains "$native_line" "active"
    assert_not_contains "$native_line" " ok "

    # Host ids are initialized atomically for new registrations, survive alias
    # changes, and legacy registrations migrate only on explicit refresh.
    local host_data="$TMPDIR/fleet-v2-host-data" first_id renamed_id
    rm -rf "$host_data"; mkdir -p "$host_data"
    PATH="$(_test_path "$bin")" CCTRL_DATA_DIR="$host_data" CCTRL_HOSTS_FILE="$host_data/hosts.json" "$root/cctrl" host add alpha new.invalid >/dev/null
    first_id="$(jq -r '.alpha.federation_host_id' "$host_data/hosts.json")"
    [[ "$first_id" =~ ^[0-9a-f]{32}$ ]] || fail "host add did not create a federation id"
    [[ "$(stat -f %Lp "$host_data/hosts.json")" == 600 ]] || fail "host registry is not private"
    PATH="$(_test_path "$bin")" CCTRL_DATA_DIR="$host_data" CCTRL_HOSTS_FILE="$host_data/hosts.json" "$root/cctrl" host rename alpha beta >/dev/null
    renamed_id="$(jq -r '.beta.federation_host_id' "$host_data/hosts.json")"
    [[ "$first_id" == "$renamed_id" ]] || fail "alias rename changed federation identity"
    printf '{"legacy":{"hostname":"new.invalid","user":""}}\n' > "$host_data/hosts.json"
    PATH="$(_test_path "$bin")" FLEET_FIXTURES="$fix" CCTRL_DATA_DIR="$host_data" CCTRL_HOSTS_FILE="$host_data/hosts.json" \
        "$root/cctrl" host refresh-identity legacy >/dev/null
    jq -e '.legacy.federation_host_id | test("^[0-9a-f]{32}$")' "$host_data/hosts.json" >/dev/null \
        || fail "refresh-identity did not initialize legacy registration"
    [[ "$(jq -r '.legacy.remote_host_id' "$host_data/hosts.json")" == remote-new ]] \
        || fail "refresh-identity did not map authoritative remote host id"
    local identity_before identity_after identity_rc=0
    jq '.legacy.remote_host_id="different-remote"' "$host_data/hosts.json" > "$host_data/hosts.tmp"
    mv "$host_data/hosts.tmp" "$host_data/hosts.json"
    identity_before="$(shasum -a 256 "$host_data/hosts.json" | awk '{print $1}')"
    PATH="$(_test_path "$bin")" FLEET_FIXTURES="$fix" CCTRL_DATA_DIR="$host_data" CCTRL_HOSTS_FILE="$host_data/hosts.json" \
        "$root/cctrl" host refresh-identity legacy >/dev/null 2>&1 || identity_rc=$?
    (( identity_rc != 0 )) || fail "refresh-identity replaced an immutable remote identity"
    identity_after="$(shasum -a 256 "$host_data/hosts.json" | awk '{print $1}')"
    [[ "$identity_before" == "$identity_after" ]] || fail "failed identity refresh mutated the host registration"

    # The helper enforces a whole-process timeout and emits a structured marker.
    local timeout_hosts="$TMPDIR/fleet-timeout-hosts.json" timeout_results="$TMPDIR/fleet-timeout-results" timeout_path
    printf '{"slow":{"hostname":"slow.invalid","user":"","federation_host_id":"fed-slow","remote_host_id":null}}\n' > "$timeout_hosts"
    rm -rf "$timeout_results"
    timeout_path="$(PATH="$(_test_path "$bin")" FLEET_FIXTURES="$fix" python3 "$ROOT/lib/cctrl_fleet_collect.py" collect \
        --hosts-file "$timeout_hosts" --output-dir "$timeout_results" --workers 4 --timeout .1)" || fail "timeout collector crashed"
    jq -e '.status=="timeout" and .error.code=="timeout"' "$timeout_path" >/dev/null \
        || fail "timed-out worker did not emit a structured timeout envelope"
    [[ -f "$timeout_results/host-00000/task.stdout" && -f "$timeout_results/host-00000/task.stderr" && -f "$timeout_results/host-00000/task.status" ]] \
        || fail "collector did not isolate stdout/stderr/status for the timed-out host"

    local empty_root="$TMPDIR/fleet-v2-empty-root" empty_data="$TMPDIR/fleet-v2-empty-data"
    rm -rf "$empty_root" "$empty_data"; mkdir -p "$empty_root/lib" "$empty_data"
    cp "$ROOT/cctrl" "$empty_root/cctrl"; chmod +x "$empty_root/cctrl"
    cp "$ROOT/lib/cctrl_fleet_collect.py" "$empty_root/lib/cctrl_fleet_collect.py"
    PATH="$(_test_path "$bin")" CCTRL_DATA_DIR="$empty_data" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_HOST_ID_FILE="$empty_data/host-id" CODEX_HOME="$codex" CCTRL_CODEX_STATE_DB="$codex/missing.sqlite" \
        "$empty_root/cctrl" fleet --json-v2 >/dev/null
    [[ ! -e "$empty_root/data/hosts.json" ]] || fail "fleet listing initialized host registry identity state"
    echo "ok: fleet v2 federates provider-neutral tasks with stable host identity and exact legacy fallback"
}

test_session_say_submit_and_no_submit() {
    # `session say` pastes an exact body into a live tmux session and submits
    # with Enter by default; --no-submit pastes without pressing Enter. It never
    # touches mailbox state. The pane runs codex (fake ps, pane pid 12345) with a
    # benign capture, so readiness passes without --force-busy.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local log="$TMPDIR/say-submit.log" out
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --json -- "hello there")"
    printf '%s\n' "$out" | jq -e '.ok == true and .session == "TMUX--demo" and .submitted == true and .status == "ok"' >/dev/null \
        || fail "expected session say submit ok result"
    assert_contains "$(cat "$log")" "BUFFER hello there"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-say-TMUX--demo-"
    assert_contains "$(cat "$log")" "send-keys -t =TMUX--demo: Enter"
    # No mailbox file is created or touched by a direct say.
    [[ ! -e "$TMPDIR/data/messages.jsonl" ]] || fail "session say must not write messages.jsonl"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --no-submit --json -- "no enter please")"
    printf '%s\n' "$out" | jq -e '.ok == true and .submitted == false and .status == "ok"' >/dev/null \
        || fail "expected session say --no-submit result"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-say-TMUX--demo-"
    assert_not_contains "$(cat "$log")" "send-keys -t TMUX--demo Enter"

    echo "ok: session say pastes with Enter by default and honors --no-submit"
}

test_session_say_body_file_preserves_newlines() {
    # --body-file PATH and --body-file - preserve multi-line bodies including the
    # trailing newline (sentinel-guarded read, same as mailbox bodies).
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local log="$TMPDIR/say-body.log" bf="$TMPDIR/say-body.txt" out
    printf 'line one\nline two\n' > "$bf"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --body-file "$bf" --no-submit --json)"
    printf '%s\n' "$out" | jq -e '.ok == true' >/dev/null || fail "expected --body-file paste ok"
    assert_contains "$(cat "$log")" "BUFFER line one"
    assert_contains "$(cat "$log")" "line two"

    : > "$log"
    out="$(printf 'from stdin\ntrailing newline kept\n' | PATH="$TMPDIR:$PATH" TMUX_LOG="$log" \
        TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --body-file - --no-submit --json)"
    printf '%s\n' "$out" | jq -e '.ok == true' >/dev/null || fail "expected stdin body paste ok"
    assert_contains "$(cat "$log")" "BUFFER from stdin"

    echo "ok: session say --body-file (PATH and -) preserves multi-line bodies and trailing newline"
}

test_session_say_long_body_bracketed_exact() {
    # A long multi-line body must reach the pane as ONE bracketed paste with LF
    # preserved (-p -r); a plain paste turns every newline into Enter, which
    # split and mostly dropped long messages in Claude Code.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local log="$TMPDIR/say-long.log" bf="$TMPDIR/say-long.txt" raw="$TMPDIR/say-long.raw" out i
    for (( i = 0; i < 600; i++ )); do
        printf 'row %03d — ünïcødé ✓ "q" '\''s'\'' $HOME `bt` \\ back\ttab\n' "$i"
    done > "$bf"
    printf 'no trailing newline' >> "$bf"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_BUFFER_FILE="$raw" \
        TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --body-file "$bf" --json)"
    printf '%s\n' "$out" | jq -e '.ok == true and .submitted == true' >/dev/null \
        || fail "expected long session say to submit: $out"
    cmp -s "$bf" "$raw" || fail "long say body was not loaded byte-for-byte"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-say-TMUX--demo-"
    assert_contains "$(cat "$log")" "send-keys -t =TMUX--demo: Enter"

    echo "ok: session say delivers a long multi-line body exactly as one bracketed paste"
}

test_tmux_paste_buffer_names_unique_per_invocation() {
    # Concurrent senders in the same second must never share a buffer name, or
    # one pastes the other's text and then deletes it mid-paste.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    # One log per sender: the fake tmux writes each argument separately, so a
    # shared log interleaves concurrent lines.
    local names i
    for i in 1 2 3 4; do
        PATH="$TMPDIR:$PATH" TMUX_LOG="$TMPDIR/say-concurrent.$i.log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
            "$ROOT/cctrl" session say TMUX--demo --no-submit --json -- "msg $i" > "$TMPDIR/say-concurrent.$i.out" &
    done
    wait
    names="$(cat "$TMPDIR"/say-concurrent.*.log | grep -o 'paste-buffer -p -r -b cctrl-say-TMUX--demo-[^ ]*' | sort)"
    [[ "$(printf '%s\n' "$names" | wc -l | tr -d ' ')" == 4 ]] \
        || fail "expected 4 pastes, got: $names; outputs: $(cat "$TMPDIR"/say-concurrent.*.out)"
    [[ "$(printf '%s\n' "$names" | sort -u | wc -l | tr -d ' ')" == 4 ]] || fail "paste buffer names collided: $names"

    echo "ok: concurrent session say invocations use distinct tmux buffers"
}

test_peer_push_gate_blocks_every_path() {
    # Plan 110 T1/T3/T4 (stubbed tmux): with no bell for the recipient, no
    # delivery path pushes. Each returns rc 0, reports queued-only /
    # sent-and-queued with delivery_reason recipient-not-doorbell-enabled,
    # and leaves the mail queued with no nudge recorded.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/push-gate-data" log="$TMPDIR/push-gate-tmux.log" out err rc id
    : > "$log"
    setup_delivery_peers "$data"
    rm -f "$data/doorbell.json"
    local -a env=(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data")

    rc=0; out="$(env "${env[@]}" "$ROOT/cctrl" peer send comet --from orchestrator --deliver --json -- "gate send")" || rc=$?
    [[ $rc -eq 0 ]] || fail "send --deliver to a non-bell peer must exit 0, got $rc"
    jq -e '.ok == true and .outcome == "sent-and-queued" and .delivered == false
        and .delivery_reason == "recipient-not-doorbell-enabled" and (.warning | contains("not doorbell-enabled"))
        and (.outcome != "sent-and-nudged")' <<< "$out" >/dev/null || fail "send --deliver: expected queued-only outcome: $out"
    err="$(env "${env[@]}" "$ROOT/cctrl" peer send comet --from orchestrator --deliver -- "gate send text" 2>&1 >/dev/null)"
    assert_contains "$err" "not doorbell-enabled"

    rc=0; out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)" || rc=$?
    [[ $rc -eq 0 ]] || fail "deliver to a non-bell peer must exit 0, got $rc"
    jq -e '.results[0].status == "queued-only" and .results[0].reason == "recipient-not-doorbell-enabled"' <<< "$out" >/dev/null || fail "deliver: $out"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --dry-run --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "deliver --dry-run must show the gate: $out"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --force-busy --no-submit --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "--force-busy/--no-submit must not override the gate: $out"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver --all --json)"
    jq -e '[.results[] | select(.peer == "comet")][0].status == "queued-only"' <<< "$out" >/dev/null || fail "deliver --all: $out"
    id="$(jq -r 'select(.to == "comet") | .id' "$data/messages.jsonl" | head -1)"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --inline "$id" --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "deliver --inline: $out"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer nudge comet --json)"
    jq -e '[.. | objects | select(.peer? == "comet") | .status][0] == "queued-only"' <<< "$out" >/dev/null || fail "nudge: $out"

    # reply: default, --deliver and --no-deliver all queue; both flags is 64.
    env "${env[@]}" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "please reply" >/dev/null
    env "${env[@]}" "$ROOT/cctrl" peer recv --all --as orchestrator --json >/dev/null
    id="$(jq -r 'select(.to == "orchestrator") | .id' "$data/messages.jsonl" | tail -1)"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer reply "$id" --as orchestrator --no-ack --json -- "reply default")"
    jq -e '.ok == true and .outcome == "sent-and-queued" and .delivery_reason == "recipient-not-doorbell-enabled"' <<< "$out" >/dev/null || fail "reply default: $out"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer reply "$id" --as orchestrator --no-ack --deliver --json -- "reply deliver")"
    jq -e '.outcome == "sent-and-queued" and .delivery_reason == "recipient-not-doorbell-enabled"' <<< "$out" >/dev/null || fail "reply --deliver: $out"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer reply "$id" --as orchestrator --no-ack --no-deliver --json -- "reply queue")"
    jq -e '.outcome == "sent-and-queued" and .delivery_reason == "no-deliver"' <<< "$out" >/dev/null || fail "reply --no-deliver: $out"
    rc=0; env "${env[@]}" "$ROOT/cctrl" peer reply "$id" --as orchestrator --deliver --no-deliver --json -- "x" >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 64 ]] || fail "reply --deliver --no-deliver must exit 64, got $rc"

    # MCP send_message: ok:true, outcome sent-and-queued.
    out="$(jq -cn '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"send_message",arguments:{to:"comet",body:"mcp gate"}}}' \
        | env "${env[@]}" "$ROOT/cctrl" peer mcp --as orchestrator)"
    jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.outcome == "sent-and-queued"
        and .result.structuredContent.data.delivery_reason == "recipient-not-doorbell-enabled"' <<< "$out" >/dev/null || fail "MCP send_message: $out"

    # A malformed doorbell.json and a bell for someone else also push nothing.
    printf '{not json' > "$data/doorbell.json"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "malformed doorbell.json must not push: $out"
    enable_delivery_bell "$data" someone-else
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "a bell for another peer must not push: $out"
    # .peers/.roles entries must be single-word strings: "a comet" or an
    # object value naming comet matches nothing.
    jq -n '{enabled:true, peers:["someone comet"], roles:["x orchestrator"], deliver_default_roles:[]}' > "$data/doorbell.json"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "a space-joined .peers entry must not enable comet: $out"
    jq -n '{enabled:true, peers:{a:"comet"}, deliver_default_roles:[]}' > "$data/doorbell.json"
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "queued-only"' <<< "$out" >/dev/null || fail "an object .peers must not enable comet: $out"

    assert_not_contains "$(cat "$log")" "paste-buffer"
    assert_not_contains "$(cat "$log")" "load-buffer"
    jq -s -e 'map(select(.to == "comet")) | length > 0 and all(.[]; .status == "queued" and ((.nudge_count // 0) == 0) and ([.history[]? | select(.event == "nudge")] | length == 0))' \
        "$data/messages.jsonl" >/dev/null || fail "gated mail must stay queued with no nudge recorded"

    # Twin: the bell enabled for comet -> exactly one push.
    enable_delivery_bell "$data" comet
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "nudged"' <<< "$out" >/dev/null || fail "an enabled recipient must be nudged: $out"
    [[ "$(grep -c 'paste-buffer' "$log")" -eq 1 ]] || fail "expected exactly one paste for the enabled recipient"
    echo "ok: plan 110 push gate holds every delivery path for a non-doorbell recipient"
}

test_peer_mcp_staging_release_runs_own_tree() {
    # Self-install gate (110 install failure): self-install.sh tests the
    # candidate in $CCTRL_HOME/releases/.tmp-$$ while `current` is still the
    # previous release. `peer mcp` from that staging dir must run its own tree
    # (here: the 110 push gate), not `current`. An installed release still
    # re-points to `current` (plan 110 S8).
    [[ "$CCTRL_HOME" == "$TMPDIR/"* ]] || fail "suite must export a scratch CCTRL_HOME, got $CCTRL_HOME"
    make_fake_tmux "$TMPDIR/tmux"
    local home data="$TMPDIR/mcp-staging-data" log="$TMPDIR/mcp-staging-tmux.log" marker="$TMPDIR/mcp-staging-current.called" out rel
    mkdir -p "$TMPDIR/mcp-staging-home"
    home="$(cd -P "$TMPDIR/mcp-staging-home" && pwd)"  # SCRIPT_DIR is physical
    mkdir -p "$home/releases/old-rel"
    printf '#!/bin/sh\necho "$*" >> "%s"\necho "{\\"ok\\":true,\\"data\\":{\\"outcome\\":\\"stub-current\\"}}"\n' "$marker" > "$home/releases/old-rel/cctrl"
    chmod +x "$home/releases/old-rel/cctrl"
    ln -s releases/old-rel "$home/current"
    for rel in .tmp-4242 new-rel; do
        mkdir -p "$home/releases/$rel"
        cp "$ROOT/cctrl" "$home/releases/$rel/cctrl"; chmod +x "$home/releases/$rel/cctrl"
        cp -R "$ROOT/lib" "$home/releases/$rel/lib"
    done
    : > "$log"
    setup_delivery_peers "$data"
    rm -f "$data/doorbell.json"
    local -a env=(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_HOME="$home")
    local req
    req="$(jq -cn '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"send_message",arguments:{to:"comet",body:"staging gate"}}}')"

    rm -f "$marker"
    out="$(printf '%s\n' "$req" | env "${env[@]}" "$home/releases/.tmp-4242/cctrl" peer mcp --as orchestrator)"
    [[ ! -e "$marker" ]] || fail "peer mcp from releases/.tmp-* ran current/cctrl: $(cat "$marker")"
    jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.outcome == "sent-and-queued"
        and .result.structuredContent.data.delivery_reason == "recipient-not-doorbell-enabled"' <<< "$out" >/dev/null \
        || fail "staging MCP send_message must get the tree-under-test's gate result: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    rm -f "$marker"
    out="$(printf '%s\n' "$req" | env "${env[@]}" "$home/releases/new-rel/cctrl" peer mcp --as orchestrator)"
    [[ -s "$marker" ]] || fail "peer mcp from an installed release must still run current/cctrl (S8): $out"
    echo "ok: peer mcp from a self-install staging dir runs its own tree; installed releases follow current"
}

test_peer_claude_push_ready_fail_closed() {
    # Plan 110 T2 (stubbed tmux): a bell-enabled Claude recipient is pushed to
    # only when every readiness check passes; any doubt defers (rc 0, no paste).
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/push-ready-data" log="$TMPDIR/push-ready-tmux.log" sdir="$TMPDIR/push-ready-sessions" out
    setup_delivery_peers "$data"
    mkdir -p "$TMPDIR/claudeready"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register cq --dir "$TMPDIR/claudeready" --agent claude --session TMUX--cq >/dev/null
    local idle modal draft
    idle="$(printf '%s\n' '● done.' '────────────────────' '❯ ' '────────────────────')"
    modal="$(printf '%s\n' '│ Do you want to proceed?   │' '│ ❯ 1. Yes                  │' '│   2. No                   │')"
    draft="$(printf '%s\n' '────────────────────' '❯ half typed reply' '────────────────────')"
    _ready_case() { # label status capture expected_status [extra env...]
        local label="$1" st="$2" cap="$3" want="$4"; shift 4
        # st is a session status, optionally /TURN (write_claude_session_file).
        rm -rf "$sdir"; [[ "$st" == "-" ]] || write_claude_session_file "$sdir" 12345 "${st%%/*}" "" "$([[ "$st" == */* ]] && printf '%s' "${st#*/}")"
        : > "$log"
        CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send cq --from orchestrator --json -- "ready $label" >/dev/null
        out="$(env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--cq" TMUX_FAKE_CAPTURE_PANE="$cap" \
            CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DATA_DIR="$data" "$@" "$ROOT/cctrl" peer deliver cq --json)" \
            || fail "$label: deliver must exit 0: $out"
        jq -e --arg w "$want" '.results[0].status == $w' <<< "$out" >/dev/null || fail "$label: expected $want: $out"
        if [[ "$want" == "deferred" ]]; then
            assert_not_contains "$(cat "$log")" "paste-buffer"
        else
            [[ "$(grep -c 'paste-buffer' "$log")" -eq 1 ]] || fail "$label: expected one paste"
        fi
    }
    _ready_case busy busy "$idle" deferred
    # status shell = idle main loop with background Bash tasks: ready only when
    # every other check passes; an unknown status still defers (fail closed).
    _ready_case shell-modal shell "$modal" deferred
    _ready_case shell-draft shell "$draft" deferred
    _ready_case unknown-status zzz "$idle" deferred
    jq -e '.results[0].reason == "claude status zzz"' <<< "$out" >/dev/null || fail "unknown-status: wrong reason: $out"
    _ready_case modal idle "$modal" deferred
    _ready_case draft idle "$draft" deferred
    _ready_case copy-mode idle "$idle" deferred TMUX_FAKE_PANE_IN_MODE=1
    _ready_case capture-fail idle "$idle" deferred TMUX_FAKE_CAPTURE_FAIL=1
    _ready_case empty-capture idle "" deferred
    _ready_case no-session-file - "$idle" deferred
    _ready_case detectors-off idle "$modal" deferred CCTRL_STATE_DETECT_BLOCKED_DIALOG=0 CCTRL_STATE_DETECT_UNSENT_DRAFT=0
    # The transcript is fail-closed too: waiting on a question, missing, or
    # unreadable all defer.
    _ready_case waiting-input idle/question "$idle" deferred
    jq -e '.results[0].reason == "waiting for input"' <<< "$out" >/dev/null || fail "waiting-input: wrong reason: $out"
    _ready_case no-transcript idle/none "$idle" deferred
    jq -e '.results[0].reason == "transcript unreadable"' <<< "$out" >/dev/null || fail "no-transcript: wrong reason: $out"
    local tfile
    rm -rf "$sdir"; write_claude_session_file "$sdir" 12345 idle
    tfile="$(ls "$CLAUDE_CONFIG_DIR"/projects/fixture/"$(jq -r .sessionId "$sdir/12345.json")".jsonl)"
    chmod 000 "$tfile"
    : > "$log"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send cq --from orchestrator --json -- "ready unreadable" >/dev/null
    out="$(env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--cq" TMUX_FAKE_CAPTURE_PANE="$idle" \
        CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver cq --json)" || { chmod 600 "$tfile"; fail "unreadable: deliver must exit 0: $out"; }
    chmod 600 "$tfile"
    jq -e '.results[0].status == "deferred" and .results[0].reason == "transcript unreadable"' <<< "$out" >/dev/null || fail "unreadable transcript must defer: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    _ready_case idle idle "$idle" nudged
    _ready_case shell-idle shell "$idle" nudged
    # A bell-enabled recipient with no known agent takes the Claude check
    # (fail closed): --force-busy cannot push into a pane that has no idle
    # Claude session file.
    mkdir -p "$TMPDIR/unknownready"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register unk --dir "$TMPDIR/unknownready" --session TMUX--unk >/dev/null
    enable_delivery_bell "$data" comet orchestrator offline cq unk
    rm -rf "$sdir"; mkdir -p "$sdir"; : > "$log"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send unk --from orchestrator --json -- "unknown agent" >/dev/null
    out="$(env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--unk" TMUX_FAKE_CAPTURE_PANE="$idle" \
        CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver unk --force-busy --json)" || fail "unknown agent: deliver must exit 0: $out"
    jq -e '.results[0].status == "deferred"' <<< "$out" >/dev/null || fail "unknown agent + --force-busy must defer: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # send --deliver to a bell-enabled but busy recipient: deferred, rc 0.
    rm -rf "$sdir"; write_claude_session_file "$sdir" 12345 busy
    out="$(env PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--cq" TMUX_FAKE_CAPTURE_PANE="$idle" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send cq --from orchestrator --deliver --json -- "busy")" || fail "deferred send must exit 0"
    jq -e '.ok == true and .outcome == "sent-but-deferred" and .delivered == false' <<< "$out" >/dev/null || fail "busy send: $out"
    echo "ok: plan 110 Claude push readiness is fail-closed"
}

test_peer_push_shares_ring_cap_with_bell() {
    # Direct pushes count against the doorbell ring cap (default 4 per rolling
    # hour per session name), in the same state file as the Stop bell. A push
    # marks what it announced as rung, so the next Stop neither rings nor
    # counts the same mail. At the cap a push is deferred (rc 0, no paste,
    # mailbox untouched, mail queued). Time is injected with CCTRL_NOW_UTC.
    _bell_fixture "$TMPDIR/push-cap"
    # shellcheck disable=SC2154 # _bell_cfg_default is set at top level in 45-doorbell-hooks.sh
    _bell_enable "$_bell_cfg_default"   # roles [orchestrator], no cap key: 4/hour
    make_fake_tmux "$TMPDIR/tmux"
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json" log="$TMPDIR/push-cap-tmux.log" out err rc before s5 idle
    idle="$(printf '%s\n' '● done.' '────────────────────' '❯ ' '────────────────────')"
    write_claude_session_file "$BELL_DIR/sessions" 12345 idle
    : > "$log"
    # The push side: the repo's cctrl (the bell fixture's copy has no lib/),
    # the suite's fake tmux ahead of the bell's stub; the same
    # session_created as the bell sees (BELL_DISPLAY), so `rung` carries over.
    local -a push=(env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--t-a"
        TMUX_FAKE_CAPTURE_PANE="$idle" TMUX_FAKE_SESSION_CREATED=1700000000)
    _push_at() { # time -> peer deliver TMUX--t-a --json into $out
        out="$(CCTRL_NOW_UTC="$1" "${push[@]}" "$ROOT/cctrl" peer deliver TMUX--t-a --json)" || fail "deliver at $1 must exit 0: $out"
    }
    # 1: the bell rings for s1.
    _bell_send TMUX--t-a s1 2026-02-01T10:00:00Z
    CCTRL_NOW_UTC=2026-02-01T10:00:30Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "bell ring 1 must ring (rc=$BELL_RC)"
    # 2: a push for s2 spends a ring and marks s2 rung.
    _bell_send TMUX--t-a s2 2026-02-01T10:05:00Z
    _push_at 2026-02-01T10:05:30Z
    jq -e '.results[0].status == "nudged"' <<< "$out" >/dev/null || fail "push under the cap must be nudged: $out"
    [[ "$(grep -c 'paste-buffer' "$log")" -eq 1 ]] || fail "expected one paste for the push"
    jq -e --arg s2 "$(jq -r 'select(.subject == "s2") | .id' "$BELL_DATA/messages.jsonl")" '
        .rings == ["2026-02-01T10:00:30Z","2026-02-01T10:05:30Z"] and .rung[$s2] == "2026-02-01T10:05:30Z"
        and .occupant_created == "1700000000"' "$st" >/dev/null || fail "push must record one ring and rung s2: $(cat "$st")"
    # The next Stop: s2 was pushed, so no ring and no second count.
    CCTRL_NOW_UTC=2026-02-01T10:06:00Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_OUT" && -z "$BELL_ERR" ]] || fail "Stop after a push must not ring the pushed mail again (rc=$BELL_RC err=$BELL_ERR)"
    [[ "$(jq -r '.rings | length' "$st")" -eq 2 ]] || fail "Stop after a push must not count again: $(cat "$st")"
    # 3: push; 4: bell (rings for s4 only, s3 was pushed). Budget now spent.
    _bell_send TMUX--t-a s3 2026-02-01T10:10:00Z
    _push_at 2026-02-01T10:10:30Z
    jq -e '.results[0].status == "nudged"' <<< "$out" >/dev/null || fail "push 3 must be nudged: $out"
    _bell_send TMUX--t-a s4 2026-02-01T10:15:00Z
    CCTRL_NOW_UTC=2026-02-01T10:15:30Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "bell ring 4 must ring (rc=$BELL_RC)"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    [[ "$(jq -r '.rings | length' "$st")" -eq 4 ]] || fail "bell + pushes must share one list: $(cat "$st")"
    # 5: at the cap the push is deferred: no paste, mailbox untouched.
    _bell_send TMUX--t-a s5 2026-02-01T10:20:00Z
    s5="$(jq -r 'select(.subject == "s5") | .id' "$BELL_DATA/messages.jsonl")"
    before="$(shasum "$BELL_DATA/messages.jsonl")"
    : > "$log"
    _push_at 2026-02-01T10:20:30Z
    jq -e '.results[0].status == "deferred" and .results[0].reason == "ring-cap"
        and .results[0].ring_cap == {rings_last_hour: 4, max_rings_per_hour: 4}' <<< "$out" >/dev/null || fail "push at the cap must be deferred: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    [[ "$(shasum "$BELL_DATA/messages.jsonl")" == "$before" ]] || fail "a capped push must not write the mailbox"
    [[ "$(jq -r --arg i "$s5" 'select(.id == $i) | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] || fail "capped mail must stay queued"
    jq -e --arg i "$s5" '.rung[$i] == null and (.rings | length) == 4' "$st" >/dev/null || fail "a capped push records nothing: $(cat "$st")"
    out="$(CCTRL_NOW_UTC=2026-02-01T10:20:40Z "${push[@]}" "$ROOT/cctrl" peer deliver TMUX--t-a --dry-run --json)"
    jq -e '.results[0].status == "deferred" and .results[0].reason == "ring-cap"' <<< "$out" >/dev/null || fail "dry-run must report the cap: $out"
    assert_contains "$(CCTRL_NOW_UTC=2026-02-01T10:20:40Z "${push[@]}" "$ROOT/cctrl" peer deliver TMUX--t-a)" "ring cap reached (4/4"
    # send --deliver and reply at the cap: queued, sent-but-deferred, rc 0 (as a busy pane).
    rc=0; out="$(CCTRL_NOW_UTC=2026-02-01T10:21:00Z "${push[@]}" "$ROOT/cctrl" peer send TMUX--t-a --from carol --deliver --json -- "capped")" || rc=$?
    [[ $rc -eq 0 ]] || fail "send --deliver at the cap must exit 0, got $rc"
    jq -e '.ok == true and .outcome == "sent-but-deferred" and .delivered == false and .delivery_reason == "ring-cap"
        and (.hint | contains("ring cap (4 of 4 rings")) and (.hint | contains("do not re-send"))' <<< "$out" >/dev/null || fail "send --deliver at the cap: $out"
    err="$(CCTRL_NOW_UTC=2026-02-01T10:21:10Z "${push[@]}" "$ROOT/cctrl" peer send TMUX--t-a --from carol --deliver -- "capped text" 2>&1 >/dev/null)" || true
    assert_contains "$err" "Sent but deferred"
    assert_contains "$err" "ring cap"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # Status shows the shared count; the bell is held too.
    out="$(CCTRL_NOW_UTC=2026-02-01T10:21:30Z "$BELL_DIR/cctrl" peer doorbell status --json)"
    jq -e '.state["TMUX--t-a"].rings_last_hour == 4' <<< "$out" >/dev/null || fail "status must count pushes: $out"
    assert_contains "$(CCTRL_NOW_UTC=2026-02-01T10:21:30Z "$BELL_DIR/cctrl" peer doorbell status)" "AT CAP"
    CCTRL_NOW_UTC=2026-02-01T10:22:00Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "the bell must be held once pushes spent the budget (rc=$BELL_RC)"
    # Once the oldest ring (the bell's, 10:00:30) ages out, a push goes again.
    _push_at 2026-02-01T11:00:31Z
    jq -e '.results[0].status == "nudged"' <<< "$out" >/dev/null || fail "push after the oldest ring ages out: $out"
    jq -e '.rings == ["2026-02-01T10:05:30Z","2026-02-01T10:10:30Z","2026-02-01T10:15:30Z","2026-02-01T11:00:31Z"]' "$st" >/dev/null \
        || fail "rings must age out and take the push: $(cat "$st")"
    # An invalid cap fails closed for pushes as for the bell.
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["orchestrator"],"mode":"blocking","max_rings_per_hour":0}'
    : > "$log"
    _push_at 2026-02-01T11:30:00Z
    jq -e '.results[0].status == "deferred" and .results[0].reason == "ring-cap-invalid"' <<< "$out" >/dev/null || fail "invalid cap must defer pushes: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # A push into a session with no ring state yet records the occupant
    # (session_created), so the bell keeps its rung marks and stays quiet.
    _bell_enable "$_bell_cfg_default"
    rm -f "$st"
    _bell_send TMUX--t-a s7 2026-02-01T12:00:00Z
    _push_at 2026-02-01T12:00:30Z
    jq -e '.results[0].status == "nudged"' <<< "$out" >/dev/null || fail "push with no ring state: $out"
    jq -e '.occupant_created == "1700000000" and (.rings | length) == 1' "$st" >/dev/null || fail "first push must record the occupant: $(cat "$st")"
    CCTRL_NOW_UTC=2026-02-01T12:01:00Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "Stop after a first push must not ring it again (rc=$BELL_RC err=$BELL_ERR)"
    # New mail rings alone, and s7 stays rung after that write (an unknown
    # occupant would make the bell drop s7's mark and ring it later).
    _bell_send TMUX--t-a s8 2026-02-01T12:02:00Z
    CCTRL_NOW_UTC=2026-02-01T12:02:30Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "s8 must ring (rc=$BELL_RC)"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    CCTRL_NOW_UTC=2026-02-01T12:03:00Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "the pushed s7 must never ring (rc=$BELL_RC err=$BELL_ERR)"
    # A push that lands while a Stop is running (after the bell read the
    # state, before it writes) keeps its ring and rung mark: the bell re-reads.
    # The side push announces s10, a real queued id the bell itself never
    # rings (older than baseline_at), so only the merge can keep its mark.
    local side="$BELL_DIR/side.sh" s10
    _bell_send TMUX--t-a s10 2025-12-01T00:00:00Z
    s10="$(jq -r 'select(.subject == "s10") | .id' "$BELL_DATA/messages.jsonl")"
    printf 'f=%q; jq -c --arg i %q %q "$f" > "$f.tmp" && mv "$f.tmp" "$f"\n' "$st" "$s10" \
        '.rings += ["2026-02-01T12:03:40Z"] | .rung[$i] = "2026-02-01T12:03:40Z"' > "$side"
    _bell_send TMUX--t-a s9 2026-02-01T12:03:30Z
    BELL_PS_SIDE="$side" CCTRL_NOW_UTC=2026-02-01T12:04:00Z _bell_stop
    [[ -e "$side.done" ]] || fail "side write did not run (no slow path?)"
    [[ "$BELL_RC" -eq 2 ]] || fail "s9 must ring (rc=$BELL_RC)"
    jq -e '(.rings | index("2026-02-01T12:03:40Z")) != null and (.rings | length) == 4' "$st" >/dev/null \
        || fail "the bell's write must keep a concurrent push's ring: $(cat "$st")"
    jq -e --arg i "$s10" '.rung[$i] == "2026-02-01T12:03:40Z"' "$st" >/dev/null \
        || fail "the bell's write must keep a concurrent push's rung mark: $(cat "$st")"
    echo "ok: direct pushes spend the bell's ring budget, are deferred at the cap, and never double-ring"
}

test_peer_push_inline_rings_only_its_id() {
    # An inline push announces one message, so only that id is marked rung;
    # other queued mail still rings at the next Stop.
    _bell_fixture "$TMPDIR/push-inline"
    _bell_enable "$_bell_cfg_default"
    make_fake_tmux "$TMPDIR/tmux"
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json" log="$TMPDIR/push-inline-tmux.log" out idle i1 i2
    idle="$(printf '%s\n' '● done.' '────────────────────' '❯ ' '────────────────────')"
    write_claude_session_file "$BELL_DIR/sessions" 12345 idle
    : > "$log"
    _bell_send TMUX--t-a i1 2026-02-01T10:00:00Z
    _bell_send TMUX--t-a i2 2026-02-01T10:00:10Z
    i1="$(jq -r 'select(.subject == "i1") | .id' "$BELL_DATA/messages.jsonl")"
    i2="$(jq -r 'select(.subject == "i2") | .id' "$BELL_DATA/messages.jsonl")"
    out="$(CCTRL_NOW_UTC=2026-02-01T10:00:30Z env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--t-a" \
        TMUX_FAKE_CAPTURE_PANE="$idle" TMUX_FAKE_SESSION_CREATED=1700000000 "$ROOT/cctrl" peer deliver TMUX--t-a --inline "$i1" --json)" \
        || fail "inline deliver must exit 0: $out"
    jq -e '.results[0].status == "inline"' <<< "$out" >/dev/null || fail "inline push: $out"
    jq -e --arg a "$i1" --arg b "$i2" '.rung[$a] == "2026-02-01T10:00:30Z" and .rung[$b] == null and (.rings | length) == 1' "$st" >/dev/null \
        || fail "inline push must mark only its own id rung: $(cat "$st")"
    CCTRL_NOW_UTC=2026-02-01T10:01:00Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "the other queued mail must still ring (rc=$BELL_RC)"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    echo "ok: an inline push marks only its own id rung"
}

test_peer_push_ring_cap_codex_and_non_bell() {
    # A Codex tmux recipient's pushes count too (no Stop bell, same budget
    # file). A recipient the bell is not enabled for is unaffected: queued-only
    # as before, no ring state read or written.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/push-cap-codex" log="$TMPDIR/push-cap-codex.log" out i st before
    setup_delivery_peers "$data"
    st="$data/doorbell/state/TMUX--comet.json"
    : > "$log"
    local -a env=(env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data")
    for i in 1 2 3 4; do
        CCTRL_NOW_UTC="2026-03-01T09:0$i:00Z" "${env[@]}" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "c$i" >/dev/null
        out="$(CCTRL_NOW_UTC="2026-03-01T09:0$i:30Z" "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
        jq -e '.results[0].status == "nudged"' <<< "$out" >/dev/null || fail "codex push $i must be nudged: $out"
    done
    [[ "$(jq -r '.rings | length' "$st")" -eq 4 ]] || fail "codex pushes must be counted: $(cat "$st" 2>/dev/null)"
    CCTRL_NOW_UTC=2026-03-01T09:10:00Z "${env[@]}" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "c5" >/dev/null
    out="$(CCTRL_NOW_UTC=2026-03-01T09:10:30Z "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "deferred" and .results[0].reason == "ring-cap"' <<< "$out" >/dev/null || fail "5th codex push must be deferred: $out"
    [[ "$(grep -c 'paste-buffer' "$log")" -eq 4 ]] || fail "expected exactly 4 pastes"
    # At the cap a dead session still reports its real failure (and exit 1,
    # as without the cap), not a ring-cap deferral.
    local rc=0
    out="$(CCTRL_NOW_UTC=2026-03-01T09:10:40Z "${env[@]}" TMUX_FAKE_HAS_SESSION="" "$ROOT/cctrl" peer deliver comet --json)" || rc=$?
    [[ $rc -eq 1 ]] || fail "dead session at the cap must keep exit 1, got $rc: $out"
    jq -e '.results[0].status == "failed" and (.results[0].reason | test("ring-cap") | not)' <<< "$out" >/dev/null \
        || fail "dead session at the cap must report its real failure: $out"
    [[ "$(grep -c 'paste-buffer' "$log")" -eq 4 ]] || fail "a dead session must get no paste"
    # Not bell-enabled: the full budget does not matter and nothing is written.
    enable_delivery_bell "$data" someone-else
    before="$(shasum "$st")"
    out="$(CCTRL_NOW_UTC=2026-03-01T09:11:00Z "${env[@]}" "$ROOT/cctrl" peer deliver comet --json)"
    jq -e '.results[0].status == "queued-only" and .results[0].reason == "recipient-not-doorbell-enabled"' <<< "$out" >/dev/null \
        || fail "a non-bell recipient must stay queued-only, not ring-capped: $out"
    [[ "$(shasum "$st")" == "$before" ]] || fail "a non-bell recipient's ring state must not change"
    rm -f "$st"
    CCTRL_NOW_UTC=2026-03-01T09:12:00Z "${env[@]}" "$ROOT/cctrl" peer deliver comet --json >/dev/null
    [[ ! -e "$st" ]] || fail "a non-bell recipient must get no ring state"
    echo "ok: codex pushes count against the cap; non-bell recipients are unaffected"
}

test_peer_socket_lookup_ignores_home_sessions() {
    # Plan 110 F4/S5: the socket comes from the checked pid's file under
    # CLAUDE_SESSIONS_DIR only; a matching-name session in $HOME/.claude is
    # never read (it once could have been the live fleet's).
    grep -q 'HOME/.claude/sessions' <(sed -n '/^_peer_claude_socket_for()/,/^}/p' "$ROOT/cctrl") \
        && fail "_peer_claude_socket_for must not read \$HOME/.claude/sessions"
    local fakehome="$TMPDIR/sockhome" sdir="$TMPDIR/sockhome-sessions" out
    mkdir -p "$fakehome/.claude/sessions" "$sdir"
    printf '{"name":"x (TMUX--cq)","messagingSocketPath":"/dev/null"}' > "$fakehome/.claude/sessions/1.json"
    out="$(HOME="$fakehome" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_NO_MAIN=1 bash -c 'source "$1"; _peer_claude_socket_for 1 && echo FOUND || echo none' _ "$ROOT/cctrl")"
    [[ "$out" == "none" ]] || fail "socket lookup must not fall back to HOME: $out"
    echo "ok: socket lookup is bound to CLAUDE_SESSIONS_DIR"
}

test_peer_push_gate_real_tmux_socket_mcp() {
    # Plan 110 T5 (REAL tools, AGENTS.md rule): real tmux on the suite's
    # private -S shim, real ps (_proc_children), a real AF_UNIX listener under
    # mktemp, and a real MCP bridge over stdio. Scratch HOME/sessions only.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    command -v socat >/dev/null || command -v node >/dev/null || { echo "skip: no socat/node"; return 0; }
    local data="$TMPDIR/rt110-data" sdir="$TMPDIR/rt110-sessions" sockdir sock frames lpid out before after
    local s_idle="TMUX--rt110-idle-$$" s_modal="TMUX--rt110-modal-$$" pane_pid sleep_pid i
    # Plan 114 (c): two more idle panes whose Claude stand-in runs with a
    # bypass argv and with no permission flag at all.
    local s_byp="TMUX--rt110-byp-$$" s_unk="TMUX--rt110-unk-$$" pane_sh="$TMPDIR/rt110-pane.sh"
    sockdir="$(mktemp -d /tmp/cctrl-sock.XXXXXX)" || fail "mktemp failed"
    sock="$sockdir/s"; frames="$sockdir/frames"; : > "$frames"
    mkdir -p "$data" "$sdir" "$TMPDIR/rt110-home" "$TMPDIR/rt110-a" "$TMPDIR/rt110-b" "$TMPDIR/rt110-o"
    python3 -I -c '
import socket, sys, time
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sys.argv[1]); srv.listen(8); srv.settimeout(0.5)
end = time.time() + 120
while time.time() < end:
    try: conn, _ = srv.accept()
    except socket.timeout: continue
    conn.settimeout(2); data = b""
    try:
        while True:
            c = conn.recv(65536)
            if not c: break
            data += c
            if data.endswith(b"\n"): break
    except socket.timeout: pass
    conn.close()
    with open(sys.argv[2], "ab") as f: f.write(data if data.endswith(b"\n") else data + b"\n")
' "$sock" "$frames" &
    lpid=$!
    for i in 1 2 3 4 5 6 7 8 9 10; do [[ -S "$sock" ]] && break; sleep 0.2; done
    [[ -S "$sock" ]] || { kill "$lpid" 2>/dev/null; fail "listener did not start"; }
    _rt110_cleanup() {
        tmux kill-session -t "=$s_idle" 2>/dev/null || true
        tmux kill-session -t "=$s_modal" 2>/dev/null || true
        tmux kill-session -t "=$s_byp" 2>/dev/null || true
        tmux kill-session -t "=$s_unk" 2>/dev/null || true
        kill "$lpid" 2>/dev/null || true; wait "$lpid" 2>/dev/null || true
        rm -rf "$sockdir"
    }
    # Panes draw a composer (idle) or a modal, then wait on a child sleep, so
    # the pane pid is bash and the Claude pid is found by walking real ps.
    # The child's argv (exec -a) is the permission mode cctrl reads from ps
    # (plan 114 (c)): only a proven prompting mode may take the socket.
    cat > "$pane_sh" <<'PANE'
kind="$1"; argv0="$2"
if [[ "$kind" == modal ]]; then
    printf '│ Do you want to proceed? │\n│ ❯ 1. Yes │\n'
else
    printf '● ready\n────────────────────────────────────────\n❯ \n────────────────────────────────────────\n'
fi
(exec -a "$argv0" sleep 600) &
wait
PANE
    tmux new-session -d -s "$s_idle" -x 120 -y 30 "bash $pane_sh idle 'claude --permission-mode default'" || { _rt110_cleanup; fail "tmux new-session failed"; }
    tmux new-session -d -s "$s_modal" -x 120 -y 30 "bash $pane_sh modal 'claude --permission-mode default'" || { _rt110_cleanup; fail "tmux new-session failed"; }
    tmux new-session -d -s "$s_byp" -x 120 -y 30 "bash $pane_sh idle 'claude --permission-mode bypassPermissions'" || { _rt110_cleanup; fail "tmux new-session failed"; }
    tmux new-session -d -s "$s_unk" -x 120 -y 30 "bash $pane_sh idle claude" || { _rt110_cleanup; fail "tmux new-session failed"; }
    _rt110_session_file() { # session -> writes the sleep pid's idle session file
        local pp sp n
        for n in 1 2 3 4 5 6 7 8 9 10; do
            pp="$(tmux list-panes -t "=$1:" -F '#{pane_pid}' | head -1)"
            sp="$(ps -A -o pid=,ppid= | awk -v p="$pp" '$2 == p { print $1 }' | head -1)"
            [[ -n "$sp" ]] && break; sleep 0.2
        done
        [[ -n "$sp" ]] || return 1
        write_claude_session_file "$sdir" "$sp" idle "$sock"
    }
    _rt110_session_file "$s_idle" || { _rt110_cleanup; fail "no sleep child for $s_idle"; }
    _rt110_session_file "$s_modal" || { _rt110_cleanup; fail "no sleep child for $s_modal"; }
    _rt110_session_file "$s_byp" || { _rt110_cleanup; fail "no sleep child for $s_byp"; }
    _rt110_session_file "$s_unk" || { _rt110_cleanup; fail "no sleep child for $s_unk"; }
    sleep 0.3
    local -a env=(HOME="$TMPDIR/rt110-home" CCTRL_DATA_DIR="$data" CCTRL_CLAUDE_SESSIONS_DIR="$sdir")
    env "${env[@]}" "$ROOT/cctrl" peer register rtidle --dir "$TMPDIR/rt110-a" --agent claude --session "$s_idle" >/dev/null
    env "${env[@]}" "$ROOT/cctrl" peer register rtmodal --dir "$TMPDIR/rt110-b" --agent claude --session "$s_modal" >/dev/null
    env "${env[@]}" "$ROOT/cctrl" peer register rtorch --dir "$TMPDIR/rt110-o" --agent codex >/dev/null
    mkdir -p "$TMPDIR/rt110-c" "$TMPDIR/rt110-d"
    env "${env[@]}" "$ROOT/cctrl" peer register rtbyp --dir "$TMPDIR/rt110-c" --agent claude --session "$s_byp" >/dev/null
    env "${env[@]}" "$ROOT/cctrl" peer register rtunk --dir "$TMPDIR/rt110-d" --agent claude --session "$s_unk" >/dev/null
    # Verify the override took effect before trusting it: cctrl sees the
    # scratch sessions dir and the real pane pid -> sleep pid walk.
    out="$(env "${env[@]}" CCTRL_NO_MAIN=1 bash -c 'source "$1"; printf "%s|%s" "$CLAUDE_SESSIONS_DIR" "$(_session_claude_pid "$2")"' _ "$ROOT/cctrl" "$s_idle")"
    [[ "${out%%|*}" == "$sdir" && -f "$sdir/${out#*|}.json" ]] || { _rt110_cleanup; fail "sessions-dir override / ps walk not in effect: $out"; }

    # (i) not enabled: reply, send --deliver and deliver give zero frames and
    # leave the pane byte-identical.
    before="$(tmux capture-pane -p -t "=$s_idle:")"
    env "${env[@]}" "$ROOT/cctrl" peer send rtorch --from rtidle --json -- "ask" >/dev/null
    env "${env[@]}" "$ROOT/cctrl" peer recv --all --as rtorch --json >/dev/null
    local ask_id; ask_id="$(jq -r 'select(.to == "rtorch") | .id' "$data/messages.jsonl" | tail -1)"
    env "${env[@]}" "$ROOT/cctrl" peer reply "$ask_id" --as rtorch --json -- "r1" >/dev/null || { _rt110_cleanup; fail "reply failed"; }
    env "${env[@]}" "$ROOT/cctrl" peer send rtidle --from rtorch --deliver --json -- "s1" >/dev/null || { _rt110_cleanup; fail "send --deliver failed"; }
    env "${env[@]}" "$ROOT/cctrl" peer deliver rtidle --json >/dev/null || { _rt110_cleanup; fail "deliver failed"; }
    # (iv) a real MCP bridge over stdio: send_message is gated the same way.
    out="$(jq -cn '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"send_message",arguments:{to:"rtidle",body:"m1"}}}' \
        | env "${env[@]}" "$ROOT/cctrl" peer mcp --as rtorch)"
    jq -e '.result.structuredContent.data.outcome == "sent-and-queued"' <<< "$out" >/dev/null || { _rt110_cleanup; fail "MCP send_message not queued-only: $out"; }
    sleep 0.5
    after="$(tmux capture-pane -p -t "=$s_idle:")"
    [[ ! -s "$frames" ]] || { _rt110_cleanup; fail "non-enabled recipient got socket frames: $(cat "$frames")"; }
    [[ "$before" == "$after" ]] || { _rt110_cleanup; fail "non-enabled recipient pane changed"; }

    # (iii) enabled but a modal is visible: zero frames.
    enable_delivery_bell "$data" rtidle rtmodal rtbyp rtunk
    env "${env[@]}" "$ROOT/cctrl" peer send rtmodal --from rtorch --json -- "modal one" >/dev/null
    out="$(env "${env[@]}" "$ROOT/cctrl" peer deliver rtmodal --json)"
    jq -e '.results[0].status == "deferred"' <<< "$out" >/dev/null || { _rt110_cleanup; fail "modal pane must defer: $out"; }
    sleep 0.3
    [[ ! -s "$frames" ]] || { _rt110_cleanup; fail "modal delivery wrote a frame"; }

    # (ii) enabled and idle: exactly one frame, through the pid-bound socket.
    out="$(env "${env[@]}" CCTRL_NOW_UTC="2099-01-01T00:00:00Z" "$ROOT/cctrl" peer deliver rtidle --json)"
    for i in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$frames" ]] && break; sleep 0.2; done
    jq -e --arg s "$sock" '.results[0].status == "nudged" and .results[0].target == $s and (.results[0] | has("socket_skipped_reason") | not)' <<< "$out" >/dev/null || { _rt110_cleanup; fail "idle enabled recipient must get the socket push: $out"; }
    # The frame is byte-identical in shape to before plan 114: exactly
    # type/message.role/message.content, no mode, class or auth claim.
    head -1 "$frames" | jq -e '(keys == ["message","type"]) and (.message | keys == ["content","role"]) and .type == "user" and .message.role == "user"' >/dev/null \
        || { _rt110_cleanup; fail "socket frame shape changed: $(head -1 "$frames")"; }
    # Ring cap: the socket push spends one ring and marks rtidle's queued mail
    # rung, with the real #{session_created} as the occupant.
    jq -e --slurpfile m "$data/messages.jsonl" '
        . as $st
        | ([$m[] | select(.to == "rtidle" and .status == "queued") | .id]) as $q
        | $st.rings == ["2099-01-01T00:00:00Z"] and ($q | length) > 0
          and all($q[]; $st.rung[.] == "2099-01-01T00:00:00Z")
          and ($st.occupant_created | test("^[0-9]+$"))' "$data/doorbell/state/$s_idle.json" >/dev/null \
        || { _rt110_cleanup; fail "socket push must record its ring and rung marks: $(cat "$data/doorbell/state/$s_idle.json" 2>&1)"; }

    # Plan 114 (c): a bypass argv and a missing flag both skip the socket and
    # take the checked tmux paste of the same cctrl nudge line.
    local gate_s gate_p gate_r gate_out gate_pane
    for gate_s in "rtbyp:$s_byp:recipient-bypass" "rtunk:$s_unk:recipient-mode-unknown"; do
        gate_p="${gate_s%%:*}"; gate_r="${gate_s##*:}"; gate_s="${gate_s#*:}"; gate_s="${gate_s%:*}"
        env "${env[@]}" "$ROOT/cctrl" peer send "$gate_p" --from rtorch --json -- "gate $gate_p" >/dev/null
        gate_out="$(env "${env[@]}" CCTRL_NOW_UTC="2099-01-01T00:00:30Z" "$ROOT/cctrl" peer deliver "$gate_p" --json)"
        jq -e --arg t "$gate_s" --arg r "$gate_r" '.results[0].status == "nudged" and .results[0].target == $t
            and .results[0].socket_skipped_reason == $r and .results[0].submitted == true' <<< "$gate_out" >/dev/null \
            || { _rt110_cleanup; fail "$gate_p: expected a tmux nudge with socket_skipped_reason $gate_r: $gate_out"; }
        jq -se --arg p "$gate_p" '[.[] | select(.to == $p) | .history[]? | select(.event == "nudge")] | length > 0 and all(.adapter == "tmux")' "$data/messages.jsonl" >/dev/null \
            || { _rt110_cleanup; fail "$gate_p: history must record the nudge as adapter tmux"; }
        for i in 1 2 3 4 5 6 7 8 9 10; do gate_pane="$(tmux capture-pane -p -t "=$gate_s:")" && grep -q '\[cctrl\]' <<< "$gate_pane" && break; sleep 0.2; done
        { gate_pane="$(tmux capture-pane -p -t "=$gate_s:")" && grep -q '\[cctrl\]' <<< "$gate_pane"; } || { _rt110_cleanup; fail "$gate_p: the nudge did not reach the pane"; }
    done
    sleep 0.3
    [[ "$(wc -l < "$frames" | tr -d ' ')" -eq 1 ]] || { _rt110_cleanup; fail "bypass/unknown recipients got socket frames: $(cat "$frames")"; }
    # --no-submit never uses the socket (F7): it goes to the tmux pane.
    out="$(env "${env[@]}" CCTRL_NOW_UTC="2099-01-01T00:01:00Z" "$ROOT/cctrl" peer deliver rtidle --no-submit --json)"
    # --inline is unsubmitted too (submit=false): it must not take the socket,
    # whose frame is always submitted.
    local inline_id inline_out
    inline_id="$(jq -r 'select(.to == "rtidle" and .status == "queued") | .id' "$data/messages.jsonl" | head -1)"
    inline_out="$(env "${env[@]}" CCTRL_NOW_UTC="2099-01-01T00:02:00Z" "$ROOT/cctrl" peer deliver rtidle --inline "$inline_id" --json)"
    sleep 0.5
    local nframes; nframes="$(wc -l < "$frames" | tr -d ' ')"
    _rt110_cleanup
    jq -e '.results[0].status == "nudged" and .results[0].target == "'"$s_idle"'"' <<< "$out" >/dev/null || fail "--no-submit must use tmux, not the socket: $out"
    jq -e '.results[0].status != "socket" and .results[0].target == "'"$s_idle"'" and .results[0].submitted != true' <<< "$inline_out" >/dev/null || fail "--inline must use tmux unsubmitted, not the socket: $inline_out"
    [[ "$nframes" -eq 1 ]] || fail "expected exactly one socket frame, got $nframes"
    echo "ok: plan 110/114 real tmux + ps + unix socket + MCP bridge honour the push gate and the socket mode gate"
}

test_peer_socket_deliver_payload_exact() {
    # The Claude socket adapter must send the exact payload: a here-string
    # appended a newline, and the node fallback spliced the path into JS.
    local capture="$TMPDIR/socat.in" payload got
    mkdir -p "$TMPDIR/socatbin"
    cat > "$TMPDIR/socatbin/socat" <<'SH'
#!/usr/bin/env bash
cat > "${SOCAT_CAPTURE:?}"
SH
    chmod +x "$TMPDIR/socatbin/socat"
    payload=$'first line\nsecond "quoted" ✓\n\n'"$(printf 'x%.0s' {1..5000})"
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        PATH="$TMPDIR/socatbin:$PATH" SOCAT_CAPTURE="$capture" \
            _peer_socket_deliver "$TMPDIR/fake.sock" "$payload"
    ) || fail "socket deliver returned non-zero"
    got="$(jq -j '.message.content' "$capture"; printf '.')"
    got="${got%.}"
    [[ "$got" == "$payload" ]] || fail "socket payload was altered (len ${#got} vs ${#payload})"
    jq -e '.type == "user" and .message.role == "user"' "$capture" >/dev/null || fail "bad socket frame"

    echo "ok: socket delivery sends the exact payload"
}

test_peer_socket_deliver_node_bounded() {
    # The node fallback (no socat on the host) used to wait for the peer to
    # close the socket; a listener that accepts and never closes hung the
    # sender with no timeout. It must now return within ~2 s like socat -t2,
    # with the frame written.
    local node_bin jq_bin dir sock got rc=0 start elapsed
    node_bin="$(command -v node || true)"
    [[ -n "$node_bin" ]] || { echo "skip: node not installed"; return 0; }
    jq_bin="$(command -v jq)"
    mkdir -p "$TMPDIR/nodeonly"
    ln -sf "$node_bin" "$TMPDIR/nodeonly/node"
    ln -sf "$jq_bin" "$TMPDIR/nodeonly/jq"
    # sun_path is 104 bytes on macOS: keep the socket path short.
    dir="$(mktemp -d /tmp/cctrl-sock.XXXXXX)" || fail "mktemp failed"
    sock="$dir/s"
    python3 -I -c '
import socket, sys, time
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sys.argv[1]); srv.listen(1)
conn, _ = srv.accept()
data = b""
deadline = time.time() + 20
conn.settimeout(0.5)
while time.time() < deadline:
    try:
        chunk = conn.recv(65536)
    except socket.timeout:
        if data: open(sys.argv[2], "wb").write(data)
        continue
    if not chunk: break
    data += chunk
open(sys.argv[2], "wb").write(data)
time.sleep(20)   # hold the connection open: never close from this side
' "$sock" "$dir/got" &
    local srv_pid=$!
    local i=0
    while [[ ! -S "$sock" && $i -lt 50 ]]; do sleep 0.1; i=$((i + 1)); done
    [[ -S "$sock" ]] || { kill "$srv_pid" 2>/dev/null; rm -rf -- "$dir"; fail "test socket server did not start"; }
    start=$SECONDS
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        PATH="$(_test_path "$TMPDIR/nodeonly")" _peer_socket_deliver "$sock" "held open"
    ) || rc=$?
    elapsed=$((SECONDS - start))
    sleep 0.6
    got="$(jq -r '.message.content' "$dir/got" 2>/dev/null || true)"
    kill "$srv_pid" 2>/dev/null || true; wait "$srv_pid" 2>/dev/null || true
    rm -rf -- "$dir"
    (( elapsed <= 6 )) || fail "node socket delivery took ${elapsed}s against a never-closing listener"
    [[ "$rc" -eq 0 ]] || fail "node socket delivery returned $rc after writing the frame"
    [[ "$got" == "held open" ]] || fail "frame not received by the listener (got: $got)"
    echo "ok: node socket delivery is bounded when the listener never closes"
}

test_peer_send_lists_sessions_once_lean() {
    # 2026-10-20: every `peer send` resolved peers three times, each a full
    # `session list --json` (pid walks, pane captures, bridge and transcript
    # probes): ~6 s per resolve on 17 idle sessions, minutes under load, so
    # senders' timeouts killed sends before they were stored. One lean listing
    # per send, with no pane capture.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local data="$TMPDIR/send-lean-data" log="$TMPDIR/send-lean.log" out lists
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/alpha.json" <<'JSON'
{"purpose":"alpha work","created_at":"2026-10-20T00:00:00Z","peer":"alpha","cctrl_managed":true,"role":"orchestrator","orch_kind":"repo","display_label":"@alpha"}
JSON
    cat > "$CCTRL_SESSION_METADATA_DIR/beta.json" <<'JSON'
{"purpose":"beta work","created_at":"2026-10-20T00:00:01Z","peer":"beta","cctrl_managed":true}
JSON
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="alpha beta" CCTRL_DATA_DIR="$data" \
        "$ROOT/cctrl" peer send alpha --from beta --json -- "lean send")" || fail "peer send failed: $out"
    printf '%s\n' "$out" | jq -e '.to == "alpha" and .status == "queued"' >/dev/null || fail "unexpected send result: $out"
    lists="$(grep -c '^TMUX.* list-sessions' "$log" || true)"
    [[ "$lists" == "1" ]] || fail "expected one tmux list-sessions per send, got $lists"
    assert_not_contains "$(cat "$log")" "capture-pane"
    # --deliver (the MCP send path): still one listing for send + deliver.
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="alpha beta" CCTRL_DATA_DIR="$data" \
        "$ROOT/cctrl" peer send alpha --from beta --deliver --json -- "lean deliver" >/dev/null || true
    lists="$(grep -c '^TMUX.* list-sessions' "$log" || true)"
    [[ "$lists" == "1" ]] || fail "expected one tmux list-sessions per send --deliver, got $lists"

    # The lean listing carries every field peer derivation reads, equal to the
    # full listing's values.
    local full lite
    full="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_SESSIONS="alpha beta" "$ROOT/cctrl" session list --json \
        | jq -S 'map({name,managed,agent,dir,purpose,created_at,peer,display_label,role,orch_kind}) | sort_by(.name)')"
    lite="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_SESSIONS="alpha beta" "$ROOT/cctrl" session list --peer-lite \
        | jq -S 'sort_by(.name)')"
    [[ "$full" == "$lite" ]] || fail "peer-lite listing differs from the full listing:"$'\n'"$full"$'\n'"$lite"
    printf '%s\n' "$lite" | jq -e 'map(select(.name == "alpha"))[0] | .purpose == "alpha work" and .role == "orchestrator" and .display_label == "@alpha"' >/dev/null \
        || fail "peer-lite listing lost metadata fields: $lite"
    echo "ok: peer send lists sessions once, lean, with the fields peers need"
}

test_session_say_modal_deferral_not_overridden_by_force_busy() {
    # A known modal (codex approval dialog visible in the pane) is a hard stop:
    # status busy, non-zero exit, no paste — and --force-busy must NOT override it.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local log="$TMPDIR/say-modal.log" out rc=0 codex_modal hook_modal
    codex_modal="$(printf '%s\n' \
        '● Applying the proposed patch next.' \
        '' \
        '│ Allow Codex to apply proposed code changes?      │' \
        '│   No, and tell Codex what to do differently      │')"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_CAPTURE_PANE="$codex_modal" \
        "$ROOT/cctrl" session say TMUX--demo --force-busy --json -- "should be blocked")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit when a modal prompt is visible"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "busy" and .reason == "modal prompt visible"' >/dev/null \
        || fail "expected status busy for visible modal even with --force-busy"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    hook_modal="$(printf '%s\n' \
        'Hooks need review' \
        '2 hooks are new or changed.' \
        '' \
        'PreToolUse hooks' \
        '1 hook needs review before it can run.' \
        '' \
        'Press t to trust; esc to go back')"
    : > "$log"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_CAPTURE_PANE="$hook_modal" \
        "$ROOT/cctrl" session say TMUX--demo --force-busy --json -- "should also be blocked")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit when a hook-review prompt is visible"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "busy" and .reason == "modal prompt visible"' >/dev/null \
        || fail "expected status busy for visible hook-review prompt even with --force-busy"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    echo "ok: session say never overrides a known modal, even with --force-busy"
}

test_session_say_claude_modal_blocks_and_benign_pane_passes() {
    # The say path had a Codex modal fixture but no Claude one, so the claude)
    # branch of the readiness check was only ever exercised through `peer
    # deliver` — a different code path with a different contract (deferred vs
    # busy). Both directions matter here: a real Claude proceed modal (anchored
    # on the highlighted "❯ 1." selection line) is a hard stop that --force-busy
    # must NOT override, and a benign markdown numbered list plus "Do you want
    # ... proceed" prose must still paste — that false positive is what the old
    # '. 1\.' heuristic got wrong.
    make_fake_tmux "$TMPDIR/tmux"
    # Pane must resolve to claude (make_fake_ps hardcodes codex for 12345).
    cat > "$TMPDIR/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    printf 'claude --model opus-5 --name TMUX--demo\n'
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$TMPDIR/ps"

    local log="$TMPDIR/say-claude-modal.log" out rc=0 modal_pane benign_pane
    modal_pane="$(printf '%s\n' \
        '● Ready to remove the old build artifacts.' \
        '' \
        '╭──────────────────────────────────────────────────╮' \
        '│ Do you want to proceed?                          │' \
        '│ ❯ 1. Yes                                         │' \
        '│   2. No, and tell Claude what to do differently  │' \
        '╰──────────────────────────────────────────────────╯')"
    benign_pane="$(printf '%s\n' \
        '● Here is the fleet plan:' \
        '  1. First item' \
        '  2. Second item' \
        '' \
        'Earlier you asked: Do you want to proceed with the old approach?')"

    # A visible Claude modal is a hard stop even with --force-busy, and nothing
    # is pasted into the dialog.
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_PANE_PID=4242 TMUX_FAKE_CAPTURE_PANE="$modal_pane" \
        "$ROOT/cctrl" session say TMUX--demo --force-busy --json -- "should be blocked")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for a visible Claude modal"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "busy" and .reason == "modal prompt visible"' >/dev/null \
        || fail "expected status busy / modal prompt visible for the Claude modal"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    # A numbered list is not a modal: the message pastes with no override flag.
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_PANE_PID=4242 TMUX_FAKE_CAPTURE_PANE="$benign_pane" \
        "$ROOT/cctrl" session say TMUX--demo --json -- "should paste")"
    printf '%s\n' "$out" | jq -e '.ok == true and .status == "ok"' >/dev/null \
        || fail "expected a benign numbered-list pane to accept the paste"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-say-TMUX--demo-"
    echo "ok: session say blocks on a Claude modal and still pastes on a benign numbered list"
}

test_session_say_unknown_readiness_requires_force_busy() {
    # When the agent can't be inferred (pane runs neither claude nor codex),
    # readiness is unknown: refuse by default, permit only with --force-busy.
    make_fake_tmux "$TMPDIR/tmux"   # no fake ps -> pane pid 55555 resolves to no agent
    local log="$TMPDIR/say-unknown.log" out rc=0
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_PANE_PID=55555 \
        "$ROOT/cctrl" session say TMUX--demo --json -- "hi")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for unknown agent readiness without --force-busy"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "busy" and .reason == "unknown agent readiness"' >/dev/null \
        || fail "expected unknown agent readiness refusal"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_PANE_PID=55555 \
        "$ROOT/cctrl" session say TMUX--demo --force-busy --json -- "hi")"
    printf '%s\n' "$out" | jq -e '.ok == true and .status == "ok"' >/dev/null \
        || fail "expected --force-busy to permit paste under unknown readiness"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-say-TMUX--demo-"
    echo "ok: session say gates unknown readiness behind --force-busy"
}

test_session_say_errors() {
    # Unknown session, empty body, missing body, body-file read failure, and
    # tmux load/paste/send failures all produce clear errors and non-zero exits.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local log="$TMPDIR/say-err.log" out rc=0 body_path
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="" \
        "$ROOT/cctrl" session say TMUX--nope --json -- "hi")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for unknown session"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "unknown-session"' >/dev/null || fail "expected unknown-session status"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --json --)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for empty body"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "validation"' >/dev/null || fail "expected validation status for empty body"

    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --json)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for missing body"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "validation"' >/dev/null || fail "expected validation status for missing body"

    body_path="$TMPDIR/unreadable-say-body.txt"
    printf 'hidden body\n' > "$body_path"
    cat > "$TMPDIR/cat" <<SH
#!/usr/bin/env bash
if [[ "\${1:-}" == "$body_path" ]]; then
    echo "permission denied" >&2
    exit 1
fi
exec /bin/cat "\$@"
SH
    chmod +x "$TMPDIR/cat"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        "$ROOT/cctrl" session say TMUX--demo --body-file "$body_path" --json 2>&1)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for body-file read failure"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "validation" and (.reason | test("Failed to read body file"))' >/dev/null \
        || fail "expected structured validation error for body-file read failure"
    rm -f "$TMPDIR/cat"

    : > "$log"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_LOAD_FAIL=1 \
        "$ROOT/cctrl" session say TMUX--demo --json -- "load boom")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for tmux load-buffer failure"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "paste-failed" and (.reason | test("load failed|load-buffer"))' >/dev/null \
        || fail "expected paste-failed status for tmux load-buffer failure"

    : > "$log"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_PASTE_FAIL=1 \
        "$ROOT/cctrl" session say TMUX--demo --json -- "boom")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for tmux paste failure"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "paste-failed"' >/dev/null || fail "expected paste-failed status"

    : > "$log"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_HAS_SESSION="TMUX--demo" \
        TMUX_FAKE_SEND_FAIL=1 \
        "$ROOT/cctrl" session say TMUX--demo --json -- "send boom")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for tmux send-keys failure"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "paste-failed" and (.reason | test("send failed|send-keys"))' >/dev/null \
        || fail "expected paste-failed status for tmux send-keys failure"

    echo "ok: session say reports unknown session, empty/missing body, body-file read failure, and tmux load/paste/send failures"
}

test_peer_session_resolves_and_alias() {
    # `peer session <peer>` resolves through the shared peer JSON resolver
    # (aliases + canonical names) to the backing live tmux session. Human output
    # is concise (name -> target); --json carries canonical name, requested
    # label, session/tmux_target, host, and live status.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local meta="$TMPDIR/peer-session-meta"
    local data="$TMPDIR/peer-session-data"
    mkdir -p "$meta"
    cat > "$meta/demo.json" <<'JSON'
{"purpose":"peer chat target","created_at":"2026-06-11T10:00:00Z","peer":"comet"}
JSON
    local out
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer session comet)"
    assert_contains "$out" "comet -> demo"

    # Alias ("demo") resolves to canonical name "comet"; label echoes the request.
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer session demo --json)"
    printf '%s\n' "$out" | jq -e '.ok == true and .name == "comet" and .label == "demo" and .session == "demo" and .tmux_target == "demo" and .host == "local" and .live == true and .status == "ok"' >/dev/null \
        || fail "expected peer session json to resolve alias to canonical live target"

    echo "ok: peer session resolves canonical + alias through the peer resolver to the backing tmux session"
}

test_peer_session_offline_unknown_stale() {
    # Clear, machine-readable errors for polling/MCP-only peers (no session),
    # unknown peers, and manual peers whose recorded session is no longer live.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local meta="$TMPDIR/peer-session-err-meta"
    mkdir -p "$meta"
    local out rc

    # Unknown peer.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$TMPDIR/peer-unknown-data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer session ghost --json)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for unknown peer session"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "unknown-peer"' >/dev/null || fail "expected unknown-peer status"

    # Polling/MCP-only peer with no tmux session.
    local poll_data="$TMPDIR/peer-poll-data"
    CCTRL_DATA_DIR="$poll_data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer register poller --agent codex --capability polling >/dev/null
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$poll_data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer session poller --json)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for polling-only peer session"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "no-session"' >/dev/null || fail "expected no-session status"

    # Manual peer with a recorded session that is not live (stale).
    local stale_data="$TMPDIR/peer-stale-data"
    CCTRL_DATA_DIR="$stale_data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer register stale --agent codex --session TMUX--gone >/dev/null
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$stale_data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_HAS_SESSION="" \
        "$ROOT/cctrl" peer session stale --json)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for stale peer session"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "stale" and .tmux_target == "TMUX--gone"' >/dev/null || fail "expected stale status with recorded target"

    echo "ok: peer session reports unknown, polling-only (no-session), and stale peers with clear machine-readable errors"
}

test_peer_attach_targets_resolved_session() {
    # `peer attach <peer>` resolves the peer to its backing tmux session and
    # delegates to the existing session-attach path (exec tmux attach-session).
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local meta="$TMPDIR/peer-attach-meta"
    local data="$TMPDIR/peer-attach-data"
    local log="$TMPDIR/peer-attach.log"
    mkdir -p "$meta"
    cat > "$meta/demo.json" <<'JSON'
{"purpose":"peer chat target","created_at":"2026-06-11T10:00:00Z","peer":"comet"}
JSON
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer attach comet >/dev/null 2>&1 || true
    assert_contains "$(cat "$log")" "attach-session -t =demo"

    echo "ok: peer attach resolves the peer and attaches to the resolved tmux session"
}

test_peer_say_delegates_and_no_mailbox() {
    # `peer say` resolves a peer/alias to a live tmux session and delegates to
    # plan 009's `session say` (same flags). It must NEVER write messages.jsonl
    # or otherwise touch mailbox state.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local meta="$TMPDIR/peer-say-meta"
    local data="$TMPDIR/peer-say-data"
    local log="$TMPDIR/peer-say.log"
    mkdir -p "$meta"
    cat > "$meta/demo.json" <<'JSON'
{"purpose":"peer chat target","created_at":"2026-06-11T10:00:00Z","peer":"comet"}
JSON
    local out
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer say demo --json -- "live chat hi")"
    printf '%s\n' "$out" | jq -e '.ok == true and .session == "demo" and .submitted == true and .status == "ok"' >/dev/null \
        || fail "expected peer say to delegate to session say with ok result"
    assert_contains "$(cat "$log")" "BUFFER live chat hi"
    assert_contains "$(cat "$log")" "send-keys -t =demo: Enter"
    # No mailbox mutation whatsoever.
    [[ ! -e "$data/messages.jsonl" ]] || fail "peer say must not write messages.jsonl"

    # --no-submit is honored (shared session say flag).
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer say comet --no-submit --json -- "no enter")"
    printf '%s\n' "$out" | jq -e '.ok == true and .submitted == false' >/dev/null || fail "expected peer say --no-submit"
    assert_not_contains "$(cat "$log")" "send-keys -t demo Enter"
    [[ ! -e "$data/messages.jsonl" ]] || fail "peer say --no-submit must not write messages.jsonl"

    # peer say rejects --as/--from at the peer level with a clear message (they
    # belong to the mailbox path, peer send), rather than leaking session say's
    # "Unknown session say flag" error.
    local rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer say demo --as beta --json -- "hi")" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for peer say --as"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "validation" and (.reason | test("peer say takes no --as"))' >/dev/null \
        || fail "expected a peer-level --as rejection, not a session say flag leak"

    # A message body that mentions --as after `--` is delivered, not misread.
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer say demo --json -- "explain --as usage")"
    printf '%s\n' "$out" | jq -e '.ok == true' >/dev/null || fail "peer say must not misread --as inside the body"
    assert_contains "$(cat "$log")" "BUFFER explain --as usage"

    echo "ok: peer say delegates to session say (flags shared), rejects --as/--from clearly, never touches the mailbox"
}

test_peer_help_agent() {
    # plan 011: `cctrl peer help-agent` is the agent-facing operating contract that
    # distinguishes `peer say` (live tmux chat), `peer send` (durable async), and
    # the `peer recv` / `peer ack` mailbox loop. A bare (no --as, no CCTRL_PEER)
    # call prints GENERIC guidance and must NOT fail for a missing identity;
    # `--as NAME` and `CCTRL_PEER` canonicalize the peer via the shared resolver and
    # tailor the examples; `--json` returns a structured version of the same
    # contract; an invalid peer fails rather than silently printing generic text.
    local data="$TMPDIR/help-agent-data"
    mkdir -p "$TMPDIR/comet-ha"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet-ha" --agent codex >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet comet-agent >/dev/null

    local out rc

    # (1) bare: generic guidance, exit 0, names all four verbs, no identity failure.
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer help-agent 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected bare peer help-agent to exit 0 (generic guidance, no identity failure)"
    assert_contains "$out" "peer say"
    assert_contains "$out" "peer send"
    assert_contains "$out" "peer recv"
    assert_contains "$out" "peer ack"

    # (2) bare --json: generic structured JSON contract, peer null, no auto-injection.
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer help-agent --json)"
    printf '%s\n' "$out" | jq -e '
        .ok == true and .generic == true and .peer == null
        and (.commands | has("say") and has("send") and has("recv") and has("ack"))
        and .commands.say.mailbox == false and .commands.send.mailbox == true
        and .auto_injection == false
    ' >/dev/null || fail "expected bare --json help-agent to return generic structured JSON contract"

    # (3) --as canonicalizes an alias to the peer and tailors the examples.
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer help-agent --as comet-agent --json)"
    printf '%s\n' "$out" | jq -e '
        .ok == true and .generic == false and .peer == "comet"
        and (.commands.send.example | test("--from comet"))
    ' >/dev/null || fail "expected --as to canonicalize the alias and tailor examples for the peer"

    # (4) CCTRL_PEER produces the SAME peer-specific guidance as --as.
    local via_as via_env
    via_as="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer help-agent --as comet --json)"
    via_env="$(CCTRL_DATA_DIR="$data" CCTRL_PEER=comet "$ROOT/cctrl" peer help-agent --json)"
    [[ "$via_as" == "$via_env" ]] || fail "expected CCTRL_PEER help-agent to match --as help-agent"

    # (5) invalid peer fails (does not fall back to generic guidance).
    rc=0
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer help-agent --as nope-not-real >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected an unknown --as peer to fail rather than print generic guidance"

    echo "ok: peer help-agent generic guidance + --as/CCTRL_PEER canonicalization + structured JSON + invalid peer"
}

test_peer_mcp_say_peer() {
    # plan 011: the MCP `say_peer` tool is direct live-tmux chat (the tool-call form
    # of `cctrl peer say`). It must (a) be advertised in tools/list, (b) pass the
    # body through `cctrl peer say --body-file -` so trailing newlines survive
    # byte-for-byte, (c) map submit:false -> --no-submit and force_busy:true ->
    # --force-busy, (d) reject non-boolean submit/force_busy like the other tools,
    # and (e) NEVER create a mailbox message (no messages.jsonl write).
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local data="$TMPDIR/say-peer-data"
    local log="$TMPDIR/say-peer.log"
    local bytes="$TMPDIR/say-peer-buffer.bin"
    local expected="$TMPDIR/say-peer-expected.bin"
    mkdir -p "$TMPDIR/comet-sp" "$TMPDIR/orchestrator-sp"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet-sp" --agent codex --session TMUX--comet >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orchestrator --dir "$TMPDIR/orchestrator-sp" --agent codex >/dev/null

    local out say_req

    # Plan 110 D1: with no doorbell.json, say_peer refuses a tmux recipient
    # (error code recipient-not-doorbell-enabled) and pastes nothing.
    : > "$log"
    say_req="$(jq -cn '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"say_peer",arguments:{to:"comet",body:"gated"}}}')"
    out="$(printf '%s\n' "$say_req" | PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.error.code == "recipient-not-doorbell-enabled"' >/dev/null \
        || fail "expected say_peer to refuse a non-doorbell recipient: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # CLI peer say stays ungated (operator/FM tool): it still pastes.
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer say comet --json -- "cli say" >/dev/null \
        || fail "expected CLI peer say to stay ungated"
    assert_contains "$(cat "$log")" "paste-buffer"
    enable_delivery_bell "$data" comet

    # (a) advertised in tools/list.
    out="$(
        {
            printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
            printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
        } | PATH="$TMPDIR:$PATH" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator
    )"
    printf '%s\n' "$out" | jq -s -e '[.[].result.tools[]?.name] | index("say_peer") != null' >/dev/null \
        || fail "expected MCP tools/list to advertise say_peer"

    # (b) + default submit: trailing newline preserved through --body-file -, submits.
    : > "$log"
    say_req="$(jq -cn --arg to comet --arg body $'live line one\nlive line two\n' '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"say_peer",arguments:{to:$to,body:$body}}}')"
    out="$(printf '%s\n' "$say_req" | PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_BUFFER_FILE="$bytes" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '
        .result.structuredContent.ok == true
        and .result.structuredContent.data.ok == true
        and .result.structuredContent.data.submitted == true
        and .result.structuredContent.data.status == "ok"
    ' >/dev/null || fail "expected say_peer to submit via the live tmux path with an ok result"
    printf 'live line one\nlive line two\n' > "$expected"
    cmp -s "$bytes" "$expected" || fail "expected say_peer to preserve the trailing newline via --body-file -"
    assert_contains "$(cat "$log")" "send-keys -t =TMUX--comet: Enter"
    # (e) NEVER creates a mailbox message.
    [[ ! -e "$data/messages.jsonl" ]] || fail "say_peer must not create a mailbox message"

    # (c) submit:false -> --no-submit (no Enter is sent).
    : > "$log"
    say_req="$(jq -cn --arg to comet --arg body "draft only" '{jsonrpc:"2.0",id:4,method:"tools/call",params:{name:"say_peer",arguments:{to:$to,body:$body,submit:false}}}')"
    out="$(printf '%s\n' "$say_req" | PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.submitted == false' >/dev/null \
        || fail "expected say_peer submit:false to map to --no-submit"
    assert_not_contains "$(cat "$log")" "send-keys -t TMUX--comet Enter"

    # (c) force_busy:true -> --force-busy is accepted.
    : > "$log"
    say_req="$(jq -cn --arg to comet --arg body "busy override" '{jsonrpc:"2.0",id:5,method:"tools/call",params:{name:"say_peer",arguments:{to:$to,body:$body,force_busy:true}}}')"
    out="$(printf '%s\n' "$say_req" | PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.submitted == true' >/dev/null \
        || fail "expected say_peer force_busy:true to succeed"

    # (d) non-boolean submit is a validation error, same style as the other tools.
    out="$(printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"say_peer","arguments":{"to":"comet","body":"x","submit":"yes"}}}' | PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.ok == false and .result.structuredContent.error.code == "validation" and .result.structuredContent.error.message == "submit must be a boolean"' >/dev/null \
        || fail "expected non-boolean submit to be a validation error"

    # (d) non-boolean force_busy is a validation error too.
    out="$(printf '%s\n' '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"say_peer","arguments":{"to":"comet","body":"x","force_busy":1}}}' | PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.error.code == "validation" and .result.structuredContent.error.message == "force_busy must be a boolean"' >/dev/null \
        || fail "expected non-boolean force_busy to be a validation error"

    echo "ok: MCP say_peer is direct live-tmux chat — preserves trailing newlines, maps submit/force_busy, creates no mailbox message"
}

test_peer_direct_non_local_host_hint() {
    # A peer whose host metadata differs from the current host label must NOT be
    # auto-SSH'd; direct commands fail with an actionable `--host` hint.
    make_fake_tmux "$TMPDIR/tmux"
    local meta="$TMPDIR/peer-host-meta"
    local data="$TMPDIR/peer-host-data"
    mkdir -p "$meta"
    CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer register comet --host studio --agent codex --session TMUX--comet >/dev/null

    local out rc
    # Human `peer say` prints the reason plus the top-level `--host` hint.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer say comet -- "hi" 2>&1)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for non-local peer say"
    assert_contains "$out" "cctrl --host studio peer say comet"

    # JSON `peer session` surfaces remote-host status.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer session comet --json)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for non-local peer session"
    printf '%s\n' "$out" | jq -e '.ok == false and .status == "remote-host" and .host == "studio"' >/dev/null || fail "expected remote-host status"

    # peer attach also refuses and hints.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer attach comet 2>&1)" || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for non-local peer attach"
    assert_contains "$out" "cctrl --host studio peer attach comet"

    echo "ok: non-local peer host metadata fails with a --host hint instead of auto-SSH"
}

test_peer_attach_remote_forwarding_tty() {
    # `cctrl --host <host> peer attach <peer>` is interactive: the forwarding
    # layer must request a TTY (ssh -t), the same as `session attach`.
    make_fake_ssh "$TMPDIR/ssh"
    local rootcopy="$TMPDIR/cctrl-peerattach-copy"
    local log="$TMPDIR/peer-attach-ssh.log"
    mkdir -p "$rootcopy/data"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"ms":{"hostname":"example.invalid","user":"tester"}}\n' > "$rootcopy/data/hosts.json"

    : > "$log"
    PATH="$TMPDIR:$PATH" SSH_LOG="$log" \
        "$rootcopy/cctrl" --host ms peer attach comet >/dev/null 2>&1 || true

    local ssh_log
    ssh_log="$(cat "$log")"
    assert_contains "$ssh_log" "SSH -t tester@example.invalid"
    assert_contains "$ssh_log" "peer\\ attach\\ comet"

    echo "ok: cctrl --host <host> peer attach requests a TTY (ssh -t)"
}

test_peer_ls_shows_session_and_status() {
    # Human `peer ls` shows the backing SESSION column and live/offline status by
    # default, without dropping any existing --json fields.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local meta="$TMPDIR/peer-ls-meta"
    local data="$TMPDIR/peer-ls-data"
    mkdir -p "$meta"
    cat > "$meta/demo.json" <<'JSON'
{"purpose":"peer chat target","created_at":"2026-06-11T10:00:00Z","peer":"comet"}
JSON
    local out
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer ls)"
    assert_contains "$out" "SESSION"
    assert_contains "$out" "STATUS"
    assert_contains "$out" "demo"
    assert_contains "$out" "live"

    # An offline manual peer (recorded session not live) shows offline.
    local off_data="$TMPDIR/peer-ls-off-data"
    CCTRL_DATA_DIR="$off_data" CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" peer register comet --agent codex --session TMUX--gone >/dev/null
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$off_data" CCTRL_SESSION_METADATA_DIR="$TMPDIR/peer-ls-empty-meta" \
        TMUX_FAKE_HAS_SESSION="" \
        "$ROOT/cctrl" peer ls)"
    assert_contains "$out" "offline"

    # --json still carries the full peer objects (tmux_target preserved).
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="demo" TMUX_FAKE_HAS_SESSION="demo" \
        "$ROOT/cctrl" peer ls --json)"
    printf '%s\n' "$out" | jq -e '.peers[] | select(.name == "comet") | .tmux_target == "demo"' >/dev/null \
        || fail "expected peer ls --json to keep tmux_target field"

    echo "ok: peer ls human output shows SESSION + live/offline while --json keeps all fields"
}

test_peer_ls_no_literal_escape() {
    # Plan 112 T1: `peer ls` printed a literal `\033[0;32mlive` (the colour
    # string reached a %s slot) and an empty SESSION field shifted every later
    # column (@tsv + IFS tab merged it). REAL tmux on the suite's private
    # server: one live session-backed peer, one offline one, one with no
    # session. Checked without a tty and under script(1) with a pty.
    local data="$TMPDIR/p112-ls-data" home="$TMPDIR/p112-ls-home" s="TMUX--p112-ls-$$" gone="TMUX--p112-gone-$$" out plain line
    mkdir -p "$home"
    CCTRL_DATA_DIR="$data" HOME="$home" "$ROOT/cctrl" peer register p112-live --dir /p112/live --agent claude --session "$s" --purpose "live purpose" >/dev/null
    CCTRL_DATA_DIR="$data" HOME="$home" "$ROOT/cctrl" peer register p112-off --dir /p112/off --agent claude --session "$gone" >/dev/null
    CCTRL_DATA_DIR="$data" HOME="$home" "$ROOT/cctrl" peer register p112-none --dir /p112/none --agent codex >/dev/null
    tmux new-session -d -s "$s" -x 80 -y 20 "sleep 300" || fail "tmux new-session failed"
    out="$(CCTRL_DATA_DIR="$data" HOME="$home" CCTRL_SESSION_METADATA_DIR="$TMPDIR/p112-ls-meta" "$ROOT/cctrl" peer ls 2>&1)" || { tmux kill-session -t "=$s" 2>/dev/null || true; fail "peer ls failed: $out"; }
    local tty_out=""
    if script -q /dev/null true >/dev/null 2>&1; then
        tty_out="$(CCTRL_DATA_DIR="$data" HOME="$home" CCTRL_SESSION_METADATA_DIR="$TMPDIR/p112-ls-meta" script -q /dev/null "$ROOT/cctrl" peer ls 2>&1 </dev/null)" || true
    fi
    tmux kill-session -t "=$s" 2>/dev/null || true
    # shellcheck disable=SC1003 # the literal four characters backslash-0-3-3
    assert_not_contains "$out" '\033'
    assert_not_contains "$out" '\e['
    if [[ -n "$tty_out" ]]; then
        assert_not_contains "$tty_out" '\033'
        assert_contains "$tty_out" "p112-live"
    fi
    # Real ESC bytes are still there (colour kept), and the visible text lines up.
    assert_contains "$out" $'\033[0;32mlive'
    plain="$(printf '%s\n' "$out" | perl -pe 's/\e\[[0-9;]*m//g; s/\r//g')"
    line="$(printf '%s\n' "$plain" | grep ' p112-live ')" || fail "no p112-live row: $plain"
    [[ "$line" =~ ^\ \ p112-live\ +manual\ +claude\ +$s\ +live\ +/p112/live\ +[a-z,]*\ live\ purpose$ ]] || fail "live row misaligned: [$line]"
    line="$(printf '%s\n' "$plain" | grep ' p112-off ')" || fail "no p112-off row"
    [[ "$line" =~ ^\ \ p112-off\ +manual\ +claude\ +$gone\ +offline\ +/p112/off\ + ]] || fail "offline row misaligned: [$line]"
    # No session: SESSION shows '-' and DIR stays in its own column (no shift).
    line="$(printf '%s\n' "$plain" | grep ' p112-none ')" || fail "no p112-none row"
    [[ "$line" =~ ^\ \ p112-none\ +manual\ +codex\ +-\ +offline\ +/p112/none\ + ]] || fail "sessionless row shifted: [$line]"
    echo "ok: peer ls prints real colour escapes only, no literal \\033, columns aligned (with and without a tty)"
}

test_peer_as_flag_on_every_subcommand() {
    # Plan 112 T2: --as NAME on send, reply, show, recv, check, ack, ls,
    # overview, deliver (and inbox/outbox); --from kept as an alias on send and
    # reply; --as and --from with different values is a usage error (rc 64)
    # that writes nothing.
    local data="$TMPDIR/p112-as-data" home="$TMPDIR/p112-as-home" out rc id id2 lines
    mkdir -p "$home"
    setup_mailbox_peers "$data"
    _p112() { CCTRL_DATA_DIR="$data" HOME="$home" "$ROOT/cctrl" "$@"; }

    # send: --as, --from, both equal
    out="$(_p112 peer send comet --as orchestrator --json -- one)"; jq -e '.from == "orchestrator"' <<< "$out" >/dev/null || fail "send --as: $out"
    id="$(jq -r '.id' <<< "$out")"
    out="$(_p112 peer send comet --from orchestrator --json -- two)"; jq -e '.from == "orchestrator"' <<< "$out" >/dev/null || fail "send --from: $out"
    out="$(_p112 peer send comet --as orchestrator --from orchestrator --json -- three)"; jq -e '.from == "orchestrator"' <<< "$out" >/dev/null || fail "send --as = --from: $out"
    lines="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    # send: conflict, JSON and text, nothing written
    rc=0; out="$(_p112 peer send comet --as orchestrator --from wrong-peer --json -- bad 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "send --as/--from conflict: expected 64, got $rc"
    jq -e '.ok == false and .error.code == "validation" and (.error.message | test("--from is an alias"))' <<< "$out" >/dev/null || fail "send conflict json: $out"
    rc=0; out="$(_p112 peer send comet --from wrong-peer --as orchestrator -- bad 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "send conflict text: expected 64, got $rc"
    assert_contains "$out" "name different senders"
    rc=0; out="$(_p112 peer send comet --as orchestrator --from wrong-peer --deliver --json -- bad 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "send --deliver conflict: expected 64, got $rc"
    [[ "$(wc -l < "$data/messages.jsonl" | tr -d ' ')" == "$lines" ]] || fail "a conflicting send wrote a message"

    # check / recv / ack --as
    out="$(_p112 peer check --as comet --json)"; jq -e '.peer == "comet" and .queued == 3' <<< "$out" >/dev/null || fail "check --as: $out"
    out="$(_p112 peer recv --as comet --all --json)"; jq -e '.count == 3' <<< "$out" >/dev/null || fail "recv --as: $out"

    # show --as: scoped to mail NAME sent or received; unscoped without it
    out="$(_p112 peer show "$id" --as comet --json)"; jq -e --arg id "$id" '.id == $id and .to == "comet" and has("verification")' <<< "$out" >/dev/null || fail "show --as recipient: $out"
    out="$(_p112 peer show "$id" --as orchestrator --json)"; jq -e --arg id "$id" '.id == $id' <<< "$out" >/dev/null || fail "show --as sender: $out"
    out="$(_p112 peer show "$id" --json)"; jq -e --arg id "$id" '.id == $id' <<< "$out" >/dev/null || fail "show without --as: $out"
    rc=0; out="$(_p112 peer show "$id" --as wrong-peer --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "show --as a third peer must not return the message"
    assert_contains "$out" "Unknown message"
    rc=0; out="$(_p112 peer show "$id" --as no-such-peer --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "show --as an unknown peer must fail"
    rc=0; _p112 peer show "$id" --as >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "show --as without a value: expected 64, got $rc"

    # reply: --from alias, conflict
    rc=0; out="$(_p112 peer reply "$id" --as comet --from orchestrator --json -- bad 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "reply --as/--from conflict: expected 64, got $rc"
    jq -e '.error.code == "validation"' <<< "$out" >/dev/null || fail "reply conflict json: $out"
    lines="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    out="$(_p112 peer reply "$id" --from comet --json -- "reply via from")" || fail "reply --from failed: $out"
    [[ "$(wc -l < "$data/messages.jsonl" | tr -d ' ')" -eq $((lines + 1)) ]] || fail "reply --from wrote no message"
    tail -n 1 "$data/messages.jsonl" | jq -e '.from == "comet" and .to == "orchestrator" and .body == "reply via from"' >/dev/null \
        || fail "reply --from: wrong message $(tail -n 1 "$data/messages.jsonl")"
    jq -e --arg id "$id" 'select(.id == $id) | .status == "acked"' "$data/messages.jsonl" >/dev/null || fail "reply --from did not ack the original"
    id2="$(jq -r '.id' <<< "$(_p112 peer show "$(tail -n 1 "$data/messages.jsonl" | jq -r .id)" --as orchestrator --json)")"
    _p112 peer recv --as orchestrator --json >/dev/null
    out="$(_p112 peer ack "$id2" --as orchestrator --json)"; jq -e '.status == "acked"' <<< "$out" >/dev/null || fail "ack --as: $out"

    # ls --as: validated, named in JSON and the text header; listing unchanged
    out="$(_p112 peer ls --as comet --json)"; jq -e '.as == "comet" and (.peers | length) == 3' <<< "$out" >/dev/null || fail "ls --as json: $out"
    out="$(_p112 peer ls --json)"; jq -e 'has("as") | not' <<< "$out" >/dev/null || fail "ls without --as gained an as field"
    out="$(_p112 peer ls --as comet)"; assert_contains "$out" "(as comet)"
    rc=0; _p112 peer ls --as no-such-peer >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "ls --as an unknown peer must fail"

    # overview --as (existing) still works
    out="$(_p112 peer overview --as comet --json)"; jq -e '.identity.name == "comet"' <<< "$out" >/dev/null || fail "overview --as: $out"

    # deliver --as: stands in for the target; a different target or --all is 64
    _p112 peer send comet --as orchestrator --json -- "for deliver" >/dev/null
    out="$(_p112 peer deliver --as comet --dry-run --json)"; jq -e '.results[0].peer == "comet" and .results[0].dry_run == true' <<< "$out" >/dev/null || fail "deliver --as: $out"
    out="$(_p112 peer deliver comet --as comet --dry-run --json)"; jq -e '.results[0].peer == "comet"' <<< "$out" >/dev/null || fail "deliver target + same --as: $out"
    rc=0; out="$(_p112 peer deliver orchestrator --as comet --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "deliver target/--as mismatch: expected 64, got $rc"
    rc=0; out="$(_p112 peer deliver --all --as comet --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "deliver --all --as: expected 64, got $rc"

    # inbox / outbox keep --as
    out="$(_p112 peer outbox --as orchestrator --json)"; jq -e 'length >= 4' <<< "$out" >/dev/null || fail "outbox --as: $out"
    out="$(_p112 peer inbox --as comet --json)"; jq -e 'type == "array"' <<< "$out" >/dev/null || fail "inbox --as: $out"

    # Help names --as on every mailbox subcommand and the --from alias.
    out="$(_p112 peer help)"
    assert_contains "$out" "peer show <message-id> [--as NAME]"
    assert_contains "$out" "peer ls [--as NAME]"
    assert_contains "$out" "peer deliver <peer|--as NAME|--all>"
    assert_contains "$out" "peer send <to> [--as NAME|--from NAME]"
    assert_contains "$out" "peer reply <message-id> [--as NAME|--from NAME]"
    assert_contains "$out" "--from is an alias on send and reply"
    unset -f _p112
    echo "ok: --as on every mailbox subcommand, --from alias on send/reply, conflicting --as/--from is rc 64 and writes nothing"
}

test_peer_contract_docs() {
    # Plan 026: the peer operating contract must live where agents actually read
    # (AGENTS.md + CLAUDE.md routing), and the README must document the sender
    # envelope, peer_overview, and the dangling-address limitation.
    local agents="$ROOT/AGENTS.md" claude="$ROOT/CLAUDE.md" readme="$ROOT/README.md"
    grep -q '^## Peer messaging' "$agents" || fail "AGENTS.md missing '## Peer messaging' section"
    grep -q 'cctrl peer ack' "$agents" || fail "AGENTS.md contract missing concrete 'cctrl peer ack' command"
    grep -q 'cctrl peer reply' "$agents" || fail "AGENTS.md contract missing 'cctrl peer reply'"
    grep -q 'sender' "$agents" || fail "AGENTS.md contract missing sender identity"
    grep -qi 'peer' "$claude" || fail "CLAUDE.md missing a peer routing entry"
    grep -q 'peer_overview' "$readme" || fail "README.md missing peer_overview documentation"
    grep -qi 'an address can dangle' "$readme" || fail "README.md missing the dangling-address limitation"
    # Plan 112: --as on every mailbox subcommand, --from an alias on send/reply.
    grep -q 'every mailbox subcommand takes it; `--from` is' "$agents" || fail "AGENTS.md peer contract missing the --as/--from alias rule"
    grep -q '`--as NAME` names you on every mailbox subcommand' "$readme" || fail "README.md missing the consistent --as rule"
    # Contract stays compact: <=42 lines between the heading and the next '## ' (or EOF).
    local n
    n="$(awk '/^## Peer messaging/{f=1;next}/^## /{if(f)exit}f' "$agents" | wc -l | tr -d ' ')"
    [[ "$n" -le 42 ]] || fail "AGENTS.md peer contract too long ($n lines > 42)"
    # Public-repo hygiene: no environment specifics inside the contract section.
    if grep -Eq 'TMUX--|home\.[A-Za-z0-9-]+\.|\.ts\.net|homelab|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|:[0-9]{4}\b' \
        <<< "$(awk '/^## Peer messaging/{f=1;next}/^## /{if(f)exit}f' "$agents")"; then
        fail "AGENTS.md peer contract contains environment specifics"
    fi
    echo "ok: peer operating contract in AGENTS.md + CLAUDE.md routing + README envelope/overview/limitation docs"
}

# True when $ROOT is the top of a git work tree. The install gate runs the
# suite from a `git archive` release tree, which has no .git: tests that read
# git's view of tracked files must skip there instead of failing.
_root_is_git_checkout() {
    git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
        && [[ "$(cd -P "$(git -C "$ROOT" rev-parse --show-toplevel)" && pwd -P)" == "$(cd -P "$ROOT" && pwd -P)" ]]
}

test_public_hygiene_tracked_files_clean() {
    # cctrl is a public repo: no tracked file
    # may hold a private IP, a tailnet (*.ts.net) name or a home path naming a
    # real user. Exceptions are justified in tests/public-hygiene-allowlist.txt.
    if ! _root_is_git_checkout; then
        echo "SKIP: not a git checkout (install gate archive tree); the hygiene check reads tracked files"
        return 0
    fi
    local out rc=0
    out="$(python3 "$ROOT/tests/check-public-hygiene.py" --root "$ROOT" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "public hygiene check found private detail (rc=$rc):
$out"
    echo "ok: tracked files carry no private IPs, tailnet names or home paths"
}

test_public_hygiene_check_bites() {
    # The check must block each category, in tree and --staged mode, print
    # only masked values, and pass RFC 5737 addresses and allowlisted users.
    # Values are assembled at runtime so this file never holds one.
    local d="$TMPDIR/pub-hygiene" chk="$ROOT/tests/check-public-hygiene.py" out rc cat_n
    local ip="192.168"".7.21" cg="100.100"".3.4" ts="box.tail1234.ts"".net" usr="alice""real"
    rm -rf "$d"; mkdir -p "$d"
    git -C "$d" init -q
    printf 'ok 192.0.2.1 and 127.0.0.1 and /Users/me/x and /Users/Shared/y\n' > "$d/clean.md"
    printf '%s\n' "url http://$ip:5984/db" "peer $cg" "host $ts" "path /Users/$usr/dev" \
        "proj -Users-$usr-dev-x" "linux /home/$usr/src" "env HOME=/home/$usr" "enc -Users-$usr" \
        "var IP_$ip" > "$d/dirty.md"
    git -C "$d" add clean.md
    rc=0; out="$(cd "$d" && python3 "$chk" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "hygiene check flagged a clean file (rc=$rc): $out"
    git -C "$d" add dirty.md
    rc=0; out="$(cd "$d" && python3 "$chk" --staged 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "hygiene check --staged did not block (rc=$rc): $out"
    for cat_n in 'private-ip:3' 'tailnet:1' 'home-path:5'; do
        [[ "$(grep -c "dirty.md:[0-9]*: ${cat_n%%:*}:" <<< "$out")" == "${cat_n##*:}" ]] \
            || fail "hygiene check: expected ${cat_n##*:} ${cat_n%%:*} hit(s): $out"
    done
    if grep -qF -e "$ip" -e "$cg" -e "$ts" -e "$usr" <<< "$out"; then
        fail "hygiene check printed an unmasked value: $out"
    fi
    rc=0; out="$(cd "$d" && python3 "$chk" 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "hygiene check (tracked mode) did not block (rc=$rc): $out"
    printf 'home-path %s\nprivate-ip %s dirty.md\nprivate-ip %s\ntailnet %s\nprivate-ip 127.0.0.1\nhome-path me\n' \
        "$usr" "$ip" "$cg" "$ts" > "$d/allow.txt"
    rc=0; out="$(cd "$d" && python3 "$chk" --staged --allowlist "$d/allow.txt" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "allowlisted values still blocked (rc=$rc): $out"
    printf 'bogus-category x\n' > "$d/bad.txt"
    rc=0; (cd "$d" && python3 "$chk" --allowlist "$d/bad.txt" >/dev/null 2>&1) || rc=$?
    [[ "$rc" -eq 2 ]] || fail "malformed allowlist did not exit 2 (rc=$rc)"
    rc=0; out="$(cd "$d" && python3 "$chk" "$d/no-such-file.md" 2>&1)" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "a missing FILE argument did not exit 2 (rc=$rc): $out"
    # A tree with no .git (a git-archive release) is exit 3, not git's raw 128.
    local nogit="$TMPDIR/pub-hygiene-nogit"
    rm -rf "$nogit"; mkdir -p "$nogit"; cp "$d/dirty.md" "$nogit/"
    rc=0; out="$(GIT_CEILING_DIRECTORIES="$TMPDIR" python3 "$chk" --root "$nogit" 2>&1)" || rc=$?
    [[ "$rc" -eq 3 ]] || fail "a tree with no .git did not exit 3 (rc=$rc): $out"
    assert_contains "$out" "not a git work tree"
    echo "ok: public hygiene check blocks private IPs, tailnet names and home paths, masked; allowlist works; no .git is exit 3"
}

# ── Plan 051: persist conversation_id tests ──────────────────────────

test_update_metadata_field_preserves_keys() {
    # _session_update_metadata_field merges a single field without clobbering
    # any existing keys. Tested via backfill --apply which calls the function.
    local meta="$TMPDIR/bf-merge-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cat > "$meta/TMUX--merge-test.json" <<'JSON'
{"name":"TMUX--merge-test","created_at":"2026-08-03T10:00:00Z","cwd":"/tmp/test","purpose":"original","agent":"claude","launch_command":"cctrl start --resume aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","cctrl_managed":true,"conversation_id":null}
JSON
    local before
    before="$(shasum -a 256 "$meta/TMUX--merge-test.json" | awk '{print $1}')"
    CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$TMPDIR/bf-merge-host-id" "$ROOT/cctrl" session backfill-ids --apply >/dev/null 2>&1
    local result
    result="$(session_record_json "TMUX--merge-test" "$meta")"
    assert_contains "$result" '"purpose": "original"'
    assert_contains "$result" '"agent": "claude"'
    assert_contains "$result" '"created_at": "2026-08-03T10:00:00Z"'
    assert_contains "$result" '"conversation_id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"'
    assert_contains "$result" '"cctrl_managed": true'
    [[ "$before" == "$(shasum -a 256 "$meta/TMUX--merge-test.json" | awk '{print $1}')" ]] || fail "legacy input was rewritten during lazy promotion"
    echo "ok: lazy promotion preserves all keys and leaves legacy input immutable"
}

test_update_metadata_field_missing_record() {
    # _session_update_metadata_field returns non-zero and does not create a file
    # when the record doesn't exist.
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    rm -f "$CCTRL_SESSION_METADATA_DIR/TMUX--nonexistent.json"
    local wrapper="$TMPDIR/test-update-field.sh"
    cat > "$wrapper" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
SESSION_METADATA_DIR="$1"
_session_metadata_file() {
    local safe
    safe="$(printf '%s' "$1" | tr '/:' '__')"
    printf '%s/%s.json' "$SESSION_METADATA_DIR" "$safe"
}
_session_update_metadata_field() {
    local session_name="$1" field="$2" value="$3"
    local file tmp
    file="$(_session_metadata_file "$session_name")"
    [[ -f "$file" ]] || return 1
    tmp="$(mktemp "$SESSION_METADATA_DIR/tmp.XXXXXX")" || return 1
    if jq --arg f "$field" --arg v "$value" \
        'if $v == "" then .[$f] = null else .[$f] = $v end' \
        "$file" > "$tmp" 2>/dev/null; then
        mv "$tmp" "$file"
    else
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
}
_session_update_metadata_field "$2" "$3" "$4"
SH
    chmod +x "$wrapper"
    local rc=0
    "$wrapper" "$CCTRL_SESSION_METADATA_DIR" "TMUX--nonexistent" "conversation_id" "some-uuid" 2>/dev/null || rc=$?
    [[ $rc -ne 0 ]] || fail "expected non-zero return for missing record"
    [[ ! -f "$CCTRL_SESSION_METADATA_DIR/TMUX--nonexistent.json" ]] || fail "should not create file for missing record"
    echo "ok: _session_update_metadata_field returns non-zero and does not create file for missing record"
}

test_update_metadata_field_malformed_json() {
    # _session_update_metadata_field leaves a malformed file untouched and returns non-zero.
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    printf 'this is not json {{{' > "$CCTRL_SESSION_METADATA_DIR/TMUX--malformed.json"
    local wrapper="$TMPDIR/test-update-malformed.sh"
    cat > "$wrapper" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
SESSION_METADATA_DIR="$1"
_session_metadata_file() {
    local safe
    safe="$(printf '%s' "$1" | tr '/:' '__')"
    printf '%s/%s.json' "$SESSION_METADATA_DIR" "$safe"
}
_session_update_metadata_field() {
    local session_name="$1" field="$2" value="$3"
    local file tmp
    file="$(_session_metadata_file "$session_name")"
    [[ -f "$file" ]] || return 1
    tmp="$(mktemp "$SESSION_METADATA_DIR/tmp.XXXXXX")" || return 1
    if jq --arg f "$field" --arg v "$value" \
        'if $v == "" then .[$f] = null else .[$f] = $v end' \
        "$file" > "$tmp" 2>/dev/null; then
        mv "$tmp" "$file"
    else
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
}
_session_update_metadata_field "$2" "$3" "$4"
SH
    chmod +x "$wrapper"
    local rc=0
    "$wrapper" "$CCTRL_SESSION_METADATA_DIR" "TMUX--malformed" "conversation_id" "some-uuid" 2>/dev/null || rc=$?
    [[ $rc -ne 0 ]] || fail "expected non-zero return for malformed json"
    local content
    content="$(cat "$CCTRL_SESSION_METADATA_DIR/TMUX--malformed.json")"
    [[ "$content" == "this is not json {{{"  ]] || fail "malformed file should be untouched, got: $content"
    echo "ok: _session_update_metadata_field leaves malformed json untouched"
}

test_backfill_ids_fills_resume_flag() {
    # Backfill fills conversation_id from --resume UUID in launch_command.
    local meta="$TMPDIR/bf-fill-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cp "$ROOT/tests/fixtures/backfill/TMUX--resume-test.json" "$meta/"
    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids --apply)"
    assert_contains "$out" "1 filled"
    local result
    result="$(session_record_json "TMUX--resume-test" "$meta")"
    assert_contains "$result" '"conversation_id": "a1b2c3d4-e5f6-7890-abcd-ef1234567890"'
    echo "ok: backfill-ids fills the --resume case from fixture"
}

test_backfill_ids_refuses_uuid_in_cwd() {
    # Backfill does NOT fill when the UUID appears only in the cwd, not after --resume/-r.
    local meta="$TMPDIR/bf-cwd-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cp "$ROOT/tests/fixtures/backfill/TMUX--ms--spawndryrun.json" "$meta/"
    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids --apply)"
    assert_contains "$out" "1 unrecoverable"
    local result
    result="$(jq -r '.conversation_id // empty' "$meta/TMUX--ms--spawndryrun.json")"
    [[ -z "$result" || "$result" == "null" ]] || fail "UUID-in-cwd false positive should not be filled, got: $result"
    echo "ok: backfill-ids refuses UUID-in-cwd false positive"
}

test_backfill_ids_already_set() {
    # Backfill does not overwrite a record that already has conversation_id.
    local meta="$TMPDIR/bf-already-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cp "$ROOT/tests/fixtures/backfill/TMUX--already-set.json" "$meta/"
    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids --apply)"
    assert_contains "$out" "already-set"
    local result
    result="$(jq -r '.conversation_id' "$meta/TMUX--already-set.json")"
    [[ "$result" == "deadbeef-1234-5678-9abc-def012345678" ]] || fail "already-set record should keep its value"
    echo "ok: backfill-ids does not overwrite already-set records"
}

test_backfill_ids_dry_run_writes_nothing() {
    # Default (--dry-run) mode writes nothing.
    local meta="$TMPDIR/bf-dryrun-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cp "$ROOT/tests/fixtures/backfill/TMUX--resume-test.json" "$meta/"
    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids)"
    assert_contains "$out" "DRY RUN"
    assert_contains "$out" "1 filled"
    local result
    result="$(jq -r '.conversation_id // empty' "$meta/TMUX--resume-test.json")"
    [[ -z "$result" || "$result" == "null" ]] || fail "dry-run should not write, got: $result"
    echo "ok: backfill-ids --dry-run writes nothing"
}

test_backfill_ids_idempotent() {
    # Second run after --apply fills zero.
    local meta="$TMPDIR/bf-idemp-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cp "$ROOT/tests/fixtures/backfill/TMUX--resume-test.json" "$meta/"
    CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids --apply >/dev/null 2>&1
    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids --apply)"
    assert_contains "$out" "0 filled"
    assert_contains "$out" "already-set"
    echo "ok: backfill-ids is idempotent (second run fills zero)"
}

test_backfill_ids_json() {
    # --json emits structured output with mode, counts, and records.
    local meta="$TMPDIR/bf-json-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cp "$ROOT/tests/fixtures/backfill/TMUX--resume-test.json" "$meta/"
    cp "$ROOT/tests/fixtures/backfill/TMUX--already-set.json" "$meta/"
    cp "$ROOT/tests/fixtures/backfill/TMUX--no-uuid.json" "$meta/"
    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session backfill-ids --json)"
    printf '%s' "$out" | jq -e '.mode == "dry-run"' >/dev/null || fail "expected mode dry-run"
    printf '%s' "$out" | jq -e '.filled == 1' >/dev/null || fail "expected 1 filled"
    printf '%s' "$out" | jq -e '.already_set == 1' >/dev/null || fail "expected 1 already_set"
    printf '%s' "$out" | jq -e '.unrecoverable == 1' >/dev/null || fail "expected 1 unrecoverable"
    printf '%s' "$out" | jq -e '.records | length == 3' >/dev/null || fail "expected 3 records"
    echo "ok: backfill-ids --json emits structured output"
}

test_active_session_count_excludes_unmanaged() {
    # _active_session_count only counts managed sessions, not plain tmux.
    local bin="$TMPDIR/countbin"
    mkdir -p "$bin"
    make_fake_tmux "$bin/tmux"
    # Patch fake tmux: show-option returns 1 only for managed sessions (not unmanaged-shell).
    # The default make_fake_tmux returns 1 for ALL show-option calls, which
    # falsely marks every session as cctrl_managed.
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "$1" in
    list-sessions)
        IFS=$'\n'
        for s in $TMUX_FAKE_SESSIONS; do
            printf '%s: 1 windows (created Mon Jan  1 00:00:00 2024)\n' "$s"
        done
        exit 0
        ;;
    list-panes)
        printf '%%0 [200x50] [active] (pid %s)\n' "${TMUX_FAKE_PANE_PID:-12345}"
        exit 0
        ;;
    capture-pane) exit 0 ;;
    show-buffer) printf '%s\n' "${TMUX_FAKE_PANE_CONTENT:-}" ; exit 0 ;;
    display)
        if [[ "$*" == *pane_in_mode* ]]; then
            printf '%s\n' "${TMUX_FAKE_PANE_IN_MODE:-0}"
        else
            printf '0\n'
        fi
        exit 0
        ;;
    show-option)
        # Only return "1" for sessions whose name starts with "TMUX--"
        if [[ "$*" == *TMUX--* ]]; then printf '1\n'; else printf '\n'; fi
        exit 0
        ;;
    *) exit 0 ;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *7777* ]]; then echo "claude --remote-control"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    # Create one managed session with metadata only; the unmanaged has nothing.
    local meta="$TMPDIR/count-meta"
    rm -rf "$meta"; mkdir -p "$meta"
    cat > "$meta/TMUX--managed.json" <<'JSON'
{"name":"TMUX--managed","agent":"claude","cctrl_managed":true,"created_at":"2026-08-03T10:00:00Z"}
JSON
    local out
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS=$'TMUX--managed\nunmanaged-shell' TMUX_FAKE_PANE_PID=7777 "$ROOT/cctrl" session ls --json)"
    local total managed_count
    total="$(printf '%s' "$out" | jq 'length')"
    managed_count="$(printf '%s' "$out" | jq '[.[] | select(.managed)] | length')"
    [[ "$total" -ge 2 ]] || fail "expected at least 2 total sessions"
    [[ "$managed_count" -lt "$total" ]] || fail "expected unmanaged session to not be counted as managed"
    echo "ok: _active_session_count uses the managed filter"
}

test_session_list_refresh_writes_on_change() {
    # Listing reports a discovered live id but intentionally leaves legacy
    # metadata unchanged; promotion belongs to explicit mutating paths.
    local bin="$TMPDIR/refreshbin" sdir="$TMPDIR/refresh-sessions" pdir="$TMPDIR/refresh-projects"
    mkdir -p "$bin" "$sdir" "$pdir"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *9999* ]]; then echo "claude --remote-control"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/9999.json" <<'JSON'
{"pid":9999,"sessionId":"live-uuid-refreshed","updatedAt":1700000000000,"bridgeSessionId":"session_bridge"}
JSON
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--refresh.json" <<'JSON'
{"name":"TMUX--refresh","agent":"claude","cctrl_managed":true,"created_at":"2026-08-03T10:00:00Z","conversation_id":null,"transcript_path":null}
JSON
    local out result
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--refresh" TMUX_FAKE_PANE_PID=9999 "$ROOT/cctrl" session ls --json)"
    result="$(jq -r '.conversation_id // empty' "$CCTRL_SESSION_METADATA_DIR/TMUX--refresh.json")"
    [[ -z "$result" ]] || fail "read-only session ls rewrote legacy conversation_id: $result"
    [[ "$(jq -r '.[0].session_id' <<< "$out")" == "live-uuid-refreshed" ]] || fail "session ls did not report discovered live id"
    echo "ok: session ls reports discovered identity without metadata backfill"
}

test_session_list_refresh_skips_when_unchanged() {
    # When the live session_id matches stored conversation_id, no write happens.
    local bin="$TMPDIR/nowritebin" sdir="$TMPDIR/nowrite-sessions" pdir="$TMPDIR/nowrite-projects"
    mkdir -p "$bin" "$sdir" "$pdir"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *8888* ]]; then echo "claude --remote-control"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/8888.json" <<'JSON'
{"pid":8888,"sessionId":"already-known-uuid","updatedAt":1700000000000,"bridgeSessionId":"session_bridge"}
JSON
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--nowrite.json" <<'JSON'
{"name":"TMUX--nowrite","agent":"claude","cctrl_managed":true,"created_at":"2026-08-03T10:00:00Z","conversation_id":"already-known-uuid","transcript_path":null}
JSON
    local mtime_before mtime_after
    mtime_before="$(stat -f %m "$CCTRL_SESSION_METADATA_DIR/TMUX--nowrite.json")"
    sleep 1
    PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--nowrite" TMUX_FAKE_PANE_PID=8888 "$ROOT/cctrl" session ls --json >/dev/null 2>&1
    mtime_after="$(stat -f %m "$CCTRL_SESSION_METADATA_DIR/TMUX--nowrite.json")"
    [[ "$mtime_before" == "$mtime_after" ]] || fail "file should not be written when unchanged (mtime before=$mtime_before after=$mtime_after)"
    echo "ok: session ls refresh skips write when conversation_id unchanged"
}

test_launch_resume_captures_conversation_id() {
    # --resume <uuid> populates conversation_id on the session record.
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/resume-project"
    local log="$TMPDIR/resume-tmux.log"
    mkdir -p "$project"
    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=claude CCTRL_EMIT_SESSION=1 \
        CCTRL_RESUME_POLL_TIMEOUT=0 \
        "$ROOT/cctrl" start -d "$project" --resume a1b2c3d4-e5f6-7890-abcd-ef1234567890 2>&1)"
    assert_contains "$out" "detached session started"
    local result
    result="$(session_record_json "TMUX--resume-project" | jq -r '.conversation_id // empty')"
    [[ "$result" == "a1b2c3d4-e5f6-7890-abcd-ef1234567890" ]] || fail "expected conversation_id from --resume, got: $result"
    echo "ok: --resume <uuid> populates conversation_id on the record"
}

test_launch_stdout_closes_promptly() {
    # Command substitution out="$(cctrl start -d ...)" completes promptly,
    # not blocked by the background poll.
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/stdout-project"
    local log="$TMPDIR/stdout-tmux.log"
    mkdir -p "$project"
    : > "$log"
    local start_time end_time elapsed
    start_time="$(date +%s)"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=claude CCTRL_EMIT_SESSION=1 \
        CCTRL_RESUME_POLL_TIMEOUT=10 CCTRL_RESUME_POLL_INTERVAL=2 \
        "$ROOT/cctrl" start -d "$project" 2>&1)"
    end_time="$(date +%s)"
    elapsed=$((end_time - start_time))
    [[ "$elapsed" -lt 8 ]] || fail "command substitution took ${elapsed}s (should be <8s); stdout likely inherited by poll"
    assert_contains "$out" "detached session started"
    echo "ok: start -d stdout closes promptly (poll does not block command substitution)"
}

test_launch_metadata_write_warns() {
    # Failed metadata write shows warning on non-peer launch.
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/warn-project"
    local log="$TMPDIR/warn-tmux.log"
    mkdir -p "$project"
    : > "$log"
    local bad_meta="$TMPDIR/bad-meta"
    mkdir -p "$bad_meta"
    chmod 000 "$bad_meta"
    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=claude CCTRL_SESSION_METADATA_DIR="$bad_meta" \
        CCTRL_RESUME_POLL_TIMEOUT=0 \
        "$ROOT/cctrl" start -d "$project" 2>&1)" || rc=$?
    chmod 755 "$bad_meta"
    assert_contains "$out" "Could not write session metadata"
    echo "ok: failed metadata write shows warning on non-peer launch"
}

test_resume_no_uuid_no_conversation_id() {
    # --resume without a UUID value writes no conversation_id.
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/noid-project"
    local log="$TMPDIR/noid-tmux.log"
    mkdir -p "$project"
    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=claude CCTRL_EMIT_SESSION=1 \
        CCTRL_RESUME_POLL_TIMEOUT=0 \
        "$ROOT/cctrl" start -d "$project" --resume 2>&1)"
    local result
    result="$(session_record_json "TMUX--noid-project" | jq -r '.conversation_id // empty' 2>/dev/null)"
    [[ -z "$result" || "$result" == "null" ]] || fail "bare --resume should not set conversation_id, got: $result"
    echo "ok: --resume with no UUID writes no conversation_id"
}

test_session_write_metadata_includes_new_fields() {
    # _session_write_metadata emits conversation_id and transcript_path keys.
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/newfields-project"
    local log="$TMPDIR/newfields-tmux.log"
    mkdir -p "$project"
    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=claude CCTRL_EMIT_SESSION=1 \
        CCTRL_RESUME_POLL_TIMEOUT=0 \
        "$ROOT/cctrl" start -d "$project" 2>&1)"
    assert_contains "$out" "detached session started"
    local meta
    meta="$(session_record_json "TMUX--newfields-project")"
    printf '%s' "$meta" | jq -e 'has("conversation_id")' >/dev/null || fail "record missing conversation_id field"
    printf '%s' "$meta" | jq -e 'has("transcript_path")' >/dev/null || fail "record missing transcript_path field"
    echo "ok: _session_write_metadata emits conversation_id and transcript_path"
}
