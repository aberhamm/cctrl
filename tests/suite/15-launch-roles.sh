# shellcheck shell=bash

test_start_defaults_to_tmux() {
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/default-project"
    local log="$TMPDIR/default-tmux.log"
    mkdir -p "$project"

    : > "$log"
    local out
    out="$(cd "$project" && PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start --agent codex -m "default tmux")"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--default-project"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--default-project"
    assert_contains "$(cat "$log")" "start --foreground --name TMUX--default-project"
    assert_contains "$(cat "$log")" "--agent\\ codex"
    assert_contains "$(cat "$log")" "-m default\\ tmux"

    local input_dir="$TMPDIR/agent-input-dir"
    mkdir -p "$input_dir"
    : > "$log"
    out="$(cd "$project" && PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 "$ROOT/cctrl" start --agent codex --some-agent-flag "$input_dir")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--default-project"
    assert_contains "$(cat "$log")" "SHELL_CMD=cd $project &&"
    assert_contains "$(cat "$log")" "--some-agent-flag $input_dir"
    assert_not_contains "$(cat "$log")" "new-session -d -s TMUX--agent-input-dir"
}

test_start_peer_env_and_metadata() {
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_agent "$TMPDIR/codex" codex
    make_fake_ps "$TMPDIR/ps"
    local data="$TMPDIR/start-peer-data"
    local project="$TMPDIR/start-peer-project"
    local log="$TMPDIR/start-peer-tmux.log"
    mkdir -p "$project" "$TMPDIR/comet"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent codex >/dev/null

    local out rc
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --foreground --agent codex --peer comet -m "peer launch")"
    assert_contains "$out" "ENV_CCTRL_PEER=comet"

    local profile_root="$TMPDIR/cctrl-profile-peer-copy"
    local profile_data="$TMPDIR/profile-peer-data"
    local profile_meta="$TMPDIR/profile-peer-meta"
    mkdir -p "$profile_root/profiles" "$profile_root/data" "$profile_data" "$profile_meta"
    cp "$ROOT/cctrl" "$profile_root/cctrl"
    chmod +x "$profile_root/cctrl"
    printf '{"comet":{"name":"comet","aliases":["c"],"agent":"codex"}}\n' > "$profile_data/peers.json"
    cat > "$profile_root/profiles/team.json" <<JSON
{"agents":{"codex":{"env":{"CCTRL_PEER":"wrong","CCTRL_DATA_DIR":"$profile_data"}}}}
JSON
    cat > "$profile_root/profiles/team-live.json" <<JSON
{"agents":{"codex":{"env":{"CCTRL_DATA_DIR":"$profile_data","CCTRL_SESSION_METADATA_DIR":"$profile_meta"}}}}
JSON
    out="$(PATH="$TMPDIR:$PATH" "$profile_root/cctrl" start --foreground --agent codex --profile team --peer c -m "profile peer")"
    assert_contains "$out" "ENV_CCTRL_PEER=comet"
    assert_not_contains "$out" "ENV_CCTRL_PEER=wrong"
    cat > "$profile_meta/TMUX--profile-live.json" <<'JSON'
{"purpose":"profile live peer","created_at":"2026-06-11T10:00:00Z","peer":"comet","cctrl_managed":true}
JSON
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_SESSIONS="TMUX--profile-live" "$profile_root/cctrl" start --foreground --agent codex --profile team-live --peer c -m "profile live duplicate" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected foreground profile metadata --peer duplicate to fail"
    assert_contains "$out" "already has a live tmux session"

    local profile_project="$TMPDIR/profile-detached-project"
    local profile_log="$TMPDIR/profile-detached-tmux.log"
    mkdir -p "$profile_project"
    : > "$profile_log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$profile_log" CCTRL_EMIT_SESSION=1 "$profile_root/cctrl" start -d --profile team --peer c --agent codex "$profile_project")"
    assert_contains "$out" "detached session started"
    assert_contains "$(cat "$profile_log")" "--profile\\ team"
    assert_contains "$(cat "$profile_log")" "--peer\\ comet"
    assert_contains "$(cat "$profile_log")" "CCTRL_PEER=comet"
    assert_contains "$(session_record_json "TMUX--profile-detached-project")" '"peer": "comet"'

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start -d --peer comet --agent codex "$project")"
    assert_contains "$out" "detached session started"
    assert_contains "$(cat "$log")" "CCTRL_PEER=comet"
    assert_contains "$(cat "$log")" "CCTRL_DATA_DIR=$data"
    assert_contains "$(cat "$log")" "CCTRL_SESSION_METADATA_DIR=$CCTRL_SESSION_METADATA_DIR"
    assert_contains "$(cat "$log")" "--peer\\ comet"
    assert_contains "$(session_record_json "TMUX--start-peer-project")" '"peer": "comet"'

    local ordered_project="$TMPDIR/start-peer-ordered-project"
    mkdir -p "$ordered_project"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" start --peer comet --agent codex "$ordered_project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--start-peer-ordered-project"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--start-peer-ordered-project"
    assert_contains "$(cat "$log")" "SHELL_CMD=cd $ordered_project &&"
    assert_contains "$(cat "$log")" "--peer\\ comet"
    assert_contains "$(session_record_json "TMUX--start-peer-ordered-project")" '"target": "'"$ordered_project"'"'

    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" TMUX_FAKE_SESSIONS="TMUX--start-peer-project" "$ROOT/cctrl" start --foreground --agent codex --peer comet -m "duplicate foreground" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected foreground duplicate live --peer launch to fail"
    assert_contains "$out" "already has a live tmux session"

    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--start-peer-project TMUX_FAKE_SESSIONS="TMUX--start-peer-project" "$ROOT/cctrl" start --foreground --agent codex --peer comet -m "same tmux peer")"
    assert_contains "$out" "ENV_CCTRL_PEER=comet"

    local prompt_project="$TMPDIR/start-peer-prompt-project"
    mkdir -p "$prompt_project"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$data" CCTRL_DEVICE_TAG=peerhost "$ROOT/cctrl" start -d --peer comet --profile none --agent codex "$prompt_project" -- "do task")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--peerhost--start-peer-prompt-project"
    assert_contains "$(cat "$log")" "CCTRL_DEVICE_TAG=peerhost"
    # Explicit `--profile none` keeps this deterministic regardless of
    # ambient/legacy profile state (plan 071 phase 6 forwards a resolved
    # profile into every launch's child argv, so an unpinned profile here
    # would otherwise depend on test run order -- this call site invokes the
    # real $ROOT/cctrl directly, so an unpinned profile would fall through to
    # the live repo's own legacy .active-profile). An explicit --profile
    # isn't re-injected (only --peer is spliced in, directly before the
    # first `--`), so the original contiguous assertion still holds.
    assert_contains "$(cat "$log")" "--peer comet -- do\\ task"
    assert_contains "$(cat "$log")" "--profile none"

    local registered_duplicate_project="$TMPDIR/start-peer-registered-duplicate-project"
    rc=0
    mkdir -p "$registered_duplicate_project"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$data" TMUX_FAKE_SESSIONS="TMUX--start-peer-project" "$ROOT/cctrl" start -d --peer comet --agent codex "$registered_duplicate_project" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected registered duplicate live --peer launch to fail"
    assert_contains "$out" "already has a live tmux session"

    local manual_session_data="$TMPDIR/start-peer-manual-session-data"
    local manual_session_project="$TMPDIR/start-peer-manual-session-project"
    mkdir -p "$manual_session_project"
    CCTRL_DATA_DIR="$manual_session_data" "$ROOT/cctrl" peer register comet --agent codex --session TMUX--comet >/dev/null
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$manual_session_data" TMUX_FAKE_HAS_SESSION="TMUX--comet" "$ROOT/cctrl" start --foreground --agent codex --peer comet -m "manual session duplicate" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected foreground manual-session --peer launch to fail"
    assert_contains "$out" "already has a live tmux session"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$manual_session_data" TMUX_FAKE_HAS_SESSION="TMUX--comet" "$ROOT/cctrl" start -d --peer comet --agent codex "$manual_session_project" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected detached manual-session --peer launch to fail"
    assert_contains "$out" "already has a live tmux session"

    local stale_session_data="$TMPDIR/start-peer-stale-session-data"
    local stale_session_project="$TMPDIR/start-peer-stale-session-project"
    mkdir -p "$stale_session_project"
    CCTRL_DATA_DIR="$stale_session_data" "$ROOT/cctrl" peer register comet --agent codex --session TMUX--old >/dev/null
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$stale_session_data" "$ROOT/cctrl" start -d --peer comet --agent codex "$stale_session_project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--start-peer-stale-session-project"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$stale_session_data" TMUX_FAKE_SESSIONS="TMUX--start-peer-stale-session-project" "$ROOT/cctrl" peer resolve comet --json)"
    assert_contains "$out" '"session": "TMUX--start-peer-stale-session-project"'
    assert_contains "$out" '"tmux_target": "TMUX--start-peer-stale-session-project"'
    assert_not_contains "$out" 'TMUX--old'

    local bad_meta="$TMPDIR/start-peer-bad-meta"
    local bad_meta_data="$TMPDIR/start-peer-bad-meta-data"
    local bad_meta_project="$TMPDIR/start-peer-bad-meta-project"
    mkdir -p "$bad_meta_project"
    printf 'not a directory\n' > "$bad_meta"
    : > "$log"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$bad_meta_data" CCTRL_SESSION_METADATA_DIR="$bad_meta" "$ROOT/cctrl" start -d --peer scout --agent codex "$bad_meta_project" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected --peer launch with bad metadata path to fail"
    assert_contains "$out" "Failed to write session metadata for peer 'scout'"
    assert_not_contains "$(cat "$log")" "new-session"

    local new_data="$TMPDIR/start-peer-new-data"
    local new_project="$TMPDIR/start-peer-new-project"
    mkdir -p "$new_project"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$new_data" "$ROOT/cctrl" start -d --peer rover --agent codex "$new_project")"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--start-peer-new-project"
    assert_contains "$(cat "$log")" "CCTRL_PEER=rover"
    assert_contains "$(session_record_json "TMUX--start-peer-new-project")" '"peer": "rover"'

    local duplicate_project="$TMPDIR/start-peer-duplicate-project"
    rc=0
    mkdir -p "$duplicate_project"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 CCTRL_DATA_DIR="$new_data" TMUX_FAKE_SESSIONS="TMUX--start-peer-new-project" "$ROOT/cctrl" start -d --peer rover --agent codex "$duplicate_project" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected duplicate live --peer launch to fail"
    assert_contains "$out" "already has a live tmux session"
}

test_shortcut_no_args_defaults_to_tmux() {
    make_fake_tmux "$TMPDIR/tmux"
    local rootcopy="$TMPDIR/cctrl-shortcut-copy"
    local project="$TMPDIR/mstack"
    local peer_project="$TMPDIR/shortcut-peer-project"
    local peer_live_project="$TMPDIR/shortcut-peer-live-project"
    local profile_data="$TMPDIR/shortcut-profile-peer-data"
    local profile_meta="$TMPDIR/shortcut-profile-peer-meta"
    local log="$TMPDIR/shortcut-tmux.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project" "$peer_project" "$peer_live_project" "$profile_data" "$profile_meta"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"mstack":{"dir":"%s","agent":"codex"},"peerproj":{"dir":"%s","profile":"team","agent":"codex"},"peerlive":{"dir":"%s","profile":"live","agent":"codex"}}\n' "$project" "$peer_project" "$peer_live_project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"
    printf '{"comet":{"name":"comet","aliases":["c"],"agent":"codex"}}\n' > "$profile_data/peers.json"
    cat > "$rootcopy/profiles/team.json" <<JSON
{"agents":{"codex":{"env":{"CCTRL_DATA_DIR":"$profile_data"}}}}
JSON
    cat > "$rootcopy/profiles/live.json" <<JSON
{"agents":{"codex":{"env":{"CCTRL_DATA_DIR":"$profile_data","CCTRL_SESSION_METADATA_DIR":"$profile_meta"}}}}
JSON

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 "$rootcopy/cctrl" @mstack)"
    assert_contains "$out" "detached session started"
    assert_contains "$out" "CCTRL_SESSION=TMUX--mstack"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--mstack"
    assert_contains "$(cat "$log")" "@mstack --foreground --name TMUX--mstack"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_EMIT_SESSION=1 "$rootcopy/cctrl" @peerproj --peer c)"
    assert_contains "$out" "CCTRL_SESSION=TMUX--peerproj"
    assert_contains "$(cat "$log")" "CCTRL_PEER=comet"
    assert_contains "$(cat "$log")" "--peer\\ comet"
    assert_contains "$(session_record_json "TMUX--peerproj")" '"peer": "comet"'

    cat > "$profile_meta/TMUX--shortcut-live.json" <<'JSON'
{"purpose":"shortcut live peer","created_at":"2026-06-11T10:00:00Z","peer":"comet","cctrl_managed":true}
JSON
    local rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_SESSIONS="TMUX--shortcut-live" "$rootcopy/cctrl" @peerlive --foreground --peer c 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected shortcut foreground profile metadata --peer duplicate to fail"
    assert_contains "$out" "already has a live tmux session"
}

test_purpose_prompt_uses_controlling_tty() {
    make_fake_tmux "$TMPDIR/tmux"
    local rootcopy="$TMPDIR/cctrl-devtty-copy"
    local project="$TMPDIR/devtty-project"
    local log="$TMPDIR/devtty-tmux.log"
    local out_file="$TMPDIR/devtty-output.log"
    mkdir -p "$rootcopy/data" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"cctrl":{"dir":"%s","agent":"codex"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    if ! run_with_pty_input $'\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$log" \
        CCTRL_ATTACH_PROMPT=never "$rootcopy/cctrl" @cctrl \
        > "$out_file" 2>&1; then
        fail "purpose prompt pseudo-TTY invocation failed: $(cat "$out_file")"
    fi

    local out
    out="$(cat "$out_file")"
    assert_contains "$out" "Session purpose? [@cctrl]"
}

test_remote_shortcut_injects_purpose() {
    make_fake_ssh "$TMPDIR/ssh"
    local rootcopy="$TMPDIR/cctrl-remote-copy"
    local log="$TMPDIR/ssh.log"
    mkdir -p "$rootcopy/data"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"ms":{"hostname":"example.invalid","user":"tester"}}\n' > "$rootcopy/data/hosts.json"

    : > "$log"
    PATH="$TMPDIR:$PATH" SSH_LOG="$log" CCTRL_PURPOSE_PROMPT=never \
        "$rootcopy/cctrl" --host ms @homelab --agent claude >/dev/null 2>&1

    local ssh_log
    ssh_log="$(cat "$log")"
    assert_contains "$ssh_log" "SSH -t tester@example.invalid"
    assert_contains "$ssh_log" "CCTRL_HOST_PREFIX=ms\\ cctrl\\ @homelab"
    assert_contains "$ssh_log" "--agent\\ claude"
    assert_contains "$ssh_log" "--purpose\\ @homelab"

    local remote_project="$TMPDIR/remote-peer-project"
    mkdir -p "$remote_project"
    : > "$log"
    PATH="$TMPDIR:$PATH" SSH_LOG="$log" CCTRL_PURPOSE_PROMPT=never \
        "$rootcopy/cctrl" --host ms start -d --peer comet "$remote_project" >/dev/null 2>&1 || true

    ssh_log="$(cat "$log")"
    assert_contains "$ssh_log" "--peer\\ comet"
    assert_contains "$ssh_log" "--purpose\\ remote-peer-project"
    assert_not_contains "$ssh_log" "--purpose\\ comet"
}

test_remote_detach_attach_escapes_exact_target() {
    # plan 085: the remote detach-and-attach path's second ssh call re-parses
    # its command string inside a remote zsh login shell (it sources
    # ~/.zprofile), where a bare `-t =NAME` would trigger zsh's own
    # equals-expansion. That second (attach) call never fires in
    # test_remote_shortcut_injects_purpose above, because the generic
    # make_fake_ssh emits no CCTRL_SESSION marker for the launch call, so
    # _remote_exec gives up before reaching it. Make the fake ssh emit that
    # marker so the attach call actually runs, and confirm its logged
    # command carries the backslash-escaped "\=" target.
    local bin="$TMPDIR/remote-attach-bin" hosts="$TMPDIR/remote-attach-hosts.json" log="$TMPDIR/remote-attach-ssh.log"
    mkdir -p "$bin"
    cat > "$bin/ssh" <<'SH'
#!/usr/bin/env bash
{
    printf 'SSH'
    for arg in "$@"; do printf ' %q' "$arg"; done
    printf '\n'
} >> "${SSH_LOG:?}"
[[ "${1:-}" == "-t" ]] && exit 0
printf 'CCTRL_SESSION=TMUX--fake-remote\n'
exit 0
SH
    chmod +x "$bin/ssh"
    printf '{"remote":{"hostname":"example.invalid","user":"tester"}}\n' > "$hosts"
    : > "$log"

    # shellcheck disable=SC2016 # positional parameter belongs to the sourced shell
    PATH="$(_test_path "$bin")" SSH_LOG="$log" cctrl_source_eval \
        'HOSTS_FILE="$1"; _remote_exec remote start -d' "$hosts" >/dev/null 2>&1 || true

    local ssh_log; ssh_log="$(cat "$log")"
    assert_contains "$ssh_log" "SSH -t tester@example.invalid"
    # The attach runs the REMOTE cctrl (its own tmuxServer routing and exact
    # name matching), never raw tmux on the default server.
    assert_contains "$ssh_log" 'cctrl\ session\ attach\ TMUX--fake-remote'
    assert_not_contains "$ssh_log" 'tmux\ attach-session'
    assert_not_contains "$ssh_log" 'attach-session'
    echo "ok: remote detach-and-attach runs cctrl session attach on the remote (no raw tmux)"
}

test_remote_attach_quotes_name_for_remote_shell() {
    # A session name with shell-special characters must survive the remote
    # login shell's re-parse: it is %q-quoted, and the remote command carries
    # no bare "=NAME" word for zsh to equals-expand.
    local bin="$TMPDIR/remote-attach-q-bin" hosts="$TMPDIR/remote-attach-q-hosts.json" log="$TMPDIR/remote-attach-q-ssh.log"
    mkdir -p "$bin"
    cat > "$bin/ssh" <<'SH'
#!/usr/bin/env bash
{ printf 'SSH'; for arg in "$@"; do printf ' %q' "$arg"; done; printf '\n'; } >> "${SSH_LOG:?}"
[[ "${1:-}" == "-t" ]] && exit 0
printf 'CCTRL_SESSION=TMUX--a b;c\n'
exit 0
SH
    chmod +x "$bin/ssh"
    printf '{"remote":{"hostname":"example.invalid","user":"tester"}}\n' > "$hosts"
    : > "$log"
    # shellcheck disable=SC2016
    PATH="$(_test_path "$bin")" SSH_LOG="$log" cctrl_source_eval \
        'HOSTS_FILE="$1"; _remote_exec remote start -d' "$hosts" >/dev/null 2>&1 || true
    local ssh_log; ssh_log="$(cat "$log")"
    assert_contains "$ssh_log" 'cctrl\ session\ attach\ TMUX--a\\\ b\\\;c'
    assert_not_contains "$ssh_log" '\\='
    echo "ok: remote attach quotes the session name for the remote shell re-parse"
}

test_remote_quote_survives_zsh_reparse_leading_eq_tilde() {
    command -v zsh >/dev/null 2>&1 || { echo "skip: no zsh"; return 0; }
    local name q out
    for name in '=NAME' '~NAME' '=' '~'; do
        q="$(cctrl_source_eval '_remote_quote "$1"' "$name")"
        out="$(zsh -f -c "printf '%s' $q" 2>&1)" || fail "zsh re-parse of '$name' failed: $out"
        [[ "$out" == "$name" ]] || fail "zsh re-parse of '$name' gave '$out'"
    done
    echo "ok: leading = and ~ names survive the remote zsh re-parse"
}

test_remote_attach_guard_fails_clearly_without_remote_cctrl() {
    # The remote command opens with a guard: no cctrl on the remote means a
    # clear message naming the fix and exit 127, never a raw-tmux fallback.
    local guard empty="$TMPDIR/remote-guard-empty-bin" out rc
    mkdir -p "$empty"
    guard="$(cctrl_source_eval '_remote_cctrl_guard fleet-host')"
    rc=0; out="$(PATH="$empty" "$BASH" -c "$guard echo reached-attach" 2>&1)" || rc=$?
    [[ "$rc" -eq 127 ]] || fail "guard rc $rc (want 127): $out"
    assert_contains "$out" "cctrl is not installed or not on PATH on host fleet-host"
    assert_contains "$out" "install or update cctrl there"
    assert_contains "$out" "Not falling back to raw tmux"
    assert_not_contains "$out" "reached-attach"
    if command -v zsh >/dev/null 2>&1; then
        rc=0; out="$(PATH="$empty" zsh -f -c "$guard echo reached-attach" 2>&1)" || rc=$?
        [[ "$rc" -eq 127 ]] || fail "zsh guard rc $rc (want 127): $out"
        assert_not_contains "$out" "reached-attach"
    fi
    # With a cctrl on PATH the guard is transparent.
    printf '#!/bin/sh\nexit 0\n' > "$empty/cctrl"; chmod +x "$empty/cctrl"
    rc=0; out="$(PATH="$empty" "$BASH" -c "$guard echo reached-attach" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && "$out" == "reached-attach" ]] || fail "guard blocked a present cctrl (rc $rc): $out"
    # And plain `cctrl --host H session attach NAME` carries the guard and TTY.
    local bin="$TMPDIR/remote-guard-bin" hosts="$TMPDIR/remote-guard-hosts.json" log="$TMPDIR/remote-guard-ssh.log"
    mkdir -p "$bin"
    cat > "$bin/ssh" <<'SH'
#!/usr/bin/env bash
{ printf 'SSH'; for arg in "$@"; do printf ' %q' "$arg"; done; printf '\n'; } >> "${SSH_LOG:?}"
exit 0
SH
    chmod +x "$bin/ssh"
    printf '{"remote":{"hostname":"example.invalid","user":"tester"}}\n' > "$hosts"
    : > "$log"
    # shellcheck disable=SC2016
    PATH="$(_test_path "$bin")" SSH_LOG="$log" cctrl_source_eval \
        'HOSTS_FILE="$1"; _remote_exec remote session attach TMUX--x' "$hosts" >/dev/null 2>&1 || true
    local ssh_log; ssh_log="$(cat "$log")"
    assert_contains "$ssh_log" "SSH -t tester@example.invalid"
    assert_contains "$ssh_log" "command\\ -v\\ cctrl"
    assert_contains "$ssh_log" "session\\ attach\\ TMUX--x"
    assert_not_contains "$ssh_log" "tmux"'\\ attach'
    echo "ok: remote attach guards against a missing remote cctrl (clear message, exit 127)"
}

test_session_attach_not_found_is_helpful() (
    # Real tmux on an isolated named-server socket; no real sessions touched.
    _srv2_setup
    trap _srv2_cleanup EXIT
    local tt="$SRV2_TT" out rc
    "$tt" -S "$SRV2_NEW" new-session -d -s TMUX--ms--orch-demo 'sleep 120'
    "$tt" -S "$SRV2_NEW" new-session -d -s TMUX--ms--other 'sleep 120'
    export CCTRL_TMUX_SERVER=fleet
    # Wrong suffix: asked for NAME--2, live is NAME.
    rc=0; out="$("$ROOT/cctrl" session attach TMUX--ms--orch-demo--2 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "attach to a missing session exited 0: $out"
    assert_contains "$out" "No session matching 'TMUX--ms--orch-demo--2' on tmux server 'fleet'"
    assert_contains "$out" "Closest live sessions:"
    assert_contains "$out" "Did you mean TMUX--ms--orch-demo?"
    assert_contains "$out" "Sessions live on tmux server 'fleet'; use 'cctrl session attach <name>'"
    assert_contains "$out" "not raw tmux"
    # Live NAME--2, asked for NAME (exact-prefix variant): the partial match
    # attaches only when it is the single match, so ask for a name that has none.
    "$tt" -S "$SRV2_NEW" new-session -d -s TMUX--ms--orch-demo--3 'sleep 120'
    rc=0; out="$("$ROOT/cctrl" session attach TMUX--ms--orch-demo--9 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "attach exited 0: $out"
    assert_contains "$out" "TMUX--ms--orch-demo--3"
    assert_contains "$out" "TMUX--ms--orch-demo"
    # Live NAME--2 only, asked for NAME: must not attach silently; suggests NAME--2.
    "$tt" -S "$SRV2_NEW" new-session -d -s TMUX--ms--solo--2 'sleep 120'
    rc=0; out="$("$ROOT/cctrl" session attach TMUX--ms--solo 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "attach to NAME silently landed on NAME--2: $out"
    assert_contains "$out" "No session matching 'TMUX--ms--solo'"
    assert_contains "$out" "Did you mean TMUX--ms--solo--2?"
    # No close match still names the server and exits non-zero.
    rc=0; out="$("$ROOT/cctrl" session attach zzz-nothing 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "attach exited 0: $out"
    assert_contains "$out" "No close match. Sessions live on tmux server 'fleet'"
    echo "ok: session attach not-found names the server, the closest sessions, and a hint"
)

test_attach_prompt_after_start() {
    make_fake_tmux "$TMPDIR/tmux"
    local project="$TMPDIR/prompt-project"
    local log="$TMPDIR/prompt-tmux.log"
    mkdir -p "$project"

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_ATTACH_PROMPT=always "$ROOT/cctrl" start -d "$project" <<< "")"
    assert_contains "$out" "Connect to session TMUX--prompt-project now? [y/N]"
    assert_contains "$out" "Not connected. Attach later: cctrl session attach TMUX--prompt-project"
    assert_not_contains "$(cat "$log")" "attach-session"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_ATTACH_PROMPT=always "$ROOT/cctrl" start -d "$project" <<< "y")"
    assert_contains "$out" "Connect to session TMUX--prompt-project now? [y/N]"
    assert_contains "$(cat "$log")" "attach-session -t =TMUX--prompt-project"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_AGENT=codex CCTRL_ATTACH_PROMPT=always "$ROOT/cctrl" start "$project" <<< "")"
    assert_contains "$out" "Connect to session TMUX--prompt-project now? [Y/n]"
    assert_contains "$(cat "$log")" "attach-session -t =TMUX--prompt-project"
}

test_codex_statusline_tui_config() {
    local codex_home="$TMPDIR/codex-home"
    local expected='status_line = ["model-with-reasoning", "current-dir", "context-used", "git-branch", "run-state"]'
    mkdir -p "$codex_home"
    cat > "$codex_home/config.toml" <<'TOML'
model = "gpt-5.5"
status_line = ["current-dir"]

[tui.model_availability_nux]
"gpt-5.5" = 4
TOML

    local out config
    out="$(CODEX_HOME="$codex_home" "$ROOT/cctrl" statusline codex install)"
    assert_contains "$out" "Installed Codex statusline"

    config="$(cat "$codex_home/config.toml")"
    assert_contains "$config" "$expected"
    assert_contains "$config" '[tui]'
    assert_contains "$config" '[tui.model_availability_nux]'
    assert_not_contains "$config" $'\nstatus_line = ["current-dir"]\n'

    out="$(CODEX_HOME="$codex_home" "$ROOT/cctrl" statusline codex show)"
    assert_contains "$out" "$expected"
}

test_context_names() {
    make_fake_agent "$TMPDIR/claude" claude
    local project="$TMPDIR/context project"
    mkdir -p "$project"

    local out
    out="$(cd "$project" && PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_TMUX_CONTEXT=1 "$ROOT/cctrl" start --foreground --agent claude -m "bridge prompt")"
    assert_contains "$out" "CMD=claude"
    assert_contains "$out" "--remote-control"
    assert_contains "$out" "--remote-control-session-name-prefix"
    assert_contains "$out" "TMUX--ms--context-project-"
}

test_bridge_prefix_matches_explicit_name() {
    # Name reconciliation: when an explicit --name is passed (as every detached
    # tmux launch does), the remote-control prefix must derive from that name,
    # NOT from the cwd/repo slug — so the Claude Code app session matches tmux.
    make_fake_agent "$TMPDIR/claude" claude
    local project="$TMPDIR/unstructured-data-portal"
    mkdir -p "$project"

    local out
    out="$(cd "$project" && PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_TMUX_CONTEXT=1 "$ROOT/cctrl" start --foreground --agent claude --name TMUX--ms--portal -m "hi")"
    assert_contains "$out" "--remote-control-session-name-prefix"
    assert_contains "$out" "TMUX--ms--portal-"
    # The old cwd-derived prefix must NOT appear.
    assert_not_contains "$out" "TMUX--ms--unstructured-data-portal-"
}

test_dir_launch_adopts_shortcut_alias() {
    # Plan 012: `cctrl start -d <dir>` where <dir> matches a configured shortcut
    # must name the session from the shortcut's short alias — identically to
    # `cctrl start -d @<key>` — so both launch paths yield the same
    # TMUX--<device>--<alias> name AND the same remote-control prefix (name ==
    # prefix, per fa2af76). On collision the first shortcut by sorted key wins.
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_agent "$TMPDIR/claude" claude

    local rootcopy="$TMPDIR/cctrl-alias-copy"
    # Basename differs from the alias so the two naming conventions are distinct.
    local project="$TMPDIR/unstructured-data-portal"
    local dlog="$TMPDIR/alias-dir.log"
    local slog="$TMPDIR/alias-shortcut.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    mkdir -p "$rootcopy/lib"
    cp "$ROOT/lib/session-wrapper.sh" "$rootcopy/lib/session-wrapper.sh"
    chmod +x "$rootcopy/cctrl"
    chmod +x "$rootcopy/lib/session-wrapper.sh"
    printf '{"portal":{"dir":"%s","agent":"codex"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    # (a) dir launch adopts the alias — names TMUX--ms--portal, not
    # TMUX--ms--unstructured-data-portal.
    : > "$dlog"
    local dout
    dout="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$dlog" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d --agent codex --purpose p "$project")"
    assert_contains "$dout" "CCTRL_SESSION=TMUX--ms--portal"
    assert_contains "$(cat "$dlog")" "new-session -d -s TMUX--ms--portal"
    assert_contains "$(cat "$dlog")" "--name TMUX--ms--portal"
    assert_not_contains "$(cat "$dlog")" "TMUX--ms--unstructured-data-portal"

    # (b) shortcut launch of the same repo — must match exactly.
    : > "$slog"
    local sout
    sout="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$slog" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d --purpose p @portal)"
    assert_contains "$sout" "CCTRL_SESSION=TMUX--ms--portal"
    assert_contains "$(cat "$slog")" "new-session -d -s TMUX--ms--portal"
    assert_contains "$(cat "$slog")" "--name TMUX--ms--portal"

    # Same session name from both launch paths.
    local dname sname
    dname="$(grep -oE -- '--name TMUX--[^ ]+' "$dlog" | head -1)"
    sname="$(grep -oE -- '--name TMUX--[^ ]+' "$slog" | head -1)"
    [[ -n "$dname" && "$dname" == "$sname" ]] || \
        fail "dir-launch name ($dname) must equal shortcut-launch name ($sname)"

    # Same remote-control prefix: both --name values flow through to the bridge
    # prefix (prefix == name-). Drive the foreground child the detached launch
    # would spawn and capture the real --remote-control-session-name-prefix.
    local dpfx spfx
    dpfx="$(cd "$project" && PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_TMUX_CONTEXT=1 \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--ms--portal \
        "$rootcopy/cctrl" start --foreground --agent claude --name TMUX--ms--portal -m hi 2>&1)"
    spfx="$(PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_TMUX_CONTEXT=1 \
        CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME=TMUX--ms--portal \
        "$rootcopy/cctrl" @portal --foreground --agent claude --name TMUX--ms--portal -m hi 2>&1)"
    assert_contains "$dpfx" "TMUX--ms--portal-"
    assert_contains "$spfx" "TMUX--ms--portal-"
    assert_not_contains "$dpfx" "TMUX--ms--unstructured-data-portal-"

    echo "ok: dir launch adopts matching shortcut alias (same name + bridge prefix as @shortcut)"
}

test_dir_launch_shortcut_collision_deterministic() {
    # Plan 012: when two shortcuts point at the same directory, the reverse
    # lookup is deterministic — the first key by sorted order wins.
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-collision-copy"
    local project="$TMPDIR/collision-project"
    local log="$TMPDIR/collision.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    # Insertion order zzz-before-aaa; sorted order must pick "aaa".
    printf '{"zzz":{"dir":"%s"},"aaa":{"dir":"%s"}}\n' "$project" "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d --agent codex --purpose p "$project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--aaa"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--aaa"
    assert_not_contains "$(cat "$log")" "TMUX--ms--zzz"

    echo "ok: dir-launch shortcut collision resolves to first sorted key"
}

test_dir_launch_skips_manager_shortcut_for_plain_key() {
    # Plan 098: only fm- (manager) shortcuts should ever produce an fm- name.
    # Before the fix, _shortcut_for_dir's sorted-key collision rule let an
    # fm- key beat a plain key for the same dir (fm-aaa < zzz), so a plain
    # `-d <dir>` launch was silently named and profiled after the manager.
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-fmcollision-copy"
    local project="$TMPDIR/fm-collision-project"
    local log="$TMPDIR/fmcollision.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    # fm-aaa sorts before zzz, so the old first-sorted-key rule would pick it.
    printf '{"fm-aaa":{"dir":"%s"},"zzz":{"dir":"%s"}}\n' "$project" "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d --agent codex --purpose p "$project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--zzz"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--zzz"
    assert_not_contains "$(cat "$log")" "TMUX--ms--fm-aaa"

    echo "ok: dir launch with a plain and an fm- key for the same dir names from the plain key"
}

test_dir_launch_only_manager_shortcut_uses_dir_basename() {
    # Plan 098: a dir with ONLY an fm- key configured for it must NOT adopt
    # that manager shortcut's name — it falls back to the dir basename, same
    # as no match at all.
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-fmonly-copy"
    local project="$TMPDIR/fm-only-project"
    local log="$TMPDIR/fmonly.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    printf '{"fm-only":{"dir":"%s"}}\n' "$project" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d --agent codex --purpose p "$project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fm-only-project"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--fm-only-project"
    local got_name
    got_name="$(grep -oE -- '--name TMUX--[^ ]+' "$log" | head -1)"
    [[ "$got_name" == "--name TMUX--ms--fm-only-project" ]] || \
        fail "expected the dir-basename name, got: $got_name"

    echo "ok: dir launch with only an fm- key for that dir falls back to the dir basename"
}

# ── Plan 100 phase 1: roles, kinds, the ask, remote preflight, replay ──────
# Every launch here uses a rootcopy of cctrl (its own data/shortcuts.json), the
# fake tmux on PATH and stdin from /dev/null, so nothing prompts, hangs, or
# reaches the real tmux server, registry or shortcuts file.

_rf_setup() {
    # args: tag shortcuts-json (@P@ is replaced with the project dir)
    RF_COPY="$TMPDIR/rf-$1-copy"; RF_PROJ="$TMPDIR/rf-$1-proj"; RF_LOG="$TMPDIR/rf-$1.log"
    mkdir -p "$RF_COPY/data" "$RF_COPY/profiles" "$RF_PROJ"
    cp "$ROOT/cctrl" "$RF_COPY/cctrl"
    chmod +x "$RF_COPY/cctrl"
    local json="${2//@P@/$RF_PROJ}"
    printf '%s\n' "$json" > "$RF_COPY/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$RF_COPY/data/config.json"
    make_fake_tmux "$TMPDIR/tmux"
    : > "$RF_LOG"
}

_rf() {
    # Run the rootcopy. stdin is /dev/null and stderr is merged, so the first
    # line of the output is the first line of stderr when nothing precedes it.
    PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never \
        "$RF_COPY/cctrl" "$@" </dev/null 2>&1
}

_rf_session() { sed -n 's/^CCTRL_SESSION=//p' <<< "$1" | tail -n 1; }

_rf_field() {
    # args: output field -> that field of the record for the launched session
    local sess
    sess="$(_rf_session "$1")"
    [[ -n "$sess" ]] || fail "no CCTRL_SESSION in output: $1"
    session_record_json "$sess" | jq -r --arg f "$2" '.[$f] // empty'
}

_rf_records() { { ls "$CCTRL_SESSION_METADATA_DIR" 2>/dev/null || true; } | wc -l | tr -d ' '; }

_assert_ask_78() {
    # args: output rc
    [[ "$2" -eq 78 ]] || fail "expected exit 78, got $2: $1"
    [[ "$(head -n 1 <<< "$1")" == "cctrl: needs-user-decision: orchestrator-kind" ]] \
        || fail "first stderr line must be the needs-user-decision marker, got: $(head -n 1 <<< "$1")"
    assert_contains "$1" "--orch-kind fleet"
    assert_contains "$1" "--orch-kind repo"
    assert_contains "$1" "--role worker"
    assert_not_contains "$(cat "$RF_LOG")" "new-session"
}

test_role_flags_before_dir_target_with_detach() {
    _rf_setup rp1 '{}'
    local out rc=0
    out="$(_rf start -d --orch-kind repo --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "launch with --orch-kind before the dir failed: $out"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG" | head -n 1)" "$RF_PROJ"
    [[ "$(_rf_field "$out" role)" == orchestrator ]] || fail "role not recorded: $out"
    [[ "$(_rf_field "$out" orch_kind)" == repo ]] || fail "kind not recorded: $out"
    echo "ok: role flags before the dir target are consumed, not taken as the target"
}

test_role_flags_before_at_target_without_detach() {
    cctrl_source_eval '_start_args_have_explicit_target --role worker @x' || fail "--role worker @x has an explicit target"
    cctrl_source_eval '_start_args_have_explicit_target --orch-kind repo --succeeds old --no-input @x' || fail "value flags and --no-input must be skipped"
    if cctrl_source_eval "_start_args_have_explicit_target --role $TMPDIR"; then
        fail "the value of --role must not be taken as a target dir"
    fi
    if cctrl_source_eval '_start_requests_app_owned --role --app-owned'; then
        fail "the value of --role must not be taken as --app-owned"
    fi
    echo "ok: role flags are skipped by the target and app-owned scanners"
}

test_role_flags_never_reach_child_command() {
    _rf_setup rp3 '{}'
    local out shell_cmd
    out="$(_rf start -d --role orchestrator --orch-kind repo --no-input --purpose p "$RF_PROJ")"
    shell_cmd="$(grep '^SHELL_CMD=' "$RF_LOG" | head -n 1)"
    [[ -n "$shell_cmd" ]] || fail "no tmux new-session command logged: $out"
    local needle
    for needle in "--role" "--orch-kind" "--succeeds" "--no-input" "CCTRL_ROLE" "CCTRL_ORCH" "CCTRL_NO_INPUT"; do
        assert_not_contains "$shell_cmd" "$needle"
    done
    # --succeeds is only valid for a fleet manager: prove it never reaches the child there.
    _rf_setup rp3f '{}'
    : > "$RF_LOG"
    local live_state="$TMPDIR/rp3f.state"
    printf '$1:TMUX--ms--old-fm\n' > "$live_state"
    CCTRL_SESSION_METADATA_DIR="$CCTRL_SESSION_METADATA_DIR" CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_write_metadata "$1" /tmp @x @x @x p "" cmd "" claude "conv-rp3f" "" "" "" "" "" "" "" orchestrator fleet' TMUX--ms--old-fm || fail "fixture record"
    out="$(TMUX_FAKE_STATE="$live_state" _rf start -d --agent claude --role orchestrator --orch-kind fleet --succeeds TMUX--ms--old-fm --no-input --purpose p "$RF_PROJ")"
    shell_cmd="$(grep '^SHELL_CMD=' "$RF_LOG" | head -n 1)"
    [[ -n "$shell_cmd" ]] || fail "no tmux new-session command logged for the fleet launch: $out"
    for needle in "--role" "--orch-kind" "--succeeds" "--no-input"; do
        assert_not_contains "$shell_cmd" "$needle"
    done
    echo "ok: role flags and role env never reach the pane child"
}

test_role_flags_with_foreground_exit_64() {
    _rf_setup rp4 '{"k":{"dir":"@P@"}}'
    local out rc=0
    out="$(_rf start --foreground --role worker "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "start --foreground --role must exit 64, got $rc: $out"
    assert_contains "$out" "add -d"
    rc=0
    out="$(_rf @k --foreground --orch-kind repo)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "@key --foreground --orch-kind must exit 64, got $rc: $out"
    echo "ok: role flags on a foreground launch exit 64"
}

test_role_flags_with_app_owned_and_launch_to_app_exit_64() {
    _rf_setup rp5 '{}'
    local out rc=0
    out="$(_rf start --app-owned --role worker "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--app-owned with --role must exit 64, got $rc: $out"
    rc=0
    [[ -e "$RF_COPY/lib" ]] || ln -s "$ROOT/lib" "$RF_COPY/lib"
    out="$(PATH="$TMPDIR:$PATH" "$RF_COPY/cctrl" launch-to-app --orch-kind repo "$RF_PROJ" </dev/null 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "launch-to-app with --orch-kind must exit 64, got $rc: $out"
    echo "ok: role flags are rejected by app-owned and launch-to-app"
}

test_remote_role_value_not_taken_as_purpose() {
    make_fake_ssh "$TMPDIR/ssh"
    local rootcopy="$TMPDIR/rp6-copy" log="$TMPDIR/rp6-ssh.log" proj="$TMPDIR/rp6-proj"
    mkdir -p "$rootcopy/data" "$proj"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"; chmod +x "$rootcopy/cctrl"
    printf '{"ms":{"hostname":"example.invalid","user":"tester"}}\n' > "$rootcopy/data/hosts.json"
    : > "$log"
    PATH="$TMPDIR:$PATH" SSH_LOG="$log" CCTRL_PURPOSE_PROMPT=never \
        "$rootcopy/cctrl" --host ms start -d --role orchestrator --orch-kind repo "$proj" >/dev/null 2>&1 </dev/null || true
    local ssh_log
    ssh_log="$(cat "$log")"
    assert_not_contains "$ssh_log" "--purpose\\ orchestrator"
    assert_not_contains "$ssh_log" "--purpose\\ repo"
    assert_contains "$ssh_log" "--purpose\\ rp6-proj"
    echo "ok: remote default purpose skips role flag values"
}

test_role_flag_recorded_in_metadata_and_tmux_option() {
    _rf_setup rp7 '{}'
    local out sess
    out="$(_rf start -d --role worker --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    [[ "$(_rf_field "$out" role)" == worker ]] || fail "worker role not recorded: $out"
    assert_contains "$(cat "$RF_LOG")" "@cctrl_role worker"
    out="$(_rf start -d --orch-kind fleet --purpose p "$RF_PROJ")"
    assert_contains "$(cat "$RF_LOG")" "@cctrl_role orchestrator"
    assert_contains "$(cat "$RF_LOG")" "@cctrl_orch_kind fleet"
    [[ "$(_rf_field "$out" orch_kind)" == fleet ]] || fail "fleet kind not recorded"
    echo "ok: role and kind are recorded and set as tmux options"
}

test_role_and_orch_kind_invalid_values_exit_64() {
    _rf_setup rp8 '{}'
    local out rc=0
    out="$(_rf start -d --role boss --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--role boss must exit 64, got $rc: $out"
    rc=0
    out="$(_rf start -d --orch-kind king --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--orch-kind king must exit 64, got $rc: $out"
    rc=0
    out="$(_rf start -d --role --purpose p "$RF_PROJ")" || rc=$?
    assert_not_contains "$(cat "$RF_LOG")" "new-session"
    echo "ok: invalid role and kind values exit 64 and launch nothing"
}

test_orch_kind_flag_implies_orchestrator_role() {
    _rf_setup rp9 '{}'
    local out
    out="$(_rf start -d --orch-kind fleet --purpose p "$RF_PROJ")"
    [[ "$(_rf_field "$out" role)" == orchestrator ]] || fail "--orch-kind alone must imply orchestrator: $out"
    echo "ok: --orch-kind implies the orchestrator role"
}

test_role_worker_with_orch_kind_exits_64() {
    _rf_setup rp10 '{}'
    local out rc=0
    out="$(_rf start -d --role worker --orch-kind repo --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "worker with --orch-kind must exit 64, got $rc: $out"
    echo "ok: --role worker with --orch-kind exits 64"
}

test_shortcut_role_and_kind_resolve_on_at_launch() {
    _rf_setup rp11 '{"mgr":{"dir":"@P@","role":"orchestrator","orch_kind":"fleet"},"wk":{"dir":"@P@","role":"worker"}}'
    local out
    out="$(_rf start -d --purpose p @mgr)"
    [[ "$(_rf_field "$out" role)" == orchestrator && "$(_rf_field "$out" orch_kind)" == fleet ]] || fail "@mgr role/kind: $out"
    out="$(_rf start -d --purpose p @wk)"
    [[ "$(_rf_field "$out" role)" == worker ]] || fail "@wk role: $out"
    echo "ok: an explicit @key launch takes the shortcut's role and kind"
}

test_shortcut_orch_kind_without_role_is_orchestrator() {
    _rf_setup rp12 '{"k":{"dir":"@P@","orch_kind":"repo"}}'
    local out
    out="$(_rf start -d --purpose p @k)"
    [[ "$(_rf_field "$out" role)" == orchestrator && "$(_rf_field "$out" orch_kind)" == repo ]] || fail "orch_kind alone: $out"
    echo "ok: orch_kind without role is a known orchestrator"
}

test_shortcut_invalid_role_exits_64_naming_key() {
    _rf_setup rp13 '{"bad":{"dir":"@P@","role":"boss"},"bad2":{"dir":"@P@","orch_kind":"king"}}'
    local out rc=0
    out="$(_rf start -d --purpose p @bad)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "invalid role must exit 64, got $rc: $out"
    assert_contains "$out" 'shortcut @bad: invalid role "boss"'
    rc=0
    out="$(_rf start -d --purpose p @bad2)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "invalid orch_kind must exit 64, got $rc: $out"
    assert_contains "$out" 'shortcut @bad2: invalid orch_kind "king"'
    assert_not_contains "$(cat "$RF_LOG")" "new-session"
    echo "ok: an invalid shortcut role or kind exits 64 naming the key"
}

test_orch_kind_flag_overrides_shortcut_kind() {
    _rf_setup rp14 '{"k":{"dir":"@P@","role":"orchestrator","orch_kind":"repo"}}'
    local out
    out="$(_rf start -d --orch-kind fleet --purpose p @k)"
    [[ "$(_rf_field "$out" orch_kind)" == fleet ]] || fail "flag must win over the shortcut kind: $out"
    assert_contains "$out" "flags override shortcut @k"
    echo "ok: --orch-kind wins over the shortcut and says so"
}

test_dir_launch_never_inherits_shortcut_role() {
    _rf_setup rp15 '{"plain":{"dir":"@P@","role":"orchestrator","orch_kind":"fleet"}}'
    local out
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    [[ "$(_rf_field "$out" role)" == worker ]] || fail "a dir launch is a worker: $out"
    assert_not_contains "$out" "CCTRL_SESSION=TMUX--ms--plain"
    echo "ok: a dir launch never inherits a shortcut's role"
}

test_dir_launch_with_orch_key_and_plain_key_uses_plain_key() {
    _rf_setup rp16 '{"orch-x":{"dir":"@P@"},"plainkey":{"dir":"@P@"}}'
    local out
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--plainkey"
    echo "ok: a dir with an orch-* key and a plain key is named from the plain key"
}

test_dir_launch_with_only_orch_key_uses_basename() {
    _rf_setup rp17 '{"ORCH-x":{"dir":"@P@"}}'
    local out
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--rf-rp17-proj"
    echo "ok: a dir with only an orch-* key falls back to the dir basename"
}

test_dir_launch_matches_stored_dir_with_trailing_slash() {
    _rf_setup rp18 '{"slashy":{"dir":"@P@/"}}'
    local out
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--slashy"
    echo "ok: a stored dir with a trailing slash still matches"
}

test_dir_launch_skips_role_shortcut_without_legacy_prefix() {
    _rf_setup rp19 '{"boss":{"dir":"@P@","role":"orchestrator"},"kinded":{"dir":"@P@","orch_kind":"repo"}}'
    local out
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--rf-rp19-proj"
    echo "ok: an orchestrator shortcut is skipped by role, not only by prefix"
}

test_legacy_prefixed_key_with_worker_role_is_adopted() {
    _rf_setup rp20 '{"fm-w":{"dir":"@P@","role":"worker"}}'
    local out
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--fm-w"
    [[ "$(_rf_field "$out" role)" == worker ]] || fail "adopted key must stay a worker: $out"
    echo "ok: a legacy-prefixed key with role worker is adopted by a dir launch"
}

test_no_env_var_supplies_role_or_kind() {
    _rf_setup rp21 '{}'
    local out
    out="$(CCTRL_ROLE=orchestrator CCTRL_ORCH_KIND=fleet CCTRL_SESSION_ROLE=orchestrator CCTRL_SESSION_ORCH_KIND=fleet \
        _rf start -d --purpose p "$RF_PROJ")"
    [[ "$(_rf_field "$out" role)" == worker ]] || fail "no env var may supply a role: $out"
    echo "ok: no environment variable supplies a role or kind"
}

test_shortcut_add_preserves_role_fields() {
    _rf_setup rp22 '{"k":{"dir":"/old","role":"orchestrator","orch_kind":"repo"}}'
    _rf @add k /new --profile personal >/dev/null
    local got
    got="$(jq -c '.k | [.dir,.role,.orch_kind]' "$RF_COPY/data/shortcuts.json")"
    [[ "$got" == '["/new","orchestrator","repo"]' ]] || fail "@add must keep role fields, got $got"
    echo "ok: @add keeps an existing entry's role and orch_kind"
}

test_shortcut_add_role_flags_set_and_clear() {
    _rf_setup rp23 '{}'
    _rf @add k /d --role orchestrator --orch-kind fleet >/dev/null
    [[ "$(jq -c '.k | [.role,.orch_kind]' "$RF_COPY/data/shortcuts.json")" == '["orchestrator","fleet"]' ]] || fail "set failed"
    _rf @add k /d --role worker >/dev/null
    [[ "$(jq -c '.k | [.role,.orch_kind]' "$RF_COPY/data/shortcuts.json")" == '["worker",null]' ]] || fail "--role worker must drop the kind"
    local out rc=0
    out="$(_rf @add k /d --role worker --orch-kind repo)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "worker + kind must exit 64, got $rc: $out"
    rc=0
    out="$(_rf @add k /d --role boss)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "invalid role must exit 64, got $rc: $out"
    echo "ok: @add --role/--orch-kind set, clear and validate"
}

test_ask_a1_role_orchestrator_without_kind_exits_78() {
    _rf_setup a1 '{}'
    local before out rc=0
    before="$(_rf_records)"
    out="$(_rf start -d --role orchestrator --purpose p "$RF_PROJ")" || rc=$?
    _assert_ask_78 "$out" "$rc"
    [[ "$(_rf_records)" == "$before" ]] || fail "a refused launch must write no record"
    echo "ok: A1 --role orchestrator without a kind exits 78"
}

test_ask_a2_shortcut_role_without_kind_exits_78() {
    _rf_setup a2 '{"k":{"dir":"@P@","role":"orchestrator"}}'
    local out rc=0
    out="$(_rf start -d --purpose p @k)" || rc=$?
    _assert_ask_78 "$out" "$rc"
    assert_contains "$out" "cctrl @add k"
    echo "ok: A2 a shortcut with role orchestrator and no kind exits 78"
}

test_ask_a3_legacy_fm_and_orch_keys_without_role_exit_78() {
    _rf_setup a3 '{"fm-k":{"dir":"@P@"},"orch-k":{"dir":"@P@"},"FM-Upper":{"dir":"@P@"}}'
    local out rc key
    for key in fm-k orch-k FM-Upper; do
        rc=0
        out="$(_rf start -d --purpose p "@$key")" || rc=$?
        _assert_ask_78 "$out" "$rc"
    done
    echo "ok: A3 role-less fm-* and orch-* keys (any case) exit 78"
}

test_ask_a4_set_role_orchestrator_without_kind_exits_78() {
    _rf_setup a4 '{}'
    local out rc=0
    out="$(TMUX_FAKE_HAS_SESSION=TMUX--ms--x _rf session set-role TMUX--ms--x orchestrator)" || rc=$?
    [[ "$rc" -eq 78 ]] || fail "set-role orchestrator without a kind must exit 78, got $rc: $out"
    [[ "$(head -n 1 <<< "$out")" == "cctrl: needs-user-decision: orchestrator-kind" ]] || fail "marker line: $out"
    assert_not_contains "$(cat "$RF_LOG")" "@cctrl_role"
    echo "ok: A4 set-role orchestrator without a kind exits 78"
}

test_ask_a5_shortcut_add_orchestrator_without_kind_exits_78() {
    _rf_setup a5 '{}'
    local out rc=0
    out="$(_rf @add k /d --role orchestrator)" || rc=$?
    [[ "$rc" -eq 78 ]] || fail "@add --role orchestrator without a kind must exit 78, got $rc: $out"
    [[ "$(head -n 1 <<< "$out")" == "cctrl: needs-user-decision: orchestrator-kind" ]] || fail "marker line: $out"
    [[ "$(jq 'length' "$RF_COPY/data/shortcuts.json")" == 0 ]] || fail "nothing may be written"
    echo "ok: A5 @add --role orchestrator without a kind exits 78"
}

test_non_interactive_never_reads_stdin() {
    _rf_setup nostdin '{}'
    local out
    out="$(printf '1\n' | { PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" 2>&1; echo "RC=$?"; echo "LEFT=$(cat)"; })"
    assert_contains "$out" "RC=78"
    assert_contains "$out" "LEFT=1"
    echo "ok: the non-interactive refusal leaves stdin unread"
}

test_no_input_flag_and_env_force_78_on_pty() {
    _rf_setup noinput '{}'
    local rc=0 out_file="$TMPDIR/noinput.out"
    run_with_pty_input $'1\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_NO_INPUT=1 \
        "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 78 ]] || fail "CCTRL_NO_INPUT=1 must refuse on a pty, got $rc: $(cat "$out_file")"
    rc=0
    run_with_pty_input $'1\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms \
        "$RF_COPY/cctrl" start -d --role orchestrator --no-input --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 78 ]] || fail "--no-input must refuse on a pty, got $rc: $(cat "$out_file")"
    assert_not_contains "$(cat "$out_file")" "Which kind of orchestrator"
    echo "ok: --no-input and CCTRL_NO_INPUT force the non-interactive answer on a pty"
}

test_agent_env_markers_force_78_on_pty() {
    _rf_setup markers '{}'
    local rc out_file="$TMPDIR/markers.out" marker
    for marker in CCTRL_TMUX_CONTEXT=1 CCTRL_SESSION_KIND=tmux CCTRL_SESSION_KIND=foreground CLAUDECODE=1; do
        rc=0
        run_with_pty_input $'1\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms "$marker" \
            "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
        [[ "$rc" -eq 78 ]] || fail "$marker must force the non-interactive answer, got $rc: $(cat "$out_file")"
        assert_not_contains "$(cat "$out_file")" "Which kind of orchestrator"
    done
    echo "ok: agent environment markers force exit 78 even on a pty"
}

test_ask_tty_accepts_fleet() {
    _rf_setup ttyfleet '{}'
    local rc=0 out_file="$TMPDIR/ttyfleet.out"
    run_with_pty_input $'1\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never \
        "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "answering 1 must launch, got $rc: $(cat "$out_file")"
    assert_contains "$(cat "$out_file")" "Which kind of orchestrator"
    local out
    out="$(tr -d '\r' < "$out_file")"
    [[ "$(_rf_field "$out" orch_kind)" == fleet ]] || fail "answer 1 must record fleet: $out"
    echo "ok: the tty ask accepts 1 = fleet"
}

test_ask_tty_accepts_repo() {
    _rf_setup ttyrepo '{}'
    local rc=0 out_file="$TMPDIR/ttyrepo.out"
    run_with_pty_input $'repo\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never \
        "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "answering repo must launch, got $rc: $(cat "$out_file")"
    local out
    out="$(tr -d '\r' < "$out_file")"
    [[ "$(_rf_field "$out" orch_kind)" == repo ]] || fail "answer repo must record repo: $out"
    echo "ok: the tty ask accepts repo"
}

test_ask_tty_prompts_when_stdout_is_captured() {
    _rf_setup ttycap '{}'
    local rc=0 out_file="$TMPDIR/ttycap.out"
    run_with_pty_input $'2\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never \
        bash -c 'out="$("$1" start -d --role orchestrator --purpose p "$2")"; echo "CAPTURED=$out"' _ "$RF_COPY/cctrl" "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a captured stdout must still prompt on the tty, got $rc: $(cat "$out_file")"
    assert_contains "$(cat "$out_file")" "Which kind of orchestrator"
    assert_contains "$(cat "$out_file")" "CCTRL_SESSION=TMUX--ms--orch-rf-ttycap-proj"
    echo "ok: the tty ask works when stdout is captured"
}

test_ask_tty_three_invalid_answers_exit_78() {
    _rf_setup ttybad '{}'
    local rc=0 out_file="$TMPDIR/ttybad.out"
    run_with_pty_input $'x\ny\nz\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_ASK_TIMEOUT=5 \
        "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 78 ]] || fail "three invalid answers must exit 78, got $rc: $(cat "$out_file")"
    assert_not_contains "$(cat "$RF_LOG")" "new-session"
    echo "ok: three invalid tty answers exit 78"
}

test_ask_tty_read_timeout_exits_78() {
    _rf_setup ttyto '{}'
    local rc=0 out_file="$TMPDIR/ttyto.out"
    run_with_pty_input "" env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_ASK_TIMEOUT=1 \
        "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 78 ]] || fail "an ask timeout must exit 78, got $rc: $(cat "$out_file")"
    echo "ok: the tty ask times out to exit 78"
}

test_ask_tty_abort_exits_78_nothing_launched() {
    _rf_setup ttyq '{}'
    local rc=0 out_file="$TMPDIR/ttyq.out" before
    before="$(_rf_records)"
    run_with_pty_input $'q\n' env PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms \
        "$RF_COPY/cctrl" start -d --role orchestrator --purpose p "$RF_PROJ" > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 78 ]] || fail "q must exit 78, got $rc: $(cat "$out_file")"
    assert_not_contains "$(cat "$RF_LOG")" "new-session"
    [[ "$(_rf_records)" == "$before" ]] || fail "an aborted ask must write no record"
    echo "ok: q aborts with exit 78 and launches nothing"
}

# Remote preflight. The fake ssh answers the hidden `_role-resolve` call from
# SSH_PRE_RC / SSH_PRE_OUT / SSH_PRE_ERR and exits 0 for everything else.
_make_fake_ssh_role() {
    cat > "$1" <<'SH'
#!/usr/bin/env bash
{
    printf 'SSH'
    for arg in "$@"; do printf ' %q' "$arg"; done
    printf '\n'
} >> "${SSH_LOG:?}"
if [[ "$*" == *_role-resolve* ]]; then
    [[ -n "${SSH_PRE_OUT:-}" ]] && printf '%s\n' "$SSH_PRE_OUT"
    [[ -n "${SSH_PRE_ERR:-}" ]] && printf '%s\n' "$SSH_PRE_ERR" >&2
    exit "${SSH_PRE_RC:-0}"
fi
exit 0
SH
    chmod +x "$1"
}

_remote_role_fixture() {
    _make_fake_ssh_role "$TMPDIR/ssh"
    RR_COPY="$TMPDIR/rr-$1-copy"; RR_LOG="$TMPDIR/rr-$1-ssh.log"; RR_PROJ="$TMPDIR/rr-$1-proj"
    mkdir -p "$RR_COPY/data" "$RR_PROJ"
    cp "$ROOT/cctrl" "$RR_COPY/cctrl"; chmod +x "$RR_COPY/cctrl"
    printf '{"ms":{"hostname":"example.invalid","user":"tester"}}\n' > "$RR_COPY/data/hosts.json"
    printf '{"k":{"dir":"%s","role":"orchestrator"}}\n' "$RR_PROJ" > "$RR_COPY/data/shortcuts.json"
    : > "$RR_LOG"
}

_remote_role() {
    # stdin /dev/null, stderr merged; run through a `--host ms` alias
    PATH="$TMPDIR:$PATH" SSH_LOG="$RR_LOG" CCTRL_PURPOSE_PROMPT=never "$RR_COPY/cctrl" --host ms "$@" </dev/null 2>&1
}

test_remote_preflight_forwards_resolved_role_and_kind() {
    _remote_role_fixture fwd
    local out rc=0 last
    out="$(SSH_PRE_OUT='role=orchestrator orch_kind=repo' _remote_role @k)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "remote launch failed: $out"
    [[ "$(grep -c '_role-resolve' "$RR_LOG")" -eq 1 ]] || fail "expected one preflight call: $(cat "$RR_LOG")"
    last="$(tail -n 1 "$RR_LOG")"
    assert_contains "$last" "--role\\ orchestrator\\ --orch-kind\\ repo"
    assert_not_contains "$last" "_role-resolve"
    echo "ok: the remote preflight result is forwarded as explicit flags"
}

test_remote_ambiguous_prompts_locally_and_forwards_kind() {
    _remote_role_fixture ask
    local rc=0 out_file="$TMPDIR/rr-ask.out"
    run_with_pty_input $'2\n' env PATH="$TMPDIR:$PATH" SSH_LOG="$RR_LOG" CCTRL_PURPOSE_PROMPT=never \
        SSH_PRE_RC=78 SSH_PRE_ERR='Cannot tell which kind of orchestrator this is: shortcut @k is an orchestrator with no orch_kind.' \
        "$RR_COPY/cctrl" --host ms @k > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a local answer must launch, got $rc: $(cat "$out_file")"
    assert_contains "$(cat "$out_file")" "Which kind of orchestrator"
    assert_contains "$(tail -n 1 "$RR_LOG")" "--role\\ orchestrator\\ --orch-kind\\ repo"
    echo "ok: an ambiguous remote kind is asked locally and forwarded"
}

test_remote_ambiguous_non_interactive_returns_78_with_message() {
    _remote_role_fixture noni
    local out rc=0
    out="$(SSH_PRE_RC=78 SSH_PRE_ERR=$'cctrl: needs-user-decision: orchestrator-kind\nCannot tell which kind of orchestrator this is: x.' _remote_role @k)" || rc=$?
    [[ "$rc" -eq 78 ]] || fail "expected 78, got $rc: $out"
    [[ "$(head -n 1 <<< "$out")" == "cctrl: needs-user-decision: orchestrator-kind" ]] || fail "remote stderr must be relayed first: $out"
    [[ "$(grep -vc '_role-resolve' "$RR_LOG")" -eq 0 ]] || fail "nothing may be launched: $(cat "$RR_LOG")"
    echo "ok: a non-interactive remote ambiguity returns 78 with the remote message"
}

test_remote_sets_no_input_on_remote_side() {
    _remote_role_fixture noin
    SSH_PRE_OUT='role=worker orch_kind=-' _remote_role @k >/dev/null || true
    assert_contains "$(tail -n 1 "$RR_LOG")" "CCTRL_NO_INPUT=1"
    assert_contains "$(head -n 1 "$RR_LOG")" "CCTRL_NO_INPUT=1"
    echo "ok: remote tmux launches run with CCTRL_NO_INPUT=1"
}

test_remote_old_cctrl_with_role_flags_exits_69() {
    _remote_role_fixture old
    local out rc=0
    out="$(SSH_PRE_RC=1 _remote_role start -d --orch-kind repo "$RR_PROJ")" || rc=$?
    [[ "$rc" -eq 69 ]] || fail "an old remote with role flags must exit 69, got $rc: $out"
    rc=0
    : > "$RR_LOG"
    out="$(SSH_PRE_RC=1 _remote_role @k)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "an old remote without role flags launches unchanged, got $rc: $out"
    assert_not_contains "$(tail -n 1 "$RR_LOG")" "--role"
    echo "ok: an old remote cctrl with role flags exits 69"
}

test_remote_dir_launch_without_role_flags_skips_preflight() {
    _remote_role_fixture skip
    _remote_role start -d "$RR_PROJ" >/dev/null || true
    assert_not_contains "$(cat "$RR_LOG")" "_role-resolve"
    echo "ok: a remote dir launch without role flags skips the preflight"
}

test_remote_preflight_exit_0_without_role_line_launches_unchanged() {
    _remote_role_fixture noline
    _remote_role @k >/dev/null || true
    assert_not_contains "$(tail -n 1 "$RR_LOG")" "--role"
    echo "ok: a preflight with no role= line launches unchanged"
}

test_remote_preflight_66_falls_through_to_launch() {
    _remote_role_fixture f66
    local rc=0
    SSH_PRE_RC=66 _remote_role @k >/dev/null || rc=$?
    [[ "$rc" -eq 0 ]] || fail "66 must fall through to the launch, got $rc"
    assert_not_contains "$(tail -n 1 "$RR_LOG")" "_role-resolve"
    echo "ok: preflight 66 falls through to the real launch"
}

test_remote_foreground_skips_preflight_and_role_flags() {
    _remote_role_fixture fg
    local out rc=0
    out="$(SSH_PRE_OUT='role=orchestrator orch_kind=repo' _remote_role start --foreground @k)" || rc=$?
    [[ "$(grep -c '_role-resolve' "$RR_LOG")" -eq 0 ]] || fail "foreground must not preflight: $(cat "$RR_LOG")"
    assert_not_contains "$(cat "$RR_LOG")" "--role"
    : > "$RR_LOG"
    out="$(SSH_PRE_OUT='role=orchestrator orch_kind=repo' _remote_role start --no-tmux @k)" || rc=$?
    [[ "$(grep -c '_role-resolve' "$RR_LOG")" -eq 0 ]] || fail "--no-tmux must not preflight: $(cat "$RR_LOG")"
    assert_not_contains "$(cat "$RR_LOG")" "--role"
    echo "ok: remote --foreground/--no-tmux skips the preflight and forwards no role flags"
}

test_remote_preflight_other_exit_code_is_relayed() {
    _remote_role_fixture other
    local out rc=0
    out="$(SSH_PRE_RC=127 SSH_PRE_ERR='cctrl: command not found' _remote_role @k)" || rc=$?
    [[ "$rc" -eq 127 ]] || fail "127 must be relayed, got $rc: $out"
    assert_contains "$out" "command not found"
    echo "ok: any other preflight exit code is relayed"
}

test_set_role_updates_live_session_and_keeps_label() {
    _rf_setup sr1 '{}'
    local out sess before after rc=0
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    before="$(session_record_json "$sess" | jq -c '[.display_label,.purpose,.name]')"
    out="$(TMUX_FAKE_HAS_SESSION="$sess" _rf session set-role "$sess" orchestrator --orch-kind fleet)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "set-role failed: $out"
    assert_contains "$out" "role=orchestrator orch_kind=fleet"
    after="$(session_record_json "$sess" | jq -c '[.display_label,.purpose,.name]')"
    [[ "$before" == "$after" ]] || fail "set-role must not touch label, purpose or name: $before -> $after"
    [[ "$(session_record_json "$sess" | jq -r '.role + "/" + .orch_kind')" == orchestrator/fleet ]] || fail "record not updated"
    assert_contains "$(cat "$RF_LOG")" "@cctrl_role orchestrator"
    assert_not_contains "$(cat "$RF_LOG")" "rename-session"
    echo "ok: set-role tags a live session without touching its label"
}

test_set_role_on_provisional_record() {
    _rf_setup sr2 '{}'
    local out sess
    out="$(_rf start -d --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    [[ "$(session_record_json "$sess" | jq -r '.lifecycle_state')" == provisional ]] || fail "fixture must be a provisional record"
    out="$(TMUX_FAKE_HAS_SESSION="$sess" _rf session set-role "$sess" worker)"
    assert_contains "$out" "record + tmux options"
    [[ "$(session_record_json "$sess" | jq -r '.role')" == worker ]] || fail "provisional record not updated: $out"
    echo "ok: set-role updates a provisional launch record"
}

test_set_role_clear_removes_fields() {
    _rf_setup sr3 '{}'
    local out sess
    out="$(_rf start -d --orch-kind repo --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    out="$(TMUX_FAKE_HAS_SESSION="$sess" _rf session set-role "$sess" --clear)"
    assert_contains "$out" "role cleared"
    [[ -z "$(session_record_json "$sess" | jq -r '.role // empty')" ]] || fail "role must be cleared"
    [[ -z "$(session_record_json "$sess" | jq -r '.orch_kind // empty')" ]] || fail "kind must be cleared"
    assert_contains "$(cat "$RF_LOG")" "-u @cctrl_role"
    echo "ok: set-role --clear removes role, kind and tmux options"
}

test_relaunch_with_new_role_replaces_recorded_role() {
    _rf_setup relaunch '{}'
    local out sess first
    out="$(_rf start -d --role worker -r conv-relaunch-1 --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"; first="$sess"
    [[ "$(session_record_json "$sess" | jq -r '.role')" == worker ]] || fail "first launch: $out"
    out="$(_rf start -d --orch-kind repo -r conv-relaunch-1 --purpose p "$RF_PROJ")"
    # One record per conversation: it keeps the first launch's tmux name.
    [[ "$(session_record_json "$first" | jq -r '.role + "/" + .orch_kind')" == orchestrator/repo ]] \
        || fail "a relaunch with a new role must replace the recorded one: $(session_record_json "$first")"
    echo "ok: a relaunch with a new role replaces the recorded role"
}

test_roleless_relaunch_keeps_recorded_role_and_kind() {
    _rf_setup keeprole '{}'
    local out sess first
    out="$(_rf start -d --role orchestrator --orch-kind repo -r conv-keep-1 --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"; first="$sess"
    [[ "$(session_record_json "$sess" | jq -r '.role + "/" + .orch_kind')" == orchestrator/repo ]] || fail "first launch: $out"
    out="$(_rf start -d -r conv-keep-1 --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    [[ "$(session_record_json "$sess" | jq -r '.role + "/" + .orch_kind')" == orchestrator/repo ]] \
        || fail "a role-less relaunch must keep the recorded role: $(session_record_json "$sess")"
    out="$(_rf start -d --role worker -r conv-keep-1 --purpose p "$RF_PROJ")"
    [[ "$(session_record_json "$first" | jq -r '.role + "/" + (.orch_kind // "")')" == worker/ ]] \
        || fail "an explicit --role worker must win and clear the kind: $(session_record_json "$first")"
    echo "ok: a role-less relaunch keeps the recorded role and kind; an explicit flag wins"
}

test_resume_keeps_recorded_label() {
    _rf_setup keeplabel '{}'
    export CCTRL_TITLE_MODE=heuristic
    local out repo="${RF_PROJ##*/}"
    # No recorded label yet: the prompt still names the session.
    out="$(_rf start -d --agent claude -r conv-keeplabel-0 -m "fix the login bug" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "$repo: fix the login bug" ]] || fail "unrecorded resume: $(_rf_field "$out" purpose)"
    out="$(_rf start -d --agent claude -r conv-keeplabel-1 -n "my label" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "my label" ]] || fail "seed launch: $out"
    : > "$RF_LOG"
    out="$(_rf start -d --agent claude -r conv-keeplabel-1 -m "orch: your session ended unexpectedly" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "my label" ]] || fail "-m replaced the recorded label: $(_rf_field "$out" purpose)"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" 'CCTRL_SESSION_PURPOSE=my\ label'
    out="$(_rf start -d --agent claude -r conv-keeplabel-1 "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "my label" ]] || fail "a bare resume replaced the recorded label: $(_rf_field "$out" purpose)"
    out="$(_rf start -d --agent claude -r conv-keeplabel-1 -n "explicit" -m "other words" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "explicit" ]] || fail "an explicit -n must win: $(_rf_field "$out" purpose)"
    # An orchestrator keeps its own label too; a resume that changes the role
    # takes the label of the new role.
    out="$(_rf start -d --agent claude --orch-kind repo -r conv-keeplabel-2 -n "release train" "$RF_PROJ")"
    out="$(_rf start -d --agent claude -r conv-keeplabel-2 -m "carry on" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "★ release train" ]] || fail "orchestrator label: $(_rf_field "$out" purpose)"
    out="$(_rf start -d --agent claude --orch-kind repo -r conv-keeplabel-1 "$RF_PROJ")"
    # It runs under the name conv-keeplabel-2 is recorded for, so read by id.
    [[ "$(_rf_record_purpose conv-keeplabel-1)" == "★ orchestrator: $repo" ]] || fail "role change: $(_rf_record_purpose conv-keeplabel-1)"
    [[ "$(_rf_record_purpose conv-keeplabel-2)" == "★ release train" ]] || fail "the other record was relabelled: $(_rf_record_purpose conv-keeplabel-2)"
    echo "ok: a resume keeps the recorded label; -n wins; no record falls back to the prompt"
}

test_remote_resume_injects_no_purpose() {
    _remote_role_fixture rpur
    local args last want
    # A resume, in every spelling the launch parser accepts, gets no purpose.
    while IFS= read -r args; do
        [[ -n "$args" ]] || continue
        : > "$RR_LOG"
        # shellcheck disable=SC2086 # the line is a word list
        _remote_role start $args >/dev/null || true
        last="$(tail -n 1 "$RR_LOG")"
        assert_contains "$last" "cctrl\\ start"
        assert_not_contains "$last" "--purpose"
    done <<EOF
-d -r conv-x -m hello $RR_PROJ
-d -r conv-x $RR_PROJ
-d $RR_PROJ -r conv-x
-d $RR_PROJ --resume conv-x
-d $RR_PROJ --resume=conv-xyz1
-d $RR_PROJ -r=conv-xyz1
-d $RR_PROJ -c
-d $RR_PROJ --continue
-r conv-x $RR_PROJ
-d $RR_PROJ -n mine
-d $RR_PROJ --name mine -m hello
-d $RR_PROJ -n mine -r conv-x
EOF
    : > "$RR_LOG"
    _remote_role start -d "$RR_PROJ" -n mine >/dev/null || true
    assert_contains "$(tail -n 1 "$RR_LOG")" "-n\\ mine"
    # An ordinary launch keeps the injected default. A tmux id given as -n is
    # no label, a -r after -- is prompt text, and a typed --purpose passes.
    while IFS='|' read -r args want; do
        : > "$RR_LOG"
        # shellcheck disable=SC2086 # the line is a word list
        _remote_role start $args >/dev/null || true
        assert_contains "$(tail -n 1 "$RR_LOG")" "--purpose\\ $want"
    done <<EOF
-d $RR_PROJ|${RR_PROJ##*/}
-d $RR_PROJ -m hello|hello
-d $RR_PROJ -n TMUX--ms--x|${RR_PROJ##*/}
-d $RR_PROJ -m hello -- -r x|hello
-d $RR_PROJ -r conv-x --purpose typed|typed
EOF
    # @key: a worker default from the preflight is not forwarded on a resume,
    # so the remote keeps the role and label of the conversation's record.
    : > "$RR_LOG"
    SSH_PRE_OUT='role=worker orch_kind=-' _remote_role @k -r conv-x >/dev/null || true
    last="$(tail -n 1 "$RR_LOG")"
    assert_not_contains "$last" "--purpose"
    assert_not_contains "$last" "--role"
    echo "ok: a remote resume or an explicit -n gets no injected purpose; a new launch still does"
}

test_remote_resume_keeps_recorded_label() {
    # The fake ssh runs the forwarded command, so the remote side is a real cctrl.
    _rf_setup rkeep '{}'
    export CCTRL_TITLE_MODE=heuristic
    printf '{"ms":{"hostname":"example.invalid","user":"tester"}}\n' > "$RF_COPY/data/hosts.json"
    cat > "$TMPDIR/ssh" <<'SH'
#!/usr/bin/env bash
cmd="${@: -1}"
PATH="$RKEEP_COPY:$PATH" exec bash -c "${cmd#*; }"
SH
    chmod +x "$TMPDIR/ssh"
    local out args
    # The attach after the launch finds no real session here; only the launch counts.
    _rrk() { RKEEP_COPY="$RF_COPY" _rf --host ms start -d --agent claude -r conv-rkeep-1 "$@" || true; }
    out="$(_rf start -d --agent claude -r conv-rkeep-1 -n "my label" "$RF_PROJ")"
    [[ "$(_rf_field "$out" purpose)" == "my label" ]] || fail "seed launch: $out"
    for args in "your session ended" ""; do
        : > "$RF_LOG"
        out="$(_rrk ${args:+-m "$args"} "$RF_PROJ")"
        assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" 'CCTRL_SESSION_PURPOSE=my\ label'
        [[ "$(_rf_record_purpose conv-rkeep-1)" == "my label" ]] || fail "a remote resume replaced the recorded label (-m '$args'): $out"
    done
    out="$(_rrk -n "typed" -m "other words" "$RF_PROJ")"
    [[ "$(_rf_record_purpose conv-rkeep-1)" == "typed" ]] || fail "an explicit -n must win over --host: $(_rf_record_purpose conv-rkeep-1)"
    echo "ok: a resume through --host keeps the recorded label and an explicit -n wins"
}

_rf_record_purpose() {
    # args: conversation id -> the purpose in its canonical record
    local f
    for f in "$CCTRL_SESSION_METADATA_DIR"/task-*.json; do
        jq -r --arg id "$1" 'select(.provider_task_id == $id) | .purpose // empty' "$f"
    done
}

test_replayed_resume_stores_no_label() {
    # Restore and realign pass --purpose from a snapshot or an old row. It
    # names the launch but is not a person's choice, so the record keeps its own.
    _rf_setup rplay '{}'
    local out replay
    out="$(_rf start -d --agent claude -r conv-rplay-1 -n "my label" "$RF_PROJ")"
    for replay in restore realign; do
        out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never CCTRL_NO_MAIN=1 \
            "$BASH" -c 'source "$0"; _CCTRL_REPLAY="$1"; shift; _launch_detached "$@"' "$RF_COPY/cctrl" "$replay" \
            -d "$RF_PROJ" --agent claude -r conv-rplay-1 --purpose "restored task" </dev/null 2>&1)" || fail "$replay launch failed: $out"
        [[ "$(_rf_record_purpose conv-rplay-1)" == "my label" ]] || fail "$replay stored a replayed label: $(_rf_record_purpose conv-rplay-1)"
    done
    echo "ok: restore and realign never store their replayed label"
}

test_resume_fleet_kind_drops_handover_label() {
    _rf_setup handover '{}'
    local out hand="☆ fleet manager (claude), handing over"
    out="$(_rf start -d --agent claude --orch-kind fleet -r conv-hand-1 -n "$hand" "$RF_PROJ")"
    [[ "$(_rf_record_purpose conv-hand-1)" == "$hand" ]] || fail "seed launch: $out"
    : > "$RF_LOG"
    out="$(_rf start -d --agent claude --orch-kind fleet -r conv-hand-1 "$RF_PROJ")"
    [[ "$(_rf_record_purpose conv-hand-1)" == "★★ fleet manager (claude)" ]] || fail "the handover label came back: $(_rf_record_purpose conv-hand-1)"
    assert_not_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "handing"
    # A label a person chose for the manager still stays.
    out="$(_rf start -d --agent claude --orch-kind fleet -r conv-hand-1 -n "night shift" "$RF_PROJ")"
    out="$(_rf start -d --agent claude --orch-kind fleet -r conv-hand-1 "$RF_PROJ")"
    [[ "$(_rf_record_purpose conv-hand-1)" == "★★ night shift" ]] || fail "custom fleet label: $(_rf_record_purpose conv-hand-1)"
    echo "ok: a resume with --orch-kind fleet takes the manager label, not the handover one"
}

_dslot_fixture() {
    # args: tag. Conversation conv-TAG-a is recorded under TMUX--ms--work as
    # "label A"; another live session holds that name, so a resume of A runs
    # under TMUX--ms--work--2 while A's record keeps its first name.
    _d10b_fixture "$1" "conv-$1-a" TMUX--ms--work
    jq '.purpose = "label A"' "$RF_REC" > "$RF_REC.tmp" && mv "$RF_REC.tmp" "$RF_REC"
    rm -f "$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' TMUX--ms--work | shasum -a 256 | awk '{print $1}').ref"
    printf '$1:TMUX--ms--work\n' > "$RF_STATE"
}

test_resume_in_another_slot_labels_its_own_record() {
    unset TMUX TMUX_PANE
    _dslot_fixture dslot1
    local out rec digest before
    # Dead session B is recorded under the name A is about to take.
    out="$(_rf start -d --agent claude -r conv-dslot1-b -n "label B" "$RF_PROJ")"
    rec="$(grep -l '"provider_task_id": "conv-dslot1-b"' "$CCTRL_SESSION_METADATA_DIR"/task-*.json)"
    [[ -f "$rec" ]] || fail "seed launch of B: $out"
    jq '.tmux_session = "TMUX--ms--work--2" | .name = .tmux_session' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
    digest="$(printf '%s' TMUX--ms--work--2 | shasum -a 256 | awk '{print $1}')"
    printf '%s\n' "${rec##*/}" > "$CCTRL_SESSION_METADATA_DIR/.session-index-$digest.ref"
    before="$(cksum < "$rec")"
    out="$(TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_STATE="$RF_STATE" _rf start -d --agent claude -r conv-dslot1-a -n "A renamed" "$RF_PROJ")"
    [[ "$(_rf_session "$out")" == TMUX--ms--work--2 ]] || fail "expected TMUX--ms--work--2: $out"
    [[ "$(_rf_record_purpose conv-dslot1-b)" == "label B" ]] || fail "B's record was relabelled: $(_rf_record_purpose conv-dslot1-b)"
    [[ "$(_rf_record_purpose conv-dslot1-a)" == "A renamed" ]] || fail "A's record: $(_rf_record_purpose conv-dslot1-a)"
    [[ "$(cksum < "$rec")" == "$before" ]] || fail "the resume of A changed B's record"
    echo "ok: a resume under a name another conversation is recorded for labels only its own record"
}

test_resume_role_change_labels_its_own_record() {
    unset TMUX TMUX_PANE
    _dslot_fixture dslot2
    local out sess rec before
    # Dead orchestrator B is recorded under the orchestrator name of this repo.
    out="$(_rf start -d --agent claude --orch-kind repo -r conv-dslot2-b -n "AAA" "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    [[ -n "$sess" && "$(_rf_record_purpose conv-dslot2-b)" == "★ AAA" ]] || fail "seed launch of B: $out"
    rec="$(grep -l '"provider_task_id": "conv-dslot2-b"' "$CCTRL_SESSION_METADATA_DIR"/task-*.json)"
    before="$(cksum < "$rec")"
    out="$(TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_STATE="$RF_STATE" _rf start -d --agent claude --orch-kind repo -r conv-dslot2-a "$RF_PROJ")"
    [[ "$(_rf_session "$out")" == "$sess" ]] || fail "expected $sess: $out"
    [[ "$(_rf_record_purpose conv-dslot2-b)" == "★ AAA" ]] || fail "B's record was relabelled: $(_rf_record_purpose conv-dslot2-b)"
    [[ "$(_rf_record_purpose conv-dslot2-a)" == "★ orchestrator: ${RF_PROJ##*/}" ]] || fail "A's record: $(_rf_record_purpose conv-dslot2-a)"
    [[ "$(cksum < "$rec")" == "$before" ]] || fail "the resume of A changed B's record"
    echo "ok: a role change on resume labels only the resumed conversation's record"
}

test_resume_in_unrecorded_slot_stores_the_label() {
    unset TMUX TMUX_PANE
    _dslot_fixture dslot3
    local out
    out="$(TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_STATE="$RF_STATE" _rf start -d --agent claude -r conv-dslot3-a -n "A renamed" "$RF_PROJ")"
    [[ "$(_rf_session "$out")" == TMUX--ms--work--2 ]] || fail "expected TMUX--ms--work--2: $out"
    [[ "$(_rf_record_purpose conv-dslot3-a)" == "A renamed" ]] || fail "the -n label was lost: $(_rf_record_purpose conv-dslot3-a)"
    echo "ok: a resume under a name no record owns still stores its label"
}

_lrec_tmux() {
    # The fake tmux does not run `run-shell`, so a launch never gets a pane
    # start time and stores no pane receipt. Run the probe for real here, with
    # the fake pane pid 12345 mapped to a process that exists.
    mv "$TMPDIR/tmux" "$TMPDIR/tmux-lrec"
    cat > "$TMPDIR/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == run-shell ]]; then bash -c "${2//12345/$$}"; exit $?; fi
exec "${BASH_SOURCE[0]}-lrec" "$@"
SH
    chmod +x "$TMPDIR/tmux"
}
_lrec_file() { grep -l "\"provider_task_id\": \"$1\"" "$CCTRL_SESSION_METADATA_DIR"/task-*.json; }
_lrec_get() { jq -r --arg f "$2" '.[$f] // empty' "$(_lrec_file "$1")"; }
_lrec_byname() { CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_metadata_file "$1"' "$1"; }
_lrec_write() {
    # args: session conversation label agent role kind
    CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_write_metadata "$1" /tmp dir /tmp x "$3" "" cmd "" "$4" "$2" "" "" "" "" "" "" "" "$5" "$6"' "$@" \
        || fail "fixture record for $2 could not be written"
}
_lrec_setup() {
    # args: tag [agent]. Conversation A was first launched as TMUX--ms--TAG and
    # B as TMUX--ms--TAG--2. B ended, A was resumed as TMUX--ms--TAG--2 and is
    # live there, as an older cctrl left it: A's record still has its first
    # name, B's record owns the name A runs under.
    local agent="${2:-claude}"
    _p2_setup "$1" '{}'
    _lrec_tmux
    LR_S="TMUX--ms--$1--2"; LR_A="conv-$1-a"; LR_B="conv-$1-b"
    LR_DIR="$TMPDIR/lrec-$1"; LR_TP="$LR_DIR/projects/fixture/$LR_A.jsonl"
    mkdir -p "$LR_DIR/sessions" "${LR_TP%/*}"
    _lrec_write "TMUX--ms--$1" "$LR_A" "label A" "$agent" orchestrator repo
    _lrec_write "$LR_S" "$LR_B" "label B" "$agent" worker ""
    _lrec_write "$LR_S" "$LR_A" "label A" "$agent" orchestrator repo
    [[ "$(_lrec_get "$LR_A" tmux_session)" == "TMUX--ms--$1" ]] || fail "fixture: A must keep its first name"
    _lrec_live "$LR_A"
    _p2_live "$LR_S"
    LR_B_SUM="$(cksum < "$(_lrec_file "$LR_B")")"
}
_lrec_live() { # args: the conversation id the live Claude reports
    jq -n --arg s "$1" '{pid:12345,status:"busy",name:"x",sessionId:$s}' > "$LR_DIR/sessions/12345.json"
    printf '{"type":"custom-title","customTitle":"label A (%s)","sessionId":"%s"}\n' "$LR_S" "$1" > "${LR_TP%/*}/$1.jsonl"
}
_lrec() {
    TMUX_FAKE_PANE_ID=%9 CCTRL_CLAUDE_SESSIONS_DIR="$LR_DIR/sessions" CCTRL_CLAUDE_PROJECTS_DIR="$LR_DIR/projects" _p2 "$@"
}
_lrec_b_untouched() {
    [[ "$(cksum < "$(_lrec_file "$LR_B")")" == "$LR_B_SUM" ]] \
        || fail "$1 changed the record of another conversation: $(jq -c '[.purpose,.role,.orch_kind,.label_names_known,.pane_id]' "$(_lrec_file "$LR_B")")"
}

test_resume_in_another_slot_writes_its_own_receipt_and_mcp_mode() {
    unset TMUX TMUX_PANE
    _dslot_fixture dslot4
    _lrec_tmux
    local out rec before s=TMUX--ms--work--2
    out="$(_rf start -d --agent claude -r conv-dslot4-b -n "label B" "$RF_PROJ")"
    rec="$(_lrec_file conv-dslot4-b)"
    [[ -f "$rec" ]] || fail "seed launch of B: $out"
    jq --arg s "$s" '.tmux_session = $s | .name = $s' "$rec" > "$rec.tmp" && mv "$rec.tmp" "$rec"
    printf '%s\n' "${rec##*/}" > "$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' "$s" | shasum -a 256 | awk '{print $1}').ref"
    before="$(cksum < "$rec")"
    out="$(TMUX_FAKE_PANE_ID=%9 TMUX_FAKE_PANE_PID=$$ TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_STATE="$RF_STATE" \
        _rf start -d --agent claude --mcp none -r conv-dslot4-a "$RF_PROJ")"
    [[ "$(_rf_session "$out")" == "$s" ]] || fail "expected $s: $out"
    [[ "$(cksum < "$rec")" == "$before" ]] \
        || fail "the resume of A changed B's record: $(jq -c '[.mcp_mode,.pane_id,.pane_pid]' "$rec")"
    [[ "$(_lrec_get conv-dslot4-a mcp_mode)" == none ]] || fail "A's record has no mcp_mode: $out"
    [[ "$(_lrec_get conv-dslot4-a pane_id)/$(_lrec_get conv-dslot4-a pane_pid)" == "%9/$$" ]] || fail "A's record has no pane receipt: $out"
    [[ "$(_lrec_get conv-dslot4-a tmux_session)" == "$s" ]] || fail "A's record does not name the session it runs in"
    # Every lookup by name (session ls, peer, attest, health) now finds A.
    [[ "$(_lrec_byname "$s")" == "$(_lrec_file conv-dslot4-a)" ]] || fail "$s does not resolve to the conversation running in it"
    : > "$RF_STATE"
    out="$(TMUX_FAKE_STATE="$RF_STATE" _rf start -d --agent claude -r conv-dslot4-a "$RF_PROJ")"
    [[ "$(_rf_session "$out")" == "$s" ]] || fail "the next resume must start from the latest name: $out"
    echo "ok: a resume in another slot stores its pane receipt and MCP mode in its own record"
}

test_rename_labels_the_running_conversation() {
    unset TMUX TMUX_PANE
    _lrec_setup lrren
    local out
    out="$(_lrec rename "$LR_S" "new name")" || fail "rename: $out"
    _lrec_b_untouched rename
    [[ "$(_lrec_get "$LR_A" purpose)" == "★ new name" ]] || fail "A's label (with the star of A's role): $(_lrec_get "$LR_A" purpose); $out"
    jq -e 'index("new name") != null and index("label A") != null' <<< "$(_lrec_get "$LR_A" label_names_known)" >/dev/null \
        || fail "A's known names: $(_lrec_get "$LR_A" label_names_known)"
    [[ "$(_lrec_byname "$LR_S")" == "$(_lrec_file "$LR_A")" ]] || fail "after the rename, session ls would still show B's label"
    echo "ok: rename labels the conversation that runs in the session, with its role's star"
}

test_rename_before_the_first_id_uses_the_launch_record() {
    unset TMUX TMUX_PANE
    _lrec_setup lrnoid
    rm -f "$LR_DIR/sessions/12345.json"
    local out
    out="$(_lrec rename "$LR_S" "new name")" || fail "rename: $out"
    _lrec_b_untouched rename
    [[ "$(_lrec_get "$LR_A" purpose)" == "★ new name" ]] || fail "A's label: $(_lrec_get "$LR_A" purpose); $out"
    echo "ok: without a live conversation id, rename uses the record of the last launch in that session"
}

test_set_role_tags_the_running_conversation() {
    unset TMUX TMUX_PANE
    _lrec_setup lrrole
    local out
    out="$(_lrec session set-role "$LR_S" worker)" || fail "set-role: $out"
    _lrec_b_untouched set-role
    assert_contains "$out" "record + tmux options"
    [[ "$(_lrec_get "$LR_A" role)" == worker && -z "$(_lrec_get "$LR_A" orch_kind)" ]] || fail "A's role: $(_lrec_get "$LR_A" role)"
    [[ "$(_lrec_byname "$LR_S")" == "$(_lrec_file "$LR_A")" ]] || fail "after set-role, session ls would still show B's role"
    echo "ok: set-role tags the conversation that runs in the session"
}

test_reconcile_names_updates_the_running_conversation() {
    unset TMUX TMUX_PANE
    _lrec_setup lrrec
    local out sum
    sum="$(cksum < "$(_lrec_file "$LR_A")")"
    out="$(_lrec session reconcile-names --dry-run)" || fail "dry run: $out"
    _lrec_b_untouched "reconcile-names --dry-run"
    [[ "$(cksum < "$(_lrec_file "$LR_A")")" == "$sum" ]] || fail "a dry run wrote A's record"
    _lrec session reconcile-names >/dev/null || fail "baseline run"
    _lrec_b_untouched "the reconcile-names baseline"
    jq -e 'index("label A") != null and index("label B") == null' <<< "$(_lrec_get "$LR_A" label_names_known)" >/dev/null \
        || fail "A's baseline: $(_lrec_get "$LR_A" label_names_known)"
    printf '{"type":"custom-title","customTitle":"typed inside","sessionId":"%s"}\n' "$LR_A" >> "$LR_TP"
    out="$(_lrec session reconcile-names --json)" || fail "pull run: $out"
    _lrec_b_untouched reconcile-names
    [[ "$(jq -r '.details[0].old' <<< "$out")" == "label A" ]] || fail "the old label must be A's: $out"
    [[ "$(_lrec_get "$LR_A" purpose)" == "★ typed inside" ]] || fail "A's label: $(_lrec_get "$LR_A" purpose); $out"
    [[ "$(_lrec_byname "$LR_S")" == "$(_lrec_file "$LR_A")" ]] || fail "after the pull, session ls would still show B's label"
    echo "ok: reconcile-names reads and writes the record of the running conversation"
}

test_unrecorded_live_conversation_touches_no_record() {
    # After /clear or an in-app resume the live id can have no record.
    unset TMUX TMUX_PANE
    _lrec_setup lrclr
    local out a_sum
    _lrec_live conv-lrclr-new
    a_sum="$(cksum < "$(_lrec_file "$LR_A")")"
    out="$(_lrec rename "$LR_S" "new name")" || fail "rename: $out"
    assert_contains "$out" "no cctrl record"
    assert_not_contains "$out" "(metadata"
    out="$(_lrec session set-role "$LR_S" orchestrator --orch-kind repo)" || fail "set-role: $out"
    assert_contains "$out" "tmux options only"
    _lrec session reconcile-names >/dev/null || fail "reconcile-names"
    _lrec_b_untouched "a conversation without a record"
    [[ "$(cksum < "$(_lrec_file "$LR_A")")" == "$a_sum" ]] || fail "A's record changed though A is not running"
    assert_contains "$(cat "$RF_LOG")" "@cctrl_purpose new"
    echo "ok: a live conversation without a record leaves every other record alone and says so"
}

test_codex_rename_labels_the_running_thread() {
    unset TMUX TMUX_PANE
    _lrec_setup lrcx codex
    local out ch="$LR_DIR/codex"
    mkdir -p "$ch/sessions/2026/08/24"
    local t
    for t in "$LR_A" "$LR_B"; do
        printf '{"timestamp":"2026-08-24T10:00:00.000Z","type":"session_meta","payload":{"id":"%s","cwd":"/tmp"}}\n' "$t" \
            > "$ch/sessions/2026/08/24/rollout-2026-08-24T10-00-00-$t.jsonl"
    done
    sqlite3 "$ch/state_5.sqlite" "CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, name TEXT);
        INSERT INTO threads VALUES ('$LR_A','old A','old A'), ('$LR_B','old B','old B');"
    rm -f "$LR_DIR/sessions/12345.json"
    out="$(CODEX_HOME="$ch" _lrec rename "$LR_S" "new name")" || fail "rename: $out"
    _lrec_b_untouched rename
    [[ "$(_lrec_get "$LR_A" purpose)" == "★ new name" ]] || fail "A's label: $(_lrec_get "$LR_A" purpose); $out"
    [[ "$(sqlite3 "$ch/state_5.sqlite" "SELECT title FROM threads WHERE id='$LR_B'")" == "old B" ]] || fail "B's Codex title changed"
    assert_contains "$(sqlite3 "$ch/state_5.sqlite" "SELECT title FROM threads WHERE id='$LR_A'")" "new name"
    echo "ok: a Codex rename labels the record and the title of the thread last launched in the session"
}

test_rename_labels_the_running_conversation_real_tmux() {
    # The same mix-up with real tmux and ps on the suite's private socket.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    _p2_setup lrreal '{}'
    local dir="$TMPDIR/lrec-real" s="TMUX--ms--lrec-real-$$" out i b_sum
    mkdir -p "$dir/sessions"
    LR_A="conv-lrreal-a"; LR_B="conv-lrreal-b"
    _lrec_write "TMUX--ms--lrec-first" "$LR_A" "label A" claude worker ""
    _lrec_write "$s" "$LR_B" "label B" claude worker ""
    b_sum="$(cksum < "$(_lrec_file "$LR_B")")"
    cat > "$dir/pane.sh" <<'SH'
jq -n --argjson p "$$" '{pid:$p,status:"busy",name:"old",sessionId:"conv-lrreal-a"}' > "$1/$$.json.tmp" && mv "$1/$$.json.tmp" "$1/$$.json"
while IFS= read -r line; do :; done
SH
    tmux -f /dev/null new-session -d -s "$s" "exec -a claude '$BASH' '$dir/pane.sh' '$dir/sessions'" || fail "could not start the private tmux session"
    for (( i = 0; i < 100; i++ )); do ls "$dir/sessions"/*.json >/dev/null 2>&1 && break; sleep 0.1; done
    out="$(CCTRL_CLAUDE_SESSIONS_DIR="$dir/sessions" CCTRL_CLAUDE_PROJECTS_DIR="$dir/projects" CCTRL_HOST_PREFIX=ms "$ROOT/cctrl" rename "$s" "real words" 2>&1)" || true
    i="$(tmux list-panes -t "=$s:" -F '#{pane_id}/#{pane_pid}')"
    tmux kill-session -t "=$s" 2>/dev/null || true
    [[ "$(cksum < "$(_lrec_file "$LR_B")")" == "$b_sum" ]] || fail "rename changed the record of another conversation: $out"
    [[ "$(_lrec_get "$LR_A" purpose)" == "real words" ]] || fail "A's label: $(_lrec_get "$LR_A" purpose); $out"
    [[ "$(_lrec_get "$LR_A" tmux_session) $(_lrec_get "$LR_A" pane_id)/$(_lrec_get "$LR_A" pane_pid)" == "$s $i" ]] \
        || fail "A's record must name the pane it runs in ($i): $(_lrec_get "$LR_A" tmux_session) $(_lrec_get "$LR_A" pane_id)"
    echo "ok: with real tmux, rename labels the running conversation and moves its record to that session"
}

_lrr_setup() {
    # args: tag. Sessions on the suite's private real tmux socket, each running
    # a stand-in Claude that reports a conversation id (_lrr_start, _lrr_conv).
    LRR_DIR="$TMPDIR/lrr-$1"; LRR_X="TMUX--ms--$1-x-$$"; LRR_Y="TMUX--ms--$1-y-$$"
    mkdir -p "$LRR_DIR/sessions"
    rm -rf "$CCTRL_SESSION_METADATA_DIR/.fleet-manager-claude.lock"
    cat > "$LRR_DIR/pane.sh" <<'SH'
jq -n --argjson p "$$" --arg s "$2" '{pid:$p,status:"busy",name:"old",sessionId:$s}' > "$1/$$.json.tmp" && mv "$1/$$.json.tmp" "$1/$$.json"
while IFS= read -r line; do :; done
SH
}
_lrr_start() { # args: session conversation
    local i pid
    tmux -f /dev/null new-session -d -s "$1" "exec -a claude '$BASH' '$LRR_DIR/pane.sh' '$LRR_DIR/sessions' '$2'" || fail "could not start the private tmux session $1"
    pid="$(tmux list-panes -t "=$1:" -F '#{pane_pid}')"
    for (( i = 0; i < 100; i++ )); do [[ -f "$LRR_DIR/sessions/$pid.json" ]] && return 0; sleep 0.1; done
    fail "the stand-in Claude in $1 wrote no session file"
}
_lrr_conv() { # args: session conversation -> as after /clear or an in-app resume
    local f
    f="$LRR_DIR/sessions/$(tmux list-panes -t "=$1:" -F '#{pane_pid}').json"
    jq --arg s "$2" '.sessionId = $s' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}
_lrr() {
    CCTRL_CLAUDE_SESSIONS_DIR="$LRR_DIR/sessions" CCTRL_CLAUDE_PROJECTS_DIR="$LRR_DIR/projects" CCTRL_HOST_PREFIX=ms "$ROOT/cctrl" "$@" 2>&1 </dev/null
}
_lrr_split() { # as _lrr, with stdout and stderr in files
    CCTRL_CLAUDE_SESSIONS_DIR="$LRR_DIR/sessions" CCTRL_CLAUDE_PROJECTS_DIR="$LRR_DIR/projects" CCTRL_HOST_PREFIX=ms \
        "$ROOT/cctrl" "$@" > "$LRR_DIR/out" 2> "$LRR_DIR/err" </dev/null
}
_lrr_role() { # args: session [listing flag] -> role/kind as a listing shows it
    _lrr session ls "${2:---json}" | jq -r --arg n "$1" '.[] | select(.name == $n) | (.role // "") + "/" + (.orch_kind // "")'
}
_lrr_end() { tmux kill-session -t "=$LRR_X" 2>/dev/null || true; tmux kill-session -t "=$LRR_Y" 2>/dev/null || true; }

test_fleet_guard_next_step_settles_an_unreadable_record() {
    # The refusal names a check and a command; after that command it is over.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    _lrr_setup lrrbad
    local out rc=0 f
    _lrec_write "$LRR_X" conv-lrrbad-x "label X" claude worker ""
    _lrec_write "$LRR_Y" conv-lrrbad-y "label Y" claude worker ""
    f="$(_lrec_file conv-lrrbad-x)"
    printf '{"schema_version":2,"role":' > "$f"
    _lrr_start "$LRR_X" conv-lrrbad-x
    _lrr_start "$LRR_Y" conv-lrrbad-y
    out="$(_lrr session set-role "$LRR_Y" orchestrator --orch-kind fleet)" || rc=$?
    [[ "$rc" == 65 ]] || fail "an unreadable record read as no fleet manager (rc $rc): $out"
    _guard_unsure_text "$out" tag claude
    assert_contains "$out" "live session $LRR_X cannot be read: $f"
    assert_contains "$out" "cctrl session set-role $LRR_X worker"
    out="$(_lrr session set-role "$LRR_X" worker)" || fail "the named next step: $out"
    out="$(_lrr session set-role "$LRR_Y" orchestrator --orch-kind fleet)" || fail "still refused after the next step: $out"
    _lrr_end
    rm -f "$f"  # later tests share this registry
    echo "ok: the next step named in the refusal settles it"
}

test_fleet_guard_sees_a_role_kept_only_in_tmux_options() {
    # After /clear the live id has no record, so set-role can only write the
    # tmux options. The guard and every listing must read what it wrote.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    _lrr_setup lrropt
    local out rc=0 a_sum
    _lrec_write "$LRR_X" conv-lrropt-a "label A" claude worker ""
    _lrec_write "$LRR_Y" conv-lrropt-y "label Y" claude worker ""
    a_sum="$(cksum < "$(_lrec_file conv-lrropt-a)")"
    _lrr_start "$LRR_X" conv-lrropt-a
    _lrr_start "$LRR_Y" conv-lrropt-y
    _lrr_conv "$LRR_X" conv-lrropt-new
    out="$(_lrr session set-role "$LRR_X" orchestrator --orch-kind fleet)" || fail "first set-role: $out"
    assert_contains "$out" "tmux options only"
    out="$(_lrr session set-role "$LRR_Y" orchestrator --orch-kind fleet)" || rc=$?
    [[ "$rc" == 65 ]] || fail "a second fleet manager was accepted (rc $rc): $out"
    assert_contains "$out" "$LRR_X"
    [[ "$(_lrr_role "$LRR_X")" == orchestrator/fleet ]] || fail "session ls: $(_lrr_role "$LRR_X")"
    [[ "$(_lrr_role "$LRR_X" --peer-lite)" == orchestrator/fleet ]] || fail "peer listing: $(_lrr_role "$LRR_X" --peer-lite)"
    # The other way round: a manager demoted like this no longer counts.
    jq '.role = "orchestrator" | .orch_kind = "fleet"' "$(_lrec_file conv-lrropt-a)" > "$LRR_DIR/rec" && cp "$LRR_DIR/rec" "$(_lrec_file conv-lrropt-a)"
    a_sum="$(cksum < "$(_lrec_file conv-lrropt-a)")"
    out="$(_lrr session set-role "$LRR_X" worker)" || fail "demote: $out"
    [[ "$(_lrr_role "$LRR_X")" == worker/ && "$(_lrr_role "$LRR_X" --peer-lite)" == worker/ ]] || fail "after the demotion: $(_lrr_role "$LRR_X")"
    out="$(_lrr session set-role "$LRR_X" --clear)" || fail "clear: $out"
    [[ "$(_lrr_role "$LRR_X")" == / && "$(_lrr_role "$LRR_X" --peer-lite)" == / ]] || fail "after --clear: $(_lrr_role "$LRR_X")"
    out="$(_lrr session set-role "$LRR_Y" orchestrator --orch-kind fleet)" || fail "the demoted manager still blocks: $out"
    _lrr_end
    [[ "$(cksum < "$(_lrec_file conv-lrropt-a)")" == "$a_sum" ]] || fail "the record of a conversation that is not running changed"
    echo "ok: the fleet guard and the listings read a role that only the tmux options hold"
}

test_in_app_resume_moves_the_name_to_the_running_record() {
    # A was launched in X. The user resumed B inside it, and B's own (closed)
    # record already names X, so only the name index still says A.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    _lrr_setup lrridx
    local out rc=0 a_sum i
    _lrec_write "$LRR_X" conv-lrridx-b "label B" claude worker ""
    _lrec_write "$LRR_X" conv-lrridx-a "label A" claude worker ""
    _lrec_write "$LRR_Y" conv-lrridx-y "label Y" claude worker ""
    _lrr_start "$LRR_X" conv-lrridx-b
    _lrr_start "$LRR_Y" conv-lrridx-y
    [[ "$(_lrec_byname "$LRR_X")" == "$(_lrec_file conv-lrridx-a)" ]] || fail "fixture: the index must name A"
    a_sum="$(cksum < "$(_lrec_file conv-lrridx-a)")"
    out="$(_lrr session set-role "$LRR_X" orchestrator --orch-kind fleet)" || fail "set-role: $out"
    assert_contains "$out" "record + tmux options"
    [[ "$(_lrec_byname "$LRR_X")" == "$(_lrec_file conv-lrridx-b)" ]] || fail "$LRR_X still resolves to the record of A"
    i="$(tmux list-panes -t "=$LRR_X:" -F '#{pane_id}/#{pane_pid}')"
    [[ "$(_lrec_get conv-lrridx-b pane_id)/$(_lrec_get conv-lrridx-b pane_pid)" == "$i" ]] || fail "B's record must name the pane it runs in ($i)"
    out="$(_lrr session set-role "$LRR_Y" orchestrator --orch-kind fleet)" || rc=$?
    [[ "$rc" == 65 ]] || fail "a second fleet manager was accepted (rc $rc): $out"
    assert_contains "$out" 'label B'
    out="$(_lrr rename "$LRR_X" "real words")" || fail "rename: $out"
    out="$(_lrr session ls --json | jq -r --arg n "$LRR_X" '.[] | select(.name == $n) | .purpose')"
    _lrr_end
    [[ "$out" == "★★ real words" ]] || fail "session ls shows: $out"
    [[ "$(cksum < "$(_lrec_file conv-lrridx-a)")" == "$a_sum" ]] || fail "A's record changed"
    echo "ok: after an in-app resume, set-role and rename point the session's name at the running record"
}

test_peer_readers_agree_with_set_role() {
    # peer whois, attest and the push policy read the role set-role wrote.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    _lrr_setup lrrpeer
    local out pid
    _lrec_write "$LRR_X" conv-lrrpeer-a "label A" claude worker ""
    _lrr_start "$LRR_X" conv-lrrpeer-a
    _lrr_conv "$LRR_X" conv-lrrpeer-new
    out="$(_lrr session set-role "$LRR_X" orchestrator --orch-kind fleet)" || fail "set-role: $out"
    pid="$(tmux list-panes -t "=$LRR_X:" -F '#{pane_pid}')"
    local f="$LRR_DIR/sessions/$pid.json" w
    w="$(tmux display-message -p -t "=$LRR_X:" '#{session_name}:#{window_id}.#{pane_id}')"
    jq --arg w "$w" --arg st "$(LC_ALL=C TZ=UTC ps -o lstart= -p "$pid" | tr -s ' ' | sed 's/^ //; s/ $//')" '.tmux = $w | .procStart = $st' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    out="$(CCTRL_CLAUDE_SESSIONS_DIR="$LRR_DIR/sessions" CCTRL_HOST_PREFIX=ms cctrl_source_eval '
        _peer_record_for_pid "$1" >/dev/null 2>&1 || true
        printf "whois=%s/%s bound=%s\n" "$PEER_REC_ROLE" "$PEER_REC_ORCH_KIND" "$PEER_REC_TMUX_BOUND"' "$pid")"
    [[ "$out" == "whois=orchestrator/fleet bound="* ]] || fail "peer whois reads: $out"
    # The other three, each with the record under the name still saying worker.
    mkdir -p "$LRR_DIR/data"
    printf '%s\n' '{"enabled":true,"baseline_at":"2026-01-01T00:00:00Z","peers":[],"roles":["fleet-manager"]}' > "$LRR_DIR/data/doorbell.json"
    jq -nc --arg to "$LRR_X" '{id:"m1",to:$to,from:"x",status:"queued",created_at:"2026-02-01T00:00:00Z",subject:"s",body:"b"}' > "$LRR_DIR/data/messages.jsonl"
    printf '{}\n' > "$LRR_DIR/data/peers.json"
    out="$(CCTRL_CLAUDE_SESSIONS_DIR="$LRR_DIR/sessions" CCTRL_HOST_PREFIX=ms cctrl_source_eval '
        PEER_DATA_DIR="$3"; MESSAGES_FILE="$3/messages.jsonl"; PEERS_FILE="$3/peers.json"; pane="$1"
        ps() { if [[ "$1" == -axo ]]; then printf "%s %s\n%s 1\n" "$$" "$pane" "$pane"; else command ps "$@"; fi; }
        _peer_caller_attest "" "" false "" "" false no-claim >/dev/null 2>&1 || true
        printf "attest=%s\n" "$(jq -r "(.role // \"\") + \"/\" + (.orch_kind // \"\")" <<< "$PEER_ATTEST_JSON")"
        # Assigned first: bash 3.2 brace-expands {a,b} in a "$(...)" argument.
        peer="$(jq -nc --arg s "$2" "{name:\"fm-alias\",tmux_target:\$s}")"
        _peer_doorbell_enabled_for "$peer" && e=yes || e=no
        printf "push=%s/%s/%s\n" "$PEER_PUSH_ROLE" "$PEER_PUSH_KIND" "$e"
        export CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$2" TMUX=fixture,1,0
        TMUX_PANE="$(env -u TMUX tmux list-panes -t "=$2:" -F "#{pane_id}")"; export TMUX_PANE
        printf "bell=%s\n" "$(_peer_doorbell_eval_inner claude 2>&1 <<< "{}")"' "$pid" "$LRR_X" "$LRR_DIR/data")"
    _lrr_end
    assert_contains "$out" "attest=orchestrator/fleet"
    assert_contains "$out" "push=orchestrator/fleet/yes"
    # Past the role gate: this test process is no child of the pane.
    [[ "$out" =~ bell=doorbell:\ off:\ (no\ Claude\ ancestor|nearest\ Claude) ]] || fail "the doorbell role gate: $out"
    echo "ok: whois, attest, push and the doorbell read the role that set-role wrote"
}

_guard_tmux() {
    # args: what `list-sessions` does instead: an error text (exit 1).
    mv "$TMPDIR/tmux" "$TMPDIR/tmux-guard"
    cat > "$TMPDIR/tmux" <<SH
#!/usr/bin/env bash
for a in "\$@"; do if [[ "\$a" == list-sessions ]]; then echo '$1' >&2; exit 1; fi; done
exec "\${BASH_SOURCE[0]}-guard" "\$@"
SH
    chmod +x "$TMPDIR/tmux"
}

_guard_unsure_text() { # OUTPUT ACTION [RUNTIME]: the refusal of a guard that cannot tell
    assert_contains "$1" "Refusing to $2: cannot tell whether a ${3:-codex} fleet manager is live"
    assert_contains "$1" "Next step:  a person does the check named above"
    assert_contains "$1" "Agents:     stop and report this message. Run no set-role"
    assert_contains "$1" "do not set the override."
    assert_contains "$1" "a person's decision only, after checking by hand"
}

_guard_pasted_args() { # LINE: the arguments cctrl gets when LINE is pasted into a shell, one per line
    (cd "$TMPDIR/rf-paste" && "$BASH" -c 'cctrl() { printf "%s\n" "$@"; }; eval "$1"' _ "$1")
}

test_fleet_guard_asks_for_a_person_before_any_set_role() {
    # An agent that ran the printed `set-role X worker` demoted the real fleet
    # manager, and a second one could start.
    unset TMUX TMUX_PANE
    local out action person first f
    _p2_setup gperson '{}'
    _p2_record TMUX--ms--gperson-w orchestrator fleet codex
    _p2_live TMUX--ms--gperson-w
    f="$(_lrec_byname TMUX--ms--gperson-w)"
    printf '{"schema_version":2,"role":' > "$f"
    for action in launch tag; do
        if [[ "$action" == launch ]]; then out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ" || true)"
        else
            _p2_live TMUX--ms--gperson-o
            _p2_record TMUX--ms--gperson-o worker "" codex
            out="$(_p2 session set-role TMUX--ms--gperson-o orchestrator --orch-kind fleet || true)"
        fi
        _guard_unsure_text "$out" "$action"
        person="$(grep -n 'A person has to confirm what runs in this session before any set-role is run' <<< "$out" | head -n 1 | cut -d: -f1 || true)"
        first="$(grep -n 'cctrl session set-role' <<< "$out" | head -n 1 | cut -d: -f1 || true)"
        [[ -n "$person" && -n "$first" && "$person" -lt "$first" ]] \
            || fail "$action: the set-role commands are printed before a person is asked for (person: ${person:-none}, command: ${first:-none}): $out"
        assert_contains "$out" "An agent stops here and reports"
    done
    rm -f "$f"
    echo "ok: the guard asks for a person before it prints a set-role"
}

test_fleet_guard_quotes_session_names_in_printed_commands() {
    unset TMUX TMUX_PANE
    local out line got n=0 f s='TMUX--ms--gq;touch pwn1 $(touch pwn2)'
    rm -rf "$TMPDIR/rf-paste"; mkdir -p "$TMPDIR/rf-paste"
    # In doubt: both set-role lines. Definite: the handover line.
    _p2_setup gq '{}'
    _p2_record "$s" orchestrator fleet codex
    _p2_live "$s"
    f="$(_lrec_byname "$s")"
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ" || true)"
    line="$(sed -n 's/^  Handover: *//p' <<< "$out")"
    [[ -n "$line" ]] || fail "no handover line: $out"
    got="$(_guard_pasted_args "cctrl $line")"
    [[ "$got" == $'--orch-kind\nfleet\n--succeeds\n'"$s" ]] || fail "the handover line does not paste as one name: $line -> $got"
    printf '{"schema_version":2,"role":' > "$f"
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ" || true)"
    while IFS= read -r line; do
        n=$((n + 1))
        got="$(_guard_pasted_args "$line")"
        [[ "$(sed -n 3p <<< "$got")" == "$s" ]] || fail "the printed command does not name the session: $line -> $got"
    done < <(sed -n 's/^.*\(cctrl session set-role .*\)$/\1/p' <<< "$out")
    [[ "$n" == 2 ]] || fail "expected two set-role lines, got $n: $out"
    [[ -z "$(ls -A "$TMPDIR/rf-paste")" ]] || fail "a pasted command ran part of a session name: $(ls "$TMPDIR/rf-paste")"
    rm -f "$f"
    echo "ok: session names in the guard's printed commands are quoted"
}

test_fleet_guard_names_the_copy_set_role_reaches() (
    # One session name on two tmux servers: the printed command tags one copy.
    _srv2_setup
    trap _srv2_cleanup EXIT
    local out rc=0 f n=TMUX--ms--srv2-twice
    "$SRV2_TT" -S "$SRV2_OLD" new-session -d -s "$n" 'sleep 120'
    "$SRV2_TT" -S "$SRV2_NEW" new-session -d -s "$n" 'sleep 120'
    export CCTRL_TMUX_SERVER=fleet
    _p2_record "$n" orchestrator fleet codex
    f="$(_lrec_byname "$n")"
    printf '{"schema_version":2,"role":' > "$f"
    out="$(cctrl_source_eval '_fleet_live_managers codex "" strict' 2>&1)" || rc=$?
    rm -f "$f"
    [[ "$rc" == 2 ]] || fail "a doubtful session on two servers must answer 2, got $rc: $out"
    [[ "$(grep -c "^$n\$" <<< "$out")" == 2 ]] || fail "both copies must count: $out"
    [[ "$(grep -c 'cannot be read' <<< "$out")" == 1 ]] || fail "the same record is explained twice: $out"
    assert_contains "$out" "live on more than one tmux server ($SRV2_NEW, $SRV2_OLD)"
    assert_contains "$out" "set-role reaches only the copy on $SRV2_NEW."
    cctrl_source_eval '_session_set_role "$1" worker' "$n" >/dev/null 2>&1 || fail "set-role failed"
    [[ "$("$SRV2_TT" -S "$SRV2_NEW" show-option -qv -t "=$n:" @cctrl_role)" == worker ]] || fail "set-role did not reach the copy it names"
    [[ -z "$("$SRV2_TT" -S "$SRV2_OLD" show-option -qv -t "=$n:" @cctrl_role)" ]] || fail "set-role reached the other copy"
    echo "ok: the guard says which copy of a doubled name set-role reaches"
)

test_succeeds_takes_exactly_one_session_name() {
    unset TMUX TMUX_PANE
    local out rc v x=TMUX--ms--fleet-codex y=TMUX--ms--fleet-codex--2
    _p2_setup s1name '{}'
    _p2_record "$x" orchestrator fleet codex
    _p2_record "$y" orchestrator fleet codex
    _p2_live "$x" "$y"
    for v in "$x"$'\n'"$y" "$x"$'\n' $'\n'"$x" "$x"$'\t' "$x"$'\r' ""; do
        rc=0
        out="$(_p2 start -d --agent codex --orch-kind fleet --succeeds "$v" "$RF_PROJ")" || rc=$?
        [[ "$(_p2_new_count)" == 0 ]] || fail "--succeeds $(printf '%q' "$v") started a third fleet manager: $out"
        [[ "$rc" == 64 ]] || fail "--succeeds $(printf '%q' "$v") must be a usage error (64), got $rc: $out"
        assert_contains "$out" "--succeeds needs exactly one session name"
    done
    # A name set-role takes cannot cover two sessions either.
    rc=0
    out="$(_p2 session set-role "$x"$'\n'"$y" orchestrator --orch-kind fleet)" || rc=$?
    [[ "$rc" == 64 || "$rc" == 66 ]] || fail "set-role accepted two names (rc $rc): $out"
    echo "ok: --succeeds takes exactly one session name"
}

test_fleet_guard_refuses_when_it_cannot_tell() {
    unset TMUX TMUX_PANE
    local out rc=0 f
    # tmux cannot be read: that is not "no fleet manager is live".
    _p2_setup gcant '{}'
    _guard_tmux "lost server"
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" == 65 && "$(_p2_new_count)" == 0 ]] || fail "launched a fleet manager without a session list (rc $rc): $out"
    _guard_unsure_text "$out" launch
    assert_contains "$out" "did not list its sessions: lost server"
    [[ "$out" =~ tmux\ -S\ /[^\ ]+\ list-sessions ]] || fail "the refusal does not name the tmux socket: $out"
    [[ ! -d "$(_p2_lock_dir codex)" ]] || fail "the fleet lock was left behind"
    _p2_live TMUX--ms--gcant-w
    _p2_record TMUX--ms--gcant-w worker "" codex
    rc=0
    out="$(_p2 session set-role TMUX--ms--gcant-w orchestrator --orch-kind fleet)" || rc=$?
    [[ "$rc" == 65 ]] || fail "set-role fleet accepted without a session list (rc $rc): $out"
    _guard_unsure_text "$out" tag
    assert_contains "$out" "did not list its sessions: lost server"
    # No tmux server at all is a clear answer: the first launch still works.
    _p2_setup gnone '{}'
    _guard_tmux "error connecting to /tmp/x/default (No such file or directory)"
    _p2_ok "the first launch on a machine without a tmux server" _p2 start -d --agent codex --orch-kind fleet "$RF_PROJ"
    # A live session whose record cannot be read may be the fleet manager.
    _p2_setup gbad '{}'
    _p2_record TMUX--ms--gbad-w orchestrator fleet codex
    _p2_live TMUX--ms--gbad-w
    f="$(_lrec_byname TMUX--ms--gbad-w)"
    printf '{"schema_version":2,"role":' > "$f"
    rc=0
    out="$(_p2 start -d --agent codex --orch-kind fleet "$RF_PROJ")" || rc=$?
    [[ "$rc" == 65 && "$(_p2_new_count)" == 0 ]] || fail "an unreadable record read as no fleet manager (rc $rc): $out"
    _guard_unsure_text "$out" launch
    assert_contains "$out" "live session TMUX--ms--gbad-w cannot be read: $f"
    assert_not_contains "$out" "already live"
    rm -f "$f"
    echo "ok: the fleet guard refuses when it cannot tell"
}

test_set_role_fails_when_the_tmux_option_cannot_be_set() {
    unset TMUX TMUX_PANE
    _p2_setup srfail '{}'
    _p2_live TMUX--ms--srfail
    _p2_record TMUX--ms--srfail worker "" codex
    mv "$TMPDIR/tmux" "$TMPDIR/tmux-srfail"
    cat > "$TMPDIR/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == set-option ]]; then echo "no" >&2; exit 1; fi
exec "${BASH_SOURCE[0]}-srfail" "$@"
SH
    chmod +x "$TMPDIR/tmux"
    local out rc=0
    out="$(_p2 session set-role TMUX--ms--srfail orchestrator --orch-kind repo)" || rc=$?
    [[ "$rc" != 0 ]] || fail "set-role reported success without the tmux option: $out"
    assert_contains "$out" "could not set"
    echo "ok: set-role fails when the tmux options cannot be written"
}

test_handover_shows_that_the_predecessor_has_no_record() {
    unset TMUX TMUX_PANE
    _p2_setup hando '{}'
    _lrec_tmux
    LR_DIR="$TMPDIR/lrec-hando"; LR_S="TMUX--ms--fleet-claude"; LR_TP="$LR_DIR/projects/fixture/x.jsonl"
    mkdir -p "$LR_DIR/sessions" "${LR_TP%/*}"
    _lrec_write "$LR_S" conv-hando-a "label A" claude orchestrator fleet
    _p2_live "$LR_S"
    _lrec_live conv-hando-new
    local out
    out="$(_lrec start -d --agent claude --orch-kind fleet --succeeds "$LR_S" "$RF_PROJ")" || fail "handover: $out"
    assert_contains "$out" "succeeds $LR_S"
    assert_contains "$out" "no cctrl record"
    echo "ok: a handover passes on that the predecessor's conversation has no record"
}

test_rename_refuses_an_empty_label() {
    # A usage error (64) on stderr, with --self too, and nothing is touched: the
    # record with its known names, the tmux options, the transcript, the pane.
    command -v tmux >/dev/null 2>&1 || { echo "skip: no tmux"; return 0; }
    unset TMUX TMUX_PANE
    _lrr_setup rnempty
    local form label before out rc
    local -a args=()
    _lrec_write "$LRR_X" conv-rnempty "label A" claude worker ""
    mkdir -p "$LRR_DIR/projects/p"
    printf '%s\n' '{"type":"user","message":{"content":"hi"}}' > "$LRR_DIR/projects/p/conv-rnempty.jsonl"
    _lrr_start "$LRR_X" conv-rnempty
    _rnempty_state() {
        cat "$(_lrec_file conv-rnempty)" "$LRR_DIR/projects/p/conv-rnempty.jsonl"
        tmux show-options -t "=$LRR_X:"
        tmux capture-pane -p -t "=$LRR_X:"
    }
    out="$(_lrr rename "$LRR_X" "good words")" || fail "rename: $out"
    before="$(_rnempty_state)"
    [[ "$(grep -c 'good words' <<< "$before")" -ge 3 ]] || fail "fixture: the label must be in the record, the options and the transcript: $before"
    for form in named self; do
        for label in "" "   " $'\t \n'; do
            if [[ "$form" == self ]]; then args=(--self "$label"); else args=("$LRR_X" "$label"); fi
            rc=0
            CCTRL_SESSION_KIND=tmux CCTRL_SESSION_NAME="$LRR_X" _lrr_split rename "${args[@]}" || rc=$?
            [[ "$rc" == 64 ]] || fail "rename ($form, $(printf '%q' "$label")) gave rc $rc: $(cat "$LRR_DIR/out" "$LRR_DIR/err")"
            [[ ! -s "$LRR_DIR/out" ]] || fail "the refusal belongs on stderr: $(cat "$LRR_DIR/out")"
            assert_contains "$(cat "$LRR_DIR/err")" "Usage: cctrl rename"
            [[ "$(_rnempty_state)" == "$before" ]] || fail "rename ($form) changed something: $(_rnempty_state)"
        done
    done
    _lrr_end
    echo "ok: rename refuses an empty label and changes nothing"
}

test_d10b_failed_new_session_keeps_canonical_record() {
    unset TMUX TMUX_PANE
    _rf_setup d10bfail '{}'
    local out sess rec before_n after_n
    # Resume of conv-d10b-fail-1: seed the canonical record with a good launch.
    out="$(_rf start -d --agent claude -r conv-d10b-fail-1 --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    [[ -n "$sess" ]] || fail "seed launch failed: $out"
    rec="$(grep -l '"provider_task_id": "conv-d10b-fail-1"' "$CCTRL_SESSION_METADATA_DIR"/task-*.json | head -n 1)"
    [[ -f "$rec" ]] || fail "no canonical record after the seed launch"
    out="$(TMUX_FAKE_FAIL_NEW_SESSION="$sess" _rf start -d --agent claude -r conv-d10b-fail-1 --purpose p "$RF_PROJ" || true)"
    [[ -f "$rec" ]] || fail "a failed new-session deleted the canonical task record: $out"
    assert_contains "$out" "could not start tmux session"
    # A fresh launch still removes its own provisional launch-*.json.
    before_n="$({ ls "$CCTRL_SESSION_METADATA_DIR"/launch-*.json 2>/dev/null || true; } | wc -l | tr -d ' ')"
    out="$(TMUX_FAKE_FAIL_NEW_SESSION="$sess" _rf start -d --agent claude --purpose p "$RF_PROJ" || true)"
    after_n="$({ ls "$CCTRL_SESSION_METADATA_DIR"/launch-*.json 2>/dev/null || true; } | wc -l | tr -d ' ')"
    [[ "$before_n" == "$after_n" ]] || fail "a failed fresh launch left a provisional launch record ($before_n -> $after_n): $out"
    echo "ok: a failed new-session keeps the canonical record and still removes a fresh launch record"
}

# ── A resume records what it launched with ─────────────────────────────────
# The record keeps the launch facts of a conversation's LAST launch (profile,
# billing, model, launch command, MCP mode): a restore or a realign replays
# them, so a stale profile could bring a session back on another account.

_rlf_setup() {
    # args: tag [agent]. Conversation RLF_ID was launched with profile old and
    # every launch flag; RLF_OTHER is another conversation's record.
    unset TMUX TMUX_PANE
    _p2_setup "$1" '{}'
    _lrec_tmux
    RLF_AGENT="${2:-claude}"; RLF_ID="conv-$1-0001"; RLF_DIR="$TMPDIR/rlf-$1"
    mkdir -p "$RLF_DIR/data"
    ln -s "$ROOT/lib" "$RF_COPY/lib"
    cat > "$RF_COPY/profiles/old.json" <<'JSON'
{"agents":{"claude":{"model":"old-model","env":{"ANTHROPIC_API_KEY":"fixture"}},"codex":{"model":"old-model"}}}
JSON
    cat > "$RF_COPY/profiles/new.json" <<'JSON'
{"agents":{"claude":{"model":"new-model","env":{"CLAUDE_CODE_USE_BEDROCK":"1"}},"codex":{"model":"new-model"}}}
JSON
    local out
    local -a seed_flags=(--permission-mode plan --mcp none)
    [[ "$RLF_AGENT" == claude ]] || seed_flags=(--sandbox read-only)
    out="$(_rlf -r "$RLF_ID" --profile old --model flag-model "${seed_flags[@]}" --peer "peer-$1" --role orchestrator --orch-kind repo --purpose "label one" "$RF_PROJ")"
    RLF_S="$(_rf_session "$out")"
    RLF_REC="$(_lrec_file "$RLF_ID")"
    [[ -n "$RLF_S" && -f "$RLF_REC" ]] || fail "seed launch failed: $out"
    out="$(_rlf -r "conv-$1-other" --profile old --purpose "label other" "$RF_PROJ")"
    RLF_OTHER="$(_lrec_file "conv-$1-other")"
    [[ -f "$RLF_OTHER" ]] || fail "second seed launch failed: $out"
    RLF_OTHER_SUM="$(cksum < "$RLF_OTHER")"
    [[ "$(_rlf_facts)" == "old old-model/flag-model" || "$(_rlf_facts)" == "old flag-model" ]] || fail "fixture facts: $(_rlf_facts)"
    : > "$RF_LOG"
}
# The Codex title poll only waits here: there is no rollout to find.
_rlf() { CCTRL_CODEX_TITLE_POLL_TIMEOUT=0 TMUX_FAKE_PANE_ID=%9 _p2 start -d --agent "$RLF_AGENT" "$@"; }
_rlf_facts() { jq -r '[.profile // "-", .requested_model // "-"] | join(" ")' "$RLF_REC"; }
_rlf_shape() { # the launch facts of a record, without its history
    jq -cS '{profile,profile_source,auth_backend,requested_model,profile_file,claude_config_dir,launch_command,mcp_mode,peer,cwd,target,target_kind,display_label,role,orch_kind,succeeds,purpose,label_names_known, has:[has("profile"),has("mcp_mode")]}' "$RLF_REC"
}
_rlf_flags() { python3 "$ROOT/lib/snapshot_restore.py" launch-flags --record "$RLF_REC" | jq -cS .; }
_rlf_same_identity() { # label, role and the other record are untouched
    [[ "$(jq -r '[.purpose,.role,.orch_kind] | join("|")' "$RLF_REC")" == "★ label one|orchestrator|repo" ]] \
        || fail "$1: label or role changed: $(jq -c '[.purpose,.role,.orch_kind]' "$RLF_REC")"
    [[ "$(cksum < "$RLF_OTHER")" == "$RLF_OTHER_SUM" ]] || fail "$1: another conversation's record changed"
}
_rlf_snap_env() {
    # args: command... -> run the copy's CLI on fixed evidence: the registry
    # row of the conversation (and of the record in RLF_ALSO), nothing live.
    local host
    host="$(jq -r .host_id "$RLF_REC")"
    printf '%s\n' "$host" > "$RLF_DIR/host-id"
    printf '%s\n' '{"schema_version":1,"status":"available","observed_at":"2026-08-05T12:00:00Z","source_cursor":"p","processes":[],"error":null}' > "$RLF_DIR/process.json"
    # A Codex owner is proven per restore (codex.json); the registry alone says unknown.
    jq -s --arg tp "$RLF_AGENT/$2" '{schema_version:2, host_id:.[0].host_id, source_status:{registry:"available",tmux:"available",codex_provider:"available"}, source_errors:[],
        rows:[.[] | {task_key:("provider:"+.provider+":"+.host_id+":"+.provider_task_id), provider, provider_task_id, host_id, origin,
               execution_runtime:(if $tp == "codex/restore" then "unknown" else "tmux" end), control_owner:(if $tp == "codex/restore" then "unknown" else "cctrl" end),
               lifecycle_state:(if $tp == "codex/restore" then "inactive" else "active" end), restore_strategy, registered_by_cctrl, launched_by_cctrl,
               registration_provenance:[{source:"registry"}], launch_provenance:[{source:"launch-receipt"}], lineage, ownership_evidence:[], cwd,
               display_title:.display_label, tmux_session, action_capabilities:{tmux_attach:{supported:false,reason:"no-live-cctrl-tmux-owner"}}}]}' \
        "$RLF_REC" ${RLF_ALSO:+"$RLF_ALSO"} > "$RLF_DIR/catalogue.json"
    jq -n --arg id "$RLF_ID" --arg host "$host" '{schema_version:1, kind:"codex_reconcile_result_v1", errors:[],
        records:[($id, "'"${RLF_ID%-0001}-other"'") | {provider_task_id:., host_id:$host,
          sources:({registry:"available",app_server:"confirmed-absence",tmux:"confirmed-absence",process_table:"confirmed-absence"} | map_values({status:.,source_cursor:"c",error:null})),
          chosen_outcome:{control_owner:"unknown",execution_runtime:"unknown",lifecycle_state:"inactive",restore_strategy:"tmux-resume"}}]}' > "$RLF_DIR/codex.json"
    : > "$RF_LOG"
    CCTRL_HOST_ID_FILE="$RLF_DIR/host-id" CCTRL_DATA_DIR="$RLF_DIR/data" \
        CCTRL_SNAPSHOT_CATALOGUE_FILE="$RLF_DIR/catalogue.json" CCTRL_SNAPSHOT_PROCESS_FILE="$RLF_DIR/process.json" \
        CCTRL_RESTORE_CATALOGUE_FILE="$RLF_DIR/catalogue.json" CCTRL_RESTORE_PROCESS_FILE="$RLF_DIR/process.json" CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$RLF_DIR/codex.json" \
        CCTRL_FAKE_MEM_FREE_PCT=80 CCTRL_FAKE_SWAP_MB=0 CCTRL_FAKE_LOAD1=1 CCTRL_FAKE_COMPRESSED_PCT=1 CCTRL_FAKE_SWAPINS=0 CCTRL_RESTORE_GATE_SAMPLE=0 \
        CCTRL_RESTORE_WAVE_PAUSE=0 CCTRL_CODEX_TITLE_POLL_TIMEOUT=0 TMUX_FAKE_PANE_ID=%9 _p2 "$@"
}
_rlf_live_restore() { # args: restore options. Restore the snapshot on live evidence: the real catalogue, process table and Codex pass
    jq -r .host_id "$RLF_REC" > "$RLF_DIR/host-id"
    CCTRL_HOST_ID_FILE="$RLF_DIR/host-id" CCTRL_DATA_DIR="$RLF_DIR/data" CCTRL_SNAPSHOT_CATALOGUE_FILE='' CCTRL_SNAPSHOT_PROCESS_FILE='' \
        CCTRL_RESTORE_CATALOGUE_FILE='' CCTRL_RESTORE_PROCESS_FILE='' CCTRL_RESTORE_CODEX_EVIDENCE_FILE='' \
        CCTRL_FAKE_MEM_FREE_PCT=80 CCTRL_FAKE_SWAP_MB=0 CCTRL_FAKE_LOAD1=1 CCTRL_FAKE_COMPRESSED_PCT=1 CCTRL_FAKE_SWAPINS=0 CCTRL_RESTORE_GATE_SAMPLE=0 \
        CCTRL_RESTORE_WAVE_PAUSE=0 CCTRL_CODEX_TITLE_POLL_TIMEOUT=0 _crash _p2 session restore --from "$RLF_DIR/snapshots/latest.json" --yes "$@"
}
_rlf_snapshot() { # [directory]
    printf '[]\n' > "$RLF_DIR/sessions.json"
    local out
    out="$(CCTRL_SNAPSHOT_SESSIONS_FILE="$RLF_DIR/sessions.json" _rlf_snap_env session snapshot --dir "${1:-$RLF_DIR/snapshots}" --json)" || fail "snapshot failed: $out"
}
_rlf_restored() { # [directory] -> the command the restore started the session with
    local out
    out="$(_rlf_snap_env session restore --from "${1:-$RLF_DIR/snapshots}/latest.json" --yes)" || fail "restore failed: $out"
    grep '^SHELL_CMD=' "$RF_LOG" || fail "the restore started nothing: $out"
}

test_resume_with_another_profile_updates_the_record() {
    _rlf_setup rlfnew
    local out line
    _rlf_snapshot "$RLF_DIR/before"
    out="$(_rlf -r "$RLF_ID" --profile new "$RF_PROJ")"
    [[ -n "$(_rf_session "$out")" ]] || fail "resume failed: $out"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "--profile new"
    [[ "$(_rlf_facts)" == "new new-model" ]] || fail "the record keeps the profile of an earlier launch: $(_rlf_facts)"
    [[ "$(_lrec_get "$RLF_ID" auth_backend)/$(_lrec_get "$RLF_ID" profile_source)" == bedrock/explicit ]] || fail "billing: $(_rlf_shape)"
    [[ "$(_lrec_get "$RLF_ID" profile_file)" -ef "$RF_COPY/profiles/new.json" ]] || fail "profile file: $(_rlf_shape)"
    [[ "$(_rlf_flags)" == '{"agent":"claude","orch_kind":"repo","profile":"new","role":"orchestrator"}' ]] \
        || fail "a replay would use flags the last launch did not have: $(_rlf_flags)"
    _rlf_same_identity "resume --profile new"
    # The snapshot taken now, and the one taken before, both restore the profile last used.
    _rlf_snapshot
    for line in "$RLF_DIR/snapshots" "$RLF_DIR/before"; do
        out="$(_rlf_restored "$line")"
        assert_contains "$out" "--profile new"
        assert_not_contains "$out" "--profile old"
        assert_not_contains "$out" "flag-model"
        [[ "$(_rlf_facts)" == "new new-model" ]] || fail "the restore changed the recorded profile: $(_rlf_facts)"
        _rlf_same_identity restore
    done
    echo "ok: a resume with another --profile is what the record, a snapshot and a restore hold"
}

test_resume_without_profile_records_what_was_launched() {
    _rlf_setup rlfnone
    local out
    # No default profile: the process runs without one.
    out="$(_rlf -r "$RLF_ID" "$RF_PROJ")"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "--profile none"
    [[ "$(_rlf_facts) $(_lrec_get "$RLF_ID" auth_backend)" == "- - subscription" ]] || fail "no profile was used, the record says: $(_rlf_shape)"
    _rlf_same_identity "resume without --profile"
    _rlf_snapshot
    assert_contains "$(_rlf_restored)" "--profile none"
    # A configured default: the process runs with that one.
    printf '{"defaultAgent":"codex","defaultProfile":"new"}\n' > "$RF_COPY/data/config.json"
    : > "$RF_LOG"
    out="$(_rlf -r "$RLF_ID" "$RF_PROJ")"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "--profile new"
    [[ "$(_rlf_facts) $(_lrec_get "$RLF_ID" profile_source)" == "new new-model default" ]] || fail "the default profile was used, the record says: $(_rlf_shape)"
    _rlf_snapshot
    assert_contains "$(_rlf_restored)" "--profile new"
    [[ "$(_lrec_get "$RLF_ID" profile_source)" == default ]] || fail "a restore changed where the profile came from: $(_lrec_get "$RLF_ID" profile_source)"
    echo "ok: a resume without --profile records the profile it really ran with"
}

test_resume_updates_the_other_launch_flags() {
    _rlf_setup rlfflags
    local out dir2="$RLF_DIR/moved"
    mkdir -p "$dir2"; dir2="$(cd "$dir2" && pwd)"
    [[ "$(_lrec_get "$RLF_ID" mcp_mode)" == none ]] || fail "fixture: mcp_mode $(_lrec_get "$RLF_ID" mcp_mode)"
    out="$(_rlf -r "$RLF_ID" --profile new --model=inline-model --permission-mode acceptEdits --peer peer-rlfflags-b --no-bridge "$dir2")"
    [[ "$(_rlf_facts)" == "new inline-model" ]] || fail "facts: $(_rlf_facts): $out"
    [[ "$(jq -cS 'del(.agent,.role,.orch_kind)' <<< "$(_rlf_flags)")" == '{"model":"inline-model","no_bridge":true,"peer":"peer-rlfflags-b","permission_mode":"acceptEdits","profile":"new"}' ]] \
        || fail "flags: $(_rlf_flags)"
    [[ -z "$(_lrec_get "$RLF_ID" mcp_mode)" ]] || fail "the launch had every MCP server, the record says: $(_lrec_get "$RLF_ID" mcp_mode)"
    [[ "$(_lrec_get "$RLF_ID" peer)" == peer-rlfflags-b ]] || fail "peer: $(_lrec_get "$RLF_ID" peer)"
    [[ "$(_lrec_get "$RLF_ID" cwd)|$(_lrec_get "$RLF_ID" display_label)" == "$dir2|$dir2" ]] || fail "folder: $(_rlf_shape)"
    _rlf_same_identity "resume with other flags"
    _rlf_snapshot
    out="$(_rlf_restored)"
    assert_contains "$out" "cd $dir2 "
    assert_contains "$out" "--model inline-model"
    assert_contains "$out" "--permission-mode acceptEdits"
    assert_contains "$out" "--peer peer-rlfflags-b"
    assert_not_contains "$out" "CCTRL_LAUNCH_MCP_MODE"
    # Without --peer the session keeps the address others write to.
    out="$(_rlf -r "$RLF_ID" --mcp minimal "$dir2" -- try it with --model opus --profile old)"
    [[ "$(_rlf_flags)" == '{"agent":"claude","mcp_mode":"minimal","orch_kind":"repo","profile":"none","role":"orchestrator"}' ]] \
        || fail "words of the prompt were taken for flags: $(_rlf_flags)"
    [[ "$(_lrec_get "$RLF_ID" mcp_mode)" == minimal ]] || fail "mcp_mode: $(_lrec_get "$RLF_ID" mcp_mode)"
    [[ "$(_lrec_get "$RLF_ID" peer)" == peer-rlfflags-b ]] || fail "the peer name was dropped: $(_rlf_shape)"
    echo "ok: a resume records its model, permission mode, peer, MCP mode, bridge choice and folder"
}

test_codex_resume_with_another_profile_updates_the_record() {
    _rlf_setup rlfcx codex
    local out
    out="$(_rlf -r "$RLF_ID" --profile new --sandbox workspace-write "$RF_PROJ")"
    [[ "$(_rlf_facts) $(_lrec_get "$RLF_ID" auth_backend)" == "new new-model codex" ]] || fail "record: $(_rlf_shape): $out"
    [[ "$(jq -r '[.profile,.sandbox,.model // "-"] | join(" ")' <<< "$(_rlf_flags)")" == "new workspace-write -" ]] || fail "flags: $(_rlf_flags)"
    _rlf_same_identity "codex resume"
    _rlf_snapshot
    out="$(_rlf_restored)"
    assert_contains "$out" "--profile new"
    assert_contains "$out" "--sandbox workspace-write"
    echo "ok: a Codex resume with another --profile is what the record and a restore hold"
}

_rlf_broken_restore() { # args: what. Restore both rows as --json; only the conversation of RLF_REC may fail -> RLF_ROW
    local out rc=0
    out="$(RLF_ALSO="$RLF_OTHER" _rlf_snap_env session restore --from "$RLF_DIR/snapshots/latest.json" --yes --json)" || rc=$?
    assert_not_contains "$(grep '^SHELL_CMD=' "$RF_LOG" || true)" "$RLF_ID"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG" || true)" "${RLF_ID%-0001}-other"
    RLF_ROW="$rc $(sed -n '/^{/,$p' <<< "$out" | jq -c --arg id "$RLF_ID" '[.. | objects | select(.provider_task_id? == $id and has("result")) | {result,reason}] | unique')"
    [[ "$RLF_ROW" == "1 "* && "$RLF_ROW" == *'"result":"failed"'* && "$RLF_ROW" == *"rofile 'new'"* ]] || fail "$1: exit and row: $RLF_ROW"
}

test_restore_refuses_a_row_whose_profile_is_broken() {
    local agent case_ flags good bad sum
    while IFS='|' read -r agent case_ flags good; do
        _rlf_setup "rlfbp$case_" "$agent"
        printf '%s\n' "$good" > "$RF_COPY/profiles/new.json"
        # shellcheck disable=SC2086
        _rlf -r "$RLF_ID" --profile new $flags "$RF_PROJ" >/dev/null || fail "$case_: launch failed"
        RLF_ALSO="$RLF_OTHER" _rlf_snapshot
        rm -f "$RF_COPY/profiles/new.json"
        _rlf_broken_restore "$case_, profile gone"
        [[ "$RLF_ROW" == *"not found"* ]] || fail "$case_: reason for a missing profile: $RLF_ROW"
        sum="$(cksum < "$RLF_REC")"
        for bad in '{"agents":' '{"agents":{"'"$agent"'":{"args":"x"}}}'; do
            printf '%s' "$bad" > "$RF_COPY/profiles/new.json"
            _rlf_broken_restore "$case_, profile file '$bad'"
            [[ "$(cksum < "$RLF_REC")" == "$sum" ]] || fail "$case_: the record changed"
        done
    done <<'CASES'
claude|plan|--mcp minimal|{"agents":{"claude":{"args":["--permission-mode","plan"]}}}
claude|bedrock|--mcp none|{"agents":{"claude":{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}}}
claude|nomcp||{"agents":{"claude":{"args":["--permission-mode","plan"]}}}
codex|codex|--mcp none|{"agents":{"codex":{"args":["--sandbox","read-only"]}}}
CASES
    echo "ok: a restore refuses a row whose profile file is broken, like a missing one, and restores the others"
}

test_start_never_runs_without_the_profile_it_was_asked_for() {
    _rlf_setup rlfask
    local out rc form n
    printf '{"asked":{"dir":"%s","profile":"new"}}\n' "$RF_PROJ" > "$RF_COPY/data/shortcuts.json"
    printf '#!/bin/sh\ntouch "%s/ran"\n' "$RLF_DIR" | tee "$TMPDIR/claude" > "$TMPDIR/codex"
    chmod +x "$TMPDIR/claude" "$TMPDIR/codex"
    printf '{"agents":' > "$RF_COPY/profiles/new.json"
    n="$(_rf_records)"
    while IFS= read -r form; do
        rc=0; : > "$RF_LOG"
        # shellcheck disable=SC2086
        out="$(cd "$RF_PROJ" && _p2 $form)" || rc=$?
        [[ "$rc" == 64 && "$out" == *"rofile 'new'"* ]] || fail "$form: exit $rc: $out"
        [[ "$(grep -c '^SHELL_CMD=' "$RF_LOG" || true)" == 0 && ! -e "$RLF_DIR/ran" ]] || fail "$form: started anyway: $(cat "$RF_LOG")"
        [[ "$(_rf_records)" == "$n" ]] || fail "$form: wrote a record"
    done <<FORMS
start -d --agent claude --profile new --mcp none $RF_PROJ
start -d --agent claude --profile new --mcp inherit -r $RLF_ID $RF_PROJ
start -d --agent codex --profile new --mcp minimal $RF_PROJ
start --agent claude --profile new --mcp none
start --foreground --agent claude --profile new --mcp none -r $RLF_ID
start --foreground --agent codex --profile new --mcp none
start -d --agent claude --mcp none $RF_PROJ
@asked --agent claude --mcp none
@asked --foreground --agent claude --mcp none
start --agent codex --app-owned --profile new $RF_PROJ
FORMS
    rm -f "$TMPDIR/claude" "$TMPDIR/codex"
    # --profile none is the way to launch without it.
    out="$(_rlf --profile none --mcp none "$RF_PROJ")"
    [[ -n "$(_rf_session "$out")" ]] || fail "--profile none was refused: $out"
    echo "ok: a launch that was asked for a profile never runs without it"
}

# ── Right after a crash ────────────────────────────────────────────────────
# A hard kill or a power cycle leaves every session's settings files behind,
# all of them young, and the tmux server is a new one. Real panes on a private
# tmux server: the launch command has to get as far as the (fake) agent.

_crash_setup() { # args: tag. The fixture of _rlf_setup on a private tmux server, with leftovers
    # This test's own records, data and agent stores: a restore on live
    # evidence reads every record in the metadata folder, so a record another
    # test left in the suite-wide one would decide its outcome. (Each test
    # runs in its own subshell, so these exports end with it.)
    local own="$TMPDIR/crash-$1"
    mkdir -p "$own/session-metadata" "$own/data" "$own/no-codex-home" "$own/no-claude-config"
    export CCTRL_SESSION_METADATA_DIR="$own/session-metadata" CCTRL_DATA_DIR="$own/data" CCTRL_HOST_ID_FILE="$own/data/host-id"
    export CODEX_HOME="$own/no-codex-home" CLAUDE_CONFIG_DIR="$own/no-claude-config"
    _rlf_setup "$1"
    [[ -n "${CCTRL_TEST_TMUX_SHIM:-}" ]] || fail "tmux is required for crash coverage"
    CRASH_SOCK="$(mktemp -d "$CCTRL_TEST_TMUX_TMPDIR/cr.XXXXXX")/sock"
    printf '#!/usr/bin/env bash\nexec "%s" -S "%s" "$@"\n' "$CCTRL_TEST_TMUX_SHIM" "$CRASH_SOCK" > "$TMPDIR/tmux"
    cat > "$TMPDIR/claude" <<SH
#!/usr/bin/env bash
printf '%s %s\n' "\$CCTRL_SESSION_NAME" "\$*" >> "$RLF_DIR/agents"
printf '❯ \n'
exec sleep 60
SH
    chmod +x "$TMPDIR/claude" "$TMPDIR/tmux"
    : > "$RLF_DIR/agents"
    local f left
    left="$RLF_DIR/runtime/cctrl-$(id -u)/profile-settings"
    mkdir -p "$left"; chmod 700 "$left"
    for f in "$RLF_S" TMUX--ms--aaa TMUX--ms--zzz TMUX--ms--zzz--2; do
        printf '{}\n' | tee "$left/$f.json" > "$left/$f.mcp.json"
    done
    CRASH_LEFT="$left"
}
_crash() { # a command with the crash fixture's environment and the startup check on
    CCTRL_NO_HEALTH_CHECK='' CCTRL_RUNTIME_DIR="$RLF_DIR/runtime" "$@"
}
_crash_agent() { # args: what session text. The agent runs in that session, with that text in its arguments
    "$TMPDIR/tmux" has-session -t "=$2" 2>/dev/null || fail "$1: no session $2: $CRASH_OUT"
    [[ "$(grep -F -- "$2 " "$RLF_DIR/agents" || true)" == *"$3"* ]] || fail "$1: the agent never ran in $2: $CRASH_OUT"
}
_crash_end() { # close this test's sessions by exact name
    local n
    while IFS= read -r n; do
        [[ -z "$n" ]] || "$TMPDIR/tmux" kill-session -t "=$n" 2>/dev/null || true
    done < <("$TMPDIR/tmux" list-sessions -F '#{session_name}' 2>/dev/null || true)
    rm -f "$TMPDIR/claude"
}

test_launches_work_right_after_a_crash() {
    _crash_setup rlfcrash
    local rc=0 s
    local -a form
    RLF_ALSO="$RLF_OTHER" _rlf_snapshot
    # Restore: both rows, on a server that does not run yet.
    CRASH_OUT="$(RLF_ALSO="$RLF_OTHER" _crash _rlf_snap_env session restore --from "$RLF_DIR/snapshots/latest.json" --yes)" || rc=$?
    [[ "$rc" == 0 ]] || fail "restore: exit $rc: $CRASH_OUT"
    _crash_agent restore "$RLF_S" "--resume $RLF_ID"
    grep -qF -- "--resume conv-rlfcrash-other" "$RLF_DIR/agents" || fail "restore: the second row has no agent: $CRASH_OUT"
    # Realign closes and relaunches under the same name.
    : > "$RLF_DIR/agents"; rc=0
    # shellcheck disable=SC2016
    CRASH_OUT="$(PATH="$TMPDIR:$PATH" CCTRL_HOST_PREFIX=ms CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never CCTRL_NO_MAIN=1 \
        _crash "$BASH" -c 'source "$0"; _session_realign "$@"' "$RF_COPY/cctrl" "$RLF_S" "$RF_PROJ" "$RLF_ID" "label one" </dev/null 2>&1)" || rc=$?
    [[ "$rc" == 0 ]] || fail "realign: exit $rc: $CRASH_OUT"
    _crash_agent realign "$RLF_S" "--resume $RLF_ID"
    # A new launch, with and without attaching afterwards.
    for s in "start -d" start; do
        rc=0; form=(start)
        [[ "$s" == start ]] || form=(start -d "$RF_PROJ")
        CRASH_OUT="$(cd "$RF_PROJ" && _crash _rf "${form[@]}" --agent claude --profile old)" || rc=$?
        [[ "$rc" == 0 ]] || fail "$s: exit $rc: $CRASH_OUT"
        _crash_agent "$s" "$(_rf_session "$CRASH_OUT")" "--settings"
    done
    [[ -f "$CRASH_LEFT/TMUX--ms--zzz.json" && -f "$CRASH_LEFT/TMUX--ms--zzz--2.mcp.json" ]] || fail "a young leftover was removed"
    _crash_end
    echo "ok: restore, realign and start work right after a crash, with young leftovers and a new tmux server"
}

test_start_reports_a_launch_that_ends_before_its_agent() {
    _crash_setup rlfearly
    local rc form sum
    # The pane cannot write its MCP config file, so it ends without an agent.
    printf 'not a directory\n' > "$RLF_DIR/file"
    sum="$(_rlf_shape)"
    while IFS= read -r form; do
        rc=0
        # shellcheck disable=SC2086
        CRASH_OUT="$(cd "$RF_PROJ" && CCTRL_NO_HEALTH_CHECK='' CCTRL_RUNTIME_DIR="$RLF_DIR/file" _rf $form)" || rc=$?
        [[ "$rc" == 1 && "$CRASH_OUT" != *"session started"* ]] || fail "$form: exit $rc: $CRASH_OUT"
        assert_contains "$CRASH_OUT" "did not start"
        [[ ! -s "$RLF_DIR/agents" ]] || fail "$form: the fixture ran an agent"
        [[ "$(_rlf_shape)" == "$sum" ]] || fail "$form: the record kept the facts of a launch that never ran"
    done <<FORMS
start --agent claude --profile none --mcp none
start --agent claude --profile new --mcp none -r $RLF_ID
start --agent claude --profile none --mcp none --no-health-check
start -d $RF_PROJ --agent claude --profile none --mcp none
FORMS
    _crash_end
    echo "ok: a launch that ends before its agent starts is reported as failed"
}

test_startup_check_is_skipped_only_by_the_launch_that_attaches() {
    _crash_setup rlfattach
    local rc=0 out bad="" form want s
    _rlf_snapshot
    # A plain start, which attaches afterwards, creates the server: nothing of it stays there.
    CRASH_OUT="$(cd "$RF_PROJ" && _crash _rf start --agent claude --profile old)" || rc=$?
    [[ "$rc" == 0 ]] || fail "start: exit $rc: $CRASH_OUT"
    s="$(_rf_session "$CRASH_OUT")"
    _crash_agent start "$s" "--settings"
    out="$("$TMPDIR/tmux" show-environment -g)" || fail "no server environment"
    out="$(grep -o '^[A-Z_]*ATTACH_AFTER_START=.*' <<< "$out" || true)"
    [[ -z "$out" ]] || bad="the server keeps $out; "
    # On a server that already hands the value to its panes, a session whose
    # agent dies during startup is still reported, by start -d and by a restore.
    printf '#!/usr/bin/env bash\necho x >> "%s"\nexit 3\n' "$RLF_DIR/died" > "$TMPDIR/claude"
    while IFS='|' read -r form want; do
        rm -f "$RLF_DIR/died"; rc=0
        if [[ "$form" == restore ]]; then
            out="$(export CCTRL_ATTACH_AFTER_START=1 _CCTRL_ATTACH_AFTER_START=1; _crash _rlf_snap_env session restore --from "$RLF_DIR/snapshots/latest.json" --yes)" || rc=$?
        else
            # shellcheck disable=SC2086
            out="$(export CCTRL_ATTACH_AFTER_START=1 _CCTRL_ATTACH_AFTER_START=1; _crash _rf $form)" || rc=$?
        fi
        [[ -s "$RLF_DIR/died" ]] || fail "$form: the fixture ran no agent: $out"
        [[ "$rc" != 0 && "$out" == *"$want"* ]] || bad+="$form: exit $rc for a dead agent; "
    done <<FORMS
start -d $RF_PROJ --agent claude --profile old|exited during startup
restore|restored=0 failed=1
FORMS
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: only the launch that attaches skips the startup check, whatever the tmux server's environment holds"
}

test_restore_reports_an_agent_that_dies_after_it_started() {
    _crash_setup rlfdies
    local rc=0 out bad="" json
    RLF_ALSO="$RLF_OTHER" _rlf_snapshot
    # The other conversation already runs before this restore.
    out="$(cd "$RF_PROJ" && _crash _rf start -d "$RF_PROJ" -r "conv-rlfdies-other" --agent claude --profile old --purpose "label other")" || fail "the live row did not start: $out"
    _crash_agent "live row" "$(_rf_session "$out")" "conv-rlfdies-other"
    # This one shows its prompt, then dies about a second later.
    cat > "$TMPDIR/claude" <<SH
#!/usr/bin/env bash
printf '%s %s\n' "\$CCTRL_SESSION_NAME" "\$*" >> "$RLF_DIR/agents"
printf '❯ \n'
sleep 1
echo "fixture: lost the API key" >&2
exit 3
SH
    out="$(RLF_ALSO="$RLF_OTHER" _rlf_live_restore --json 2>&1)" || rc=$?
    json="$(sed -n '/^{/,$p' <<< "$out")"
    grep -qF -- "--resume $RLF_ID" "$RLF_DIR/agents" || fail "the fixture never ran the agent: $out"
    [[ "$rc" != 0 ]] || bad+="exit 0; "
    jq -e --arg id "$RLF_ID" 'any(.results[]; .provider_task_id == $id and .result == "failed")' <<< "$json" >/dev/null || bad+="the dead row is not failed: $(jq -c --arg id "$RLF_ID" '[.results[] | select(.provider_task_id == $id) | {result,reason}]' <<< "$json"); "
    jq -e --arg id "$RLF_ID" 'any(.results[]; .provider_task_id == $id and (.reason | test("exited") and (test("polling") | not))) ' <<< "$json" >/dev/null || bad+="no real reason; "
    jq -e 'any(.results[]; .provider_task_id == "conv-rlfdies-other" and .result == "already-live")' <<< "$json" >/dev/null || bad+="the live row is not already-live; "
    [[ "$(jq -r '.result_counts.failed' <<< "$json")" == 1 ]] || bad+="summary: $(jq -c .result_counts <<< "$json"); "
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: a restored agent that dies after it started is reported as failed; one that already ran stays already-live"
}

test_restore_fails_an_agent_that_dies_seconds_after_its_prompt() {
    _crash_setup rlflate
    local rc=0 out bad="" json
    RLF_ALSO="$RLF_OTHER" _rlf_snapshot
    # A restore on live evidence needs a running tmux server.
    "$TMPDIR/tmux" new-session -d -s rlflate-keepalive 'sleep 120' || fail "no tmux server"
    # Both rows draw their prompt at once. This row's agent dies about 6 s
    # later, after two polls have seen the prompt; the other one stays up.
    cat > "$TMPDIR/claude" <<SH
#!/usr/bin/env bash
printf '%s %s\n' "\$CCTRL_SESSION_NAME" "\$*" >> "$RLF_DIR/agents"
printf '❯ \n'
case "\$*" in *"$RLF_ID"*) sleep 6; echo "fixture: died late" >&2; exit 3 ;; esac
exec sleep 60
SH
    out="$(RLF_ALSO="$RLF_OTHER" _rlf_live_restore --json 2>&1)" || rc=$?
    json="$(sed -n '/^{/,$p' <<< "$out")"
    grep -qF -- "--resume $RLF_ID" "$RLF_DIR/agents" || fail "the fixture never ran the dying agent: $out"
    grep -qF -- "--resume conv-rlflate-other" "$RLF_DIR/agents" || fail "the fixture never ran the healthy agent: $out"
    [[ "$rc" != 0 ]] || bad+="exit 0; "
    jq -e --arg id "$RLF_ID" 'any(.results[]; .provider_task_id == $id and .result == "failed" and (.reason | test("exited") and (test("polling") | not)))' <<< "$json" >/dev/null \
        || bad+="the late death: $(jq -c --arg id "$RLF_ID" '[.results[] | select(.provider_task_id == $id) | {result,reason}]' <<< "$json"); "
    jq -e 'any(.results[]; .provider_task_id == "conv-rlflate-other" and .result == "restored")' <<< "$json" >/dev/null \
        || bad+="the healthy row: $(jq -c '[.results[] | select(.provider_task_id == "conv-rlflate-other") | {result,reason}]' <<< "$json"); "
    [[ "$(jq -r '"\(.result_counts.failed)/\(.result_counts.restored)"' <<< "$json")" == 1/1 ]] || bad+="summary: $(jq -c .result_counts <<< "$json"); "
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: a restored agent that dies seconds after its prompt is failed with its exit message; a healthy one is restored"
}

test_start_leaves_no_agent_choice_in_the_tmux_server() {
    _crash_setup rlfagent
    local rc=0 out bad=""
    # start -d creates the server: the agent it chose stays out of the
    # server's environment, so a plain pane there keeps the configured default.
    CRASH_OUT="$(unset CCTRL_AGENT; cd "$RF_PROJ" && _crash _rf start -d "$RF_PROJ" --agent claude --profile old)" || rc=$?
    [[ "$rc" == 0 ]] || fail "start -d: exit $rc: $CRASH_OUT"
    _crash_agent "start -d" "$(_rf_session "$CRASH_OUT")" "--settings"
    out="$("$TMPDIR/tmux" show-environment -g)" || fail "no server environment"
    out="$(grep '^CCTRL_AGENT=' <<< "$out" || true)"
    [[ -z "$out" ]] || bad+="cctrl planted $out; "
    # A value the user exported is theirs: a new server keeps it as it was.
    while IFS= read -r out; do
        [[ -z "$out" ]] || "$TMPDIR/tmux" kill-session -t "=$out" 2>/dev/null || true
    done < <("$TMPDIR/tmux" list-sessions -F '#{session_name}' 2>/dev/null || true)
    ! "$TMPDIR/tmux" list-sessions >/dev/null 2>&1 || fail "the first server still runs"
    rc=0
    CRASH_OUT="$(export CCTRL_AGENT=codex; cd "$RF_PROJ" && _crash _rf start -d "$RF_PROJ" --agent claude --profile old)" || rc=$?
    [[ "$rc" == 0 ]] || fail "start -d with the user's CCTRL_AGENT: exit $rc: $CRASH_OUT"
    _crash_agent "start -d, user value" "$(_rf_session "$CRASH_OUT")" "--settings"
    out="$("$TMPDIR/tmux" show-environment -g CCTRL_AGENT 2>/dev/null || true)"
    [[ "$out" == CCTRL_AGENT=codex ]] || bad+="the user's CCTRL_AGENT=codex became: ${out:-nothing}; "
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: start -d leaves its agent choice out of a tmux server it starts, and keeps a CCTRL_AGENT the user set"
}

test_start_peer_leaves_profile_env_out_of_the_tmux_server() {
    _crash_setup rlfprofenv
    local rc=0 out bad=""
    cat > "$RF_COPY/profiles/secret.json" <<'JSON'
{"agents":{"claude":{"env":{"CCTRL_TEST_PROFILE_SECRET":"fake"}}}}
JSON
    # The fake agent also says what the profile gave it.
    cat > "$TMPDIR/claude" <<SH
#!/usr/bin/env bash
printf '%s secret=%s %s\n' "\$CCTRL_SESSION_NAME" "\${CCTRL_TEST_PROFILE_SECRET:-unset}" "\$*" >> "$RLF_DIR/agents"
printf '❯ \n'
exec sleep 60
SH
    chmod +x "$TMPDIR/claude"
    # A --peer launch with a profile that starts the server: the pane gets
    # the profile's env, the server's global environment does not.
    CRASH_OUT="$(unset CCTRL_TEST_PROFILE_SECRET; cd "$RF_PROJ" && _crash _rf start -d "$RF_PROJ" --agent claude --profile secret --peer peer-profenv)" || rc=$?
    [[ "$rc" == 0 ]] || fail "start -d --peer: exit $rc: $CRASH_OUT"
    _crash_agent "start -d --peer" "$(_rf_session "$CRASH_OUT")" "secret=fake"
    out="$("$TMPDIR/tmux" show-environment -g CCTRL_TEST_PROFILE_SECRET 2>&1 || true)"
    [[ "$out" != CCTRL_TEST_PROFILE_SECRET=* ]] || bad+="the server keeps $out; "
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: start -d --peer gives the profile's env to its pane only, never to a tmux server it starts"
}

test_global_agent_flag_stays_out_of_the_tmux_server() {
    _crash_setup rlfgagent
    local rc=0 out bad=""
    # `cctrl --agent claude start -d` starts the server: the pane runs claude,
    # the server's environment gets no CCTRL_AGENT.
    CRASH_OUT="$(unset CCTRL_AGENT; cd "$RF_PROJ" && _crash _rf --agent claude start -d "$RF_PROJ" --profile old)" || rc=$?
    [[ "$rc" == 0 ]] || fail "--agent claude start -d: exit $rc: $CRASH_OUT"
    _crash_agent "--agent claude start -d" "$(_rf_session "$CRASH_OUT")" "--settings"
    out="$("$TMPDIR/tmux" show-environment -g CCTRL_AGENT 2>&1 || true)"
    [[ "$out" != CCTRL_AGENT=* ]] || bad+="the server keeps $out; "
    _crash_end
    # Through --host the agent goes as the remote's own --agent flag (an
    # exported CCTRL_AGENT would stay in a server the remote launch starts).
    _remote_role_fixture gagent
    SSH_PRE_OUT='role=worker orch_kind=-' _remote_role --agent claude @k >/dev/null || true
    out="$(cat "$RR_LOG")"
    [[ "$out" != *CCTRL_AGENT=* ]] || bad+="--host still exports CCTRL_AGENT: $out; "
    [[ "$(tail -n 1 "$RR_LOG")" == *"cctrl\\ --agent\\ claude\\ @k"* ]] || bad+="--host lost the agent: $(tail -n 1 "$RR_LOG"); "
    [[ "$(head -n 1 "$RR_LOG")" == *"cctrl\\ --agent\\ claude\\ _role-resolve"* ]] || bad+="the preflight lost the agent: $(head -n 1 "$RR_LOG"); "
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: the global --agent flag reaches the pane (locally or through --host), never a tmux server the launch starts"
}

test_restore_leaves_nothing_of_its_own_in_the_tmux_server() {
    _crash_setup rlfleak
    local rc=0 out bad="" form s
    _rlf_snapshot
    # The restore starts the server.
    CRASH_OUT="$(_crash _rlf_snap_env session restore --from "$RLF_DIR/snapshots/latest.json" --yes)" || rc=$?
    [[ "$rc" == 0 ]] || fail "restore: exit $rc: $CRASH_OUT"
    _crash_agent restore "$RLF_S" "--resume $RLF_ID"
    out="$("$TMPDIR/tmux" show-environment -g)" || fail "no server environment"
    out="$(grep -E '^CCTRL_(LAUNCH_RECEIPT_FILE|ATTACH_PROMPT)=' <<< "$out" || true)"
    [[ -z "$out" ]] || bad+="the server keeps ${out//$'\n'/, }; "
    # A server that already hands a stale receipt path to its panes.
    while IFS= read -r form; do
        rc=0
        # shellcheck disable=SC2086
        CRASH_OUT="$(export CCTRL_LAUNCH_RECEIPT_FILE="$RLF_DIR/restore-gone/receipt-1.json"; cd "$RF_PROJ" && _crash _rf $form)" || rc=$?
        s="$(_rf_session "$CRASH_OUT")"
        if [[ "$rc" != 0 || -z "$s" ]]; then bad+="$form: exit $rc with a stale receipt path; "; continue; fi
        _crash_agent "$form" "$s" "--settings"
    done <<FORMS
start -d $RF_PROJ --agent claude --profile old
start -d $RF_PROJ --agent claude --profile old --no-health-check
start --agent claude --profile old
FORMS
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: a restore leaves its receipt path and attach answer out of the tmux server, and a stale receipt path fails no launch"
}

test_restore_fails_a_row_whose_launch_wrote_no_receipt() {
    _crash_setup rlfnorcpt
    local rc=0 out bad="" json stub="$TMPDIR/rlfnorcpt-stub" sess other
    # mktemp fails for the launch receipt only (a full or read-only scratch folder).
    mkdir -p "$stub"
    cat > "$stub/mktemp" <<'SH'
#!/usr/bin/env bash
case "$*" in *receipt-*.json.*) echo "fixture: no space left on device" >&2; exit 1 ;; esac
exec /usr/bin/mktemp "$@"
SH
    chmod +x "$stub/mktemp"
    RLF_ALSO="$RLF_OTHER" _rlf_snapshot
    # The other conversation runs before the restore (and keeps the tmux server up).
    out="$(cd "$RF_PROJ" && _crash _rf start -d "$RF_PROJ" -r "conv-rlfnorcpt-other" --agent claude --profile old --purpose "label other")" || fail "the live row did not start: $out"
    other="$(_rf_session "$out")"
    _crash_agent "live row" "$other" "conv-rlfnorcpt-other"
    # 1. The agent runs, but restore cannot tell which session it is: failed, not restored on a guess.
    out="$(PATH="$stub:$PATH" RLF_ALSO="$RLF_OTHER" _rlf_live_restore --json 2>&1)" || rc=$?
    json="$(sed -n '/^{/,$p' <<< "$out")"
    grep -qF -- "--resume $RLF_ID" "$RLF_DIR/agents" || fail "the fixture never ran the agent: $out"
    [[ "$rc" != 0 ]] || bad+="running agent: exit 0; "
    jq -e --arg id "$RLF_ID" 'any(.results[]; .provider_task_id == $id and .result == "failed" and (.reason | test("receipt")))' <<< "$json" >/dev/null \
        || bad+="running agent: $(jq -c --arg id "$RLF_ID" '[.results[] | select(.provider_task_id == $id) | {result,reason}]' <<< "$json"), counts $(jq -c .result_counts <<< "$json"); "
    # 2. The agent dies after it started: failed, never already-live on a retry.
    while IFS= read -r sess; do
        [[ -z "$sess" || "$sess" == "$other" ]] || "$TMPDIR/tmux" kill-session -t "=$sess" 2>/dev/null || true
    done < <("$TMPDIR/tmux" list-sessions -F '#{session_name}' 2>/dev/null || true)
    : > "$RLF_DIR/agents"
    cat > "$TMPDIR/claude" <<SH
#!/usr/bin/env bash
printf '%s %s\n' "\$CCTRL_SESSION_NAME" "\$*" >> "$RLF_DIR/agents"
printf '❯ \n'
sleep 1
echo "fixture: lost the API key" >&2
exit 3
SH
    rc=0
    out="$(PATH="$stub:$PATH" RLF_ALSO="$RLF_OTHER" _rlf_live_restore --json 2>&1)" || rc=$?
    json="$(sed -n '/^{/,$p' <<< "$out")"
    grep -qF -- "--resume $RLF_ID" "$RLF_DIR/agents" || fail "the fixture never ran the dying agent: $out"
    [[ "$rc" != 0 ]] || bad+="dying agent: exit 0; "
    jq -e --arg id "$RLF_ID" 'any(.results[]; .provider_task_id == $id and .result == "failed" and (.reason | test("exited") and test("receipt")))' <<< "$json" >/dev/null \
        || bad+="dying agent: $(jq -c --arg id "$RLF_ID" '[.results[] | select(.provider_task_id == $id) | {result,reason}]' <<< "$json"); "
    jq -e 'any(.results[]; .provider_task_id == "conv-rlfnorcpt-other" and .result == "already-live")' <<< "$json" >/dev/null || bad+="the live row is not already-live; "
    [[ "$(jq -r '"\(.result_counts.failed)/\(.result_counts.already_live)/\(.result_counts.restored)"' <<< "$json")" == 1/1/0 ]] \
        || bad+="dying agent summary: $(jq -c .result_counts <<< "$json"); "
    _crash_end
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: a restored row whose launch wrote no receipt is failed, never restored on a guess or counted as already live"
}

_rlf_ask_faults() { # args: directory. From new-session on, the first ASK_FAILS questions about the session fail with ASK_MSG
    # The pane says that its agent runs once one was answered, and shows its prompt.
    local state="$1"
    mkdir -p "$state"
    mv "$TMPDIR/tmux-lrec" "$TMPDIR/tmux-fake-lrec"; mv "$TMPDIR/tmux" "$TMPDIR/tmux-fake"
    cat > "$TMPDIR/tmux" <<SH
#!/usr/bin/env bash
case "\$1" in
    new-session) : > "$state/new" ;;
    has-session)
        if [[ -e "$state/new" ]]; then
            echo x >> "$state/asked"
            if (( \$(wc -l < "$state/asked") <= ASK_FAILS )); then
                [[ -z "\$ASK_MSG" ]] || echo "\$ASK_MSG" >&2
                exit 1
            fi
            : > "$state/answered"
            exit 0
        fi ;;
    capture-pane) [[ ! -e "$state/new" ]] || { echo '❯ '; exit 0; } ;;
    show-options) [[ "\$*" != *@cctrl_agent_started* ]] || { [[ ! -e "$state/answered" ]] || echo 1; exit 0; } ;;
esac
exec "$TMPDIR/tmux-fake" "\$@"
SH
    chmod +x "$TMPDIR/tmux"
}
_rlf_ask_reset() { # args: directory. Before each launch of a fault case
    rm -f "$1/new" "$1/asked" "$1/answered"
    jq 'del(.health_status,.health_reason)' "$RLF_REC" > "$RLF_REC.tmp" && mv "$RLF_REC.tmp" "$RLF_REC"
}

test_start_believes_only_a_confirmed_end_of_its_session() {
    _rlf_setup rlfconfirm
    local rc out what fails msg want state="$RLF_DIR/ask"
    _rlf_ask_faults "$state"
    while IFS='|' read -r what fails msg want; do
        _rlf_ask_reset "$state"
        rc=0; out="$(ASK_FAILS="$fails" ASK_MSG="$msg" CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --no-health-check --profile new "$RF_PROJ")" || rc=$?
        [[ -s "$state/asked" ]] || fail "$what: the fixture injected nothing: $out"
        if [[ "$want" == ended ]]; then
            [[ "$rc" == 1 && "$out" == *"did not start"* && "$(jq -r .health_status "$RLF_REC")" == exited ]] || fail "$what: rc $rc, $(jq -c .health_status "$RLF_REC"): $out"
            continue
        fi
        [[ "$rc" == 0 && "$out" == *"session started"* ]] || fail "$what: a live session was reported as not started, rc $rc: $out"
        [[ "$(jq -r '.health_status // "-"' "$RLF_REC") $(_rlf_facts)" == "- new new-model" ]] || fail "$what: the record was changed: $(jq -c .health_status "$RLF_REC") $(_rlf_facts)"
        if [[ "$want" == unknown ]]; then assert_contains "$out" "tmux did not answer"; else assert_not_contains "$out" "tmux did not answer"; fi
    done <<'CASES'
one failure without a word|1||started
one wrong answer|1|can't find session: x|started
one refused connection|1|no server running on /tmp/x|started
tmux never answers|999|server exited unexpectedly|unknown
the session is gone|999|can't find session: x|ended
the server is gone|999|error connecting to /tmp/x (No such file or directory)|ended
CASES
    echo "ok: a launch counts as ended only when tmux confirms that its session is gone"
}

test_health_check_believes_only_a_confirmed_end_of_its_session() {
    _rlf_setup rlfhconf
    local rc out what fails msg want state="$RLF_DIR/ask" bad="" began
    _rlf_ask_faults "$state"
    while IFS='|' read -r what fails msg want; do
        _rlf_ask_reset "$state"
        rc=0; began=$SECONDS
        out="$(ASK_FAILS="$fails" ASK_MSG="$msg" CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --health-check-timeout 8 --profile new "$RF_PROJ")" || rc=$?
        [[ -s "$state/asked" ]] || fail "$what: the fixture injected nothing: $out"
        (( SECONDS - began < 25 )) || bad+="$what: took $((SECONDS - began)) s; "
        if [[ "$want" == exited ]]; then
            [[ "$rc" == 1 && "$out" == *"did not start"* && "$(wc -l < "$state/asked")" -eq 2 ]] || bad+="$what: exit $rc after $(wc -l < "$state/asked") questions; "
        else
            [[ "$rc" == 0 && "$out" == *"session started"* ]] || bad+="$what: a live session was reported as ended, exit $rc; "
        fi
        [[ "$(jq -r '.health_status // "-"' "$RLF_REC")" == "$want" ]] || bad+="$what: health $(jq -r '.health_status // "-"' "$RLF_REC"), not $want; "
        if [[ "$want" == timeout ]]; then [[ "$out" == *"tmux did not answer"* ]] || bad+="$what: the reason is not named; "; fi
    done <<'CASES'
one failure without a word|1||ready
one wrong answer|1|can't find session: x|ready
one refused connection|1|no server running on /tmp/x|ready
tmux never answers|999|server exited unexpectedly|timeout
the session is gone|999|can't find session: x|exited
the server is gone|999|error connecting to /tmp/x (No such file or directory)|exited
CASES
    [[ -z "$bad" ]] || fail "$bad"
    echo "ok: the startup check reports an end only when tmux confirms that the session is gone"
}

test_failed_or_refused_resume_keeps_the_recorded_launch() {
    _rlf_setup rlffail
    local out before rc gone legacy
    before="$(_rlf_shape)"
    # Refused before anything starts.
    rc=0; out="$(_rlf -r "$RLF_ID" --profile missing "$RF_PROJ")" || rc=$?
    [[ "$rc" != 0 && "$(_rlf_shape)" == "$before" ]] || fail "an unknown profile (rc $rc) changed the record: $(_rlf_shape)"
    # tmux could not start the session.
    rc=0; out="$(TMUX_FAKE_FAIL_NEW_SESSION="$RLF_S" _rlf -r "$RLF_ID" --profile new --mcp minimal --role worker -n "label two" "$RF_PROJ")" || rc=$?
    assert_contains "$out" "could not start tmux session"
    [[ "$rc" != 0 && "$(_rlf_shape)" == "$before" ]] || fail "a failed start (rc $rc) changed the record: $before -> $(_rlf_shape)"
    # The agent exited during startup.
    rm "$RF_COPY/lib"; mkdir "$RF_COPY/lib"
    printf '_health_check_run() { return 1; }\n' > "$RF_COPY/lib/health-check.sh"
    rc=0; out="$(CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --profile new --mcp minimal --peer other-rlffail --role worker -n "label two" "$RF_PROJ")" || rc=$?
    assert_contains "$out" "did not start"
    [[ "$rc" != 0 && "$(_rlf_shape)" == "$before" ]] || fail "an agent that exited at startup (rc $rc) changed the record: $before -> $(_rlf_shape)"
    _rlf_same_identity "failed resumes"
    # A record without the newer fields gets none of them back as empty ones.
    jq 'del(.profile,.profile_source,.auth_backend,.requested_model,.profile_file,.claude_config_dir,.mcp_mode)' "$RLF_REC" > "$RLF_REC.tmp" && mv "$RLF_REC.tmp" "$RLF_REC"
    legacy="$(_rlf_shape)"
    out="$(CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --profile new "$RF_PROJ" || true)"
    gone="$(_rlf_shape)"
    [[ "$gone" == "$legacy" ]] || fail "an older record was not put back as it was: $legacy -> $gone"
    echo "ok: a refused or failed resume leaves the recorded launch as it was"
}

test_realign_replays_the_profile_last_launched() {
    _rlf_setup rlfral
    local out
    out="$(_rlf -r "$RLF_ID" --profile new --permission-mode plan "$RF_PROJ")"
    local s; s="$(_rf_session "$out")"
    _p2_live "$s"
    : > "$RF_LOG"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" TMUX_FAKE_STATE="$P2_STATE" CCTRL_HOST_PREFIX=ms CCTRL_PURPOSE_PROMPT=never CCTRL_ATTACH_PROMPT=never CCTRL_NO_MAIN=1 \
        "$BASH" -c 'source "$0"; _session_realign "$1" "$2" "$3" "label one"' "$RF_COPY/cctrl" "$s" "$RF_PROJ" "$RLF_ID" 2>&1 </dev/null)" || fail "realign: $out"
    out="$(grep '^SHELL_CMD=' "$RF_LOG")"
    assert_contains "$out" "--profile new"
    assert_contains "$out" "--permission-mode plan"
    [[ "$(_rlf_facts) $(jq -r .permission_mode <<< "$(_rlf_flags)")" == "new new-model plan" ]] || fail "after the realign: $(_rlf_flags)"
    _rlf_same_identity realign
    echo "ok: a realign relaunches with the profile and permission mode last used and keeps them recorded"
}

test_resume_through_host_updates_the_remote_record() {
    _rlf_setup rlfhost
    local out
    # What --host runs on the remote machine.
    out="$(CCTRL_HOST_PREFIX=ms _p2 start -d --agent claude --profile new --resume="$RLF_ID" "$RF_PROJ")"
    [[ "$(_rlf_facts)" == "new new-model" ]] || fail "record: $(_rlf_facts): $out"
    assert_contains "$(_lrec_get "$RLF_ID" launch_command)" "--resume=$RLF_ID"
    _rlf_same_identity "--host resume"
    echo "ok: the launch --host runs records its profile too"
}

test_promoted_relaunch_updates_the_launch_command_too() {
    # -c or a picker resume learns its conversation after the launch: its
    # provisional record is merged into the conversation's own one.
    _rlf_setup rlfprom
    local out prov
    out="$(_rlf -c --profile new "$RF_PROJ")"
    prov="$(_lrec_byname "$(_rf_session "$out")")"
    [[ "${prov##*/}" == launch-*.json ]] || fail "expected a provisional record: $prov"
    CCTRL_HOST_PREFIX=ms cctrl_source_eval '_session_update_metadata_field "$1" conversation_id "$2"' "$(_rf_session "$out")" "$RLF_ID" || fail "promotion failed"
    [[ "$(_rlf_facts) $(jq -r '.model // "-"' <<< "$(_rlf_flags)")" == "new new-model -" ]] || fail "flags: $(_rlf_flags)"
    [[ -z "$(_lrec_get "$RLF_ID" mcp_mode)" ]] || fail "mcp_mode: $(_lrec_get "$RLF_ID" mcp_mode)"
    # An older launch that is merged late does not win.
    local before rec2="$CCTRL_SESSION_METADATA_DIR/launch-00000000-0000-4000-8000-000000000f11.json"
    before="$(_rlf_shape)"
    jq --arg s "$(_rf_session "$out")" '.provider_task_id=null | .conversation_id=null | .lifecycle_state="provisional" | .provisional_launch_id="00000000-0000-4000-8000-000000000f11"
        | .created_at="2020-01-01T00:00:00Z" | .profile="old" | .launch_command="cctrl start --profile old" | .ownership_evidence |= map(.observed_at="2020-01-01T00:00:00Z")' "$RLF_REC" > "$rec2"
    cctrl_source_eval '_task_record_promote_legacy "$1" "$2"' "$rec2" "$RLF_ID" >/dev/null || fail "late promotion failed"
    rm -f "$rec2"
    [[ "$(_rlf_shape)" == "$before" ]] || fail "an older launch replaced the newer one: $before -> $(_rlf_shape)"
    echo "ok: a relaunch that learns its conversation later records its whole launch"
}

_rlf_failing_health() { # args: shell code run while the failing launch waits for its agent
    if [[ -L "$RF_COPY/lib" ]]; then rm -f "$RF_COPY/lib"; mkdir "$RF_COPY/lib"; fi
    ln -sf "$ROOT"/lib/*.py "$RF_COPY/lib/"
    printf '_health_check_run() {\n%s\nreturn 1\n}\n' "$1" > "$RF_COPY/lib/health-check.sh"
}

test_restore_keeps_codex_sandbox_and_approval() {
    local out form want
    _rlf_setup rlfsb codex
    while IFS='|' read -r form want; do
        # shellcheck disable=SC2086
        out="$(_rlf -r "$RLF_ID" $form "$RF_PROJ")"
        [[ -n "$(_rf_session "$out")" ]] || fail "launch with $form failed: $out"
        [[ "$(_rlf_flags | jq -r '[.sandbox // "-", .ask_for_approval // "-"] | join(" ")')" == "$want" ]] \
            || fail "after a launch with $form a restore would use: $(_rlf_flags)"
    done <<'FORMS'
-s read-only|read-only -
-sread-only -a untrusted|read-only untrusted
--sandbox=workspace-write --ask-for-approval=on-request|workspace-write on-request
--yolo -s read-only|read-only -
--yolo|- -
-a never -s read-only|read-only never
FORMS
    _rlf_snapshot
    out="$(_rlf_restored)"
    assert_contains "$out" "--sandbox read-only"
    assert_contains "$out" "--ask-for-approval never"
    # A setting the restore cannot replay: the strict one, and it says so.
    out="$(_rlf -r "$RLF_ID" -a never --config=sandbox_workspace_write.network_access=false "$RF_PROJ")"
    _rlf_snapshot
    out="$(_rlf_snap_env session restore --from "$RLF_DIR/snapshots/latest.json" --yes)" || fail "restore failed: $out"
    assert_contains "$out" "-c sandbox_workspace_write.network_access"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "--sandbox read-only"
    echo "ok: a restore starts Codex with the recorded sandbox and approval, never with --yolo instead"
}

test_replay_keeps_claude_permission_mode() {
    _rlf_setup rlfpm
    local out s
    out="$(_rlf -r "$RLF_ID" --permission-mode=plan --permission-mode acceptEdits "$RF_PROJ")"
    _rlf_snapshot
    out="$(_rlf_restored)"
    assert_contains "$out" "--permission-mode=plan"
    out="$(_rlf -r "$RLF_ID" '--disallowedTools=Bash' "$RF_PROJ")"
    s="$(_rf_session "$out")"
    _rlf_snapshot
    out="$(_rlf_snap_env session restore --from "$RLF_DIR/snapshots/latest.json" --yes)" || fail "restore failed: $out"
    assert_contains "$out" "--disallowedTools"
    assert_contains "$(grep '^SHELL_CMD=' "$RF_LOG")" "--permission-mode=plan"
    # A realign reads the same flags, from the record as it was launched.
    out="$(_rlf -r "$RLF_ID" '--disallowedTools=Bash' "$RF_PROJ")"
    s="$(_rf_session "$out")"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$RF_LOG" CCTRL_HOST_PREFIX=ms CCTRL_NO_MAIN=1 \
        "$BASH" -c 'source "$0"; _session_realign_flags "$1" no-role' "$RF_COPY/cctrl" "$s" 2>&1 </dev/null)" || fail "realign flags: $out"
    assert_contains "$out" "--permission-mode=plan"
    assert_contains "$out" "--disallowedTools"
    echo "ok: a restore and a realign never start Claude with more permissions than its last launch"
}

test_fork_leaves_the_forked_record_alone() {
    _rlf_setup rlffork
    local out sum form prov
    sum="$(cksum < "$RLF_REC")"
    for form in "-r $RLF_ID --fork-session" "--fork-session --resume=$RLF_ID"; do
        # shellcheck disable=SC2086
        out="$(_rlf $form --profile new --yolo --mcp minimal -n "my fork" "$RF_PROJ")"
        [[ -n "$(_rf_session "$out")" ]] || fail "fork failed: $out"
        [[ "$(cksum < "$RLF_REC")" == "$sum" ]] || fail "a fork ($form) wrote into the record of the conversation it forks: $(_rlf_shape)"
        prov="$CCTRL_SESSION_METADATA_DIR/$(grep -l '"purpose": "my fork"' "$CCTRL_SESSION_METADATA_DIR"/launch-*.json | head -n 1 | sed 's|.*/||')"
        [[ "$(jq -r '[.profile,.mcp_mode,.lineage.forked_from_id] | join("|")' "$prov")" == "new|minimal|$RLF_ID" ]] || fail "the fork has no record of its own: $(jq -c . "$prov")"
        # Not even when the fork is taken for the conversation it started from.
        if cctrl_source_eval '_task_record_promote_legacy "$1" "$2"' "$prov" "$RLF_ID" >/dev/null 2>&1; then fail "the fork was merged into the forked record"; fi
        [[ "$(cksum < "$RLF_REC")" == "$sum" ]] || fail "promoting the fork changed the forked record"
        out="$(cctrl_source_eval '_task_record_promote_legacy "$1" "$2"' "$prov" "conv-fork-${#form}")" || fail "the fork could not get its own id"
        [[ "$(jq -r .profile "$out")" == new ]] || fail "fork record: $(jq -c . "$out")"
        rm -f "$out"
    done
    echo "ok: a fork gets a record of its own and leaves the forked one byte-identical"
}

test_failed_launch_puts_back_only_its_own_writes() {
    _rlf_setup rlfrace
    local out before want
    # Another launch of the conversation records itself while this one fails.
    # It is the same command, so only the record of the launch tells them apart.
    _rlf_failing_health 'CCTRL_NO_HEALTH_CHECK=1 "$SCRIPT_DIR/cctrl" start -d --agent claude -r '"$RLF_ID"' --profile new --model loser "'"$RF_PROJ"'" >/dev/null 2>&1 </dev/null'
    out="$(CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --profile new --model loser "$RF_PROJ" || true)"
    assert_contains "$out" "did not start"
    [[ "$(_rlf_facts)" == "new loser" ]] || fail "a failed launch overwrote the launch that runs: $(_rlf_facts)"
    # The other launch records itself just before this one writes: that is what
    # goes back, not what this launch saw when it began.
    _rlf_failing_health ':'
    mkdir -p "$RLF_DIR/bin"
    cat > "$RLF_DIR/bin/jq" <<SHIM
#!/bin/bash
if [[ "\$*" == *"--arg launch_command "* && -e "$RLF_DIR/hook" ]]; then
    rm -f "$RLF_DIR/hook"
    CCTRL_NO_HEALTH_CHECK=1 "$RF_COPY/cctrl" start -d --agent claude -r "$RLF_ID" --profile old --model second "$RF_PROJ" >/dev/null 2>&1 </dev/null
fi
exec "$(command -v jq)" "\$@"
SHIM
    chmod +x "$RLF_DIR/bin/jq"; cp "$RLF_DIR/bin/jq" "$TMPDIR/jq"; : > "$RLF_DIR/hook"
    out="$(CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --profile new --model loser "$RF_PROJ" || true)"
    rm -f "$TMPDIR/jq"
    [[ ! -e "$RLF_DIR/hook" ]] || fail "the second launch did not run: $out"
    assert_contains "$out" "did not start"
    [[ "$(_rlf_facts)" == "old second" ]] || fail "the launch recorded just before was lost: $(_rlf_facts)"
    # A label and a role given while the launch fails stay; the rest goes back.
    before="$(_rlf_shape)"
    _rlf_failing_health '_session_update_metadata_field "$1" purpose "renamed" "$launch_rec"; _session_update_metadata_field "$1" role worker "$launch_rec"; _session_update_metadata_field "$1" orch_kind "" "$launch_rec"'
    out="$(CCTRL_NO_HEALTH_CHECK='' _rlf -r "$RLF_ID" --profile new --mcp minimal -n "label two" "$RF_PROJ" || true)"
    want="$(jq -cS '.purpose="renamed" | .role="worker" | .orch_kind=null' <<< "$before")"
    [[ "$(_rlf_shape)" == "$want" ]] || fail "a label or role given during the failed launch was lost: $want -> $(_rlf_shape)"
    echo "ok: a failed launch takes back only what it wrote itself"
}

test_failed_first_launch_keeps_a_record_another_launch_uses() {
    _rlf_setup rlffirst
    local id="conv-rlffirst-new" out rec f
    mkdir "$RLF_DIR/fake"
    for f in "$TMPDIR"/tmux*; do [[ ! -f "$f" ]] || cp "$f" "$RLF_DIR/fake/"; done  # other tests leave tmux* directories here
    cat > "$TMPDIR/tmux" <<SHIM
#!/bin/bash
if [[ "\$*" == *new-session* && -e "$RLF_DIR/hook" ]]; then
    rm -f "$RLF_DIR/hook"
    "$RF_COPY/cctrl" start -d --agent claude -r "$id" --profile new "$RF_PROJ" >/dev/null 2>&1 </dev/null
    exit 1
fi
exec "$RLF_DIR/fake/tmux" "\$@"
SHIM
    : > "$RLF_DIR/hook"
    out="$(_rlf -r "$id" --profile old "$RF_PROJ" || true)"
    cp "$RLF_DIR/fake/tmux" "$TMPDIR/tmux"
    assert_contains "$out" "could not start tmux session"
    rec="$(_lrec_file "$id" || true)"
    [[ -f "$rec" && "$(jq -r .profile "$rec")" == new ]] || fail "the failed launch removed the record of the one that runs: $out"
    echo "ok: a failed first launch keeps the record once another launch uses it"
}

_d10b_fixture() {
    # args: tag conv-id recorded-name [extra start flags...]
    # Seeds the conversation's canonical record with one launch, rewrites its
    # tmux name and pane anchor, and points the session index at it. Sets
    # RF_REC (record), RF_STATE (fake-tmux live state, empty) and D10B_SEED.
    local tag="$1" conv="$2" rec_name="$3" out digest
    shift 3
    _rf_setup "$tag" '{}'
    out="$(_rf start -d --agent claude "$@" -r "$conv" --purpose p "$RF_PROJ")"
    D10B_SEED="$(_rf_session "$out")"
    [[ -n "$D10B_SEED" ]] || fail "d10b seed launch failed: $out"
    RF_REC="$(grep -l "\"provider_task_id\": \"$conv\"" "$CCTRL_SESSION_METADATA_DIR"/task-*.json | head -n 1)"
    [[ -f "$RF_REC" ]] || fail "d10b: no canonical record for $conv"
    jq --arg n "$rec_name" --arg c "$(cd -P "$RF_PROJ" && pwd -P)" \
        '.tmux_session = $n | .name = $n | .cwd = $c | .pane_id = "%7" | .pane_pid = "4242"' \
        "$RF_REC" > "$RF_REC.tmp" && mv "$RF_REC.tmp" "$RF_REC"
    digest="$(printf '%s' "$rec_name" | shasum -a 256 | awk '{print $1}')"
    printf '%s\n' "${RF_REC##*/}" > "$CCTRL_SESSION_METADATA_DIR/.session-index-$digest.ref"
    RF_STATE="$TMPDIR/rf-$tag.state"
    : > "$RF_STATE"
    : > "$RF_LOG"
}

_d10b_resume() {
    # args: conv-id [more start args]; runs a resume under the fake live state
    local conv="$1"; shift
    TMUX_FAKE_STATE="$RF_STATE" CCTRL_LAUNCH_RECEIPT_FILE="$RF_PROJ.receipt" \
        _rf start -d --agent claude "$@" -r "$conv" --purpose p "$RF_PROJ"
}

test_d10b_resume_reuses_free_recorded_name() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b1 conv-d10b-t1-0001 TMUX--ms--work--3
    local out
    out="$(_d10b_resume conv-d10b-t1-0001)"
    [[ "$(_rf_session "$out")" == TMUX--ms--work--3 ]] || fail "expected the recorded name TMUX--ms--work--3: $out"
    grep -q 'new-session -d -s TMUX--ms--work--3' "$RF_LOG" || fail "tmux log has no new-session under the recorded name"
    [[ "$(jq -r .name_source "$RF_PROJ.receipt")" == recorded ]] || fail "receipt name_source: $(cat "$RF_PROJ.receipt")"
    assert_contains "$out" "resuming under the recorded name TMUX--ms--work--3"
    echo "ok: a resume by id keeps a free recorded name and says so in the receipt"
}

test_d10b_prefix_trap_uses_exact_probes() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b2 conv-d10b-t2-0001 TMUX--ms--work
    printf '$1:TMUX--ms--work--2\n' > "$RF_STATE"
    local out body
    out="$(_d10b_resume conv-d10b-t2-0001)"
    [[ "$(_rf_session "$out")" == TMUX--ms--work ]] \
        || fail "a live work--2 must not make the free recorded name look taken: $out"
    body="$(sed -n '/^_launch_resume_kept_name() {/,/^_launch_detached() {/p' "$ROOT/cctrl")"
    [[ "$body" == *'has-session'* || "$body" == *'display-message'* ]] || fail "helper extraction found no tmux probe"
    if grep -nE 'has-session -t "?\$|display-message[^|]* -t "?\$|has-session -t [A-Za-z]' <<< "$body" >/dev/null; then
        fail "a new tmux probe is not exact-match (=NAME)"
    fi
    echo "ok: the recorded-name probe is exact-match; a live NAME--2 does not shadow a free NAME"
}

test_d10b_held_by_self_refuses_65() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b3 conv-d10b-t3-0001 TMUX--ms--work--3
    printf '$1:TMUX--ms--work--3\n' > "$RF_STATE"
    local out rc=0 before after
    before="$(cksum < "$RF_REC")"
    out="$(TMUX_FAKE_ANCHOR='%7 4242' _d10b_resume conv-d10b-t3-0001)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected exit 65, got $rc: $out"
    assert_contains "$out" "cctrl session attach TMUX--ms--work--3"
    ! grep -q 'new-session' "$RF_LOG" || fail "a refused resume must not start a session"
    after="$(cksum < "$RF_REC")"
    [[ "$before" == "$after" ]] || fail "a refused resume changed the record"
    echo "ok: a resume of a conversation already live in its recorded name refuses with 65 and an attach hint"
}

test_d10b_held_by_another_takes_suffix() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b4 conv-d10b-t4-0001 TMUX--ms--work--3
    printf '$1:TMUX--ms--work--3\n$2:TMUX--ms--work\n' > "$RF_STATE"
    local out
    # A session that is not this conversation's: its index entry is not X's.
    rm -f "$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' TMUX--ms--work--3 | shasum -a 256 | awk '{print $1}').ref"
    out="$(TMUX_FAKE_ANCHOR='%9 1' _d10b_resume conv-d10b-t4-0001)"
    [[ "$(_rf_session "$out")" == TMUX--ms--work--2 ]] || fail "expected TMUX--ms--work--2: $out"
    assert_contains "$out" "held by another session"
    [[ "$(jq -r .name_source "$RF_PROJ.receipt")" == recorded-suffixed ]] || fail "receipt: $(cat "$RF_PROJ.receipt")"
    echo "ok: a recorded name held by another session resumes under the next free --N of its base"
}

test_d10b_real_flow_second_resume_while_live_refuses_65() {
    unset TMUX TMUX_PANE
    _rf_setup d10bb1 '{}'
    local state="$TMPDIR/rf-d10bb1.state" out rc=0 first nlog
    : > "$state"
    # No hand-written anchors or index: resume X, then resume X again while the
    # first is still live.
    out="$(TMUX_FAKE_STATE="$state" TMUX_FAKE_NEW_SESSION_LIVE=1 _rf start -d --agent claude -r conv-d10bb-1-0001 --purpose p "$RF_PROJ")"
    first="$(_rf_session "$out")"
    [[ -n "$first" ]] || fail "first resume failed: $out"
    grep -q "$first" "$state" || fail "fake tmux did not record the first session as live"
    nlog="$(grep -c 'new-session' "$RF_LOG" || true)"
    out="$(TMUX_FAKE_STATE="$state" TMUX_FAKE_NEW_SESSION_LIVE=1 _rf start -d --agent claude -r conv-d10bb-1-0001 --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "a second resume while the conversation is live must exit 65, got $rc: $out"
    assert_contains "$out" "cctrl session attach $first"
    [[ "$(grep -c 'new-session' "$RF_LOG" || true)" == "$nlog" ]] || fail "the refused resume started a session"
    echo "ok: resuming a conversation that a previous real resume left live refuses with 65"
}

test_d10b_real_flow_live_in_second_name_refuses_65() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10bb2 conv-d10bb-2-0001 TMUX--ms--work--3
    local out rc=0
    # work--3 and work are held by foreign sessions, so X resumes into work--2.
    rm -f "$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' TMUX--ms--work--3 | shasum -a 256 | awk '{print $1}').ref"
    printf '$1:TMUX--ms--work--3\n$2:TMUX--ms--work\n' > "$RF_STATE"
    out="$(TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_NEW_SESSION_LIVE=1 _d10b_resume conv-d10bb-2-0001)"
    [[ "$(_rf_session "$out")" == TMUX--ms--work--2 ]] || fail "expected work--2: $out"
    # work--3 frees up; X is still live in work--2: no second writer in work--3.
    printf '$7:TMUX--ms--work--2\n' > "$RF_STATE"
    : > "$RF_LOG"
    out="$(TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_NEW_SESSION_LIVE=1 _d10b_resume conv-d10bb-2-0001)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "X is live in work--2; a resume must exit 65, got $rc: $out"
    assert_contains "$out" "cctrl session attach TMUX--ms--work--2"
    ! grep -q 'new-session' "$RF_LOG" || fail "a refused resume started a session"
    # And with work--3 live again (foreign) the answer is the same: still 65.
    printf '$7:TMUX--ms--work--2\n$8:TMUX--ms--work--3\n' > "$RF_STATE"
    rc=0
    out="$(TMUX_FAKE_ANCHOR='%9 1' _d10b_resume conv-d10bb-2-0001)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "X live in work--2 with work--3 taken: expected 65, got $rc: $out"
    ! grep -q 'new-session' "$RF_LOG" || fail "a refused resume started a session"
    echo "ok: a conversation live under a second name is refused whether the recorded name is free or taken"
}

test_d10b_foreign_holder_of_recorded_name_is_not_taken_for_x() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10bb5 conv-d10bb-5-0001 TMUX--ms--work--3
    local out rc=0 idx3
    idx3="$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' TMUX--ms--work--3 | shasum -a 256 | awk '{print $1}').ref"
    # Foreign F (index: its own record) holds the recorded name; X resumes into work--2.
    printf 'launch-foreign-record.json\n' > "$idx3"
    printf '$1:TMUX--ms--work--3\n$2:TMUX--ms--work\n' > "$RF_STATE"
    out="$(TMUX_FAKE_ANCHOR='%9 1' TMUX_FAKE_NEW_SESSION_LIVE=1 _d10b_resume conv-d10bb-5-0001)"
    [[ "$(_rf_session "$out")" == TMUX--ms--work--2 ]] || fail "expected work--2: $out"
    [[ "$(head -1 "$idx3")" == launch-foreign-record.json ]] \
        || fail "a suffixed resume repointed the foreign holder's index entry: $(head -1 "$idx3")"
    # X exits; only F (work--3) and work remain. Resuming X must launch, not
    # refuse and point at F.
    printf '$1:TMUX--ms--work--3\n$2:TMUX--ms--work\n' > "$RF_STATE"
    : > "$RF_LOG"
    out="$(TMUX_FAKE_ANCHOR='%9 1' _d10b_resume conv-d10bb-5-0001)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "X is not live; a foreign holder of its recorded name must not block the resume (rc=$rc): $out"
    assert_not_contains "$out" "already live"
    grep -q 'new-session' "$RF_LOG" || fail "the resume did not launch"
    # A stale index entry from older cctrl (work--3 -> X while F holds it) is also ignored.
    printf '%s\n' "${RF_REC##*/}" > "$idx3"
    rc=0
    out="$(TMUX_FAKE_ANCHOR='%9 1' _d10b_resume conv-d10bb-5-0001)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a stale index entry on a foreign session must not count as X (rc=$rc): $out"
    echo "ok: a foreign session holding X's recorded name is never taken for X, and its index is not repointed"
}

test_d10b_anchor_only_match_refuses_65() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10bb3 conv-d10bb-3-0001 TMUX--ms--work--3
    # The live pane is the recorded pane, but the index entry points elsewhere.
    rm -f "$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' TMUX--ms--work--3 | shasum -a 256 | awk '{print $1}').ref"
    printf '$1:TMUX--ms--elsewhere\n' > "$RF_STATE"
    local out rc=0
    out="$(TMUX_FAKE_ANCHOR='%7 4242' _d10b_resume conv-d10bb-3-0001)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "a live pane matching the record anchor must refuse, got $rc: $out"
    assert_contains "$out" "cctrl session attach TMUX--ms--elsewhere"
    echo "ok: a live pane matching the recorded anchor refuses even when no index entry says so"
}

test_d10b_no_launch_evidence_falls_back_to_index_match() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10bf1 conv-d10bf-1-0001 TMUX--ms--work--3
    # A record with NO cctrl-launch evidence: the index-only match applies, even
    # though the live pane is not the recorded anchor.
    jq '.ownership_evidence = ((.ownership_evidence // []) | map(select(type != "object" or .source != "cctrl-launch")))' \
        "$RF_REC" > "$RF_REC.tmp" && mv "$RF_REC.tmp" "$RF_REC"
    printf '$1:TMUX--ms--work--3\n' > "$RF_STATE"
    local out rc=0
    out="$(TMUX_FAKE_ANCHOR='%9 1' _d10b_resume conv-d10bf-1-0001)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "no launch evidence: an indexed live session must refuse, got $rc: $out"
    assert_contains "$out" "cctrl session attach TMUX--ms--work--3"
    ! grep -q 'new-session' "$RF_LOG" || fail "a refused resume must not start a session"
    echo "ok: a record without cctrl-launch evidence falls back to the index-only match"
}

test_d10b_failed_resume_removes_new_index_entry() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10bf2 conv-d10bf-2-0001 TMUX--ms--work--3
    local idx3 out
    idx3="$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' TMUX--ms--work--3 | shasum -a 256 | awk '{print $1}').ref"
    rm -f "$idx3"
    out="$(TMUX_FAKE_FAIL_NEW_SESSION=TMUX--ms--work--3 _d10b_resume conv-d10bf-2-0001 || true)"
    [[ -f "$RF_REC" ]] || fail "the canonical record was deleted: $out"
    [[ ! -e "$idx3" ]] || fail "a failed new-session left an index entry for a name that had none: $(head -1 "$idx3")"
    echo "ok: a failed resume removes the index entry it created for a name with no prior entry"
}

test_d10b_failed_first_resume_leaves_no_new_record() {
    unset TMUX TMUX_PANE
    _rf_setup d10bb4 '{}'
    local out derived rc=0 n idx
    # Learn the derived name with a throwaway resume of another conversation.
    out="$(_rf start -d --agent claude -r conv-d10bb-4-other --purpose p "$RF_PROJ")"
    derived="$(_rf_session "$out")"
    n="$({ ls "$CCTRL_SESSION_METADATA_DIR"/task-*.json 2>/dev/null || true; } | wc -l | tr -d ' ')"
    out="$(TMUX_FAKE_FAIL_NEW_SESSION="$derived" _rf start -d --agent claude -r conv-d10bb-4-0001 --purpose p "$RF_PROJ")" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "the failed launch must fail: $out"
    ! grep -l '"provider_task_id": "conv-d10bb-4-0001"' "$CCTRL_SESSION_METADATA_DIR"/task-*.json >/dev/null 2>&1 \
        || fail "a failed first resume left a new active record for a session that is not running"
    [[ "$({ ls "$CCTRL_SESSION_METADATA_DIR"/task-*.json 2>/dev/null || true; } | wc -l | tr -d ' ')" == "$n" ]] || fail "record count changed"
    idx="$(head -1 "$CCTRL_SESSION_METADATA_DIR/.session-index-$(printf '%s' "$derived" | shasum -a 256 | awk '{print $1}').ref" 2>/dev/null || true)"
    [[ -z "$idx" || -f "$CCTRL_SESSION_METADATA_DIR/$idx" ]] || fail "the session index dangles at $idx"
    assert_not_contains "$out" "now names"
    echo "ok: a failed resume that created the record removes it and leaves no dangling index"
}

test_d10b_held_proof_start_time_is_bounded() {
    local body
    body="$(sed -n '/^_launch_resume_live_holder() {/,/^_launch_detached() {/p' "$ROOT/cctrl")"
    [[ "$body" == *'_session_tmux_host_process_started "$s" "$pane_pid" "$run_bound"'* ]] \
        || fail "the start-time lookup in the live-holder proof is unbounded"
    [[ "$body" == *'_tmux_run_with_timeout list-sessions'* && "$body" == *'_tmux_run_with_timeout display-message'* ]] \
        || fail "the live-holder tmux probes are unbounded"
    echo "ok: the live-holder start-time lookup carries a bound"
}

test_d10b_different_cwd_uses_derived_name() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b5 conv-d10b-t5-0001 TMUX--ms--work--3
    jq --arg c "$TMPDIR" '.cwd = $c' "$RF_REC" > "$RF_REC.tmp" && mv "$RF_REC.tmp" "$RF_REC"
    local out
    out="$(_d10b_resume conv-d10b-t5-0001)"
    [[ "$(_rf_session "$out")" == "$D10B_SEED" ]] || fail "a different cwd must use the derived name ($D10B_SEED): $out"
    assert_contains "$out" "cwd"
    [[ "$(jq -r .name_source "$RF_PROJ.receipt")" == derived ]] || fail "receipt: $(cat "$RF_PROJ.receipt")"
    echo "ok: a recorded name from another cwd is not adopted"
}

test_d10b_repo_orchestrator_family_check() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b6 conv-d10b-t6-0001 TMUX--ms--work --orch-kind repo
    local out derived="$D10B_SEED"
    [[ "$derived" == TMUX--ms--orch-* ]] || fail "seed should be an orch name: $derived"
    out="$(_d10b_resume conv-d10b-t6-0001)"
    [[ "$(_rf_session "$out")" == "$derived" ]] || fail "a worker-shaped recorded name must not propagate to a repo orchestrator: $out"
    jq --arg n "$derived--2" '.tmux_session = $n | .name = $n' "$RF_REC" > "$RF_REC.tmp" && mv "$RF_REC.tmp" "$RF_REC"
    out="$(_d10b_resume conv-d10b-t6-0001)"
    [[ "$(_rf_session "$out")" == "$derived--2" ]] || fail "an orch-family recorded name should be kept: $out"
    echo "ok: a repo orchestrator keeps only orch-family recorded names"
}

test_d10b_fleet_record_is_unchanged() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b7 conv-d10b-t7-0001 TMUX--ms--work --orch-kind fleet
    local out
    out="$(_d10b_resume conv-d10b-t7-0001)"
    [[ "$(_rf_session "$out")" == TMUX--ms--fleet-claude ]] || fail "a fleet record must keep the fleet-<agent> name: $out"
    echo "ok: a fleet manager resume still names itself fleet-<agent>"
}

test_d10b_keep_name_off_switch() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b8 conv-d10b-t8-0001 TMUX--ms--work--3
    local out
    out="$(CCTRL_RESUME_KEEP_NAME=0 _d10b_resume conv-d10b-t8-0001)"
    [[ "$(_rf_session "$out")" == "$D10B_SEED" ]] || fail "CCTRL_RESUME_KEEP_NAME=0 must use the derived name: $out"
    echo "ok: CCTRL_RESUME_KEEP_NAME=0 restores the derived name"
}

test_d10b_inline_resume_forms_keep_the_name() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b9 conv-d10b-t9-0001 TMUX--ms--work--3
    local out form
    for form in --resume=conv-d10b-t9-0001 -r=conv-d10b-t9-0001; do
        out="$(TMUX_FAKE_STATE="$RF_STATE" CCTRL_LAUNCH_RECEIPT_FILE="$RF_PROJ.receipt" _rf start -d --agent claude "$form" --purpose p "$RF_PROJ")"
        [[ "$(_rf_session "$out")" == TMUX--ms--work--3 ]] || fail "$form should keep the recorded name: $out"
    done
    out="$(TMUX_FAKE_STATE="$RF_STATE" _rf start -d --agent claude --resume=--foo-bar-baz1 --purpose p "$RF_PROJ")"
    [[ "$(_rf_session "$out")" != TMUX--ms--work--3 ]] || fail "--resume=--foo must not be taken as an id: $out"
    echo "ok: --resume=<id> and -r=<id> resume by id; a flag-shaped value does not"
}

test_d10b_missing_host_id_is_silent_and_writes_nothing() {
    local d="$TMPDIR/d10b-nohost" rc=0
    mkdir -p "$d"
    rm -f "$d/host-id"
    cctrl_source_eval 'CCTRL_HOST_ID_FILE="$1/host-id"; _launch_resume_kept_name claude conv-d10b-t10-0001 "$1" "" ctx' "$d" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "missing host id must decline the recorded name (rc=$rc)"
    [[ ! -e "$d/host-id" ]] || fail "the read-only name lookup created a host-id file"
    echo "ok: a missing host id declines the recorded name and creates nothing"
}

test_d10b_foreign_device_and_placeholder_names_declined() {
    unset TMUX TMUX_PANE
    _d10b_fixture d10b12 conv-d10b-t12-0001 TMUX--mbp--work--3
    local out
    out="$(_d10b_resume conv-d10b-t12-0001)"
    [[ "$(_rf_session "$out")" == "$D10B_SEED" ]] || fail "a name minted under another device tag must not be adopted: $out"
    assert_contains "$out" "another device tag"
    jq '.tmux_session = "TMUX--ms--keeper" | .name = "TMUX--ms--keeper"' "$RF_REC" > "$RF_REC.tmp" && mv "$RF_REC.tmp" "$RF_REC"
    local rc=0
    cctrl_source_eval '_tmux_routing_active() { return 0; }; _CCTRL_TMUX_PLACEHOLDERS="TMUX--ms--keeper$2"; CCTRL_HOST_PREFIX=ms; _launch_resume_kept_name claude conv-d10b-t12-0001 "$1" "" ctx' "$RF_PROJ" $'\n' || rc=$?
    [[ "$rc" -eq 1 ]] || fail "a placeholder recorded name must be declined (rc=$rc)"
    echo "ok: foreign-device and placeholder recorded names are not adopted"
}

test_d10b_bare_resume_prints_hint_only() {
    unset TMUX TMUX_PANE
    _rf_setup d10b13 '{}'
    local out sess
    out="$(_rf start -d --agent claude -r --purpose p "$RF_PROJ")"
    assert_contains "$out" "a bare --resume cannot keep a recorded name"
    assert_contains "$out" "cctrl start -r <id>"
    sess="$(_rf_session "$out")"
    [[ "$sess" == TMUX--ms--rf-d10b13-proj ]] || fail "a bare resume must keep the derived name, got: $out"
    grep -q 'new-session -d -s TMUX--ms--rf-d10b13-proj' "$RF_LOG" || fail "bare resume did not launch under the derived name"
    out="$(_rf start -d --agent claude -r conv-d10b-t13-0001 --purpose p "$RF_PROJ")"
    [[ "$out" != *"a bare --resume"* ]] || fail "a resume by id must not print the bare-resume hint: $out"
    echo "ok: a bare --resume prints the hint and is otherwise unchanged"
}

test_snapshot_launch_flags_carry_role_and_kind() {
    _rf_setup snapflags '{}'
    local out sess flags
    out="$(_rf start -d --orch-kind repo --purpose p "$RF_PROJ")"
    sess="$(_rf_session "$out")"
    flags="$(python3 "$ROOT/lib/snapshot_restore.py" launch-flags --metadata-dir "$CCTRL_SESSION_METADATA_DIR" --name "$sess")"
    [[ "$(jq -r '.role + "/" + .orch_kind' <<< "$flags")" == orchestrator/repo ]] || fail "launch_flags missing role: $flags"
    echo "ok: launch_flags carry role and orch_kind"
}

_restore_role_fixture() {
    # args: dir. A restore fixture whose cctrl row points at a real temp cwd so a
    # real _launch_detached (fake tmux) can run.
    local dir="$1"
    _restore_fixture "$dir"
    make_fake_tmux "$dir/bin/tmux"   # has-session says "not live", so the real launcher can pick a name
    mkdir -p "$dir/work"
    jq --arg w "$dir/work" '.tasks[].cwd = $w' "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    jq --arg w "$dir/work" '.rows[].cwd = $w' "$dir/catalogue.json" > "$dir/cat.tmp" && mv "$dir/cat.tmp" "$dir/catalogue.json"
}

_restore_run_real() {
    # Like _restore_run but WITHOUT the launch-log seam: the real
    # _launch_detached runs against the fixture's fake tmux, in this
    # fixture's private metadata dir.
    local dir="$1"
    shift
    PATH="$dir/bin:$PATH" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" \
        CCTRL_RESTORE_CATALOGUE_FILE="$dir/catalogue.json" CCTRL_RESTORE_PROCESS_FILE="$dir/process.json" \
        CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$dir/codex.json" CCTRL_FAKE_MEM_FREE_PCT=80 CCTRL_FAKE_SWAP_MB=0 \
        CCTRL_FAKE_LOAD1=1 CCTRL_FAKE_COMPRESSED_PCT=1 CCTRL_FAKE_SWAPINS=0 CCTRL_RESTORE_GATE_SAMPLE=0 CCTRL_DATA_DIR="$dir/data" \
        CCTRL_RESTORE_MAX_ACTIVE=10 CCTRL_RESTORE_WAVE_SIZE=2 CCTRL_RESTORE_WAVE_PAUSE=0 CCTRL_NO_HEALTH_CHECK=1 \
        CCTRL_PURPOSE_PROMPT=never \
        "$ROOT/cctrl" session restore --from "$dir/snapshots/latest.json" "$@"
}

test_restore_replays_role_and_kind() {
    local dir="$TMPDIR/restore-role"
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {role:"orchestrator",orch_kind:"repo"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    assert_contains "$(grep -- '--resume\|-r conv-aaa-111' "$dir/launch.log" | head -n 1)" "--role orchestrator --orch-kind repo"
    echo "ok: restore replays role and orch_kind from launch_flags"
}

test_restore_legacy_row_infers_orchestrator_from_tmux_name() {
    local dir="$TMPDIR/restore-role-legacy"
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--homelab") | .tmux_session) = "TMUX--ms--fm-homelab"' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    local line
    line="$(grep 'conv-bbb-222' "$dir/launch.log" | head -n 1)"
    assert_contains "$line" "--role orchestrator"
    assert_not_contains "$line" "--orch-kind"
    echo "ok: a legacy fm-* row is replayed as an orchestrator of unknown kind"
}

test_restore_unknown_kind_row_never_asks() {
    local dir="$TMPDIR/restore-role-noask" out_file="$TMPDIR/restore-role-noask.out" rc=0
    _restore_role_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {role:"orchestrator"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    run_with_pty_input $'1\n' env PATH="$dir/bin:$PATH" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" \
        CCTRL_RESTORE_CATALOGUE_FILE="$dir/catalogue.json" CCTRL_RESTORE_PROCESS_FILE="$dir/process.json" \
        CCTRL_RESTORE_CODEX_EVIDENCE_FILE="$dir/codex.json" CCTRL_FAKE_MEM_FREE_PCT=80 CCTRL_FAKE_SWAP_MB=0 \
        CCTRL_FAKE_LOAD1=1 CCTRL_FAKE_COMPRESSED_PCT=1 CCTRL_FAKE_SWAPINS=0 CCTRL_RESTORE_GATE_SAMPLE=0 \
        CCTRL_RESTORE_MAX_ACTIVE=10 CCTRL_RESTORE_WAVE_PAUSE=0 CCTRL_NO_HEALTH_CHECK=1 CCTRL_PURPOSE_PROMPT=never TMUX_LOG="$dir/tmux.log" \
        "$ROOT/cctrl" session restore --from "$dir/snapshots/latest.json" --only cctrl --yes > "$out_file" 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "restore of an unknown-kind orchestrator failed ($rc): $(cat "$out_file")"
    assert_not_contains "$(cat "$out_file")" "Which kind of orchestrator"
    local rec
    rec="$(grep -l 'conv-aaa-111\|TMUX--ms--cctrl' "$dir/session-metadata"/*.json 2>/dev/null | head -n 1)"
    [[ -n "$rec" ]] || fail "no record written by the restore: $(ls "$dir/session-metadata")"
    [[ "$(jq -r '.role' "$rec")" == orchestrator && -z "$(jq -r '.orch_kind // empty' "$rec")" ]] \
        || fail "expected orchestrator with an unknown kind: $(cat "$rec")"
    echo "ok: restore never asks about an unknown kind"
}

test_restore_old_snapshot_does_not_erase_recorded_kind() {
    local dir="$TMPDIR/restore-role-old"
    _restore_fixture "$dir"
    # The current registry record already carries role + kind; the snapshot row
    # has none (it predates `set-role`).
    CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_HOST_PREFIX=ms \
        cctrl_source_eval '_session_write_metadata TMUX--ms--cctrl /tmp @cctrl @cctrl @cctrl p "" "cmd" "" claude conv-aaa-111 "" "" "" "" "" "" "" orchestrator repo' \
        || fail "fixture record could not be written"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    assert_contains "$(grep 'conv-aaa-111' "$dir/launch.log" | head -n 1)" "--role orchestrator --orch-kind repo"
    echo "ok: an old snapshot cannot erase the recorded kind"
}

test_restore_never_replays_another_conversations_flags() {
    # An older cctrl put the flags of conv-other, recorded under the same tmux
    # name, into the snapshot row of conv-aaa-111.
    local dir="$TMPDIR/restore-own-flags" line own other rec
    _restore_fixture "$dir"
    other='{"profile":"work","model":"OTHER","mcp_mode":"none","role":"orchestrator","orch_kind":"fleet"}'
    jq --argjson f "$other" '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) = $f' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    mkdir -p "$dir/session-metadata"
    rec="$dir/session-metadata/a-other.json"; own="$dir/session-metadata/b-own.json"
    jq -n --argjson f "$other" '$f + {provider:"claude", provider_task_id:"conv-other", tmux_session:"TMUX--cctrl", name:"TMUX--cctrl", launch_command:"cctrl start --model OTHER"}' > "$rec"
    jq -n '{provider:"claude", provider_task_id:"conv-aaa-111", tmux_session:"TMUX--cctrl", name:"TMUX--cctrl", mcp_mode:"minimal", launch_command:"cctrl start --model MINE"}' > "$own"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    line="$(grep 'conv-aaa-111' "$dir/launch.log" | head -n 1)"
    assert_contains "$line" "--model MINE"
    assert_contains "$line" "--mcp minimal"
    for other in OTHER "--profile work" "--mcp none" fleet; do assert_not_contains "$line" "$other"; done
    # Without a record of its own: default options, and a note that says so.
    rm -f "$own"; : > "$dir/launch.log"
    line="$(_restore_run "$dir" --yes --quiet 2>&1)" || fail "restore failed: $line"
    assert_contains "$line" "with default launch options"
    line="$(grep 'conv-aaa-111' "$dir/launch.log" | head -n 1)"
    [[ -n "$line" ]] || fail "conv-aaa-111 was not restored"
    for other in OTHER "--profile work" "--mcp none" fleet; do assert_not_contains "$line" "$other"; done
    echo "ok: restore replays a conversation's own flags, never another one's"
}

test_restore_current_record_beats_snapshot_row_role() {
    local dir="$TMPDIR/restore-role-rec-wins"
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {role:"worker"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    CCTRL_SESSION_METADATA_DIR="$dir/session-metadata" CCTRL_HOST_ID_FILE="$dir/host-id" CCTRL_HOST_PREFIX=ms \
        cctrl_source_eval '_session_write_metadata TMUX--ms--cctrl /tmp @cctrl @cctrl @cctrl p "" "cmd" "" claude conv-aaa-111 "" "" "" "" "" "" "" orchestrator fleet' \
        || fail "fixture record could not be written"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    assert_contains "$(grep 'conv-aaa-111' "$dir/launch.log" | head -n 1)" "--role orchestrator --orch-kind fleet"
    assert_not_contains "$(grep 'conv-aaa-111' "$dir/launch.log" | head -n 1)" "--role worker"
    echo "ok: the current record beats a snapshot row's role"
}

test_recorded_worker_beats_legacy_name_inference() {
    local dir="$TMPDIR/restore-role-worker"
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--homelab") | .tmux_session) = "TMUX--ms--fm-homelab"
        | (.tasks[] | select(.tmux_session=="TMUX--ms--fm-homelab") | .launch_flags) += {role:"worker"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    local line
    line="$(grep 'conv-bbb-222' "$dir/launch.log" | head -n 1)"
    assert_contains "$line" "--role worker"
    assert_not_contains "$line" "--role orchestrator"
    echo "ok: a recorded worker beats legacy name inference"
}

test_ask_rechecks_tty_at_read_site() {
    # _CCTRL_CAN_ASK=1 was decided in main(), but fd 0 here is a pipe (as it is
    # inside restore's `while read ... < <(jq ...)`): the ask must refuse and
    # must not read the pipe.
    local out rc=0
    out="$(printf '1\n' | cctrl_source_eval '_CCTRL_CAN_ASK=1; ORCH_KIND_RESOLVED=""; _role_ask_kind "reason" "dir" "" || echo "RC=$?"; echo "KIND=$ORCH_KIND_RESOLVED"' 2>&1)" || rc=$?
    assert_contains "$out" "needs-user-decision: orchestrator-kind"
    assert_contains "$out" "RC=78"
    assert_not_contains "$out" "KIND=fleet"
    echo "ok: the ask re-tests the terminal at the read site"
}

test_restore_prints_reason_for_failed_row() {
    local dir="$TMPDIR/restore-role-fail" out rc=0
    _restore_role_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {profile:"no-such-profile"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    out="$(_restore_run_real "$dir" --only cctrl --yes 2>&1 </dev/null)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "a failed row must make restore exit non-zero: $out"
    assert_contains "$out" "TMUX--cctrl: "
    assert_contains "$out" "failed=1"
    echo "ok: restore prints the first stderr line of a failed row"
}

test_realign_flags_carry_role_and_kind() {
    local bin="$TMPDIR/rl-role-bin" sdir="$TMPDIR/rl-role-sessions" relog="$TMPDIR/rl-role-relaunch.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    jq '. + {role:"orchestrator",orch_kind:"repo"}' "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json" > "$TMPDIR/rl-role.tmp" \
        && mv "$TMPDIR/rl-role.tmp" "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json"
    : > "$relog"
    PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        "$ROOT/cctrl" session doctor --fix --yes --json >/dev/null </dev/null
    assert_contains "$(cat "$relog")" "--role orchestrator --orch-kind repo"
    local hint
    hint="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        "$ROOT/cctrl" session doctor --json </dev/null 2>/dev/null)" || true
    assert_contains "$hint" "realign_hint"
    assert_not_contains "$hint" "--role"
    echo "ok: realign carries role and orch_kind (the printed hint carries neither)"
}

test_snapshot_launch_flags_carry_mcp_mode() {
    # plan 106 P3b (B1): the recorded lean mode travels in launch_flags; only the
    # two lean names do, and nothing but the NAME (no server definitions).
    local md="$TMPDIR/mcpflags-md" out secret
    mkdir -p "$md"
    secret="sk-live-$(printf 'abcdef0123456789')"
    jq -n --arg s "$secret" '{tmux_session:"TMUX--lean",mcp_mode:"none",mcp_servers:{x:{env:{TOKEN:$s}}}}' > "$md/TMUX--lean.json"
    jq -n '{tmux_session:"TMUX--inh",mcp_mode:"inherit"}' > "$md/TMUX--inh.json"
    jq -n '{tmux_session:"TMUX--old"}' > "$md/TMUX--old.json"
    jq -n '{tmux_session:"TMUX--bad",mcp_mode:"bogus"}' > "$md/TMUX--bad.json"
    out="$(python3 "$ROOT/lib/snapshot_restore.py" launch-flags --metadata-dir "$md" --name TMUX--lean)"
    [[ "$(jq -r '.mcp_mode' <<< "$out")" == none ]] || fail "lean record: mcp_mode not carried: $out"
    assert_not_contains "$out" "$secret"
    assert_not_contains "$out" "mcp_servers"
    for n in inh old bad; do
        out="$(python3 "$ROOT/lib/snapshot_restore.py" launch-flags --metadata-dir "$md" --name "TMUX--$n")"
        [[ "$(jq 'has("mcp_mode")' <<< "$out")" == false ]] || fail "TMUX--$n must not carry mcp_mode: $out"
    done
    echo "ok: launch_flags carry a lean mcp_mode (name only) and invent none"
}

test_restore_replays_mcp_mode() {
    local dir="$TMPDIR/restore-mcp" line
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {mcp_mode:"none"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    assert_contains "$(grep -- 'conv-aaa-111' "$dir/launch.log" | head -n 1)" "--mcp none"
    # rows without the field (and a hostile value) replay exactly as today
    line="$(grep -- 'conv-bbb-222' "$dir/launch.log" | head -n 1)"
    assert_not_contains "$line" "--mcp"
    echo "ok: restore replays a lean mcp_mode and invents none"
}

test_restore_ignores_bad_mcp_mode() {
    local dir="$TMPDIR/restore-mcp-bad"
    _restore_fixture "$dir"
    jq '(.tasks[] | select(.tmux_session=="TMUX--cctrl") | .launch_flags) += {mcp_mode:"--evil"}' \
        "$dir/snapshots/latest.json" > "$dir/snap.tmp" && mv "$dir/snap.tmp" "$dir/snapshots/latest.json"
    _restore_run "$dir" --yes --quiet >/dev/null 2>&1 || fail "restore failed"
    assert_not_contains "$(cat "$dir/launch.log")" "--mcp"
    echo "ok: restore ignores an invalid mcp_mode value"
}

_realign_mcp_run() {
    # args: mode ("" = record without the field) -> prints the relaunch log
    local mode="$1" bin="$TMPDIR/rl-mcp-bin$1" sdir="$TMPDIR/rl-mcp-sessions$1" relog="$TMPDIR/rl-mcp-relaunch$1.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    if [[ -n "$mode" ]]; then
        jq --arg m "$mode" '. + {tmux_session:"TMUX--ms--portal",mcp_mode:$m}' "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json" > "$TMPDIR/rl-mcp.tmp" \
            && mv "$TMPDIR/rl-mcp.tmp" "$CCTRL_SESSION_METADATA_DIR/TMUX--ms--portal.json"
    fi
    : > "$relog"
    PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_DOCTOR_RELAUNCH_LOG="$relog" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        "$ROOT/cctrl" session doctor --fix --yes --json >/dev/null </dev/null
    cat "$relog"
}

test_realign_flags_carry_mcp_mode() {
    assert_contains "$(_realign_mcp_run minimal)" "--mcp minimal"
    echo "ok: realign carries a lean mcp_mode"
}

test_realign_without_mcp_mode_adds_nothing() {
    local log
    log="$(_realign_mcp_run "")"
    assert_contains "$log" "--resume"
    assert_not_contains "$log" "--mcp"
    echo "ok: realign of a record without mcp_mode is unchanged"
}

test_realign_keeps_recorded_tmux_name() {
    local bin="$TMPDIR/rl-name-bin" sdir="$TMPDIR/rl-name-sessions" log="$TMPDIR/rl-name-tmux.log"
    _doctor_realign_fixture "$bin" "$sdir" "TMUX--ms--unstructured-data-portal-" "idle"
    : > "$log"
    PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        CCTRL_NO_HEALTH_CHECK=1 CCTRL_HOST_PREFIX=ms CCTRL_PURPOSE_PROMPT=never \
        "$ROOT/cctrl" session doctor --fix --yes --json >/dev/null 2>&1 </dev/null || true
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--portal"
    echo "ok: realign relaunches under the recorded tmux name"
}

test_legacy_live_prefixed_session_reads_as_orchestrator_unknown_kind() {
    local out
    out="$(PATH="$TMPDIR:$PATH" cctrl_source_eval 'make() { :; }; _session_role_of TMUX--ms--fm-legacy-x')"
    [[ "$out" == "orchestrator||name" ]] || fail "expected orchestrator, unknown kind, from the name; got: $out"
    out="$(PATH="$TMPDIR:$PATH" cctrl_source_eval '_session_role_of TMUX--ms--plainone')"
    [[ "$out" == "worker||default" ]] || fail "expected a default worker; got: $out"
    echo "ok: a legacy fm-* session reads as an orchestrator of unknown kind"
}

test_recorded_worker_beats_legacy_name_inference_live() {
    local meta="$TMPDIR/role-live-meta"
    mkdir -p "$meta"
    printf '{"target":"/tmp","cwd":"/tmp","role":"worker"}\n' > "$meta/TMUX--ms--fm-homelab.json"
    local out
    out="$(PATH="$TMPDIR:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" cctrl_source_eval '_session_role_of TMUX--ms--fm-homelab')"
    [[ "$out" == "worker||record" ]] || fail "a recorded worker must beat name inference; got: $out"
    echo "ok: a recorded worker beats name inference for a live session"
}

test_session_ls_json_exposes_role_and_kind() {
    local meta="$TMPDIR/role-ls-meta" out
    make_fake_tmux "$TMPDIR/tmux"
    mkdir -p "$meta"
    printf '{"target":"/tmp","cwd":"/tmp","role":"orchestrator","orch_kind":"repo","purpose":"p"}\n' > "$meta/TMUX--ms--ls-role.json"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_SESSION_METADATA_DIR="$meta" TMUX_FAKE_SESSIONS="TMUX--ms--ls-role" "$ROOT/cctrl" session ls --json </dev/null)"
    [[ "$(jq -r '.[0].role + "/" + .[0].orch_kind' <<< "$out")" == orchestrator/repo ]] || fail "session ls --json role/orch_kind: $out"
    echo "ok: session ls --json exposes role and orch_kind"
}

test_dir_launch_no_shortcut_match_unchanged() {
    # Plan 012: a directory with no matching shortcut keeps the repo-dir slug —
    # behavior is unchanged.
    make_fake_tmux "$TMPDIR/tmux"

    local rootcopy="$TMPDIR/cctrl-nomatch-copy"
    local project="$TMPDIR/lonely-project"
    local other="$TMPDIR/some-other-repo"
    local log="$TMPDIR/nomatch.log"
    mkdir -p "$rootcopy/data" "$rootcopy/profiles" "$project" "$other"
    cp "$ROOT/cctrl" "$rootcopy/cctrl"
    chmod +x "$rootcopy/cctrl"
    # A shortcut exists, but points elsewhere.
    printf '{"portal":{"dir":"%s"}}\n' "$other" > "$rootcopy/data/shortcuts.json"
    printf '{"defaultAgent":"codex"}\n' > "$rootcopy/data/config.json"

    : > "$log"
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_HOST_PREFIX=ms CCTRL_EMIT_SESSION=1 \
        "$rootcopy/cctrl" start -d --agent codex --purpose p "$project")"
    assert_contains "$out" "CCTRL_SESSION=TMUX--ms--lonely-project"
    assert_contains "$(cat "$log")" "new-session -d -s TMUX--ms--lonely-project"
    assert_contains "$(cat "$log")" "--name TMUX--ms--lonely-project"

    echo "ok: dir launch with no matching shortcut keeps the repo-dir slug"
}
