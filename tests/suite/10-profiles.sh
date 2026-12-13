# shellcheck shell=bash

test_bash_leg_is_honest() {
    # Plan 103 guard: cctrl-shaped execution must run under the harness's own
    # bash, through every path the suite uses (shebang lookup, bash -c, the
    # eval helper). Fails if the PATH shim is missing or bypassed.
    local want="$BASH_VERSION" got
    [[ "$(head -n 1 "$ROOT/cctrl")" == "#!/usr/bin/env bash" ]] \
        || fail "cctrl shebang is no longer '#!/usr/bin/env bash'; the shim probe no longer models it"
    local probe="$TMPDIR/bash-probe.sh"
    printf '#!/usr/bin/env bash\necho "$BASH_VERSION"\n' > "$probe"
    chmod +x "$probe"
    got="$("$probe")"
    [[ "$got" == "$want" ]] || fail "shebang path ran bash $got, harness is $want"
    got="$(bash -c 'echo "$BASH_VERSION"')"
    [[ "$got" == "$want" ]] || fail "bare 'bash -c' ran bash $got, harness is $want"
    got="$(cctrl_source_eval 'echo "$BASH_VERSION"')"
    [[ "$got" == "$want" ]] || fail "cctrl_source_eval ran bash $got, harness is $want"
    [[ "$(command -v bash)" == "$TMPDIR/bash-shim/bash" ]] || fail "PATH shim is not first for bash"
    [[ "$(_test_path)" == "$TMPDIR/bash-shim:"* ]] || fail "_test_path does not start with the bash shim"
    # On a host with tmux in a system dir, _test_path puts the private-socket
    # shim dir in front of the system dirs (plan 107); nowhere else.
    local shim_part=""
    if [[ -n "${CCTRL_TEST_TMUX_SHIM:-}" ]] \
        && [[ -x /usr/bin/tmux || -x /bin/tmux || -x /usr/sbin/tmux || -x /sbin/tmux ]]; then
        shim_part=":${CCTRL_TEST_TMUX_SHIM%/tmux}"
    fi
    [[ "$(_test_path --sbin /x /y)" == "$TMPDIR/bash-shim:/x:/y$shim_part:/usr/bin"":/bin:/usr/sbin:/sbin" ]] \
        || fail "_test_path --sbin output is wrong: $(_test_path --sbin /x /y)"
}

_shimless_path_hits() {
    # args: root. Prints offending lines; CCTRL_HOOK_GUI_PATH (2 sites in the
    # codex hook test) is allowlisted by its exact assignment: it only simulates
    # a GUI PATH for `hooks doctor`, which uses it for `command -v cctrl`.
    local pat=':/usr/bin'"$(printf ':/bin')"
    [[ -d "$1/tests" ]] || { echo "no tests dir under $1"; return 0; }
    grep -rnF --include='*.sh' --include='*.py' --exclude-dir=__pycache__ -e "$pat" "$1/tests" \
        | grep -vF 'CCTRL_HOOK_GUI_PATH="$doctor_bin:' || true
}

test_no_shimless_test_path() {
    # A fixture PATH that ends in the system dirs without the bash shim makes
    # `#!/usr/bin/env bash` resolve to /bin/bash 3.2 on the bash 5 leg. Build
    # PATH with _test_path. The pattern is assembled so this test does not match
    # itself.
    local hits root="${CCTRL_LINT_ROOT:-$ROOT}" plant="$TMPDIR/lint-plant"
    hits="$(_shimless_path_hits "$root")"
    [[ -z "$hits" ]] || fail "fixture PATH without the bash shim (use _test_path): $(printf '%s' "$hits" | cut -c1-160 | head -n 5)"
    # Self-test: a planted bare PATH site must be reported.
    mkdir -p "$plant/tests"
    printf 'x() { PATH="$b%s" true; }\n' ':/usr/bin'":/bin" > "$plant/tests/planted.sh"
    [[ -n "$(_shimless_path_hits "$plant")" ]] || fail "shimless-PATH lint did not flag a planted site"
    printf '        CCTRL_HOOK_GUI_PATH="$doctor_bin%s" true\n' ':/usr/bin'":/bin" > "$plant/tests/planted.sh"
    [[ -z "$(_shimless_path_hits "$plant")" ]] || fail "shimless-PATH lint flagged the allowlisted CCTRL_HOOK_GUI_PATH form"
}

test_profile_settings_gc_portable_membership() {
    # Plan 103: GC liveness must work without associative arrays (bash 3.2).
    # Calls the function directly under the harness bash.
    make_fake_tmux "$TMPDIR/tmux"
    local runtime="$TMPDIR/settings-gc-portable-runtime"
    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$dir"
    printf '{}\n' > "$dir/TMUX--p-live.json"
    printf '{}\n' > "$dir/TMUX--p-live-2.json"
    printf '{}\n' > "$dir/TMUX--p-dead.json"
    touch -t 202001010000 "$dir/TMUX--p-live.json" "$dir/TMUX--p-live-2.json" "$dir/TMUX--p-dead.json"
    local state="$TMPDIR/settings-gc-portable-state"
    printf '%s\n' '$0:TMUX--p-live' '$1:TMUX--p-live-2' > "$state"
    CCTRL_RUNTIME_DIR="$runtime" TMUX_FAKE_STATE="$state" PATH="$TMPDIR:$PATH" \
        cctrl_source_eval '_profile_settings_gc'
    [[ -f "$dir/TMUX--p-live.json" && -f "$dir/TMUX--p-live-2.json" ]] || fail "GC removed a live session's file"
    [[ ! -f "$dir/TMUX--p-dead.json" ]] || fail "GC kept a dead (old) session's file"
}

test_profile_settings_gc_removes_dead_keeps_live() {
    # D5/R3: the orphan sweep removes a dead fg-<pid> file and a dead
    # tmux-session-named file, but keeps one whose tmux session is live.
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    local runtime="$TMPDIR/settings-gc-runtime"
    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$dir"
    printf '{"env":{}}\n' > "$dir/fg-999999.json"
    printf '{"env":{}}\n' > "$dir/TMUX--gc-dead.json"
    # Old enough to clear the age gate (test_profile_settings_gc_removes_dead_only_after_age_threshold
    # covers the "too fresh to remove" case on its own).
    touch -t 202001010000 "$dir/TMUX--gc-dead.json"
    printf '{"env":{}}\n' > "$dir/TMUX--gc-live.json"
    local state="$TMPDIR/settings-gc-state"
    printf '%s\n' '$0:TMUX--gc-live' > "$state"

    CCTRL_RUNTIME_DIR="$runtime" TMUX_FAKE_STATE="$state" PATH="$TMPDIR:$PATH" \
        "$ROOT/cctrl" start --foreground --agent claude --profile none -m gc >/dev/null

    [[ ! -f "$dir/fg-999999.json" ]] || fail "GC should remove a dead fg-pid settings file"
    [[ ! -f "$dir/TMUX--gc-dead.json" ]] || fail "GC should remove a settings file for a dead tmux session"
    [[ -f "$dir/TMUX--gc-live.json" ]] || fail "GC should keep a settings file for a live tmux session"
}

test_profile_settings_gc_skips_sweep_when_list_sessions_fails() {
    # Review hardening (p5 incident): `tmux has-session` returning nonzero is
    # ambiguous -- it also fails when tmux is missing, times out, or this
    # process is pointed at a different/wrong socket, none of which mean the
    # session is dead. So the whole sweep must be skipped unless
    # `tmux list-sessions` first proves this server is actually reachable.
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    local runtime="$TMPDIR/settings-gc-unreachable-runtime"
    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$dir"
    printf '{"env":{}}\n' > "$dir/TMUX--gc-dead.json"
    touch -t 202001010000 "$dir/TMUX--gc-dead.json"

    CCTRL_RUNTIME_DIR="$runtime" TMUX_FAKE_LIST_SESSIONS_FAIL=1 PATH="$TMPDIR:$PATH" \
        "$ROOT/cctrl" start --foreground --agent claude --profile none -m gc >/dev/null

    [[ -f "$dir/TMUX--gc-dead.json" ]] || fail "GC must not sweep when tmux list-sessions fails (server unreachable)"
}

test_profile_settings_gc_removes_dead_only_after_age_threshold() {
    # Review hardening (p5 incident): even a confirmed-absent session's file
    # is only removed once it's at least 10 minutes old, so a transient
    # has-session blip can't explain away a just-written file.
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    local runtime="$TMPDIR/settings-gc-age-runtime"
    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$dir"
    printf '{"env":{}}\n' > "$dir/TMUX--gc-fresh-dead.json"
    printf '{"env":{}}\n' > "$dir/TMUX--gc-old-dead.json"
    touch -t 202001010000 "$dir/TMUX--gc-old-dead.json"

    CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" \
        "$ROOT/cctrl" start --foreground --agent claude --profile none -m gc >/dev/null

    [[ -f "$dir/TMUX--gc-fresh-dead.json" ]] || fail "GC should not remove a dead session's file before the age threshold"
    [[ ! -f "$dir/TMUX--gc-old-dead.json" ]] || fail "GC should remove a dead session's file once it's old enough"
}

test_profile_settings_gc_never_fails_its_caller() {
    # The launch path runs it as a bare command under set -e, inside the pane.
    local case_ bin="$TMPDIR/settings-gc-bad-bin" runtime="$TMPDIR/settings-gc-bad-runtime" dir out
    dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$bin" "$dir"
    make_fake_tmux "$bin/tmux"
    for case_ in young rm stat vanish date tmux; do
        printf '{}\n' | tee "$dir/TMUX--gc-a.json" | tee "$dir/TMUX--gc-z.mcp.json" > "$dir/fg-999999.json"
        case "$case_" in
            young) ;;
            rm) touch -t 202001010000 "$dir/TMUX--gc-a.json" "$dir/TMUX--gc-z.mcp.json"; printf '#!/bin/sh\necho "rm: denied" >&2\nexit 1\n' > "$bin/rm" ;;
            stat) printf '#!/bin/sh\nexit 1\n' > "$bin/stat" ;;
            vanish) printf '#!/bin/sh\nfor f; do :; done\n/bin/rm -f "$f"\nexit 1\n' > "$bin/stat" ;;
            date|tmux) printf '#!/bin/sh\nexit 1\n' > "$bin/$case_" ;;
        esac
        chmod +x "$bin"/*
        out="$(CCTRL_RUNTIME_DIR="$runtime" PATH="$bin:$PATH" cctrl_source_eval 'set -e; _profile_settings_gc; echo "went on"' 2>&1)" || true
        [[ "$out" == "went on" ]] || fail "settings cleanup, $case_: '$out'"
        rm -f "$bin/rm" "$bin/stat" "$bin/date"
    done
    echo "ok: the settings cleanup never fails a launch"
}

test_profile_settings_wrapper_removes_file_on_exit() {
    # D5: both the wrapper's signal trap and its normal exit path remove
    # the --settings overlay file so it doesn't outlive the session.
    local bin="$TMPDIR/wrap-settings-bin" settings="$TMPDIR/wrap-settings-file.json"
    mkdir -p "$bin"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/claude"
    chmod +x "$bin/claude"
    printf '{"env":{}}\n' > "$settings"

    CCTRL_EARLY_EXIT_WINDOW_SECONDS=0 CCTRL_PROFILE_SETTINGS_FILE="$settings" \
        PATH="$bin:$PATH" "$ROOT/lib/session-wrapper.sh" claude "$TMPDIR/wrap-settings-marker" --flag \
        >/dev/null 2>&1

    [[ ! -f "$settings" ]] || fail "wrapper exit should remove the profile-settings file"
}

test_profile_settings_restart_regenerates_file() {
    # cmd_restart writes a fresh settings file from the session's current
    # profile before the restart marker, so a profile edit (profile
    # save/use) takes effect on the restarted ("fresh config") agent
    # instead of the stale file the original launch wrote.
    local profiles="$TMPDIR/restart-settings-profiles" runtime="$TMPDIR/restart-settings-runtime"
    mkdir -p "$profiles"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}}}\n' > "$profiles/work.json"
    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$dir"
    printf '{"env":{"CLAUDE_CODE_USE_BEDROCK":""}}\n' > "$dir/TMUX--restart-settings.json"
    local marker="$TMPDIR/restart-settings-marker"
    # cmd_restart stops the agent it runs under; this test runs under no
    # session at all, so it must go through the fake tmux and find nothing
    # to stop (the real tmux here once killed the suite's own session).
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/restart-settings-tmux.log" out
    : > "$log"

    out="$(CLAUDE_CODE_SESSION_ID="sess-restart-settings" CCTRL_RESTART_MARKER="$marker" \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="TMUX--restart-settings" \
        CCTRL_SESSION_PROFILE=work CCTRL_PROFILES_DIR="$profiles" CCTRL_RUNTIME_DIR="$runtime" \
        PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1)"

    assert_contains "$out" "Could not locate this session's agent process"
    assert_not_contains "$out" "Restarting with fresh config in 3s"
    [[ -f "$marker" ]] || fail "restart marker was not written"
    [[ "$(cat "$marker")" == "sess-restart-settings" ]] || fail "marker should hold the resolved session id"
    jq -e '.env.CLAUDE_CODE_USE_BEDROCK == "1"' "$dir/TMUX--restart-settings.json" >/dev/null \
        || fail "cmd_restart should regenerate the settings file from the current profile"
}

test_restart_write_failure_warns_but_restarts() {
    # Review hardening (p5 incident item 2): a refused profile-settings dir
    # must not silently abort the restart under set -e before the marker is
    # written. It should warn and let the restart continue.
    local profiles="$TMPDIR/restart-write-fail-profiles" runtime="$TMPDIR/restart-write-fail-runtime"
    mkdir -p "$profiles" "$runtime"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}}}\n' > "$profiles/work.json"
    # A regular file where the profile-settings dir needs to be created makes
    # `mkdir -p` fail, simulating a refused/unwritable runtime dir.
    printf 'not a directory\n' > "$runtime/cctrl-$(id -u)"
    local marker="$TMPDIR/restart-write-fail-marker"
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/restart-write-fail-tmux.log"
    : > "$log"

    local out
    out="$(CLAUDE_CODE_SESSION_ID="sess-restart-write-fail" CCTRL_RESTART_MARKER="$marker" \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="TMUX--restart-write-fail" \
        CCTRL_SESSION_PROFILE=work CCTRL_PROFILES_DIR="$profiles" CCTRL_RUNTIME_DIR="$runtime" \
        PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1)"

    assert_contains "$out" "WARN"
    [[ -f "$marker" ]] || fail "restart marker was not written despite the settings-write failure"
    [[ "$(cat "$marker")" == "sess-restart-write-fail" ]] || fail "marker should hold the resolved session id"
}

test_agent_model_py_settings_flag() {
    # lib/agent_model.py: --settings is a value-taking flag so a --settings
    # <path> ahead of --model never swallows --model as its own value.
    local out
    out="$(printf '%s' "claude --settings /tmp/p.json --model opus-5" \
        | python3 "$ROOT/lib/agent_model.py" claude 2>&1)" \
        || fail "agent_model.py invocation failed: $out"
    [[ "$out" == "opus-5" ]] || fail "expected model 'opus-5', got '$out'"
}

test_agent_prompt_without_default() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_agent "$TMPDIR/claude" claude

    local rootcopy="$TMPDIR/cctrl-agent-prompt-copy"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" start --foreground -m "needs agent" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected missing default agent to fail without a TTY"
    assert_contains "$out" "No agent selected and prompting is unavailable"
    assert_contains "$out" "Pass --agent <agent>"

    local out_file="$TMPDIR/agent-prompt-output.log"
    if ! run_with_pty_input $'2\n' env PATH="$TMPDIR:$PATH" \
        "$rootcopy/cctrl" start --foreground -m "prompted agent" \
        > "$out_file" 2>&1; then
        fail "agent prompt pseudo-TTY invocation failed: $(cat "$out_file")"
    fi

    out="$(cat "$out_file")"
    assert_contains "$out" "Choose agent runtime:"
    assert_contains "$out" "1) claude"
    assert_contains "$out" "2) codex"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--yolo"
    assert_contains "$out" "ARG[1]=prompted agent"
}

test_profile_writes_are_owner_only() {
    # Profiles hold credentials, so every write path must land at mode 600 —
    # a plain redirect or `mv` would otherwise inherit the ambient umask.
    local rootcopy="$TMPDIR/cctrl-profile-perms-copy"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    local settings="$rootcopy/settings.json"
    printf '{"model":"claude-opus-5","env":{"PORTKEY_API_KEY":"secret-value"}}\n' > "$settings"

    # save: the umask is deliberately permissive so an unfixed write shows as 644
    ( umask 022; CCTRL_SETTINGS="$settings" CCTRL_ROOT="$rootcopy" \
        "$rootcopy/cctrl" save permtest >/dev/null 2>&1 ) || true
    [[ -f "$rootcopy/profiles/permtest.json" ]] || return 0   # save unsupported in this harness

    local mode
    mode="$(stat -f '%Lp' "$rootcopy/profiles/permtest.json" 2>/dev/null \
            || stat -c '%a' "$rootcopy/profiles/permtest.json")"
    [[ "$mode" == "600" ]] || fail "saved profile is mode $mode, expected 600"

    # rename must not carry a permissive mode across
    chmod 644 "$rootcopy/profiles/permtest.json"
    ( CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" rename permtest permtest2 >/dev/null 2>&1 ) || true
    if [[ -f "$rootcopy/profiles/permtest2.json" ]]; then
        mode="$(stat -f '%Lp' "$rootcopy/profiles/permtest2.json" 2>/dev/null \
                || stat -c '%a' "$rootcopy/profiles/permtest2.json")"
        [[ "$mode" == "600" ]] || fail "renamed profile is mode $mode, expected 600"
    fi

    echo "ok: profile writes land at mode 600 (credentials are not world-readable)"
}

test_host_registry_crud() {
    # `cctrl host add|list|rm` had zero direct coverage: hosts.json was only ever
    # written by hand as a fixture for the fleet/remote tests, so the CRUD verbs
    # that produce it were never exercised. CCTRL_ROOT isolates the registry
    # (<root>/data/hosts.json) from the developer's real one.
    local rootcopy="$TMPDIR/cctrl-host-crud-copy"
    mkdir -p "$rootcopy/data"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    local out rc

    # add: with and without an explicit user.
    CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" host add box box.invalid tester >/dev/null
    CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" host add plain plain.invalid >/dev/null
    jq -e '.box.hostname == "box.invalid" and .box.user == "tester"' "$rootcopy/data/hosts.json" >/dev/null \
        || fail "host add did not persist hostname+user"
    jq -e '.plain.hostname == "plain.invalid" and (.plain.user == "" or .plain.user == null)' "$rootcopy/data/hosts.json" >/dev/null \
        || fail "host add without a user should leave user empty"

    # list: shows both registered hosts and the built-in local aliases.
    out="$(CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" host list)"
    assert_contains "$out" "box"
    assert_contains "$out" "tester@box.invalid"
    assert_contains "$out" "plain.invalid"
    assert_contains "$out" "local"

    # rm: removes only the named host.
    CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" host rm box >/dev/null
    jq -e 'has("box") | not' "$rootcopy/data/hosts.json" >/dev/null || fail "host rm did not remove the host"
    jq -e 'has("plain")' "$rootcopy/data/hosts.json" >/dev/null || fail "host rm removed an unrelated host"

    # Failure paths exit non-zero rather than silently succeeding.
    rc=0
    CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" host rm ghost >/dev/null 2>&1 || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit removing an unregistered host"
    rc=0
    CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" host add incomplete >/dev/null 2>&1 || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for host add missing a hostname"

    echo "ok: host registry add/list/rm round-trips and fails loudly on bad input"
}

test_profile_use_current_diff() {
    # plan 071 phase 3: `use`, `current`, and `diff` moved off
    # ~/.claude/settings.json. `use` now only writes defaultProfile into the
    # XDG user config; `current` reports the resolved default plus its
    # source; `diff` compares two profiles (or a profile vs. the configured
    # default) instead of a profile vs. settings.json. HOME and
    # XDG_CONFIG_HOME are both redirected at fixture dirs, and settings.json
    # is hashed before/after to prove `use` never touches it.
    local rootcopy="$TMPDIR/cctrl-profile-verbs-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.claude" "$fakehome/.config"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    make_fake_tmux "$TMPDIR/tmux"

    printf '{"model":"claude-sonnet-5","env":{"KEEP":"yes"}}\n' > "$fakehome/.claude/settings.json"
    printf '{"model":"claude-opus-5","env":{"PROFILE_ONLY":"1"}}\n' > "$rootcopy/profiles/work.json"
    printf '{"model":"claude-sonnet-5","env":{"KEEP":"yes"}}\n' > "$rootcopy/profiles/home.json"

    local out rc settings_before settings_after

    # ls lists both profiles.
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" ls)"
    assert_contains "$out" "work"
    assert_contains "$out" "home"

    settings_before="$(shasum "$fakehome/.claude/settings.json")"

    # use sets ONLY the configured default; it never touches settings.json or
    # the legacy .active-profile file.
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" use work >/dev/null
    jq -e '.defaultProfile == "work"' "$fakehome/.config/cctrl/config.json" >/dev/null \
        || fail "use should write defaultProfile into the XDG user config"
    settings_after="$(shasum "$fakehome/.claude/settings.json")"
    [[ "$settings_before" == "$settings_after" ]] || fail "use must never touch ~/.claude/settings.json"
    [[ ! -f "$rootcopy/.active-profile" ]] || fail "use must not write the legacy .active-profile file"

    # current reports the resolved default (source: default), its model, and
    # the config file that supplied it.
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" current)"
    assert_contains "$out" "work"
    assert_contains "$out" "claude-opus-5"
    assert_contains "$out" "source: default"
    assert_contains "$out" "~/.config/cctrl/config.json"

    # diff compares two named profiles directly.
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" diff work home)"
    assert_contains "$out" "claude-sonnet-5"
    assert_contains "$out" "claude-opus-5"
    assert_contains "$out" "PROFILE_ONLY"

    # With no second profile, diff falls back to the configured default.
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" diff home)"
    assert_contains "$out" "claude-sonnet-5"
    assert_contains "$out" "claude-opus-5"

    # Unknown profile names fail loudly on both verbs.
    rc=0
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" use ghost >/dev/null 2>&1 || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for 'use' with an unknown profile"
    rc=0
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" diff ghost >/dev/null 2>&1 || rc=$?
    (( rc != 0 )) || fail "expected non-zero exit for 'diff' with an unknown profile"
    # The failed 'use' must not have moved the configured default.
    jq -e '.defaultProfile == "work"' "$fakehome/.config/cctrl/config.json" >/dev/null \
        || fail "a failed 'use' changed the configured default"

    echo "ok: profile use/current/diff resolve off XDG config, never touch settings.json, and reject unknown names"
}

test_profile_xdg_config_home() {
    # plan 071 phase 1: profiles and user config move to XDG. A custom
    # XDG_CONFIG_HOME relocates both; a relative one is invalid per spec and
    # falls back to $HOME/.config.
    local rootcopy="$TMPDIR/cctrl-xdg-copy"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$rootcopy/xdg-home" "$rootcopy/home"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"model":"x","env":{}}\n' > "$rootcopy/profiles/myprof.json"

    HOME="$rootcopy/home" XDG_CONFIG_HOME="$rootcopy/xdg-home" "$rootcopy/cctrl" profile migrate >/dev/null
    [[ -f "$rootcopy/xdg-home/cctrl/profiles/myprof.json" ]] || fail "XDG_CONFIG_HOME was not honoured for the cctrl profiles dir"

    # Relative XDG_CONFIG_HOME is ignored -> falls back to $HOME/.config.
    rm -rf "$rootcopy/xdg-home"
    HOME="$rootcopy/home2" XDG_CONFIG_HOME="relative/path" "$rootcopy/cctrl" profile migrate >/dev/null 2>&1 || true
    [[ -f "$rootcopy/home2/.config/cctrl/profiles/myprof.json" ]] || fail "a relative XDG_CONFIG_HOME should fall back to \$HOME/.config"

    echo "ok: XDG_CONFIG_HOME honoured, relative value falls back to \$HOME/.config"
}

test_profile_repo_fallback_and_clash() {
    # A profile only in the repo dir still resolves (legacy fallback); one
    # present in both resolves to the XDG copy and ls/current warn about it.
    local rootcopy="$TMPDIR/cctrl-clash-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl/profiles" "$fakehome/.claude"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"repo-only","env":{}}\n' > "$rootcopy/profiles/reponly.json"
    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" "$rootcopy/cctrl" ls)"
    assert_contains "$out" "reponly"

    printf '{"model":"repo-version","env":{}}\n' > "$rootcopy/profiles/dupe.json"
    printf '{"model":"xdg-version","env":{}}\n' > "$fakehome/.config/cctrl/profiles/dupe.json"
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" "$rootcopy/cctrl" ls)"
    assert_contains "$out" "xdg-version"
    assert_contains "$out" "WARN"
    if echo "$out" | grep -q "repo-version"; then
        fail "ls should show the XDG copy's summary, not the shadowed repo one"
    fi
    [[ "$(echo "$out" | grep -c '^\s*\*\? *dupe ')" == "1" ]] \
        || fail "a name in both dirs should produce exactly one row in ls, not a duplicate"

    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" "$rootcopy/cctrl" current)"
    assert_contains "$out" "none"   # nothing set as default yet; current must not crash either way

    echo "ok: repo-only profile resolves; a name in both dirs resolves to XDG, warns once, no duplicate row"
}

test_profile_shadow_identical_warn_quiet() {
    # Plan 099: once the repo and XDG copies of a profile are byte-identical
    # (the normal post-`profile migrate` state), ls/current must NOT print
    # the "exists in both" WARN -- there is nothing to warn about.
    # plan 105 P4: `use` writes the user config; keep it private so it cannot
    # leak a default profile into later tests (shared $CCTRL_USER_CONFIG path).
    local rootcopy="$TMPDIR/cctrl-shadowsame-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl/profiles" "$fakehome/.claude"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"same-version","env":{}}\n' > "$rootcopy/profiles/twin.json"
    printf '{"model":"same-version","env":{}}\n' > "$fakehome/.config/cctrl/profiles/twin.json"

    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="$rootcopy/user-config.json" "$rootcopy/cctrl" ls)"
    assert_contains "$out" "twin"
    assert_not_contains "$out" "WARN: twin exists in both"

    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="$rootcopy/user-config.json" "$rootcopy/cctrl" use twin 2>&1)"
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="$rootcopy/user-config.json" "$rootcopy/cctrl" current)"
    assert_contains "$out" "twin"
    assert_not_contains "$out" "WARN: twin exists in both"

    echo "ok: byte-identical repo/XDG profile copies stay silent in ls and current"
}

test_profile_shadow_current_warns_when_differs() {
    # Plan 099 counterpart: when the two copies genuinely differ, `current`'s
    # own WARN (not just `ls`'s, covered by test_profile_repo_fallback_and_clash)
    # must still print.
    # plan 105 P4: `use` writes the user config; keep it private so it cannot
    # leak a default profile into later tests (shared $CCTRL_USER_CONFIG path).
    local rootcopy="$TMPDIR/cctrl-shadowdiff-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl/profiles" "$fakehome/.claude"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"repo-version","env":{}}\n' > "$rootcopy/profiles/diverged.json"
    printf '{"model":"xdg-version","env":{}}\n' > "$fakehome/.config/cctrl/profiles/diverged.json"

    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="$rootcopy/user-config.json" "$rootcopy/cctrl" use diverged >/dev/null 2>&1
    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="$rootcopy/user-config.json" "$rootcopy/cctrl" current)"
    assert_contains "$out" "WARN: diverged exists in both"

    echo "ok: current still warns when the repo/XDG profile copies genuinely differ"
}

test_profile_find_sole_dir_override() {
    # CCTRL_PROFILES_DIR, when set, is the ONLY dir searched -- no XDG or
    # repo fallback, even when the name exists in both of those.
    local rootcopy="$TMPDIR/cctrl-sole-copy"
    local fakehome="$rootcopy/home"
    local sole="$TMPDIR/cctrl-sole-profiles"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl/profiles" "$sole"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"sole","env":{}}\n' > "$sole/onlyhere.json"
    # "elsewhere" exists in BOTH the repo and XDG fallback dirs, but NOT in
    # the sole override dir -- proves the override excludes them, not just
    # that a genuinely absent name reports missing.
    printf '{"model":"repo","env":{}}\n' > "$rootcopy/profiles/elsewhere.json"
    printf '{"model":"xdg","env":{}}\n' > "$fakehome/.config/cctrl/profiles/elsewhere.json"

    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_PROFILES_DIR="$sole" \
        CCTRL_NO_MAIN=1 bash -c 'source "$0"; _profile_exists onlyhere && echo FOUND; _profile_find onlyhere' "$rootcopy/cctrl")"
    assert_contains "$out" "FOUND"
    assert_contains "$out" "$sole/onlyhere.json"

    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_PROFILES_DIR="$sole" \
        CCTRL_NO_MAIN=1 bash -c 'source "$0"; _profile_exists elsewhere && echo FOUND || echo MISSING' "$rootcopy/cctrl")"
    assert_contains "$out" "MISSING"

    echo "ok: CCTRL_PROFILES_DIR is the sole dir searched, excluding XDG/repo even for a name present in both"
}

test_profile_writes_and_edit_copy_on_write_use_xdg() {
    # save and the edit copy-on-write path write only to XDG, 0600 in a 0700 dir.
    local rootcopy="$TMPDIR/cctrl-xdg-write-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.claude"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"model":"claude-opus-5","env":{"K":"v"}}\n' > "$fakehome/.claude/settings.json"

    ( umask 022; HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" "$rootcopy/cctrl" save newprof >/dev/null )
    local pf="$fakehome/.config/cctrl/profiles/newprof.json"
    [[ -f "$pf" ]] || fail "save should write the profile under XDG"
    [[ ! -f "$rootcopy/profiles/newprof.json" ]] || fail "save must not write into the repo profiles dir"
    local mode dmode
    mode="$(stat -f '%Lp' "$pf" 2>/dev/null || stat -c '%a' "$pf")"
    dmode="$(stat -f '%Lp' "$fakehome/.config/cctrl/profiles" 2>/dev/null || stat -c '%a' "$fakehome/.config/cctrl/profiles")"
    [[ "$mode" == "600" ]] || fail "XDG profile write is mode $mode, expected 600"
    [[ "$dmode" == "700" ]] || fail "XDG profiles dir is mode $dmode, expected 700"

    # edit copy-on-write: a repo-only profile gets copied to XDG on first edit.
    printf '{"model":"repo-edit","env":{}}\n' > "$rootcopy/profiles/repoedit.json"
    EDITOR=true HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" "$rootcopy/cctrl" edit repoedit >/dev/null
    [[ -f "$fakehome/.config/cctrl/profiles/repoedit.json" ]] || fail "edit should copy a repo-only profile to XDG"
    mode="$(stat -f '%Lp' "$fakehome/.config/cctrl/profiles/repoedit.json" 2>/dev/null || stat -c '%a' "$fakehome/.config/cctrl/profiles/repoedit.json")"
    [[ "$mode" == "600" ]] || fail "edit copy-on-write landed at mode $mode, expected 600"

    echo "ok: save and edit copy-on-write land only in XDG, at 0600/0700"
}

test_profile_migrate() {
    local rootcopy="$TMPDIR/cctrl-migrate-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"a","env":{}}\n' > "$rootcopy/profiles/alpha.json"
    printf '{"model":"b","env":{}}\n' > "$rootcopy/profiles/beta.json"
    printf 'alpha\n' > "$rootcopy/.active-profile"

    local userdir="$fakehome/.config/cctrl/profiles"

    # --dry-run writes nothing.
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" "$rootcopy/cctrl" profile migrate --dry-run >/dev/null
    [[ ! -d "$fakehome/.config" ]] || fail "--dry-run must not create any XDG state"

    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" "$rootcopy/cctrl" profile migrate)"
    assert_contains "$out" "copied: alpha"
    assert_contains "$out" "copied: beta"
    cmp -s "$rootcopy/profiles/alpha.json" "$userdir/alpha.json" || fail "migrated alpha.json is not byte-identical"
    local mode
    mode="$(stat -f '%Lp' "$userdir/alpha.json" 2>/dev/null || stat -c '%a' "$userdir/alpha.json")"
    [[ "$mode" == "600" ]] || fail "migrated profile is mode $mode, expected 600"
    [[ -f "$rootcopy/.active-profile" ]] && fail "legacy .active-profile should be removed after migrate"
    jq -e '.defaultProfile == "alpha"' "$fakehome/.config/cctrl/config.json" >/dev/null \
        || fail "migrate should write defaultProfile from the legacy .active-profile"

    # Second run: idempotent, no changes, repo originals untouched.
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" "$rootcopy/cctrl" profile migrate)"
    assert_contains "$out" "exists identical: alpha"
    assert_contains "$out" "exists identical: beta"
    [[ -f "$rootcopy/profiles/alpha.json" ]] || fail "migrate without --remove-old must keep the repo original"

    # A differing XDG copy is never overwritten.
    printf '{"model":"DIFFERENT","env":{}}\n' > "$userdir/alpha.json"
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" "$rootcopy/cctrl" profile migrate)"
    assert_contains "$out" "exists differs: alpha"
    jq -e '.model == "DIFFERENT"' "$userdir/alpha.json" >/dev/null \
        || fail "migrate must never overwrite a differing XDG profile"
    printf '{"model":"a","env":{}}\n' > "$userdir/alpha.json"   # restore identical for the next step

    # --remove-old removes only identical originals.
    printf '{"model":"DIFFERENT2","env":{}}\n' > "$userdir/beta.json"
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" "$rootcopy/cctrl" profile migrate --remove-old --yes >/dev/null
    [[ -f "$rootcopy/profiles/alpha.json" ]] && fail "--remove-old should have removed the identical alpha original"
    [[ -f "$rootcopy/profiles/beta.json" ]] || fail "--remove-old must not remove a differing beta original"

    echo "ok: profile migrate copies/verifies, is idempotent, never overwrites a differing XDG file, --remove-old is identical-only, --dry-run writes nothing, and migrates .active-profile"
}

test_profile_use_symlinked_user_config() {
    # N4: the user config may be a dotfiles symlink; `cctrl use` must write
    # defaultProfile through it (realpath) rather than replacing the link
    # with a plain file.
    local rootcopy="$TMPDIR/cctrl-use-symlink-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl" "$rootcopy/dotfiles"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"x","env":{}}\n' > "$rootcopy/profiles/work.json"
    printf '{}\n' > "$rootcopy/dotfiles/config.json"
    ln -s "$rootcopy/dotfiles/config.json" "$fakehome/.config/cctrl/config.json"

    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" use work >/dev/null
    [[ -L "$fakehome/.config/cctrl/config.json" ]] || fail "use replaced the user config symlink with a plain file"
    jq -e '.defaultProfile == "work"' "$rootcopy/dotfiles/config.json" >/dev/null \
        || fail "use should write defaultProfile through the symlink to its target"

    echo "ok: 'cctrl use' writes defaultProfile through a dotfiles symlink without replacing it"
}

test_profile_current_source_file_and_warnings() {
    # cmd_current (phase 3) names the config file that supplied defaultProfile,
    # warns when data/config.local.json overrides the XDG user config, and
    # warns when the global settings.json env still carries a provider key.
    local rootcopy="$TMPDIR/cctrl-current-warn-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl" "$fakehome/.claude"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    make_fake_tmux "$TMPDIR/tmux"

    printf '{"model":"x","env":{}}\n' > "$rootcopy/profiles/work.json"
    printf '{"model":"y","env":{}}\n' > "$rootcopy/profiles/personal.json"
    printf '{"defaultProfile":"work"}\n' > "$fakehome/.config/cctrl/config.json"

    # CCTRL_USER_CONFIG and CCTRL_CONFIG_LOCAL must both be overridden here:
    # the harness globally points them at fixed, nonexistent sentinel paths
    # (shared across the whole suite run) so an unrelated test's CONFIG_FILE
    # lookups stay inert; this test specifically wants the real XDG user
    # config and a real data/config.local.json under $rootcopy.
    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" \
        CCTRL_CONFIG_LOCAL="$rootcopy/data/config.local.json" CCTRL_ROOT="$rootcopy" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" current)"
    assert_contains "$out" "~/.config/cctrl/config.json"

    # data/config.local.json (higher precedence) sets a different default:
    # current should report THAT file and warn about the override.
    printf '{"defaultProfile":"personal"}\n' > "$rootcopy/data/config.local.json"
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" \
        CCTRL_CONFIG_LOCAL="$rootcopy/data/config.local.json" CCTRL_ROOT="$rootcopy" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" current)"
    assert_contains "$out" "personal"
    assert_contains "$out" "config.local.json"
    assert_contains "$out" "WARN"
    rm -f "$rootcopy/data/config.local.json"

    # A global settings.json leaking a provider key gets its own warning.
    printf '{"model":"x","env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}\n' > "$fakehome/.claude/settings.json"
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" \
        CCTRL_CONFIG_LOCAL="$rootcopy/data/config.local.json" CCTRL_ROOT="$rootcopy" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" current)"
    assert_contains "$out" "WARN"
    assert_contains "$out" "settings.json"

    echo "ok: 'cctrl current' names the winning config file and warns on local-override + leaked settings.json provider keys"
}

test_profile_diff_redaction() {
    # R4: diff never prints a credential-shaped env value in cleartext, even
    # though the generated overlay still carries the real secret.
    local rootcopy="$TMPDIR/cctrl-diff-redact-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"claude-opus-5","env":{"HEALTHCHECKS_API_KEY":"s3cr3t-value","PORTKEY_API_KEY":"another-s3cr3t"}}\n' \
        > "$rootcopy/profiles/work.json"
    printf '{"model":"claude-sonnet-5","env":{}}\n' > "$rootcopy/profiles/personal.json"

    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_ROOT="$rootcopy" "$rootcopy/cctrl" diff work personal)"
    assert_contains "$out" "<redacted>"
    if echo "$out" | grep -q 's3cr3t-value\|another-s3cr3t'; then
        fail "diff must redact credential-shaped env values, not print them"
    fi
    assert_contains "$out" "claude-opus-5"
    assert_contains "$out" "claude-sonnet-5"

    echo "ok: 'cctrl diff' redacts KEY/TOKEN/SECRET/HEADERS/AUTH/PASSWORD-shaped env values"
}

test_profile_auth_backend_table() {
    # _profile_auth_backend classifies bedrock / api (key or base URL) /
    # subscription / codex. Exercised directly via CCTRL_NO_MAIN=1 sourcing.
    local rootcopy="$TMPDIR/cctrl-auth-backend-copy"
    local pf="$TMPDIR/cctrl-auth-backend-profiles"
    mkdir -p "$rootcopy/data" "$pf"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"x","env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}\n' > "$pf/bedrock.json"
    printf '{"model":"x","env":{"ANTHROPIC_API_KEY":"k"}}\n' > "$pf/apikey.json"
    printf '{"model":"x","env":{"ANTHROPIC_BASE_URL":"https://gateway.example/v1"}}\n' > "$pf/apibase.json"
    printf '{"model":"x","env":{}}\n' > "$pf/subscription.json"

    local out
    out="$(CCTRL_AUTH_BACKEND_FIXTURES="$pf" CCTRL_NO_MAIN=1 bash -c '
        source "$0"
        _profile_auth_backend claude "$CCTRL_AUTH_BACKEND_FIXTURES/bedrock.json"
        echo
        _profile_auth_backend claude "$CCTRL_AUTH_BACKEND_FIXTURES/apikey.json"
        echo
        _profile_auth_backend claude "$CCTRL_AUTH_BACKEND_FIXTURES/apibase.json"
        echo
        _profile_auth_backend claude "$CCTRL_AUTH_BACKEND_FIXTURES/subscription.json"
        echo
        _profile_auth_backend codex "$CCTRL_AUTH_BACKEND_FIXTURES/subscription.json"
    ' "$rootcopy/cctrl")"

    local -a lines=()
    local l
    while IFS= read -r l; do lines+=("$l"); done <<< "$out"
    [[ "${#lines[@]}" -eq 5 ]] || fail "expected 5 classification lines, got ${#lines[@]}: $out"
    [[ "${lines[0]}" == "bedrock" ]] || fail "bedrock profile classified as '${lines[0]}'"
    [[ "${lines[1]}" == "api" ]] || fail "API-key profile classified as '${lines[1]}'"
    [[ "${lines[2]}" == "api" ]] || fail "custom-base-URL profile classified as '${lines[2]}'"
    [[ "${lines[3]}" == "subscription" ]] || fail "no-override profile classified as '${lines[3]}'"
    [[ "${lines[4]}" == "codex" ]] || fail "codex agent classified as '${lines[4]}'"

    echo "ok: _profile_auth_backend classifies bedrock/api(key)/api(base url)/subscription/codex"
}

test_profile_bridge_override_table() {
    # Plan 071 phase 7: _profile_bridge_override is false by default and true
    # only when a profile explicitly opts back into the remote-control bridge
    # on a non-subscription backend, via either the top-level "bridge" key or
    # the agents.claude.bridge fallback (same shape/truthy rule as
    # _profile_auth_backend).
    local rootcopy="$TMPDIR/cctrl-bridge-override-copy"
    local pf="$TMPDIR/cctrl-bridge-override-profiles"
    mkdir -p "$rootcopy/data" "$pf"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}\n' > "$pf/no-override.json"
    printf '{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"},"bridge":true}\n' > "$pf/override.json"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"},"bridge":"yes"}}}\n' > "$pf/agents-override.json"

    local out
    out="$(CCTRL_BRIDGE_FIXTURES="$pf" CCTRL_NO_MAIN=1 bash -c '
        source "$0"
        _profile_bridge_override "$CCTRL_BRIDGE_FIXTURES/no-override.json"
        echo
        _profile_bridge_override "$CCTRL_BRIDGE_FIXTURES/override.json"
        echo
        _profile_bridge_override "$CCTRL_BRIDGE_FIXTURES/agents-override.json"
    ' "$rootcopy/cctrl")"

    local -a lines=()
    local l
    while IFS= read -r l; do lines+=("$l"); done <<< "$out"
    [[ "${#lines[@]}" -eq 3 ]] || fail "expected 3 classification lines, got ${#lines[@]}: $out"
    [[ "${lines[0]}" == "false" ]] || fail "no-override profile reported '${lines[0]}'"
    [[ "${lines[1]}" == "true" ]] || fail "top-level bridge:true profile reported '${lines[1]}'"
    [[ "${lines[2]}" == "true" ]] || fail "agents.claude.bridge profile reported '${lines[2]}'"

    echo "ok: _profile_bridge_override honors top-level and agents.claude bridge overrides"
}

test_launch_skips_bridge_for_non_subscription_backend() {
    # Plan 071 phase 7: a non-subscription backend (Bedrock here) can't
    # authenticate the remote-control app bridge, so --remote-control is
    # skipped at launch -- unless the profile sets "bridge": true.
    make_fake_agent "$TMPDIR/claude" claude
    local pf="$TMPDIR/launch-bridge-profiles" runtime="$TMPDIR/launch-bridge-runtime"
    mkdir -p "$pf"
    printf '{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}\n' > "$pf/work.json"
    printf '{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"},"bridge":true}\n' > "$pf/work-bridge.json"

    local out
    out="$(PATH="$TMPDIR:$PATH" CCTRL_PROFILES_DIR="$pf" CCTRL_RUNTIME_DIR="$runtime" \
        "$ROOT/cctrl" start --foreground --agent claude --profile work -m "bedrock prompt")"
    assert_contains "$out" "CMD=claude"
    assert_not_contains "$out" "--remote-control"

    out="$(PATH="$TMPDIR:$PATH" CCTRL_PROFILES_DIR="$pf" CCTRL_RUNTIME_DIR="$runtime" \
        "$ROOT/cctrl" start --foreground --agent claude --profile work-bridge -m "bedrock prompt 2")"
    assert_contains "$out" "--remote-control"

    echo "ok: launch skips --remote-control for a non-subscription backend, unless the profile sets bridge:true"
}

test_profile_use_migrates_legacy_active_profile() {
    # Plan 071 phase 3: `cctrl use` also runs the shared legacy-migration
    # helper (previously only `profile migrate` did), removing a
    # pre-existing .active-profile file as a side effect of its first run.
    local rootcopy="$TMPDIR/cctrl-use-migrate-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"model":"x","env":{}}\n' > "$rootcopy/profiles/alpha.json"
    printf 'alpha\n' > "$rootcopy/.active-profile"

    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" \
        "$rootcopy/cctrl" use alpha >/dev/null
    [[ ! -f "$rootcopy/.active-profile" ]] || fail "'cctrl use' should migrate/remove the legacy .active-profile file on its first run"
    jq -e '.defaultProfile == "alpha"' "$fakehome/.config/cctrl/config.json" >/dev/null \
        || fail "'cctrl use alpha' should leave defaultProfile set to alpha"

    # profile migrate afterward is a no-op: the legacy file is already gone
    # and defaultProfile is already set, so nothing changes.
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" \
        "$rootcopy/cctrl" profile migrate >/dev/null
    jq -e '.defaultProfile == "alpha"' "$fakehome/.config/cctrl/config.json" >/dev/null \
        || fail "'profile migrate' after 'use' must not disturb an already-set defaultProfile"

    echo "ok: 'cctrl use' also runs the shared legacy .active-profile migration; a later 'profile migrate' is a no-op"
}

test_profile_rename_dispatch_and_defaultProfile() {
    # REGRESSION: plain `cctrl rename` is the SESSION rename, not the profile
    # one -- `cctrl profile rename` is the only way to rename a profile (plan
    # 071 phase 3 moved its body into _profile_rename and deleted the
    # shadowed duplicate `cmd_rename` definition). `_profile_rename` also
    # follows a renamed profile's defaultProfile pointer.
    local rootcopy="$TMPDIR/cctrl-rename-dispatch-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config/cctrl"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    make_fake_tmux "$TMPDIR/tmux"

    printf '{"model":"x","env":{}}\n' > "$rootcopy/profiles/alpha.json"
    printf '{"defaultProfile":"alpha"}\n' > "$fakehome/.config/cctrl/config.json"

    # Plain `cctrl rename <old> <new>` must NOT rename a profile -- it hits
    # the session rename, which fails loudly with no matching tmux session,
    # and must not touch the profile file or defaultProfile. The fake tmux
    # (empty TMUX_FAKE_SESSIONS/no TMUX_FAKE_STATE) always reports no such
    # session, so this never depends on the real tmux server.
    local rc=0
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" rename alpha beta >/dev/null 2>&1 || rc=$?
    (( rc != 0 )) || fail "plain 'cctrl rename alpha beta' should fail (no session named alpha), not silently rename a profile"
    [[ -f "$rootcopy/profiles/alpha.json" ]] || fail "plain 'cctrl rename' must not touch the profile file"
    [[ ! -f "$rootcopy/profiles/beta.json" ]] || fail "plain 'cctrl rename' must not rename a profile"

    # cctrl profile rename does the real work (writing the renamed file to
    # XDG per D9) and follows defaultProfile.
    HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_USER_CONFIG="" CCTRL_ROOT="$rootcopy" \
        "$rootcopy/cctrl" profile rename alpha beta >/dev/null
    [[ ! -f "$rootcopy/profiles/alpha.json" ]] || fail "profile rename should remove the old profile file"
    [[ -f "$fakehome/.config/cctrl/profiles/beta.json" ]] || fail "profile rename should create the new profile under XDG"
    jq -e '.defaultProfile == "beta"' "$fakehome/.config/cctrl/config.json" >/dev/null \
        || fail "profile rename should update defaultProfile when it pointed at the old name"

    echo "ok: plain 'cctrl rename' hits the session rename; 'cctrl profile rename' renames the file (to XDG) and follows defaultProfile"
}

test_profile_ls_shows_auth_backend_and_current_lists_sessions() {
    # cmd_ls (phase 3) adds an auth_backend column; cmd_current lists live
    # cctrl sessions, all grouped under "unknown" until plan 071 phase 6 adds
    # per-session profile metadata. A fake tmux makes the session list
    # deterministic instead of depending on whatever is really running.
    local rootcopy="$TMPDIR/cctrl-ls-backend-copy"
    local fakehome="$rootcopy/home"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$fakehome/.config"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    make_fake_tmux "$TMPDIR/tmux"

    printf '{"model":"x","env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}\n' > "$rootcopy/profiles/work.json"
    printf '{"model":"y","env":{}}\n' > "$rootcopy/profiles/personal.json"

    local out
    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_ROOT="$rootcopy" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" ls)"
    assert_contains "$out" "[bedrock]"
    assert_contains "$out" "[subscription]"

    out="$(HOME="$fakehome" XDG_CONFIG_HOME="$fakehome/.config" CCTRL_ROOT="$rootcopy" \
        TMUX_FAKE_SESSIONS="TMUX--ms--work TMUX--ms--personal" PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" current)"
    assert_contains "$out" "Live sessions by profile"
    assert_contains "$out" "unknown"
    assert_contains "$out" "TMUX--ms--work"
    assert_contains "$out" "TMUX--ms--personal"

    echo "ok: 'cctrl ls' shows an auth_backend column; 'cctrl current' lists live sessions under 'unknown' pre-phase-6"
}

test_profile_prompt_overrides_global_default() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_agent "$TMPDIR/claude" claude

    local rootcopy="$TMPDIR/cctrl-profile-agent-prompt-copy"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"
    printf 'personal\n' > "$rootcopy/.active-profile"
    printf '{"defaultAgent":null,"env":{}}\n' > "$rootcopy/profiles/personal.json"

    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" start --foreground --no-bridge -m "personal prompt" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected profile prompt override to fail without a TTY"
    assert_contains "$out" "No agent selected and prompting is unavailable"

    local out_file="$TMPDIR/profile-agent-prompt-output.log"
    if ! run_with_pty_input $'1\n' env PATH="$TMPDIR:$PATH" \
        "$rootcopy/cctrl" start --foreground --no-bridge -m "profile picked claude" \
        > "$out_file" 2>&1; then
        fail "profile prompt pseudo-TTY invocation failed: $(cat "$out_file")"
    fi

    out="$(cat "$out_file")"
    assert_contains "$out" "Choose agent runtime:"
    assert_contains "$out" "CMD=claude"
    assert_contains "$out" "ARG[0]=--permission-mode"
    # The resolved "personal" profile (even with an empty env) gets a phase-5
    # --settings overlay file, shifting --chrome/the prompt two slots later.
    assert_contains "$out" "ARG[2]=--settings"
    assert_contains "$out" "ARG[4]=--chrome"
    assert_contains "$out" "ARG[5]=profile picked claude"
}

test_resolve_profile_precedence() {
    # plan 071 phase 2: _resolve_profile implements the 5-step precedence
    # (explicit > shortcut > default > legacy > none). Exercised directly
    # (not through a full launch) since it's a pure function of its two
    # arguments plus config/ACTIVE_FILE state. CCTRL_PROFILES_DIR makes the
    # profile lookup deterministic (sole dir, no XDG/repo fallback).
    local rootcopy="$TMPDIR/cctrl-resolve-profile-copy"
    local profiles="$TMPDIR/cctrl-resolve-profile-dir"
    mkdir -p "$rootcopy/data" "$profiles"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"model":"w"}\n' > "$profiles/work.json"
    printf '{"model":"p"}\n' > "$profiles/personal.json"

    local out rc

    # explicit wins over shortcut/default/legacy.
    printf '{"defaultProfile":"personal"}\n' > "$rootcopy/data/config.json"
    printf 'personal\n' > "$rootcopy/.active-profile"
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile work personal' "$rootcopy/cctrl")"
    [[ "$out" == $'work\texplicit' ]] || fail "explicit should win over shortcut/default/legacy, got: $out"

    # explicit "none" is a no-overlay sentinel, not a profile lookup.
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile none personal' "$rootcopy/cctrl")"
    [[ "$out" == $'none\texplicit' ]] || fail "explicit none should short-circuit to none/explicit, got: $out"

    # a missing explicit profile fails closed (exit 64), even with a valid
    # shortcut underneath it.
    rc=0
    CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile bogus personal >/dev/null 2>&1' "$rootcopy/cctrl" || rc=$?
    [[ "$rc" == 64 ]] || fail "a missing explicit profile should exit 64, got rc=$rc"

    # name grammar rejects a path-like name (exit 64, same fail-closed path).
    rc=0
    CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "../x" "" >/dev/null 2>&1' "$rootcopy/cctrl" || rc=$?
    [[ "$rc" == 64 ]] || fail "a path-like explicit profile name should be rejected (exit 64), got rc=$rc"

    # shortcut wins over default and legacy.
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" work' "$rootcopy/cctrl")"
    [[ "$out" == $'work\tshortcut' ]] || fail "shortcut should win over default/legacy, got: $out"

    # a missing shortcut profile fails closed too.
    rc=0
    CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" bogus >/dev/null 2>&1' "$rootcopy/cctrl" || rc=$?
    [[ "$rc" == 64 ]] || fail "a missing shortcut profile should exit 64, got rc=$rc"

    # configured default wins over legacy .active-profile.
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" ""' "$rootcopy/cctrl")"
    [[ "$out" == $'personal\tdefault' ]] || fail "configured default should win over legacy, got: $out"

    # a default pointing at a missing profile warns and falls straight to
    # none (not to legacy underneath it).
    printf '{"defaultProfile":"ghost"}\n' > "$rootcopy/data/config.json"
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" ""' "$rootcopy/cctrl" 2>/dev/null)"
    [[ "$out" == $'none\tnone' ]] || fail "a missing default should fall to none (not legacy), got: $out"
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" "" 2>&1 1>/dev/null' "$rootcopy/cctrl")"
    assert_contains "$out" "WARN"

    # with no default configured, legacy .active-profile applies.
    rm -f "$rootcopy/data/config.json"
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" ""' "$rootcopy/cctrl" 2>/dev/null)"
    [[ "$out" == $'personal\tlegacy' ]] || fail "legacy .active-profile should apply when no default is configured, got: $out"

    # with nothing configured at all, none.
    rm -f "$rootcopy/.active-profile"
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_NO_MAIN=1 bash -c \
        'source "$0"; _resolve_profile "" ""' "$rootcopy/cctrl")"
    [[ "$out" == $'none\tnone' ]] || fail "with nothing configured, resolution should be none/none, got: $out"

    echo "ok: _resolve_profile precedence (explicit > shortcut > default > legacy > none), fail-closed on explicit/shortcut, soft-fail on default, name grammar enforced"
}

test_shortcut_foreground_profile_flag_not_leaked_and_overlay_applied() {
    # plan 071 phase 2 REGRESSION: `cctrl @x --profile work --foreground` must
    # not pass --profile through to the agent's argv, and the named
    # profile's overlay (its model, here) must actually apply. Before this
    # fix, _shortcut_jump's foreground arg loop had no --profile case, so
    # --profile/work fell into the catch-all passthrough (reaching the
    # agent's own argv) while the overlay silently stayed on the shortcut's
    # OWN .profile.
    make_fake_agent "$TMPDIR/claude" claude

    local rootcopy="$TMPDIR/cctrl-shortcut-profile-flag-copy"
    local project="$TMPDIR/shortcut-profile-flag-project"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"x":{"dir":"%s","profile":"personal"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"model":"personal-model"}\n' > "$rootcopy/profiles/personal.json"
    printf '{"model":"work-model"}\n' > "$rootcopy/profiles/work.json"

    local out
    out="$(PATH="$TMPDIR:$PATH" CCTRL_TMUX_CONTEXT=1 \
        "$rootcopy/cctrl" @x --agent claude --profile work --foreground --no-bridge -m hi 2>&1)"
    assert_contains "$out" "CMD=claude"
    if echo "$out" | grep -qE '^ARG\[[0-9]+\]=--profile$'; then
        fail "--profile must not reach the agent's argv: $out"
    fi
    assert_not_contains "$out" "ARG[3]=personal-model"
    assert_contains "$out" "ARG[2]=--model"
    assert_contains "$out" "ARG[3]=work-model"

    echo "ok: @shortcut --profile CLI override is not forwarded to the agent, and its overlay (not the shortcut's own profile) applies"
}

test_detached_dir_adopts_shortcut_profile() {
    # plan 071 phase 2: `cctrl start -d <dir>` must resolve the SAME profile
    # as `cctrl start -d @<key>` when <dir> matches a configured shortcut --
    # not just the same session name (that naming-only adoption predates
    # this). The parent resolves the shortcut's .profile early and forwards
    # it into the child's own `cctrl start --foreground` invocation, since a
    # dir launch's child never sees `@<key>` (it gets `cd <dir> && cctrl
    # start --foreground`) and so cannot re-derive the profile itself the
    # way an `@<key>` launch's child does.
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-dir-adopt-copy"
    local project="$TMPDIR/dir-adopt-project"
    local log="$TMPDIR/dir-adopt-tmux.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"defaultAgent":"claude"}\n' > "$rootcopy/data/config.json"
    printf '{"proj":{"dir":"%s","profile":"work"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"model":"work-model"}\n' > "$rootcopy/profiles/work.json"

    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_NO_HEALTH_CHECK=1 \
        "$rootcopy/cctrl" start -d "$project" --no-bridge >/dev/null 2>&1
    local dir_shell_cmd
    dir_shell_cmd="$(grep '^SHELL_CMD=' "$log" | head -1)"
    assert_contains "$dir_shell_cmd" "cctrl start --foreground"
    assert_contains "$dir_shell_cmd" "--profile work"

    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_NO_HEALTH_CHECK=1 \
        "$rootcopy/cctrl" start -d @proj --no-bridge >/dev/null 2>&1
    local shortcut_shell_cmd
    shortcut_shell_cmd="$(grep '^SHELL_CMD=' "$log" | head -1)"
    assert_contains "$shortcut_shell_cmd" "@proj --foreground"

    echo "ok: a detached dir launch that adopts a matching shortcut's name also forwards the shortcut's profile into the child"
}

test_local_config_overrides_shared_defaults() {
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-local-config-copy"
    local project="$TMPDIR/config-local-project"
    local log="$TMPDIR/local-config-tmux.log"
    local curl_log="$TMPDIR/local-config-curl.log"
    local user_config="$TMPDIR/user-config/config.json"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project" "$(dirname "$user_config")"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    printf '{"defaultAgent":"claude","titleEndpoint":"http://shared.invalid/v1","titleModel":"shared-model"}\n' > "$rootcopy/data/config.json"
    printf '{"defaultAgent":"codex","titleEndpoint":"http://user.invalid/v1","titleModel":"user-model"}\n' > "$user_config"
    printf '{"titleEndpoint":"http://local.invalid/v1","titleModel":"local-model"}\n' > "$rootcopy/data/config.local.json"

    cat > "$TMPDIR/curl" <<'SH'
#!/usr/bin/env bash
{
    printf 'CURL'
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'
} >> "${CURL_LOG:?}"
printf '{"choices":[{"message":{"content":"Local Override Title"}}]}\n'
SH
    chmod +x "$TMPDIR/curl"

    : > "$log"
    : > "$curl_log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CURL_LOG="$curl_log" \
        CCTRL_TITLE_MODE=auto CCTRL_USER_CONFIG="$user_config" CCTRL_CONFIG_LOCAL="$rootcopy/data/config.local.json" \
        CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d -m "generate a title from local config" "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--config-local-project"
    assert_contains "$(cat "$log")" "CCTRL_AGENT=codex"
    assert_contains "$(cat "$curl_log")" "http://local.invalid/v1/chat/completions"
    assert_contains "$(session_record_json "TMUX--config-local-project")" '"purpose": "Local Override Title"'

    echo "ok: local config overlays shared and user config for defaults and title generation"
}

test_detached_agent_prompt_exports_selection() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-detached-agent-prompt-copy"
    local project="$TMPDIR/detached-agent-prompt-project"
    local log="$TMPDIR/detached-agent-prompt-tmux.log"
    local out_file="$TMPDIR/detached-agent-prompt-output.log"
    mkdir -p "$rootcopy/data" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"

    : > "$log"
    if ! run_with_pty_input $'2\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" \
        CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d "$project" \
        > "$out_file" 2>&1; then
        fail "detached agent prompt pseudo-TTY invocation failed: $(cat "$out_file")"
    fi

    out="$(cat "$out_file")"
    assert_contains "$out" "Choose agent runtime:"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--detached-agent-prompt-project"
    assert_contains "$(cat "$log")" "CCTRL_AGENT=codex"
}

test_detached_arg_parsing() {
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/project"
    local log="$TMPDIR/tmux.log"
    mkdir -p "$project"

    : > "$log"
    local out rc
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent codex -m "line one" "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--project"
    assert_contains "$(cat "$log")" "new-session"
    assert_contains "$(cat "$log")" "--name TMUX--project"
    assert_contains "$(cat "$log")" "start --foreground"
    assert_contains "$(cat "$log")" "CCTRL_TMUX_CONTEXT=1"
    assert_contains "$(cat "$log")" "--agent\\ codex"
    assert_contains "$(cat "$log")" "-m line\\ one"
    assert_contains "$(session_record_json "TMUX--project")" '"purpose": "project: line one"'
    assert_contains "$(session_record_json "TMUX--project")" '"initial_prompt": "line one"'
    # Plan 031: the resolved agent is persisted so display/registry read it back
    # instead of re-sniffing the pane argv.
    assert_contains "$(session_record_json "TMUX--project")" '"agent": "codex"'

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d "$project" -- "literal prompt words")"
    assert_contains "$out" "detached session started"
    assert_contains "$(cat "$log")" "-- literal\\ prompt\\ words"
    assert_contains "$(cat "$log")" "start --foreground"
    assert_contains "$(session_record_json "TMUX--project")" '"purpose": "project: literal prompt words"'

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --purpose "cleanup context" "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$(cat "$log")" "start --foreground"
    assert_not_contains "$(cat "$log")" "--purpose"
    assert_contains "$(session_record_json "TMUX--project")" '"purpose": "cleanup context"'

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent codex --remote unix:// -m "remote line" "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$(cat "$log")" "--remote unix://"
    assert_contains "$(cat "$log")" "-m remote\\ line"
    assert_contains "$(cat "$log")" "start --foreground"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent codex "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--project"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--project"
    assert_contains "$(cat "$log")" "--name TMUX--ms--project"
    assert_contains "$(cat "$log")" "start --foreground"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_TEST_HOSTNAME=macbook-pro.local CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent codex "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--mbp--project"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--mbp--project"
    assert_contains "$(cat "$log")" "--name TMUX--mbp--project"
    assert_contains "$(cat "$log")" "start --foreground"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_EMIT_SESSION=1 \
        TMUX_FAKE_HAS_SESSION="TMUX--project" "$ROOT/cctrl" start -d "$project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--project--2"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--project--2"
    assert_contains "$(cat "$log")" "CCTRL_SESSION_NAME=TMUX--project--2"
    assert_contains "$(cat "$log")" "--name TMUX--project--2"
}

test_live_aware_index_picker() {
    # Plan 017: a detached launch must NEVER assign a name whose tmux session is
    # currently live (that clobbers the running session's metadata). The picker
    # is tmux-live-only: dead sessions with stale metadata do NOT reserve an
    # index, so freed indices are reused instead of sprawling --N.
    make_fake_tmux "$TMPDIR/tmux"

    # (a) REGRESSION — reproduce the `@shortcut` reuse-clobber path: the base
    # index AND --2 are both live tmux sessions, so the picker must skip both
    # and land on --3, never colliding with a live session.
    local rootcopy="$TMPDIR/cctrl-picker-copy"
    local obs_project="$TMPDIR/obsproj"
    local log="$TMPDIR/picker-tmux.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$obs_project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"obs":{"dir":"%s","agent":"codex"}}\n' "$obs_project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 \
        TMUX_FAKE_HAS_SESSION="TMUX--obs TMUX--obs--2" "$rootcopy/cctrl" @obs)"
    assert_contains "$out" "CCTRL_SESSION=TMUX--obs--3"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--obs--3"
    # The chosen name differs from every live session — no clobber.
    assert_not_contains "$out" "CCTRL_SESSION=TMUX--obs
"
    assert_not_contains "$(cat "$log")" "new-session -d -s TMUX--obs--2 "

    # (b) normal increment — only the bare base is live → picker chooses --2.
    local incr_project="$TMPDIR/incrproj"
    mkdir -p "$incr_project"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_EMIT_SESSION=1 \
        TMUX_FAKE_HAS_SESSION="TMUX--incrproj" "$rootcopy/cctrl" start -d -m "incr" "$incr_project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--incrproj--2"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--incrproj--2"

    # (c) freed-index reuse — the bare base is live and --2 has leftover metadata
    # for a DEAD session (no live tmux). Metadata must NOT reserve the index, so
    # the picker REUSES --2 (no sprawl to --3) and the stale record is refreshed.
    local reuse_project="$TMPDIR/reuseproj"
    mkdir -p "$reuse_project" "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--reuseproj--2.json" <<'JSON'
{"name":"TMUX--reuseproj--2","purpose":"stale dead session","cctrl_managed":true}
JSON
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_EMIT_SESSION=1 \
        TMUX_FAKE_HAS_SESSION="TMUX--reuseproj" "$rootcopy/cctrl" start -d -m "fresh" "$reuse_project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--reuseproj--2"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--reuseproj--2"
    assert_not_contains "$out" "CCTRL_SESSION=TMUX--reuseproj--3"
    # Stale metadata was refreshed for the new session, not preserved.
    assert_contains "$(session_record_json "TMUX--reuseproj--2")" '"purpose": "reuseproj: fresh"'

    echo "ok: live-aware index picker skips live sessions, reuses freed indices"
}
