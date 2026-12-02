# shellcheck shell=bash

# ---- plan 106 P2: --mcp none (fake agents + fake tmux only; no real launch) ----

_mcp_args_of() {
    # ARG[n]=value lines of a fake agent run, one value per line
    printf '%s\n' "$1" | sed -n 's/^ARG\[[0-9]*\]=//p'
}

_mcp_file_mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }

test_launch_mcp_none_claude() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local data="$TMPDIR/mcp-claude-data" runtime="$TMPDIR/mcp-claude-runtime" out file args
    mkdir -p "$TMPDIR/comet"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent claude >/dev/null
    local envn="CCTRL_MCP_MODE CCTRL_PROFILE_MCP_FILE"

    # default: byte-identical to the pre-P2 launch (golden argv, inline peer JSON)
    out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --peer comet -m hi)"
    args="$(_mcp_args_of "$out")"
    local peer_json
    peer_json="$(printf '{"mcpServers":{"cctrl-peer":{"command":"%s","args":["peer","mcp","--as","%s"]}}}' "$ROOT/cctrl" comet)"
    [[ "$args" == "$(printf '%s\n' --mcp-config "$peer_json" --permission-mode bypassPermissions --chrome hi)" ]] \
        || fail "inherit --peer argv changed (want peer --mcp-config first, plan 106 P2 follow-up A): $args"
    assert_not_contains "$out" "mcp: lean"
    assert_not_contains "$out" "strict-mcp-config"
    [[ -z "$(ls "$runtime"/cctrl-*/profile-settings/*.mcp.json 2>/dev/null)" ]] || fail "inherit must not write an MCP file"
    # explicit inherit (flag, and env) is the same launch
    local out2 out3
    out2="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --peer comet --mcp inherit -m hi)"
    out3="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$data" CCTRL_MCP_MODE=inherit "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --peer comet -m hi)"
    [[ "$(_mcp_args_of "$out2")" == "$args" && "$(_mcp_args_of "$out3")" == "$args" ]] || fail "--mcp inherit / CCTRL_MCP_MODE=inherit changed the argv"

    # none + peer: strict flag, one --mcp-config FILE (mode 600, exactly cctrl-peer), never JSON in argv
    out="$(PATH="$TMPDIR:$PATH" FAKE_AGENT_ENV_NAMES="$envn" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --peer comet --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    assert_contains "$out" "mcp: lean (none; kept: cctrl-peer)"
    [[ "$(printf '%s\n' "$args" | grep -c '^--strict-mcp-config$')" == 1 ]] || fail "want exactly one --strict-mcp-config: $args"
    [[ "$(printf '%s\n' "$args" | grep -c '^--mcp-config$')" == 1 ]] || fail "want exactly one --mcp-config: $args"
    file="$(printf '%s\n' "$args" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
    [[ "$file" == "$runtime"/cctrl-*/profile-settings/fg-*.mcp.json && -f "$file" ]] || fail "mcp-config value is not the per-session file: $file"
    [[ "$(_mcp_file_mode "$file")" == 600 ]] || fail "MCP file mode is $(_mcp_file_mode "$file"), want 600"
    jq -e '.mcpServers | keys == ["cctrl-peer"] and .["cctrl-peer"].args == ["peer","mcp","--as","comet"]' "$file" >/dev/null || fail "MCP file must hold exactly cctrl-peer"
    # guard: no secret-bearing value reaches argv (a path, never a '{')
    [[ "$args" != *"{"* ]] || fail "JSON reached the agent argv under --mcp none: $args"
    assert_contains "$out" "ENV_CCTRL_MCP_MODE=<unset>"
    assert_contains "$out" "ENV_CCTRL_PROFILE_MCP_FILE=$file"

    # none without a peer: empty server map; env var works; flag beats env
    out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_MCP_MODE=none "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge -m hi)"
    assert_contains "$out" "mcp: lean (none; kept: nothing)"
    file="$(_mcp_args_of "$out" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
    jq -e '.mcpServers == {}' "$file" >/dev/null || fail "no-peer MCP file must hold an empty server map"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_MCP_MODE=none "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp inherit -m hi)"
    assert_not_contains "$out" "strict-mcp-config"

    # passthrough still wins: a caller's own --mcp-config comes after ours
    out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp none --mcp-config /caller/own.json -m hi)"
    args="$(_mcp_args_of "$out")"
    [[ "$(printf '%s\n' "$args" | grep -n '^--strict-mcp-config$' | cut -d: -f1)" -lt "$(printf '%s\n' "$args" | grep -n '^/caller/own.json$' | cut -d: -f1)" ]] \
        || fail "caller passthrough must follow the lean flags: $args"
    # an unwritable MCP dir fails the launch (70), it never silently falls back to inherit
    local rc=0
    mkdir -p "$TMPDIR/mcp-claude-blocked"; : > "$TMPDIR/mcp-claude-blocked/cctrl-$(id -u)"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$TMPDIR/mcp-claude-blocked" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp none -m hi 2>&1)" || rc=$?
    [[ "$rc" -eq 70 ]] || fail "unwritable MCP dir: want rc 70, got $rc: $out"
    assert_not_contains "$out" "ARG["
}

# Models the real claude's `--mcp-config <configs...>`: after it, every token
# that does not start with '-' is another config path. Prints the swallowed
# non-config tokens (the seed prompt / a passthrough positional), one per line.
_mcp_variadic_swallowed() {
    printf '%s\n' "$1" | awk -v f="$2" '
        /^-/ { v = ($0 == "--mcp-config"); next }
        v && $0 != f { print }'
}

test_launch_mcp_none_claude_variadic() {
    make_fake_agent "$TMPDIR/claude" claude
    local data="$TMPDIR/mcp-var-data" runtime="$TMPDIR/mcp-var-runtime" out args file swallowed
    mkdir -p "$TMPDIR/comet"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent claude >/dev/null
    local shape
    for shape in "-m seedprompt" "" "--peer comet -m seedprompt" "--peer comet" "-m seedprompt --effort high" "--peer comet --effort high -m seedprompt" "--peer comet -- seedprompt"; do
        # shellcheck disable=SC2086
        out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp none $shape)"
        args="$(_mcp_args_of "$out")"
        file="$(printf '%s\n' "$args" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
        [[ -f "$file" ]] || fail "shape [$shape]: no MCP file in argv: $args"
        swallowed="$(_mcp_variadic_swallowed "$args" "$file")"
        [[ -z "$swallowed" ]] || fail "shape [$shape]: variadic --mcp-config would swallow: $swallowed (argv: $args)"
        [[ "$shape" != *seedprompt* || "$args" == *seedprompt* ]] || fail "shape [$shape]: seed prompt missing from argv: $args"
        [[ "$shape" != *"--effort high"* || "$args" == *high* ]] || fail "shape [$shape]: passthrough value missing: $args"
    done
    # the model itself must catch the old order (guards against a vacuous test)
    swallowed="$(_mcp_variadic_swallowed "$(printf '%s\n' --strict-mcp-config --mcp-config /x.json seedprompt)" /x.json)"
    [[ "$swallowed" == seedprompt ]] || fail "variadic model failed to flag the old argv order"
    echo "ok: lean claude argv is safe against variadic --mcp-config"
}

test_launch_mcp_inherit_peer_variadic() {
    make_fake_agent "$TMPDIR/claude" claude
    local data="$TMPDIR/mcp-ivar-data" runtime="$TMPDIR/mcp-ivar-runtime" out args swallowed
    mkdir -p "$TMPDIR/comet"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent claude >/dev/null
    local peer_json
    peer_json="$(printf '{"mcpServers":{"cctrl-peer":{"command":"%s","args":["peer","mcp","--as","%s"]}}}' "$ROOT/cctrl" comet)"
    local shape
    # the real claude's --mcp-config is variadic: the inline peer JSON must be
    # followed by an option token before any positional (seed prompt, passthrough)
    for shape in "--peer comet -m seedprompt" "--peer comet" "--peer comet -- seedprompt" "--peer comet -- seedprompt extra" "--peer comet --effort high -m seedprompt" "--peer comet --mcp inherit -m seedprompt"; do
        # shellcheck disable=SC2086
        out="$(PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge $shape)"
        args="$(_mcp_args_of "$out")"
        [[ "$args" == *"$peer_json"* ]] || fail "shape [$shape]: peer MCP JSON missing from argv: $args"
        [[ "$(printf '%s\n' "$args" | grep -cx -- '--mcp-config')" == 1 ]] || fail "shape [$shape]: want exactly one --mcp-config: $args"
        swallowed="$(_mcp_variadic_swallowed "$args" "$peer_json")"
        [[ -z "$swallowed" ]] || fail "shape [$shape]: variadic --mcp-config would swallow: $swallowed (argv: $args)"
        [[ "$shape" != *seedprompt* || "$args" == *seedprompt* ]] || fail "shape [$shape]: seed prompt missing from argv: $args"
    done
    echo "ok: inherit --peer argv is safe against variadic --mcp-config"
}

# Plan 106 P2 follow-up B: every value-taking scanner must skip the value of
# --mcp. Each assertion below fails if its scanner's --mcp arm is removed.
test_mcp_value_skipped_by_scanners() {
    # _start_args_have_explicit_target: without the arm, "--mcp" hits the -* arm and stops early
    cctrl_source_eval '_start_args_have_explicit_target --mcp none @x' || fail "explicit-target scan must skip the --mcp value and find @x"
    if cctrl_source_eval '_start_args_have_explicit_target --mcp none'; then fail "--mcp none is not a target"; fi
    cctrl_source_eval '_start_args_have_explicit_target --mcp=none @x' || fail "explicit-target scan must skip --mcp=none and find @x"
    # _start_requests_app_owned: a literal "--app-owned" as the --mcp value is not the flag
    if cctrl_source_eval '_start_requests_app_owned --mcp --app-owned'; then fail "--mcp value --app-owned must not select app-owned"; fi
    cctrl_source_eval '_start_requests_app_owned --mcp none --app-owned' || fail "--app-owned after --mcp none must still select app-owned"
    echo "ok: the start-arg scanners skip --mcp values"
}

test_mcp_value_skipped_by_remote_and_launch_to_app() {
    # plan 106 P3b (B2): _remote_exec refuses --mcp / --mcp=VALUE before anything
    # is sent (an older remote would take it for an agent passthrough option).
    # No ssh call, no _role-resolve preflight, whatever the value looks like.
    _remote_role_fixture mcpv
    local out rc=0 proj="$RR_PROJ" form
    for form in "--mcp @k" "--mcp none" "--mcp=none" "--mcp inherit"; do
        : > "$RR_LOG"; rc=0
        # shellcheck disable=SC2086
        out="$(_remote_role start -d $form "$proj" 2>&1)" || rc=$?
        [[ "$rc" -eq 64 ]] || fail "remote start $form must exit 64, got $rc: $out"
        assert_contains "$out" "--mcp is not supported for remote launches"
        [[ ! -s "$RR_LOG" ]] || fail "remote start $form reached ssh: $(cat "$RR_LOG")"
    done
    : > "$RR_LOG"; rc=0
    out="$(_remote_role launch-to-app --mcp none "$proj" 2>&1)" || rc=$?
    [[ "$rc" -eq 64 && ! -s "$RR_LOG" ]] || fail "remote launch-to-app --mcp must be refused before ssh (rc=$rc): $out"
    : > "$RR_LOG"; rc=0
    out="$(_remote_role @k --mcp none 2>&1)" || rc=$?
    [[ "$rc" -eq 64 && ! -s "$RR_LOG" ]] || fail "remote @key --mcp must be refused before ssh (rc=$rc): $out"
    # without --mcp the remote launch is forwarded as before
    : > "$RR_LOG"; rc=0
    out="$(_remote_role start -d "$proj" 2>&1)" || rc=$?
    [[ -s "$RR_LOG" ]] || fail "a remote start without --mcp must still reach ssh (rc=$rc): $out"
    # launch-to-app arm: --mcp VALUE before the dir is consumed with its value
    make_fake_tmux "$TMPDIR/tmux"; make_fake_agent "$TMPDIR/codex" codex; make_fake_ps "$TMPDIR/ps"
    mkdir -p "$TMPDIR/mcp-l2a-proj2"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" launch-to-app --mcp bogus "$TMPDIR/mcp-l2a-proj2" 2>&1)" || rc=$?
    [[ $rc -ne 0 && "$out" == *"unknown MCP mode 'bogus'"* ]] || fail "launch-to-app --mcp bogus <dir> must be rejected as a bad mode (rc=$rc): $out"
    rc=0
    # the arm consumes the next token as the value even when it looks like a flag
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" launch-to-app --mcp --foreground "$TMPDIR/mcp-l2a-proj2" 2>&1)" || rc=$?
    [[ $rc -ne 0 && "$out" == *"unknown MCP mode '--foreground'"* ]] || fail "launch-to-app --mcp --foreground must take it as the (bad) value (rc=$rc): $out"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" launch-to-app --mcp=bogus "$TMPDIR/mcp-l2a-proj2" 2>&1)" || rc=$?
    [[ $rc -ne 0 && "$out" == *"unknown MCP mode 'bogus'"* ]] || fail "launch-to-app --mcp=bogus <dir> must be rejected as a bad mode (rc=$rc): $out"
    echo "ok: remote and launch-to-app scanners skip --mcp values"
}

# Plan 106 P2 follow-up C: --mcp=VALUE behaves exactly like --mcp VALUE.
test_launch_mcp_equals_form() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local runtime="$TMPDIR/mcp-eq-runtime" out rc args
    local run=(env PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime")
    out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp=none -m hi)"
    args="$(_mcp_args_of "$out")"
    assert_contains "$out" "mcp: lean"
    printf '%s\n' "$args" | grep -qx -- '--strict-mcp-config' || fail "--mcp=none must be lean: $args"
    [[ "$args" != *"--mcp="* ]] || fail "--mcp=none leaked into the agent argv: $args"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --mcp=bogus -m hi 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "--mcp=bogus: want 64, got $rc"; assert_contains "$out" "unknown MCP mode 'bogus'"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp=minimal -m hi 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "--mcp=minimal is valid from P3: got $rc"; assert_contains "$out" "mcp: lean (minimal"
    mkdir -p "$TMPDIR/mcp-eq-proj"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start -d --agent claude --mcp=bogus "$TMPDIR/mcp-eq-proj" 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "start -d --mcp=bogus: want 64, got $rc: $out"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --agent codex --app-owned --mcp=none "$TMPDIR/mcp-eq-proj" 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "--app-owned --mcp=none: want 64, got $rc: $out"
    assert_contains "$out" "app-owned threads use the app-server's MCP configuration"
    # detached: the resolved mode reaches the pane child through the env, never argv
    local log="$TMPDIR/mcp-eq-tmux.log" meta="$TMPDIR/mcp-eq-meta" shell_cmd
    mkdir -p "$meta"; : > "$log"
    "${run[@]}" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" "$ROOT/cctrl" start -d --agent claude --profile none --mcp=none "$TMPDIR/mcp-eq-proj" >/dev/null
    shell_cmd="$(grep '^SHELL_CMD=' "$log" | tail -n 1)"
    assert_contains "$shell_cmd" "CCTRL_LAUNCH_MCP_MODE=none"
    [[ "$shell_cmd" != *" --mcp"* ]] || fail "--mcp=none reached the pane child argv: $shell_cmd"
    echo "ok: --mcp=VALUE behaves like --mcp VALUE"
}

test_launch_mcp_none_codex() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local home="$TMPDIR/mcp-codex-home" out args n pl="PLAN""TED"
    mkdir -p "$home"
    # names are read; values never are (a planted value must not reach argv/output)
    printf '[mcp_servers.alpha]\ncommand = "%s-cmd"\n\n[mcp_servers.beta]\nurl = "https://x.invalid/%s"\n[mcp_servers.beta.env]\nTOKEN = "%s-tok"\n  [mcp_servers.gamma-3]  # trailing comment\ncommand = "g"\n[mcp_servers.cctrl_runtime]\ncommand = "own"\n[mcp_servers."quoted.name"]\ncommand = "q"\n[other]\nk = 1\n' "$pl" "$pl" "$pl" > "$home/config.toml"

    # default: no overrides at all (byte-identical to today)
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none -m hi)"
    assert_not_contains "$out" "enabled=false"
    assert_not_contains "$out" "mcp: lean"
    local base_args; base_args="$(_mcp_args_of "$out")"

    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    n="$(printf '%s\n' "$args" | grep -c '^mcp_servers\..*\.enabled=false$')"
    [[ "$n" == 3 ]] || fail "want 3 enabled=false overrides (alpha beta gamma-3), got $n: $args"
    local s
    for s in alpha beta gamma-3; do
        printf '%s\n' "$args" | grep -qx "mcp_servers.$s.enabled=false" || fail "missing override for $s: $args"
    done
    [[ "$args" != *cctrl_runtime* ]] || fail "cctrl_runtime must not be disabled or rewritten: $args"
    assert_contains "$out" "disabled: 3; not controllable: 1"
    assert_not_contains "$out" "$pl"
    # nothing else changed: dropping the 3 override pairs gives the default argv
    [[ "$(printf '%s\n' "$args" | awk '$0 == "-c" { getline v; if (v ~ /^mcp_servers\..*\.enabled=false$/) next; print; print v; next } { print }')" == "$base_args" ]] \
        || fail "--mcp none changed more than the enabled=false overrides"

    # tmux-owned: the cctrl_runtime -c pair is still present and untouched
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--mcp-codex "$ROOT/cctrl" start --foreground --agent codex --profile none --no-bridge --mcp none -m hi)"
    assert_contains "$out" "mcp: lean (kept: cctrl_runtime; disabled: 3"
    assert_contains "$out" "mcp_servers.cctrl_runtime.command="
    assert_contains "$out" "mcp_servers.cctrl_runtime.args="

    # passthrough still wins: the caller's -c follows ours
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi -c mcp_servers.alpha.enabled=true)"
    args="$(_mcp_args_of "$out")"
    [[ "$(printf '%s\n' "$args" | grep -n '^mcp_servers.alpha.enabled=false$' | cut -d: -f1)" -lt "$(printf '%s\n' "$args" | grep -n '^mcp_servers.alpha.enabled=true$' | cut -d: -f1)" ]] \
        || fail "caller -c must come after the lean overrides: $args"

    # missing config.toml: no overrides, no error
    mkdir -p "$TMPDIR/mcp-codex-empty"
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$TMPDIR/mcp-codex-empty" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    assert_not_contains "$out" "enabled=false"
    assert_contains "$out" "disabled: 0"
}

test_launch_mcp_mode_validation() {
    # The profile leg of the precedence (flag > shortcut > profile > env) is in
    # test_launch_mcp_profile_key_precedence / test_launch_mcp_shortcut_field.
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local runtime="$TMPDIR/mcp-valid-runtime" out rc
    local run=(env PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime")
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --mcp bogus -m hi 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "bad --mcp value: want 64, got $rc"; assert_contains "$out" "unknown MCP mode 'bogus'"
    assert_not_contains "$out" "ARG["
    rc=0; out="$("${run[@]}" CCTRL_MCP_MODE=bogus "$ROOT/cctrl" start --foreground --agent claude --profile none -m hi 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "bad CCTRL_MCP_MODE: want 64, got $rc"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --mcp Minimal -m hi 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "--mcp Minimal (wrong case): want 64, got $rc"; assert_contains "$out" "unknown MCP mode 'Minimal'"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp minimal -m hi 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "--mcp minimal is valid from P3: got $rc: $out"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --mcp 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "--mcp without a value: want 64, got $rc"
    # shortcut-style and detached entry points validate too
    mkdir -p "$TMPDIR/mcp-valid-proj"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start -d --agent claude --mcp bogus "$TMPDIR/mcp-valid-proj" 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "start -d bad --mcp: want 64, got $rc: $out"
    # app-owned threads: lean MCP is rejected with the documented message
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --agent codex --app-owned --mcp none "$TMPDIR/mcp-valid-proj" 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "--app-owned --mcp none: want 64, got $rc: $out"
    assert_contains "$out" "app-owned threads use the app-server's MCP configuration"
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --agent codex --mcp minimal --app-owned "$TMPDIR/mcp-valid-proj" 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "--mcp minimal --app-owned: want 64, got $rc"
    # the flag never reaches the agent argv, with or without a value
    out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp none -m hi)"
    assert_not_contains "$(_mcp_args_of "$out")" "--mcp$(printf '\n')none"
    [[ "$(_mcp_args_of "$out" | grep -cx -- '--mcp')" == 0 ]] || fail "--mcp leaked into the agent argv"
}

# ---- plan 106 P3 part A: --mcp minimal, profile key, shortcut field ----

# Claude MCP fixture: user scope (.claude.json), project scope (.mcp.json),
# local scope (.projects[cwd]). Secret-shaped values are built at runtime and
# kept in $_MCPMIN_SECRET so a test can assert where they do and do not appear.
_mcpmin_claude_fixture() {
    local cfgdir="$1" proj="$2" sec="PLAN""TED-$$-tok"
    _MCPMIN_SECRET="$sec"
    mkdir -p "$cfgdir" "$proj"
    jq -n --arg sec "$sec" --arg cwd "$proj" '{
        mcpServers: {
            keepme: {type: "stdio", command: "user-cmd", args: [], env: {TOKEN: $sec}},
            dropme: {type: "stdio", command: "drop-cmd", args: [], env: {TOKEN: $sec}},
            svc:    {type: "http", url: "https://svc.invalid/mcp", headers: {Authorization: ("Bearer " + $sec)}}
        },
        projects: {($cwd): {mcpServers: {projonly: {type: "stdio", command: "local-cmd", args: []}}}}
    }' > "$cfgdir/.claude.json"
    jq -n '{mcpServers: {keepme: {command: "proj-cmd", args: []}, projonly: {command: "proj-cmd", args: []}}}' > "$proj/.mcp.json"
}

test_launch_mcp_minimal_keep_list() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local cfgdir="$TMPDIR/mcpmin-claudecfg" proj="$TMPDIR/mcpmin-proj" runtime="$TMPDIR/mcpmin-runtime" out args file uc="$TMPDIR/mcpmin-user.json"
    mkdir -p "$proj"; proj="$(cd "$proj" && pwd)"
    _mcpmin_claude_fixture "$cfgdir" "$proj"
    printf '{"mcp":{"minimal":{"claude":["keepme","svc","nosuch","projonly","bad name","cctrl-peer"],"codex":["alpha","ghost"]}}}\n' > "$uc"
    mkdir -p "$TMPDIR/comet"
    CCTRL_DATA_DIR="$TMPDIR/mcpmin-data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent claude >/dev/null

    # Claude: kept servers' definitions are copied file-to-file; precedence local > project > user
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_USER_CONFIG="$uc" CCTRL_RUNTIME_DIR="$runtime" CCTRL_DATA_DIR="$TMPDIR/mcpmin-data" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --peer comet --mcp minimal -m hi)"
    args="$(_mcp_args_of "$out")"
    file="$(printf '%s\n' "$args" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
    [[ -f "$file" && "$(_mcp_file_mode "$file")" == 600 ]] || fail "MCP file missing or not mode 600: $file"
    [[ "$(jq -c '.mcpServers | keys' "$file")" == '["cctrl-peer","keepme","projonly","svc"]' ]] || fail "wrong server set: $(jq -c '.mcpServers | keys' "$file")"
    [[ "$(jq -r '.mcpServers.keepme.command' "$file")" == proj-cmd ]] || fail "project scope must beat user scope"
    [[ "$(jq -r '.mcpServers.projonly.command' "$file")" == local-cmd ]] || fail "local scope must beat project scope"
    [[ "$(jq -r '.mcpServers["cctrl-peer"].args | join(" ")' "$file")" == "peer mcp --as comet" ]] || fail "cctrl-peer must be cctrl's own definition"
    jq -e '.mcpServers | has("dropme") | not' "$file" >/dev/null || fail "a server outside the keep list must not be copied"
    [[ "$(printf '%s\n' "$args" | grep -c '^--mcp-config$')" == 1 && "$(printf '%s\n' "$args" | grep -c '^--strict-mcp-config$')" == 1 ]] || fail "want one --mcp-config and one --strict-mcp-config: $args"
    assert_contains "$out" "mcp: lean (minimal; kept: cctrl-peer, keepme, projonly, svc;"
    assert_contains "$out" "WARNING: kept but not found in the Claude MCP config: nosuch"
    assert_contains "$out" "WARNING: ignored 1 invalid keep-list entries"
    assert_not_contains "$out" "dropme"
    # a missing kept name is a warning, not an error (rc 0 above); an empty keep list == none
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_RUNTIME_DIR="$runtime" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp minimal -m hi)"
    file="$(_mcp_args_of "$out" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
    jq -e '.mcpServers == {}' "$file" >/dev/null || fail "minimal with an empty keep list must equal none (empty map)"
    # a malformed cctrl config fails closed (70), never falls back to inherit
    printf '{"mcp": ' > "$TMPDIR/mcpmin-bad.json"
    local rc=0
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_USER_CONFIG="$TMPDIR/mcpmin-bad.json" CCTRL_RUNTIME_DIR="$runtime" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp minimal -m hi 2>&1)" || rc=$?
    [[ "$rc" -eq 70 ]] || fail "malformed cctrl config: want rc 70, got $rc: $out"
    assert_not_contains "$out" "ARG["
    # a malformed Claude config fails closed too
    printf '{"mcpServers": ' > "$cfgdir/.claude.json"
    rc=0
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_USER_CONFIG="$uc" CCTRL_RUNTIME_DIR="$runtime" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp minimal -m hi 2>&1)" || rc=$?
    [[ "$rc" -eq 70 ]] || fail "malformed Claude config: want rc 70, got $rc"
    assert_not_contains "$out" "ARG["

    # Codex: kept names get no enabled=false; a kept name that does not exist is a warning
    local home="$TMPDIR/mcpmin-codex-home"
    mkdir -p "$home"
    printf '[mcp_servers.alpha]\ncommand = "a"\n[mcp_servers.beta]\ncommand = "b"\n[mcp_servers.gamma-3]\ncommand = "g"\n' > "$home/config.toml"
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" CCTRL_USER_CONFIG="$uc" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp minimal -m hi)"
    args="$(_mcp_args_of "$out")"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.alpha.enabled=false' && fail "kept alpha must not be disabled: $args"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.beta.enabled=false' || fail "beta must be disabled: $args"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.gamma-3.enabled=false' || fail "gamma-3 must be disabled: $args"
    assert_contains "$out" "mcp: lean, minimal (kept: alpha; disabled: 2"
    assert_contains "$out" "WARNING: kept but not found in config.toml: ghost"
    # empty keep list: minimal == none
    local none_args min_args
    none_args="$(_mcp_args_of "$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)")"
    min_args="$(_mcp_args_of "$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp minimal -m hi)")"
    [[ "$none_args" == "$min_args" ]] || fail "minimal with an empty keep list must equal none"
    # the keep list is per agent: the claude list does not apply to codex and vice versa
    printf '{"mcp":{"minimal":{"claude":["alpha"]}}}\n' > "$uc"
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" CCTRL_USER_CONFIG="$uc" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp minimal -m hi)"
    _mcp_args_of "$out" | grep -qx 'mcp_servers.alpha.enabled=false' || fail "a claude keep list must not keep a codex server"
}

# Plan 106 P3 follow-ups: F1 (Codex config scan must not skip servers after a
# triple quote in a comment or single-line string; fails safe on an unterminated
# multi-line string) and F2 (Claude minimal skips non-object definitions).
test_launch_mcp_codex_scan_triple_quotes() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local home="$TMPDIR/p3fu-codex-home" out args
    mkdir -p "$home"
    # 1: a comment holding three double quotes
    cat > "$home/config.toml" <<'EOF'
# note """ here
[mcp_servers.a1]
command = "x"
[mcp_servers.a2]
command = "y"
EOF
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.a1.enabled=false' || fail "comment with three quotes: a1 must be disabled: $args"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.a2.enabled=false' || fail "comment with three quotes: a2 must be disabled: $args"
    assert_not_contains "$out" "could not be scanned completely"
    # 2: a basic string holding three single quotes, a literal string holding three double quotes
    cat > "$home/config.toml" <<'EOF'
[mcp_servers.b1]
command = "it's '''"
note = 'say """ hi'
[mcp_servers.b2]
command = "y"
EOF
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.b1.enabled=false' || fail "quotes in strings: b1 must be disabled: $args"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.b2.enabled=false' || fail "quotes in strings: b2 must be disabled: $args"
    assert_not_contains "$out" "could not be scanned completely"
    # 3: a REAL multi-line string holding a header-looking line is still skipped
    cat > "$home/config.toml" <<'EOF'
[mcp_servers.c1]
command = "x"
doc = """
[mcp_servers.fake]
"""
[mcp_servers.c2]
command = "y"
EOF
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.c1.enabled=false' || fail "multi-line: c1 must be disabled: $args"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.c2.enabled=false' || fail "multi-line: c2 must be disabled: $args"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.fake.enabled=false' && fail "a header inside a multi-line string must be ignored: $args"
    assert_contains "$out" "disabled: 2"
    # 3b: an escaped quote inside a basic multi-line string must not close it early
    cat > "$home/config.toml" <<'EOF'
[mcp_servers.e1]
note = """x \""" y"""
[mcp_servers.e2]
args = ['"""']
[mcp_servers.e3]
command = "z"
EOF
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    local _e
    for _e in e1 e2 e3; do
        printf '%s\n' "$args" | grep -qx "mcp_servers.${_e}.enabled=false" || fail "escape case: $_e must be disabled: $args"
    done
    assert_not_contains "$out" "could not be scanned completely"
    # 4: an unterminated multi-line string: names found so far are disabled, the launch line warns
    cat > "$home/config.toml" <<'EOF'
[mcp_servers.d1]
command = "x"
doc = """
never closed
[mcp_servers.d2]
EOF
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    printf '%s\n' "$args" | grep -qx 'mcp_servers.d1.enabled=false' || fail "unterminated: d1 must still be disabled: $args"
    assert_contains "$out" "WARNING: config.toml could not be scanned completely"
}

test_launch_mcp_minimal_claude_non_object_definition() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local cfgdir="$TMPDIR/p3fu-claudecfg" proj="$TMPDIR/p3fu-proj" uc="$TMPDIR/p3fu-user.json" out file
    mkdir -p "$cfgdir" "$proj"; proj="$(cd "$proj" && pwd)"
    printf '{"mcpServers":{"asstr":"SECRETVALUE","asnull":null,"asobj":{"command":"ok"},"asarr":["x"],"asnum":7}}\n' > "$cfgdir/.claude.json"
    printf '{"mcp":{"minimal":{"claude":["asstr","asnull","asobj","asarr","asnum"]}}}\n' > "$uc"
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_USER_CONFIG="$uc" CCTRL_RUNTIME_DIR="$TMPDIR/p3fu-runtime" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp minimal -m hi)"
    file="$(_mcp_args_of "$out" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
    [[ "$(jq -c '.mcpServers | keys' "$file")" == '["asobj"]' ]] || fail "only the object definition may be kept: $(jq -c '.mcpServers | keys' "$file")"
    assert_contains "$out" "kept: asobj;"
    assert_contains "$out" "WARNING: kept but not found in the Claude MCP config: asstr, asnull, asarr, asnum"
    assert_not_contains "$out" "SECRETVALUE"
}

test_launch_mcp_minimal_no_secret_in_argv() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local cfgdir="$TMPDIR/mcpsec-claudecfg" proj="$TMPDIR/mcpsec-proj" runtime="$TMPDIR/mcpsec-runtime" uc="$TMPDIR/mcpsec-user.json" out args file
    mkdir -p "$proj"; proj="$(cd "$proj" && pwd)"
    _mcpmin_claude_fixture "$cfgdir" "$proj"
    local sec="$_MCPMIN_SECRET"
    printf '{"mcp":{"minimal":{"claude":["keepme","svc"]}}}\n' > "$uc"
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_USER_CONFIG="$uc" CCTRL_RUNTIME_DIR="$runtime" "$ROOT/cctrl" start --foreground --agent claude --profile none --no-bridge --mcp minimal -m hi)"
    args="$(_mcp_args_of "$out")"
    file="$(printf '%s\n' "$args" | awk 'p { print; exit } $0 == "--mcp-config" { p = 1 }')"
    grep -qF -- "$sec" "$file" || fail "fixture secret missing from the 600 file (test would prove nothing)"
    [[ "$(_mcp_file_mode "$file")" == 600 ]] || fail "MCP file not mode 600"
    [[ "$args" != *"{"* ]] || fail "JSON reached the Claude argv under --mcp minimal: $args"
    [[ "$out" != *"$sec"* ]] || fail "secret reached the agent output / launch line"
    [[ "$out" != *"svc.invalid"* ]] || fail "server URL reached the launch line"
    # detached: the record, the tmux shell command and the metadata dir stay secret-free
    local meta="$TMPDIR/mcpsec-meta" log="$TMPDIR/mcpsec-tmux.log" dproj="$proj"
    mkdir -p "$meta"; : > "$log"
    out="$(cd "$proj" && PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CLAUDE_CONFIG_DIR="$cfgdir" CCTRL_USER_CONFIG="$uc" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent claude --profile none --mcp minimal "$dproj")"
    assert_contains "$out" "detached session started"
    grep -qF -- "CCTRL_LAUNCH_MCP_MODE=minimal" "$log" || fail "detached shell command must carry the mode"
    ! grep -rqF -- "$sec" "$log" "$meta" || fail "secret reached the tmux log or the session record"
    ! grep -rqF -- "svc.invalid" "$log" "$meta" || fail "server definition reached the tmux log or the session record"
    assert_contains "$(CCTRL_SESSION_METADATA_DIR="$meta" session_record_json "TMUX--mcpsec-proj")" '"mcp_mode": "minimal"'
}

test_launch_mcp_profile_key_precedence() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local profiles="$TMPDIR/mcpprof-profiles" runtime="$TMPDIR/mcpprof-runtime" out rc
    mkdir -p "$profiles"
    printf '{"agents":{"claude":{"mcp":"none"},"codex":{"mcp":"minimal"}}}\n' > "$profiles/leanp.json"
    printf '{"agents":{"claude":{"mcp":"bogus"}}}\n' > "$profiles/badp.json"
    printf '{"agents":{"claude":{"mcp":7}}}\n' > "$profiles/numeric.json"
    printf '{"agents":{"claude":{"model":"x"}}}\n' > "$profiles/plain.json"
    local run=(env PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_PROFILES_DIR="$profiles")
    # profile key alone
    out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile leanp --no-bridge -m hi)"
    assert_contains "$out" "mcp: lean (none; kept: nothing)"
    # flag > profile
    out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile leanp --no-bridge --mcp inherit -m hi)"
    assert_not_contains "$out" "mcp: lean"
    # profile > env
    out="$("${run[@]}" CCTRL_MCP_MODE=inherit "$ROOT/cctrl" start --foreground --agent claude --profile leanp --no-bridge -m hi)"
    assert_contains "$out" "mcp: lean (none"
    # a profile without the key falls through to env
    out="$("${run[@]}" CCTRL_MCP_MODE=none "$ROOT/cctrl" start --foreground --agent claude --profile plain --no-bridge -m hi)"
    assert_contains "$out" "mcp: lean (none"
    # the key is per agent: the codex key does not apply to claude and vice versa
    out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent codex --profile leanp -m hi)"
    assert_contains "$out" "mcp: lean, minimal (kept: nothing"
    # a bad value names the profile and the key, exit 64, nothing launched
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile badp --no-bridge -m hi 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "bad profile mcp value: want 64, got $rc: $out"
    assert_contains "$out" "profile 'badp' key agents.claude.mcp"
    assert_contains "$out" "unknown MCP mode 'bogus'"
    assert_not_contains "$out" "ARG["
    rc=0; out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile numeric --no-bridge -m hi 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "non-string profile mcp value: want 64, got $rc"
    # the flag overrides even a bad profile value (the profile is never consulted)
    out="$("${run[@]}" "$ROOT/cctrl" start --foreground --agent claude --profile badp --no-bridge --mcp none -m hi)"
    assert_contains "$out" "mcp: lean (none"
    # detached: the resolved profile mode crosses to the pane child and the record
    local meta="$TMPDIR/mcpprof-meta" log="$TMPDIR/mcpprof-tmux.log" proj="$TMPDIR/mcpprof-proj"
    mkdir -p "$meta" "$proj"; : > "$log"
    out="$("${run[@]}" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent claude --profile leanp "$proj")"
    grep -qF -- "CCTRL_LAUNCH_MCP_MODE=none" "$log" || fail "detached launch must carry the profile's mode"
    # the same launch made from INSIDE a cctrl pane (an orchestrator): the profile key still applies
    : > "$log"; mkdir -p "$TMPDIR/mcpprof-proj2"
    out="$("${run[@]}" CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--orch TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent claude --profile leanp "$TMPDIR/mcpprof-proj2")"
    grep -qF -- "CCTRL_LAUNCH_MCP_MODE=none" "$log" || fail "profile key ignored for a launch made inside a cctrl pane"
    # ... and CCTRL_MCP_MODE stays ignored there (documented)
    : > "$log"; mkdir -p "$TMPDIR/mcpprof-proj3"
    out="$("${run[@]}" CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--orch CCTRL_MCP_MODE=none TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent claude --profile plain "$TMPDIR/mcpprof-proj3")"
    ! grep -qF -- "CCTRL_LAUNCH_MCP_MODE" "$log" || fail "CCTRL_MCP_MODE must stay ignored inside a cctrl pane"
    assert_contains "$(CCTRL_SESSION_METADATA_DIR="$meta" session_record_json "TMUX--mcpprof-proj")" '"mcp_mode": "none"'
}

test_launch_mcp_shortcut_field() {
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local rootcopy="$TMPDIR/cctrl-mcp-shortcut-copy" project="$TMPDIR/mcp-shortcut-project" runtime="$TMPDIR/mcp-shortcut-runtime" out rc
    mkdir -p "$rootcopy/data" "$rootcopy/lib" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"; chmod +x "$rootcopy/cctrl"
    cp -R "$ROOT/lib/." "$rootcopy/lib/"
    local profiles="$TMPDIR/mcp-shortcut-profiles"
    mkdir -p "$profiles"; printf '{"agents":{"claude":{"mcp":"none"}}}\n' > "$profiles/leanp.json"
    printf '{"lean":{"dir":"%s","agent":"claude","profile":"none","mcp":"none"},"mini":{"dir":"%s","agent":"claude","profile":"none","mcp":"minimal"},"bad":{"dir":"%s","agent":"claude","profile":"none","mcp":"bogus"},"plain":{"dir":"%s","agent":"claude","profile":"none"},"over":{"dir":"%s","agent":"claude","profile":"leanp","mcp":"inherit"}}\n' "$project" "$project" "$project" "$project" "$project" > "$rootcopy/data/shortcuts.json"
    local run=(env PATH="$TMPDIR:$PATH" CCTRL_RUNTIME_DIR="$runtime" CCTRL_PROFILES_DIR="$profiles")
    # a raw multi-line prompt must not leak into the mcp field (default path unchanged)
    jq --arg d "$project" '. + {multi: {dir: $d, agent: "claude", profile: "none", prompt: "line one\nnone"}}' "$rootcopy/data/shortcuts.json" > "$rootcopy/data/s.tmp" && mv "$rootcopy/data/s.tmp" "$rootcopy/data/shortcuts.json"
    out="$("${run[@]}" "$rootcopy/cctrl" @multi --foreground --no-bridge)"
    assert_not_contains "$out" "mcp: lean"
    assert_contains "$out" "line one"
    out="$("${run[@]}" "$rootcopy/cctrl" @lean --foreground --no-bridge)"
    assert_contains "$out" "mcp: lean (none; kept: nothing)"
    out="$("${run[@]}" "$rootcopy/cctrl" @mini --foreground --no-bridge)"
    assert_contains "$out" "mcp: lean (minimal; kept: nothing)"
    # the flag wins over the shortcut field
    out="$("${run[@]}" "$rootcopy/cctrl" @lean --foreground --no-bridge --mcp inherit)"
    assert_not_contains "$out" "mcp: lean"
    # no field: default launch unchanged
    out="$("${run[@]}" "$rootcopy/cctrl" @plain --foreground --no-bridge)"
    assert_not_contains "$out" "mcp: lean"
    # the shortcut field beats the profile key
    out="$("${run[@]}" "$rootcopy/cctrl" @over --foreground --no-bridge)"
    assert_not_contains "$out" "mcp: lean"
    # a bad field names the shortcut, exit 64, nothing launched
    rc=0; out="$("${run[@]}" "$rootcopy/cctrl" @bad --foreground --no-bridge 2>&1)" || rc=$?
    [[ $rc -eq 64 ]] || fail "bad shortcut mcp field: want 64, got $rc: $out"
    assert_contains "$out" "shortcut @bad field mcp"
    assert_not_contains "$out" "ARG["
    # detached @key carries the field to the pane child and the record
    local meta="$TMPDIR/mcp-shortcut-meta" log="$TMPDIR/mcp-shortcut-tmux.log"
    mkdir -p "$meta"; : > "$log"
    out="$("${run[@]}" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$rootcopy/cctrl" start -d @lean)"
    grep -qF -- "CCTRL_LAUNCH_MCP_MODE=none" "$log" || fail "detached @lean must carry the shortcut's mode"
    rc=0; "${run[@]}" "$rootcopy/cctrl" start -d @bad >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 64 ]] || fail "detached @bad: want 64, got $rc"
    # @add stores the field and validates it
    "${run[@]}" "$rootcopy/cctrl" @add added "$project" --agent claude --profile none --mcp minimal >/dev/null
    [[ "$(jq -r '.added.mcp' "$rootcopy/data/shortcuts.json")" == minimal ]] || fail "@add --mcp minimal did not store the field"
    rc=0; "${run[@]}" "$rootcopy/cctrl" @add added2 "$project" --mcp bogus >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 64 ]] || fail "@add --mcp bogus: want 64, got $rc"
    [[ "$(jq -r 'has("added2")' "$rootcopy/data/shortcuts.json")" == false ]] || fail "@add must not save on a bad --mcp"
}

test_codex_mcp_scan_inline_and_dotted() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local home="$TMPDIR/mcpscan-home" out args n pl="PLAN""TED"
    mkdir -p "$home"
    # top-level forms come before the first header (TOML: a bare key after a header belongs to it)
    {
        printf 'mcp_servers.rootinl = { command = "%s-r" }\n' "$pl"
        printf 'mcp_servers.rootdot.command = "d"\n'
        printf 'mcp_servers."a b" = { command = "q" }\n'
        printf 'mcp_servers = { whole = { command = "w" } }\n'
        printf '[mcp_servers.tbl_a]\ncommand = "a"\n'
        printf '[mcp_servers."h h"]\ncommand = "h"\n'
        printf '[mcp_servers]\n'
        printf 'inl = { command = "x", args = ["%s-y"] }\n' "$pl"
        printf 'dot.command = "z"\n'
        printf 'cctrl_runtime = { command = "own" }\n'
        printf '"quoted key" = { command = "q" }\n'
        printf 'multi = { command = "m", note = """\nsk-%s.def\n[mcp_servers.fake]\n""" }\n' "$pl"
        printf '[other]\nmcp_servers.notme = 1\n'
        printf '[[arr]]\nmcp_servers.alsonot = 1\n'
    } > "$home/config.toml"
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$home" "$ROOT/cctrl" start --foreground --agent codex --profile none --mcp none -m hi)"
    args="$(_mcp_args_of "$out")"
    local s
    for s in rootinl rootdot tbl_a inl dot; do
        printf '%s\n' "$args" | grep -qx "mcp_servers.$s.enabled=false" || fail "missing override for $s: $args"
    done
    printf '%s\n' "$args" | grep -qx "mcp_servers.multi.enabled=false" || fail "missing override for multi: $args"
    n="$(printf '%s\n' "$args" | grep -c '^mcp_servers\..*\.enabled=false$')"
    [[ "$n" == 6 ]] || fail "want exactly 6 overrides, got $n: $args"
    [[ "$args" != *notme* && "$args" != *alsonot* && "$args" != *cctrl_runtime* ]] || fail "names from other tables / cctrl_runtime must not be listed: $args"
    assert_contains "$out" "disabled: 6; not controllable: 4"
    assert_not_contains "$out" "$pl"
}

test_launch_mcp_detached_record_and_env() {
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_agent "$TMPDIR/claude" claude
    make_fake_ps "$TMPDIR/ps"
    local meta="$TMPDIR/mcp-det-meta" proj="$TMPDIR/mcp-det-proj" log="$TMPDIR/mcp-det-tmux.log" out
    mkdir -p "$meta" "$proj"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent claude --profile none --mcp none "$proj")"
    assert_contains "$out" "detached session started"
    local shell_cmd; shell_cmd="$(grep '^SHELL_CMD=' "$log" | tail -n 1)"
    assert_contains "$shell_cmd" "CCTRL_LAUNCH_MCP_MODE=none"
    [[ "$shell_cmd" != *" --mcp"* ]] || fail "--mcp reached the pane child argv: $shell_cmd"
    assert_contains "$(CCTRL_SESSION_METADATA_DIR="$meta" session_record_json "TMUX--mcp-det-proj")" '"mcp_mode": "none"'
    # default launch: env and record unchanged
    : > "$log"; mkdir -p "$TMPDIR/mcp-det-proj2"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start -d --agent claude --profile none "$TMPDIR/mcp-det-proj2")"
    shell_cmd="$(grep '^SHELL_CMD=' "$log" | tail -n 1)"
    assert_not_contains "$shell_cmd" "MCP_MODE"
    assert_not_contains "$(CCTRL_SESSION_METADATA_DIR="$meta" session_record_json "TMUX--mcp-det-proj2")" "mcp_mode"
    # a stale CCTRL_MCP_MODE=none in the pane's env (long-lived tmux server) is ignored by the pane child
    make_fake_agent "$TMPDIR/codex" codex
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$TMPDIR/mcp-det-home" CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--mcp-stale CCTRL_MCP_MODE=none "$ROOT/cctrl" start --foreground --agent codex --profile none --no-bridge -m hi 2>&1)"
    assert_not_contains "$out" "mcp: lean"
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$TMPDIR/mcp-det-home" CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--mcp-lean CCTRL_LAUNCH_MCP_MODE=none CCTRL_MCP_MODE=inherit "$ROOT/cctrl" start --foreground --agent codex --profile none --no-bridge -m hi 2>&1)"
    assert_contains "$out" "mcp: lean"
    # an explicit --mcp inherit beats an env CCTRL_MCP_MODE=none on a detached launch
    : > "$log"; mkdir -p "$TMPDIR/mcp-det-proj3"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_SESSION_METADATA_DIR="$meta" CCTRL_MCP_MODE=none "$ROOT/cctrl" start -d --agent claude --profile none --mcp inherit "$TMPDIR/mcp-det-proj3")"
    assert_not_contains "$(grep '^SHELL_CMD=' "$log" | tail -n 1)" "MCP_MODE"
}

test_profile_settings_gc_keeps_live_mcp_file() {
    # Plan 106 P2 (eng-review REQUIRED): <key>.mcp.json must be judged by <key>,
    # or a live session's MCP file reads as key "<key>.mcp" and is swept.
    make_fake_tmux "$TMPDIR/tmux"
    local runtime="$TMPDIR/mcp-gc-runtime"
    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$dir"
    printf '{}\n' > "$dir/TMUX--mcp-live.mcp.json"
    printf '{}\n' > "$dir/TMUX--mcp-live.json"
    printf '{}\n' > "$dir/fg-$$.mcp.json"
    printf '{}\n' > "$dir/TMUX--mcp-dead.mcp.json"
    printf '{}\n' > "$dir/TMUX--mcp-dead.json"
    printf '{}\n' > "$dir/fg-999999.mcp.json"
    touch -t 202001010000 "$dir"/*.json
    local state="$TMPDIR/mcp-gc-state"
    printf '%s\n' '$0:TMUX--mcp-live' > "$state"
    CCTRL_RUNTIME_DIR="$runtime" TMUX_FAKE_STATE="$state" PATH="$TMPDIR:$PATH" cctrl_source_eval '_profile_settings_gc'
    [[ -f "$dir/TMUX--mcp-live.mcp.json" ]] || fail "GC removed a live session's MCP file"
    [[ -f "$dir/TMUX--mcp-live.json" ]] || fail "GC removed a live session's settings file"
    [[ -f "$dir/fg-$$.mcp.json" ]] || fail "GC removed a live foreground launch's MCP file"
    [[ ! -f "$dir/TMUX--mcp-dead.mcp.json" ]] || fail "GC kept a dead session's MCP file"
    [[ ! -f "$dir/TMUX--mcp-dead.json" ]] || fail "GC kept a dead session's settings file"
    [[ ! -f "$dir/fg-999999.mcp.json" ]] || fail "GC kept a dead foreground launch's MCP file"
}

test_profile_mcp_restart_and_wrapper_cleanup() {
    # cmd_restart rewrites the MCP file whenever the record says mcp_mode=none
    # (no profile involved); the wrapper removes it on exit like the settings file.
    local runtime="$TMPDIR/mcp-restart-runtime" meta="$TMPDIR/mcp-restart-meta" marker="$TMPDIR/mcp-restart-marker"
    local dir="$runtime/cctrl-$(id -u)/profile-settings" out
    mkdir -p "$dir" "$meta"
    printf '{"mcpServers":{"stale":{"command":"x"}}}\n' > "$dir/TMUX--restart-mcp.mcp.json"
    printf '{"mcp_mode":"none","cctrl_managed":true}\n' > "$meta/TMUX--restart-mcp.json"
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/mcp-restart-tmux.log"; : > "$log"
    out="$(CLAUDE_CODE_SESSION_ID="sess-restart-mcp" CCTRL_RESTART_MARKER="$marker" CCTRL_PEER=comet \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="TMUX--restart-mcp" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1)"
    jq -e '.mcpServers | keys == ["cctrl-peer"]' "$dir/TMUX--restart-mcp.mcp.json" >/dev/null \
        || fail "cmd_restart should rewrite the MCP file from the record's mcp_mode: $out"
    [[ "$(_mcp_file_mode "$dir/TMUX--restart-mcp.mcp.json")" == 600 ]] || fail "rewritten MCP file is not mode 600"
    # inherit record: restart leaves a (hypothetical) file alone
    printf '{"mcpServers":{"keep":{"command":"x"}}}\n' > "$dir/TMUX--restart-inh.mcp.json"
    printf '{"cctrl_managed":true}\n' > "$meta/TMUX--restart-inh.json"
    out="$(CLAUDE_CODE_SESSION_ID="sess-restart-inh" CCTRL_RESTART_MARKER="$marker" \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="TMUX--restart-inh" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1)"
    jq -e '.mcpServers | keys == ["keep"]' "$dir/TMUX--restart-inh.mcp.json" >/dev/null || fail "restart touched an inherit session's file"
    # wrapper cleanup
    local bin="$TMPDIR/mcp-wrap-bin" mcpf="$dir/TMUX--wrap.mcp.json"
    mkdir -p "$bin"; make_fake_agent "$bin/claude" claude
    printf '{}\n' > "$mcpf"
    CCTRL_EARLY_EXIT_WINDOW_SECONDS=0 CCTRL_PROFILE_MCP_FILE="$mcpf" PATH="$bin:$PATH" \
        "$ROOT/lib/session-wrapper.sh" claude "$TMPDIR/mcp-wrap-marker" --flag >/dev/null 2>&1
    [[ ! -f "$mcpf" ]] || fail "wrapper exit should remove the per-session MCP file"
}

test_restart_mcp_reads_session_dir_not_caller_pwd() {
    # plan 106 P3b (B5): a minimal restart reads project-scope MCP definitions
    # from the SESSION's directory (record cwd), not from the caller's $PWD.
    local runtime="$TMPDIR/mcp-rsd-runtime" meta="$TMPDIR/mcp-rsd-meta" marker="$TMPDIR/mcp-rsd-marker"
    local dir="$runtime/cctrl-$(id -u)/profile-settings" proj="$TMPDIR/mcp-rsd-proj" other="$TMPDIR/mcp-rsd-other" out
    mkdir -p "$dir" "$meta" "$proj" "$other" "$TMPDIR/mcp-rsd-home"
    printf '{"mcpServers":{"sessonly":{"command":"a"}}}\n' > "$proj/.mcp.json"
    printf '{"mcpServers":{"calleronly":{"command":"b"}}}\n' > "$other/.mcp.json"
    printf '{"mcp":{"minimal":{"claude":["sessonly","calleronly"]}}}\n' > "$TMPDIR/mcp-rsd-cfg.json"
    jq -n --arg p "$proj" '{mcp_mode:"minimal",cctrl_managed:true,cwd:$p}' > "$meta/TMUX--restart-rsd.json"
    make_fake_tmux "$TMPDIR/tmux"
    local log="$TMPDIR/mcp-rsd-tmux.log"; : > "$log"
    out="$(cd "$other" && HOME="$TMPDIR/mcp-rsd-home" CCTRL_USER_CONFIG="$TMPDIR/mcp-rsd-cfg.json" CLAUDE_CODE_SESSION_ID="sess-rsd" CCTRL_RESTART_MARKER="$marker" \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="TMUX--restart-rsd" CCTRL_SESSION_METADATA_DIR="$meta" \
        CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$ROOT/cctrl" restart 2>&1)"
    jq -e '.mcpServers | keys == ["sessonly"]' "$dir/TMUX--restart-rsd.mcp.json" >/dev/null \
        || fail "restart must read the session dir's .mcp.json, not the caller's: $(jq -c '.mcpServers|keys' "$dir/TMUX--restart-rsd.mcp.json" 2>&1) / $out"
}

test_launch_to_app_mcp_notice() {
    # launch-to-app: the lean mode applies to the terminal phase; one stderr
    # line says the app-server owns MCP after release. Validation errors still
    # exit 64. No real launch: the workflow is stopped at its first step.
    make_fake_tmux "$TMPDIR/tmux"; make_fake_agent "$TMPDIR/codex" codex; make_fake_ps "$TMPDIR/ps"
    mkdir -p "$TMPDIR/mcp-l2a-proj"
    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" launch-to-app "$TMPDIR/mcp-l2a-proj" --mcp bogus 2>&1)" || rc=$?
    [[ $rc -ne 0 && "$out" == *"unknown MCP mode 'bogus'"* ]] || fail "launch-to-app --mcp bogus must be rejected (rc=$rc): $out"
    assert_contains "$out" "applies to the terminal phase only"
}

test_helper_census_comm_name_safe() {
    # P1 follow-up: a crafted comm ("/x y/<token>") must not surface its tail
    # as an executable name. Secret-shaped strings are assembled at runtime.
    local d="$TMPDIR/helper-census-comm" out pl="PLAN""TED"
    mkdir -p "$d"
    local tok1="sk-ant-api03-${pl}9f8e7d6c5b4a3210" tok2="${pl}Zq83kd02Lm91xv55TTT7" tok3="ghp_${pl}1234567890abcdef"
    {
        echo "  100     1 2000 /usr/local/bin/codex"
        echo "  101   100 100 /opt/with space/${tok1}"
        echo "  102   100 100 /opt/with space/${tok2}"
        echo "  103   100 100 /opt/with space/${tok3}"
        echo "  104   100 100 /opt/with space/KEY=${pl}-v"
        echo "  105   100 100 /opt/my tools/mcp-server-x"
        echo "  106   100 100 /usr/bin/chrome_crashpad_handler"
    } > "$d/ps.txt"
    printf '100 codex app-server\n' > "$d/args.txt"
    : > "$d/panes.txt"
    out="$(CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers --json 2>&1)" || fail "helpers failed: $out"
    local needle
    for needle in "$tok1" "$tok2" "$tok3" "${pl}-v"; do
        [[ "$out" != *"$needle"* ]] || fail "credential-shaped comm text reached the output: $needle"
    done
    [[ "$out" == *"mcp-server-x"* && "$out" == *"chrome_crashpad_handler"* ]] || fail "ordinary executable names must still be shown: $out"
    # one unsafe character must not leave a partly masked secret behind
    printf '  107   100 100 /x y/postgres:%shunter2@db\n  108   100 100 /a/abcd1234efgh5678ijkl9012:\n' "$pl" >> "$d/ps.txt"
    out="$(CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers --json 2>&1)" || fail "helpers failed: $out"
    [[ "$out" != *"hunter2"* && "$out" != *"abcd1234"* ]] || fail "partly masked credential reached the output: $out"
}

test_helper_census_never_kills_structural() {
    local f="$ROOT/lib/helper_census.py" hit
    hit="$(grep -inE 'kill|signal|terminat|os\.remove|unlink|rmtree|os\.system|Popen|os\.write|open\([^)]*[\"'\'']w' "$f" || true)"
    [[ -z "$hit" ]] || fail "helper_census.py must have no kill/signal/write path: $hit"
    hit="$(grep -nE 'getenv|eww|printenv|environ\[|environ\.(items|copy|keys|values)|"-E"|"axe' "$f" || true)"
    [[ -z "$hit" ]] || fail "helper_census.py must not read process environments: $hit"
    hit="$(grep -oE 'environ\.get\("[A-Z_]+"' "$f" | sort -u | tr '\n' ' ')"
    [[ "$hit" == 'environ.get("CCTRL_HELPERS_FIXTURE_DIR" environ.get("CODEX_HOME" ' ]] || fail "unexpected environment reads: $hit"
    echo "ok: helper census has no kill/signal/write path"
}

test_task_ls_helper_footer() {
    local d="$TMPDIR/helper-footer" human json_off json_on rc_off rc_on
    _helper_census_fixture "$d"
    "$ROOT/cctrl" task ls --json >/dev/null 2>&1 || true   # prime: the first call initializes the host id
    rc_off=0; json_off="$("$ROOT/cctrl" task ls --json 2>/dev/null)" || rc_off=$?
    rc_on=0; json_on="$(CCTRL_HELPERS_FOOTER=on CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" task ls --json 2>/dev/null)" || rc_on=$?
    [[ "$json_off" == "$json_on" && $rc_off -eq $rc_on ]] || fail "task ls --json must be identical with a flagged owner"
    human="$(CCTRL_HELPERS_FOOTER=on CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" task ls 2>&1 || true)"
    [[ "$human" == *"MCP helpers:"* ]] || fail "human task ls lacks the footer: $human"
    human="$(CCTRL_HELPERS_FOOTER=off CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" task ls 2>&1 || true)"
    [[ "$human" != *"MCP helpers:"* ]] || fail "footer must be switchable off"
    : > "$d/ps.txt"
    local rc_a=0 rc_b=0
    CCTRL_HELPERS_FOOTER=on CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" task ls >/dev/null 2>&1 || rc_a=$?
    CCTRL_HELPERS_FOOTER=off "$ROOT/cctrl" task ls >/dev/null 2>&1 || rc_b=$?
    [[ $rc_a -eq $rc_b ]] || fail "a failed census changed task ls rc ($rc_a vs $rc_b)"
    echo "ok: task ls footer human-only, json identical, census failure keeps rc"
}

test_release_prune() {
    # plan 089: sandbox releases dir ONLY (CCTRL_HOME), stub ps/lsof/tmux; never
    # touches ~/.local/lib/cctrl.
    local dir="$TMPDIR/release-prune"
    local home="$dir/home" stubs="$dir/stubs" binhome="$dir/binhome" meta="$dir/meta" rt="$dir/rt" uhome="$dir/uhome"
    mkdir -p "$home/releases" "$stubs" "$binhome" "$meta" "$rt/cctrl-$(id -u)/profile-settings" "$uhome" "$dir/outside"
    echo keepme > "$dir/outside/precious"
    local n
    local -a names=(aaaaaaaaaaa1-20261001T000001Z bbbbbbbbbbb2-20261002T000002Z ccccccccccc3-20261003T000003Z
        ddddddddddd4-20261004T000004Z eeeeeeeeeee5-20261005T000005Z fffffffffff6-20261006T000006Z 00000000000a-20261007T000007Z)
    for n in "${names[@]}"; do
        mkdir -p "$home/releases/$n"; : > "$home/releases/$n/cctrl"; echo "$n" > "$home/releases/$n/VERSION"
    done
    mkdir -p "$home/releases/.tmp-999" "$home/releases/abababababa8-20261008T000008Z" "$home/releases/not-a-release"
    echo x > "$home/releases/.tmp-999/f"; echo x > "$home/releases/abababababa8-20261008T000008Z/cctrl"   # no VERSION: incomplete
    echo x > "$home/releases/not-a-release/f"
    ln -s "$dir/outside" "$home/releases/cdcdcdcdcdc9-20261009T000009Z"
    ln -s "releases/${names[6]}" "$home/current"
    printf '#!/bin/sh\nexec "%s/current/cctrl" "$@"\n' "$home" > "$binhome/cctrl"
    cat > "$stubs/ps" <<'SH'
#!/usr/bin/env bash
[[ -n "${FAKE_PS_FAIL:-}" ]] && exit 1
cat "${FAKE_PS_FILE:-/dev/null}"
echo "1 /sbin/launchd"
# plan 102: the tool must see its own pid ($PPID = the python module)
[[ -n "${FAKE_PS_NO_OWN:-}" ]] || echo "${FAKE_PS_OWN:-$PPID} /usr/bin/python3 release_prune.py"
SH
    cat > "$stubs/lsof" <<'SH'
#!/usr/bin/env bash
[[ -n "${FAKE_LSOF_FAIL:-}" ]] && exit 2
printf 'p1\nn/\n'
[[ -n "${FAKE_LSOF_NO_OWN:-}" ]] || printf 'p%s\nn/\n' "${FAKE_LSOF_OWN:-$PPID}"
[[ -n "${FAKE_LSOF_FILE:-}" ]] && cat "$FAKE_LSOF_FILE"
exit 0
SH
    cat > "$stubs/tmux" <<'SH'
#!/usr/bin/env bash
[[ "$1" == "list-sessions" ]] || exit 0
if [[ -n "${FAKE_TMUX_FAIL:-}" ]]; then echo "error connecting to /tmp/x (Permission denied)" >&2; exit 1; fi
for s in ${FAKE_TMUX_SESSIONS:-}; do echo "$s"; done
SH
    chmod +x "$stubs/ps" "$stubs/lsof" "$stubs/tmux"
    : > "$dir/ps.txt"
    local -a envv=(env HOME="$uhome" CCTRL_HOME="$home" CCTRL_BIN="$binhome/cctrl" CCTRL_SESSION_METADATA_DIR="$meta"
        CCTRL_RUNTIME_DIR="$rt" PATH="$stubs:$PATH" FAKE_PS_FILE="$dir/ps.txt")
    # shellcheck disable=SC2034 # declared, never read; only hidden before the split by same-name uses elsewhere
    local out rc count

    # 1. dry run is the default and deletes nothing; keeps newest 3 + current.
    out="$("${envv[@]}" "$ROOT/cctrl" release prune --keep 3 --json)" || fail "dry run failed: $out"
    assert_contains "$(jq -r '.mode' <<< "$out")" "dry-run"
    [[ "$(jq -r '.kept | map(.name) | sort | join(",")' <<< "$out")" == "$(printf '%s\n' "${names[4]}" "${names[5]}" "${names[6]}" | sort | paste -sd, -)" ]] \
        || fail "keep 3 should keep the newest three: $(jq -c '.kept' <<< "$out")"
    [[ "$(jq -r '.would_delete | length' <<< "$out")" -eq 4 ]] || fail "expected 4 would_delete: $(jq -c . <<< "$out")"
    [[ "$(jq -r '.incomplete | map(.name) | sort | join(",")' <<< "$out")" == "$(printf '%s\n' .tmp-999 abababababa8-20261008T000008Z | sort | paste -sd, -)" ]] \
        || fail "incomplete dirs not reported: $(jq -c '.incomplete' <<< "$out")"
    for n in "${names[@]}"; do [[ -d "$home/releases/$n" ]] || fail "dry run removed $n"; done

    # 2. references keep a release regardless of age: process argv, live session
    #    metadata (dead-session metadata does NOT), settings overlay, bin symlink.
    printf '4242 /usr/bin/claude --mcp-config {"command":"%s/releases/%s/cctrl"}\n' "$home" "${names[0]}" > "$dir/ps.txt"
    # real-shaped registry records: task-<hex>.json keyed by `.name`
    printf '{"name":"TMUX--live","lifecycle_state":"active","launch_command":"%s/releases/%s/cctrl"}\n' "$home" "${names[1]}" > "$meta/task-aa11.json"
    printf '{"name":"TMUX--dead","lifecycle_state":"active","launch_command":"%s/releases/%s/cctrl"}\n' "$home" "${names[2]}" > "$meta/task-bb22.json"
    printf '{"name":"TMUX--live","lifecycle_state":"closed","launch_command":"%s/releases/%s/cctrl"}\n' "$home" "${names[4]}" > "$meta/task-cc33.json"
    printf '{"statusLine":"%s/releases/%s/cctrl"}\n' "$home" "${names[3]}" > "$rt/cctrl-$(id -u)/profile-settings/x.json"
    out="$(FAKE_TMUX_SESSIONS="TMUX--live" "${envv[@]}" FAKE_TMUX_SESSIONS="TMUX--live" "$ROOT/cctrl" release prune --keep 3 --json)" || fail "referenced dry run failed"
    [[ "$(jq -r '.would_delete | length' <<< "$out")" -eq 1 ]] || fail "only the dead-session release should remain deletable: $(jq -c '.would_delete,.kept' <<< "$out")"
    assert_contains "$(jq -r '.would_delete[0]' <<< "$out")" "${names[2]}"
    assert_contains "$(jq -r '.kept[] | select(.name=="'"${names[0]}"'") | .reasons | join(";")' <<< "$out")" "in use by process 4242 (claude)"
    assert_contains "$(jq -r '.kept[] | select(.name=="'"${names[1]}"'") | .reasons | join(";")' <<< "$out")" "session record task-aa11.json (TMUX--live)"
    assert_contains "$(jq -r '.kept[] | select(.name=="'"${names[3]}"'") | .reasons | join(";")' <<< "$out")" "settings overlay x.json"
    # a closed record of a live name must not pin (names[4] is in the keep-3 set anyway, so check names[4] via keep 2 below)
    ln -s "$home/releases/${names[2]}" "$dir/binhome/other-tool"
    out="$(FAKE_TMUX_SESSIONS="TMUX--live" "${envv[@]}" FAKE_TMUX_SESSIONS="TMUX--live" "$ROOT/cctrl" release prune --keep 3 --json)"
    [[ "$(jq -r '.would_delete | length' <<< "$out")" -eq 0 ]] || fail "bin symlink should keep ${names[2]}: $(jq -c '.would_delete' <<< "$out")"
    rm -f "$dir/binhome/other-tool"

    # 2b. more reference sources: open-file (lsof), user config; each pins its release.
    printf 'n%s/releases/%s/lib/x.sh\n' "$home" "${names[2]}" > "$dir/lsof.txt"
    out="$(FAKE_TMUX_SESSIONS="TMUX--live" "${envv[@]}" FAKE_LSOF_FILE="$dir/lsof.txt" FAKE_TMUX_SESSIONS="TMUX--live" "$ROOT/cctrl" release prune --keep 3 --json)"
    [[ "$(jq -r '.would_delete | length' <<< "$out")" -eq 0 ]] || fail "lsof open-file reference should keep ${names[2]}: $(jq -c '.would_delete' <<< "$out")"
    assert_contains "$(jq -r '.kept[] | select(.name=="'"${names[2]}"'") | .reasons | join(";")' <<< "$out")" "open file/cwd"
    rm -f "$dir/binhome/other-tool"
    printf '{"mcpServers":{"x":{"command":"%s/releases/%s/cctrl"}}}\n' "$home" "${names[2]}" > "$uhome/.claude.json"
    out="$(FAKE_TMUX_SESSIONS="TMUX--live" "${envv[@]}" FAKE_TMUX_SESSIONS="TMUX--live" "$ROOT/cctrl" release prune --keep 3 --json)"
    [[ "$(jq -r '.would_delete | length' <<< "$out")" -eq 0 ]] || fail "~/.claude.json reference should keep ${names[2]}"
    assert_contains "$(jq -r '.kept[] | select(.name=="'"${names[2]}"'") | .reasons | join(";")' <<< "$out")" "~/.claude.json"
    rm -f "$uhome/.claude.json"
    # closed record of a live name does not pin names[4]: keep 2 leaves names[4] deletable
    out="$(FAKE_TMUX_SESSIONS="TMUX--live" "${envv[@]}" FAKE_TMUX_SESSIONS="TMUX--live" "$ROOT/cctrl" release prune --keep 2 --json)"
    jq -e '.would_delete | index("'"${names[4]}"'")' <<< "$out" >/dev/null || fail "closed record must not pin ${names[4]}: $(jq -c '.would_delete' <<< "$out")"

    # 3a. tmux failing (not "no server") and unreadable/oversized files fail closed.
    rc=0; "${envv[@]}" FAKE_TMUX_FAIL=1 "$ROOT/cctrl" release prune --keep 1 --apply >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "tmux error must exit 69, got $rc"
    printf '{}' > "$rt/cctrl-$(id -u)/profile-settings/locked.json"; chmod 000 "$rt/cctrl-$(id -u)/profile-settings/locked.json"
    rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 --apply >/dev/null 2>&1 || rc=$?
    chmod 600 "$rt/cctrl-$(id -u)/profile-settings/locked.json"; rm -f "$rt/cctrl-$(id -u)/profile-settings/locked.json"
    [[ "$rc" -eq 69 ]] || fail "unreadable overlay must exit 69, got $rc"
    for n in "${names[@]}"; do [[ -d "$home/releases/$n" ]] || fail "fail-closed run removed $n"; done
    rm -f "$meta"/*.json

    # 3. fail closed: an incomplete reference scan deletes nothing (exit 69), even with --apply.
    rc=0; out="$(FAKE_PS_FAIL=1 "${envv[@]}" FAKE_PS_FAIL=1 "$ROOT/cctrl" release prune --keep 1 --apply --json)" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "failed ps scan must exit 69, got $rc"
    [[ "$(jq -r '.scan_complete' <<< "$out")" == false ]] || fail "scan_complete should be false"
    [[ "$(jq -r '(.deleted|length) + (.would_delete|length)' <<< "$out")" -eq 0 ]] || fail "fail-closed must propose no deletion"
    rc=0; "${envv[@]}" FAKE_LSOF_FAIL=1 "$ROOT/cctrl" release prune --keep 1 --apply >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "failed lsof scan must exit 69, got $rc"
    for n in "${names[@]}"; do [[ -d "$home/releases/$n" ]] || fail "fail-closed run removed $n"; done

    # 3b. plan 102 hardening, every case fail closed (exit 69, nothing deleted), dry run AND apply.
    local mode
    for mode in "" --apply; do
        # a. dangling / outside-pointing / absent `current`
        mv "$home/current" "$dir/current.save"
        ln -s "releases/zzzzzzzzzzzz-20269999T000000Z" "$home/current"
        rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 69 ]] || fail "dangling current must exit 69 ($mode), got $rc"
        rm -f "$home/current"; ln -s "$dir/outside" "$home/current"
        rc=0; out="$("${envv[@]}" "$ROOT/cctrl" release prune --keep 1 $mode --json 2>&1)" || rc=$?
        [[ "$rc" -eq 69 ]] || fail "outside-pointing current must exit 69 ($mode), got $rc"
        assert_contains "$out" "direct child"
        rm -f "$home/current"; ln -s "releases/${names[6]}/.." "$home/current"   # resolves to home, not a child of releases/
        rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 69 ]] || fail "non-direct-child current must exit 69 ($mode), got $rc"
        rm -f "$home/current"
        rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 69 ]] || fail "absent current must exit 69 ($mode), got $rc"
        mv "$dir/current.save" "$home/current"
        # b. own pid must be in the ps and the lsof output (exact match: a pid that merely
        #    contains ours as a substring does not count)
        rc=0; "${envv[@]}" FAKE_PS_NO_OWN=1 "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 69 ]] || fail "ps output without own pid must exit 69 ($mode), got $rc"
        rc=0; "${envv[@]}" FAKE_LSOF_NO_OWN=1 "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 69 ]] || fail "lsof output without own pid must exit 69 ($mode), got $rc"
        # c. missing bin dir / registry (data) dir are scan errors
        mv "$binhome" "$dir/binhome.save"
        rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        mv "$dir/binhome.save" "$binhome"
        [[ "$rc" -eq 69 ]] || fail "missing bin dir must exit 69 ($mode), got $rc"
        mv "$meta" "$dir/meta.save"
        rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 $mode >/dev/null 2>&1 || rc=$?
        mv "$dir/meta.save" "$meta"
        [[ "$rc" -eq 69 ]] || fail "missing registry dir must exit 69 ($mode), got $rc"
        for n in "${names[@]}"; do [[ -d "$home/releases/$n" ]] || fail "plan-102 fail-closed run removed $n ($mode)"; done
    done
    # b (positive control, and the substring case run through the module directly with a pid-prefix stub)
    cat > "$stubs/ps-prefix" <<'SH'
#!/usr/bin/env bash
echo "${PPID}9 /usr/bin/python3 other"
echo "1 /sbin/launchd"
SH
    mkdir -p "$dir/prefix-stubs"; cp "$stubs/lsof" "$stubs/tmux" "$dir/prefix-stubs/"; cp "$stubs/ps-prefix" "$dir/prefix-stubs/ps"; chmod +x "$dir/prefix-stubs/"*
    rc=0; "${envv[@]}" PATH="$dir/prefix-stubs:$PATH" "$ROOT/cctrl" release prune --keep 1 --apply >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "ps line for pid '<own>9' must not satisfy the own-pid check, got $rc"
    printf '#!/usr/bin/env bash\nprintf "p1\\nn/\\np%%s9\\nn/\\n" "$PPID"\n' > "$dir/prefix-stubs/lsof"; cp "$stubs/ps" "$dir/prefix-stubs/ps"
    rc=0; "${envv[@]}" PATH="$dir/prefix-stubs:$PATH" "$ROOT/cctrl" release prune --keep 1 --apply >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 69 ]] || fail "lsof pid '<own>9' must not satisfy the own-pid check, got $rc"
    # d. no flag abbreviations when the module is called directly
    for n in --app --kee --js; do
        rc=0; python3 "$ROOT/lib/release_prune.py" --home "$home" --bin "$binhome/cctrl" --data-dir "$meta" \
            --runtime-settings-dir "$rt" "$n" 1 >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 2 ]] || fail "module must reject abbreviation $n (argparse exit 2), got $rc"
    done
    for n in "${names[@]}"; do [[ -d "$home/releases/$n" ]] || fail "abbreviation/prefix run removed $n"; done
    # the optional overlay dir: absent is fine (plan 102 documents why)
    mv "$rt/cctrl-$(id -u)/profile-settings" "$dir/ps-overlay.save"
    rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep 1 >/dev/null 2>&1 || rc=$?
    mv "$dir/ps-overlay.save" "$rt/cctrl-$(id -u)/profile-settings"
    [[ "$rc" -eq 0 ]] || fail "absent overlay dir is legitimately optional, got $rc"

    # 4. --apply deletes exactly the unreferenced, complete, older releases.
    : > "$dir/ps.txt"; rm -f "$meta"/*.json "$rt/cctrl-$(id -u)/profile-settings/x.json"
    out="$("${envv[@]}" "$ROOT/cctrl" release prune --keep 2 --apply --json)" || fail "apply failed: $out"
    [[ "$(jq -r '.deleted | sort | join(",")' <<< "$out")" == "$(printf '%s\n' "${names[@]:0:5}" | sort | paste -sd, -)" ]] \
        || fail "apply deleted the wrong set: $(jq -c '.deleted' <<< "$out")"
    for n in "${names[5]}" "${names[6]}"; do [[ -d "$home/releases/$n" ]] || fail "apply removed kept release $n"; done
    for n in "${names[0]}" "${names[4]}"; do [[ ! -e "$home/releases/$n" ]] || fail "apply left $n"; done
    [[ -d "$home/releases/.tmp-999" && -d "$home/releases/abababababa8-20261008T000008Z" && -d "$home/releases/not-a-release" ]] \
        || fail "apply must not touch incomplete/unrecognized dirs"
    [[ -L "$home/releases/cdcdcdcdcdc9-20261009T000009Z" && -f "$dir/outside/precious" ]] || fail "apply must not follow or remove a symlink entry"
    [[ "$(readlink "$home/current")" == "releases/${names[6]}" ]] || fail "current changed"

    # 5. current's target survives even with --keep 0.
    out="$("${envv[@]}" "$ROOT/cctrl" release prune --keep 0 --apply --json)" || fail "keep 0 apply failed"
    [[ -d "$home/releases/${names[6]}" ]] || fail "--keep 0 must still keep current's target"

    # 5b. direct guard checks (symlink, outside path, current target, empty dir, bad name) and an
    #     apply-time failure that must stop with exit 70 and a report, not a traceback.
    local g="$dir/guards"; mkdir -p "$g/releases/abababababab-20261001T000001Z" "$g/releases/cdcdcdcdcdcd-20261001T000002Z" "$g/elsewhere/ededededeaed-20261001T000003Z"
    : > "$g/releases/abababababab-20261001T000001Z/f"; : > "$g/elsewhere/ededededeaed-20261001T000003Z/f"
    ln -s "$g/elsewhere/ededededeaed-20261001T000003Z" "$g/releases/ededededeaed-20261001T000003Z"
    out="$(python3 -I - "$ROOT/lib" "$g" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
import release_prune as r
g = sys.argv[2]; rd = g + "/releases"; real = os.path.realpath(rd)
cur = os.path.realpath(rd + "/abababababab-20261001T000001Z")
res = {
 "ok": r.safe_to_delete(rd, real, "cdcdcdcdcdcd-20261001T000002Z", cur)[0],   # empty dir -> refuse
 "empty": r.safe_to_delete(rd, real, "cdcdcdcdcdcd-20261001T000002Z", None)[0],
 "cur": r.safe_to_delete(rd, real, "abababababab-20261001T000001Z", cur)[0],
 "symlink": r.safe_to_delete(rd, real, "ededededeaed-20261001T000003Z", None)[0],
 "badname": r.safe_to_delete(rd, real, "../elsewhere", None)[0],
 "good": r.safe_to_delete(rd, real, "abababababab-20261001T000001Z", None)[0],
}
print(" ".join("%s=%s" % kv for kv in sorted(res.items())))
PY
)"
    [[ "$out" == "badname=False cur=False empty=False good=True ok=False symlink=False" ]] || fail "safe_to_delete guards wrong: $out"
    mkdir -p "$home/releases/123456789abc-20260101T000001Z"; : > "$home/releases/123456789abc-20260101T000001Z/cctrl"; echo v > "$home/releases/123456789abc-20260101T000001Z/VERSION"
    rc=0; out="$(python3 -I - "$ROOT/lib" "$home" "$binhome/cctrl" "$meta" "$rt/cctrl-$(id -u)/profile-settings" "$stubs" <<'PY' 2>&1
import os, sys
sys.path.insert(0, sys.argv[1]); os.environ["PATH"] = sys.argv[6] + os.pathsep + os.environ["PATH"]
os.environ["FAKE_PS_FILE"] = "/dev/null"
import shutil, release_prune as r
def boom(path, *a, **k): raise PermissionError("denied")
shutil.rmtree = boom
sys.argv = ["x", "--home", sys.argv[2], "--bin", sys.argv[3], "--data-dir", sys.argv[4], "--runtime-settings-dir", sys.argv[5], "--keep", "0", "--apply"]
sys.exit(r.main())
PY
)" || rc=$?
    [[ "$rc" -eq 70 ]] || fail "apply-time delete failure must exit 70, got $rc: $out"
    assert_contains "$out" "FAILED deleting"
    [[ -d "$home/releases/123456789abc-20260101T000001Z" ]] || fail "failed delete should leave the dir (monkeypatched rmtree)"

    # 6. never auto-run from the installer; bad flags refused.
    ! grep -q "release prune" "$ROOT/install/self-install.sh" || fail "self-install.sh must not run release prune"
    rc=0; "${envv[@]}" "$ROOT/cctrl" release prune --keep x >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "bad --keep should exit 64, got $rc"
    echo "ok: release prune is dry-run by default, fails closed, honors references, and deletes only guarded complete releases"
}

test_no_errexit_unsafe_post_increment() {
    # Under bash >= 4.1 with `set -e`, a standalone `((x++))` whose old value
    # is 0 evaluates to 0, returns status 1, and exits the script. bash 3.2
    # (macOS /bin/bash) never tripped on it, so it went unnoticed until a
    # Homebrew bash 5 landed first on PATH and `cctrl --host H @shortcut`
    # started exiting 1 silently. Use `x=$((x + 1))` instead.
    local hits
    hits="$(cd "$ROOT" && grep -nE '\(\( *[A-Za-z_][A-Za-z_0-9]*(\+\+|--) *\)\)' cctrl lib/*.sh hooks/*.sh install/*.sh 2>/dev/null || true)"
    [[ -z "$hits" ]] || fail "errexit-unsafe ((x++))/((x--)) (use x=\$((x + 1))):
$hits"
    echo "ok: no errexit-unsafe ((x++)) post-increments in shipped bash"
}

test_live_store_guard_diagnostics_and_churn() {
    # plan 090: the live-store guard names what changed, tolerates live-fleet
    # registry churn it can't have caused, and still catches the test's own
    # writes -- including through a symlinked root, as in the install gate.
    local root="$TMPDIR/live-guard-fixture" link="$TMPDIR/live-guard-link" before after out rc
    mkdir -p "$root/sessions" "$root/snapshots"
    printf '{"k":1}\n' > "$root/config.json"
    printf '{"purpose":"live"}\n' > "$root/sessions/TMUX--ms--other.json"
    ln -s "$root" "$link"

    before="$(live_tree_manifest "$link")"
    assert_contains "$before" "link:$root"
    assert_contains "$before" "$link/sessions/TMUX--ms--other.json" # walked through the link

    # Live-fleet churn only: another session's record, the needs-me poll, the
    # snapshot timer. Tolerated, and reported as such.
    printf '{"purpose":"live","heartbeat":2}\n' > "$root/sessions/TMUX--ms--other.json"
    printf 'task-abc.json\n' > "$root/sessions/.session-index-abc.ref"
    printf '{}\n' > "$root/needs-me-snapshot.json"
    printf '{}\n' > "$root/snapshots/latest.json"
    mkdir -p "$root/sessions/.task-registry-locks"
    printf '1 2 tok\n' > "$root/sessions/.task-registry-locks/k.lock"
    printf '{}\n' > "$root/sessions/.task-event.x1"
    after="$(live_tree_manifest "$link")"
    out="$(live_store_changes "$before" "$after" TMUX--owned 2>&1)" || fail "guard flagged pure live-fleet churn: $out"
    assert_contains "$out" "ignored 5 live-fleet registry change(s)"

    # A record named after the test's own session is caught.
    before="$after"
    printf '{"purpose":"x"}\n' > "$root/sessions/TMUX--owned.json"
    after="$(live_tree_manifest "$link")"
    rc=0; out="$(live_store_changes "$before" "$after" TMUX--owned)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "guard missed a write to the test's own session record"
    assert_contains "$out" "added: $link/sessions/TMUX--owned.json"

    # A record carrying this run's TMPDIR is caught whatever its name.
    before="$after"
    printf '{"dir":"%s/project"}\n' "$TMPDIR" > "$root/sessions/TMUX--leaked.json"
    after="$(live_tree_manifest "$link")"
    rc=0; out="$(live_store_changes "$before" "$after")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "guard missed a registry record that references the test TMPDIR"
    assert_contains "$out" "added: $link/sessions/TMUX--leaked.json"

    # Deleting a live registry record is never churn (a leaked close/prune).
    before="$after"
    rm -f -- "$root/sessions/TMUX--ms--other.json"
    after="$(live_tree_manifest "$link")"
    rc=0; out="$(live_store_changes "$before" "$after")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "guard tolerated a removed live registry record"
    assert_contains "$out" "removed: $link/sessions/TMUX--ms--other.json"

    # Anything outside data/sessions/ is never churn; the report says how it changed.
    before="$after"
    printf '{"k":2}\n' > "$root/config.json"
    after="$(live_tree_manifest "$link")"
    rc=0; out="$(live_store_changes "$before" "$after")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "guard missed a modified config.json"
    assert_contains "$out" "modified: $link/config.json"

    rc=0; out="$( (assert_live_store_unchanged "$before" "$after" "fixture changed the store") 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "assert_live_store_unchanged passed a real change"
    assert_contains "$out" "FAIL: fixture changed the store; changed paths:"
    assert_contains "$out" "modified: $link/config.json"
    echo "ok: live-store guard lists changed paths, tolerates registry churn, catches own writes"
}

test_no_ansi_c_unicode_escapes() {
    # plan 110 follow-up: bash 3.2 (/bin/bash on macOS) does not support \u / \U
    # inside $'...', so a fixture written that way silently loses its glyphs.
    # Use the literal UTF-8 character instead. Pattern is built in pieces so
    # this file does not match itself.
    local bs=$'\\' pat hits
    pat="[$]'[^']*${bs}${bs}[uU][0-9a-fA-F]"
    if ! _root_is_git_checkout; then
        echo "SKIP: not a git checkout (install gate archive tree); the lint reads tracked files"
        return 0
    fi
    hits="$(cd "$ROOT" 2>/dev/null && git ls-files tests cctrl lib install hooks 2>/dev/null \
        | grep -v '\.py$' | while IFS= read -r f; do
            [[ -f "$f" ]] && grep -nE -- "$pat" "$f" | sed "s|^|$f:|" || true
        done)" || true
    [[ -z "$hits" ]] || fail "bash 3.2-unsafe ANSI-C unicode escape(s) (use the literal character):
$hits"
    echo "ok: no ANSI-C unicode escapes in tracked shell files"
}

test_tmux_exact_target_lint() {
    # plan 080 (reworked after an Opus eng review found the first pass wrong):
    # tmux's `-t NAME` falls back to prefix matching when no session named
    # exactly NAME exists, so `tmux kill-session -t TMUX--ms--cctrl` can
    # silently kill a still-live `TMUX--ms--cctrl--2`. Every `tmux ... -t
    # "$NAME"` call must use tmux's real exact-match syntax instead — and
    # that syntax differs by subcommand (verified directly against tmux
    # 3.7c, not guessed):
    #   - has-session / kill-session / attach-session (session-scoped): the
    #     bare exact form `-t "=$NAME"` (no trailing ":") is correct.
    #   - every other subcommand (capture-pane, send-keys, paste-buffer,
    #     set-option, show-option, display-message, display, list-panes,
    #     and any other pane/window-target subcommand) additionally
    #     REQUIRES the trailing ":" — `-t "=$NAME:"` — without it the
    #     target fails outright or silently resolves to nothing. A prior
    #     version of this check only verified an "=" was present anywhere,
    #     which let a broken all-bare-no-colon implementation pass its own
    #     tests; it now checks the exact form per subcommand.
    # A handful of sites legitimately target an already-exact value (a
    # literal tmux "$N" session id, or a pane id) rather than a
    # session-name string; those are marked inline with
    # `# tmux-target:exact-id` so this check can tell a real exception from
    # a reintroduced bug.
    local out script="$TMPDIR/tmux_exact_target_lint.py"
    cat > "$script" <<'PY'
import glob, os, re, sys

root = sys.argv[1]
files = [os.path.join(root, "cctrl")] + sorted(glob.glob(os.path.join(root, "lib", "*.sh")))

# A tmux invocation clause: "tmux" (or the timeout-wrapped helper) optionally
# followed by "-u", then the subcommand word, then a run of characters that
# doesn't cross a pipe/backgrounding boundary, up to a quoted -t target.
# Capturing the subcommand alongside the target (rather than just scanning
# for any "-t \"...\"" on the line) means a -t belonging to an unrelated
# command earlier on the same line — e.g. `ssh -t "$x" "... tmux ... -t
# \"$y\""` — is never mistaken for a tmux target, and vice versa. Brace
# expansion (${sessions[0]}) is matched, not just a bare $NAME.
CLAUSE_RE = re.compile(
    r'(?:\btmux\b|_tmux_run_with_timeout)\s+(?:-u\s+)?(?P<cmd>[a-z][a-z-]*)\b'
    r'[^|&\n]*?-t\s+"(?P<tgt>[^"]*)"'
)

SESSION_SCOPED = {"has-session", "kill-session", "attach-session"}

errors = []

for path in files:
    if not os.path.isfile(path):
        continue
    with open(path) as f:
        lines = f.readlines()
    for lineno, line in enumerate(lines, 1):
        if "# tmux-target:exact-id" in line:
            continue
        for m in CLAUSE_RE.finditer(line):
            cmd = m.group("cmd")
            tgt = m.group("tgt")
            is_exact = tgt.startswith("=")
            body = tgt[1:] if is_exact else tgt
            # Only variable-shaped targets ($NAME or ${NAME[...]}) are in
            # scope; a literal constant string is not what this check is for.
            if not body.startswith("$"):
                continue
            if not is_exact:
                errors.append(
                    f'{path}:{lineno}: bare (prefix-matchable) tmux {cmd} -t "{tgt}" — '
                    f'use -t "={tgt}" (session-scoped: has-session/kill-session/'
                    f'attach-session) or -t "={tgt}:" (every other subcommand), or mark '
                    f"a genuinely pre-exact id/pane target with '# tmux-target:exact-id'"
                )
                continue
            if cmd in SESSION_SCOPED:
                continue  # bare "=NAME" (no trailing ":") is correct here
            if ":" not in body:
                errors.append(
                    f'{path}:{lineno}: tmux {cmd} -t "{tgt}" is missing the trailing ":" '
                    f'required for this pane/window-target subcommand — use -t "{tgt}:" '
                    f"(or mark a genuinely pre-exact target with '# tmux-target:exact-id')"
                )

if errors:
    print("\n".join(errors))
    sys.exit(1)
PY
    out="$(python3 "$script" "$ROOT")" || true
    if [[ -n "$out" ]]; then
        fail "tmux -t target(s) using the wrong exact-match form (plan 080 review):
$out"
    fi
    echo "ok: every tmux -t target in cctrl and lib/*.sh uses the exact-match form its subcommand requires"
}

# install/cctrl-launcher.sh is the tiny tracked file that becomes
# ~/.local/bin/cctrl (see docs/plans/079). These tests exercise it directly
# via `bash install/cctrl-launcher.sh`, pointing CCTRL_HOME at a scratch
# directory -- never the real ~/.local/lib/cctrl.

test_cctrl_launcher_hooks_run_fails_open_on_broken_release() {
    local home="$TMPDIR/launcher-broken" out rc=0
    mkdir -p "$home/current"
    # A bad shebang (bad interpreter, exit 127) rather than a bash syntax
    # error (bash itself exits 2 on those, which would collide with the
    # deliberate exit-2 passthrough added by docs/plans/083 and make this
    # "broken/unrunnable release" case indistinguishable from a real block).
    cat > "$home/current/cctrl" <<'SH'
#!/nonexistent/interpreter-xyz
echo hi
SH
    chmod +x "$home/current/cctrl"

    out="$(CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run pre-tool-use 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "expected launcher to fail open (exit 0) on a broken release, got $rc: $out"
    assert_contains "$out" "failing open"
}

test_cctrl_launcher_hooks_run_passes_deliberate_exit_through() {
    local home="$TMPDIR/launcher-exit1" rc=0
    mkdir -p "$home/current"
    cat > "$home/current/cctrl" <<'SH'
#!/usr/bin/env bash
exit 1
SH
    chmod +x "$home/current/cctrl"

    CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run pre-tool-use >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 1 ]] || fail "expected a deliberate exit 1 to pass through unchanged, got $rc"
}

test_cctrl_launcher_hooks_run_fails_open_on_unexpected_exit() {
    local home="$TMPDIR/launcher-exit137" out rc=0
    mkdir -p "$home/current"
    cat > "$home/current/cctrl" <<'SH'
#!/usr/bin/env bash
exit 137
SH
    chmod +x "$home/current/cctrl"

    out="$(CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run pre-tool-use 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "expected an unexpected exit code to fail open (exit 0), got $rc: $out"
    assert_contains "$out" "failing open"
}

test_cctrl_launcher_non_hooks_run_commands_fail_loudly() {
    local home="$TMPDIR/launcher-passthrough" out rc=0
    mkdir -p "$home/current"
    cat > "$home/current/cctrl" <<'SH'
#!/usr/bin/env bash
echo "real cctrl invoked with: $*"
exit 3
SH
    chmod +x "$home/current/cctrl"

    out="$(CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" session ls 2>&1)" || rc=$?
    [[ $rc -eq 3 ]] || fail "expected non-'hooks run' commands to fail loudly with the real exit code, got $rc: $out"
    assert_contains "$out" "real cctrl invoked with: session ls"
}

test_cctrl_launcher_hooks_run_fails_open_when_release_missing() {
    local home="$TMPDIR/launcher-missing" out rc=0
    mkdir -p "$home"

    out="$(CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run stop 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "expected a missing release to fail open (exit 0), got $rc: $out"
    assert_contains "$out" "failing open"
}

# docs/plans/083: the launcher must pass a deliberate exit 2 (Claude Code's
# real "block" code) through unchanged, never downgrading it to "allow".
test_cctrl_launcher_hooks_run_passes_exit_2_through() {
    local home="$TMPDIR/launcher-exit2" rc=0
    mkdir -p "$home/current"
    cat > "$home/current/cctrl" <<'SH'
#!/usr/bin/env bash
exit 2
SH
    chmod +x "$home/current/cctrl"

    CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run pre-tool-use >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 2 ]] || fail "expected a deliberate exit 2 to pass through unchanged, got $rc"
}

# docs/plans/083: every other unexpected code (not 0/1/2) must still fail
# open -- adding 2 to the passthrough set must not widen it further.
test_cctrl_launcher_hooks_run_fails_open_on_exit_42() {
    local home="$TMPDIR/launcher-exit42" out rc=0
    mkdir -p "$home/current"
    cat > "$home/current/cctrl" <<'SH'
#!/usr/bin/env bash
exit 42
SH
    chmod +x "$home/current/cctrl"

    out="$(CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run pre-tool-use 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "expected exit 42 (not in 0/1/2) to fail open (exit 0), got $rc: $out"
    assert_contains "$out" "failing open"
}

# docs/plans/079's "Hook exit-code convention" note and docs/plans/088: if a
# release's target hook script is missing, `_hooks_run pre-tool-use`'s `exec
# python3 "$SCRIPT_DIR/hooks/pre-tool-use.py"` itself exits 2 (python3's
# own file-not-found code) with no marker distinguishing it from a
# deliberate block. Pins the real mechanism, not just the launcher's generic
# exit-2 passthrough (already covered by
# test_cctrl_launcher_hooks_run_passes_exit_2_through with a fabricated stub).
test_cctrl_hooks_run_exits_2_when_target_hook_script_missing() {
    local home="$TMPDIR/hooks-missing-script" out rc=0
    mkdir -p "$home/current"
    cp "$ROOT/cctrl" "$home/current/cctrl"
    chmod +x "$home/current/cctrl"
    # Deliberately no hooks/ dir under $home/current/.

    out="$("$home/current/cctrl" hooks run pre-tool-use 2>&1)" || rc=$?
    [[ $rc -eq 2 ]] || fail "expected a missing target hook script to make cctrl exit 2 (python3's own file-not-found code), got $rc: $out"
    assert_contains "$out" "pre-tool-use.py"

    rc=0
    CCTRL_HOME="$home" bash "$ROOT/install/cctrl-launcher.sh" hooks run pre-tool-use >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 2 ]] || fail "expected the launcher to pass the missing-script exit 2 through unchanged (indistinguishable from a deliberate block), got $rc"
}

# install/self-install.sh's atomic `current` swap: on macOS/BSD, a plain
# `mv -f x current` follows `current` (a symlink to a directory) instead of
# replacing it, silently leaving `current` on the old release. This
# regression-tests the exact swap sequence self-install.sh uses.
test_cctrl_current_swap_is_atomic_on_bsd_mv() {
    local home="$TMPDIR/swap-home"
    mkdir -p "$home/releases/rel-a" "$home/releases/rel-b"

    # shellcheck disable=SC2034 # declared, never read (swap is the function below); hidden before the split by other uses
    local swap
    swap() {
        local target="$1"
        rm -f "$home/current.next"
        ln -s "releases/$target" "$home/current.next"
        mv -fh "$home/current.next" "$home/current"
    }

    swap rel-a
    [[ "$(readlink "$home/current")" == "releases/rel-a" ]] \
        || fail "first swap: expected current -> releases/rel-a, got $(readlink "$home/current")"

    swap rel-b
    [[ "$(readlink "$home/current")" == "releases/rel-b" ]] \
        || fail "second swap: expected current -> releases/rel-b, got $(readlink "$home/current")"
    [[ ! -e "$home/releases/rel-a/current.next" ]] \
        || fail "swap regressed to the BSD mv bug: current.next ended up inside the old release"
}

# install/self-install.sh refuses to build a release from a dirty tree
# (uncommitted changes to tracked files) using `git status --porcelain
# --untracked-files=no`. This exercises that exact check against a real
# git fixture rather than the full self-install.sh (which also runs the
# entire suite internally and would make this test recursive).
test_git_dirty_check_matches_self_install_semantics() {
    local repo="$TMPDIR/dirty-check-repo"
    mkdir -p "$repo"
    (cd "$repo" && git init -q && git config user.email t@t.co && git config user.name t \
        && echo hi > f.txt && git add f.txt && git commit -q -m init)

    [[ -z "$(cd "$repo" && git status --porcelain --untracked-files=no)" ]] \
        || fail "expected a freshly committed repo to report clean"

    (cd "$repo" && echo changed > f.txt)
    [[ -n "$(cd "$repo" && git status --porcelain --untracked-files=no)" ]] \
        || fail "expected a modified tracked file to be detected as dirty"
    (cd "$repo" && git checkout -q -- f.txt)

    (cd "$repo" && echo untracked > new.txt)
    [[ -z "$(cd "$repo" && git status --porcelain --untracked-files=no)" ]] \
        || fail "expected an untracked file alone not to count as dirty (data/costs/profiles/.active-profile are gitignored and must not block install)"
}

test_launch_args() {
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_agent "$TMPDIR/claude" claude

    local out rc
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent codex --model gpt-5.5 --sandbox workspace-write --ask-for-approval on-request -m "fix bug")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--model"
    assert_contains "$out" "ARG[1]=gpt-5.5"
    assert_contains "$out" "ARG[2]=--sandbox"
    assert_contains "$out" "ARG[3]=workspace-write"
    assert_contains "$out" "ARG[4]=--ask-for-approval"
    assert_contains "$out" "ARG[5]=on-request"
    assert_contains "$out" "ARG[6]=fix bug"

    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent codex --resume -m "continue bug")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=resume"
    assert_contains "$out" "ARG[1]=--yolo"
    assert_contains "$out" "ARG[2]=--last"
    assert_contains "$out" "ARG[3]=continue bug"

    # --profile none: this test isn't exercising profile resolution, and
    # invoking "$ROOT/cctrl" directly without an explicit --profile falls
    # through to whatever legacy/default profile this machine happens to
    # have (see the phase-4 handoff hazard note) -- which, as of phase 5,
    # would add a --settings flag and shift every ARG index below.
    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent claude --profile none --model sonnet --yolo --no-bridge -m "fix bug")"
    assert_contains "$out" "CMD=claude"
    assert_contains "$out" "ARG[0]=--permission-mode"
    assert_contains "$out" "ARG[1]=bypassPermissions"
    assert_contains "$out" "ARG[2]=--model"
    assert_contains "$out" "ARG[3]=sonnet"
    assert_contains "$out" "ARG[4]=--chrome"
    assert_contains "$out" "ARG[5]=fix bug"

    out="$(PATH="$TMPDIR:$PATH" CCTRL_AGENT=codex "$ROOT/cctrl" start --foreground -m "default agent")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--yolo"
    assert_contains "$out" "ARG[1]=default agent"

    out="$(PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent codex --remote unix:// -m "remote prompt")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--yolo"
    assert_contains "$out" "ARG[1]=--remote"
    assert_contains "$out" "ARG[2]=unix://"
    assert_contains "$out" "ARG[3]=remote prompt"

    local codex_home="$TMPDIR/codex-remote-home"
    mkdir -p "$codex_home/app-server-daemon"
    printf '{"remoteControlEnabled":true}\n' > "$codex_home/app-server-daemon/settings.json"
    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$codex_home" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--project "$ROOT/cctrl" start --foreground --agent codex -m "tmux default")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--yolo"
    assert_contains "$out" "ARG[1]=--cd"
    assert_contains "$out" "ARG[3]=-c"
    assert_contains "$out" "mcp_servers.cctrl_runtime.command"
    assert_contains "$out" "ARG[7]=tmux default"
    assert_not_contains "$out" "--remote"

    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$codex_home" CCTRL_CODEX_REMOTE_DEFAULT=unix:// CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--project "$ROOT/cctrl" start --foreground --agent codex -m "remote default")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--yolo"
    assert_contains "$out" "ARG[1]=--remote"
    assert_contains "$out" "ARG[2]=unix://"
    assert_contains "$out" "ARG[3]=--cd"
    assert_contains "$out" "mcp_servers.cctrl_runtime.args"
    assert_contains "$out" "ARG[9]=remote default"

    out="$(PATH="$TMPDIR:$PATH" CODEX_HOME="$codex_home" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--project "$ROOT/cctrl" start --foreground --agent codex --no-bridge -m "remote suppressed")"
    assert_contains "$out" "CMD=codex"
    assert_contains "$out" "ARG[0]=--yolo"
    assert_contains "$out" "ARG[1]=--cd"
    assert_contains "$out" "mcp_servers.cctrl_runtime.command"
    assert_contains "$out" "ARG[7]=remote suppressed"
    assert_not_contains "$out" "--remote"
}

test_launch_env_scrub_claude() {
    # plan 071 phase 4: every launch scrubs inherited CLAUDE_*/ANTHROPIC_*/
    # CLAUDECODE env before applying the resolved profile's overlay, so a
    # profile's own values always win and an unprofiled launch never
    # silently inherits a leaked provider var. CLAUDE_CONFIG_DIR is kept by
    # default (already exported globally by this harness, D7); AWS_PROFILE
    # is never touched (wrong prefix).
    make_fake_agent "$TMPDIR/claude" claude
    local profiles="$TMPDIR/launch-scrub-profiles"
    mkdir -p "$profiles"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1","ANTHROPIC_MODEL":"bedrock-model"}}}}\n' \
        > "$profiles/work.json"
    local names="CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_ENTRYPOINT CLAUDE_EFFORT CLAUDE_CODE_DISABLE_TERMINAL_TITLE CLAUDECODE CLAUDE_CONFIG_DIR AWS_PROFILE CCTRL_SESSION_PROFILE CCTRL_SESSION_PROFILE_SOURCE CCTRL_SESSION_AUTH_BACKEND"

    # No profile: a leaked provider var from the caller's shell must not survive.
    local out
    out="$(CLAUDE_CODE_USE_BEDROCK=1 CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_EFFORT=high \
        CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1 CLAUDECODE=1 AWS_PROFILE=keepme \
        FAKE_AGENT_ENV_NAMES="$names" PATH="$TMPDIR:$PATH" \
        "$ROOT/cctrl" start --foreground --agent claude --profile none -m scrub)"
    assert_contains "$out" "ENV_CLAUDE_CODE_USE_BEDROCK=<unset>"
    assert_contains "$out" "ENV_CLAUDE_CODE_ENTRYPOINT=<unset>"
    assert_contains "$out" "ENV_CLAUDE_EFFORT=<unset>"
    assert_contains "$out" "ENV_CLAUDE_CODE_DISABLE_TERMINAL_TITLE=<unset>"
    assert_contains "$out" "ENV_CLAUDECODE=<unset>"
    assert_contains "$out" "ENV_AWS_PROFILE=keepme"
    assert_contains "$out" "ENV_CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE=none"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE_SOURCE=explicit"
    assert_contains "$out" "ENV_CCTRL_SESSION_AUTH_BACKEND=subscription"

    # --profile work: the scrub runs first, then the profile overlay -- its
    # own CLAUDE_CODE_USE_BEDROCK must survive (ordering guard).
    out="$(CLAUDE_CODE_USE_BEDROCK=0 FAKE_AGENT_ENV_NAMES="$names" PATH="$TMPDIR:$PATH" \
        CCTRL_PROFILES_DIR="$profiles" \
        "$ROOT/cctrl" start --foreground --agent claude --profile work -m scrub)"
    assert_contains "$out" "ENV_CLAUDE_CODE_USE_BEDROCK=1"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE=work"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE_SOURCE=explicit"
    assert_contains "$out" "ENV_CCTRL_SESSION_AUTH_BACKEND=bedrock"

    # CCTRL_KEEP_HOST_ENV=1 skips the scrub entirely.
    out="$(CLAUDE_CODE_USE_BEDROCK=1 CCTRL_KEEP_HOST_ENV=1 FAKE_AGENT_ENV_NAMES="$names" \
        PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent claude --profile none -m scrub)"
    assert_contains "$out" "ENV_CLAUDE_CODE_USE_BEDROCK=1"

    # A config launchEnvKeep entry is kept even without CCTRL_KEEP_HOST_ENV.
    local rootcopy="$TMPDIR/cctrl-launch-scrub-keep-copy"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"launchEnvKeep":["ANTHROPIC_LOG"]}\n' > "$rootcopy/data/config.json"
    out="$(ANTHROPIC_LOG=debug CCTRL_USER_CONFIG="" CCTRL_CONFIG_LOCAL="$rootcopy/data/config.local.json" \
        FAKE_AGENT_ENV_NAMES="ANTHROPIC_LOG" PATH="$TMPDIR:$PATH" \
        "$rootcopy/cctrl" start --foreground --agent claude --profile none -m scrub)"
    assert_contains "$out" "ENV_ANTHROPIC_LOG=debug"
}

test_launch_env_scrub_codex() {
    # Same scrub applies to codex (D2); the CLAUDE_*/ANTHROPIC_* prefixes
    # don't overlap CODEX_*, so CODEX_HOME is untouched.
    make_fake_agent "$TMPDIR/codex" codex
    local out
    out="$(ANTHROPIC_API_KEY=sk-leaked CODEX_HOME="$TMPDIR/codex-home" \
        FAKE_AGENT_ENV_NAMES="ANTHROPIC_API_KEY CODEX_HOME CCTRL_SESSION_AUTH_BACKEND" \
        PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent codex --profile none -m scrub)"
    assert_contains "$out" "ENV_ANTHROPIC_API_KEY=<unset>"
    assert_contains "$out" "ENV_CODEX_HOME=$TMPDIR/codex-home"
    assert_contains "$out" "ENV_CCTRL_SESSION_AUTH_BACKEND=codex"
}

test_launch_env_scrub_source_label_not_inherited() {
    # R1: labels are always freshly derived at launch, never read back from
    # an already-exported CCTRL_SESSION_PROFILE_SOURCE -- so a later launch
    # inside an already-labelled session (e.g. a nested foreground run) can't
    # inherit a stale source from a previous one in the same process/env.
    make_fake_agent "$TMPDIR/claude" claude
    local profiles="$TMPDIR/launch-scrub-nested-profiles"
    mkdir -p "$profiles"
    printf '{}\n' > "$profiles/work.json"
    local out
    out="$(CCTRL_SESSION_PROFILE_SOURCE=default CCTRL_PROFILES_DIR="$profiles" \
        FAKE_AGENT_ENV_NAMES="CCTRL_SESSION_PROFILE_SOURCE" PATH="$TMPDIR:$PATH" \
        "$ROOT/cctrl" start --foreground --agent claude --profile work -m nested)"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE_SOURCE=explicit"
}

test_launch_env_scrub_dir_adopted_profile_source_handoff() {
    # R1: a detached dir launch that adopts a matching shortcut's profile
    # forwards it to its child as an explicit --profile flag, plus a
    # one-shot CCTRL_LAUNCH_PROFILE_SOURCE=shortcut so the child's label
    # reads source=shortcut, not source=explicit.
    make_fake_tmux "$TMPDIR/tmux"
    local rootcopy="$TMPDIR/cctrl-dir-adopt-copy"
    local project="$TMPDIR/dir-adopt-project"
    local log="$TMPDIR/dir-adopt-tmux.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"adopted":{"dir":"%s","profile":"work","agent":"codex"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    printf '{}\n' > "$rootcopy/profiles/work.json"
    # Dir-adoption only adopts the matched shortcut's .profile, not its
    # .agent (that part of the shortcut's "agent" field above is unused
    # here) -- supply an agent some other way so resolution doesn't prompt.
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" "$rootcopy/cctrl" start -d "$project" >/dev/null
    assert_contains "$(cat "$log")" "CCTRL_LAUNCH_PROFILE_SOURCE=shortcut"
    assert_contains "$(cat "$log")" "--profile work"
}

test_shortcut_profile_none_is_explicit_no_overlay() {
    # fm-cctrl design decision (2026-10-02): a shortcut's own `.profile:
    # "none"` is an explicit no-overlay, matching `--profile none` -- not an
    # unknown-profile failure.
    make_fake_agent "$TMPDIR/claude" claude
    local rootcopy="$TMPDIR/cctrl-shortcut-none-copy"
    local project="$TMPDIR/shortcut-none-project"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"noprof":{"dir":"%s","profile":"none","agent":"claude"}}\n' "$project" > "$rootcopy/data/shortcuts.json"

    local out
    out="$(FAKE_AGENT_ENV_NAMES="CCTRL_SESSION_PROFILE CCTRL_SESSION_PROFILE_SOURCE" \
        PATH="$TMPDIR:$PATH" "$rootcopy/cctrl" @noprof --foreground)"
    assert_contains "$out" "CMD=claude"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE=none"
    assert_contains "$out" "ENV_CCTRL_SESSION_PROFILE_SOURCE=shortcut"
}

test_detached_launch_writes_profile_identity_fields() {
    # Plan 071 phase 6: profile becomes part of a detached launch's identity.
    # Metadata carries profile/profile_source/auth_backend/requested_model/
    # claude_config_dir/profile_file, and the tmux display options mirror
    # profile/auth_backend -- for the plain default-profile path (no explicit
    # --profile, no shortcut), the gap phase 6 closes (previously only a
    # dir-adopted shortcut profile got this forwarding).
    mkdir -p "$TMPDIR/p6bin"
    make_fake_tmux "$TMPDIR/p6bin/tmux"
    local rootcopy="$TMPDIR/cctrl-p6-copy"
    local project="$TMPDIR/p6-project"
    local log="$TMPDIR/p6-tmux.log"
    local p6meta="$TMPDIR/p6-metadata"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project" "$p6meta"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"model":"sonnet-x","env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}\n' > "$rootcopy/profiles/work.json"
    printf '{"defaultProfile":"work","defaultAgent":"claude"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    CLAUDE_CONFIG_DIR="$TMPDIR/p6-fake-claude-config" CCTRL_SESSION_METADATA_DIR="$p6meta" \
        PATH="$TMPDIR/p6bin:$PATH" TMUX_LOG="$log" "$rootcopy/cctrl" start -d "$project" >/dev/null

    local record_file
    record_file="$(ls "$p6meta"/*.json 2>/dev/null | head -1)"
    [[ -n "$record_file" ]] || fail "expected a metadata record to be written"
    local record
    record="$(cat "$record_file")"
    assert_contains "$record" '"provider": "claude"'
    assert_contains "$record" '"profile": "work"'
    assert_contains "$record" '"profile_source": "default"'
    assert_contains "$record" '"auth_backend": "bedrock"'
    assert_contains "$record" '"requested_model": "sonnet-x"'
    assert_contains "$record" '"claude_config_dir": "'"$TMPDIR"'/p6-fake-claude-config"'
    # _profile_find resolves SCRIPT_DIR through `cd && pwd` (physical path),
    # so on macOS this canonicalizes /tmp to /private/tmp -- match the
    # meaningful suffix rather than the exact (possibly non-canonical) prefix.
    assert_contains "$record" 'cctrl-p6-copy/profiles/work.json"'

    local tmuxlog
    tmuxlog="$(cat "$log")"
    assert_contains "$tmuxlog" "@cctrl_profile work"
    assert_contains "$tmuxlog" "@cctrl_auth_backend bedrock"
    echo "ok: detached launch writes profile identity metadata + tmux options"
}

test_profile_settings_file_written_scoped_and_not_in_argv() {
    # plan 071 phase 5 (D5/D8): a resolved profile gets a per-session
    # --settings overlay file (0600, dir 0700) in addition to the phase-4
    # process-env overlay. The secret value must land only in that file,
    # never inline in argv (ps-visible), and every unused provider key is
    # neutralised to "" so it can't fall through to a contaminated global
    # settings.json.
    make_fake_agent "$TMPDIR/claude" claude
    local profiles="$TMPDIR/settings-write-profiles" runtime="$TMPDIR/settings-write-runtime"
    mkdir -p "$profiles"
    printf '{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1","ANTHROPIC_AUTH_TOKEN":"sekrit-token-value"}}}}\n' \
        > "$profiles/work.json"

    local out
    out="$(CCTRL_PROFILES_DIR="$profiles" CCTRL_RUNTIME_DIR="$runtime" PATH="$TMPDIR:$PATH" \
        "$ROOT/cctrl" start --foreground --agent claude --profile work -m scrub)"

    assert_not_contains "$out" "sekrit-token-value"

    local dir="$runtime/cctrl-$(id -u)/profile-settings"
    [[ -d "$dir" ]] || fail "profile-settings dir was not created"
    local mode
    mode="$(stat -f '%Lp' "$dir" 2>/dev/null || stat -c '%a' "$dir")"
    [[ "$mode" == "700" ]] || fail "profile-settings dir should be 0700, got $mode"

    local settings_path
    settings_path="$(printf '%s\n' "$out" \
        | awk -F= '/^ARG\[[0-9]+\]=--settings$/{getline; sub(/^ARG\[[0-9]+\]=/, ""); print; exit}')"
    [[ -n "$settings_path" ]] || fail "no --settings path found in argv: $out"
    [[ -f "$settings_path" ]] || fail "--settings path does not exist: $settings_path"

    mode="$(stat -f '%Lp' "$settings_path" 2>/dev/null || stat -c '%a' "$settings_path")"
    [[ "$mode" == "600" ]] || fail "settings file should be 0600, got $mode"

    jq -e '.env.CLAUDE_CODE_USE_BEDROCK == "1"' "$settings_path" >/dev/null \
        || fail "settings file missing the profile's own set key"
    jq -e '.env.ANTHROPIC_AUTH_TOKEN == "sekrit-token-value"' "$settings_path" >/dev/null \
        || fail "settings file missing the profile's secret value"
    jq -e '.env.CLAUDE_CODE_USE_VERTEX == ""' "$settings_path" >/dev/null \
        || fail "settings file should neutralise an unused provider key to \"\""
}

test_profile_settings_none_profile_no_file() {
    # Profile "none" relies solely on the phase-4 scrub -- no --settings
    # file or flag.
    make_fake_agent "$TMPDIR/claude" claude
    local runtime="$TMPDIR/settings-none-runtime"
    local out
    out="$(CCTRL_RUNTIME_DIR="$runtime" FAKE_AGENT_ENV_NAMES="CCTRL_PROFILE_SETTINGS_FILE" \
        PATH="$TMPDIR:$PATH" "$ROOT/cctrl" start --foreground --agent claude --profile none -m scrub)"
    assert_contains "$out" "ENV_CCTRL_PROFILE_SETTINGS_FILE=<unset>"
    assert_not_contains "$out" "--settings"
}
