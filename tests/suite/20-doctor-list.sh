# shellcheck shell=bash

test_session_doctor_classifies_bridge() {
    # session doctor reads bridgeSessionId from the Claude session file to decide
    # live vs dead, and flags app/tmux name-prefix mismatches.
    local bin="$TMPDIR/doctorbin" sdir="$TMPDIR/claude-sessions" meta="$TMPDIR/doctorbin-meta"
    mkdir -p "$bin" "$sdir" "$meta"
    make_fake_tmux "$bin/tmux"

    # live + name-aligned
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--portal --remote-control --remote-control-session-name-prefix TMUX--ms--portal-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--portal","status":"idle","bridgeSessionId":"session_live123"}
JSON

    # Plan 071 phase 7: the classifier now reads session metadata too, so this
    # test needs its own metadata dir -- isolated from any earlier test's
    # real `cctrl start --name TMUX--ms--portal` launch (a provisional
    # launch-*.json record keyed by that same session name, found by name
    # scan regardless of which dir it landed in) -- or it would pick that up
    # instead of staying metadata-free like a pre-071 session.
    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"session": "TMUX--ms--portal"'
    assert_contains "$out" '"remote_control": "live"'
    assert_contains "$out" '"bridge": "session_live123"'
    assert_contains "$out" '"name_aligned": true'

    # dead (no bridgeSessionId) + name mismatch (old cwd-derived prefix)
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--portal --remote-control --remote-control-session-name-prefix TMUX--ms--unstructured-data-portal-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--portal","status":"idle"}
JSON
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"remote_control": "dead"'
    assert_contains "$out" '"name_aligned": false'
}

test_session_doctor_detects_collision() {
    # Two sessions reporting the same bridgeSessionId = a bridge collision from a
    # shared name prefix. Both read "live" individually; only cross-checking ids
    # reveals it.
    local bin="$TMPDIR/colbin" sdir="$TMPDIR/col-sessions" meta="$TMPDIR/colbin-meta"
    mkdir -p "$bin" "$sdir" "$meta"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --remote-control --remote-control-session-name-prefix TMUX--ms--homelab-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"status":"idle","bridgeSessionId":"session_shared"}
JSON
    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="TMUX--ms--homelab--3 TMUX--ms--homelab--5" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"remote_control": "collision"'
}

test_session_doctor_quarantines_orphan_codex_writer_lock() {
    # Codex can leave behind an empty thread-writer-lock for a thread id that has
    # no app DB row and no rollout JSONL. That lock makes the app think a task is
    # owned/open, but resume fails with "no rollout found". Doctor should report
    # and, under --fix --yes, quarantine only that orphan.
    local bin="$TMPDIR/orphanbin" codex_home="$TMPDIR/orphan-codex" backup="$TMPDIR/orphan-backup"
    mkdir -p "$bin" "$codex_home/thread-writer-locks" "$codex_home/sessions/2026/08/25" "$backup"
    make_fake_tmux "$bin/tmux"
    : > "$codex_home/thread-writer-locks/orphan-thread.lock"
    : > "$codex_home/thread-writer-locks/db-thread.lock"
    : > "$codex_home/thread-writer-locks/rollout-thread.lock"
    : > "$codex_home/sessions/2026/08/25/rollout-2026-08-25T10-00-00-rollout-thread.jsonl"
    python3 - "$codex_home/state_5.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT)")
con.execute("INSERT INTO threads (id, title) VALUES (?, ?)", ("db-thread", "Backed by DB"))
con.commit()
PY

    local out
    out="$(PATH="$bin:$PATH" CODEX_HOME="$codex_home" CCTRL_CODEX_LOCK_BACKUP_DIR="$backup" "$ROOT/cctrl" session doctor --json)"
    printf '%s\n' "$out" | jq -e '
      (map(select(.type == "codex_writer_lock" and .thread_id == "orphan-thread" and .status == "orphan" and .action == null)) | length) == 1
      and (map(select(.thread_id == "db-thread" or .thread_id == "rollout-thread")) | length) == 0
    ' >/dev/null || fail "expected doctor to report only the orphan Codex writer lock"
    [[ -e "$codex_home/thread-writer-locks/orphan-thread.lock" ]] || fail "report-only doctor must not move orphan lock"

    out="$(PATH="$bin:$PATH" CODEX_HOME="$codex_home" CCTRL_CODEX_LOCK_BACKUP_DIR="$backup" "$ROOT/cctrl" session doctor --fix --yes --json)"
    printf '%s\n' "$out" | jq -e '
      (map(select(.type == "codex_writer_lock" and .thread_id == "orphan-thread" and .action == "quarantined")) | length) == 1
    ' >/dev/null || fail "expected doctor --fix --yes to quarantine orphan Codex writer lock"
    [[ ! -e "$codex_home/thread-writer-locks/orphan-thread.lock" ]] || fail "orphan lock stayed in live lock dir"
    [[ -e "$backup/orphan-thread.lock" ]] || fail "orphan lock was not moved to backup"
    [[ -e "$codex_home/thread-writer-locks/db-thread.lock" ]] || fail "DB-backed lock must be kept"
    [[ -e "$codex_home/thread-writer-locks/rollout-thread.lock" ]] || fail "rollout-backed lock must be kept"

    echo "ok: session doctor quarantines only orphan Codex writer locks"
}

# --- plan 018: guided-relaunch realign of app/tmux name mismatches ---------
# Shared fabricator: a mismatched claude session whose tmux name is
# TMUX--ms--portal but whose app-name prefix is the old cwd-derived slug, with a
# plan-013 sessionId and metadata pointing at a real target dir so the guided
# relaunch can be built. The realign relaunch path is stubbed via
# CCTRL_DOCTOR_RELAUNCH_LOG so no real session is ever killed or launched.
_doctor_realign_fixture() {
    # args: bindir sessdir prefix status
    local bin="$1" sdir="$2" prefix="$3" status="$4"
    # Earlier launch tests intentionally reuse TMUX--ms--portal, and a realign
    # that really relaunches leaves a canonical record for sess_uuid_1. Give
    # every caller its own registry, so no such record shadows the legacy
    # metadata this fixture is explicitly exercising.
    export CCTRL_SESSION_METADATA_DIR="$TMPDIR/doctor-realign-metadata/${bin##*/}"
    mkdir -p "$bin" "$sdir" "$CCTRL_SESSION_METADATA_DIR" "$TMPDIR/rl-proj"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<SH
#!/usr/bin/env bash
if [[ "\$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--portal --remote-control --remote-control-session-name-prefix ${prefix}"
    exit 0
fi
exec /bin/ps "\$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<JSON
{"pid":4242,"name":"TMUX--ms--portal","status":"${status}","sessionId":"sess_uuid_1","bridgeSessionId":"session_live1"}
JSON
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json" <<JSON
{"target":"$TMPDIR/rl-proj","cwd":"$TMPDIR/rl-proj","purpose":"realign me"}
JSON
}

test_session_doctor_realign_reports_hint() {
    # Report-only (no --fix): a MISMATCH is flagged AND carries a copy-pasteable
    # relaunch hint with --resume <sessionId> and the corrected --name. Nothing
    # is mutated or relaunched.
    local bin="$TMPDIR/rl1bin" sdir="$TMPDIR/rl1-sessions"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"name_aligned": false'
    assert_contains "$out" '"realign_hint"'
    assert_contains "$out" '--resume sess_uuid_1'
    assert_contains "$out" '--name TMUX--ms--portal'
    # Report-only must never record an action.
    assert_contains "$out" '"action": null'
}

test_session_doctor_realign_fix_emits_relaunch() {
    # --fix --yes on a MISMATCH emits the correct guided-relaunch command
    # (carrying --resume <sessionId> and the corrected --name) and flips the
    # session to aligned. The relaunch is captured, not executed.
    local bin="$TMPDIR/rl2bin" sdir="$TMPDIR/rl2-sessions" relog="$TMPDIR/rl2-relaunch.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    : > "$relog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --fix --yes --json)"
    assert_contains "$out" '"action": "realigned'
    assert_contains "$out" '"name_aligned": true'

    local cmd
    cmd="$(cat "$relog")"
    assert_contains "$cmd" 'cctrl start -d'
    assert_contains "$cmd" '--resume sess_uuid_1'
    assert_contains "$cmd" '--name TMUX--ms--portal'
}

test_session_doctor_realign_skips_busy() {
    # A BUSY MISMATCH session is never relaunched mid-work.
    local bin="$TMPDIR/rl3bin" sdir="$TMPDIR/rl3-sessions" relog="$TMPDIR/rl3-relaunch.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "busy"
    : > "$relog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --fix --yes --json)"
    assert_contains "$out" '"action": "skipped-busy"'
    assert_contains "$out" '"name_aligned": false'
    [[ ! -s "$relog" ]] || fail "busy MISMATCH session must not emit a relaunch"
}

test_session_doctor_realign_idempotent() {
    # Second --fix on an already-aligned fleet: no relaunch, no action.
    local bin="$TMPDIR/rl4bin" sdir="$TMPDIR/rl4-sessions" relog="$TMPDIR/rl4-relaunch.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--portal-" "idle"
    : > "$relog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --fix --yes --json)"
    assert_contains "$out" '"name_aligned": true'
    assert_contains "$out" '"action": null'
    assert_contains "$out" '"realign_hint": null'
    [[ ! -s "$relog" ]] || fail "aligned fleet must not relaunch"
}

test_session_doctor_realign_real_relaunch() {
    # End-to-end (no capture seam): --fix --yes actually routes the realign
    # through the detached-launch path (plan 017 picker + fake tmux), so nothing
    # real is killed but the emitted tmux new-session carries the corrected name
    # and --resume. The target dir slug (host=ms, basename=portal) equals the
    # tmux name TMUX--ms--portal, so the relaunch reproduces that exact aligned
    # name with app-prefix TMUX--ms--portal-.
    local bin="$TMPDIR/rl5bin" sdir="$TMPDIR/rl5-sessions" log="$TMPDIR/rl5-tmux.log"
    local proj="$TMPDIR/portal"
    # Earlier launches create canonical records that take precedence over legacy
    # fixtures. Give this relaunch its own registry to avoid source-order leaks.
    local CCTRL_SESSION_METADATA_DIR="$TMPDIR/rl5-metadata"
    export CCTRL_SESSION_METADATA_DIR
    mkdir -p "$bin" "$sdir" "$CCTRL_SESSION_METADATA_DIR" "$proj"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--portal --remote-control --remote-control-session-name-prefix TMUX--ms--unstructured-data-portal-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--portal","status":"idle","sessionId":"sess_uuid_1","bridgeSessionId":"session_live1"}
JSON
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json" <<JSON
{"target":"$proj","cwd":"$proj","purpose":"realign me"}
JSON

    : > "$log"
    local out
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log" CCTRL_HOST_PREFIX=ms CCTRL_TMUX_CONTEXT=1 CCTRL_CLAUDE_SESSIONS_DIR="$sdir" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --fix --yes --json)"
    assert_contains "$out" '"action": "realigned'

    # The real detached-launch fired through the picker with the corrected name.
    local tmuxlog
    tmuxlog="$(cat "$log")"
    assert_contains "$tmuxlog" "new-session -d -s TMUX--ms--portal"
    assert_contains "$tmuxlog" "--name TMUX--ms--portal"
    assert_contains "$tmuxlog" "--resume sess_uuid_1"
    # It relaunches as claude (only claude carries the app-name prefix).
    assert_contains "$tmuxlog" "--agent claude"
}

test_session_doctor_realign_carries_profile_model_peer() {
    # Plan 071 phase 6: realign must not silently drop the old session's
    # profile/model/peer -- it reads them back via launch_flags_for instead of
    # hand-adding only the corrected --name/--resume. profile comes from the
    # metadata record's own field (preferred over argv); model and peer come
    # from the argv parse of launch_command (unchanged mechanism).
    local bin="$TMPDIR/rl6bin" sdir="$TMPDIR/rl6-sessions" relog="$TMPDIR/rl6-relaunch.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json" <<JSON
{"name":"TMUX--ms--portal","tmux_session":"TMUX--ms--portal","target":"$TMPDIR/rl-proj","cwd":"$TMPDIR/rl-proj","purpose":"realign me","profile":"work","launch_command":"cctrl start --foreground --model X --peer p"}
JSON
    : > "$relog"
    # own fixture profile: do not depend on the gitignored profiles/work.json
    mkdir -p "$TMPDIR/rl6-profiles"; printf '{}\n' > "$TMPDIR/rl6-profiles/work.json"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_PROFILES_DIR="$TMPDIR/rl6-profiles" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --fix --yes --json)"
    assert_contains "$out" '"action": "realigned'

    local cmd
    cmd="$(cat "$relog")"
    assert_contains "$cmd" '--profile work'
    assert_contains "$cmd" '--model X'
    assert_contains "$cmd" '--peer p'
    echo "ok: realign carries profile/model/peer forward"
}

test_session_doctor_realign_uses_the_running_conversations_record() {
    # Two records claim the session's name. The relaunch takes directory, purpose
    # and flags from the one of the conversation that runs in it, not from the
    # one the name leads to; without such a record it is skipped.
    local bin="$TMPDIR/rl7bin" sdir="$TMPDIR/rl7-sessions" relog="$TMPDIR/rl7-relaunch.log" out cmd own
    local s="TMUX--ms--portal" meta="$TMPDIR/rl7-metadata" host=0123456789abcdef0123456789abcdef
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    mkdir -p "$meta" "$TMPDIR/rl7-profiles" "$TMPDIR/rl7-state" "$TMPDIR/rl7-other"
    printf '%s\n' "$host" > "$TMPDIR/rl7-state/host-id"
    printf '{}\n' > "$TMPDIR/rl7-profiles/work.json"; printf '{}\n' > "$TMPDIR/rl7-profiles/home.json"
    _rl7_record() { # ID TARGET PROFILE MODEL MCP ROLE OBSERVED
        local file
        file="$meta/task-$(printf 'claude\0%s\0%s' "$host" "$1" | shasum -a 256 | cut -d' ' -f1).json"
        jq -n --arg id "$1" --arg h "$host" --arg s "$s" --arg t "$2" --arg p "$3" --arg m "$4" --arg mcp "$5" --arg r "$6" --arg at "$7" '
            {schema_version:2, provider:"claude", agent:"claude", provider_task_id:$id, conversation_id:$id, host_id:$h, origin:"cctrl",
             registered_by_cctrl:true, launched_by_cctrl:true, execution_runtime:"tmux", control_owner:"cctrl", lifecycle_state:"active",
             restore_strategy:"tmux", tmux_session:$s, name:$s, target:$t, cwd:$t, purpose:("purpose of " + $id), profile:$p, mcp_mode:$mcp, role:$r,
             launch_command:("cctrl start --foreground --model " + $m), created_at:$at, last_observed_at:$at, lineage:{}, ownership_evidence:[]}' > "$file"
        printf '%s' "$file"
    }
    own="$(_rl7_record sess_uuid_1 "$TMPDIR/rl-proj" home MINE minimal worker 2026-01-01T00:00:00Z)"
    _rl7_record sess_uuid_2 "$TMPDIR/rl7-other" work OTHER none orchestrator 2026-02-01T00:00:00Z >/dev/null
    _rl7_doctor() {
        : > "$relog"
        PATH="$bin:$PATH" CCTRL_HOST_ID_FILE="$TMPDIR/rl7-state/host-id" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_PROFILES_DIR="$TMPDIR/rl7-profiles" \
            CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="$s" TMUX_FAKE_PANE_PID=4242 \
            "$ROOT/cctrl" session doctor --fix --yes --json
    }
    out="$(_rl7_doctor)"
    assert_contains "$out" '"action": "realigned'
    cmd="$(cat "$relog")"
    assert_contains "$cmd" "-d $TMPDIR/rl-proj "
    assert_contains "$cmd" '--resume sess_uuid_1'
    assert_contains "$cmd" 'sess_uuid_1 --purpose'
    assert_contains "$cmd" '--profile home'
    assert_contains "$cmd" '--model MINE'
    assert_contains "$cmd" '--mcp minimal'
    assert_contains "$cmd" '--role worker'
    assert_not_contains "$cmd" OTHER
    mv "$own" "$TMPDIR/rl7-own.json"
    out="$(_rl7_doctor)"
    assert_contains "$out" 'skipped-no-target'
    [[ ! -s "$relog" ]] || { echo "FAIL: realigned with another conversation's record: $(cat "$relog")" >&2; exit 1; }
    echo "ok: realign uses the record of the running conversation, or skips"
}

# A session whose profile cannot be used again must not be relaunched without
# it: that could mean another permission mode, or another account.
_rlp_setup() { # args: tag. Two mismatched sessions: RLP_BAD (first) and RLP_OK, which uses a good profile.
    unset TMUX TMUX_PANE
    _rf_setup "$1" '{}'
    RLP_D="$TMPDIR/rlp-$1"; RLP_BAD="TMUX--ms--$1-bad"; RLP_OK="TMUX--ms--$1-ok"
    mkdir -p "$RLP_D/bin" "$RLP_D/sessions" "$RLP_D/meta" "$RLP_D/profiles" "$RLP_D/$1-bad" "$RLP_D/$1-ok"
    ln -s "$ROOT/lib" "$RF_COPY/lib"
    mv "$TMPDIR/tmux" "$RLP_D/bin/tmux-one"
    cat > "$RLP_D/bin/tmux" <<SH
#!/usr/bin/env bash
[[ "\$*" != *"=$RLP_OK:"* ]] || export TMUX_FAKE_PANE_PID=4343
exec "$RLP_D/bin/tmux-one" "\$@"
SH
    cat > "$RLP_D/bin/ps" <<'SH'
#!/usr/bin/env bash
[[ "$*" != *4242* && "$*" != *4343* ]] || { echo "claude --remote-control --remote-control-session-name-prefix TMUX--ms--old-"; exit 0; }
exec /bin/ps "$@"
SH
    chmod +x "$RLP_D/bin/tmux" "$RLP_D/bin/ps"
    printf '{"pid":4242,"status":"idle","sessionId":"sess_bad","bridgeSessionId":"bridge_bad"}\n' > "$RLP_D/sessions/4242.json"
    printf '{"pid":4343,"status":"idle","sessionId":"sess_ok","bridgeSessionId":"bridge_ok"}\n' > "$RLP_D/sessions/4343.json"
    printf '{"agents":{"claude":{"args":["--permission-mode","plan"]}}}\n' | tee "$RLP_D/profiles/good.json" > "$RLP_D/profiles/planp.json"
    _rlp_record "$RLP_OK" '{"profile":"good"}'
    _rlp_record "$RLP_BAD" '{"profile":"planp","profile_source":"explicit"}'
}
_rlp_record() { # args: session extra-fields
    jq -n --arg s "$1" --arg t "$RLP_D/${1#TMUX--ms--}" --argjson x "$2" \
        '{name:$s, tmux_session:$s, target:$t, cwd:$t, purpose:("label " + $s), launch_command:"cctrl start --foreground"} + $x' > "$RLP_D/meta/$1.json"
}
_rlp_doctor() { # args: doctor flags -> RLP_OUT, RLP_ERR, RLP_RC; RLP_SEAM=1 only logs the relaunch
    printf '$1:%s\n$2:%s\n' "$RLP_BAD" "$RLP_OK" > "$RLP_D/state"
    : > "$RF_LOG"; : > "$RLP_D/relaunch"; RLP_RC=0
    RLP_OUT="$(PATH="$RLP_D/bin:$PATH" TMUX_LOG="$RF_LOG" TMUX_FAKE_STATE="$RLP_D/state" TMUX_FAKE_PANE_PID=4242 CCTRL_HOST_PREFIX=ms \
        CCTRL_PROFILES_DIR="$RLP_D/profiles" CCTRL_CLAUDE_SESSIONS_DIR="$RLP_D/sessions" CCTRL_SESSION_METADATA_DIR="$RLP_D/meta" \
        CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never CCTRL_DOCTOR_RELAUNCH_LOG="${RLP_SEAM:+$RLP_D/relaunch}" \
        "$RF_COPY/cctrl" session doctor "$@" 2>"$RLP_D/err" </dev/null)" || RLP_RC=$?
    RLP_ERR="$(cat "$RLP_D/err")"
}
_rlp_row() { jq -r --arg s "$1" ".[] | select(.session == \$s) | $2" <<< "$RLP_OUT"; }
_rlp_refused() { # args: case action text... : only RLP_BAD is refused, and the reason is said
    local what="$1" action="$2" t; shift 2
    RLP_SEAM=1 _rlp_doctor --fix --yes --json
    [[ "$(grep -c -- "--name $RLP_BAD" "$RLP_D/relaunch" || true)" == 0 ]] || fail "$what: relaunched without its profile: $(cat "$RLP_D/relaunch")"
    [[ "$(_rlp_row "$RLP_BAD" .action)" == "$action" ]] || fail "$what: action $(_rlp_row "$RLP_BAD" .action), want $action"
    [[ "$(_rlp_row "$RLP_OK" .action)" == realigned* ]] || fail "$what: the other session was not realigned: $RLP_OUT"
    [[ "$RLP_RC" == 1 ]] || fail "$what: exit $RLP_RC, want 1"
    for t in "$RLP_BAD" "$@" "Next:"; do assert_contains "$RLP_ERR" "$t"; done
}

test_realign_refuses_a_session_whose_profile_is_gone() {
    # End to end, without the capture seam: nothing is closed or written for it.
    _rlp_setup rlpgone
    rm -f "$RLP_D/profiles/planp.json"
    local sum line
    sum="$(cksum < "$RLP_D/meta/$RLP_BAD.json")"
    _rlp_doctor --fix --yes
    grep -qxF "\$1:$RLP_BAD" "$RLP_D/state" || fail "the session was stopped: $(grep '^SHELL_CMD=' "$RF_LOG")"
    while IFS= read -r line; do
        [[ "$line" != *"$RLP_BAD"* || ! "$line" =~ (kill-session|new-session|set-option|rename|send-keys|respawn) ]] || fail "a tmux command changed it: $line"
    done < "$RF_LOG"
    [[ "$(cksum < "$RLP_D/meta/$RLP_BAD.json")" == "$sum" ]] || fail "its record changed: $(cat "$RLP_D/meta/$RLP_BAD.json")"
    [[ "$(grep -lr sess_bad "$RLP_D/meta" | wc -l | tr -d ' ')" == 0 ]] || fail "a new record was written for it"
    line="$(grep '^SHELL_CMD=' "$RF_LOG")"
    assert_contains "$line" "--name $RLP_OK"
    assert_contains "$line" "--profile good"
    [[ "$RLP_RC" == 1 ]] || fail "exit $RLP_RC, want 1"
    assert_contains "$RLP_ERR" "Profile 'planp' not found"
    assert_contains "$RLP_ERR" "$RLP_BAD"
    assert_contains "$RLP_ERR" "Next:"
    assert_contains "$RLP_OUT" "skipped-profile-not-found"
    assert_contains "$RLP_OUT" "1 realigned, 1 skipped"
    assert_contains "$RLP_OUT" "1 not realigned (profile)"
    # The read-only audit says so too, offers no relaunch command and stays exit 0.
    _rlp_doctor --json
    [[ "$RLP_RC" == 0 && "$(_rlp_row "$RLP_BAD" '[.action, .realign_hint] | tostring')" == '[null,null]' ]] || fail "audit: rc $RLP_RC $(_rlp_row "$RLP_BAD" .)"
    assert_contains "$(_rlp_row "$RLP_BAD" .realign_blocked)" "Profile 'planp' not found"
    [[ "$(_rlp_row "$RLP_OK" .realign_blocked)" == null ]] || fail "audit: $(_rlp_row "$RLP_OK" .)"
    # A direct caller gets the same answer, before the kill.
    line="$(PATH="$RLP_D/bin:$PATH" TMUX_LOG="$RF_LOG" TMUX_FAKE_STATE="$RLP_D/state" TMUX_FAKE_PANE_PID=4242 CCTRL_HOST_PREFIX=ms CCTRL_NO_MAIN=1 \
        CCTRL_PROFILES_DIR="$RLP_D/profiles" CCTRL_CLAUDE_SESSIONS_DIR="$RLP_D/sessions" CCTRL_SESSION_METADATA_DIR="$RLP_D/meta" \
        "$BASH" -c 'source "$0"; rc=0; _session_realign "$1" "$2" sess_bad "" || rc=$?; echo "rc=$rc"' "$RF_COPY/cctrl" "$RLP_BAD" "$RLP_D/rlpgone-bad" 2>&1 </dev/null)"
    assert_contains "$line" "rc=64"
    grep -qxF "\$1:$RLP_BAD" "$RLP_D/state" || fail "_session_realign stopped it: $line"
    echo "ok: realign leaves a session alone when its profile is gone, and still realigns the others"
}

test_realign_refuses_an_unusable_profile_file() {
    _rlp_setup rlpbad
    local pf="$RLP_D/profiles/planp.json" out
    # Every way a file can be broken, and files that must stay usable.
    out="$(CCTRL_NO_MAIN=1 "$BASH" -c 'source "$0"; n=0
        while IFS= read -r line; do
            want="${line%% *}"; text="${line#* }"; [[ "$text" != EMPTY ]] || text=""; printf "%s" "$text" > "$1"; got=good
            _profile_file_problem "$1" >/dev/null || got=bad
            [[ "$got" == "$want" ]] || echo "WRONG ($got): $line"
            n=$((n+1))
        done; echo "checked $n"' "$RF_COPY/cctrl" "$RLP_D/one.json" 2>&1 <<'CASES'
bad {"agents":
bad EMPTY
bad []
bad {} {}
bad {"agents":[]}
bad {"agents":{"claude":"x"}}
bad {"agents":{"claude":{"args":"--permission-mode plan"}}}
bad {"agents":{"claude":{"env":[]}}}
bad {"agents":{"claude":{"model":["x"]}}}
bad {"env":"x"}
good {}
good {"model":"m","env":{"A":"1","B":true}}
good {"agents":{"codex":{"model":"m"}}}
good {"agents":{"claude":{"args":["--permission-mode","plan"],"model":null,"mcp":"none"}},"defaultAgent":null}
CASES
)"
    [[ "$out" == "checked 14" ]] || fail "profile file check: $out"
    printf '{"agents":' > "$pf"
    _rlp_refused "a truncated file" skipped-profile-invalid "Profile 'planp'" "$pf"
    printf '{"agents":{"claude":{"args":["--permission-mode"]}}}' > "$pf"
    _rlp_refused "an argument without its value" skipped-profile-invalid "--permission-mode needs a value"
    printf '{"agents":{"claude":{"mcp":"lots"}}}' > "$pf"
    _rlp_refused "an unknown MCP mode" skipped-profile-invalid "unknown MCP mode"
    # With a recorded MCP mode the launcher itself would not read the file first.
    _rlp_record "$RLP_BAD" '{"profile":"planp","mcp_mode":"none"}'
    printf 'not json' > "$pf"
    _rlp_refused "a broken file next to --mcp" skipped-profile-invalid "Profile 'planp'"
    if [[ "$(id -u)" != 0 ]]; then
        chmod 000 "$pf"
        _rlp_refused "an unreadable file" skipped-profile-invalid "cannot be read"
        chmod 600 "$pf"
    fi
    echo "ok: realign refuses a profile file that cannot be read or is not valid"
}

test_realign_checks_profiles_from_shortcuts() {
    _rlp_setup rlpsc
    local sc="$RF_COPY/data/shortcuts.json" dir="$RLP_D/rlpsc-bad"
    # Recorded at launch from a shortcut that has another profile by now.
    jq -n --arg d "$dir" '{sc:{dir:$d, profile:"good"}}' > "$sc"
    _rlp_record "$RLP_BAD" '{"target":"@sc","profile":"gone","profile_source":"shortcut"}'
    _rlp_refused "recorded from a shortcut" skipped-profile-not-found "Profile 'gone' not found"
    # Nothing recorded: the relaunch would take the shortcut's, by name or by folder.
    jq -n --arg d "$dir" '{sc:{dir:$d, profile:"gone"}}' > "$sc"
    _rlp_record "$RLP_BAD" '{"target":"@sc"}'
    _rlp_refused "taken from @sc" skipped-profile-not-found "Profile 'gone' (shortcut @sc) not found"
    _rlp_record "$RLP_BAD" '{}'
    _rlp_refused "taken from the folder's shortcut" skipped-profile-not-found "Profile 'gone' (shortcut @sc) not found"
    printf 'not json' > "$RLP_D/profiles/gone.json"
    _rlp_refused "a broken shortcut profile" skipped-profile-invalid "Profile 'gone' (shortcut @sc)"
    _rlp_record "$RLP_BAD" '{"target":"@nosuch"}'
    _rlp_refused "a shortcut that is gone" skipped-shortcut-not-found "Shortcut @nosuch not found"
    echo "ok: realign checks the profile a shortcut gives"
}

test_realign_without_a_profile_is_unchanged() {
    _rlp_setup rlpnone
    local x line
    for x in '{}' '{"profile":null}' '{"profile":"planp"}'; do
        _rlp_record "$RLP_BAD" "$x"
        RLP_SEAM=1 _rlp_doctor --fix --yes --json
        line="$(grep -- "--name $RLP_BAD" "$RLP_D/relaunch" || true)"
        [[ "$RLP_RC" == 0 && "$(_rlp_row "$RLP_BAD" .action)" == realigned* ]] || fail "$x: rc $RLP_RC $(_rlp_row "$RLP_BAD" .) $RLP_ERR"
        if [[ "$x" == *planp* ]]; then assert_contains "$line" "--profile planp"; else assert_not_contains "$line" "--profile"; fi
    done
    # A configured default that does not exist is only a warning at launch.
    printf '{"defaultProfile":"gone"}\n' > "$RF_COPY/data/config.json"
    _rlp_record "$RLP_BAD" '{}'
    RLP_SEAM=1 _rlp_doctor --fix --yes --json
    [[ "$RLP_RC" == 0 && "$(_rlp_row "$RLP_BAD" .action)" == realigned* ]] || fail "missing default: rc $RLP_RC $RLP_ERR"
    echo "ok: realign of a session without a profile is unchanged"
}

test_realign_replays_a_recorded_profile_none() {
    # Left out, the relaunch would take the shortcut's, the folder's or the
    # default profile: possibly another account. A restore passes it too.
    _rlp_setup rlpnone2
    local dir="$RLP_D/rlpnone2-bad" line cfg sc target x none='{"launch_command":"cctrl start --foreground --profile none"}'
    while IFS='|' read -r target sc cfg x; do
        printf '%s\n' "${sc//@D@/$dir}" > "$RF_COPY/data/shortcuts.json"
        printf '%s\n' "$cfg" > "$RF_COPY/data/config.json"
        _rlp_record "$RLP_BAD" "$(jq -c --arg t "${target:-$dir}" '. + {target:$t}' <<< "${x:-$none}")"
        RLP_SEAM=1 _rlp_doctor --fix --yes --json
        line="$(grep -- "--name $RLP_BAD" "$RLP_D/relaunch" || true)"
        [[ "$RLP_RC" == 0 && "$(_rlp_row "$RLP_BAD" .action)" == realigned* ]] || fail "$sc $cfg $x: rc $RLP_RC $(_rlp_row "$RLP_BAD" .) $RLP_ERR"
        assert_contains "$line" "--profile none"
    done <<'CASES'
@sc|{"sc":{"dir":"@D@","profile":"good"}}|{}|
@sc|{"sc":{"dir":"@D@","profile":"gone"}}|{}|
|{"sc":{"dir":"@D@","profile":"good"}}|{}|{"profile":"none"}
|{}|{"defaultProfile":"good"}|
CASES
    # For real: the new session has no profile, although the folder gives one.
    printf '{"sc":{"dir":"%s","profile":"good"}}\n' "$dir" > "$RF_COPY/data/shortcuts.json"
    _rlp_record "$RLP_BAD" "$none"
    _rlp_doctor --fix --yes
    line="$(grep '^SHELL_CMD=' "$RF_LOG" | grep -- "--name $RLP_BAD" || true)"
    [[ "$RLP_RC" == 0 && -n "$line" ]] || fail "not relaunched: rc $RLP_RC $RLP_OUT $RLP_ERR"
    assert_not_contains "$line" "--profile good"
    echo "ok: realign keeps a recorded --profile none"
}

_rlp_untouched() { # args: what. RLP_BAD still runs, with the same record
    grep -qxF "\$1:$RLP_BAD" "$RLP_D/state" || fail "$1: the session was closed: $RLP_ERR"
    [[ "$(grep '^SHELL_CMD=' "$RF_LOG" || true)" != *"$RLP_BAD"* ]] || fail "$1: it was relaunched"
}

test_realign_checks_the_relaunch_before_closing() {
    _rlp_setup rlppre
    local sc="$RF_COPY/data/shortcuts.json" dir="$RLP_D/rlppre-bad" peers="$RLP_D/data" what rec json want
    # The folder is gone: end to end, nothing is closed.
    rm -rf "$dir"
    _rlp_doctor --fix --yes
    _rlp_untouched "folder gone"
    [[ "$RLP_RC" == 1 ]] || fail "folder gone: exit $RLP_RC"
    assert_contains "$RLP_OUT" "1 realigned, 1 skipped"
    assert_contains "$RLP_OUT" "1 not realigned (folder)"
    _rlp_refused "folder gone" skipped-folder-not-found "$dir"
    # The read-only audit says so and stays exit 0.
    _rlp_doctor --json
    [[ "$RLP_RC" == 0 && "$(_rlp_row "$RLP_BAD" .realign_hint)" == null ]] || fail "audit: rc $RLP_RC $(_rlp_row "$RLP_BAD" .)"
    assert_contains "$(_rlp_row "$RLP_BAD" .realign_blocked)" "$dir"
    printf '{"sc":{"dir":"%s"}}\n' "$dir" > "$sc"
    _rlp_record "$RLP_BAD" '{"target":"@sc"}'
    _rlp_refused "folder of the shortcut gone" skipped-folder-not-found "$dir"
    mkdir -p "$dir"
    # What the launch itself refuses: the shortcut's fields, with no profile.
    while IFS='|' read -r what rec json want; do
        printf '%s\n' "${json//@D@/$dir}" > "$sc"
        _rlp_record "$RLP_BAD" "$rec"
        _rlp_refused "$what" skipped-launch-refused "$want"
    done <<'CASES'
invalid mcp|{"target":"@sc"}|{"sc":{"dir":"@D@","mcp":"lots"}}|unknown MCP mode 'lots' from shortcut @sc
mcp is no string|{"target":"@sc","launch_command":"cctrl start --foreground --profile none"}|{"sc":{"dir":"@D@","mcp":["none"]}}|unknown MCP mode
invalid role|{"target":"@sc"}|{"sc":{"dir":"@D@","role":"boss"}}|boss
CASES
    printf '{}\n' > "$sc"
    # A peer name held by this session is free after the close; another's is not.
    mkdir -p "$peers"
    _rlp_record "$RLP_BAD" '{"launch_command":"cctrl start --foreground --peer mate"}'
    printf '{"mate":{"name":"mate","session":"%s"}}\n' "$RLP_OK" > "$peers/peers.json"
    CCTRL_DATA_DIR="$peers" _rlp_refused "peer of another session" skipped-launch-refused "Peer 'mate' already has a live tmux session"
    printf '{"mate":{"name":"mate","session":"%s"}}\n' "$RLP_BAD" > "$peers/peers.json"
    RLP_SEAM=1 CCTRL_DATA_DIR="$peers" _rlp_doctor --fix --yes --json
    [[ "$RLP_RC" == 0 && "$(_rlp_row "$RLP_BAD" .action)" == realigned* ]] || fail "own peer name: $(_rlp_row "$RLP_BAD" .) $RLP_ERR"
    # The launch refuses under memory pressure: that is known before the close.
    _rlp_record "$RLP_BAD" '{}'
    CCTRL_FAKE_MEM_FREE_PCT=5 _rlp_doctor --fix --yes
    _rlp_untouched "memory pressure"
    [[ "$RLP_RC" == 1 && "$RLP_OUT" == *skipped-memory-pressure* && "$RLP_ERR" == *CCTRL_FORCE=1* ]] || fail "memory pressure: rc $RLP_RC $RLP_OUT $RLP_ERR"
    CCTRL_FAKE_MEM_FREE_PCT=5 _rlp_doctor --json
    [[ "$(_rlp_row "$RLP_BAD" .realign_blocked)" == null ]] || fail "the audit blocks on memory: $(_rlp_row "$RLP_BAD" .)"
    CCTRL_FORCE=1 CCTRL_FAKE_MEM_FREE_PCT=5 _rlp_doctor --fix --yes
    [[ "$RLP_RC" == 0 && "$RLP_OUT" == *"2 realigned"* ]] || fail "CCTRL_FORCE=1: rc $RLP_RC $RLP_OUT $RLP_ERR"
    echo "ok: realign checks what it can of the relaunch before it closes the session"
}

test_realign_reports_a_relaunch_that_fails() {
    _rlp_setup rlpfail
    local back json
    back="cctrl start -d $RLP_D/rlpfail-bad --agent claude --name $RLP_BAD --resume sess_bad"
    for json in "" --json; do
        # shellcheck disable=SC2086
        TMUX_FAKE_FAIL_NEW_SESSION="$RLP_BAD" _rlp_doctor --fix --yes $json
        grep -qxF "\$1:$RLP_BAD" "$RLP_D/state" && fail "fixture: the session was not closed"
        [[ "$RLP_RC" == 1 ]] || fail "a failed relaunch: exit $RLP_RC: $RLP_OUT"
        assert_contains "$RLP_ERR" "$RLP_BAD was closed, but its relaunch failed"
        assert_contains "$RLP_ERR" "$back"
        assert_contains "$RLP_ERR" "--profile planp"
        assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "--name $RLP_OK"
    done
    [[ "$(_rlp_row "$RLP_BAD" .action)" == realign-failed && "$(_rlp_row "$RLP_OK" .action)" == realigned* ]] || fail "json rows: $RLP_OUT"
    assert_contains "$(_rlp_row "$RLP_BAD" .realign_hint)" "$back"
    # The human summary counts it.
    TMUX_FAKE_FAIL_NEW_SESSION="$RLP_BAD" _rlp_doctor --fix --yes
    assert_contains "$RLP_OUT" "1 closed and not relaunched"
    echo "ok: a relaunch that fails after the close exits 1 and gives the command that brings the session back"
}

test_realign_keeps_each_relaunch_env_to_itself() {
    # session doctor --fix realigns several sessions in one process. A --peer
    # relaunch exports its profile's env in the launching process; that must
    # end with the realign, or a later relaunch that starts the tmux server
    # hands the earlier profile's values to the server.
    local seen="$TMPDIR/rlscope-seen" out
    : > "$seen"
    out="$(CCTRL_NO_MAIN=1 RLSCOPE_SEEN="$seen" "$BASH" -c '
        source "$0"
        unset CCTRL_TEST_REALIGN_LEAK CCTRL_DOCTOR_RELAUNCH_LOG
        _tmux_refuse_placeholder() { return 0; }
        _tmux_refuse_ambiguous() { return 0; }
        _session_realign_blocked() { return 0; }
        _launch_resource_guardrail() { return 0; }
        _session_realign_cmd() { echo "cctrl start -d x"; }
        _session_realign_flags() { :; }
        tmux() { :; }
        _launch_detached() {
            printf "%s leak=%s\n" "$5" "${CCTRL_TEST_REALIGN_LEAK:-unset}" >> "$RLSCOPE_SEEN"
            export CCTRL_TEST_REALIGN_LEAK=from-$5
        }
        _session_realign one /tmp/x sid1 "" || exit 1
        _session_realign two /tmp/x sid2 "" || exit 1
        printf "after leak=%s replay=%s\n" "${CCTRL_TEST_REALIGN_LEAK:-unset}" "${_CCTRL_REPLAY:-unset}"
    ' "$ROOT/cctrl" 2>&1)" || fail "realign: $out"
    assert_contains "$(cat "$seen")" "one leak=unset"
    assert_contains "$(cat "$seen")" "two leak=unset"
    assert_contains "$out" "after leak=unset replay=unset"
    echo "ok: each realign's relaunch env ends with that realign"
}

# --- plan 021: opt-in autoheal of DEAD remote-control bridges ---------------
# All autoheal tests stub the repair path (CCTRL_AUTOHEAL_REPAIR_LOG captures
# whether a repair fired, instead of injecting real keystrokes) and stub
# launchctl + the LaunchAgents dir (CCTRL_LAUNCH_AGENTS_DIR), so no real bridge,
# keystroke, or system agent is ever touched.
_autoheal_fixture() {
    # args: bindir sessdir status  -> a DEAD-bridge claude session (argv carries
    # --remote-control but the session file has no bridgeSessionId), named
    # TMUX--ms--portal and backed by pane pid 4242. Also drops a launchctl stub.
    local bin="$1" sdir="$2" status="$3"
    mkdir -p "$bin" "$sdir"
    make_fake_tmux "$bin/tmux"
    # Plan 071 phase 7: the bridge classifier now reads session metadata, so
    # give every autoheal test its own empty metadata dir -- isolated from
    # any earlier test's real `cctrl start --name TMUX--ms--portal` launch
    # (a provisional launch-*.json record found by session-name scan
    # regardless of which dir it landed in) -- or this fixture's session
    # would stop looking metadata-free like a pre-071 session.
    export CCTRL_SESSION_METADATA_DIR="$sdir/.autoheal-meta"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--portal --remote-control --remote-control-session-name-prefix TMUX--ms--portal-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<JSON
{"pid":4242,"name":"TMUX--ms--portal","status":"${status}"}
JSON
    cat > "$bin/launchctl" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    chmod +x "$bin/launchctl"
}

test_session_autoheal_dry_run_selects_dead_and_no_repair() {
    # --dry-run selects the dead bridge (reports would-heal) but fires NO repair
    # and writes NO heal log: it acts on nothing.
    local bin="$TMPDIR/ah-dry-bin" sdir="$TMPDIR/ah-dry-sessions"
    local rlog="$TMPDIR/ah-dry-repair.log" hlog="$TMPDIR/ah-dry-heal.log"
    _autoheal_fixture "$bin" "$sdir" "idle"
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE='⏺ Done. Ready for next task.' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --dry-run --json)"
    assert_contains "$out" '"session": "TMUX--ms--portal"'
    assert_contains "$out" '"remote_control": "dead"'
    assert_contains "$out" '"action": "would-heal"'
    # No repair fired and no heal log written — dry-run acts on none.
    [[ -s "$rlog" ]] && fail "dry-run must NOT fire a repair (repair log non-empty)"
    [[ -e "$hlog" ]] && fail "dry-run must NOT write the heal log"
    echo "ok: autoheal --dry-run selects dead bridge, fires no repair"
}

test_session_autoheal_skips_unsent_draft() {
    # SAFETY GATE: a dead bridge whose input line holds an unsent draft is
    # SKIPPED (never repaired) — /rc begins with C-u, which would erase the draft.
    local bin="$TMPDIR/ah-draft-bin" sdir="$TMPDIR/ah-draft-sessions"
    local rlog="$TMPDIR/ah-draft-repair.log" hlog="$TMPDIR/ah-draft-heal.log"
    _autoheal_fixture "$bin" "$sdir" "idle"
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE='> explain the autoheal plan in detail' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"action": "skipped"'
    assert_contains "$out" '"reason": "unsent-draft"'
    # The repair must NOT have fired, and the skip is logged.
    [[ -s "$rlog" ]] && fail "unsent-draft session must NOT be repaired (repair log non-empty)"
    assert_contains "$(cat "$hlog")" "skipped TMUX--ms--portal (unsent-draft)"
    echo "ok: autoheal skips (never repairs) a dead bridge with an unsent draft"
}

test_session_autoheal_skips_busy() {
    # A busy dead-bridge session is skipped — never inject into a working agent.
    local bin="$TMPDIR/ah-busy-bin" sdir="$TMPDIR/ah-busy-sessions"
    local rlog="$TMPDIR/ah-busy-repair.log" hlog="$TMPDIR/ah-busy-heal.log"
    _autoheal_fixture "$bin" "$sdir" "busy"
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE='⏺ working...' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"reason": "busy"'
    [[ -s "$rlog" ]] && fail "busy session must NOT be repaired"
    echo "ok: autoheal skips a busy dead bridge"
}

test_session_autoheal_skips_copy_mode() {
    # A dead-bridge session in copy-mode is skipped — keystrokes are swallowed.
    local bin="$TMPDIR/ah-copy-bin" sdir="$TMPDIR/ah-copy-sessions"
    local rlog="$TMPDIR/ah-copy-repair.log" hlog="$TMPDIR/ah-copy-heal.log"
    _autoheal_fixture "$bin" "$sdir" "idle"
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_PANE_IN_MODE=1 TMUX_FAKE_CAPTURE_PANE='⏺ Done.' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"reason": "copy-mode"'
    [[ -s "$rlog" ]] && fail "copy-mode session must NOT be repaired"
    echo "ok: autoheal skips a copy-mode dead bridge"
}

test_session_autoheal_heals_clean_dead_bridge() {
    # A dead bridge that passes every gate (idle, not copy-mode, empty input) is
    # healed via the (stubbed) repair path, and the action is logged.
    local bin="$TMPDIR/ah-heal-bin" sdir="$TMPDIR/ah-heal-sessions"
    local rlog="$TMPDIR/ah-heal-repair.log" hlog="$TMPDIR/ah-heal-heal.log"
    _autoheal_fixture "$bin" "$sdir" "idle"
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE='⏺ Done. Ready for next task.' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"action": "healed"'
    # The repair fired (session name captured in the stub log) and was logged.
    assert_contains "$(cat "$rlog")" "TMUX--ms--portal"
    assert_contains "$(cat "$hlog")" "healed TMUX--ms--portal"
    echo "ok: autoheal repairs a clean dead bridge and logs it"
}

test_session_autoheal_ignores_live_bridge() {
    # Only DEAD bridges are touched: a live bridge is never selected or repaired
    # (idempotency — re-running over healthy sessions is a no-op).
    local bin="$TMPDIR/ah-live-bin" sdir="$TMPDIR/ah-live-sessions"
    local rlog="$TMPDIR/ah-live-repair.log" hlog="$TMPDIR/ah-live-heal.log"
    _autoheal_fixture "$bin" "$sdir" "idle"
    # Promote to a live bridge.
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--portal","status":"idle","bridgeSessionId":"session_live999"}
JSON
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE='⏺ Done.' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    # No dead bridges -> empty selection, no repair.
    [[ "$out" == "[]" ]] || fail "live bridge must not be selected (got: $out)"
    [[ -s "$rlog" ]] && fail "live bridge must NOT be repaired"
    echo "ok: autoheal never touches a live bridge"
}

test_session_bridge_state_na_backend() {
    # Plan 071 phase 7: a session whose profile uses a non-subscription
    # backend is classified "na" -- the bridge can't authenticate there -- the
    # same way across ls, doctor, and autoheal. One fixture, three
    # assertions, per the plan's test list. Never /rc-repaired.
    local bin="$TMPDIR/na-bin" sdir="$TMPDIR/na-sessions" meta="$TMPDIR/na-meta"
    local rlog="$TMPDIR/na-repair.log" hlog="$TMPDIR/na-heal.log"
    mkdir -p "$bin" "$sdir" "$meta"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--bedrock --remote-control --remote-control-session-name-prefix TMUX--ms--bedrock-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--bedrock","status":"idle"}
JSON
    cat > "$meta/TMUX--ms--bedrock.json" <<'JSON'
{"name":"TMUX--ms--bedrock","agent":"claude","profile":"work","auth_backend":"bedrock","cctrl_managed":true}
JSON
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="TMUX--ms--bedrock" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"remote_control": "na"'

    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="TMUX--ms--bedrock" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"remote_control": "na"'

    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="TMUX--ms--bedrock" TMUX_FAKE_PANE_PID=4242 \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    [[ "$out" == "[]" ]] || fail "na session must not be selected for autoheal (got: $out)"
    [[ -s "$rlog" ]] && fail "na session must NOT have /rc injected"
    echo "ok: na backend classified consistently across ls, doctor, autoheal; never /rc-repaired"
}

test_session_bridge_state_subscription_dead_still_heals() {
    # Regression: a post-071 session (metadata carries a `profile` field) on
    # the default subscription backend is still a plain live/dead bridge, and
    # a dead one is still autoheal-repairable -- having a `profile` field at
    # all must not reclassify it as na/na-inferred/unknown.
    local bin="$TMPDIR/subdead-bin" sdir="$TMPDIR/subdead-sessions" meta="$TMPDIR/subdead-meta"
    local rlog="$TMPDIR/subdead-repair.log" hlog="$TMPDIR/subdead-heal.log"
    mkdir -p "$bin" "$sdir" "$meta"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude --name TMUX--ms--subdead --remote-control --remote-control-session-name-prefix TMUX--ms--subdead-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--subdead","status":"idle"}
JSON
    cat > "$meta/TMUX--ms--subdead.json" <<'JSON'
{"name":"TMUX--ms--subdead","agent":"claude","profile":"personal","auth_backend":"subscription","cctrl_managed":true}
JSON
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="TMUX--ms--subdead" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE='⏺ Done.' \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"action": "healed"'
    assert_contains "$(cat "$rlog")" "TMUX--ms--subdead"
    echo "ok: a post-071 subscription-backend dead bridge still heals normally"
}

test_session_bridge_state_pre_change_inferred_and_unknown() {
    # Pre-071 sessions carry no `profile` metadata field at all. With no
    # bridge, the classifier infers backend from the claude pid's own env via
    # `ps eww` (grep -q only -- the content itself is never stored/printed,
    # R2): a provider var present -> na-inferred; ps unreadable -> unknown.
    # Neither is ever /rc-repaired.
    local bin="$TMPDIR/inf-bin" sdir="$TMPDIR/inf-sessions"
    local rlog="$TMPDIR/inf-repair.log" hlog="$TMPDIR/inf-heal.log"
    mkdir -p "$bin" "$sdir"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    if [[ "$*" == *eww* ]]; then
        echo "claude --name TMUX--ms--legacy --remote-control --remote-control-session-name-prefix TMUX--ms--legacy- CLAUDE_CODE_USE_BEDROCK=1"
    else
        echo "claude --name TMUX--ms--legacy --remote-control --remote-control-session-name-prefix TMUX--ms--legacy-"
    fi
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--legacy","status":"idle"}
JSON
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--legacy" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"remote_control": "na-inferred"'
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--legacy" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"remote_control": "na-inferred"'
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--legacy" TMUX_FAKE_PANE_PID=4242 \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    [[ "$out" == "[]" ]] || fail "na-inferred session must not be autohealed (got: $out)"
    [[ -s "$rlog" ]] && fail "na-inferred session must NOT have /rc injected"

    # ps unreadable for the env probe (but cmd-sniffing still works) -> unknown.
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    if [[ "$*" == *eww* ]]; then
        exit 1
    fi
    echo "claude --name TMUX--ms--legacy --remote-control --remote-control-session-name-prefix TMUX--ms--legacy-"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--legacy" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"remote_control": "unknown"'
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--legacy" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json)"
    assert_contains "$out" '"remote_control": "unknown"'
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--legacy" TMUX_FAKE_PANE_PID=4242 \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    [[ "$out" == "[]" ]] || fail "unknown session must not be autohealed (got: $out)"
    [[ -s "$rlog" ]] && fail "unknown session must NOT have /rc injected"
    echo "ok: pre-change sessions classify na-inferred/unknown from env inference, never repaired"
}

test_session_bridge_state_never_prints_ps_env() {
    # R2: the pre-change inference reads the claude pid's env via `ps eww`
    # but must never surface that content. Plant a fixture secret in the fake
    # ps output and prove it never reaches ls, doctor (text + json), or
    # autoheal output.
    local bin="$TMPDIR/leak-bin" sdir="$TMPDIR/leak-sessions"
    local rlog="$TMPDIR/leak-repair.log" hlog="$TMPDIR/leak-heal.log"
    local secret="FIXTURE_SECRET_sk-test-do-not-leak-9f2a"
    mkdir -p "$bin" "$sdir"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<SH
#!/usr/bin/env bash
if [[ "\$*" == *4242* ]]; then
    if [[ "\$*" == *eww* ]]; then
        echo "claude --name TMUX--ms--leak --remote-control --remote-control-session-name-prefix TMUX--ms--leak- CLAUDE_CODE_USE_BEDROCK=1 ANTHROPIC_API_KEY=${secret}"
    else
        echo "claude --name TMUX--ms--leak --remote-control --remote-control-session-name-prefix TMUX--ms--leak-"
    fi
    exit 0
fi
exec /bin/ps "\$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/4242.json" <<'JSON'
{"pid":4242,"name":"TMUX--ms--leak","status":"idle"}
JSON
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--leak" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session ls 2>&1)"
    assert_not_contains "$out" "$secret"
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--leak" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session ls --json 2>&1)"
    assert_not_contains "$out" "$secret"
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--leak" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor 2>&1)"
    assert_not_contains "$out" "$secret"
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--leak" TMUX_FAKE_PANE_PID=4242 "$ROOT/cctrl" session doctor --json 2>&1)"
    assert_not_contains "$out" "$secret"
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--leak" TMUX_FAKE_PANE_PID=4242 \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json 2>&1)"
    assert_not_contains "$out" "$secret"
    echo "ok: planted ps env secret never surfaces in ls, doctor, or autoheal output"
}

test_session_autoheal_install_uninstall_plist() {
    # install writes a launchd plist to the (test-overridable) LaunchAgents dir;
    # uninstall removes it. launchctl is stubbed, so no real agent is loaded.
    local bin="$TMPDIR/ah-inst-bin" pdir="$TMPDIR/ah-launch-agents"
    local hlog="$TMPDIR/ah-inst-heal.log"
    local plist="$pdir/com.cctrl.session-autoheal.plist"
    mkdir -p "$bin"
    cat > "$bin/launchctl" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    chmod +x "$bin/launchctl"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_LAUNCH_AGENTS_DIR="$pdir" CCTRL_AUTOHEAL_LOG="$hlog" \
        "$ROOT/cctrl" session autoheal install --interval 600)"
    [[ -f "$plist" ]] || fail "install must write the plist to $plist"
    local plist_body
    plist_body="$(cat "$plist")"
    assert_contains "$plist_body" "<string>session</string>"
    assert_contains "$plist_body" "<string>autoheal</string>"
    assert_contains "$plist_body" "<integer>600</integer>"
    assert_contains "$plist_body" "com.cctrl.session-autoheal"

    out="$(PATH="$bin:$PATH" CCTRL_LAUNCH_AGENTS_DIR="$pdir" CCTRL_AUTOHEAL_LOG="$hlog" \
        "$ROOT/cctrl" session autoheal uninstall)"
    [[ -e "$plist" ]] && fail "uninstall must remove the plist"
    assert_contains "$out" "Uninstalled autoheal timer"
    echo "ok: autoheal install writes plist to test dir; uninstall removes it"
}

test_session_list_profile_column_mixed() {
    # Plan 071 phase 8: PROFILE column + --json fields, across a bedrock
    # profile, a plain subscription profile, a genuinely pre-071 record
    # (metadata exists but was never given a `profile` key at all -- the
    # real has("profile")==false path, not just "no metadata file"), and an
    # explicit --profile none no-overlay record (has("profile")==true,
    # value null). The first two must render "?" and "none" respectively --
    # the whole point of the has("profile") distinction.
    local bin="$TMPDIR/profcol-bin" meta="$TMPDIR/profcol-meta"
    mkdir -p "$bin" "$meta"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *4242* ]]; then
    echo "claude"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$meta/TMUX--ms--work.json" <<'JSON'
{"name":"TMUX--ms--work","agent":"claude","profile":"work","profile_source":"explicit","auth_backend":"bedrock","cctrl_managed":true}
JSON
    cat > "$meta/TMUX--ms--personal.json" <<'JSON'
{"name":"TMUX--ms--personal","agent":"claude","profile":"personal","profile_source":"default","auth_backend":"subscription","cctrl_managed":true}
JSON
    # Metadata exists (this is a real, managed cctrl record) but was written
    # before phase 6 ever added the `profile` key -- no "profile" field at
    # all, not even null.
    cat > "$meta/TMUX--ms--legacy.json" <<'JSON'
{"name":"TMUX--ms--legacy","agent":"claude","cctrl_managed":true,"purpose":"pre-071 session"}
JSON
    cat > "$meta/TMUX--ms--none.json" <<'JSON'
{"name":"TMUX--ms--none","agent":"claude","profile":null,"profile_source":"explicit","auth_backend":"subscription","cctrl_managed":true}
JSON

    local sessions="TMUX--ms--work TMUX--ms--personal TMUX--ms--legacy TMUX--ms--none"
    local out
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="$sessions" TMUX_FAKE_PANE_PID=4242 \
        "$ROOT/cctrl" session ls)"
    echo "$out" | grep "TMUX--ms--work" | grep -q "work·bedrock" || fail "work row must show 'work·bedrock' in its own PROFILE column: $out"
    echo "$out" | grep "TMUX--ms--personal" | grep -q "·subscription" && fail "subscription (the default backend) must never get a ·backend suffix: $out"
    # " ? " / " none " (surrounded by the format's own separator+padding
    # spaces) targets the PROFILE column specifically -- a bare '?' or
    # 'none' substring would also match inside the KIND column's model
    # placeholder ("claude (?)") or elsewhere.
    echo "$out" | grep "TMUX--ms--legacy" | grep -q ' ? ' || fail "pre-071 row (no profile key at all) must show '?' in the PROFILE column: $out"
    echo "$out" | grep "TMUX--ms--none" | grep -q ' none ' || fail "explicit --profile none row must show 'none' in the PROFILE column: $out"

    local jout
    jout="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="$sessions" TMUX_FAKE_PANE_PID=4242 \
        "$ROOT/cctrl" session ls --json)"
    printf '%s\n' "$jout" | jq -e '
        (map(select(.name=="TMUX--ms--work"))[0] | .profile=="work" and .profile_source=="explicit" and .auth_backend=="bedrock")
        and (map(select(.name=="TMUX--ms--personal"))[0] | .profile=="personal" and .profile_source=="default" and .auth_backend=="subscription")
        and (map(select(.name=="TMUX--ms--legacy"))[0] | .profile==null and .profile_source==null and .auth_backend==null)
        and (map(select(.name=="TMUX--ms--none"))[0] | .profile==null and .profile_source=="explicit" and .auth_backend=="subscription")
    ' >/dev/null || fail "profile/profile_source/auth_backend --json fields wrong: $jout"
    echo "ok: session ls PROFILE column and --json fields handle bedrock/subscription/pre-071/explicit-none"
}

test_statusline_bridge_label_and_rate_limit_gate() {
    # Plan 071 phase 8: the visible label comes from CCTRL_SESSION_PROFILE
    # (never the configured default or the legacy single-machine
    # .active-profile file), shown as a "[profile·backend]" prefix only when
    # the auth backend isn't the subscription default. The rate-limit file
    # write stays gated on `rate_limits` being present in the hook input --
    # proven here by never giving that key, so this test cannot touch the
    # live, shared data/rate-limits.json.
    local payload rl_file rl_before rl_after out
    payload='{"model":{"display_name":"Opus"},"cwd":"/tmp/demo","context_window":{"total_input_tokens":500}}'
    rl_file="$ROOT/data/rate-limits.json"
    rl_before=""
    [[ -f "$rl_file" ]] && rl_before="$(cat "$rl_file")"

    out="$("$ROOT/hooks/statusline.sh" <<< "$payload")"
    assert_contains "$out" "Opus | demo | 500"
    assert_not_contains "$out" "["

    out="$(CCTRL_SESSION_AUTH_BACKEND=bedrock CCTRL_SESSION_PROFILE=work "$ROOT/hooks/statusline.sh" <<< "$payload")"
    assert_contains "$out" "[work·bedrock] Opus | demo | 500"

    out="$(CCTRL_SESSION_AUTH_BACKEND=bedrock "$ROOT/hooks/statusline.sh" <<< "$payload")"
    assert_contains "$out" "[unknown·bedrock] Opus | demo | 500"

    out="$(CCTRL_SESSION_AUTH_BACKEND=subscription CCTRL_SESSION_PROFILE=personal "$ROOT/hooks/statusline.sh" <<< "$payload")"
    assert_contains "$out" "Opus | demo | 500"
    assert_not_contains "$out" "["

    rl_after=""
    [[ -f "$rl_file" ]] && rl_after="$(cat "$rl_file")"
    [[ "$rl_before" == "$rl_after" ]] || fail "rate-limits.json changed even though the fixture input carried no rate_limits key"
    echo "ok: statusline bridge-label prefix (bedrock, unset-profile, subscription-no-prefix); rate-limit write still gated"
}

test_session_log_concurrency_regression() {
    # Plan 071 phase 8 REGRESSION: the old implementation rglobbed every
    # ~/.claude/projects/*.jsonl touched in the last 120s, so a concurrent
    # second session's usage could bleed into the wrong profile's log. It now
    # processes only the transcript the Stop hook's own stdin names.
    local root="$TMPDIR/seslog-root" projdir="$TMPDIR/seslog-proj"
    mkdir -p "$root/hooks" "$projdir"
    cp "$ROOT/hooks/session-log.py" "$root/hooks/session-log.py"
    local t_a="$projdir/a.jsonl" t_b="$projdir/b.jsonl"
    cat > "$t_a" <<'JSONL'
{"sessionId":"sess-a","message":{"role":"assistant","model":"claude-opus-4-8","usage":{"input_tokens":111,"output_tokens":22}}}
JSONL
    cat > "$t_b" <<'JSONL'
{"sessionId":"sess-b","message":{"role":"assistant","model":"claude-opus-4-8","usage":{"input_tokens":999,"output_tokens":88}}}
JSONL
    touch "$t_a" "$t_b"

    local hook_in spend
    hook_in="$(jq -nc --arg tp "$t_a" '{transcript_path:$tp, session_id:"sess-a"}')"
    spend="$root/costs/spending.jsonl"

    printf '%s' "$hook_in" | CCTRL_SESSION_PROFILE=work CCTRL_SESSION_AUTH_BACKEND=bedrock \
        python3 "$root/hooks/session-log.py"
    [[ -f "$spend" ]] || fail "expected $spend to be written"
    local body
    body="$(cat "$spend")"
    assert_contains "$body" '"session_id": "sess-a"'
    assert_contains "$body" '"input_tokens": 111'
    assert_contains "$body" '"profile": "work"'
    assert_contains "$body" '"auth_backend": "bedrock"'
    assert_not_contains "$body" "sess-b"
    assert_not_contains "$body" "999"
    echo "ok: session-log.py logs only the transcript the hook stdin names, with env profile/auth_backend"
}

test_hooks_run_stop_tees_stdin_to_notify_and_session_log() {
    # Plan 071 phase 8: notify.sh and session-log.py each used to read stdin
    # independently; the first one to run (notify.sh) drained the pipe, so
    # session-log.py (now that it also reads stdin) got nothing. `hooks run
    # stop` must capture stdin once and hand the same bytes to both.
    local scratch="$TMPDIR/stop-tee"
    mkdir -p "$scratch/hooks"
    cp "$ROOT/cctrl" "$scratch/cctrl"
    chmod +x "$scratch/cctrl"
    cat > "$scratch/hooks/notify.sh" <<SH
#!/usr/bin/env bash
cat > "$scratch/notify.in"
SH
    chmod +x "$scratch/hooks/notify.sh"
    cat > "$scratch/hooks/session-log.py" <<PY
import sys
with open("$scratch/sessionlog.in", "w") as f:
    f.write(sys.stdin.read())
PY

    local payload
    payload='{"transcript_path":"/tmp/x","session_id":"abc"}'
    printf '%s' "$payload" | "$scratch/cctrl" hooks run stop
    [[ "$(cat "$scratch/notify.in" 2>/dev/null)" == "$payload" ]] || fail "notify.sh did not receive the full stop stdin"
    [[ "$(cat "$scratch/sessionlog.in" 2>/dev/null)" == "$payload" ]] || fail "session-log.py did not receive the full stop stdin"
    echo "ok: hooks run stop tees one stdin capture to both notify.sh and session-log.py"
}

test_notify_sounds_removed() {
    # 2026-11-10: the notify sounds are gone from cctrl itself. notify.sh must
    # contain no afplay/say call and must invoke neither (stubs on PATH log
    # their invocations). `hooks sounds` stays as a harmless no-op.
    local t="$TMPDIR/notify-nosound" out rc s
    mkdir -p "$t/stub" "$t/proj"
    if grep -v '^[[:space:]]*#' "$ROOT/hooks/notify.sh" | grep -E '(^|[^[:alnum:]_.-])(afplay|say)([[:space:]]|$)|osascript|NSSound' >/dev/null; then
        fail "hooks/notify.sh still contains a sound call"
    fi
    for s in afplay say osascript; do
        printf '#!/bin/sh\necho "%s $*" >> "%s/sounds.log"\n' "$s" "$t" > "$t/stub/$s"
        chmod +x "$t/stub/$s"
    done
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"Ship it?"}]}}' > "$t/ask.jsonl"
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"All finished."}]}}' > "$t/done.jsonl"
    local ev payload
    for ev in "stop|{\"transcript_path\":\"$t/done.jsonl\"}" "stop|{\"transcript_path\":\"$t/ask.jsonl\"}" \
              'notification|{"type":"permission_prompt"}'; do
        payload="${ev#*|}"
        rc=0
        printf '%s' "$payload" | env PATH="$t/stub:$PATH" CLAUDE_PROJECT_DIR="$t/proj" CCTRL_NOTIFY_SOUNDS=on \
            "$ROOT/hooks/notify.sh" "${ev%%|*}" >"$t/out" 2>&1 || rc=$?
        [[ "$rc" -eq 0 ]] || fail "notify.sh ${ev%%|*} exited $rc"
        [[ ! -s "$t/out" ]] || fail "notify.sh produced output: $(cat "$t/out")"
    done
    sleep 0.2
    [[ ! -e "$t/sounds.log" ]] || fail "notify.sh invoked a sound command: $(cat "$t/sounds.log")"
    # `hooks sounds` is a no-op that never writes the user config.
    for s in "" on off status; do
        rc=0
        out="$(env PATH="$t/stub:$PATH" CCTRL_USER_CONFIG="$t/user.json" "$ROOT/cctrl" hooks sounds $s 2>&1)" || rc=$?
        [[ "$rc" -eq 0 ]] || fail "hooks sounds $s exited $rc: $out"
        assert_contains "$out" "removed from cctrl"
    done
    [[ ! -e "$t/user.json" ]] || fail "hooks sounds wrote the user config"
    echo "ok: notify sounds removed (no afplay/say in notify.sh, none invoked, hooks sounds is a no-op)"
}

test_session_list_codex_default_model() {
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"review stale session cleanup","created_at":"2026-06-11T10:00:00Z"}
JSON

    local out
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"name": "demo"'
    assert_contains "$out" '"agent": "codex"'
    assert_contains "$out" '"model": "?"'
    assert_contains "$out" '"purpose": "review stale session cleanup"'
    assert_contains "$out" '"created_at": "2026-06-11T10:00:00Z"'
}

test_session_list_agent_not_mislabelled_by_prompt() {
    # Regression (plan 031): a Claude session whose seed prompt mentions "codex"
    # or a ~/.codex path must still classify as claude. The old whole-argv
    # substring test tagged it codex, which then selected the Codex
    # modal-detection regex at delivery and pasted into an open Claude modal.
    # Detection now keys on argv[0]'s basename, not the trailing prompt text.
    local bin="$TMPDIR/agbin"
    mkdir -p "$bin"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *7777* ]]; then
    echo "claude --model claude-opus-4-8[1m] -m DEFECT 2 AGENT MISLABELED AS codex see ~/.codex/config.toml"
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    local out
    out="$(PATH="$bin:$PATH" TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_PANE_PID=7777 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"agent": "claude"'
    assert_not_contains "$out" '"agent": "codex"'
    assert_contains "$out" '"model": "opus-4-8"'
    echo "ok: claude session with 'codex' in its prompt is not mislabelled codex"
}

test_session_list_agent_prefers_recorded_metadata() {
    # Plan 031: when session metadata records the agent (written at spawn from
    # the explicit --agent flag), the display prefers it over the pane sniff.
    local bin="$TMPDIR/agmetabin"
    mkdir -p "$bin"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *8888* ]]; then echo "claude --model claude-opus-4-8[1m]"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--metademo.json" <<'JSON'
{"name":"TMUX--metademo","agent":"claude","created_at":"2026-07-20T10:00:00Z","cctrl_managed":true}
JSON
    local out
    out="$(PATH="$bin:$PATH" TMUX_FAKE_SESSIONS="TMUX--metademo" TMUX_FAKE_PANE_PID=8888 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"agent": "claude"'
    echo "ok: session ls prefers the agent recorded in metadata"
}

test_session_list_malformed_metadata_uses_unknown_defaults() {
    # A malformed record must not make an otherwise-live tmux session vanish
    # from JSON output or feed empty strings to jq --argjson.
    local bin="$TMPDIR/agbadmetabin" meta="$TMPDIR/agbadmeta"
    mkdir -p "$bin" "$meta"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    printf 'not json {{{\n' > "$meta/TMUX--badmeta.json"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" \
        TMUX_FAKE_SESSIONS="TMUX--badmeta" TMUX_FAKE_PANE_PID=8888 \
        "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"name": "TMUX--badmeta"'
    assert_contains "$out" '"execution_runtime": "unknown"'
    assert_contains "$out" '"control_owner": "unknown"'
    echo "ok: session ls preserves live sessions when metadata is malformed"
}

test_session_list_last_active_from_updated_at() {
    # A claude session whose per-pid file carries sessionId + updatedAt reports
    # both session_id and last_active (ISO-8601 derived from updatedAt epoch-ms).
    local bin="$TMPDIR/labin" sdir="$TMPDIR/la-sessions" pdir="$TMPDIR/la-projects"
    mkdir -p "$bin" "$sdir" "$pdir"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *5555* ]]; then echo "claude --remote-control"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/5555.json" <<'JSON'
{"pid":5555,"sessionId":"abc-123-uuid","updatedAt":1700000000000,"bridgeSessionId":"session_live"}
JSON

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--demo" TMUX_FAKE_PANE_PID=5555 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"session_id": "abc-123-uuid"'
    assert_contains "$out" '"last_active": "2023-11-14T22:13:20Z"'
    echo "ok: session ls --json exposes session_id + last_active"
}

test_session_list_last_active_from_transcript_mtime() {
    # No updatedAt in the per-pid file: last_active falls back to the transcript
    # file's mtime (resolved by globbing the sessionId across project dirs).
    local bin="$TMPDIR/mtbin" sdir="$TMPDIR/mt-sessions" pdir="$TMPDIR/mt-projects"
    mkdir -p "$bin" "$sdir" "$pdir/some-proj"
    make_fake_tmux "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *6666* ]]; then echo "claude"; exit 0; fi
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/6666.json" <<'JSON'
{"pid":6666,"sessionId":"mtime-uuid-999"}
JSON
    local tfile="$pdir/some-proj/mtime-uuid-999.jsonl"
    : > "$tfile"
    touch -t 202306301200.00 "$tfile"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--mt" TMUX_FAKE_PANE_PID=6666 "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"session_id": "mtime-uuid-999"'
    assert_contains "$out" 'mtime-uuid-999.jsonl'
    # updatedAt absent, but mtime fallback resolves -> last_active is not null.
    assert_not_contains "$out" '"last_active": null'
}

test_session_list_unresolvable_session() {
    # A session with no per-pid Claude file still lists, with null session_id /
    # last_active, and never errors.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$TMPDIR/empty-sessions" \
        CCTRL_CLAUDE_PROJECTS_DIR="$TMPDIR/empty-projects" \
        TMUX_FAKE_SESSIONS="TMUX--unresolved" "$ROOT/cctrl" session ls --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "session ls must not error on an unresolvable session"
    assert_contains "$out" '"name": "TMUX--unresolved"'
    assert_contains "$out" '"session_id": null'
    assert_contains "$out" '"last_active": null'
}

test_session_list_sorts_by_last_active() {
    # Rows sort most-recently-active first; unknown last_active sorts last.
    local bin="$TMPDIR/sortbin" sdir="$TMPDIR/sort-sessions" pdir="$TMPDIR/sort-projects"
    mkdir -p "$bin" "$sdir" "$pdir"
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
        case "$target" in
            TMUX--recent) echo 7001;;
            TMUX--older) echo 7002;;
            *) echo 79999;;
        esac
        exit 0;;
    display-message) echo 0; exit 0;;
    show-option) echo 1; exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
    *7001*|*7002*) echo "claude"; exit 0;;
    *79999*) echo "-zsh"; exit 0;;
esac
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/7001.json" <<'JSON'
{"pid":7001,"sessionId":"recent-uuid","updatedAt":1751000000000}
JSON
    cat > "$sdir/7002.json" <<'JSON'
{"pid":7002,"sessionId":"older-uuid","updatedAt":1700000000000}
JSON

    local out order
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="TMUX--older TMUX--noresolve TMUX--recent" "$ROOT/cctrl" session ls --json)"
    order="$(printf '%s' "$out" | jq -r '.[].name' | tr '\n' ',')"
    [[ "$order" == "TMUX--recent,TMUX--older,TMUX--noresolve," ]] \
        || fail "expected sort order recent,older,noresolve; got: $order"
}

test_session_list_base_state() {
    # Base STATE column derives from the per-pid `status` field:
    # busy→working, idle→idle, shell→shell, unresolvable→'-'. The attached/
    # detached fact is retained separately (attached boolean in --json).
    local bin="$TMPDIR/statebin" sdir="$TMPDIR/state-sessions" pdir="$TMPDIR/state-projects"
    mkdir -p "$bin" "$sdir" "$pdir"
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
        case "$target" in
            TMUX--busy)  echo 8001;;
            TMUX--idle)  echo 8002;;
            TMUX--shell) echo 8003;;
            *) echo 89999;;
        esac
        exit 0;;
    display-message) echo 0; exit 0;;
    show-option) echo 1; exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
    *8001*|*8002*|*8003*) echo "claude"; exit 0;;
    *89999*) echo "-zsh"; exit 0;;
esac
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/8001.json" <<'JSON'
{"pid":8001,"sessionId":"busy-uuid","status":"busy"}
JSON
    cat > "$sdir/8002.json" <<'JSON'
{"pid":8002,"sessionId":"idle-uuid","status":"idle"}
JSON
    cat > "$sdir/8003.json" <<'JSON'
{"pid":8003,"sessionId":"shell-uuid","status":"shell"}
JSON

    local sessions="TMUX--busy TMUX--idle TMUX--shell TMUX--noresolve"
    local out human
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls --json)"
    # Per-pid status maps to the base state in --json.
    assert_contains "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--busy")  | .state')" "working"
    assert_contains "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--idle")  | .state')" "idle"
    assert_contains "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--shell") | .state')" "shell"
    # Unresolvable session renders '-' and never errors.
    [[ "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--noresolve") | .state')" == "-" ]] \
        || fail "expected unresolvable session state to be '-'"
    # attached boolean retained alongside the new base state field.
    assert_contains "$out" '"attached": false'

    # Human output carries the base state column (e.g. 'working').
    human="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls)"
    assert_contains "$human" "working"
    echo "ok: session ls exposes base state (working/idle/shell/-)"
}

test_session_list_recap() {
    # --recap (opt-in) surfaces a one-line recap per session, sourced from the
    # transcript's compact-summary entry (isCompactSummary). Sessions with no
    # transcript / no summary render null under --recap and never error.
    # Without --recap the recap key is absent (output byte-for-byte unchanged).
    local bin="$TMPDIR/recapbin" sdir="$TMPDIR/recap-sessions" pdir="$TMPDIR/recap-projects"
    mkdir -p "$bin" "$sdir" "$pdir/some-proj"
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
        case "$target" in
            TMUX--recap)   echo 9101;;
            TMUX--norecap) echo 9102;;
            *) echo 91999;;
        esac
        exit 0;;
    display-message) echo 0; exit 0;;
    show-option) echo 1; exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"
    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
    *9101*|*9102*) echo "claude"; exit 0;;
esac
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"
    cat > "$sdir/9101.json" <<'JSON'
{"pid":9101,"sessionId":"recap-uuid"}
JSON
    cat > "$sdir/9102.json" <<'JSON'
{"pid":9102,"sessionId":"norecap-uuid"}
JSON

    # Transcript for the recap session: an assistant preamble, the dedicated
    # compact-summary entry, then a later assistant line. The recap must come
    # from the summary entry — never the last assistant text line.
    local tfile="$pdir/some-proj/recap-uuid.jsonl"
    local content='This session is being continued from a previous conversation that ran out of context.
Summary:
1. Primary Request and Intent: Build the widget dashboard for acceptance.'
    {
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"Let me check that first."}]}}'
        jq -cn --arg c "$content" '{type:"user",isCompactSummary:true,message:{role:"user",content:$c}}'
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"On it now."}]}}'
    } > "$tfile"
    # The norecap session's sessionId resolves no transcript at all.

    local sessions="TMUX--recap TMUX--norecap"
    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls --recap --json)"
    # (a) recap extracted from the compact-summary entry (not the last line).
    [[ "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--recap") | .recap')" \
        == "1. Primary Request and Intent: Build the widget dashboard for acceptance." ]] \
        || fail "expected recap from compact-summary; got: $(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--recap") | .recap')"
    assert_not_contains "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--recap") | .recap')" "On it now"
    # (b) transcript-less session yields recap null, no error.
    [[ "$(printf '%s' "$out" | jq -r '.[] | select(.name=="TMUX--norecap") | .recap')" == "null" ]] \
        || fail "expected null recap for transcript-less session"

    # (c) Without --recap the recap key is absent (default output unchanged).
    local out_default
    out_default="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls --json)"
    [[ "$(printf '%s' "$out_default" | jq '[.[] | has("recap")] | any')" == "false" ]] \
        || fail "default session ls --json must not include a recap key"

    # Human --recap output carries the recap text.
    local human
    human="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls --recap)"
    assert_contains "$human" "Primary Request and Intent"
    echo "ok: session ls --recap surfaces compact-summary recap; null/absent otherwise"
}

test_session_list_rich_state() {
    # Rich STATE (plan 016) layers detectors onto the base state (plan 014) in a
    # documented precedence: blocked-dialog > unsent-draft > waiting-input >
    # idle-done > base. Every detector is fail-safe: an ambiguous/unavailable
    # signal falls back to the base state, never a guess. The fake tmux returns
    # REALISTIC captured-pane fixtures (a permission dialog; an unsent input
    # line) and per-target #{pane_in_mode}, so the fragile pane signatures are
    # exercised against real-shaped output rather than empty stubs.
    local bin="$TMPDIR/richbin" sdir="$TMPDIR/rich-sessions" pdir="$TMPDIR/rich-projects"
    mkdir -p "$bin" "$sdir" "$pdir/some-proj"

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
        case "$target" in
            TMUX--waiting)  echo 9201;;
            TMUX--done)     echo 9202;;
            TMUX--bareidle) echo 9203;;
            TMUX--ambig)    echo 9204;;
            TMUX--dialog)   echo 9205;;
            TMUX--draft)    echo 9206;;
            TMUX--copymode) echo 9207;;
            *) echo 92999;;
        esac
        exit 0;;
    display-message) echo 0; exit 0;;
    display)
        # #{pane_in_mode}: only the copy-mode session reports 1.
        if [[ "$*" == *pane_in_mode* ]]; then
            [[ "$target" == "TMUX--copymode" ]] && echo 1 || echo 0
        else
            echo 0
        fi
        exit 0;;
    capture-pane)
        # Realistic captured-pane fixtures per target. Others render empty.
        case "$target" in
            TMUX--dialog)
                cat <<'PANE'
● I'll remove the old build artifacts now.

╭──────────────────────────────────────────────────╮
│ Do you want to proceed?                          │
│ ❯ 1. Yes                                         │
│   2. No, and tell Claude what to do differently  │
╰──────────────────────────────────────────────────╯
PANE
                ;;
            TMUX--draft)
                cat <<'PANE'
● All done — the refactor is complete.

╭──────────────────────────────────────────────────╮
│ > wait, use the other approach instead           │
╰──────────────────────────────────────────────────╯
  ? for shortcuts
PANE
                ;;
            TMUX--copymode)
                # Same draft-shaped line, but this pane is in copy-mode, so the
                # detector must skip it and fall back to base (idle).
                cat <<'PANE'
╭──────────────────────────────────────────────────╮
│ > half-typed reply that should be ignored        │
╰──────────────────────────────────────────────────╯
PANE
                ;;
        esac
        exit 0;;
    show-option) echo 1; exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"

    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
    *9201*|*9202*|*9203*|*9204*|*9205*|*9206*|*9207*) echo "claude"; exit 0;;
esac
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"

    # Per-pid session files (status drives the base state).
    cat > "$sdir/9201.json" <<'JSON'
{"pid":9201,"sessionId":"waiting-uuid","status":"idle"}
JSON
    cat > "$sdir/9202.json" <<'JSON'
{"pid":9202,"sessionId":"done-uuid","status":"idle"}
JSON
    cat > "$sdir/9203.json" <<'JSON'
{"pid":9203,"sessionId":"bareidle-uuid","status":"idle"}
JSON
    cat > "$sdir/9204.json" <<'JSON'
{"pid":9204,"sessionId":"ambig-uuid","status":"idle"}
JSON
    # The dialog session is busy: proves blocked-dialog overrides a confident
    # non-idle base (a live modal blocks regardless of the status field).
    cat > "$sdir/9205.json" <<'JSON'
{"pid":9205,"sessionId":"dialog-uuid","status":"busy"}
JSON
    cat > "$sdir/9206.json" <<'JSON'
{"pid":9206,"sessionId":"draft-uuid","status":"idle"}
JSON
    cat > "$sdir/9207.json" <<'JSON'
{"pid":9207,"sessionId":"copymode-uuid","status":"idle"}
JSON

    # Transcript tails. waiting: last turn is an assistant question (awaiting a
    # user answer). done: last turn is a finished assistant message. ambig: last
    # turn is a user message (tool_result) — indeterminate → must fall back.
    {
        jq -cn '{type:"user",message:{role:"user",content:"run the migration"}}'
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"The migration touches production data. Do you want me to run it now?"}]}}'
    } > "$pdir/some-proj/waiting-uuid.jsonl"
    {
        jq -cn '{type:"user",message:{role:"user",content:"run the migration"}}'
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"Done. The migration applied cleanly and all checks passed."}]}}'
    } > "$pdir/some-proj/done-uuid.jsonl"
    {
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"Let me inspect the schema."}]}}'
        jq -cn '{type:"user",message:{role:"user",content:[{type:"tool_result",content:"3 tables"}]}}'
    } > "$pdir/some-proj/ambig-uuid.jsonl"
    # bareidle/dialog/draft/copymode sessions resolve no transcript.

    local sessions="TMUX--waiting TMUX--done TMUX--bareidle TMUX--ambig TMUX--dialog TMUX--draft TMUX--copymode"
    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls --json)"
    st() { printf '%s' "$out" | jq -r --arg n "$1" '.[] | select(.name==$n) | .state'; }

    # (a) transcript: last turn = assistant question → waiting-input.
    [[ "$(st TMUX--waiting)" == "waiting-input" ]] \
        || fail "expected waiting-input; got: $(st TMUX--waiting)"
    # idle-done: idle base + finished assistant turn (distinct from bare idle).
    [[ "$(st TMUX--done)" == "idle-done" ]] \
        || fail "expected idle-done; got: $(st TMUX--done)"
    # bare idle: idle base, no transcript signal → stays idle.
    [[ "$(st TMUX--bareidle)" == "idle" ]] \
        || fail "expected bare idle; got: $(st TMUX--bareidle)"
    # (b) ambiguous transcript (last turn = user) → falls back to base (idle),
    # never a misclassification.
    [[ "$(st TMUX--ambig)" == "idle" ]] \
        || fail "expected ambiguous fixture to fall back to base idle; got: $(st TMUX--ambig)"
    # pane: known dialog signature → blocked-dialog (overrides busy base).
    [[ "$(st TMUX--dialog)" == "blocked-dialog" ]] \
        || fail "expected blocked-dialog; got: $(st TMUX--dialog)"
    # pane: non-empty input line → unsent-draft.
    [[ "$(st TMUX--draft)" == "unsent-draft" ]] \
        || fail "expected unsent-draft; got: $(st TMUX--draft)"
    # copy-mode guard: pane in copy-mode is not inspected → falls back to idle.
    [[ "$(st TMUX--copymode)" == "idle" ]] \
        || fail "expected copy-mode session to fall back to idle; got: $(st TMUX--copymode)"

    # Precedence: with the blocked-dialog detector disabled, the dialog pane no
    # longer overrides — proving detectors are individually disableable and the
    # column degrades gracefully to the base state.
    local out2
    out2="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        CCTRL_STATE_DETECT_BLOCKED_DIALOG=0 TMUX_FAKE_SESSIONS="TMUX--dialog" \
        "$ROOT/cctrl" session ls --json)"
    [[ "$(printf '%s' "$out2" | jq -r '.[0].state')" == "working" ]] \
        || fail "expected disabled blocked-dialog detector to fall back to base working"

    # Human output carries the refined STATE value.
    local human
    human="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
        TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" session ls)"
    assert_contains "$human" "blocked-dialog"
    assert_contains "$human" "waiting-input"
    echo "ok: session ls STATE surfaces rich states with fail-safe fallback to base"
}
