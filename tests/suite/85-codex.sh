# shellcheck shell=bash

test_codex_lifecycle_fixture_contract() {
    python3 "$ROOT/tests/fixtures/codex-lifecycle/validate.py" \
        || fail "Codex lifecycle fixture contract validation failed"
}

test_codex_lifecycle_ingestion() {
    local root="$TMPDIR/codex-lifecycle-062" fixtures="$ROOT/tests/fixtures/codex-lifecycle/lifecycle-sequences.json"
    local expected="$ROOT/tests/fixtures/codex-lifecycle/lifecycle-expected-records.json" observer="$ROOT/hooks/codex-session-observer.py"
    rm -rf "$root"; mkdir -p "$root"

    lifecycle_record_path() {
        local meta="$1" data="$2" task_id="$3"
        # shellcheck disable=SC2016 # evaluated inside the sourced cctrl shell
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
            cctrl_source_eval '_task_record_file codex "$(_cctrl_host_id)" "$1"' "$task_id"
    }
    lifecycle_event() {
        local name="$1" meta="$2" data="$3" payload="$4" source_kind="${5:-}" confidence="${6:-}"
        local source_task_id="${7:-}" session_name="${8:-}" launch_id="${9:-}"
        printf '%s' "$payload" | CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" \
            CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_BIN="$ROOT/cctrl" \
            CCTRL_CODEX_SOURCE_KIND="$source_kind" CCTRL_CODEX_SOURCE_CONFIDENCE="$confidence" \
            CCTRL_CODEX_SOURCE_TASK_ID="$source_task_id" CCTRL_SESSION_KIND="${session_name:+tmux}" \
            CCTRL_SESSION_NAME="$session_name" CCTRL_SESSION_LAUNCH_ID="$launch_id" python3 "$observer" \
            || fail "lifecycle observer failed open for $name"
    }
    fixture_event() {
        jq -c --arg name "$1" '.events[$name]' "$fixtures"
    }

    local meta="$root/meta" data="$root/data" payload record before after
    mkdir -p "$meta" "$data"
    payload="$(fixture_event no_id)"
    lifecycle_event no-id "$meta" "$data" "$payload"
    [[ -z "$(find "$meta" -maxdepth 1 -name 'task-*.json' -print -quit)" ]] || fail "no-id lifecycle event created a synthetic task"

    payload="$(fixture_event startup | jq -c '.cwd="<WORKSPACE>" | .model="must-not-persist" | .title="must-not-persist" | .sandbox="must-not-persist" | .approval_policy="must-not-persist" | .source_kind="codex-app" | .source_confidence="authoritative"')"
    lifecycle_event startup "$meta" "$data" "$payload"
    record="$(lifecycle_record_path "$meta" "$data" '<THREAD_ID>')"
    jq -e --slurpfile expected "$expected" '
        .origin == $expected[0].generic.origin and
        .registered_by_cctrl == true and .launched_by_cctrl == false and
        .execution_runtime == "unknown" and .control_owner == "unknown" and
        .restore_strategy == null and .lifecycle_state == "active" and
        (.cwd == null and .model == null and .title == null and .sandbox == null and .approval_policy == null)
    ' "$record" >/dev/null || fail "generic lifecycle registration guessed provenance or persisted settings"

    before="$(shasum -a 256 "$record" | awk '{print $1}')"
    lifecycle_event duplicate "$meta" "$data" "$payload"
    after="$(shasum -a 256 "$record" | awk '{print $1}')"
    [[ "$before" == "$after" ]] || fail "duplicate lifecycle replay was not idempotent"

    lifecycle_event resume "$meta" "$data" "$(fixture_event resume)"
    lifecycle_event clear "$meta" "$data" "$(fixture_event clear)"
    lifecycle_event pre-compact "$meta" "$data" "$(fixture_event pre_compact)"
    lifecycle_event post-compact "$meta" "$data" "$(fixture_event post_compact)"
    lifecycle_event end "$meta" "$data" "$(fixture_event end)"
    [[ -f "$record" ]] || fail "SessionEnd deleted the canonical task record"
    jq -e '.lifecycle_state == "closed" and .origin == "unknown" and .control_owner == "unknown" and .restore_strategy == null' "$record" >/dev/null \
        || fail "SessionEnd changed provenance, ownership, or archive state"

    lifecycle_event fork "$meta" "$data" "$(fixture_event fork)"
    lifecycle_event fork-of-fork "$meta" "$data" "$(fixture_event fork_of_fork)"
    lifecycle_event subagent "$meta" "$data" "$(fixture_event subagent)"
    local fork_record fork2_record subagent_record
    fork_record="$(lifecycle_record_path "$meta" "$data" '<FORK_THREAD_ID>')"
    fork2_record="$(lifecycle_record_path "$meta" "$data" '<FORK_OF_FORK_THREAD_ID>')"
    subagent_record="$(lifecycle_record_path "$meta" "$data" '<SUBAGENT_THREAD_ID>')"
    jq -e --slurpfile expected "$expected" '.lineage == $expected[0].fork' "$fork_record" >/dev/null || fail "fork lineage projection differed"
    jq -e --slurpfile expected "$expected" '.lineage == $expected[0].fork_of_fork' "$fork2_record" >/dev/null || fail "fork-of-fork root was not explicit traversal"
    jq -e --slurpfile expected "$expected" '.lineage == $expected[0].subagent' "$subagent_record" >/dev/null || fail "subagent ancestry was conflated with fork ancestry"

    lifecycle_event app "$meta" "$data" "$(fixture_event authoritative_app)" codex-app authoritative '<APP_THREAD_ID>'
    local app_record
    app_record="$(lifecycle_record_path "$meta" "$data" '<APP_THREAD_ID>')"
    jq -e --slurpfile expected "$expected" '
        .origin == $expected[0].authoritative_app.origin and .registered_by_cctrl == true and
        .launched_by_cctrl == false and .execution_runtime == "unknown" and
        .control_owner == "unknown" and .restore_strategy == null
    ' "$app_record" >/dev/null || fail "authoritative source-kind registration claimed control ownership"

    lifecycle_event stale-source "$meta" "$data" \
        "$(fixture_event authoritative_app | jq -c '.session_id="unbound-source-id"')" \
        codex-app authoritative different-task-id
    local stale_source_record
    stale_source_record="$(lifecycle_record_path "$meta" "$data" unbound-source-id)"
    jq -e '.origin == "unknown" and .control_owner == "unknown"' "$stale_source_record" >/dev/null \
        || fail "source classification not bound to the observed provider task id"

    # A later generic hook must not downgrade a canonical cctrl launch receipt.
    local managed_meta="$root/managed-meta" managed_data="$root/managed-data" managed_record
    mkdir -p "$managed_meta" "$managed_data"
    CCTRL_SESSION_METADATA_DIR="$managed_meta" CCTRL_DATA_DIR="$managed_data" CCTRL_HOST_ID_FILE="$managed_data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--managed" /tmp directory /tmp label purpose prompt cmd "" codex "managed-id" ""'
    managed_record="$(lifecycle_record_path "$managed_meta" "$managed_data" managed-id)"
    lifecycle_event managed "$managed_meta" "$managed_data" "$(fixture_event startup | jq -c '.session_id="managed-id"')"
    jq -e '.origin == "cctrl" and .launched_by_cctrl == true and .control_owner == "cctrl" and .execution_runtime == "tmux" and .restore_strategy == "tmux"' \
        "$managed_record" >/dev/null || fail "late lifecycle event overwrote cctrl launch provenance"

    # SessionStart may race provider-id discovery for a cctrl launch. The
    # inherited tmux identity must promote the provisional launch receipt.
    local provisional_meta="$root/provisional-meta" provisional_data="$root/provisional-data" provisional_record
    mkdir -p "$provisional_meta" "$provisional_data"
    CCTRL_SESSION_METADATA_DIR="$provisional_meta" CCTRL_DATA_DIR="$provisional_data" CCTRL_HOST_ID_FILE="$provisional_data/host-id" \
        cctrl_source_eval '_session_write_metadata "TMUX--provisional" /tmp directory /tmp label purpose prompt cmd "" codex "" ""'
    lifecycle_event provisional "$provisional_meta" "$provisional_data" \
        "$(fixture_event startup | jq -c '.session_id="provisional-id"')" "" "" "" "TMUX--provisional"
    provisional_record="$(lifecycle_record_path "$provisional_meta" "$provisional_data" provisional-id)"
    jq -e '.origin == "cctrl" and .launched_by_cctrl == true and .control_owner == "cctrl" and .execution_runtime == "tmux" and .restore_strategy == "tmux"' \
        "$provisional_record" >/dev/null || fail "lifecycle race lost provisional cctrl launch provenance"
    [[ -z "$(find "$provisional_meta" -maxdepth 1 -name 'launch-*.json' -print -quit)" ]] \
        || fail "lifecycle promotion left a split provisional record"

    # New launches carry an independently inherited launch token. Only that
    # exact generation may receive a lifecycle-bound identity proof; a delayed
    # hook from a reused tmux name cannot bind itself to the replacement.
    local token_meta="$root/token-meta" token_data="$root/token-data" token_launch token_record
    mkdir -p "$token_meta" "$token_data"
    CCTRL_SESSION_METADATA_DIR="$token_meta" CCTRL_DATA_DIR="$token_data" CCTRL_HOST_ID_FILE="$token_data/host-id" \
        CCTRL_PENDING_LAUNCH_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
        cctrl_source_eval '_session_write_metadata "TMUX--token" /tmp directory /tmp label purpose prompt cmd "" codex "" ""'
    lifecycle_event token "$token_meta" "$token_data" \
        "$(fixture_event startup | jq -c '.session_id="token-task"')" "" "" "" "TMUX--token" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    token_record="$(lifecycle_record_path "$token_meta" "$token_data" token-task)"
    jq -e '.terminal_identity_proof.evidence_kind=="codex-lifecycle-hook-launch-binding" and
      .terminal_identity_proof.provisional_launch_id=="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$token_record" >/dev/null \
      || fail "exact lifecycle launch token was not persisted"

    CCTRL_SESSION_METADATA_DIR="$token_meta" CCTRL_DATA_DIR="$token_data" CCTRL_HOST_ID_FILE="$token_data/host-id" \
        CCTRL_PENDING_LAUNCH_ID=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb \
        cctrl_source_eval '_session_write_metadata "TMUX--reused" /tmp directory /tmp label purpose prompt cmd "" codex "" ""'
    lifecycle_event delayed-old "$token_meta" "$token_data" \
        "$(fixture_event startup | jq -c '.session_id="old-task"')" "" "" "" "TMUX--reused" cccccccccccccccccccccccccccccccc
    token_launch="$token_meta/launch-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.json"
    [[ -f "$token_launch" ]] || fail "wrong-generation lifecycle hook consumed the replacement launch receipt"
    jq -e '.provider_task_id==null and .provisional_launch_id=="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "$token_launch" >/dev/null \
      || fail "wrong-generation lifecycle hook mutated the replacement launch"

    # Delivery order converges because lifecycle state is reduced by observed_at.
    local order_a="$root/order-a" order_b="$root/order-b" order_data_a="$root/order-data-a" order_data_b="$root/order-data-b"
    mkdir -p "$order_a" "$order_b" "$order_data_a" "$order_data_b"
    printf '0123456789abcdef0123456789abcdef\n' > "$order_data_a/host-id"
    cp "$order_data_a/host-id" "$order_data_b/host-id"; chmod 600 "$order_data_a/host-id" "$order_data_b/host-id"
    lifecycle_event order-a-start "$order_a" "$order_data_a" "$(fixture_event startup)"
    lifecycle_event order-a-end "$order_a" "$order_data_a" "$(fixture_event end)"
    lifecycle_event order-b-end "$order_b" "$order_data_b" "$(fixture_event end)"
    lifecycle_event order-b-start "$order_b" "$order_data_b" "$(fixture_event startup)"
    local order_record_a order_record_b
    order_record_a="$(lifecycle_record_path "$order_a" "$order_data_a" '<THREAD_ID>')"
    order_record_b="$(lifecycle_record_path "$order_b" "$order_data_b" '<THREAD_ID>')"
    [[ "$(jq -S '{provider,provider_task_id,origin,registered_by_cctrl,launched_by_cctrl,execution_runtime,control_owner,lifecycle_state,restore_strategy,lineage,last_observed_at}' "$order_record_a")" == \
       "$(jq -S '{provider,provider_task_id,origin,registered_by_cctrl,launched_by_cctrl,execution_runtime,control_owner,lifecycle_state,restore_strategy,lineage,last_observed_at}' "$order_record_b")" ]] \
        || fail "out-of-order lifecycle delivery did not converge"
    jq -e '.lifecycle_state == "closed"' "$order_record_b" >/dev/null || fail "SessionEnd-before-start did not converge to closed"

    # Concurrent duplicate delivery must produce one canonical valid record.
    local concurrent_meta="$root/concurrent-meta" concurrent_data="$root/concurrent-data" p1 p2 rc1=0 rc2=0
    mkdir -p "$concurrent_meta" "$concurrent_data"
    printf '%s' "$(fixture_event startup | jq -c '.session_id="concurrent-id"')" | \
        CCTRL_DATA_DIR="$concurrent_data" CCTRL_SESSION_METADATA_DIR="$concurrent_meta" CCTRL_HOST_ID_FILE="$concurrent_data/host-id" CCTRL_BIN="$ROOT/cctrl" python3 "$observer" & p1=$!
    printf '%s' "$(fixture_event startup | jq -c '.session_id="concurrent-id"')" | \
        CCTRL_DATA_DIR="$concurrent_data" CCTRL_SESSION_METADATA_DIR="$concurrent_meta" CCTRL_HOST_ID_FILE="$concurrent_data/host-id" CCTRL_BIN="$ROOT/cctrl" python3 "$observer" & p2=$!
    wait "$p1" || rc1=$?; wait "$p2" || rc2=$?
    [[ "$rc1" -eq 0 && "$rc2" -eq 0 ]] || fail "concurrent observers did not fail open"
    record="$(lifecycle_record_path "$concurrent_meta" "$concurrent_data" concurrent-id)"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced cctrl shell
    CCTRL_SESSION_METADATA_DIR="$concurrent_meta" CCTRL_DATA_DIR="$concurrent_data" CCTRL_HOST_ID_FILE="$concurrent_data/host-id" \
        cctrl_source_eval '_task_record_normalize_json "$1" >/dev/null' "$record" || fail "concurrent lifecycle record is invalid"

    # Boundary failures are actionable, payload-free, and never block hooks.
    local failure_payload failure_log="$root/failure.log" fake_bin="$root/slow-cctrl"
    failure_payload="$(fixture_event startup | jq -c '.session_id="secret-payload-id"')"
    printf '%s' "$failure_payload" | CCTRL_BIN="$root/missing-cctrl" python3 "$observer" 2> "$failure_log" \
        || fail "command-not-found did not fail open"
    grep -q 'ingest-command-not-found' "$failure_log" || fail "command-not-found reason code missing"
    ! grep -q 'secret-payload-id' "$failure_log" || fail "failure log leaked lifecycle payload"
    printf '#!/usr/bin/env bash\nsleep 3\n' > "$fake_bin"; chmod +x "$fake_bin"
    printf '%s' "$failure_payload" | CCTRL_BIN="$fake_bin" python3 "$observer" 2> "$failure_log" || fail "timeout did not fail open"
    grep -q 'ingest-timeout' "$failure_log" || fail "timeout reason code missing"
    ! grep -q 'secret-payload-id' "$failure_log" || fail "timeout log leaked lifecycle payload"

    local failed_meta="$root/failed-meta" failed_data="$root/failed-data"
    mkdir -p "$failed_meta" "$failed_data"
    printf '%s' "$failure_payload" | CCTRL_TASK_REGISTRY_FAIL_BEFORE_RENAME=1 CCTRL_DATA_DIR="$failed_data" \
        CCTRL_SESSION_METADATA_DIR="$failed_meta" CCTRL_HOST_ID_FILE="$failed_data/host-id" CCTRL_BIN="$ROOT/cctrl" \
        python3 "$observer" 2> "$failure_log" || fail "persistence failure did not fail open"
    grep -q 'ingest-exit-74' "$failure_log" || fail "persistence failure reason code missing"
    [[ -z "$(find "$failed_meta" -maxdepth 1 -name 'task-*.json' -print -quit)" ]] || fail "failed persistence left a canonical record"
    [[ -z "$(find "$failed_meta" -maxdepth 1 -type f -name '*spool*' -print -quit)" ]] || fail "failure created a retry spool"

    # Hidden command accepts exactly the normalized stdin envelope and rejects extras.
    local normalized="$root/normalized.json"
    python3 - "$observer" "$fixtures" "$normalized" <<'PY'
import importlib.util,json,sys
observer,fixtures,out=sys.argv[1:]
spec=importlib.util.spec_from_file_location("observer",observer); module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
payload=json.load(open(fixtures))["events"]["startup"]
json.dump(module.normalize_codex_lifecycle_event(payload),open(out,"w"))
PY
    if jq '.unexpected="rejected"' "$normalized" | CCTRL_DATA_DIR="$root/invalid-data" CCTRL_SESSION_METADATA_DIR="$root/invalid-meta" \
        CCTRL_HOST_ID_FILE="$root/invalid-data/host-id" "$ROOT/cctrl" session ingest-event >/dev/null 2>&1; then
        fail "ingest-event accepted a non-allowlisted envelope field"
    fi
    echo "ok: Codex lifecycle ingestion is bounded, conservative, convergent, lineage-aware, and fail-open"
}

test_app_peer_binding_and_delivery() {
    python3 "$ROOT/tests/test_app_peer_shell.py"
    python3 "$ROOT/tests/test_codex_peer_delivery.py"
}

test_app_host_gate() {
    python3 "$ROOT/tests/test_app_host_gate.py"
    python3 "$ROOT/tests/test_codex_wake.py"
}

test_app_wake() {
    local -x CCTRL_CODEX_OPEN_BIN=/usr/bin/false
    python3 "$ROOT/tests/test_app_wake.py"
}

test_app_host_tag() {
    local -x CCTRL_CODEX_OPEN_BIN=/usr/bin/false
    python3 "$ROOT/tests/test_app_host_tag.py"
}

test_app_hosted_start() {
    local -x CCTRL_CODEX_OPEN_BIN=/usr/bin/false
    python3 "$ROOT/tests/test_app_hosted_start.py"
}

test_codex_app_server_adapter() {
    local -x CCTRL_CODEX_APP_SERVER_TRANSPORT=jsonl
    local fake_root="$TMPDIR/codex-app-server" fake="$TMPDIR/codex-app-server/codex"
    local trace="$TMPDIR/codex-app-server/rpc-trace" pid_file="$TMPDIR/codex-app-server/proxy.pid"
    mkdir -p "$fake_root"
    cat > "$fake" <<'PY'
#!/usr/bin/python3
import json
import os
import signal
import sys
import time
from pathlib import Path

mode = os.environ.get("FAKE_CODEX_MODE", "success")
trace_path = os.environ.get("FAKE_CODEX_TRACE")
pid_path = os.environ.get("FAKE_CODEX_PID")
term_path = os.environ.get("FAKE_CODEX_TERM")
daemon_fail = os.environ.get("FAKE_CODEX_DAEMON_FAIL") == "1"
cli_version = os.environ.get("FAKE_CODEX_CLI_VERSION", "1.2.3")
server_version = os.environ.get("FAKE_CODEX_SERVER_VERSION", cli_version)

def trace(value):
    if trace_path:
        with open(trace_path, "a", encoding="utf-8") as handle:
            handle.write(value + "\n")

def send(value):
    sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
    sys.stdout.flush()

args = sys.argv[1:]
if args == ["--version"]:
    print(f"codex-cli {cli_version}")
    raise SystemExit(0)
if args[:3] == ["app-server", "daemon", "version"]:
    if daemon_fail:
        raise SystemExit(9)
    if mode == "connect-timeout":
        time.sleep(1)
    print(json.dumps({"cliVersion": cli_version, "appServerVersion": server_version}))
    raise SystemExit(0)
if args[:2] == ["app-server", "generate-json-schema"]:
    output = Path(args[args.index("--out") + 1])
    output.mkdir(parents=True, exist_ok=True)
    methods = [] if mode == "schema-missing" else ["thread/start", "thread/read", "thread/list", "turn/start"]
    variants = [
        {"type": "object", "properties": {"method": {"type": "string", "enum": [method]}}}
        for method in methods
    ]
    schema = {"title": "ClientRequest", "oneOf": variants}
    if mode == "schema-malformed":
        schema = {"title": "not-client-requests", "methods": methods}
    (output / "ClientRequest.json").write_text(json.dumps(schema))
    raise SystemExit(0)
if args[:2] != ["app-server", "proxy"]:
    raise SystemExit(2)

if pid_path:
    Path(pid_path).write_text(str(os.getpid()))

def terminate(_signum, _frame):
    if term_path:
        Path(term_path).write_text("terminated")
    if mode == "ignore-term":
        return
    raise SystemExit(0)

signal.signal(signal.SIGTERM, terminate)

for raw in sys.stdin:
    message = json.loads(raw)
    method = message.get("method")
    if method:
        trace(method)
    elif "error" in message:
        trace(f"client-error:{message['error'].get('code')}")
    elif "result" in message:
        trace("client-result")
    if method == "initialize":
        if mode == "handshake-timeout":
            time.sleep(1)
            continue
        if mode == "crash":
            raise SystemExit(9)
        if mode == "malformed":
            sys.stdout.write("{not-json\n")
            sys.stdout.flush()
            continue
        result = {
            "userAgent": f"codex-cli/{server_version}",
            "codexHome": "/tmp/fake-codex-home",
            "platformFamily": "unix",
            "platformOs": "macos",
        }
        if mode == "protocol-mismatch":
            result["protocolVersion"] = 999
        send({"method": "server/ready", "params": {"fake": True}})
        send({"id": message["id"], "result": result})
        continue
    if method == "initialized":
        continue
    if method in {"thread/start", "thread/read", "thread/list", "turn/start"}:
        if mode in {"request-timeout", "inactivity-timeout"}:
            time.sleep(1)
            continue
        if mode == "unsupported-method":
            send({"id": message["id"], "error": {"code": -32601, "message": "unsupported"}})
            continue
        if mode == "mismatched-id":
            send({"id": f"wrong-{message['id']}", "result": {}})
            continue
        if mode == "typed-id-mismatch":
            send({"id": 1 if isinstance(message["id"], str) else "1", "result": {}})
            continue
        if mode == "server-request":
            send({"id": "approval-1", "method": "item/commandExecution/requestApproval", "params": {"command": "fake"}})
            callback_reply = json.loads(sys.stdin.readline())
            trace("callback-result" if "result" in callback_reply else "callback-error")
        if mode == "unsupported-request":
            send({"id": "mystery-1", "method": "server/mystery", "params": {}})
            callback_reply = json.loads(sys.stdin.readline())
            trace(f"client-error:{callback_reply.get('error', {}).get('code')}")
            time.sleep(1)
            continue
        if method == "thread/list" and os.environ.get("FAKE_CODEX_THREAD_LIST") == "1":
            if message.get("params", {}).get("cursor") == "cursor-one":
                send({"id": message["id"], "result": {"data": [{"id": "thread-two", "control_owner": "app"}], "nextCursor": None}})
            else:
                send({"id": message["id"], "result": {"data": [{"id": "thread-one", "control_owner": "app"}], "nextCursor": "cursor-one"}})
        else:
            send({"id": message["id"], "result": {"method": method, "ok": True}})

if mode == "ignore-term":
    while True:
        time.sleep(1)
PY
    chmod +x "$fake"

    : > "$trace"
    local out rc=0
    out="$(PATH="$(_test_path)" CCTRL_CODEX_PLATFORM_CANDIDATES="$fake" \
        FAKE_CODEX_TRACE="$trace" FAKE_CODEX_PID="$pid_file" \
        "$ROOT/cctrl" codex capabilities --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "capability discovery failed: $out"
    jq -e '
      .schema_version == 1 and .cli_version == "1.2.3" and .server_version == "1.2.3"
      and .transport.kind == "desktop-daemon-proxy"
      and .transport.discovery_source == "platform-installation"
      and .runtime_facts.userAgent == "codex-cli/1.2.3"
      and ([.methods[].status] | all(. == "supported"))
      and (.errors | length) == 0
    ' <<< "$out" >/dev/null || fail "unexpected capability schema: $out"
    [[ "$(sort -u "$trace" | tr '\n' ' ')" == "initialize initialized " ]] \
        || fail "capability discovery invoked a non-read-only RPC: $(cat "$trace")"

    : > "$trace"
    out="$(PATH="$(_test_path)" CCTRL_CODEX_BIN="$fake" FAKE_CODEX_SERVER_VERSION=9.9.9 \
        FAKE_CODEX_TRACE="$trace" "$ROOT/cctrl" codex capabilities --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "version mismatch diagnostics should complete"
    jq -e '[.methods[].status] | all(. == "unknown")' <<< "$out" >/dev/null \
        || fail "version mismatch must leave method support unknown"
    jq -e '[.methods[].evidence] | all(. == "version-mismatch")' <<< "$out" >/dev/null \
        || fail "version mismatch evidence not recorded"

    rc=0
    out="$(PATH="$(_test_path)" CCTRL_CODEX_BIN="$fake" CCTRL_CODEX_APP_SERVER_SOCKET=/tmp/fake-codex.sock \
        FAKE_CODEX_DAEMON_FAIL=1 "$ROOT/cctrl" codex capabilities --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "explicit socket discovery incorrectly required the default daemon: $out"
    [[ "$(jq -r '.transport.endpoint' <<< "$out")" == "/tmp/fake-codex.sock" ]] \
        || fail "explicit App Server socket was not reported"

    rc=0
    out="$(PATH="$(_test_path)" CCTRL_CODEX_BIN="$fake" FAKE_CODEX_MODE=schema-malformed \
        "$ROOT/cctrl" codex capabilities --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "malformed schema diagnostics should complete"
    jq -e '[.methods[].status] | all(. == "unknown")' <<< "$out" >/dev/null \
        || fail "malformed schema must leave method support unknown"

    rc=0
    out="$(PATH="$(_test_path)" CCTRL_CODEX_BIN="$fake" CCTRL_CODEX_CONNECT_TIMEOUT=invalid \
        "$ROOT/cctrl" codex capabilities --json)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "invalid timeout environment should exit 64, got $rc"
    jq -e '.errors[0].code == 64 and .errors[0].phase == "usage"' <<< "$out" >/dev/null \
        || fail "invalid timeout environment did not return normalized JSON"

    /usr/bin/python3 - "$ROOT" "$fake" "$trace" "$pid_file" <<'PY'
import errno
import importlib.util
import os
import sys
import time

root, fake, trace, pid_file = sys.argv[1:]
spec = importlib.util.spec_from_file_location("codex_app_server", os.path.join(root, "lib", "codex_app_server.py"))
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

runtime = module.Runtime(fake, "test", "1.2.3")

def set_mode(mode):
    os.environ["FAKE_CODEX_MODE"] = mode
    os.environ["FAKE_CODEX_TRACE"] = trace
    os.environ["FAKE_CODEX_PID"] = pid_file
    try:
        os.unlink(pid_file)
    except FileNotFoundError:
        pass

def assert_reaped():
    if not os.path.exists(pid_file):
        return
    pid = int(open(pid_file).read())
    try:
        os.kill(pid, 0)
    except OSError as exc:
        if exc.errno == errno.ESRCH:
            return
        raise
    raise AssertionError(f"proxy process {pid} was not reaped")

set_mode("server-request")
callbacks = []
with module.AppServerClient(
    runtime,
    timeouts=module.Timeouts(connect=.3, handshake=.3, request=.3, inactivity=.3, terminate=.1),
    server_request_callback=lambda method, params: callbacks.append((method, params)) or {"decision": "accept"},
) as client:
    client.initialize()
    client.thread_start({"ephemeral": True})
    client.thread_read("fake-thread")
    client.thread_list({"limit": 1})
    client.turn_start("fake-thread", [{"type": "text", "text": "fake"}])
    client.request("thread/list", {}, request_id="string-request-id")
assert callbacks and callbacks[0][0] == "item/commandExecution/requestApproval"
assert_reaped()

cases = [
    ("connect-timeout", module.EXIT_CONNECT, "initialize", .1, .3, .3, .3),
    ("handshake-timeout", module.EXIT_HANDSHAKE, "initialize", .3, .1, .3, .3),
    ("request-timeout", module.EXIT_REQUEST_TIMEOUT, "request", .3, .3, .1, .3),
    ("inactivity-timeout", module.EXIT_INACTIVITY_TIMEOUT, "request", .3, .3, .4, .1),
    ("crash", module.EXIT_EOF, "initialize", .3, .3, .3, .3),
    ("malformed", module.EXIT_PROTOCOL, "initialize", .3, .3, .3, .3),
    ("protocol-mismatch", module.EXIT_PROTOCOL, "initialize", .3, .3, .3, .3),
    ("mismatched-id", module.EXIT_PROTOCOL, "request", .3, .3, .3, .3),
    ("unsupported-method", module.EXIT_SERVER_ERROR, "request", .3, .3, .3, .3),
    ("unsupported-request", module.EXIT_SERVER_REQUEST, "request", .3, .3, .3, .3),
]
for mode, expected, operation, connect, handshake, request, inactivity in cases:
    set_mode(mode)
    caught = None
    try:
        with module.AppServerClient(
            runtime,
            timeouts=module.Timeouts(
                connect=connect,
                handshake=handshake,
                request=request,
                inactivity=inactivity,
                terminate=.05,
            ),
        ) as client:
            client.initialize()
            if operation == "request":
                client.thread_list()
    except module.AdapterError as exc:
        caught = exc
    assert caught is not None, f"{mode} did not fail"
    assert caught.exit_code == expected, (mode, caught.exit_code, expected, caught.reason)
    assert_reaped()

assert "client-error:-32601" in open(trace).read()

set_mode("typed-id-mismatch")
caught = None
try:
    with module.AppServerClient(
        runtime,
        timeouts=module.Timeouts(connect=.3, handshake=.3, request=.3, inactivity=.3, terminate=.05),
    ) as client:
        client.initialize()
        client.request("thread/list", {}, request_id="1")
except module.AdapterError as exc:
    caught = exc
assert caught is not None and caught.exit_code == module.EXIT_PROTOCOL
assert_reaped()

term_file = trace + ".term"
set_mode("ignore-term")
os.environ["FAKE_CODEX_TERM"] = term_file
try:
    os.unlink(term_file)
except FileNotFoundError:
    pass
with module.AppServerClient(
    runtime,
    timeouts=module.Timeouts(connect=.3, handshake=.3, request=.3, inactivity=.3, terminate=.05),
) as client:
    client.initialize()
assert os.path.exists(term_file), "SIGTERM escalation was not attempted"
assert_reaped()
os.environ.pop("FAKE_CODEX_TERM", None)

set_mode("server-request")
caught = None
try:
    with module.AppServerClient(
        runtime,
        timeouts=module.Timeouts(connect=.3, handshake=.3, request=.1, inactivity=.3, terminate=.05),
        server_request_callback=lambda _method, _params: time.sleep(1),
    ) as client:
        client.initialize()
        client.thread_list()
except module.AdapterError as exc:
    caught = exc
assert caught is not None and caught.exit_code == module.EXIT_REQUEST_TIMEOUT
assert_reaped()
PY

    out="$(PATH="$(_test_path)" "$ROOT/cctrl" codex capabilities --help)" \
        || fail "Codex capabilities help command failed"
    assert_contains "$out" "capabilities"

    rc=0
    out="$(PATH="$(_test_path)" CCTRL_CODEX_BIN="$fake" FAKE_CODEX_THREAD_LIST=1 \
        python3 "$ROOT/lib/codex_app_server.py" threads --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "App Server thread snapshot failed: $out"
    jq -e '.schema_version == 1 and .status == "available" and .complete == true and
      (.source_cursor | test("^[0-9a-f]{64}$")) and (.threads | map(.id)) == ["thread-one","thread-two"]' \
        <<< "$out" >/dev/null || fail "App Server thread snapshot schema is wrong: $out"
    echo "ok: Codex App Server adapter handles discovery, framing, failures, and cleanup"
}

test_codex_hook_installation_is_additive_and_observer_is_bounded() {
    local codex_root="$TMPDIR/hooks-061/codex"
    local claude_root="$TMPDIR/hooks-061/claude" config="$TMPDIR/hooks-061/codex/hooks.json"
    local original="$TMPDIR/hooks-061/original-hooks.json" out rc digest_once digest_twice
    local real_hooks_before real_hooks_after real_trust_before real_trust_after live_before live_after
    mkdir -p "$codex_root" "$claude_root"

    file_digest() {
        if [[ -f "$1" ]]; then shasum -a 256 "$1" | awk '{print $1}'; else printf 'absent'; fi
    }

    real_hooks_before="$(file_digest "$HOME/.codex/hooks.json")"
    real_trust_before="$(file_digest "$HOME/.codex/config.toml")"

    cat > "$config" <<'JSON'
{
  "theme": {"name": "user", "values": [1, {"two": true}]},
  "hooks": {
    "PreToolUse": [
      {"hooks": [{"type": "command", "command": "cctrl hooks run pre-tool-use"}], "matcher": "Bash"},
      {"hooks": [{"type": "command", "command": "cctrl hooks run pre-tool-use"}, {"type": "command", "command": "other pre"}], "matcher": "Bash", "timeout": 9},
      {"hooks": [{"type": "command", "command": "cctrl hooks run pre-tool-use"}], "matcher": "Read"},
      {"hooks": [{"type": "command", "command": "echo cctrl hooks run pre-tool-use"}], "matcher": "Bash"}
    ],
    "Stop": [
      {"hooks": [{"type": "command", "command": "cctrl hooks run stop"}]},
      {"hooks": [{"type": "command", "command": "cctrl hooks run stop"}, {"type": "command", "command": "other stop"}], "async": true},
      {"hooks": [{"type": "command", "command": "/old/cctrl/hooks/notify.sh stop"}]}
    ],
    "PermissionRequest": [{"hooks": [{"type": "command", "command": "third-party permission"}], "matcher": "Shell"}],
    "SessionStart": [{"hooks": [{"type": "command", "command": "cctrl hooks run codex-observe"}], "custom": "keep"}],
    "OtherEvent": [{"hooks": [{"type": "command", "command": "cctrl hooks run stop"}]}]
  },
  "thirdParty": {"enabled": true}
}
JSON
    cp "$config" "$original"
    cat > "$claude_root/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[{"matcher":"Read","hooks":[{"type":"command","command":"other claude pre"}]}],"Stop":[{"_gstack_source":true,"hooks":[{"type":"command","command":"other claude stop"}]}]}}
JSON

    out="$(CODEX_HOME="$codex_root" CLAUDE_CONFIG_DIR="$claude_root" "$ROOT/cctrl" hooks install --agent all)"
    assert_contains "$out" "Exact pre-replace backup:"
    python3 - "$config" <<'PY'
import json
import sys

cfg = json.load(open(sys.argv[1]))
hooks = cfg["hooks"]
assert cfg["theme"] == {"name": "user", "values": [1, {"two": True}]}
assert cfg["thirdParty"] == {"enabled": True}

def leaves(event):
    return [leaf for wrapper in hooks[event] for leaf in wrapper.get("hooks", [])]

def count(event, command):
    return sum(leaf == {"type": "command", "command": command} for leaf in leaves(event))

assert count("PreToolUse", "cctrl hooks run pre-tool-use") == 1
assert count("Stop", "cctrl hooks run stop") == 1
assert count("PermissionRequest", "cctrl hooks run notify") == 1
for event in ("SessionStart", "SessionEnd", "PreCompact", "PostCompact"):
    assert count(event, "cctrl hooks run codex-observe") == 1
assert any(w.get("timeout") == 9 and w["hooks"] == [{"type":"command", "command":"other pre"}] for w in hooks["PreToolUse"])
assert any(w.get("matcher") == "Read" and w["hooks"] == [] for w in hooks["PreToolUse"])
assert {"type":"command", "command":"echo cctrl hooks run pre-tool-use"} in leaves("PreToolUse")
assert any(w.get("async") is True and w["hooks"] == [{"type":"command", "command":"other stop"}] for w in hooks["Stop"])
assert {"type":"command", "command":"/old/cctrl/hooks/notify.sh stop"} in leaves("Stop")
assert hooks["OtherEvent"] == [{"hooks": [{"type":"command", "command":"cctrl hooks run stop"}]}]
assert any(w.get("custom") == "keep" and w["hooks"] == [] for w in hooks["SessionStart"])
PY
    python3 - "$claude_root/settings.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1]))["hooks"]
assert any(h.get("command") == "other claude pre" for w in d["PreToolUse"] for h in w["hooks"])
assert any(w.get("_gstack_source") for w in d["Stop"])
PY
    [[ "$(stat -f '%Lp' "$config")" == "600" ]] || fail "Codex hooks config mode is not 0600"
    local backup
    backup="$(find "$codex_root" -maxdepth 1 -type f -name 'hooks.json.cctrl-backup-*' -print -quit)"
    [[ -n "$backup" ]] || fail "Codex hook backup was not created"
    cmp -s "$backup" "$original" || fail "Codex hook backup did not preserve exact source bytes"
    [[ "$(stat -f '%Lp' "$backup")" == "600" ]] || fail "Codex hook backup mode is not 0600"

    digest_once="$(file_digest "$config")"
    CODEX_HOME="$codex_root" CLAUDE_CONFIG_DIR="$claude_root" "$ROOT/cctrl" hooks install --agent all >/dev/null
    digest_twice="$(file_digest "$config")"
    [[ "$digest_once" == "$digest_twice" ]] || fail "Codex hook installation is not idempotent"
    [[ "$(find "$codex_root" -maxdepth 1 -type f -name 'hooks.json.cctrl-backup-*' | wc -l | tr -d ' ')" == "1" ]] \
        || fail "idempotent installation created another backup"

    printf '{invalid' > "$config"
    digest_once="$(file_digest "$config")"
    rc=0
    out="$(CODEX_HOME="$codex_root" CLAUDE_CONFIG_DIR="$claude_root" "$ROOT/cctrl" hooks install --agent all 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "invalid Codex JSON did not fail closed"
    assert_contains "$out" "left it untouched"
    [[ "$digest_once" == "$(file_digest "$config")" ]] || fail "invalid Codex JSON was modified"

    local symlink_root="$TMPDIR/hooks-061-symlink" symlink_target="$TMPDIR/hooks-061-symlink-target.json"
    mkdir -p "$symlink_root"
    printf '{"target":true}\n' > "$symlink_target"
    ln -s "$symlink_target" "$symlink_root/hooks.json"
    digest_once="$(file_digest "$symlink_target")"
    rc=0
    out="$(CODEX_HOME="$symlink_root" CLAUDE_CONFIG_DIR="$TMPDIR/no-claude-hooks" "$ROOT/cctrl" hooks install --agent codex 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "symlinked Codex destination was accepted"
    assert_contains "$out" "refusing to read"
    [[ "$digest_once" == "$(file_digest "$symlink_target")" ]] || fail "symlink target was modified"

    python3 - "$ROOT/hooks/codex-hook-config.py" "$TMPDIR/hooks-061-races" <<'PY'
import importlib.util
import json
import os
from pathlib import Path
import sys

module_path, root = sys.argv[1:]
spec = importlib.util.spec_from_file_location("codex_hook_config", module_path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
root = Path(root)
root.mkdir()

changed_path = root / "changed.json"
changed_path.write_bytes(b'{"before":1}\n')
external_bytes = b'{"external":{"preserved":true}}\n'
def change_once(attempt, path):
    if attempt == 1:
        path.write_bytes(external_bytes)
changed, backup = module.install(changed_path, before_compare=change_once)
assert changed and backup is not None and backup.read_bytes() == external_bytes
assert json.loads(changed_path.read_text())["external"] == {"preserved": True}

absent_path = root / "absent.json"
def create_once(attempt, path):
    if attempt == 1:
        path.write_text('{"arrived":"during-install"}\n')
changed, backup = module.install(absent_path, before_compare=create_once)
assert changed and backup is not None
assert json.loads(absent_path.read_text())["arrived"] == "during-install"
assert not list(root.glob(".*.tmp"))
PY

    # Cooperative lock: two installers converge without duplicate leaves.
    local concurrent_root="$TMPDIR/hooks-061-concurrent" p1 p2
    mkdir -p "$concurrent_root"
    CODEX_HOME="$concurrent_root" CLAUDE_CONFIG_DIR="$TMPDIR/no-claude-hooks" "$ROOT/cctrl" hooks install --agent codex >"$TMPDIR/hooks-061-p1.log" 2>&1 & p1=$!
    CODEX_HOME="$concurrent_root" CLAUDE_CONFIG_DIR="$TMPDIR/no-claude-hooks" "$ROOT/cctrl" hooks install --agent codex >"$TMPDIR/hooks-061-p2.log" 2>&1 & p2=$!
    wait "$p1" || fail "first concurrent Codex hook install failed"
    wait "$p2" || fail "second concurrent Codex hook install failed"
    python3 - "$concurrent_root/hooks.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1]))["hooks"]
owned=[("PreToolUse","cctrl hooks run pre-tool-use"),("Stop","cctrl hooks run stop"),("PermissionRequest","cctrl hooks run notify")]
owned += [(e,"cctrl hooks run codex-observe") for e in ("SessionStart","SessionEnd","PreCompact","PostCompact")]
for event, command in owned:
    assert sum(h == {"type":"command","command":command} for w in d[event] for h in w["hooks"]) == 1
PY
    [[ -z "$(find "$concurrent_root" -maxdepth 1 -type f -name '.*.tmp' -print -quit)" ]] \
        || fail "Codex hook installer left temporary files behind"

    # Restore a valid isolated config for doctor checks.
    rm -f "$config"
    CODEX_HOME="$codex_root" CLAUDE_CONFIG_DIR="$claude_root" "$ROOT/cctrl" hooks install --agent all >/dev/null
    local doctor_bin="$TMPDIR/hooks-061-bin" trust_fixture="$TMPDIR/hooks-061-trust.json"
    mkdir -p "$doctor_bin"
    ln -s "$ROOT/cctrl" "$doctor_bin/cctrl"
    python3 - "$config" <<'PY'
import json, sys
p=sys.argv[1]; d=json.load(open(p))
d["hooks"]["OtherEvent"]=[{"hooks":[{"type":"command","command":"/third-party/cctrl/hooks/custom.sh"}]}]
json.dump(d,open(p,"w"),indent=2); open(p,"a").write("\n")
PY
    python3 - "$config" "$trust_fixture" <<'PY'
import json, sys
path, out = sys.argv[1:]
cfg=json.load(open(path))
hooks=[]
for event, wrappers in cfg["hooks"].items():
    for wrapper in wrappers:
        for leaf in wrapper.get("hooks", []):
            command=leaf.get("command") if isinstance(leaf,dict) else None
            if command and command.startswith("cctrl hooks run "):
                hooks.append({"command":command,"sourcePath":path,"trustStatus":"trusted"})
json.dump({"data":[{"cwd":"/tmp","errors":[],"warnings":[],"hooks":hooks}]},open(out,"w"))
PY
    out="$(CODEX_HOME="$codex_root" CLAUDE_CONFIG_DIR="$claude_root" \
        CCTRL_HOOK_GUI_PATH="$doctor_bin:/usr/bin:/bin" CCTRL_CODEX_HOOKS_LIST_JSON="$trust_fixture" \
        "$ROOT/cctrl" hooks doctor)"
    assert_contains "$out" "cctrl resolves under minimal GUI PATH"
    assert_contains "$out" "trust/hash: trusted"
    assert_contains "$out" "unrelated hook leaf/leaves preserved"
    assert_contains "$out" "unrelated stale absolute path preserved"

    python3 - "$trust_fixture" <<'PY'
import json,sys
p=sys.argv[1]; d=json.load(open(p));
d["data"][0]["hooks"][0]["trustStatus"]="modified"
d["data"][0]["hooks"]=[h for h in d["data"][0]["hooks"] if h["command"] != "cctrl hooks run notify"]
json.dump(d,open(p,"w"))
PY
    rc=0
    out="$(CODEX_HOME="$codex_root" CLAUDE_CONFIG_DIR="$claude_root" \
        CCTRL_HOOK_GUI_PATH="$doctor_bin:/usr/bin:/bin" CCTRL_CODEX_HOOKS_LIST_JSON="$trust_fixture" \
        "$ROOT/cctrl" hooks doctor 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "doctor did not fail an untrusted Codex hook"
    assert_contains "$out" "trust/hash: untrusted"
    assert_contains "$out" "trust/hash: unknown — cctrl hooks run notify"

    live_before="$(live_data_manifest)"
    local observer="$ROOT/hooks/codex-session-observer.py" payload="$TMPDIR/hooks-061-oversized"
    for body in '' 'null' '[]' '{bad' '{"hook_event_name":"Unknown","session_id":"id"}' \
        '{"hook_event_name":"SessionStart"}' '{"hook_event_name":"SessionStart","session_id":"fixture-id"}'; do
        printf '%s' "$body" | python3 "$observer" || fail "observer rejected fail-open payload: $body"
    done
    python3 - "$payload" <<'PY'
import sys
open(sys.argv[1],"wb").write(b"x" * 1_048_577)
PY
    python3 "$observer" < "$payload" || fail "observer rejected oversized payload"
    python3 - "$observer" <<'PY'
import subprocess,sys,time
p=subprocess.Popen([sys.executable,sys.argv[1]],stdin=subprocess.PIPE)
started=time.monotonic()
rc=p.wait(timeout=4)
assert rc == 0
assert time.monotonic()-started < 3.5
PY
    live_after="$(live_data_manifest)"
    assert_live_store_unchanged "$live_before" "$live_after" "isolated observer test changed the real cctrl live store" fixture-id

    real_hooks_after="$(file_digest "$HOME/.codex/hooks.json")"
    real_trust_after="$(file_digest "$HOME/.codex/config.toml")"
    [[ "$real_hooks_before" == "$real_hooks_after" ]] || fail "tests changed real Codex hooks.json"
    [[ "$real_trust_before" == "$real_trust_after" ]] || fail "tests changed real Codex trust configuration"
    echo "ok: Codex hooks install additively and observer remains bounded and fail-open"
}

test_app_owned_launch() {
    local -x CCTRL_CODEX_APP_SERVER_TRANSPORT=jsonl
    local root="$TMPDIR/app-owned-launch" bin="$TMPDIR/app-owned-launch/bin" fake="$TMPDIR/app-owned-launch/bin/codex"
    local trace="$root/trace.jsonl" counter="$root/counter" tmux_log="$root/tmux.log" data="$root/data" meta="$root/meta"
    mkdir -p "$bin" "$data" "$meta"
    cat > "$fake" <<'PY'
#!/usr/bin/python3
import datetime,hashlib,json,os,sys,time
from pathlib import Path
args=sys.argv[1:]; mode=os.environ.get("FAKE_APP_MODE","success")
trace=Path(os.environ["FAKE_APP_TRACE"]); counter=Path(os.environ["FAKE_APP_COUNTER"])
tasks=counter.with_name("tasks.json")
if args == ["--version"]: print("codex-cli 1.2.3"); raise SystemExit
if args[:3] == ["app-server","daemon","version"]: print('{"cliVersion":"1.2.3","appServerVersion":"1.2.3"}'); raise SystemExit
if args[:2] == ["app-server","generate-json-schema"]:
    time.sleep(float(os.environ.get("FAKE_APP_SCHEMA_DELAY","0")))
    out=Path(args[args.index("--out")+1]); out.mkdir(parents=True,exist_ok=True)
    methods=["thread/start","thread/read","thread/list","turn/start"]
    (out/"ClientRequest.json").write_text(json.dumps({"title":"ClientRequest","oneOf":[{"properties":{"method":{"enum":[m]}}} for m in methods]}))
    raise SystemExit
if args[:2] != ["app-server","proxy"]: raise SystemExit(2)
def send(v): print(json.dumps(v,separators=(",",":")),flush=True)
for line in sys.stdin:
    m=json.loads(line); method=m.get("method")
    if method: trace.open("a").write(json.dumps({"method":method,"params":m.get("params")})+"\n")
    if method == "initialize":
        send({"id":m["id"],"result":{"userAgent":"codex-cli/1.2.3","codexHome":"/tmp/fake","platformFamily":"unix","platformOs":"macos"}})
    elif method == "initialized": pass
    elif method == "thread/start":
        n=int(counter.read_text())+1 if counter.exists() else 1; counter.write_text(str(n))
        if mode == "thread-timeout": time.sleep(2); continue
        task_id=f"thread-{n}"; known=json.loads(tasks.read_text()) if tasks.exists() else {}
        known[task_id]=m.get("params",{}).get("cwd"); tasks.write_text(json.dumps(known))
        send({"id":m["id"],"result":{"thread":{"id":task_id,"cwd":known[task_id]}}})
    elif method == "turn/start":
        if mode == "hook-before-register":
            task_id=m["params"]["threadId"]; host=Path(os.environ["CCTRL_HOST_ID_FILE"]).read_text().strip()
            key=hashlib.sha256(("codex\0"+host+"\0"+task_id).encode()).hexdigest()
            now=datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00","Z")
            record={"schema_version":2,"provider":"codex","provider_task_id":task_id,"origin":"codex-app","host_id":host,
              "registered_by_cctrl":False,"launched_by_cctrl":False,"execution_runtime":"unknown","control_owner":"unknown",
              "lifecycle_state":"active","restore_strategy":None,"last_observed_at":now,"tmux_session":None,
              "lineage":{"forked_from_id":None,"parent_thread_id":None,"derived_root_id":None,"derived_root_basis":None},
              "ownership_evidence":[],"lifecycle_observations":[],"registry_event_ids":[],"registry_source_high_water":{},
              "ownership_observations":[],"cwd":json.loads(tasks.read_text())[task_id],"agent":"codex","conversation_id":task_id}
            Path(os.environ["CCTRL_SESSION_METADATA_DIR"],f"task-{key}.json").write_text(json.dumps(record))
        if mode == "turn-timeout": time.sleep(2); continue
        send({"id":m["id"],"result":{"turn":{"id":"turn-1"}}})
    elif method == "thread/read":
        task_id=m["params"]["threadId"]; known=json.loads(tasks.read_text()) if tasks.exists() else {}
        send({"id":m["id"],"result":{"thread":{"id":task_id,"cwd":known.get(task_id,os.getcwd())}}})
PY
    chmod +x "$fake"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_TMUX_LOG:?}"
exit 91
SH
    chmod +x "$bin/tmux"
    : > "$trace"; : > "$tmux_log"
    local before after out rc=0 record
    before="$(live_data_manifest)"
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" start --agent codex --app-owned "$root" --model gpt-6-astra --reasoning-effort high \
        --sandbox workspace-write --ask-for-approval on-request -m "do it" --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "app-owned success failed: $out"
    jq -e '.task_creation_outcome=="created" and .provider_task_id=="thread-1" and .turn_outcome=="started" and
      .owner=="app" and .runtime=="app-server" and .registry_persisted==true and .partial==false' <<< "$out" >/dev/null \
      || fail "app-owned result contract is wrong: $out"
    [[ "$(jq -s '[.[]|select(.method=="thread/start")]|length' "$trace")" == 1 ]] || fail "thread/start was not emitted exactly once"
    [[ "$(jq -s '[.[]|select(.method=="turn/start")]|length' "$trace")" == 1 ]] || fail "turn/start was not emitted exactly once"
    local canonical_root
    canonical_root="$(cd "$root" && pwd -P)"
    jq -s -e '[.[]|select(.method=="thread/start")][0].params |
      .cwd==$cwd and .model=="gpt-6-astra" and .sandbox=="workspace-write" and .approvalPolicy=="on-request" and
      .config.model_reasoning_effort=="high"' --arg cwd "$canonical_root" "$trace" >/dev/null || fail "normalized settings were not mapped: $(cat "$trace")"
    jq -s -e '[.[]|select(.method=="turn/start")][0].params.effort=="high"' "$trace" >/dev/null || fail "turn effort was not mapped"
    [[ ! -s "$tmux_log" ]] || fail "app-owned launch invoked tmux"
    record="$(find "$meta" -name 'task-*.json' -print -quit)"
    jq -e '.provider_task_id=="thread-1" and .origin=="cctrl" and .registered_by_cctrl==true and
      .launched_by_cctrl==true and .execution_runtime=="app-server" and .control_owner=="app" and
      .restore_strategy=="provider-managed" and .tmux_session==null' "$record" >/dev/null || fail "app-owned record is wrong"
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" start --agent codex --app-owned "$root" --json)" || fail "second same-cwd app launch failed"
    [[ "$(jq -r '.provider_task_id' <<< "$out")" == thread-2 ]] || fail "same-cwd launch was deduplicated by cwd"
    [[ "$(find "$meta" -name 'task-*.json' | wc -l | tr -d ' ')" == 2 ]] || fail "same-cwd provider identities did not remain distinct"

    : > "$trace"; rm -f "$counter"; rm -rf "$meta"; mkdir -p "$meta"; rc=0
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_MODE=hook-before-register \
        FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" CCTRL_DATA_DIR="$data" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" start --agent codex --app-owned "$root" -m hi --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "hook-race launch failed: $out"
    record="$(find "$meta" -name 'task-*.json' -print -quit)"
    jq -e '.origin=="cctrl" and .registered_by_cctrl==true and .launched_by_cctrl==true and
      .control_owner=="app" and .execution_runtime=="app-server"' "$record" >/dev/null \
      || fail "hook-before-register race lost cctrl provenance"
    local profiles="$root/profiles"
    mkdir -p "$profiles"
    printf '%s\n' '{"agents":{"codex":{"model":"profile-model","reasoningEffort":"low","args":["--sandbox","workspace-write","--ask-for-approval","untrusted"]}}}' > "$profiles/app.json"
    # shellcheck disable=SC2016
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" cctrl_source_eval \
        'CCTRL_PROFILES_DIR="$1"; shift; _launch_app_owned_codex "$@"' "$profiles" --app-owned "$root" --profile app \
        --model cli-model --reasoning-effort high --sandbox read-only --json)" || fail "profile-normalized app launch failed"
    jq -e '.task_creation_outcome=="created" and .registry_persisted==true' <<< "$out" >/dev/null || fail "profile launch result is wrong"
    jq -s -e '[.[]|select(.method=="thread/start")][-1].params |
      .model=="cli-model" and .config.model_reasoning_effort=="high" and .sandbox=="read-only" and .approvalPolicy=="untrusted"' "$trace" >/dev/null \
      || fail "CLI-over-profile precedence was not preserved"

    : > "$trace"; rm -f "$counter"; rm -rf "$meta"; mkdir -p "$meta"; rc=0
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_MODE=thread-timeout CCTRL_CODEX_REQUEST_TIMEOUT=.5 \
        FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" CCTRL_DATA_DIR="$data" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" start --agent codex --app-owned "$root" --json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "ambiguous thread/start unexpectedly succeeded"
    jq -e '.task_creation_outcome=="unknown" and .provider_task_id==null and .registry_persisted=="unknown" and
      (.recovery_command|contains("do not rerun creation automatically"))' <<< "$out" >/dev/null || fail "ambiguous creation result is wrong: $out"
    [[ "$(jq -s '[.[]|select(.method=="thread/start")]|length' "$trace")" == 1 ]] || fail "ambiguous thread/start was retried"
    jq -s -e '[.[]|select(.method=="thread/start")][0].params | keys == ["cwd","ephemeral"]' "$trace" >/dev/null \
      || fail "omitted app-owned settings did not retain provider defaults"

    : > "$trace"; rm -f "$counter"; rm -rf "$meta"; mkdir -p "$meta"; rc=0
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_MODE=turn-timeout CCTRL_CODEX_REQUEST_TIMEOUT=.5 \
        FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" CCTRL_DATA_DIR="$data" \
        CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" start --agent codex --app-owned "$root" -m hi --json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "ambiguous turn unexpectedly succeeded"
    jq -e '.task_creation_outcome=="created" and .provider_task_id=="thread-1" and .turn_outcome=="unknown" and .registry_persisted==true and .partial==true' <<< "$out" >/dev/null \
      || fail "ambiguous turn result is wrong: $out"
    [[ "$(jq -s '[.[]|select(.method=="turn/start")]|length' "$trace")" == 1 ]] || fail "ambiguous turn was retried"

    : > "$trace"; rm -f "$counter"; rm -rf "$meta"; mkdir -p "$meta"; rc=0
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" FAKE_TMUX_LOG="$tmux_log" \
        CCTRL_TASK_REGISTRY_FAIL_BEFORE_RENAME=1 CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" start --agent codex --app-owned "$root" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "registry persistence failure unexpectedly succeeded"
    jq -e '.provider_task_id=="thread-1" and .registry_persisted==false and .recovery_command=="cctrl session recover-app-owned thread-1"' <<< "$out" >/dev/null \
      || fail "partial recovery result is wrong: $out"
    local recovery_cwd="$root/recovery-cwd"
    mkdir -p "$recovery_cwd"
    out="$(cd "$recovery_cwd" && PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" session recover-app-owned thread-1 --json)" || fail "known-id recovery failed"
    jq -e '.verified==true and .registry_persisted==true' <<< "$out" >/dev/null || fail "recovery output is wrong"
    record="$(find "$meta" -name 'task-*.json' -print -quit)"
    [[ "$(jq -r '.cwd' "$record")" == "$canonical_root" ]] || fail "recovery substituted its shell cwd"
    rc=0
    out="$(PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" session recover-app-owned native-task --json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "unrelated native task was relabeled as cctrl-launched"
    jq -e '.verified==false and (.error|contains("no cctrl app-owned launch receipt"))' <<< "$out" >/dev/null \
      || fail "unrelated native recovery failure was not explicit: $out"

    for bad in detach foreground resume remote peer purpose name permission raw-config; do
        local -a bad_args=()
        case "$bad" in
            detach) bad_args=(--detach) ;;
            foreground) bad_args=(--foreground) ;;
            resume) bad_args=(--resume) ;;
            remote) bad_args=(--remote unix://) ;;
            peer) bad_args=(--peer peer1) ;;
            purpose) bad_args=(--purpose nope) ;;
            name) bad_args=(--name nope) ;;
            permission) bad_args=(--permission-mode bypassPermissions) ;;
            raw-config) bad_args=(-c raw=true) ;;
        esac
        if PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" \
            CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
            "$ROOT/cctrl" start --agent codex --app-owned "$root" "${bad_args[@]}" >/dev/null 2>&1; then
            fail "incompatible app-owned args were accepted: $bad"
        fi
    done
    if CCTRL_AGENT=claude PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" start --app-owned "$root" >/dev/null 2>&1; then
        fail "CCTRL_AGENT=claude was ignored by app-owned launch"
    fi
    if PATH="$(_test_path "$bin")" CCTRL_CODEX_BIN="$fake" FAKE_APP_TRACE="$trace" FAKE_APP_COUNTER="$counter" \
        CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" \
        "$ROOT/cctrl" --agent claude start --app-owned "$root" >/dev/null 2>&1; then
        fail "global --agent claude was ignored by app-owned launch"
    fi
    if CCTRL_TEST_ONLY=app-owned-launch cctrl_source_eval '_start_requests_app_owned --message --app-owned'; then
        fail "--app-owned option value selected app-owned mode locally"
    fi
    local hosts="$root/hosts.json" ssh_log="$root/ssh.log"
    printf '{"remote":{"hostname":"example.invalid","user":"tester"}}\n' > "$hosts"
    cat > "$bin/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" > "${FAKE_SSH_LOG:?}"
SH
    chmod +x "$bin/ssh"
    # Positional parameters expand inside cctrl_source_eval's child shell.
    # shellcheck disable=SC2016
    PATH="$(_test_path "$bin")" FAKE_SSH_LOG="$ssh_log" cctrl_source_eval \
      'HOSTS_FILE="$1"; _remote_exec remote start --agent codex --app-owned "$2" --json' "$hosts" "$root" >/dev/null
    assert_not_contains "$(cat "$ssh_log")" " -t "
    assert_not_contains "$(cat "$ssh_log")" "--purpose"
    assert_contains "$(cat "$ssh_log")" "CCTRL_HOST_PREFIX=remote"
    assert_contains "$(cat "$ssh_log")" "--app-owned"
    # shellcheck disable=SC2016 # positional parameter belongs to the sourced shell
    PATH="$(_test_path "$bin")" FAKE_SSH_LOG="$ssh_log" cctrl_source_eval \
      'HOSTS_FILE="$1"; _remote_exec remote start --message --app-owned --purpose fixed' "$hosts" >/dev/null
    assert_contains "$(cat "$ssh_log")" "-t tester@example.invalid"
    after="$(live_data_manifest)"
    assert_live_store_unchanged "$before" "$after" "app-owned tests changed the real cctrl live store"
    echo "ok: app-owned launch is at-most-once, writer-free, recoverable, and settings-safe"
}

test_codex_handoff_state_machine() {
    local root="$TMPDIR/codex-handoff" bin="$TMPDIR/codex-handoff/bin" data="$TMPDIR/codex-handoff/data"
    local meta="$TMPDIR/codex-handoff/meta" codex_home="$TMPDIR/codex-handoff/codex" backup="$TMPDIR/codex-handoff/backup"
    local app="$TMPDIR/codex-handoff/app.json" app_missing="$TMPDIR/codex-handoff/app-missing.json"
    local app_archived="$TMPDIR/codex-handoff/app-archived.json" app_unavailable="$TMPDIR/codex-handoff/app-unavailable.json"
    local app_conflict="$TMPDIR/codex-handoff/app-conflict.json" tmux_snapshot="$TMPDIR/codex-handoff/tmux.json"
    local proc_snapshot="$TMPDIR/codex-handoff/process.json" tmux_absent="$TMPDIR/codex-handoff/tmux-absent.json"
    local proc_absent="$TMPDIR/codex-handoff/process-absent.json" state="$TMPDIR/codex-handoff/tmux-live" proc="$TMPDIR/codex-handoff/process-live"
    local host="77777777777777777777777777777777" started="Wed Sep 17 10:00:00 2026" out rc=0 record before after
    rm -rf "$root"; mkdir -p "$bin" "$data" "$meta" "$codex_home/thread-writer-locks" "$backup"
    printf '%s\n' "$host" > "$data/host-id"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
state="${FAKE_HANDOFF_TMUX_STATE:?}"; proc="${FAKE_HANDOFF_PROCESS_STATE:?}"
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
  has-session) [[ -e "$state" ]] ;;
  display-message) [[ -e "$state" ]] && cat "$state" ;;
  list-panes) printf '%s:%s\n' "${FAKE_HANDOFF_PANE_ID:-%1}" "${FAKE_HANDOFF_PANE_PID:-4100}" ;;
  list-sessions) [[ -e "$state" ]] && printf 'TMUX--handoff\n' ;;
  run-shell)
    command="$2"; output="${command#*> }"; output="${output% 2>/dev/null}"
    if [[ "$command" == *'ps -ax -o pid='* ]]; then
      printf '4100 1 session-wrapper.sh\n4200 4100 codex\n' > "$output"
    elif [[ -e "$proc" ]]; then
      printf 'Wed Sep 17 10:00:00 2026\n' > "$output"
    else
      : > "$output"
    fi
    ;;
  send-keys)
    if [[ "${FAKE_HANDOFF_BLOCK_EXIT:-0}" != 1 ]]; then
      rm -f "$proc"
      if [[ "${FAKE_HANDOFF_REUSE_AFTER_SEND:-0}" == 1 ]]; then printf '\$99\n' > "$state"; else rm -f "$state"; fi
      if [[ -n "${FAKE_HANDOFF_MUTATE_RECORD:-}" ]]; then
        /usr/bin/python3 -c 'import json,sys; p=sys.argv[1]; v=json.load(open(p)); v["lifecycle_state"]=sys.argv[2]; open(p,"w").write(json.dumps(v)+"\n")' "$FAKE_HANDOFF_MUTATE_RECORD" "$FAKE_HANDOFF_MUTATE_STATE"
      fi
    fi
    ;;
  *) exit 0 ;;
esac
SH
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *'lstart='* && -e "${FAKE_HANDOFF_PROCESS_STATE:?}" ]]; then
  printf 'Wed Sep 17 10:00:00 2026\n'
fi
exit 0
SH
    chmod +x "$bin/tmux" "$bin/ps"
    cat > "$app" <<'JSON'
{"schema_version":1,"status":"available","complete":true,"observed_at":"2026-09-17T10:00:00Z","source_cursor":"app-handoff-1","threads":[{"id":"handoff-task","archived":false,"cwd":"/tmp/handoff"}],"errors":[]}
JSON
    cat > "$app_missing" <<'JSON'
{"schema_version":1,"status":"available","complete":true,"observed_at":"2026-09-17T10:00:00Z","source_cursor":"app-missing","threads":[],"errors":[]}
JSON
    cat > "$app_archived" <<'JSON'
{"schema_version":1,"status":"available","complete":true,"observed_at":"2026-09-17T10:00:00Z","source_cursor":"app-archived","threads":[{"id":"handoff-task","archived":true}],"errors":[]}
JSON
    cat > "$app_unavailable" <<'JSON'
{"schema_version":1,"status":"unavailable","complete":false,"observed_at":"2026-09-17T10:00:00Z","source_cursor":null,"threads":[],"errors":[{"reason":"fixture unavailable"}]}
JSON
    cat > "$app_conflict" <<'JSON'
{"schema_version":1,"status":"available","complete":true,"observed_at":"2026-09-17T10:00:00Z","source_cursor":"app-conflict","threads":[{"id":"handoff-task","archived":false,"control_owner":"app"}],"errors":[]}
JSON
    cat > "$tmux_snapshot" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:00Z","source_cursor":"tmux-handoff-1","panes":[{"session":"TMUX--handoff","pane_id":"%1","pane_pid":"4100","start_command":"session-wrapper.sh","current_command":"codex"}],"error":null}
JSON
    cat > "$proc_snapshot" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:00Z","source_cursor":"proc-handoff-1","processes":[{"pid":4100,"ppid":1,"started":"Wed Sep 17 10:00:00 2026","command":"session-wrapper.sh"},{"pid":4200,"ppid":4100,"started":"Wed Sep 17 10:00:01 2026","command":"codex"}],"error":null}
JSON
    cat > "$tmux_absent" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:01Z","source_cursor":"tmux-handoff-2","panes":[],"error":null}
JSON
    cat > "$proc_absent" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:01Z","source_cursor":"proc-handoff-2","processes":[],"error":null}
JSON
    make_record() {
        local origin="${1:-cctrl}" owner="${2:-cctrl}" runtime="${3:-tmux}"
        rm -rf "$meta"; mkdir -p "$meta"
        python3 - "$meta" "$host" "$origin" "$owner" "$runtime" "$started" <<'PY'
import hashlib,json,sys
from pathlib import Path
root,host,origin,owner,runtime,started=Path(sys.argv[1]),*sys.argv[2:]
task="handoff-task"; now="2026-09-17T10:00:00Z"
record={"schema_version":2,"provider":"codex","provider_task_id":task,"origin":origin,"host_id":host,
 "registered_by_cctrl":origin=="cctrl","launched_by_cctrl":origin=="cctrl","execution_runtime":runtime,"control_owner":owner,
 "lifecycle_state":"active","restore_strategy":"tmux" if runtime=="tmux" else "provider-managed","last_observed_at":now,
 "tmux_session":"TMUX--handoff","pane_id":"%1","pane_pid":"4100","pane_started":started,"wrapper_pid":"4100",
 "lineage":{"forked_from_id":None,"parent_thread_id":None,"derived_root_id":None,"derived_root_basis":None},
 "ownership_evidence":[{"source":"cctrl-launch","source_instance":"TMUX--handoff","source_cursor":"launch-1","authority_class":"authoritative",
 "observed_owner":owner,"observed_runtime":runtime,"observed_state":"active","observed_at":now,"reason":"fixture launch receipt"}],
 "lifecycle_observations":[],"registry_event_ids":[],"registry_source_high_water":{},"ownership_observations":[],
 "name":"TMUX--handoff","agent":"codex","conversation_id":task,"cwd":"/tmp/handoff","control_surface":"tmux","cctrl_managed":True}
key="task-"+hashlib.sha256(("codex\0"+host+"\0"+task).encode()).hexdigest()
(root/(key+".json")).write_text(json.dumps(record,sort_keys=True,indent=2)+"\n")
PY
        record="$(find "$meta" -name 'task-*.json' -print -quit)"
    }
    run_release() {
        local -a release_cmd=("$ROOT/cctrl" session release-to-app TMUX--handoff)
        [[ "${HANDOFF_NO_YES:-0}" == 1 ]] || release_cmd+=(--yes)
        release_cmd+=(--wait 0 --json)
        PATH="$(_test_path "$bin")" FAKE_HANDOFF_TMUX_STATE="$state" FAKE_HANDOFF_PROCESS_STATE="$proc" \
          CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" CODEX_HOME="$codex_home" \
          CCTRL_CODEX_LOCK_BACKUP_DIR="$backup" CCTRL_CODEX_RECONCILE_APP_SERVER_FILE="${HANDOFF_APP_FILE:-$app}" \
          CCTRL_CODEX_RECONCILE_TMUX_FILE="${HANDOFF_RECONCILE_TMUX_FILE:-$tmux_snapshot}" CCTRL_CODEX_RECONCILE_PROCESS_FILE="${HANDOFF_RECONCILE_PROCESS_FILE:-$proc_snapshot}" \
          CCTRL_CODEX_HANDOFF_POST_RECONCILE_TMUX_FILE="${HANDOFF_POST_TMUX_FILE:-$tmux_absent}" \
          CCTRL_CODEX_HANDOFF_POST_RECONCILE_PROCESS_FILE="${HANDOFF_POST_PROCESS_FILE:-$proc_absent}" \
          CCTRL_CODEX_HANDOFF_PREFLIGHT_FILE="${HANDOFF_APP_FILE:-$app}" CCTRL_CODEX_HANDOFF_POSTFLIGHT_FILE="${HANDOFF_APP_FILE:-$app}" \
          CCTRL_CODEX_HANDOFF_CONFIRM_RESPONSE="${CCTRL_CODEX_HANDOFF_CONFIRM_RESPONSE:-}" \
          CCTRL_CODEX_HANDOFF_ATTEMPT_ID="handoff-attempt-0001" "${release_cmd[@]}"
    }

    before="$(live_data_manifest)"
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; : > "$codex_home/thread-writer-locks/handoff-task.lock"
    out="$(run_release)" || fail "verified handoff failed: $out"
    jq -e 'length==1 and .[0].kind=="codex_handoff_result_v1" and .[0].status=="handed-off" and
      .[0].provider_task_id=="handoff-task" and .[0].owner_exit==true and .[0].provider_postcondition.verified==true and
      .[0].previous_state.control_owner=="cctrl" and .[0].resulting_state.control_owner=="app" and
      .[0].resulting_state.execution_runtime=="app-server"' <<< "$out" >/dev/null || fail "handoff result contract is wrong: $out"
    jq -e '.origin=="cctrl" and .provider_task_id=="handoff-task" and .control_owner=="app" and
      .execution_runtime=="app-server" and .restore_strategy=="provider-managed"' "$record" >/dev/null || fail "handoff registry transition is wrong"
    [[ "$(find "$meta" -name 'task-*.json' | wc -l | tr -d ' ')" == 1 ]] || fail "handoff created a duplicate canonical task record"
    [[ -e "$codex_home/thread-writer-locks/handoff-task.lock" && ! -e "$backup/handoff-task.lock" ]] || fail "handoff must preserve provider-owned writer lock"
    jq -e '.[0].lock_action=="none" and .[0].quarantine_path==null' <<< "$out" >/dev/null || fail "handoff must not claim provider lock cleanup"
    out="$(run_release)" || fail "app-owned retry was not idempotent"
    jq -e '.[0].status=="already-app-owned" and .[0].ok==true' <<< "$out" >/dev/null || fail "app-owned retry result is wrong: $out"

    rc=0
    out="$(PATH="$(_test_path "$bin")" FAKE_HANDOFF_TMUX_STATE="$state" FAKE_HANDOFF_PROCESS_STATE="$proc" \
      CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_HOST_ID_FILE="$data/host-id" CODEX_HOME="$codex_home" \
      "$ROOT/cctrl" session attach TMUX--handoff 2>&1)" || rc=$?
    [[ "$rc" -eq 2 && "$out" == *"app-owned"* && "$out" == *"no longer owns"* ]] || fail "attach did not guard released app-owned task: $out"

    make_record codex-app app app-server; rc=0
    out="$(run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "native observed app task was transferable"
    jq -e '.[0].error=="non-transferable-origin"' <<< "$out" >/dev/null || fail "wrong-origin failure is not actionable: $out"

    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(FAKE_HANDOFF_BLOCK_EXIT=1 run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "blocked owner exit unexpectedly committed"
    jq -e '.[0].error=="owner-exit-timeout" and .[0].owner_exit==false' <<< "$out" >/dev/null || fail "timeout result is wrong: $out"
    jq -e '.control_owner=="cctrl" and .execution_runtime=="tmux"' "$record" >/dev/null || fail "timeout falsely committed app ownership"

    # Confirmation is after exact identity/provider preflight and before EOF.
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(HANDOFF_NO_YES=1 CCTRL_CODEX_HANDOFF_CONFIRM_RESPONSE=n run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 && -e "$state" && -e "$proc" ]] || fail "confirmation decline sent EOF or unexpectedly succeeded"
    jq -e '.[0].status=="declined" and .[0].error=="confirmation-declined" and .[0].provider_task_id=="handoff-task"' <<< "$out" >/dev/null \
      || fail "confirmation decline result is wrong: $out"

    # Provider preflight fails closed for missing, archived, and unavailable.
    local provider_fixture expected_error
    for provider_fixture in "$app_missing" "$app_archived" "$app_unavailable"; do
        make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
        out="$(HANDOFF_APP_FILE="$provider_fixture" run_release 2>/dev/null)" || rc=$?
        [[ "$rc" -ne 0 && -e "$state" ]] || fail "provider failure sent EOF or unexpectedly succeeded: $provider_fixture"
        case "$provider_fixture" in
          *missing*) expected_error="provider-task-missing" ;;
          *archived*) expected_error="provider-task-archived" ;;
          *) expected_error="provider-unavailable" ;;
        esac
        jq -e --arg error "$expected_error" '.[0].error==$error and .[0].owner_exit==false' <<< "$out" >/dev/null \
          || fail "provider failure result is wrong ($expected_error): $out"
    done

    # Simultaneous authoritative app and tmux claims are a conflict, not a handoff.
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(HANDOFF_APP_FILE="$app_conflict" run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 && -e "$state" ]] || fail "ownership conflict sent EOF or unexpectedly succeeded"
    jq -e '.[0].error=="ownership-conflict"' <<< "$out" >/dev/null || fail "ownership conflict result is wrong: $out"

    # Reusing the tmux name/session identity after EOF must not authorize commit.
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(FAKE_HANDOFF_REUSE_AFTER_SEND=1 run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "reused tmux identity unexpectedly committed"
    jq -e '.[0].error=="owner-process-mismatch" and .[0].owner_exit==false' <<< "$out" >/dev/null || fail "tmux reuse result is wrong: $out"
    jq -e '.control_owner=="cctrl"' "$record" >/dev/null || fail "tmux reuse falsely committed app ownership"

    # plan 085: a malformed pane_id must fail closed instead of falling
    # through to tmux's "current pane" default for the exit send-keys.
    # Attest only checks the record's pane_id against tmux's live pane_id by
    # plain string equality, not by format, so a fake (or corrupted) tmux
    # that happens to echo the same malformed value back would otherwise
    # sail through attestation; make that happen here (FAKE_HANDOFF_PANE_ID
    # matching the record) to prove the dedicated format check is what
    # actually stops it, not attest.
    make_record cctrl cctrl tmux
    jq '.pane_id="%abc"' "$record" > "$record.tmp" && mv "$record.tmp" "$record"
    local tmux_snapshot_bad_pane="$root/tmux-bad-pane.json"
    jq '.panes[0].pane_id="%abc"' "$tmux_snapshot" > "$tmux_snapshot_bad_pane"
    printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(FAKE_HANDOFF_PANE_ID='%abc' HANDOFF_RECONCILE_TMUX_FILE="$tmux_snapshot_bad_pane" run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "malformed pane_id unexpectedly committed"
    jq -e '.[0].error=="pane-id-invalid" and .[0].owner_exit==false' <<< "$out" >/dev/null || fail "malformed pane_id result is wrong: $out"
    [[ -e "$state" && -e "$proc" ]] || fail "malformed pane_id must not send exit input to any pane"
    jq -e '.control_owner=="cctrl"' "$record" >/dev/null || fail "malformed pane_id falsely committed app ownership"

    # A fresh postflight writer snapshot vetoes the handoff after old-owner exit.
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(HANDOFF_POST_TMUX_FILE="$tmux_snapshot" HANDOFF_POST_PROCESS_FILE="$proc_snapshot" run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "postflight competing writer unexpectedly committed"
    jq -e '.[0].error=="postflight-competing-writer" and .[0].owner_exit==true' <<< "$out" >/dev/null || fail "postflight competing-writer result is wrong: $out"

    # Only a same-task lifecycle-hook SessionEnd delta is admissible. An
    # unrelated concurrent archive-style mutation is reported as conflict.
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(FAKE_HANDOFF_MUTATE_RECORD="$record" FAKE_HANDOFF_MUTATE_STATE=archived run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "concurrent non-SessionEnd mutation unexpectedly committed"
    jq -e '.[0].error=="record-changed-during-shutdown" and .[0].owner_exit==true' <<< "$out" >/dev/null || fail "concurrent mutation result is wrong: $out"

    # Reducer failure occurs after verified exit but preserves the original
    # owner record for deterministic reconciliation/retry.
    make_record cctrl cctrl tmux; printf '$%s\n' 42 > "$state"; : > "$proc"; rc=0
    out="$(CCTRL_TASK_REGISTRY_FAIL_BEFORE_RENAME=1 run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "injected reducer failure unexpectedly succeeded"
    jq -e '.[0].error=="registry-handoff-rejected" and .[0].owner_exit==true' <<< "$out" >/dev/null || fail "reducer failure result is wrong: $out"
    jq -e '.control_owner=="cctrl" and .origin=="cctrl"' "$record" >/dev/null || fail "reducer failure corrupted ownership/provenance"

    # Retry after interruption between owner exit and registry commit: exact
    # provider id remains, no new task is created, and the missing old process
    # is treated as a recoverable checkpoint.
    make_record cctrl cctrl tmux; rm -f "$state" "$proc"; rc=0
    out="$(HANDOFF_RECONCILE_TMUX_FILE="$tmux_absent" HANDOFF_RECONCILE_PROCESS_FILE="$proc_absent" run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "interrupted handoff recovery failed: $out"
    jq -e '.[0].status=="handed-off" and .[0].owner_exit==true and .[0].provider_task_id=="handoff-task"' <<< "$out" >/dev/null \
      || fail "interrupted recovery result is wrong: $out"
    [[ "$(find "$meta" -name 'task-*.json' | wc -l | tr -d ' ')" == 1 ]] || fail "interrupted recovery duplicated provider task"

    # Cached app-owned state is not enough for an idempotent success claim.
    make_record cctrl app app-server; rc=0
    out="$(HANDOFF_APP_FILE="$app_missing" run_release 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "app-owned no-op ignored missing provider task"
    jq -e '.[0].error=="app-owned-provider-unverified"' <<< "$out" >/dev/null || fail "app-owned provider verification failure is wrong: $out"

    after="$(live_data_manifest)"
    assert_live_store_unchanged "$before" "$after" "handoff tests changed the real cctrl live store" TMUX--handoff handoff-task
    echo "ok: Codex handoff is exact-task, two-checkpoint, owner-exit-gated, idempotent, and attach-safe"
}

test_codex_ownership_matrix_contract() {
    local fixture="$ROOT/tests/fixtures/codex-ownership-matrix.json" help

    jq -e '
      .schema_version == 1 and .kind == "codex_three_path_matrix" and
      .compatibility_boundary == "codex-lifecycle-v1" and
      .fixture_versions == {"cli_version":"0.153.4","app_version":"26.908.40834 (build 8881)"} and
      (.paths | length) == 3 and
      ([.paths[].path] | sort) == ["cctrl-app-owned","cctrl-terminal-worker","native-app"] and
      (all(.paths[]; has("command") and has("origin") and has("runtime") and
        has("owner") and has("control_surface") and has("disconnect") and
        has("reboot") and has("transition") and has("unsupported") and
        (.evidence_functions | type == "array" and length > 0))) and
      ([.paths[] | select(.path=="cctrl-terminal-worker")][0] |
        .origin=="cctrl" and .owner=="cctrl" and .runtime=="tmux" and
        .transition=="release-to-app" and
        .evidence_functions==["test_detached_arg_parsing","test_start_defaults_to_tmux","test_codex_handoff_state_machine"] and
        (.unsupported | index("simultaneous-app-writer") != null)) and
      ([.paths[] | select(.path=="cctrl-app-owned")][0] |
        .origin=="cctrl" and .owner=="app" and .runtime=="app-server" and
        .evidence_functions==["test_app_owned_launch"] and
        (.unsupported | index("tmux-restore") != null)) and
      ([.paths[] | select(.path=="native-app")][0] |
        .origin=="codex-app" and .owner=="unknown-until-authoritative-app-snapshot" and
        .runtime=="unknown-until-authoritative-app-snapshot" and
        .transition=="reconcile-authoritative-app-evidence-then-observe" and
        .evidence_functions==["test_codex_lifecycle_ingestion","test_codex_reconcile_ownership_evidence","test_task_inventory_provider_neutral_readonly"] and
        (.unsupported | index("override-app-settings") != null))
    ' "$fixture" >/dev/null || fail "three-path ownership fixture contract is invalid"

    python3 "$ROOT/tests/fixtures/codex-lifecycle/validate.py" >/dev/null \
        || fail "declared codex-lifecycle-v1 compatibility boundary is invalid"
    jq -e --slurpfile matrix "$fixture" '
      ($matrix[0].fixture_versions) as $versions |
      (.fixtures | length > 0) and
      all(.fixtures[]; .cli_version==$versions.cli_version and .app_version==$versions.app_version)
    ' "$ROOT/tests/fixtures/codex-lifecycle/manifest.json" >/dev/null \
        || fail "codex-lifecycle-v1 is not bound to the declared CLI/app versions"
    grep -Eq "three ownership paths" "$ROOT/README.md" \
        || fail "README is not the canonical three-path decision table"
    grep -Eq -- "--app-owned" "$ROOT/README.md" "$ROOT/skills/cctrl-spawn/SKILL.md" "$ROOT/completions/_cctrl" \
        || fail "app-owned path is missing from an operator surface"
    grep -Eq "release-to-app" "$ROOT/skills/cctrl-session-end/SKILL.md" \
        || fail "session-end skill omits verified app handoff"
    grep -Eq "provider-neutral.*cctrl task ls|cctrl task ls.*provider-neutral" "$ROOT/skills/cctrl-fleet-manager/SKILL.md" \
        || fail "fleet-manager skill does not begin from provider-neutral task inventory"
    if ! grep -Eq "Native bridge messaging binds the actual current provider" "$ROOT/skills/cctrl-fleet-manager/SKILL.md" \
        || ! grep -Eq "fallback|unavailable routes" "$ROOT/skills/cctrl-fleet-manager/SKILL.md" \
        || ! grep -Eq "second writer" "$ROOT/skills/cctrl-fleet-manager/SKILL.md"; then
        fail "app-task messaging must document exact identity, fallback, and writer ownership"
    fi
    grep -Eq "transport.*not ownership|transport option.*not a" "$ROOT/README.md" \
        || fail "README still implies --remote is simultaneous app access"
    if grep -Eq "Codex app bridge|Codex app-server endpoint|Codex: launch through local app-server" \
        "$ROOT/README.md" "$ROOT/cctrl" "$ROOT/completions/_cctrl"; then
        fail "a stale --remote app-control description remains"
    fi
    help="$(CCTRL_DATA_DIR="$TMPDIR/ownership-help-data" "$ROOT/cctrl" help)"
    [[ "$help" == *"Codex ownership paths"* && "$help" == *"zero tmux writers"* && "$help" == *"release-to-app"* ]] \
        || fail "CLI help does not mirror the three-path ownership contract"

    echo "ok: canonical three-path ownership contract is aligned across operator surfaces"
}

test_codex_launch_to_app_workflow() {
    local root="$TMPDIR/launch-to-app" out rc=0 release_log recovery_log env_log
    rm -rf "$root"; mkdir -p "$root"
    release_log="$root/release.log"; recovery_log="$root/recovery.log"; env_log="$root/env.log"

    # Exercise the real detached-launch seam with only fake tmux/agent/process
    # tools. The compound workflow receives the exact launch ID from an atomic
    # private receipt, without parsing human output or searching by cwd/title.
    local seam_bin="$root/seam-bin" seam_meta="$root/seam-meta" seam_data="$root/seam-data"
    local seam_project="$root/seam-project" seam_receipt="$root/seam-receipt.json"
    mkdir -p "$seam_bin" "$seam_meta" "$seam_data" "$seam_project"
    make_fake_tmux "$seam_bin/tmux"
    make_fake_agent "$seam_bin/codex" codex
    make_fake_ps "$seam_bin/ps"
    : > "$root/seam-tmux.log"
    PATH="$seam_bin:$PATH" TMUX_LOG="$root/seam-tmux.log" CCTRL_DATA_DIR="$seam_data" CCTRL_HOST_ID_FILE="$seam_data/host-id" \
      CCTRL_SESSION_METADATA_DIR="$seam_meta" CCTRL_LAUNCH_RECEIPT_FILE="$seam_receipt" \
      CCTRL_ATTACH_PROMPT=never CCTRL_PURPOSE_PROMPT=never CCTRL_NO_HEALTH_CHECK=1 \
      CCTRL_RESUME_POLL_TIMEOUT=0 CCTRL_CODEX_TITLE_POLL_TIMEOUT=0 \
      "$ROOT/cctrl" start -d --agent codex "$seam_project" >/dev/null
    jq -e '.schema_version==1 and (.session|test("^TMUX--.*seam-project$")) and
      (.launch_id|test("^[0-9a-f-]{16,64}$")) and (.record|endswith(".json"))' "$seam_receipt" >/dev/null \
      || fail "detached launch did not emit its exact private receipt: $(cat "$seam_receipt" 2>/dev/null)"
    [[ -f "$(jq -r '.record' "$seam_receipt")" ]] || fail "launch receipt points at a missing provisional record"

    run_workflow_fixture() (
        local mode="$1"; shift
        export CCTRL_SESSION_METADATA_DIR="$root/meta-$mode"
        mkdir -p "$CCTRL_SESSION_METADATA_DIR"
        source "$ROOT/lib/codex-launch-to-app.sh"
        local fixture_launch_id="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" fixture_session="TMUX--fixture" fixture_task="exact-task-082"
        local provisional="$CCTRL_SESSION_METADATA_DIR/launch-$fixture_launch_id.json"
        local canonical="$CCTRL_SESSION_METADATA_DIR/task-fixture.json"

        _write_canonical() {
            cat > "$canonical" <<JSON
{"schema_version":2,"provider":"codex","provider_task_id":"$fixture_task","origin":"cctrl","host_id":"11111111111111111111111111111111","registered_by_cctrl":true,"launched_by_cctrl":true,"execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","last_observed_at":"2026-09-28T20:15:00Z","lineage":{"forked_from_id":null,"parent_thread_id":null,"derived_root_id":null,"derived_root_basis":null},"ownership_evidence":[],"lifecycle_observations":[],"terminal_identity_proof":{"verified":true,"provider_task_id":"$fixture_task","evidence_kind":"live-native-codex-writable-root-rollout","receipt":{"control_surface":"tmux","tmux_session":"$fixture_session","pane_id":"%82","pane_pid":"8200","wrapper_pid":"8200","pane_started":"Sun Sep 28 20:15:00 2026"}},"provisional_launch_id":"$fixture_launch_id","name":"$fixture_session","tmux_session":"$fixture_session","agent":"codex","control_surface":"tmux","pane_id":"%82","pane_pid":"8200","wrapper_pid":"8200","pane_started":"Sun Sep 28 20:15:00 2026","health_status":"ready","cctrl_managed":true}
JSON
            if [[ "$mode" == already-promoted ]]; then
                jq '.terminal_identity_proof.evidence_kind="codex-lifecycle-hook-launch-binding" |
                    .terminal_identity_proof.lifecycle_event_id="event-082" |
                    .terminal_identity_proof.provisional_launch_id="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" |
                    .terminal_identity_proof.tmux_session="TMUX--fixture" |
                    .terminal_identity_proof.expected_source_digest="digest-082" |
                    .lifecycle_observations=[{"source":"lifecycle-hook","event_id":"event-082"}]' "$canonical" > "$canonical.tmp"
                mv "$canonical.tmp" "$canonical"
            elif [[ "$mode" == heuristic-promoted ]]; then
                jq 'del(.terminal_identity_proof) |
                    .lifecycle_observations=[{"source":"lifecycle-hook","event_id":"unbound-event"}]' "$canonical" > "$canonical.tmp"
                mv "$canonical.tmp" "$canonical"
            fi
        }
        _launch_detached() {
            printf '%s|%s|%s\n' "${CCTRL_ATTACH_PROMPT:-}" "${CCTRL_RESUME_POLL_TIMEOUT:-}" "${CCTRL_CODEX_TITLE_POLL_TIMEOUT:-}" >> "$env_log"
            [[ "$mode" != launch-fail ]] || return 1
            # shellcheck disable=SC2034 # read by cctrl after the stubbed _launch_detached returns
            CCTRL_LAST_LAUNCH_ID="$fixture_launch_id"
            # shellcheck disable=SC2034 # read by cctrl after the stubbed _launch_detached returns
            CCTRL_LAST_LAUNCH_RECORD="$provisional"
            if [[ "$mode" == boot-timeout ]]; then
                printf '{"provisional_launch_id":"%s","name":"%s","health_status":"timeout"}\n' "$fixture_launch_id" "$fixture_session" > "$provisional"
            else
                printf '{"provisional_launch_id":"%s","name":"%s","health_status":"ready"}\n' "$fixture_launch_id" "$fixture_session" > "$provisional"
            fi
            jq -n --arg session "$fixture_session" --arg launch_id "$fixture_launch_id" --arg record "$provisional" \
              '{schema_version:1,session:$session,launch_id:$launch_id,record:$record}' > "$CCTRL_LAUNCH_RECEIPT_FILE"
            [[ "$mode" != startup-exit ]] || return 1
            if [[ "$mode" == already-promoted || "$mode" == heuristic-promoted ]]; then
                _write_canonical
                rm -f "$provisional"
            fi
        }
        _session_metadata_file() {
            [[ -f "$canonical" ]] && printf '%s' "$canonical" || printf '%s' "$provisional"
        }
        _session_recover_terminal_identity() {
            printf '%s\n' "$*" >> "$recovery_log"
            if [[ "$mode" == heuristic-promoted ]]; then
                printf '{"verified":false,"applied":false}\n'
                return 65
            fi
            if [[ "$*" == *--apply* ]]; then
                [[ "$mode" != recovery-fail ]] || { printf '{"verified":true,"applied":false,"provider_task_id":"%s"}\n' "$fixture_task"; return 75; }
                _write_canonical; rm -f "$provisional"
                printf '{"verified":true,"applied":true,"provider_task_id":"%s"}\n' "$fixture_task"
            else
                printf '{"verified":true,"applied":false,"provider_task_id":"%s"}\n' "$fixture_task"
            fi
        }
        _session_attest() {
            if [[ "$mode" == attest-mismatch ]]; then
                printf '{"verified":true,"thread_id":"other-task"}\n'
            else
                printf '{"verified":true,"thread_id":"%s","pane_id":"%%82","pane_pid":8200}\n' "$fixture_task"
            fi
        }
        _session_release_to_app_one() {
            printf '%s\n' "$*" >> "$release_log"
            [[ "$5" == *'"provider_task_id":"exact-task-082"'* && "$5" == *'"provisional_launch_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"'* ]] \
              || { printf '{"ok":false,"error":"missing-expected-guard"}\n'; return 75; }
            if [[ "$mode" == release-fail ]]; then
                printf '{"ok":false,"status":"incomplete","provider_task_id":"%s","owner_exit":false,"resulting_state":{"control_owner":"cctrl","execution_runtime":"tmux"},"error":"owner-exit-timeout","required_action":"Attach and resolve blocking input."}\n' "$fixture_task"
                return 75
            fi
            if [[ "$mode" == release-race ]]; then
                printf '{"ok":true,"status":"handed-off","provider_task_id":"replacement-task","owner_exit":true,"resulting_state":{"control_owner":"app","execution_runtime":"app-server"}}\n'
                return 0
            fi
            printf '{"ok":true,"status":"handed-off","provider_task_id":"%s","owner_exit":true,"provider_postcondition":{"verified":true},"resulting_state":{"control_owner":"app","execution_runtime":"app-server"}}\n' "$fixture_task"
        }
        _codex_launch_to_app --identity-timeout 0 --release-wait 0 --json /tmp/fixture "$@"
    )

    : > "$release_log"; : > "$recovery_log"; : > "$env_log"
    out="$(run_workflow_fixture success)" || fail "launch-to-app success failed: $out"
    jq -e '.ok and .status=="released-to-app" and .provider_task_id=="exact-task-082" and
      .identity.verified and .identity.recovery_applied and
      .resulting_state=={"control_owner":"app","execution_runtime":"app-server"} and
      .release.status=="handed-off"' <<< "$out" >/dev/null || fail "launch-to-app success contract is wrong: $out"
    [[ "$(wc -l < "$release_log" | tr -d ' ')" == 1 ]] || fail "compound workflow did not release exactly once"
    [[ "$(wc -l < "$recovery_log" | tr -d ' ')" == 2 ]] || fail "compound workflow did not dry-run then apply exact recovery"
    grep -qx 'never|0|0' "$env_log" || fail "compound launch did not suppress attach and heuristic identity pollers"

    : > "$release_log"; : > "$recovery_log"
    out="$(run_workflow_fixture success --keep-terminal-owned)" || fail "terminal-owned opt-out failed: $out"
    jq -e '.ok and .status=="terminal-owned" and .requested_finalization=="keep-terminal-owned" and
      .resulting_state=={"control_owner":"cctrl","execution_runtime":"tmux"}' <<< "$out" >/dev/null \
      || fail "terminal-owned opt-out contract is wrong: $out"
    [[ ! -s "$release_log" ]] || fail "--keep-terminal-owned invoked release-to-app"

    : > "$release_log"; : > "$recovery_log"; rc=0
    out="$(run_workflow_fixture attest-mismatch 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "mismatched attested provider identity unexpectedly succeeded"
    jq -e '.status=="attestation-failed" and .error=="owner-attestation-failed"' <<< "$out" >/dev/null \
      || fail "attestation mismatch result is wrong: $out"
    [[ ! -s "$release_log" ]] || fail "identity mismatch invoked release-to-app"

    : > "$release_log"; : > "$recovery_log"; rc=0
    out="$(run_workflow_fixture boot-timeout 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "non-ready boot unexpectedly proceeded"
    jq -e '.status=="boot-not-ready" and .error=="boot-not-ready" and .provider_task_id==null' <<< "$out" >/dev/null \
      || fail "boot readiness failure result is wrong: $out"
    [[ ! -s "$recovery_log" && ! -s "$release_log" ]] || fail "non-ready boot attempted identity recovery or release"

    : > "$release_log"; : > "$recovery_log"; rc=0
    out="$(run_workflow_fixture release-fail 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "release failure returned $rc instead of 75"
    jq -e '.status=="release-failed" and .error=="owner-exit-timeout" and
      .resulting_state=={"control_owner":"cctrl","execution_runtime":"tmux"} and .release.owner_exit==false' <<< "$out" >/dev/null \
      || fail "release failure did not preserve fail-closed result: $out"

    : > "$release_log"; : > "$recovery_log"; rc=0
    out="$(run_workflow_fixture release-race 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "release identity race returned $rc instead of 75"
    jq -e '.status=="identity-conflict" and .error=="release-identity-mismatch" and
      .provider_task_id=="exact-task-082" and .release.provider_task_id=="replacement-task"' <<< "$out" >/dev/null \
      || fail "release identity race was not rejected: $out"

    : > "$release_log"; : > "$recovery_log"
    out="$(run_workflow_fixture already-promoted)" || fail "authoritative pre-promotion path failed: $out"
    jq -e '.ok and .identity.verified and (.identity.recovery_applied|not)' <<< "$out" >/dev/null \
      || fail "already-promoted identity result is wrong: $out"
    [[ ! -s "$recovery_log" ]] || fail "already-promoted exact launch record was unnecessarily recovered"

    : > "$release_log"; : > "$recovery_log"; rc=0
    out="$(run_workflow_fixture heuristic-promoted 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "heuristically promoted identity unexpectedly succeeded"
    jq -e '.status=="identity-unverified" and .error=="exact-provider-identity-unavailable"' <<< "$out" >/dev/null \
      || fail "heuristic promotion was not rejected: $out"
    [[ ! -s "$release_log" ]] || fail "heuristic promotion invoked release-to-app"

    rc=0
    out="$(run_workflow_fixture launch-fail 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "failed launch unexpectedly succeeded"
    jq -e '.status=="launch-failed" and .session==null and .release==null' <<< "$out" >/dev/null \
      || fail "launch failure result is wrong: $out"

    rc=0
    out="$(CCTRL_HOST_PREFIX=studio run_workflow_fixture startup-exit 2>/dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "post-create startup failure unexpectedly succeeded"
    jq -e '.status=="launch-failed" and .session=="TMUX--fixture" and
      .launch_id=="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .resulting_state=={"control_owner":"cctrl","execution_runtime":"tmux"} and
      (.required_action|contains("cctrl --host studio session attach TMUX--fixture"))' <<< "$out" >/dev/null \
      || fail "post-create startup failure lost its exact receipt or remote hint: $out"

    echo "ok: launch-to-app composes exact recovery, attestation, opt-out, and safe handoff"
}
