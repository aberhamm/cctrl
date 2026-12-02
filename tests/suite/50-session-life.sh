# shellcheck shell=bash

test_session_current_identity_json() {
    make_fake_tmux "$TMPDIR/tmux"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--demo.json" <<'JSON'
{"target":"@demo","cwd":"/tmp/demo","purpose":"verify identity"}
JSON

    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX="fake,1,0" CCTRL_AGENT=codex \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="TMUX--demo" \
        TMUX_FAKE_HAS_SESSION=1 TMUX_FAKE_PANE_PID="__current__" \
        "$ROOT/cctrl" session current --json)"
    assert_contains "$out" '"agent": "codex"'
    assert_contains "$out" '"session": "TMUX--demo"'
    assert_contains "$out" '"can_close_self": true'
    assert_contains "$out" '"close_command": "cctrl close"'
    assert_contains "$out" '"purpose": "verify identity"'
}

test_session_terminate_records_closed() (
    # Plan 070 S3: kill, close, and stop-exact record `closed` on the task
    # records anchored to the killed panes, so restore never resurrects a
    # session ended on purpose. Real tmux on a private socket; temp registry.
    local real_tmux socket bin root meta data rows exec_id out rc
    real_tmux="$(command -v tmux)"
    [[ -x "$real_tmux" ]] || fail "tmux is required for terminate-record coverage"
    socket="cctrl-terminate-$$-$RANDOM"
    root="$TMPDIR/terminate-records"; bin="$root/bin"; meta="$root/meta"; data="$root/data"
    rm -rf "$root"; mkdir -p "$bin" "$meta" "$data"
    printf '#!/usr/bin/env bash\n[[ "${1:-}" == kill-session && -n "${CCTRL_TEST_FAIL_KILL:-}" ]] && exit 1\nexec %q -L %q "$@"\n' "$real_tmux" "$socket" > "$bin/tmux"
    chmod +x "$bin/tmux"
    # shellcheck disable=SC2329 # invoked by the EXIT trap
    cleanup_terminate() { "$real_tmux" -L "$socket" kill-server 2>/dev/null || true; _test_tmux_socket_rm "$socket"; }
    trap cleanup_terminate EXIT
    export CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id"

    record_for() { # name task-id [pane_id pane_pid]
        # shellcheck disable=SC2016 # positional arguments belong to the sourced shell
        cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "$2" ""' "$1" "$2"
        local file; file="$(CCTRL_SESSION_METADATA_DIR="$meta" cctrl_source_eval '_task_record_file claude "$(_cctrl_host_id)" "$1"' "$2")"
        if [[ -n "${3:-}" ]]; then
            jq --arg p "$3" --arg pid "$4" '.pane_id=$p | .pane_pid=$pid' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
        fi
        printf '%s' "$file"
    }
    anchor_of() { "$real_tmux" -L "$socket" list-panes -s -t "=$1" -F '#{pane_id} #{pane_pid}' | head -1; }
    state_of() { jq -r '.lifecycle_state' "$1"; }

    local name anchor f_kill f_other f_keep f_close f_stop f_gone
    for name in s-kill s-keep s-close s-stop s-live s-fail s-grace s-noanchor; do
        "$real_tmux" -L "$socket" new-session -d -s "$name" 'sleep 120'
    done
    anchor="$(anchor_of s-kill)"; f_kill="$(record_for s-kill id-kill $anchor)"
    f_other="$(record_for s-kill id-elsewhere %999 1)"
    anchor="$(anchor_of s-keep)"; f_keep="$(record_for s-keep id-keep $anchor)"
    anchor="$(anchor_of s-close)"; f_close="$(record_for s-close id-close $anchor)"
    anchor="$(anchor_of s-stop)"; f_stop="$(record_for s-stop id-stop $anchor)"
    f_gone="$(record_for s-gone id-gone %77 7)"

    PATH="$bin:$PATH" "$ROOT/cctrl" session kill s-kill >/dev/null || fail "session kill failed"
    [[ "$(state_of "$f_kill")" == closed ]] || fail "kill did not record the anchored task closed: $(jq -c . "$f_kill")"
    jq -e '.control_owner=="unknown" and .execution_runtime=="unknown" and
           any(.ownership_evidence[]?; .source=="cctrl-terminate")' "$f_kill" >/dev/null \
        || fail "kill did not record authoritative cctrl-terminate evidence: $(jq -c . "$f_kill")"
    [[ "$(state_of "$f_other")" == active ]] || fail "kill closed a record anchored to a different pane"

    PATH="$bin:$PATH" "$ROOT/cctrl" session kill s-keep --keep-restorable >/dev/null || fail "kill --keep-restorable failed"
    "$real_tmux" -L "$socket" has-session -t '=s-keep' 2>/dev/null && fail "kill --keep-restorable did not kill"
    [[ "$(state_of "$f_keep")" == active ]] || fail "kill --keep-restorable recorded the task closed"

    PATH="$bin:$PATH" "$ROOT/cctrl" session close s-close >/dev/null || fail "session close failed"
    [[ "$(state_of "$f_close")" == closed ]] || fail "close did not record the anchored task closed"

    # A kill that fails records nothing: the conversation is still running.
    local f_fail f_grace i
    anchor="$(anchor_of s-fail)"; f_fail="$(record_for s-fail id-fail $anchor)"
    rc=0; CCTRL_TEST_FAIL_KILL=1 PATH="$bin:$PATH" "$ROOT/cctrl" session kill s-fail >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "a failed kill reported success"
    [[ "$(state_of "$f_fail")" == active ]] || fail "a failed kill recorded the task closed"
    rc=0; CCTRL_TEST_FAIL_KILL=1 PATH="$bin:$PATH" "$ROOT/cctrl" session close s-fail >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 && "$(state_of "$f_fail")" == active ]] || fail "a failed close recorded the task closed (rc=$rc)"

    # A delayed close records the end only after the session is actually gone.
    anchor="$(anchor_of s-grace)"; f_grace="$(record_for s-grace id-grace $anchor)"
    PATH="$bin:$PATH" "$ROOT/cctrl" session close s-grace --in 2 >/dev/null || fail "delayed close failed"
    [[ "$(state_of "$f_grace")" == active ]] || fail "a delayed close recorded closed before the kill ran"
    for i in $(seq 1 20); do [[ "$(state_of "$f_grace")" == closed ]] && break; sleep 0.5; done
    ! "$real_tmux" -L "$socket" has-session -t '=s-grace' 2>/dev/null || fail "delayed close did not kill the session"
    [[ "$(state_of "$f_grace")" == closed ]] || fail "a delayed close never recorded the end after the kill"

    # A session closing itself: the pane (and anything it started) dies with
    # the kill, so the end must be recorded by the tmux-server job.
    local f_self
    "$real_tmux" -L "$socket" new-session -d -s s-self "sleep 1; PATH=$(printf '%q' "$bin:$PATH") CCTRL_SESSION_METADATA_DIR=$(printf '%q' "$meta") CCTRL_DATA_DIR=$(printf '%q' "$data") CCTRL_HOST_ID_FILE=$(printf '%q' "$data/host-id") $(printf '%q' "$ROOT/cctrl") session close s-self --in 1 >/dev/null 2>&1; sleep 60"
    anchor="$(anchor_of s-self)"; f_self="$(record_for s-self id-self $anchor)"
    for i in $(seq 1 30); do [[ "$(state_of "$f_self")" == closed ]] && break; sleep 0.5; done
    ! "$real_tmux" -L "$socket" has-session -t '=s-self' 2>/dev/null || fail "self-close did not kill the session"
    [[ "$(state_of "$f_self")" == closed ]] || fail "a self-closing session's end was not recorded after its pane died"

    # A session whose records carry no pane anchor gets a hint instead of silence.
    record_for s-noanchor id-noanchor >/dev/null
    out="$(PATH="$bin:$PATH" "$ROOT/cctrl" session kill s-noanchor 2>&1)" || fail "kill of an unanchored session failed"
    assert_contains "$out" "session mark-closed s-noanchor --apply"

    rows="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    exec_id="$(jq -r '.[] | select(.name=="s-stop") | .execution_id' <<< "$rows")"
    PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact s-stop --execution-id "$exec_id" --json >/dev/null \
        || fail "stop-exact failed"
    [[ "$(state_of "$f_stop")" == closed ]] || fail "stop-exact did not record the anchored task closed"

    # Backfill: a name with no live session. Dry run changes nothing; --apply
    # closes; a live name is refused.
    out="$(PATH="$bin:$PATH" "$ROOT/cctrl" session mark-closed s-gone --json)" || fail "mark-closed dry run failed: $out"
    jq -e '.apply==false and ([.records[] | select(.provider_task_id=="id-gone" and .action=="would-close")] | length)==1' <<< "$out" >/dev/null \
        || fail "mark-closed dry run did not list the record: $out"
    [[ "$(state_of "$f_gone")" == active ]] || fail "mark-closed dry run wrote the registry"
    PATH="$bin:$PATH" "$ROOT/cctrl" session mark-closed s-gone --apply >/dev/null || fail "mark-closed --apply failed"
    [[ "$(state_of "$f_gone")" == closed ]] || fail "mark-closed --apply did not close the record"
    out="$(PATH="$bin:$PATH" "$ROOT/cctrl" session mark-closed s-gone --json)"
    jq -e '.records==[]' <<< "$out" >/dev/null || fail "mark-closed is not idempotent: $out"
    record_for s-live id-live >/dev/null
    rc=0; PATH="$bin:$PATH" "$ROOT/cctrl" session mark-closed s-live --apply >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 ]] || fail "mark-closed on a live session did not refuse with 75 (rc=$rc)"

    # A closed record no longer claims its tmux name: reusing the name is not
    # an ownership conflict in the task catalogue.
    "$real_tmux" -L "$socket" new-session -d -s s-kill 'sleep 120'
    out="$(PATH="$bin:$PATH" "$ROOT/cctrl" task ls --json 2>/dev/null || true)"
    jq -e '[.rows[] | select(.provider_task_id=="id-kill")][0] | .control_owner!="conflict" and .lifecycle_state=="closed"' <<< "$out" >/dev/null \
        || fail "a closed record still conflicts with a reused tmux name: $(jq -c '[.rows[] | select(.provider_task_id=="id-kill")]' <<< "$out")"
    echo "ok: kill, close, and stop-exact record closed; mark-closed backfills; ended tasks release their tmux name"
)

test_session_close_reaps_pane_processes() (
    # Plan 074: tmux kill-session only hangs up the pty. The real wrapper then
    # TERMs the agent; an agent that ignores SIGTERM used to keep the wrapper
    # waiting forever and both survived as orphans. Private tmux socket, the
    # real lib/session-wrapper.sh, and a fake agent that ignores TERM and HUP.
    local real_tmux socket root bin agents out rc name pids p i
    real_tmux="$(command -v tmux)"
    [[ -x "$real_tmux" ]] || fail "tmux is required for pane reaping coverage"
    socket="cctrl-reap-$$-$RANDOM"
    root="$TMPDIR/reap"; bin="$root/bin"; agents="$root/agents"
    rm -rf "$root"; mkdir -p "$bin" "$agents" "$root/meta" "$root/data"
    printf '#!/usr/bin/env bash\nexec %q -L %q "$@"\n' "$real_tmux" "$socket" > "$bin/tmux"
    # Stays a bash process running this script (not an exec'd sleep), so its
    # argv names the test root and cleanup can always find it.
    printf '#!/usr/bin/env bash\ntrap "" TERM HUP\nwhile :; do sleep 1; done\n' > "$agents/claude"
    # Same shape, so a Codex-flavored pane exercises the identical reaper
    # path (plan 087): the reap kills by snapshot pid, independent of which
    # agent the wrapper launched.
    cp "$agents/claude" "$agents/codex"
    chmod +x "$bin/tmux" "$agents/claude" "$agents/codex"
    # shellcheck disable=SC2329 # invoked by the EXIT trap
    cleanup_reap() {
        "$real_tmux" -L "$socket" kill-server 2>/dev/null || true
        _test_tmux_socket_rm "$socket"
        pkill -KILL -f "$root" 2>/dev/null || true
    }
    trap cleanup_reap EXIT
    export CCTRL_SESSION_METADATA_DIR="$root/meta" CCTRL_DATA_DIR="$root/data" CCTRL_HOST_ID_FILE="$root/data/host-id"

    launch() { # name wrapper-grace [agent]
        local agent="${3:-claude}" agent_args=(--probe "$root")
        [[ "$agent" == "codex" ]] && agent_args=(--probe "$root" --cctrl-initial)
        "$real_tmux" -L "$socket" new-session -d -s "$1" \
            "CCTRL_WRAPPER_TERM_GRACE=$2 PATH=$(printf '%q' "$agents:$PATH") bash $(printf '%q' "$ROOT/lib/session-wrapper.sh") $agent $(printf '%q' "$root/marker-$1") $(printf '%q ' "${agent_args[@]}")"
        for i in $(seq 1 30); do
            pids="$(pane_tree "$1")"
            [[ "$(wc -w <<< "$pids")" -ge 2 ]] && return 0
            sleep 0.1
        done
        fail "$1 did not start the wrapper and agent: $pids"
    }
    pane_tree() { # the pane leader and all its descendants, except transient sleeps
        local leader todo p kids all=""
        leader="$("$real_tmux" -L "$socket" list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null)" || return 0
        todo="$leader"
        while [[ -n "${todo// /}" ]]; do
            p="${todo%% *}"; todo="${todo#"$p"}"; todo="${todo# }"
            [[ -n "$p" ]] || continue
            [[ "$(ps -o command= -p "$p" 2>/dev/null)" == "sleep 1" ]] || all+="$p "
            kids="$(pgrep -P "$p" | tr '\n' ' ')"
            todo="$todo $kids"
        done
        printf '%s' "${all% }"
    }
    assert_gone() { # label pids timeout-tenths
        local left
        for i in $(seq 1 "$3"); do
            left=""
            for p in $2; do kill -0 "$p" 2>/dev/null && left+=" $p"; done
            [[ -z "$left" ]] && return 0
            sleep 0.1
        done
        left="${left# }"
        fail "$1 left pane processes running: $left ($(ps -o pid=,command= -p "${left// /,}" 2>/dev/null | tr '\n' ';'))"
    }

    # 1. The wrapper alone: a plain tmux kill-session no longer strands it.
    launch w-plain 1; pids="$(pane_tree w-plain)"
    "$real_tmux" -L "$socket" kill-session -t '=w-plain'
    assert_gone "plain tmux kill-session" "$pids" 40

    # Plan 076: Codex used to run synchronously in the wrapper's foreground,
    # so the SIGHUP trap only fired once Codex exited on its own — the
    # escalation above never applied to it. Same bare kill-session, codex
    # agent instead of claude's default.
    launch w-plain-codex 1 codex; pids="$(pane_tree w-plain-codex)"
    "$real_tmux" -L "$socket" kill-session -t '=w-plain-codex'
    assert_gone "plain tmux kill-session (codex)" "$pids" 40

    # Plan 076: respawn-pane -k hangs up the pane the same way kill-session
    # does, without tearing down the session — a second path onto the same
    # trap.
    launch w-respawn-codex 1 codex; pids="$(pane_tree w-respawn-codex)"
    "$real_tmux" -L "$socket" respawn-pane -k -t '=w-respawn-codex:'
    assert_gone "respawn-pane -k (codex)" "$pids" 40
    "$real_tmux" -L "$socket" kill-session -t '=w-respawn-codex:' 2>/dev/null || true

    # 2-5. cctrl paths, with the wrapper's own escalation pushed out of reach
    #      so cctrl's reaper is what must end them.
    for name in r-kill r-close r-now r-stop r-grace; do launch "$name" 600; done
    pids="$(pane_tree r-kill)"
    out="$(CCTRL_CLOSE_REAP_GRACE=1 PATH="$bin:$PATH" "$ROOT/cctrl" session kill r-kill 2>&1)" || fail "kill failed: $out"
    assert_gone "session kill" "$pids" 10
    assert_contains "$out" "ignored SIGTERM and were killed"

    pids="$(pane_tree r-close)"
    CCTRL_CLOSE_REAP_GRACE=1 PATH="$bin:$PATH" "$ROOT/cctrl" session close r-close --force >/dev/null 2>&1 || fail "close failed"
    assert_gone "session close" "$pids" 10
    pids="$(pane_tree r-now)"
    CCTRL_CLOSE_REAP_GRACE=1 PATH="$bin:$PATH" "$ROOT/cctrl" session close r-now --now --force >/dev/null 2>&1 || fail "close --now failed"
    assert_gone "session close --now" "$pids" 10

    pids="$(pane_tree r-stop)"
    local exec_id
    exec_id="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json | jq -r '.[] | select(.name=="r-stop") | .execution_id')"
    CCTRL_CLOSE_REAP_GRACE=1 PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact r-stop --execution-id "$exec_id" --json >/dev/null 2>&1 \
        || fail "stop-exact failed"
    assert_gone "session stop-exact" "$pids" 10

    # Delayed close: the tmux-server job kills, then reaps.
    pids="$(pane_tree r-grace)"
    CCTRL_CLOSE_JOB_LOG="$root/close-job.log" CCTRL_CLOSE_REAP_GRACE=1 PATH="$bin:$PATH" "$ROOT/cctrl" session close r-grace --in 1 --force >/dev/null 2>&1 || fail "delayed close failed"
    # The last session: its kill ends the tmux server, which must not take the
    # record/reap step down with it.
    assert_gone "delayed session close" "$pids" 150
    # A Codex-flavored pane (not just claude) through `session close`: the
    # reaper kills by pid/start-time snapshot, independent of which agent the
    # wrapper launched.
    launch r-codex 600 codex; pids="$(pane_tree r-codex)"
    CCTRL_CLOSE_REAP_GRACE=1 PATH="$bin:$PATH" "$ROOT/cctrl" session close r-codex --force >/dev/null 2>&1 || fail "codex pane close failed"
    assert_gone "session close of a codex pane" "$pids" 10

    # Safety property: a pid whose start time no longer matches the snapshot
    # (the pid was reused) is never signalled.
    local victim good_start
    bash -c 'exec sleep 30' & victim=$!
    sleep 0.2
    good_start="$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$victim" | awk '{$1=$1; gsub(/ /, "_"); print}')"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_CLOSE_REAP_GRACE=0 cctrl_source_eval '_session_reap_processes "$1" reuse-test' "$victim@Mon_Jan__1_00:00:00_2001" 2>/dev/null
    kill -0 "$victim" 2>/dev/null || fail "the reaper signalled a pid whose start time did not match"
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    CCTRL_CLOSE_REAP_GRACE=0 cctrl_source_eval '_session_reap_processes "$1" reuse-test' "$victim@$good_start" 2>/dev/null
    sleep 0.3
    ! kill -0 "$victim" 2>/dev/null || { kill -KILL "$victim" 2>/dev/null; fail "the reaper did not stop a matching pid"; }

    # Survivors report: nothing can actually survive a real SIGKILL, so this
    # simulates it with a stubbed `ps` that always reports the pid alive
    # (matching pid/stat/lstart), regardless of reality — confirming the
    # reaper's own accounting (not the OS's) drives the survivor message and
    # exit code. Uses a real, self-spawned (and actually-killed) pid rather
    # than a hardcoded number, so there's no chance of the stub's lie ever
    # pointing at an unrelated live process.
    local survivor_bin="$root/survivor-ps" survivor_pid survivor_start="Mon_Jan__1_00:00:00_2001"
    bash -c 'exec sleep 30' & survivor_pid=$!
    mkdir -p "$survivor_bin"
    cat > "$survivor_bin/ps" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == "-axo" ]]; then
    printf '%s R %s\n' "$survivor_pid" "$survivor_start"
else
    exec /bin/ps "\$@"
fi
EOF
    chmod +x "$survivor_bin/ps"
    local survivor_out survivor_rc=0
    # shellcheck disable=SC2016 # positional argument belongs to the sourced shell
    survivor_out="$(CCTRL_CLOSE_REAP_GRACE=0 PATH="$survivor_bin:$PATH" cctrl_source_eval '_session_reap_processes "$1" survivor-test' "$survivor_pid@$survivor_start" 2>&1)" || survivor_rc=$?
    [[ "$survivor_rc" -eq 1 ]] || fail "a process that survives SIGKILL should report failure, got rc=$survivor_rc: $survivor_out"
    assert_contains "$survivor_out" "survivor-test: 1 pane process(es) survived SIGKILL: $survivor_pid"
    kill -KILL "$survivor_pid" 2>/dev/null || true

    # A failed process snapshot never blocks the kill itself.
    local brokebin="$root/brokepy"
    mkdir -p "$brokebin"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$brokebin/python3"; chmod +x "$brokebin/python3"
    launch r-snapfail 1; pids="$(pane_tree r-snapfail)"
    out="$(PATH="$brokebin:$bin:$PATH" "$ROOT/cctrl" session kill r-snapfail 2>&1)" || fail "kill aborted when the process snapshot failed: $out"
    ! "$real_tmux" -L "$socket" has-session -t '=r-snapfail' 2>/dev/null || fail "a failed snapshot left the session alive"
    assert_contains "$out" "Could not record r-snapfail's pane processes"
    assert_gone "kill with a failed snapshot (wrapper escalation)" "$pids" 40
    echo "ok: kill, close, close --now, stop-exact, and delayed close leave no pane processes behind"
)

test_session_stop_exact_identity() (
    # Every tmux command is forced through a private socket. This exercises the
    # real tmux identity/command-queue semantics without touching live sessions.
    local real_tmux socket bin out rows old_id fresh_id server_id rc=0
    local concurrent_dir concurrent_file pid n
    local -a concurrent_pids=()
    assert_stop_exact_error() {
        local expected_rc="$1" expected_status="$2" description="$3" case_out case_rc=0
        shift 3
        case_out="$(PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact "$@" --json)" || case_rc=$?
        if [[ "$case_rc" -ne "$expected_rc" ]] \
            || ! jq -e --arg status "$expected_status" '.ok==false and .status==$status' <<< "$case_out" >/dev/null; then
            fail "$description did not fail closed: rc=$case_rc out=$case_out"
        fi
    }
    real_tmux="$(command -v tmux)"
    [[ -x "$real_tmux" ]] || fail "tmux is required for exact-stop integration coverage"
    socket="cctrl-exact-stop-$$-$RANDOM"
    bin="$TMPDIR/exact-stop-bin"
    mkdir -p "$bin"
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
real_tmux="${CCTRL_TEST_REAL_TMUX:?}"
socket="${CCTRL_TEST_TMUX_SOCKET:?}"

# Return the inspected execution, then replace it before cctrl reaches its
# guarded effect command. "session" models same-server name reuse; "server"
# models a full tmux restart that reuses both the name and native $N id.
if [[ -n "${CCTRL_TEST_REPLACE_MODE:-}" \
      && ( "${1:-}" == "display-message" || ( "${1:-}" == "-u" && "${2:-}" == "display-message" ) ) \
      && "$*" == *session_id* && "$*" == *@cctrl_server_instance_id* ]]; then
    observed="$("$real_tmux" -L "$socket" "$@")"
    name="${CCTRL_TEST_REPLACE_NAME:?}"
    if [[ "$CCTRL_TEST_REPLACE_MODE" == "server" ]]; then
        "$real_tmux" -L "$socket" kill-server
    else
        "$real_tmux" -L "$socket" kill-session -t "=$name"
    fi
    "$real_tmux" -L "$socket" new-session -d -s "$name" 'sleep 120'
    if [[ "$CCTRL_TEST_REPLACE_MODE" == "server" && -n "${CCTRL_TEST_RESTORE_SERVER_ID:-}" ]]; then
        "$real_tmux" -L "$socket" set-option -s @cctrl_server_instance_id \
            "$CCTRL_TEST_RESTORE_SERVER_ID"
    fi
    printf '%s\n' "$observed"
    exit 0
fi

exec "$real_tmux" -L "$socket" "$@"
SH
    chmod +x "$bin/tmux"
    export CCTRL_TEST_REAL_TMUX="$real_tmux" CCTRL_TEST_TMUX_SOCKET="$socket"
    # shellcheck disable=SC2329 # invoked by the EXIT trap
    cleanup_exact_stop() { "$real_tmux" -L "$socket" kill-server 2>/dev/null || true; _test_tmux_socket_rm "$socket"; }
    trap cleanup_exact_stop EXIT

    "$real_tmux" -L "$socket" new-session -d -s reused 'sleep 120'
    "$real_tmux" -L "$socket" new-session -d -s bystander 'sleep 120'

    # Concurrent first-time listers must converge on the one value installed
    # by tmux's serialized command queue; no caller may mint a competing ID.
    concurrent_dir="$TMPDIR/exact-stop-concurrent"
    mkdir -p "$concurrent_dir"
    for n in 1 2 3 4; do
        PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json >"$concurrent_dir/$n.json" &
        concurrent_pids+=("$!")
    done
    for pid in "${concurrent_pids[@]}"; do wait "$pid"; done
    server_id="$("$real_tmux" -L "$socket" show-options -sqv @cctrl_server_instance_id)"
    [[ "$server_id" =~ ^[0-9a-f]{32}$ ]] \
        || fail "concurrent listing did not install a valid server identity: $server_id"
    for concurrent_file in "$concurrent_dir"/*.json; do
        jq -e --arg server_id "$server_id" \
            'length == 2 and all(.[].execution_id; split(":") as $p | ($p | length) == 5 and $p[0] == "tmux-v1" and $p[1] == $server_id and ($p[2] | test("^[0-9]+$")) and ($p[3] | test("^[0-9]+$")) and ($p[4] | test("^\\$[0-9]+$")))' \
            "$concurrent_file" >/dev/null \
            || fail "concurrent listing did not converge on $server_id: $(cat "$concurrent_file")"
    done

    rows="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    old_id="$(jq -r '.[] | select(.name=="reused") | .execution_id' <<< "$rows")"
    [[ "$old_id" =~ ^tmux-v1:[0-9a-f]{32}:[0-9]+:[0-9]+:\$[0-9]+$ ]] \
        || fail "listing did not expose a valid execution_id: $old_id"
    jq -e '.[] | select(.name=="reused") | .session_id == null' <<< "$rows" >/dev/null \
        || fail "provider session_id was repurposed as execution identity"

    # A replacement with the same name in the same server receives a new $N.
    "$real_tmux" -L "$socket" kill-session -t '=reused'
    "$real_tmux" -L "$socket" new-session -d -s reused 'sleep 120'
    rc=0
    out="$(PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact reused --execution-id "$old_id" --json)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "stale same-server identity returned $rc: $out"
    jq -e '.ok==false and .status=="stale-identity"' <<< "$out" >/dev/null \
        || fail "stale same-server identity returned the wrong contract: $out"
    "$real_tmux" -L "$socket" has-session -t '=reused' \
        || fail "stale identity stopped the same-name replacement"

    rows="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    fresh_id="$(jq -r '.[] | select(.name=="reused") | .execution_id' <<< "$rows")"

    # Missing, malformed, unsupported, and name-mismatched identities fail
    # closed. Neither the target nor an unrelated session is touched.
    assert_stop_exact_error 64 missing-name "missing name" --execution-id "$fresh_id"
    assert_stop_exact_error 64 missing-identity "missing identity" reused
    assert_stop_exact_error 64 missing-identity "valueless identity" reused --execution-id
    assert_stop_exact_error 64 malformed-identity "malformed identity" reused --execution-id nonsense
    assert_stop_exact_error 64 malformed-identity "malformed tmux identity" reused --execution-id tmux-v1:bad
    assert_stop_exact_error 64 unsupported-identity "unsupported identity" reused --execution-id tmux-v2:future
    assert_stop_exact_error 64 invalid-input "unknown flag" reused --bogus --execution-id "$fresh_id"
    assert_stop_exact_error 64 invalid-input "multiple names" reused bystander --execution-id "$fresh_id"
    assert_stop_exact_error 75 mismatched-identity "mismatched identity" bystander --execution-id "$fresh_id"

    rc=0
    out="$(cctrl_source_eval '_session_require_tmux(){ return 1; }; _session_stop_exact reused --execution-id "$1" --json' "$fresh_id")" || rc=$?
    if [[ "$rc" -ne 1 ]] || ! jq -e '.ok==false and .status=="tmux-unavailable"' <<< "$out" >/dev/null; then
        fail "tmux-unavailable error did not preserve the JSON contract: rc=$rc out=$out"
    fi
    "$real_tmux" -L "$socket" has-session -t '=reused' || fail "invalid identity stopped its target"
    "$real_tmux" -L "$socket" has-session -t '=bystander' || fail "invalid identity stopped a bystander"

    # Force same-name replacement after inspection but before termination.
    # The immutable $N target makes the effect-boundary command fail stale.
    rc=0
    out="$(CCTRL_TEST_REPLACE_MODE=session CCTRL_TEST_REPLACE_NAME=reused \
        PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact reused --execution-id "$fresh_id" --json)" || rc=$?
    if [[ "$rc" -ne 69 ]] || ! jq -e '.status=="stale-identity"' <<< "$out" >/dev/null; then
        fail "inspection/effect name-reuse race did not fail stale: rc=$rc out=$out"
    fi
    "$real_tmux" -L "$socket" has-session -t '=reused' \
        || fail "inspection/effect race stopped the replacement"

    # A server restart can reuse $0 and restore the old valid-looking random
    # option. Immutable server PID/start fields still reject the replacement,
    # even when it appears after inspection.
    rows="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    fresh_id="$(jq -r '.[] | select(.name=="reused") | .execution_id' <<< "$rows")"
    server_id="${fresh_id#tmux-v1:}"
    server_id="${server_id%%:*}"
    rc=0
    out="$(CCTRL_TEST_REPLACE_MODE=server CCTRL_TEST_REPLACE_NAME=reused CCTRL_TEST_RESTORE_SERVER_ID="$server_id" \
        PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact reused --execution-id "$fresh_id" --json)" || rc=$?
    if [[ "$rc" -ne 69 ]] || ! jq -e '.status=="stale-identity"' <<< "$out" >/dev/null; then
        fail "tmux restart race did not fail stale: rc=$rc out=$out"
    fi
    "$real_tmux" -L "$socket" has-session -t '=reused' \
        || fail "stale pre-restart identity stopped the replacement server's session"

    # A malformed pre-existing server annotation must never be upgraded into
    # a claimed execution identity. The session remains visible but unstoppably
    # fail-closed until a valid incarnation can be established.
    "$real_tmux" -L "$socket" set-option -s @cctrl_server_instance_id invalid
    rows="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    jq -e '.[] | select(.name=="reused") | .execution_id == null' <<< "$rows" >/dev/null \
        || fail "invalid server identity did not make execution_id null: $rows"
    "$real_tmux" -L "$socket" has-session -t '=reused' \
        || fail "fail-closed listing changed the running session"
    "$real_tmux" -L "$socket" set-option -su @cctrl_server_instance_id

    # A fresh identity stops only its intended execution.
    "$real_tmux" -L "$socket" new-session -d -s survivor 'sleep 120'
    rows="$(PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    fresh_id="$(jq -r '.[] | select(.name=="reused") | .execution_id' <<< "$rows")"
    out="$(PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact reused --execution-id "$fresh_id" --json)"
    jq -e '.ok==true and .status=="stopped"' <<< "$out" >/dev/null \
        || fail "correct identity did not stop its execution: $out"
    ! "$real_tmux" -L "$socket" has-session -t '=reused' 2>/dev/null \
        || fail "correct identity left its execution alive"
    "$real_tmux" -L "$socket" has-session -t '=survivor' \
        || fail "correct identity stopped an unrelated session"

    # C locale must preserve UTF-8 names and a delimiter in the opaque name.
    # The fixed identity header remains parseable and the exact stop uses the
    # same name that listing returned.
    local unicode_name='rü|pipe|' unicode_id
    "$real_tmux" -L "$socket" new-session -d -s "$unicode_name" 'sleep 120'
    rows="$(LC_ALL=C PATH="$bin:$PATH" "$ROOT/cctrl" session ls --json)"
    unicode_id="$(jq -r --arg name "$unicode_name" '.[] | select(.name==$name) | .execution_id' <<< "$rows")"
    [[ "$unicode_id" =~ ^tmux-v1:[0-9a-f]{32}:[0-9]+:[0-9]+:\$[0-9]+$ ]] \
        || fail "C-locale listing lost UTF-8/delimited session identity: $rows"
    out="$(LC_ALL=C PATH="$bin:$PATH" "$ROOT/cctrl" session stop-exact "$unicode_name" --execution-id "$unicode_id" --json)"
    jq -e '.ok==true and .status=="stopped"' <<< "$out" >/dev/null \
        || fail "C-locale exact stop rejected listed UTF-8/delimited session: $out"
    ! "$real_tmux" -L "$socket" has-session -t "=$unicode_name" 2>/dev/null \
        || fail "C-locale exact stop left the named execution alive"

    # Preserve the existing name-based manual command for CLI compatibility.
    "$real_tmux" -L "$socket" new-session -d -s legacy-kill 'sleep 120'
    PATH="$bin:$PATH" "$ROOT/cctrl" session kill legacy-kill >/dev/null
    ! "$real_tmux" -L "$socket" has-session -t '=legacy-kill' 2>/dev/null \
        || fail "legacy session kill no longer works"

    echo "ok: exact stop binds server+session identity and fails closed across reuse/restart"
)

# --- planned session attest -------------------------------------------------

test_session_attest_live_tmux_process_matches() {
    # The attestation must prove the metadata record still maps to a live tmux
    # pane whose process is the recorded Codex owner, rather than trusting the
    # record merely because it exists.
    local bin="$TMPDIR/attest-live-bin" meta="$TMPDIR/attest-live-meta"
    mkdir -p "$bin" "$meta"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    cat > "$meta/TMUX--attest-live.json" <<'JSON'
{"name":"TMUX--attest-live","agent":"codex","control_surface":"tmux","tmux_session":"TMUX--attest-live","pane_id":"%42","pane_pid":"12345","wrapper_pid":"12345","agent_pid":"12345","created_at":"2026-08-25T12:00:00Z","cctrl_managed":true}
JSON

    local out rc=0
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_HAS_SESSION="TMUX--attest-live" TMUX_FAKE_PANE_ID="%42" TMUX_FAKE_PANE_PID=12345 \
        "$ROOT/cctrl" session attest TMUX--attest-live --json)" || rc=$?
    [[ $rc -eq 0 ]] || fail "live session attest exited $rc: $out"
    assert_contains "$out" '"verified": true'
    assert_contains "$out" '"control_surface": "tmux"'
    assert_contains "$out" '"tmux_session": "TMUX--attest-live"'
    assert_contains "$out" '"pane_id": "%42"'
    assert_contains "$out" '"pane_pid": 12345'
    assert_contains "$out" '"process_match": true'
    echo "ok: session attest verifies matching live tmux pane process"
}

test_session_attest_direct_metadata() {
    # A cctrl record that deliberately has no tmux owner is still a conclusive
    # result: it is a direct session, not an unverified tmux session.
    local meta="$TMPDIR/attest-direct-meta"
    mkdir -p "$meta"
    cat > "$meta/direct-attest.json" <<'JSON'
{"name":"direct-attest","agent":"codex","control_surface":"direct","created_at":"2026-08-25T12:00:00Z","cctrl_managed":true}
JSON

    local out rc=0
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" session attest direct-attest --json)" || rc=$?
    [[ $rc -eq 0 ]] || fail "direct session attest exited $rc: $out"
    assert_contains "$out" '"verified": true'
    assert_contains "$out" '"control_surface": "direct"'
    assert_contains "$out" '"tmux_session": null'
    assert_contains "$out" '"process_match": null'
    echo "ok: session attest conclusively reports direct metadata"
}

test_session_attest_stale_tmux_session_missing() {
    # A record for a vanished tmux session must fail closed, while preserving
    # the declared control surface so callers can explain the failure.
    local bin="$TMPDIR/attest-stale-bin" meta="$TMPDIR/attest-stale-meta"
    mkdir -p "$bin" "$meta"
    make_fake_tmux "$bin/tmux"
    cat > "$meta/TMUX--attest-stale.json" <<'JSON'
{"name":"TMUX--attest-stale","agent":"codex","control_surface":"tmux","tmux_session":"TMUX--attest-stale","pane_id":"%7","pane_pid":"7777","wrapper_pid":"7777","agent_pid":"7777","created_at":"2026-08-25T12:00:00Z","cctrl_managed":true}
JSON

    local out rc=0
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_HAS_SESSION="" "$ROOT/cctrl" session attest TMUX--attest-stale --json)" || rc=$?
    [[ $rc -eq 0 ]] || fail "stale session attest exited $rc: $out"
    assert_contains "$out" '"verified": false'
    assert_contains "$out" '"control_surface": "tmux"'
    assert_contains "$out" '"tmux_session": "TMUX--attest-stale"'
    assert_contains "$out" '"reason": "tmux-session-missing"'
    echo "ok: session attest fails closed for missing tmux session"
}

test_session_attest_malformed_metadata_fails_human_mode() {
    local meta="$TMPDIR/attest-malformed-meta"
    mkdir -p "$meta"
    printf 'not json {{{\n' > "$meta/TMUX--attest-malformed.json"

    local out rc=0
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" \
        "$ROOT/cctrl" session attest TMUX--attest-malformed 2>&1)" || rc=$?
    [[ $rc -ne 0 ]] || fail "malformed human attestation unexpectedly succeeded: $out"
    assert_contains "$out" "unverified: metadata-invalid"
    echo "ok: session attest reports malformed metadata and fails in human mode"
}

test_session_runtime_mcp_attests_fixed_session() {
    # The task-facing MCP server pins one session at startup and exposes only
    # the read-only runtime_context tool, never a caller-selected tmux target.
    local bin="$TMPDIR/runtime-mcp-bin" meta="$TMPDIR/runtime-mcp-meta"
    mkdir -p "$bin" "$meta"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    cat > "$meta/TMUX--runtime-mcp.json" <<'JSON'
{"name":"TMUX--runtime-mcp","agent":"codex","control_surface":"tmux","tmux_session":"TMUX--runtime-mcp","pane_id":"%9","pane_pid":"12345","wrapper_pid":"12345","created_at":"2026-08-25T12:00:00Z","cctrl_managed":true}
JSON

    local request out
    request='{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"runtime_context","arguments":{}}}'
    out="$(printf '%s\n' "$request" | PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_HAS_SESSION="TMUX--runtime-mcp" TMUX_FAKE_PANE_ID="%9" TMUX_FAKE_PANE_PID=12345 \
        "$ROOT/cctrl" session mcp --session TMUX--runtime-mcp)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.verified == true and .result.structuredContent.data.session == "TMUX--runtime-mcp"' >/dev/null \
        || fail "runtime MCP did not return a verified fixed-session attestation"
    echo "ok: runtime MCP attests its fixed session"
}

test_session_close_named_immediate() {
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/close-named.log"
    : > "$log"

    # Outside tmux with an explicit name: immediate kill.
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX='' TMUX_FAKE_HAS_SESSION=1 \
        "$ROOT/cctrl" close TMUX--demo)"
    assert_contains "$out" "Closed session: TMUX--demo"
    assert_contains "$(cat "$log")" "kill-session -t =TMUX--demo"
    assert_not_contains "$(cat "$log")" "run-shell"
}

test_session_kill_exact_target_no_prefix_match() {
    # plan 080: tmux's `-t NAME` falls back to prefix matching when no session
    # named exactly NAME exists — `-t TMUX--x` can silently resolve to a live
    # `TMUX--x--2`. Two fake sessions "X" and "X--2" (exactly the shape cctrl
    # creates for a duplicate label): kill X once (must remove only X), then
    # kill the now-gone name "X" again — a second/stale/racing kill — and
    # confirm it refuses instead of prefix-matching and killing X--2.
    make_fake_tmux "$TMPDIR/tmux"
    local state="$TMPDIR/prefix-match-state"
    printf '$1:X\n$2:X--2\n' > "$state"

    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_STATE="$state" "$ROOT/cctrl" session kill X 2>&1)" \
        || fail "first kill of X failed: $out"
    assert_contains "$out" "Killed session: X"
    grep -qx '$2:X--2' "$state" || fail "first kill left an unexpected state: $(cat "$state")"
    ! grep -q ':X$' "$state" || fail "first kill did not remove X: $(cat "$state")"

    # X is already gone. Killing the bare name "X" again must NOT prefix-match
    # and kill "X--2" — it must refuse with no session found.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_STATE="$state" "$ROOT/cctrl" session kill X 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "a second kill of an already-gone session reported success: $out"
    assert_contains "$out" "No session named 'X'"
    grep -qx '$2:X--2' "$state" || fail "second kill of the gone 'X' touched X--2: $(cat "$state")"

    # X--2 is still live and attachable (an exact match still resolves it).
    PATH="$TMPDIR:$PATH" TMUX_FAKE_STATE="$state" tmux has-session -t "=X--2" \
        || fail "X--2 should still be attachable after the second (no-op) kill of X"

    echo "ok: session kill targets tmux exactly, so a stale/repeated kill of a gone name never prefix-matches a live X--2"
}

test_session_close_exact_target_no_prefix_match() {
    # plan 085 (080 re-review): the same prefix-match-collision coverage as
    # test_session_kill_exact_target_no_prefix_match, extended to `session
    # close` — both the immediate (--now) path and the delayed (--in) path.
    make_fake_tmux "$TMPDIR/tmux"
    local state="$TMPDIR/close-prefix-match-state"
    printf '$1:X\n$2:X--2\n' > "$state"

    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_STATE="$state" "$ROOT/cctrl" session close X --now 2>&1)" \
        || fail "immediate close of X failed: $out"
    assert_contains "$out" "Closed session: X"
    grep -qx '$2:X--2' "$state" || fail "immediate close left an unexpected state: $(cat "$state")"
    ! grep -q ':X$' "$state" || fail "immediate close did not remove X: $(cat "$state")"

    # X is already gone. Closing the bare name "X" again must NOT prefix-match
    # and close "X--2" — it must refuse with no session found.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_STATE="$state" "$ROOT/cctrl" session close X --now 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "a second close of an already-gone session reported success: $out"
    assert_contains "$out" "No session named 'X'"
    grep -qx '$2:X--2' "$state" || fail "second close of the gone 'X' touched X--2: $(cat "$state")"

    PATH="$TMPDIR:$PATH" TMUX_FAKE_STATE="$state" tmux has-session -t "=X--2" \
        || fail "X--2 should still be attachable after the second (no-op) close of X"

    # Delayed close (--in): the scheduled kill-session is embedded in a shell
    # string run later by the tmux server (cctrl:~13156), outside the reach of
    # test_tmux_exact_target_lint (it's a nested command string, not a literal
    # `-t "$VAR"` clause) — confirm it carries the resolved immutable tmux
    # session id ($1, from TMUX_FAKE_STATE) rather than a bare, prefix-
    # matchable "X" or even a re-usable "=X" name (plan 087: the id, once
    # resolved, is used for the kill everywhere in `session close`, not just
    # for the record/reap steps).
    printf '$1:X\n$2:X--2\n' > "$state"
    local log="$TMPDIR/close-prefix-match.log"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_STATE="$state" "$ROOT/cctrl" session close X --in 5 2>&1)" \
        || fail "delayed close of X failed: $out"
    assert_contains "$out" "will close in 5s"
    assert_contains "$(cat "$log")" 'kill-session\ -t\ \\\$1'
    grep -qx '$1:X' "$state" || fail "delayed close must not kill before its grace elapses: $(cat "$state")"

    echo "ok: session close targets tmux exactly (immediate and delayed), so a stale/repeated close of a gone name never prefix-matches a live X--2"
}

test_session_close_outside_requires_name() {
    make_fake_tmux "$TMPDIR/tmux"
    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX='' "$ROOT/cctrl" session close 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected close outside tmux without a name to fail"
    assert_contains "$out" "Could not verify that this process is inside a cctrl tmux session"
}

# --- plan 019: session prune -----------------------------------------------

# Write a codex rollout-log fixture under a CODEX_HOME override. session_meta.cwd
# must match the session's tmux pane path (fake tmux reports /tmp/demo) so
# _session_codex_rollout_path correlates it. $3=yes appends a user_message event.
make_codex_rollout() {
    local codex_home="$1" cwd="$2" with_user="$3" dir f
    dir="$codex_home/sessions/2026/06/30"
    mkdir -p "$dir"
    f="$dir/rollout-2026-06-30T10-00-00-fixture-$RANDOM.jsonl"
    {
        printf '{"timestamp":"2026-06-30T10:00:00.000Z","type":"session_meta","payload":{"id":"cx-%s","cwd":"%s"}}\n' "$RANDOM" "$cwd"
        printf '{"timestamp":"2026-06-30T10:00:01.000Z","type":"turn_context","payload":{"cwd":"%s","model":"gpt-5.5"}}\n' "$cwd"
        if [[ "$with_user" == "yes" ]]; then
            printf '{"timestamp":"2026-06-30T10:00:02.000Z","type":"event_msg","payload":{"type":"user_message","message":"hi"}}\n'
        fi
    } > "$f"
    touch "$f"   # recent mtime -> not stale, isolates the never-prompted signal
    printf '%s' "$f"
}

test_session_prune_never_prompted_claude() {
    # A claude session whose transcript EXISTS but has zero user turns is flagged
    # never-prompted. Recent updatedAt keeps it out of the staleness bucket, so
    # the sole reason is never-prompted.
    local bin="$TMPDIR/npc-bin" sdir="$TMPDIR/npc-sess" pdir="$TMPDIR/npc-proj"
    mkdir -p "$bin" "$sdir" "$pdir/p"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then echo "claude"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local now_ms; now_ms=$(( $(date +%s) * 1000 ))
    cat > "$sdir/4242.json" <<JSON
{"pid":4242,"sessionId":"np-uuid","updatedAt":$now_ms}
JSON
    cat > "$pdir/p/np-uuid.jsonl" <<'JSON'
{"type":"summary","summary":"New session"}
JSON

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--np" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session prune --json)"
    assert_contains "$out" '"name": "TMUX--np"'
    assert_contains "$out" '"reason": "never-prompted"'
    assert_not_contains "$out" 'stale'
    echo "ok: claude never-prompted flagged as prune candidate"
}

test_session_prune_fresh_active_not_candidate() {
    # A recently-active claude session with a real user turn is neither stale
    # nor never-prompted -> not a candidate.
    local bin="$TMPDIR/fa-bin" sdir="$TMPDIR/fa-sess" pdir="$TMPDIR/fa-proj"
    mkdir -p "$bin" "$sdir" "$pdir/p"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4343* ]]; then echo "claude"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local now_ms; now_ms=$(( $(date +%s) * 1000 ))
    cat > "$sdir/4343.json" <<JSON
{"pid":4343,"sessionId":"fa-uuid","updatedAt":$now_ms}
JSON
    cat > "$pdir/p/fa-uuid.jsonl" <<'JSON'
{"type":"user","message":{"role":"user","content":"do the thing"}}
{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}
JSON

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--fresh" TMUX_FAKE_PANE_PID=4343 "$ROOT/cctrl" session prune --json)"
    [[ "$out" == "[]" ]] || fail "expected no candidates for a fresh active session; got: $out"
    echo "ok: fresh active session is not a prune candidate"
}

test_session_prune_codex_no_claude_transcript_bug_guard() {
    # BUG-GUARD: a busy codex session (rollout has a user_message) that simply
    # lacks a *Claude* transcript must NOT be flagged never-prompted. Recent
    # rollout mtime keeps it out of the staleness bucket too -> not a candidate.
    local bin="$TMPDIR/bg-bin" ch="$TMPDIR/bg-codex"
    mkdir -p "$bin" "$ch"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4444* ]]; then echo "codex --yolo"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local metadata="$TMPDIR/bg-metadata" rollout thread_id
    mkdir -p "$metadata"
    rollout="$(make_codex_rollout "$ch" "/tmp/demo" yes)"
    thread_id="$(head -1 "$rollout" | jq -r '.payload.id')"
    jq -n --arg id "$thread_id" '{name:"TMUX--busycx",agent:"codex",cwd:"/tmp/demo",conversation_id:$id}' \
        > "$metadata/TMUX--busycx.json"

    local out
    out="$(PATH="$bin:$PATH" CODEX_HOME="$ch" CCTRL_SESSION_METADATA_DIR="$metadata" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/bg-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/bg-nope" \
        TMUX_FAKE_SESSIONS="TMUX--busycx" TMUX_FAKE_PANE_PID=4444 "$ROOT/cctrl" session prune --json)"
    [[ "$out" == "[]" ]] || fail "bug-guard: busy codex session without a Claude transcript must not be flagged; got: $out"
    echo "ok: codex session lacking a Claude transcript is not flagged never-prompted"
}

test_session_prune_codex_never_prompted() {
    # A codex session whose rollout log carries zero user_message events IS
    # flagged never-prompted (resolved via the CODEX_HOME override).
    local bin="$TMPDIR/cnp-bin" ch="$TMPDIR/cnp-codex"
    mkdir -p "$bin" "$ch"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4545* ]]; then echo "codex --yolo"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local metadata="$TMPDIR/cnp-metadata" rollout thread_id
    mkdir -p "$metadata"
    rollout="$(make_codex_rollout "$ch" "/tmp/demo" no)"
    thread_id="$(head -1 "$rollout" | jq -r '.payload.id')"
    jq -n --arg id "$thread_id" '{name:"TMUX--emptycx",agent:"codex",cwd:"/tmp/demo",conversation_id:$id}' \
        > "$metadata/TMUX--emptycx.json"

    local out
    out="$(PATH="$bin:$PATH" CODEX_HOME="$ch" CCTRL_SESSION_METADATA_DIR="$metadata" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/cnp-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/cnp-nope" \
        TMUX_FAKE_SESSIONS="TMUX--emptycx" TMUX_FAKE_PANE_PID=4545 "$ROOT/cctrl" session prune --json)"
    assert_contains "$out" '"name": "TMUX--emptycx"'
    assert_contains "$out" '"reason": "never-prompted"'
    # The same cwd alone cannot authorize pruning an unbound terminal.
    rm "$metadata/TMUX--emptycx.json"
    out="$(PATH="$bin:$PATH" CODEX_HOME="$ch" CCTRL_SESSION_METADATA_DIR="$metadata" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/cnp-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/cnp-nope" \
        TMUX_FAKE_SESSIONS="TMUX--emptycx" TMUX_FAKE_PANE_PID=4545 "$ROOT/cctrl" session prune --json)"
    [[ "$out" == "[]" ]] || fail "unbound same-cwd Codex rollout must not authorize pruning; got: $out"
    echo "ok: exact Codex receipt permits never-prompted classification; unbound cwd stays unknown"
}

test_codex_rename_updates_app_title() {
    # Codex has no --name/custom-title flag, so cctrl rename updates the local
    # Codex app state row identified from the rollout's session_meta id.
    local bin="$TMPDIR/codex-rename-bin" meta="$TMPDIR/codex-rename-meta" codex_home="$TMPDIR/codex-rename-home"
    mkdir -p "$bin" "$meta" "$codex_home/sessions/2026/08/24"
    make_fake_tmux "$bin/tmux"
    cat > "$meta/TMUX--demo.json" <<'JSON'
{"name":"TMUX--demo","cwd":"/tmp/demo","target_kind":"dir","target":"/tmp/demo","display_label":"/tmp/demo","purpose":"old label","initial_prompt":"original prompt","agent":"codex","cctrl_managed":true,"created_at":"2026-08-24T10:00:00Z","conversation_id":null,"transcript_path":null}
JSON
    cat > "$codex_home/sessions/2026/08/24/rollout-2026-08-24T10-00-00-thread-123.jsonl" <<'JSONL'
{"timestamp":"2026-08-24T10:00:00.000Z","type":"session_meta","payload":{"id":"thread-123","cwd":"/tmp/demo"}}
{"timestamp":"2026-08-24T10:00:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"original prompt"}}
JSONL
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT)")
con.execute("INSERT INTO threads (id, title, name) VALUES (?, ?, ?)", ("thread-123", "old title", "old title"))
con.commit()
PY

    local out title name purpose conv_id
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" \
        TMUX_FAKE_HAS_SESSION="TMUX--demo" "$ROOT/cctrl" rename TMUX--demo "new label")"
    assert_contains "$out" "Codex app"
    title="$(sqlite3 "$codex_home/state_5.sqlite" "SELECT title FROM threads WHERE id='thread-123'")"
    name="$(sqlite3 "$codex_home/state_5.sqlite" "SELECT name FROM threads WHERE id='thread-123'")"
    [[ "$title" == "Demo: new label (TMUX--demo)" ]] || fail "unexpected Codex title: $title"
    [[ "$name" == "Demo: new label (TMUX--demo)" ]] || fail "unexpected Codex name: $name"
    purpose="$(session_record_json "TMUX--demo" "$meta" | jq -r '.purpose')"
    conv_id="$(session_record_json "TMUX--demo" "$meta" | jq -r '.conversation_id')"
    [[ "$purpose" == "new label" ]] || fail "metadata purpose not updated: $purpose"
    [[ "$conv_id" == "thread-123" ]] || fail "metadata conversation_id not backfilled: $conv_id"
    echo "ok: codex rename updates app title"
}

test_codex_rename_prefers_prompt_match_over_stale_id() {
    # A recycled tmux name can briefly carry a stale but unarchived Codex
    # conversation_id. The exact current prompt in the launch cwd is a stronger identity signal.
    local bin="$TMPDIR/codex-stale-bin" meta="$TMPDIR/codex-stale-meta" codex_home="$TMPDIR/codex-stale-home"
    mkdir -p "$bin" "$meta" "$codex_home/sessions/2026/08/24"
    make_fake_tmux "$bin/tmux"
    cat > "$meta/TMUX--demo.json" <<'JSON'
{"name":"TMUX--demo","cwd":"/tmp/demo","target_kind":"dir","target":"/tmp/demo","display_label":"/tmp/demo","purpose":"old label","initial_prompt":"current prompt","agent":"codex","cctrl_managed":true,"created_at":"2026-08-24T10:00:00Z","conversation_id":"thread-old","transcript_path":null}
JSON
    cat > "$codex_home/sessions/2026/08/24/rollout-2026-08-24T10-01-00-thread-old.jsonl" <<'JSONL'
{"timestamp":"2026-08-24T10:01:00.000Z","type":"session_meta","payload":{"id":"thread-old","cwd":"/tmp/demo"}}
{"timestamp":"2026-08-24T10:01:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"old prompt"}}
JSONL
    cat > "$codex_home/sessions/2026/08/24/rollout-2026-08-24T10-02-00-thread-new.jsonl" <<'JSONL'
{"timestamp":"2026-08-24T10:02:00.000Z","type":"session_meta","payload":{"id":"thread-new","cwd":"/tmp/demo"}}
{"timestamp":"2026-08-24T10:02:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"current prompt"}}
JSONL
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT)")
con.execute("INSERT INTO threads (id, title, name) VALUES (?, ?, ?)", ("thread-old", "old title", "old title"))
con.execute("INSERT INTO threads (id, title, name) VALUES (?, ?, ?)", ("thread-new", "new title", "new title"))
con.commit()
PY

    local out old_title new_title conv_id
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" \
        TMUX_FAKE_HAS_SESSION="TMUX--demo" "$ROOT/cctrl" rename TMUX--demo "fleet manager")"
    assert_contains "$out" "Codex app"
    old_title="$(sqlite3 "$codex_home/state_5.sqlite" "SELECT title FROM threads WHERE id='thread-old'")"
    new_title="$(sqlite3 "$codex_home/state_5.sqlite" "SELECT title FROM threads WHERE id='thread-new'")"
    conv_id="$(session_record_json "TMUX--demo" "$meta" | jq -r '.conversation_id')"
    [[ "$old_title" == "old title" ]] || fail "stale Codex title should not change: $old_title"
    [[ "$new_title" == "Demo: fleet manager (TMUX--demo)" ]] || fail "current Codex title not updated: $new_title"
    [[ "$conv_id" == "thread-new" ]] || fail "metadata conversation_id not corrected: $conv_id"
    echo "ok: codex rename prefers prompt match over stale id"
}

test_session_app_ls_codex_records() {
    # Released Codex tasks no longer appear in `session ls` (tmux-live-only), so
    # cctrl has an app-first view over preserved metadata + Codex app state.
    local meta="$TMPDIR/app-ls-meta" codex_home="$TMPDIR/app-ls-codex"
    mkdir -p "$meta" "$codex_home"
    cat > "$meta/TMUX--appdemo.json" <<'JSON'
{"name":"TMUX--appdemo","cwd":"/tmp/demo","target_kind":"dir","target":"/tmp/demo","display_label":"/tmp/demo","purpose":"released task","agent":"codex","cctrl_managed":true,"created_at":"2026-08-24T10:00:00Z","conversation_id":"thread-app-1","transcript_path":null}
JSON
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT, cwd TEXT, archived INTEGER, updated_at TEXT)")
con.execute("INSERT INTO threads (id, title, name, cwd, archived, updated_at) VALUES (?, ?, ?, ?, ?, ?)", ("thread-app-1", "Demo: released task (TMUX--appdemo)", "Demo: released task (TMUX--appdemo)", "/tmp/demo", 0, "2026-08-24T10:02:00Z"))
con.commit()
PY

    local out
    out="$(CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" "$ROOT/cctrl" session app-ls --json)"
    assert_contains "$out" '"name": "TMUX--appdemo"'
    assert_contains "$out" '"state": "unknown"'
    assert_contains "$out" '"title": "Demo: released task (TMUX--appdemo)"'
    echo "ok: app-ls shows cctrl-known Codex app tasks"
}

test_codex_wrapper_exit_preserves_app_task() {
    # Wrapper exit alone must not archive: release-to-app ends the wrapper with
    # EOF and keeps the Codex app task available.
    local rootcopy="$TMPDIR/codex-preserve-wrapper" meta="$TMPDIR/codex-preserve-meta" codex_home="$TMPDIR/codex-preserve-home" bin="$TMPDIR/codex-preserve-bin"
    mkdir -p "$rootcopy/lib" "$meta" "$codex_home" "$bin"
    cp "$ROOT/lib/session-wrapper.sh" "$rootcopy/lib/session-wrapper.sh"
    chmod +x "$rootcopy/lib/session-wrapper.sh"
    cat > "$bin/codex" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    chmod +x "$bin/codex"
    cat > "$meta/TMUX--archive.json" <<'JSON'
{"name":"TMUX--archive","cwd":"/tmp/demo","target_kind":"dir","target":"/tmp/demo","display_label":"/tmp/demo","purpose":"archive task","agent":"codex","cctrl_managed":true,"created_at":"2026-08-25T10:00:00Z","conversation_id":"thread-archive-1","transcript_path":null}
JSON
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT, archived INTEGER)")
con.execute("INSERT INTO threads (id, title, name, archived) VALUES (?, ?, ?, ?)", ("thread-archive-1", "Demo", "Demo", 0))
con.commit()
PY

    PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" \
        CCTRL_SESSION_NAME="TMUX--archive" "$rootcopy/lib/session-wrapper.sh" codex "$TMPDIR/archive-marker" --cd /tmp/demo
    local archived_at
    archived_at="$(sqlite3 "$codex_home/state_5.sqlite" "SELECT archived FROM threads WHERE id='thread-archive-1'")"
    [[ "$archived_at" == "0" ]] || fail "plain tmux wrapper exit archived Codex task"
    [[ -z "$(jq -r '.archived_at // empty' "$meta/TMUX--archive.json")" ]] || fail "plain wrapper exit wrote archive timestamp"

    echo "ok: plain tmux Codex exit preserves app task"
}

test_codex_wrapper_resume_and_restart_args() {
    # Codex positional args (resume subcommand, id, prompt) must reach codex
    # after its options on first launch, and an in-place restart must reuse
    # only the options -- including `-c key=value`, which is Codex's --config.
    local rootcopy="$TMPDIR/codex-resume-wrapper" bin="$TMPDIR/codex-resume-bin" log="$TMPDIR/codex-resume.log"
    local marker="$TMPDIR/codex-resume-marker"
    mkdir -p "$rootcopy/lib" "$bin"
    cp "$ROOT/lib/session-wrapper.sh" "$rootcopy/lib/session-wrapper.sh"
    chmod +x "$rootcopy/lib/session-wrapper.sh"
    cat > "$bin/codex" <<'SH'
#!/usr/bin/env bash
{
    echo "RUN"
    i=0
    for arg in "$@"; do printf 'ARG[%d]=%s\n' "$i" "$arg"; i=$((i + 1)); done
} >> "$CODEX_FAKE_LOG"
if [[ -n "${CODEX_FAKE_RESTART_ID:-}" && ! -f "$CODEX_FAKE_LOG.restarted" ]]; then
    : > "$CODEX_FAKE_LOG.restarted"
    printf '%s' "$CODEX_FAKE_RESTART_ID" > "$CCTRL_RESTART_MARKER"
fi
exit 0
SH
    chmod +x "$bin/codex"

    local opts=(--yolo --cd /tmp/demo -c 'mcp_servers.x.command="/bin/x"')

    # First launch resumes by id with a prompt.
    : > "$log"
    PATH="$bin:$PATH" CODEX_FAKE_LOG="$log" CCTRL_RESTART_MARKER="$marker" \
        "$rootcopy/lib/session-wrapper.sh" codex "$marker" "${opts[@]}" --cctrl-initial resume thread-1 "next step" >/dev/null
    local out
    out="$(cat "$log")"
    assert_contains "$out" "ARG[0]=resume"
    assert_contains "$out" "ARG[1]=--yolo"
    assert_contains "$out" "ARG[4]=-c"
    assert_contains "$out" 'ARG[5]=mcp_servers.x.command="/bin/x"'
    assert_contains "$out" "ARG[6]=thread-1"
    assert_contains "$out" "ARG[7]=next step"
    assert_not_contains "$out" "--cctrl-initial"

    # Fresh launch with a prompt, then an in-place restart.
    : > "$log"
    rm -f "$log.restarted"
    PATH="$bin:$PATH" CODEX_FAKE_LOG="$log" CODEX_FAKE_RESTART_ID=thread-2 CCTRL_RESTART_MARKER="$marker" \
        "$rootcopy/lib/session-wrapper.sh" codex "$marker" "${opts[@]}" --cctrl-initial "first prompt" >/dev/null
    local first second
    first="$(awk '/^RUN$/{n++} n==1' "$log")"
    second="$(awk '/^RUN$/{n++} n==2' "$log")"
    assert_contains "$first" "ARG[0]=--yolo"
    assert_contains "$first" "ARG[5]=first prompt"
    assert_contains "$second" "ARG[0]=resume"
    assert_contains "$second" "ARG[4]=-c"
    assert_contains "$second" 'ARG[5]=mcp_servers.x.command="/bin/x"'
    assert_contains "$second" "ARG[6]=thread-2"
    assert_not_contains "$second" "first prompt"
    assert_not_contains "$second" "ARG[7]="

    # cctrl's tmux launch path hands the wrapper the resume id, not a prompt.
    make_fake_agent "$bin/codex" codex
    out="$(cd /tmp && PATH="$bin:$PATH" CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--resume \
        "$ROOT/cctrl" start --foreground --agent codex --no-bridge --resume thread-3 2>/dev/null)"
    assert_contains "$out" "ARG[0]=resume"
    assert_contains "$out" "ARG[1]=--yolo"
    assert_contains "$out" "=thread-3"
    assert_not_contains "$out" "--cctrl-initial"
    local last
    last="$(grep '^ARG\[' <<< "$out" | tail -1)"
    [[ "$last" == *"=thread-3" ]] || fail "resume id must be codex's last argument, got: $last"

    echo "ok: codex wrapper resumes by id and restarts with options intact"
}

test_codex_close_archives_and_resolves_rollout_identity() {
    # Close must archive even when the async session-list/title sync has not
    # yet backfilled conversation_id; the matching live rollout is sufficient.
    local meta="$TMPDIR/codex-close-meta" codex_home="$TMPDIR/codex-close-home" bin="$TMPDIR/codex-close-bin"
    mkdir -p "$meta" "$codex_home/sessions/2026/08/25" "$bin"
    make_fake_tmux "$bin/tmux"
    cat > "$meta/TMUX--close.json" <<'JSON'
{"name":"TMUX--close","cwd":"/tmp/demo","target_kind":"dir","target":"/tmp/demo","display_label":"/tmp/demo","purpose":"close task","initial_prompt":"finish lifecycle","agent":"codex","cctrl_managed":true,"created_at":"2026-08-25T10:00:00Z","conversation_id":null,"transcript_path":null}
JSON
    cat > "$codex_home/sessions/2026/08/25/rollout-2026-08-25T10-01-00-thread-close.jsonl" <<'JSONL'
{"timestamp":"2026-08-25T10:01:00.000Z","type":"session_meta","payload":{"id":"thread-close","cwd":"/tmp/demo"}}
{"timestamp":"2026-08-25T10:01:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"finish lifecycle"}}
JSONL
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT, archived INTEGER)")
con.execute("INSERT INTO threads (id, title, name, archived) VALUES (?, ?, ?, ?)", ("thread-close", "cctrl: Codex close archives app task (TMUX--close)", "cctrl: Codex close archives app task (TMUX--close)", 0))
con.commit()
PY

    PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" \
        TMUX_FAKE_HAS_SESSION=1 "$ROOT/cctrl" session close TMUX--close --now >/dev/null
    [[ "$(sqlite3 "$codex_home/state_5.sqlite" "SELECT archived FROM threads WHERE id='thread-close'")" == "1" ]] \
        || fail "cctrl close did not archive rollout-resolved Codex task"
    [[ "$(session_record_json "TMUX--close" "$meta" | jq -r '.conversation_id')" == "thread-close" ]] \
        || fail "close did not persist rollout-resolved conversation_id"
    [[ -n "$(session_record_json "TMUX--close" "$meta" | jq -r '.archived_at // empty')" ]] \
        || fail "close archive timestamp missing from metadata"
    echo "ok: Codex close archives and persists rollout identity"
}

test_session_release_to_app_quarantines_stale_codex_lock() {
    # Legacy metadata without a pane/PID/start receipt is not sufficient to
    # authorize a handoff. The strict state machine must reject it before
    # touching the writer lock; the anchored success case is covered by the
    # codex-handoff fixture below.
    local bin="$TMPDIR/release-bin" meta="$TMPDIR/release-meta" codex_home="$TMPDIR/release-codex" backup="$TMPDIR/release-backup"
    mkdir -p "$bin" "$meta" "$codex_home/thread-writer-locks" "$backup"
    make_fake_tmux "$bin/tmux"
    cat > "$meta/TMUX--release.json" <<'JSON'
{"name":"TMUX--release","cwd":"/tmp/demo","target_kind":"dir","target":"/tmp/demo","display_label":"/tmp/demo","purpose":"release task","agent":"codex","cctrl_managed":true,"created_at":"2026-08-24T10:00:00Z","conversation_id":"thread-release-1","transcript_path":null}
JSON
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT, archived INTEGER)")
con.execute("INSERT INTO threads (id, title, name, archived) VALUES (?, ?, ?, ?)", ("thread-release-1", "Release", "Release", 0))
con.commit()
PY
    : > "$codex_home/thread-writer-locks/thread-release-1.lock"

    local out control rc=0
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" CODEX_HOME="$codex_home" \
        CCTRL_CODEX_LOCK_BACKUP_DIR="$backup" "$ROOT/cctrl" session release-to-app TMUX--release --yes --json)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "unanchored legacy release unexpectedly succeeded"
    assert_contains "$out" '"error": "non-transferable-state"'
    [[ -e "$codex_home/thread-writer-locks/thread-release-1.lock" ]] || fail "rejected release touched the writer lock"
    control="$(session_record_json "TMUX--release" "$meta" | jq -r '.control_surface')"
    [[ "$control" == "null" ]] || fail "rejected release changed control surface: $control"
    [[ "$(session_record_json "TMUX--release" "$meta" | jq -r '.control_owner')" == "null" ]] || fail "rejected release changed owner"
    [[ "$(sqlite3 "$codex_home/state_5.sqlite" "SELECT archived FROM threads WHERE id='thread-release-1'")" == "0" ]] \
        || fail "release-to-app archived the Codex task"
    echo "ok: release-to-app rejects unanchored legacy ownership before lock repair"
}

test_session_prune_dry_run_closes_nothing() {
    # Default is a dry run: candidates are listed but no kill/run-shell fires.
    # --yes routes each candidate through _session_close (tmux kill-session).
    local bin="$TMPDIR/dr-bin" sdir="$TMPDIR/dr-sess" pdir="$TMPDIR/dr-proj"
    mkdir -p "$bin" "$sdir" "$pdir/p"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4646* ]]; then echo "claude"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local now_ms; now_ms=$(( $(date +%s) * 1000 ))
    cat > "$sdir/4646.json" <<JSON
{"pid":4646,"sessionId":"dr-uuid","updatedAt":$now_ms}
JSON
    cat > "$pdir/p/dr-uuid.jsonl" <<'JSON'
{"type":"summary","summary":"New session"}
JSON

    local log="$TMPDIR/prune-dry.log"; : > "$log"
    local out
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--drname" TMUX_FAKE_PANE_PID=4646 "$ROOT/cctrl" session prune)"
    assert_contains "$out" "TMUX--drname"
    assert_contains "$out" "dry-run"
    assert_not_contains "$(cat "$log")" "kill-session"
    assert_not_contains "$(cat "$log")" "run-shell"

    local log2="$TMPDIR/prune-yes.log"; : > "$log2"
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log2" TMUX_FAKE_HAS_SESSION=1 \
        CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--drname" TMUX_FAKE_PANE_PID=4646 "$ROOT/cctrl" session prune --yes)"
    assert_contains "$(cat "$log2")" "kill-session -t =TMUX--drname"
    echo "ok: prune dry-run closes nothing; --yes closes candidates"
}

test_session_prune_excludes_self_and_attached() {
    # Self (the current session) is never proposed; attached sessions are
    # excluded by default and only appear with --force.
    local bin="$TMPDIR/ex-bin" meta="$TMPDIR/ex-meta"
    mkdir -p "$bin" "$meta"
    # tmux stub: two sessions. TMUX--self is the current one (pane pid == our
    # pid via __current__); TMUX--attach reports session_attached=1.
    cat > "$bin/tmux" <<'SH'
#!/usr/bin/env bash
if [[ -n "${TMUX_LOG:-}" ]]; then printf 'TMUX %s\n' "$*" >> "$TMUX_LOG"; fi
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
    list-sessions) printf 'TMUX--self\nTMUX--attach\n'; exit 0;;
    list-panes)
        if [[ "$*" == *pane_current_path* ]]; then echo /tmp/demo; exit 0; fi
        if [[ "$target" == "TMUX--self" ]]; then echo "${CCTRL_CURRENT_PID:-5151}"; else echo 5252; fi
        exit 0;;
    display-message)
        if [[ "$*" == *session_name* ]]; then echo "TMUX--self"; exit 0; fi
        if [[ "$*" == *session_attached* && "$target" == "TMUX--attach" ]]; then echo 1; else echo 0; fi
        exit 0;;
    show-option) echo 1; exit 0;;
    has-session) exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
echo "-zsh"; exit 0
SH
    chmod +x "$bin/ps"
    # Both sessions look stale via an old created_at (shell sessions, no
    # accurate last-active) so absent exclusion they WOULD be candidates.
    cat > "$meta/TMUX--self.json" <<'JSON'
{"created_at":"2023-11-14T00:00:00Z"}
JSON
    cat > "$meta/TMUX--attach.json" <<'JSON'
{"created_at":"2023-11-14T00:00:00Z"}
JSON

    local out
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/ex-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/ex-nope" \
        "$ROOT/cctrl" session prune --json)"
    assert_not_contains "$out" 'TMUX--self'
    assert_not_contains "$out" 'TMUX--attach'

    # --force lifts the attached exclusion (self stays excluded).
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/ex-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/ex-nope" \
        "$ROOT/cctrl" session prune --force --json)"
    assert_contains "$out" 'TMUX--attach'
    assert_not_contains "$out" 'TMUX--self'
    echo "ok: prune excludes self and (by default) attached sessions"
}

test_session_prune_claude_long_transcript_user_turn_not_flagged() {
    # Plan 081, P1a regression: a transcript over 500 lines whose user turn
    # sits within the first few lines must not be misclassified as
    # never-prompted. Before the fix, _session_never_prompted's Claude branch
    # did `head -n 500 "$tpath" | grep -qE '"(type|role)":"user"' && return 1`
    # under `set -euo pipefail`: grep -q can exit as soon as it sees the
    # match, head can then get SIGPIPE writing the rest of its 500 lines, and
    # pipefail reports that as pipeline failure -- so the check silently fell
    # through to "never-prompted" even though the transcript plainly had a
    # user turn. The fix captures head's output into a variable before
    # grepping it, so there is no pipe left for pipefail to misread.
    local bin="$TMPDIR/lt-bin" sdir="$TMPDIR/lt-sess" pdir="$TMPDIR/lt-proj"
    mkdir -p "$bin" "$sdir" "$pdir/p"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4646* ]]; then echo "claude"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local now_ms; now_ms=$(( $(date +%s) * 1000 ))
    cat > "$sdir/4646.json" <<JSON
{"pid":4646,"sessionId":"lt-uuid","updatedAt":$now_ms}
JSON
    # Pad each line so the first 500 lines exceed a pipe buffer (64KB on
    # macOS/Linux): head must still be writing when grep -q's early match on
    # line 1 closes its read end, so head reliably gets SIGPIPE and the
    # pipefail bug actually reproduces. A handful of short lines fits in one
    # buffer's worth and never races.
    local pad; pad="$(printf 'x%.0s' $(seq 1 2000))"
    {
        printf '{"type":"user","message":{"role":"user","content":"do the thing"}}\n'
        local i
        for i in $(seq 1 600); do
            printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"line %d %s"}]}}\n' "$i" "$pad"
        done
    } > "$pdir/p/lt-uuid.jsonl"
    [[ "$(wc -l < "$pdir/p/lt-uuid.jsonl")" -gt 500 ]] || fail "fixture transcript must exceed 500 lines"
    [[ "$(head -n 500 "$pdir/p/lt-uuid.jsonl" | wc -c)" -gt 65536 ]] || fail "fixture's first 500 lines must exceed a pipe buffer to actually race SIGPIPE"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--lt" TMUX_FAKE_PANE_PID=4646 "$ROOT/cctrl" session prune --json)"
    [[ "$out" == "[]" ]] || fail "a >500-line transcript with an early user turn must not be pruned; got: $out"
    echo "ok: long transcript with an early user turn is not misclassified as never-prompted"
}

test_session_prune_yes_caps_large_batch() {
    # Plan 081, P1b: --yes refuses to close an oversized batch of candidates
    # (the exact shape of the incident this plan fixes: a classifier bug
    # proposing a large fraction of the fleet in one call) unless
    # --allow-large-batch is also given. --force already means something else
    # in this codebase (include attached sessions) and must not also bypass
    # the cap.
    local bin="$TMPDIR/cap-bin" meta="$TMPDIR/cap-meta"
    mkdir -p "$bin" "$meta"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
echo "-zsh"; exit 0
SH
    chmod +x "$bin/ps"

    # Six old, staleness-only candidates (default --older-than 72h; no
    # transcript fixtures needed since staleness alone is the reason). With
    # PRUNE_CAP_K=5 and PRUNE_CAP_PCT=25, max(5, ceil(25% of 6)=2) = 5 < 6.
    local names="" i
    for i in $(seq 1 6); do
        names="$names TMUX--cap$i"
        cat > "$meta/TMUX--cap$i.json" <<'JSON'
{"created_at":"2020-01-01T00:00:00Z"}
JSON
    done
    names="${names# }"

    local log="$TMPDIR/prune-cap-refuse.log"; : > "$log"
    local out rc=0
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/cap-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/cap-nope" \
        TMUX_FAKE_SESSIONS="$names" "$ROOT/cctrl" session prune --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "expected an oversized --yes batch to refuse with 75 (rc=$rc): $out"
    assert_contains "$out" "Refusing to close 6 candidate(s)"
    assert_contains "$out" "--allow-large-batch"
    assert_not_contains "$(cat "$log")" "kill-session"

    # --force alone (widens which sessions are considered) must not bypass
    # the cap -- it means something different in this codebase.
    rc=0
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/cap-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/cap-nope" \
        TMUX_FAKE_SESSIONS="$names" "$ROOT/cctrl" session prune --yes --force 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "expected --force to leave the safety cap in place (rc=$rc): $out"

    local log2="$TMPDIR/prune-cap-allow.log"; : > "$log2"
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log2" TMUX_FAKE_HAS_SESSION=1 CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/cap-nope" CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/cap-nope" \
        TMUX_FAKE_SESSIONS="$names" "$ROOT/cctrl" session prune --yes --allow-large-batch)" \
        || fail "expected --allow-large-batch to proceed: $out"
    assert_contains "$out" "Closing 6 prune candidate(s)"
    local kills; kills="$(grep -c 'kill-session' "$log2" || true)"
    [[ "$kills" -eq 6 ]] || fail "expected 6 kill-session calls under --allow-large-batch, got $kills: $(cat "$log2")"
    echo "ok: prune --yes refuses an oversized batch unless --allow-large-batch overrides it"
}

test_session_mark_closed_provisional_launch_record() (
    # Plan 081, P2: a session that never got a stable provider id only has a
    # launch-*.json provisional record (no task-*.json). Before the fix,
    # _session_task_records_for_name globbed only task-*.json, so mark-closed
    # (and _session_close/prune, which share the same lookup) could never
    # close it through any normal path. A name whose tmux session is gone
    # now closes; a name whose tmux session is still live is refused, same as
    # today's live-name protection for canonical records.
    local meta="$TMPDIR/p2-meta" bin="$TMPDIR/p2-bin" file file2 file3 out rc=0 old_created
    mkdir -p "$meta" "$bin"
    make_fake_tmux "$bin/tmux"
    export CCTRL_SESSION_METADATA_DIR="$meta"

    # conversation_id (the 11th positional) empty -> _session_write_metadata
    # writes launch-<uuid>.json with lifecycle_state=provisional and no
    # task-*.json ever exists for this name.
    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-gone-prov >/dev/null
    file="$(session_record_path s-gone-prov "$meta")" || fail "no provisional record was written for s-gone-prov"
    [[ "$(basename "$file")" == launch-*.json ]] || fail "expected a launch-*.json record, got $(basename "$file")"
    [[ "$(jq -r '.lifecycle_state' "$file")" == provisional ]] || fail "fixture record is not provisional: $(jq -c . "$file")"
    # Backdate past the 300s startup grace (plan 084 re-review of 081): this
    # scenario means "genuinely gone", not "still in its launch window", and
    # the grace test below covers the fresh-and-gone case directly.
    old_created="$(date -u -v-400S +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "400 seconds ago" +"%Y-%m-%dT%H:%M:%SZ")"
    jq --arg t "$old_created" '.created_at=$t' "$file" > "$file.tmp" && mv "$file.tmp" "$file"

    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="TMUX--other" \
        "$ROOT/cctrl" session mark-closed s-gone-prov --apply 2>&1)" \
        || fail "mark-closed --apply on a gone provisional-only record failed: $out"
    [[ "$(jq -r '.lifecycle_state' "$file")" == closed ]] || fail "mark-closed --apply did not close the provisional record: $(jq -c . "$file")"

    # A freshly-launched provisional record with no live tmux session yet is
    # NOT offered, within the startup grace (plan 084 re-review of 081):
    # _session_write_metadata writes the launch receipt before `tmux
    # new-session` runs, so a mark-closed landing in that window must not
    # close a session that is only still starting up.
    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-starting-prov >/dev/null
    file3="$(session_record_path s-starting-prov "$meta")" || fail "no provisional record was written for s-starting-prov"
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="TMUX--other" \
        "$ROOT/cctrl" session mark-closed s-starting-prov --apply 2>&1)" \
        || fail "mark-closed --apply on a fresh starting-up provisional record failed: $out"
    assert_contains "$out" "No open cctrl/tmux records claim"
    [[ "$(jq -r '.lifecycle_state' "$file3")" == provisional ]] \
        || fail "mark-closed closed a fresh provisional record still inside its startup grace: $(jq -c . "$file3")"

    # A live tmux session with the same provisional-only shape is refused,
    # exactly like mark-closed already refuses a live name backed by a
    # canonical task-*.json record.
    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-live-prov >/dev/null
    file2="$(session_record_path s-live-prov "$meta")" || fail "no provisional record was written for s-live-prov"
    rc=0
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="s-live-prov" \
        "$ROOT/cctrl" session mark-closed s-live-prov --apply 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "mark-closed on a live provisional-only session did not refuse with 75 (rc=$rc): $out"
    [[ "$(jq -r '.lifecycle_state' "$file2")" == provisional ]] || fail "mark-closed closed a record for a still-live session: $(jq -c . "$file2")"
    echo "ok: mark-closed closes a provisional-only (launch-*.json) record once its tmux session is genuinely gone; withholds it during its startup grace; refuses while live"
)

test_session_task_records_for_name_launch_liveness_gate() (
    # Plan 081, P2 (direct unit coverage): mark-closed's own live-name check
    # already refuses a live session before ever reaching
    # _session_task_records_for_name, so the end-to-end test above never
    # actually exercises that helper's own `tmux has-session -t "=$1"` gate
    # around launch-*.json (cctrl:12420). Call the helper directly, with the
    # fake tmux's has-session answering both ways, so a regression in the
    # gate itself (not just in mark-closed's outer guard) is caught.
    local meta="$TMPDIR/p2-gate-meta" bin="$TMPDIR/p2-gate-bin" file old_created
    mkdir -p "$meta" "$bin"
    make_fake_tmux "$bin/tmux"
    export CCTRL_SESSION_METADATA_DIR="$meta"

    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-gate-prov >/dev/null
    file="$(session_record_path s-gate-prov "$meta")" || fail "no provisional record was written for s-gate-prov"
    [[ "$(basename "$file")" == launch-*.json ]] || fail "expected a launch-*.json record, got $(basename "$file")"
    # Backdate past the 300s startup grace (plan 084 re-review of 081) so this
    # exercises "genuinely gone", not "still starting up"; the fresh case is
    # covered separately below.
    old_created="$(date -u -v-400S +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "400 seconds ago" +"%Y-%m-%dT%H:%M:%SZ")"
    jq --arg t "$old_created" '.created_at=$t' "$file" > "$file.tmp" && mv "$file.tmp" "$file"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_HAS_SESSION="" \
        cctrl_source_eval '_session_task_records_for_name "$1" cctrl-tmux' s-gate-prov)"
    [[ "$out" == "$file" ]] || fail "gone session: expected the launch record listed, got: $out"

    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_HAS_SESSION="s-gate-prov" \
        cctrl_source_eval '_session_task_records_for_name "$1" cctrl-tmux' s-gate-prov)"
    [[ -z "$out" ]] || fail "live session: expected no launch record offered, got: $out"

    # Fresh (not backdated) + no live tmux session: still inside the startup
    # grace, so the record must not be offered as closeable (plan 084
    # re-review of 081's missing-grace finding).
    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-gate-fresh-prov >/dev/null
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_HAS_SESSION="" \
        cctrl_source_eval '_session_task_records_for_name "$1" cctrl-tmux' s-gate-fresh-prov)"
    [[ -z "$out" ]] || fail "fresh + gone session: expected no launch record offered inside the startup grace, got: $out"
    echo "ok: _session_task_records_for_name's own liveness gate includes launch-*.json only once its tmux session is confirmed gone and past its startup grace"
)

test_task_record_close_provisional_honors_digest_guard() (
    # Plan 084 re-review of 081: _task_record_transition_file's generic path
    # refuses (75) when the caller's digest guard no longer matches the
    # record on disk, but its special-case launch-*.json close path used to
    # call _task_record_close_provisional_file without forwarding that guard
    # at all -- silently ignoring a caller's stale-read protection instead of
    # refusing. Nothing in cctrl reaches this with a real digest yet (only
    # lib/conflict_resolve.py's "close" rows do, and those only read
    # task-*.json), so this is direct unit coverage of the guard itself.
    local meta="$TMPDIR/digest-guard-meta" file digest rc=0
    mkdir -p "$meta"
    export CCTRL_SESSION_METADATA_DIR="$meta"

    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-digest-prov >/dev/null
    file="$(session_record_path s-digest-prov "$meta")" || fail "no provisional record was written for s-digest-prov"
    digest="$(cctrl_source_eval '_task_registry_record_digest "$1"' "$file")" || fail "could not compute the fixture record's digest"

    rc=0
    cctrl_source_eval '_task_record_transition_file "$1" s-digest-prov unknown unknown closed "" cctrl-test authoritative "stale guard" wrong-digest' "$file" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a stale digest guard on a provisional close did not refuse with 75 (rc=$rc)"
    [[ "$(jq -r '.lifecycle_state' "$file")" == provisional ]] \
        || fail "a stale digest guard closed the provisional record anyway: $(jq -c . "$file")"

    cctrl_source_eval '_task_record_transition_file "$1" s-digest-prov unknown unknown closed "" cctrl-test authoritative "matching guard" "$2"' "$file" "$digest" >/dev/null \
        || fail "a matching digest guard was refused on a provisional close"
    [[ "$(jq -r '.lifecycle_state' "$file")" == closed ]] \
        || fail "a matching digest guard did not close the provisional record: $(jq -c . "$file")"
    echo "ok: a provisional launch-*.json close honors its caller's digest guard (refuses when stale, applies when matching)"
)

test_session_record_terminated_closes_fresh_anchored_provisional() (
    # Plan 084 re-review of 081 (required fix from eng review): the 300s
    # startup grace added to _session_task_records_for_name's name-only
    # "cctrl-tmux" selector must NOT gate the pane-anchored selector that
    # _session_record_terminated (kill/close/stop-exact) uses. An exact
    # pane_id+pane_pid anchor match is identity evidence cctrl captured
    # itself before tearing the pane down -- there is no "still starting
    # up" ambiguity to guard against, and age-gating it would leave a
    # session the user explicitly closed within its first 5 minutes wrongly
    # stuck at lifecycle_state=provisional (and so still offered as a
    # tmux-resume restore candidate).
    local meta="$TMPDIR/anchor-terminated-meta" bin="$TMPDIR/anchor-terminated-bin" file receipt out
    mkdir -p "$meta" "$bin"
    make_fake_tmux "$bin/tmux"
    export CCTRL_SESSION_METADATA_DIR="$meta"

    cctrl_source_eval '_session_write_metadata "$1" /tmp directory /tmp label purpose prompt cmd "" claude "" ""' s-anchor-fresh-prov >/dev/null
    file="$(session_record_path s-anchor-fresh-prov "$meta")" || fail "no provisional record was written for s-anchor-fresh-prov"
    [[ "$(jq -r '.lifecycle_state' "$file")" == provisional ]] || fail "fixture record is not provisional: $(jq -c . "$file")"

    receipt='{"control_surface":"tmux","tmux_session":"s-anchor-fresh-prov","pane_id":"%1","pane_pid":"12345","wrapper_pid":"12345","pane_started":"Mon Sep 29 00:00:00 2026"}'
    cctrl_source_eval '_session_update_metadata_field "$1" _terminal_anchor_receipt "$2"' s-anchor-fresh-prov "$receipt" >/dev/null \
        || fail "could not attach a pane anchor to the fresh provisional fixture"
    [[ "$(jq -r '.pane_id' "$file")" == "%1" ]] || fail "anchor was not persisted onto the provisional record: $(jq -c . "$file")"

    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_HAS_SESSION="" \
        cctrl_source_eval '_session_record_terminated "$1" "%1 12345" "test: anchored close"' s-anchor-fresh-prov 2>&1)"
    [[ "$(jq -r '.lifecycle_state' "$file")" == closed ]] \
        || fail "an anchored close did not close a fresh (0s-old) provisional record: $(jq -c . "$file"); output: $out"
    echo "ok: _session_record_terminated's pane-anchored close is not gated by the launch-*.json startup grace"
)

test_snapshot_excludes_stale_provisional_restore_candidates() {
    # Plan 081, P2 impact: because of the P2 bug, a provisional record whose
    # tmux session died stuck forever at lifecycle_state=provisional (it
    # never reached "closed"), so it kept surviving into latest.json as a
    # restore_strategy:tmux-resume candidate -- a reboot-time restore could
    # then try to resurrect a session that was supposed to stay gone. The fix
    # is at the capture layer: a provisional record with no live tmux session
    # is only still a tmux-resume candidate within a short grace window
    # (covering the real race where cctrl writes the launch receipt before
    # `tmux new-session` runs); past that window it is stale and excluded.
    # This must filter on staleness, not on "provisional" itself -- a
    # genuinely fresh, still-starting-up provisional row must still appear.
    local root="$TMPDIR/snapshot-stale-prov" host="0123456789abcdef0123456789abcdef"
    mkdir -p "$root/data" "$root/snapshots"
    printf '%s\n' "$host" > "$root/data/host-id"
    cat > "$root/process.json" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-24T10:00:00Z","source_cursor":"p","processes":[],"error":null}
JSON
    local stale_ts now_ts near_fresh_ts near_stale_ts
    stale_ts="$(date -u -v-1H +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "1 hour ago" +"%Y-%m-%dT%H:%M:%SZ")"
    now_ts="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    # Near-boundary rows (plan 084 re-review of 081): the 1h-vs-0s pair above
    # only proves the filter exists, not that it actually sits at
    # PROVISIONAL_STALE_GRACE_SECONDS (300s). 60s (well inside the grace) and
    # 310s (just past it) pin the threshold without racing exactly 300s
    # against wall-clock drift while the snapshot command itself runs.
    near_fresh_ts="$(date -u -v-60S +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "60 seconds ago" +"%Y-%m-%dT%H:%M:%SZ")"
    near_stale_ts="$(date -u -v-310S +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "310 seconds ago" +"%Y-%m-%dT%H:%M:%SZ")"
    row() { # id tmux recency
        printf '{"provider":"claude","provider_task_id":null,"host_id":"%s","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"provisional","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"%s","tmux_session":"%s","recency":"%s","action_capabilities":{"tmux_attach":{"supported":false}}}' \
            "$host" "$1" "$2" "$3"
    }
    cat > "$root/catalogue.json" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[
 $(row stale-prov TMUX--stale-prov "$stale_ts"), $(row fresh-prov TMUX--fresh-prov "$now_ts"),
 $(row near-fresh-prov TMUX--near-fresh-prov "$near_fresh_ts"), $(row near-stale-prov TMUX--near-stale-prov "$near_stale_ts")
]}
JSON
    printf '[]\n' > "$root/sessions.json"   # neither name has a live tmux session
    local out
    out="$(CCTRL_DATA_DIR="$root/data" CCTRL_HOST_ID_FILE="$root/data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" \
      CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$root/snapshots" --json)" \
      || fail "snapshot with a stale provisional row failed: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--stale-prov")] | length==1 and .[0].restore_strategy==null' <<< "$out" >/dev/null \
        || fail "a stale provisional row still carries restore_strategy tmux-resume: $(jq -c '[.tasks[]|select(.tmux_session=="TMUX--stale-prov")]' <<< "$out")"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--fresh-prov")] | length==1 and .[0].restore_strategy=="tmux-resume"' <<< "$out" >/dev/null \
        || fail "a genuinely fresh provisional row lost its tmux-resume candidacy: $(jq -c '[.tasks[]|select(.tmux_session=="TMUX--fresh-prov")]' <<< "$out")"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--near-fresh-prov")] | length==1 and .[0].restore_strategy=="tmux-resume"' <<< "$out" >/dev/null \
        || fail "a 60s-old provisional row (inside the 300s grace) lost its tmux-resume candidacy: $(jq -c '[.tasks[]|select(.tmux_session=="TMUX--near-fresh-prov")]' <<< "$out")"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--near-stale-prov")] | length==1 and .[0].restore_strategy==null' <<< "$out" >/dev/null \
        || fail "a 310s-old provisional row (past the 300s grace) still carries restore_strategy tmux-resume: $(jq -c '[.tasks[]|select(.tmux_session=="TMUX--near-stale-prov")]' <<< "$out")"
    jq -e '[.tasks[] | select(.restore_strategy=="tmux-resume") | .tmux_session] | sort == ["TMUX--fresh-prov","TMUX--near-fresh-prov"]' <<< "$out" >/dev/null \
        || fail "restore-candidate rows are not exactly the two fresh provisional ones: $(jq -c '[.tasks[] | select(.restore_strategy=="tmux-resume") | .tmux_session]' <<< "$out")"
    [[ "$(jq -r '.restore_candidate_count' <<< "$out")" == 2 ]] || fail "restore_candidate_count did not exclude both stale provisional rows: $(jq -r '.restore_candidate_count' <<< "$out")"
    echo "ok: a stale provisional record is excluded from tmux-resume restore candidates (including a near-boundary 310s row); a fresh one still appears (including a near-boundary 60s row)"
}
