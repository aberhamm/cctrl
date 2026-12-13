# shellcheck shell=bash

# --- boot restore, step 2: the engine (waves, gates, FM first, lock, state, logs) ---

_restore_boot_fixture() {
    # _restore_fixture with every task live before the boot, and the last task
    # (conv-ddd-444) tagged as the fleet manager. A fixed boot time and a
    # per-test data dir keep one test's boot state out of another's.
    local dir="$1"
    _restore_fixture "$dir"
    jq '.tasks |= map(.live = true)
        | (.tasks[] | select(.provider_task_id=="conv-ddd-444") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-ddd-444")) |= (.last_active="2026-08-05T12:30:00Z")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
}

_restore_boot_run() { # dir [flags]: --boot against the fixture snapshot, quiet stdout
    local dir="$1"
    shift
    CCTRL_FAKE_BOOTTIME="${CCTRL_FAKE_BOOTTIME:-1780000000}" _restore_run "$dir" --boot "$@"
}

_restore_sleep_stub() { # dir script-body: a `sleep` that runs BODY (its first arg is "$1")
    cat > "$1/bin/sleep" <<SH
#!/usr/bin/env bash
$2
SH
    chmod +x "$1/bin/sleep"
}

_restore_log_has() { # dir event-substring
    grep -q -- "$2" "$1/data/restore/restore.log" 2>/dev/null
}

test_restore_boot_name_taken_skips() {
    local dir="$TMPDIR/restore-boot-name" out rc=0
    _restore_boot_fixture "$dir"
    out="$(TMUX_FAKE_SESSIONS="TMUX--homelab" _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a held name at boot must give 75, got $rc: $out"
    ! grep -q "conv-bbb-222" "$dir/launch.log" || fail "the held name was launched anyway: $(cat "$dir/launch.log")"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "the other rows must launch: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .tmux_session=="TMUX--homelab" and .result=="skipped" and .evidence.attention=="conflict" and (.reason|contains("held by another live session")))' <<< "$out" >/dev/null \
        || fail "held-name row not reported: $out"
    # Interactive restore keeps the next-free-index behaviour inside start: it still launches the row.
    : > "$dir/launch.log"
    rc=0; TMUX_FAKE_SESSIONS="TMUX--homelab" _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "plain restore must not skip a held name (rc=$rc): $(cat "$dir/launch.log")"
    echo "ok: boot skips a recorded name another session holds; plain restore does not"
}

test_restore_boot_name_check_that_cannot_answer_launches_as_before() {
    # Only a restore after a server death holds a name it could not check. At boot a tmux check
    # that hangs, fails in an unknown way or says nothing at all never drops a row.
    local how dir out rc n=0
    for how in hang "protocol version mismatch" " "; do
        n=$(( n + 1 ))
        dir="$TMPDIR/restore-boot-namechk-$n"; rc=0
        _restore_boot_fixture "$dir"
        out="$(_RS_DEATH=true TMUX_FAKE_HAS_SESSION_ERROR="$how" CCTRL_TMUX_TIMEOUT_SECONDS=1 _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
        [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "'$how' at boot must launch all 4 rows, got rc $rc, $(_restore_spawn_count "$dir"): $out"
    done
    echo "ok: a boot name check that cannot answer launches as before"
}

test_restore_boot_unreadable_metrics_and_records_do_not_hold() {
    # The unreadable-holds rules belong to the restore after a server death only.
    local dir="$TMPDIR/restore-boot-metrics" out rc=0
    _restore_boot_fixture "$dir"
    : > "$dir/empty"
    printf 'not json{' > "$dir/session-metadata/rec-other.json"
    out="$(CCTRL_FAKE_LOAD1="" CCTRL_FAKE_LOAD1_FILE="$dir/empty" CCTRL_FAKE_COMPRESSED_PCT="" CCTRL_FAKE_COMPRESSED_PCT_FILE="$dir/empty" \
        CCTRL_FAKE_SWAPINS="" CCTRL_FAKE_SWAPINS_FILE="$dir/empty" _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "unreadable metrics must not hold at boot: rc $rc: $out"
    echo "ok: unreadable metrics do not hold a boot restore"
}

test_restore_after_server_death_as_an_option_value_is_only_a_value() {
    local dir="$TMPDIR/restore-death-value" out rc=0
    _restore_fixture "$dir"
    out="$(_restore_run "$dir" --only --after-server-death --dry-run 2>&1 </dev/null)" || rc=$?
    [[ "$out" != *"--server"* && "$out" != *"cannot be combined"* ]] || fail "a pattern value started the server-death mode (rc $rc): $out"
    [[ "$out" != *"is not allowed with --after-server-death"* ]] || fail "a pattern value was read as the mode flag (rc $rc): $out"
    [[ "$rc" -eq 0 ]] || fail "a dry run with --after-server-death as a pattern value must exit 0, got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "dry-run launched"
    echo "ok: --after-server-death as the value of another option is only a value"
}

test_restore_fm_first() {
    local dir="$TMPDIR/restore-fm-first" out rc=0
    _restore_boot_fixture "$dir"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "boot restore failed (rc=$rc): $out"
    [[ "$(sed -n 1p "$dir/launch.log")" == *"conv-ddd-444"* ]] || fail "the fleet manager must launch first: $(cat "$dir/launch.log")"
    assert_contains "$(sed -n 1p "$dir/launch.log")" "--health-check-timeout 180"
    ! grep -q -- "--health-check-timeout" <<< "$(sed -n '2,$p' "$dir/launch.log")" || fail "only the fleet manager carries the long health timeout: $(cat "$dir/launch.log")"
    jq -e '.results[0].provider_task_id == "conv-ddd-444" or any(.results[]; .provider_task_id=="conv-ddd-444" and .phase=="fm")' <<< "$out" >/dev/null || fail "fm phase not reported: $out"
    jq -e '.fm.result == "restored" and .fm.health_status == "ready" and .run_id != null and .boot_id == "1780000000"' <<< "$out" >/dev/null || fail "fm summary wrong: $(jq -c '.fm,.run_id,.boot_id' <<< "$out")"
    echo "ok: the fleet manager launches first with its own health timeout"
}

test_restore_fm_health_from_this_launch_only() {
    local dir="$TMPDIR/restore-fm-health" out rc=0
    _restore_boot_fixture "$dir"
    printf 'timeout\n' > "$dir/health"
    out="$(CCTRL_RESTORE_FAKE_HEALTH_FILE="$dir/health" _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a fleet manager that did not become ready must give 75, got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "the rest must still restore: $(cat "$dir/launch.log")"
    jq -e '.fm.result == "timeout" and .fm.health_status == "timeout"' <<< "$out" >/dev/null || fail "fm result wrong: $(jq -c .fm <<< "$out")"
    # The freshness rule itself: a status left by the pre-boot incarnation is overwritten with a
    # mark before the launch, so only this launch's health check can supply a value.
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        FAKE_STATUS=ready; FAKE_WRITE_OK=true
        _session_metadata_field() { case "$2" in health_status) printf '%s' "$FAKE_STATUS" ;; provider_task_id) printf 'conv-x' ;; esac; return 0; }
        _session_update_metadata_field() { [[ "$FAKE_WRITE_OK" == true ]] || return 1; FAKE_STATUS="$3"; return 0; }
        _restore_health_mark TMUX--x conv-x
        [[ "$FAKE_STATUS" == pending-launch ]] || fail "the stale status was not overwritten before the launch"
        [[ -z "$(_restore_fresh_health TMUX--x TMUX--x)" ]] || fail "a status nobody wrote this launch was trusted"
        FAKE_STATUS=ready   # this launch's health check ran
        [[ "$(_restore_fresh_health TMUX--x TMUX--x)" == ready ]] || fail "this launch's own status was not read"
        [[ -z "$(_restore_fresh_health TMUX--x TMUX--x--2)" ]] || fail "a status under another name than the marked one was trusted"
        FAKE_STATUS=ready; FAKE_WRITE_OK=false
        _restore_health_mark TMUX--x conv-x
        [[ -z "$(_restore_fresh_health TMUX--x TMUX--x)" ]] || fail "a stale status was trusted after the mark failed"
        FAKE_STATUS=""; FAKE_WRITE_OK=false
        _restore_health_mark TMUX--y conv-x
        FAKE_STATUS=ready
        [[ "$(_restore_fresh_health TMUX--y TMUX--y)" == ready ]] || fail "a name with no earlier status must read this launch's"
    ) || fail "freshness rule"
    echo "ok: the fleet manager's health comes from this launch only"
}

test_restore_two_fm_rows_one_restored() {
    local dir="$TMPDIR/restore-two-fm" out rc=0
    _restore_boot_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.last_active="2026-08-05T09:00:00Z")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a second fleet manager row is a conflict (75), got $rc: $out"
    grep -q "conv-ddd-444" "$dir/launch.log" || fail "the newest fleet manager row was not restored"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "the older fleet manager row was launched"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="skipped" and .evidence.attention=="conflict" and (.reason|contains("second fleet manager row")))' <<< "$out" >/dev/null \
        || fail "second fleet manager row not reported: $out"
    echo "ok: two fleet manager rows restore only the newest"
}

test_restore_fm_pick_counts_a_live_fleet_manager_row() {
    # SF1 (D6): the newest fleet manager row is chosen over EVERY row of the runtime,
    # live ones included. Newest live: the older row is a conflict and never launches.
    local dir="$TMPDIR/restore-fm-live" out rc=0
    _restore_boot_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.last_active="2026-08-05T09:00:00Z")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[{"pid":4242,"ppid":1,"started":"x","command":"claude --model m --resume conv-ddd-444 --chrome"}],"error":null}' > "$dir/process.json"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "an older fleet manager row beside a live newest one must be a conflict (75), got $rc: $out"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "a second fleet manager was launched beside the live one: $(cat "$dir/launch.log")"
    ! grep -q -- "--health-check-timeout" "$dir/launch.log" || fail "no row may take the fm phase: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="skipped" and .evidence.attention=="conflict")' <<< "$out" >/dev/null \
        || fail "the older fleet manager row is not reported as a conflict: $out"
    # --rerun after a normal first run: the newest is live now, the older row must stay down.
    local dir2="$TMPDIR/restore-fm-live-rerun"
    _restore_boot_fixture "$dir2"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.last_active="2026-08-05T09:00:00Z")' \
        "$dir2/snapshots/latest.json" > "$dir2/snap.tmp" && mv "$dir2/snap.tmp" "$dir2/snapshots/latest.json"
    _restore_boot_run "$dir2" --quiet >/dev/null 2>&1 || true
    grep -q "conv-ddd-444" "$dir2/launch.log" || fail "the first run did not restore the newest fleet manager"
    : > "$dir2/launch.log"
    cp "$dir/process.json" "$dir2/process.json"
    rc=0; out="$(_restore_boot_run "$dir2" --rerun --json 2>/dev/null)" || rc=$?
    ! grep -q "conv-aaa-111" "$dir2/launch.log" || fail "--rerun launched the older fleet manager beside the live one: $(cat "$dir2/launch.log")"
    echo "ok: a live newest fleet manager row makes the older rows conflicts"
}

test_restore_lock_from_before_the_boot_is_stale() {
    # SF2: a lock made before this boot belongs to a run the reboot killed, even when its
    # pid number now belongs to a live process.
    local dir="$TMPDIR/restore-lock-preboot" out rc=0 holder now
    _restore_boot_fixture "$dir"
    now="$(date +%s)"
    mkdir -p "$dir/data/restore/.restore.lock"
    sleep 60 & holder=$!
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; printf '%s\n' "$(( now - 600 ))" > "$dir/data/restore/.restore.lock/created"
    printf 'old-run\n' > "$dir/data/restore/.restore.lock/run_id"
    out="$(CCTRL_FAKE_BOOTTIME=$(( now - 300 )) _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || { kill "$holder" 2>/dev/null; fail "a pre-boot lock must be stolen (rc=$rc): $(jq -c '[.outcome,.error]' <<< "$out")"; }
    grep -q 'made before this boot' "$dir/data/restore/restore.log" || { kill "$holder" 2>/dev/null; fail "the steal was not logged"; }
    # _restore_busy ignores such a lock too, and a lock made after the boot still counts.
    mkdir -p "$dir/data/restore/.restore.lock"
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; printf '%s\n' "$(( now - 600 ))" > "$dir/data/restore/.restore.lock/created"
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        export CCTRL_DATA_DIR="$dir/data"
        CCTRL_FAKE_BOOTTIME=$(( now - 300 )) _restore_busy && fail "a pre-boot lock still froze latest.json"
        CCTRL_FAKE_BOOTTIME=$(( now - 900 )) _restore_busy || fail "a live lock made after the boot must still count as busy"
    ) || { kill "$holder" 2>/dev/null; fail "restore_busy check"; }
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    echo "ok: a lock from before the boot is stale whatever holds its pid"
}

test_restore_boot_from_latest_obeys_the_age_cap() {
    # SF3 (D9): --boot refuses an old snapshot whichever way --from names it.
    local dir="$TMPDIR/restore-boot-latest-old" out rc=0 snaps
    _restore_boot_fixture "$dir"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    jq --arg t "$(_restore_iso_ago 1800)" '.generated_at=$t' "$dir/snapshots/latest.json" > "$snaps/latest.json"
    out="$(SR_FROM=latest CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 1)" _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 69 && ! -s "$dir/launch.log" ]] || fail "--boot --from latest over the cap must give 69 and launch nothing (rc=$rc): $(jq -c .error <<< "$out")"
    rc=0; out="$(SR_FROM=latest CCTRL_RESTORE_BOOT_MAX_AGE=999999999 CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 1)" _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "inside the cap --from latest must restore (rc=$rc)"
    echo "ok: --boot --from latest obeys CCTRL_RESTORE_BOOT_MAX_AGE"
}

test_restore_nonboot_gate_wait_is_bounded() {
    # SF4: a plain restore with no CCTRL_RESTORE_TIMEOUT still ends (default 900 s on the
    # virtual clock), defers the rows and reports partial.
    local dir="$TMPDIR/restore-nonboot-gate" out rc=0
    _restore_fixture "$dir"
    _restore_sleep_stub "$dir" 'echo x >> "'"$dir"'/sleeps"; if [[ "$(wc -l < "'"$dir"'/sleeps")" -gt 400 ]]; then kill -9 $PPID; fi; exit 0'
    out="$(CCTRL_FAKE_LOAD1=90 _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a stuck gate outside --boot must end partial (75), got $rc"
    [[ ! -s "$dir/launch.log" ]] || fail "nothing may launch while the gate holds"
    jq -e '.outcome == "partial" and .result_counts.deferred == 4' <<< "$out" >/dev/null || fail "deferred rows not reported: $(jq -c '[.outcome,.result_counts]' <<< "$out")"
    [[ ! -d "$dir/data/restore/.restore.lock" ]] || fail "the lock was left behind"
    echo "ok: a plain restore's gate wait is bounded by a default timeout"
}

test_restore_interactive_run_locks_only_after_confirmation() {
    # SF4: a human at the [y/N] prompt holds no lock (it would freeze latest.json and
    # block a boot run); the lock is taken once they answer yes.
    local dir="$TMPDIR/restore-prompt-lock" rc=0
    _restore_fixture "$dir"
    cat > "$dir/pty.py" <<'PY'
import os, pty, select, sys, time
lock, report, answer = sys.argv[1], sys.argv[2], sys.argv[3]
argv = sys.argv[4:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
buf = b""
seen = None
deadline = time.time() + 90
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.5)
    if r:
        try:
            d = os.read(fd, 4096)
        except OSError:
            break
        if not d:
            break
        buf += d
        if seen is None and b"Proceed with restore?" in buf:
            seen = os.path.isdir(lock)
            os.write(fd, (answer + "\n").encode())
_, st = os.waitpid(pid, 0)
open(report, "w").write("lock_at_prompt=%s\n" % seen)
sys.exit(os.WEXITSTATUS(st))
PY
    SR_WRAP="python3 -I $dir/pty.py $dir/data/restore/.restore.lock $dir/report y" _restore_run "$dir" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "confirmed interactive run did not restore (rc=$rc): $(cat "$dir/launch.log")"
    grep -q 'lock_at_prompt=False' "$dir/report" || fail "the lock was held while waiting at the prompt: $(cat "$dir/report")"
    [[ ! -d "$dir/data/restore/.restore.lock" ]] || fail "the lock was left behind"
    echo "ok: an interactive restore takes the lock only after the answer"
}

test_restore_fm_live_older_row_blocks_every_fm_launch() {
    # S1 (D6, fix 2): if ANY fleet manager row of a runtime is already live (an older one,
    # or one with no last_active), no fleet manager row of that runtime launches; the
    # others are conflicts (exit 75). With none live the newest still launches.
    local dir="$TMPDIR/restore-fm-live-older" out rc=0
    _restore_boot_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.last_active="2026-08-05T09:00:00Z")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[{"pid":4242,"ppid":1,"started":"x","command":"claude --model m --resume conv-aaa-111 --chrome"}],"error":null}' > "$dir/process.json"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a live older fleet manager must make the newer row a conflict (75), got $rc: $out"
    ! grep -q "conv-ddd-444" "$dir/launch.log" || fail "a second fleet manager was launched beside the live older one: $(cat "$dir/launch.log")"
    ! grep -q -- "--health-check-timeout" "$dir/launch.log" || fail "no row may take the fm phase: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .provider_task_id=="conv-ddd-444" and .result=="skipped" and .evidence.attention=="conflict")' <<< "$out" >/dev/null \
        || fail "the newer fleet manager row is not reported as a conflict: $out"
    # A live fleet manager row without last_active counts too.
    local dir2="$TMPDIR/restore-fm-live-nolast"
    _restore_boot_fixture "$dir2"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= del(.last_active)' \
        "$dir2/snapshots/latest.json" > "$dir2/snap.tmp" && mv "$dir2/snap.tmp" "$dir2/snapshots/latest.json"
    cp "$dir/process.json" "$dir2/process.json"
    rc=0; out="$(_restore_boot_run "$dir2" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] && ! grep -q "conv-ddd-444" "$dir2/launch.log" || fail "a live fleet manager row with no last_active must also block (rc=$rc): $(cat "$dir2/launch.log")"
    # None live: the newest launches, the older one is the conflict.
    local dir3="$TMPDIR/restore-fm-none-live"
    _restore_boot_fixture "$dir3"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111") | .launch_flags) += {role:"orchestrator",orch_kind:"fleet"}
        | (.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.last_active="2026-08-05T09:00:00Z")' \
        "$dir3/snapshots/latest.json" > "$dir3/snap.tmp" && mv "$dir3/snap.tmp" "$dir3/snapshots/latest.json"
    rc=0; out="$(_restore_boot_run "$dir3" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] && grep -q "conv-ddd-444" "$dir3/launch.log" && ! grep -q "conv-aaa-111" "$dir3/launch.log" \
        || fail "with no live fleet manager the newest launches and the older is a conflict (rc=$rc): $(cat "$dir3/launch.log")"
    echo "ok: any live fleet manager row of a runtime blocks all its fleet manager launches"
}

_restore_pty_driver() { # dir: writes $dir/pty2.py, a pty that answers the [y/N] prompt after a delay
    cat > "$1/pty2.py" <<'PY'
import os, pty, select, sys, time
report, answer, delay, takelock = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
argv = sys.argv[5:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
buf = b""
asked = None
deadline = time.time() + 90
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        try:
            d = os.read(fd, 4096)
        except OSError:
            break
        if not d:
            break
        buf += d
        if asked is None and b"Proceed with restore?" in buf:
            asked = time.time()
            if takelock != "-":
                os.makedirs(takelock)
                open(takelock + "/pid", "w").write(str(os.getpid()) + "\n")
                open(takelock + "/created", "w").write(str(int(time.time())) + "\n")
                open(takelock + "/run_id", "w").write("other-run\n")
    if asked is not None and time.time() - asked >= delay and not os.path.exists(report):
        os.write(fd, (answer + "\n").encode())
        open(report, "w").write("answered\n")
_, st = os.waitpid(pid, 0)
sys.exit(os.WEXITSTATUS(st))
PY
}

test_restore_prompt_time_does_not_count_toward_the_cap() {
    # N-a: the non-boot total timeout starts after the [y/N] answer.
    local dir="$TMPDIR/restore-prompt-cap" rc=0
    _restore_fixture "$dir"; _restore_pty_driver "$dir"
    SR_WRAP="python3 -I $dir/pty2.py $dir/report y 6 -" CCTRL_RESTORE_TIMEOUT=4 _restore_run "$dir" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "time at the prompt ate the run's cap (rc=$rc, launches $(_restore_spawn_count "$dir"))"
    echo "ok: the non-boot cap starts after the confirmation"
}

test_restore_unlocked_runs_never_write_last_run() {
    # N-b: a declined prompt, a bad flag and a late-lock collision all leave a boot run's
    # last-run.json alone; the collision exits 75, and an early record at 75 says `locked`.
    local dir="$TMPDIR/restore-nolock-write" rc=0 holder before
    _restore_fixture "$dir"; _restore_pty_driver "$dir"
    mkdir -p "$dir/data/restore/.restore.lock" "$dir/data/restore/runs"
    sleep 60 & holder=$!
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; date +%s > "$dir/data/restore/.restore.lock/created"; printf 'boot-run\n' > "$dir/data/restore/.restore.lock/run_id"
    printf '%s\n' '{"run_id":"sentinel","outcome":"partial","exit_code":75}' > "$dir/data/restore/last-run.json"
    before="$(cat "$dir/data/restore/last-run.json")"
    SR_WRAP="python3 -I $dir/pty2.py $dir/r1 n 0 -" _restore_run "$dir" >/dev/null 2>&1 || true
    [[ "$(cat "$dir/data/restore/last-run.json")" == "$before" ]] || { kill "$holder" 2>/dev/null; fail "a declined prompt replaced last-run.json"; }
    _restore_run "$dir" --limit x >/dev/null 2>&1 || true
    [[ "$(cat "$dir/data/restore/last-run.json")" == "$before" ]] || { kill "$holder" 2>/dev/null; fail "a bad flag replaced last-run.json"; }
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    rm -rf "$dir/data/restore/.restore.lock"
    # Late-lock collision: another run takes the lock while the human is at the prompt.
    SR_WRAP="python3 -I $dir/pty2.py $dir/r3 y 0 $dir/data/restore/.restore.lock" _restore_run "$dir" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a late-lock collision must exit 75, got $rc"
    [[ "$(cat "$dir/data/restore/last-run.json")" == "$before" ]] || fail "the late-lock collision replaced last-run.json"
    [[ ! -s "$dir/launch.log" ]] || fail "the collision launched something"
    rm -rf "$dir/data/restore/.restore.lock"
    # The early record for exit 75 is `locked`, not `failed`; without the lock it writes nothing.
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        export CCTRL_DATA_DIR="$dir/data"
        _RS_HAVE_LOCK=false; _restore_record_early run-x 75 false
        [[ "$(cat "$dir/data/restore/last-run.json")" == "$before" ]] || exit 3
        _RS_HAVE_LOCK=true; _restore_record_early run-x 75 false
        [[ "$(jq -r .outcome "$dir/data/restore/last-run.json")" == locked ]] || exit 4
    ) || fail "early record at 75 (exit $?)"
    echo "ok: runs without the lock never write last-run.json; a collision is locked (75)"
}

test_restore_status_shows_the_running_runs_start() {
    # N-c: while a run holds the lock, `status` reports ITS started_at, not the previous run's.
    local dir="$TMPDIR/restore-status-running" out holder
    _restore_fixture "$dir"
    mkdir -p "$dir/data/restore/.restore.lock"
    sleep 60 & holder=$!
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; date +%s > "$dir/data/restore/.restore.lock/created"
    printf 'cur-run\n' > "$dir/data/restore/.restore.lock/run_id"; printf '2026-11-15T10:00:00Z\n' > "$dir/data/restore/.restore.lock/started_at"
    printf '%s\n' '{"run_id":"old-run","outcome":"complete","exit_code":0,"boot":true,"started_at":"2026-11-01T01:00:00Z","finished_at":"2026-11-01T01:05:00Z","result_counts":{},"results":[],"source_snapshot":{}}' > "$dir/data/restore/last-run.json"
    out="$(CCTRL_DATA_DIR="$dir/data" "$ROOT/cctrl" session restore status --json 2>&1)" || { kill "$holder" 2>/dev/null; fail "status failed: $out"; }
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    jq -e '.current_run.run_id == "cur-run" and .current_run.started_at == "2026-11-15T10:00:00Z" and .started_at == "2026-11-01T01:00:00Z"' <<< "$out" >/dev/null \
        || fail "status does not expose the running run's start: $out"
    out="$(CCTRL_DATA_DIR="$dir/data" "$ROOT/cctrl" session restore status --json 2>&1)"
    jq -e '.current_run == null' <<< "$out" >/dev/null || fail "no run is in progress but current_run is set: $out"
    echo "ok: status exposes the current run's started_at"
}

test_restore_lock_staleness_follows_the_boot_id() {
    # N-d: a lock carrying a boot id is stale when the id differs from this boot's, whatever the
    # clocks say; the same id is never stale even when the boot time moved past its creation.
    local dir="$TMPDIR/restore-lock-bootid" out rc=0 holder now
    _restore_boot_fixture "$dir"
    now="$(date +%s)"
    sleep 60 & holder=$!
    mkdir -p "$dir/data/restore/.restore.lock"
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; date +%s > "$dir/data/restore/.restore.lock/created"
    printf 'old-run\n' > "$dir/data/restore/.restore.lock/run_id"; printf 'aaaaaaaa-0000-0000-0000-000000000001\n' > "$dir/data/restore/.restore.lock/boot_id"
    out="$(CCTRL_FAKE_BOOT_UUID=bbbbbbbb-0000-0000-0000-000000000002 CCTRL_FAKE_BOOTTIME=$(( now - 5000 )) _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || { kill "$holder" 2>/dev/null; fail "a lock from another boot id must be stolen (rc=$rc): $(jq -c '[.outcome,.error]' <<< "$out")"; }
    # Same boot id, boot time stepped past the lock's creation: still a live lock.
    local dir2="$TMPDIR/restore-lock-bootid-same"
    _restore_boot_fixture "$dir2"
    mkdir -p "$dir2/data/restore/.restore.lock"
    printf '%s\n' "$holder" > "$dir2/data/restore/.restore.lock/pid"; printf '%s\n' "$(( now - 100 ))" > "$dir2/data/restore/.restore.lock/created"
    printf 'live-run\n' > "$dir2/data/restore/.restore.lock/run_id"; printf 'bbbbbbbb-0000-0000-0000-000000000002\n' > "$dir2/data/restore/.restore.lock/boot_id"
    rc=0; out="$(CCTRL_FAKE_BOOT_UUID=bbbbbbbb-0000-0000-0000-000000000002 CCTRL_FAKE_BOOTTIME=$(( now - 50 )) _restore_run "$dir2" --boot --json 2>/dev/null)" || rc=$?
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    [[ "$rc" -eq 75 && ! -s "$dir2/launch.log" ]] || fail "a live lock of this boot id was stolen after a clock step (rc=$rc)"
    # A new lock records the boot id.
    local dir3="$TMPDIR/restore-lock-bootid-written"
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        export CCTRL_DATA_DIR="$dir3/data"
        CCTRL_FAKE_BOOT_UUID=cccccccc-0000-0000-0000-000000000003 _restore_lock_acquire r1 600 || exit 3
        [[ "$(cat "$dir3/data/restore/.restore.lock/boot_id")" == cccccccc-0000-0000-0000-000000000003 ]] || exit 4
    ) || fail "the lock does not record the boot id (exit $?)"
    echo "ok: lock staleness follows the boot id"
}

test_restore_lock_judged_by_holders_max_age() {
    # zv3_g / zv3_h: a live holder within ITS OWN recorded max age is never stolen, by a
    # non-boot --yes run or by the primary-down early record. An old lock without the field
    # falls back to 3300 s.
    local dir="$TMPDIR/restore-holder-age" out rc=0 holder now bid
    _restore_boot_fixture "$dir"
    now="$(date +%s)"; bid=bbbbbbbb-0000-0000-0000-000000000002
    sleep 60 & holder=$!
    mkdir -p "$dir/data/restore/.restore.lock"
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; printf '%s\n' "$(( now - 1600 ))" > "$dir/data/restore/.restore.lock/created"
    printf 'boot-run\n' > "$dir/data/restore/.restore.lock/run_id"; printf '%s\n' "$bid" > "$dir/data/restore/.restore.lock/boot_id"
    printf '3300\n' > "$dir/data/restore/.restore.lock/max_age"
    out="$(CCTRL_FAKE_BOOT_UUID=$bid CCTRL_FAKE_BOOTTIME=$(( now - 5000 )) _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 && ! -s "$dir/launch.log" && -d "$dir/data/restore/.restore.lock" ]] || { kill "$holder" 2>/dev/null; fail "zv3_h: a non-boot --yes run stole a live boot lock (rc=$rc)"; }
    # Same lock without the max_age field: the 3300 s fallback still protects it.
    rm -f "$dir/data/restore/.restore.lock/max_age"
    rc=0; out="$(CCTRL_FAKE_BOOT_UUID=$bid CCTRL_FAKE_BOOTTIME=$(( now - 5000 )) _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 && ! -s "$dir/launch.log" ]] || { kill "$holder" 2>/dev/null; fail "a lock without max_age was stolen inside the fallback (rc=$rc)"; }
    # zv3_g: primary tmux down, live holder: exit 69, nothing written, lock untouched.
    cat > "$dir/bin/tmux" <<'SH'
#!/usr/bin/env bash
exit 1
SH
    chmod +x "$dir/bin/tmux"
    printf '3300\n' > "$dir/data/restore/.restore.lock/max_age"
    rm -f "$dir/data/restore/last-run.json"
    rc=0; out="$(CCTRL_TMUX_SERVER="$dir/dead.sock" CCTRL_FAKE_BOOT_UUID=$bid CCTRL_FAKE_BOOTTIME=$(( now - 5000 )) _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    [[ "$rc" -eq 69 ]] || fail "zv3_g: primary down must still exit 69 (rc=$rc)"
    [[ -d "$dir/data/restore/.restore.lock" && "$(cat "$dir/data/restore/.restore.lock/run_id")" == boot-run ]] || fail "zv3_g: the live holder's lock was taken or removed"
    [[ ! -e "$dir/data/restore/last-run.json" ]] || fail "zv3_g: the primary-down path wrote last-run.json over a live run"
    # The lock records the taker's max age.
    local dir3="$TMPDIR/restore-lock-maxage-written"
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        export CCTRL_DATA_DIR="$dir3/data"
        _restore_lock_acquire r1 3300 || exit 3
        [[ "$(cat "$dir3/data/restore/.restore.lock/max_age")" == 3300 ]] || exit 4
    ) || fail "the lock does not record its max age (exit $?)"
    echo "ok: lock staleness is judged by the holder's recorded max age"
}

test_restore_lock_max_age_capped_and_createdless_lock_consistent() {
    # N4-1: a recorded max age (a CCTRL_RESTORE_TIMEOUT=0 holder writes a year, or a
    # digit string that wraps bash) is clamped to a day. N4-2: a lock dir with a live pid
    # but no created file is judged the same by status (live), busy and acquire (held),
    # by the dir mtime, not "unfinished" in one place and held in the others.
    local dir="$TMPDIR/restore-n4" old
    mkdir -p "$dir/data/restore"
    old="$(date -v-2H +%Y%m%d%H%M 2>/dev/null || date -d '2 hours ago' +%Y%m%d%H%M)"
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        export CCTRL_DATA_DIR="$dir/data"
        lock="$dir/data/restore/.restore.lock"
        mkdir -p "$lock"
        for pair in "31536000:86400" "99999999999999999999:86400" "86400:86400" "4000:4000" "0:3300" "x:3300"; do
            printf '%s\n' "${pair%%:*}" > "$lock/max_age"
            [[ "$(_restore_lock_holder_max_age "$lock")" == "${pair##*:}" ]] || { echo "max_age ${pair%%:*} -> $(_restore_lock_holder_max_age "$lock"), want ${pair##*:}"; exit 3; }
        done
        rm -f "$lock/max_age"
        [[ "$(_restore_lock_holder_max_age "$lock")" == 3300 ]] || { echo "missing max_age is not 3300"; exit 3; }
        # pid but no created, fresh dir mtime: live and busy and not stealable.
        printf '%s\n' "$$" > "$lock/pid"
        _restore_lock_live "$lock" || { echo "createdless fresh lock not live"; exit 4; }
        _restore_busy || { echo "createdless fresh lock not busy"; exit 5; }
        _restore_lock_acquire r2 3300 && { echo "createdless fresh lock was taken"; exit 6; }
        # pid but no created, dir mtime older than the holder max age: stale everywhere.
        touch -t "$old" "$lock"
        _restore_lock_live "$lock" && { echo "createdless old lock still live"; exit 7; }
        _restore_busy && { echo "createdless old lock still busy"; exit 8; }
        _restore_lock_acquire r3 3300 || { echo "createdless old lock not stolen"; exit 9; }
        exit 0
    ) || fail "N4 lock helpers (exit $?)"
    echo "ok: recorded lock max age is capped; a created-less lock reads the same everywhere"
}

test_restore_status_current_run_from_lock() {
    # N-2: boot run "running" always comes with current_run (from the live lock); without a
    # live holder it is "unfinished".
    local dir="$TMPDIR/restore-status-cur" out holder bid=bbbbbbbb-0000-0000-0000-000000000002
    _restore_fixture "$dir"
    mkdir -p "$dir/data/restore/.restore.lock"
    printf '%s\n' '{"run_id":"old","outcome":"complete","exit_code":0,"boot":true,"started_at":"2026-11-01T01:00:00Z","finished_at":"2026-11-01T01:05:00Z","result_counts":{},"results":[],"source_snapshot":{}}' > "$dir/data/restore/last-run.json"
    printf '{}\n' > "$dir/data/restore/boot-$bid.json"
    sleep 60 & holder=$!
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; date +%s > "$dir/data/restore/.restore.lock/created"
    printf 'cur\n' > "$dir/data/restore/.restore.lock/run_id"; printf '2026-11-15T10:00:00Z\n' > "$dir/data/restore/.restore.lock/started_at"
    printf '%s\n' "$bid" > "$dir/data/restore/.restore.lock/boot_id"; printf '3300\n' > "$dir/data/restore/.restore.lock/max_age"
    out="$(CCTRL_FAKE_BOOT_UUID=$bid CCTRL_DATA_DIR="$dir/data" "$ROOT/cctrl" session restore status --json 2>&1)"
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    jq -e --argjson p "$holder" '.boot_run == "running" and .current_run.pid == $p and .current_run.boot_id == "'"$bid"'" and .current_run.max_age_seconds == 3300' <<< "$out" >/dev/null || fail "live lock: current_run incomplete: $out"
    out="$(CCTRL_FAKE_BOOT_UUID=$bid CCTRL_DATA_DIR="$dir/data" "$ROOT/cctrl" session restore status --json 2>&1)"
    jq -e '.boot_run == "unfinished" and .current_run == null' <<< "$out" >/dev/null || fail "dead holder: must not be running with null current_run: $out"
    echo "ok: status never shows running with a null current_run"
}

test_restore_boot_id_is_the_session_uuid() {
    # SF5: the boot id is kern.bootsessionuuid, so a clock correction (a new boot-time second)
    # in the middle of a boot does not lose the boot state.
    local dir="$TMPDIR/restore-boot-uuid" out rc=0
    _restore_boot_fixture "$dir"
    CCTRL_FAKE_BOOT_UUID=11111111-2222-3333-4444-555555555555 CCTRL_FAKE_BOOTTIME=1780000000 _restore_run "$dir" --boot --quiet >/dev/null 2>&1 || fail "first run failed"
    [[ -s "$dir/data/restore/boot-11111111-2222-3333-4444-555555555555.json" ]] || fail "the state is not keyed on the session uuid: $(ls "$dir/data/restore")"
    : > "$dir/launch.log"
    out="$(CCTRL_FAKE_BOOT_UUID=11111111-2222-3333-4444-555555555555 CCTRL_FAKE_BOOTTIME=1780000001 _restore_run "$dir" --boot --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$dir/launch.log" ]] || fail "a boot-time step lost the state: a second run launched (rc=$rc): $(cat "$dir/launch.log")"
    assert_contains "$out" "already completed for boot 11111111-2222-3333-4444-555555555555"
    # No uuid: fall back to the seconds, and the run log says so.
    local dir2="$TMPDIR/restore-boot-uuid-none"
    _restore_boot_fixture "$dir2"
    CCTRL_FAKE_BOOT_UUID='' CCTRL_FAKE_BOOTTIME=1780000000 _restore_run "$dir2" --boot --quiet >/dev/null 2>&1 || fail "fallback run failed"
    [[ -s "$dir2/data/restore/boot-1780000000.json" ]] || fail "no fallback state file: $(ls "$dir2/data/restore")"
    grep -q '"boot_id_source":"epoch"' "$dir2/data/restore/restore.log" || fail "the fallback is not in the run log"
    echo "ok: the boot id is the boot session uuid, with a logged fallback"
}

test_restore_fm_failing_twice_is_partial_not_failed() {
    # N1 (D4): the fleet manager failing twice still restores the rest: exit 75, partial.
    local dir="$TMPDIR/restore-fm-fails" out rc=0
    _restore_boot_fixture "$dir"
    out="$(CCTRL_RESTORE_GATE_POLL=1 CCTRL_RESTORE_FAKE_FAIL="conv-ddd-444:5" _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a fleet manager that fails twice must give 75, got $rc"
    [[ "$(grep -c -- '-r conv-ddd-444 ' "$dir/launch.log")" -eq 2 ]] || fail "the fleet manager is tried twice: $(cat "$dir/launch.log")"
    [[ "$(grep -vc -- 'conv-ddd-444' "$dir/launch.log")" -eq 3 ]] || fail "the other rows must still launch: $(cat "$dir/launch.log")"
    jq -e '.outcome == "partial" and any(.results[]; .provider_task_id=="conv-ddd-444" and .result=="failed" and .phase=="fm") and .fm.result=="failed"' <<< "$out" >/dev/null \
        || fail "the fleet manager failure is not named: $(jq -c '[.outcome,.fm]' <<< "$out")"
    echo "ok: a fleet manager that fails twice leaves the run partial"
}

test_health_check_boot_unrecognized_picker_needs_human() {
    # N2: under --boot only the exact D7 picker auto-answers; the generic preselected-Enter
    # rule must not fire for an unrecognized picker.
    local out
    out="$(
        source "$ROOT/lib/health-check-patterns.sh"
        _hc_patterns_for_agent claude
        for i in "${!HC_LABEL[@]}"; do [[ "${HC_LABEL[$i]}" == conversation-picker ]] && printf 'plain=%s\n' "${HC_ACTION[$i]}"; done
        CCTRL_HC_AUTO_RESUME_SUMMARY=1 _hc_patterns_for_agent claude
        for i in "${!HC_LABEL[@]}"; do [[ "${HC_LABEL[$i]}" == conversation-picker ]] && printf 'boot=%s\n' "${HC_ACTION[$i]}"; done
        true
    )"
    assert_contains "$out" "plain=auto-dismiss"
    assert_contains "$out" "boot=needs-human"
    echo "ok: under --boot an unrecognized picker ends needs-human"
}

test_restore_boot_refuses_when_the_lock_cannot_be_taken() {
    # N3: --boot never runs unlocked.
    local dir="$TMPDIR/restore-boot-nolock" out rc=0
    _restore_boot_fixture "$dir"
    mkdir -p "$dir/data"; : > "$dir/data/restore"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 1 && ! -s "$dir/launch.log" ]] || fail "--boot without a lock must refuse with 1 and launch nothing (rc=$rc): $out"
    jq -e '.ok == false and (.error | contains("lock"))' <<< "$out" >/dev/null || fail "refusal reason missing: $out"
    echo "ok: --boot refuses to run without the lock"
}

test_restore_health_mark_only_marks_its_own_record() {
    # N4: the pre-launch mark touches a record only when its provider_task_id is the row's resume id.
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        FAKE_STATUS=ready; FAKE_ID='other-conv'
        _session_metadata_field() { case "$2" in health_status) printf '%s' "$FAKE_STATUS" ;; provider_task_id) printf '%s' "$FAKE_ID" ;; esac; return 0; }
        _session_update_metadata_field() { FAKE_STATUS="$3"; return 0; }
        _restore_health_mark TMUX--x conv-mine
        [[ "$FAKE_STATUS" == ready && "$_RR_HEALTH_MARKED" == false ]] || fail "a record of another conversation was marked or trusted"
        FAKE_ID='conv-mine'
        _restore_health_mark TMUX--x conv-mine
        [[ "$FAKE_STATUS" == pending-launch && "$_RR_HEALTH_MARKED" == true ]] || fail "the row's own record was not marked"
    ) || fail "health mark ownership"
    echo "ok: the health mark only touches the row's own conversation record"
}

test_restore_rerun_needs_boot_and_early_failures_are_visible() {
    # N5: --rerun without --boot is 64; a run that ends before it writes a run document
    # (here a 69 refusal) is visible to `restore status`.
    local dir="$TMPDIR/restore-early" out rc=0 st snaps
    _restore_boot_fixture "$dir"
    out="$(_restore_run "$dir" --yes --rerun 2>&1)" || rc=$?
    [[ "$rc" -eq 64 && ! -s "$dir/launch.log" ]] || fail "--rerun without --boot must give 64 (rc=$rc)"
    assert_contains "$out" "--rerun only applies with --boot"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    jq --arg t "$(_restore_iso_ago 2400)" '.generated_at=$t' "$dir/snapshots/latest.json" > "$snaps/latest.json"
    rc=0; CCTRL_RESTORE_RUN_ID=early-run-1 SR_FROM=latest CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 1)" _restore_run "$dir" --boot --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "setup: expected the 69 refusal, got $rc"
    st="$(CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 1)" "$ROOT/cctrl" session restore status --json)" || fail "status failed"
    jq -e '.found == true and .run_id == "early-run-1" and .outcome == "refused" and .exit_code == 69' <<< "$st" >/dev/null || fail "status does not show the refused run: $st"
    echo "ok: --rerun needs --boot; a run refused early is visible to status"
}

test_restore_auto_resume_summary_is_not_exported() {
    # N6: the variable is a plain variable in the launch subshell, so a tmux server started
    # from it never inherits it.
    ! grep -n 'export CCTRL_HC_AUTO_RESUME_SUMMARY' "$ROOT/cctrl" || fail "CCTRL_HC_AUTO_RESUME_SUMMARY is exported"
    local dir="$TMPDIR/restore-hc-env"
    _restore_boot_fixture "$dir"
    _restore_boot_run "$dir" --quiet >/dev/null 2>&1 || fail "boot restore failed"
    assert_contains "$(head -n 1 "$dir/launch.log.env")" "CCTRL_HC_AUTO_RESUME_SUMMARY=[1]"
    echo "ok: the boot picker switch is not exported"
}

_restore_many_fixture() { # dir workers: boot fixture with N live workers plus the fleet manager
    local dir="$1" n="$2"
    _restore_boot_fixture "$dir"
    jq --argjson n "$n" --arg host "$_SR_HOST_ID" '
      .tasks = ([.tasks[] | select(.provider_task_id == "conv-ddd-444")]
        + [range(0; $n) | {provider:"claude", provider_task_id:("conv-w-" + tostring), host_id:$host, origin:"cctrl", execution_runtime:"tmux",
            control_owner:"cctrl", lifecycle_state:"active", restore_strategy:"tmux-resume", registered_by_cctrl:true, launched_by_cctrl:true,
            tmux_session:("TMUX--w" + tostring), resume_identity_kind:"claude-session-id", resume_identity:("conv-w-" + tostring),
            cwd:"/Users/test/dev/w", purpose:"worker", display_label:("w" + tostring), agent:"claude", launch_flags:{}, last_active:"2026-08-05T11:00:00Z", live:true}])
      | .task_reference_count = (.tasks | length) | .catalogue_task_count = (.tasks | length)' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    jq --arg host "$_SR_HOST_ID" --slurpfile snap "$dir/snapshots/latest.json" '
      .rows = [$snap[0].tasks[] | {task_key:("provider:claude:" + $host + ":" + .provider_task_id), provider, provider_task_id, host_id:$host,
          origin:"cctrl", execution_runtime:"tmux", control_owner:"cctrl", lifecycle_state:"active", restore_strategy:"tmux",
          registered_by_cctrl:true, launched_by_cctrl:true, registration_provenance:[{source:"registry"}], launch_provenance:[{source:"launch-receipt"}],
          lineage:{forked_from_id:null,parent_thread_id:null,derived_root_id:null,derived_root_basis:null}, ownership_evidence:[], cwd, display_title:.display_label, tmux_session,
          action_capabilities:{tmux_attach:{supported:false,reason:"no-live-cctrl-tmux-owner"}}}]' \
        "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
}

test_restore_deferred_rows_restored_in_later_waves() {
    local dir="$TMPDIR/restore-waves" out rc=0
    _restore_many_fixture "$dir" 12
    _restore_sleep_stub "$dir" 'exit 0'
    out="$(CCTRL_RESTORE_MAX_ACTIVE=20 CCTRL_RESTORE_WAVE_SIZE=2 CCTRL_RESTORE_WAVE_PAUSE=1 CCTRL_RESTORE_TIMEOUT=600 _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "13 rows with a ceiling of 20 must all restore (rc=$rc): $(jq -c '.result_counts' <<< "$out")"
    [[ "$(_restore_spawn_count "$dir")" -eq 13 ]] || fail "expected 13 spawns, got $(_restore_spawn_count "$dir")"
    jq -e '.result_counts.deferred == 0 and .result_counts.restored == 13
        and ([.results[] | select(.phase | startswith("wave-")) | .phase] | unique | length) == 6
        and any(.results[]; .phase == "fm")' <<< "$out" >/dev/null || fail "waves wrong: $(jq -c '[.results[]|.phase]' <<< "$out")"
    echo "ok: rows past the first wave restore in later waves"
}

test_restore_ceiling_holds_then_releases() {
    local dir="$TMPDIR/restore-ceiling" out rc=0
    _restore_fixture "$dir"
    jq --arg host "$_SR_HOST_ID" '.rows += [range(1;5) | tostring | {provider:"claude", provider_task_id:("live-" + .), host_id:$host,
        origin:"cctrl", execution_runtime:"tmux", control_owner:"cctrl", lifecycle_state:"active", restore_strategy:"tmux",
        registered_by_cctrl:true, launched_by_cctrl:true, cwd:"/tmp", tmux_session:("TMUX--live" + .),
        action_capabilities:{tmux_attach:{supported:true}}}]' "$dir/catalogue.json" > "$dir/catalogue-live.json"
    cp "$dir/catalogue.json" "$dir/catalogue-free.json"
    cp "$dir/catalogue-live.json" "$dir/catalogue-now.json"
    # The first sleep frees the four live sessions (ceiling 4, so no room until then).
    _restore_sleep_stub "$dir" "cp '$dir/catalogue-free.json' '$dir/catalogue-now.json'"
    out="$(SR_CATALOGUE="$dir/catalogue-now.json" CCTRL_RESTORE_MAX_ACTIVE=4 CCTRL_RESTORE_WAVE_SIZE=2 CCTRL_RESTORE_WAVE_PAUSE=1 CCTRL_RESTORE_TIMEOUT=600 \
        _restore_run "$dir" --yes --json 2>"$dir/err")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "rows must wait for room and then restore (rc=$rc): $(cat "$dir/err")"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "expected all 4 rows to spawn after the ceiling cleared, got $(_restore_spawn_count "$dir")"
    assert_contains "$(cat "$dir/err")" "holding: live ceiling 4 reached"
    jq -e '.result_counts.deferred == 0' <<< "$out" >/dev/null || fail "nothing may be deferred: $(jq -c .result_counts <<< "$out")"
    echo "ok: the live ceiling holds the queue and then releases it"
}

test_restore_gate_waits_on_load() {
    local dir="$TMPDIR/restore-load" out rc=0
    _restore_boot_fixture "$dir"
    printf '55\n' > "$dir/load"
    _restore_sleep_stub "$dir" "printf '12\n' > '$dir/load'"
    out="$(CCTRL_FAKE_LOAD1='' CCTRL_FAKE_LOAD1_FILE="$dir/load" _restore_boot_run "$dir" --json 2>"$dir/err")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a busy box must delay the restore, not fail it (rc=$rc): $(cat "$dir/err")"
    assert_contains "$(cat "$dir/err")" "holding: load 55 > 40"
    _restore_log_has "$dir" '"event":"gate-hold"' || fail "no gate-hold event logged"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "all rows must restore once the load drops"
    jq -e 'any(.gates[]; .verdict=="hold" and .load1==55) and any(.gates[]; .verdict=="pass")' <<< "$out" >/dev/null || fail "gate samples not reported: $(jq -c .gates <<< "$out")"
    echo "ok: the gate waits while load is above the limit"
}

test_restore_gate_compressor_and_swapins() {
    local dir="$TMPDIR/restore-comp" out rc=0
    _restore_boot_fixture "$dir"
    # Compressed memory above the limit AND growing across the sample holds; flat does not.
    printf '30\n' > "$dir/comp"; printf '0\n' > "$dir/n"
    _restore_sleep_stub "$dir" "n=\$(cat '$dir/n'); printf '%s\n' \$((n+1)) > '$dir/n'; [ \"\$n\" = 0 ] && printf '35\n' > '$dir/comp'; exit 0"
    CCTRL_FAKE_COMPRESSED_PCT='' CCTRL_FAKE_COMPRESSED_PCT_FILE="$dir/comp" CCTRL_RESTORE_GATE_SAMPLE=5 _restore_boot_run "$dir" --quiet >/dev/null 2>"$dir/err" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "compressor hold must clear when the number stops growing (rc=$rc): $(cat "$dir/err")"
    _restore_log_has "$dir" 'compressed memory 35' || fail "growing compressor not held: $(cat "$dir/data/restore/restore.log")"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "rows must restore after the hold"
    # Flat at 30 % never holds.
    _restore_boot_fixture "$dir"; : > "$dir/launch.log"; rm -rf "$dir/data"
    printf '30\n' > "$dir/comp"; _restore_sleep_stub "$dir" 'exit 0'
    rc=0; CCTRL_FAKE_COMPRESSED_PCT='' CCTRL_FAKE_COMPRESSED_PCT_FILE="$dir/comp" CCTRL_RESTORE_GATE_SAMPLE=5 CCTRL_RESTORE_TIMEOUT=60 _restore_boot_run "$dir" --quiet >/dev/null 2>"$dir/err" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "a flat compressor must not hold (rc=$rc): $(cat "$dir/err")"
    # Swap-ins per second over the sample.
    _restore_boot_fixture "$dir"; : > "$dir/launch.log"; rm -rf "$dir/data"
    printf '0\n' > "$dir/swapins"; printf '0\n' > "$dir/n"
    _restore_sleep_stub "$dir" "n=\$(cat '$dir/n'); printf '%s\n' \$((n+1)) > '$dir/n'; [ \"\$n\" = 0 ] && printf '600\n' > '$dir/swapins'; exit 0"
    rc=0; CCTRL_FAKE_SWAPINS='' CCTRL_FAKE_SWAPINS_FILE="$dir/swapins" CCTRL_RESTORE_GATE_SAMPLE=5 _restore_boot_run "$dir" --quiet >/dev/null 2>"$dir/err" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "swap-in hold must clear (rc=$rc): $(cat "$dir/err")"
    _restore_log_has "$dir" 'swap-ins 120/s' || fail "swap-in rate not held: $(cat "$dir/data/restore/restore.log")"
    echo "ok: the gate holds on a growing compressor and on swap-ins, and only then"
}

test_restore_timeout_defers_rest() {
    local dir="$TMPDIR/restore-timeout" out rc=0 started="$SECONDS"
    _restore_boot_fixture "$dir"
    _restore_sleep_stub "$dir" 'exit 0'
    out="$(CCTRL_FAKE_LOAD1=90 CCTRL_RESTORE_TIMEOUT=60 CCTRL_RESTORE_GATE_POLL=30 _restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    (( SECONDS - started < 20 )) || fail "the run did not end by the virtual clock (took $(( SECONDS - started )) s)"
    [[ "$rc" -eq 75 ]] || fail "a timeout with rows still queued must give 75, got $rc: $out"
    [[ ! -s "$dir/launch.log" ]] || fail "nothing may launch under load 90: $(cat "$dir/launch.log")"
    jq -e '.outcome=="partial" and .result_counts.deferred == 4 and all(.results[] | select(.disposition=="restore"); .result=="deferred" and (.reason|contains("timeout after")) and (.reason|contains("load 90 > 40")))' <<< "$out" >/dev/null \
        || fail "deferred rows wrong: $(jq -c '[.results[]|{result,reason}]' <<< "$out")"
    echo "ok: a total timeout defers what is left and exits 75"
}

test_restore_unreadable_live_count_fails_closed() {
    local dir="$TMPDIR/restore-failclosed" out rc=0
    _restore_fixture "$dir"
    cp "$dir/catalogue.json" "$dir/catalogue-now.json"
    _restore_sleep_stub "$dir" "printf 'not json' > '$dir/catalogue-now.json'"
    out="$(SR_CATALOGUE="$dir/catalogue-now.json" CCTRL_RESTORE_WAVE_SIZE=2 CCTRL_RESTORE_WAVE_PAUSE=1 CCTRL_RESTORE_TIMEOUT=600 \
        _restore_run "$dir" --yes --json 2>"$dir/err")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "an unreadable live count must stop the run with 1, got $rc: $(cat "$dir/err")"
    [[ "$(_restore_spawn_count "$dir")" -eq 2 ]] || fail "only the first wave may have launched, got $(_restore_spawn_count "$dir")"
    assert_contains "$(cat "$dir/err")" "live session count could not be read"
    jq -e '.outcome=="failed" and .result_counts.deferred == 2' <<< "$out" >/dev/null || fail "stop not reported: $(jq -c '.outcome,.result_counts' <<< "$out")"
    echo "ok: an unreadable live count fails closed"
}

test_restore_failed_launch_retried_once() {
    local dir="$TMPDIR/restore-retry" out rc=0
    _restore_fixture "$dir"
    out="$(CCTRL_RESTORE_FAKE_FAIL="conv-bbb-222:1" _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a launch that works on the second try is a complete restore (rc=$rc): $out"
    [[ "$(grep -c -- '-r conv-bbb-222 ' "$dir/launch.log")" -eq 2 ]] || fail "expected exactly 2 attempts: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .provider_task_id=="conv-bbb-222" and .result=="restored" and .attempts==2)' <<< "$out" >/dev/null || fail "retry not reported: $out"
    : > "$dir/launch.log"; rc=0
    out="$(CCTRL_RESTORE_FAKE_FAIL="conv-bbb-222:5" _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "a row that fails twice is failed (1), got $rc"
    [[ "$(grep -c -- '-r conv-bbb-222 ' "$dir/launch.log")" -eq 2 ]] || fail "a failing row is tried twice and no more: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .provider_task_id=="conv-bbb-222" and .result=="failed" and .attempts==2)' <<< "$out" >/dev/null || fail "failure not reported: $out"
    echo "ok: a failed launch is retried once at the end of the queue"
}

test_snapshot_does_not_replace_latest_during_restore() {
    local bin="$TMPDIR/sl-bin" sdir="$TMPDIR/sl-sess" pdir="$TMPDIR/sl-proj" meta="$TMPDIR/sl-meta"
    local snapdir="$TMPDIR/sl-snapshots" ev="$TMPDIR/sl-ev" data="$TMPDIR/sl-data" holder
    mkdir -p "$snapdir" "$data/restore/.restore.lock"
    _snapshot_fixture "$bin" "$sdir" "$pdir" "$meta"
    _snapshot_v2_evidence "$ev"
    cat > "$snapdir/latest.json" <<'JSON'
{"schema_version":2,"task_reference_count":0,"tasks":[],"marker":"before"}
JSON
    sleep 30 & holder=$!
    printf '%s\n' "$holder" > "$data/restore/.restore.lock/pid"; date +%s > "$data/restore/.restore.lock/created"
    local out rc=0
    out="$(CCTRL_DATA_DIR="$data" _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "snapshot during a restore failed ($rc): $out"
    [[ "$(jq -r .marker "$snapdir/latest.json")" == before ]] || fail "latest.json was replaced while a restore holds the lock"
    assert_contains "$out" "restore is running"
    [[ -n "$(find "$snapdir" -maxdepth 1 -name '[0-9]*.json' -print | head -1)" ]] || fail "the capture was not kept in history"
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    # A dead holder is stale: the capture replaces latest.json again.
    printf '%s\n' "$holder" > "$data/restore/.restore.lock/pid"
    out="$(CCTRL_DATA_DIR="$data" _snapshot_run "$ev" "$bin" "$sdir" "$pdir" "$meta" "$snapdir" 2>&1)" || fail "snapshot after the restore failed: $out"
    [[ "$(jq -r '.marker // "none"' "$snapdir/latest.json")" == none ]] || fail "latest.json was not replaced once the lock was stale"
    echo "ok: a snapshot never replaces latest.json while a restore runs"
}

test_restore_boot_idempotent_second_run() {
    local dir="$TMPDIR/restore-idem" out rc=0
    _restore_boot_fixture "$dir"
    _restore_boot_run "$dir" --quiet >/dev/null 2>&1 || fail "first boot restore failed"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "first run must restore 4"
    : > "$dir/launch.log"
    out="$(_restore_boot_run "$dir" --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$dir/launch.log" ]] || fail "second run in the same boot must do nothing (rc=$rc): $out"
    assert_contains "$out" "already completed for boot 1780000000"
    jq -e '.ok == true and .outcome == "complete" and .already_completed == true' <<< "$out" >/dev/null || fail "already-completed document wrong: $out"
    # --rerun ignores the stored row results but keeps the pinned source.
    out="$(_restore_boot_run "$dir" --rerun --json 2>/dev/null)" || rc=$?
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "--rerun must ask the planner again, got $(_restore_spawn_count "$dir") spawns"
    # A partial boot: rows restored once are never resurrected by the next run, a skipped row stays skipped.
    local dir2="$TMPDIR/restore-idem2"
    _restore_boot_fixture "$dir2"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir2/snapshots/latest.json" > "$dir2/snap.tmp" && mv "$dir2/snap.tmp" "$dir2/snapshots/latest.json"
    rc=0; _restore_boot_run "$dir2" --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 && "$(_restore_spawn_count "$dir2")" -eq 3 ]] || fail "first partial run: rc=$rc spawns=$(_restore_spawn_count "$dir2")"
    : > "$dir2/launch.log"; rc=0
    out="$(_restore_boot_run "$dir2" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 && ! -s "$dir2/launch.log" ]] || fail "second partial run must launch nothing and stay 75 (rc=$rc): $(cat "$dir2/launch.log")"
    jq -e '.result_counts.restored == 3 and .result_counts.conflict == 1' <<< "$out" >/dev/null || fail "second partial run counts: $(jq -c .result_counts <<< "$out")"
    echo "ok: a second boot run does nothing more; rerun and partial states behave"
}

test_restore_lock_held_exit_75() {
    local dir="$TMPDIR/restore-lock" out rc=0 holder
    _restore_boot_fixture "$dir"
    mkdir -p "$dir/data/restore/.restore.lock"
    sleep 30 & holder=$!
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; date +%s > "$dir/data/restore/.restore.lock/created"; printf 'other-run\n' > "$dir/data/restore/.restore.lock/run_id"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    [[ "$rc" -eq 75 && ! -s "$dir/launch.log" ]] || fail "a held lock must give 75 and launch nothing (rc=$rc)"
    jq -e '.outcome == "locked" and .exit_code == 75 and .holder.run_id == "other-run"' <<< "$out" >/dev/null || fail "locked document wrong: $out"
    # A pid-only lock (no created file): the refusal shows the same created time the lock checks use (dir mtime), not empty.
    mkdir -p "$dir/data/restore/.restore.lock"
    sleep 30 & holder=$!
    printf '%s\n' "$holder" > "$dir/data/restore/.restore.lock/pid"; rm -f "$dir/data/restore/.restore.lock/created"
    rc=0; out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
    jq -e '.exit_code == 75 and (.holder.created | tostring | test("^[0-9]+$"))' <<< "$out" >/dev/null || fail "pid-only lock refusal shows no created time: $out"
    # A dead pid is a stale lock: stolen, and the run proceeds.
    rc=0; out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "a stale lock must be taken over (rc=$rc): $out"
    [[ ! -d "$dir/data/restore/.restore.lock" ]] || fail "the lock was not released"
    echo "ok: a held lock exits 75 and a stale one is taken over"
}

test_restore_log_and_status() {
    local dir="$TMPDIR/restore-status" out rc=0 mode run_id
    _restore_boot_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "mixed run should be partial, got $rc"
    run_id="$(jq -r .run_id <<< "$out")"
    _restore_log_has "$dir" '"event":"run-start"' || fail "no run-start event"
    _restore_log_has "$dir" '"event":"run-end"' || fail "no run-end event"
    [[ "$(jq -S . "$dir/data/restore/runs/$run_id.json")" == "$(jq -S . <<< "$out")" ]] || fail "the run file differs from the --json document"
    cmp -s "$dir/data/restore/last-run.json" "$dir/data/restore/runs/$run_id.json" || fail "last-run.json is not the newest run"
    for f in "$dir/data/restore/restore.log" "$dir/data/restore/last-run.json" "$dir/data/restore/runs/$run_id.json" "$dir/data/restore/boot-1780000000.json"; do
        mode="$(stat -f %Lp "$f" 2>/dev/null || stat -c %a "$f")"
        [[ "$mode" == 600 ]] || fail "$f is mode $mode, want 600"
    done
    local st
    st="$(CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME=1780000000 "$ROOT/cctrl" session restore status --json)" || fail "restore status failed"
    jq -e --arg run "$run_id" '.found == true and .run_id == $run and .outcome == "partial" and .result_counts.restored == 3 and .result_counts.conflict == 1
        and .run_is_this_boot == true and .boot_run == "partial" and (.rows_not_back | length) == 1' <<< "$st" >/dev/null || fail "status json wrong: $st"
    st="$(CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME=1780000000 "$ROOT/cctrl" session restore status)"
    assert_contains "$st" "outcome partial, exit 75"
    assert_contains "$st" "[skipped] TMUX--cctrl"
    assert_contains "$st" "this boot (1780000000): partial"
    st="$(CCTRL_DATA_DIR="$dir/empty" CCTRL_FAKE_BOOTTIME=1780000000 "$ROOT/cctrl" session restore status --json)"
    jq -e '.found == false and .boot_run == "missing"' <<< "$st" >/dev/null || fail "empty status wrong: $st"
    [[ ! -e "$dir/empty/restore" ]] || fail "status created files"
    echo "ok: the run log, run files, state and status agree and are private"
}

test_restore_boot_inside_session_requires_background() {
    local dir="$TMPDIR/restore-bg" out rc=0
    _restore_boot_fixture "$dir"
    out="$(CCTRL_SESSION_NAME=TMUX--ms--fm _restore_boot_run "$dir" --json 2>"$dir/err")" || rc=$?
    [[ "$rc" -eq 64 && ! -s "$dir/launch.log" ]] || fail "--boot inside a session without --background must give 64 (rc=$rc)"
    assert_contains "$(cat "$dir/err")" "--background"
    jq -e '.exit_code == 64' <<< "$out" >/dev/null || fail "refusal document wrong: $out"
    rc=0; : > "$dir/bg.log"
    out="$(CCTRL_SESSION_NAME=TMUX--ms--fm CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" _restore_boot_run "$dir" --background --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && ! -s "$dir/launch.log" ]] || fail "--background must return at once without launching (rc=$rc)"
    jq -e '.ok == true and .outcome == "background" and (.run_id | length) > 4' <<< "$out" >/dev/null || fail "background document wrong: $out"
    assert_contains "$(cat "$dir/bg.log")" "--boot"
    assert_not_contains "$(cat "$dir/bg.log")" "--background"
    assert_contains "$(cat "$dir/bg.log")" "run_id=$(jq -r .run_id <<< "$out")"
    echo "ok: --boot inside a session needs --background, which re-runs detached"
}

test_restore_help_documents_boot() {
    local out
    out="$("$ROOT/cctrl" session restore --help)"
    assert_contains "$out" "--boot        boot-time restore:"
    assert_contains "$out" "restore status"
    assert_contains "$out" "75 partial or locked"
    assert_contains "$out" "CCTRL_RESTORE_MAX_ACTIVE (20)"
    echo "ok: restore --help documents --boot, status, the gates and the exit codes"
}

test_restore_launch_env_scrubbed() {
    local dir="$TMPDIR/restore-scrub"
    _restore_fixture "$dir"
    TMUX=/tmp/fake,1,0 CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_NAME=TMUX--ms--caller _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    [[ "$(wc -l < "$dir/launch.log.env" | tr -d ' ')" -eq 4 ]] || fail "expected one env record per launch: $(cat "$dir/launch.log.env")"
    ! grep -q . <<< "$(grep -v 'TMUX=\[\] CCTRL_TMUX_CONTEXT=\[\] CCTRL_SESSION_NAME=\[\]' "$dir/launch.log.env")" || fail "a launch inherited the caller's session identity: $(cat "$dir/launch.log.env")"
    assert_contains "$(head -n 1 "$dir/launch.log.env")" "CCTRL_HC_AUTO_RESUME_SUMMARY=[]"
    echo "ok: every launch runs with the caller's session identity removed"
}

test_restore_no_inline_structural() {
    # No restore code path may launch inline or exec: only detached launches.
    local body fn
    body="$(awk '/^(_session_restore|_session_restore_core|_restore_[a-z_]*)\(\) \{/{p=1} p{print} /^}/{p=0}' "$ROOT/cctrl" | grep -v '^[[:space:]]*#')"
    [[ -n "$body" ]] || fail "could not extract the restore functions"
    for fn in '--foreground' 'cmd_start' '_shortcut_jump' 'exec ' '--no-tmux'; do
        if grep -q -- "$fn" <<<"$body"; then fail "a restore function contains '$fn': $(grep -n -- "$fn" <<<"$body" | head -3)"; fi
    done
    grep -q -- '--force' <<<"$(grep -v 'force-host\|force_host' <<<"$body")" && fail "a restore function passes --force"
    grep -Eq 'send-keys|paste-buffer|load-buffer|capture-pane' <<<"$body" && fail "a restore function infers from the pane"
    echo "ok: no restore function can launch inline"
}

test_restore_tmux_primary_down_69() {
    local dir="$TMPDIR/restore-primary" out rc=0
    _restore_fixture "$dir"
    cat > "$dir/bin/tmux" <<'SH'
#!/usr/bin/env bash
exit 1
SH
    chmod +x "$dir/bin/tmux"
    out="$(CCTRL_TMUX_SERVER="$dir/dead.sock" _restore_run "$dir" --yes --json 2>"$dir/err")" || rc=$?
    [[ "$rc" -eq 69 && ! -s "$dir/launch.log" ]] || fail "a dead primary must give 69 before anything launches (rc=$rc): $(cat "$dir/err")"
    assert_contains "$(cat "$dir/err")" "primary tmux server"
    jq -e '.outcome=="refused" and .exit_code==69' <<< "$out" >/dev/null || fail "refusal document wrong: $out"
    # A refused run plans, locks and logs nothing; it only leaves the status-visible refusal record.
    [[ ! -e "$dir/data/restore/.restore.lock" && ! -e "$dir/data/restore/restore.log" ]] || fail "a refused run must not lock or log"
    jq -e '.outcome=="refused" and .exit_code==69 and .results==[]' "$dir/data/restore/last-run.json" >/dev/null || fail "the refusal is not visible to status"
    echo "ok: a dead primary tmux server refuses the restore with 69"
}

test_restore_boot_targets_only_live_before() {
    local dir="$TMPDIR/restore-liveonly" out rc=0
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111" or .provider_task_id=="conv-bbb-222" or .provider_task_id=="conv-ddd-444")) |= (.live=true)' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "boot restore of live-before rows failed (rc=$rc): $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "boot must restore only the 3 live-before rows: $(cat "$dir/launch.log")"
    ! grep -q "conv-ccc-333" "$dir/launch.log" || fail "an inactive row was restored at boot"
    jq -e 'any(.results[]; .provider_task_id=="conv-ccc-333" and .result=="skipped" and .reason=="not live before boot")' <<< "$out" >/dev/null || fail "inactive row not reported: $out"
    : > "$dir/launch.log"; rm -rf "$dir/data"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "plain restore failed"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "plain --yes must keep restoring every candidate"
    echo "ok: --boot restores only what was live before the boot"
}

test_restore_boot_attention_only_from_live_before_rows() {
    local dir="$TMPDIR/restore-attn" out rc=0
    _restore_boot_fixture "$dir"
    # An old dead row with an ambiguous claim: informational at boot, a 75 otherwise.
    jq '.tasks += [{provider:"claude", provider_task_id:"conv-old", host_id:.host_id, origin:"cctrl", execution_runtime:"unknown", control_owner:"unknown",
          lifecycle_state:"unknown", restore_strategy:"tmux-resume", registered_by_cctrl:true, launched_by_cctrl:true, tmux_session:"TMUX--old",
          resume_identity:"conv-old", cwd:"/Users/test/dev/old", agent:"claude", live:false,
          recovery_reason:"ambiguous-tmux-claim: several open records claim a tmux name that is not live (x)"}]' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_boot_run "$dir" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a dead old row must not make a boot restore partial (rc=$rc): $(jq -c '.result_counts' <<< "$out")"
    rc=0; rm -rf "$dir/data"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 ]] || fail "outside --boot the same row still counts (75), got $rc"
    # A live-before ambiguous row counts at boot.
    jq '(.tasks[] | select(.provider_task_id=="conv-old")) |= (.live=true)' "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    rc=0; rm -rf "$dir/data"; : > "$dir/launch.log"
    _restore_boot_run "$dir" --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 75 ]] || fail "a live-before ambiguous row must give 75 at boot, got $rc"
    echo "ok: under --boot only rows live before the boot count toward the exit code"
}

test_restore_boot_after_days_off() {
    local dir="$TMPDIR/restore-daysoff" out rc=0 snaps
    _restore_boot_fixture "$dir"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    jq --arg t "$(_restore_iso_ago 72)" '.generated_at=$t' "$dir/snapshots/latest.json" > "$snaps/20260101T000000Z.json"
    cp "$snaps/20260101T000000Z.json" "$snaps/latest.json"
    # Three days old, boot one hour ago, cap one day: nothing is launched.
    out="$(CCTRL_RESTORE_BOOT_MAX_AGE=86400 CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 1)" SR_FROM=pre-boot _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 69 && ! -s "$dir/launch.log" ]] || fail "an old pre-boot snapshot must give 69 and launch nothing (rc=$rc): $out"
    jq -e '.outcome=="refused" and (.why|contains("older than"))' <<< "$out" >/dev/null || fail "refusal reason wrong: $out"
    # The same snapshot inside the cap proceeds.
    rc=0; out="$(CCTRL_RESTORE_BOOT_MAX_AGE=604800 CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 1)" SR_FROM=pre-boot _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "a snapshot inside the cap must restore (rc=$rc): $(jq -c .result_counts <<< "$out")"
    # An explicit path obeys the same cap, and --boot alone means pre-boot.
    rc=0; : > "$dir/launch.log"
    out="$(CCTRL_RESTORE_BOOT_MAX_AGE=86400 SR_FROM="$snaps/latest.json" _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "an explicit old path must obey the cap too (rc=$rc)"
    echo "ok: boot after days off refuses an old pre-boot snapshot"
}

test_restore_scratch_rm_is_canonical() {
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        local base="$TMPDIR/scratch-rm" outside="$TMPDIR/scratch-rm-outside"
        mkdir -p "$base/a/b" "$outside"
        TMPDIR="$base" _scratch_rm "$base/a/../../scratch-rm-outside"
        [[ -d "$outside" ]] || fail "a .. escape removed a directory outside TMPDIR"
        TMPDIR="$base" _scratch_rm "$base/a/b/.."
        [[ -d "$base/a" ]] || fail "a path ending in .. was removed"
        ln -s "$outside" "$base/link"
        TMPDIR="$base" _scratch_rm "$base/link"
        [[ -d "$outside" ]] || fail "a symlink was followed"
        TMPDIR="$base" _scratch_rm "$base/a/b"
        [[ ! -d "$base/a/b" ]] || fail "a plain scratch dir was not removed"
        TMPDIR="$base" _scratch_rm "$base"
        [[ -d "$base" ]] || fail "TMPDIR itself was removed"
    ) || fail "_scratch_rm canonical"
    echo "ok: scratch cleanup compares canonical paths"
}

test_health_check_resume_summary_picker() {
    # D7: the large-transcript picker needs a human everywhere except a boot restore.
    local i hit=""
    (
        source "$ROOT/lib/health-check-patterns.sh"
        _hc_patterns_for_agent claude
        for i in "${!HC_LABEL[@]}"; do [[ "${HC_LABEL[$i]}" == resume-summary ]] && hit="$i"; done
        [[ -n "$hit" ]] || fail "no resume-summary pattern"
        printf '%s\n' '  ❯ 1. Resume from summary (recommended)' '    2. Resume full session as-is' | grep -E "${HC_PATTERN[$hit]}" >/dev/null || fail "picker not matched"
        printf '%s\n' 'Next we could resume from summary of last week' | grep -E "${HC_PATTERN[$hit]}" >/dev/null && fail "prose matched the picker"
        [[ "${HC_ACTION[$hit]}" == needs-human ]] || fail "outside a boot restore the picker must need a human, got ${HC_ACTION[$hit]}"
        CCTRL_HC_AUTO_RESUME_SUMMARY=1 _hc_patterns_for_agent claude
        [[ "${HC_ACTION[$hit]}" == auto-select && "${HC_KEYS[$hit]}" == '1\. Resume from summary' ]] || fail "under --boot the picker must auto-select option 1"
        printf '%s\n' '❯ 1. Resume from summary (recommended)' | grep -E "^[[:space:]│|]*[❯›][[:space:]]+${HC_KEYS[$hit]}" >/dev/null || fail "the selected-line check would not see option 1"
        _hc_patterns_for_agent codex
        [[ "${#HC_PATTERN[@]}" -eq "${#HC_ACTION[@]}" && "${#HC_PATTERN[@]}" -eq "${#HC_HINT[@]}" ]] || fail "codex table arrays differ in length"
    ) || fail "resume-summary pattern"
    echo "ok: the resume-from-summary picker is auto-selected only for a boot restore"
}

test_snapshot_passes_projects_dir_for_tie_break() {
    # `session snapshot` hands its Claude projects dir to capture, so two open
    # records on a dead tmux name are settled by transcript activity.
    local root="$TMPDIR/snapshot-tiebreak" host="0123456789abcdef0123456789abcdef" out
    mkdir -p "$root/data" "$root/snapshots" "$root/projects/slug" "$root/meta"
    printf '%s\n' "$host" > "$root/data/host-id"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-09-24T10:00:00Z","source_cursor":"p","processes":[],"error":null}' > "$root/process.json"
    row() { printf '{"provider":"claude","provider_task_id":"%s","host_id":"%s","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"%s","tmux_session":"TMUX--dead","action_capabilities":{"tmux_attach":{"supported":false}}}' "$1" "$host" "$1"; }
    printf '{"schema_version":2,"host_id":"%s","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[%s,%s]}\n' "$host" "$(row older-1)" "$(row newer-1)" > "$root/catalogue.json"
    printf '[]\n' > "$root/sessions.json"
    : > "$root/projects/slug/older-1.jsonl"; : > "$root/projects/slug/newer-1.jsonl"
    touch -t 202601010000 "$root/projects/slug/older-1.jsonl"
    out="$(CCTRL_DATA_DIR="$root/data" CCTRL_HOST_ID_FILE="$root/data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" CCTRL_SESSION_METADATA_DIR="$root/meta" \
      CCTRL_CLAUDE_PROJECTS_DIR="$root/projects" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 \
      "$ROOT/cctrl" session snapshot --dir "$root/snapshots" --json)" || fail "snapshot failed: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--dead")] | length==1 and .[0].provider_task_id=="newer-1"
        and .[0].shadowed_task_ids==["older-1"] and .[0].tie_break.basis=="transcript-mtime" and .[0].tie_break.chosen=="newer-1"' <<< "$out" >/dev/null \
        || fail "the tie-break did not pick the newer transcript: $out"
    echo "ok: snapshot passes the Claude projects dir to the capture tie-break"
}

# --- plan 068: ownership-aware snapshot / restore --------------------------

test_snapshot_tmux_row_selection() {
    # Plan 070 S1: when several registry rows claim one tmux name, the live
    # session's own provider id picks the row; catalogue order never does.
    local root="$TMPDIR/snapshot-tmux-select" host="0123456789abcdef0123456789abcdef"
    mkdir -p "$root/data" "$root/snapshots"
    printf '%s\n' "$host" > "$root/data/host-id"
    cat > "$root/process.json" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-24T10:00:00Z","source_cursor":"p","processes":[],"error":null}
JSON
    row() { # id tmux attach
        printf '{"provider":"claude","provider_task_id":"%s","host_id":"%s","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"%s","tmux_session":"%s","action_capabilities":{"tmux_attach":{"supported":%s}}}' \
            "$1" "$host" "$1" "$2" "$3"
    }
    # Stale record listed FIRST so the old setdefault() would have picked it.
    cat > "$root/catalogue.json" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[
 $(row stale-1 TMUX--pick false), $(row live-1 TMUX--pick false),
 $(row old-a TMUX--mismatch false), $(row old-b TMUX--noid false), $(row old-c TMUX--noid false),
 $(row gone-1 TMUX--gone false),
 $(row ended-1 TMUX--dead1 false | jq -c '.lifecycle_state="closed" | .control_owner="unknown" | .execution_runtime="unknown"'), $(row active-1 TMUX--dead1 false),
 $(row open-a TMUX--dead2 false), $(row open-b TMUX--dead2 false),
 $(row app-x TMUX--dead3 false | jq -c '.control_owner="app" | .execution_runtime="app-server" | .restore_strategy="provider-managed"'), $(row cctrl-x TMUX--dead3 false)
]}
JSON
    mkdir -p "$root/meta"
    printf '{"tmux_session":"TMUX--dead1","launch_command":"cd /tmp && cctrl start --foreground --name TMUX--dead1 --model opus --profile work"}\n' > "$root/meta/legacy-dead1.json"
    cat > "$root/sessions.json" <<'JSON'
[{"name":"TMUX--pick","agent":"claude","session_id":"live-1","dir":"/tmp/x"},
 {"name":"TMUX--mismatch","agent":"claude","session_id":"brand-new","dir":"/tmp/x","control_owner":"cctrl","execution_runtime":"tmux","lifecycle_state":"active","registered_by_cctrl":true,"launched_by_cctrl":true},
 {"name":"TMUX--noid","agent":"claude","dir":"/tmp/x"}]
JSON
    local out
    out="$(CCTRL_DATA_DIR="$root/data" CCTRL_HOST_ID_FILE="$root/data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" \
      CCTRL_SESSION_METADATA_DIR="$root/meta" \
      CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$root/snapshots" --json)" \
      || fail "snapshot with shared tmux names failed: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--pick")] | length==1 and .[0].provider_task_id=="live-1"
           and .[0].resume_identity=="live-1" and .[0].shadowed_task_ids==["stale-1"]
           and .[0].recovery_action=="already-live"' <<< "$out" >/dev/null \
      || fail "snapshot did not pick the live row for a shared tmux name: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--mismatch")] | length==1 and .[0].control_owner=="unknown"
           and .[0].recovery_action=="unknown" and (.[0].recovery_reason|startswith("ambiguous-tmux-claim"))
           and .[0].shadowed_task_ids==["old-a"]' <<< "$out" >/dev/null \
      || fail "a stale-only tmux claim was not marked ambiguous: $out"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--noid")] | length==1 and .[0].control_owner=="unknown"
           and .[0].shadowed_task_ids==["old-b","old-c"]' <<< "$out" >/dev/null \
      || fail "several claims without a live id were not marked ambiguous: $out"
    # A cctrl/tmux/active record whose pane is gone is not already-live.
    jq -e '[.tasks[] | select(.provider_task_id=="gone-1")] | length==1 and .[0].live==false
           and .[0].recovery_action=="insufficient-evidence"' <<< "$out" >/dev/null \
      || fail "a dead cctrl/tmux/active record was labelled already-live: $out"
    # Names that are not live (after a reboot): an ended record never hides the
    # open one, and several open claims are ambiguous, never catalogue order.
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--dead1" and .provider_task_id=="active-1")] | length==1
           and .[0].control_owner=="cctrl" and .[0].recovery_action=="insufficient-evidence"' <<< "$out" >/dev/null \
      || fail "a closed record hid the open record of a dead tmux name: $out"
    jq -e 'any(.tasks[]; .provider_task_id=="ended-1" and .lifecycle_state=="closed")' <<< "$out" >/dev/null \
      || fail "the ended record of a dead tmux name was dropped"
    jq -e '[.tasks[] | select(.tmux_session=="TMUX--dead2")] | length==1 and .[0].provider_task_id=="open-a"
           and .[0].control_owner=="unknown" and (.[0].recovery_reason|startswith("ambiguous-tmux-claim"))
           and .[0].shadowed_task_ids==["open-b"]' <<< "$out" >/dev/null \
      || fail "several open claims on a dead tmux name were not ambiguous: $out"
    # Rows that are not live still carry their launch flags for replay.
    jq -e '[.tasks[] | select(.provider_task_id=="active-1")][0].launch_flags == {"model":"opus","profile":"work"}' <<< "$out" >/dev/null \
      || fail "a row that is not live lost its launch flags: $(jq -c '[.tasks[] | select(.provider_task_id=="active-1")][0].launch_flags' <<< "$out")"
    # An app-owned record does not claim a terminal, so it never makes the cctrl
    # record on the same dead name ambiguous.
    jq -e '[.tasks[] | select(.provider_task_id=="cctrl-x")][0] | .control_owner=="cctrl" and (.recovery_reason|startswith("ambiguous")|not)' <<< "$out" >/dev/null \
      || fail "an app-owned record made a cctrl record ambiguous: $out"
    echo "ok: snapshot picks the live row per tmux name, never lets catalogue order decide a dead name, and only labels live rows already-live"
}

test_snapshot_size_controls() {
    # Plan 070 S2: bounded labels, discovery-only rows summarised, history only
    # on change, retention caps, and a size guard that preserves last-known-good.
    local root="$TMPDIR/snapshot-size" host="0123456789abcdef0123456789abcdef" out rc big
    mkdir -p "$root/data" "$root/snapshots"
    printf '%s\n' "$host" > "$root/data/host-id"
    cat > "$root/process.json" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-24T10:00:00Z","source_cursor":"p","processes":[],"error":null}
JSON
    big="$(python3 -c 'print("x" * 5000)')"
    write_catalogue() { # $1 = purpose of the live session
        cat > "$root/catalogue.json" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[
 {"provider":"claude","provider_task_id":"live-1","host_id":"$host","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"Live","tmux_session":"TMUX--live","action_capabilities":{"tmux_attach":{"supported":true}}},
 {"provider":"codex","provider_task_id":"app-1","host_id":"$host","origin":"codex-app","execution_runtime":"app-server","control_owner":"app","lifecycle_state":"active","restore_strategy":"provider-managed","registered_by_cctrl":false,"launched_by_cctrl":false,"cwd":"/tmp/a","display_title":"$big","tmux_session":null},
 {"provider":"codex","provider_task_id":"seen-1","host_id":"$host","origin":"unknown","execution_runtime":"unknown","control_owner":"unknown","lifecycle_state":"unknown","restore_strategy":null,"registered_by_cctrl":false,"launched_by_cctrl":false,"cwd":"/tmp/s","display_title":"$big","tmux_session":null},
 {"provider":"codex","provider_task_id":"old-1","host_id":"$host","origin":"unknown","execution_runtime":"unknown","control_owner":"unknown","lifecycle_state":"archived","restore_strategy":null,"registered_by_cctrl":false,"launched_by_cctrl":false,"cwd":"/tmp/o","display_title":"old","tmux_session":null}
]}
JSON
        printf '[{"name":"TMUX--live","agent":"claude","session_id":"live-1","dir":"/tmp/x","purpose":"%s","last_active":"%s"}]\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$root/sessions.json"
    }
    snap() {
        CCTRL_DATA_DIR="$root/data" CCTRL_HOST_ID_FILE="$root/data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
          CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" \
          CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$root/snapshots" "$@"
    }
    history_count() { find "$root/snapshots" -name '20*.json' -type f | wc -l | tr -d ' '; }

    write_catalogue "first"
    out="$(snap --json)" || fail "size-controlled snapshot failed: $out"
    jq -e '
      .task_reference_count==2 and .catalogue_task_count==4 and
      .omitted_task_references=={"count":2,"by_provider_state":{"codex:archived":1,"codex:unknown":1}} and
      ([.tasks[] | select(.provider_task_id=="app-1")][0] | (.display_label|length)==200 and (.display_label_sha256|test("^[0-9a-f]{64}$")))' \
      <<< "$out" >/dev/null || fail "snapshot rows were not slimmed: $(jq -c '{task_reference_count,omitted_task_references}' <<< "$out")"
    [[ "$(jq -r '.tasks[] | select(.provider_task_id=="app-1") | .display_label_sha256' <<< "$out")" \
        == "$(printf '%s' "$big" | shasum -a 256 | awk '{print $1}')" ]] || fail "label hash does not identify the full title"
    [[ "$(history_count)" == 1 ]] || fail "first snapshot did not write one history file"

    # Unchanged restore-relevant content (only last_active moved): latest is
    # refreshed, no new history file.
    local first_generated; first_generated="$(jq -r '.generated_at' "$root/snapshots/latest.json")"
    sleep 1; write_catalogue "first"
    out="$(snap)" || fail "unchanged snapshot failed"
    assert_contains "$out" "unchanged; no history file"
    [[ "$(history_count)" == 1 ]] || fail "unchanged snapshot wrote a history file"
    [[ "$(jq -r '.generated_at' "$root/snapshots/latest.json")" != "$first_generated" ]] || fail "latest.json was not refreshed"

    # A restore-relevant change writes history again.
    sleep 1; write_catalogue "second"
    snap --quiet || fail "changed snapshot failed"
    [[ "$(history_count)" == 2 ]] || fail "changed snapshot did not write history"

    # Size guard: over the cap exits 69 and preserves latest/history.
    local latest_hash; latest_hash="$(shasum "$root/snapshots/latest.json" | awk '{print $1}')"
    sleep 1; write_catalogue "third"
    rc=0; CCTRL_SNAPSHOT_MAX_BYTES=100 snap --quiet 2>/dev/null || rc=$?
    [[ "$rc" -eq 69 ]] || fail "oversized snapshot did not exit 69 (rc=$rc)"
    [[ "$latest_hash" == "$(shasum "$root/snapshots/latest.json" | awk '{print $1}')" ]] || fail "oversized snapshot replaced latest"
    [[ "$(history_count)" == 2 ]] || fail "oversized snapshot wrote history"

    # Retention caps: newest-first window by count, then by bytes; the newest
    # history file and latest.json always survive.
    local caps="$root/caps" i
    mkdir -p "$caps"; printf '{}' > "$caps/latest.json"
    for i in 1 2 3 4 5; do printf '%0100d' 0 > "$caps/2026092${i}T000000Z.json"; done
    CCTRL_SNAPSHOT_HISTORY_MAX=3 cctrl_source_eval '_snapshot_retention_prune "$1"' "$caps"
    [[ "$(ls "$caps" | tr '\n' ' ')" == "20260923T000000Z.json 20260924T000000Z.json 20260925T000000Z.json latest.json " ]] \
        || fail "count cap kept the wrong files: $(ls "$caps" | tr '\n' ' ')"
    CCTRL_SNAPSHOT_HISTORY_MAX_BYTES=150 cctrl_source_eval '_snapshot_retention_prune "$1"' "$caps"
    [[ "$(ls "$caps" | tr '\n' ' ')" == "20260925T000000Z.json latest.json " ]] \
        || fail "byte cap kept the wrong files: $(ls "$caps" | tr '\n' ' ')"
    CCTRL_SNAPSHOT_HISTORY_MAX_BYTES=10 cctrl_source_eval '_snapshot_retention_prune "$1"' "$caps"
    [[ -f "$caps/20260925T000000Z.json" && -f "$caps/latest.json" ]] || fail "caps removed the newest history file or latest.json"
    # Age pruning never removes the newest history file, however old it is:
    # with history written only on change it is the last known state.
    local aged="$root/aged"
    mkdir -p "$aged"
    printf '{}' > "$aged/20260101T000000Z.json"; printf '{}' > "$aged/20260102T000000Z.json"
    touch -t 202601010000 "$aged/20260101T000000Z.json" "$aged/20260102T000000Z.json"
    cctrl_source_eval '_snapshot_retention_prune "$1"' "$aged"
    [[ "$(ls "$aged" | tr '\n' ' ')" == "20260102T000000Z.json " ]] \
        || fail "age pruning removed the newest history file or kept an old one: $(ls "$aged" | tr '\n' ' ')"
    echo "ok: snapshots are slim, write history only on change, cap retention, and refuse oversized captures"
}

test_snapshot_reboot_keeps_live_latest() {
    # Plan 070 D7: after a power cycle no tmux session is live but registry
    # rows survive. That capture must not replace a latest.json that had live
    # sessions (restore reads latest by default); it goes to history only.
    local root="$TMPDIR/snapshot-reboot" host="0123456789abcdef0123456789abcdef" out good
    mkdir -p "$root/data" "$root/snapshots"
    printf '%s\n' "$host" > "$root/data/host-id"
    cat > "$root/process.json" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-27T10:00:00Z","source_cursor":"p","processes":[],"error":null}
JSON
    write_state() { # $1 = tmux_attach supported (true = live, false = rebooted)
        cat > "$root/catalogue.json" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[
 {"provider":"claude","provider_task_id":"live-1","host_id":"$host","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"cwd":"/tmp/x","display_title":"Live","tmux_session":"TMUX--live","action_capabilities":{"tmux_attach":{"supported":$1}}}
]}
JSON
        if [[ "$1" == true ]]; then
            printf '[{"name":"TMUX--live","agent":"claude","session_id":"live-1","dir":"/tmp/x"}]\n' > "$root/sessions.json"
        else
            printf '[]\n' > "$root/sessions.json"
        fi
    }
    snap() {
        CCTRL_DATA_DIR="$root/data" CCTRL_HOST_ID_FILE="$root/data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$root/catalogue.json" \
          CCTRL_SNAPSHOT_SESSIONS_FILE="$root/sessions.json" CCTRL_SNAPSHOT_PROCESS_FILE="$root/process.json" \
          CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$root/snapshots" "$@"
    }
    history_count() { find "$root/snapshots" -name '20*.json' -type f | wc -l | tr -d ' '; }

    write_state true
    snap --quiet || fail "live snapshot failed"
    good="$(shasum "$root/snapshots/latest.json" | awk '{print $1}')"
    jq -e '[.tasks[] | select(.live == true)] | length == 1' "$root/snapshots/latest.json" >/dev/null || fail "fixture latest has no live session"

    sleep 1; write_state false
    out="$(snap)" || fail "post-reboot snapshot failed: $out"
    assert_contains "$out" "keeping latest.json with 1 live session(s)"
    [[ "$good" == "$(shasum "$root/snapshots/latest.json" | awk '{print $1}')" ]] || fail "post-reboot capture replaced the good latest.json"
    [[ "$(history_count)" == 2 ]] || fail "post-reboot capture was not kept in history"
    # Repeated post-reboot captures still leave latest alone and add no history.
    sleep 1; snap --quiet || fail "second post-reboot snapshot failed"
    [[ "$good" == "$(shasum "$root/snapshots/latest.json" | awk '{print $1}')" ]] || fail "a later post-reboot capture replaced latest.json"
    [[ "$(history_count)" == 2 ]] || fail "an unchanged post-reboot capture wrote history"

    # --allow-empty is the explicit override.
    sleep 1; snap --quiet --allow-empty || fail "--allow-empty snapshot failed"
    [[ "$good" != "$(shasum "$root/snapshots/latest.json" | awk '{print $1}')" ]] || fail "--allow-empty did not replace latest.json"

    # Once sessions are live again (e.g. restored), latest moves on normally.
    sleep 1; write_state true; snap --quiet || fail "live-again snapshot failed"
    jq -e '[.tasks[] | select(.live == true)] | length == 1' "$root/snapshots/latest.json" >/dev/null || fail "latest did not return to the live capture"
    echo "ok: a capture with no live sessions never replaces a latest.json that had them"
}

test_snapshot_ownership_policy() {
    local root="$TMPDIR/snapshot-ownership" data="$TMPDIR/snapshot-ownership/data"
    local snapshots="$TMPDIR/snapshot-ownership/snapshots" host="0123456789abcdef0123456789abcdef"
    local catalogue="$TMPDIR/snapshot-ownership/catalogue.json" sessions="$TMPDIR/snapshot-ownership/sessions.json"
    local process="$TMPDIR/snapshot-ownership/process.json" codex="$TMPDIR/snapshot-ownership/codex.json"
    local launch_log="$TMPDIR/snapshot-ownership/launch.log" before after out rc=0
    mkdir -p "$root" "$data" "$snapshots"
    printf '%s\n' "$host" > "$data/host-id"
    cat > "$process" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:00Z","source_cursor":"process-1","processes":[],"error":null}
JSON
    cat > "$catalogue" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[
 {"task_key":"provider:claude:$host:claude-1","provider":"claude","provider_task_id":"claude-1","host_id":"$host","origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux","registered_by_cctrl":true,"launched_by_cctrl":true,"registration_provenance":[{"source":"registry"}],"launch_provenance":[{"source":"launch-receipt"}],"lineage":{"forked_from_id":null,"parent_thread_id":null,"derived_root_id":null,"derived_root_basis":null},"ownership_evidence":[],"cwd":"/tmp/claude","display_title":"Claude owned","tmux_session":"TMUX--claude","action_capabilities":{"tmux_attach":{"supported":true,"reason":"available"}}},
 {"task_key":"provider:codex:$host:app-1","provider":"codex","provider_task_id":"app-1","host_id":"$host","origin":"codex-app","execution_runtime":"app-server","control_owner":"app","lifecycle_state":"active","restore_strategy":"provider-managed","registered_by_cctrl":false,"launched_by_cctrl":false,"registration_provenance":[],"launch_provenance":[],"lineage":{"forked_from_id":null,"parent_thread_id":null,"derived_root_id":null,"derived_root_basis":null},"ownership_evidence":[],"cwd":"/tmp/app","display_title":"Native app","tmux_session":null,"action_capabilities":{"tmux_attach":{"supported":false,"reason":"no-live-cctrl-tmux-owner"}}},
 {"task_key":"provider:codex:$host:released-1","provider":"codex","provider_task_id":"released-1","host_id":"$host","origin":"cctrl","execution_runtime":"app-server","control_owner":"app","lifecycle_state":"released","restore_strategy":"provider-managed","registered_by_cctrl":true,"launched_by_cctrl":true,"registration_provenance":[{"source":"registry"}],"launch_provenance":[{"source":"launch-receipt"}],"lineage":{"forked_from_id":null,"parent_thread_id":null,"derived_root_id":null,"derived_root_basis":null},"ownership_evidence":[],"cwd":"/tmp/released","display_title":"Released","tmux_session":null,"action_capabilities":{"tmux_attach":{"supported":false,"reason":"no-live-cctrl-tmux-owner"}}},
 {"task_key":"provider:codex:$host:unknown-1","provider":"codex","provider_task_id":"unknown-1","host_id":"$host","origin":"unknown","execution_runtime":"unknown","control_owner":"unknown","lifecycle_state":"unknown","restore_strategy":null,"registered_by_cctrl":false,"launched_by_cctrl":false,"registration_provenance":[],"launch_provenance":[],"lineage":{"forked_from_id":null,"parent_thread_id":null,"derived_root_id":null,"derived_root_basis":null},"ownership_evidence":[],"cwd":"/tmp/unknown","display_title":"Observed only","tmux_session":null,"action_capabilities":{"tmux_attach":{"supported":false,"reason":"unknown"}}}
]}
JSON
    cat > "$sessions" <<'JSON'
[{"name":"TMUX--claude","agent":"claude","session_id":"claude-1","dir":"/tmp/claude","purpose":"restore me","display_label":"Claude owned","last_active":"2026-09-17T09:59:00Z","registered_by_cctrl":true,"launched_by_cctrl":true,"origin":"cctrl","execution_runtime":"tmux","control_owner":"cctrl","lifecycle_state":"active","restore_strategy":"tmux"}]
JSON
    cat > "$codex" <<'JSON'
{"schema_version":1,"kind":"codex_reconcile_result_v1","records":[],"errors":[]}
JSON

    before="$(live_data_manifest)"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$catalogue" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$sessions" CCTRL_SNAPSHOT_PROCESS_FILE="$process" \
      CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 "$ROOT/cctrl" session snapshot --dir "$snapshots" --json)"
    jq -e --arg host "$host" '
      .schema_version==2 and .host_id==$host and .task_reference_count==3 and .restore_candidate_count==1 and
      .catalogue_task_count==4 and .omitted_task_references=={"count":1,"by_provider_state":{"codex:unknown":1}} and
      (.content_digest|test("^[0-9a-f]{64}$")) and ([.tasks[] | select(.provider_task_id=="unknown-1")] | length)==0 and
      .capture_quality.status=="complete" and
      ([.tasks[] | select(.provider_task_id=="app-1" and .recovery_action=="provider-managed")] | length)==1 and
      ([.tasks[] | select(.provider_task_id=="released-1" and .restore_strategy=="provider-managed")] | length)==1 and
      ([.tasks[] | select(.provider_task_id=="claude-1" and .restore_strategy=="tmux-resume" and .resume_identity_kind=="claude-session-id")] | length)==1' \
      <<< "$out" >/dev/null || fail "schema-v2 ownership snapshot is wrong: $out"
    [[ "$(shasum "$snapshots/latest.json" | awk '{print $1}')" == "$(find "$snapshots" -name '20*.json' -type f -exec shasum {} \; | head -1 | awk '{print $1}')" ]] \
      || fail "latest/history snapshot bytes differ"

    # A mandatory source failure is degraded/nonzero and preserves both files;
    # --allow-empty cannot weaken this quality gate.
    local latest_hash history_count degraded="$TMPDIR/snapshot-ownership/degraded.json"
    latest_hash="$(shasum "$snapshots/latest.json" | awk '{print $1}')"; history_count="$(find "$snapshots" -name '20*.json' | wc -l | tr -d ' ')"
    jq '.source_status.tmux="unavailable"' "$catalogue" > "$degraded"
    rc=0
    CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$degraded" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$sessions" CCTRL_SNAPSHOT_PROCESS_FILE="$process" \
      "$ROOT/cctrl" session snapshot --dir "$snapshots" --allow-empty --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "degraded snapshot did not exit 69 (rc=$rc)"
    [[ "$latest_hash" == "$(shasum "$snapshots/latest.json" | awk '{print $1}')" ]] || fail "degraded capture replaced latest"
    [[ "$history_count" == "$(find "$snapshots" -name '20*.json' | wc -l | tr -d ' ')" ]] || fail "degraded capture wrote history"

    # Partial mandatory-source enumeration is also degraded, even when the
    # aggregate source_status remains "available". It must preserve the same
    # last-known-good files rather than silently replacing them with omissions.
    jq '.source_errors += [{"source":"registry","status":"partial","error":"invalid-json:broken.json"}]' "$catalogue" > "$degraded"
    rc=0
    CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$degraded" \
      CCTRL_SNAPSHOT_SESSIONS_FILE="$sessions" CCTRL_SNAPSHOT_PROCESS_FILE="$process" \
      "$ROOT/cctrl" session snapshot --dir "$snapshots" --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "partial registry enumeration did not exit 69 (rc=$rc)"
    [[ "$latest_hash" == "$(shasum "$snapshots/latest.json" | awk '{print $1}')" ]] || fail "partial enumeration replaced latest"
    [[ "$history_count" == "$(find "$snapshots" -name '20*.json' | wc -l | tr -d ' ')" ]] || fail "partial enumeration wrote history"

    # Reboot evidence: the exact row still exists but no live tmux capability.
    local current="$TMPDIR/snapshot-ownership/current.json"
    jq '(.rows[] | select(.provider_task_id=="claude-1") | .action_capabilities.tmux_attach)={supported:false,reason:"no-live-cctrl-tmux-owner"}' "$catalogue" > "$current"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" CCTRL_RESTORE_LAUNCH_LOG="$launch_log" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json)"
    jq -e '
      ([.plan[] | select(.provider_task_id=="claude-1" and .disposition=="restore" and .action_capabilities.restore=={supported:true,reason:"tmux-resume"})] | length)==1 and
      ([.plan[] | select(.provider_task_id=="app-1" and .disposition=="provider-managed")] | length)==1 and
      ([.plan[] | select(.provider_task_id=="released-1" and .disposition=="provider-managed")] | length)==1 and
      ([.plan[] | select(.provider_task_id=="unknown-1")] | length)==0' <<< "$out" >/dev/null \
      || fail "ownership-aware restore plan is wrong: $out"
    : > "$launch_log"
    CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" CCTRL_RESTORE_LAUNCH_LOG="$launch_log" \
      CCTRL_FAKE_MEM_FREE_PCT=80 CCTRL_FAKE_SWAP_MB=0 CCTRL_RESTORE_WAVE_PAUSE=0 \
      CCTRL_FAKE_LOAD1=1 CCTRL_FAKE_COMPRESSED_PCT=1 CCTRL_FAKE_SWAPINS=0 CCTRL_RESTORE_GATE_SAMPLE=0 \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --yes --quiet >/dev/null
    [[ "$(wc -l < "$launch_log" | tr -d ' ')" == 1 ]] || fail "restore executed more than the exact eligible row"
    assert_contains "$(cat "$launch_log")" "claude-1"
    assert_not_contains "$(cat "$launch_log")" "app-1"
    assert_not_contains "$(cat "$launch_log")" "released-1"

    # --only is a strict demotion-only boundary. A non-matching filter must not
    # leave the otherwise eligible row executable.
    : > "$launch_log"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" CCTRL_RESTORE_LAUNCH_LOG="$launch_log" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --only definitely-not-claude --dry-run --json)"
    jq -e 'any(.plan[]; .provider_task_id=="claude-1" and .disposition=="insufficient-evidence" and .reason=="filtered by --only")' <<< "$out" >/dev/null \
      || fail "--only did not demote the non-matching restore candidate: $out"
    CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" CCTRL_RESTORE_LAUNCH_LOG="$launch_log" \
      CCTRL_FAKE_MEM_FREE_PCT=80 CCTRL_FAKE_SWAP_MB=0 CCTRL_FAKE_LOAD1=1 CCTRL_FAKE_COMPRESSED_PCT=1 CCTRL_FAKE_SWAPINS=0 CCTRL_RESTORE_GATE_SAMPLE=0 \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" \
      --only definitely-not-claude --yes --quiet >/dev/null
    [[ ! -s "$launch_log" ]] || fail "--only launched a non-matching restore candidate"

    # Resume authority is bound to the exact provider identity and its
    # provider-specific kind, never merely to a nonempty resume token.
    local mismatched_resume="$TMPDIR/snapshot-ownership/mismatched-resume.json"
    jq '.tasks=[(.tasks[]|select(.provider_task_id=="claude-1")|.resume_identity="other-task"),(.tasks[]|select(.provider_task_id=="claude-1")|.resume_identity_kind="codex-thread-id")]|.task_reference_count=2' \
      "$snapshots/latest.json" > "$mismatched_resume"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" \
      "$ROOT/cctrl" session restore --from "$mismatched_resume" --dry-run --json)"
    jq -e '([.plan[] | select(.provider_task_id=="claude-1" and .disposition=="insufficient-evidence" and .action_capabilities.restore.supported==false)] | length)==2' <<< "$out" >/dev/null \
      || fail "mismatched resume identity/kind was granted restore authority: $out"

    # Live wins over restore, absent evidence exits 69, duplicates conflict/75.
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$catalogue" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json)"
    jq -e 'any(.plan[]; .provider_task_id=="claude-1" and .disposition=="already-live")' <<< "$out" >/dev/null || fail "live row did not override restore"
    local absent="$TMPDIR/snapshot-ownership/absent.json" duplicate="$TMPDIR/snapshot-ownership/duplicate.json"
    jq 'del(.rows[] | select(.provider_task_id=="claude-1"))' "$current" > "$absent"
    rc=0; out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$absent" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "absent live identity is a per-row skip: expected 75 (partial), got $rc"
    jq -e 'any(.plan[]; .provider_task_id=="claude-1" and .disposition=="insufficient-evidence")' <<< "$out" >/dev/null || fail "absent identity was not explained"
    jq '.rows += [.rows[] | select(.provider_task_id=="claude-1")]' "$current" > "$duplicate"
    rc=0; out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$duplicate" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "duplicate live identity did not exit 75 (rc=$rc)"
    jq -e 'any(.plan[]; .provider_task_id=="claude-1" and .disposition=="conflict")' <<< "$out" >/dev/null || fail "duplicate identity was not a conflict"

    local partial_current="$TMPDIR/snapshot-ownership/partial-current.json"
    jq '.source_errors += [{"source":"registry","status":"partial","error":"invalid-json:broken.json"}]' "$current" > "$partial_current"
    rc=0; out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$partial_current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" \
      "$ROOT/cctrl" session restore --from "$snapshots/latest.json" --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "partial restore-time registry evidence did not exit 69 (rc=$rc)"
    jq -e 'any(.plan[]; .provider_task_id=="claude-1" and .disposition=="insufficient-evidence" and .action_capabilities.restore.supported==false)' <<< "$out" >/dev/null \
      || fail "partial restore-time registry evidence left restore executable: $out"

    # A stale pre-handoff Codex snapshot is overridden by current App Server ownership.
    local handoff_snap="$TMPDIR/snapshot-ownership/handoff.json" handoff_catalog="$TMPDIR/snapshot-ownership/handoff-catalog.json" handoff_evidence="$TMPDIR/snapshot-ownership/handoff-evidence.json"
    jq --arg host "$host" '.tasks=[(.tasks[]|select(.provider_task_id=="claude-1")|.provider="codex"|.provider_task_id="handoff-1"|.resume_identity_kind="codex-thread-id"|.resume_identity="handoff-1")]|.task_reference_count=1|.restore_candidate_count=1' "$snapshots/latest.json" > "$handoff_snap"
    jq --arg host "$host" '.rows=[(.rows[]|select(.provider_task_id=="claude-1")|.provider="codex"|.provider_task_id="handoff-1"|.task_key=("provider:codex:"+$host+":handoff-1"))]' "$current" > "$handoff_catalog"
    cat > "$handoff_evidence" <<JSON
{"schema_version":1,"kind":"codex_reconcile_result_v1","records":[{"provider_task_id":"handoff-1","host_id":"$host","sources":{"registry":{"status":"available","source_cursor":"r1","error":null},"app_server":{"status":"claimed","source_cursor":"a1","error":null},"tmux":{"status":"confirmed-absence","source_cursor":"t1","error":null},"process_table":{"status":"confirmed-absence","source_cursor":"p1","error":null}},"chosen_outcome":{"control_owner":"app","execution_runtime":"app-server","lifecycle_state":"active","restore_strategy":"provider-managed"}}],"errors":[]}
JSON
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$handoff_catalog" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$handoff_evidence" \
      "$ROOT/cctrl" session restore --from "$handoff_snap" --dry-run --json)"
    jq -e 'any(.plan[]; .provider_task_id=="handoff-1" and .disposition=="provider-managed" and .action_capabilities.restore.supported==false)' <<< "$out" >/dev/null \
      || fail "post-handoff app ownership did not veto stale restore"

    # Codex is restorable from an unknown current owner only when exact-host
    # evidence proves both App Server and tmux absence. Ambiguous or terminal
    # current evidence must close the capability.
    local codex_restore_snap="$TMPDIR/snapshot-ownership/codex-restore.json"
    local codex_restore_catalog="$TMPDIR/snapshot-ownership/codex-restore-catalog.json"
    local codex_absent="$TMPDIR/snapshot-ownership/codex-absent.json"
    local codex_ambiguous="$TMPDIR/snapshot-ownership/codex-ambiguous.json"
    local codex_archived="$TMPDIR/snapshot-ownership/codex-archived.json"
    jq --arg host "$host" '.tasks=[(.tasks[]|select(.provider_task_id=="claude-1")|.provider="codex"|.agent="codex"|.provider_task_id="codex-restore-1"|.resume_identity_kind="codex-thread-id"|.resume_identity="codex-restore-1")]|.task_reference_count=1|.restore_candidate_count=1' \
      "$snapshots/latest.json" > "$codex_restore_snap"
    jq --arg host "$host" '.rows=[(.rows[]|select(.provider_task_id=="claude-1")|.provider="codex"|.provider_task_id="codex-restore-1"|.task_key=("provider:codex:"+$host+":codex-restore-1")|.control_owner="unknown"|.execution_runtime="unknown"|.lifecycle_state="inactive"|.action_capabilities.tmux_attach={supported:false,reason:"no-live-cctrl-tmux-owner"})]' \
      "$current" > "$codex_restore_catalog"
    cat > "$codex_absent" <<JSON
{"schema_version":1,"kind":"codex_reconcile_result_v1","records":[{"provider_task_id":"codex-restore-1","host_id":"$host","sources":{"registry":{"status":"available","source_cursor":"r2","error":null},"app_server":{"status":"confirmed-absence","source_cursor":"a2","error":null},"tmux":{"status":"confirmed-absence","source_cursor":"t2","error":null},"process_table":{"status":"confirmed-absence","source_cursor":"p2","error":null}},"chosen_outcome":{"control_owner":"unknown","execution_runtime":"unknown","lifecycle_state":"inactive","restore_strategy":"tmux-resume"}}],"errors":[]}
JSON
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$codex_restore_catalog" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex_absent" \
      "$ROOT/cctrl" session restore --from "$codex_restore_snap" --dry-run --json)"
    jq -e 'any(.plan[]; .provider_task_id=="codex-restore-1" and .disposition=="restore" and .action_capabilities.restore.supported==true)' <<< "$out" >/dev/null \
      || fail "authoritative Codex owner absence did not permit exact restore: $out"

    jq '.records[0].sources.app_server.status="ambiguous"' "$codex_absent" > "$codex_ambiguous"
    rc=0; out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$codex_restore_catalog" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex_ambiguous" \
      "$ROOT/cctrl" session restore --from "$codex_restore_snap" --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "ambiguous Codex evidence is a per-row skip: expected 75 (partial), got $rc"
    jq -e 'any(.plan[]; .provider_task_id=="codex-restore-1" and .disposition=="insufficient-evidence" and .action_capabilities.restore.supported==false)' <<< "$out" >/dev/null \
      || fail "ambiguous Codex evidence left restore executable: $out"

    jq '.records[0].chosen_outcome.lifecycle_state="archived"' "$codex_absent" > "$codex_archived"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$codex_restore_catalog" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex_archived" \
      "$ROOT/cctrl" session restore --from "$codex_restore_snap" --dry-run --json)"
    jq -e 'any(.plan[]; .provider_task_id=="codex-restore-1" and .disposition=="insufficient-evidence" and (.reason|contains("archived")))' <<< "$out" >/dev/null \
      || fail "archived current Codex evidence left restore executable: $out"

    # Legacy adapter: Claude may carry candidate provenance, Codex never does.
    local legacy="$TMPDIR/snapshot-ownership/legacy.json" adapted
    cat > "$legacy" <<'JSON'
{"schema_version":1,"generated_at":"2026-09-17T10:00:00Z","hostname":"test-host","sessions":[
 {"name":"TMUX--old-claude","managed":true,"agent":"claude","conversation_id":"old-claude","cwd":"/tmp/old"},
 {"name":"TMUX--old-codex","managed":true,"agent":"codex","conversation_id":"old-codex","cwd":"/tmp/old"}]}
JSON
    adapted="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_NO_MAIN=1 bash -c 'source "$0"; _snapshot_v1_to_v2 "$1" "$2" test-host' "$ROOT/cctrl" "$legacy" "$host")"
    jq -e '(.tasks[]|select(.provider_task_id=="old-claude")|.restore_strategy)=="tmux-resume" and (.tasks[]|select(.provider_task_id=="old-codex")|.restore_strategy)==null' <<< "$adapted" >/dev/null \
      || fail "v1 adapter eligibility is wrong: $adapted"

    # --force-host bypasses only the envelope hostname, never row host identity.
    local foreign="$TMPDIR/snapshot-ownership/foreign.json"
    jq '.hostname="other-host" | .tasks[0].host_id="ffffffffffffffffffffffffffffffff" | .tasks=[.tasks[0]] | .task_reference_count=1' "$snapshots/latest.json" > "$foreign"
    rc=0; out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$current" \
      CCTRL_RESTORE_PROCESS_FILE="$process" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$codex" \
      "$ROOT/cctrl" session restore --from "$foreign" --force-host --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "foreign durable host evidence did not exit 75 (rc=$rc)"
    jq -e '.plan[0].disposition=="insufficient-evidence" and (.plan[0].reason|contains("host id mismatch"))' <<< "$out" >/dev/null \
      || fail "--force-host upgraded a foreign durable host id"

    after="$(live_data_manifest)"
    assert_live_store_unchanged "$before" "$after" "snapshot ownership tests changed the real cctrl data store" \
        TMUX--claude TMUX--live TMUX--old-claude TMUX--old-codex
    echo "ok: snapshot/restore is schema-v2, ownership-aware, exact-id, source-gated, and non-destructive"
}

test_snapshot_restore_default_honors_data_dir() {
    # Plan 078: `session snapshot` (and `session restore --from latest`)
    # without --dir must follow CCTRL_DATA_DIR, not the real data/snapshots.
    # live_data_manifest() deliberately EXEMPTS snapshots/latest.json and its
    # siblings (the live launchd timer legitimately rewrites them every 5
    # minutes), so a before/after manifest comparison can't catch a regression
    # here — it would pass even if this wrote straight into the real store.
    # Assert the real thing instead: a distinct fake host id that can only
    # have come from THIS test never appears in the real latest.json, and the
    # restore default's "not found" error reports the CCTRL_DATA_DIR path,
    # not the real one.
    local root="$TMPDIR/snapshot-default-datadir" data host="0123456789abcdef0123456789abcdef"
    data="$root/data"
    mkdir -p "$root" "$data"
    printf '%s\n' "$host" > "$data/host-id"
    local catalogue="$root/catalogue.json" process="$root/process.json"
    cat > "$process" <<'JSON'
{"schema_version":1,"status":"available","observed_at":"2026-09-17T10:00:00Z","source_cursor":"process-1","processes":[],"error":null}
JSON
    cat > "$catalogue" <<JSON
{"schema_version":2,"host_id":"$host","source_status":{"registry":"available","tmux":"available","codex_provider":"available"},"source_errors":[],"rows":[]}
JSON

    local real_latest="$ROOT/data/snapshots/latest.json" out rc=0
    out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_SNAPSHOT_CATALOGUE_FILE="$catalogue" \
      CCTRL_SNAPSHOT_PROCESS_FILE="$process" CCTRL_FAKE_MEM_FREE_PCT=50 CCTRL_FAKE_SWAP_MB=0 \
      "$ROOT/cctrl" session snapshot --allow-empty --json)" || fail "default-dir snapshot failed: $out"
    [[ -f "$data/snapshots/latest.json" ]] || fail "snapshot without --dir did not honor CCTRL_DATA_DIR"
    jq -e --arg host "$host" '.host_id==$host' "$data/snapshots/latest.json" >/dev/null \
      || fail "test snapshot did not land the fake host id (isolation check invalid)"
    if [[ -f "$real_latest" ]]; then
        [[ "$(jq -r '.host_id // empty' "$real_latest" 2>/dev/null)" != "$host" ]] \
            || fail "session snapshot without --dir wrote the real cctrl data store"
    fi

    # A fresh, empty CCTRL_DATA_DIR (no snapshots/ at all yet) makes restore's
    # default resolution deterministic: it must report ITS OWN missing path,
    # never fall through to the real store's (possibly-present) latest.json.
    local empty_root="$TMPDIR/snapshot-default-datadir-empty/data"
    mkdir -p "$empty_root"
    rc=0; out="$(CCTRL_DATA_DIR="$empty_root" CCTRL_HOST_ID_FILE="$empty_root/host-id" \
      "$ROOT/cctrl" session restore --from latest --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "restore --from latest against an empty CCTRL_DATA_DIR should exit 64 (rc=$rc): $out"
    jq -e --arg path "$empty_root/snapshots/latest.json" '.path==$path' <<< "$out" >/dev/null \
      || fail "restore --from latest without --dir did not resolve against CCTRL_DATA_DIR: $out"

    rc=0; out="$(CCTRL_DATA_DIR="$data" CCTRL_HOST_ID_FILE="$data/host-id" CCTRL_RESTORE_CATALOGUE_FILE="$catalogue" \
      CCTRL_RESTORE_PROCESS_FILE="$process" \
      "$ROOT/cctrl" session restore --from latest --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "default-dir restore --from latest failed (rc=$rc): $out"

    echo "ok: session snapshot/restore without --dir honor CCTRL_DATA_DIR, not the real store"
}

test_usage_cost_fixtures() {
    local base="$TMPDIR/fixtures"
    local claude_dir
    claude_dir="$base/claude/projects/$(printf %s "$HOME/dev/demo" | tr -c "[:alnum:]" -)"
    local archive_dir="$base/codex/archived_sessions"
    local claude_ts claude_user_ts codex_meta_ts codex_context_ts codex_token_ts codex_path primary_reset secondary_reset
    { IFS= read -r claude_ts
      IFS= read -r claude_user_ts
      IFS= read -r codex_meta_ts
      IFS= read -r codex_context_ts
      IFS= read -r codex_token_ts
      IFS= read -r codex_path
      IFS= read -r primary_reset
      IFS= read -r secondary_reset
    } < <(python3 - <<'PY'
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

tz = ZoneInfo("Europe/Berlin")
now = datetime.now(timezone.utc).astimezone(tz)
days_since_thu = (now.weekday() - 3) % 7
start = (now - timedelta(days=days_since_thu)).replace(hour=6, minute=0, second=0, microsecond=0)
if now < start:
    start -= timedelta(days=7)
base = (start + timedelta(hours=1)).astimezone(timezone.utc)

def iso(dt):
    return dt.isoformat().replace("+00:00", "Z")

print(iso(base))
print(iso(base + timedelta(seconds=1)))
print(iso(base + timedelta(hours=1)))
print(iso(base + timedelta(hours=1, seconds=1)))
print(iso(base + timedelta(hours=1, seconds=2)))
print(base.strftime("%Y/%m/%d"))
print(iso(base + timedelta(hours=5)))
print(iso(start.astimezone(timezone.utc) + timedelta(days=7)))
PY
    )
    local codex_dir="$base/codex/sessions/$codex_path"
    mkdir -p "$claude_dir" "$codex_dir" "$archive_dir"

    cat > "$claude_dir/claude-session.jsonl" <<JSONL
{"timestamp":"$claude_ts","sessionId":"claude-session","type":"assistant","message":{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":1000,"output_tokens":200,"cache_creation_input_tokens":300,"cache_read_input_tokens":400}}}
{"timestamp":"$claude_user_ts","type":"user","message":{"role":"user","content":"ok"}}
JSONL

    cat > "$codex_dir/codex-session.jsonl" <<JSONL
{"timestamp":"$codex_meta_ts","type":"session_meta","payload":{"id":"codex-session","cwd":"$HOME/dev/demo"}}
{"timestamp":"$codex_context_ts","type":"turn_context","payload":{"cwd":"$HOME/dev/demo","model":"gpt-5.5"}}
{"timestamp":"$codex_token_ts","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":250,"output_tokens":100,"reasoning_output_tokens":10},"total_token_usage":{"input_tokens":1000,"cached_input_tokens":250,"output_tokens":100,"reasoning_output_tokens":10}},"rate_limits":{"plan_type":"plus","primary":{"used_percent":12,"resets_at":"$primary_reset"},"secondary":{"used_percent":34,"resets_at":"$secondary_reset"}}}}
JSONL

    local out
    out="$(python3 "$ROOT/lib/usage_costs.py" costs "$base/claude/projects" "$base/codex/sessions" "$archive_dir" 1 demo "")"
    assert_contains "$out" "By Agent"
    assert_contains "$out" "claude"
    assert_contains "$out" "codex"
    assert_contains "$out" "gpt-5.5"
    assert_contains "$out" "claude-sonnet-4-6"

    out="$(python3 "$ROOT/lib/usage_costs.py" usage "$base/rate-limits.json" "$base/history.jsonl" "$base/claude/projects" "$base/codex/sessions" "$archive_dir" 1)"
    assert_contains "$out" "Codex Plan Usage"
    assert_contains "$out" "plus"
    assert_contains "$out" "Billing Weeks"
    assert_contains "$out" "Agent"
    assert_contains "$out" "API Value"
    assert_contains "$out" "codex:"
}

test_project_name_derives_home_at_runtime() {
    # Regression: claude_project_name matched the literal strings
    # '-Users-<user>--projects-' and '-Users-<user>-', so on any machine whose
    # home directory was not the author's, EVERY Claude project fell through to
    # its raw encoded path in the `By Project` column. The encoded-$HOME prefix
    # must be derived from the running user's HOME instead. Driven through a
    # fake HOME so the assertion is about the code, not this machine.
    local probe="$TMPDIR/project-name-probe.py"
    cat > "$probe" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + "/lib")
import usage_costs as u

enc = u.encoded_home()
assert enc == "-Users-someone-else", enc

# A project under the running user's HOME renders tilde-relative.
print(u.claude_project_name("/p", "/p/" + enc + "-dev-demo/s.jsonl"))
# HOME itself.
print(u.claude_project_name("/p", "/p/" + enc + "/s.jsonl"))
# A path outside HOME is left alone rather than mangled.
print(u.claude_project_name("/p", "/p/-opt-apps-thing/s.jsonl"))
# A loose file at the top level keeps its name.
print(u.claude_project_name("/p", "/p/loose.jsonl"))
# Codex reports a real cwd, not an encoded one.
print(u.codex_project_name("/Users/someone-else/dev/demo"))
print(u.codex_project_name("/Users/someone-else"))
print(u.codex_project_name("/opt/apps/thing"))
PY

    local out
    out="$(HOME=/Users/someone-else python3 "$probe" "$ROOT")"
    local expected tilde='~'
    expected="$(printf '%s\n' "$tilde/dev-demo" "$tilde" '-opt-apps-thing' 'loose.jsonl' 'demo' "$tilde" 'thing')"
    [[ "$out" == "$expected" ]] || fail "project naming did not track HOME; got:
$out
expected:
$expected"

    # And the author's old hardcoded username must not reappear in the source.
    if grep -q 'Users-matthew' "$ROOT/lib/usage_costs.py"; then
        fail "lib/usage_costs.py still hardcodes a personal home directory"
    fi
    echo "ok: project naming derives the encoded \$HOME at runtime (no hardcoded username)"
}

# ── Fleet aggregation ────────────────────────────────────────────────
# `cctrl fleet` shells out to each remote host's `cctrl session ls --json`.
# We stub that per-host invocation by putting a fake `ssh` on PATH that emits a
# canned fixture keyed by the target hostname (or fails, to model an offline
# host) — so NO real SSH ever happens. The local host is queried in-process via
# the fake tmux/ps already used by the session-ls tests.
make_fleet_ssh() {
    # Fake ssh: fixtures may provide task/legacy stdout, stderr, and status
    # separately. Existing <target>.json fixtures model an older cctrl: the task
    # command returns the exact unsupported signature, then session ls reads it.
    local path="$1"
    cat > "$path" <<'SH'
#!/usr/bin/env bash
target="${@:(-2):1}"
command="${@:(-1):1}"
case "$target" in
    *slow*)
        sleep 20
        exit 0
        ;;
    *offline*)
        echo "ssh: connect to host $target port 22: Connection refused" >&2
        exit 255
        ;;
esac
kind=legacy
[[ "$command" == *"task ls --json"* ]] && kind=task
base="${FLEET_FIXTURES:-}/$target.$kind"
if [[ -n "${FLEET_FIXTURES:-}" && -f "$base.stdout" ]]; then
    cat "$base.stdout"
    [[ -f "$base.stderr" ]] && cat "$base.stderr" >&2
    [[ -f "$base.status" ]] && exit "$(cat "$base.status")"
    exit 0
fi
fixture="${FLEET_FIXTURES:-}/$target.json"
if [[ "$kind" == task && -f "$fixture" ]]; then
    printf 'Unknown command: task\nUsage: cctrl <command>\n'
    exit 1
fi
if [[ "$kind" == legacy && -f "$fixture" ]]; then
    cat "$fixture"
    exit 0
fi
printf 'Unknown command: task\nUsage: cctrl <command>\n'
[[ "$kind" == task ]] && exit 1
echo "[]"
exit 0
SH
    chmod +x "$path"
}

fleet_rootcopy() {
    # Copy cctrl into an isolated root so HOSTS_FILE (=<root>/data/hosts.json)
    # can be controlled per test without touching the repo's data/hosts.json.
    local root="$1" hosts_json="$2"
    mkdir -p "$root/data" "$root/lib"
    cp "$ROOT/cctrl" "$root/cctrl"
    cp "$ROOT/lib/cctrl_fleet_collect.py" "$root/lib/cctrl_fleet_collect.py"
    chmod +x "$root/cctrl"
    printf '%s\n' "$hosts_json" > "$root/data/hosts.json"
}

test_fleet_merges_multiple_hosts() {
    local bin="$TMPDIR/fleet-multi-bin"
    local root="$TMPDIR/fleet-multi-root"
    local fix="$TMPDIR/fleet-multi-fix"
    mkdir -p "$bin" "$fix"
    make_fake_tmux "$bin/tmux"
    make_fake_ps "$bin/ps"
    make_fleet_ssh "$bin/ssh"
    fleet_rootcopy "$root" '{"hA":{"hostname":"a.invalid","user":""},"hB":{"hostname":"b.invalid","user":""}}'
    printf '[{"name":"recent","dir":"/r","state":"working","attached":false,"last_active":"2026-06-30T00:00:00Z"}]\n' > "$fix/a.invalid.json"
    printf '[{"name":"old","dir":"/o","state":"idle","attached":false,"last_active":"2025-01-01T00:00:00Z"}]\n' > "$fix/b.invalid.json"

    local out
    out="$(PATH="$bin:$PATH" FLEET_FIXTURES="$fix" CCTRL_TEST_HOSTNAME=fleet-local.example \
        "$root/cctrl" fleet --json)"
    # Rows from more than one distinct host (local + hA + hB).
    local distinct
    distinct="$(printf '%s' "$out" | jq -r '[.[].host] | unique | length')"
    [[ "$distinct" -ge 2 ]] || fail "fleet --json should merge >1 distinct host (got $distinct)"
    assert_contains "$out" '"host": "hA"'
    assert_contains "$out" '"host": "hB"'
    assert_contains "$out" '"host": "local"'
    echo "ok: fleet merges + labels multiple hosts"
}
