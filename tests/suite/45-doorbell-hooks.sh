# shellcheck shell=bash

# ── Plan 108: peer doorbell in `cctrl hooks run stop` ──────────────────
# Fixture: an isolated data dir, a fake tmux that answers only the doorbell's
# one exact `display-message -t %N`, a fake ps/pgrep for the Claude ancestry
# walk, a fixture Claude sessions dir and settings file. HOME is a temp dir,
# so the real ~/.claude/settings.json can never be read or written.

_bell_fixture() { # dir -> sets BELL_* and exports the env the hook runs with
    local t="$1"
    mkdir -p "$t/bin" "$t/data" "$t/sessions" "$t/meta" "$t/home/.claude" "$t/hooks"
    BELL_DIR="$t"; BELL_DATA="$t/data"; BELL_LOG="$t/tmux.log"; : > "$BELL_LOG"
    cat > "$t/bin/tmux" <<'SH'
#!/usr/bin/env bash
_l="TMUX"; for a in "$@"; do printf -v _q ' %q' "$a"; _l+="$_q"; done
printf '%s\n' "$_l" >> "${BELL_TMUX_LOG:?}"
case "${1:-}" in
    display-message)
        [[ "${3:-}" == "-t" && "${4:-}" == "${BELL_PANE:-%5}" ]] || exit 1
        printf '%s\n' "${BELL_DISPLAY:?}" ;;
    list-sessions|list-panes) exit 1 ;;
    has-session) exit 1 ;;
    *) exit 0 ;;
esac
SH
    cat > "$t/bin/ps" <<'SH'
#!/usr/bin/env bash
# BELL_PS_SIDE: a script run once, at the first ps call (the slow path's
# ancestry walk, after the bell read its state): stands in for a concurrent
# direct push writing the state file.
if [[ -n "${BELL_PS_SIDE:-}" && ! -e "$BELL_PS_SIDE.done" ]]; then : > "$BELL_PS_SIDE.done"; bash "$BELL_PS_SIDE"; fi
if [[ "${1:-}" == "-o" && "${2:-}" == "ppid=" && "${3:-}" == "-p" ]]; then
    want="$4"
    if [[ -f "${BELL_PS_MAP:-/dev/null}" ]]; then
        while read -r p pp; do [[ "$p" == "$want" ]] && { echo " $pp"; exit 0; }; done < "$BELL_PS_MAP"
    fi
    echo " ${BELL_PS_DEFAULT:-1}"
    exit 0
fi
# Process names for the Claude ancestry walk: pids in BELL_CLAUDE_PIDS are
# `claude`, every other pid is a shell.
if [[ "${1:-}" == "-o" && ( "${2:-}" == "comm=" || "${2:-}" == "args=" ) && "${3:-}" == "-p" ]]; then
    if [[ " ${BELL_CLAUDE_PIDS:-70001} " == *" $4 "* ]]; then
        [[ "$2" == "comm=" ]] && echo "claude" || echo "claude --model x"
    else
        echo "bash"
    fi
    exit 0
fi
exec /bin/ps "$@"
SH
    # pgrep stand-in that records any call. The doorbell must never use pgrep
    # to find the pane's Claude: macOS pgrep drops the caller's own ancestors
    # (no -a), and the hook always descends from that Claude. An `exit 1`
    # stub here once hid exactly that bug (plan 108 pgrep fix).
    printf '#!/usr/bin/env bash\necho "pgrep $*" >> "%s/pgrep.log"\nexit 1\n' "$t" > "$t/bin/pgrep"
    chmod +x "$t/bin/tmux" "$t/bin/ps" "$t/bin/pgrep"
    # notify/session-log stand-ins that record stdin and spam stderr.
    cp "$ROOT/cctrl" "$t/cctrl"; chmod +x "$t/cctrl"
    printf '#!/usr/bin/env bash\ncat > "%s/notify.in"\necho "notify-noise" >&2\nprintf "%%s" "${CCTRL_STOP_CONTINUING:-}" > "%s/notify.cont"\n' "$t" "$t" > "$t/hooks/notify.sh"
    chmod +x "$t/hooks/notify.sh"
    printf 'import sys\nopen("%s/sessionlog.in","w").write(sys.stdin.read())\nsys.stderr.write("sessionlog-noise\\n")\n' "$t" > "$t/hooks/session-log.py"
    cp "$ROOT/hooks/peer-doorbell.sh" "$t/hooks/peer-doorbell.sh"
    echo '{"sessionId":"sess-a","status":"idle"}' > "$t/sessions/70001.json"
    printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"cctrl hooks run stop"}]}]}}\n' > "$t/home/.claude/settings.json"
    printf '{"role":"orchestrator","orch_kind":"repo","cctrl_managed":true}\n' > "$t/meta/TMUX--t-a.json"
    export HOME="$t/home" CCTRL_DATA_DIR="$t/data" CCTRL_SESSION_METADATA_DIR="$t/meta" \
        CCTRL_CLAUDE_SESSIONS_DIR="$t/sessions" CCTRL_CLAUDE_SETTINGS="$t/home/.claude/settings.json" \
        BELL_TMUX_LOG="$BELL_LOG" BELL_PANE="%5" BELL_PS_DEFAULT=70001 \
        BELL_DISPLAY="TMUX--t-a|1700000000|70001|1"
    export PATH="$t/bin:$PATH"
    unset CCTRL_PEER BELL_PS_MAP BELL_CLAUDE_PIDS
    "$t/cctrl" peer register carol >/dev/null
    "$t/cctrl" peer register TMUX--t-a --session TMUX--t-a >/dev/null
}

_bell_send() { # to subject created_at
    CCTRL_NOW_UTC="$3" "$BELL_DIR/cctrl" peer send "$1" --from carol --subject "$2" -- "body $2" >/dev/null \
        || fail "bell fixture: send to $1 failed"
}

_bell_enable() { # json-config
    printf '%s\n' "$1" > "$BELL_DATA/doorbell.json"
}

_bell_cfg_default='{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["orchestrator"],"mode":"blocking"}'

_bell_stop() { # [stdin] -> runs the hook as a cctrl session; sets BELL_RC/BELL_OUT/BELL_ERR
    BELL_RC=0
    local _in="${1:-}"; [[ -n "$_in" ]] || _in="{}"
    printf "%s" "$_in" | CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="${BELL_SESSION_NAME:-TMUX--t-a}" \
        TMUX="/tmp/bell-fake-sock,1,0" TMUX_PANE="$BELL_PANE" \
        "$BELL_DIR/cctrl" hooks run stop > "$BELL_DIR/out" 2> "$BELL_DIR/err" || BELL_RC=$?
    BELL_OUT="$(cat "$BELL_DIR/out")"; BELL_ERR="$(cat "$BELL_DIR/err")"
}

test_doorbell_noop_outside_cctrl() {
    _bell_fixture "$TMPDIR/bell-outside"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    : > "$BELL_LOG"
    local rc=0 err
    err="$(printf '{}' | "$BELL_DIR/cctrl" hooks run stop 2>&1 >/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && -z "$err" ]] || fail "doorbell outside cctrl must be silent rc 0 (rc=$rc err=$err)"
    [[ ! -s "$BELL_LOG" ]] || fail "doorbell outside cctrl must make zero tmux calls: $(cat "$BELL_LOG")"
    [[ "$(cat "$BELL_DIR/notify.in")" == "{}" ]] || fail "notify.sh must still run outside cctrl"
    echo "ok: doorbell is a silent no-op outside cctrl with zero tmux calls"
}

test_doorbell_noop_when_disabled() {
    _bell_fixture "$TMPDIR/bell-disabled"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    : > "$BELL_LOG"
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "no doorbell.json must be a no-op (rc=$BELL_RC err=$BELL_ERR)"
    [[ ! -s "$BELL_LOG" ]] || fail "disabled doorbell must make zero tmux calls"
    _bell_enable '{"enabled":false,"baseline_at":"2026-01-01T00:00:00Z","peers":["TMUX--t-a"]}'
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "enabled:false must be a no-op"
    echo "ok: doorbell is off without an enabled doorbell.json"
}

test_doorbell_derived_name_rings() {
    _bell_fixture "$TMPDIR/bell-rings"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    _bell_stop '{"session_id":"sess-a","stop_hook_active":false}'
    [[ "$BELL_RC" -eq 2 ]] || fail "new mail must ring with exit 2, got $BELL_RC (err=$BELL_ERR)"
    assert_contains "$BELL_ERR" "1 new peer message(s) for TMUX--t-a"
    assert_contains "$BELL_ERR" "cctrl peer recv --all --as TMUX--t-a --json"
    assert_contains "$BELL_ERR" "cctrl peer ack <id> <id> ... --as TMUX--t-a"
    assert_contains "$BELL_ERR" "cctrl peer ack --batch <ack_token from that recv> --as TMUX--t-a"
    assert_not_contains "$BELL_ERR" "ack --all"
    [[ "$(jq -r 'select(.subject == "s1") | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] \
        || fail "ringing must not change mail status"
    echo "ok: derived session name rings without CCTRL_PEER"
}

test_doorbell_prefix_match_safe() {
    _bell_fixture "$TMPDIR/bell-prefix"
    "$BELL_DIR/cctrl" peer register TMUX--t-a--2 --session TMUX--t-a--2 >/dev/null
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":["TMUX--t-a","TMUX--t-a--2"],"roles":["orchestrator"]}'
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$BELL_DIR/meta/TMUX--t-a--2.json"
    export BELL_DISPLAY="TMUX--t-a--2|1700000000|70001|1"
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "pane of --2 must not ring for TMUX--t-a mail (rc=$BELL_RC err=$BELL_ERR)"
    if grep -v -- ' -t %5 ' "$BELL_LOG" | grep -q -- ' -t '; then
        fail "doorbell used a name target: $(cat "$BELL_LOG")"
    fi
    echo "ok: doorbell resolves the pane id exactly; no prefix match"
}

test_doorbell_nested_claude_noop() {
    _bell_fixture "$TMPDIR/bell-nested"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    # Fix MF2: a nested `claude -p` (pid 80001, child of the pane Claude
    # 70001) that wrote NO sessions file. The walk must stop at it (the first
    # Claude above the hook) and refuse, not skip past it to the pane Claude.
    printf '80001 70001\n' > "$BELL_DIR/psmap"
    export BELL_PS_MAP="$BELL_DIR/psmap" BELL_PS_DEFAULT=80001 BELL_CLAUDE_PIDS="70001 80001"
    [[ ! -e "$BELL_DIR/sessions/80001.json" ]] || fail "fixture: the nested Claude must have no sessions file"
    _bell_stop '{"session_id":"sess-nested"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a nested Claude without a sessions file must not ring (rc=$BELL_RC err=$BELL_ERR)"
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a nested Claude must not ring even without a Stop session_id (rc=$BELL_RC)"
    # The same nested Claude with a sessions file is refused too.
    echo '{"sessionId":"sess-nested"}' > "$BELL_DIR/sessions/80001.json"
    _bell_stop '{"session_id":"sess-nested"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a nested Claude with a sessions file must not ring (rc=$BELL_RC)"
    [[ "$(jq -r 'select(.subject == "s1") | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] || fail "nested Claude path changed mail"
    # No Claude ancestor at all (a hook not run by Claude) fails closed too.
    export BELL_PS_DEFAULT=1 BELL_CLAUDE_PIDS="70001"; unset BELL_PS_MAP
    _bell_stop
    [[ "$BELL_RC" -eq 0 ]] || fail "no Claude ancestor must not ring"
    # The pane's own Claude: a Stop session_id that differs from the pane
    # Claude's sessionId, or a pane Claude with no sessionId, fails closed.
    export BELL_PS_DEFAULT=70001
    _bell_stop '{"session_id":"some-other-session"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a mismatched Stop session_id must not ring (rc=$BELL_RC)"
    echo '{}' > "$BELL_DIR/sessions/70001.json"
    _bell_stop '{"session_id":"sess-a"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "an unknown pane sessionId must not ring (rc=$BELL_RC)"
    echo '{"sessionId":"sess-a"}' > "$BELL_DIR/sessions/70001.json"
    _bell_stop '{"session_id":"sess-a"}'
    [[ "$BELL_RC" -eq 2 ]] || fail "the pane's own Claude with a matching session_id must ring (rc=$BELL_RC err=$BELL_ERR)"
    echo "ok: doorbell rings only for the pane's own Claude (by name, session file or not) and its session_id"
}

test_doorbell_rings_from_wrapper_child_claude() {
    _bell_fixture "$TMPDIR/bell-wrapper"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    # Real-world shape: pane pid 60001 is session-wrapper.sh (not Claude),
    # Claude 70001 is its child, and the Stop hook descends from 70001.
    printf '70001 60001\n' > "$BELL_DIR/psmap"
    export BELL_PS_MAP="$BELL_DIR/psmap" BELL_PS_DEFAULT=70001 BELL_CLAUDE_PIDS="70001" \
        BELL_DISPLAY="TMUX--t-a|1700000000|60001|1"
    _bell_stop '{"session_id":"sess-a"}'
    [[ "$BELL_RC" -eq 2 ]] || fail "a hook under the wrapper's Claude child must ring (rc=$BELL_RC err=$BELL_ERR)"
    assert_contains "$BELL_ERR" "1 new peer message(s) for TMUX--t-a"
    [[ ! -s "$BELL_DIR/pgrep.log" ]] || fail "doorbell must not call pgrep: $(cat "$BELL_DIR/pgrep.log")"
    echo "ok: doorbell rings when the pane runs a wrapper and the hook descends from its Claude child"
}

test_doorbell_wrapper_nested_claude_noop() {
    _bell_fixture "$TMPDIR/bell-wrapper-nested"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    # Wrapper 60001 -> pane Claude 70001 -> tool shell 75001 -> nested
    # `claude -p` 80001 -> hook. The nearest Claude (80001) is not a direct
    # child of the pane, so no ring, with or without a sessions file.
    printf '70001 60001\n75001 70001\n80001 75001\n' > "$BELL_DIR/psmap"
    export BELL_PS_MAP="$BELL_DIR/psmap" BELL_PS_DEFAULT=80001 BELL_CLAUDE_PIDS="70001 80001" \
        BELL_DISPLAY="TMUX--t-a|1700000000|60001|1"
    _bell_stop '{"session_id":"sess-a"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a nested Claude under a wrapper pane must not ring (rc=$BELL_RC err=$BELL_ERR)"
    echo '{"sessionId":"sess-a"}' > "$BELL_DIR/sessions/80001.json"
    _bell_stop '{"session_id":"sess-a"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a nested Claude with a matching sessions file must not ring (rc=$BELL_RC)"
    # A nested Claude that is a direct child of the pane Claude is refused too.
    printf '70001 60001\n80001 70001\n' > "$BELL_DIR/psmap"
    _bell_stop '{"session_id":"sess-a"}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a Claude child of the pane Claude must not ring (rc=$BELL_RC)"
    [[ "$(jq -r 'select(.subject == "s1") | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] || fail "nested path changed mail"
    echo "ok: doorbell refuses a nested Claude under a wrapper pane"
}

test_doorbell_real_process_chain() {
    # No ps/pgrep stub: a scratch chain of REAL processes, so a lookup that
    # only works against a stub (macOS pgrep ancestor exclusion) fails here.
    # pane.sh (pane pid) -> "claude" (bash, argv0 claude) -> hook shell ->
    # cctrl hooks run stop. Only tmux is faked; no tmux server is touched.
    _bell_fixture "$TMPDIR/bell-real"
    rm -f "$BELL_DIR/bin/ps" "$BELL_DIR/bin/pgrep"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    unset BELL_DISPLAY
    cat > "$BELL_DIR/claude.sh" <<'SH'
# Runs as "claude" ($0 == claude). $1 = nested depth still to add.
if [[ "${1:-0}" -gt 0 ]]; then
    ( exec -a claude bash "$BELL_DIR/claude.sh" $(( $1 - 1 )) ); rc=$?; exit $rc
fi
printf '{"sessionId":"sess-real-%s"}\n' "$$" > "$CCTRL_CLAUDE_SESSIONS_DIR/$$.json"
printf '%s\n' "$$" > "$BELL_DIR/real-claude.pid"
printf '{"session_id":"sess-real-%s"}' "$$" | bash -c '"$BELL_DIR/cctrl" hooks run stop > "$BELL_DIR/out" 2> "$BELL_DIR/err"; rc=$?; exit $rc'
rc=$?; exit $rc
SH
    cat > "$BELL_DIR/pane.sh" <<'SH'
# The pane process: a wrapper that is not Claude and does not exec.
export BELL_DISPLAY="TMUX--t-a|1700000000|$$|1"
( exec -a claude bash "$BELL_DIR/claude.sh" "${1:-0}" ); rc=$?; exit $rc
SH
    local depth
    for depth in 0 1; do
        BELL_RC=0
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--t-a TMUX="/tmp/bell-fake-sock,1,0" TMUX_PANE="$BELL_PANE" \
            BELL_DIR="$BELL_DIR" bash "$BELL_DIR/pane.sh" "$depth" || BELL_RC=$?
        BELL_ERR="$(cat "$BELL_DIR/err")"
        if [[ "$depth" -eq 0 ]]; then
            [[ "$BELL_RC" -eq 2 ]] || fail "real chain: the pane's Claude child must ring (rc=$BELL_RC err=$BELL_ERR log=$(tail -2 "$BELL_DATA/doorbell/debug.log" 2>/dev/null))"
            assert_contains "$BELL_ERR" "1 new peer message(s) for TMUX--t-a"
            rm -f "$BELL_DATA/doorbell/state/TMUX--t-a.json"
        else
            [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "real chain: a nested Claude must not ring (rc=$BELL_RC err=$BELL_ERR)"
        fi
    done
    echo "ok: doorbell rings through a real wrapper -> claude -> hook chain and refuses a real nested one"
}

test_doorbell_stop_hook_active_guard() {
    _bell_fixture "$TMPDIR/bell-loop"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    # Five rings inside one real hour: lift the ring cap (default 4), which
    # test_doorbell_ring_cap covers; this test is about the chain cap.
    _bell_enable "$(jq -c '. + {max_rings_per_hour: 100}' <<< "$_bell_cfg_default")"
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "first stop must ring (rc=$BELL_RC)"
    # The forced continuation's own Stop: already-rung mail never rings again.
    _bell_stop '{"stop_hook_active":true}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "stop_hook_active with no new mail must not ring (rc=$BELL_RC)"
    # Fix SF2: mail that arrives during the continuation rings at its Stop,
    # instead of waiting for a turn that an idle session may never take.
    _bell_send TMUX--t-a s2 2026-02-02T00:00:00Z
    _bell_stop '{"stop_hook_active":true}'
    [[ "$BELL_RC" -eq 2 ]] || fail "mail that arrived during a continuation must ring (rc=$BELL_RC)"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json"
    [[ "$(jq -r '.chain' "$st")" == "2" ]] || fail "chain must count consecutive continuation rings: $(cat "$st")"
    # Chain cap (DOORBELL_MAX_CHAIN=3): the 3rd continuation ring is allowed,
    # the 4th is held, not dropped, and rings at the next ordinary Stop.
    _bell_send TMUX--t-a s3 2026-02-03T00:00:00Z
    _bell_stop '{"stop_hook_active":true}'
    [[ "$BELL_RC" -eq 2 ]] || fail "third ring in a chain must be allowed (rc=$BELL_RC)"
    _bell_send TMUX--t-a s4 2026-02-04T00:00:00Z
    _bell_stop '{"stop_hook_active":true}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "past the chain cap a continuation must not ring (rc=$BELL_RC)"
    local s4
    s4="$(jq -r 'select(.subject == "s4") | .id' "$BELL_DATA/messages.jsonl")"
    jq -e --arg i "$s4" '.rung[$i] == null' "$st" >/dev/null || fail "held mail must not be recorded as rung: $(cat "$st")"
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "held mail must ring at the next ordinary Stop (rc=$BELL_RC)"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    [[ "$(jq -r '.chain' "$st")" == "1" ]] || fail "an ordinary-Stop ring restarts the chain: $(cat "$st")"
    _bell_send TMUX--t-a s5 2026-02-05T00:00:00Z
    _bell_stop 'not json at all'
    [[ "$BELL_RC" -eq 2 ]] || fail "bad stdin counts as stop_hook_active=false, expected a ring, got $BELL_RC"
    echo "ok: stop_hook_active: no repeat rings, continuation mail still rings, chain capped, held mail rings later"
}

test_doorbell_ring_once_per_message() {
    _bell_fixture "$TMPDIR/bell-once"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    _bell_stop; [[ "$BELL_RC" -eq 2 ]] || fail "first stop must ring"
    _bell_stop; [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "same queued mail must not ring twice"
    _bell_send TMUX--t-a s2 2026-02-02T00:00:00Z
    _bell_stop; [[ "$BELL_RC" -eq 2 ]] || fail "a new message must ring again"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json"
    [[ "$(jq -r '.rung | length' "$st")" -eq 2 ]] || fail "state must hold the two rung ids: $(cat "$st")"
    [[ "$(stat -f '%Lp' "$st" 2>/dev/null || stat -c '%a' "$st")" == "600" ]] || fail "state file must be mode 600"
    "$BELL_DIR/cctrl" peer recv --all --as TMUX--t-a --json >/dev/null
    _bell_send TMUX--t-a s3 2026-02-03T00:00:00Z
    _bell_stop; [[ "$BELL_RC" -eq 2 ]] || fail "s3 must ring"
    [[ "$(jq -r '.rung | length' "$st")" -eq 1 ]] || fail "state must be pruned to still-queued ids: $(cat "$st")"
    echo "ok: each message rings once; state pruned to queued ids"
}

test_doorbell_baseline_skips_backlog() {
    _bell_fixture "$TMPDIR/bell-baseline"
    _bell_send TMUX--t-a old 2025-12-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "pre-baseline mail must not ring"
    _bell_send TMUX--t-a new 2026-02-01T00:00:00Z
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "post-baseline mail must ring"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    echo "ok: baseline_at keeps the backlog quiet"
}

test_doorbell_recycled_name() {
    _bell_fixture "$TMPDIR/bell-recycled"
    _bell_send TMUX--t-a prior 2026-02-01T00:00:00Z
    # The name's current occupant was created after that mail.
    jq '."TMUX--t-a".created_at = "2026-03-01T00:00:00Z"' "$BELL_DATA/peers.json" > "$BELL_DATA/p" && mv "$BELL_DATA/p" "$BELL_DATA/peers.json"
    _bell_enable "$_bell_cfg_default"
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "guard-blocked mail must not ring (rc=$BELL_RC err=$BELL_ERR)"
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json"
    jq -e '[.rung[]] == ["blocked"]' "$st" >/dev/null || fail "guard-blocked id must be recorded once: $(cat "$st")"
    # A different occupant (new session_created) resets the state.
    jq '.rung = {"msg_x":"2026-01-01T00:00:00Z"}' "$st" > "$st.t" && mv "$st.t" "$st"
    export BELL_DISPLAY="TMUX--t-a|1800000000|70001|1"
    _bell_send TMUX--t-a fresh 2026-04-01T00:00:00Z
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "deliverable mail for the new occupant must ring"
    jq -e '.occupant_created == "1800000000" and (.rung.msg_x == null)' "$st" >/dev/null \
        || fail "state must reset on a new occupant: $(cat "$st")"
    echo "ok: recycled names never ring for the prior occupant's mail"
}

test_doorbell_alias_candidates() {
    _bell_fixture "$TMPDIR/bell-alias"
    "$BELL_DIR/cctrl" peer register fleet-manager --session TMUX--t-a >/dev/null
    _bell_send fleet-manager s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "mail to a manual peer bound to this session must ring (err=$BELL_ERR)"
    assert_contains "$BELL_ERR" "cctrl peer recv --all --as fleet-manager --json"
    echo "ok: manual peers bound to the session ring under their canonical name"
}

test_doorbell_env_peer_bound_elsewhere() {
    # Fix SF1: CCTRL_PEER names a manual peer that has since been re-pointed
    # to another session (fleet-manager handover). The old session must not
    # ring for that peer's mail; the session it is bound to does.
    _bell_fixture "$TMPDIR/bell-envpeer"
    "$BELL_DIR/cctrl" peer register fleet-manager --session TMUX--t-new >/dev/null
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$BELL_DIR/meta/TMUX--t-new.json"
    _bell_send fleet-manager s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    CCTRL_PEER=fleet-manager _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "CCTRL_PEER bound to another session must not ring (rc=$BELL_RC err=$BELL_ERR)"
    # Unbound (or bound to this session) it still counts.
    jq '."fleet-manager".session = "TMUX--t-a"' "$BELL_DATA/peers.json" > "$BELL_DATA/p" && mv "$BELL_DATA/p" "$BELL_DATA/peers.json"
    jq -e '."fleet-manager".session == "TMUX--t-a"' "$BELL_DATA/peers.json" >/dev/null || fail "fixture: rebind failed"
    CCTRL_PEER=fleet-manager _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "CCTRL_PEER bound to this session must ring (rc=$BELL_RC err=$BELL_ERR)"
    assert_contains "$BELL_ERR" "--as fleet-manager"
    echo "ok: CCTRL_PEER bound to another session never rings the old one"
}

test_doorbell_debug_log() {
    # Fix SF4: the debug reasons work inside `cctrl hooks run stop` (whose
    # own stderr is discarded) by going to doorbell/debug.log, never the model.
    _bell_fixture "$TMPDIR/bell-debug"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    mkdir -p "$BELL_DATA/doorbell"; : > "$BELL_DATA/doorbell/debug"
    export BELL_PS_DEFAULT=1
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "debug must not change the outcome or reach stderr (rc=$BELL_RC err=$BELL_ERR)"
    local log="$BELL_DATA/doorbell/debug.log"
    [[ -f "$log" ]] || fail "debug.log must be written by hooks run stop"
    assert_contains "$(cat "$log")" "off: no Claude ancestor"
    [[ "$(stat -f '%Lp' "$log" 2>/dev/null || stat -c '%a' "$log")" == "600" ]] || fail "debug.log must be mode 600"
    export BELL_PS_DEFAULT=70001
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "debug on: must still ring"
    assert_contains "$(cat "$log")" "ring: TMUX--t-a 1 id(s)"
    assert_not_contains "$(cat "$log")" "body s1"
    rm -f "$BELL_DATA/doorbell/debug" "$log"
    _bell_stop
    [[ ! -e "$log" ]] || fail "no debug file and no env: nothing logged"
    CCTRL_DOORBELL_DEBUG=1 _bell_stop
    assert_contains "$(cat "$log")" "quiet: no new mail for TMUX--t-a"
    echo "ok: doorbell debug reasons land in doorbell/debug.log from hooks run stop"
}

test_doorbell_role_gate() {
    _bell_fixture "$TMPDIR/bell-role"
    printf '{"role":"worker","cctrl_managed":true}\n' > "$BELL_DIR/meta/TMUX--t-a.json"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "a worker must not ring under roles [orchestrator]"
    rm -f "$BELL_DIR/meta/TMUX--t-a.json"
    _bell_stop
    [[ "$BELL_RC" -eq 0 ]] || fail "unknown role must not ring"
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":["TMUX--t-a"],"roles":[]}'
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "an allowlisted name must ring whatever its role"
    printf '{"role":"orchestrator","orch_kind":"fleet"}\n' > "$BELL_DIR/meta/TMUX--t-a.json"
    rm -rf "$BELL_DATA/doorbell"
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["fleet-manager"]}'
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "fleet-manager role must match orchestrator+fleet"
    echo "ok: role/allowlist gate; unknown role is off"
}

test_doorbell_rename_uses_live_name() {
    _bell_fixture "$TMPDIR/bell-rename"
    "$BELL_DIR/cctrl" peer register TMUX--new --session TMUX--new >/dev/null
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$BELL_DIR/meta/TMUX--new.json"
    _bell_send TMUX--new s1 2026-02-01T00:00:00Z
    _bell_send TMUX--t-a s2 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    export BELL_DISPLAY="TMUX--new|1700000000|70001|1" BELL_SESSION_NAME="TMUX--t-a"
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "renamed session must ring for its live name"
    assert_contains "$BELL_ERR" "--as TMUX--new"
    assert_not_contains "$BELL_ERR" "TMUX--t-a"
    echo "ok: a renamed session rings under its live name"
}

test_hooks_run_stop_ordering() {
    _bell_fixture "$TMPDIR/bell-order"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    local payload='{"transcript_path":"/tmp/x","session_id":"sess-a"}'
    _bell_stop "$payload"
    [[ "$BELL_RC" -eq 2 ]] || fail "expected the bell to ring"
    [[ "$(cat "$BELL_DIR/notify.in")" == "$payload" ]] || fail "notify.sh must get the same stdin when the bell rings"
    [[ "$(cat "$BELL_DIR/sessionlog.in")" == "$payload" ]] || fail "session-log.py must get the same stdin when the bell rings"
    [[ "$(cat "$BELL_DIR/notify.cont")" == "1" ]] || fail "notify.sh must be told the turn continues"
    assert_not_contains "$BELL_ERR" "notify-noise"
    assert_not_contains "$BELL_ERR" "sessionlog-noise"
    [[ "$(printf '%s\n' "$BELL_ERR" | wc -l | tr -d ' ')" -eq 1 ]] || fail "hook stderr must be the bell line only: $BELL_ERR"
    _bell_stop "$payload"
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "no bell: exit 0 and empty stderr even though the helpers write stderr"
    [[ -z "$(cat "$BELL_DIR/notify.cont")" ]] || fail "notify.sh must not be told to skip when the bell is quiet"
    # Advisory mode never blocks.
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["orchestrator"],"mode":"advisory"}'
    _bell_send TMUX--t-a s2 2026-02-02T00:00:00Z
    _bell_stop "$payload"
    [[ "$BELL_RC" -eq 0 ]] || fail "advisory mode must exit 0"
    assert_contains "$BELL_OUT" "1 new peer message(s)"
    echo "ok: hooks run stop: bell first, helpers still run, only bell text reaches the model"
}

test_doorbell_fail_open() {
    _bell_fixture "$TMPDIR/bell-failopen"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    printf '{not json' > "$BELL_DATA/doorbell.json"
    _bell_stop; [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "malformed doorbell.json must fail open"
    _bell_enable "$_bell_cfg_default"
    cp "$BELL_DATA/messages.jsonl" "$BELL_DIR/m.bak"
    printf '{"id":"torn",' >> "$BELL_DATA/messages.jsonl"
    _bell_stop; [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "torn messages.jsonl must fail open"
    cp "$BELL_DIR/m.bak" "$BELL_DATA/messages.jsonl"
    # jq missing from PATH: a PATH with only the fakes plus core tools.
    mkdir -p "$BELL_DIR/nojq"
    local tool
    for tool in bash cat mkdir mktemp mv rm chmod date python3 dirname basename tr sed head grep od; do
        [[ -x "$(command -v "$tool")" ]] && ln -sf "$(command -v "$tool")" "$BELL_DIR/nojq/$tool"
    done
    BELL_RC=0
    printf '{}' | PATH="$BELL_DIR/bin:$BELL_DIR/nojq" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--t-a \
        TMUX="/tmp/bell-fake-sock,1,0" TMUX_PANE=%5 "$BELL_DIR/nojq/bash" "$BELL_DIR/cctrl" hooks run stop \
        >/dev/null 2>"$BELL_DIR/err" || BELL_RC=$?
    [[ "$BELL_RC" -ne 2 ]] || fail "jq missing must never ring"
    echo "ok: doorbell fails open on malformed config, torn mailbox, missing jq"
}

test_doorbell_ring_cap() {
    # Ring cap: at most max_rings_per_hour (default 4) rings per recipient per
    # rolling hour. Time is injected with CCTRL_NOW_UTC; nothing sleeps.
    _bell_fixture "$TMPDIR/bell-cap"
    _bell_enable "$_bell_cfg_default"   # no max_rings_per_hour: the default, 4
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json" i before s5
    for i in 1 2 3 4; do
        _bell_send TMUX--t-a "s$i" "2026-02-01T10:0$i:00Z"
        CCTRL_NOW_UTC="2026-02-01T10:0$i:30Z" _bell_stop
        [[ "$BELL_RC" -eq 2 ]] || fail "ring $i of 4 is under the cap and must ring (rc=$BELL_RC)"
    done
    [[ "$(jq -r '.rings | length' "$st")" -eq 4 ]] || fail "state must hold 4 ring times: $(cat "$st")"
    # The 5th within the hour is held: no block, no output, mail untouched.
    _bell_send TMUX--t-a s5 2026-02-01T10:30:00Z
    s5="$(jq -r 'select(.subject == "s5") | .id' "$BELL_DATA/messages.jsonl")"
    before="$(shasum "$BELL_DATA/messages.jsonl")"
    CCTRL_NOW_UTC=2026-02-01T10:30:30Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" && -z "$BELL_OUT" ]] || fail "5th ring in an hour must be suppressed (rc=$BELL_RC err=$BELL_ERR)"
    [[ "$(shasum "$BELL_DATA/messages.jsonl")" == "$before" ]] || fail "the cap must never change the mailbox"
    [[ "$(jq -r --arg i "$s5" 'select(.id == $i) | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] || fail "held mail must stay queued"
    jq -e --arg i "$s5" '.rung[$i] == null and (.rings | length) == 4' "$st" >/dev/null || fail "held mail must not be recorded as rung: $(cat "$st")"
    local out
    out="$(CCTRL_NOW_UTC=2026-02-01T10:30:30Z "$BELL_DIR/cctrl" peer doorbell status --json)"
    jq -e '.ring_cap == {max_rings_per_hour: 4, valid: true, source: "default", window_seconds: 3600}
        and .state["TMUX--t-a"].rings_last_hour == 4' <<< "$out" >/dev/null || fail "status must report the cap and recent rings: $out"
    assert_contains "$(CCTRL_NOW_UTC=2026-02-01T10:30:30Z "$BELL_DIR/cctrl" peer doorbell status)" "AT CAP"
    # One second before the oldest ring (10:01:30) ages out: still held.
    CCTRL_NOW_UTC=2026-02-01T11:01:29Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "still 4 rings in the last hour: must stay held (rc=$BELL_RC)"
    # Once it ages out, the held mail rings.
    CCTRL_NOW_UTC=2026-02-01T11:01:30Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "after the oldest ring ages out the held mail must ring (rc=$BELL_RC)"
    assert_contains "$BELL_ERR" "1 new peer message(s)"
    jq -e '.rings == ["2026-02-01T10:02:30Z","2026-02-01T10:03:30Z","2026-02-01T10:04:30Z","2026-02-01T11:01:30Z"]' "$st" >/dev/null \
        || fail "rings must keep only the last hour plus the new ring: $(cat "$st")"
    # An explicit cap applies too (1/hour), and a loop Stop counts like any other.
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["orchestrator"],"mode":"blocking","max_rings_per_hour":1}'
    rm -f "$st"
    _bell_send TMUX--t-a s6 2026-02-01T12:00:00Z
    CCTRL_NOW_UTC=2026-02-01T12:00:10Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "max_rings_per_hour 1: first ring allowed (rc=$BELL_RC)"
    _bell_send TMUX--t-a s7 2026-02-01T12:00:20Z
    CCTRL_NOW_UTC=2026-02-01T12:00:30Z _bell_stop '{"stop_hook_active":true}'
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "max_rings_per_hour 1: second ring held, continuation or not (rc=$BELL_RC)"
    echo "ok: ring cap: 4/hour default, 5th held with mail queued, rings again after the oldest ages out"
}

test_doorbell_ring_cap_future_and_recycled() {
    # Verify N4. (a) A ring time in the future (the clock went backwards)
    # does not count against the cap and is pruned at the next write.
    # (b) `rings` survives a new occupant_created (a recycled name): the cap is
    # per name, so a restart cannot reset it, unlike `rung`.
    _bell_fixture "$TMPDIR/bell-cap-future"
    _bell_enable "$_bell_cfg_default"   # default cap 4
    local st="$BELL_DATA/doorbell/state/TMUX--t-a.json"
    mkdir -p "$BELL_DATA/doorbell/state"
    printf '%s\n' '{"occupant_created":"1700000000","chain":0,"rung":{},"rings":["2026-02-01T11:00:00Z","2026-02-01T11:10:00Z","2026-02-01T11:20:00Z","2026-02-01T11:30:00Z"]}' > "$st"
    _bell_send TMUX--t-a f1 2026-02-01T10:00:00Z
    CCTRL_NOW_UTC=2026-02-01T10:00:30Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "future-dated ring times must not count against the cap (rc=$BELL_RC)"
    jq -e '.rings == ["2026-02-01T10:00:30Z"]' "$st" >/dev/null || fail "future ring times must be pruned at the next write: $(cat "$st")"
    # (b) Three recent rings by the old occupant, then a new one takes the name.
    printf '%s\n' '{"occupant_created":"1700000000","chain":0,"rung":{},"rings":["2026-02-01T12:00:00Z","2026-02-01T12:01:00Z","2026-02-01T12:02:00Z"]}' > "$st"
    export BELL_DISPLAY="TMUX--t-a|1800000000|70001|1"
    _bell_send TMUX--t-a r1 2026-02-01T12:10:00Z
    CCTRL_NOW_UTC=2026-02-01T12:10:30Z _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "3 of 4 rings used: the new occupant's first mail must ring (rc=$BELL_RC)"
    jq -e '.occupant_created == "1800000000"
        and .rings == ["2026-02-01T12:00:00Z","2026-02-01T12:01:00Z","2026-02-01T12:02:00Z","2026-02-01T12:10:30Z"]' "$st" >/dev/null \
        || fail "rings must be kept across a new occupant_created: $(cat "$st")"
    _bell_send TMUX--t-a r2 2026-02-01T12:20:00Z
    CCTRL_NOW_UTC=2026-02-01T12:20:30Z _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "the old occupant's rings count: the 5th ring in the hour must be held (rc=$BELL_RC err=$BELL_ERR)"
    [[ "$(jq -r 'select(.subject == "r2") | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] || fail "held mail must stay queued"
    echo "ok: ring cap ignores future ring times and keeps rings across a recycled name"
}

test_doorbell_ring_cap_invalid() {
    # An invalid max_rings_per_hour fails closed: no ring, mail stays queued.
    # null counts as absent (the default). 0 is invalid, not "no cap".
    _bell_fixture "$TMPDIR/bell-cap-invalid"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    local v out base='{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["orchestrator"],"mode":"blocking"}'
    for v in 0 -1 2.5 '"4"' true '[]' '{}' 1e9; do
        _bell_enable "$(jq -c --argjson v "$v" '. + {max_rings_per_hour: $v}' <<< "$base")"
        _bell_stop
        [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "max_rings_per_hour $v must fail closed (rc=$BELL_RC err=$BELL_ERR)"
        out="$("$BELL_DIR/cctrl" peer doorbell status --json)"
        jq -e '.ring_cap.valid == false and .ring_cap.source == "invalid" and .ring_cap.max_rings_per_hour == null' <<< "$out" >/dev/null \
            || fail "status must flag max_rings_per_hour $v as invalid: $out"
    done
    [[ "$(jq -r 'select(.subject == "s1") | .status' "$BELL_DATA/messages.jsonl")" == "queued" ]] || fail "mail must stay queued under an invalid cap"
    [[ ! -f "$BELL_DATA/doorbell/state/TMUX--t-a.json" ]] || fail "an invalid cap must not ring or record anything"
    assert_contains "$("$BELL_DIR/cctrl" peer doorbell status)" "INVALID max_rings_per_hour"
    out="$("$BELL_DIR/cctrl" peer doctor --json)"
    jq -e '.checks[] | select(.name == "doorbell_enabled") | .ring_cap_valid == false' <<< "$out" >/dev/null \
        || fail "doctor must report the invalid cap: $out"
    # Fix N3: an enabled bell with an invalid cap is silently dead, so doctor
    # fails the row (and the overall ok) and names the remedy, JSON and text.
    jq -e '(.checks[] | select(.name == "doorbell_enabled") | .ok == false and (.remedy | contains("cctrl peer doorbell enable --max-rings-per-hour N")))
        and .ok == false' <<< "$out" >/dev/null || fail "doctor must fail an enabled bell with an invalid cap, with a remedy: $out"
    out="$("$BELL_DIR/cctrl" peer doctor 2>&1)" || true
    assert_contains "$out" "doorbell_enabled: FAIL: enabled, INVALID max_rings_per_hour (never rings) (max_rings_per_hour "
    # A disabled bell is off by design: the invalid cap is reported, not failed.
    _bell_enable "$(jq -c '. + {enabled: false, max_rings_per_hour: 0}' <<< "$base")"
    out="$("$BELL_DIR/cctrl" peer doctor --json)"
    jq -e '.checks[] | select(.name == "doorbell_enabled") | .ok == true and .ring_cap_valid == false and (has("remedy") | not)' <<< "$out" >/dev/null \
        || fail "doctor must not fail a disabled bell over its cap: $out"
    # null = absent = default 4; an integral float like 4.0 is the integer 4.
    for v in null 4.0; do
        rm -rf "$BELL_DATA/doorbell"
        _bell_enable "$(jq -c --argjson v "$v" '. + {max_rings_per_hour: $v}' <<< "$base")"
        _bell_stop
        [[ "$BELL_RC" -eq 2 ]] || fail "max_rings_per_hour $v must ring (rc=$BELL_RC)"
    done
    out="$("$BELL_DIR/cctrl" peer doctor --json)"
    jq -e '.checks[] | select(.name == "doorbell_enabled") | .ok == true and .ring_cap_valid == true and .max_rings_per_hour == 4 and (has("remedy") | not)' <<< "$out" >/dev/null \
        || fail "doctor must report the effective cap: $out"
    # The debug log says why.
    mkdir -p "$BELL_DATA/doorbell"; : > "$BELL_DATA/doorbell/debug"
    _bell_enable "$(jq -c '. + {max_rings_per_hour: 0}' <<< "$base")"
    _bell_send TMUX--t-a s2 2026-02-02T00:00:00Z
    _bell_stop
    assert_contains "$(cat "$BELL_DATA/doorbell/debug.log")" "invalid max_rings_per_hour"
    rm -f "$BELL_DATA/doorbell/debug"
    echo "ok: invalid max_rings_per_hour fails closed (status/doctor flag it); null and absent mean 4"
}

test_doorbell_enable_max_rings_flag() {
    local data="$TMPDIR/bell-cap-enable" rc out
    mkdir -p "$data"
    export CCTRL_DATA_DIR="$data"
    rc=0; "$ROOT/cctrl" peer doorbell enable --peer a --max-rings-per-hour 0 >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 && ! -f "$data/doorbell.json" ]] || fail "--max-rings-per-hour 0 must be refused (rc=$rc)"
    rc=0; "$ROOT/cctrl" peer doorbell enable --peer a --max-rings-per-hour x >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--max-rings-per-hour x must be refused (rc=$rc)"
    "$ROOT/cctrl" peer doorbell enable --peer a >/dev/null
    jq -e 'has("max_rings_per_hour") | not' "$data/doorbell.json" >/dev/null || fail "no flag: the key stays absent (default)"
    "$ROOT/cctrl" peer doorbell enable --peer a --max-rings-per-hour 2 >/dev/null
    jq -e '.max_rings_per_hour == 2' "$data/doorbell.json" >/dev/null || fail "flag must write the cap: $(cat "$data/doorbell.json")"
    "$ROOT/cctrl" peer doorbell enable --role orchestrator >/dev/null
    jq -e '.max_rings_per_hour == 2' "$data/doorbell.json" >/dev/null || fail "re-enable must keep the cap: $(cat "$data/doorbell.json")"
    out="$("$ROOT/cctrl" peer doorbell status --json)"
    jq -e '.ring_cap.max_rings_per_hour == 2 and .ring_cap.source == "config"' <<< "$out" >/dev/null || fail "status must show the configured cap: $out"
    echo "ok: peer doorbell enable --max-rings-per-hour validates, writes and keeps the cap"
}

test_doorbell_move() {
    # Handover carries the bell: `peer doorbell move` swaps one .peers entry
    # for the successor's name and changes nothing else. It never widens.
    local data="$TMPDIR/bell-move" rc out f before
    mkdir -p "$data"
    export CCTRL_DATA_DIR="$data"
    f="$data/doorbell.json"
    rc=0; out="$("$ROOT/cctrl" peer doorbell move --from A --to B --json)" || rc=$?
    [[ "$rc" -eq 65 && ! -f "$f" ]] || fail "move without doorbell.json must be refused 65 (rc=$rc): $out"
    jq -e '.ok == false and .error.code == "refused"' <<< "$out" >/dev/null || fail "move refusal must be a JSON error: $out"
    assert_contains "$out" "Doorbell not configured"
    printf '%s\n' '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":["TMUX--ms--fm","TMUX--ms--orch-x"],"roles":["worker"],"mode":"advisory","deliver_default_roles":["orchestrator"],"max_rings_per_hour":2,"extra":{"k":1},"updated_at":"2026-01-01T00:00:00Z"}' > "$f"
    chmod 644 "$f"
    before="$(shasum "$f")"
    # Refusals: usage (64) and state (65); none writes.
    for args in "--from TMUX--ms--orch-x" "--to TMUX--ms--orch-x--2" "--from TMUX--ms--orch-x --to TMUX--ms--orch-x" "--from 'a b' --to c" "--from x --to y --bogus"; do
        rc=0; eval "\"\$ROOT/cctrl\" peer doorbell move $args" >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 64 ]] || fail "move $args must be a usage error 64 (rc=$rc)"
    done
    rc=0; out="$("$ROOT/cctrl" peer doorbell move --from TMUX--ms--orch-y --to TMUX--ms--orch-y--2 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "OLD not in peers must be refused 65 (rc=$rc): $out"
    assert_contains "$out" "TMUX--ms--orch-y is not in the doorbell peers"
    rc=0; out="$("$ROOT/cctrl" peer doorbell move --from TMUX--ms--orch-x --to TMUX--ms--fm 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "NEW already in peers must be refused 65 (rc=$rc): $out"
    assert_contains "$out" "TMUX--ms--fm is already in the doorbell peers"
    # A role name is never a peer name: refused as a usage error on either side.
    local role
    for role in orchestrator fleet-manager worker; do
        rc=0; out="$("$ROOT/cctrl" peer doorbell move --from TMUX--ms--orch-x --to "$role" 2>&1)" || rc=$?
        [[ "$rc" -eq 64 ]] || fail "--to $role must be refused 64 (rc=$rc): $out"
        assert_contains "$out" "is a role name, not a peer name"
        rc=0; out="$("$ROOT/cctrl" peer doorbell move --from "$role" --to TMUX--w 2>&1)" || rc=$?
        [[ "$rc" -eq 64 ]] || fail "--from $role must be refused 64 (rc=$rc): $out"
        assert_contains "$out" "is a role name, not a peer name"
    done
    [[ "$(shasum "$f")" == "$before" ]] || fail "a role-name move must not write"
    # --dry-run shows the result and writes nothing.
    out="$("$ROOT/cctrl" peer doorbell move --from TMUX--ms--orch-x --to TMUX--ms--orch-x--2 --dry-run --json)"
    jq -e '.dry_run == true and .written == false and .config.peers == ["TMUX--ms--fm","TMUX--ms--orch-x--2"]' <<< "$out" >/dev/null || fail "dry-run JSON: $out"
    [[ "$(shasum "$f")" == "$before" ]] || fail "--dry-run must not write"
    # The real move: one entry replaced in place; every other key kept; mode 600.
    out="$(CCTRL_NOW_UTC=2026-03-01T00:00:00Z "$ROOT/cctrl" peer doorbell move --from TMUX--ms--orch-x --to TMUX--ms--orch-x--2 --json)"
    jq -e '.written == true and .from == "TMUX--ms--orch-x" and .to == "TMUX--ms--orch-x--2"' <<< "$out" >/dev/null || fail "move JSON: $out"
    jq -e '. == {"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":["TMUX--ms--fm","TMUX--ms--orch-x--2"],"roles":["worker"],"mode":"advisory","deliver_default_roles":["orchestrator"],"max_rings_per_hour":2,"extra":{"k":1},"updated_at":"2026-03-01T00:00:00Z"}' "$f" >/dev/null \
        || fail "move must replace only the peer entry (and updated_at): $(cat "$f")"
    [[ "$(stat -f %Lp "$f" 2>/dev/null || stat -c %a "$f")" == 600 ]] || fail "doorbell.json must stay mode 600 after a move"
    # Not repeatable: OLD is gone now.
    rc=0; "$ROOT/cctrl" peer doorbell move --from TMUX--ms--orch-x --to TMUX--ms--orch-x--3 >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 65 ]] || fail "a second move from the same OLD must be refused (rc=$rc)"
    # A disabled bell moves too (no widening) and stays disabled.
    "$ROOT/cctrl" peer doorbell disable >/dev/null
    out="$("$ROOT/cctrl" peer doorbell move --from TMUX--ms--fm --to TMUX--ms--fm--2)"
    assert_contains "$out" "The bell is disabled"
    jq -e '.enabled == false and .peers == ["TMUX--ms--fm--2","TMUX--ms--orch-x--2"]' "$f" >/dev/null || fail "move on a disabled bell: $(cat "$f")"
    echo "ok: peer doorbell move replaces one peers entry, keeps the rest, refuses to widen"
}

test_doorbell_move_rings_successor() {
    # The live incident: doorbell.json named the predecessor, the successor
    # never rang. After `move`, the successor's Stop rings; the predecessor's
    # does not.
    _bell_fixture "$TMPDIR/bell-move-ring"
    printf '{"role":"worker","cctrl_managed":true}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--t-a.json"
    _bell_enable '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":["TMUX--t-old"],"roles":[],"mode":"blocking"}'
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_stop
    [[ "$BELL_RC" -eq 0 && -z "$BELL_ERR" ]] || fail "before the move the successor is not enabled and must not ring (rc=$BELL_RC)"
    "$BELL_DIR/cctrl" peer doorbell move --from TMUX--t-old --to TMUX--t-a >/dev/null || fail "move failed"
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "after the move the successor's Stop must ring (rc=$BELL_RC err=$BELL_ERR)"
    echo "ok: after peer doorbell move the successor's Stop rings"
}

# ── Plan 114: native step 2 (socket mode gate, peer whois, native-send log) ──

test_peer_socket_gate_argv_modes() {
    # Plan 114 (c): the argv parser behind the socket gate, on this bash and on
    # /bin/bash (3.2 on macOS) when it exists. Only a proven prompting mode
    # passes; anything doubtful is unknown, and bypass is bypass.
    local b out want
    want="$(printf '%s\n' bypassPermissions default unknown unknown unknown bypassPermissions unknown unknown unknown acceptEdits plan)"
    for b in "$BASH" /bin/bash; do
        [[ -x "$b" ]] || continue
        out="$(CCTRL_NO_MAIN=1 "$b" -c 'set -euo pipefail; source "$1"
            for c in "claude --permission-mode bypassPermissions --model x" \
                     "claude --permission-mode=default" \
                     "claude" "" \
                     "claude --permission-mode default x --permission-mode bypassPermissions" \
                     "claude --dangerously-skip-permissions --permission-mode plan" \
                     "claude --allow-dangerously-skip-permissions --permission-mode default" \
                     "claude --permission-mode" \
                     "claude --permission-mode weird" \
                     "claude * --permission-mode acceptEdits" \
                     "node /x/cli.js --permission-mode plan"; do
                _peer_argv_permission_mode "$c"; echo
            done' _ "$ROOT/cctrl" 2>/dev/null)" || fail "$b: argv parser failed"
        [[ "$out" == "$want" ]] || fail "$b: argv modes differ:
$out"
    done
    echo "ok: plan 114 argv permission-mode parser is fail-closed on bash 3.2 and 5"
}

test_peer_socket_gate_ps_failure() {
    # Plan 114 (c): a ps that fails, a dead pid and a non-numeric pid all give
    # "no socket" with recipient-mode-unknown; a proven prompting mode passes,
    # a bypass argv is refused as recipient-bypass. Real ps for the live cases.
    local bin="$TMPDIR/ps-fail-bin" out child
    mkdir -p "$bin"
    printf '#!/bin/sh\nexit 1\n' > "$bin/ps"; chmod +x "$bin/ps"
    out="$(PATH="$bin:$PATH" CCTRL_NO_MAIN=1 bash -c 'source "$1"; if _peer_socket_push_allowed "$$"; then echo ALLOWED; else echo "no $PEER_SOCKET_SKIP_REASON"; fi' _ "$ROOT/cctrl" 2>/dev/null)"
    [[ "$out" == "no recipient-mode-unknown" ]] || fail "ps failure must give no socket: $out"
    out="$(CCTRL_NO_MAIN=1 bash -c 'source "$1"; _peer_socket_push_allowed abc || echo "no $PEER_SOCKET_SKIP_REASON"' _ "$ROOT/cctrl" 2>/dev/null)"
    [[ "$out" == "no recipient-mode-unknown" ]] || fail "non-numeric pid must give no socket: $out"
    _gate_for_argv() { # argv0 -> ALLOWED or "no <reason>"
        (exec -a "$1" sleep 30) &
        child=$!
        sleep 0.2
        CCTRL_NO_MAIN=1 bash -c 'source "$1"; if _peer_socket_push_allowed "$2"; then echo ALLOWED; else echo "no $PEER_SOCKET_SKIP_REASON"; fi' _ "$ROOT/cctrl" "$child" 2>/dev/null
        kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true
    }
    out="$(_gate_for_argv 'claude --permission-mode default')"
    [[ "$out" == "ALLOWED" ]] || fail "a proven default mode must allow the socket: $out"
    out="$(_gate_for_argv 'claude --permission-mode bypassPermissions')"
    [[ "$out" == "no recipient-bypass" ]] || fail "bypass argv must refuse the socket: $out"
    out="$(_gate_for_argv 'claude --dangerously-skip-permissions')"
    [[ "$out" == "no recipient-bypass" ]] || fail "--dangerously-skip-permissions must refuse the socket: $out"
    out="$(_gate_for_argv 'claude')"
    [[ "$out" == "no recipient-mode-unknown" ]] || fail "no flag must refuse the socket: $out"
    # Dead pid: ps finds nothing.
    (exit 0) & child=$!; wait "$child" 2>/dev/null || true
    out="$(CCTRL_NO_MAIN=1 bash -c 'source "$1"; _peer_socket_push_allowed "$2" || echo "no $PEER_SOCKET_SKIP_REASON"' _ "$ROOT/cctrl" "$child" 2>/dev/null)"
    [[ "$out" == "no recipient-mode-unknown" ]] || fail "dead pid must give no socket: $out"
    # The gate adds nothing to the frame and has no override switch.
    local body
    body="$(sed -n '/^_peer_socket_push_allowed()/,/^}/p' "$ROOT/cctrl")"
    assert_not_contains "$body" 'CCTRL_'
    assert_not_contains "$(sed -n '/^_peer_socket_deliver()/,/^}/p' "$ROOT/cctrl")" 'from-mode'
    echo "ok: plan 114 socket gate fails closed on ps failure, dead pid, bypass and unknown argv"
}

test_peer_socket_gate_stubbed_defer_and_paste() {
    # Plan 114 (c), stubbed tmux (110 T2 style): a doorbell-enabled recipient
    # with a live socket and a bypass argv. A busy, dialog or draft pane still
    # defers (the paste path keeps its own fail-closed readiness check); an
    # idle one gets exactly one tmux paste and zero socket frames.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/sgate-data" log="$TMPDIR/sgate-tmux.log" sdir="$TMPDIR/sgate-sessions" out
    local sockdir sock frames lpid child i
    setup_delivery_peers "$data"
    mkdir -p "$TMPDIR/sgate-cq"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register sgq --dir "$TMPDIR/sgate-cq" --agent claude --session TMUX--sgq >/dev/null
    enable_delivery_bell "$data" sgq
    sockdir="$(mktemp -d /tmp/cctrl-sock.XXXXXX)" || fail "mktemp failed"
    sock="$sockdir/s"; frames="$sockdir/frames"; : > "$frames"
    python3 -I -c '
import socket, sys, time
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sys.argv[1]); srv.listen(8); srv.settimeout(0.5)
end = time.time() + 60
while time.time() < end:
    try: conn, _ = srv.accept()
    except socket.timeout: continue
    with open(sys.argv[2], "ab") as f: f.write(b"accept\n")
    conn.close()
' "$sock" "$frames" &
    lpid=$!
    (exec -a "claude --permission-mode bypassPermissions" sleep 120) &
    child=$!
    _sgate_cleanup() { kill "$lpid" "$child" 2>/dev/null || true; wait "$lpid" "$child" 2>/dev/null || true; rm -rf "$sockdir"; }
    for i in 1 2 3 4 5 6 7 8 9 10; do [[ -S "$sock" ]] && break; sleep 0.2; done
    [[ -S "$sock" ]] || { _sgate_cleanup; fail "listener did not start"; }
    local idle modal draft
    idle="$(printf '%s\n' '● done.' '────────────────────' '❯ ' '────────────────────')"
    modal="$(printf '%s\n' '│ Do you want to proceed?   │' '│ ❯ 1. Yes                  │' '│   2. No                   │')"
    draft="$(printf '%s\n' '────────────────────' '❯ half typed reply' '────────────────────')"
    _sgate_case() { # label status capture expected
        rm -rf "$sdir"; write_claude_session_file "$sdir" "$child" "$2" "$sock"
        : > "$log"
        CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send sgq --from orchestrator --json -- "gate $1" >/dev/null
        out="$(env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--sgq" TMUX_FAKE_CAPTURE_PANE="$3" \
            TMUX_FAKE_PANE_PID="$child" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DATA_DIR="$data" \
            CCTRL_NOW_UTC="2099-01-0$5T00:00:00Z" "$ROOT/cctrl" peer deliver sgq --json)" \
            || { _sgate_cleanup; fail "$1: deliver must exit 0: $out"; }
        jq -e --arg w "$4" '.results[0].status == $w' <<< "$out" >/dev/null || { _sgate_cleanup; fail "$1: expected $4: $out"; }
        if [[ "$4" == deferred ]]; then
            grep -q 'paste-buffer' "$log" && { _sgate_cleanup; fail "$1: a deferred pane got a paste"; }
        else
            [[ "$(grep -c 'paste-buffer' "$log")" -eq 1 ]] || { _sgate_cleanup; fail "$1: expected exactly one paste"; }
        fi
        return 0
    }
    _sgate_case busy busy "$idle" deferred 1
    _sgate_case modal idle "$modal" deferred 2
    _sgate_case draft idle "$draft" deferred 3
    _sgate_case idle idle "$idle" nudged 4
    jq -e '.results[0].socket_skipped_reason == "recipient-bypass" and .results[0].target == "TMUX--sgq"' <<< "$out" >/dev/null \
        || { _sgate_cleanup; fail "idle bypass recipient: expected a tmux nudge with recipient-bypass: $out"; }
    sleep 0.5
    [[ ! -s "$frames" ]] || { _sgate_cleanup; fail "the socket was connected to: $(cat "$frames")"; }
    _sgate_cleanup
    echo "ok: plan 114 socket gate keeps busy/dialog/draft deferred and pastes to an idle bypass recipient"
}

# Plan 114 (a) fixture: a real child process (argv set with exec -a), a real
# AF_UNIX listener bound under a private mktemp dir that counts accepts, and
# the child's Claude session file in a scratch sessions dir. Never
# ~/.claude or /tmp/cc-socks. Sets WH_PID WH_SOCK WH_DIR WH_SDIR WH_ACCEPTS WH_LPID.
_whois_fixture() { # sessions-dir argv0 [tmux-claim] [name]
    WH_SDIR="$1"
    local argv0="$2" claim="${3:-}" name="${4:-fixture worker (TMUX--wh-a)}" i lstart
    mkdir -p "$WH_SDIR"
    WH_DIR="$(mktemp -d /tmp/cctrl-sock.XXXXXX)" || fail "mktemp failed"
    (exec -a "$argv0" sleep 300) &
    WH_PID=$!
    WH_SOCK="$WH_DIR/$WH_PID.sock"; WH_ACCEPTS="$WH_DIR/accepts"; : > "$WH_ACCEPTS"
    python3 -I -c '
import socket, sys, time
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sys.argv[1]); srv.listen(8); srv.settimeout(0.3)
end = time.time() + 120
while time.time() < end:
    try: conn, _ = srv.accept()
    except socket.timeout: continue
    with open(sys.argv[2], "ab") as f: f.write(b"accept\n")
    conn.close()
' "$WH_SOCK" "$WH_ACCEPTS" &
    WH_LPID=$!
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [[ -S "$WH_SOCK" ]] && break; sleep 0.2; done
    [[ -S "$WH_SOCK" ]] || { _whois_cleanup; fail "whois listener did not start"; }
    lstart="$(LC_ALL=C TZ=UTC ps -o lstart= -p "$WH_PID")"
    jq -n --arg pid "$WH_PID" --arg ps "$lstart" --arg sock "$WH_SOCK" --arg tmux "$claim" --arg name "$name" \
        '{pid:($pid|tonumber), sessionId:"wh-sid", name:$name, nameSource:"user", entrypoint:"cli",
          kind:"interactive", procStart:$ps, messagingSocketPath:$sock, status:"idle",
          bridgeSessionId:"BRIDGE-CANARY-1"} + (if $tmux != "" then {tmux:$tmux} else {} end)' > "$WH_SDIR/$WH_PID.json"
}
_whois_cleanup() {
    kill "${WH_PID:-}" "${WH_LPID:-}" 2>/dev/null || true
    wait "${WH_PID:-}" "${WH_LPID:-}" 2>/dev/null || true
    [[ -n "${WH_DIR:-}" ]] && rm -rf -- "$WH_DIR"
    return 0
}
_whois() { # args... -> WH_OUT, WH_RC (sessions dir from WH_SDIR)
    WH_RC=0
    WH_OUT="$(CCTRL_CLAUDE_SESSIONS_DIR="$WH_SDIR" "$ROOT/cctrl" peer whois "$@" 2>&1)" || WH_RC=$?
}

test_peer_whois_usage() {
    # Plan 114 (a): usage errors exit 64; a non-local address is not-local (3).
    WH_SDIR="$TMPDIR/whois-usage-sessions"; mkdir -p "$WH_SDIR"
    local a
    _whois; [[ "$WH_RC" -eq 64 ]] || fail "no address must exit 64, got $WH_RC"
    for a in "relative/x.sock" "uds:relative.sock" "pid:abc" "/tmp/../etc/x.sock" "uds:/tmp/a/./b.sock" "--bogus"; do
        _whois "$a"; [[ "$WH_RC" -eq 64 ]] || fail "'$a' must exit 64, got $WH_RC: $WH_OUT"
    done
    _whois /tmp/a.sock /tmp/b.sock; [[ "$WH_RC" -eq 64 ]] || fail "two addresses must exit 64"
    _whois bridge:x --json
    [[ "$WH_RC" -eq 3 ]] || fail "bridge:x must exit 3, got $WH_RC"
    jq -e '.verdict == "not-local" and .authenticated == false and (.notes | index("check via the mailbox; native cannot be verified cross-host")) != null' <<< "$WH_OUT" >/dev/null \
        || fail "bridge:x must be not-local with the mailbox hint: $WH_OUT"
    _whois --help; [[ "$WH_RC" -eq 0 ]] || fail "--help must exit 0"
    assert_contains "$WH_OUT" "never proof of identity"
    echo "ok: plan 114 peer whois usage and not-local verdicts"
}

test_peer_whois_consistent_no_tmux() {
    # Plan 114 (a): every check agrees -> consistent, exit 0, and the socket
    # was never connected to. Also on /bin/bash (3.2 on macOS).
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    _whois_fixture "$TMPDIR/whois-ok-sessions" "claude --permission-mode bypassPermissions" "TMUX--wh-a:@1.%7"
    _whois "uds:$WH_SOCK" --no-tmux --json --name "fixture worker (TMUX--wh-a)" --mode bypass
    local out="$WH_OUT" rc="$WH_RC" out_pid out32="" rc32=0
    _whois "pid:$WH_PID" --no-tmux
    out_pid="$WH_OUT"
    if [[ -x /bin/bash ]]; then
        out32="$(CCTRL_CLAUDE_SESSIONS_DIR="$WH_SDIR" /bin/bash "$ROOT/cctrl" peer whois "$WH_SOCK" --no-tmux --json 2>&1)" || rc32=$?
    fi
    sleep 0.5
    local accepts; accepts="$(wc -l < "$WH_ACCEPTS" | tr -d ' ')"
    _whois_cleanup
    [[ "$rc" -eq 0 ]] || fail "consistent fixture must exit 0, got $rc: $out"
    jq -e '.verdict == "consistent" and .authenticated == false and .reasons == []
        and .socket.exists and .socket.is_socket and (.socket.symlink | not) and .socket.owner_is_me and .socket.dir_private
        and .process.alive and .process.proc_start_match == true and .process.argv_mode == "bypassPermissions"
        and .claude_session.session_id == "wh-sid" and .claude_session.bridge_connected == true
        and .tmux.checked == false and .tmux.session == "TMUX--wh-a" and .tmux.pane == "%7"
        and .claims.name.matches == true and .claims.name.tmux_id_in_name == true and .claims.mode.consistent == true
        and .peer.name == "TMUX--wh-a" and .peer.doorbell_enabled == false' <<< "$out" >/dev/null \
        || fail "consistent whois JSON wrong: $out"
    assert_not_contains "$out" "BRIDGE-CANARY-1"
    assert_contains "$out_pid" "VERDICT   consistent"
    assert_contains "$out_pid" "not authentication"
    assert_not_contains "$out_pid" "BRIDGE-CANARY-1"
    if [[ -x /bin/bash ]]; then
        [[ "$rc32" -eq 0 ]] || fail "/bin/bash whois must exit 0, got $rc32: $out32"
        jq -e '.verdict == "consistent"' <<< "$out32" >/dev/null || fail "/bin/bash whois differs: $out32"
    fi
    [[ "$accepts" -eq 0 ]] || fail "whois connected to the socket ($accepts accepts)"
    echo "ok: plan 114 peer whois is consistent for a matching fixture and never opens the socket"
}

test_peer_whois_dead_and_reused() {
    # Plan 114 (a): a gone pid is dead; a procStart off by one second (pid
    # reuse) is dead too.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    _whois_fixture "$TMPDIR/whois-dead-sessions" "claude --permission-mode bypassPermissions" "TMUX--wh-a:@1.%7"
    local f="$WH_SDIR/$WH_PID.json" want shifted
    want="$(jq -r .procStart "$f")"
    shifted="$(python3 -I -c 'import sys,datetime; d=datetime.datetime.strptime(" ".join(sys.argv[1].split()), "%a %b %d %H:%M:%S %Y")+datetime.timedelta(seconds=1); print(d.strftime("%a %b ") + str(d.day).rjust(2) + d.strftime(" %H:%M:%S %Y"))' "$want")"
    jq --arg p "$shifted" '.procStart = $p' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    _whois "uds:$WH_SOCK" --no-tmux --json
    local reused="$WH_OUT" reused_rc="$WH_RC"
    kill "$WH_PID" 2>/dev/null; wait "$WH_PID" 2>/dev/null || true
    _whois "uds:$WH_SOCK" --no-tmux --json
    local dead="$WH_OUT" dead_rc="$WH_RC"
    _whois_cleanup
    [[ "$reused_rc" -eq 3 ]] || fail "pid reuse must exit 3"
    jq -e '.verdict == "dead" and .process.proc_start_match == false' <<< "$reused" >/dev/null || fail "procStart off by 1s must be dead: $reused"
    [[ "$dead_rc" -eq 3 ]] || fail "dead pid must exit 3"
    jq -e '.verdict == "dead" and .process.alive == false' <<< "$dead" >/dev/null || fail "killed pid must be dead: $dead"
    echo "ok: plan 114 peer whois reports dead pids and pid reuse"
}

test_peer_whois_unknown_ambiguous() {
    # Plan 114 (a): no session file names the socket -> unknown; two do ->
    # unknown, ambiguous. *.key files are never read.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    _whois_fixture "$TMPDIR/whois-unk-sessions" "claude --permission-mode default" "TMUX--wh-a:@1.%7"
    jq '.pid = 1' "$WH_SDIR/$WH_PID.json" > "$WH_SDIR/1.json"
    _whois "uds:$WH_SOCK" --no-tmux --json
    local amb="$WH_OUT" amb_rc="$WH_RC"
    rm -f "$WH_SDIR/1.json" "$WH_SDIR/$WH_PID.json"
    printf 'not json' > "$WH_SDIR/$WH_PID.key"; chmod 000 "$WH_SDIR/$WH_PID.key"
    _whois "uds:$WH_SOCK" --no-tmux --json
    local none="$WH_OUT" none_rc="$WH_RC"
    _whois "pid:$WH_PID" --no-tmux --json
    local bypid="$WH_OUT"
    chmod 600 "$WH_SDIR/$WH_PID.key"
    _whois_cleanup
    [[ "$amb_rc" -eq 3 ]] || fail "ambiguous must exit 3"
    jq -e '.verdict == "unknown" and any(.reasons[]; test("ambiguous"))' <<< "$amb" >/dev/null || fail "two files must be unknown/ambiguous: $amb"
    [[ "$none_rc" -eq 3 ]] || fail "unknown must exit 3"
    jq -e '.verdict == "unknown" and any(.reasons[]; test("no session file names this socket"))' <<< "$none" >/dev/null || fail "no file must be unknown: $none"
    jq -e '.verdict == "unknown"' <<< "$bypid" >/dev/null || fail "pid with no session file must be unknown: $bypid"
    echo "ok: plan 114 peer whois is unknown for no or several session files"
}

test_peer_whois_socket_shape() {
    # Plan 114 (a): a symlink to the socket, a regular file, and a socket in
    # a group/other-writable dir are each inconsistent with a reason.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    _whois_fixture "$TMPDIR/whois-shape-sessions" "claude --permission-mode default" "TMUX--wh-a:@1.%7"
    local f="$WH_SDIR/$WH_PID.json" link="$WH_DIR/link.sock" reg="$WH_DIR/$WH_PID.reg" o1 o2 o3
    ln -s "$WH_SOCK" "$link"
    jq --arg s "$link" '.messagingSocketPath = $s' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    _whois "uds:$link" --no-tmux --json; o1="$WH_OUT"
    : > "$reg"
    jq --arg s "$reg" '.messagingSocketPath = $s' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    _whois "uds:$reg" --no-tmux --json; o2="$WH_OUT"
    jq --arg s "$WH_SOCK" '.messagingSocketPath = $s' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    chmod 0777 "$WH_DIR"
    _whois "uds:$WH_SOCK" --no-tmux --json; o3="$WH_OUT"
    chmod 0700 "$WH_DIR"
    sleep 0.3
    local accepts; accepts="$(wc -l < "$WH_ACCEPTS" | tr -d ' ')"
    _whois_cleanup
    jq -e '.verdict == "inconsistent" and .socket.symlink == true and any(.reasons[]; test("symlink"))' <<< "$o1" >/dev/null || fail "symlink: $o1"
    jq -e '.verdict == "inconsistent" and .socket.is_socket == false and any(.reasons[]; test("not a socket"))' <<< "$o2" >/dev/null || fail "regular file: $o2"
    jq -e '.verdict == "inconsistent" and .socket.dir_private == false and any(.reasons[]; test("not private"))' <<< "$o3" >/dev/null || fail "0777 dir: $o3"
    [[ "$accepts" -eq 0 ]] || fail "whois followed a link into the socket ($accepts accepts)"
    echo "ok: plan 114 peer whois rejects symlinked, non-socket and shared-dir sockets"
}

test_peer_whois_claims() {
    # Plan 114 (a): claims are checked against the real ps argv. A bypass
    # claim against a default argv, or a wrong name, is inconsistent; an argv
    # with no flag cannot check the mode (consistent: null), which is never
    # a pass.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    _whois_fixture "$TMPDIR/whois-claims-sessions" "claude --permission-mode default" "TMUX--wh-a:@1.%7"
    _whois "uds:$WH_SOCK" --no-tmux --json --mode bypass; local m1="$WH_OUT" m1rc="$WH_RC"
    _whois "uds:$WH_SOCK" --no-tmux --json --name "someone else (TMUX--wh-a)"; local n1="$WH_OUT"
    _whois "uds:$WH_SOCK" --no-tmux --json --name "fixture worker"; local n2="$WH_OUT"
    _whois "uds:$WH_SOCK" --no-tmux --mode bypass; local txt="$WH_OUT"
    _whois_cleanup
    _whois_fixture "$TMPDIR/whois-claims2-sessions" "claude" "TMUX--wh-a:@1.%7"
    _whois "uds:$WH_SOCK" --no-tmux --json --mode bypass; local m2="$WH_OUT"
    _whois_cleanup
    [[ "$m1rc" -eq 3 ]] || fail "bypass claim vs default argv must exit 3"
    jq -e '.verdict == "inconsistent" and .claims.mode.consistent == false and .process.argv_mode == "default"' <<< "$m1" >/dev/null || fail "mode mismatch: $m1"
    jq -e '.verdict == "inconsistent" and .claims.name.matches == false' <<< "$n1" >/dev/null || fail "name mismatch: $n1"
    jq -e '.verdict == "inconsistent" and .claims.name.tmux_id_in_name == false' <<< "$n2" >/dev/null || fail "name without tmux id: $n2"
    assert_contains "$txt" "INCONSISTENT"
    jq -e '.claims.mode.consistent == null and .process.argv_mode == "unknown" and any(.notes[]; test("not checkable"))' <<< "$m2" >/dev/null || fail "no-flag argv must give consistent:null: $m2"
    echo "ok: plan 114 peer whois checks name and mode claims against the session file and argv"
}

test_peer_whois_pane_binding_real_tmux() {
    # Plan 114 (a), REAL tmux on the suite's private shim: the session file's
    # pane claim must name the pane whose process is (an ancestor of) the pid.
    # A counting wrapper in front of the shim proves exactly one list-panes
    # per whois, and none with --no-tmux.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    [[ -n "${CCTRL_TEST_TMUX_SHIM:-}" ]] || { echo "skip: no tmux"; return 0; }
    local s="TMUX--wh-bind-$$" bin="$TMPDIR/whois-tmux-count" calls="$TMPDIR/whois-tmux-calls" pane pane_pid sp n i
    mkdir -p "$bin"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexec "%s" "$@"\n' "$calls" "$CCTRL_TEST_TMUX_SHIM" > "$bin/tmux"
    chmod +x "$bin/tmux"
    tmux new-session -d -s "$s" -x 80 -y 20 "bash -c '(exec -a \"claude --permission-mode bypassPermissions\" sleep 300) & wait'" || fail "tmux new-session failed"
    _wh_bind_cleanup() { tmux kill-session -t "=$s" 2>/dev/null || true; _whois_cleanup; }
    for n in 1 2 3 4 5 6 7 8 9 10; do
        IFS=' ' read -r pane pane_pid < <(tmux list-panes -t "=$s:" -F '#{pane_id} #{pane_pid}' | head -1)
        sp="$(ps -A -o pid=,ppid= | awk -v p="$pane_pid" '$2 == p { print $1 }' | head -1)"
        [[ -n "$sp" ]] && break; sleep 0.2
    done
    [[ -n "$sp" ]] || { tmux kill-session -t "=$s" 2>/dev/null || true; fail "no pane child"; }
    # Bind the fixture's socket/session file to the pane's real child.
    _whois_fixture "$TMPDIR/whois-bind-sessions" "claude --permission-mode default" "$s:@1.$pane" "x ($s)"
    local f="$WH_SDIR/$WH_PID.json" lstart
    lstart="$(LC_ALL=C TZ=UTC ps -o lstart= -p "$sp")"
    jq --argjson p "$sp" --arg ps "$lstart" '.pid = $p | .procStart = $ps' "$f" > "$WH_SDIR/$sp.json"
    rm -f "$f"
    local -a e=(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$WH_SDIR")
    # The socket name carries the fixture pid, not the pane child's: use a
    # pid-free name so only the session file binds it.
    mv "$WH_SOCK" "$WH_DIR/s"; WH_SOCK="$WH_DIR/s"
    jq --arg s "$WH_SOCK" '.messagingSocketPath = $s' "$WH_SDIR/$sp.json" > "$WH_SDIR/x.tmp" && mv "$WH_SDIR/x.tmp" "$WH_SDIR/$sp.json"
    local ok wrong_pane nondesc rc_ok=0 nt
    : > "$calls"
    ok="$(env "${e[@]}" "$ROOT/cctrl" peer whois "uds:$WH_SOCK" --json)" || rc_ok=$?
    local calls_ok; calls_ok="$(grep -c '^list-panes' "$calls" || true)"
    : > "$calls"
    nt="$(env "${e[@]}" "$ROOT/cctrl" peer whois "uds:$WH_SOCK" --no-tmux --json)" || true
    local calls_nt; calls_nt="$(grep -c . "$calls" || true)"
    jq '.tmux = ($s + ":@1.%999999")' --arg s "$s" "$WH_SDIR/$sp.json" > "$WH_SDIR/x.tmp" && mv "$WH_SDIR/x.tmp" "$WH_SDIR/$sp.json"
    wrong_pane="$(env "${e[@]}" "$ROOT/cctrl" peer whois "uds:$WH_SOCK" --json)" || true
    # A pid that is not the pane's process or its descendant: the fixture's
    # own sleep, which runs outside the pane.
    jq --argjson p "$WH_PID" --arg t "$s:@1.$pane" --arg ps "$(LC_ALL=C TZ=UTC ps -o lstart= -p "$WH_PID")" \
        '.pid = $p | .tmux = $t | .procStart = $ps' "$WH_SDIR/$sp.json" > "$WH_SDIR/$WH_PID.json"
    rm -f "$WH_SDIR/$sp.json"
    nondesc="$(env "${e[@]}" "$ROOT/cctrl" peer whois "uds:$WH_SOCK" --json)" || true
    _wh_bind_cleanup
    [[ "$rc_ok" -eq 0 ]] || fail "bound pane must be consistent (rc $rc_ok): $ok"
    jq -e --arg s "$s" --arg p "$pane" '.verdict == "consistent" and .tmux.checked and .tmux.bound == true and .tmux.session == $s and .tmux.pane == $p' <<< "$ok" >/dev/null || fail "bound: $ok"
    [[ "$calls_ok" -eq 1 ]] || fail "whois must run exactly one list-panes, ran $calls_ok: $(cat "$calls")"
    [[ "$calls_nt" -eq 0 ]] || fail "--no-tmux must run no tmux command, ran $calls_nt"
    jq -e '.tmux.checked == false and .verdict == "consistent"' <<< "$nt" >/dev/null || fail "--no-tmux: $nt"
    jq -e '.verdict == "inconsistent" and any(.reasons[]; test("not found"))' <<< "$wrong_pane" >/dev/null || fail "wrong pane: $wrong_pane"
    jq -e '.verdict == "inconsistent" and .tmux.bound == false and any(.reasons[]; test("descendant"))' <<< "$nondesc" >/dev/null || fail "non-descendant: $nondesc"
    echo "ok: plan 114 peer whois binds the socket to its pane with one read-only list-panes"
}

test_peer_whois_static_readonly() {
    # Plan 114 (a) lint: whois and its resolver never touch a socket, signal,
    # write, lock the mailbox or read *.key files. The pattern is split so
    # this test does not match itself.
    local fn body hits="" pat
    pat='socat|createConnection|nc -U|socket[.]socket|send-keys|paste-buffer|kil''l|mktemp|>>|_mailbox_lock|[.]key'
    for fn in _peer_cmd_whois _peer_record_for_pid _peer_pid_descends_from _peer_whois_list_panes _peer_argv_permission_mode; do
        body="$(sed -n "/^$fn() {/,/^}/p" "$ROOT/cctrl")"
        [[ -n "$body" ]] || fail "$fn not found"
        hits+="$(printf '%s\n' "$body" | grep -nE -- "$pat" | sed "s|^|$fn:|" || true)"
    done
    [[ -z "$hits" ]] || fail "whois read-only lint:
$hits"
    # The only tmux subcommand whois runs is list-panes.
    hits="$(sed -n '/^_peer_whois_list_panes() {/,/^}/p' "$ROOT/cctrl" | grep -oE 'tmux [a-z-]+' | sort -u | grep -v '^tmux list-panes$' || true)"
    [[ -z "$hits" ]] || fail "whois runs a tmux command other than list-panes: $hits"
    echo "ok: plan 114 whois code is read-only by construction"
}

test_peer_whois_registry() {
    # Plan 114 (a): the PEER line comes from peers.json entries bound to the
    # pane's session, its session record (role/kind/host) and the doorbell
    # rule. Reads only: peers.json, the record and doorbell.json are unchanged.
    command -v python3 >/dev/null || { echo "skip: no python3"; return 0; }
    local data="$TMPDIR/whois-reg-data" meta="$TMPDIR/whois-reg-meta" before after out
    mkdir -p "$data" "$meta" "$TMPDIR/whois-reg-dir"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register wh-fm --dir "$TMPDIR/whois-reg-dir" --agent claude --session TMUX--wh-a --alias fleet-boss >/dev/null
    printf '{"role":"orchestrator","orch_kind":"fleet","host":"studio","purpose":"fleet"}\n' > "$meta/TMUX--wh-a.json"
    enable_delivery_bell "$data" wh-fm
    _whois_fixture "$TMPDIR/whois-reg-sessions" "claude --permission-mode bypassPermissions" "TMUX--wh-a:@1.%7"
    before="$(cd "$data" && cksum peers.json doorbell.json; cksum "$meta/TMUX--wh-a.json")"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_CLAUDE_SESSIONS_DIR="$WH_SDIR" "$ROOT/cctrl" peer whois "uds:$WH_SOCK" --no-tmux --json)" || true
    after="$(cd "$data" && cksum peers.json doorbell.json; cksum "$meta/TMUX--wh-a.json")"
    local files_after; files_after="$(ls -A "$data" | tr '\n' ' ')"
    _whois_cleanup
    jq -e '.verdict == "consistent" and .peer.name == "wh-fm" and (.peer.aliases | index("fleet-boss")) != null
        and .peer.role == "orchestrator" and .peer.kind == "fleet" and .peer.host == "studio" and .peer.doorbell_enabled == true' <<< "$out" >/dev/null \
        || fail "whois registry fields wrong: $out"
    [[ "$before" == "$after" ]] || fail "whois changed a registry file"
    [[ "$files_after" != *lock* ]] || fail "whois left a lock in the data dir: $files_after"
    echo "ok: plan 114 peer whois reads the registry, session record and doorbell without writing"
}

# Plan 114 (b) fixture: run the SendMessage log hook through cctrl with a
# scratch data dir, sessions dir and host id. Args: data-dir json [env...].
_nsl_run() {
    local data="$1" json="$2"; shift 2
    NSL_RC=0
    NSL_OUT="$(printf '%s' "$json" | env CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" \
        CCTRL_CLAUDE_SESSIONS_DIR="${NSL_SDIR:-$data/no-sessions}" "$@" "$ROOT/cctrl" hooks run native-send-log 2>&1)" || NSL_RC=$?
}
_nsl_fixture() { # data-dir -> host id file written, log path in NSL_LOG
    mkdir -p "$1"
    printf '0123456789abcdef0123456789abcdef\n' > "$1/host-id"
    NSL_LOG="$1/native-sends.0123456789abcdef0123456789abcdef.jsonl"
}
_nsl_pre() { # tool_use_id to message [summary] [notify]
    jq -cn --arg id "$1" --arg to "$2" --arg m "$3" --arg s "${4:-}" --argjson n "${5:-false}" \
        '{session_id:"sess-1",hook_event_name:"PreToolUse",tool_name:"SendMessage",tool_use_id:$id,
          tool_input:({to:$to,message:$m,notify_when_idle:$n} + (if $s != "" then {summary:$s} else {} end))}'
}
_nsl_post() { # tool_use_id response-text
    jq -cn --arg id "$1" --arg r "$2" \
        '{session_id:"sess-1",hook_event_name:"PostToolUse",tool_name:"SendMessage",tool_use_id:$id,
          tool_input:{to:"x",message:"POSTBODY-CANARY"},tool_response:{result:$r}}'
}

test_native_send_log_lines() {
    # Plan 114 (b): one pre and one post line with the fields of the plan;
    # cctrl ids are extracted and a "you have mail" body is a bell.
    local data="$TMPDIR/nsl-lines"
    _nsl_fixture "$data"
    _nsl_run "$data" "$(_nsl_pre toolu_A 'worker [3fa9c1]' '[cctrl] 2 new peer message(s): msg_20261102_180000_ab12cd msg_20261102_180001_ff0011')"
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "pre: rc $NSL_RC, output '$NSL_OUT'"
    _nsl_run "$data" "$(_nsl_post toolu_A 'Message sent to worker')"
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "post: rc $NSL_RC, output '$NSL_OUT'"
    _nsl_run "$data" "$(_nsl_pre toolu_B main '' '' true)"
    _nsl_run "$data" "$(_nsl_pre toolu_C 'a1b2c3-d4e5' 'plain note for a subagent')"
    _nsl_run "$data" "$(_nsl_pre toolu_D 'researcher@team' 'note')"
    [[ "$(wc -l < "$NSL_LOG" | tr -d ' ')" -eq 5 ]] || fail "expected 5 lines: $(cat "$NSL_LOG")"
    jq -se '
        .[0] as $p | .[1] as $q |
        $p.v == 1 and $p.phase == "pre" and $p.tool_use_id == "toolu_A" and $p.host == "0123456789abcdef0123456789abcdef"
        and ($p.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))
        and $p.to == "worker [3fa9c1]" and $p.to_kind == "session" and $p.notify_when_idle == false
        and $p.kind == "bell" and $p.msg_ids == ["msg_20261102_180000_ab12cd","msg_20261102_180001_ff0011"]
        and $p.body.chars > 0 and $p.body.lines == 1 and ($p.body.hmac | test("^[0-9a-f]{64}$"))
        and ($p.sender | has("pid") and has("session_id") and has("tmux") and has("socket")) and $p.sender.session_id == "sess-1"
        and ($p | has("body_text") | not)
        and $q.phase == "post" and $q.tool_use_id == "toolu_A" and $q.outcome == "sent" and ($q | keys | index("tool_response") | not)
        and .[2].kind == "subscription" and .[2].to_kind == "main" and .[2].notify_when_idle == true and .[2].body.chars == 0
        and .[3].kind == "note" and .[3].to_kind == "agent-id"
        and .[4].to_kind == "teammate"' "$NSL_LOG" >/dev/null || fail "native-send log lines wrong: $(cat "$NSL_LOG")"
    # Every line fits in one 2 KB write.
    awk 'length($0) > 2047 { exit 1 }' "$NSL_LOG" || fail "a log line is over 2 KB"
    echo "ok: plan 114 native-send log writes pre/post lines with ids, kind and outcome"
}

test_native_send_log_never_stores_body() {
    # Plan 114 (b): no substring of message, summary or tool_response is ever
    # stored, in the log or its rotation. The HMAC is reproducible with the
    # per-host key, and key and log are 0600.
    local data="$TMPDIR/nsl-canary" body summary resp mode
    _nsl_fixture "$data"
    body="first line BODY-CANARY-7f3a
second line token=sk-CANARY-SECRET"
    summary="SUMMARY-CANARY-91c2"
    resp="RESPONSE-CANARY-55aa delivered"
    _nsl_run "$data" "$(_nsl_pre toolu_X 'worker [3fa9c1]' "$body" "$summary")" CCTRL_NATIVE_LOG_MAX_BYTES=1
    _nsl_run "$data" "$(_nsl_post toolu_X "$resp")" CCTRL_NATIVE_LOG_MAX_BYTES=1
    [[ -f "$NSL_LOG.1" ]] || fail "rotation did not happen with a 1-byte cap"
    local all; all="$(cat "$NSL_LOG" "$NSL_LOG.1")"
    for c in BODY-CANARY-7f3a sk-CANARY-SECRET SUMMARY-CANARY-91c2 RESPONSE-CANARY-55aa POSTBODY-CANARY "first line" "second line"; do
        assert_not_contains "$all" "$c"
    done
    local hmac_logged hmac_recomputed
    hmac_logged="$(cat "$NSL_LOG" "$NSL_LOG.1" | jq -r 'select(.phase == "pre") | .body.hmac')"
    hmac_recomputed="$(python3 -I -c 'import hmac,hashlib,sys; k=open(sys.argv[1],"rb").read(); print(hmac.new(k, sys.argv[2].encode(), hashlib.sha256).hexdigest())' "$data/native-sends.key" "$body")"
    [[ -n "$hmac_logged" && "$hmac_logged" == "$hmac_recomputed" ]] || fail "HMAC does not match a recomputation"
    [[ "$(cat "$NSL_LOG" "$NSL_LOG.1" | jq -r 'select(.phase == "pre") | .body.chars')" -eq "${#body}" ]] || fail "body.chars wrong"
    for f in "$data/native-sends.key" "$NSL_LOG" "$NSL_LOG.1"; do
        mode="$(stat -f '%Lp' "$f" 2>/dev/null || stat -c '%a' "$f")"
        [[ "$mode" == "600" ]] || fail "$f mode is $mode, want 600"
    done
    [[ "$(wc -c < "$data/native-sends.key" | tr -d ' ')" -eq 32 ]] || fail "key is not 32 bytes"
    # Two hosts never share a file: the host id names it.
    [[ -e "$data/native-sends.0123456789abcdef0123456789abcdef.jsonl" ]] || fail "log not named by host id"
    echo "ok: plan 114 native-send log stores no body, summary or response; HMAC and 0600 hold"
}

test_native_send_log_fail_open() {
    # Plan 114 (b): every failure exits 0 with empty stdout and stderr, and a
    # non-SendMessage call writes nothing.
    local data="$TMPDIR/nsl-failopen" fake="$TMPDIR/nsl-fake-mod" ro="$TMPDIR/nsl-ro"
    _nsl_fixture "$data"
    _nsl_run "$data" 'not json {'
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "malformed JSON: rc $NSL_RC out '$NSL_OUT'"
    _nsl_run "$data" '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "Bash tool: rc $NSL_RC out '$NSL_OUT'"
    [[ ! -e "$NSL_LOG" && ! -e "$data/native-sends.key" ]] || fail "a Bash call wrote to the native-send log"
    _nsl_run "$data" ''
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "empty stdin: rc $NSL_RC"
    # A read-only data dir.
    _nsl_fixture "$ro"; chmod 500 "$ro"
    _nsl_run "$ro" "$(_nsl_pre toolu_R worker 'hello')"
    chmod 700 "$ro"
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "read-only dir: rc $NSL_RC out '$NSL_OUT'"
    # A missing/broken python module (hmac shadowed to raise ImportError).
    mkdir -p "$fake"; printf 'raise ImportError("no hmac here")\n' > "$fake/hmac.py"
    _nsl_run "$data" "$(_nsl_pre toolu_M worker 'hello')" PYTHONPATH="$fake"
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "broken module: rc $NSL_RC out '$NSL_OUT'"
    # No python3 at all on PATH.
    local nopy="$TMPDIR/nsl-nopy" t
    mkdir -p "$nopy"
    for t in jq bash env cat date mktemp tr sed awk grep dirname basename readlink uname id ps head; do
        [[ -n "$(command -v "$t" 2>/dev/null)" ]] && ln -sf "$(command -v "$t")" "$nopy/$t"
    done
    NSL_RC=0
    NSL_OUT="$(printf '%s' "$(_nsl_pre toolu_P worker hi)" | env PATH="$nopy" CCTRL_DATA_DIR="$data" "$(command -v bash)" "$ROOT/cctrl" hooks run native-send-log 2>&1)" || NSL_RC=$?
    [[ "$NSL_RC" -eq 0 && -z "$NSL_OUT" ]] || fail "no python3: rc $NSL_RC out '$NSL_OUT'"
    # A wall-clock budget: a stalled stdin (writer never closes) does not
    # hold the send; the hook gives up after ~1 s and exits 0.
    local took="$TMPDIR/nsl-took"
    sleep 6 | { s0=$SECONDS; env CCTRL_DATA_DIR="$data" "$ROOT/cctrl" hooks run native-send-log >/dev/null 2>&1; printf '%s %s' "$?" "$((SECONDS - s0))" > "$took"; }
    [[ "$(cut -d' ' -f1 < "$took")" -eq 0 ]] || fail "stalled stdin: rc $(cat "$took")"
    [[ "$(cut -d' ' -f2 < "$took")" -le 4 ]] || fail "stalled stdin held the hook for $(cut -d' ' -f2 < "$took") s"
    # Launcher fail-open covers this hook name too (broken release).
    local home="$TMPDIR/nsl-launcher" out rc=0
    mkdir -p "$home/current"
    printf '#!/nonexistent/interpreter-xyz\n' > "$home/current/cctrl"; chmod +x "$home/current/cctrl"
    out="$(CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run native-send-log < /dev/null 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "launcher must fail open for native-send-log, got $rc"
    echo "ok: plan 114 native-send log fails open, silently, in every failure case"
}

test_native_send_log_rotation_and_lock() {
    # Plan 114 (b): past the size cap the log rotates to exactly one .1; 20
    # parallel writers give 20 whole lines.
    local data="$TMPDIR/nsl-rot" i pids=""
    _nsl_fixture "$data"
    for i in 1 2 3; do
        _nsl_run "$data" "$(_nsl_pre "toolu_r$i" worker "m$i")" CCTRL_NATIVE_LOG_MAX_BYTES=300
    done
    [[ -f "$NSL_LOG.1" && ! -e "$NSL_LOG.2" ]] || fail "expected exactly one rotation generation"
    [[ "$(cat "$NSL_LOG" "$NSL_LOG.1" | wc -l | tr -d ' ')" -ge 2 ]] || fail "rotation lost lines"
    rm -f "$NSL_LOG" "$NSL_LOG.1"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        # The hook's 1 s fail-open budget is by design: on a loaded runner a
        # writer queued behind the lock can be cut off and drop its line. This
        # test checks the lock, not the budget, so give it room.
        _nsl_run "$data" "$(_nsl_pre "toolu_p$i" worker "parallel $i")" CCTRL_NATIVE_LOG_BUDGET_SECS=30 &
        pids="$pids $!"
    done
    for i in $pids; do wait "$i" || true; done
    [[ "$(wc -l < "$NSL_LOG" | tr -d ' ')" -eq 20 ]] || fail "expected 20 lines from 20 writers, got $(wc -l < "$NSL_LOG")"
    jq -se 'length == 20 and ([.[].tool_use_id] | unique | length) == 20' "$NSL_LOG" >/dev/null || fail "parallel lines are not 20 whole records"
    echo "ok: plan 114 native-send log rotates once and keeps parallel lines whole"
}

test_native_send_log_sender_walk() {
    # Plan 114 (b): the sender is the first ancestor of the hook with a Claude
    # session file (here: this harness's own pid). With none, sender.pid is
    # null and the hook still exits 0.
    local data="$TMPDIR/nsl-walk" sdir="$TMPDIR/nsl-walk-sessions"
    _nsl_fixture "$data"
    mkdir -p "$sdir"
    jq -n --argjson p "$$" '{pid:$p, sessionId:"walk-sid", tmux:"TMUX--walk:@3.%9", messagingSocketPath:"/tmp/cc-socks-fixture/1.sock", bridgeSessionId:"BRIDGE-WALK-CANARY"}' > "$sdir/$$.json"
    printf 'KEYFILE-CANARY' > "$sdir/$$.key"
    NSL_SDIR="$sdir" _nsl_run "$data" "$(_nsl_pre toolu_W worker hi)"
    [[ "$NSL_RC" -eq 0 ]] || fail "walk: rc $NSL_RC"
    jq -e --argjson p "$$" '.sender.pid == $p and .sender.tmux == "TMUX--walk:@3.%9" and .sender.socket == "/tmp/cc-socks-fixture/1.sock" and .sender.session_id == "sess-1"' "$NSL_LOG" >/dev/null \
        || fail "sender walk did not find the ancestor session file: $(cat "$NSL_LOG")"
    assert_not_contains "$(cat "$NSL_LOG")" "BRIDGE-WALK-CANARY"
    assert_not_contains "$(cat "$NSL_LOG")" "KEYFILE-CANARY"
    rm -f "$NSL_LOG" "$sdir/$$.json"
    NSL_SDIR="$sdir" _nsl_run "$data" "$(_nsl_pre toolu_W2 worker hi)"
    [[ "$NSL_RC" -eq 0 ]] || fail "no-ancestor: rc $NSL_RC"
    jq -e '.sender.pid == null and .sender.session_id == "sess-1"' "$NSL_LOG" >/dev/null || fail "no ancestor must give sender.pid null: $(cat "$NSL_LOG")"
    echo "ok: plan 114 native-send log finds the sending session by its ancestor session file"
}

test_hooks_install_adds_sendmessage_entries() {
    # Plan 114 (b): hooks install adds one PreToolUse and one PostToolUse
    # SendMessage entry, idempotently, keeping foreign entries and the Bash
    # pre-tool-use entry. Doctor reports them, and MISSING after a removal.
    local root="$TMPDIR/nsl-install-claude" out rc
    mkdir -p "$root"
    cat > "$root/settings.json" <<'JSON'
{"theme":"x","hooks":{"PreToolUse":[{"matcher":"Read","hooks":[{"type":"command","command":"foreign pre"}]}],
 "PostToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"foreign post"}]}]}}
JSON
    CODEX_HOME="$TMPDIR/nsl-no-codex" CLAUDE_CONFIG_DIR="$root" "$ROOT/cctrl" hooks install >/dev/null || fail "install failed"
    CODEX_HOME="$TMPDIR/nsl-no-codex" CLAUDE_CONFIG_DIR="$root" "$ROOT/cctrl" hooks install >/dev/null || fail "second install failed"
    python3 -I - "$root/settings.json" <<'PY' || fail "settings after install are wrong: $(cat "$root/settings.json")"
import json, sys
cfg = json.load(open(sys.argv[1]))
h = cfg["hooks"]
def count(event, matcher, cmd):
    return sum(1 for e in h.get(event, []) if e.get("matcher") == matcher and {"type": "command", "command": cmd} in e.get("hooks", []))
assert cfg["theme"] == "x"
assert count("PreToolUse", "SendMessage", "cctrl hooks run native-send-log") == 1
assert count("PostToolUse", "SendMessage", "cctrl hooks run native-send-log") == 1
assert count("PreToolUse", "Bash", "cctrl hooks run pre-tool-use") == 1
assert count("PreToolUse", "Read", "foreign pre") == 1
assert count("PostToolUse", "Edit", "foreign post") == 1
assert all("native-send-log" not in json.dumps(e) for e in h["PreToolUse"] if e.get("matcher") == "Bash")
PY
    out="$(CODEX_HOME="$TMPDIR/nsl-no-codex" CLAUDE_CONFIG_DIR="$root" "$ROOT/cctrl" hooks doctor 2>&1)" || true
    assert_contains "$out" "native-send-log.py exists"
    assert_contains "$out" "native-send-log PreToolUse"
    assert_contains "$out" "native-send-log PostToolUse"
    assert_not_contains "$out" "native-send-log PreToolUse — not installed"
    python3 -I - "$root/settings.json" <<'PY'
import json, sys
p = sys.argv[1]; cfg = json.load(open(p))
cfg["hooks"]["PostToolUse"] = [e for e in cfg["hooks"]["PostToolUse"] if e.get("matcher") != "SendMessage"]
json.dump(cfg, open(p, "w"))
PY
    rc=0; out="$(CODEX_HOME="$TMPDIR/nsl-no-codex" CLAUDE_CONFIG_DIR="$root" "$ROOT/cctrl" hooks doctor 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "doctor must fail with a missing SendMessage entry"
    assert_contains "$out" "native-send-log PostToolUse — not installed"
    echo "ok: plan 114 hooks install adds the SendMessage log entries idempotently; doctor checks both"
}

test_hooks_install_default_leaves_codex_untouched() {
    # mdec-1103: a default `hooks install` writes Claude Code only; Codex
    # hooks.json is written only on --agent codex|all. Temp HOME, with
    # CODEX_HOME / CLAUDE_CONFIG_DIR unset, so the default paths are used.
    local home="$TMPDIR/hooks-scope-home" out rc before after
    mkdir -p "$home/.claude" "$home/.codex"
    printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"sentinel codex"}]}]}}\n' > "$home/.codex/hooks.json"
    chmod 644 "$home/.codex/hooks.json"
    local real_codex_before real_codex_after
    real_codex_before="$(shasum -a 256 "$HOME/.codex/hooks.json" 2>/dev/null || echo absent)"
    _hs_install() { env -u CODEX_HOME -u CLAUDE_CONFIG_DIR HOME="$home" "$ROOT/cctrl" hooks install "$@"; }
    _hs_codex_state() { ls -la "$home/.codex" | awk 'NR>1{print $1, $5, $NF}'; shasum -a 256 "$home/.codex/hooks.json" 2>/dev/null || echo absent; }

    # 1. Default: Claude settings get the hooks; ~/.codex is byte-identical.
    before="$(_hs_codex_state)"
    out="$(_hs_install 2>&1)" || fail "default install failed: $out"
    after="$(_hs_codex_state)"
    [[ "$before" == "$after" ]] || fail "default install changed ~/.codex: before=$before after=$after"
    assert_contains "$out" "Codex hooks not touched"
    assert_contains "$out" "--agent codex"
    python3 -I - "$home/.claude/settings.json" <<'PY' || fail "default install did not write Claude hooks: $(cat "$home/.claude/settings.json")"
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
cmds = {c["command"] for ev in h.values() for e in ev for c in e.get("hooks", [])}
for want in ("cctrl hooks run pre-tool-use", "cctrl hooks run stop", "cctrl hooks run notify", "cctrl hooks run native-send-log"):
    assert want in cmds, want
PY
    out="$(_hs_install --agent claude 2>&1)" || fail "--agent claude install failed: $out"
    [[ "$before" == "$(_hs_codex_state)" ]] || fail "--agent claude changed ~/.codex"

    # 2. Default never creates a Codex hooks file in an empty ~/.codex.
    rm -f "$home/.codex/hooks.json"
    _hs_install >/dev/null 2>&1 || fail "default install (empty codex dir) failed"
    [[ -z "$(ls -A "$home/.codex")" ]] || fail "default install created files in ~/.codex: $(ls -A "$home/.codex")"

    # 3. Bad values and unknown options refuse with 64 and write nothing.
    rm -f "$home/.claude/settings.json"
    rc=0; out="$(_hs_install --agent bogus 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--agent bogus: rc $rc, want 64"
    rc=0; out="$(_hs_install --codex 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "unknown option: rc $rc, want 64"
    rc=0; out="$(_hs_install --agent 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--agent without value: rc $rc, want 64"
    rc=0; out="$(_hs_install --agent= 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--agent= (empty): rc $rc, want 64"
    rc=0; out="$(_hs_install --agent '' 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--agent '' (empty): rc $rc, want 64"
    [[ ! -e "$home/.claude/settings.json" && -z "$(ls -A "$home/.codex")" ]] || fail "a refused install wrote a file"

    # 4. --agent codex writes Codex only.
    out="$(_hs_install --agent codex 2>&1)" || fail "--agent codex install failed: $out"
    [[ -f "$home/.codex/hooks.json" ]] || fail "--agent codex did not write hooks.json"
    jq -e '[.hooks[][] | .hooks[] | .command] | index("cctrl hooks run codex-observe")' "$home/.codex/hooks.json" >/dev/null \
        || fail "--agent codex hooks.json lacks codex-observe: $(cat "$home/.codex/hooks.json")"
    [[ ! -e "$home/.claude/settings.json" ]] || fail "--agent codex wrote Claude settings"

    # 5. --agent all (and --agent=ALL) writes both.
    rm -f "$home/.codex/hooks.json"
    out="$(_hs_install --agent=ALL 2>&1)" || fail "--agent=ALL install failed: $out"
    [[ -f "$home/.codex/hooks.json" && -f "$home/.claude/settings.json" ]] || fail "--agent all did not write both"

    # 6. Help names the flag; doctor hints that Codex is managed separately.
    assert_contains "$(_hs_install --help)" "--agent claude|codex|all"
    printf '{"data":[{"cwd":"/tmp","errors":[],"warnings":[],"hooks":[]}]}' > "$TMPDIR/hooks-scope-trust.json"
    out="$(CCTRL_CODEX_HOOKS_LIST_JSON="$TMPDIR/hooks-scope-trust.json" env -u CODEX_HOME -u CLAUDE_CONFIG_DIR HOME="$home" "$ROOT/cctrl" hooks doctor 2>&1)" || true
    assert_contains "$out" "managed separately: cctrl hooks install --agent codex"

    real_codex_after="$(shasum -a 256 "$HOME/.codex/hooks.json" 2>/dev/null || echo absent)"
    [[ "$real_codex_before" == "$real_codex_after" ]] || fail "test changed the real ~/.codex/hooks.json"
    unset -f _hs_install _hs_codex_state
    echo "ok: hooks install leaves Codex hooks untouched by default; --agent codex|all opts in"
}

_ps_nbak() { find "$1" -maxdepth 1 -name "*cctrl-backup-*" | wc -l | tr -d " "; }
_ps_env() { # _ps_env HOME VERSION cmd...: temp HOME, stub claude, managed fixtures
    local home="$1" ver="$2"; shift 2
    mkdir -p "$home/stub" "$home/managed"
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$ver" > "$home/stub/claude"
    chmod 755 "$home/stub/claude"
    env -u CLAUDE_CONFIG_DIR -u TMUX -u TMUX_PANE HOME="$home" PATH="$(_test_path "$home/stub")" \
        CCTRL_CLAUDE_MANAGED_DIR="$home/managed" CCTRL_CLAUDE_MANAGED_PLIST_JSON="$home/none.json" "$@"
}

test_peer_setup_user_scope() {
    # `cctrl peer setup` writes crossSessionInbound into user settings.
    # Temp HOME only; claude is a stub; managed paths point at fixtures.
    local home="$TMPDIR/ps-home" out rc f b real_before real_after
    real_before="$(shasum -a 256 "$HOME/.claude/settings.json" 2>/dev/null || echo absent)"
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/proj"
    f="$home/.claude/settings.json"
    _ps() { _ps_env "$home" "${PS_VER:-2.1.329}" "$ROOT/cctrl" peer setup "$@"; }

    # 1. Merge: other keys and their order are kept, only the key is added.
    printf '{\n  "model": "opus",\n  "hooks": {"Stop": []},\n  "env": {"A": "1"}\n}\n' > "$f"
    chmod 640 "$f"
    out="$(_ps --yes 2>&1)" || fail "setup --yes failed: $out"
    assert_contains "$out" "accept"
    [[ "$(jq -r '.crossSessionInbound' "$f")" == "accept" ]] || fail "value not written: $(cat "$f")"
    [[ "$(jq -c 'keys_unsorted' "$f")" == '["model","hooks","env","crossSessionInbound"]' ]] || fail "key order changed: $(cat "$f")"
    [[ "$(jq -r '.env.A' "$f")" == "1" ]] || fail "env lost"

    # 3. Backup: exactly one, byte-equal to the original, mode kept.
    b="$(_ps_nbak "$home/.claude")"
    [[ "$b" == "1" ]] || fail "want 1 backup, got $b"
    b="$(ls "$home/.claude"/settings.json.cctrl-backup-*)"
    [[ "$(jq -c 'del(.crossSessionInbound)' "$f")" == "$(jq -c . "$b")" ]] || fail "backup differs from original"
    [[ "$(stat -f %Lp "$b")" == "640" && "$(stat -f %Lp "$f")" == "640" ]] || fail "mode not kept"

    # 2. Idempotence: second run says unchanged, no write, no new backup.
    local sum; sum="$(shasum -a 256 "$f")"
    out="$(_ps --yes 2>&1)" || fail "second run failed: $out"
    assert_contains "$out" "unchanged"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "second run changed the file"
    [[ "$(_ps_nbak "$home/.claude")" == "1" ]] || fail "second run made a backup"

    # --dry-run writes nothing and says what it would do; --json is parseable.
    sum="$(shasum -a 256 "$f")"
    out="$(_ps --value hold --dry-run 2>&1)" || fail "dry-run failed: $out"
    assert_contains "$out" "dry run"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "dry-run wrote"
    out="$(_ps --value hold --dry-run --json 2>&1)" || fail "dry-run json failed: $out"
    [[ "$(printf '%s' "$out" | jq -r '.changed, .dry_run, .value' | tr '\n' ' ')" == "true true hold " ]] || fail "json shape: $out"
    out="$(_ps --value bogus --yes 2>&1)" && fail "bogus value accepted"

    # 9. --value unset removes only the key.
    out="$(_ps --value unset --yes 2>&1)" || fail "unset failed: $out"
    [[ "$(jq -c 'keys_unsorted' "$f")" == '["model","hooks","env"]' ]] || fail "unset changed other keys: $(cat "$f")"

    # No --yes and no terminal: refuses and writes nothing.
    sum="$(shasum -a 256 "$f")"
    rc=0; out="$(_ps </dev/null 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "wrote without confirmation"
    assert_contains "$out" "--yes"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "unconfirmed run wrote"

    # 4. Invalid JSON: refused, nonzero, file untouched, no backup.
    rm -f "$home/.claude"/*cctrl-backup-*
    printf '{"model": "opus",,}\n' > "$f"; sum="$(shasum -a 256 "$f")"
    rc=0; out="$(_ps --yes 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "invalid JSON was accepted"
    assert_contains "$out" "not valid JSON"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "invalid file was touched"
    [[ -z "$(_ps_nbak "$home/.claude" | grep -v "^0$" || true)" ]] || fail "backup made for an invalid file"
    printf '{}\n' > "$f"

    # 5. Managed override: warning, exit 3, no write.
    printf '{"crossSessionInbound":"hold"}\n' > "$home/managed/managed-settings.json"
    sum="$(shasum -a 256 "$f")"
    rc=0; out="$(_ps --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 3 ]] || fail "managed override: rc $rc, want 3: $out"
    assert_contains "$out" "managed value hold overrides"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "wrote despite managed override"
    rm -f "$home/managed/managed-settings.json"

    # 6. Project stricter: reported for --dir, does not block the user write.
    mkdir -p "$home/proj/.claude"
    printf '{"crossSessionInbound":"refuse"}\n' > "$home/proj/.claude/settings.json"
    out="$(_ps --yes --dir "$home/proj" 2>&1)" || fail "project stricter blocked the write: $out"
    assert_contains "$out" "applies in this repo only: refuse"
    [[ "$(jq -r .crossSessionInbound "$f")" == "accept" ]] || fail "user write skipped"

    # 7. Version gate.
    printf '{}\n' > "$f"; sum="$(shasum -a 256 "$f")"
    rc=0; out="$(PS_VER=2.1.200 _ps --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "2.1.200: rc $rc, want 2: $out"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "wrote on a refused version"
    out="$(PS_VER=2.1.230 _ps --yes 2>&1)" || fail "2.1.230 failed: $out"
    assert_contains "$out" "no /config row"
    out="$(PS_VER=2.1.240 _ps --yes 2>&1)" || fail "2.1.240 failed: $out"
    assert_contains "$out" "silently ignore"
    printf '{}\n' > "$f"
    out="$(PS_VER=2.1.329 _ps --yes 2>&1)" || fail "2.1.329 failed: $out"
    assert_not_contains "$out" "no /config row"
    # A missing claude needs --yes (it is on PATH only through the stub).
    rm -f "$home/stub/claude"; printf '{}\n' > "$f"
    rc=0; out="$(_ps_env "$home" 2.1.329 "$ROOT/cctrl" peer setup </dev/null 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "missing claude and no --yes still wrote"

    # Help names the command; scopes other than user are not offered yet.
    assert_contains "$("$ROOT/cctrl" peer help 2>&1)" "cctrl peer setup"
    assert_contains "$("$ROOT/cctrl" peer setup --help 2>&1)" "--dry-run"

    real_after="$(shasum -a 256 "$HOME/.claude/settings.json" 2>/dev/null || echo absent)"
    [[ "$real_before" == "$real_after" ]] || fail "test changed the real ~/.claude/settings.json"
    unset -f _ps
    echo "ok: peer setup merges, backs up once, is idempotent, refuses invalid JSON, honours managed and version gates, and unsets"
}

test_hooks_install_refuses_invalid_settings() {
    # a broken settings.json must never be replaced by hooks only.
    local home="$TMPDIR/hi-bad-home" f out rc sum
    rm -rf "$home"; mkdir -p "$home/.claude"; f="$home/.claude/settings.json"
    _hi() { env -u CODEX_HOME -u CLAUDE_CONFIG_DIR HOME="$home" "$ROOT/cctrl" hooks install; }
    printf '{"model": "opus", "permissions": {"allow": ["Bash(ls)"],,}}\n' > "$f"
    sum="$(shasum -a 256 "$f")"
    rc=0; out="$(_hi 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "hooks install exited 0 on invalid settings: $out"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "hooks install changed an invalid settings.json: $(cat "$f")"
    assert_contains "$out" "not valid JSON"
    # A valid file is still merged, with one backup and the other keys kept.
    printf '{"model": "opus"}\n' > "$f"
    out="$(_hi 2>&1)" || fail "valid install failed: $out"
    [[ "$(jq -r .model "$f")" == "opus" ]] || fail "model lost"
    jq -e '.hooks.Stop | length > 0' "$f" >/dev/null || fail "hooks not written"
    [[ "$(_ps_nbak "$home/.claude")" == "1" ]] || fail "no backup of the valid file"
    sum="$(shasum -a 256 "$f")"
    out="$(_hi 2>&1)" || fail "second install failed: $out"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "second install changed the file"
    unset -f _hi
    echo "ok: hooks install refuses invalid settings.json and leaves it byte-identical"
}

test_peer_setup_trade_off_and_warning_order() {
    # the trade-off text shows on every accept write path, in
    # --json as the "trade_off" field; every warning prints BEFORE the prompt
    # (driven through a pty); a missing claude says so and asks for --yes.
    local home="$TMPDIR/pst-home" out rc f
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/proj/.claude"; f="$home/.claude/settings.json"
    _pst() { _ps_env "$home" "${PS_VER:-2.1.329}" "$ROOT/cctrl" peer setup "$@"; }
    printf '{}\n' > "$f"
    out="$(_pst --yes 2>&1)" || fail "--yes failed: $out"
    assert_contains "$out" "What accept means"
    assert_contains "$out" "every bypass-mode session"
    printf '{}\n' > "$f"
    out="$(_pst --dry-run 2>&1)" || fail "dry-run failed: $out"
    assert_contains "$out" "What accept means"
    out="$(_pst --dry-run --json 2>&1)" || fail "dry-run json failed: $out"
    printf '%s' "$out" | jq -e '.trade_off | contains("What accept means")' >/dev/null || fail "no trade_off in json: $out"
    out="$(_pst --yes --json 2>&1)" || fail "yes json failed: $out"
    printf '%s' "$out" | jq -e '.trade_off | contains("bypass")' >/dev/null || fail "no trade_off in --yes json: $out"
    # A hold write is a loosening of nothing: no trade-off text.
    printf '{}\n' > "$f"
    out="$(_pst --value hold --yes 2>&1)" || fail "hold failed: $out"
    assert_not_contains "$out" "What accept means"

    # Warning order through a pty: the repo has a stricter local value, so the
    # "will not take effect" warning must appear before "Proceed?".
    printf '{}\n' > "$f"
    printf '{"crossSessionInbound":"hold"}\n' > "$home/proj/.claude/settings.local.json"
    out="$(_ps_env "$home" 2.1.329 python3 -I - "$ROOT/cctrl" "$home/proj" <<'PY'
import os, pty, sys, select
cctrl, proj = sys.argv[1:3]
pid, fd = pty.fork()
if pid == 0:
    os.execv(cctrl, [cctrl, "peer", "setup", "--dir", proj])
buf = b""
sent = False
while True:
    r, _, _ = select.select([fd], [], [], 20)
    if not r:
        break
    try:
        d = os.read(fd, 4096)
    except OSError:
        break
    if not d:
        break
    buf += d
    if not sent and b"Proceed?" in buf:
        os.write(fd, b"n\n")
        sent = True
os.waitpid(pid, 0)
sys.stdout.write(buf.decode("utf-8", "replace"))
PY
    )" || true
    assert_contains "$out" "will not take effect"
    assert_contains "$out" "What accept means"
    assert_contains "$out" "Proceed?"
    local head="${out%%Proceed?*}"
    assert_contains "$head" "will not take effect"
    assert_contains "$head" "What accept means"
    [[ "$(cat "$f")" == "{}" ]] || fail "declined prompt wrote: $(cat "$f")"

    # Missing claude: on a terminal the refusal names claude and --yes.
    rm -f "$home/proj/.claude/settings.local.json"
    rc=0; out="$(env -u CLAUDE_CONFIG_DIR -u TMUX -u TMUX_PANE HOME="$home" PATH="$(_test_path)" \
        CCTRL_CLAUDE_MANAGED_DIR="$home/managed" CCTRL_CLAUDE_MANAGED_PLIST_JSON="$home/none.json" \
        "$ROOT/cctrl" peer setup </dev/null 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "missing claude: rc $rc, want 65: $out"
    assert_contains "$out" "claude was not found"
    assert_contains "$out" "--yes"
    assert_not_contains "$out" "no terminal to ask on"
    unset -f _pst
    echo "ok: peer setup shows the trade-off on every accept path, warns before the prompt, and names a missing claude"
}

test_statusline_claude_install_refuses_invalid_settings() {
    # statusline install must not claim success on bad JSON.
    local home="$TMPDIR/sl-home" f out rc sum
    rm -rf "$home"; mkdir -p "$home/.claude"; f="$home/.claude/settings.json"
    _sl() { env -u CODEX_HOME -u CLAUDE_CONFIG_DIR -u CCTRL_CLAUDE_SETTINGS HOME="$home" "$ROOT/cctrl" statusline claude install; }
    printf '{x' > "$f"; sum="$(shasum -a 256 "$f")"
    rc=0; out="$(_sl 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "statusline install exited 0 on invalid settings: $out"
    assert_not_contains "$out" "Installed"
    [[ "$sum" == "$(shasum -a 256 "$f")" ]] || fail "invalid settings.json was changed"
    printf '{"model":"opus"}\n' > "$f"
    out="$(_sl 2>&1)" || fail "valid install failed: $out"
    assert_contains "$out" "Installed Claude statusline"
    [[ "$(jq -r .model "$f")" == "opus" ]] || fail "model lost"
    [[ "$(jq -r .statusLine.type "$f")" == "command" ]] || fail "statusLine not written"
    unset -f _sl
    echo "ok: statusline claude install refuses invalid settings.json"
}

_sp_launch() { # _sp_launch HOME PROFILE: foreground fake-claude launch; prints argv lines (+ stderr)
    local home="$1" prof="$2"
    env -u CLAUDE_CONFIG_DIR HOME="$home" CCTRL_USER_CONFIG="$home/cctrl-config.json" \
        CCTRL_PROFILES_DIR="$home/profiles" CCTRL_RUNTIME_DIR="$home/runtime" \
        PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent claude --profile "$prof" -m x 2>&1
}
_sp_settings_path() { printf '%s\n' "$1" | awk '/^ARG\[[0-9]+\]=--settings$/{getline; sub(/^ARG\[[0-9]+\]=/, ""); print; exit}'; }

test_spawned_overlay_cross_session_inbound() {
    # Cross-session inbound: the spawn overlay carries crossSessionInbound
    # only when the cctrl config opts in; it never overrides a user hold/refuse
    # without overrideUser; a profile-none launch gets a key-only overlay.
    make_fake_agent "$TMPDIR/claude" claude
    local home="$TMPDIR/sp-home" out sp cfg
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/profiles"
    cfg="$home/cctrl-config.json"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}}}\n' > "$home/profiles/work.json"

    # Unset (default): no key anywhere, and profile none still gets no overlay.
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    [[ -f "$sp" ]] || fail "no overlay for a profile launch: $out"
    jq -e 'has("crossSessionInbound") | not' "$sp" >/dev/null || fail "key present while unset: $(cat "$sp")"
    out="$(_sp_launch "$home" none)"
    assert_not_contains "$out" "--settings"

    # Opt in: the key rides in the overlay next to env; profile none gets a key-only file.
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept"}}}\n' > "$cfg"
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e '.crossSessionInbound == "accept" and .env.CLAUDE_CODE_USE_BEDROCK == "1"' "$sp" >/dev/null \
        || fail "profile overlay lacks the key or lost env: $(cat "$sp")"
    out="$(_sp_launch "$home" none)"; sp="$(_sp_settings_path "$out")"
    [[ -f "$sp" ]] || fail "profile none got no overlay while opted in: $out"
    [[ "$(jq -c . "$sp")" == '{"crossSessionInbound":"accept"}' ]] || fail "profile none overlay is not key-only: $(cat "$sp")"
    [[ "$(stat -f %Lp "$sp")" == "600" ]] || fail "overlay mode is not 600"

    # User hold or refuse: the overlay omits the key and a warning is printed.
    local v
    for v in hold refuse; do
        printf '{"crossSessionInbound":"%s"}\n' "$v" > "$home/.claude/settings.json"
        out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
        jq -e 'has("crossSessionInbound") | not' "$sp" >/dev/null || fail "overlay overrode user $v: $(cat "$sp")"
        assert_contains "$out" "--override-user"
        assert_contains "$out" "user settings"
        out="$(_sp_launch "$home" none)"
        assert_not_contains "$out" "--settings"
        assert_contains "$out" "--override-user"
    done

    # overrideUser in the config applies it.
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept","overrideUser":true}}}\n' > "$cfg"
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e '.crossSessionInbound == "accept"' "$sp" >/dev/null || fail "overrideUser did not apply the key: $(cat "$sp")"
    out="$(_sp_launch "$home" none)"; sp="$(_sp_settings_path "$out")"
    [[ "$(jq -c . "$sp")" == '{"crossSessionInbound":"accept"}' ]] || fail "profile none override overlay: $(cat "$sp")"

    # A user accept never needs the override.
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept"}}}\n' > "$cfg"
    printf '{"crossSessionInbound":"accept"}\n' > "$home/.claude/settings.json"
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e '.crossSessionInbound == "accept"' "$sp" >/dev/null || fail "user accept blocked the overlay"
    assert_not_contains "$out" "--override-user"

    # An unrecognised config value is ignored with a warning.
    printf '{"messaging":{"claude":{"crossSessionInbound":"yes"}}}\n' > "$cfg"
    rm -f "$home/.claude/settings.json"
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e 'has("crossSessionInbound") | not' "$sp" >/dev/null || fail "bad config value reached the overlay"
    assert_contains "$out" "accept, hold or refuse"
    echo "ok: spawn overlay carries crossSessionInbound only when opted in, never overrides user hold/refuse without overrideUser, and profile none gets a key-only overlay"
}

test_restart_overlay_cross_session_inbound() {
    # restart regenerates the same overlay as launch, for a
    # profile session and for a profile-none session that has an overlay file.
    local home="$TMPDIR/sr-home" runtime out marker log dir
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/profiles"
    runtime="$home/runtime"; dir="$runtime/cctrl-$(id -u)/profile-settings"; mkdir -p "$dir"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}}}\n' > "$home/profiles/work.json"
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept"}}}\n' > "$home/cctrl-config.json"
    marker="$home/marker"; make_fake_tmux "$TMPDIR/tmux"; log="$home/tmux.log"; : > "$log"
    _sr() { # _sr PROFILE
        env -u CLAUDE_CONFIG_DIR HOME="$home" CCTRL_USER_CONFIG="$home/cctrl-config.json" \
            CLAUDE_CODE_SESSION_ID="sess-sr" CCTRL_RESTART_MARKER="$marker" CCTRL_SESSION_KIND=tmux \
            CCTRL_SESSION_NAME="TMUX--sr" CCTRL_SESSION_PROFILE="$1" CCTRL_PROFILES_DIR="$home/profiles" \
            CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1
    }
    printf '{"env":{"CLAUDE_CODE_USE_BEDROCK":""}}\n' > "$dir/TMUX--sr.json"
    out="$(_sr work)" || fail "restart (profile) failed: $out"
    jq -e '.crossSessionInbound == "accept" and .env.CLAUDE_CODE_USE_BEDROCK == "1"' "$dir/TMUX--sr.json" >/dev/null \
        || fail "restart overlay (profile) lacks the key: $(cat "$dir/TMUX--sr.json")"
    printf '{"crossSessionInbound":"hold"}\n' > "$home/.claude/settings.json"
    out="$(_sr work)" || fail "restart (profile, user hold) failed: $out"
    jq -e 'has("crossSessionInbound") | not' "$dir/TMUX--sr.json" >/dev/null || fail "restart overrode user hold"
    assert_contains "$out" "--override-user"
    rm -f "$home/.claude/settings.json"
    # Profile none with an existing overlay file: rewritten key-only; unset -> empty object.
    printf '{"crossSessionInbound":"hold"}\n' > "$dir/TMUX--sr.json"
    out="$(_sr none)" || fail "restart (none) failed: $out"
    [[ "$(jq -c . "$dir/TMUX--sr.json")" == '{"crossSessionInbound":"accept"}' ]] || fail "restart (none) overlay: $(cat "$dir/TMUX--sr.json")"
    printf '{}\n' > "$home/cctrl-config.json"
    out="$(_sr none)" || fail "restart (none, unset) failed: $out"
    [[ "$(jq -c . "$dir/TMUX--sr.json")" == '{}' ]] || fail "stale key left after unset: $(cat "$dir/TMUX--sr.json")"
    # Profile none without any overlay file and nothing configured: no file appears.
    rm -f "$dir/TMUX--sr.json"
    out="$(_sr none)" || fail "restart (none, no file) failed: $out"
    [[ ! -e "$dir/TMUX--sr.json" ]] || fail "restart created an overlay nobody asked for"
    unset -f _sr
    echo "ok: restart regenerates the same crossSessionInbound overlay as launch"
}

test_peer_setup_spawned_scope() {
    # `peer setup --scope spawned|both` writes the cctrl config key,
    # not Claude user settings (spawned), idempotently, with the same trade-off
    # and warning flow.
    local home="$TMPDIR/pss-home" out rc cfg f sum
    rm -rf "$home"; mkdir -p "$home/.claude"
    cfg="$home/cctrl-config.json"; f="$home/.claude/settings.json"
    _pss() { CCTRL_USER_CONFIG="$cfg" _ps_env "$home" "${PS_VER:-2.1.329}" "$ROOT/cctrl" peer setup "$@"; }
    printf '{"model":"opus"}\n' > "$f"; local usum; usum="$(shasum -a 256 "$f")"
    printf '{"defaultProfile":"work"}\n' > "$cfg"

    out="$(_pss --scope spawned --yes 2>&1)" || fail "spawned setup failed: $out"
    assert_contains "$out" "What accept means"
    [[ "$(jq -r '.messaging.claude.crossSessionInbound' "$cfg")" == "accept" ]] || fail "config key not written: $(cat "$cfg")"
    [[ "$(jq -r '.defaultProfile' "$cfg")" == "work" ]] || fail "other config keys lost"
    jq -e '.messaging.claude | has("overrideUser") | not' "$cfg" >/dev/null || fail "overrideUser set without the flag"
    [[ "$usum" == "$(shasum -a 256 "$f")" ]] || fail "spawned scope touched Claude user settings"
    sum="$(shasum -a 256 "$cfg")"
    out="$(_pss --scope spawned --yes 2>&1)" || fail "second spawned run failed: $out"
    assert_contains "$out" "unchanged"
    [[ "$sum" == "$(shasum -a 256 "$cfg")" ]] || fail "second spawned run changed the config"

    # User hold: warn that the overlay will omit the key; --override-user stores the opt-in.
    printf '{"crossSessionInbound":"hold"}\n' > "$f"
    out="$(_pss --scope spawned --yes 2>&1)" || fail "spawned with user hold failed: $out"
    assert_contains "$out" "--override-user"
    out="$(_pss --scope spawned --override-user --yes 2>&1)" || fail "override run failed: $out"
    [[ "$(jq -r '.messaging.claude.overrideUser' "$cfg")" == "true" ]] || fail "overrideUser not stored: $(cat "$cfg")"
    assert_not_contains "$out" "will omit"
    # A re-run without --override-user removes the stored opt-in (it must not stick).
    out="$(_pss --scope spawned --yes 2>&1)" || fail "re-run without override failed: $out"
    jq -e '.messaging.claude | has("overrideUser") | not' "$cfg" >/dev/null || fail "overrideUser stuck after a re-run without the flag: $(cat "$cfg")"
    [[ "$(jq -r '.messaging.claude.crossSessionInbound' "$cfg")" == "accept" ]] || fail "re-run lost the value: $(cat "$cfg")"
    out="$(_pss --scope spawned --override-user --yes 2>&1)" || fail "override re-store failed: $out"
    out="$(_pss --scope spawned --dry-run --json 2>&1)" || fail "dry-run json failed: $out"
    printf '%s' "$out" | jq -e '.scope == "spawned"' >/dev/null || fail "json lacks scope: $out"

    # both: user settings and config both change, one confirmation.
    printf '{"model":"opus"}\n' > "$f"; printf '{}\n' > "$cfg"
    out="$(_pss --scope both --yes 2>&1)" || fail "both failed: $out"
    [[ "$(jq -r .crossSessionInbound "$f")" == "accept" ]] || fail "both: user settings not written"
    [[ "$(jq -r '.messaging.claude.crossSessionInbound' "$cfg")" == "accept" ]] || fail "both: config not written"

    # unset removes the key and the empty parents.
    out="$(_pss --scope spawned --value unset --yes 2>&1)" || fail "unset failed: $out"
    [[ "$(jq -c . "$cfg")" == '{}' ]] || fail "unset left residue: $(cat "$cfg")"
    # --override-user means nothing for user scope.
    rc=0; out="$(_pss --scope user --override-user --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--override-user with user scope: rc $rc: $out"
    # An invalid config file is refused and left alone.
    printf '{"x":,}\n' > "$cfg"; sum="$(shasum -a 256 "$cfg")"
    rc=0; out="$(_pss --scope spawned --yes 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "invalid config accepted"
    [[ "$sum" == "$(shasum -a 256 "$cfg")" ]] || fail "invalid config touched"
    unset -f _pss
    echo "ok: peer setup --scope spawned/both writes the cctrl config key idempotently with the override guard"
}

test_msg_setup_p3fix_setup_reads_merged_config() {
    # Merged config: setup reads the merged cctrl config like a spawn does;
    # config.local.json wins over the user config, so setup refuses and names it.
    local home="$TMPDIR/p3f1-home" out rc cfg loc sum
    rm -rf "$home"; mkdir -p "$home/.claude"
    cfg="$home/cctrl-config.json"; loc="$home/config.local.json"
    _pss() { CCTRL_USER_CONFIG="$cfg" CCTRL_CONFIG_LOCAL="$loc" _ps_env "$home" 2.1.329 "$ROOT/cctrl" peer setup "$@"; }
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept"}}}\n' > "$cfg"
    printf '{"messaging":{"claude":{"crossSessionInbound":"hold","overrideUser":true}}}\n' > "$loc"
    sum="$(shasum -a 256 "$cfg")"
    rc=0; out="$(_pss --scope spawned --value unset --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "unset under a local override: rc $rc: $out"
    assert_contains "$out" "$loc"
    assert_not_contains "$out" "done:"
    [[ "$sum" == "$(shasum -a 256 "$cfg")" ]] || fail "unset wrote the user config"
    rc=0; out="$(_pss --scope both --value accept --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "accept under a local override: rc $rc: $out"
    assert_contains "$out" "$loc"
    [[ "$sum" == "$(shasum -a 256 "$cfg")" ]] || fail "accept wrote the user config"
    [[ "$(jq -r '.crossSessionInbound // "absent"' "$home/.claude/settings.json" 2>/dev/null || echo absent)" == absent ]] \
        || fail "both: user settings written before the refusal"
    # A local file that sets neither key does not block, and the report names the source file.
    printf '{"other":1}\n' > "$loc"
    out="$(_pss --scope spawned --yes 2>&1)" || fail "setup with an unrelated local file failed: $out"
    out="$(_pss --scope spawned --yes 2>&1)" || fail "second run failed: $out"
    assert_contains "$out" "from $cfg"
    unset -f _pss
    echo "ok: peer setup spawned/both reads the merged cctrl config and refuses naming the winning file"
}

test_msg_setup_p3fix_strictest_wins_and_override_boolean() {
    # Strictest setting wins and only a boolean overrides (launch, setup text and doctor).
    make_fake_agent "$TMPDIR/claude" claude
    local home="$TMPDIR/p3f2-home" out sp cfg
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/profiles"
    cfg="$home/cctrl-config.json"; printf '{}\n' > "$home/profiles/work.json"
    _p3c() { printf '{"messaging":{"claude":{"crossSessionInbound":"%s"%s}}}\n' "$1" "${2:-}" > "$cfg"; }
    _p3u() { printf '{"crossSessionInbound":"%s"}\n' "$1" > "$home/.claude/settings.json"; }
    # Config refuse beats user hold; no warning.
    _p3c refuse; _p3u hold
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e '.crossSessionInbound == "refuse"' "$sp" >/dev/null || fail "stricter config value dropped: $(cat "$sp")"
    assert_not_contains "$out" "--override-user"
    # Equal: kept, no warning.
    _p3c hold; _p3u hold
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e '.crossSessionInbound == "hold"' "$sp" >/dev/null || fail "equal config value dropped: $(cat "$sp")"
    assert_not_contains "$out" "--override-user"
    # User stricter than config: omitted with the warning.
    _p3c hold; _p3u refuse
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e 'has("crossSessionInbound") | not' "$sp" >/dev/null || fail "looser config overrode user refuse: $(cat "$sp")"
    assert_contains "$out" "--override-user"
    # Only a JSON boolean true overrides.
    local bad
    for bad in '"true"' '1' '"yes"'; do
        _p3c accept ",\"overrideUser\":$bad"; _p3u refuse
        out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
        jq -e 'has("crossSessionInbound") | not' "$sp" >/dev/null || fail "overrideUser $bad overrode user refuse: $(cat "$sp")"
        assert_contains "$out" "not the JSON boolean true"
    done
    _p3c accept ',"overrideUser":true'
    out="$(_sp_launch "$home" work)"; sp="$(_sp_settings_path "$out")"
    jq -e '.crossSessionInbound == "accept"' "$sp" >/dev/null || fail "boolean true override lost: $(cat "$sp")"
    # Doctor: warns about a non-boolean overrideUser and mirrors the strictness rule.
    local proj="$home/proj" d
    mkdir -p "$proj"
    _p3d() { (cd "$proj" && _ps_env "$home" 2.1.329 CCTRL_DATA_DIR="$home/data" CCTRL_USER_CONFIG="$cfg" \
        CCTRL_HOSTS_FILE="$home/hosts.json" CCTRL_NATIVE_BRIDGE_DIR="$home/bridge" CCTRL_SESSION_METADATA_DIR="$home/meta" \
        "$ROOT/cctrl" peer doctor --json 2>/dev/null) || true; }
    _p3c accept ',"overrideUser":"true"'; _p3u refuse
    d="$(_p3d)"
    jq -e '.checks[] | select(.name == "claude_inbound_spawned") | .status == "warn" and (.summary | contains("not the JSON boolean true"))' <<< "$d" >/dev/null \
        || fail "doctor did not warn about overrideUser: $d"
    _p3c refuse; _p3u hold
    d="$(_p3d)"
    jq -e '.checks[] | select(.name == "claude_inbound_spawned") | .effective == "refuse"' <<< "$d" >/dev/null \
        || fail "doctor ignores the stricter config value: $d"
    # Setup warning follows the same rule.
    out="$(CCTRL_USER_CONFIG="$cfg" _ps_env "$home" 2.1.329 "$ROOT/cctrl" peer setup --scope spawned --value refuse --dry-run 2>&1)" \
        || fail "setup dry-run failed: $out"
    assert_not_contains "$out" "will omit"
    out="$(CCTRL_USER_CONFIG="$cfg" _ps_env "$home" 2.1.329 "$ROOT/cctrl" peer setup --scope spawned --value accept --dry-run 2>&1)" \
        || fail "setup dry-run failed: $out"
    assert_contains "$out" "will omit"
    unset -f _p3c _p3u _p3d
    echo "ok: strictest crossSessionInbound wins and overrideUser must be a JSON boolean true"
}

test_msg_setup_p3fix_restart_missing_profile() {
    # Restart: a restart whose named profile is gone still refreshes the overlay.
    local home="$TMPDIR/p3f4-home" runtime out marker log dir
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/profiles"
    runtime="$home/runtime"; dir="$runtime/cctrl-$(id -u)/profile-settings"; mkdir -p "$dir"
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept"}}}\n' > "$home/cctrl-config.json"
    marker="$home/marker"; make_fake_tmux "$TMPDIR/tmux"; log="$home/tmux.log"; : > "$log"
    printf '{"crossSessionInbound":"accept","env":{"X":"1"}}\n' > "$dir/TMUX--gone.json"
    printf '{"crossSessionInbound":"refuse"}\n' > "$home/.claude/settings.json"
    out="$(env -u CLAUDE_CONFIG_DIR HOME="$home" CCTRL_USER_CONFIG="$home/cctrl-config.json" \
        CLAUDE_CODE_SESSION_ID="sess-gone" CCTRL_RESTART_MARKER="$marker" CCTRL_SESSION_KIND=tmux \
        CCTRL_SESSION_NAME="TMUX--gone" CCTRL_SESSION_PROFILE="gone" CCTRL_PROFILES_DIR="$home/profiles" \
        CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1)" \
        || fail "restart failed: $out"
    jq -e 'has("crossSessionInbound") | not' "$dir/TMUX--gone.json" >/dev/null \
        || fail "stale accept survived a user refuse: $(cat "$dir/TMUX--gone.json")"
    echo "ok: restart with a missing profile still refreshes the overlay key"
}

test_msg_setup_p3fix_text_says_new_launches() {
    # Spawned scope: no promise of "restart" for spawned scope.
    local home="$TMPDIR/p3f5-home" out
    rm -rf "$home"; mkdir -p "$home/.claude"
    out="$(_ps_env "$home" 2.1.329 "$ROOT/cctrl" peer setup --help 2>&1)"
    assert_contains "$out" "NEW launches only"
    assert_contains "$out" "profile-none"
    assert_not_contains "$out" "next launch or restart"
    out="$(CCTRL_USER_CONFIG="$home/c.json" _ps_env "$home" 2.1.329 "$ROOT/cctrl" peer setup --scope spawned --yes 2>&1)"
    assert_contains "$out" "applies to new cctrl launches"
    assert_contains "$out" "It applies to new launches"
    assert_not_contains "$out" "next launch or restart"
    echo "ok: setup text says spawned scope applies to new launches"
}

test_peer_setup_version_unreadable_wording() {
    # claude on PATH but its version unreadable is not "not found on PATH".
    local home="$TMPDIR/psv-home" out rc=0
    rm -rf "$home"; mkdir -p "$home/.claude" "$home/stub" "$home/managed"
    printf '#!/bin/sh\necho "garbage"\n' > "$home/stub/claude"; chmod 755 "$home/stub/claude"
    out="$(env -u CLAUDE_CONFIG_DIR -u TMUX -u TMUX_PANE HOME="$home" PATH="$(_test_path "$home/stub")" \
        CCTRL_CLAUDE_MANAGED_DIR="$home/managed" CCTRL_CLAUDE_MANAGED_PLIST_JSON="$home/none.json" \
        "$ROOT/cctrl" peer setup 2>&1)" || rc=$?
    [[ "$rc" == 65 ]] || fail "want exit 65, got $rc: $out"
    assert_contains "$out" "the Claude Code version could not be checked; pass --yes to write anyway"
    assert_not_contains "$out" "not found on PATH"
    [[ ! -e "$home/.claude/settings.json" ]] || fail "wrote without --yes"
    # claude absent from PATH keeps the old wording.
    rm -f "$home/stub/claude"; rc=0
    out="$(env -u CLAUDE_CONFIG_DIR -u TMUX -u TMUX_PANE HOME="$home" PATH="$(_test_path "$home/stub")" \
        CCTRL_CLAUDE_MANAGED_DIR="$home/managed" CCTRL_CLAUDE_MANAGED_PLIST_JSON="$home/none.json" \
        "$ROOT/cctrl" peer setup 2>&1)" || rc=$?
    assert_contains "$out" "claude was not found on PATH, so its version cannot be checked"
    echo "ok: peer setup says the version could not be checked when claude is on PATH"
}

test_peer_doctor_messaging_readiness() {
    # Doctor: doctor's messaging checks, every state, temp HOME only.
    local home="$TMPDIR/pdm-home" out txt proj="$TMPDIR/pdm-home/proj" cfg="$TMPDIR/pdm-home/cfg.json"
    local data="$TMPDIR/pdm-home/data" hosts="$TMPDIR/pdm-home/hosts.json" bridge="$TMPDIR/pdm-home/bridge"
    local names="claude_cli_version claude_inbound_own_sessions claude_inbound_spawned claude_inbound_managed claude_inbound_project_stricter claude_inbound_invalid claude_isolate_peer_machines claude_dialog_expiry codex_bridge_endpoints codex_bridge_orphans"
    local real_before; real_before="$(shasum -a 256 "$HOME/.claude/settings.json" 2>/dev/null || echo absent)"
    rm -rf "$home"; mkdir -p "$home/.claude" "$proj" "$data" "$bridge"
    printf '{}\n' > "$cfg"; printf '{}\n' > "$hosts"
    _pdm() { (cd "$proj" && _ps_env "$home" "${PS_VER:-2.1.329}" CCTRL_DATA_DIR="$data" CCTRL_USER_CONFIG="$cfg" \
        CCTRL_HOSTS_FILE="$hosts" CCTRL_NATIVE_BRIDGE_DIR="$bridge" CCTRL_SESSION_METADATA_DIR="$home/meta" \
        "$ROOT/cctrl" peer doctor "$@" 2>/dev/null) || true; }
    _st() { jq -r --arg n "$2" '.checks[] | select(.name == $n) | .status' <<< "$1"; }
    local n

    # Default: nothing opted in. Version passes; own and spawned warn with the exact fix.
    out="$(_pdm --json)"
    for n in $names; do [[ -n "$(_st "$out" "$n")" ]] || fail "doctor lacks check $n: $out"; done
    [[ "$(_st "$out" claude_cli_version)" == pass ]] || fail "version should pass"
    [[ "$(_st "$out" claude_inbound_own_sessions)" == warn ]] || fail "own should warn by default"
    [[ "$(_st "$out" claude_inbound_spawned)" == warn ]] || fail "spawned should warn by default"
    [[ "$(jq -r '.checks[] | select(.name == "claude_inbound_own_sessions") | .remedy' <<< "$out")" == "cctrl peer setup --scope user" ]] || fail "own remedy: $out"
    [[ "$(jq -r '.checks[] | select(.name == "claude_inbound_spawned") | .remedy' <<< "$out")" == "cctrl peer setup --scope spawned (or cctrl peer setup --scope user)" ]] || fail "spawned remedy: $out"
    jq -e '[.checks[] | select(.name | test("^(claude|codex)_")) | .ok] | all' <<< "$out" >/dev/null || fail "a warning must not fail a messaging check: $out"
    txt="$(_pdm)"
    assert_contains "$txt" "claude_inbound_own_sessions: WARN"
    assert_contains "$txt" "(cctrl peer setup --scope user)"
    assert_contains "$txt" "claude_cli_version: ok"

    # Other Macs: the remote form of each fix, per alias.
    printf '{"mbp":{"hostname":"some-other-mac.example"}}\n' > "$hosts"
    out="$(_pdm --json)"
    [[ "$(jq -r '.checks[] | select(.name == "claude_inbound_own_sessions") | .remedy' <<< "$out")" == "cctrl peer setup --scope user; on another Mac: cctrl --host mbp peer setup --yes" ]] || fail "remote form: $(jq -c '.checks[] | select(.name == "claude_inbound_own_sessions")' <<< "$out")"
    [[ "$(jq -r '.checks[] | select(.name == "claude_inbound_spawned") | .remedy' <<< "$out")" == "cctrl peer setup --scope spawned (or cctrl peer setup --scope user); on another Mac: cctrl --host mbp peer setup --scope spawned --yes" ]] || fail "spawned remote form: $(jq -c '.checks[] | select(.name == "claude_inbound_spawned")' <<< "$out")"
    printf '{"nohost":{"hostname":""},"mbp":{"hostname":"some-other-mac.example"}}\n' > "$hosts"
    out="$(_pdm --json)"
    [[ "$(jq -r '.checks[] | select(.name == "claude_inbound_own_sessions") | .remedy' <<< "$out")" == "cctrl peer setup --scope user; on another Mac: cctrl --host mbp peer setup --yes" ]] || fail "empty-hostname alias must be skipped: $(jq -c '.checks[] | select(.name == "claude_inbound_own_sessions")' <<< "$out")"
    printf '{}\n' > "$hosts"

    # Pass: user accept plus spawned opt-in.
    printf '{"crossSessionInbound":"accept"}\n' > "$home/.claude/settings.json"
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept"}}}\n' > "$cfg"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_own_sessions)" == pass ]] || fail "own should pass: $out"
    [[ "$(_st "$out" claude_inbound_spawned)" == pass ]] || fail "spawned should pass: $out"
    jq -e '.checks[] | select(.name == "claude_inbound_own_sessions") | .effective == "accept" and (.summary | contains("user settings"))' <<< "$out" >/dev/null || fail "source missing: $out"

    # Spawned: user hold without override is warned; with override it passes.
    printf '{"crossSessionInbound":"hold"}\n' > "$home/.claude/settings.json"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_own_sessions)" == pass ]] || fail "deliberate hold is informational"
    [[ "$(_st "$out" claude_inbound_spawned)" == warn ]] || fail "spawned under user hold should warn"
    assert_contains "$out" "--override-user"
    printf '{"messaging":{"claude":{"crossSessionInbound":"accept","overrideUser":true}}}\n' > "$cfg"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_spawned)" == pass ]] || fail "override should pass: $out"
    printf '{}\n' > "$cfg"

    # Fail: an unrecognised value, and an unreadable settings file.
    printf '{"crossSessionInbound":"yes"}\n' > "$home/.claude/settings.json"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_invalid)" == fail ]] || fail "invalid value should fail: $out"
    jq -e '[.checks[] | select(.name | test("^(claude|codex)_")) | .ok] | all | not' <<< "$out" >/dev/null || fail "a fail must make ok false"
    [[ "$(jq -r '.checks[] | select(.name == "claude_inbound_invalid") | .remedy' <<< "$out")" == "fix or remove crossSessionInbound in $home/.claude/settings.json" ]] || fail "invalid remedy: $out"
    printf '{not json' > "$home/.claude/settings.json"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_invalid)" == fail ]] || fail "unreadable file should fail: $out"
    rm -f "$home/.claude/settings.json"
    [[ "$(_st "$(_pdm --json)" claude_inbound_invalid)" == pass ]] || fail "invalid should pass when clean"

    # Version: below the gate fails; between the gates warns.
    PS_VER=2.1.200 out="$(PS_VER=2.1.200 _pdm --json)"
    [[ "$(_st "$out" claude_cli_version)" == fail ]] || fail "2.1.200 should fail: $out"
    [[ "$(jq -r '.checks[] | select(.name == "claude_cli_version") | .remedy' <<< "$out")" == "update Claude Code (claude update)" ]] || fail "version remedy"
    out="$(PS_VER=2.1.240 _pdm --json)"
    [[ "$(_st "$out" claude_cli_version)" == warn ]] || fail "2.1.240 should warn: $out"

    # Managed: hold warns, an invalid value fails, none passes.
    [[ "$(_st "$(_pdm --json)" claude_inbound_managed)" == pass ]] || fail "managed should pass when absent"
    printf '{"crossSessionInbound":"hold"}\n' > "$home/managed/managed-settings.json"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_managed)" == warn ]] || fail "managed hold should warn: $out"
    printf '{"crossSessionInbound":"nope"}\n' > "$home/managed/managed-settings.json"
    [[ "$(_st "$(_pdm --json)" claude_inbound_managed)" == fail ]] || fail "managed invalid should fail"
    rm -f "$home/managed/managed-settings.json"

    # Project stricter, isolatePeerMachines, dialogExpiry.
    mkdir -p "$proj/.claude"
    printf '{"crossSessionInbound":"refuse","isolatePeerMachines":true,"dialogExpiry":0}\n' > "$proj/.claude/settings.json"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_inbound_project_stricter)" == warn ]] || fail "project refuse should warn: $out"
    [[ "$(_st "$out" claude_isolate_peer_machines)" == warn ]] || fail "isolate should warn: $out"
    [[ "$(_st "$out" claude_dialog_expiry)" == warn ]] || fail "dialogExpiry 0 should warn: $out"
    printf '{"dialogExpiry":300}\n' > "$proj/.claude/settings.json"
    out="$(_pdm --json)"
    [[ "$(_st "$out" claude_dialog_expiry)" == pass ]] || fail "dialogExpiry 300 should pass: $out"
    [[ "$(_st "$out" claude_isolate_peer_machines)" == pass ]] || fail "isolate should pass"
    [[ "$(_st "$out" claude_inbound_project_stricter)" == pass ]] || fail "project should pass"

    # Codex: a live cctrl Codex tmux session with no bridge endpoint warns with the exact fix.
    mkdir -p "$home/meta" "$home/tbin"
    make_fake_tmux "$home/tbin/tmux"
    printf '1:TMUX--pdm-codex\n' > "$home/tmux-state"
    printf '{"name":"TMUX--pdm-codex","agent":"codex","conversation_id":"11111111-2222-3333-4444-555555555555"}\n' > "$home/meta/TMUX--pdm-codex.json"
    out="$(cd "$proj" && _ps_env "$home" 2.1.329 PATH="$home/tbin:$(_test_path "$home/stub")" TMUX_FAKE_STATE="$home/tmux-state" \
        CCTRL_DATA_DIR="$data" CCTRL_USER_CONFIG="$cfg" CCTRL_HOSTS_FILE="$hosts" CCTRL_NATIVE_BRIDGE_DIR="$bridge" \
        CCTRL_SESSION_METADATA_DIR="$home/meta" "$ROOT/cctrl" peer doctor --json 2>/dev/null)" || true
    [[ "$(_st "$out" codex_bridge_endpoints)" == warn ]] || fail "missing Codex endpoint should warn: $(jq -c '.checks[] | select(.name == "codex_bridge_endpoints")' <<< "$out")"
    [[ "$(jq -r '.checks[] | select(.name == "codex_bridge_endpoints") | .remedy' <<< "$out")" == "run cctrl bridge enable inside that Codex session" ]] || fail "codex remedy"
    assert_contains "$out" "11111111-2222-3333-4444-555555555555"

    [[ "$real_before" == "$(shasum -a 256 "$HOME/.claude/settings.json" 2>/dev/null || echo absent)" ]] || fail "doctor touched the real ~/.claude/settings.json"
    echo "ok: peer doctor messaging readiness reports pass, warn and fail with exact fixes"
}


test_hooks_doctor_fix_hint_names_the_side() {
    # mdec-1103 verify: plain `hooks install` no longer touches Codex, so the
    # doctor's final hint must name the command for the side with the issue.
    # Temp HOME; a trust fixture and a GUI PATH keep doctor off real Codex.
    local home="$TMPDIR/hooks-hint-home" doctor_bin="$TMPDIR/hooks-hint-bin" fx="$TMPDIR/hooks-hint-trust.json" out rc
    mkdir -p "$home/.claude" "$home/.codex" "$doctor_bin"
    ln -sf "$ROOT/cctrl" "$doctor_bin/cctrl"
    _hh() { env -u CODEX_HOME -u CLAUDE_CONFIG_DIR HOME="$home" "$ROOT/cctrl" hooks "$@"; }
    _hh_trust() { # $1 = trusted|untrusted: fixture listing every cctrl leaf in Codex hooks.json
        python3 -I - "$home/.codex/hooks.json" "$fx" "$1" <<'PY'
import json, os, sys
path, out, state = sys.argv[1:]
hooks = []
if os.path.exists(path):
    for wrappers in json.load(open(path)).get("hooks", {}).values():
        for w in wrappers:
            for leaf in w.get("hooks", []):
                c = leaf.get("command", "")
                if c.startswith("cctrl hooks run "):
                    hooks.append({"command": c, "sourcePath": path, "trustStatus": state})
json.dump({"data": [{"cwd": "/tmp", "errors": [], "warnings": [], "hooks": hooks}]}, open(out, "w"))
PY
    }
    _hh_doctor() {
        rc=0
        out="$(CCTRL_HOOK_GUI_PATH="$doctor_bin:/usr/bin:/bin" CCTRL_CODEX_HOOKS_LIST_JSON="$fx" _hh doctor 2>&1)" || rc=$?
        out="$(printf '%s' "$out" | sed $'s/\033\\[[0-9;]*m//g')"
        [[ "$out" == *"issue(s) found."* || "$out" == *"All OK"* ]] || fail "doctor gave no summary: $out"
    }
    _hh_break_claude() {
        python3 -I - "$home/.claude/settings.json" <<'PY'
import json, sys
p = sys.argv[1]; cfg = json.load(open(p))
cfg["hooks"]["PostToolUse"] = [e for e in cfg["hooks"]["PostToolUse"] if e.get("matcher") != "SendMessage"]
json.dump(cfg, open(p, "w"))
PY
    }

    # Baseline: both sides installed and trusted -> All OK.
    _hh install --agent all >/dev/null 2>&1 || fail "install --agent all failed"
    _hh_trust trusted
    _hh_doctor
    assert_contains "$out" "All OK"

    # Claude-only issue -> plain install.
    _hh_break_claude
    _hh_doctor
    [[ "$out" == *"Fix with: cctrl hooks install" ]] || fail "Claude-only hint is not plain install: $out"

    # Codex-only issue -> --agent codex; following it clears the issue.
    _hh install >/dev/null 2>&1 || fail "plain install failed"
    printf '{"hooks":{}}\n' > "$home/.codex/hooks.json"
    _hh_trust trusted
    _hh_doctor
    [[ "$out" == *"Fix with: cctrl hooks install --agent codex" ]] || fail "Codex-only hint wrong: $out"
    _hh install >/dev/null 2>&1
    _hh_doctor
    [[ "$out" == *"Fix with: cctrl hooks install --agent codex" ]] || fail "plain install must not clear a Codex issue: $out"
    _hh install --agent codex >/dev/null 2>&1 || fail "install --agent codex failed"
    _hh_trust trusted
    _hh_doctor
    assert_contains "$out" "All OK"

    # Both sides -> --agent all.
    _hh_break_claude
    printf '{"hooks":{}}\n' > "$home/.codex/hooks.json"
    _hh_trust trusted
    _hh_doctor
    [[ "$out" == *"Fix with: cctrl hooks install --agent all" ]] || fail "both-sides hint wrong: $out"

    # Untrusted only -> review in Codex, no install command.
    _hh install --agent all >/dev/null 2>&1 || fail "install --agent all failed"
    _hh_trust untrusted
    _hh_doctor
    [[ "$rc" -ne 0 ]] || fail "untrusted Codex hooks must fail doctor"
    assert_contains "$out" "Review the Codex hooks in Codex"
    assert_not_contains "$out" "Fix with:"

    unset -f _hh _hh_trust _hh_doctor _hh_break_claude
    echo "ok: hooks doctor names the fix command for the side with the issue"
}

test_peer_native_log_reader() {
    # Plan 114 (b): the read-only reader joins pre/post by tool_use_id,
    # filters, and never writes (the log, key and data dir are unchanged).
    local data="$TMPDIR/nsl-reader" out before after
    _nsl_fixture "$data"
    _nsl_run "$data" "$(_nsl_pre toolu_1 alpha 'one msg_20261102_180000_ab12cd new mail')"
    _nsl_run "$data" "$(_nsl_post toolu_1 'sent')"
    _nsl_run "$data" "$(_nsl_pre toolu_2 beta 'two')"
    _nsl_run "$data" "$(_nsl_post toolu_2 'error: refused by receiver')"
    _nsl_run "$data" "$(_nsl_pre toolu_3 alpha 'three')"
    before="$(ls -la "$data"; cksum "$NSL_LOG")"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" peer native-log --json)" || fail "reader failed"
    jq -e '.ok and .count == 3 and .sends[0].outcome == "sent" and .sends[0].kind == "bell"
        and .sends[1].outcome == "refused" and .sends[2].outcome == "pending" and (.sends[0] | has("body_text") | not)' <<< "$out" >/dev/null \
        || fail "reader join wrong: $out"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" peer native-log --to alpha --limit 1 --json)"
    jq -e '.count == 1 and .sends[0].tool_use_id == "toolu_3"' <<< "$out" >/dev/null || fail "reader --to/--limit wrong: $out"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" peer native-log --since 2999-01-01T00:00:00Z --json)"
    jq -e '.count == 0' <<< "$out" >/dev/null || fail "reader --since wrong: $out"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" peer native-log)"
    assert_contains "$out" "to=alpha"
    assert_contains "$out" "msg_20261102_180000_ab12cd"
    after="$(ls -la "$data"; cksum "$NSL_LOG")"
    [[ "$before" == "$after" ]] || fail "the reader changed the data dir"
    rm -f "$NSL_LOG"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" peer native-log)"
    assert_contains "$out" "no native sends logged"
    echo "ok: plan 114 peer native-log joins, filters and stays read-only"
}

test_native_send_log_rejected_send_is_not_logged_as_sent() {
    # A SendMessage the tool rejected must read refused or error, never sent,
    # even when the structured response carries a "success" key set to false.
    local data="$TMPDIR/nsl-rejected" out id
    _nsl_fixture "$data"
    for id in toolu_r1 toolu_r2 toolu_r3 toolu_r4 toolu_r5; do
        _nsl_run "$data" "$(_nsl_pre "$id" bare-name 'hello')"
    done
    _nsl_run "$data" "$(jq -cn '{session_id:"s",hook_event_name:"PostToolUse",tool_name:"SendMessage",tool_use_id:"toolu_r1",tool_input:{to:"bare-name",message:"x"},tool_response:{success:false,message:"need full name with ref"}}')"
    _nsl_run "$data" "$(jq -cn '{session_id:"s",hook_event_name:"PostToolUse",tool_name:"SendMessage",tool_use_id:"toolu_r2",tool_input:{to:"bare-name",message:"x"},tool_response:{success:false,error:"no such agent"}}')"
    _nsl_run "$data" "$(jq -cn '{session_id:"s",hook_event_name:"PostToolUse",tool_name:"SendMessage",tool_use_id:"toolu_r3",tool_input:{to:"bare-name",message:"x"},tool_response:"Error: need full name with ref (name[ref])"}')"
    _nsl_run "$data" "$(jq -cn '{session_id:"s",hook_event_name:"PostToolUse",tool_name:"SendMessage",tool_use_id:"toolu_r4",tool_input:{to:"bare-name",message:"x"},tool_response:{success:true,message:"Message sent to worker"}}')"
    _nsl_run "$data" "$(jq -cn '{session_id:"s",hook_event_name:"PostToolUse",tool_name:"SendMessage",tool_use_id:"toolu_r5",tool_input:{to:"bare-name",message:"x"},tool_response:{success:false,message:"No agent named bare-name is registered. Use the full name.",display:"Not sent - no agent named bare-name is registered."}}')"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" "$ROOT/cctrl" peer native-log --json)" || fail "reader failed"
    jq -e '.count == 5 and ([.sends[0,1,2,4].outcome] | all(. != "sent")) and .sends[3].outcome == "sent" and .sends[4].outcome == "refused"' <<< "$out" >/dev/null \
        || fail "a rejected send was logged as sent: $(jq -c '[.sends[].outcome]' <<< "$out")"
    echo "ok: native send log records a rejected send as refused or error, not sent"
}

test_doorbell_fast_path_call_budget() {
    _bell_fixture "$TMPDIR/bell-budget"
    _bell_send TMUX--t-a s1 2025-12-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    # Verify N1: the bell takes its clock inside the prefilter jq, so the
    # no-new-mail path forks no `date`. The stand-in logs every call.
    printf '#!/usr/bin/env bash\necho "date $*" >> "%s/date.log"\nexec /bin/date "$@"\n' "$BELL_DIR" > "$BELL_DIR/bin/date"
    chmod +x "$BELL_DIR/bin/date"; : > "$BELL_DIR/date.log"
    : > "$BELL_LOG"
    _bell_stop
    [[ "$BELL_RC" -eq 0 ]] || fail "no new mail must not ring"
    [[ "$(grep -c '^TMUX display-message -p -t %5 ' "$BELL_LOG")" -eq 1 ]] || fail "fast path must make exactly one display-message: $(cat "$BELL_LOG")"
    [[ "$(wc -l < "$BELL_LOG" | tr -d ' ')" -eq 1 ]] || fail "fast path must make no other tmux call: $(cat "$BELL_LOG")"
    [[ ! -s "$BELL_DIR/date.log" ]] || fail "fast path must fork no date: $(cat "$BELL_DIR/date.log")"
    # The slow path still gets the system clock (no CCTRL_NOW_UTC): a ring
    # records a well-formed, current ring time.
    _bell_send TMUX--t-a s2 2026-02-01T00:00:00Z
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "new mail must ring on the system clock (rc=$BELL_RC)"
    jq -e '(.rings | length) == 1 and (.rings[0] | fromdateiso8601) > (now - 120) and (.rings[0] | fromdateiso8601) <= (now + 1)' \
        "$BELL_DATA/doorbell/state/TMUX--t-a.json" >/dev/null || fail "ring time must be the system clock: $(cat "$BELL_DATA/doorbell/state/TMUX--t-a.json")"
    echo "ok: fast path = one exact display-message, no list-sessions/list-panes, no date"
}

test_peer_send_default_deliver_gated() {
    make_fake_tmux "$TMPDIR/tmux"
    local T="$TMPDIR/send-default-deliver" out rc
    local data="$T/data" log="$T/tmux.log" sdir="$T/sessions"
    mkdir -p "$data" "$sdir" "$T/home" "$T/o1" "$T/o2" "$T/w"
    : > "$log"
    # Two live Claude orchestrators and a worker; pane pid 12345 is the
    # Claude backing whichever session is asked about (fake tmux).
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orch1 --dir "$T/o1" --agent claude --session TMUX--orch1 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orch2 --dir "$T/o2" --agent claude --session TMUX--orch2 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register wkr --dir "$T/w" --agent claude --session TMUX--wkr >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol --dir "$T/w" --agent claude >/dev/null
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--orch1.json"
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--orch2.json"
    printf '{"role":"worker"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--wkr.json"
    echo '{"status":"idle","sessionId":"s1"}' > "$sdir/12345.json"
    # Plan 110: readiness also needs a readable transcript that is not
    # waiting on a question.
    write_claude_transcript "$T/projects/p/s1.jsonl" "Done."
    _sdd() { # extra-env... -- send args...
        local -a envs=()
        while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done; shift
        # Plan 110 S4: readiness is fail-closed, so the idle pane must draw an
        # empty composer (an empty capture is "not ready"); envs can override.
        env HOME="$T/home" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--orch1 TMUX--orch2 TMUX--wkr" \
            TMUX_FAKE_CAPTURE_PANE=$'● done.\n────────────────────\n❯ \n────────────────────' \
            TMUX_FAKE_PANE_PID=12345 CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$T/projects" CCTRL_DATA_DIR="$data" ${envs[@]+"${envs[@]}"} \
            "$ROOT/cctrl" peer send "$@"
    }
    # No doorbell.json: unchanged plain send (queued, no delivery attempt).
    out="$(_sdd -- orch1 --from carol --json -- one)"
    jq -e '.outcome == null and .status == "queued"' <<< "$out" >/dev/null || fail "no doorbell.json: send must stay plain: $out"
    # Fix MF1: the pilot (`enable --peer orch1`) changes sends to orch1 only.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer doorbell enable --peer orch1 >/dev/null
    : > "$log"
    out="$(_sdd -- orch2 --from carol --json -- two)"
    jq -e '.outcome == null and .status == "queued"' <<< "$out" >/dev/null || fail "pilot on orch1 must not change sends to orch2: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    out="$(_sdd -- orch1 --from carol --json -- three)"
    jq -e '.outcome == "sent-and-nudged" and .deliver_default == true and .ok == true' <<< "$out" >/dev/null \
        || fail "idle pilot recipient must get the default delivery: $out"
    # Fix SF3: a working pane is never typed into by the default; plain send.
    echo '{"status":"busy","sessionId":"s1"}' > "$sdir/12345.json"
    : > "$log"
    out="$(_sdd -- orch1 --from carol --json -- four)"
    jq -e '.outcome == null and .status == "queued"' <<< "$out" >/dev/null || fail "busy recipient must get a plain send: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # ...an unsent draft or a modal counts as busy too.
    echo '{"status":"idle","sessionId":"s1"}' > "$sdir/12345.json"
    : > "$log"
    out="$(_sdd TMUX_FAKE_CAPTURE_PANE=$'Do you want to proceed?\n❯ 1. Yes\n  2. No' -- orch1 --from carol --json -- five)"
    jq -e '.outcome == null' <<< "$out" >/dev/null || fail "a modal pane must get a plain send: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # Plan 110 S4: an explicit --deliver into a busy pane is readiness-gated
    # too (it used to push): deferred, queued, exit 0, nothing pasted.
    echo '{"status":"busy","sessionId":"s1"}' > "$sdir/12345.json"
    : > "$log"
    rc=0
    out="$(_sdd CCTRL_NOW_UTC=2026-06-13T00:00:07Z -- orch1 --from carol --deliver --json -- six)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "explicit --deliver into a busy pane must exit 0 (deferred), got $rc"
    jq -e '.ok == true and .outcome == "sent-but-deferred" and .delivered == false and .deliver_default == null' <<< "$out" >/dev/null || fail "explicit --deliver must be readiness-gated: $out"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    # Fix MF1(b): a DEFAULT delivery that fails is still a successful send.
    echo '{"status":"idle","sessionId":"s1"}' > "$sdir/12345.json"
    rc=0
    out="$(_sdd TMUX_FAKE_PASTE_FAIL=1 CCTRL_NOW_UTC=2026-06-13T00:00:09Z -- orch1 --from carol --json -- seven)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a failed default delivery must exit 0 (queued), got $rc: $out"
    jq -e '.ok == true and .outcome == "sent-but-undelivered" and .deliver_default == true and .hint == null
        and (.warning | contains("Do not re-send"))' <<< "$out" >/dev/null || fail "failed default delivery JSON: $out"
    rc=0
    out="$(_sdd TMUX_FAKE_PASTE_FAIL=1 CCTRL_NOW_UTC=2026-06-13T00:00:11Z -- orch1 --from carol -- eight 2>"$T/err")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "human: a failed default delivery must exit 0, got $rc"
    assert_contains "$out" "Sent and queued for orch1"
    assert_contains "$(cat "$T/err")" "Do not re-send"
    # ...while an explicit --deliver keeps its exit semantics.
    rc=0
    out="$(_sdd TMUX_FAKE_PASTE_FAIL=1 CCTRL_NOW_UTC=2026-06-13T00:00:13Z -- orch1 --from carol --deliver --json -- nine)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "explicit --deliver failure must keep rc 1, got $rc: $out"
    jq -e '.ok == false and .outcome == "sent-but-undelivered"' <<< "$out" >/dev/null || fail "explicit failure JSON: $out"
    [[ "$(jq -s '[.[] | select(.body == "seven")] | length' "$data/messages.jsonl")" -eq 1 ]] || fail "message seven must be queued exactly once"
    out="$(_sdd -- orch1 --from carol --no-deliver --json -- ten)"
    jq -e '.outcome == null and .status == "queued"' <<< "$out" >/dev/null || fail "--no-deliver must only queue: $out"
    # Role-wide enable: orch2 now defaults too; a worker never does.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer doorbell enable --role orchestrator --role worker >/dev/null
    out="$(_sdd CCTRL_NOW_UTC=2026-06-13T00:00:15Z -- orch2 --from carol --json -- eleven)"
    jq -e '.outcome == "sent-and-nudged" and .deliver_default == true' <<< "$out" >/dev/null || fail "role-wide enable must cover orch2: $out"
    out="$(_sdd -- wkr --from carol --json -- twelve)"
    jq -e '.outcome == null' <<< "$out" >/dev/null || fail "worker recipient must not default to deliver: $out"
    rc=0
    _sdd -- orch1 --from carol --deliver --no-deliver -- x >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--deliver with --no-deliver must exit 64"
    echo "ok: send defaults to --deliver only for bell-enabled, idle Claude orchestrators; a default failure exits 0"
}

test_peer_send_not_pushed_notice() {
    # mdec-1110 (2): a plain `peer send` (no --deliver) that queues without a
    # push says so for ANY reason: one Notice line on stderr (human), or
    # pushed:false + push_skipped_reason + push_notice (JSON, nothing on
    # stderr). A push prints nothing new; --no-deliver stays quiet; exit
    # codes do not change.
    make_fake_tmux "$TMPDIR/tmux"
    local T="$TMPDIR/send-not-pushed" out err rc
    local data="$T/data" log="$T/tmux.log" sdir="$T/sessions"
    mkdir -p "$data" "$sdir" "$T/home" "$T/o1" "$T/o2" "$T/w"
    : > "$log"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orch1 --dir "$T/o1" --agent claude --session TMUX--orch1 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orch2 --dir "$T/o2" --agent claude --session TMUX--orch2 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register wkr --dir "$T/w" --agent claude --session TMUX--wkr >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol --dir "$T/w" --agent claude >/dev/null
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--orch1.json"
    printf '{"role":"orchestrator","orch_kind":"repo"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--orch2.json"
    printf '{"role":"worker"}\n' > "$CCTRL_SESSION_METADATA_DIR/TMUX--wkr.json"
    echo '{"status":"idle","sessionId":"s1"}' > "$sdir/12345.json"
    write_claude_transcript "$T/projects/p/s1.jsonl" "Done."
    _snp() { # extra-env... -- send args...  (stdout -> $out, stderr -> $err, rc -> $rc)
        local -a envs=()
        while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done; shift
        rc=0
        out="$(env HOME="$T/home" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--orch1 TMUX--orch2 TMUX--wkr" \
            TMUX_FAKE_CAPTURE_PANE=$'● done.\n────────────────────\n❯ \n────────────────────' \
            TMUX_FAKE_PANE_PID=12345 CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$T/projects" CCTRL_DATA_DIR="$data" ${envs[@]+"${envs[@]}"} \
            "$ROOT/cctrl" peer send "$@" 2>"$T/err")" || rc=$?
        err="$(cat "$T/err")"
    }

    # 1. Not doorbell-enabled (no doorbell.json): human = stdout unchanged +
    # one Notice line on stderr naming the recipient and the reason.
    _snp -- orch1 --from carol -- one
    [[ "$rc" -eq 0 ]] || fail "not-enabled plain send must exit 0, got $rc"
    assert_contains "$out" "Queued message:"
    assert_not_contains "$out" "Notice"
    [[ "$(printf '%s\n' "$err" | grep -c .)" -eq 1 ]] || fail "expected exactly one stderr line: $err"
    assert_contains "$err" "Notice:"
    assert_contains "$err" "queued for orch1; orch1 is not doorbell-enabled, so cctrl did not push it"
    assert_contains "$err" "orch1 must collect its own mail or be woken"
    # ...JSON: the new fields, every existing field unchanged, no stderr.
    _snp -- orch1 --from carol --json -- two
    [[ "$rc" -eq 0 ]] || fail "not-enabled JSON send must exit 0, got $rc"
    [[ -z "$err" ]] || fail "JSON send must keep stderr empty: $err"
    jq -e '.status == "queued" and .to == "orch1" and .from == "carol" and (.id | startswith("msg_")) and .outcome == null
        and .pushed == false and .push_skipped_reason == "recipient-not-doorbell-enabled" and (has("push_skipped_detail") | not)
        and (.push_notice | contains("orch1 is not doorbell-enabled")) and (.push_notice | contains("must collect its own mail or be woken"))
        and (.id as $i | .push_notice | contains($i))' <<< "$out" >/dev/null || fail "not-enabled JSON fields: $out"
    jq -e 'select(.body == "two") | has("pushed") | not' "$data/messages.jsonl" >/dev/null || fail "the stored message must not carry the notice fields"

    # 2. --no-deliver: quiet (the sender chose it); stdout as before.
    _snp -- orch1 --from carol --no-deliver -- three
    [[ "$rc" -eq 0 && -z "$err" ]] || fail "--no-deliver must stay quiet (rc=$rc err=$err)"
    assert_contains "$out" "Queued message:"
    _snp -- orch1 --from carol --no-deliver --json -- four
    [[ "$rc" -eq 0 && -z "$err" ]] || fail "--no-deliver JSON must stay quiet (rc=$rc err=$err)"
    jq -e '.status == "queued" and (has("pushed") | not) and (has("push_skipped_reason") | not) and (has("push_notice") | not)' <<< "$out" >/dev/null \
        || fail "--no-deliver JSON must be unchanged: $out"

    # 3. Enabled + idle: the default delivery pushes; nothing new is printed.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer doorbell enable --peer orch1 --peer wkr >/dev/null
    : > "$log"
    _snp CCTRL_NOW_UTC=2026-06-13T00:00:01Z -- orch1 --from carol -- five
    [[ "$rc" -eq 0 && -z "$err" ]] || fail "a pushed send must print nothing on stderr (rc=$rc err=$err)"
    assert_contains "$out" "Sent and nudged orch1"
    assert_contains "$(cat "$log")" "paste-buffer"
    _snp CCTRL_NOW_UTC=2026-06-13T00:00:03Z -- orch1 --from carol --json -- six
    [[ "$rc" -eq 0 && -z "$err" ]] || fail "a pushed JSON send must keep stderr empty (rc=$rc err=$err)"
    jq -e '.outcome == "sent-and-nudged" and (has("pushed") | not) and (has("push_notice") | not) and (has("warning") | not)' <<< "$out" >/dev/null \
        || fail "a pushed send must add no notice fields: $out"

    # 4. Enabled but busy: pane-not-ready with the readiness detail.
    echo '{"status":"busy","sessionId":"s1"}' > "$sdir/12345.json"
    : > "$log"
    _snp -- orch1 --from carol -- seven
    [[ "$rc" -eq 0 ]] || fail "busy plain send must exit 0, got $rc"
    assert_contains "$out" "Queued message:"
    assert_contains "$err" "orch1's pane is not ready (claude status busy), so cctrl did not push it"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    _snp -- orch1 --from carol --json -- eight
    jq -e '.pushed == false and .push_skipped_reason == "pane-not-ready" and .push_skipped_detail == "claude status busy"' <<< "$out" >/dev/null \
        || fail "busy JSON fields: $out"
    echo '{"status":"idle","sessionId":"s1"}' > "$sdir/12345.json"

    # 5. Enabled but no live session: no-live-pane.
    _snp TMUX_FAKE_HAS_SESSION="TMUX--orch2" -- orch1 --from carol --json -- nine
    [[ "$rc" -eq 0 ]] || fail "dead-pane plain send must exit 0, got $rc"
    jq -e '.pushed == false and .push_skipped_reason == "no-live-pane" and (.push_notice | contains("orch1 has no live tmux session"))' <<< "$out" >/dev/null \
        || fail "no-live-pane JSON fields: $out"

    # 6. A default delivery whose push fails: push-failed, exit 0 as before.
    _snp TMUX_FAKE_PASTE_FAIL=1 CCTRL_NOW_UTC=2026-06-13T00:00:09Z -- orch1 --from carol --json -- ten
    [[ "$rc" -eq 0 ]] || fail "a failed default delivery must still exit 0, got $rc"
    jq -e '.outcome == "sent-but-undelivered" and .deliver_default == true and .pushed == false and .push_skipped_reason == "push-failed"
        and .warning == .push_notice and (.push_notice | contains("so cctrl did not push it"))' <<< "$out" >/dev/null \
        || fail "push-failed JSON fields: $out"
    _snp TMUX_FAKE_PASTE_FAIL=1 CCTRL_NOW_UTC=2026-06-13T00:00:11Z -- orch1 --from carol -- eleven
    assert_contains "$out" "Sent and queued for orch1"
    [[ "$(printf '%s\n' "$err" | grep -c .)" -eq 1 ]] || fail "push-failed: expected exactly one stderr line: $err"
    assert_contains "$err" "Notice:"
    assert_contains "$err" "the push into orch1's pane failed"

    # 6b. Ring cap reached (the pushes above spent it): the default delivery
    # is deferred, nothing is pasted, ring-cap with the count.
    jq '. + {max_rings_per_hour: 1}' "$data/doorbell.json" > "$T/doorbell.tmp" && mv "$T/doorbell.tmp" "$data/doorbell.json"
    : > "$log"
    _snp CCTRL_NOW_UTC=2026-06-13T00:00:30Z -- orch1 --from carol --json -- tencap
    [[ "$rc" -eq 0 && -z "$err" ]] || fail "ring-cap JSON send must exit 0 with empty stderr (rc=$rc err=$err)"
    jq -e '.outcome == "sent-but-deferred" and .pushed == false and .push_skipped_reason == "ring-cap"
        and (.push_skipped_detail | test("^[0-9]+ of 1$"))
        and (.push_notice | contains("orch1 is at its doorbell ring cap (")) and (.push_notice | contains("must collect its own mail or be woken"))' <<< "$out" >/dev/null \
        || fail "ring-cap JSON fields: $out"
    _snp CCTRL_NOW_UTC=2026-06-13T00:00:32Z -- orch1 --from carol -- tencap2
    [[ "$rc" -eq 0 ]] || fail "ring-cap plain send must exit 0, got $rc"
    assert_contains "$out" "Sent and queued for orch1"
    [[ "$(printf '%s\n' "$err" | grep -c .)" -eq 1 ]] || fail "ring-cap: expected exactly one stderr line: $err"
    assert_contains "$err" "Notice:"
    assert_contains "$err" "at its doorbell ring cap"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    jq 'del(.max_rings_per_hour)' "$data/doorbell.json" > "$T/doorbell.tmp" && mv "$T/doorbell.tmp" "$data/doorbell.json"

    # 7. Enabled for a worker, whose role gets no default delivery.
    _snp -- wkr --from carol --json -- twelve
    jq -e '.pushed == false and .push_skipped_reason == "role-not-deliver-default" and .push_skipped_detail == "worker"' <<< "$out" >/dev/null \
        || fail "worker JSON fields: $out"

    # 8. --allow-unknown never pushes; an unknown recipient says so.
    _snp -- ghost --from carol --allow-unknown --json -- thirteen
    [[ "$rc" -eq 0 ]] || fail "--allow-unknown send must exit 0, got $rc"
    jq -e '.pushed == false and .push_skipped_reason == "unknown-recipient"' <<< "$out" >/dev/null || fail "unknown recipient JSON: $out"
    _snp -- orch2 --from carol --allow-unknown --json -- fourteen
    jq -e '.pushed == false and .push_skipped_reason == "allow-unknown"' <<< "$out" >/dev/null || fail "--allow-unknown JSON: $out"

    # 9. Explicit --deliver to a not-enabled recipient keeps its shape and
    # uses the same text.
    _snp -- orch2 --from carol --deliver --json -- fifteen
    [[ "$rc" -eq 0 ]] || fail "explicit --deliver to a not-enabled peer must exit 0, got $rc"
    jq -e '.outcome == "sent-and-queued" and .delivery_reason == "recipient-not-doorbell-enabled" and (has("pushed") | not)
        and (.warning | contains("orch2 is not doorbell-enabled, so cctrl did not push it"))' <<< "$out" >/dev/null \
        || fail "explicit --deliver not-enabled JSON: $out"
    echo "ok: plain peer send says when it queued without a push (stderr Notice / JSON fields); pushes and --no-deliver stay quiet"
}

test_peer_watch_since_floor() {
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/watch-since" out
    setup_delivery_peers "$data"
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-01-01T00:00:00Z "$ROOT/cctrl" peer send comet --from orchestrator --no-deliver -- old >/dev/null
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --dry-run --force --since 2026-06-01T00:00:00Z --json)"
    jq -e '(.results | length) == 0' <<< "$out" >/dev/null || fail "pre-floor mail must not select a recipient: $out"
    printf '{"enabled":true,"baseline_at":"2026-06-01T00:00:00Z"}\n' > "$data/doorbell.json"
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --dry-run --force --json)"
    jq -e '(.results | length) == 0' <<< "$out" >/dev/null || fail "baseline_at must be the default floor: $out"
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-07-01T00:00:00Z "$ROOT/cctrl" peer send comet --from orchestrator --no-deliver -- new >/dev/null
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --dry-run --force --json)"
    jq -e '[.results[] | .peer // .to] | index("comet") != null' <<< "$out" >/dev/null || fail "post-floor mail must select its recipient: $out"
    rm -f "$data/doorbell.json"
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --dry-run --force --json)"
    jq -e '(.results | length) >= 1' <<< "$out" >/dev/null || fail "no floor without doorbell.json (back-compat): $out"
    local rc=0
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --since yesterday >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "bad --since must exit 64"
    echo "ok: peer watch --since (default baseline_at) never nudges the backlog"
}

test_peer_doorbell_enable_disable_status() {
    local data="$TMPDIR/doorbell-cmd" out h1 h2 settings="$TMPDIR/doorbell-cmd-settings.json"
    mkdir -p "$data"
    printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"cctrl hooks run stop"}]}]}}\n' > "$settings"
    export CCTRL_DATA_DIR="$data" CCTRL_CLAUDE_SETTINGS="$settings"
    out="$("$ROOT/cctrl" peer doorbell enable --peer TMUX--ms--orch-x --dry-run --json)"
    [[ ! -e "$data/doorbell.json" ]] || fail "--dry-run must write nothing"
    jq -e '.dry_run == true and .config.enabled == true and .config.peers == ["TMUX--ms--orch-x"]' <<< "$out" >/dev/null || fail "dry-run output: $out"
    CCTRL_NOW_UTC=2026-10-27T10:00:00Z "$ROOT/cctrl" peer doorbell enable --peer TMUX--ms--orch-x --json >/dev/null
    jq -e '.enabled == true and .baseline_at == "2026-10-27T10:00:00Z" and .peers == ["TMUX--ms--orch-x"] and .roles == []
        and .mode == "blocking" and .deliver_default_roles == ["orchestrator","fleet-manager"]' "$data/doorbell.json" >/dev/null \
        || fail "enable wrote the wrong file: $(cat "$data/doorbell.json")"
    [[ "$(stat -f '%Lp' "$data/doorbell.json" 2>/dev/null || stat -c '%a' "$data/doorbell.json")" == "600" ]] || fail "doorbell.json must be mode 600"
    CCTRL_NOW_UTC=2026-10-28T10:00:00Z "$ROOT/cctrl" peer doorbell enable --role orchestrator --role fleet-manager >/dev/null
    jq -e '.baseline_at == "2026-10-27T10:00:00Z" and .peers == ["TMUX--ms--orch-x"] and .roles == ["fleet-manager","orchestrator"]' "$data/doorbell.json" >/dev/null \
        || fail "re-enable must keep baseline_at and merge lists: $(cat "$data/doorbell.json")"
    local rc=0
    "$ROOT/cctrl" peer doorbell enable --role boss >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "unknown role must exit 64"
    h1="$(shasum "$data/doorbell.json")"
    out="$("$ROOT/cctrl" peer doorbell status --json --backlog)"
    h2="$(shasum "$data/doorbell.json")"
    [[ "$h1" == "$h2" ]] || fail "status must be read-only"
    jq -e '.enabled == true and .stop_registered == true and (.backlog | type) == "array"' <<< "$out" >/dev/null || fail "status json: $out"
    "$ROOT/cctrl" peer doorbell disable >/dev/null
    jq -e '.enabled == false and .baseline_at == "2026-10-27T10:00:00Z"' "$data/doorbell.json" >/dev/null || fail "disable must flip enabled only"
    out="$("$ROOT/cctrl" peer doorbell status --json)"
    jq -e '.enabled == false and .configured == true' <<< "$out" >/dev/null || fail "status after disable: $out"
    # Fix SF5: re-enable after disable starts a new baseline (mail queued
    # while off never rings) unless --keep-baseline.
    CCTRL_NOW_UTC=2026-11-20T10:00:00Z "$ROOT/cctrl" peer doorbell enable >/dev/null
    jq -e '.enabled == true and .baseline_at == "2026-11-20T10:00:00Z"' "$data/doorbell.json" >/dev/null \
        || fail "re-enable after disable must reset baseline_at: $(cat "$data/doorbell.json")"
    "$ROOT/cctrl" peer doorbell disable >/dev/null
    CCTRL_NOW_UTC=2026-12-01T10:00:00Z "$ROOT/cctrl" peer doorbell enable --keep-baseline >/dev/null
    jq -e '.enabled == true and .baseline_at == "2026-11-20T10:00:00Z"' "$data/doorbell.json" >/dev/null \
        || fail "--keep-baseline must keep baseline_at: $(cat "$data/doorbell.json")"
    echo "ok: peer doorbell enable (--dry-run, baseline once, merge) / disable / status (read-only)"
}

test_doorbell_registered_structural() {
    local s="$TMPDIR/reg-settings.json" out
    export CCTRL_DATA_DIR="$TMPDIR/reg-data" CCTRL_CLAUDE_SETTINGS="$s"
    mkdir -p "$CCTRL_DATA_DIR"
    _reg() { "$ROOT/cctrl" peer doorbell status --json | jq -r '"\(.stop_registered)|\(.stop_registered_reason // "")"'; }
    printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"cctrl hooks run stop"},{"type":"command","command":"/x/timeline-stop-hook"}]}]}}\n' > "$s"
    [[ "$(_reg)" == "true|" ]] || fail "active Stop dispatcher must count as registered"
    printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/Users/x/.local/bin/cctrl hooks run stop"}]}]}}\n' > "$s"
    [[ "$(_reg)" == "true|" ]] || fail "absolute path to cctrl must count"
    printf '{"hooks":{"OtherEvent":[{"hooks":[{"type":"command","command":"cctrl hooks run stop"}]}]}}\n' > "$s"
    [[ "$(_reg)" == false\|* ]] || fail "an OtherEvent-only entry must not count"
    printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo cctrl hooks run stop # peer-doorbell.sh x"}]}]},"note":"peer-doorbell.sh"}\n' > "$s"
    [[ "$(_reg)" == false\|* ]] || fail "a filename mention must not count (structural check)"
    rm -f "$s"
    [[ "$(_reg)" == "false|settings file not found"* ]] || fail "absent settings = not registered with a reason"
    printf '{bad' > "$s"
    [[ "$(_reg)" == "false|settings file is not valid JSON"* ]] || fail "malformed settings = not registered with a reason"
    out="$("$ROOT/cctrl" peer doctor --json)"
    jq -e '(.checks[] | select(.name == "doorbell_hook_registered") | .ok == false and (.remedy | contains("cctrl hooks install")))
        and (.checks[] | select(.name == "doorbell_enabled") | .ok == true and .enabled == false)' <<< "$out" >/dev/null \
        || fail "doctor must report registration with a remedy and doorbell_enabled: $out"
    echo "ok: Stop registration check is structural; doctor reports remedy + doorbell_enabled"
}

test_doorbell_settings_untouched() {
    # Plan 044's verification, kept: the doorbell tests never read or write the
    # real settings. HOME is a temp dir; the real file's hash is compared too.
    local real="$CCTRL_TEST_REAL_HOME/.claude/settings.json" before="" after=""
    [[ -n "${CCTRL_TEST_REAL_HOME:-}" && -f "$real" ]] && before="$(shasum "$real")"
    _bell_fixture "$TMPDIR/bell-settings"
    _bell_send TMUX--t-a s1 2026-02-01T00:00:00Z
    _bell_enable "$_bell_cfg_default"
    _bell_stop
    [[ "$BELL_RC" -eq 2 ]] || fail "fixture bell should ring"
    "$BELL_DIR/cctrl" peer doorbell status --json >/dev/null
    "$BELL_DIR/cctrl" peer doorbell enable --peer TMUX--t-a >/dev/null
    "$BELL_DIR/cctrl" peer doorbell disable >/dev/null
    [[ "$HOME" == "$BELL_DIR/home" ]] || fail "fixture must run with a temp HOME"
    [[ "$(cat "$BELL_DIR/home/.claude/settings.json")" == '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"cctrl hooks run stop"}]}]}}' ]] \
        || fail "fixture settings must be untouched"
    [[ -n "$before" ]] && after="$(shasum "$real")"
    [[ "$before" == "$after" ]] || fail "real settings.json changed"
    echo "ok: doorbell code paths never touch settings.json"
}

test_peer_mcp_recv_all_ack_ids() {
    local data="$TMPDIR/mcp-drain" out req id1 id2 mtok
    mkdir -p "$data"
    _drain_setup "$data" 3
    _mcp_call() { # name args-json
        req="$(jq -cn --arg n "$1" --argjson a "$2" '{jsonrpc:"2.0",id:1,method:"tools/call",params:{name:$n,arguments:$a}}')"
        printf '%s\n' "$req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as bob
    }
    out="$(_mcp_call recv_message '{"limit":1}')"
    jq -e '.result.structuredContent.data.count == 1' <<< "$out" >/dev/null || fail "MCP recv limit 1: $out"
    out="$(_mcp_call recv_message '{"all":true}')"
    jq -e '.result.structuredContent.data.count == 2 and ([.result.structuredContent.data.messages[].subject] == ["s2","s3"])' <<< "$out" >/dev/null \
        || fail "MCP recv all: $out"
    mtok="$(jq -r '.result.structuredContent.data.ack_token' <<< "$out")"
    [[ "$mtok" == ab-* ]] || fail "MCP recv all must return an ack_token: $out"
    out="$(_mcp_call recv_message '{}')"
    jq -e '.result.structuredContent.data.empty == true' <<< "$out" >/dev/null || fail "MCP plain recv after drain must be empty: $out"
    id1="$(jq -r 'select(.subject == "s1") | .id' "$data/messages.jsonl")"
    id2="$(jq -r 'select(.subject == "s2") | .id' "$data/messages.jsonl")"
    out="$(_mcp_call ack_message "$(jq -cn --arg a "$id1" --arg b "$id2" '{ids:[$a,$b]}')")"
    jq -e --arg a "$id1" --arg b "$id2" '.result.structuredContent.data.acked == [$a,$b]' <<< "$out" >/dev/null || fail "MCP ack ids: $out"
    out="$(_mcp_call ack_message '{"all":true}')"
    jq -e '.result.isError == true and (tostring | contains("acks nothing")) and (tostring | contains("Waiting:"))' <<< "$out" >/dev/null || fail "MCP ack all must be refused and list what waits: $out"
    [[ "$(jq -r 'select(.subject == "s3") | .status' "$data/messages.jsonl")" == "delivered" ]] || fail "MCP ack all acked something"
    out="$(_mcp_call ack_message '{"batch":"ab-nope"}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "MCP ack with an unknown batch token must fail: $out"
    out="$(_mcp_call ack_message "$(jq -cn --arg t "$mtok" '{batch:$t}')")"
    jq -e '(.result.structuredContent.data.acked | length) == 1' <<< "$out" >/dev/null || fail "MCP ack batch: $out"
    out="$(_mcp_call ack_message '{"ids":["nope","nope2"]}')"
    jq -e '.result.isError != true and (.result.structuredContent.data.errors | map(.id)) == ["nope","nope2"]' <<< "$out" >/dev/null || fail "MCP batch ack partial report: $out"
    out="$(_mcp_call ack_message '{"id":"x","all":true}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "MCP ack with id and all must be refused: $out"
    out="$(_mcp_call ack_message '{"ids":["--all"]}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "MCP ack ids must not pass flags: $out"
    # Fix SF7: the single id must not pass a flag either, and the CLI takes
    # everything after -- as an id (a flag-like id is refused, not obeyed).
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s9 -- body9 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json >/dev/null
    local s9
    s9="$(jq -r 'select(.subject == "s9") | .id' "$data/messages.jsonl")"
    out="$(_mcp_call ack_message '{"id":"--all"}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "MCP ack id \"--all\" must be refused: $out"
    out="$(_mcp_call ack_message '{"id":"-x"}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "MCP ack id starting with - must be refused: $out"
    [[ "$(jq -r --arg i "$s9" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] \
        || fail "a refused flag-like id must not ack anything"
    local rc=0
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --as bob --json -- --all >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "CLI ack -- --all must refuse the id, got rc $rc"
    [[ "$(jq -r --arg i "$s9" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] \
        || fail "ack -- --all must not ack everything"
    out="$(_mcp_call ack_message "$(jq -cn --arg a "$s9" '{id:$a}')")"
    jq -e '.result.structuredContent.data.status == "acked"' <<< "$out" >/dev/null || fail "MCP single-id ack via --: $out"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$s9" "$s9" --as bob --json)"
    jq -e --arg a "$s9" '(.noop == [$a]) and (.acked == [])' <<< "$out" >/dev/null || fail "repeated id must be reported once: $out"
    echo "ok: MCP recv_message all/limit and ack_message ids/batch; all is refused; ids are never flags"
}

test_peer_mcp_reply_message_acks_only_the_original() {
    # Regression (mdec-1116): replying with send_message left the original
    # delivered_unacked. reply_message binds the recipient to the original
    # sender by ID and acks exactly that original; free-form sends ack nothing.
    local data="$TMPDIR/mcp-reply" out req orig other
    mkdir -p "$data"
    _drain_setup "$data" 2
    _mcp_call() { # name args-json
        req="$(jq -cn --arg n "$1" --argjson a "$2" '{jsonrpc:"2.0",id:1,method:"tools/call",params:{name:$n,arguments:$a}}')"
        printf '%s\n' "$req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as bob
    }
    _mcp_call recv_message '{"all":true}' >/dev/null
    orig="$(jq -r 'select(.subject == "s1") | .id' "$data/messages.jsonl")"
    other="$(jq -r 'select(.subject == "s2") | .id' "$data/messages.jsonl")"
    # The old advertised pattern: a free-form send to the sender acks nothing.
    out="$(_mcp_call send_message '{"to":"carol","body":"free-form"}')"
    jq -e '.result.isError != true' <<< "$out" >/dev/null || fail "free-form send failed: $out"
    [[ "$(jq -r --arg i "$orig" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] \
        || fail "a free-form send_message must never ack the original"
    # tools/list must advertise reply_message and no longer tell callers to reply with send_message.
    out="$(printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
        | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as bob)"
    jq -e '[.result.tools[].name] | index("reply_message")' <<< "$out" >/dev/null || fail "reply_message not advertised"
    jq -e '[.result.tools[] | select(.name == "send_message" or .name == "recv_message") | .description | test("set `to` to that message|`to` = `sender.name`|sender\\.name")] | any | not' <<< "$out" >/dev/null \
        || fail "send_message/recv_message still advertise send_message as the reply path"
    out="$(_mcp_call reply_message "$(jq -cn --arg i "$orig" '{id:$i,body:"the answer"}')")"
    jq -e '.result.isError != true' <<< "$out" >/dev/null || fail "reply_message failed: $out"
    [[ "$(jq -r --arg i "$orig" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "acked" ]] \
        || fail "reply_message must ack the original"
    [[ "$(jq -r --arg i "$other" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] \
        || fail "reply_message must not ack any other message"
    [[ "$(jq -rs '[.[] | select(.to == "carol" and .body == "the answer")] | length' "$data/messages.jsonl")" == "1" ]] \
        || fail "reply must be queued to the original sender exactly once"
    # An ID this peer did not receive cannot be replied to, and flag-like ids are refused.
    out="$(_mcp_call reply_message '{"id":"nope","body":"x"}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "unknown id must be an error: $out"
    out="$(_mcp_call reply_message '{"id":"--all","body":"x"}')"
    jq -e '.result.isError == true' <<< "$out" >/dev/null || fail "flag-like id must be refused: $out"
    echo "ok: MCP reply_message acks only the original by ID; send_message never acks"
}

test_doorbell_real_tmux_pane_identity() (
    # One real-tmux test (eng review §5.13): the doorbell's exact %N pane
    # lookup and the derived-peer resolution against a live private server.
    # Every tmux call goes to "$D/sock"; cleanup is kill-session by exact
    # name (the server exits once empty); the server-wide kill is never used.
    unset TMUX TMUX_PANE
    [[ -n "${CCTRL_TEST_TMUX_SHIM:-}" ]] || { echo "skip: no tmux on this host"; exit 0; }
    local D a="TMUX--rt-a" b="TMUX--rt-a--2" pane pid
    D="$(mktemp -d "$CCTRL_TEST_TMUX_TMPDIR/db.XXXXXX")"
    _rt_cleanup() {
        "$CCTRL_TEST_TMUX_SHIM" -S "$D/sock" kill-session -t "=$a" 2>/dev/null || true
        "$CCTRL_TEST_TMUX_SHIM" -S "$D/sock" kill-session -t "=$b" 2>/dev/null || true
        rm -rf -- "$D"
    }
    trap _rt_cleanup EXIT
    _bell_fixture "$TMPDIR/bell-real"
    # The fixture's fake tmux is replaced by a pass-through to the private socket.
    printf '#!/usr/bin/env bash\nprintf "TMUX %%s\\n" "$*" >> "%s"\nexec "%s" -S "%s/sock" "$@"\n' "$BELL_LOG" "$CCTRL_TEST_TMUX_SHIM" "$D" > "$BELL_DIR/bin/tmux"
    chmod +x "$BELL_DIR/bin/tmux"
    tmux -S "$D/sock" new-session -d -s "$a" 'sleep 300' || fail "could not start $a"
    tmux -S "$D/sock" new-session -d -s "$b" 'sleep 300' || fail "could not start $b"
    tmux -S "$D/sock" set-option -t "=$a:" -q @cctrl_managed 1
    tmux -S "$D/sock" set-option -t "=$b:" -q @cctrl_managed 1
    printf '{"role":"orchestrator","orch_kind":"repo","cctrl_managed":true,"created_at":"2026-01-01T00:00:00Z"}\n' > "$BELL_DIR/meta/$a.json"
    printf '{"role":"orchestrator","orch_kind":"repo","cctrl_managed":true,"created_at":"2026-01-01T00:00:00Z"}\n' > "$BELL_DIR/meta/$b.json"
    IFS='|' read -r pane pid < <(tmux -S "$D/sock" display-message -p -t "=$b:" '#{pane_id}|#{pane_pid}')
    [[ "$pane" =~ ^%[0-9]+$ && "$pid" =~ ^[0-9]+$ ]] || fail "could not read pane of $b"
    echo '{}' > "$BELL_DIR/sessions/$pid.json"
    export BELL_PS_DEFAULT="$pid" BELL_PANE="$pane" BELL_CLAUDE_PIDS="$pid"
    # Mail to the shorter name only: the --2 pane must never ring for it.
    CCTRL_NOW_UTC=2026-02-01T00:00:00Z "$BELL_DIR/cctrl" peer send "$a" --from carol --no-deliver -- for-a >/dev/null \
        || fail "send to derived peer $a failed"
    _bell_enable "$_bell_cfg_default"
    BELL_RC=0
    printf '{}' | CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$b" TMUX="$D/sock,1,0" TMUX_PANE="$pane" \
        "$BELL_DIR/cctrl" hooks run stop >/dev/null 2>"$BELL_DIR/err" || BELL_RC=$?
    [[ "$BELL_RC" -eq 0 ]] || fail "pane of $b rang for mail to $a: $(cat "$BELL_DIR/err")"
    CCTRL_NOW_UTC=2026-02-02T00:00:00Z "$BELL_DIR/cctrl" peer send "$b" --from carol --no-deliver -- for-b >/dev/null \
        || fail "send to derived peer $b failed"
    BELL_RC=0
    printf '{}' | CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$b" TMUX="$D/sock,1,0" TMUX_PANE="$pane" \
        "$BELL_DIR/cctrl" hooks run stop >/dev/null 2>"$BELL_DIR/err" || BELL_RC=$?
    [[ "$BELL_RC" -eq 2 ]] || fail "pane of $b must ring for its own mail (rc=$BELL_RC err=$(cat "$BELL_DIR/err"))"
    assert_contains "$(cat "$BELL_DIR/err")" "1 new peer message(s) for $b."
    assert_contains "$(cat "$BELL_DIR/err")" "recv --all --as $b --json"
    # Ring cap with the real clock (no CCTRL_NOW_UTC): the ring is recorded
    # with a real now, inside the rolling hour.
    jq -e --argjson now "$(date -u +%s)" '(.rings | length) == 1 and ((.rings[0] | fromdateiso8601) > ($now - 120))' \
        "$BELL_DATA/doorbell/state/$b.json" >/dev/null || fail "real clock: the ring must be recorded as recent: $(cat "$BELL_DATA/doorbell/state/$b.json")"
    echo "ok: real tmux: exact pane-id identity, derived peer rings, no prefix match"
)

test_session_close_self_graceful() {
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/close-self.log"
    : > "$log"

    # Inside a tmux session (TMUX set), no name: schedule a delayed kill of
    # the current session via run-shell so the caller can finish its output.
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX="fake,1,0" \
        TMUX_FAKE_SESSION_NAME="TMUX--demo" TMUX_FAKE_HAS_SESSION=1 \
        TMUX_FAKE_PANE_PID="__current__" \
        "$ROOT/cctrl" session close)"
    assert_contains "$out" "will close in 5s"
    assert_contains "$(cat "$log")" "run-shell -b sleep\\ 5\\;\\ tmux\\ kill-session\\ -t\\ =TMUX--demo"
}

test_session_close_stale_tmux_refuses_current() {
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/close-stale.log"
    : > "$log"

    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX="fake,1,0" \
        TMUX_FAKE_SESSION_NAME="TMUX--demo" TMUX_FAKE_HAS_SESSION=1 \
        TMUX_FAKE_PANE_PID="999999" \
        "$ROOT/cctrl" session close 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected stale tmux environment to refuse no-arg close"
    assert_contains "$out" "Could not verify that this process is inside a cctrl tmux session"
    assert_not_contains "$(cat "$log")" "kill-session"
}
