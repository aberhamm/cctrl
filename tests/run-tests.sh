#!/usr/bin/env bash
set -euo pipefail

# Health-check tests match a literal "❯" prompt glyph, which never compares
# equal under a non-UTF-8 locale. Pin this so the suite doesn't depend on
# whatever LANG/LC_ALL the caller's shell happens to have (p5 incident
# follow-up: a bare `LANG=`/`LC_ALL=` environment failed here).
export LC_ALL=en_US.UTF-8
export LANG=en_US.UTF-8
# D10a: launches never spawn a real predecessor-retire background job; the
# tests that exercise it set CCTRL_PREDECESSOR_CLOSE=sync explicitly.
export CCTRL_PREDECESSOR_CLOSE=off

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# >>> test runner (plan 105 P3): per-test timing, filter, --list. Keep this
# block self-contained: test_runner_filter_and_list extracts it between the
# markers and runs it against a fixture file.
_RT_LIST=0
_RT_FILTER=0
_RT_WANT=""
_RT_ROWS=""
_RT_FAILED=""
_RT_CURRENT=""
_RT_CURRENT_T0=0
_RT_COUNT=0
_RT_NOW=0
_RT_FMT=""
_RT_SELF=""
_RT_START_MS=0
_RT_REG_COUNT=0
# Milliseconds since the epoch into _RT_NOW. bash 5 has EPOCHREALTIME; bash
# 3.2 does not, so it falls back to whole seconds from date (no perl/python).
_rt_now() {
    if [[ -n "${EPOCHREALTIME:-}" ]]; then
        local _rt_t="${EPOCHREALTIME/[.,]/}"
        _RT_NOW=$(( _rt_t / 1000 ))
    else
        _RT_NOW=$(( $(date +%s) * 1000 ))
    fi
}
_rt_fmt() { # milliseconds -> _RT_FMT "S.mmm"
    printf -v _RT_FMT '%d.%03d' $(( $1 / 1000 )) $(( $1 % 1000 ))
}
_runner_parse() { # "$@" of the harness; sets _RT_LIST/_RT_FILTER/_RT_WANT
    local _rt_a
    for _rt_a in "$@"; do
        case "$_rt_a" in
            --list) _RT_LIST=1 ;;
            -*) echo "usage: run-tests.sh [--list] [test_name ...]  (unknown option: $_rt_a)" >&2; exit 64 ;;
            "") echo "run-tests.sh: empty test name" >&2; exit 64 ;;
            *) _RT_WANT="$_RT_WANT $_rt_a"; _RT_FILTER=1 ;;
        esac
    done
    if [[ -n "${CCTRL_TEST_NAMES:-}" ]]; then
        _RT_WANT="$_RT_WANT $CCTRL_TEST_NAMES"
        _RT_FILTER=1
    fi
    if [[ "$_RT_FILTER" -eq 1 ]]; then
        # Normalise any whitespace (newlines, tabs) to single spaces, and
        # refuse a filter that names nothing: it would "pass" on zero tests.
        set -- $_RT_WANT
        if [[ "$#" -eq 0 ]]; then
            echo "run-tests.sh: test filter is empty" >&2
            exit 64
        fi
        _RT_WANT=" $*"
    fi
    _rt_now
    _RT_START_MS=$_RT_NOW
    if [[ "$_RT_LIST" -eq 1 && "$_RT_FILTER" -eq 1 ]]; then
        echo "run-tests.sh: --list takes no test names" >&2
        exit 64
    fi
    if [[ -n "${CCTRL_TEST_ONLY:-}" && ( "$_RT_FILTER" -eq 1 || "$_RT_LIST" -eq 1 ) ]]; then
        echo "run-tests.sh: CCTRL_TEST_ONLY (a group) cannot be combined with test names or --list" >&2
        exit 64
    fi
    if [[ "$_RT_FILTER" -eq 1 ]]; then
        # The registry is whatever --list prints (run order); ask the same
        # script so the answer can never drift from the call lists.
        local _rt_reg _rt_w _rt_near _rt_bad=0
        _rt_reg="$(CCTRL_TEST_NAMES='' "$BASH" "$_RT_SELF" --list)" \
            || { echo "run-tests.sh: could not read the test registry (--list failed)" >&2; exit 64; }
        _RT_REG_COUNT="$(printf '%s\n' "$_rt_reg" | grep -c .)"
        for _rt_w in $_RT_WANT; do
            if ! grep -Fxq -- "$_rt_w" <<<"$_rt_reg"; then
                _rt_near="$(printf '%s\n' "$_rt_reg" | grep -iF -- "$_rt_w" | head -5 | tr '\n' ' ' || true)"
                echo "run-tests.sh: unknown test name (not in the full-run list): $_rt_w${_rt_near:+  (near: $_rt_near)}" >&2
                _rt_bad=1
            fi
        done
        [[ "$_rt_bad" -eq 0 ]] || exit 64
    fi
}
# One result line per test on stderr (stdout stays exactly what the test body
# prints): `ok: <name> (S.mmms)`, or `FAIL: <name> (rc=N, S.mmms)`.
# The test runs as a plain statement, never in an ||, &&, if or ! context, so
# `set -e` stays live inside it. Default is fail-fast: the first failing test
# exits the harness through its EXIT trap (which calls _rt_fail_report).
# CCTRL_TEST_KEEP_GOING=1 records the failure and continues.
_run_test() { # [--always] <name>
    local _rt_always=0
    if [[ "${1:-}" == "--always" ]]; then _rt_always=1; shift; fi
    local _rt_name="$1" _rt_t0 _rt_rc=0 _rt_ms _rt_status=ok
    if [[ "$_RT_LIST" -eq 1 ]]; then
        printf '%s\n' "$_rt_name"
        return 0
    fi
    if [[ "$_RT_FILTER" -eq 1 && "$_rt_always" -eq 0 ]]; then
        case " $_RT_WANT " in *" $_rt_name "*) ;; *) return 0 ;; esac
    fi
    _rt_now
    _rt_t0=$_RT_NOW
    _RT_CURRENT="$_rt_name"
    _RT_CURRENT_T0=$_rt_t0
    # Each test runs in its own subshell (plan 105 P4): exports, cd, traps and
    # function redefinitions no longer leak into the next test. The subshell
    # is a plain statement, never in an ||, &&, if or ! context, so `set -e`
    # stays live inside the test. Fail-fast is the default: the first failing
    # test exits the harness with the test's own status; the EXIT trap then
    # names it through _rt_fail_report.
    set +e
    ( set -e; "$_rt_name" )
    _rt_rc=$?
    set -e
    if [[ "$_rt_rc" -ne 0 && "${CCTRL_TEST_KEEP_GOING:-0}" != "1" ]]; then
        exit "$_rt_rc"
    fi
    _rt_now
    _rt_ms=$(( _RT_NOW - _rt_t0 ))
    _RT_CURRENT=""
    _RT_COUNT=$(( _RT_COUNT + 1 ))
    _rt_fmt "$_rt_ms"
    if [[ "$_rt_rc" -ne 0 ]]; then
        _rt_status=FAIL
        _RT_FAILED="$_RT_FAILED $_rt_name"
        echo "FAIL: $_rt_name (rc=$_rt_rc, ${_RT_FMT}s)" >&2
    else
        echo "ok: $_rt_name (${_RT_FMT}s)" >&2
    fi
    _RT_ROWS="${_RT_ROWS}${_rt_name}"$'\t'"${_rt_ms}"$'\t'"${_rt_status}"$'\n'
}
# Called from the harness EXIT trap: names the test that was running when the
# harness died (fail-fast), because the test's own `fail` message does not.
_rt_fail_report() { # rc
    if [[ "${1:-0}" -ne 0 && -n "$_RT_CURRENT" ]]; then
        _rt_now
        _rt_fmt $(( _RT_NOW - _RT_CURRENT_T0 ))
        echo "FAIL: $_RT_CURRENT (rc=$1, ${_RT_FMT}s)" >&2
    fi
}
# Slowest-20 table + totals on stderr; full TSV (name, seconds, status) when
# CCTRL_TEST_TIMINGS=<file>. Returns 1 if a keep-going run saw failures.
_runner_report() {
    local _rt_total _rt_name _rt_ms _rt_status
    _rt_now
    _rt_total=$(( _RT_NOW - _RT_START_MS ))
    if [[ -n "${CCTRL_TEST_TIMINGS:-}" ]]; then
        : > "$CCTRL_TEST_TIMINGS"
        while IFS=$'\t' read -r _rt_name _rt_ms _rt_status; do
            [[ -n "$_rt_name" ]] || continue
            _rt_fmt "$_rt_ms"
            printf '%s\t%s\t%s\n' "$_rt_name" "$_RT_FMT" "$_rt_status" >> "$CCTRL_TEST_TIMINGS"
        done <<< "$_RT_ROWS"
    fi
    _rt_fmt "$_rt_total"
    {
        echo "== $_RT_COUNT tests, ${_RT_FMT}s wall; slowest 20 =="
        [[ "$_RT_FILTER" -eq 0 ]] || echo "== FILTERED RUN: $_RT_COUNT of $_RT_REG_COUNT registered tests (not a full run) =="
        while IFS=$'\t' read -r _rt_name _rt_ms _rt_status; do
            [[ -n "$_rt_name" ]] || continue
            _rt_fmt "$_rt_ms"
            printf '%9ss  %s\n' "$_RT_FMT" "$_rt_name"
        done < <(printf '%s' "$_RT_ROWS" | sort -t$'\t' -k2,2nr | head -20)
    } >&2
    if [[ "$_RT_FILTER" -eq 1 && "$_RT_COUNT" -eq 0 ]]; then
        echo "FAIL: the filter selected no tests" >&2
        return 1
    fi
    if [[ -n "$_RT_FAILED" ]]; then
        echo "FAIL: keep-going run, failed tests:$_RT_FAILED" >&2
        return 1
    fi
    return 0
}
# After the last _run_test of the full list: --list stops here; a filtered
# run reports and stops here (Python unittests are not part of a filtered run).
_runner_finish() {
    if [[ "$_RT_LIST" -eq 1 ]]; then exit 0; fi
    if [[ "$_RT_FILTER" -eq 1 ]]; then
        _runner_report || exit 1
        exit 0
    fi
}
# <<< test runner
_RT_SELF="$ROOT/tests/run-tests.sh"
# Every file that defines tests, in load order (this file first). Readers that
# look at the test definitions (discovery, lints, registry checks) go through
# this list or `_rt_cat`. Readers of the runner block or of the tail of this
# file (the entry) keep reading "$ROOT/tests/run-tests.sh" itself.
_RT_FILES=("$_RT_SELF")
# Floor for the number of test_*() definitions over all of _RT_FILES. Adding a
# test needs no edit; deleting tests on purpose means lowering this number.
# It stops an emptied or cut-off test file from passing as a smaller suite.
_RT_MIN_TESTS=907
_runner_parse "$@"
# Build speed: a FULL run (no test names, no CCTRL_TEST_NAMES, no group, not
# --list) takes the host-wide suite lock and, only if it ends green on a clean
# tree, records a pass stamp that install/self-install.sh can reuse. Filtered
# and group runs skip both. See lib/suite-gate.sh for the rules.
_SUITE_FULL=0
_SUITE_TREE0=""
_SUITE_BMM=""
_SUITE_PMM=""
if [[ "$_RT_LIST" -eq 0 && "$_RT_FILTER" -eq 0 && -z "${CCTRL_TEST_ONLY:-}" ]]; then
    # shellcheck source=../lib/suite-gate.sh
    source "$ROOT/lib/suite-gate.sh"
    _SUITE_FULL=1
    # Release trap first, so an exit before the full _suite_exit trap below
    # (installed later) cannot leave a lock behind; _suite_exit replaces it.
    trap 'suite_lock_release' EXIT
    suite_lock_acquire || exit 2
    # Pin the environment the stamp is written under: tests export their own
    # HOME/XDG_STATE_HOME/PATH, which must not redirect or re-key the stamp.
    _SUITE_STATE0="$(suite_gate_dir)"
    _SUITE_PATH0="$PATH"
    _SUITE_TREE0="$(suite_gate_tree "$ROOT" || true)"
    _SUITE_BMM="$(suite_gate_bash_mm "$BASH")"
    _SUITE_PMM="$(suite_gate_py_mm)"
fi
_RT_BANNER_FD=1
[[ "$_RT_LIST" -eq 0 ]] || _RT_BANNER_FD=2
TMPDIR="$(mktemp -d)"
# shellcheck disable=SC2034 # read by the tests/suite pieces
CCTRL_TEST_REAL_HOME="${HOME:?HOME must be set}"
# Never let a bare `tmux` reach the developer's real default server. Run from
# inside a tmux pane (or with TMUX unset), an untargeted tmux command resolves
# to that server's "current" session -- `cctrl restart` once SIGTERMed the
# agent of the session running this suite that way (plan 071 p5 incident).
# Every tmux call below therefore sees a private, initially empty socket dir;
# the guard test test_tmux_default_server_is_private proves it. mktemp under
# /tmp, not $TMPDIR: macOS $TMPDIR is long enough that a -L socket path
# beneath it would overflow sun_path (104 bytes).
#
# Two layers (2026-10-09 incident, label stop-fix-kestrel). tmux prefers $TMUX
# over TMUX_TMPDIR, so the environment alone is not an isolation: one command
# that runs with an inherited or re-exported TMUX reaches that server.
#   1. the tmux on this suite's PATH is a shim (_private_tmux_install) that
#      sends every call to an explicit socket under the private dir (-S), drops
#      a TMUX that points anywhere else, and refuses (exit 97) a socket outside
#      the private dir. It does not depend on the caller's environment.
#   2. TMUX/TMUX_PANE unset and a private TMUX_TMPDIR, as before, for a tmux
#      that is reached without the shim (a reduced fixture PATH on a host with
#      tmux in a system dir).
# `_private_tmux_real_bin` prints the first tmux on PATH that is not such a
# shim (a harness started by a test of another harness must not chain shims:
# the outer one would refuse the inner sandbox).
_private_tmux_real_bin() {
    local _pt_p
    while IFS= read -r _pt_p; do
        case "$_pt_p" in */cctrl-test-tmux.*/bin/tmux) continue ;; esac
        if [[ -x "$_pt_p" ]]; then printf '%s' "$_pt_p"; return 0; fi
    done < <(type -aP tmux 2>/dev/null || true)
    return 0
}
# `_private_tmux_install <sandbox-dir> <real-tmux>` writes <sandbox-dir>/bin/tmux.
# The sandbox, its physical path, the uid and the real binary are baked in, so
# `env -i`, a changed PATH or a re-exported TMUX cannot redirect it.
_private_tmux_install() {
    local _pt_dir="$1" _pt_real="$2" _pt_phys _pt_uid
    [[ -n "$_pt_dir" && -d "$_pt_dir" && -n "$_pt_real" ]] || return 1
    _pt_phys="$(cd "$_pt_dir" && pwd -P)" || return 1
    _pt_uid="$(id -u)" || return 1
    mkdir -p "$_pt_dir/bin" || return 1
    {
        printf '#!%s\n' "$BASH"
        printf '# Generated by tests/run-tests.sh (_private_tmux_install). Do not edit.\n'
        printf 'sandbox=%q\nsandbox_phys=%q\nuid=%q\nreal_tmux=%q\n' "$_pt_dir" "$_pt_phys" "$_pt_uid" "$_pt_real"
        cat <<'SHIM'
# Every call goes to a socket under the sandbox, whatever the caller's
# environment says. Exit 97 = refused; nothing was forwarded to tmux.
refuse() { printf 'cctrl test tmux shim: refused: %s\n' "$*" >&2; exit 97; }
in_sandbox() { # path
    case "$1" in */../*|*/..|*/./*) return 1 ;; esac
    case "$1" in "$sandbox"/?*|"$sandbox_phys"/?*) return 0 ;; esac
    return 1
}
label_sock() { # -L name -> the path tmux itself would build under the sandbox
    case "$1" in ""|*/*|.|..) refuse "bad -L name: $1" ;; esac
    sock="$sockdir/$1"
}
[[ -n "$sandbox" && "$sandbox_phys" == /* && -n "$uid" ]] || refuse "no sandbox baked in"
sockdir="$sandbox_phys/tmux-$uid"
sock=""
globals=()
# tmux's own options come before the command. Only the plain forms are
# accepted: a clustered or unknown form could hide a second -S/-L.
while [[ $# -gt 0 ]]; do
    case "$1" in
        -S) [[ $# -ge 2 ]] || refuse "-S without a path"; sock="$2"; shift 2 ;;
        -S?*) sock="${1#-S}"; shift ;;
        -L) [[ $# -ge 2 ]] || refuse "-L without a name"; label_sock "$2"; shift 2 ;;
        -L?*) label_sock "${1#-L}"; shift ;;
        -c|-f|-T) [[ $# -ge 2 ]] || refuse "$1 without a value"; globals+=("$1" "$2"); shift 2 ;;
        -c?*|-f?*|-T?*) globals+=("$1"); shift ;;
        --) shift; case "${1:-}" in -*) refuse "option after --: $1" ;; esac; break ;;
        -*)
            [[ -n "${1#-}" && "${1#-}" != *[!2CDlNuVv]* ]] \
                || refuse "unsupported option form before the tmux command: $1"
            globals+=("$1"); shift ;;
        *) break ;;
    esac
done
# A pane or a run-shell job of one of the suite's own servers has TMUX set to
# that server: keep it (tmux needs it for "current pane"). Any other TMUX is
# somebody else's server and is dropped.
if [[ -z "$sock" && -n "${TMUX:-}" ]] && in_sandbox "${TMUX%%,*}"; then sock="${TMUX%%,*}"; fi
[[ -n "$sock" ]] || sock="$sockdir/default"
in_sandbox "$sock" || refuse "socket outside the test sandbox: $sock"
if [[ -z "${TMUX:-}" ]] || ! in_sandbox "${TMUX%%,*}"; then unset TMUX TMUX_PANE; fi
export TMUX_TMPDIR="$sandbox_phys"
if [[ ! -d "$sockdir" ]]; then
    { mkdir -p "$sockdir" && chmod 700 "$sockdir"; } || refuse "cannot create $sockdir"
fi
[[ -x "$real_tmux" ]] || { printf 'cctrl test tmux shim: real tmux is gone: %s\n' "$real_tmux" >&2; exit 127; }
exec "$real_tmux" ${globals[@]+"${globals[@]}"} -S "$sock" "$@"
SHIM
    } > "$_pt_dir/bin/tmux" || return 1
    chmod 755 "$_pt_dir/bin/tmux"
}
unset TMUX TMUX_PANE
# This suite runs FROM a cctrl-managed session as often as not (every
# worker session is one) -- that session's own launch already exported its
# profile identity (plan 071 phases 4-6) into this very shell, and a test
# that spawns a bare subprocess (not through a rootcopy or an explicit env
# prefix) would otherwise inherit it verbatim, making e.g.
# test_profile_settings_none_profile_no_file see a stale real
# CCTRL_PROFILE_SETTINGS_FILE instead of the fresh, unset value its fixture
# expects. Individual tests still `export` these deliberately for their own
# fixtures; this only clears what this shell brought in from outside the run.
unset CODEX_THREAD_ID CODEX_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDECODE \
    CCTRL_AGENT CCTRL_PEER CCTRL_TMUX_CONTEXT CCTRL_RESTART_MARKER \
    CCTRL_PROFILE_SETTINGS_FILE CCTRL_SESSION_KIND CCTRL_SESSION_NAME \
    CCTRL_SESSION_TARGET CCTRL_SESSION_PURPOSE CCTRL_SESSION_LAUNCH_ID \
    CCTRL_SESSION_PROFILE CCTRL_SESSION_PROFILE_SOURCE CCTRL_SESSION_AUTH_BACKEND
CCTRL_TEST_TMUX_TMPDIR="$(mktemp -d /tmp/cctrl-test-tmux.XXXXXX)" \
    || { echo "FAIL: could not create a private TMUX_TMPDIR; refusing to run against the real tmux server" >&2; exit 1; }
export TMUX_TMPDIR="$CCTRL_TEST_TMUX_TMPDIR"
# Layer 1 (see above): the shim goes on PATH before anything can call tmux.
# It lives in the private tmux dir, not $TMPDIR, so the EXIT trap can still
# use it after $TMPDIR is gone. No real tmux on this host = no shim, and no
# tmux on PATH at all.
CCTRL_TEST_REAL_TMUX_BIN="$(_private_tmux_real_bin)"
CCTRL_TEST_TMUX_SHIM=""
if [[ -n "$CCTRL_TEST_REAL_TMUX_BIN" ]]; then
    _private_tmux_install "$CCTRL_TEST_TMUX_TMPDIR" "$CCTRL_TEST_REAL_TMUX_BIN" \
        || { echo "FAIL: could not install the private tmux shim; refusing to run against the real tmux server" >&2; rm -rf -- "$CCTRL_TEST_TMUX_TMPDIR"; exit 1; }
    CCTRL_TEST_TMUX_SHIM="$CCTRL_TEST_TMUX_TMPDIR/bin/tmux"
    export PATH="$CCTRL_TEST_TMUX_TMPDIR/bin:$PATH"
fi
# Phase-5 --settings overlay files (write + orphan GC) must never touch the
# real per-user runtime dir: a GC there under a fake tmux would delete live
# sessions' settings files.
export CCTRL_RUNTIME_DIR="$TMPDIR/runtime"
# With TMUX_TMPDIR set above, tmux's socket dir is $TMUX_TMPDIR/tmux-<uid>
# (not $TMPDIR, this suite's own scratch root). Private-socket tests
# (test_session_terminate_records_closed, test_session_close_reaps_pane_processes,
# test_session_stop_exact_identity) clean up into this dir; the guard test
# below (plan 095) checks nothing cctrl-*-$$-* is left there afterward. The
# guard matches on this run's own pid ($$, unaffected by subshells) rather
# than diffing a startup snapshot, so a concurrent suite run or worktree
# doing the same thing at the same time is never blamed on this run.
# shellcheck disable=SC2034 # read by the tests/suite pieces
CCTRL_TEST_TMUX_SOCKET_DIR="${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)"
if [[ "${CCTRL_TEST_ONLY:-}" == "codex-ownership-matrix" ]]; then
    mkdir -p "$TMPDIR/home"
    export HOME="$TMPDIR/home"
fi
export CCTRL_DATA_DIR="$TMPDIR/data"
export CCTRL_SESSION_METADATA_DIR="$TMPDIR/session-metadata"
# The suite must never see the live install. self-install.sh runs this suite
# from $CCTRL_HOME/releases/.tmp-$$ with the real CCTRL_HOME set, and `peer
# mcp` (plan 110 S8) re-points its bridge at $CCTRL_HOME/current/cctrl from
# under releases/, so the gate's MCP cases ran the previous release. Tests
# that need an install set their own CCTRL_HOME. CCTRL_BIN stays unset: the
# doorbell hook and the Codex observer treat a set CCTRL_BIN as "the cctrl to
# run", so a scratch path would break their own-tree fallback.
export CCTRL_HOME="$TMPDIR/cctrl-home"
export CCTRL_HOST_ID_FILE="$CCTRL_DATA_DIR/host-id"
# Plan 111 phase 2: every send seals with a per-host key. HOME is the real one
# for most tests, so pin the key (and XDG_STATE_HOME) under this run's TMPDIR:
# the suite must never create or read the real key.
export XDG_STATE_HOME="$TMPDIR/xdg-state"
export CCTRL_PEER_SEAL_KEY_FILE="$TMPDIR/seal-state/cctrl/peer-seal.key"
# Keep discovery tests isolated from large, live Codex/Claude stores. Individual
# persistence tests override these roots with their own fixtures.
export CODEX_HOME="$TMPDIR/no-codex-home"
export CLAUDE_CONFIG_DIR="$TMPDIR/no-claude-config"
# plan 106: the task ls helper footer reads ps; keep it off unless a test sets fixtures.
export CCTRL_HELPERS_FOOTER=off
# Honest bash leg (plan 103): everything cctrl-shaped must run under the SAME
# bash as this harness. `#!/usr/bin/env bash` shebangs (cctrl, lib/, hooks/) and
# bare `bash -c` otherwise resolve to whatever bash is first on PATH (Homebrew
# 5.x on the Studio), so `/bin/bash tests/run-tests.sh` exercised cctrl under
# bash 5 while only the harness ran under 3.2. The shim lives only in this
# suite's TMPDIR and PATH; nothing outside is touched.
mkdir -p "$TMPDIR/bash-shim"
ln -s "$BASH" "$TMPDIR/bash-shim/bash"
export PATH="$TMPDIR/bash-shim:$PATH"
echo "bash: harness=$BASH_VERSION ($BASH) cctrl-under-test=$(printf '%s\n' 'echo "$BASH_VERSION"' | env bash -s) (via env bash shim)" >&"$_RT_BANNER_FD"  # --list keeps stdout to test names only
# `_test_path [--sbin] <dir>...` prints a PATH for fixture runs: the bash shim
# first (so cctrl runs under THIS harness bash), then the given dirs, then the
# system dirs. Every `PATH=` that builds a restricted PATH must use it
# (test_no_shimless_test_path). The system dirs are assembled from parts so this
# file holds no literal of the bare form the lint searches for.
_test_path() {
    local sys=/usr/bin out dir sbin=0
    if [[ "${1:-}" == "--sbin" ]]; then sbin=1; shift; fi
    out="$TMPDIR/bash-shim"
    for dir in "$@"; do out="$out:$dir"; done
    # A host with tmux in a system dir (not macOS): the private-socket shim
    # goes in front of it, after the fixture dirs, so a reduced PATH cannot
    # reach the real binary without it. No system tmux: nothing is added, and
    # the "tmux is absent" fixtures stay valid.
    if [[ -n "${CCTRL_TEST_TMUX_SHIM:-}" ]] \
        && [[ -x "$sys/tmux" || -x /bin/tmux || -x /usr/sbin/tmux || -x /sbin/tmux ]]; then
        out="$out:${CCTRL_TEST_TMUX_SHIM%/tmux}"
    fi
    out="$out:$sys:/bin"
    if [[ "$sbin" -eq 1 ]]; then out="$out:/usr/sbin:/sbin"; fi
    printf '%s' "$out"
}
# Name the aborting test on any non-zero exit. A bare statement such as
# `cmd >/dev/null 2>&1` that fails under `set -e` otherwise kills the suite
# with no FAIL line at all -- that hid a real bash-5 regression for two
# install-gate runs (the output looked like a flake). `fail` still prints
# its own FAIL line first; this adds where the suite stopped.
_suite_exit() {
    local rc=$? cmd="$BASH_COMMAND"
    if [[ "$rc" -ne 0 ]]; then
        local frames="${FUNCNAME[*]:1}" lines="${BASH_LINENO[*]}"
        echo "FAIL: test suite aborted (exit $rc) in [${frames:-main}] (call lines: $lines) at: $cmd" >&2
        _rt_fail_report "$rc"
    fi
    if [[ -n "$TMPDIR" && -d "$TMPDIR" ]]; then
        # Detached launches leave background conversation-id pollers that can
        # still write into $TMPDIR during cleanup ("Directory not empty").
        # $TMPDIR is this run's own mktemp dir, so matching it on a command
        # line only ever hits this run's processes; then retry the rm.
        local _try
        pkill -f -- "$TMPDIR/" 2>/dev/null || true
        for _try in 1 2 3 4 5; do
            rm -rf -- "$TMPDIR" 2>/dev/null && break
            sleep 1
            pkill -f -- "$TMPDIR/" 2>/dev/null || true
        done
        [[ ! -d "$TMPDIR" ]] || rm -rf -- "$TMPDIR"
    fi
    if [[ "${CCTRL_TEST_TMUX_TMPDIR:-}" == /tmp/cctrl-test-tmux.* && -d "$CCTRL_TEST_TMUX_TMPDIR" ]]; then
        # Every server under the private dir is ours (default or a test's
        # -L socket); -S pins each one so nothing else is ever addressed, and
        # the shim (called by path: PATH may have changed by now) refuses a
        # socket outside the private dir.
        local _sock
        if [[ -n "${CCTRL_TEST_TMUX_SHIM:-}" && -x "$CCTRL_TEST_TMUX_SHIM" ]]; then
            for _sock in "$CCTRL_TEST_TMUX_TMPDIR"/tmux-*/*; do
                # Never through a symlink ([[ -S ]] follows one): a link
                # planted in the private dir could name a socket outside it.
                if [[ -S "$_sock" && ! -L "$_sock" && ! -L "${_sock%/*}" ]]; then
                    "$CCTRL_TEST_TMUX_SHIM" -S "$_sock" kill-server 2>/dev/null || true
                fi
            done
        fi
        rm -rf -- "$CCTRL_TEST_TMUX_TMPDIR"
    fi
    if [[ "$_SUITE_FULL" -eq 1 ]]; then suite_lock_release; fi
    return "$rc"
}
trap _suite_exit EXIT

cat > "$TMPDIR/hostname" <<'SH'
#!/usr/bin/env bash
host="${CCTRL_TEST_HOSTNAME:-test-host.local}"
if [[ "${1:-}" == "-s" ]]; then
    printf '%s
' "${host%%.*}"
else
    printf '%s
' "$host"
fi
SH
chmod +x "$TMPDIR/hostname"

# Tests may be run from inside a cctrl tmux session; don't let its context
# leak in (CCTRL_TMUX_CONTEXT flips `cctrl start` into foreground mode).
unset CCTRL_TMUX_CONTEXT TMUX TMUX_PANE CCTRL_AGENT CCTRL_HOST_PREFIX CCTRL_PEER CCTRL_DEVICE_TAG CCTRL_TEST_HOSTNAME CCTRL_ATTACH_AFTER_START
unset CCTRL_USER_CONFIG CCTRL_CONFIG_LOCAL
# mdec-1110: a host-level primary tmux server must not route the suite.
unset CCTRL_TMUX_SERVER CCTRL_TMUX_EXTRA_SERVERS _CCTRL_TMUX_PRIMARY _CCTRL_TMUX_EXTRA
unset CCTRL_TMUX_PLACEHOLDER_SESSIONS CCTRL_TMUX_PRIMARY_START_HINT CCTRL_TMUX_ROUTE_CACHE_SECONDS
unset CCTRL_SESSION_KIND CCTRL_SESSION_NAME CCTRL_SESSION_TARGET CCTRL_SESSION_PURPOSE
# Plan 100: an agent running the suite sets these; any of them would force
# the non-interactive answer in the tty-ask tests or change an ask's outcome.
unset CLAUDECODE CCTRL_NO_INPUT CCTRL_ASK_TIMEOUT CCTRL_ALLOW_SECOND_FLEET_MANAGER
# Sandbox XDG_CONFIG_HOME globally so a test's default profile/config lookup
# (no CCTRL_PROFILES_DIR override) never falls through to the real
# ~/.config/cctrl, which could hold real secrets and would shadow fixture
# profile names (work, personal, home, team). CCTRL_PROFILES_DIR is unset so
# individual fallback/clash tests control it explicitly.
unset CCTRL_PROFILES_DIR
export XDG_CONFIG_HOME="$TMPDIR/xdg"
# Skip post-spawn health check by default in tests — it would sleep through
# poll loops with the fake tmux. Individual health check tests override this.
export CCTRL_NO_HEALTH_CHECK=1
export CCTRL_TITLE_MODE=heuristic
export CCTRL_USER_CONFIG="$TMPDIR/no-user-config.json"
export CCTRL_CONFIG_LOCAL="$TMPDIR/no-local-config.json"

# >>> test pieces
# Test definitions live in tests/suite/. The list is explicit and ordered
# (a glob would drop a missing file silently); a missing file stops the run.
_RT_PIECES=(
    00-harness.sh
    05-launch-mcp.sh
    10-profiles.sh
    15-launch-roles.sh
    20-doctor-list.sh
    25-mailbox.sh
    30-peer-attest.sh
    35-peer-attest-log.sh
    40-peer-deliver.sh
    45-doorbell-hooks.sh
    50-session-life.sh
    55-restore-death.sh
    60-restore.sh
    65-restore-boot.sh
    70-fleet-push.sh
    75-tasks.sh
    80-roles-health.sh
    85-codex.sh
    90-servers-paths.sh
    95-install-gate.sh
)
_rt_p=""
for _rt_p in "${_RT_PIECES[@]}"; do
    if [[ ! -f "$ROOT/tests/suite/$_rt_p" ]]; then
        echo "run-tests.sh: missing test file tests/suite/$_rt_p" >&2
        exit 1
    fi
    # bash 3.2 ends the shell with status 0 on an unreadable or unparsable
    # sourced file, so check both first and stop with 1.
    if [[ ! -r "$ROOT/tests/suite/$_rt_p" ]] || ! "$BASH" -n "$ROOT/tests/suite/$_rt_p"; then
        echo "run-tests.sh: unreadable or unparsable test file tests/suite/$_rt_p" >&2
        exit 1
    fi
    _RT_FILES+=("$ROOT/tests/suite/$_rt_p")
    # shellcheck source=/dev/null
    source "$ROOT/tests/suite/$_rt_p"
done
# <<< test pieces

# Groups as data (plan 105 P4): `_group_tests <group>` prints the tests a
# CCTRL_TEST_ONLY group runs, in order. codex-ownership-matrix has its own
# block below (live-store manifest around the run); provider-neutral and
# codex-adapter add a python unittest step next to their tests.
_group_tests() {
    case "$1" in
        d10b) printf '%s\n' test_d10b_failed_new_session_keeps_canonical_record test_d10b_resume_reuses_free_recorded_name test_d10b_prefix_trap_uses_exact_probes test_d10b_held_by_self_refuses_65 test_d10b_held_by_another_takes_suffix test_d10b_real_flow_second_resume_while_live_refuses_65 test_d10b_real_flow_live_in_second_name_refuses_65 test_d10b_foreign_holder_of_recorded_name_is_not_taken_for_x test_d10b_anchor_only_match_refuses_65 test_d10b_failed_first_resume_leaves_no_new_record test_d10b_no_launch_evidence_falls_back_to_index_match test_d10b_failed_resume_removes_new_index_entry test_d10b_held_proof_start_time_is_bounded test_d10b_different_cwd_uses_derived_name test_d10b_repo_orchestrator_family_check test_d10b_fleet_record_is_unchanged test_d10b_keep_name_off_switch test_d10b_inline_resume_forms_keep_the_name test_d10b_missing_host_id_is_silent_and_writes_nothing test_d10b_foreign_device_and_placeholder_names_declined test_d10b_bare_resume_prints_hint_only ;;
        role-skills) printf '%s\n' test_role_skills_ask_rule ;;
        bash-leg) printf '%s\n' test_bash_leg_is_honest test_no_shimless_test_path test_profile_settings_gc_portable_membership ;;
        session-prune) printf '%s\n' test_session_prune_never_prompted_claude test_session_prune_fresh_active_not_candidate test_session_prune_codex_no_claude_transcript_bug_guard test_session_prune_codex_never_prompted test_session_prune_dry_run_closes_nothing test_session_prune_claude_long_transcript_user_turn_not_flagged test_session_prune_yes_caps_large_batch ;;
        codex-adapter) printf '%s\n' test_codex_app_server_adapter ;;
        provider-neutral) printf '%s\n' test_session_list_codex_default_model test_session_list_agent_not_mislabelled_by_prompt test_session_list_agent_prefers_recorded_metadata test_session_list_malformed_metadata_uses_unknown_defaults ;;
        task-inventory) printf '%s\n' test_task_inventory_provider_neutral_readonly ;;
        codex-reconcile) printf '%s\n' test_codex_reconcile_ownership_evidence ;;
        codex-lifecycle) printf '%s\n' test_codex_lifecycle_fixture_contract test_codex_lifecycle_ingestion ;;
        app-owned-launch) printf '%s\n' test_app_owned_launch ;;
        codex-handoff) printf '%s\n' test_codex_handoff_state_machine ;;
        codex-launch-to-app) printf '%s\n' test_codex_launch_to_app_workflow ;;
        codex-ownership-matrix) ;;
        session-attest) printf '%s\n' test_session_attest_live_tmux_process_matches test_session_attest_direct_metadata test_session_attest_stale_tmux_session_missing test_session_attest_malformed_metadata_fails_human_mode test_session_runtime_mcp_attests_fixed_session ;;
        session-stop-exact) printf '%s\n' test_session_stop_exact_identity test_session_terminate_records_closed test_session_close_reaps_pane_processes test_tmux_sockets_left_behind test_session_mark_closed_provisional_launch_record test_session_task_records_for_name_launch_liveness_gate test_task_record_close_provisional_honors_digest_guard test_session_record_terminated_closes_fresh_anchored_provisional ;;
        task-records) printf '%s\n' test_task_record_host_id_is_stable_exclusive_and_private test_task_record_schema_v2_and_provisional_promotion test_task_record_legacy_validation_and_lazy_promotion test_task_record_merge_conflict_preserves_evidence test_task_record_relaunch_moves_terminal_anchors test_task_record_relaunch_reclaims_and_reopens test_task_resolve_conflicts_digest_guarded test_task_record_identity_independent_close_continues test_task_registry_atomic_concurrent_updates test_task_registry_replay_order_and_guards test_task_registry_lock_stale_timeout_and_release_token test_task_registry_structural_boundary ;;
        task-record-compat) printf '%s\n' test_codex_rename_updates_app_title test_codex_rename_prefers_prompt_match_over_stale_id test_session_app_ls_codex_records test_codex_close_archives_and_resolves_rollout_identity test_session_release_to_app_quarantines_stale_codex_lock test_update_metadata_field_preserves_keys test_backfill_ids_fills_resume_flag test_backfill_ids_idempotent test_session_list_refresh_writes_on_change test_session_list_refresh_skips_when_unchanged ;;
        task-record-launch) printf '%s\n' test_detached_arg_parsing test_start_peer_env_and_metadata test_live_aware_index_picker test_launch_resume_captures_conversation_id test_resume_no_uuid_no_conversation_id test_session_write_metadata_includes_new_fields ;;
        task-record-launch-basic) printf '%s\n' test_detached_arg_parsing ;;
        task-record-launch-peer) printf '%s\n' test_start_peer_env_and_metadata test_live_aware_index_picker ;;
        task-record-launch-peer-only) printf '%s\n' test_start_peer_env_and_metadata ;;
        task-record-launch-index) printf '%s\n' test_live_aware_index_picker ;;
        task-record-launch-resume) printf '%s\n' test_launch_resume_captures_conversation_id test_resume_no_uuid_no_conversation_id test_session_write_metadata_includes_new_fields ;;
        task-record-list) printf '%s\n' test_session_list_codex_default_model test_session_list_agent_not_mislabelled_by_prompt test_session_list_agent_prefers_recorded_metadata test_session_list_malformed_metadata_uses_unknown_defaults test_session_list_refresh_writes_on_change test_session_list_refresh_skips_when_unchanged ;;
        fleet-v2) printf '%s\n' test_fleet_merges_multiple_hosts test_fleet_sorts_by_recency_across_hosts test_fleet_offline_host_non_fatal test_fleet_version_skew_missing_fields test_fleet_v2_provider_neutral_federation ;;
        health-check) printf '%s\n' test_health_check_patterns_syntax test_health_check_pattern_matching test_health_check_transition_guard test_health_check_needs_human_path test_health_check_timeout_path test_health_check_ready_requires_visible_prompt test_health_check_startup_selectors_need_human test_health_check_detects_startup_exit test_session_pane_has_dialog_refactored ;;
        pane-draft) printf '%s\n' test_session_pane_has_draft_glyph_fixtures test_session_rich_state_detects_glyph_draft test_session_autoheal_skips_glyph_draft test_pane_draft_plan086_followups test_pane_draft_plan086_hotfix_titled_divider test_strip_sgr_shared_regex ;;
        snapshot-restore-legacy) printf '%s\n' test_snapshot_header_and_session_shape test_snapshot_initial_prompt_absent test_snapshot_empty_fleet_guard_preserves test_snapshot_allow_empty_overrides test_snapshot_history_and_latest_agree test_snapshot_retention_pruning test_snapshot_no_tmux_mutation test_snapshot_tmux_absent_preserves test_snapshot_first_run_empty_writes test_snapshot_managed_matches_session_ls test_snapshot_launch_flags_round_trip test_snapshot_conversation_id_from_session_id test_restore_only_filter test_restore_cap_on_total test_restore_null_conversation_id_skipped test_restore_dry_run_spawns_nothing test_restore_gate_stops_below_threshold test_restore_gate_matches_start_rule test_restore_gate_rechecks_between_waves test_res_pressure_reason_rule test_restore_limit_caps_spawns test_restore_no_tty_no_yes_refused test_restore_unknown_schema_refused test_restore_stale_snapshot_refused test_restore_host_mismatch_refused test_restore_cap_fails_closed test_restore_wave_pacing test_restore_already_live_skipped test_restore_launch_config_replay test_restore_already_live_record_join test_restore_exit_codes test_restore_host_prefix_does_not_break_host_check test_restore_different_host_id_refused_with_clear_message test_restore_legacy_snapshot_without_host_id_compares_real_hostname test_restore_without_terminal_or_yes_says_why_exit_78 test_start_resume_without_terminal_inside_session_goes_detached test_shortcut_resume_without_terminal_inside_session_goes_detached ;;
        role-phase1) printf '%s\n' test_role_flags_before_dir_target_with_detach test_role_flags_before_at_target_without_detach test_role_flags_never_reach_child_command test_role_flags_with_foreground_exit_64 test_role_flags_with_app_owned_and_launch_to_app_exit_64 test_remote_role_value_not_taken_as_purpose test_role_flag_recorded_in_metadata_and_tmux_option test_role_and_orch_kind_invalid_values_exit_64 test_orch_kind_flag_implies_orchestrator_role test_role_worker_with_orch_kind_exits_64 test_shortcut_role_and_kind_resolve_on_at_launch test_shortcut_orch_kind_without_role_is_orchestrator test_shortcut_invalid_role_exits_64_naming_key test_orch_kind_flag_overrides_shortcut_kind test_dir_launch_never_inherits_shortcut_role test_dir_launch_with_orch_key_and_plain_key_uses_plain_key test_dir_launch_with_only_orch_key_uses_basename test_dir_launch_matches_stored_dir_with_trailing_slash test_dir_launch_skips_role_shortcut_without_legacy_prefix test_legacy_prefixed_key_with_worker_role_is_adopted test_no_env_var_supplies_role_or_kind test_shortcut_add_preserves_role_fields test_shortcut_add_role_flags_set_and_clear test_ask_a1_role_orchestrator_without_kind_exits_78 test_ask_a2_shortcut_role_without_kind_exits_78 test_ask_a3_legacy_fm_and_orch_keys_without_role_exit_78 test_ask_a4_set_role_orchestrator_without_kind_exits_78 test_ask_a5_shortcut_add_orchestrator_without_kind_exits_78 test_non_interactive_never_reads_stdin test_no_input_flag_and_env_force_78_on_pty test_agent_env_markers_force_78_on_pty test_ask_tty_accepts_fleet test_ask_tty_accepts_repo test_ask_tty_prompts_when_stdout_is_captured test_ask_tty_three_invalid_answers_exit_78 test_ask_tty_read_timeout_exits_78 test_ask_tty_abort_exits_78_nothing_launched test_remote_preflight_forwards_resolved_role_and_kind test_remote_ambiguous_prompts_locally_and_forwards_kind test_remote_ambiguous_non_interactive_returns_78_with_message test_remote_sets_no_input_on_remote_side test_remote_old_cctrl_with_role_flags_exits_69 test_remote_dir_launch_without_role_flags_skips_preflight test_remote_preflight_exit_0_without_role_line_launches_unchanged test_remote_preflight_66_falls_through_to_launch test_remote_foreground_skips_preflight_and_role_flags test_remote_preflight_other_exit_code_is_relayed test_set_role_updates_live_session_and_keeps_label test_set_role_on_provisional_record test_set_role_clear_removes_fields test_relaunch_with_new_role_replaces_recorded_role test_roleless_relaunch_keeps_recorded_role_and_kind test_snapshot_launch_flags_carry_role_and_kind test_restore_replays_role_and_kind test_restore_legacy_row_infers_orchestrator_from_tmux_name test_restore_unknown_kind_row_never_asks test_restore_old_snapshot_does_not_erase_recorded_kind test_restore_current_record_beats_snapshot_row_role test_recorded_worker_beats_legacy_name_inference test_ask_rechecks_tty_at_read_site test_restore_prints_reason_for_failed_row test_realign_flags_carry_role_and_kind test_realign_keeps_recorded_tmux_name test_legacy_live_prefixed_session_reads_as_orchestrator_unknown_kind test_recorded_worker_beats_legacy_name_inference_live test_session_ls_json_exposes_role_and_kind ;;
        role-phase3) printf '%s\n' test_reconcile_names_legacy_record_without_known_names_is_not_pulled test_reconcile_names_writes_baseline_once test_reconcile_names_does_not_pull_launch_name_restamp test_reconcile_names_cctrl_label_stays_after_cctrl_rename test_reconcile_names_pulls_in_claude_rename_for_worker_and_orchestrator test_reconcile_names_cctrl_rename_after_pull_stays test_reconcile_names_no_pull_when_baseline_cannot_be_written test_restore_keeps_known_names_and_pulls_nothing test_reconcile_names_full_set_pulls_nothing test_restore_of_record_without_known_names_gets_baseline_not_seed test_reconcile_names_restamp_after_cctrl_rename_on_legacy_record_not_pulled test_reconcile_names_older_restamped_title_is_never_pulled test_reconcile_names_in_claude_rename_then_cctrl_rename_stays test_reconcile_names_new_in_claude_rename_after_cctrl_rename_is_pulled test_reconcile_names_strips_old_tmux_suffix_after_restore test_reconcile_names_normalises_suffix_on_store_and_compare test_reconcile_names_dry_run_writes_nothing test_reconcile_names_dry_run_reports_would_be_corrections test_reconcile_names_help_and_unknown_flag_write_nothing test_rename_self_resolves_current_session test_rename_self_outside_session_exits_64 test_auto_label_for_handoff_prompt_uses_slug ;;
        role-phase2) printf '%s\n' test_fleet_orchestrator_name_and_star_label test_repo_orchestrator_name_and_star_label test_repo_name_uses_dir_worker_alias_then_stripped_key_then_basename test_at_legacy_orch_shortcut_launch_gets_orch_name test_unknown_kind_orchestrator_keeps_worker_name test_orchestrator_ignores_prompt_derived_label test_orchestrator_explicit_label_gets_glyph_once test_rename_adds_glyph_for_known_kind_only test_replay_keeps_label_verbatim test_set_role_relabel_writes_canonical_label test_codex_title_skips_repo_prefix_for_star_label test_remote_orchestrator_launch_injects_no_default_purpose test_second_fleet_manager_same_runtime_refused_65 test_fleet_launch_never_gets_index_suffix test_old_named_fleet_manager_with_role_blocks_new_one test_fleet_manager_other_runtime_allowed test_repo_and_unknown_kind_sessions_never_trip_guard test_guard_runs_only_after_kind_known test_concurrent_fleet_launch_refused_by_lock test_stale_fleet_lock_is_reclaimed test_fleet_lock_older_than_limit_is_reclaimed_even_with_live_pid test_fleet_lock_without_pid_file_is_held_only_briefly test_fleet_lock_max_age_is_read_in_base_10_and_never_evaluated test_override_env_is_unset_before_tmux_new_session test_allow_second_fleet_manager_env_override test_succeeds_allows_one_handover_and_relabels_predecessor test_succeeds_wrong_session_or_two_live_refused test_dead_fleet_manager_record_does_not_block test_set_role_fleet_goes_through_guard test_restore_bypasses_guard_and_reports_predecessor test_session_ls_warns_on_two_fleet_managers_and_unknown_kind test_succeeds_refused_64_unless_fleet_kind test_failed_health_check_leaves_predecessor_label test_empty_runtime_fleet_manager_counts_as_claude test_set_role_fleet_takes_launch_lock test_set_role_relabel_repo_falls_back_to_pane_path test_fleet_lock_registry_dir_failure_has_own_message test_refusal_wording_per_caller test_restore_keeps_recorded_name_for_tagged_fleet_row test_restore_keeps_recorded_name_for_tagged_repo_row_with_index test_restore_beside_live_session_of_same_name_gets_next_index test_restore_keeps_phase2_style_names test_realign_of_tagged_orchestrator_keeps_recorded_name test_fresh_orchestrator_launch_still_gets_role_name ;;
        release-prune) printf '%s\n' test_release_prune ;;
        helper-census) printf '%s\n' test_helper_census test_helper_census_never_kills_structural test_task_ls_helper_footer ;;
        snapshot-ownership) printf '%s\n' test_snapshot_ownership_policy test_snapshot_restore_default_honors_data_dir test_snapshot_tmux_row_selection test_snapshot_size_controls test_snapshot_reboot_keeps_live_latest test_restore_no_force_structural test_restore_no_pane_inference_structural test_snapshot_excludes_stale_provisional_restore_candidates ;;
        *) return 1 ;;
    esac
}

# --- Registry and run (plan 105 P4) -------------------------------------
# A test is any `test_*()` definition in a file of _RT_FILES (awk, source order; not
# `declare -F`, which sorts alphabetically on bash 3.2). Three small explicit
# lists, each entry registered with a reason:
#   RUN_FIRST  runs before everything else, also in a focused group
#   SKIP       defined but never run
#   RUN_LAST   runs after every discovered test
_RT_RUN_FIRST=""
_RT_SKIP=""
_RT_RUN_LAST=""
_rt_register() { # RUN_FIRST|SKIP|RUN_LAST <test_name> '<reason>'  (test_every_defined_test_is_registered checks the reason is there)
    case "$1" in
        RUN_FIRST) _RT_RUN_FIRST="$_RT_RUN_FIRST $2" ;;
        SKIP) _RT_SKIP="$_RT_SKIP $2" ;;
        RUN_LAST) _RT_RUN_LAST="$_RT_RUN_LAST $2" ;;
        *) echo "run-tests.sh: bad registry kind: $1" >&2; exit 64 ;;
    esac
}
_rt_register RUN_FIRST test_private_tmux_shim_contract 'before the guard below: checks the shim against a stub, so a shim bug fails the run before any real tmux is called through it (2026-10-09 incident)'
_rt_register RUN_FIRST test_tmux_default_server_is_private 'before any test, focused group or not: proves a bare tmux hits the private server (plan 071 p5 incident)'
_rt_register SKIP test_task_inventory_provider_neutral_readonly 'fails at HEAD d0f93f0 too (its fake tmux list-sessions output is rejected as invalid-session-identity); it was only ever run through the task-inventory and codex-ownership-matrix groups. Plan 105 P4c: fixing the stale fixture is a follow-up'
_rt_register RUN_LAST test_tmux_sockets_left_behind 'backstop: fails if any earlier test left a socket in the private dir, so it must run after all of them'
_rt_cat() { # every test source file, in load order, as one stream
    cat "${_RT_FILES[@]}"
}
_rt_discover() { # discovered test names in source order, minus the three lists
    awk -v special="$_RT_RUN_FIRST $_RT_SKIP $_RT_RUN_LAST" '
        BEGIN { n = split(special, a, " "); for (i = 1; i <= n; i++) sp[a[i]] = 1 }
        /^test_[A-Za-z0-9_]+\(\)/ { name = $0; sub(/\(\).*/, "", name); if (!(name in sp)) print name }
    ' "${_RT_FILES[@]}"
}

_rt_n=""
for _rt_n in $_RT_RUN_FIRST; do _run_test --always "$_rt_n"; done

if [[ -n "${CCTRL_TEST_ONLY:-}" ]]; then
    _group_tests "$CCTRL_TEST_ONLY" >/dev/null || fail "unknown focused test group: $CCTRL_TEST_ONLY"
    case "$CCTRL_TEST_ONLY" in
        provider-neutral)
            python3 -m unittest discover -s "$ROOT/tests" -p 'test_*.py'
            ;;
        codex-ownership-matrix)
            ownership_live_before="$(ownership_live_store_manifest)"
            _run_test test_codex_ownership_matrix_contract
            _run_test test_codex_lifecycle_fixture_contract
            run_codex_ownership_matrix_paths
            _run_test test_fleet_v2_provider_neutral_federation
            _run_test test_snapshot_ownership_policy
            ownership_live_after="$(ownership_live_store_manifest)"
            assert_live_store_unchanged "$ownership_live_before" "$ownership_live_after" \
                "three-path ownership matrix changed the real cctrl live store"
            echo "ok: three ownership paths are isolated, single-writer, exact-id, federated, and restore-safe"
            ;;
    esac
    for _rt_n in $(_group_tests "$CCTRL_TEST_ONLY"); do _run_test "$_rt_n"; done
    if [[ "$CCTRL_TEST_ONLY" == "codex-adapter" ]]; then
        python3 -m unittest discover -s "$ROOT/tests" -p "test_codex_websocket*.py"
    else
        echo "ok"
    fi
    _runner_report || exit 1
    exit 0
fi

for _rt_n in $(_rt_discover) $_RT_RUN_LAST; do _run_test "$_rt_n"; done
_runner_finish

echo "ok"

if [[ -z "${CCTRL_TEST_ONLY:-}" ]]; then
    python3 -m unittest discover -s "$ROOT/tests" -p 'test_*.py'
fi

_runner_report || exit 1

# Every gate above passed (shell tests, python tests, report). Record the pass
# stamp for the install gate; never fatal.
if [[ "$_SUITE_FULL" -eq 1 ]]; then
    CCTRL_SUITE_STATE_DIR="$_SUITE_STATE0" PATH="$_SUITE_PATH0" \
        suite_record_pass "$ROOT" "$_SUITE_FULL" "$_SUITE_TREE0" "$_SUITE_BMM" "$_SUITE_PMM" || true
fi
