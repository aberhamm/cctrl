# shellcheck shell=bash

# ── Second tmux server (mdec-1110): tmuxServer / CCTRL_TMUX_SERVER ──────
# Two real, isolated tmux servers on explicit sockets under the suite's
# private tmux dir: "default" plays the old server, "fleet" the new primary.
# Cleanup kills only this test's own sessions by exact name; never a server.
_srv2_setup() { # sets SRV2_DIR SRV2_SOCKDIR SRV2_OLD SRV2_NEW SRV2_TT
    SRV2_TT="$(command -v tmux)"
    [[ -x "$SRV2_TT" ]] || fail "tmux is required for second-server coverage"
    [[ -n "${CCTRL_TEST_TMUX_TMPDIR:-}" && -d "$CCTRL_TEST_TMUX_TMPDIR" ]] || fail "no private tmux dir"
    SRV2_DIR="$CCTRL_TEST_TMUX_TMPDIR/s2-$$-$RANDOM"
    mkdir -p "$SRV2_DIR"
    SRV2_DIR="$(cd -P "$SRV2_DIR" && pwd)"
    SRV2_SOCKDIR="$SRV2_DIR/tmux-$(id -u)"
    mkdir -p "$SRV2_SOCKDIR"; chmod 700 "$SRV2_SOCKDIR"
    SRV2_OLD="$SRV2_SOCKDIR/default"; SRV2_NEW="$SRV2_SOCKDIR/fleet"
    export TMUX_TMPDIR="$SRV2_DIR"
    unset TMUX TMUX_PANE CCTRL_TMUX_SERVER CCTRL_TMUX_EXTRA_SERVERS _CCTRL_TMUX_PRIMARY _CCTRL_TMUX_EXTRA
    unset CCTRL_TMUX_PLACEHOLDER_SESSIONS CCTRL_TMUX_PRIMARY_START_HINT CCTRL_TMUX_ROUTE_CACHE_SECONDS
}
_srv2_cleanup() { # kill this test's sessions by exact name, on its own sockets only
    local sock name
    for sock in "$SRV2_OLD" "$SRV2_NEW"; do
        [[ -S "$sock" ]] || continue
        while IFS= read -r name; do
            [[ -n "$name" ]] && "$SRV2_TT" -S "$sock" kill-session -t "=$name" 2>/dev/null || true
        done < <("$SRV2_TT" -S "$sock" list-sessions -F '#{session_name}' 2>/dev/null || true)
    done
    rm -rf -- "$SRV2_DIR"
}

test_tmux_server_unset_is_plain() {
    # Unset = today's behaviour byte for byte: no tmux() function, no -L/-S.
    local out
    out="$(cctrl_source_eval 'type -t tmux; _tmux_argv has-session -t =x; printf "%s|" "${_TMUX_ARGV[@]}"; echo; _tmux_argv new-session -d -s y cmd; printf "%s|" "${_TMUX_ARGV[@]}"')"
    assert_contains "$out" "file"
    assert_not_contains "$out" "function"
    assert_contains "$out" "tmux|has-session|-t|=x|"
    assert_contains "$out" "tmux|new-session|-d|-s|y|cmd|"
    out="$("$ROOT/cctrl" session servers --json)"
    jq -e '.configured == false and .servers == []' <<< "$out" >/dev/null || fail "unset servers json: $out"
    # NIT-6: routing off, --force is an ordinary word as at 782fcea: a leading
    # --force is the target; a trailing one is ignored.
    out="$(cctrl_source_eval '_session_kill --force srv2-kf-none' 2>&1 || true)"
    assert_contains "$out" "No session named '--force'"
    out="$(cctrl_source_eval '_session_kill srv2-kf-none --force' 2>&1 || true)"
    assert_contains "$out" "No session named 'srv2-kf-none'"
    # The start path's tmux argv is unchanged (fake tmux logs every call).
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/srv2-plain-project" log="$TMPDIR/srv2-plain.log"
    mkdir -p "$project"; : > "$log"
    (cd "$project" && PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" start --agent codex -m hi >/dev/null)
    assert_contains "$(cat "$log")" "TMUX new-session -d -s TMUX--srv2-plain-project"
    assert_not_contains "$(cat "$log")" " -S "
    assert_not_contains "$(cat "$log")" " -L "
    echo "ok: unset tmuxServer keeps plain tmux"
}

test_tmux_server_config_precedence() {
    local d="$TMPDIR/srv2-config" out
    mkdir -p "$d"
    printf '{"tmuxServer":"from-user"}\n' > "$d/user.json"
    printf '{"tmuxServer":"from-local"}\n' > "$d/local.json"
    printf '{"defaultAgent":"codex"}\n' > "$d/other.json"
    local probe; probe='printf "%s|%s|%s\n" "$_CCTRL_TMUX_SERVER_VALUE" "$_CCTRL_TMUX_PRIMARY" "$(type -t tmux)"'
    out="$(CCTRL_USER_CONFIG="$d/user.json" CCTRL_CONFIG_LOCAL="$d/other.json" cctrl_source_eval "$probe")"
    [[ "$out" == "from-user|"*"/tmux-$(id -u)/from-user|function" ]] || fail "user config not used: $out"
    out="$(CCTRL_USER_CONFIG="$d/user.json" CCTRL_CONFIG_LOCAL="$d/local.json" cctrl_source_eval "$probe")"
    [[ "$out" == "from-local|"*"/from-local|function" ]] || fail "local config does not win over user: $out"
    out="$(CCTRL_TMUX_SERVER=fleet CCTRL_USER_CONFIG="$d/user.json" CCTRL_CONFIG_LOCAL="$d/local.json" cctrl_source_eval "$probe")"
    [[ "$out" == "fleet|"*"/fleet|function" ]] || fail "env does not win: $out"
    out="$(CCTRL_TMUX_SERVER=/tmp/some/sock cctrl_source_eval "$probe")"
    [[ "$out" == "/tmp/some/sock|/tmp/some/sock|function" ]] || fail "a value with / is not a socket path: $out"
    printf '{"tmuxServer":""}\n' > "$d/off.json"
    out="$(CCTRL_USER_CONFIG="$d/user.json" CCTRL_CONFIG_LOCAL="$d/off.json" cctrl_source_eval "$probe")"
    [[ "$out" == "||file" ]] || fail "an empty tmuxServer must stop the search (explicit plain tmux): $out"
    out="$(CCTRL_TMUX_SERVER='bad name' cctrl_source_eval "$probe" 2>&1)"
    assert_contains "$out" "ignoring unusable tmuxServer"
    assert_contains "$out" "||file"
    echo "ok: tmuxServer precedence env > local > user, path vs name, empty = off"
}

test_tmux_second_server_routing() (
    _srv2_setup
    trap _srv2_cleanup EXIT
    local tt="$SRV2_TT" out rc
    "$tt" -S "$SRV2_OLD" new-session -d -s old-a 'sleep 120'
    "$tt" -S "$SRV2_OLD" new-session -d -s TMUX--ms--srv2-clash 'sleep 120'
    # cctrl never starts the primary: it is up before cctrl runs, kept alive
    # by its placeholder session (hidden from ls and the counts below).
    "$tt" -S "$SRV2_NEW" new-session -d -s fleet-anchor 'sleep 120'
    export CCTRL_TMUX_SERVER=fleet

    # The router: new-session -> primary; reads see both; targets go where the session is.
    cctrl_source_eval 'tmux new-session -d -s new-b "sleep 120"'
    "$tt" -S "$SRV2_NEW" has-session -t '=new-b' 2>/dev/null || fail "new-session did not land on the primary"
    "$tt" -S "$SRV2_OLD" has-session -t '=new-b' 2>/dev/null && fail "new-session also landed on the old server"
    out="$(cctrl_source_eval 'tmux list-sessions -F "#{session_name}"' | LC_ALL=C sort | tr '\n' ' ')"
    [[ "$out" == "TMUX--ms--srv2-clash fleet-anchor new-b old-a " ]] || fail "list-sessions is not the union of both servers: $out"
    out="$(cctrl_source_eval 'tmux display-message -p -t "=old-a:" "#{socket_path}"')"
    [[ "$out" == "$SRV2_OLD" ]] || fail "a -t =NAME call did not go to the server holding it: $out"
    cctrl_source_eval 'tmux has-session -t "=old-a" && tmux has-session -t "=new-b"' || fail "has-session misses a server"
    rc=0; cctrl_source_eval 'tmux has-session -t "=nowhere"' 2>/dev/null || rc=$?
    [[ "$rc" -ne 0 ]] || fail "has-session found a session that is on no server"

    # Peer delivery primitive (paste + Enter) reaches a session on the old server.
    cctrl_source_eval '_peer_tmux_paste old-a cctrl-srv2-buf "srv2-hello" false' || fail "peer paste to old server failed"
    sleep 0.3
    assert_contains "$("$tt" -S "$SRV2_OLD" capture-pane -p -t '=old-a:')" "srv2-hello"
    out="$(cctrl_source_eval 'printf "%s" "$_CCTRL_TMUX_PIN"')"
    [[ -z "$out" ]] || fail "a pin leaked: $out"

    # Plan 111 attest lookups: the whois pane listing covers both servers, and
    # the host-side probe runs on the server that holds the session.
    out="$(cctrl_source_eval '_peer_whois_list_panes' | cut -f1 | LC_ALL=C sort -u | tr '\n' ' ')"
    [[ "$out" == "TMUX--ms--srv2-clash fleet-anchor new-b old-a " ]] || fail "whois pane listing misses a server: $out"
    out="$(cctrl_source_eval '_session_tmux_host_command old-a "echo \$TMUX" 5')"
    [[ "$out" == "$SRV2_OLD,"* ]] || fail "the attest probe did not run on the old server: $out"
    out="$(cctrl_source_eval '_session_tmux_host_command new-b "echo \$TMUX"')"
    [[ "$out" == "$SRV2_NEW,"* ]] || fail "the attest probe did not run on the primary: $out"

    # Inside a session on either server, implicit $TMUX calls stay on that server.
    local pane
    pane="$("$tt" -S "$SRV2_OLD" display-message -p -t '=old-a:' '#{pane_id}')"
    out="$(TMUX="$SRV2_OLD,1,0" TMUX_PANE="$pane" cctrl_source_eval '_session_tmux_display_current_name; echo; _tmux_home_sock')"
    assert_contains "$out" "old-a"
    assert_contains "$out" "$SRV2_OLD"

    # session ls sees both, with each row's server; the footer names them.
    out="$("$ROOT/cctrl" session ls --json 2>/dev/null)"
    jq -e 'map({key:.name, value:.tmux_server}) | from_entries | .["old-a"]=="default" and .["new-b"]=="fleet"' <<< "$out" >/dev/null \
        || fail "session ls --json misses a server or its label: $out"
    jq -e 'map(select(.name=="fleet-anchor")) | length == 0' <<< "$out" >/dev/null \
        || fail "the placeholder session is listed as a worker: $out"
    jq -e 'map(select(.name=="old-a" or .name=="new-b") | .execution_id | startswith("tmux-v1:")) | all and length==2' <<< "$out" >/dev/null \
        || fail "execution ids missing for a server: $out"
    out="$("$ROOT/cctrl" session ls 2>/dev/null)"
    assert_contains "$out" "tmux servers: fleet [primary] 1 session(s)"
    assert_contains "$out" "default [default] 2 session(s)"
    out="$("$ROOT/cctrl" session servers --json)"
    jq -e --arg p "$SRV2_NEW" '.configured and .primary==$p and (.servers|length)==2 and all(.servers[]; .alive)' <<< "$out" >/dev/null \
        || fail "session servers --json is wrong: $out"

    # stop-exact by execution id works on the old server.
    local eid
    eid="$("$ROOT/cctrl" session ls --json 2>/dev/null | jq -r '.[] | select(.name=="TMUX--ms--srv2-clash") | .execution_id')"
    # Name collision first: a new name must be free on ALL servers.
    make_fake_agent "$SRV2_DIR/codex" codex
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$SRV2_DIR/tmux.log" "$tt" > "$SRV2_DIR/tmux"
    chmod +x "$SRV2_DIR/tmux"
    mkdir -p "$SRV2_DIR/srv2-clash"
    # Pin the device tag: PATH here lacks the suite's hostname shim, so without
    # it the name follows the real host (ms on the Studio, mbp on a MacBook)
    # and the TMUX--ms-- clash fixture above would not clash.
    (cd "$SRV2_DIR/srv2-clash" && PATH="$SRV2_DIR:$PATH" CCTRL_DEVICE_TAG=ms "$ROOT/cctrl" start --agent codex -m hi >/dev/null 2>&1) || true
    out="$(grep -- 'new-session' "$SRV2_DIR/tmux.log" || true)"
    assert_contains "$out" "-S $SRV2_NEW new-session -d -s TMUX--ms--srv2-clash"
    [[ "$out" != *"-s TMUX--ms--srv2-clash "* ]] || fail "start reused a name live on the old server: $out"
    "$ROOT/cctrl" session stop-exact TMUX--ms--srv2-clash --execution-id "$eid" --json >/dev/null || fail "stop-exact on the old server failed"
    "$tt" -S "$SRV2_OLD" has-session -t '=TMUX--ms--srv2-clash' 2>/dev/null && fail "stop-exact did not stop the old-server session"

    # close reaches the old server and leaves the primary alone.
    "$ROOT/cctrl" session close old-a --force --now >/dev/null 2>&1 || fail "close of an old-server session failed"
    "$tt" -S "$SRV2_OLD" has-session -t '=old-a' 2>/dev/null && fail "close did not kill the old-server session"
    "$tt" -S "$SRV2_NEW" has-session -t '=new-b' 2>/dev/null || fail "close touched the primary"
    echo "ok: second tmux server: start on primary, reads see both, targets follow the session"
)

test_tmux_server_snapshot_records_server() {
    local root="$TMPDIR/srv2-snapshot" data="$TMPDIR/srv2-snapshot/data" snapshots="$TMPDIR/srv2-snapshot/snapshots"
    local host="0123456789abcdef0123456789abcdef" out old plan_new plan_old
    mkdir -p "$data" "$snapshots"
    printf '%s\n' "$host" > "$data/host-id"
    cat > "$root/process.json" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-11-10T10:00:00Z","source_cursor":"p","processes":[],"error":null}
JSON
    row() { # id tmux
        printf '{"provider":"claude","provider_task_id":"%s","host_id":"%s","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"%s","tmux_session":"%s","action_capabilities":{"tmux_attach":{"supported":true}}}' "$1" "$host" "$1" "$2"
    }
    cat > "$root/catalogue.json" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[$(row c-new TMUX--new), $(row c-old TMUX--old)]}
JSON
    cat > "$root/sessions.json" <<'JSON'
[{"name":"TMUX--new","tmux_server":"fleet","agent":"claude","session_id":"c-new","dir":"/tmp/x"},
 {"name":"TMUX--old","agent":"claude","session_id":"c-old","dir":"/tmp/x"}]
JSON
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" \
      CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$snapshots" --json)" \
      || fail "snapshot failed: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--new")][0].tmux_server=="fleet"' <<< "$out" >/dev/null \
      || fail "snapshot did not record the server: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--old")][0] | has("tmux_server") | not' <<< "$out" >/dev/null \
      || fail "a default-server row gained a tmux_server field: $out"
    # An old snapshot (no tmux_server anywhere) plans exactly as the new one.
    old="$root/old.json"
    jq 'del(.tasks[].tmux_server)' "$snapshots/latest.json" > "$old"
    jq '(.rows[].action_capabilities.tmux_attach)={supported:false,reason:"no-live-cctrl-tmux-owner"}' "$root/catalogue.json" > "$root/current.json"
    printf '{"schema_version":1,"kind":"codex_reconcile_result_v1","records":[],"errors":[]}\n' > "$root/codex.json"
    plan_new="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$root/current.json" \
      CCTRL_RESTORE_PROCESS_FILE="$root/process.json" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$root/codex.json" CCTRL_RESTORE_LAUNCH_LOG="$root/launch.log" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json | jq -c '[.plan[] | {provider_task_id, disposition}] | sort_by(.provider_task_id)')"
    plan_old="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$root/current.json" \
      CCTRL_RESTORE_PROCESS_FILE="$root/process.json" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$root/codex.json" CCTRL_RESTORE_LAUNCH_LOG="$root/launch.log" \
      "$ROOT/cctrl" session restore --from "$old" --dry-run --json | jq -c '[.plan[] | {provider_task_id, disposition}] | sort_by(.provider_task_id)')"
    [[ "$plan_new" == "$plan_old" ]] || fail "an old snapshot without tmux_server plans differently: $plan_old vs $plan_new"
    jq -e 'length==2 and all(.[]; .disposition=="restore")' <<< "$plan_old" >/dev/null || fail "old snapshot restore plan is wrong: $plan_old"
    echo "ok: snapshot records tmux_server; old snapshots without it restore the same"
}

test_tmux_with_pin_keeps_errexit() {
    # B1: the pin wrappers never switch errexit off. Under set -e a failure
    # inside the wrapped command stops right there, routing off or on, as a
    # direct call always did. Run on whichever bash runs the suite (3.2 / 5.x).
    local code mode out rc dead="$CCTRL_TEST_TMUX_TMPDIR/b1-$$/fleet"
    for mode in off on; do
        for code in \
            'set -e; f() { false; echo AFTER-FALSE; }; _tmux_with_pin "$1" f; echo WRAPPER-RETURNED' \
            'set -e; f() { false; echo AFTER-FALSE; }; _tmux_with_pin "" f; echo WRAPPER-RETURNED' \
            'set -e; f() { false; echo AFTER-FALSE; }; _tmux_with_server "$2" "$1" f; echo WRAPPER-RETURNED'; do
            rc=0
            if [[ "$mode" == on ]]; then
                out="$(CCTRL_TMUX_SERVER="$dead" cctrl_source_eval "$code" nosuch "$dead" 2>&1)" || rc=$?
            else
                out="$(cctrl_source_eval "$code" nosuch "$dead" 2>&1)" || rc=$?
            fi
            [[ "$rc" -ne 0 ]] || fail "routing $mode: set -e did not abort inside the wrapper ($code): $out"
            assert_not_contains "$out" "AFTER-FALSE"
            assert_not_contains "$out" "WRAPPER-RETURNED"
        done
    done
    # A normal non-zero return (if/|| context) keeps its status and restores the pin.
    out="$(CCTRL_TMUX_SERVER="$dead" cctrl_source_eval 'g() { return 3; }; _CCTRL_TMUX_PIN=prev; rc=0; _tmux_with_pin nosuch g || rc=$?; _CCTRL_TMUX_FORCE=pf; _tmux_with_server /x/y nosuch g || rc=$((rc * 10 + $?)); echo "$rc|$_CCTRL_TMUX_PIN|$_CCTRL_TMUX_FORCE"')"
    [[ "$out" == "33|prev|pf" ]] || fail "wrapper status or pin restore is wrong: $out"
    echo "ok: _tmux_with_pin/_tmux_with_server keep errexit (routing off and on)"
}

test_tmux_server_never_starts_primary() (
    # B2: a dead primary is refused on every launch path; no socket appears.
    _srv2_setup
    trap _srv2_cleanup EXIT
    local tt="$SRV2_TT" out rc
    export CCTRL_TMUX_SERVER=fleet
    rc=0; out="$(cctrl_source_eval 'tmux new-session -d -s srv2-nope "sleep 5"' 2>&1)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "routed new-session on a dead primary: rc $rc (want 69): $out"
    [[ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ]] || fail "the refusal is not one line: $out"
    assert_contains "$out" "primary tmux server 'fleet' ($SRV2_NEW) is not running and cctrl will not start it"
    assert_contains "$out" "must be started from Terminal, not by cctrl"
    # The default hint is generic (public repo): no site launcher or runbook.
    assert_contains "$out" "not by cctrl: start the primary tmux server from Terminal (see docs/tmux-second-server.md)"
    assert_not_contains "$out" "launchctl"
    assert_not_contains "$out" "homelab"
    assert_not_contains "$out" ".command"
    [[ ! -e "$SRV2_NEW" ]] || fail "a refused new-session created the primary socket"
    # Old tmux (no -N): the pre-check alone still refuses.
    rc=0; out="$(cctrl_source_eval '_TMUX_HAS_N=no; tmux new-session -d -s srv2-nope "sleep 5"' 2>&1)" || rc=$?
    [[ "$rc" -eq 69 && ! -e "$SRV2_NEW" ]] || fail "the no -N fallback started or did not refuse: rc $rc: $out"
    # The exec/argv path carries -N (fails closed even without the check).
    out="$(cctrl_source_eval '_tmux_argv new-session -d -s q; printf "%s|" "${_TMUX_ARGV[@]}"')"
    [[ "$out" == "tmux|-N|-S|$SRV2_NEW|new-session|-d|-s|q|" ]] || fail "_tmux_argv new-session lacks -N: $out"
    # The hint is overridable (env, then config), so cctrl stays generic.
    out="$(CCTRL_TMUX_PRIMARY_START_HINT='run my-starter' cctrl_source_eval 'tmux new-session -d -s q' 2>&1 || true)"
    assert_contains "$out" "not by cctrl: run my-starter"
    printf '{"tmuxPrimaryStartHint":"cfg-starter"}\n' > "$SRV2_DIR/hint.json"
    out="$(CCTRL_CONFIG_LOCAL="$SRV2_DIR/hint.json" cctrl_source_eval 'tmux new-session -d -s q' 2>&1 || true)"
    assert_contains "$out" "not by cctrl: cfg-starter"
    # A site hint (launchctl + .command + runbook, as in the docs example) is printed verbatim.
    printf '%s\n' '{"tmuxPrimaryStartHint":"launchctl kickstart gui/$(id -u)/com.example.fleet-tmux, or double-click ~/x.command; runbook ~/r.md"}' > "$SRV2_DIR/hint2.json"
    out="$(CCTRL_CONFIG_LOCAL="$SRV2_DIR/hint2.json" cctrl_source_eval 'tmux new-session -d -s q' 2>&1 || true)"
    assert_contains "$out" 'not by cctrl: launchctl kickstart gui/$(id -u)/com.example.fleet-tmux, or double-click ~/x.command; runbook ~/r.md'
    # cctrl start refuses before writing metadata, and starts nothing.
    make_fake_agent "$SRV2_DIR/codex" codex
    mkdir -p "$SRV2_DIR/srv2-dead"
    local meta_dir meta_before
    meta_dir="$(dirname "$(cctrl_source_eval '_session_metadata_file probe-name')")"
    meta_before="$(ls -A "$meta_dir" 2>/dev/null | LC_ALL=C sort || true)"
    rc=0; out="$(cd "$SRV2_DIR/srv2-dead" && PATH="$SRV2_DIR:$PATH" "$ROOT/cctrl" start --agent codex -m hi 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "cctrl start succeeded with the primary down: $out"
    assert_contains "$out" "cctrl will not start it"
    [[ ! -e "$SRV2_NEW" ]] || fail "cctrl start created the primary socket"
    [[ "$(ls -A "$meta_dir" 2>/dev/null | LC_ALL=C sort || true)" == "$meta_before" ]] || fail "start wrote session metadata before refusing"
    # Read paths never start it either.
    cctrl_source_eval 'tmux list-sessions; tmux has-session -t =x; tmux display-message -p -t =x: x; _tmux_server_report; _tmux_route_cache_prime' >/dev/null 2>&1 || true
    [[ ! -e "$SRV2_NEW" ]] || fail "a read path created the primary socket"
    # Primary up: new-session lands there.
    "$tt" -S "$SRV2_NEW" new-session -d -s fleet-anchor 'sleep 120'
    cctrl_source_eval 'tmux new-session -d -s srv2-yes "sleep 120"' || fail "new-session on a live primary failed"
    "$tt" -S "$SRV2_NEW" has-session -t '=srv2-yes' 2>/dev/null || fail "new-session did not land on the live primary"
    echo "ok: cctrl never starts the primary tmux server (refusal, -N, fallback, hint override)"
)

test_tmux_placeholder_sessions() (
    # N5: fleet-anchor keeps the fleet server alive and is never a worker.
    _srv2_setup
    trap _srv2_cleanup EXIT
    local tt="$SRV2_TT" out rc
    "$tt" -S "$SRV2_NEW" new-session -d -s fleet-anchor 'sleep 120'
    "$tt" -S "$SRV2_OLD" new-session -d -s ph-old 'sleep 120'
    export CCTRL_TMUX_SERVER=fleet
    out="$("$ROOT/cctrl" session ls --json 2>/dev/null)"
    jq -e 'map(.name) == ["ph-old"]' <<< "$out" >/dev/null || fail "session ls --json lists the placeholder: $out"
    out="$("$ROOT/cctrl" session ls 2>/dev/null)"
    assert_not_contains "$out" "fleet-anchor"
    assert_contains "$out" "fleet [primary] 0 session(s)"
    out="$("$ROOT/cctrl" session servers --json)"
    jq -e --arg p "$SRV2_NEW" '.servers[] | select(.socket==$p) | .alive and .sessions==0' <<< "$out" >/dev/null \
        || fail "session servers counts the placeholder: $out"
    out="$(cctrl_source_eval '_session_list --peer-lite' 2>/dev/null)"
    assert_not_contains "$out" "fleet-anchor"
    out="$("$ROOT/cctrl" session prune --older-than 0s --json 2>/dev/null)"
    assert_not_contains "$out" "fleet-anchor"
    # Task catalogue (so snapshot and task ls): no placeholder row.
    out="$(cctrl_source_eval '_task_tmux_rows_json_readonly')"
    jq -e '.status == "available" and ([.rows[].name] == ["ph-old"])' <<< "$out" >/dev/null || fail "task catalogue carries the placeholder: $out"
    # session doctor never looks at it.
    out="$(cctrl_source_eval '_session_agent_cmd() { echo "saw:$1" >&2; }; _session_doctor --json >/dev/null || true' 2>&1)"
    assert_contains "$out" "saw:ph-old"
    assert_not_contains "$out" "saw:fleet-anchor"
    # attach: the picker never picks it (ph-old is the only offer, so it attaches
    # straight away); a partial name skips it; its exact name still attaches.
    out="$(cctrl_source_eval '_tmux_exec() { echo "exec:$*"; exit 0; }; _session_attach __picker__' </dev/null 2>&1)"
    [[ "$out" == "exec:attach-session -t =ph-old" ]] || fail "attach picker offered the placeholder: $out"
    rc=0; out="$(cctrl_source_eval '_tmux_exec() { echo "exec:$*"; exit 0; }; _session_attach anchor' </dev/null 2>&1)" || rc=$?
    assert_not_contains "$out" "exec:"
    assert_not_contains "$out" "fleet-anchor"
    out="$(cctrl_source_eval '_tmux_exec() { echo "exec:$*"; exit 0; }; _session_attach fleet-anchor' </dev/null 2>&1)"
    [[ "$out" == "exec:attach-session -t =fleet-anchor" ]] || fail "attach by the placeholder's exact name failed: $out"
    rc=0; out="$("$ROOT/cctrl" session kill fleet-anchor 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "kill of the placeholder: rc $rc (want 75): $out"
    assert_contains "$out" "server keeper"
    rc=0; out="$("$ROOT/cctrl" session close fleet-anchor --now 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "close of the placeholder: rc $rc (want 75): $out"
    assert_contains "$out" "server keeper"
    rc=0; out="$("$ROOT/cctrl" session stop fleet-anchor 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "stop of the placeholder: rc $rc: $out"
    "$tt" -S "$SRV2_NEW" has-session -t '=fleet-anchor' 2>/dev/null || fail "the placeholder was killed without --force"
    # Never launched into; config and env replace the default list.
    out="$(cctrl_source_eval '_tmux_is_placeholder fleet-anchor && echo yes; _tmux_is_placeholder ph-old || echo no')"
    [[ "$out" == $'yes\nno' ]] || fail "placeholder check is wrong: $out"
    printf '{"tmuxPlaceholderSessions":["keeper-a","keeper b"]}\n' > "$SRV2_DIR/ph.json"
    out="$(CCTRL_CONFIG_LOCAL="$SRV2_DIR/ph.json" cctrl_source_eval '_tmux_is_placeholder "keeper b" && _tmux_is_placeholder keeper-a && ! _tmux_is_placeholder fleet-anchor && echo cfg-ok')"
    [[ "$out" == cfg-ok ]] || fail "tmuxPlaceholderSessions not honoured: $out"
    out="$(CCTRL_TMUX_PLACEHOLDER_SESSIONS="" cctrl_source_eval '_tmux_is_placeholder fleet-anchor || echo none')"
    [[ "$out" == none ]] || fail "an empty CCTRL_TMUX_PLACEHOLDER_SESSIONS must mean none: $out"
    # Routing off: no placeholder logic at all (unset = as before).
    out="$(env -u CCTRL_TMUX_SERVER "$BASH" -c 'CCTRL_NO_MAIN=1 source "$0"; _tmux_is_placeholder fleet-anchor || echo off' "$ROOT/cctrl")"
    [[ "$out" == off ]] || fail "placeholder logic active with routing off: $out"
    # --force kills it.
    "$ROOT/cctrl" session kill fleet-anchor --force >/dev/null 2>&1 || fail "kill --force of the placeholder failed"
    "$tt" -S "$SRV2_NEW" has-session -t '=fleet-anchor' 2>/dev/null && fail "kill --force left the placeholder"
    echo "ok: placeholder sessions are hidden, uncounted, unpruned and refused without --force"
)

test_tmux_placeholder_not_restored_into() {
    # N5: a snapshot row naming a placeholder is never restored into.
    local root="$TMPDIR/srv2-ph-restore" data="$TMPDIR/srv2-ph-restore/data" snapshots="$TMPDIR/srv2-ph-restore/snapshots"
    local host="0123456789abcdef0123456789abcdef" plan out
    mkdir -p "$data" "$snapshots"
    printf '%s\n' "$host" > "$data/host-id"
    printf '{"schema_version":1,"status":"available","observed_at":"2026-11-10T10:00:00Z","source_cursor":"p","processes":[],"error":null}\n' > "$root/process.json"
    printf '{"schema_version":1,"kind":"codex_reconcile_result_v1","records":[],"errors":[]}\n' > "$root/codex.json"
    row() { printf '{"provider":"claude","provider_task_id":"%s","host_id":"%s","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"%s","tmux_session":"%s","action_capabilities":{"tmux_attach":{"supported":true}}}' "$1" "$host" "$1" "$2"; }
    printf '{"schema_version":2,"host_id":"%s","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[%s,%s]}\n' \
        "$host" "$(row c-anchor fleet-anchor)" "$(row c-work TMUX--work)" > "$root/catalogue.json"
    printf '[{"name":"fleet-anchor","agent":"claude","session_id":"c-anchor","dir":"/tmp/x"},{"name":"TMUX--work","agent":"claude","session_id":"c-work","dir":"/tmp/x"}]\n' > "$root/sessions.json"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" \
      CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$snapshots" --json)" \
      || fail "snapshot failed: $out"
    jq '(.rows[].action_capabilities.tmux_attach)={supported:false,reason:"no-live-cctrl-tmux-owner"}' "$root/catalogue.json" > "$root/current.json"
    plan="$(CCTRL_TMUX_SERVER="$CCTRL_TEST_TMUX_TMPDIR/ph-dead/fleet" CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
      CCTRL_RESTORE_CATALOGUE_FILE="$root/current.json" CCTRL_RESTORE_PROCESS_FILE="$root/process.json" \
      CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$root/codex.json" CCTRL_RESTORE_LAUNCH_LOG="$root/launch.log" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json \
      | jq -c '[.plan[] | {provider_task_id, disposition, reason}] | sort_by(.provider_task_id)')"
    jq -e '.[] | select(.provider_task_id=="c-anchor") | .disposition != "restore" and (.reason | contains("server keeper"))' <<< "$plan" >/dev/null \
        || fail "a placeholder row would be restored into: $plan"
    jq -e '.[] | select(.provider_task_id=="c-work") | .disposition == "restore"' <<< "$plan" >/dev/null \
        || fail "a normal row lost its restore: $plan"
    echo "ok: restore never restores into a placeholder session"
}

test_tmux_server_ambiguous_names() (
    # N2: a name on two servers is refused by destructive actions; a forced
    # server (self-close) only ever touches its own copy.
    _srv2_setup
    trap _srv2_cleanup EXIT
    local tt="$SRV2_TT" out rc
    "$tt" -S "$SRV2_NEW" new-session -d -s fleet-anchor 'sleep 120'
    "$tt" -S "$SRV2_NEW" new-session -d -s dup 'sleep 120'
    "$tt" -S "$SRV2_OLD" new-session -d -s dup 'sleep 120'
    export CCTRL_TMUX_SERVER=fleet
    rc=0; out="$("$ROOT/cctrl" session kill dup 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "kill of a duplicate name: rc $rc (want 75): $out"
    assert_contains "$out" "exists on 2 tmux servers"
    assert_contains "$out" "fleet ($SRV2_NEW)"
    assert_contains "$out" "default ($SRV2_OLD)"
    rc=0; out="$("$ROOT/cctrl" session close dup --force --now 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "close of a duplicate name: rc $rc: $out"
    assert_contains "$out" "exists on 2 tmux servers"
    "$tt" -S "$SRV2_NEW" has-session -t '=dup' && "$tt" -S "$SRV2_OLD" has-session -t '=dup' \
        || fail "a refused action killed a copy"
    # Forced server: calls about NAME go there; calls about other names route normally.
    out="$(cctrl_source_eval '_tmux_with_server "$1" dup tmux display-message -p -t "=dup:" "#{socket_path}"; _tmux_with_server "$1" dup tmux display-message -p -t "=fleet-anchor:" "#{socket_path}"' "$SRV2_OLD")"
    [[ "$out" == "$SRV2_OLD"$'\n'"$SRV2_NEW" ]] || fail "forced-server routing is wrong: $out"
    out="$(cctrl_source_eval 'tmux display-message -p -t "=dup:" "#{socket_path}"')"
    [[ "$out" == "$SRV2_NEW" ]] || fail "unforced duplicate should resolve primary first: $out"
    # NIT-4: doctor --fix realign, paste (peer delivery and say) and /rc repair
    # refuse a duplicate name and send nothing (the tmux log shows no call).
    rc=0; out="$(cctrl_source_eval '_launch_detached() { echo LAUNCHED; }; _session_realign dup /tmp sid-1 ""' 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "realign of a duplicate name: rc $rc (want 75): $out"
    assert_contains "$out" "refusing to realign it by name"
    assert_not_contains "$out" "LAUNCHED"
    "$tt" -S "$SRV2_NEW" has-session -t '=dup' && "$tt" -S "$SRV2_OLD" has-session -t '=dup' || fail "a refused realign killed a copy"
    out="$(cctrl_source_eval '_tmux_run_with_timeout() { echo "SENT:$*"; return 0; }; _tmux_run_stdin_with_timeout() { echo "SENT:$*"; return 0; }
        r=0; _peer_tmux_paste dup buf-x payload true || r=$?; echo "peer-rc=$r reason=$PEER_DELIVER_REASON"
        r=0; _session_tmux_paste dup buf-y payload true || r=$?; echo "say-rc=$r reason=$SESSION_SAY_REASON"' 2>&1)"
    assert_not_contains "$out" "SENT:"
    assert_contains "$out" "peer-rc=1 reason=cctrl: session 'dup' exists on 2 tmux servers"
    assert_contains "$out" "say-rc=1 reason=cctrl: session 'dup' exists on 2 tmux servers"
    rc=0; out="$(cctrl_source_eval 'tmux() { echo "SENT:$*"; }; _session_repair_bridge dup' 2>&1)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "/rc repair of a duplicate name: rc $rc (want 75): $out"
    assert_not_contains "$out" "SENT:"
    # A unique name still pastes (the refusal is only for duplicates).
    out="$(cctrl_source_eval '_tmux_run_with_timeout() { echo "SENT:$*"; return 0; }; _tmux_run_stdin_with_timeout() { echo "SENT:$*"; return 0; }
        r=0; _session_tmux_paste fleet-anchor buf-z payload false || r=$?; echo "rc=$r"' 2>&1)"
    assert_contains "$out" "SENT:paste-buffer -p -r -b buf-z -t =fleet-anchor:"
    assert_contains "$out" "rc=0"
    echo "ok: duplicate session names across servers are refused; forced server stays on its copy"
)

test_tmux_server_route_cache_and_paths() (
    # N4 cache, N6 physical paths, N7 extras split, N8 stop-exact pin restore,
    # N1 timeout wrapper kills the real client.
    _srv2_setup
    trap _srv2_cleanup EXIT
    local tt="$SRV2_TT" out rc
    "$tt" -S "$SRV2_NEW" new-session -d -s fleet-anchor 'sleep 120'
    "$tt" -S "$SRV2_OLD" new-session -d -s c-old 'sleep 120'
    export CCTRL_TMUX_SERVER=fleet
    # N4: primed map routes without probes; kill-session drops it; misses probe live.
    out="$(cctrl_source_eval '_tmux_route_cache_prime; _tmux_locate_into c-old && echo "hit=$_TMUX_LOC_RESULT"
        # A name created after priming is still found (live probe on a miss).
        command tmux -S "$1" new-session -d -s c-late "sleep 120"
        _tmux_locate_into c-late && echo "late=$_TMUX_LOC_RESULT"
        tmux kill-session -t "=c-late"; echo "at=$_TMUX_LOC_AT"' "$SRV2_OLD")"
    assert_contains "$out" "hit=$SRV2_OLD"
    assert_contains "$out" "late=$SRV2_OLD"
    assert_contains "$out" "at=-1"
    # A stale map entry expires with the TTL.
    out="$(CCTRL_TMUX_ROUTE_CACHE_SECONDS=0 cctrl_source_eval '_TMUX_LOC_CACHE=$'"'"'c-old\t/nowhere\n'"'"'; _TMUX_LOC_AT=$((SECONDS - 2)); _TMUX_LOC_KEY="$_TMUX_SRV_KEY"; _tmux_locate_into c-old; echo "$_TMUX_LOC_RESULT"')"
    [[ "$out" == "$SRV2_OLD" ]] || fail "an expired route cache entry was used: $out"
    out="$(cctrl_source_eval '_TMUX_LOC_CACHE=$'"'"'c-old\t/nowhere\n'"'"'; _TMUX_LOC_AT=$SECONDS; _TMUX_LOC_KEY="$_TMUX_SRV_KEY"; _tmux_locate_into c-old; echo "$_TMUX_LOC_RESULT"')"
    [[ "$out" == /nowhere ]] || fail "a fresh route cache entry was not used: $out"

    # N6: a path value through a symlinked dir is the physical socket, and the
    # $TMUX spelling of the same server is not listed twice.
    ln -s "$SRV2_SOCKDIR" "$SRV2_DIR/link"
    out="$(CCTRL_TMUX_SERVER="$SRV2_DIR/link/fleet" TMUX="$SRV2_NEW,1,0" cctrl_source_eval 'echo "$_CCTRL_TMUX_PRIMARY"; _tmux_servers')"
    [[ "$(printf '%s\n' "$out" | head -1)" == "$SRV2_NEW" ]] || fail "path tmuxServer not resolved to the physical path: $out"
    [[ "$(printf '%s\n' "$out" | grep -cxF "$SRV2_NEW")" -eq 2 ]] || fail "one server listed twice (or not at all): $out"
    out="$(CCTRL_TMUX_SERVER="$SRV2_DIR/link/fleet" TMUX="$SRV2_DIR/link/default,1,0" cctrl_source_eval '_tmux_servers')"
    [[ "$out" == "$SRV2_NEW"$'\n'"$SRV2_OLD"$'\n' || "$out" == "$SRV2_NEW"$'\n'"$SRV2_OLD" ]] || fail "servers not deduplicated by physical socket: $out"

    # N7: extras split on commas only: no globbing, spaces kept.
    mkdir -p "$SRV2_DIR/globdir"; : > "$SRV2_DIR/globdir/aa"; : > "$SRV2_DIR/globdir/bb"
    out="$(cd "$SRV2_DIR/globdir" && CCTRL_TMUX_EXTRA_SERVERS='/p q/s1, *,  old2 ' cctrl_source_eval 'printf "%s" "$_CCTRL_TMUX_EXTRA"')"
    [[ "$out" == "/p q/s1"$'\n'"$SRV2_SOCKDIR/*"$'\n'"$SRV2_SOCKDIR/old2"$'\n' || "$out" == "/p q/s1"$'\n'"$SRV2_SOCKDIR/*"$'\n'"$SRV2_SOCKDIR/old2" ]] \
        || fail "tmuxExtraServers split is wrong: $out"

    # N8: stop-exact restores the previous pin (stale id on the old server).
    "$ROOT/cctrl" session ls --json >/dev/null 2>&1 || true
    local old_id
    old_id="$("$tt" -S "$SRV2_OLD" show-options -sqv @cctrl_server_instance_id 2>/dev/null || true)"
    [[ "$old_id" =~ ^[0-9a-f]{32}$ ]] || fail "old server has no instance id: $old_id"
    out="$(cctrl_source_eval '_CCTRL_TMUX_PIN=prev-pin; _session_stop_exact c-old --execution-id "tmux-v1:$1:1:1:\$999" --json >/dev/null 2>&1 || true; echo "$_CCTRL_TMUX_PIN"' "$old_id")"
    [[ "$out" == prev-pin ]] || fail "stop-exact did not restore the previous pin: $out"

    # N1: with routing on, a timed-out call kills the real tmux client.
    printf '#!/usr/bin/env bash\ncase " $* " in *" display-message "*) echo $$ > %q; exec sleep 30 ;; esac\nexec %q "$@"\n' \
        "$SRV2_DIR/hung.pid" "$tt" > "$SRV2_DIR/tmux"
    chmod +x "$SRV2_DIR/tmux"
    # Robust under load (BLOCKING-1): a 2 s budget, a primed route map, and
    # the route is resolved before the fork, so the job only execs the client.
    rc=0
    PATH="$SRV2_DIR:$PATH" CCTRL_TMUX_TIMEOUT_SECONDS=2 cctrl_source_eval '_tmux_route_cache_prime; _tmux_run_with_timeout display-message -p -t "=c-old:" x' >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 124 ]] || fail "timeout wrapper rc $rc (want 124)"
    local hung="" w
    # shellcheck disable=SC2034 # loop counter, not read
    for w in 1 2 3 4 5 6 7 8 9 10; do
        hung="$(cat "$SRV2_DIR/hung.pid" 2>/dev/null || true)"
        [[ "$hung" =~ ^[0-9]+$ ]] && break
        sleep 0.2
    done
    [[ "$hung" =~ ^[0-9]+$ ]] || fail "the hung client never ran"
    sleep 0.2
    if kill -0 "$hung" 2>/dev/null; then kill "$hung" 2>/dev/null || true; fail "timeout left the tmux client running (pid $hung)"; fi
    # The background job is the client itself: the route is resolved in the
    # caller (no probes after the fork), so even an unprimed call execs at once.
    rm -f "$SRV2_DIR/hung.pid"
    out="$(PATH="$SRV2_DIR:$PATH" CCTRL_TMUX_TIMEOUT_SECONDS=2 cctrl_source_eval '_tmux_timeout_argv 2 display-message -p -t "=c-old:" x; printf "%s|" "${_TMUX_ARGV[@]}"; echo "probe=${_TMUX_PROBE_SECS:-unset}"')"
    [[ "$out" == "tmux|-S|$SRV2_OLD|display-message|-p|-t|=c-old:|x|probe=unset" ]] || fail "_tmux_timeout_argv resolved wrongly or leaked the probe bound: $out"
    # The deadline never fires early: a 1 s budget still lets a 0.6 s call finish.
    printf '#!/usr/bin/env bash\ncase " $* " in *" display-message "*) sleep 0.6; echo slow-ok; exit 0 ;; esac\nexec %q "$@"\n' "$tt" > "$SRV2_DIR/tmux"
    out="$(PATH="$SRV2_DIR:$PATH" CCTRL_TMUX_TIMEOUT_SECONDS=1 cctrl_source_eval '_tmux_route_cache_prime; _tmux_run_with_timeout display-message -p -t "=c-old:" x && echo "rc0 $TMUX_RUN_OUTPUT"')" || true
    [[ "$out" == "rc0 slow-ok" ]] || fail "a 1 s timeout fired before a 0.6 s call finished: $out"
    # N4: CCTRL_TMUX_ROUTE_CACHE_SECONDS=0 turns the map off (a fresh entry is not used, prime stores nothing).
    out="$(CCTRL_TMUX_ROUTE_CACHE_SECONDS=0 cctrl_source_eval '_TMUX_LOC_CACHE=$'"'"'c-old\t/nowhere\n'"'"'; _TMUX_LOC_AT=$SECONDS; _TMUX_LOC_KEY="$_TMUX_SRV_KEY"; _tmux_locate_into c-old; echo "$_TMUX_LOC_RESULT"; _tmux_route_cache_prime; echo "at=$_TMUX_LOC_AT"')"
    [[ "$out" == "$SRV2_OLD"$'\n'"at=-1" ]] || fail "CCTRL_TMUX_ROUTE_CACHE_SECONDS=0 did not disable the route map: $out"
    echo "ok: route cache, physical sockets, extras split, stop-exact pin restore, timeout kills the client"
)

run_codex_ownership_matrix_paths() {
    local fixture="$ROOT/tests/fixtures/codex-ownership-matrix.json" path
    while IFS= read -r path; do
        case "$path" in
            cctrl-terminal-worker)
                _run_test test_detached_arg_parsing
                _run_test test_start_defaults_to_tmux
                _run_test test_codex_handoff_state_machine
                ;;
            cctrl-app-owned)
                _run_test test_app_owned_launch
                ;;
            native-app)
                _run_test test_codex_lifecycle_ingestion
                _run_test test_codex_reconcile_ownership_evidence
                _run_test test_task_inventory_provider_neutral_readonly
                ;;
            *) fail "unknown ownership-matrix path: $path" ;;
        esac
    done < <(jq -r '.paths[].path' "$fixture")
}

# --- Plan 116 A0: one path resolver, private modes, config default ---------

# A fixture cctrl tree for the A0 tests: cctrl, lib/, hooks/, share/ and an
# empty data/ and costs/, with a physical (resolved) path in _A0_TREE.
_a0_tree() { # dir
    local dir="$1"
    rm -rf "$dir"
    mkdir -p "$dir/lib" "$dir/hooks" "$dir/share" "$dir/data" "$dir/costs" "$dir/plugins"
    cp "$ROOT/cctrl" "$dir/cctrl"
    chmod +x "$dir/cctrl"
    cp -R "$ROOT/lib/." "$dir/lib/"
    cp -R "$ROOT/hooks/." "$dir/hooks/"
    cp "$ROOT/share/config.default.json" "$dir/share/config.default.json"
    _A0_TREE="$(cd -P "$dir" && pwd -P)"
}

# The shell resolver's key=value output for the tree in $1 under the bash in
# $2, in a clean environment plus the assignments in $3 (one string).
_a0_shell_kv() { # root bash "assignments"
    local root="$1" sh="$2" row="$3"
    # shellcheck disable=SC2086
    env -i PATH="$PATH" HOME="$_A0_HOME" $row "$sh" -c \
        'source "$1"; _cctrl_paths_resolve "$2"; _cctrl_paths_kv; printf "env_runtime_mode=%s\n" "${CCTRL_RUNTIME_MODE-unset}"' \
        _ "$ROOT/lib/paths.sh" "$root"
}

_a0_py_kv() { # root "assignments"
    local root="$1" row="$2"
    # shellcheck disable=SC2086
    env -i PATH="$PATH" HOME="$_A0_HOME" $row python3 -c '
import os, sys
sys.path.insert(0, sys.argv[1])
import paths
p = paths.resolve(sys.argv[2])
for k in paths.KEYS:
    print("%s=%s" % (k, p[k]))
print("env_runtime_mode=%s" % os.environ.get("CCTRL_RUNTIME_MODE", "unset"))
' "$ROOT/lib" "$root"
}

_a0_kv_get() { # kv-text key
    printf '%s\n' "$1" | sed -n "s/^$2=//p"
}

test_paths_resolver_matrix() {
    # Plan 116 A0: each override x installed vs checkout x bash 3.2 and 5. The
    # shell and the Python resolvers must agree on every row, and the rules
    # the plan names hold (layout rule only in installed mode, CCTRL_DATA_DIR
    # governs the session family, no env signal for the mode).
    local base="$TMPDIR/a0-matrix"
    rm -rf "$base"
    mkdir -p "$base/home"
    _a0_tree "$base/tree"
    local tree="$_A0_TREE"
    _A0_HOME="$(cd -P "$base/home" && pwd -P)"
    local st
    for st in l2 l2c l20 l1 mig plain; do mkdir -p "$base/st-$st/data" "$base/st-$st/costs"; done
    printf '{"layout":2,"moved_at":"2026-11-11T00:00:00Z"}\n' > "$base/st-l2/data/LAYOUT"
    printf '{ "layout" : 2 }\n' > "$base/st-l2c/costs/LAYOUT"
    printf '{"layout":20}\n' > "$base/st-l20/data/LAYOUT"
    printf '{"layout":1}\n' > "$base/st-l1/data/LAYOUT"
    printf '{"pid":1}\n' > "$base/st-mig/.migrating"

    local -a rows=(
        ""
        "CCTRL_DATA_DIR=$base/d"
        "CCTRL_COSTS_DIR=$base/c"
        "CCTRL_STATE_DIR=$base/st-plain"
        "CCTRL_STATE_DIR=relative/state"
        "XDG_STATE_HOME=$base/xs"
        "XDG_STATE_HOME=relative-xs"
        "CCTRL_SESSION_METADATA_DIR=$base/sm"
        "CCTRL_DATA_DIR=$base/d CCTRL_SESSION_METADATA_DIR=$base/sm2"
        "CCTRL_HOST_ID_FILE=$base/hid"
        "CCTRL_HOSTS_FILE=$base/hosts.json"
        "CCTRL_SHORTCUTS_FILE=$base/shortcuts.json"
        "CCTRL_CONFIG_LOCAL=$base/local.json"
        "CCTRL_USER_CONFIG=$base/user.json"
        "XDG_CONFIG_HOME=$base/xc"
        "XDG_CONFIG_HOME=relative-xc"
        "CCTRL_NEEDS_ME_SNAPSHOT=$base/nm.json"
        "HOME="
        "CCTRL_RUNTIME_MODE=installed"
        "CCTRL_STATE_DIR=$base/st-l2"
        "CCTRL_STATE_DIR=$base/st-l2 CCTRL_DATA_DIR=$base/d"
        "CCTRL_STATE_DIR=$base/st-l2c"
        "CCTRL_STATE_DIR=$base/st-l20"
        "CCTRL_STATE_DIR=$base/st-l1"
        "CCTRL_STATE_DIR=$base/st-mig"
    )
    local -a shells=("$BASH")
    if [[ -x /bin/bash && "$(cd -P /bin && pwd -P)/bash" != "$BASH" ]]; then shells+=(/bin/bash); fi
    local mode row sh shell_kv py_kv n=0 got
    for mode in checkout installed; do
        if [[ "$mode" == installed ]]; then : > "$tree/.installed"; else rm -f "$tree/.installed"; fi
        for row in "${rows[@]}"; do
            py_kv="$(_a0_py_kv "$tree" "$row")"
            for sh in "${shells[@]}"; do
                shell_kv="$(_a0_shell_kv "$tree" "$sh" "$row")"
                [[ "$shell_kv" == "$py_kv" ]] || fail "shell ($sh) and Python resolvers disagree ($mode, row '$row'):
$(diff <(printf '%s\n' "$shell_kv") <(printf '%s\n' "$py_kv"))"
                n=$((n + 1))
            done
            [[ "$(_a0_kv_get "$py_kv" mode)" == "$mode" ]] || fail "mode is not $mode for row '$row'"
            [[ "$(_a0_kv_get "$py_kv" env_runtime_mode)" == unset ]] || fail "CCTRL_RUNTIME_MODE survived the resolver (row '$row')"
            case "$row" in
                "CCTRL_STATE_DIR=$base/st-l2")
                    if [[ "$mode" == installed ]]; then
                        [[ "$(_a0_kv_get "$py_kv" store_data_dir)" == "$base/st-l2/data" ]] || fail "installed layout 2 did not use the state data dir"
                        [[ "$(_a0_kv_get "$py_kv" data_layout)" == 2 ]] || fail "data_layout is not 2"
                        [[ "$(_a0_kv_get "$py_kv" shortcuts_file)" == "$base/st-l2/data/shortcuts.json" ]] || fail "shortcuts did not follow layout 2"
                    else
                        [[ "$(_a0_kv_get "$py_kv" store_data_dir)" == "$tree/data" ]] || fail "a checkout must keep its own data/ under layout 2 (Q2)"
                    fi
                    [[ "$(_a0_kv_get "$py_kv" costs_dir)" == "$tree/costs" ]] || fail "a data marker must not move costs"
                    ;;
                "CCTRL_STATE_DIR=$base/st-l2 CCTRL_DATA_DIR=$base/d")
                    [[ "$(_a0_kv_get "$py_kv" data_dir)" == "$base/d" ]] || fail "CCTRL_DATA_DIR must win over layout 2"
                    ;;
                "CCTRL_STATE_DIR=$base/st-l2c")
                    got="$(_a0_kv_get "$py_kv" costs_dir)"
                    if [[ "$mode" == installed ]]; then [[ "$got" == "$base/st-l2c/costs" ]] || fail "installed costs layout 2 not used: $got"
                    else [[ "$got" == "$tree/costs" ]] || fail "checkout costs moved: $got"; fi
                    ;;
                "CCTRL_STATE_DIR=$base/st-l20"|"CCTRL_STATE_DIR=$base/st-l1")
                    [[ "$(_a0_kv_get "$py_kv" data_layout)" == 1 ]] || fail "marker '$row' must not read as layout 2"
                    ;;
                "CCTRL_STATE_DIR=$base/st-mig")
                    [[ "$(_a0_kv_get "$py_kv" migrating)" == 1 ]] || fail "the .migrating sentinel was not reported"
                    ;;
                "CCTRL_STATE_DIR=relative/state")
                    [[ "$(_a0_kv_get "$py_kv" state_root)" == "$_A0_HOME/.local/state/cctrl" ]] || fail "a relative CCTRL_STATE_DIR must be ignored"
                    ;;
                "CCTRL_DATA_DIR=$base/d")
                    [[ "$(_a0_kv_get "$py_kv" sessions_dir)" == "$base/d/sessions" ]] || fail "SESSION_METADATA_DIR must derive from CCTRL_DATA_DIR"
                    [[ "$(_a0_kv_get "$py_kv" host_id_file)" == "$base/d/host-id" ]] || fail "host-id must derive from CCTRL_DATA_DIR"
                    [[ "$(_a0_kv_get "$py_kv" snapshots_dir)" == "$base/d/snapshots" ]] || fail "snapshots must derive from CCTRL_DATA_DIR"
                    [[ "$(_a0_kv_get "$py_kv" shortcuts_file)" == "$tree/data/shortcuts.json" ]] || fail "shortcuts stay in the store's data dir"
                    ;;
                "")
                    [[ "$(_a0_kv_get "$py_kv" audit_dir)" == "$_A0_HOME/.local/state/cctrl/audit" ]] || fail "audit_dir is not <state root>/audit"
                    [[ "$(_a0_kv_get "$py_kv" config_default)" == "$tree/share/config.default.json" ]] || fail "config_default is not share/"
                    [[ "$(_a0_kv_get "$py_kv" migrating)" == 0 ]] || fail "migrating without a sentinel"
                    ;;
            esac
        done
    done
    rm -f "$tree/.installed"
    echo "ok: shell and Python resolvers agree on $n path-matrix rows (${#rows[@]} overrides x installed/checkout x ${#shells[@]} bash)"
}

test_paths_embedded_copy_matches() {
    # cctrl runs as one file, so it embeds lib/paths.sh verbatim. The copy
    # and the file must never differ, and nothing else in cctrl or the hooks
    # builds a data or costs path by hand (plan 116 A0: one resolver).
    local copy="$TMPDIR/a0-embedded-paths.sh"
    awk '/^# >>> lib\/paths\.sh/{f=1; next} /^# <<< lib\/paths\.sh/{f=0} f' "$ROOT/cctrl" > "$copy"
    [[ -s "$copy" ]] || fail "no embedded lib/paths.sh block in cctrl"
    cmp -s "$copy" "$ROOT/lib/paths.sh" || fail "cctrl's embedded resolver differs from lib/paths.sh:
$(diff "$copy" "$ROOT/lib/paths.sh" | head -20)"
    local hits
    hits="$(grep -nE '(SCRIPT_DIR|CCTRL_DIR|_cctrl_dir\))/(data|costs)\b' \
        "$ROOT/cctrl" "$ROOT/hooks/statusline.sh" "$ROOT/completions/_cctrl" 2>/dev/null \
        | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' \
        | grep -vF '_CCTRL_P_STORE_DATA_DIR="$CCTRL_DIR/data"' || true)"
    [[ -z "$hits" ]] || fail "a data/costs path is built outside the resolver:
$hits"
    grep -q 'import paths' "$ROOT/hooks/session-log.py" || fail "session-log.py does not import the resolver"
    grep -q 'import paths' "$ROOT/plugins/cctrl-ports" || fail "cctrl-ports does not import the resolver"
    echo "ok: cctrl embeds lib/paths.sh verbatim and builds no data path by hand"
}

test_paths_command_reports_mode_and_paths() {
    local out
    out="$("$ROOT/cctrl" paths --json)"
    [[ "$(jq -r .mode <<< "$out")" == checkout ]] || fail "cctrl paths --json mode is not checkout: $out"
    [[ "$(jq -r .data_dir <<< "$out")" == "$CCTRL_DATA_DIR" ]] || fail "cctrl paths ignores CCTRL_DATA_DIR"
    [[ "$(jq -r .sessions_dir <<< "$out")" == "$CCTRL_SESSION_METADATA_DIR" ]] || fail "cctrl paths ignores CCTRL_SESSION_METADATA_DIR"
    [[ "$(jq -r .test_mode <<< "$out")" == false ]] || fail "the suite must not be in test mode by default"
    [[ "$(jq -r '.modes | type' <<< "$out")" == object ]] || fail "no modes object"
    out="$("$ROOT/cctrl" paths)"
    grep -Eq '^mode +checkout$' <<< "$out" || fail "cctrl paths text has no mode line: $out"
    assert_contains "$out" "audit_dir"
    local rc=0
    "$ROOT/cctrl" paths --bogus >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "cctrl paths --bogus should exit 64 (got $rc)"
    echo "ok: cctrl paths [--json] reports the mode, the resolved paths and their modes"
}

test_paths_runtime_mode_env_is_ignored_and_not_inherited() {
    # Review S6: no env signal. A checkout run with CCTRL_RUNTIME_MODE=installed
    # in its env still resolves "checkout", and children of an installed run
    # do not carry the variable.
    local base="$TMPDIR/a0-mode" out
    _a0_tree "$base/tree"
    local tree="$_A0_TREE"
    cat > "$tree/plugins/cctrl-envdump" <<'SH'
#!/bin/sh
printf 'child=%s\n' "${CCTRL_RUNTIME_MODE-unset}"
SH
    chmod +x "$tree/plugins/cctrl-envdump"
    out="$(CCTRL_RUNTIME_MODE=installed "$tree/cctrl" paths --json)"
    [[ "$(jq -r .mode <<< "$out")" == checkout ]] || fail "an inherited CCTRL_RUNTIME_MODE made a checkout 'installed'"
    out="$(CCTRL_RUNTIME_MODE=installed "$tree/cctrl" envdump)"
    [[ "$out" == "child=unset" ]] || fail "a checkout run passed CCTRL_RUNTIME_MODE to a child: $out"
    : > "$tree/.installed"
    out="$("$tree/cctrl" paths --json)"
    [[ "$(jq -r .mode <<< "$out")" == installed ]] || fail ".installed next to the resolved script did not give installed"
    out="$(CCTRL_RUNTIME_MODE=installed "$tree/cctrl" envdump)"
    [[ "$out" == "child=unset" ]] || fail "an installed run passed CCTRL_RUNTIME_MODE to a child: $out"
    # Through a symlink (the release's `current` link): the mode follows the
    # resolved script, so a link to a checkout is still a checkout.
    rm -f "$tree/.installed"
    ln -s "$tree" "$base/current"
    out="$("$base/current/cctrl" paths --json)"
    [[ "$(jq -r .mode <<< "$out")" == checkout ]] || fail "a link to a checkout read as installed"
    [[ "$(jq -r .root <<< "$out")" == "$tree" ]] || fail "root is not the resolved tree: $(jq -r .root <<< "$out")"
    echo "ok: the mode comes only from .installed next to the resolved script; CCTRL_RUNTIME_MODE is ignored and never inherited"
}

test_paths_layout2_read_without_compat_link() {
    # Review S7: an installed fixture release reads a state root whose
    # data/LAYOUT says 2, with no data symlink in the release at all. The
    # same tree in checkout mode keeps its own data/ (Q2).
    local base="$TMPDIR/a0-layout" out
    _a0_tree "$base/release"
    local rel="$_A0_TREE"
    rm -rf "$rel/data"
    mkdir -p "$base/state/data" "$base/state/costs"
    printf '{"layout":2}\n' > "$base/state/data/LAYOUT"
    printf '{"moved":{"dir":"/tmp","agent":"claude"}}\n' > "$base/state/data/shortcuts.json"
    : > "$rel/.installed"
    out="$(env -u CCTRL_DATA_DIR -u CCTRL_SESSION_METADATA_DIR -u CCTRL_HOST_ID_FILE \
        CCTRL_STATE_DIR="$base/state" "$rel/cctrl" shortcuts ls 2>&1)"
    assert_contains "$out" "moved"
    out="$(env -u CCTRL_DATA_DIR -u CCTRL_SESSION_METADATA_DIR -u CCTRL_HOST_ID_FILE \
        CCTRL_STATE_DIR="$base/state" "$rel/cctrl" paths --json)"
    [[ "$(jq -r .data_dir <<< "$out")" == "$base/state/data" ]] || fail "installed layout 2 data_dir: $(jq -r .data_dir <<< "$out")"
    [[ "$(jq -r .sessions_dir <<< "$out")" == "$base/state/data/sessions" ]] || fail "installed layout 2 sessions_dir"
    [[ ! -e "$rel/data" ]] || fail "reading layout 2 created a data/ in the release"
    rm -f "$rel/.installed"
    out="$(env -u CCTRL_DATA_DIR CCTRL_STATE_DIR="$base/state" "$rel/cctrl" paths --json)"
    [[ "$(jq -r .data_dir <<< "$out")" == "$rel/data" ]] || fail "a checkout must not read the state dir (Q2)"
    echo "ok: an installed release reads a layout-2 state root with no compat link; a checkout keeps its own data/"
}

test_paths_config_layer_order() {
    # MF-M1: share/config.default.json is the lowest layer, under a legacy
    # data/config.json (kept by the runbook), the user config and
    # config.local.json.
    local rc="$TMPDIR/a0-cfg" u="$TMPDIR/a0-cfg-user.json" l="$TMPDIR/a0-cfg-local.json" out
    rm -rf "$rc"; mkdir -p "$rc/share" "$rc/data"
    rc="$(cd -P "$rc" && pwd -P)"
    cp "$ROOT/cctrl" "$rc/cctrl"
    printf '{"k":"default","a":"default","tmuxServer":"from-default"}\n' > "$rc/share/config.default.json"
    printf '{"k":"legacy","b":"legacy"}\n' > "$rc/data/config.json"
    printf '{"k":"user","c":"user"}\n' > "$u"
    printf '{"k":"local"}\n' > "$l"
    _a0_cfg() { CCTRL_NO_MAIN=1 CCTRL_USER_CONFIG="$u" CCTRL_CONFIG_LOCAL="$l" bash -c 'source "$0"; _config_jq "[.k,.a,.b,.c] | join(\",\")"; _tmux_config_value k; echo; _tmux_config_value tmuxServer' "$rc/cctrl"; }
    out="$(_a0_cfg)"
    [[ "$(sed -n 1p <<< "$out")" == "local,default,legacy,user" ]] || fail "merge order wrong: $out"
    assert_contains "$(sed -n 2p <<< "$out")" "local"$'\t'"$l"
    assert_contains "$(sed -n 3p <<< "$out")" "from-default"$'\t'"$rc/share/config.default.json"
    rm -f "$l"
    [[ "$(_a0_cfg | sed -n 1p)" == "user,default,legacy,user" ]] || fail "user must win over legacy and default"
    rm -f "$u"
    [[ "$(_a0_cfg | sed -n 1p)" == "legacy,default,legacy," ]] || fail "legacy must win over default"
    rm -f "$rc/data/config.json"
    [[ "$(_a0_cfg | sed -n 1p)" == "default,default,," ]] || fail "the shipped default must be read on its own"
    jq -e '.defaultAgent == "codex"' "$ROOT/share/config.default.json" >/dev/null \
        || fail "share/config.default.json lost the shipped default"
    unset -f _a0_cfg
    echo "ok: config layers resolve default < legacy data/config.json < user < local"
}

test_paths_data_dir_untracked() {
    # MF-M1: nothing under data/ is tracked (A2's preflight refuses otherwise).
    if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
        && [[ "$(cd -P "$(git -C "$ROOT" rev-parse --show-toplevel)" && pwd -P)" == "$(cd -P "$ROOT" && pwd -P)" ]]; then
        local tracked
        tracked="$(git -C "$ROOT" ls-files -- data)"
        [[ -z "$tracked" ]] || fail "git ls-files data is not empty: $tracked"
        echo "ok: git ls-files data is empty"
    else
        # The install gate runs from a git-archive tree with no .git; the
        # archive then holds exactly the tracked files, so data/ must be absent.
        [[ ! -e "$ROOT/data/config.json" ]] || fail "an archived tree ships data/config.json"
        echo "ok: (no git checkout) the archived tree ships no data/config.json"
    fi
}

test_hooks_resolve_paths_without_spawning_cctrl() {
    # SH-S2: the statusline and session-log hooks resolve paths by sourcing or
    # importing the resolver, never by running cctrl. A PATH stub and a stub
    # cctrl in the tree record any spawn.
    local base="$TMPDIR/a0-hooks" log="$TMPDIR/a0-hooks-spawn.log" bin="$TMPDIR/a0-hooks-bin"
    _a0_tree "$base/tree"
    local tree="$_A0_TREE"
    rm -rf "$bin"; mkdir -p "$bin"; rm -f "$log"
    printf '#!/bin/sh\necho "$0 $*" >> "%s"\nexit 0\n' "$log" > "$bin/cctrl"
    cp "$bin/cctrl" "$tree/cctrl"
    chmod +x "$bin/cctrl" "$tree/cctrl"
    local jq_dir py_dir hp
    jq_dir="$(dirname "$(command -v jq)")"
    py_dir="$(dirname "$(command -v python3)")"
    hp="$(_test_path "$bin" "$jq_dir" "$py_dir")"
    local payload='{"model":{"display_name":"Opus"},"cwd":"/tmp/demo","context_window":{"total_input_tokens":5},"rate_limits":{"five_hour":{"used_percentage":10},"seven_day":{"used_percentage":20}}}'
    ( umask 022; printf '%s' "$payload" | env -u CCTRL_DATA_DIR PATH="$hp" bash "$tree/hooks/statusline.sh" >/dev/null )
    [[ -f "$tree/data/rate-limits.json" ]] || fail "statusline did not write the resolved rate-limits file"
    [[ -s "$tree/data/rate-limits-history.jsonl" ]] || fail "statusline did not append history"
    local proj="$TMPDIR/a0-hooks-proj" hook_in
    mkdir -p "$proj"
    printf '%s\n' '{"sessionId":"s-a0","message":{"role":"assistant","model":"m","usage":{"input_tokens":3,"output_tokens":4}}}' > "$proj/t.jsonl"
    hook_in="$(jq -nc --arg tp "$proj/t.jsonl" '{transcript_path:$tp, session_id:"s-a0"}')"
    ( umask 022; printf '%s' "$hook_in" | PATH="$hp" python3 "$tree/hooks/session-log.py" )
    [[ -s "$tree/costs/spending.jsonl" ]] || fail "session-log did not write the resolved spending log"
    [[ ! -e "$log" ]] || fail "a hook spawned cctrl: $(cat "$log")"
    local f m
    for f in "$tree/data/rate-limits.json" "$tree/data/rate-limits-history.jsonl" "$tree/costs/spending.jsonl"; do
        m="$(stat -f '%Lp' "$f" 2>/dev/null || stat -c '%a' "$f")"
        [[ "$m" == 600 ]] || fail "$f is $m, want 600 (hooks create private files under any umask)"
    done
    echo "ok: statusline and session-log resolve paths with no cctrl spawn and write 0600 files"
}

test_completions_resolve_through_checked_install() {
    # A0 also fixes the zsh completions: with the checked install the command
    # on PATH is a launcher copy, so the tree is $CCTRL_HOME/current. Paths
    # come from lib/paths.py. A checkout on PATH (via a symlink) still works.
    command -v zsh >/dev/null 2>&1 || { echo "SKIP: zsh not installed"; return 0; }
    local base="$TMPDIR/a0-zsh" out
    rm -rf "$base"; mkdir -p "$base/home/bin" "$base/home/lib/cctrl/releases"
    _a0_tree "$base/home/lib/cctrl/releases/r1"
    local rel="$_A0_TREE"
    printf '{"alpha":{"dir":"/tmp"},"beta":{"dir":"/tmp"}}\n' > "$rel/data/shortcuts.json"
    printf '{"hostx":{"host":"h"}}\n' > "$rel/data/hosts.json"
    ln -s "releases/r1" "$base/home/lib/cctrl/current"
    cp "$ROOT/install/cctrl-launcher.sh" "$base/home/bin/cctrl"
    chmod +x "$base/home/bin/cctrl"
    sed '$d' "$ROOT/completions/_cctrl" > "$base/_cctrl.fn"
    local zprog='
source "$1"
compadd() { local a; for a in "$@"; do [[ "$a" == -* ]] && continue; print -r -- "$a"; done; }
print -r -- "dir=$(_cctrl_dir)"
_cctrl_shortcut_names
_cctrl_hosts
'
    out="$(env -u CCTRL_DATA_DIR HOME="$base/home" CCTRL_HOME="$base/home/lib/cctrl" PATH="$base/home/bin:$PATH" \
        zsh -f -c "$zprog" _ "$base/_cctrl.fn" 2>&1)"
    assert_contains "$out" "dir=$rel"
    assert_contains "$out" "alpha"
    assert_contains "$out" "beta"
    assert_contains "$out" "hostx"
    # A checkout reached through a symlink on PATH.
    rm -f "$base/home/bin/cctrl"
    ln -s "$rel/cctrl" "$base/home/bin/cctrl"
    out="$(env -u CCTRL_DATA_DIR HOME="$base/home" CCTRL_HOME="$base/nowhere" PATH="$base/home/bin:$PATH" \
        zsh -f -c "$zprog" _ "$base/_cctrl.fn" 2>&1)"
    assert_contains "$out" "dir=$rel"
    assert_contains "$out" "alpha"
    echo "ok: zsh completions find the tree through the checked-install launcher and read shortcuts and hosts via lib/paths.py"
}

test_paths_test_mode_gate() {
    # Review S10: test mode needs CCTRL_TEST_MODE=1, every state path and the
    # seal key inside one .cctrl-test-sandbox directory, and refuses (64)
    # when the effective seal key is the live user's key path. Shell and
    # Python agree. The live key is only named, never opened.
    local sb="$TMPDIR/a0-sandbox"
    rm -rf "$sb"; mkdir -p "$sb/state" "$sb/data" "$sb/tmux" "$sb/meta" "$sb/root/data" "$sb/root/costs"
    : > "$sb/.cctrl-test-sandbox"
    local root
    root="$(cd -P "$sb/root" && pwd -P)"
    local -a good=(
        CCTRL_TEST_MODE=1 HOME="$sb/home" CCTRL_STATE_DIR="$sb/state" CCTRL_DATA_DIR="$sb/data"
        CCTRL_SESSION_METADATA_DIR="$sb/meta" CCTRL_USER_CONFIG="$sb/user.json"
        CCTRL_CONFIG_LOCAL="$sb/local.json" CCTRL_PEER_SEAL_KEY_FILE="$sb/state/peer-seal.key"
        TMUX_TMPDIR="$sb/tmux"
    )
    _a0_gate() { # extra env assignments...
        local sh_rc=0 py_rc=0
        env -i PATH="$PATH" "${good[@]}" "$@" "$BASH" -c 'source "$1"; _cctrl_paths_resolve "$2"; _cctrl_test_mode' \
            _ "$ROOT/lib/paths.sh" "$root" >/dev/null 2>&1 || sh_rc=$?
        env -i PATH="$PATH" "${good[@]}" "$@" python3 "$ROOT/lib/paths.py" test-mode --root "$root" >/dev/null 2>&1 || py_rc=$?
        [[ "$sh_rc" == "$py_rc" ]] || { echo "disagree sh=$sh_rc py=$py_rc"; return 0; }
        echo "$sh_rc"
    }
    _a0_why() { # extra env assignments... -> "shell reason|python reason"
        local sh py
        sh="$(env -i PATH="$PATH" "${good[@]}" "$@" "$BASH" -c 'source "$1"; _cctrl_paths_resolve "$2"; _cctrl_test_mode; printf "%s" "$_CCTRL_TEST_MODE_REASON"' \
            _ "$ROOT/lib/paths.sh" "$root" 2>/dev/null)" || true
        py="$(env -i PATH="$PATH" "${good[@]}" "$@" python3 "$ROOT/lib/paths.py" test-mode --root "$root" 2>/dev/null)" || true
        printf '%s|%s' "$sh" "$py"
    }
    [[ "$(_a0_gate)" == 0 ]] || fail "a full sandbox is not test mode: $(_a0_gate)"
    [[ "$(_a0_gate CCTRL_TEST_MODE=0)" == 1 ]] || fail "CCTRL_TEST_MODE=0 gave test mode"
    rm -f "$sb/.cctrl-test-sandbox"
    [[ "$(_a0_gate)" == 1 ]] || fail "no sandbox marker gave test mode"
    : > "$sb/.cctrl-test-sandbox"
    [[ "$(_a0_gate TMUX_TMPDIR=)" == 1 ]] || fail "an unset TMUX_TMPDIR gave test mode"
    local outside="$TMPDIR/a0-outside"
    mkdir -p "$outside"
    local v
    for v in CCTRL_DATA_DIR CCTRL_STATE_DIR CCTRL_SESSION_METADATA_DIR CCTRL_USER_CONFIG CCTRL_CONFIG_LOCAL TMUX_TMPDIR CCTRL_PEER_SEAL_KEY_FILE CCTRL_COSTS_DIR CCTRL_HOST_ID_FILE; do
        [[ "$(_a0_gate "$v=$outside/x")" == 1 ]] || fail "$v outside the sandbox still gave test mode: $(_a0_gate "$v=$outside/x")"
    done
    # NIT-2: the hosts, shortcuts, needs-me, autoheal and LaunchAgents
    # overrides count too, inside passes and outside fails.
    for v in CCTRL_HOSTS_FILE CCTRL_SHORTCUTS_FILE CCTRL_NEEDS_ME_SNAPSHOT CCTRL_AUTOHEAL_LOG CCTRL_LAUNCH_AGENTS_DIR; do
        [[ "$(_a0_gate "$v=$sb/in/x")" == 0 ]] || fail "$v inside the sandbox lost test mode: $(_a0_gate "$v=$sb/in/x")"
        [[ "$(_a0_gate "$v=$outside/x")" == 1 ]] || fail "$v outside the sandbox still gave test mode: $(_a0_gate "$v=$outside/x")"
    done
    # Their defaults follow HOME and the data dir: HOME outside moves the
    # default LaunchAgents dir out.
    [[ "$(_a0_gate HOME="$outside/home" CCTRL_USER_CONFIG="$sb/user.json")" == 1 ]] || fail "a LaunchAgents dir under an outside HOME gave test mode"
    # The tmux socket: a plain name lives under TMUX_TMPDIR; a path must be
    # inside; an inherited $TMUX socket must be inside; extras count too.
    [[ "$(_a0_gate CCTRL_TMUX_SERVER=fleet)" == 0 ]] || fail "a tmux server name lost test mode"
    [[ "$(_a0_gate CCTRL_TMUX_SERVER="$sb/tmux/sock")" == 0 ]] || fail "a tmux socket inside the sandbox lost test mode"
    [[ "$(_a0_gate CCTRL_TMUX_SERVER='~/sock')" == 0 ]] || fail "a ~/ tmux socket under the sandbox HOME lost test mode"
    [[ "$(_a0_gate CCTRL_TMUX_SERVER="$outside/sock")" == 1 ]] || fail "a tmux socket outside the sandbox gave test mode"
    [[ "$(_a0_gate CCTRL_TMUX_SERVER=fleet CCTRL_TMUX_EXTRA_SERVERS="a, $outside/sock")" == 1 ]] || fail "an extra tmux socket outside the sandbox gave test mode"
    [[ "$(_a0_gate TMUX="$outside/default,1,0")" == 1 ]] || fail "an inherited TMUX socket outside the sandbox gave test mode"
    [[ "$(_a0_gate TMUX="$sb/tmux/tmux-0/default,1,0")" == 0 ]] || fail "an inherited TMUX socket inside the sandbox lost test mode"
    # A tmuxServer / tmuxExtraServers config key with no env value to win
    # over it fails closed.
    printf '{"tmuxServer":"fleet"}\n' > "$sb/user.json"
    [[ "$(_a0_gate)" == 1 ]] || fail "tmuxServer in a config file gave test mode"
    [[ "$(_a0_gate CCTRL_TMUX_SERVER=fleet)" == 0 ]] || fail "CCTRL_TMUX_SERVER over a config tmuxServer lost test mode"
    rm -f "$sb/user.json"
    printf '{"tmuxExtraServers":["x"]}\n' > "$sb/local.json"
    [[ "$(_a0_gate CCTRL_TMUX_SERVER=fleet)" == 1 ]] || fail "tmuxExtraServers in a config file gave test mode"
    rm -f "$sb/local.json"
    [[ "$(_a0_gate)" == 0 ]] || fail "the sandbox lost test mode after the config checks"
    # NIT-1: no reason names a path; the seal key's one is generic.
    local why
    why="$(_a0_why CCTRL_PEER_SEAL_KEY_FILE="$outside/peer.key")"
    [[ "$why" == "the seal key is outside the sandbox|the seal key is outside the sandbox" ]] || fail "seal key reason: $why"
    for v in CCTRL_DATA_DIR CCTRL_HOSTS_FILE CCTRL_TMUX_SERVER TMUX; do
        why="$(_a0_why "$v=$outside/x")"
        [[ "$why" != *"$outside"* ]] || fail "the $v reason names a path: $why"
        [[ "${why%%|*}" == "${why#*|}" ]] || fail "shell and Python reasons differ for $v: $why"
    done
    # A link inside the sandbox that points out of it is outside (realpath).
    ln -s "$outside" "$sb/escape"
    [[ "$(_a0_gate CCTRL_DATA_DIR="$sb/escape/d")" == 1 ]] || fail "a symlink out of the sandbox gave test mode"
    # The live key: refused even with every other part present. HOME is moved
    # so the live path must come from the password database, not HOME.
    local live_key
    live_key="$(python3 -c 'import os,pwd; print(os.path.join(pwd.getpwuid(os.getuid()).pw_dir, ".local/state/cctrl/peer-seal.key"))')"
    [[ "$(_a0_gate CCTRL_PEER_SEAL_KEY_FILE="$live_key")" == 64 ]] || fail "the live seal key was not refused: $(_a0_gate CCTRL_PEER_SEAL_KEY_FILE="$live_key")"
    local real_home
    real_home="$(python3 -c 'import os,pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')"
    [[ "$(_a0_gate CCTRL_PEER_SEAL_KEY_FILE= HOME="$real_home")" == 64 ]] || fail "the default key under the real home was not refused"
    # cctrl itself refuses to run in test mode with the live key (exit 64).
    local rc=0
    CCTRL_TEST_MODE=1 CCTRL_PEER_SEAL_KEY_FILE="$live_key" "$ROOT/cctrl" paths >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "cctrl ran in test mode with the live seal key (rc $rc)"
    unset -f _a0_gate _a0_why
    echo "ok: the test-mode gate needs every part, realpaths each state path into the sandbox, and refuses the live seal key (64)"
}

test_caller_umask_reaches_children_and_rewrites_keep_mode() {
    # NIT-6: cctrl exports the caller's umask, so its own children (a plugin,
    # a nested cctrl) see the real one, not cctrl's 077. A child trusts the
    # inherited value only while its own umask is 077. The statusline install
    # rewrites settings.json and keeps that file's own mode.
    local base="$TMPDIR/a0-umask" out
    _a0_tree "$base/tree"
    local tree="$_A0_TREE"
    cat > "$tree/plugins/cctrl-umaskdump" <<'SH'
#!/bin/sh
printf 'own=%s env=%s\n' "$(umask)" "${CCTRL_CALLER_UMASK-unset}"
CCTRL_NO_MAIN=1 bash -c '. "$0"; printf "nested=%s\n" "$_CCTRL_CALLER_UMASK"' "$(dirname "$0")/../cctrl"
SH
    chmod +x "$tree/plugins/cctrl-umaskdump"
    out="$(umask 022; env -u CCTRL_CALLER_UMASK "$tree/cctrl" umaskdump)"
    assert_contains "$out" "own=0077 env=0022"
    assert_contains "$out" "nested=0022"
    _a0_um() { CCTRL_NO_MAIN=1 bash -c 'source "$0"; printf "%s" "$_CCTRL_CALLER_UMASK"' "$tree/cctrl"; }
    [[ "$(umask 027; CCTRL_CALLER_UMASK=0022 _a0_um)" == 0027 ]] || fail "an inherited CCTRL_CALLER_UMASK overrode a non-077 caller umask"
    [[ "$(umask 077; env -u CCTRL_CALLER_UMASK bash -c "$(declare -f _a0_um); tree='$tree'; _a0_um")" == 0077 ]] || fail "a 077 caller with no inherited value is not 0077"
    [[ "$(umask 077; CCTRL_CALLER_UMASK=22 _a0_um)" == 0077 ]] || fail "a malformed CCTRL_CALLER_UMASK was trusted"
    unset -f _a0_um
    # Every process cctrl starts for the user goes through _cctrl_user_umask
    # (caller umask, variable dropped); nothing else restores it by hand.
    local hand
    hand="$(grep -n 'umask "\$_CCTRL_CALLER_UMASK"' "$ROOT/cctrl" | grep -v '^[0-9]*:    umask "\$_CCTRL_CALLER_UMASK"$' || true)"
    [[ -z "$hand" ]] || fail "a caller-umask restore bypasses _cctrl_user_umask: $hand"
    [[ "$(grep -c '_cctrl_user_umask  # the agent' "$ROOT/cctrl")" -eq 5 ]] || fail "an agent exec does not use _cctrl_user_umask"
    grep -q '^    _cctrl_user_umask$' "$ROOT/cctrl" || fail "tmux new-session does not use _cctrl_user_umask"
    [[ "$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import codex_app_server as c; print(c.caller_umask({"CCTRL_CALLER_UMASK": "0027"}, 0o077), c.caller_umask({}, 0o077), c.caller_umask({"CCTRL_CALLER_UMASK": "x"}, 0o077), c.caller_umask({"CCTRL_CALLER_UMASK": "0027"}, 0o022))' "$ROOT/lib")" == "23 -1 -1 -1" ]] \
        || fail "codex_app_server.caller_umask does not parse CCTRL_CALLER_UMASK"
    # A rewritten existing file keeps its own mode.
    local home="$base/home" m want
    for want in 644 640; do
        rm -rf "$home"; mkdir -p "$home/.claude"
        printf '{"keep":1}\n' > "$home/.claude/settings.json"
        chmod "$want" "$home/.claude/settings.json"
        HOME="$home" CCTRL_CLAUDE_SETTINGS="$home/.claude/settings.json" "$tree/cctrl" statusline claude install >/dev/null
        m="$(stat -f '%Lp' "$home/.claude/settings.json" 2>/dev/null || stat -c '%a' "$home/.claude/settings.json")"
        [[ "$m" == "$want" ]] || fail "statusline install changed settings.json from $want to $m"
        jq -e '.keep == 1 and (.statusLine.command | endswith("hooks/statusline.sh"))' "$home/.claude/settings.json" >/dev/null \
            || fail "statusline install did not rewrite settings.json"
    done
    echo "ok: the caller umask reaches cctrl's children and a nested cctrl, never loosens a user umask, and a rewritten settings.json keeps its mode"
}

test_private_stores_have_explicit_modes() {
    # NIT-7: the peer registry, the mailbox and the session-record dir are
    # created 0700 / 0600 explicitly, even when the umask is wide.
    local base="$TMPDIR/a0-explicit"
    _a0_tree "$base/tree"
    local tree="$_A0_TREE"
    rm -rf "$base/pdata"
    CCTRL_NO_MAIN=1 CCTRL_DATA_DIR="$base/pdata" CCTRL_SESSION_METADATA_DIR="$base/pdata/sessions" \
        bash -c 'source "$0"; umask 022; _peer_init; _mailbox_init' "$tree/cctrl"
    _a0_m() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"; }
    [[ "$(_a0_m "$base/pdata")" == 700 ]] || fail "the peer data dir is $(_a0_m "$base/pdata"), want 700"
    [[ "$(_a0_m "$base/pdata/peers.json")" == 600 ]] || fail "peers.json is $(_a0_m "$base/pdata/peers.json"), want 600"
    [[ "$(_a0_m "$base/pdata/messages.jsonl")" == 600 ]] || fail "messages.jsonl is $(_a0_m "$base/pdata/messages.jsonl"), want 600"
    [[ "$(grep -c '_cctrl_data_mkdir "\$SESSION_METADATA_DIR" 700' "$ROOT/cctrl")" -ge 7 ]] || fail "a session-record dir create has no explicit mode"
    ! grep -q 'mkdir -p "\$SESSION_METADATA_DIR"' "$ROOT/cctrl" || fail "a session-record dir create relies on the umask"
    unset -f _a0_m
    echo "ok: peer registry, mailbox and session-record dirs are created with explicit private modes"
}

test_ports_plugin_without_lib_falls_back() {
    # NIT-8: cctrl-ports copied without lib/ beside it still runs (as the
    # hooks do), on the store's layout-1 default <tree>/data/ports-seen.json.
    local base="$TMPDIR/a0-ports" out
    rm -rf "$base"; mkdir -p "$base/t/plugins" "$base/t/data"
    cp "$ROOT/plugins/cctrl-ports" "$base/t/plugins/cctrl-ports"
    printf '{"seen":[47123],"scans":[]}' > "$base/t/data/ports-seen.json"
    out="$(python3 "$base/t/plugins/cctrl-ports" --history 2>&1)" || fail "cctrl-ports without lib/ failed: $out"
    assert_contains "$out" "47123"
    echo "ok: cctrl-ports without lib/ falls back to <tree>/data/ports-seen.json"
}

test_state_fix_modes() {
    # A0: `cctrl state fix-modes [--dry-run]` tightens existing data and costs
    # files once: dirs 0700, files keep only owner bits. A symlink inside is
    # never followed, and a dry run changes nothing.
    local base="$TMPDIR/a0-fixmodes"
    _a0_tree "$base/tree"
    local tree="$_A0_TREE"
    mkdir -p "$tree/data/sub" "$base/outside"
    ( umask 022
      printf 'x\n' > "$tree/data/messages-archive.jsonl"
      printf 'x\n' > "$tree/data/sub/a.body"
      printf 'x\n' > "$tree/costs/spending.jsonl"
      printf 'x\n' > "$base/outside/target" )
    chmod 755 "$tree/data" "$tree/data/sub"
    chmod 644 "$tree/data/messages-archive.jsonl" "$tree/data/sub/a.body" "$tree/costs/spending.jsonl" "$base/outside/target"
    ln -s "$base/outside/target" "$tree/data/link"
    _a0_mode() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"; }
    local out
    out="$(env -u CCTRL_DATA_DIR "$tree/cctrl" state fix-modes --dry-run)"
    assert_contains "$out" "messages-archive.jsonl 0644 -> 0600 (dry run)"
    [[ "$(_a0_mode "$tree/data/messages-archive.jsonl")" == 644 ]] || fail "a dry run changed a mode"
    env -u CCTRL_DATA_DIR "$tree/cctrl" state fix-modes >/dev/null
    [[ "$(_a0_mode "$tree/data")" == 700 ]] || fail "data dir not 0700"
    [[ "$(_a0_mode "$tree/data/sub")" == 700 ]] || fail "sub dir not 0700"
    [[ "$(_a0_mode "$tree/data/messages-archive.jsonl")" == 600 ]] || fail "archive not 0600"
    [[ "$(_a0_mode "$tree/data/sub/a.body")" == 600 ]] || fail "body not 0600"
    [[ "$(_a0_mode "$tree/costs/spending.jsonl")" == 600 ]] || fail "spending not 0600"
    [[ "$(_a0_mode "$base/outside/target")" == 644 ]] || fail "fix-modes followed a symlink out of the data dir"
    out="$(env -u CCTRL_DATA_DIR "$tree/cctrl" state fix-modes)"
    [[ -z "$out" ]] || fail "a second run should change nothing: $out"
    local rc=0
    "$tree/cctrl" state fix-modes --bogus >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "bad flag should exit 64"
    unset -f _a0_mode
    echo "ok: state fix-modes tightens data and costs to 0700/0600, dry run changes nothing, symlinks are not followed"
}

test_cctrl_creates_private_files() {
    # A0: umask 077 at entry, so the files cctrl writes in the data dir (the
    # mailbox, peers, hosts, shortcuts, the switch log) are 0600 and its dirs
    # 0700 even when the caller's umask is 022.
    local base="$TMPDIR/a0-private"
    _a0_tree "$base/tree"
    local tree="$_A0_TREE" data="$base/tree/data"
    rm -rf "$data" "$tree/costs"
    (
        umask 022
        export CCTRL_DATA_DIR="$tree/data" CCTRL_SESSION_METADATA_DIR="$tree/data/sessions" CCTRL_HOST_ID_FILE="$tree/data/host-id"
        "$tree/cctrl" peer register a0peer >/dev/null 2>&1
        "$tree/cctrl" peer send a0peer --from user -- "hi" >/dev/null 2>&1
        "$tree/cctrl" host add a0host a0.invalid >/dev/null 2>&1 || true
        "$tree/cctrl" @add a0short "$TMPDIR" >/dev/null 2>&1 || true
    )
    [[ -f "$tree/data/messages.jsonl" ]] || fail "peer send wrote no mailbox"
    local f m bad=""
    while IFS= read -r f; do
        m="$(stat -f '%Lp' "$f" 2>/dev/null || stat -c '%a' "$f")"
        if [[ -d "$f" ]]; then [[ "$m" == 700 ]] || bad+=" $f=$m"
        else [[ "$m" == 600 ]] || bad+=" $f=$m"; fi
    done < <(find "$tree/data" \( -type f -o -type d \))
    [[ -z "$bad" ]] || fail "cctrl created files that are not private:$bad"
    [[ -f "$tree/data/hosts.json" ]] || fail "host add wrote no hosts.json"
    [[ -f "$tree/data/shortcuts.json" ]] || fail "@add wrote no shortcuts.json"
    echo "ok: files and dirs cctrl creates in the data dir are 0600/0700 under a 022 caller umask"
}

test_cctrl_restores_caller_umask_for_agents() {
    # The 077 umask is cctrl's own: an agent it execs, and a tmux server a
    # new-session may start, get the caller's umask back.
    # The restore is _cctrl_user_umask (caller umask, CCTRL_CALLER_UMASK
    # dropped from the child's env); each call sits right before the exec.
    local n
    n="$(grep -cE '^[[:space:]]+_cctrl_user_umask([[:space:]]|$)' "$ROOT/cctrl")"
    [[ "$n" -ge 6 ]] || fail "expected the caller umask restored at every agent exec and the new-session (found $n)"
    local line
    while IFS= read -r line; do
        local next
        next="$(sed -n "$((line + 1))p" "$ROOT/cctrl")"
        case "$next" in
            *exec*|*'tmux new-session'*) ;;
            *) fail "umask restore at line $line is not right before an exec or new-session: $next" ;;
        esac
    done < <(grep -nE '^[[:space:]]+_cctrl_user_umask([[:space:]]|$)' "$ROOT/cctrl" | cut -d: -f1)
    local out
    out="$(umask 022; CCTRL_NO_MAIN=1 bash -c 'source "$0"; printf "%s %s\n" "$_CCTRL_CALLER_UMASK" "$(umask)"' "$ROOT/cctrl")"
    [[ "$out" == "0022 0077" ]] || fail "cctrl did not record the caller umask and set 077: $out"
    echo "ok: cctrl runs at umask 077 and gives agents and new tmux servers the caller's umask"
}

test_data_config_runbook_preserves_file() {
    # Review S5: untracking data/config.json deletes it from every other
    # checkout on fast-forward. A fixture clone shows the loss; the runbook
    # (save, fast-forward, restore) keeps it, untracked and ignored; a clone
    # without a saved copy is rebuilt from history; a differing file is never
    # overwritten.
    local base="$TMPDIR/a0-runbook" rb="$ROOT/install/data-config-runbook.sh" out
    rm -rf "$base"; mkdir -p "$base"
    local G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main -c commit.gpgsign=false)
    "${G[@]}" init -q "$base/origin"
    printf 'data/\n' > "$base/origin/.gitignore"
    mkdir -p "$base/origin/data"
    printf '{"defaultAgent":"codex"}\n' > "$base/origin/data/config.json"
    "${G[@]}" -C "$base/origin" add .gitignore
    "${G[@]}" -C "$base/origin" add -f data/config.json
    "${G[@]}" -C "$base/origin" commit -q -m pre
    "${G[@]}" clone -q "$base/origin" "$base/lost"
    "${G[@]}" clone -q "$base/origin" "$base/kept"
    "${G[@]}" clone -q "$base/origin" "$base/nokeep"
    mkdir -p "$base/origin/share"
    cp "$base/origin/data/config.json" "$base/origin/share/config.default.json"
    "${G[@]}" -C "$base/origin" rm -q --cached data/config.json
    "${G[@]}" -C "$base/origin" add share/config.default.json
    "${G[@]}" -C "$base/origin" commit -q -m untrack
    # 1. The hazard: a plain fast-forward deletes the file.
    "${G[@]}" -C "$base/lost" pull -q --ff-only
    [[ ! -e "$base/lost/data/config.json" ]] || fail "fixture: the fast-forward was expected to delete data/config.json"
    # 2. The runbook keeps it.
    out="$("$rb" save "$base/kept")"
    assert_contains "$out" "present, tracked"
    "${G[@]}" -C "$base/kept" pull -q --ff-only
    [[ ! -e "$base/kept/data/config.json" ]] || fail "fixture: the fast-forward should still delete the tracked file"
    out="$("$rb" restore "$base/kept")"
    assert_contains "$out" "restored"
    assert_contains "$out" "present, untracked, ignored"
    cmp -s "$base/kept/data/config.json" "$base/origin/share/config.default.json" || fail "restored content differs"
    [[ -z "$(git -C "$base/kept" status --porcelain)" ]] || fail "the restored file shows in git status"
    # 3. No keep copy: rebuilt from the commit before the untracking.
    "${G[@]}" -C "$base/nokeep" pull -q --ff-only
    out="$("$rb" restore "$base/nokeep")"
    assert_contains "$out" "(no keep copy)"
    cmp -s "$base/nokeep/data/config.json" "$base/origin/share/config.default.json" || fail "history restore differs"
    # 4. A differing file is never overwritten.
    printf '{"defaultAgent":"claude"}\n' > "$base/kept/data/config.json"
    local rc=0
    "$rb" restore "$base/kept" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || fail "restore overwrote or accepted a differing file"
    grep -q claude "$base/kept/data/config.json" || fail "restore changed a differing file"
    echo "ok: the data/config.json runbook keeps the file across the untracking fast-forward (save/restore, history fallback, no overwrite)"
}

test_data_config_runbook_ff_zero_window() {
    # NIT-3: `ff` is the preferred, scripted step: save, rm --cached, merge
    # --ff-only, verify. The file is never absent (a post-merge hook sees it
    # right after the merge, before any restore), a re-run is a no-op, a
    # half-done run (index already untracked) finishes, and a dirty tree or a
    # bad ref is refused with HEAD unchanged. Scratch repos only.
    local base="$TMPDIR/a0-runbook-ff" rb="$ROOT/install/data-config-runbook.sh" out rc
    rm -rf "$base"; mkdir -p "$base"
    local G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main -c commit.gpgsign=false)
    "${G[@]}" init -q "$base/origin"
    printf 'data/\n' > "$base/origin/.gitignore"
    mkdir -p "$base/origin/data"
    printf '{"defaultAgent":"codex"}\n' > "$base/origin/data/config.json"
    "${G[@]}" -C "$base/origin" add .gitignore
    "${G[@]}" -C "$base/origin" add -f data/config.json
    "${G[@]}" -C "$base/origin" commit -q -m pre
    local c
    for c in ff half dirty; do "${G[@]}" clone -q "$base/origin" "$base/$c"; done
    mkdir -p "$base/origin/share"
    cp "$base/origin/data/config.json" "$base/origin/share/config.default.json"
    "${G[@]}" -C "$base/origin" rm -q --cached data/config.json
    "${G[@]}" -C "$base/origin" add share/config.default.json
    "${G[@]}" -C "$base/origin" commit -q -m untrack
    local target
    target="$(git -C "$base/origin" rev-parse HEAD)"
    for c in ff half dirty; do "${G[@]}" -C "$base/$c" fetch -q; done
    # 1. The zero-window ff. The hook runs right after the merge.
    printf '#!/bin/sh\n[ -f data/config.json ] && echo present > ../ff-hook.log || echo missing > ../ff-hook.log\n' > "$base/ff/.git/hooks/post-merge"
    chmod +x "$base/ff/.git/hooks/post-merge"
    git -C "$base/ff" config core.hooksPath "$base/ff/.git/hooks"   # over any global hooksPath
    out="$("$rb" ff "$base/ff" origin/main 2>&1)" || fail "runbook ff failed: $out"
    [[ "$(cat "$base/ff-hook.log" 2>/dev/null)" == present ]] || fail "data/config.json was absent right after the merge: $(cat "$base/ff-hook.log" 2>/dev/null)"
    [[ "$(git -C "$base/ff" rev-parse HEAD)" == "$target" ]] || fail "ff did not reach the target"
    assert_contains "$out" "present, untracked, ignored"
    assert_contains "$out" "ff done"
    cmp -s "$base/ff/data/config.json" "$base/origin/share/config.default.json" || fail "ff changed the file content"
    [[ -f "$base/ff/data/config.json.a0-keep" ]] || fail "ff kept no backup copy"
    [[ -z "$(git -C "$base/ff" status --porcelain)" ]] || fail "the tree is not clean after ff"
    # 2. Idempotent: a second run only checks.
    out="$("$rb" ff "$base/ff" origin/main 2>&1)" || fail "a second ff failed: $out"
    assert_contains "$out" "already at or past"
    cmp -s "$base/ff/data/config.json" "$base/origin/share/config.default.json" || fail "a second ff changed the file"
    # 3. A half-done run (index already untracked, no merge yet) finishes.
    git -C "$base/half" rm -q --cached data/config.json
    out="$("$rb" ff "$base/half" origin/main 2>&1)" || fail "ff after a partial run failed: $out"
    [[ "$(git -C "$base/half" rev-parse HEAD)" == "$target" ]] || fail "the partial run did not finish"
    [[ -f "$base/half/data/config.json" && -z "$(git -C "$base/half" status --porcelain)" ]] || fail "the partial run left the file or tree wrong"
    # 4. A dirty tree is refused, HEAD and the index unchanged.
    local before
    before="$(git -C "$base/dirty" rev-parse HEAD)"
    printf 'x\n' >> "$base/dirty/.gitignore"
    rc=0; out="$("$rb" ff "$base/dirty" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff on a dirty tree should exit 1 (got $rc): $out"
    assert_contains "$out" "local changes"
    [[ "$(git -C "$base/dirty" rev-parse HEAD)" == "$before" ]] || fail "ff moved a dirty tree"
    git -C "$base/dirty" ls-files --error-unmatch data/config.json >/dev/null 2>&1 || fail "ff untracked the file in a dirty tree"
    git -C "$base/dirty" checkout -q -- .gitignore
    printf '{"defaultAgent":"claude"}\n' > "$base/dirty/data/config.json"
    rc=0; "$rb" ff "$base/dirty" origin/main >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff with a modified data/config.json should exit 1 (got $rc)"
    git -C "$base/dirty" checkout -q -- data/config.json
    # 5. A bad ref, and a usage error.
    rc=0; "$rb" ff "$base/dirty" no-such-ref >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 66 ]] || fail "ff with an unknown ref should exit 66 (got $rc)"
    rc=0; "$rb" ff "$base/dirty" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "ff with no ref should exit 64 (got $rc)"
    [[ "$(git -C "$base/dirty" rev-parse HEAD)" == "$before" ]] || fail "a refused ff moved HEAD"
    echo "ok: runbook ff keeps data/config.json with no window, is idempotent, finishes a partial run, refuses a dirty tree"
}

test_data_config_runbook_ff_refusals() {
    # A0 verify MF-1 and NIT-a..e: the runbook acts only on a work tree's top
    # level (a subdirectory with its own ignored data/config.json must not
    # move or empty the enclosing repo), only on main unless --any-branch,
    # refuses a non-fast-forward, survives merge.autostash, and when the
    # merge fails on a held index.lock says the index holds a staged removal
    # and a re-run completes it. Scratch repos only.
    local base="$TMPDIR/a0-runbook-refuse" rb="$ROOT/install/data-config-runbook.sh" out rc c a
    rm -rf "$base"; mkdir -p "$base"
    local G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main -c commit.gpgsign=false)
    "${G[@]}" init -q "$base/origin"
    printf 'data/\n' > "$base/origin/.gitignore"
    mkdir -p "$base/origin/data" "$base/origin/sub"
    printf 'k\n' > "$base/origin/sub/keep.txt"
    printf '{"defaultAgent":"codex"}\n' > "$base/origin/data/config.json"
    "${G[@]}" -C "$base/origin" add .gitignore sub/keep.txt
    "${G[@]}" -C "$base/origin" add -f data/config.json
    "${G[@]}" -C "$base/origin" commit -q -m pre
    for c in sub div br det lock lock2 auto; do "${G[@]}" clone -q "$base/origin" "$base/$c"; done
    mkdir -p "$base/origin/share"
    cp "$base/origin/data/config.json" "$base/origin/share/config.default.json"
    "${G[@]}" -C "$base/origin" rm -q --cached data/config.json
    "${G[@]}" -C "$base/origin" add share/config.default.json
    "${G[@]}" -C "$base/origin" commit -q -m untrack
    local target
    target="$(git -C "$base/origin" rev-parse HEAD)"
    for c in sub div br det lock lock2 auto; do "${G[@]}" -C "$base/$c" fetch -q; done
    _rb_state() { git -C "$1" rev-parse HEAD; git -C "$1" ls-files -s; cat "$1/data/config.json" 2>/dev/null || echo MISSING; }
    # 1. MF-1: a subdirectory with a nested, ignored data/config.json.
    mkdir -p "$base/sub/sub/data"
    printf '{"nested":true}\n' > "$base/sub/sub/data/config.json"
    printf 'data/\n' > "$base/sub/sub/.gitignore"; git -C "$base/sub" add sub/.gitignore
    "${G[@]}" -C "$base/sub" commit -q -m nested
    local before after
    before="$(_rb_state "$base/sub")"
    for a in "ff $base/sub/sub origin/main" "ff --any-branch $base/sub/sub origin/main" "save $base/sub/sub" "restore $base/sub/sub" "check $base/sub/sub"; do
        rc=0; out="$("$rb" $a 2>&1)" || rc=$?
        [[ "$rc" -eq 66 ]] || fail "runbook $a from a subdirectory should exit 66 (got $rc): $out"
        assert_contains "$out" "not the top level"
    done
    after="$(_rb_state "$base/sub")"
    [[ "$before" == "$after" ]] || fail "a subdirectory run changed the parent's HEAD, index or data/config.json"
    [[ ! -e "$base/sub/sub/data/config.json.a0-keep" ]] || fail "a subdirectory run wrote a keep copy"
    # A symlink to the top level is the same tree: accepted.
    ln -s "$base/sub" "$base/sub-link"
    out="$("$rb" check "$base/sub-link" 2>&1)" || fail "check through a symlink to the top level failed: $out"
    assert_contains "$out" "present, tracked"
    # 2. A non-fast-forward ref is refused, nothing changed.
    printf 'local\n' > "$base/div/local.txt"; git -C "$base/div" add local.txt
    "${G[@]}" -C "$base/div" commit -q -m local
    before="$(_rb_state "$base/div")"
    rc=0; out="$("$rb" ff "$base/div" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff to a non-fast-forward ref should exit 1 (got $rc): $out"
    assert_contains "$out" "not a fast-forward"
    [[ "$before" == "$(_rb_state "$base/div")" ]] || fail "a refused non-ff changed the checkout"
    # 3. Branch check: another branch and a detached HEAD are refused, --any-branch allows them.
    git -C "$base/br" checkout -q -b topic
    before="$(_rb_state "$base/br")"
    rc=0; out="$("$rb" ff "$base/br" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff on a branch other than main should exit 1 (got $rc): $out"
    assert_contains "$out" "is on topic, not main"
    [[ "$before" == "$(_rb_state "$base/br")" ]] || fail "a refused branch ff changed the checkout"
    out="$("$rb" ff --any-branch "$base/br" origin/main 2>&1)" || fail "ff --any-branch on topic failed: $out"
    assert_contains "$out" "ff done"
    [[ "$(git -C "$base/br" rev-parse topic)" == "$target" && "$(git -C "$base/br" rev-parse main)" != "$target" ]] || fail "--any-branch did not move only the checked-out branch"
    git -C "$base/det" checkout -q --detach
    rc=0; out="$("$rb" ff "$base/det" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff on a detached HEAD should exit 1 (got $rc): $out"
    assert_contains "$out" "detached HEAD"
    out="$("$rb" ff --any-branch "$base/det" origin/main 2>&1)" || fail "ff --any-branch on a detached HEAD failed: $out"
    [[ "$(git -C "$base/det" rev-parse HEAD)" == "$target" && -f "$base/det/data/config.json" ]] || fail "--any-branch detached ff did not finish"
    # 4. A held index.lock before the run: refused cleanly, nothing moved.
    : > "$base/lock/.git/index.lock"
    before="$(_rb_state "$base/lock")"
    rc=0; out="$("$rb" ff "$base/lock" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff with a held index.lock should exit 1 (got $rc): $out"
    assert_contains "$out" "index.lock"
    [[ "$before" == "$(_rb_state "$base/lock")" ]] || fail "ff with a held index.lock changed the checkout"
    rm -f "$base/lock/.git/index.lock"
    # 5. The merge fails on an index.lock taken after rm --cached (a git shim
    #    takes the lock just before the merge): the message names the staged
    #    removal, HEAD stays, the file stays, and a re-run completes it.
    mkdir -p "$base/shim"
    printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = merge ] && : > "$RB_LOCK"; done\nexec "$RB_GIT" "$@"\n' > "$base/shim/git"
    chmod +x "$base/shim/git"
    before="$(git -C "$base/lock2" rev-parse HEAD)"
    rc=0; out="$(PATH="$base/shim:$PATH" RB_GIT="$(command -v git)" RB_LOCK="$base/lock2/.git/index.lock" "$rb" ff "$base/lock2" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff with a merge-time index.lock should exit 1 (got $rc): $out"
    assert_contains "$out" "staged removal"
    assert_contains "$out" "re-run ff"
    [[ "$out" != *"tracked again"* ]] || fail "the failure message claims the file is tracked again: $out"
    [[ "$(git -C "$base/lock2" rev-parse HEAD)" == "$before" ]] || fail "a failed merge moved HEAD"
    [[ -f "$base/lock2/data/config.json" ]] || fail "a failed merge lost data/config.json"
    rm -f "$base/lock2/.git/index.lock"
    [[ "$(git -C "$base/lock2" status --porcelain)" == "D  data/config.json" ]] || fail "the index is not in the stated state: $(git -C "$base/lock2" status --porcelain)"
    out="$("$rb" ff "$base/lock2" origin/main 2>&1)" || fail "the re-run after a failed merge failed: $out"
    assert_contains "$out" "ff done"
    [[ "$(git -C "$base/lock2" rev-parse HEAD)" == "$target" ]] || fail "the re-run did not reach the target"
    # 6. merge.autostash=true does not re-track (and so delete) the file.
    git -C "$base/auto" config merge.autostash true
    printf '#!/bin/sh\n[ -f data/config.json ] && echo present > ../auto-hook.log || echo missing > ../auto-hook.log\n' > "$base/auto/.git/hooks/post-merge"
    chmod +x "$base/auto/.git/hooks/post-merge"
    git -C "$base/auto" config core.hooksPath "$base/auto/.git/hooks"
    out="$("$rb" ff "$base/auto" origin/main 2>&1)" || fail "ff with merge.autostash failed: $out"
    [[ "$(cat "$base/auto-hook.log" 2>/dev/null)" == present ]] || fail "with merge.autostash the file was absent after the merge"
    # 7. A usage error for an unknown flag position.
    rc=0; "$rb" check --any-branch "$base/auto" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--any-branch on check should be a usage error (got $rc)"
    unset -f _rb_state
    echo "ok: runbook refuses a subdirectory, another branch or a detached HEAD (unless --any-branch), a non-ff ref and a held lock; a failed merge says the index state and a re-run completes it"
}

test_data_config_runbook_dirty_guidance() {
    # A0 live-steps round: every dirty-tree refusal warns against reset
    # --hard / stash / checkout . whenever the checkout tracks or ignores
    # data/config.json (not only when it is in the dirty list); a tree that
    # already matches <ref> while HEAD is stale (files synced, .git not) gets
    # the `reset --mixed <ref>` hint, and following it is safe; and the two
    # merge-failure branches "reset worked" and "HEAD moved anyway" report
    # the real state. Scratch repos only.
    local base="$TMPDIR/a0-runbook-dirty" rb="$ROOT/install/data-config-runbook.sh" out rc c before
    rm -rf "$base"; mkdir -p "$base"
    local G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main -c commit.gpgsign=false)
    "${G[@]}" init -q "$base/origin"
    printf 'data/\n' > "$base/origin/.gitignore"
    mkdir -p "$base/origin/data"
    printf '{"defaultAgent":"codex"}\n' > "$base/origin/data/config.json"
    printf 'v1\n' > "$base/origin/tool"
    "${G[@]}" -C "$base/origin" add .gitignore tool
    "${G[@]}" -C "$base/origin" add -f data/config.json
    "${G[@]}" -C "$base/origin" commit -q -m pre
    for c in tracked synced partial failreset moved localc trk extra; do "${G[@]}" clone -q "$base/origin" "$base/$c"; done
    mkdir -p "$base/origin/share"
    cp "$base/origin/data/config.json" "$base/origin/share/config.default.json"
    printf 'v2\n' > "$base/origin/tool"
    "${G[@]}" -C "$base/origin" rm -q --cached data/config.json
    "${G[@]}" -C "$base/origin" add share/config.default.json tool
    "${G[@]}" -C "$base/origin" commit -q -m untrack
    local target
    target="$(git -C "$base/origin" rev-parse HEAD)"
    "${G[@]}" clone -q "$base/origin" "$base/ignored"
    mkdir -p "$base/ignored/data"; cp "$base/origin/share/config.default.json" "$base/ignored/data/config.json"
    for c in tracked synced partial failreset moved localc trk extra; do "${G[@]}" -C "$base/$c" fetch -q; done
    # 1. Tracked file, dirty elsewhere (config.json not in the dirty list): warned, no reset hint.
    printf 'x\n' >> "$base/tracked/tool"
    rc=0; out="$("$rb" ff "$base/tracked" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "dirty tracked ff should exit 1 (got $rc): $out"
    assert_contains "$out" "do NOT run git reset --hard, git stash, git checkout ."
    [[ "$out" != *"reset --mixed"* ]] || fail "an ordinary dirty tree got the reset --mixed hint: $out"
    [[ "$out" != *"stash them"* ]] || fail "the refusal still suggests stash: $out"
    # 2. Untracked but ignored (after A0), dirty: still warned.
    printf 'x\n' >> "$base/ignored/tool"
    rc=0; out="$("$rb" ff "$base/ignored" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "dirty ignored ff should exit 1 (got $rc): $out"
    assert_contains "$out" "do NOT run git reset --hard"
    # 3. A repo that never had data/config.json: no warning.
    "${G[@]}" init -q "$base/plain"; printf 'a\n' > "$base/plain/a"
    "${G[@]}" -C "$base/plain" add a; "${G[@]}" -C "$base/plain" commit -q -m a
    printf 'b\n' >> "$base/plain/a"
    rc=0; out="$("$rb" ff "$base/plain" HEAD 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "dirty plain ff should exit 1 (got $rc): $out"
    [[ "$out" != *"do NOT run"* ]] || fail "warned in a repo without data/config.json: $out"
    # 4. Files synced, HEAD stale: the tree equals <ref>. Refused with the hint;
    #    following the hint gives the right end state; nothing was written first.
    git -C "$base/origin" archive "$target" | tar -x -C "$base/synced"
    before="$(git -C "$base/synced" rev-parse HEAD; git -C "$base/synced" ls-files -s)"
    rc=0; out="$("$rb" ff "$base/synced" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "synced-shape ff should exit 1 (got $rc): $out"
    assert_contains "$out" "already matches origin/main"
    assert_contains "$out" "reset --mixed $target"
    assert_contains "$out" "fetch origin"
    assert_contains "$out" "do NOT run git reset --hard"
    # Paste safety: zsh without interactivecomments passes a trailing
    # `# ...` to the command, so no printed line carries an inline comment,
    # and each hinted command is a line of its own.
    [[ "$out" != *" #"* ]] || fail "a runbook hint line carries an inline ' #' comment (not paste-safe in zsh): $out"
    assert_contains "$out" "/synced fetch origin"$'\n'
    assert_contains "$out" "/synced reset --mixed $target"$'\n'
    assert_contains "$out" "data-config-runbook:   data-config-runbook.sh check "
    assert_contains "$out" "/synced"$'\n'
    [[ "$before" == "$(git -C "$base/synced" rev-parse HEAD; git -C "$base/synced" ls-files -s)" ]] || fail "the synced-shape refusal changed HEAD or the index"
    [[ ! -e "$base/synced/data/config.json.a0-keep" ]] || fail "the synced-shape refusal wrote a keep copy"
    git -C "$base/synced" reset -q --mixed "$target"
    out="$("$rb" check "$base/synced" 2>&1)"
    assert_contains "$out" "present, untracked, ignored"
    [[ -z "$(git -C "$base/synced" status --porcelain)" ]] || fail "status not clean after the hinted reset --mixed"
    cmp -s "$base/synced/data/config.json" "$base/origin/data/config.json" || fail "the hinted reset changed data/config.json"
    # A partly synced tree (one file still old) is not the signature: no hint.
    git -C "$base/origin" archive "$target" | tar -x -C "$base/partial"
    printf 'v1\n' > "$base/partial/tool"
    rc=0; out="$("$rb" ff "$base/partial" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "partly synced ff should exit 1 (got $rc): $out"
    [[ "$out" != *"reset --mixed"* ]] || fail "a partly synced tree got the reset --mixed hint: $out"
    assert_contains "$out" "do NOT run git reset --hard"
    # 4b. Never hint when the hinted reset --mixed would be unsafe, even though
    #     the files on disk equal the ref. Each case pins one guard in tree_matches.
    #  - HEAD has a local commit the ref lacks (reset --mixed would orphan it).
    printf 'mine\n' > "$base/localc/mine"
    "${G[@]}" -C "$base/localc" add mine; "${G[@]}" -C "$base/localc" commit -q -m local
    git -C "$base/origin" archive "$target" | tar -x -C "$base/localc"
    rm -f "$base/localc/mine"
    before="$(git -C "$base/localc" rev-parse HEAD)"
    rc=0; out="$("$rb" ff "$base/localc" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "local-commit ff should exit 1 (got $rc): $out"
    [[ "$out" != *"reset --mixed"* && "$out" != *"already matches"* ]] || fail "a checkout with a local commit not in the ref got the reset --mixed hint: $out"
    [[ "$(git -C "$base/localc" rev-parse HEAD)" == "$before" ]] || fail "the local-commit refusal moved HEAD"
    #  - HEAD is already the ref and the only change is staged (reset would drop it).
    "${G[@]}" clone -q "$base/origin" "$base/staged"
    mkdir -p "$base/staged/data"; cp "$base/origin/share/config.default.json" "$base/staged/data/config.json"
    printf 'v3\n' > "$base/staged/tool"; "${G[@]}" -C "$base/staged" add tool; printf 'v2\n' > "$base/staged/tool"
    rc=0; out="$("$rb" ff "$base/staged" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "staged-only ff should exit 1 (got $rc): $out"
    [[ "$out" != *"reset --mixed"* && "$out" != *"already matches"* ]] || fail "HEAD == ref with a staged change got the reset --mixed hint: $out"
    ! git -C "$base/staged" diff --cached --quiet || fail "the staged-only refusal dropped the staged change"
    #  - The ref still tracks data/config.json (not a post-A0 target).
    printf 'v1b\n' > "$base/trk/tool"; "${G[@]}" -C "$base/trk" commit -q -am pre2
    local t2; t2="$(git -C "$base/trk" rev-parse HEAD)"
    git -C "$base/trk" reset -q --mixed HEAD~1
    rc=0; out="$("$rb" ff "$base/trk" "$t2" 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "tracking-ref ff should exit 1 (got $rc): $out"
    [[ "$out" != *"reset --mixed"* && "$out" != *"already matches"* ]] || fail "a ref that still tracks data/config.json got the reset --mixed hint: $out"
    #  - The tree equals the ref plus one untracked, unignored file.
    git -C "$base/origin" archive "$target" | tar -x -C "$base/extra"
    printf 'notes\n' > "$base/extra/notes.txt"
    rc=0; out="$("$rb" ff "$base/extra" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "extra-untracked ff should exit 1 (got $rc): $out"
    [[ "$out" != *"reset --mixed"* && "$out" != *"already matches"* ]] || fail "a tree with an extra untracked file got the reset --mixed hint: $out"
    assert_contains "$out" "notes.txt"
    # 5. Merge fails, the index reset works: "tracked again", HEAD and file unchanged, tree clean.
    mkdir -p "$base/shim"
    printf '#!/bin/sh\nfor a in "$@"; do if [ "$a" = merge ]; then\n  [ "$RB_MODE" = move ] && "$RB_GIT" -C "$RB_CO" update-ref HEAD "$RB_TARGET"\n  exit 1\nfi; done\nexec "$RB_GIT" "$@"\n' > "$base/shim/git"
    chmod +x "$base/shim/git"
    before="$(git -C "$base/failreset" rev-parse HEAD)"
    rc=0; out="$(PATH="$base/shim:$PATH" RB_GIT="$(command -v git)" RB_MODE=fail "$rb" ff "$base/failreset" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff with a failing merge should exit 1 (got $rc): $out"
    assert_contains "$out" "HEAD unchanged; data/config.json is tracked again in the index and present on disk"
    [[ "$(git -C "$base/failreset" rev-parse HEAD)" == "$before" ]] || fail "a failed merge moved HEAD"
    [[ -f "$base/failreset/data/config.json" && -z "$(git -C "$base/failreset" status --porcelain)" ]] || fail "after reset-worked the file or the index is wrong: $(git -C "$base/failreset" status --porcelain)"
    out="$("$rb" ff "$base/failreset" origin/main 2>&1)" || fail "the re-run after reset-worked failed: $out"
    assert_contains "$out" "ff done"
    # 6. Merge fails but HEAD moved anyway: said so, with the warning; rc 1.
    before="$(git -C "$base/moved" rev-parse HEAD)"
    rc=0; out="$(PATH="$base/shim:$PATH" RB_GIT="$(command -v git)" RB_MODE=move RB_CO="$base/moved" RB_TARGET="$target" "$rb" ff "$base/moved" origin/main 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ff with a moved HEAD should exit 1 (got $rc): $out"
    assert_contains "$out" "HEAD moved anyway (${before} -> ${target})"
    assert_contains "$out" "do NOT stash or reset --hard"
    [[ -f "$base/moved/data/config.json" ]] || fail "the moved-HEAD branch lost data/config.json"
    echo "ok: runbook dirty refusals warn against reset --hard/stash/checkout . when data/config.json is tracked or ignored, hint reset --mixed for a synced tree with paste-safe hint lines (never with a local commit, a staged-only change, a ref that tracks the file or an extra untracked file), and report the reset-worked and HEAD-moved merge failures"
}

test_pre_a0_release_without_data_config_recorded() {
    # Review S5: record what a release from before A0 does when its
    # data/config.json is gone (a rollback after the untracking). Result: it
    # still runs, on built-in defaults, but the shipped defaultAgent (codex)
    # is lost, so the runbook step is mandatory and the install warns.
    local pre=""
    if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        if git -C "$ROOT" cat-file -e HEAD:data/config.json 2>/dev/null; then
            pre=HEAD
        else
            local gone
            gone="$(git -C "$ROOT" log -1 --format=%H --diff-filter=D -- data/config.json 2>/dev/null || true)"
            [[ -n "$gone" ]] && pre="$gone^"
        fi
    fi
    if [[ -z "$pre" ]] || ! git -C "$ROOT" cat-file -e "$pre:cctrl" 2>/dev/null; then
        echo "SKIP: no git history for a pre-A0 release (install gate tree)"
        return 0
    fi
    local rc="$TMPDIR/a0-preA0" out_with out_without
    rm -rf "$rc"; mkdir -p "$rc/data"
    git -C "$ROOT" show "$pre:cctrl" > "$rc/cctrl"
    chmod +x "$rc/cctrl"
    git -C "$ROOT" show "$pre:data/config.json" > "$rc/data/config.json"
    out_with="$(CCTRL_NO_MAIN=1 CCTRL_USER_CONFIG="$TMPDIR/none.json" CCTRL_CONFIG_LOCAL="$TMPDIR/none.json" \
        bash -c 'source "$0"; _config_default_agent || echo none' "$rc/cctrl")"
    rm -f "$rc/data/config.json"
    out_without="$(CCTRL_NO_MAIN=1 CCTRL_USER_CONFIG="$TMPDIR/none.json" CCTRL_CONFIG_LOCAL="$TMPDIR/none.json" \
        bash -c 'source "$0"; _config_default_agent || echo none' "$rc/cctrl")"
    [[ "$out_with" == codex ]] || fail "pre-A0 release with the file: expected codex, got $out_with"
    [[ "$out_without" == none ]] || fail "pre-A0 release without the file: expected no default agent, got $out_without"
    local help_rc=0
    "$rc/cctrl" help >/dev/null 2>&1 || help_rc=$?
    [[ "$help_rc" -eq 0 ]] || fail "pre-A0 release without data/config.json failed to run (rc $help_rc)"
    grep -q 'data/config.json is missing' "$ROOT/install/self-install.sh" || fail "self-install does not warn when the file is missing"
    echo "ok: recorded: a pre-A0 release without data/config.json runs but loses defaultAgent=codex (runbook mandatory; install warns)"
}

test_self_install_writes_installed_marker_after_gate() {
    # SH-S3: .installed is written into the release after the suite gate and
    # before activation; there is no env export of the mode.
    local si="$ROOT/install/self-install.sh" gate marker swap
    gate="$(grep -n 'bash "\$SCRATCH/tests/run-tests.sh"' "$si" | head -1 | cut -d: -f1)"
    marker="$(grep -n '> "\$SCRATCH/.installed"' "$si" | head -1 | cut -d: -f1)"
    swap="$(grep -n 'mv -fh "\$NEXT_LINK" "\$CURRENT_LINK"' "$si" | head -1 | cut -d: -f1)"
    [[ -n "$gate" && -n "$marker" && -n "$swap" ]] || fail "self-install: gate/marker/swap lines not found ($gate/$marker/$swap)"
    (( gate < marker && marker < swap )) || fail "the .installed marker must come after the gate and before activation ($gate < $marker < $swap)"
    ! grep -q 'CCTRL_RUNTIME_MODE' "$si" || fail "self-install must not export a mode variable"
    grep -q 'state fix-modes' "$si" || fail "self-install does not run state fix-modes"
    echo "ok: self-install writes .installed after the gate and before the swap, with no env signal"
}

test_self_install_links_state_to_primary_checkout() {
    # Installing from a detached worktree must link data/costs/profiles/
    # .active-profile at the primary checkout, never at the worktree.
    # Fixture-only: a scratch repo with a stub suite, a scratch install root.
    local base="$TMPDIR/si-links" primary wt home bin link target
    primary="$base/primary"
    mkdir -p "$primary/install" "$primary/tests" "$base/home"
    cp "$ROOT/install/self-install.sh" "$ROOT/install/cctrl-launcher.sh" "$primary/install/"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$primary/cctrl"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$primary/tests/run-tests.sh"
    chmod +x "$primary/cctrl"
    (cd "$primary" && git init -q && git config user.email t@t.co && git config user.name t \
        && git add -A && git commit -q -m init)
    wt="$base/wt"
    (cd "$primary" && git worktree add -q --detach "$wt" HEAD)
    home="$base/home/lib"
    bin="$base/home/bin/cctrl"
    (unset TMUX TMUX_PANE; CCTRL_HOME="$home" CCTRL_BIN="$bin" bash "$wt/install/self-install.sh") >"$base/out.log" 2>&1 \
        || fail "self-install from a worktree fixture failed: $(tail -5 "$base/out.log")"
    for link in data costs profiles .active-profile; do
        target="$(readlink "$home/current/$link")"
        [[ "$target" == "$(cd "$primary" && pwd -P)/$link" ]] \
            || fail "release link $link -> $target, expected the primary checkout $primary/$link"
    done
    # A tree whose git common dir is not <checkout>/.git must refuse, not link.
    local bare="$base/bare.git" bt="$base/bare-wt"
    git clone -q --bare "$primary" "$bare"
    git -C "$bare" worktree add -q --detach "$bt" HEAD
    if (unset TMUX TMUX_PANE; CCTRL_HOME="$base/home2" CCTRL_BIN="$base/home2/bin" bash "$bt/install/self-install.sh") >"$base/out2.log" 2>&1; then
        fail "self-install from a bare-repo worktree must refuse"
    fi
    grep -q 'cannot resolve the primary checkout' "$base/out2.log" || fail "refusal lacks the clear message"
    [[ ! -e "$base/home2/releases" && ! -e "$base/home2/current" ]] \
        || fail "refused self-install wrote into CCTRL_HOME (releases/ or current exists)"
    # A refusal must also leave an existing install's current untouched.
    local before after
    before="$(readlink "$home/current")"
    printf 'x\n' >> "$wt/cctrl"
    if (unset TMUX TMUX_PANE; CCTRL_HOME="$home" CCTRL_BIN="$bin" bash "$wt/install/self-install.sh") >"$base/out3.log" 2>&1; then
        fail "self-install of a dirty tree must refuse"
    fi
    after="$(readlink "$home/current")"
    [[ "$before" == "$after" ]] || fail "refusal moved current: $before -> $after"
    git -C "$wt" checkout -q -- cctrl
    echo "ok: self-install links state at the primary checkout from a worktree, refuses when unresolved"
}

# ── build speed: suite lock + pass stamps + install-gate reuse ───────────
# All of these use temp state dirs (CCTRL_SUITE_STATE_DIR) and never touch the
# real host lock or the real stamps.

test_suite_lock_serializes_and_breaks_only_stale() {
    local d="$TMPDIR/sl" lib="$ROOT/lib/suite-gate.sh" hpid w1 w2 dead lp
    rm -rf "$d"; mkdir -p "$d"
    # A fake live holder whose command line is a run-tests.sh process.
    cat > "$d/run-tests.sh" <<HOLD
#!/usr/bin/env bash
source "$lib"
export CCTRL_SUITE_STATE_DIR="$d/state"
suite_lock_acquire
echo held > "$d/holder-up"
while [[ ! -e "$d/holder-release" ]]; do sleep 0.1; done
suite_lock_release
HOLD
    bash "$d/run-tests.sh" & hpid=$!
    local i; for i in $(seq 1 100); do [[ -e "$d/holder-up" ]] && break; sleep 0.1; done
    [[ -e "$d/holder-up" ]] || fail "fake holder never took the lock"
    lp="$d/state/suite.lock"
    [[ "$(cat "$lp/pid")" == "$hpid" ]] || fail "lock pid file does not name the holder"
    # Second full run waits, says who holds it, and does NOT break a live holder.
    ( CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_SUITE_LOCK_POLL=0.2 bash -c 'source "$0"; suite_lock_acquire; echo GOT; suite_lock_release' "$lib" ) > "$d/w1.out" 2> "$d/w1.err" & w1=$!
    # shellcheck disable=SC2034 # loop counter, not read
    for i in $(seq 1 100); do grep -q "waiting for suite lock" "$d/w1.err" 2>/dev/null && break; sleep 0.1; done
    grep -q "waiting for suite lock held by PID $hpid since" "$d/w1.err" || fail "waiter did not announce the holder: $(cat "$d/w1.err")"
    ! grep -q GOT "$d/w1.out" || fail "waiter ran concurrently with a live holder"
    kill -0 "$w1" 2>/dev/null || fail "waiter exited while the holder was alive"
    : > "$d/holder-release"
    wait "$hpid" || true
    wait "$w1" || fail "waiter failed after release"
    grep -q GOT "$d/w1.out" || fail "waiter never acquired after the holder released"
    [[ ! -e "$lp" ]] || fail "lock left behind after release"
    # Stale: holder pid dead.
    ( : ) & dead=$!; wait "$dead" || true
    mkdir -p "$lp"; printf '%s\n' "$dead" > "$lp/pid"
    CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_SUITE_LOCK_POLL=0.2 bash -c 'source "$0"; suite_lock_acquire; suite_lock_release' "$lib" 2> "$d/w2.err" \
        || fail "a dead-holder lock was not broken"
    grep -q "breaking stale lock" "$d/w2.err" || fail "stale break not announced"
    # Stale: pid alive but NOT a run-tests process (pid reuse).
    sleep 60 & w2=$!
    mkdir -p "$lp"; printf '%s\n' "$w2" > "$lp/pid"
    CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_SUITE_LOCK_POLL=0.2 bash -c 'source "$0"; suite_lock_acquire; suite_lock_release' "$lib" 2>/dev/null \
        || fail "a lock held by a live non-run-tests pid was not broken"
    kill "$w2" 2>/dev/null || true; wait "$w2" 2>/dev/null || true
    # Release never removes a lock that names someone else.
    mkdir -p "$lp"; printf '%s\n' "999999" > "$lp/pid"
    CCTRL_SUITE_STATE_DIR="$d/state" bash -c 'source "$0"; _SUITE_LOCK_HELD=1; _SUITE_LOCK_DIR_HELD="$1"; suite_lock_release' "$lib" "$lp"
    [[ -d "$lp" ]] || fail "release removed a lock that names another pid"
    echo "ok: suite lock serializes full runs, breaks dead/non-run-tests holders, never a live one"
}
