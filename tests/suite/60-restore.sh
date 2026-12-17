# shellcheck shell=bash

test_restore_legacy_snapshot_without_host_id_compares_real_hostname() {
    local dir="$TMPDIR/restore-legacy-host" out rc=0
    _restore_fixture "$dir"
    jq 'del(.host_id)' "$dir/snapshots/latest.json" > "$dir/snapshots/x.json" && mv "$dir/snapshots/x.json" "$dir/snapshots/latest.json"
    # Fake `hostname -s` prints test-host; the snapshot says test-host.
    out="$(CCTRL_HOST_PREFIX=ms _restore_run "$dir" --yes --dry-run --json 2>&1)" || fail "legacy same-host snapshot refused under a prefix: $out"
    jq '.hostname = "elsewhere"' "$dir/snapshots/latest.json" > "$dir/snapshots/x.json" && mv "$dir/snapshots/x.json" "$dir/snapshots/latest.json"
    out="$(CCTRL_HOST_PREFIX=ms _restore_run "$dir" --yes --dry-run 2>&1)" || rc=$?
    (( rc == 64 )) || fail "legacy different-host snapshot must exit 64, got $rc: $out"
    assert_contains "$out" "elsewhere"
}

test_restore_without_terminal_or_yes_says_why_exit_78() {
    local dir="$TMPDIR/restore-noyes" out rc=0 first
    _restore_fixture "$dir"
    out="$(_restore_run "$dir" </dev/null 2>&1 >/dev/null)" || rc=$?
    (( rc == 78 )) || fail "no terminal and no --yes must exit 78, got $rc: $out"
    first="$(printf '%s\n' "$out" | head -n1)"
    [[ "$first" == "cctrl: needs-user-decision: restore-confirmation" ]] || fail "first stderr line wrong: $first"
    assert_contains "$out" "--yes"
    [[ "$(_restore_spawn_count "$dir")" == 0 ]] || fail "nothing may launch without confirmation"
}

test_start_resume_without_terminal_inside_session_goes_detached() {
    # `cctrl start -r ID` from an agent's Bash tool (CCTRL_TMUX_CONTEXT=1
    # inherited, no tty) must not run the agent inline in the caller's pane.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_agent "$TMPDIR/claude" claude
    local project="$TMPDIR/start-nested" log="$TMPDIR/tmux.log" out rc=0
    mkdir -p "$project"; : > "$log"
    out="$(cd "$project" && PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_NO_HEALTH_CHECK=1 CCTRL_PURPOSE_PROMPT=never \
        CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--caller \
        "$ROOT/cctrl" start --agent claude --no-bridge -r conv-nested-1 </dev/null 2>&1)" || rc=$?
    assert_not_contains "$out" "CMD=claude"
    assert_contains "$out" "starting detached"
    assert_contains "$(cat "$log")" "new-session"
    assert_contains "$(cat "$log")" "conv-nested-1"
    # An explicit --foreground still means inline.
    out="$(cd "$project" && PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--caller \
        "$ROOT/cctrl" start --foreground --agent claude --no-bridge -r conv-nested-2 </dev/null 2>&1)" || true
    assert_contains "$out" "CMD=claude"
}

test_shortcut_resume_without_terminal_inside_session_goes_detached() {
    # `cctrl @name -r ID` from an agent's Bash tool (CCTRL_TMUX_CONTEXT=1
    # inherited, no tty) must not run the agent inline in the caller's pane.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_agent "$TMPDIR/claude" claude
    local rootcopy="$TMPDIR/cctrl-sc-nested-copy" project="$TMPDIR/sc-nested" log="$TMPDIR/tmux-sc.log" out
    mkdir -p "$rootcopy/data" "$rootcopy/lib" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"; chmod +x "$rootcopy/cctrl"
    cp -R "$ROOT/lib/." "$rootcopy/lib/"
    printf '{"nest":{"dir":"%s","agent":"claude","profile":"none"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_NO_HEALTH_CHECK=1 CCTRL_PURPOSE_PROMPT=never \
        CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--caller \
        "$rootcopy/cctrl" @nest --no-bridge -r conv-sc-1 </dev/null 2>&1)" || true
    assert_not_contains "$out" "CMD=claude"
    assert_contains "$out" "starting detached"
    assert_contains "$(cat "$log")" "new-session"
    assert_contains "$(cat "$log")" "conv-sc-1"
    # An explicit --foreground still means inline.
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_NO_HEALTH_CHECK=1 CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--caller \
        "$rootcopy/cctrl" @nest --foreground --no-bridge -r conv-sc-2 </dev/null 2>&1)" || true
    assert_contains "$out" "CMD=claude"
}

test_restore_only_filter() {
    local dir="$TMPDIR/restore-only"
    _restore_fixture "$dir"
    local out
    out="$(_restore_run "$dir" --only cctrl --only homelab --dry-run --json)" || fail "restore --only dry-run failed: $out"
    local restored
    restored="$(jq -c '[.plan[] | select(.disposition=="restore") | .tmux_session] | sort' <<< "$out")"
    [[ "$restored" == '["TMUX--cctrl","TMUX--homelab"]' ]] || fail "expected exactly cctrl+homelab restore candidates with --only cctrl --only homelab, got $restored"
    local filtered_count
    filtered_count="$(jq '[.plan[] | select(.reason=="filtered by --only")] | length' <<< "$out")"
    [[ "$filtered_count" -gt 0 ]] || fail "expected some filtered candidates"
    echo "ok: restore --only filter"
}

test_restore_cap_on_total() {
    local dir="$TMPDIR/restore-cap"
    _restore_fixture "$dir"
    # Six other tasks are currently live under cctrl tmux owners.
    jq --arg host "$_SR_HOST_ID" '.rows += [range(1;7) | tostring | {provider:"claude", provider_task_id:("live-" + .), host_id:$host,
        origin:"cctrl", execution_runtime:"tmux", control_owner:"cctrl", lifecycle_state:"active", restore_strategy:"tmux",
        registered_by_cctrl:true, launched_by_cctrl:true, cwd:"/tmp", tmux_session:("TMUX--live" + .),
        action_capabilities:{tmux_attach:{supported:true}}}]' "$dir/catalogue.json" > "$dir/catalogue-live6.json"

    local out restore_count deferred_count
    # Contrast: without the cap pressure all four restorable tasks are eligible.
    out="$(CCTRL_RESTORE_MAX_ACTIVE=10 _restore_run "$dir" --dry-run --json)" || fail "uncapped dry-run failed: $out"
    [[ "$(jq '[.plan[] | select(.disposition=="restore")] | length' <<< "$out")" -eq 4 ]] \
        || fail "fixture invalid: expected 4 restore candidates without live sessions: $(jq -c '[.plan[]|{tmux_session,disposition,reason}]' <<< "$out")"

    out="$(SR_CATALOGUE="$dir/catalogue-live6.json" CCTRL_RESTORE_MAX_ACTIVE=8 _restore_run "$dir" --dry-run --json)" || fail "capped dry-run failed: $out"
    restore_count="$(jq '[.plan[] | select(.disposition=="restore")] | length' <<< "$out")"
    deferred_count="$(jq '[.plan[] | select(.reason=="deferred by CCTRL_RESTORE_MAX_ACTIVE")] | length' <<< "$out")"
    # 6 live + 2 restore = 8 = max. The remaining candidates are deferred.
    [[ "$restore_count" -eq 2 ]] || fail "expected exactly 2 restores with 6 live and max 8, got $restore_count"
    [[ "$deferred_count" -eq 2 ]] || fail "expected exactly 2 deferred candidates with cap at 8, got $deferred_count"

    # A real run keeps the rows past the ceiling queued for later waves; with no
    # room ever appearing they are still deferred when the run ends, which is a 75.
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/bin/sleep"; chmod +x "$dir/bin/sleep"
    local cap_rc=0
    out="$(SR_CATALOGUE="$dir/catalogue-live6.json" CCTRL_RESTORE_MAX_ACTIVE=8 CCTRL_RESTORE_TIMEOUT=60 _restore_run "$dir" --yes --json 2>/dev/null)" || cap_rc=$?
    [[ "$cap_rc" -eq 75 ]] || fail "rows deferred by the ceiling at the end of the run must give 75, got $cap_rc"
    [[ "$(_restore_spawn_count "$dir")" -eq 2 ]] || fail "capped restore should spawn exactly 2: $(cat "$dir/launch.log")"
    jq -e '.outcome=="partial" and .result_counts.deferred==2 and .result_counts.restored==2' <<< "$out" >/dev/null || fail "ceiling deferral not reported: $(jq -c .result_counts <<< "$out")"
    echo "ok: restore cap on total managed count"
}

test_restore_timeout_reads_leading_zero_in_base_10() {
    # Bash arithmetic reads "0900" and "08" as octal: both raised "value too
    # great for base" and abandoned the run. They mean 900 s and 8 s.
    local dir="$TMPDIR/restore-tmo-octal" value out rc
    _restore_fixture "$dir"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/bin/sleep"; chmod +x "$dir/bin/sleep"
    for value in 0900 08; do
        : > "$dir/launch.log"
        rc=0
        out="$(CCTRL_RESTORE_TIMEOUT="$value" _restore_run "$dir" --yes --json 2>&1)" || rc=$?
        [[ "$out" != *"value too great for base"* ]] || fail "CCTRL_RESTORE_TIMEOUT=$value read as octal: $out"
        [[ "$rc" -eq 0 ]] || fail "CCTRL_RESTORE_TIMEOUT=$value: exit $rc: $out"
        [[ "$(_restore_spawn_count "$dir")" -gt 0 ]] || fail "CCTRL_RESTORE_TIMEOUT=$value restored nothing: $out"
    done
    echo "ok: CCTRL_RESTORE_TIMEOUT with a leading zero is read in base 10"
}

test_restore_wave_size_and_fm_timeout_read_leading_zero_in_base_10() {
    # CCTRL_RESTORE_WAVE_SIZE "0900" or "08" raised "value too great for base"
    # in the wave loop, which then spun without launching until the run
    # timeout; CCTRL_RESTORE_FM_BOOT_TIMEOUT reached the fleet manager's launch
    # as written. Both mean 900 and 8. The 60 s cap bounds a regression.
    local dir="$TMPDIR/restore-wave-octal" bdir value want out rc first
    _restore_fixture "$dir"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/bin/sleep"; chmod +x "$dir/bin/sleep"
    for value in 0900 08; do
        : > "$dir/launch.log"
        rc=0
        out="$(CCTRL_RESTORE_WAVE_SIZE="$value" CCTRL_RESTORE_WAVE_PAUSE=0 CCTRL_RESTORE_TIMEOUT=60 _restore_run "$dir" --yes --json 2>&1)" || rc=$?
        [[ "$out" != *"value too great for base"* ]] || fail "CCTRL_RESTORE_WAVE_SIZE=$value read as octal: $out"
        [[ "$rc" -eq 0 ]] || fail "CCTRL_RESTORE_WAVE_SIZE=$value: exit $rc: $out"
        [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "CCTRL_RESTORE_WAVE_SIZE=$value: expected 4 spawns: $(cat "$dir/launch.log")"
    done
    for value in 0900 08; do
        want="$(( 10#$value ))"
        bdir="$TMPDIR/restore-fmtmo-octal-$value"
        _restore_boot_fixture "$bdir"
        rc=0
        out="$(CCTRL_RESTORE_FM_BOOT_TIMEOUT="$value" _restore_boot_run "$bdir" --json 2>&1)" || rc=$?
        [[ "$rc" -eq 0 ]] || fail "CCTRL_RESTORE_FM_BOOT_TIMEOUT=$value: exit $rc: $out"
        first="$(sed -n 1p "$bdir/launch.log")"
        [[ "$first" =~ (^|\ )--health-check-timeout\ $want(\ |$) ]] \
            || fail "CCTRL_RESTORE_FM_BOOT_TIMEOUT=$value: fleet manager launch should carry --health-check-timeout $want: $first"
    done
    echo "ok: CCTRL_RESTORE_WAVE_SIZE and CCTRL_RESTORE_FM_BOOT_TIMEOUT with a leading zero are read in base 10"
}

test_restore_numeric_settings_read_leading_zero_in_base_10() {
    # The other CCTRL_RESTORE_* numbers: "0900" and "08" passed their digits
    # check (or had none) and then raised "value too great for base" or took
    # the octal value. They mean 900 and 8. The run timeouts bound a regression.
    local dir="$TMPDIR/restore-ints-octal" value want out rc snaps line dg holds

    # The helper: base 10, and more than 18 significant digits (which bash
    # would wrap to a negative number) is invalid and gets the default.
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        local v w got
        while IFS=' ' read -r v w; do
            got="$(_RI_TEST="$v" _restore_int_env _RI_TEST 77)"
            [[ "$got" == "$w" ]] || fail "_restore_int_env '$v' should give $w, got $got"
        done <<'EOF'
0900 900
08 8
0 0
00 0
000000000000000000000000 0
999999999999999999 999999999999999999
00000999999999999999999 999999999999999999
9223372036854775807 77
9223372036854775808 77
0099999999999999999999 77
-5 77
abc 77
EOF
        true
    ) || fail "_restore_int_env"

    # CCTRL_RESTORE_MAX_ATTEMPTS: "08" raised an error and fell back to 2, so
    # a row that fails three times failed for good; with 8 (or 900) it is
    # restored on the fourth try.
    _restore_fixture "$dir"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/bin/sleep"; chmod +x "$dir/bin/sleep"
    for value in 0900 08; do
        : > "$dir/launch.log"; rc=0
        out="$(CCTRL_RESTORE_MAX_ATTEMPTS="$value" CCTRL_RESTORE_FAKE_FAIL="conv-bbb-222:3" CCTRL_RESTORE_TIMEOUT=60 \
            _restore_run "$dir" --yes --json 2>"$dir/err")" || rc=$?
        ! grep -q "value too great for base" "$dir/err" || fail "CCTRL_RESTORE_MAX_ATTEMPTS=$value read as octal: $(cat "$dir/err")"
        [[ "$rc" -eq 0 ]] || fail "CCTRL_RESTORE_MAX_ATTEMPTS=$value: exit $rc: $(cat "$dir/err")"
        [[ "$(grep -c -- '-r conv-bbb-222 ' "$dir/launch.log")" -eq 4 ]] || fail "CCTRL_RESTORE_MAX_ATTEMPTS=$value: expected 4 attempts: $(cat "$dir/launch.log")"
    done

    # CCTRL_RESTORE_GATE_SAMPLE, _GATE_POLL, _WAVE_PAUSE and _MAX_SWAPINS_PER_S:
    # the first gate holds once (load 90), then passes. Every wait the run asks
    # for is the setting read in base 10.
    for value in 0900 08; do
        want="$(( 10#$value ))"
        _restore_fixture "$dir"; : > "$dir/launch.log"; : > "$dir/sleeps"
        printf '90\n' > "$dir/load"
        _restore_sleep_stub "$dir" "printf '%s\n' \"\$1\" >> '$dir/sleeps'; printf '1\n' > '$dir/load'"
        rc=0
        out="$(CCTRL_FAKE_LOAD1="" CCTRL_FAKE_LOAD1_FILE="$dir/load" CCTRL_RESTORE_GATE_SAMPLE="$value" CCTRL_RESTORE_GATE_POLL="$value" \
            CCTRL_RESTORE_WAVE_PAUSE="$value" CCTRL_RESTORE_MAX_SWAPINS_PER_S="$value" CCTRL_RESTORE_TIMEOUT=60000 \
            _restore_run "$dir" --yes --json 2>"$dir/err")" || rc=$?
        ! grep -q "value too great for base" "$dir/err" || fail "gate settings=$value read as octal: $(cat "$dir/err")"
        [[ "$rc" -eq 0 ]] || fail "gate settings=$value: exit $rc: $(cat "$dir/err")"
        [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "gate settings=$value: expected 4 spawns: $(cat "$dir/launch.log")"
        assert_contains "$(cat "$dir/err")" "holding: load 90"
        [[ -s "$dir/sleeps" ]] || fail "gate settings=$value: the run never waited"
        while IFS= read -r line; do
            [[ "$line" == "$want" ]] || fail "gate settings=$value: waited $line s, want $want: $(tr '\n' ' ' < "$dir/sleeps")"
        done < "$dir/sleeps"
    done

    # CCTRL_RESTORE_MAX_SNAPSHOT_AGE (no check at all before): a snapshot 10
    # minutes old is fresh under 900 s and stale under 8 s.
    _restore_fixture "$dir"
    jq --arg t "$(date -u -v-10M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%SZ)" \
        '.generated_at = $t' "$dir/snapshots/latest.json" > "$dir/snapshots/old.json"
    rc=0; out="$(SR_FROM="$dir/snapshots/old.json" CCTRL_RESTORE_MAX_SNAPSHOT_AGE=0900 _restore_run "$dir" --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "CCTRL_RESTORE_MAX_SNAPSHOT_AGE=0900: a 10-minute-old snapshot must be fresh (rc=$rc): $out"
    rc=0; out="$(SR_FROM="$dir/snapshots/old.json" CCTRL_RESTORE_MAX_SNAPSHOT_AGE=08 _restore_run "$dir" --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "CCTRL_RESTORE_MAX_SNAPSHOT_AGE=08: a 10-minute-old snapshot must be stale (rc=$rc): $out"
    assert_contains "$out" "snapshot is stale"

    # CCTRL_RESTORE_BOOT_MAX_AGE, --boot --from latest (its cap also goes into
    # the JSON refusal) and --from pre-boot: the same snapshot, 10 minutes old.
    _restore_boot_fixture "$dir"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    jq '.tasks |= map(.live = true)' "$dir/snapshots/old.json" > "$snaps/latest.json"
    rc=0; out="$(SR_FROM=latest CCTRL_RESTORE_BOOT_MAX_AGE=0900 CCTRL_FAKE_BOOTTIME="$(( $(date +%s) - 300 ))" _restore_run "$dir" --boot --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "--boot CCTRL_RESTORE_BOOT_MAX_AGE=0900: a 10-minute-old snapshot must restore (rc=$rc): $out"
    : > "$dir/launch.log"; rm -rf "$dir/data/restore"
    rc=0; out="$(SR_FROM=latest CCTRL_RESTORE_BOOT_MAX_AGE=08 CCTRL_FAKE_BOOTTIME="$(( $(date +%s) - 300 ))" _restore_run "$dir" --boot --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 69 && ! -s "$dir/launch.log" ]] || fail "--boot CCTRL_RESTORE_BOOT_MAX_AGE=08: must refuse with 69 (rc=$rc): $out"
    jq -e '.max_age_s == 8' <<< "$out" >/dev/null || fail "--boot CCTRL_RESTORE_BOOT_MAX_AGE=08: refusal should name 8 s: $out"
    rc=0; out="$(SR_FROM=pre-boot CCTRL_RESTORE_BOOT_MAX_AGE=0900 CCTRL_FAKE_BOOTTIME="$(( $(date +%s) - 300 ))" _restore_run "$dir" --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "pre-boot CCTRL_RESTORE_BOOT_MAX_AGE=0900: a 10-minute-old snapshot must be picked (rc=$rc): $out"
    rc=0; out="$(SR_FROM=pre-boot CCTRL_RESTORE_BOOT_MAX_AGE=08 CCTRL_FAKE_BOOTTIME="$(( $(date +%s) - 300 ))" _restore_run "$dir" --dry-run 2>&1)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "pre-boot CCTRL_RESTORE_BOOT_MAX_AGE=08: must refuse with 69 (rc=$rc): $out"
    assert_contains "$out" "older than 8s"

    # CCTRL_RESTORE_DEATH_HOLD_MAX after a server death: a gate stuck on load
    # holds for 8 s (or 900 s) of the run and then stops; "08" never stopped
    # it before the 3000 s run timeout. One hold every 100 s.
    for value in 08 0900; do
        dir="$(_death_tmp "holdmax-$value")"
        _death_fixture "$dir"
        dg="$(_death_digest "$dir")"
        _restore_sleep_stub "$dir" 'exit 0'
        rc=0
        out="$(CCTRL_FAKE_LOAD1=99 CCTRL_RESTORE_GATE_POLL=100 CCTRL_RESTORE_DEATH_HOLD_MAX="$value" CCTRL_RESTORE_TIMEOUT=3000 \
            _death_run "$dir" --only-exact TMUX--homelab --plan "$dg" </dev/null 2>&1)" || rc=$?
        [[ "$out" != *"value too great for base"* ]] || fail "CCTRL_RESTORE_DEATH_HOLD_MAX=$value read as octal: $out"
        [[ "$rc" -ne 0 && "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "CCTRL_RESTORE_DEATH_HOLD_MAX=$value: launched past a held gate (rc=$rc): $out"
        holds="$(grep -c 'holding: load 99' <<< "$out" || true)"
        want=$(( 10#$value / 100 + 1 ))
        [[ "$holds" -ge 1 && "$holds" -le $(( want + 1 )) ]] || fail "CCTRL_RESTORE_DEATH_HOLD_MAX=$value: expected about $want holds, got $holds: $out"
    done
    echo "ok: the other CCTRL_RESTORE_* numbers with a leading zero are read in base 10"
}

test_restore_null_conversation_id_skipped() {
    local dir="$TMPDIR/restore-nullconv"
    _restore_fixture "$dir"
    local out
    out="$(_restore_run "$dir" --dry-run --json)" || fail "restore dry-run failed: $out"
    # The nullconv task has no provider task id: it is reported and skipped.
    local skipped
    skipped="$(jq '[.plan[] | select(.tmux_session=="TMUX--nullconv" and .disposition=="insufficient-evidence" and .reason=="provider task id is missing")] | length' <<< "$out")"
    [[ "$skipped" -eq 1 ]] || fail "expected nullconv to be skipped, got $(jq -c '[.plan[]|select(.tmux_session=="TMUX--nullconv")]' <<< "$out")"
    local restored_null
    restored_null="$(jq '[.plan[] | select(.disposition=="restore" and .tmux_session=="TMUX--nullconv")] | length' <<< "$out")"
    [[ "$restored_null" -eq 0 ]] || fail "null conversation_id session should never be restored"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore --yes failed"
    [[ "$(_restore_spawn_count "$dir")" -gt 0 ]] || fail "fixture invalid: nothing was spawned at all"
    ! grep -q "nullconv" "$dir/launch.log" || fail "nullconv should not appear in launch log"
    echo "ok: null conversation_id skipped"
}

test_restore_dry_run_spawns_nothing() {
    local dir="$TMPDIR/restore-dryrun"
    _restore_fixture "$dir"
    local out
    out="$(_restore_run "$dir" --dry-run --json)" || fail "restore dry-run failed: $out"
    [[ "$(jq '[.plan[] | select(.disposition=="restore")] | length' <<< "$out")" -gt 0 ]] \
        || fail "fixture invalid: the plan has no restore candidates"
    _restore_run "$dir" --dry-run --quiet >/dev/null 2>&1 || fail "restore --dry-run --quiet failed"
    local log_content
    log_content="$(cat "$dir/launch.log")"
    [[ -z "$log_content" ]] || fail "dry-run should not write to launch log, got: $log_content"
    echo "ok: dry-run spawns nothing"
}

test_restore_gate_stops_below_threshold() {
    local dir="$TMPDIR/restore-gate"
    _restore_fixture "$dir"
    local rc=0
    CCTRL_FAKE_MEM_FREE_PCT=5 _restore_run "$dir" --yes --quiet >/dev/null 2>"$dir/err" || rc=$?
    # Memory below CCTRL_MEM_FREE_MIN_PCT stops restore before any spawn (exit 1).
    [[ "$rc" -eq 1 ]] || fail "expected exit 1 when memory below threshold, got $rc"
    local log_content
    log_content="$(cat "$dir/launch.log")"
    [[ -z "$log_content" ]] || fail "gate should prevent all spawns, got: $log_content"
    assert_contains "$(cat "$dir/err")" "free memory 5% is below 15%"
    echo "ok: resource gate stops below threshold"
}

test_restore_gate_matches_start_rule() {
    # Restore uses start's rule (_res_pressure_reason): stale swap with plenty
    # of RAM free never blocks; swap only counts inside the soft band.
    local dir="$TMPDIR/restore-gate-rule" rc
    _restore_fixture "$dir"
    rc=0; CCTRL_FAKE_MEM_FREE_PCT=88 CCTRL_FAKE_SWAP_MB=20000 _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "swap high + RAM free: expected restore to proceed, got rc $rc"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "swap high + RAM free: expected 4 spawns, got $(_restore_spawn_count "$dir")"

    _restore_fixture "$dir"; : > "$dir/launch.log"
    rc=0; CCTRL_FAKE_MEM_FREE_PCT=18 CCTRL_FAKE_SWAP_MB=9000 _restore_run "$dir" --yes --quiet >/dev/null 2>"$dir/err" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "RAM soft + swap high: expected exit 1, got $rc"
    [[ ! -s "$dir/launch.log" ]] || fail "RAM soft + swap high spawned: $(cat "$dir/launch.log")"
    assert_contains "$(cat "$dir/err")" "free memory 18% is below 20% and swap used 9000MB is at or above 8192MB"

    _restore_fixture "$dir"; : > "$dir/launch.log"
    rc=0; CCTRL_FAKE_MEM_FREE_PCT=18 CCTRL_FAKE_SWAP_MB=100 _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "RAM soft + swap low: expected restore to proceed, got rc $rc"
    [[ "$(_restore_spawn_count "$dir")" -eq 4 ]] || fail "RAM soft + swap low: expected 4 spawns, got $(_restore_spawn_count "$dir")"

    # The env overrides still move the thresholds.
    _restore_fixture "$dir"; : > "$dir/launch.log"
    rc=0; CCTRL_MEM_FREE_SOFT_PCT=90 CCTRL_SWAP_USED_HI_MB=10000 CCTRL_FAKE_MEM_FREE_PCT=88 CCTRL_FAKE_SWAP_MB=20000 \
        _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 1 ]] || fail "overridden soft band: expected exit 1, got $rc"
    [[ ! -s "$dir/launch.log" ]] || fail "overridden soft band spawned: $(cat "$dir/launch.log")"
    _restore_fixture "$dir"; : > "$dir/launch.log"
    rc=0; CCTRL_MEM_FREE_MIN_PCT=90 CCTRL_FAKE_MEM_FREE_PCT=88 CCTRL_FAKE_SWAP_MB=0 \
        _restore_run "$dir" --yes --quiet >/dev/null 2>"$dir/err" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "overridden floor: expected exit 1, got $rc"
    assert_contains "$(cat "$dir/err")" "free memory 88% is below 90%"
    echo "ok: restore gate matches start's rule"
}

test_restore_gate_rechecks_between_waves() {
    # The gate runs again before every later wave: memory that drops during the
    # wave pause stops restore at the boundary with the count so far.
    local dir="$TMPDIR/restore-gate-waves" rc=0
    _restore_fixture "$dir"
    printf '80\n' > "$dir/mem"
    cat > "$dir/bin/sleep" <<'SH'
#!/usr/bin/env bash
printf '5\n' > "${RESTORE_TEST_MEM_FILE:?}"
SH
    chmod +x "$dir/bin/sleep"
    RESTORE_TEST_MEM_FILE="$dir/mem" CCTRL_FAKE_MEM_FREE_PCT= CCTRL_FAKE_MEM_FREE_PCT_FILE="$dir/mem" \
        CCTRL_RESTORE_WAVE_SIZE=2 CCTRL_RESTORE_WAVE_PAUSE=1 CCTRL_RESTORE_TIMEOUT=60 \
        _restore_run "$dir" --yes >/dev/null 2>"$dir/err" || rc=$?
    # The gate now WAITS for the number to recover; with it stuck, the run ends
    # at its total timeout with the rest deferred (75).
    [[ "$rc" -eq 75 ]] || fail "expected exit 75 when memory stays low between waves, got $rc"
    [[ "$(_restore_spawn_count "$dir")" -eq 2 ]] || fail "expected only the first wave (2) spawned, got $(_restore_spawn_count "$dir")"
    assert_contains "$(cat "$dir/err")" "holding: free memory 5% is below 15%"
    echo "ok: restore gate re-checks between waves"
}

test_res_pressure_reason_rule() {
    # The shared rule start's guardrail and restore both call.
    (
        CCTRL_NO_MAIN=1 source "$ROOT/cctrl"
        local out
        CCTRL_FAKE_MEM_FREE_PCT=88 CCTRL_FAKE_SWAP_MB=20000 _res_pressure_reason && fail "swap alone counted as pressure"
        CCTRL_FAKE_MEM_FREE_PCT=14 CCTRL_FAKE_SWAP_MB=0 _res_pressure_reason >/dev/null || fail "below floor not pressure"
        CCTRL_FAKE_MEM_FREE_PCT=19 CCTRL_FAKE_SWAP_MB=8191 _res_pressure_reason && fail "soft band + swap below hi counted"
        out="$(CCTRL_FAKE_MEM_FREE_PCT=19 CCTRL_FAKE_SWAP_MB=8192 _res_pressure_reason)" || fail "soft band + swap at hi not pressure"
        [[ "$out" == "free memory 19% is below 20% and swap used 8192MB is at or above 8192MB" ]] || fail "unexpected reason: $out"
        CCTRL_FAKE_MEM_FREE_PCT=20 CCTRL_FAKE_SWAP_MB=99999 _res_pressure_reason && fail "at soft threshold counted"
        # Start's guardrail: no TTY refuses under pressure; --force / CCTRL_FORCE bypass.
        CCTRL_FAKE_MEM_FREE_PCT=88 CCTRL_FAKE_SWAP_MB=20000 _launch_resource_guardrail false </dev/null >/dev/null 2>&1 || fail "start refused on swap alone"
        CCTRL_FAKE_MEM_FREE_PCT=10 _launch_resource_guardrail false </dev/null >/dev/null 2>&1 && fail "start launched below floor without TTY"
        CCTRL_FAKE_MEM_FREE_PCT=10 _launch_resource_guardrail true </dev/null >/dev/null 2>&1 || fail "--force did not bypass"
        CCTRL_FORCE=1 CCTRL_FAKE_MEM_FREE_PCT=10 _launch_resource_guardrail false </dev/null >/dev/null 2>&1 || fail "CCTRL_FORCE did not bypass"
        true
    ) || fail "_res_pressure_reason rule"
    echo "ok: shared memory-pressure rule"
}

test_restore_limit_caps_spawns() {
    local dir="$TMPDIR/restore-limit"
    _restore_fixture "$dir"
    local limit_rc=0
    _restore_run "$dir" --limit 2 --yes --quiet >/dev/null 2>&1 || limit_rc=$?
    [[ "$limit_rc" -eq 75 ]] || fail "rows deferred by --limit are still pending at the end: expected 75, got $limit_rc"
    local spawn_count
    spawn_count="$(_restore_spawn_count "$dir")"
    [[ "$spawn_count" -le 2 ]] || fail "expected at most 2 spawns with --limit 2, got $spawn_count"
    [[ "$spawn_count" -eq 2 ]] || fail "expected --limit 2 to still spawn 2 of 4 candidates, got $spawn_count"
    echo "ok: --limit caps spawns"
}

test_restore_no_tty_no_yes_refused() {
    local dir="$TMPDIR/restore-notty"
    _restore_fixture "$dir"
    local rc=0
    _restore_run "$dir" < /dev/null >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 78 ]] || fail "expected exit 78 with no TTY and no --yes, got $rc"
    [[ ! -s "$dir/launch.log" ]] || fail "no-TTY restore without --yes spawned: $(cat "$dir/launch.log")"
    echo "ok: no TTY no --yes is refused"
}

test_restore_unknown_schema_refused() {
    local dir="$TMPDIR/restore-schema"
    _restore_fixture "$dir"
    cat > "$dir/snapshots/bad.json" <<'JSON'
{"schema_version": 42, "hostname": "test-host", "sessions": []}
JSON
    local out rc=0
    out="$(SR_FROM="$dir/snapshots/bad.json" _restore_run "$dir" --yes --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "expected exit 64 for unknown schema, got $rc"
    assert_contains "$out" "42"
    assert_contains "$out" "unsupported snapshot schema"
    [[ ! -s "$dir/launch.log" ]] || fail "unknown schema spawned"
    echo "ok: unknown schema_version refused"
}

test_restore_stale_snapshot_refused() {
    local dir="$TMPDIR/restore-stale"
    _restore_fixture "$dir"
    local old_iso
    old_iso="$(date -u -v-2d +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "2 days ago" +"%Y-%m-%dT%H:%M:%SZ")"
    jq --arg old "$old_iso" '.generated_at = $old' "$dir/snapshots/latest.json" > "$dir/snapshots/old.json"
    local out rc=0
    out="$(SR_FROM="$dir/snapshots/old.json" CCTRL_RESTORE_MAX_SNAPSHOT_AGE=86400 _restore_run "$dir" --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "expected exit 64 for stale snapshot without --stale-ok, got $rc"
    assert_contains "$out" "snapshot is stale"
    # --stale-ok is the explicit override: the same snapshot then plans normally.
    rc=0
    out="$(SR_FROM="$dir/snapshots/old.json" CCTRL_RESTORE_MAX_SNAPSHOT_AGE=86400 _restore_run "$dir" --stale-ok --dry-run --json 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "--stale-ok did not accept the stale snapshot (rc=$rc): $out"
    [[ ! -s "$dir/launch.log" ]] || fail "stale snapshot spawned"
    echo "ok: stale snapshot refused"
}

test_restore_host_mismatch_refused() {
    local dir="$TMPDIR/restore-host"
    _restore_fixture "$dir"
    jq '.hostname = "other-machine" | .host_id = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"' "$dir/snapshots/latest.json" > "$dir/snapshots/other.json"
    local out rc=0
    out="$(SR_FROM="$dir/snapshots/other.json" _restore_run "$dir" --yes --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "expected exit 64 for host mismatch, got $rc"
    assert_contains "$out" "other-machine"
    assert_contains "$out" "test-host"
    [[ ! -s "$dir/launch.log" ]] || fail "host-mismatched snapshot spawned"
    echo "ok: host mismatch refused"
}

test_restore_cap_fails_closed() {
    # The live inventory (which the active cap counts) comes from the real
    # task catalogue here, with tmux absent from PATH. Restore must fail
    # closed: evidence unavailable (69), nothing spawned.
    local dir="$TMPDIR/restore-capfail"
    _restore_fixture "$dir"
    rm -f "$dir/bin/tmux"
    [[ ! -x /usr/bin/tmux && ! -x /bin/tmux && ! -x /usr/sbin/tmux && ! -x /sbin/tmux ]] \
        || fail "fixture invalid: tmux is on the reduced PATH"
    command -v jq >/dev/null && ln -sf "$(command -v jq)" "$dir/bin/jq"
    local out rc=0
    out="$(SR_PATH="$(_test_path --sbin "$dir/bin")" SR_CATALOGUE="" _restore_run "$dir" --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "expected exit 69 when the live inventory is unavailable, got $rc: $out"
    assert_contains "$out" "unavailable"
    [[ ! -s "$dir/launch.log" ]] || fail "restore spawned without a live inventory: $(cat "$dir/launch.log")"
    echo "ok: cap fails closed"
}

test_restore_wave_pacing() {
    local dir="$TMPDIR/restore-wave"
    _restore_fixture "$dir"
    CCTRL_RESTORE_WAVE_SIZE=2 CCTRL_RESTORE_WAVE_PAUSE=0 _restore_run "$dir" --yes --quiet >/dev/null 2>&1 \
        || fail "waved restore failed"
    # With 4 restorable sessions and wave size 2, we should get 4 spawns across 2 waves
    local spawn_count
    spawn_count="$(_restore_spawn_count "$dir")"
    [[ "$spawn_count" -eq 4 ]] || fail "expected 4 spawns with wave pacing, got $spawn_count"
    echo "ok: wave pacing"
}

test_restore_already_live_skipped() {
    local dir="$TMPDIR/restore-live"
    _restore_fixture "$dir"
    # conv-aaa-111 currently has a live cctrl tmux owner.
    jq '(.rows[] | select(.provider_task_id=="conv-aaa-111") | .action_capabilities.tmux_attach) = {supported:true,reason:"available"}' \
        "$dir/catalogue.json" > "$dir/catalogue-live.json"

    local out
    out="$(SR_CATALOGUE="$dir/catalogue-live.json" _restore_run "$dir" --yes --json 2>&1)" || fail "restore failed: $out"
    local already
    already="$(jq '.counts["already-live"] // 0' <<< "$out")"
    [[ "$already" -ge 1 ]] || fail "expected at least 1 already-live, got $already"
    jq -e 'any(.plan[]; .provider_task_id=="conv-aaa-111" and .disposition=="already-live")' <<< "$out" >/dev/null \
        || fail "the live task was not reported already-live"
    [[ "$(_restore_spawn_count "$dir")" -gt 0 ]] || fail "fixture invalid: nothing was spawned at all"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "already-live conversation should not be spawned"
    echo "ok: already-live skipped"
}

test_launch_flags_for_prefers_metadata_profile() {
    # Plan 071 phase 6: launch_flags_for prefers the metadata record's own
    # `profile` field over re-parsing launch_command -- a default-sourced
    # profile has no `--profile` token in argv at all, so only the metadata
    # field can recover it for restore/realign. A pre-change record (no such
    # field) still falls back to the argv parse.
    local meta="$TMPDIR/p6-launch-flags-meta"
    mkdir -p "$meta"
    cat > "$meta/TMUX--default-sourced.json" <<'JSON'
{"tmux_session":"TMUX--default-sourced","name":"TMUX--default-sourced","launch_command":"cd /tmp && cctrl start --foreground --name TMUX--default-sourced","profile":"work"}
JSON
    cat > "$meta/TMUX--pre-change.json" <<'JSON'
{"tmux_session":"TMUX--pre-change","name":"TMUX--pre-change","launch_command":"cd /tmp && cctrl start --foreground --profile legacy-work --name TMUX--pre-change"}
JSON

    local out
    out="$(python3 "$ROOT/lib/snapshot_restore.py" launch-flags --metadata-dir "$meta" --name TMUX--default-sourced)"
    assert_contains "$out" '"profile": "work"'
    out="$(python3 "$ROOT/lib/snapshot_restore.py" launch-flags --metadata-dir "$meta" --name TMUX--pre-change)"
    assert_contains "$out" '"profile": "legacy-work"'
    echo "ok: launch_flags_for prefers metadata profile, falls back to argv"
}

test_restore_launch_config_replay() {
    local dir="$TMPDIR/restore-config"
    _restore_fixture "$dir"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    local log
    log="$(cat "$dir/launch.log")"
    # Check that launch_flags.model produces --model in the launch log
    assert_contains "$log" "--model claude-sonnet-4"
    assert_contains "$log" "--model claude-fable-5"
    assert_contains "$log" "--model claude-opus-4"
    # Check --no-bridge for bigone
    assert_contains "$log" "--no-bridge"
    # Check --peer and --permission-mode for cctrl session
    assert_contains "$log" "--peer fleet-mgr"
    assert_contains "$log" "--permission-mode bypassPermissions"
    # Check --profile for bigone
    assert_contains "$log" "--profile deep-work"
    # The Codex task comes back on the Codex agent
    assert_contains "$log" "--agent codex"
    echo "ok: launch config replay"
}

test_restore_no_force_structural() {
    # Structural: the _session_restore function body (excluding comments and
    # --force-host references) must not contain --force.
    local body
    body="$(sed -En '/^_session_restore(_core)?\(\) \{/,/^}/p' "$ROOT/cctrl" | grep -v '^\s*#' | grep -v 'force-host\|force_host')"
    if grep -q -- '--force' <<<"$body"; then
        fail "_session_restore contains --force (must never pass --force to cctrl start)"
    fi
    echo "ok: no --force structural"
}

test_restore_no_pane_inference_structural() {
    # Structural: _session_restore must contain no send-keys, paste-buffer,
    # load-buffer, or capture-pane.
    local body
    body="$(sed -En '/^_session_restore(_core)?\(\) \{/,/^}/p' "$ROOT/cctrl" | grep -v '^\s*#')"
    if grep -Eq 'send-keys|paste-buffer|load-buffer|capture-pane' <<<"$body"; then
        fail "_session_restore contains pane inference commands"
    fi
    echo "ok: no pane inference structural"
}

test_restore_already_live_record_join() {
    # The current registry record for conv-bbb-222 is live under a different
    # tmux name than the snapshot captured (TMUX--record-holder vs
    # TMUX--homelab). The exact provider id joins them, so it is already-live.
    local dir="$TMPDIR/restore-recordjoin"
    _restore_fixture "$dir"
    jq '(.rows[] | select(.provider_task_id=="conv-bbb-222")) |= (.tmux_session = "TMUX--record-holder" | .action_capabilities.tmux_attach = {supported:true,reason:"available"})' \
        "$dir/catalogue.json" > "$dir/catalogue-join.json"

    local out
    out="$(SR_CATALOGUE="$dir/catalogue-join.json" _restore_run "$dir" --yes --json 2>&1)" || fail "restore failed: $out"
    local already
    already="$(jq '.counts["already-live"] // 0' <<< "$out")"
    [[ "$already" -ge 1 ]] || fail "expected at least 1 already-live from record join, got $already"
    jq -e 'any(.plan[]; .tmux_session=="TMUX--homelab" and .disposition=="already-live")' <<< "$out" >/dev/null \
        || fail "the record-joined task was not reported already-live"
    ! grep -q "conv-bbb-222" "$dir/launch.log" || fail "record-joined conversation should not be spawned"
    echo "ok: already-live record join"
}

test_restore_exit_codes() {
    local dir="$TMPDIR/restore-exit"
    _restore_fixture "$dir"

    # Exit 0: all-already-live (a snapshot with only one task, and it's already live)
    jq '.tasks = [.tasks[0] | .provider_task_id = "conv-only" | .resume_identity = "conv-only" | .tmux_session = "TMUX--only"]
        | .task_reference_count = 1' "$dir/snapshots/latest.json" > "$dir/snapshots/one.json"
    jq '.rows = [.rows[0] | .provider_task_id = "conv-only" | .tmux_session = "TMUX--live-only"
        | .action_capabilities.tmux_attach = {supported:true,reason:"available"}]' "$dir/catalogue.json" > "$dir/catalogue-one.json"

    local rc=0
    SR_FROM="$dir/snapshots/one.json" SR_CATALOGUE="$dir/catalogue-one.json" _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected exit 0 for all-already-live, got $rc"
    [[ ! -s "$dir/launch.log" ]] || fail "all-already-live restore spawned: $(cat "$dir/launch.log")"

    # Exit 64: unreadable snapshot
    rc=0
    SR_FROM="/nonexistent/path.json" _restore_run "$dir" --yes >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "expected exit 64 for unreadable snapshot, got $rc"

    echo "ok: exit codes"
}

# --- boot restore, step 1: per-row classification, source pinning, exit codes ---

_restore_iso_ago() { # hours ago as RFC 3339 UTC
    date -u -v-"$1"H +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u -d "$1 hours ago" +"%Y-%m-%dT%H:%M:%SZ"
}
_restore_epoch_ago() { # hours ago as epoch seconds
    date -u -v-"$1"H +%s 2>/dev/null || date -u -d "$1 hours ago" +%s
}

test_restore_conflict_row_does_not_block_others() {
    local dir="$TMPDIR/restore-conflict-row" out rc=0
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "one conflict row must give 75 (partial), got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "the three other restorable rows must launch, got: $(cat "$dir/launch.log")"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "the conflict row was launched"
    jq -e '.outcome=="partial" and .exit_code==75 and .ok==false
        and any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="skipped" and .evidence.attention=="conflict")
        and ([.results[] | select(.result=="restored")] | length)==3
        and .result_counts.restored==3 and .result_counts.conflict==1
        and .source_snapshot.selection=="explicit"' <<< "$out" >/dev/null || fail "partial outcome/results wrong: $out"
    echo "ok: a conflict row is skipped alone"
}

test_restore_live_fm_with_conflict_record_is_already_live() {
    local dir="$TMPDIR/restore-live-fm" out rc=0
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    jq '(.rows[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[{"pid":4242,"ppid":1,"started":"x","command":"claude --model m --resume conv-aaa-111 --chrome"}],"error":null}' > "$dir/process.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a running conversation with a conflicted record is already live: expected 0, got $rc: $out"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "the running conversation was launched"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "the other rows must launch, got: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="already-live" and (.reason|contains("conversation already running (pid 4242)")))' <<< "$out" >/dev/null \
        || fail "the FM row was not reported already-live: $out"
    echo "ok: a live conversation beats a conflicted record"
}

test_restore_process_match_is_token_exact() {
    local dir="$TMPDIR/restore-token-exact" out rc=0
    _restore_fixture "$dir"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[
      {"pid":1,"ppid":1,"started":"x","command":"grep conv-aaa-111"},
      {"pid":2,"ppid":1,"started":"x","command":"bash -c \"cctrl start -r conv-aaa-111\""},
      {"pid":3,"ppid":1,"started":"x","command":"claude --resume 99999999-9999-4999-8999-999999999999"},
      {"pid":4,"ppid":1,"started":"x","command":"claude --name conv-aaa-111 --model m"}],"error":null}' > "$dir/process.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "decoy process lines must not block anything (rc=$rc): $out"
    grep -q "conv-aaa-111" "$dir/launch.log" || fail "a grep/bash/longer-id/name line wrongly counted as running: $(cat "$dir/launch.log")"
    echo "ok: process matching is whole-token"
}

test_restore_live_under_other_name_already_live() {
    local dir="$TMPDIR/restore-other-name" out
    _restore_fixture "$dir"
    jq '(.rows[] | select(.provider_task_id=="conv-aaa-111")) |= (.tmux_session="TMUX--other" | .action_capabilities.tmux_attach={supported:true,reason:"available"})' \
        "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || fail "restore failed: $out"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="already-live" and (.reason|contains("live under TMUX--other")))' <<< "$out" >/dev/null \
        || fail "live-elsewhere row not reported: $out"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "a conversation live under another name was launched"
    echo "ok: live under another name is already-live"
}

test_restore_identity_absent_row_is_per_row() {
    local dir="$TMPDIR/restore-absent-row" out rc=0
    _restore_fixture "$dir"
    jq 'del(.rows[] | select(.provider_task_id=="conv-bbb-222"))' "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "one absent identity must be partial (75), not 69; got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "the other rows must launch, got: $(cat "$dir/launch.log")"
    jq -e 'any(.plan[]; .provider_task_id=="conv-bbb-222" and .disposition=="insufficient-evidence" and .reason=="live identity is absent")
        and .outcome=="partial" and .result_counts.ambiguous==1' <<< "$out" >/dev/null || fail "absent row not reported: $out"
    echo "ok: an absent identity is per row"
}

test_restore_global_evidence_missing_still_69() {
    local dir="$TMPDIR/restore-global-69" out rc=0
    _restore_fixture "$dir"
    printf '%s\n' '{"schema_version":1,"status":"unavailable","observed_at":"2026-08-05T12:00:00Z","source_cursor":null,"processes":[],"error":"ps failed"}' > "$dir/process.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "an unavailable process table must exit 69, got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "nothing may launch without the process table"
    jq -e '.outcome=="refused" and .exit_code==69 and (.global_errors|length)>=1 and .global_errors[0].source=="process"' <<< "$out" >/dev/null \
        || fail "global error not reported: $out"
    echo "ok: missing global evidence is still 69"
}

test_restore_all_already_live_exits_0_fast_even_under_pressure() {
    local dir="$TMPDIR/restore-all-live" out rc=0
    _restore_fixture "$dir"
    jq '.rows[].action_capabilities.tmux_attach={supported:true,reason:"available"}' "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
    out="$(CCTRL_FAKE_MEM_FREE_PCT=3 _restore_run "$dir" --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "everything already live must exit 0 even when memory is tight, got $rc: $out"
    assert_contains "$out" "Nothing to restore"
    [[ "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "nothing may launch"
    out="$(CCTRL_FAKE_MEM_FREE_PCT=3 _restore_run "$dir" --yes --json 2>/dev/null)" || fail "json run failed"
    jq -e '.outcome=="complete" and .exit_code==0 and .result_counts.already_live>=4' <<< "$out" >/dev/null || fail "nothing-to-restore json wrong: $out"
    echo "ok: all already live exits 0 without touching the gate"
}

test_restore_boottime_parse_real_formats() {
    local out
    out="$(cctrl_source_eval '_restore_parse_kern_boottime "{ sec = 1794648679, usec = 473696 } Sat Nov 14 10:31:19 2026"')"
    [[ "$out" == 1794648679 ]] || fail "kern.boottime must give the seconds, not usec: got '$out'"
    out="$(cctrl_source_eval '_restore_parse_kern_boottime "{ sec = 1794648679, usec = 0 } Sat Nov 14 10:31:19 2026"')"
    [[ "$out" == 1794648679 ]] || fail "usec = 0 variant: got '$out'"
    out="$(cctrl_source_eval '_restore_parse_kern_boottime "garbage"')"
    [[ -z "$out" ]] || fail "unparseable boottime must be empty: got '$out'"
    out="$(cctrl_source_eval '_restore_parse_kern_boottime "{ usec = 5, sec = 7 }"')"
    [[ -z "$out" ]] || fail "unexpected field order must not guess: got '$out'"
    out="$(cctrl_source_eval '_restore_parse_proc_btime "$(printf "cpu  1 2 3\nbtime 1794648679\nprocesses 5\n")"')"
    [[ "$out" == 1794648679 ]] || fail "Linux btime fixture: got '$out'"
    out="$(cctrl_source_eval '_restore_parse_proc_btime "cpu 1 2 3"')"
    [[ -z "$out" ]] || fail "no btime line must be empty: got '$out'"
    # Through the whole resolver, with the real sysctl text and with a Linux /proc/stat fixture.
    out="$(CCTRL_FAKE_BOOTTIME_SYSCTL="{ sec = 1794648679, usec = 473696 } Sat Nov 14 10:31:19 2026" cctrl_source_eval '_restore_boot_epoch')"
    [[ "$out" == 1794648679 ]] || fail "_restore_boot_epoch via sysctl text: got '$out'"
    printf 'cpu  1 2 3\nbtime 1794648000\n' > "$TMPDIR/fake-proc-stat"
    out="$(CCTRL_FAKE_BOOTTIME_SYSCTL="" CCTRL_FAKE_PROC_STAT_FILE="$TMPDIR/fake-proc-stat" cctrl_source_eval '_restore_boot_epoch')"
    [[ "$out" == 1794648000 ]] || fail "_restore_boot_epoch via /proc/stat fixture: got '$out'"
    echo "ok: boot time parses the seconds from the real kern.boottime and /proc/stat formats"
}

test_restore_pre_boot_real_sysctl_text_selects_snapshot() {
    local dir="$TMPDIR/restore-preboot-sysctl" out rc=0 snaps boot
    _restore_fixture "$dir"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    jq --arg t "$(_restore_iso_ago 3)" '.generated_at=$t | .tasks |= map(.live=true)' "$dir/snapshots/latest.json" > "$snaps/latest.json"
    boot="$(_restore_epoch_ago 2)"
    out="$(CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME_SYSCTL="{ sec = $boot, usec = 473696 } Sat Nov 14 10:31:19 2026" SR_FROM=pre-boot _restore_run "$dir" --dry-run --json 2>/dev/null)" || rc=$?
    jq -e '.source_snapshot.selection=="pre-boot" and .source_snapshot.live_count==5' <<< "$out" >/dev/null \
        || fail "the real sysctl text must select the pre-boot snapshot (rc=$rc): $out"
    echo "ok: --from pre-boot works from the real sysctl text"
}

test_restore_bare_resume_claude_blocks_its_cwd() {
    local dir="$TMPDIR/restore-bare-resume" out rc=0
    _restore_fixture "$dir"
    mkdir -p "$dir/claude-sessions"
    # A live claude resumed through the picker: no id in argv, cwd known, no session file.
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[{"pid":777,"ppid":1,"started":"x","command":"claude --name homelab --resume --chrome","cwd":"/Users/test/dev/cctrl"}],"error":null}' > "$dir/process.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "an unidentified claude in a row's cwd must give 75, got $rc: $out"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "a second claude was launched beside an unidentified live claude"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "rows in other cwds must still launch: $(cat "$dir/launch.log")"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="skipped" and .evidence.attention=="ambiguous" and (.reason|contains("unidentified live claude")))' <<< "$out" >/dev/null \
        || fail "unidentified-claude row not reported: $out"
    # The same process, but its session file names the conversation: already live, not ambiguous.
    : > "$dir/launch.log"
    printf '%s\n' '{"pid":777,"sessionId":"conv-aaa-111","cwd":"/Users/test/dev/cctrl","procStart":"x"}' > "$dir/claude-sessions/777.json"
    rc=0; out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a session file naming the conversation makes it already live (rc=$rc): $out"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="already-live")' <<< "$out" >/dev/null || fail "session-file match not reported: $out"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "the running conversation was launched"
    echo "ok: a bare --resume claude is matched by session file or blocks its cwd"
}

test_restore_every_json_refusal_has_one_shape() {
    local dir="$TMPDIR/restore-refusal-shape" out rc check
    check() { # label expected_rc
        jq -e --argjson rc "$2" '.ok==false and .outcome=="refused" and .exit_code==$rc and ((.error // .reason) | type=="string" and length>0)' <<< "$out" >/dev/null \
            || fail "refusal '$1' is not the one document shape (rc=$rc): $out"
        [[ "$rc" -eq "$2" ]] || fail "refusal '$1': expected exit $2, got $rc"
    }
    _restore_fixture "$dir"
    mkdir -p "$dir/data/snapshots"
    rc=0; out="$(CCTRL_DATA_DIR="$dir/data" SR_FROM=pre-boot CCTRL_FAKE_BOOTTIME_SYSCTL="" CCTRL_FAKE_PROC_STAT_FILE="$dir/none" _restore_run "$dir" --dry-run --json 2>/dev/null)" || rc=$?
    check "boot time unknown" 69
    rc=0; out="$(CCTRL_DATA_DIR="$dir/data" SR_FROM=pre-boot CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 2)" _restore_run "$dir" --dry-run --json 2>/dev/null)" || rc=$?
    check "no pre-boot snapshot" 69
    mv "$dir/host-id" "$dir/host-id.gone"
    rc=0; out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    check "host id missing" 69
    mv "$dir/host-id.gone" "$dir/host-id"
    rc=0; out="$(SR_FROM="$dir/does-not-exist.json" _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    check "snapshot not found" 64
    printf '{"schema_version":9,"tasks":[]}\n' > "$dir/bad-schema.json"
    rc=0; out="$(SR_FROM="$dir/bad-schema.json" _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    check "bad schema" 64
    jq '.host_id="ffffffffffffffffffffffffffffffff"' "$dir/snapshots/latest.json" > "$dir/foreign.json"
    rc=0; out="$(SR_FROM="$dir/foreign.json" _restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    check "host mismatch" 64
    jq '.generated_at="2020-01-01T00:00:00Z"' "$dir/snapshots/latest.json" > "$dir/old.json"
    rc=0; out="$(SR_FROM="$dir/old.json" _restore_run "$dir" --json 2>/dev/null)" || rc=$?
    check "stale snapshot" 64
    rc=0; out="$(_restore_run "$dir" --bogus-flag --json 2>/dev/null)" || rc=$?
    check "unknown flag" 64
    rc=0; out="$(_restore_run "$dir" --json 2>/dev/null </dev/null)" || rc=$?
    check "no terminal, no --yes" 78
    printf '%s\n' '{"schema_version":1,"status":"unavailable","observed_at":"2026-08-05T12:00:00Z","source_cursor":null,"processes":[],"error":"x"}' > "$dir/process.json"
    rc=0; out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    check "process table unavailable" 69
    echo "ok: every --json refusal prints outcome refused with exit_code and a reason"
}

test_restore_only_ignores_attention_on_other_rows() {
    local dir="$TMPDIR/restore-only-attention" out rc=0
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_run "$dir" --only homelab --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "--only homelab must not exit 75 for an unrelated conflict row, got $rc: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 1 ]] || fail "only the homelab row may launch: $(cat "$dir/launch.log")"
    jq -e '.outcome=="complete"' <<< "$out" >/dev/null || fail "outcome must be complete: $out"
    : > "$dir/launch.log"; rc=0
    out="$(_restore_run "$dir" --only cctrl --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "--only on the conflict row itself must still be 75, got $rc: $out"
    echo "ok: --only limits which rows count toward the exit code"
}

_restore_add_named_rows() { # dir name...: clone the homelab row once per full tmux name (snapshot and catalogue)
    local dir="$1" names_json
    shift
    names_json="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
    jq --argjson names "$names_json" '
      (.tasks[] | select(.provider_task_id=="conv-bbb-222")) as $t
      | .tasks += [$names[] | . as $n | $t | .provider_task_id = ("conv-x-" + $n) | .resume_identity = ("conv-x-" + $n)
          | .tmux_session = $n | .display_label = $n | .purpose = "fixture row" | .cwd = "/Users/test/dev/fixture"]
      | .task_reference_count = (.tasks | length) | .catalogue_task_count = (.tasks | length)
      | .restore_candidate_count = (.tasks | length) | .session_count = (.tasks | length)' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    jq --argjson names "$names_json" '
      (.rows[] | select(.provider_task_id=="conv-bbb-222")) as $r
      | .rows += [$names[] | . as $n | $r | .provider_task_id = ("conv-x-" + $n) | .task_key = ("provider:claude:x:" + $n)
          | .tmux_session = $n | .display_title = $n | .cwd = "/Users/test/dev/fixture"]' \
        "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
}

_restore_planned_names() { jq -c '[.plan[] | select(.disposition=="restore") | .tmux_session] | sort' <<< "$1"; }

test_restore_only_exact_matches_whole_names() {
    local dir="$TMPDIR/restore-only-exact" out rc=0
    _restore_fixture "$dir"
    _restore_add_named_rows "$dir" TMUX--ms--portal TMUX--ms--portal--2 TMUX--mbp--portal
    # --only is a substring match: all three portal rows (and the sequence suffix) match.
    out="$(_restore_run "$dir" --only portal --dry-run --json)" || fail "--only dry run failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--mbp--portal","TMUX--ms--portal","TMUX--ms--portal--2"]' ]] \
        || fail "--only portal changed behaviour: $(_restore_planned_names "$out")"
    # --only-exact: the bare name matches the row of every host tag, never the --2 row.
    out="$(_restore_run "$dir" --only-exact portal --dry-run --json)" || fail "--only-exact dry run failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--mbp--portal","TMUX--ms--portal"]' ]] \
        || fail "--only-exact portal must not match portal--2: $(_restore_planned_names "$out")"
    jq -e 'any(.plan[]; .tmux_session=="TMUX--ms--portal--2" and .reason=="filtered by --only-exact")' <<< "$out" >/dev/null \
        || fail "the filtered reason must name --only-exact: $(jq -c '[.plan[]|{tmux_session,reason}]' <<< "$out")"
    # The sequence suffix is part of the name, with or without the prefix.
    out="$(_restore_run "$dir" --only-exact portal--2 --dry-run --json)" || fail "portal--2 failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--ms--portal--2"]' ]] || fail "portal--2: $(_restore_planned_names "$out")"
    out="$(_restore_run "$dir" --only-exact TMUX--ms--portal --dry-run --json)" || fail "full name failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--ms--portal"]' ]] || fail "full name: $(_restore_planned_names "$out")"
    # A name that only has the bare TMUX-- prefix.
    out="$(_restore_run "$dir" --only-exact cctrl --dry-run --json)" || fail "cctrl failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--cctrl"]' ]] || fail "TMUX--cctrl: $(_restore_planned_names "$out")"
    # Repeatable, union; and a union with --only.
    out="$(_restore_run "$dir" --only-exact cctrl --only-exact TMUX--ms--portal--2 --dry-run --json)" || fail "union failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--cctrl","TMUX--ms--portal--2"]' ]] || fail "union: $(_restore_planned_names "$out")"
    out="$(_restore_run "$dir" --only homelab --only-exact portal--2 --dry-run --json)" || fail "mixed union failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--homelab","TMUX--ms--portal--2"]' ]] || fail "--only + --only-exact: $(_restore_planned_names "$out")"
    # Case-sensitive: Cctrl is not cctrl.
    rc=0; out="$(_restore_run "$dir" --only-exact Cctrl --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "a case-different name must match nothing and exit 64, got $rc: $out"
    # A real run launches exactly the exact-matched row.
    _restore_run "$dir" --only-exact portal--2 --yes --quiet >/dev/null 2>&1 || fail "real exact run failed"
    [[ "$(_restore_spawn_count "$dir")" -eq 1 ]] && grep -q 'conv-x-TMUX--ms--portal--2' "$dir/launch.log" || fail "only portal--2 may launch: $(cat "$dir/launch.log")"
    echo "ok: --only-exact matches whole names, never a --N sibling"
}

test_restore_only_exact_unknown_tag_is_not_stripped() {
    local dir="$TMPDIR/restore-only-exact-tags" out rc=0
    _restore_fixture "$dir"
    _restore_add_named_rows "$dir" TMUX--ms--portal TMUX--web--portal TMUX--portal TMUX--portal--2 TMUX--a--b--c TMUX--ms--portal--2 TMUX----portal
    # The first segment is stripped only when it is a known tag (ms, mbp, hosts.json, this host's tag).
    out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact portal --dry-run --json)" || fail "portal failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--ms--portal","TMUX--portal"]' ]] \
        || fail "portal must not match a row under an unknown tag: $(_restore_planned_names "$out")"
    # An empty tag is no tag: with no host tag, portal must not reach TMUX----portal.
    out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG='' _restore_run "$dir" --only-exact portal --dry-run --json)" || fail "no host tag failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--ms--portal","TMUX--portal"]' ]] \
        || fail "an empty tag must not match (no host tag): $(_restore_planned_names "$out")"
    # An inherited variable of the cache's name must not stand in for the host tag.
    out="$(_RESTORE_EXACT_HOST_TAG=web CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact portal --dry-run --json)" || fail "inherited var failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--ms--portal","TMUX--portal"]' ]] \
        || fail "an inherited _RESTORE_EXACT_HOST_TAG must be ignored: $(_restore_planned_names "$out")"
    # A sequence suffix alone is not a name, and a name is not the tail of a longer one.
    rc=0; out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact 2 --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "NAME 2 must match nothing (rc=$rc): $(_restore_planned_names "$out")"
    rc=0; out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact c --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "NAME c must not match TMUX--a--b--c (rc=$rc): $(_restore_planned_names "$out")"
    # The full tmux name always works, whatever its tag.
    out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact TMUX--web--portal --dry-run --json)" || fail "full name failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--web--portal"]' ]] || fail "full name: $(_restore_planned_names "$out")"
    # This host's own tag is known, so the bare name reaches the row.
    out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=web _restore_run "$dir" --only-exact portal --dry-run --json)" || fail "host tag failed: $out"
    [[ "$(_restore_planned_names "$out")" == '["TMUX--ms--portal","TMUX--portal","TMUX--web--portal"]' ]] \
        || fail "this host's tag must be stripped: $(_restore_planned_names "$out")"
    # The front door's pre-scan must skip the value: here NAME is the word --background, so nothing detaches.
    : > "$dir/bg.log"; rc=0
    out="$(CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact --background --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 && ! -s "$dir/bg.log" ]] || fail "--only-exact --background must take the flag as the name, not detach (rc=$rc): $out"
    # A NAME with backslashes is printed as typed.
    rc=0; out="$(CCTRL_HOST_PREFIX='' CCTRL_DEVICE_TAG=ms _restore_run "$dir" --only-exact 'a\nb\c' --dry-run --json 2>"$dir/err")" || rc=$?
    assert_contains "$(cat "$dir/err")" 'a\nb\c'
    echo "ok: --only-exact strips only a known device tag"
}

test_restore_only_exact_unmatched_name_refused() {
    local dir="$TMPDIR/restore-only-exact-miss" out rc=0 err
    _restore_fixture "$dir"
    out="$(_restore_run "$dir" --only-exact nosuch --yes --json 2>"$dir/err")" || rc=$?
    err="$(cat "$dir/err")"
    [[ "$rc" -eq 64 ]] || fail "an unmatched --only-exact name must exit 64, got $rc: $out"
    assert_contains "$err" "--only-exact"
    assert_contains "$err" "nosuch"
    jq -e '.ok==false and .outcome=="refused" and .exit_code==64 and (.error|contains("nosuch")) and (.error|contains("--only-exact"))' <<< "$out" >/dev/null \
        || fail "refusal JSON wrong: $out"
    [[ "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "nothing may launch with an unmatched name"
    # One good name does not rescue a typo: nothing launches.
    rc=0; out="$(_restore_run "$dir" --only-exact homelab --only-exact nosuch --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 && "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "a typo next to a good name must refuse everything (rc=$rc)"
    rc=0; out="$(_restore_run "$dir" --only cctrl --only-exact nosuch --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "a dry run must report the unmatched name too, got $rc"
    rc=0; out="$(_restore_run "$dir" --yes --only-exact 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--only-exact without a value must exit 64, got $rc"
    rc=0; out="$(_restore_run "$dir" --only-exact --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--only-exact --json takes --json as the name and matches nothing, got $rc"
    echo "ok: an --only-exact name that matches no row is refused (64) and named"
}

test_restore_only_exact_every_flag_path_knows_it() {
    local dir="$TMPDIR/restore-only-exact-paths" out rc=0 help
    _restore_fixture "$dir"
    help="$("$ROOT/cctrl" session restore --help)"
    assert_contains "$help" "--only-exact NAME"
    assert_not_contains "$help" "every host tag"
    assert_contains "$("$ROOT/cctrl" session --help 2>&1; "$ROOT/cctrl" --help 2>&1)" "--only-exact NAME"
    assert_contains "$(cat "$ROOT/completions/_cctrl")" "--only-exact["
    # --background forwards it to the detached run, value and all.
    : > "$dir/bg.log"
    CCTRL_RESTORE_BACKGROUND_EXEC_LOG="$dir/bg.log" _restore_run "$dir" --background --only-exact cctrl --yes >/dev/null 2>&1 || fail "background restore failed"
    assert_contains "$(cat "$dir/bg.log")" "--only-exact cctrl"
    # The front door's pre-scan must skip the value: a NAME that looks like a flag is a value.
    rc=0; out="$(_restore_run "$dir" --only-exact --dry-run --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 64 ]] && jq -e '.dry_run==false and (.error|contains("--dry-run"))' <<< "$out" >/dev/null || fail "a flag-shaped value must be taken as the name (rc=$rc): $out"
    # An unrelated conflict row does not count toward the exit code under --only-exact.
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict" | .execution_runtime="conflict" | .lifecycle_state="conflict")' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    : > "$dir/launch.log"; rc=0
    out="$(_restore_run "$dir" --only-exact homelab --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "--only-exact homelab must not exit 75 for an unrelated conflict row, got $rc: $out"
    jq -e '.outcome=="complete"' <<< "$out" >/dev/null || fail "outcome must be complete: $out"
    : > "$dir/launch.log"; rc=0
    out="$(_restore_run "$dir" --only-exact cctrl --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "--only-exact on the conflict row itself must still be 75, got $rc: $out"
    # --boot: only rows live before the boot are candidates; --only-exact narrows them further.
    local bdir="$TMPDIR/restore-only-exact-boot"
    _restore_boot_fixture "$bdir"
    _restore_sleep_stub "$bdir" 'exit 0'
    rc=0; out="$(_restore_boot_run "$bdir" --only-exact homelab --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 && "$(_restore_spawn_count "$bdir")" -eq 1 ]] || fail "--boot --only-exact must launch only the named row (rc=$rc): $(cat "$bdir/launch.log")"
    echo "ok: every --only-exact path agrees (help, completions, background, pre-scan, exit code, --boot)"
}

test_restore_summary_names_deferred_rows() {
    local dir="$TMPDIR/restore-deferred-names" out rc=0 line n names=() listed
    _restore_fixture "$dir"
    for n in $(seq 1 21); do names+=("TMUX--ms--w$n"); done
    _restore_add_named_rows "$dir" "${names[@]}"   # 4 + 21 = 25 restorable rows
    out="$(_restore_run "$dir" --limit 3 --yes 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "25 rows with --limit 3 must be partial (75), got $rc"
    [[ "$(_restore_spawn_count "$dir")" -eq 3 ]] || fail "expected 3 spawns, got $(_restore_spawn_count "$dir")"
    assert_contains "$out" "deferred=22"
    line="$(grep '^Deferred' <<< "$out" || true)"
    [[ -n "$line" ]] || fail "no Deferred line in the summary: $out"
    listed="$(sed -e 's/^[^:]*: //' <<< "$line" | tr ',' '\n' | sed -e 's/^ *//' -e 's/ *$//' | sort)"
    local expected
    expected="$(jq -r '.tasks[] | select(.provider_task_id != null and .tmux_session != "TMUX--nullconv") | .provider_task_id + " " + .tmux_session' "$dir/snapshots/latest.json" \
        | while read -r id tmux; do grep -q -- "$id" "$dir/launch.log" || printf '%s\n' "$tmux"; done | sort)"
    [[ "$(wc -l <<< "$expected" | tr -d ' ')" -eq 22 ]] || fail "fixture invalid: expected 22 deferred names, got: $expected"
    [[ "$listed" == "$expected" ]] || fail "the Deferred line must name every deferred row.
listed:
$listed
expected:
$expected"
    assert_contains "$(grep -i 'only-exact' <<< "$out" | grep -v '^Deferred' | head -n 1)" "--only-exact"
    # Nothing launched at all (--limit 0) still names every deferred row.
    : > "$dir/launch.log"; rc=0
    out="$(_restore_run "$dir" --limit 0 --yes 2>/dev/null)" || rc=$?
    line="$(grep '^Deferred' <<< "$out" || true)"
    [[ -n "$line" ]] || fail "--limit 0 printed no Deferred line: $out"
    listed="$(sed -e 's/^[^:]*: //' <<< "$line" | tr ',' '\n' | sed -e 's/^ *//' -e 's/ *$//' | sort)"
    expected="$(jq -r '.tasks[] | select(.provider_task_id != null and .tmux_session != "TMUX--nullconv") | .tmux_session' "$dir/snapshots/latest.json" | sort)"
    [[ "$(wc -l <<< "$expected" | tr -d ' ')" -eq 25 && "$listed" == "$expected" ]] || fail "--limit 0 must name all 25 rows.
listed:
$listed
expected:
$expected"
    # --json keeps stdout a single document; --quiet prints nothing of this.
    rc=0; : > "$dir/launch.log"
    out="$(_restore_run "$dir" --limit 3 --yes --json 2>/dev/null)" || rc=$?
    jq -e '.result_counts.deferred==22' <<< "$out" >/dev/null || fail "--json stdout must stay one document: $out"
    : > "$dir/launch.log"
    out="$(_restore_run "$dir" --limit 3 --yes --quiet 2>&1)" || true
    assert_not_contains "$out" "Deferred"
    # Rows deferred during the run (a timeout under load) are named too.
    local bdir="$TMPDIR/restore-deferred-names-boot"
    _restore_boot_fixture "$bdir"
    _restore_sleep_stub "$bdir" 'exit 0'
    rc=0; out="$(CCTRL_FAKE_LOAD1=90 CCTRL_RESTORE_TIMEOUT=60 CCTRL_RESTORE_GATE_POLL=30 _restore_boot_run "$bdir" 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 75 ]] || fail "boot timeout must be 75, got $rc"
    line="$(grep '^Deferred' <<< "$out" || true)"
    [[ -n "$line" ]] || fail "run-time deferrals are not named: $out"
    for n in TMUX--cctrl TMUX--homelab TMUX--codexproj TMUX--bigone; do assert_contains "$line" "$n"; done
    echo "ok: the restore summary names every deferred row and how to restore it"
}

test_restore_nothing_to_do_needs_no_confirmation() {
    local dir="$TMPDIR/restore-nothing-no-tty" out rc=0
    _restore_fixture "$dir"
    jq '.rows[].action_capabilities.tmux_attach={supported:true,reason:"available"}' "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
    out="$(_restore_run "$dir" 2>&1 </dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "all rows live, no tty, no --yes must exit 0, got $rc: $out"
    assert_contains "$out" "Nothing to restore"
    assert_not_contains "$out" "needs-user-decision"
    echo "ok: nothing to restore exits 0 without a terminal or --yes"
}

test_restore_failed_launch_exits_1_and_others_still_attempted() {
    local dir="$TMPDIR/restore-fail-others" out rc=0
    _restore_role_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {profile:"no-such-profile"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    : > "$dir/tmux.log"
    out="$(TMUX_LOG="$dir/tmux.log" _restore_run_real "$dir" --only cctrl --only homelab --yes --json 2>/dev/null </dev/null)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "a failed launch must exit 1, got $rc: $out"
    jq -e '.outcome=="failed" and .exit_code==1
        and any(.results[]; .tmux_session=="TMUX--cctrl" and .result=="failed" and .attempts==2)
        and any(.results[]; .tmux_session=="TMUX--homelab" and .result=="restored" and .phase=="wave-1")' <<< "$out" >/dev/null \
        || fail "failed/restored results wrong: $out"
    echo "ok: a failed launch is exit 1 and the other row was still attempted"
}

test_restore_pre_boot_source_selection() {
    local dir="$TMPDIR/restore-preboot" out rc=0 snaps
    _restore_fixture "$dir"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    local pre_name
    pre_name="$(date -u -v-3H +%Y%m%dT%H%M%SZ 2>/dev/null || date -u -d '3 hours ago' +%Y%m%dT%H%M%SZ)"
    jq --arg t "$(_restore_iso_ago 3)" '.generated_at=$t | .tasks |= map(.live=true)' "$dir/snapshots/latest.json" > "$snaps/$pre_name.json"
    jq --arg t "$(_restore_iso_ago 1)" '.generated_at=$t | .tasks=[.tasks[0] | .live=true] | .task_reference_count=1' "$dir/snapshots/latest.json" > "$snaps/post.json"
    cp "$snaps/post.json" "$snaps/latest.json"
    out="$(CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 2)" SR_FROM=pre-boot _restore_run "$dir" --dry-run --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "pre-boot dry run failed (rc=$rc): $out"
    jq -e '.source_snapshot.selection=="pre-boot" and (.source_snapshot.path|test("/20[0-9]{6}T[0-9]{6}Z\\.json$"))
        and .source_snapshot.live_count==5 and (.plan|length)==5
        and (.source_snapshot.why|contains("newest pre-boot snapshot with 5 live"))
        and (.source_snapshot.why|contains("latest.json rejected: captured after boot, 1 live"))' <<< "$out" >/dev/null \
        || fail "pre-boot source wrong: $(jq -c .source_snapshot <<< "$out")"
    echo "ok: --from pre-boot picks the newest snapshot captured before the boot"
}

test_restore_pre_boot_none_found() {
    local dir="$TMPDIR/restore-preboot-none" out rc=0 snaps
    _restore_fixture "$dir"
    snaps="$dir/data/snapshots"; mkdir -p "$snaps"
    jq --arg t "$(_restore_iso_ago 1)" '.generated_at=$t | .tasks |= map(.live=true)' "$dir/snapshots/latest.json" > "$snaps/latest.json"
    out="$(CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 2)" SR_FROM=pre-boot _restore_run "$dir" --yes 2>&1)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "no pre-boot snapshot must exit 69, got $rc: $out"
    assert_contains "$out" "before this boot"
    assert_contains "$out" "captured after boot"
    [[ "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "nothing may launch"
    # A pre-boot snapshot with no live sessions, or older than the max age, is no better.
    jq --arg t "$(_restore_iso_ago 3)" '.generated_at=$t | .tasks |= map(.live=false)' "$dir/snapshots/latest.json" > "$snaps/latest.json"
    rc=0; CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 2)" SR_FROM=pre-boot _restore_run "$dir" --yes >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "a pre-boot snapshot with no live sessions must not be used (rc=$rc)"
    jq --arg t "$(_restore_iso_ago 3)" '.generated_at=$t | .tasks |= map(.live=true)' "$dir/snapshots/latest.json" > "$snaps/latest.json"
    rc=0; CCTRL_DATA_DIR="$dir/data" CCTRL_FAKE_BOOTTIME="$(_restore_epoch_ago 2)" CCTRL_RESTORE_BOOT_MAX_AGE=60 SR_FROM=pre-boot _restore_run "$dir" --yes >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "a snapshot over CCTRL_RESTORE_BOOT_MAX_AGE must not be used (rc=$rc)"
    echo "ok: --from pre-boot refuses when nothing qualifies"
}

test_restore_sibling_running_blocks_name() {
    local dir="$TMPDIR/restore-sibling" out rc=0
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.shadowed_task_ids=["conv-loser-999"])' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[{"pid":777,"ppid":1,"started":"x","command":"claude --resume conv-loser-999"}],"error":null}' > "$dir/process.json"
    out="$(_restore_run "$dir" --yes --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "sibling running is already-live, expected 0, got $rc: $out"
    ! grep -q "conv-aaa-111" "$dir/launch.log" || fail "the name was relaunched while a sibling record runs"
    jq -e 'any(.results[]; .provider_task_id=="conv-aaa-111" and .result=="already-live" and (.reason|contains("a sibling record is running")))' <<< "$out" >/dev/null \
        || fail "sibling-running not reported: $out"
    echo "ok: a running sibling record blocks the name"
}

test_restore_never_mints_host_id() {
    local dir="$TMPDIR/restore-no-hostid" out rc=0
    _restore_fixture "$dir"
    rm -f "$dir/host-id"
    out="$(_restore_run "$dir" --yes 2>&1 </dev/null)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "a missing host id must exit 69, got $rc: $out"
    [[ ! -e "$dir/host-id" ]] || fail "restore created a host id"
    [[ "$(_restore_spawn_count "$dir")" -eq 0 ]] || fail "nothing may launch without a host id"
    assert_contains "$out" "host id"
    rc=0; out="$(_restore_run "$dir" --dry-run --json 2>/dev/null </dev/null)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "dry-run must refuse too, got $rc"
    jq -e '.ok==false' <<< "$out" >/dev/null || fail "json refusal body: $out"
    [[ ! -e "$dir/host-id" ]] || fail "dry-run created a host id"
    echo "ok: restore never mints a host id"
}

test_restore_plan_strict_keeps_old_codes_cli() {
    local dir="$TMPDIR/restore-strict-cli" rc=0
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.provider_task_id=="conv-aaa-111")) |= (.control_owner="conflict")' "$dir/snapshots/latest.json" > "$dir/snap.tmp"
    local -a argv=(plan --snapshot "$dir/snap.tmp" --catalogue "$dir/catalogue.json" --process "$dir/process.json" --codex-evidence "$dir/codex.json" --host-id "$_SR_HOST_ID" --hostname test-host)
    python3 "$ROOT/lib/snapshot_restore.py" "${argv[@]}" >/dev/null || rc=$?
    [[ "$rc" -eq 0 ]] || fail "plan without --strict must not turn a per-row conflict into an exit code (got $rc)"
    rc=0; python3 "$ROOT/lib/snapshot_restore.py" "${argv[@]}" --strict >/dev/null || rc=$?
    [[ "$rc" -eq 75 ]] || fail "plan --strict must keep exit 75 on a conflict (got $rc)"
    echo "ok: plan --strict keeps the old exit codes"
}
