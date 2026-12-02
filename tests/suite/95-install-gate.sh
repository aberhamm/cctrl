# shellcheck shell=bash

test_suite_lock_hardening() {
    local d="$TMPDIR/sh" lib="$ROOT/lib/suite-gate.sh" rc out pid i
    rm -rf "$d"; mkdir -p "$d"
    # 1. A state dir where the lock cannot be created fails fast, loudly.
    mkdir -p "$d/ro"; chmod 555 "$d/ro"
    if [[ -w "$d/ro" ]]; then
        echo "note: state dir stayed writable (root?); skipping the unwritable-dir check"
    else
        rc=0
        out="$(CCTRL_SUITE_STATE_DIR="$d/ro" CCTRL_SUITE_LOCK_POLL=0.1 perl -e 'alarm 20; exec @ARGV' \
            bash -c 'source "$0"; suite_lock_acquire' "$lib" 2>&1)" || rc=$?
        chmod 755 "$d/ro"
        [[ "$rc" -ne 0 && "$rc" -ne 142 ]] || fail "unwritable lock dir did not fail fast (rc=$rc)"
        [[ "$out" == *"cannot create"* ]] || fail "unwritable lock dir gave no clear error: $out"
    fi
    chmod 755 "$d/ro" 2>/dev/null || true
    # 2. Pid reuse: a live pid whose command only mentions run-tests.sh is not a holder.
    local lp="$d/state/suite.lock"
    mkdir -p "$lp"
    sleep 60 & pid=$!
    : > "$d/run-tests.sh"
    tail -f "$d/run-tests.sh" >/dev/null 2>&1 & local tpid=$!
    printf '%s\n' "$tpid" > "$lp/pid"
    rc=0
    CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_SUITE_LOCK_POLL=0.2 perl -e 'alarm 20; exec @ARGV' \
        bash -c 'source "$0"; suite_lock_acquire; suite_lock_release' "$lib" 2>/dev/null || rc=$?
    kill "$tpid" "$pid" 2>/dev/null || true; wait "$tpid" "$pid" 2>/dev/null || true
    [[ "$rc" -eq 0 ]] || fail "a tail on run-tests.sh was treated as a live suite holder (rc=$rc)"
    # 3. A fresh lock with no pid file yet waits (does not spin, is not broken)
    #    and is acquired once the holder finishes; an old one is broken.
    rm -rf "$lp"; mkdir -p "$lp"
    ( sleep 1; rm -rf "$lp" ) & local rp=$!
    rc=0
    CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_SUITE_LOCK_POLL=0.2 perl -e 'alarm 20; exec @ARGV' \
        bash -c 'source "$0"; suite_lock_acquire; suite_lock_release' "$lib" 2>/dev/null || rc=$?
    wait "$rp" 2>/dev/null || true
    [[ "$rc" -eq 0 ]] || fail "young pid-less lock was not waited out (rc=$rc)"
    mkdir -p "$lp"; touch -t 200001010000 "$lp"
    CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_SUITE_LOCK_POLL=0.2 perl -e 'alarm 20; exec @ARGV' \
        bash -c 'source "$0"; suite_lock_acquire; suite_lock_release' "$lib" 2>/dev/null \
        || fail "an old pid-less lock was not broken"
    # 4. Stale break never removes a lock whose holder changed (atomic break).
    mkdir -p "$lp"; printf '%s\n' "$$" > "$lp/pid"
    CCTRL_SUITE_STATE_DIR="$d/state" bash -c 'source "$0"; _suite_lock_break_stale "$1" 999999' "$lib" "$lp" \
        && fail "break_stale removed a lock held by a different pid"
    [[ "$(cat "$lp/pid")" == "$$" && -d "$lp" ]] || fail "break_stale damaged a lock it should have left alone"
    [[ -z "$(ls -d "$d"/state/suite.lock.* 2>/dev/null)" ]] || fail "break_stale left a marker or aside dir behind"
    rm -rf "$lp"
    echo "ok: suite lock fails fast on an unwritable dir, ignores look-alike pids, waits out young locks, breaks atomically"
}

test_suite_pass_stamp_rules() {
    local d="$TMPDIR/sp" lib="$ROOT/lib/suite-gate.sh" repo t
    rm -rf "$d"; mkdir -p "$d/state"
    # shellcheck source=/dev/null
    source "$lib"
    export CCTRL_SUITE_STATE_DIR="$d/state"
    unset CCTRL_SUITE_TREE
    repo="$d/repo"; mkdir -p "$repo"
    ( cd "$repo" && git init -q && git config user.email t@t.co && git config user.name t \
        && echo a > f && git add f && git commit -q -m c )
    t="$(suite_gate_tree "$repo")" || fail "clean tree gave no key"
    [[ "$t" == "$(git -C "$repo" rev-parse 'HEAD^{tree}')" ]] || fail "tree key is not the git tree hash"
    # Full green run on a clean tree writes a stamp.
    suite_record_pass "$repo" 1 "$t" 5.3 3.14 2>/dev/null || fail "full green clean run did not record"
    suite_stamp_check "$t" 5.3 3.14 || fail "stamp not found for the recorded key"
    # Different bash or python or tree -> no match.
    ! suite_stamp_check "$t" 3.2 3.14 || fail "stamp matched a different bash"
    ! suite_stamp_check "$t" 5.3 3.9 || fail "stamp matched a different python"
    ! suite_stamp_check "0000000000000000000000000000000000000000" 5.3 3.14 || fail "stamp matched a different tree"
    # Filtered run never writes.
    rm -rf "$d/state/suite-passes"
    ! suite_record_pass "$repo" 0 "$t" 5.3 3.14 2>/dev/null || fail "filtered run recorded"
    [[ ! -e "$d/state/suite-passes" ]] || fail "filtered run wrote a stamp"
    # Dirty tree (tracked edit or untracked file): no key, no stamp.
    echo b >> "$repo/f"
    [[ -z "$(suite_gate_tree "$repo" || true)" ]] || fail "dirty tree produced a key"
    git -C "$repo" checkout -q -- f
    echo u > "$repo/untracked"
    [[ -z "$(suite_gate_tree "$repo" || true)" ]] || fail "untracked file produced a key"
    rm "$repo/untracked"
    # No tree at start -> no stamp; tree changed during the run -> no stamp.
    ! suite_record_pass "$repo" 1 "" 5.3 3.14 2>/dev/null || fail "empty start tree recorded"
    ! suite_record_pass "$repo" 1 "1111111111111111111111111111111111111111" 5.3 3.14 2>/dev/null || fail "changed tree recorded"
    [[ ! -e "$d/state/suite-passes" ]] || fail "a refused record left a stamp"
    # CCTRL_SUITE_TREE (install scratch copy) is the key when set and well formed.
    [[ "$(CCTRL_SUITE_TREE="$t" suite_gate_tree "$d")" == "$t" ]] || fail "CCTRL_SUITE_TREE ignored"
    ! CCTRL_SUITE_TREE="not-a-hash" suite_gate_tree "$d" >/dev/null || fail "malformed CCTRL_SUITE_TREE accepted"
    # CCTRL_SUITE_TREE must not launder a dirty git work tree into a stamp.
    echo b >> "$repo/f"
    [[ -z "$(CCTRL_SUITE_TREE="$t" suite_gate_tree "$repo" || true)" ]] || fail "CCTRL_SUITE_TREE recorded a key for a dirty git tree"
    git -C "$repo" checkout -q -- f
    [[ "$(CCTRL_SUITE_TREE="$t" suite_gate_tree "$repo")" == "$t" ]] || fail "clean git tree lost its key under CCTRL_SUITE_TREE"
    # Prune keeps the newest N.
    local n
    for n in 1 2 3 4 5; do suite_stamp_write "$(printf '%040d' "$n")" 5.3 3.14 >/dev/null; sleep 1; done
    suite_stamp_prune 3
    [[ "$(ls -1 "$d/state/suite-passes" | wc -l | tr -d ' ')" == 3 ]] || fail "prune did not keep 3"
    suite_stamp_check "$(printf '%040d' 5)" 5.3 3.14 || fail "prune removed the newest stamp"
    # run-tests.sh records only after every gate, on the full path.
    local last rep
    last="$(grep -n 'suite_record_pass' "$ROOT/tests/run-tests.sh" | tail -1 | cut -d: -f1)"
    rep="$(grep -n '^_runner_report || exit 1' "$ROOT/tests/run-tests.sh" | tail -1 | cut -d: -f1)"
    [[ -n "$last" && -n "$rep" ]] || fail "run-tests.sh never records a pass after the report"
    (( last > rep )) || fail "the pass record must come after the final report"
    echo "ok: pass stamps only on full green clean runs; keyed on tree+bash+python; pruned"
}

test_run_tests_filtered_run_skips_lock_and_stamp() {
    local d="$TMPDIR/rf" out rc=0
    rm -rf "$d"; mkdir -p "$d/state/suite.lock"
    # A filtered run with the lock already held by a live process: it must
    # not wait for it and must write no stamp.
    printf '%s\n' "$$" > "$d/state/suite.lock/pid"
    out="$(env -u CCTRL_TEST_ONLY -u CCTRL_TEST_KEEP_GOING CCTRL_SUITE_STATE_DIR="$d/state" CCTRL_TEST_NAMES=test_registration_guard_self_test \
        "$BASH" "$ROOT/tests/run-tests.sh" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "filtered run failed (rc=$rc): $(printf '%s' "$out" | tail -5)"
    [[ "$out" != *"waiting for suite lock"* ]] || fail "a filtered run waited for the suite lock"
    [[ ! -e "$d/state/suite-passes" ]] || fail "a filtered run wrote a pass stamp"
    echo "ok: a filtered run neither takes the suite lock nor records a stamp"
}

_si_gate_fixture() { # dir -> primary checkout with a stub suite that logs its call
    local base="$1" primary="$1/primary"
    rm -rf "$base"; mkdir -p "$primary/install" "$primary/tests" "$primary/lib" "$base/home"
    cp "$ROOT/install/self-install.sh" "$ROOT/install/cctrl-launcher.sh" "$primary/install/"
    cp "$ROOT/lib/suite-gate.sh" "$primary/lib/"
    printf 'test_alpha\n# comment\n\ntest_beta\n' > "$primary/tests/smoke-tests.txt"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$primary/cctrl"
    cat > "$primary/tests/run-tests.sh" <<'STUB'
#!/usr/bin/env bash
printf 'call names=[%s] tree=[%s]\n' "$(printf '%s' "${CCTRL_TEST_NAMES:-}" | tr '\n' ' ')" "${CCTRL_SUITE_TREE:-}" >> "$STUB_LOG"
STUB
    chmod +x "$primary/cctrl" "$primary/tests/run-tests.sh"
    (cd "$primary" && git init -q && git config user.email t@t.co && git config user.name t \
        && git add -A && git commit -q -m init)
}

test_self_install_gate_reuses_a_matching_pass_stamp() {
    local base="$TMPDIR/si-gate" primary tree bmm pmm log out
    _si_gate_fixture "$base"
    primary="$base/primary"; log="$base/stub.log"; : > "$log"
    tree="$(git -C "$primary" rev-parse 'HEAD^{tree}')"
    bmm="$(source "$ROOT/lib/suite-gate.sh"; suite_gate_bash_mm bash)"
    pmm="$(source "$ROOT/lib/suite-gate.sh"; suite_gate_py_mm)"
    local -a run=(env -u CCTRL_INSTALL_FULL_GATE -u CCTRL_SUITE_TREE STUB_LOG="$log" CCTRL_SUITE_STATE_DIR="$base/state" \
        CCTRL_HOME="$base/home/lib" CCTRL_BIN="$base/home/bin/cctrl")
    # 1. No stamp: the full suite runs (no name filter), with the tree key passed in.
    out="$("${run[@]}" bash "$primary/install/self-install.sh" 2>&1)" || fail "install without a stamp failed: $out"
    [[ "$out" == *"FULL SUITE"* ]] || fail "no-stamp install did not say it ran the full suite: $out"
    grep -q "call names=\[\] tree=\[$tree\]" "$log" || fail "full gate call wrong: $(cat "$log")"
    # 2. Matching stamp: only the smoke subset runs, and it says so.
    : > "$log"
    ( source "$ROOT/lib/suite-gate.sh"; export CCTRL_SUITE_STATE_DIR="$base/state"; suite_stamp_write "$tree" "$bmm" "$pmm" >/dev/null )
    out="$("${run[@]}" bash "$primary/install/self-install.sh" 2>&1)" || fail "install with a stamp failed: $out"
    [[ "$out" == *"STAMP REUSE"* ]] || fail "stamped install did not say STAMP REUSE: $out"
    [[ "$(wc -l < "$log" | tr -d ' ')" == 1 ]] || fail "stamped install ran the stub more than once: $(cat "$log")"
    grep -q 'call names=\[test_alpha test_beta\]' "$log" || fail "stamped install did not run exactly the smoke subset: $(cat "$log")"
    # 3. Forced: --full-gate and CCTRL_INSTALL_FULL_GATE=1 run the full suite despite the stamp.
    : > "$log"
    out="$("${run[@]}" bash "$primary/install/self-install.sh" --full-gate 2>&1)" || fail "--full-gate install failed: $out"
    [[ "$out" == *"FULL SUITE"* && "$out" == *"forced"* ]] || fail "--full-gate did not force the full suite: $out"
    grep -q 'call names=\[\] ' "$log" || fail "--full-gate ran a filtered suite: $(cat "$log")"
    : > "$log"
    "${run[@]}" CCTRL_INSTALL_FULL_GATE=1 bash "$primary/install/self-install.sh" >/dev/null 2>&1 || fail "CCTRL_INSTALL_FULL_GATE install failed"
    grep -q 'call names=\[\] ' "$log" || fail "CCTRL_INSTALL_FULL_GATE=1 ran a filtered suite: $(cat "$log")"
    # 4. Mismatch (other bash, other python, other tree): the full suite runs.
    local variant vb vp vt
    # The other bash is 2.0, never 3.2: the CI bash-3.2 leg runs this suite under 3.2.
    for variant in "2.0 $pmm $tree" "$bmm 2.7 $tree" "$bmm $pmm 0000000000000000000000000000000000000000"; do
        rm -rf "$base/state"; : > "$log"
        read -r vb vp vt <<< "$variant"
        ( source "$ROOT/lib/suite-gate.sh"; export CCTRL_SUITE_STATE_DIR="$base/state"; suite_stamp_write "$vt" "$vb" "$vp" >/dev/null )
        "${run[@]}" bash "$primary/install/self-install.sh" >/dev/null 2>&1 || fail "mismatch install failed ($variant)"
        grep -q 'call names=\[\] ' "$log" || fail "a mismatched stamp ($variant) did not force the full suite: $(cat "$log")"
    done
    # 5. A dirty tree is refused outright, never gated on a stamp.
    printf 'x\n' >> "$primary/cctrl"
    if "${run[@]}" bash "$primary/install/self-install.sh" >/dev/null 2>&1; then fail "dirty tree installed"; fi
    git -C "$primary" checkout -q -- cctrl
    # 6. A tree without the gate library falls back to the full suite.
    git -C "$primary" rm -q -f lib/suite-gate.sh && git -C "$primary" commit -q -m nolib
    rm -rf "$base/state"; : > "$log"
    "${run[@]}" bash "$primary/install/self-install.sh" >/dev/null 2>&1 || fail "install without the lib failed"
    grep -q 'call names=\[\] ' "$log" || fail "missing gate lib did not fall back to the full suite: $(cat "$log")"
    echo "ok: install gate reuses a matching stamp (smoke only), runs the full suite on mismatch, force, or no stamp"
}

# ── D10a: predecessor retire ─────────────────────────────────────────
_PRED_X="a1b2c3d4-e5f6-7890-abcd-ef1234567890"
_PRED_P="b1b2c3d4-e5f6-7890-abcd-ef1234567891"
_PRED_H="c1b2c3d4-e5f6-7890-abcd-ef1234567892"

_pred_fixture() {
    # args: dir name. Fixture-only: a private metadata/data dir, a fake tmux,
    # and evidence seam files proving NAME runs _PRED_X (pane %0, pid 100,
    # claude pid 101 with a session file). Nothing touches real records.
    local dir="$1" name="$2"
    mkdir -p "$dir/bin" "$dir/meta" "$dir/data" "$dir/claude-sessions" "$dir/project"
    make_fake_tmux "$dir/bin/tmux"
    printf '%s\n' "$_SR_HOST_ID" > "$dir/host-id"
    printf '%s\n' '{"status":"available","panes":[{"session_name":"'"$name"'","pane_id":"%0","pane_pid":"100"}]}' > "$dir/panes.json"
    printf '%s\n' '{"status":"available","source_cursor":"c","processes":[{"pid":100,"ppid":1,"started":"Wed Sep 23 17:40:22 2026","command":"bash wrapper"},{"pid":101,"ppid":100,"started":"Wed Sep 23 17:40:22 2026","command":"claude --resume '"$_PRED_X"'"}]}' > "$dir/process.json"
    printf '%s\n' '{"pid":101,"sessionId":"'"$_PRED_X"'"}' > "$dir/claude-sessions/101.json"
    printf '{}\n' > "$dir/codex.json"
    : > "$dir/tmux.log"
}

_pred_write_record() { # dir name conversation_id
    CCTRL_DEVICE_TAG=ms CCTRL_SESSION_METADATA_DIR="$1/meta" CCTRL_HOST_ID_FILE="$1/host-id" CCTRL_DATA_DIR="$1/data" \
        cctrl_source_eval "_session_write_metadata $2 /tmp @pred @pred @pred p '' cmd '' claude $3" \
        || fail "fixture record could not be written"
}

_pred_cctrl() { # dir env-assignments... -- cctrl args
    local dir="$1"; shift
    local -a envs=()
    while [[ "$1" != -- ]]; do envs+=("$1"); shift; done
    shift
    env PATH="$dir/bin:$PATH" TMUX_LOG="$dir/tmux.log" CCTRL_AGENT=claude CCTRL_DEVICE_TAG=ms CCTRL_EMIT_SESSION=1 CCTRL_RESUME_POLL_TIMEOUT=0 \
        CCTRL_SESSION_METADATA_DIR="$dir/meta" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_DATA_DIR="$dir/data" \
        CCTRL_CLAUDE_SESSIONS_DIR="$dir/claude-sessions" CCTRL_RESOLVE_PANES_FILE="$dir/panes.json" \
        CCTRL_RESOLVE_PROCESS_FILE="$dir/process.json" CCTRL_RESOLVE_CODEX_EVIDENCE_FILE="$dir/codex.json" \
        CCTRL_NO_HEALTH_CHECK=1 CCTRL_PREDECESSOR_WAIT=0 ${envs[@]+"${envs[@]}"} "$ROOT/cctrl" "$@"
}

_pred_state_of() { # dir conversation_id -> lifecycle_state
    local f
    f="$(grep -l "\"provider_task_id\": \"$2\"" "$1"/meta/task-*.json 2>/dev/null | head -n 1)"
    [[ -n "$f" ]] || { echo "missing"; return 0; }
    jq -r '.lifecycle_state' "$f"
}

test_predecessor_retire_closes_stale_claim_on_resume_launch() {
    local dir="$TMPDIR/pred-s1" name="TMUX--ms--pred-s1-project" out audit
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s1-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "fixture P must start open"
    mkdir -p "$dir/tmp"
    out="$(_pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync TMPDIR="$dir/tmp" -- start -d "$dir/pred-s1-project" -r "$_PRED_X" 2>&1)" || fail "launch failed: $out"
    assert_contains "$out" "detached session started"
    # B1: the run leaves neither its lock dir nor its scratch dir (a full process table) behind.
    [[ -z "$(find "$dir/meta" -maxdepth 1 -name '.predecessor-*' 2>/dev/null)" ]] || fail "lock leaked: $(ls -a "$dir/meta")"
    [[ -z "$(find "$dir/tmp" -maxdepth 1 -name 'cctrl-predecessor.*' 2>/dev/null)" ]] || fail "scratch dir leaked: $(ls "$dir/tmp")"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "P not closed: audit=$(cat "$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl" 2>&1) tmux=$(grep -c . "$dir/tmux.log")"
    local pf
    pf="$(grep -l "\"provider_task_id\": \"$_PRED_P\"" "$dir"/meta/task-*.json | head -n 1)"
    [[ "$(jq -r '[.ownership_evidence[] | select(.source == "cctrl-predecessor")] | length' "$pf")" == 1 ]] || fail "no cctrl-predecessor evidence is not cctrl-predecessor: $(jq -c '[.ownership_evidence[] | [.source,.observed_at]]' "$pf")"
    assert_contains "$(jq -r '.ownership_evidence[] | select(.source == "cctrl-predecessor") | .reason' "$pf")" "superseded-by $_PRED_X (relaunch into $name)"
    [[ "$(_pred_state_of "$dir" "$_PRED_X")" != closed ]] || fail "X must stay open"
    audit="$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl"
    [[ -f "$audit" ]] || fail "no audit log at $audit"
    [[ "$(jq -rs --arg n "$name" '[.[] | select(.name == $n and .status == "applied" and .prior.state != null)] | length' "$audit")" == 1 ]] || fail "audit line missing: $(cat "$audit")"
    [[ "$(stat -f %Lp "$audit" 2>/dev/null || stat -c %a "$audit")" == 600 ]] || fail "audit log must be mode 600"
    echo "ok: a resume launch closes the stale claim on its name and audits it"
}

test_predecessor_retire_second_relaunch_is_not_skipped_by_a_stale_lock() {
    local dir="$TMPDIR/pred-b1b" name="TMUX--ms--pred-b1b-project"
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-b1b-project"
    mkdir -p "$dir/tmp"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync TMPDIR="$dir/tmp" -- start -d "$dir/pred-b1b-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "first launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "P not closed by the first relaunch"
    _pred_write_record "$dir" "$name" "$_PRED_H"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync TMPDIR="$dir/tmp" -- start -d "$dir/pred-b1b-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "second launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_H")" == closed ]] || fail "second relaunch skipped by a leaked lock: $(cat "$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl")"
    ! grep -q 'another retire run holds' "$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl" || fail "a lock was held between two sequential runs"
    echo "ok: a second relaunch into the same name inside 10 minutes is not blocked by the first run's lock"
}

test_predecessor_retire_one_unparseable_record_does_not_disable_the_others() {
    local dir="$TMPDIR/pred-sf3" name="TMUX--ms--pred-sf3-project" audit
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-sf3-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    printf '{ not json' > "$dir/meta/task-0000000000000000000000000000000000000000000000000000000000000bad.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync -- start -d "$dir/pred-sf3-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    audit="$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "a bad record disabled the retire: $(cat "$audit" 2>&1)"
    grep -q 'does not parse' "$audit" || fail "the unparseable record was not audited: $(cat "$audit")"
    echo "ok: an unparseable record is skipped and audited; the others are still retired"
}

test_predecessor_retire_poll_zero_cannot_spin_forever() {
    local dir="$TMPDIR/pred-n2" name="TMUX--ms--pred-n2-project" pid i
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-n2-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    printf 'not json' > "$dir/panes.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync CCTRL_PREDECESSOR_WAIT=2 CCTRL_PREDECESSOR_POLL=0 -- start -d "$dir/pred-n2-project" -r "$_PRED_X" >/dev/null 2>&1 &
    pid=$!
    for i in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null || true; fail "CCTRL_PREDECESSOR_POLL=0 spun past the wait"; fi
    wait "$pid" 2>/dev/null || true
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "P closed without evidence"
    echo "ok: CCTRL_PREDECESSOR_POLL=0 is clamped and the wait ends"
}

test_predecessor_retire_spares_a_record_live_in_a_pre_boot_history_snapshot() {
    # R1: latest.json is post-boot with another live id; the pre-boot snapshot
    # that lists H live is only in history. H must still be protected.
    local dir="$TMPDIR/pred-s4h" name="TMUX--ms--pred-s4h-project" boot_epoch gen_pre gen_post
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s4h-project"
    _pred_write_record "$dir" "$name" "$_PRED_H"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    mkdir -p "$dir/data/snapshots"
    boot_epoch=$(( $(date +%s) - 3600 ))
    gen_pre="$(date -u -r $(( boot_epoch - 600 )) +"%Y-%m-%dT%H:%M:%SZ")"
    gen_post="$(date -u -r $(( boot_epoch + 600 )) +"%Y-%m-%dT%H:%M:%SZ")"
    jq -n --arg host "$_SR_HOST_ID" --arg gen "$gen_pre" --arg h "$_PRED_H" \
        '{schema_version:2, generated_at:$gen, host_id:$host, capture_quality:{status:"complete"},
          tasks:[{provider:"claude", provider_task_id:$h, tmux_session:"x", live:true}]}' \
        > "$dir/data/snapshots/$(date -u -r $(( boot_epoch - 600 )) +"%Y%m%dT%H%M%SZ").json"
    jq -n --arg host "$_SR_HOST_ID" --arg gen "$gen_post" \
        '{schema_version:2, generated_at:$gen, host_id:$host, capture_quality:{status:"complete"},
          tasks:[{provider:"claude", provider_task_id:"d1b2c3d4-e5f6-7890-abcd-ef1234567899", tmux_session:"y", live:true}]}' \
        > "$dir/data/snapshots/latest.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync CCTRL_FAKE_BOOTTIME="$boot_epoch" -- start -d "$dir/pred-s4h-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_H")" != closed ]] || fail "H, live only in a pre-boot history snapshot, was closed"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "unprotected P was not closed"
    grep -q 'protected: live in' "$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl" || fail "no protected skip audited"
    echo "ok: a record live only in a pre-boot history snapshot is protected when latest.json is post-boot"
}

test_predecessor_retire_bare_resume_launch_does_not_retire_from_the_poll() {
    # SF1: at a bare -r picker the first session id is not the user's pick.
    local dir="$TMPDIR/pred-sf1" name="TMUX--ms--pred-sf1-project" i
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-sf1-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync TMUX_FAKE_PANE_PID=101 \
        CCTRL_RESUME_POLL_TIMEOUT=4 CCTRL_RESUME_POLL_INTERVAL=1 -- start -d "$dir/pred-sf1-project" -r >/dev/null 2>&1 || fail "launch failed"
    for i in 1 2 3 4 5 6 7 8; do sleep 1; done
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "a bare -r launch retired a predecessor from the poll"
    echo "ok: a bare -r launch never retires from the poll (T2 is off for resume launches)"
}

test_predecessor_retire_off_leaves_record_bytes_unchanged() {
    local dir="$TMPDIR/pred-s2" name="TMUX--ms--pred-s2-project" before after pf
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s2-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    pf="$(grep -l "\"provider_task_id\": \"$_PRED_P\"" "$dir"/meta/task-*.json | head -n 1)"
    before="$(shasum "$pf")"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=off -- start -d "$dir/pred-s2-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    after="$(shasum "$pf")"
    [[ "$before" == "$after" ]] || fail "CCTRL_PREDECESSOR_CLOSE=off changed P"
    echo "ok: CCTRL_PREDECESSOR_CLOSE=off leaves the predecessor untouched"
}

test_predecessor_retire_is_backgrounded_and_never_changes_the_launch_result() {
    local body
    body="$(awk '/^_launch_retire_predecessors\(\)/,/^}/' "$ROOT/cctrl")"
    assert_contains "$body" '</dev/null >/dev/null 2>&1 &'
    assert_contains "$body" 'disown'
    assert_contains "$body" 'return 0'
    local hook
    hook="$(grep -n '_launch_retire_predecessors "\$session_name"' "$ROOT/cctrl")"
    assert_contains "$hook" '|| true'
    # a failing retire cannot fail the launch: sync mode with unusable evidence
    local dir="$TMPDIR/pred-s3" name="TMUX--ms--pred-s3-project" rc=0
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s3-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    printf 'not json' > "$dir/panes.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync -- start -d "$dir/pred-s3-project" -r "$_PRED_X" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "launch exit changed by a failing retire: $rc"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "P closed without evidence"
    echo "ok: the retire hook is backgrounded and cannot change the launch exit code"
}

test_predecessor_retire_never_closes_a_protected_record() {
    local dir="$TMPDIR/pred-s4" name="TMUX--ms--pred-s4-project"
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s4-project"
    _pred_write_record "$dir" "$name" "$_PRED_H"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    mkdir -p "$dir/data/snapshots"
    local gen boot_epoch
    boot_epoch=$(( $(date +%s) - 3600 ))
    gen="$(date -u -r $(( boot_epoch - 600 )) +"%Y-%m-%dT%H:%M:%SZ")"
    jq -n --arg host "$_SR_HOST_ID" --arg gen "$gen" --arg h "$_PRED_H" \
        '{schema_version:2, generated_at:$gen, host_id:$host, capture_quality:{status:"complete"},
          tasks:[{provider:"claude", provider_task_id:$h, tmux_session:"x", live:true}]}' > "$dir/data/snapshots/latest.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync CCTRL_FAKE_BOOTTIME="$boot_epoch" -- start -d "$dir/pred-s4-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_H")" != closed ]] || fail "H, live in the pre-boot snapshot, was closed"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "unprotected P was not closed"
    local audit="$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl"
    grep -q 'protected: live in latest.json' "$audit" || fail "no protected skip in the audit: $(cat "$audit")"
    echo "ok: a record live in the pre-boot snapshot is never closed; an unprotected one is"
}

test_predecessor_retire_digest_guard_rejects_a_changed_record() {
    local dir="$TMPDIR/pred-s6" name="TMUX--ms--pred-s6-project" pf before
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s6-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    pf="$(grep -l "\"provider_task_id\": \"$_PRED_P\"" "$dir"/meta/task-*.json | head -n 1)"
    cat > "$dir/mutate.sh" <<'SH'
#!/usr/bin/env bash
for f in "$1"/task-*.json; do
    jq '.purpose = "mutated between plan and apply"' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
SH
    chmod +x "$dir/mutate.sh"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync CCTRL_PREDECESSOR_TEST_MUTATE_HOOK="$dir/mutate.sh" -- start -d "$dir/pred-s6-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "P closed despite a changed digest"
    grep -q '"status":"changed"' "$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl" || fail "audit lacks status changed"
    echo "ok: the digest guard refuses a record that changed between plan and write"
}

test_predecessor_retire_skips_when_snapshot_evidence_is_unreadable() {
    local dir="$TMPDIR/pred-s7" name="TMUX--ms--pred-s7-project"
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s7-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    mkdir -p "$dir/data/snapshots"
    printf 'garbage' > "$dir/data/snapshots/latest.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync -- start -d "$dir/pred-s7-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "P closed with unreadable snapshot evidence"
    grep -q 'snapshot evidence unreadable' "$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl" || fail "no skip reason audited"
    echo "ok: unreadable snapshot evidence skips the whole run"
}

test_predecessor_retire_skips_during_a_data_migration() {
    local dir="$TMPDIR/pred-s8" name="TMUX--ms--pred-s8-project" rc=0
    _pred_fixture "$dir" "$name"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    CCTRL_SESSION_METADATA_DIR="$dir/meta" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_DATA_DIR="$dir/data" \
        CCTRL_PREDECESSOR_CLOSE=sync CCTRL_RESOLVE_PANES_FILE="$dir/panes.json" CCTRL_RESOLVE_PROCESS_FILE="$dir/process.json" \
        CCTRL_CLAUDE_SESSIONS_DIR="$dir/claude-sessions" CCTRL_PREDECESSOR_WAIT=0 \
        cctrl_source_eval "_CCTRL_P_MIGRATING=1; _launch_retire_predecessors $name $_PRED_X claude ''" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "retire during migration must return 0, got $rc"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" != closed ]] || fail "P closed during a migration"
    echo "ok: the retire is skipped while a data migration is in progress"
}

test_predecessor_undo_restores_the_prior_state_and_refuses_changed_records() {
    local dir="$TMPDIR/pred-u1" name="TMUX--ms--pred-u1-project" pf out
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-u1-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    pf="$(grep -l "\"provider_task_id\": \"$_PRED_P\"" "$dir"/meta/task-*.json | head -n 1)"
    local prior_before
    prior_before="$(jq -c '[.control_owner,.execution_runtime,.lifecycle_state,.restore_strategy]' "$pf")"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync -- start -d "$dir/pred-u1-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "P not closed by the retire"
    # dry run writes nothing
    local before after
    before="$(shasum "$pf")"
    out="$(_pred_cctrl "$dir" -- task predecessor-undo --json 2>&1)" || fail "dry run failed: $out"
    after="$(shasum "$pf")"
    [[ "$before" == "$after" ]] || fail "the dry run wrote the record"
    [[ "$(jq -r '.rows[0].status' <<< "$out")" == would-undo ]] || fail "dry run row: $out"
    out="$(_pred_cctrl "$dir" -- task predecessor-undo --apply --json 2>&1)" || fail "apply failed: $out"
    [[ "$(jq -r '.rows[0].status' <<< "$out")" == undone ]] || fail "apply row: $out"
    [[ "$(jq -c '[.control_owner,.execution_runtime,.lifecycle_state,.restore_strategy]' "$pf")" == "$prior_before" ]] \
        || fail "prior state not restored: $(jq -c '[.control_owner,.execution_runtime,.lifecycle_state,.restore_strategy]' "$pf") vs $prior_before"
    echo "ok: predecessor-undo reopens a retired record with its prior owner, runtime, state and restore strategy"
}

test_predecessor_undo_refuses_a_record_something_else_touched() {
    local dir="$TMPDIR/pred-u2" name="TMUX--ms--pred-u2-project" pf out
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-u2-project"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    pf="$(grep -l "\"provider_task_id\": \"$_PRED_P\"" "$dir"/meta/task-*.json | head -n 1)"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync -- start -d "$dir/pred-u2-project" -r "$_PRED_X" >/dev/null 2>&1 || fail "launch failed"
    jq '.ownership_evidence += [{source:"someone-else",source_instance:"x",authority_class:"authoritative",observed_owner:"unknown",observed_runtime:"unknown",observed_state:"closed",observed_at:"2099-01-01T00:00:00Z",reason:"later"}]' \
        "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
    out="$(_pred_cctrl "$dir" -- task predecessor-undo --apply --json 2>&1)" || true
    [[ "$(jq -r '.rows[0].status' <<< "$out")" == skipped ]] || fail "expected skipped: $out"
    [[ "$(jq -r '.lifecycle_state' "$pf")" == closed ]] || fail "record was reopened"
    echo "ok: predecessor-undo refuses a record whose evidence changed after the retire"
}

test_predecessor_retire_fresh_launch_waits_for_the_conversation_id() {
    # T2: a fresh launch has no id until the poll learns it. A record live in
    # the pre-boot snapshot stays open; a stale unprotected claim closes.
    local dir="$TMPDIR/pred-s5" name="TMUX--ms--pred-s5-project" i
    _pred_fixture "$dir" "$name"
    mv "$dir/project" "$dir/pred-s5-project"
    _pred_write_record "$dir" "$name" "$_PRED_H"
    _pred_write_record "$dir" "$name" "$_PRED_P"
    mkdir -p "$dir/data/snapshots"
    local boot_epoch gen
    boot_epoch=$(( $(date +%s) - 3600 ))
    gen="$(date -u -r $(( boot_epoch - 600 )) +"%Y-%m-%dT%H:%M:%SZ")"
    jq -n --arg host "$_SR_HOST_ID" --arg gen "$gen" --arg h "$_PRED_H" \
        '{schema_version:2, generated_at:$gen, host_id:$host, capture_quality:{status:"complete"},
          tasks:[{provider:"claude", provider_task_id:$h, tmux_session:"x", live:true}]}' > "$dir/data/snapshots/latest.json"
    _pred_cctrl "$dir" CCTRL_PREDECESSOR_CLOSE=sync CCTRL_FAKE_BOOTTIME="$boot_epoch" TMUX_FAKE_PANE_PID=101 \
        CCTRL_RESUME_POLL_TIMEOUT=6 CCTRL_RESUME_POLL_INTERVAL=1 -- start -d "$dir/pred-s5-project" >/dev/null 2>&1 || fail "launch failed"
    # shellcheck disable=SC2034 # loop counter, not read
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] && break
        sleep 1
    done
    [[ "$(_pred_state_of "$dir" "$_PRED_P")" == closed ]] || fail "stale P not closed after the poll learned the id"
    [[ "$(_pred_state_of "$dir" "$_PRED_H")" != closed ]] || fail "H, live in the pre-boot snapshot, was closed"
    echo "ok: a fresh launch retires stale claims once its conversation id is proven, sparing protected records"
}
