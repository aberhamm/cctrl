# shellcheck shell=bash
fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# Killing a tmux server does not reliably unlink its own socket file (confirmed
# on the macOS tmux this suite runs against: the file survives the kill and
# only a matching pid's exit races it) -- private-socket test cleanup traps
# must rm -f the path themselves. Plan 095.
_test_tmux_socket_rm() { # socket-name
    rm -f -- "$CCTRL_TEST_TMUX_SOCKET_DIR/$1" 2>/dev/null || true
}

test_tmux_sockets_left_behind() {
    # Backstop for the cleanup traps above: fails if any socket this run
    # created (name contains this script's own $$, unaffected by subshells)
    # still exists in the tmux socket dir. Matching on our own pid rather
    # than diffing a startup snapshot means a concurrent suite run or
    # worktree doing the same private-socket tests at the same time is never
    # blamed on this run. Must run after every test that opens a private
    # cctrl-* socket (session-stop-exact group and the main run).
    local leftover=() f
    shopt -s nullglob
    for f in "$CCTRL_TEST_TMUX_SOCKET_DIR"/cctrl-*-"$$"-*; do
        leftover+=("$(basename "$f")")
    done
    shopt -u nullglob
    [[ "${#leftover[@]}" -eq 0 ]] \
        || fail "test suite left tmux sockets behind in $CCTRL_TEST_TMUX_SOCKET_DIR: ${leftover[*]}"
    echo "ok: no leftover cctrl-* tmux sockets"
}

test_tmux_default_server_is_private() {
    # Plan 071 p5 incident guard: a bare `tmux` anywhere in the suite (a
    # test, or cctrl/wrapper code under test) must land on this run's own
    # private server, never the developer's real default one -- an
    # untargeted command there acts on whichever real session is "current".
    [[ -z "${TMUX:-}" && -z "${TMUX_PANE:-}" ]] || fail "TMUX/TMUX_PANE leaked into the suite"
    [[ "${TMUX_TMPDIR:-}" == "$CCTRL_TEST_TMUX_TMPDIR" && "$TMUX_TMPDIR" == /tmp/cctrl-test-tmux.* ]] \
        || fail "TMUX_TMPDIR is not the suite's private dir: ${TMUX_TMPDIR:-<unset>}"
    [[ "$CCTRL_TEST_TMUX_SOCKET_DIR" == "$TMUX_TMPDIR/"* ]] \
        || fail "private-socket tests would use a shared socket dir: $CCTRL_TEST_TMUX_SOCKET_DIR"
    [[ "${CCTRL_RUNTIME_DIR:-}" == "$TMPDIR/"* ]] || fail "CCTRL_RUNTIME_DIR is not sandboxed"

    # The tmux on PATH is the private-socket shim (stop-fix-kestrel), so the
    # real binary is only ever reached with an explicit socket under the
    # private dir. No real tmux on this host: no shim and nothing to check.
    local real_tmux sock sock_foreign private
    real_tmux="$(command -v tmux || true)"
    if [[ -n "$CCTRL_TEST_TMUX_SHIM" ]]; then
        [[ "$real_tmux" == "$CCTRL_TEST_TMUX_SHIM" ]] \
            || fail "tmux on the suite PATH is not the private-socket shim: ${real_tmux:-<none>}"
        "$real_tmux" -f /dev/null new-session -d -s cctrl-guard 'sleep 60' \
            || fail "could not start a session on the private default server"
        sock="$("$real_tmux" display-message -p -t '=cctrl-guard:' '#{socket_path}' 2>/dev/null || true)"
        # A caller that re-exports somebody else's TMUX (a fleet pane's) must
        # still land on the private server. The path does not exist, so even a
        # broken shim could not reach a real server with it.
        sock_foreign="$(TMUX="/nonexistent/cctrl-foreign-tmux/default,1,0" TMUX_PANE=%0 \
            "$real_tmux" display-message -p -t '=cctrl-guard:' '#{socket_path}' 2>/dev/null || true)"
        "$real_tmux" kill-session -t '=cctrl-guard' 2>/dev/null || true
        private="$(cd "$TMUX_TMPDIR" && pwd -P)"
        [[ "$sock" == "$private/"* || "$sock" == "$TMUX_TMPDIR/"* ]] \
            || fail "bare tmux resolved outside the private dir: ${sock:-<none>}"
        [[ "$sock_foreign" == "$sock" ]] \
            || fail "a re-exported foreign TMUX moved tmux off the private server: ${sock_foreign:-<none>}"
    else
        # No shim was installed. That is only right when this PATH holds no
        # tmux at all, or only the shim of an outer harness (which sandboxes
        # on its own). Any other tmux here would be the real one, unguarded.
        case "$real_tmux" in
            ""|*/cctrl-test-tmux.*/bin/tmux) ;;
            *) fail "a tmux is on the suite PATH but no private-socket shim was installed: $real_tmux" ;;
        esac
    fi

    # Static half: an untargeted display-message falls back to the default
    # server's current pane. Only the TMUX-guarded, ancestry-checked helper
    # may use one.
    local hits
    hits="$(grep -nE 'tmux display-message( -p)? ' "$ROOT/cctrl" "$ROOT"/lib/*.sh \
        | grep -v -- ' -t ' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' \
        | grep -v "display-message -p '#{session_name}' 2>/dev/null$" || true)"
    [[ -z "$hits" ]] || fail "untargeted tmux display-message (resolves to the real current pane):
$hits"
    echo "ok: bare tmux in the suite hits a private server; no untargeted display-message in shipped code"
}

test_private_tmux_shim_contract() {
    # stop-fix-kestrel (2026-10-09 incident): the shim, not the caller's
    # environment, decides which server a tmux call reaches. Starts no tmux:
    # the "real tmux" here is a stub that prints its environment and argv.
    # The server-kill word is assembled (ks) so the static lint below sees no
    # literal here; every call in this test ends in the stub, never in tmux.
    local d="$TMPDIR/private-tmux-fx" stub ptmux phys uid sd out rc foreign ks="kill-""server"
    rm -rf "$d"; mkdir -p "$d/sandbox"
    stub="$d/stub-real"
    {
        printf '#!%s\n' "$BASH"
        cat <<'STUB'
printf 'ENV TMUX=%s TMUX_PANE=%s TMUX_TMPDIR=%s\n' "${TMUX-<unset>}" "${TMUX_PANE-<unset>}" "${TMUX_TMPDIR-<unset>}"
printf 'ARGV'; printf ' [%s]' "$@"; printf '\n'
STUB
    } > "$stub"
    chmod +x "$stub"
    _private_tmux_install "$d/sandbox" "$stub" || fail "could not install the shim fixture"
    ptmux="$d/sandbox/bin/tmux"
    phys="$(cd "$d/sandbox" && pwd -P)"
    uid="$(id -u)"
    sd="$phys/tmux-$uid"
    foreign="/nonexistent/cctrl-foreign-tmux/tmux-$uid/default,123,0"

    # A bare call with somebody else's TMUX and TMUX_TMPDIR: explicit private
    # socket, the foreign TMUX gone, TMUX_TMPDIR forced back.
    # tmux-lint: allow (fixture: proves the shim overrides this environment; the binary is a stub)
    out="$(TMUX="$foreign" TMUX_PANE=%7 TMUX_TMPDIR=/elsewhere "$ptmux" list-sessions)"
    assert_contains "$out" "ENV TMUX=<unset> TMUX_PANE=<unset> TMUX_TMPDIR=$phys"
    assert_contains "$out" "ARGV [-S] [$sd/default] [list-sessions]"

    # -L becomes the same path as an explicit -S; a server kill stays inside.
    out="$(TMUX="$foreign" "$ptmux" -L fx-sock "$ks")"
    assert_contains "$out" "ARGV [-S] [$sd/fx-sock] [$ks]"
    assert_contains "$out" "ENV TMUX=<unset>"
    out="$(TMUX="$foreign" "$ptmux" "$ks")"
    assert_contains "$out" "ARGV [-S] [$sd/default] [$ks]"

    # tmux's own options stay in front of the injected socket.
    out="$("$ptmux" -u -f /dev/null new-session -d -s x)"
    assert_contains "$out" "ARGV [-u] [-f] [/dev/null] [-S] [$sd/default] [new-session] [-d] [-s] [x]"

    # A TMUX that names one of the sandbox's own servers is used and kept.
    out="$(TMUX="$sd/fx-sock,9,1" TMUX_PANE=%3 "$ptmux" display-message -p x)"
    assert_contains "$out" "ENV TMUX=$sd/fx-sock,9,1 TMUX_PANE=%3"
    assert_contains "$out" "ARGV [-S] [$sd/fx-sock] [display-message] [-p] [x]"

    # An explicit socket inside the sandbox (logical spelling) is accepted.
    out="$("$ptmux" -S "$d/sandbox/tmux-$uid/fx2" "$ks")"
    assert_contains "$out" "ARGV [-S] [$d/sandbox/tmux-$uid/fx2] [$ks]"

    # Refused with 97 and never forwarded: a socket outside the sandbox, a
    # path that climbs out, a -L name with a slash, clustered option forms.
    _shim_refuses() { # description, then the shim arguments
        local what="$1"; shift
        rc=0; out="$("$ptmux" "$@" 2>&1)" || rc=$?
        [[ "$rc" -eq 97 ]] || fail "shim did not refuse $what (rc=$rc): $out"
        assert_not_contains "$out" "ARGV"
        assert_contains "$out" "refused"
    }
    _shim_refuses "a socket outside the sandbox" -S "/nonexistent/cctrl-foreign-tmux/tmux-$uid/default" "$ks"
    _shim_refuses "a relative socket" -S fx-rel list-sessions
    _shim_refuses "a socket path that climbs out" -S "$phys/../fx-out" "$ks"
    _shim_refuses "a -L name with a slash" -L ../fx-out "$ks"
    _shim_refuses "a clustered -S" -uS "$sd/fx3" list-sessions
    _shim_refuses "a clustered -L" -2uL fx3 list-sessions
    _shim_refuses "an unknown option before the command" -t x list-sessions
    _shim_refuses "a second socket after --" -- -S "/nonexistent/cctrl-foreign-tmux/tmux-$uid/default" "$ks"
    unset -f _shim_refuses

    # A harness started under another harness must wrap the real tmux, not the
    # outer shim (which would refuse the inner sandbox).
    if [[ -n "$CCTRL_TEST_TMUX_SHIM" ]]; then
        [[ "$(_private_tmux_real_bin)" == "$CCTRL_TEST_REAL_TMUX_BIN" && "$CCTRL_TEST_REAL_TMUX_BIN" != "$CCTRL_TEST_TMUX_SHIM" ]] \
            || fail "real tmux resolution returned a shim: $(_private_tmux_real_bin)"
    fi
    echo "ok: the tmux shim pins every call to a sandbox socket, drops a foreign TMUX and refuses anything outside"
}

_tmux_isolation_hits() {
    # args: root. Prints "file:line: reason: text" for every unsafe line under
    # tests/, docs/, skills/ and AGENTS.md. Grep/awk only; starts nothing.
    #   1. a server kill whose command carries no -S/-L socket;
    #   2. a TMUX_TMPDIR assignment used as the only isolation of a tmux
    #      command (tmux prefers $TMUX, so that reaches the caller's server).
    # A socket flag counts only in front of the server-kill word, with a value
    # that is not "default" and is not built from $TMUX (those still mean the
    # default or the inherited server).
    # A line is exempt when it, or the line above it, carries the allow marker
    # (a doc quoting the bad pattern as a warning; a fixture). A file that is
    # about the pattern itself (the hook guard's test table, its plan) opts
    # out as a whole with the file marker in its first 20 lines. The search
    # words are assembled so this function does not match itself.
    local root="$1" p f ks="kill-""server" tt="TMUX_TMP""DIR=" ok="tmux-lint: ""allow" okf="tmux-lint: ""allow-file"
    local -a paths=()
    for p in tests docs skills AGENTS.md; do
        if [[ -e "$root/$p" ]]; then paths+=("$root/$p"); fi
    done
    [[ "${#paths[@]}" -gt 0 ]] || return 0
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        if awk -v okf="$okf" 'FNR > 20 { exit } index($0, okf) > 0 { found = 1; exit } END { exit !found }' "$f"; then
            continue
        fi
        awk -v ks="$ks" -v tt="$tt" -v ok="$ok" -v sq="'" -v name="${f#"$root"/}" '
            function sockflag(s,    k, pre, v) {
                k = index(s, ks)
                pre = (k > 0) ? substr(s, 1, k - 1) : s
                if (!match(pre, /(^|[ \t"])-[SL][ \t]*[^ \t]+/)) return 0
                v = substr(pre, RSTART, RLENGTH)
                sub(/^[ \t"]*-[SL][ \t]*/, "", v)
                gsub("[\"" sq "]", "", v)
                if (v == "" || v == "default" || v ~ /^-/) return 0
                if (v ~ /[$][{]?TMUX([^A-Za-z0-9_]|$)/ || v ~ /socket_path/) return 0
                return 1
            }
            {
                why = ""
                if (index($0, ok) == 0 && index(prev, ok) == 0) {
                    if (index($0, ks) > 0) {
                        n = split($0, part, /[;|&]/)
                        for (i = 1; i <= n; i++)
                            if (index(part[i], ks) > 0 && !sockflag(part[i])) why = ks " without -S/-L"
                    }
                    if (match($0, "(^|[^A-Za-z0-9_])" tt "[^ \t;|&]+[ \t]+")) {
                        rest = substr($0, RSTART + RLENGTH)
                        sub(/[;|&].*$/, "", rest)
                        if (rest ~ /tmux["}]?([ \t]|$)/ && !sockflag(rest)) why = tt " as the only isolation of a tmux command"
                    }
                }
                if (why != "") printf "%s:%d: %s: %s\n", name, FNR, why, $0
                prev = $0
            }
        ' "$f"
    done < <(grep -rlIE --exclude-dir=__pycache__ -e "$ks" -e "$tt" "${paths[@]}" 2>/dev/null || true)
}

test_no_unsafe_tmux_isolation() {
    # stop-fix-kestrel: the 2026-10-09 fleet kill was one cleanup line in an
    # agent brief's shell block, a server kill isolated only by TMUX_TMPDIR
    # while $TMUX pointed at the fleet server. Static: no tmux is started.
    local hits root="${CCTRL_LINT_ROOT:-$ROOT}" plant="$TMPDIR/tmux-lint-plant"
    local ks="kill-""server" tt="TMUX_TMP""DIR=" ok="tmux-lint: ""allow" okf="tmux-lint: ""allow-file"
    hits="$(_tmux_isolation_hits "$root")"
    [[ -z "$hits" ]] || fail "unsafe tmux isolation (use tmux -S <private socket>; mark a quoted warning with '$ok'):
$(printf '%s\n' "$hits" | cut -c1-220 | head -n 10)"

    # Self-test: the lint must bite, and must not flag the safe forms.
    _lint_plant() { # expected-hit-count relative-file printf-format [args...]
        local want="$1" file="$2" got; shift 2
        rm -rf "$plant"; mkdir -p "$plant/tests" "$plant/docs" "$plant/skills/x"
        # shellcheck disable=SC2059 # the format is the fixture
        printf "$@" > "$plant/$file"
        got="$(_tmux_isolation_hits "$plant" | grep -c . || true)"
        [[ "$got" -eq "$want" ]] || fail "tmux isolation lint: expected $want hit(s), got $got, for $file: $(cat "$plant/$file")"
    }
    # the incident command, verbatim in shape
    _lint_plant 1 tests/incident.sh 'for l in new old; do %s$D/tt-$l tmux %s; done\n' "$tt" "$ks"
    _lint_plant 1 tests/bare.sh 'tmux %s\n' "$ks"
    _lint_plant 1 tests/var.sh '    "$real_tmux" %s 2>/dev/null || true\n' "$ks"
    _lint_plant 1 tests/envonly.sh '%s"$D" tmux new-session -d -s probe\n' "$tt"
    _lint_plant 1 tests/envu.sh 'env -u TMUX %s/tmp/x tmux list-sessions\n' "$tt"
    _lint_plant 1 docs/brief.md 'Clean up with `tmux %s` when done.\n' "$ks"
    _lint_plant 1 skills/x/SKILL.md 'Run `%s"$D" tmux ls` to list them.\n' "$tt"
    _lint_plant 1 AGENTS.md 'Reset with `tmux %s`.\n' "$ks"
    _lint_plant 1 tests/second.sh 'tmux -S "$D/sock" ls; tmux %s\n' "$ks"
    # a socket flag that is no isolation: the default server by name, the
    # inherited server, a flag behind the command, a flag without a value
    _lint_plant 1 tests/ldefault.sh 'tmux -L default %s\n' "$ks"
    _lint_plant 1 tests/ldefaultq.sh 'tmux -L "default" %s\n' "$ks"
    _lint_plant 1 tests/inherited.sh 'tmux -S "${TMUX%%%%,*}" %s\n' "$ks"
    _lint_plant 1 tests/inherited2.sh 'tmux -S $TMUX %s\n' "$ks"
    _lint_plant 1 tests/after.sh 'tmux %s -S "$D/sock"\n' "$ks"
    _lint_plant 1 tests/novalue.sh 'tmux -S %s\n' "$ks"
    # safe forms
    _lint_plant 0 tests/s.sh 'tmux -S "$D/sock" %s\n' "$ks"
    _lint_plant 0 tests/l.sh '"$real_tmux" -L "$socket" %s 2>/dev/null || true\n' "$ks"
    _lint_plant 0 tests/export.sh 'export %s"$dir"\n' "$tt"
    _lint_plant 0 tests/both.sh '%s"$D" tmux -S "$D/sock" ls\n' "$tt"
    _lint_plant 0 tests/attached.sh 'tmux -S"$D/sock" %s\n' "$ks"
    _lint_plant 0 tests/tmpdirsock.sh 'tmux -S "$TMUX_TMPDIR/sock" %s\n' "$ks"
    # the allow marker: same line, or the line above; not two lines above
    _lint_plant 0 docs/warn.md 'Never run `tmux %s`. <!-- %s (quoted as a warning) -->\n' "$ks" "$ok"
    _lint_plant 0 docs/warn2.md '<!-- %s -->\nNever run `tmux %s`.\n' "$ok" "$ks"
    _lint_plant 1 docs/warn3.md '<!-- %s -->\n\nNever run `tmux %s`.\n' "$ok" "$ks"
    # the file marker: in the first 20 lines it exempts the whole file
    _lint_plant 0 tests/table.py '# %s (a table of the bad forms)\nBLOCK = ["tmux %s"]\n\n\nMORE = ["tmux %s"]\n' "$okf" "$ks" "$ks"
    _lint_plant 1 tests/late.py '\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n# %s\n\nBLOCK = ["tmux %s"]\n' "$okf" "$ks"
    unset -f _lint_plant
    echo "ok: no tmux server kill without a socket and no TMUX_TMPDIR-only isolation in tests, docs or skills"
}

# "Tests did not touch the real live store" guards (plan 090). Each guarded
# test takes a per-file manifest of the live store before and after, then
# asserts it is unchanged. On a mismatch the failure lists every changed
# path (added/removed/modified) instead of just "the digest moved".
#
# Files the live fleet rewrites while the suite runs; no code under test
# writes them, so they are left out of the manifest entirely:
#   rate-limits*.json(l)  statusline hook of every live Claude session
#   messages.jsonl        live peer mailbox (other sessions sending messages)
#   needs-me-snapshot.json  rewritten by every fleet-manager `cctrl needs-me`
#                         poll. Since plan 090 it follows CCTRL_DATA_DIR (which
#                         this file exports globally), so a test can't reach
#                         the real one without an explicit override.
#   snapshots/latest.json, snapshots/<UTC>Z.json, snapshots/.snapshot-*
#                         the launchd snapshot timer (every 5 minutes), which
#                         runs independently of this suite and does not set
#                         CCTRL_DATA_DIR. Since plan 078, `session snapshot`/
#                         `session restore --from latest`/doctor's staleness
#                         check all default to CCTRL_DATA_DIR (which this file
#                         exports globally above), so a test omitting --dir no
#                         longer risks writing the real directory; only these
#                         names remain exempt.
#
# data/sessions/ (the live session/task registry: heartbeats, spawns, closes
# of every live session) stays IN the manifest. An added or modified record
# there is tolerated as live-fleet churn only when it can't be the guarded
# test's own write: its file stem isn't one the test passed as its own, and
# its content mentions neither this run's $TMPDIR nor any of those names.
# Live records are mostly task-<hash>.json / launch-<uuid>.json, so in
# practice the content check (cwd, tmux_session, name) does the work, not the
# filename. A REMOVED record always fails: the live fleet adds and rewrites
# records but almost never deletes them, and a leaked close/prune is exactly
# what this guard exists to catch. Registry lock files
# (sessions/.task-registry-locks/*) and mktemp'd .task-event.* files come and
# go around every live write and are tolerated. Tolerated churn is reported as
# a `note:` line so it stays visible.
#
# The manifest follows a symlinked root: the install gate runs this suite from
# a release whose data/ is a symlink to the live store, and a bare `find` on
# that symlink used to hash nothing.
LIVE_GUARD_PY="$TMPDIR/live_store_guard.py"
cat > "$LIVE_GUARD_PY" <<'PY'
import hashlib
import os
import re
import sys

EXCLUDED_NAMES = {"rate-limits.json", "rate-limits-history.jsonl",
                  "messages.jsonl", "needs-me-snapshot.json"}
SNAPSHOT_TS = re.compile(r"\d{8}T\d{6}Z\.json")


def excluded(rel):
    parts = rel.split(os.sep)
    name = parts[-1]
    if name in EXCLUDED_NAMES:
        return True
    if len(parts) >= 2 and parts[-2] == "snapshots":
        return (name == "latest.json" or name.startswith(".snapshot-")
                or SNAPSHOT_TS.fullmatch(name) is not None)
    return False


def file_row(path):
    try:
        with open(path, "rb") as fh:
            return "sha256:" + hashlib.sha256(fh.read()).hexdigest()
    except FileNotFoundError:
        return None  # removed mid-walk; the after-manifest decides
    except OSError as exc:
        return "unreadable:" + exc.__class__.__name__


def manifest(roots):
    rows = []
    for root in roots:
        if os.path.islink(root):
            rows.append(("link:" + os.readlink(root), root))
        if os.path.isdir(root):
            for dirpath, dirnames, filenames in os.walk(root):
                for name in sorted(dirnames + filenames):
                    path = os.path.join(dirpath, name)
                    rel = os.path.relpath(path, root)
                    if excluded(rel):
                        continue
                    if os.path.islink(path):
                        rows.append(("link:" + os.readlink(path), path))
                    elif os.path.isdir(path):
                        rows.append(("dir", path))
                    else:
                        row = file_row(path)
                        if row is not None:
                            rows.append((row, path))
        elif os.path.isfile(root):
            row = file_row(root)
            rows.append((row or "absent", root))
        elif not os.path.lexists(root):
            rows.append(("absent", root))
    for kind, path in sorted(rows, key=lambda r: r[1]):
        print(f"{kind}\t{path}")


def load(path):
    out = {}
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if "\t" in line:
                kind, p = line.split("\t", 1)
                out[p] = kind
    return out


def tolerated_churn(how, path, tmpdir, owned):
    parent, name = os.path.split(path)
    if (os.path.basename(parent) == ".task-registry-locks"
            and os.path.basename(os.path.dirname(parent)) == "sessions"):
        return True  # pid/time/token lock around a live registry write
    if os.path.basename(parent) != "sessions":
        return False
    if name == ".task-registry-locks" or name.startswith(".task-event."):
        return True  # mktemp'd event file, caught mid-write
    if how == "removed":
        return False
    stem = name[:-5] if name.endswith(".json") else name
    if stem in owned:
        return False
    try:
        with open(path, "rb") as fh:
            body = fh.read().decode("utf-8", "replace")
    except OSError:
        return False  # changed and now unreadable: don't guess
    needles = [tmpdir] + list(owned)
    return not any(n and n in body for n in needles)


def diff(before_file, after_file, tmpdir, owned):
    before, after = load(before_file), load(after_file)
    changes = []
    for p in sorted(set(before) | set(after)):
        if p not in before:
            changes.append(("added", p))
        elif p not in after:
            changes.append(("removed", p))
        elif before[p] != after[p]:
            changes.append(("modified", p))
    bad = [c for c in changes if not tolerated_churn(c[0], c[1], tmpdir, owned)]
    churn = [c for c in changes if c not in bad]
    if bad:
        for how, p in bad:
            print(f"  {how}: {p}")
        if churn:
            print(f"  (also {len(churn)} tolerated live-fleet registry change(s): "
                  + ", ".join(f"{h} {os.path.basename(p)}" for h, p in churn) + ")")
        return 1
    if churn:
        print(f"ignored {len(churn)} live-fleet registry change(s): "
              + ", ".join(f"{h} {os.path.basename(p)}" for h, p in churn))
    return 0


if __name__ == "__main__":
    if sys.argv[1] == "manifest":
        manifest(sys.argv[2:])
    elif sys.argv[1] == "diff":
        sys.exit(diff(sys.argv[2], sys.argv[3], sys.argv[4], set(sys.argv[5:])))
    else:
        sys.exit(f"unknown mode {sys.argv[1]}")
PY

live_tree_manifest() { python3 "$LIVE_GUARD_PY" manifest "$@"; }
live_data_manifest() { live_tree_manifest "$ROOT/data"; }
ownership_live_store_manifest() {
    live_tree_manifest "$ROOT/data" "$ROOT/.active-profile" \
        "$CCTRL_TEST_REAL_HOME/.config/cctrl" \
        "$CCTRL_TEST_REAL_HOME/.codex/hooks.json" \
        "$CCTRL_TEST_REAL_HOME/.codex/config.toml" \
        "$CCTRL_TEST_REAL_HOME/.claude/settings.json"
}

# live_store_changes BEFORE AFTER [owned-name...]: prints the changed paths and
# returns 1 if any change could be the test's own write; prints a churn note
# (or nothing) and returns 0 otherwise.
live_store_changes() {
    local before="$1" after="$2"; shift 2
    [[ "$before" == "$after" ]] && return 0
    local bf af
    bf="$(mktemp "$TMPDIR/live-guard-before.XXXXXX")"
    af="$(mktemp "$TMPDIR/live-guard-after.XXXXXX")"
    printf '%s\n' "$before" > "$bf"
    printf '%s\n' "$after" > "$af"
    local rc=0
    python3 "$LIVE_GUARD_PY" diff "$bf" "$af" "$TMPDIR" "$@" || rc=$?
    rm -f -- "$bf" "$af"
    return "$rc"
}

# assert_live_store_unchanged BEFORE AFTER MESSAGE [owned-name...]
assert_live_store_unchanged() {
    local before="$1" after="$2" message="$3"; shift 3
    local report rc=0
    report="$(live_store_changes "$before" "$after" "$@")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        fail "$message; changed paths:
$report"
    fi
    [[ -z "$report" ]] || echo "note: live-store guard: $report" >&2
    return 0
}

assert_contains() {
    local haystack="$1" needle="$2"
    [[ "$haystack" == *"$needle"* ]] || fail "expected output to contain: $needle"
}

assert_not_contains() {
    local haystack="$1" needle="$2"
    [[ "$haystack" != *"$needle"* ]] || fail "expected output not to contain: $needle"
}

session_record_path() {
    # Fixture helper only: fake tmux permits repeated names within one second.
    # Bash 3.2 -nt loses the fractional mtime and can select an older fixture.
    python3 - "$1" "${2:-$CCTRL_SESSION_METADATA_DIR}" <<'PYFIXTURE'
import json, pathlib, sys
name, directory = sys.argv[1], pathlib.Path(sys.argv[2])
files = []
for path in list(directory.glob('task-*.json')) + list(directory.glob('launch-*.json')):
    value = json.loads(path.read_text())
    if value.get('tmux_session', value.get('name', '')) == name:
        files.append(path)
if files:
    print(max(files, key=lambda path: path.stat().st_mtime_ns)); sys.exit(0)
legacy = directory / (name.replace('/', '_').replace(':', '_') + '.json')
if legacy.is_file():
    print(legacy); sys.exit(0)
sys.exit(1)
PYFIXTURE
}

session_record_json() {
    local path
    path="$(session_record_path "$1" "${2:-$CCTRL_SESSION_METADATA_DIR}")" || return 1
    cat "$path"
}

cctrl_source_eval() {
    local code="$1"
    shift
    CCTRL_NO_MAIN=1 "$BASH" -c 'code="$1"; shift; source "$0"; eval "$code"' "$ROOT/cctrl" "$code" "$@"
}

run_with_pty_input() {
    local input="$1"
    shift
    PTY_INPUT="$input" python3 - "$@" <<'PY'
import errno
import os
import pty
import select
import signal
import sys

argv = sys.argv[1:]
pid, fd = pty.fork()
if pid == 0:
    os.execvpe(argv[0], argv, os.environ)

pending = os.environ["PTY_INPUT"].encode()
sent = False
while True:
    readable, _, _ = select.select([fd], [], [], 10)
    if not readable:
        os.kill(pid, signal.SIGTERM)
        os.waitpid(pid, 0)
        raise SystemExit(124)
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            break
        raise
    if not chunk:
        break
    sys.stdout.buffer.write(chunk)
    sys.stdout.buffer.flush()
    if not sent and b"> " in chunk:
        os.write(fd, pending)
        sent = True

_, status = os.waitpid(pid, 0)
raise SystemExit(os.waitstatus_to_exitcode(status))
PY
}

make_fake_agent() {
    local path="$1" name="$2"
    cat > "$path" <<SH
#!/usr/bin/env bash
echo "CMD=$name"
if [[ -n "\${CCTRL_PEER:-}" ]]; then
    printf 'ENV_CCTRL_PEER=%s\n' "\$CCTRL_PEER"
fi
if [[ -n "\${FAKE_AGENT_ENV_NAMES:-}" ]]; then
    for _fake_env_name in \$FAKE_AGENT_ENV_NAMES; do
        if [[ -n "\${!_fake_env_name+set}" ]]; then
            printf 'ENV_%s=%s\n' "\$_fake_env_name" "\${!_fake_env_name}"
        else
            printf 'ENV_%s=<unset>\n' "\$_fake_env_name"
        fi
    done
fi
i=0
for arg in "\$@"; do
    printf 'ARG[%d]=%s\n' "\$i" "\$arg"
    i=\$((i + 1))
done
SH
    chmod +x "$path"
}

make_fake_tmux() {
    local path="$1"
    cat > "$path" <<'SH'
#!/usr/bin/env bash
if [[ -n "${TMUX_LOG:-}" ]]; then
    # One write per line: a detached start leaves a background
    # conversation-id poller calling this fake with the same TMUX_LOG, and
    # per-arg printf appends let its line splice into ours mid-line.
    _log_line="TMUX"
    for arg in "$@"; do
        printf -v _q ' %q' "$arg"
        _log_line+="$_q"
    done
    printf '%s\n' "$_log_line" >> "$TMUX_LOG"
fi
if [[ "${1:-}" == "-u" ]]; then shift; fi
if [[ "${1:-}" == "new-session" ]]; then
    printf 'SHELL_CMD=%s\n' "${@: -1}" >> "${TMUX_LOG:?}"
fi

# Extract a "-t VALUE" target argument, if present.
_fake_tmux_target() {
    local i j
    for ((i = 1; i <= $#; i++)); do
        if [[ "${!i}" == "-t" ]]; then
            j=$((i + 1))
            printf '%s' "${!j:-}"
            return 0
        fi
    done
}

# Resolve a target against TMUX_FAKE_STATE (a file of "id:name" lines, one
# per live fake session; see plan 080's regression test). A target prefixed
# with "=" is tmux's real exact-match syntax and is matched ONLY against the
# exact name; a bare target additionally falls back to a prefix match,
# reproducing the real tmux behavior a missing "=" is vulnerable to (a bare
# "-t NAME" can silently resolve to a still-live "NAME--2").
#
# $2 is the resolution mode: "session" (default) for has-session/
# kill-session/attach-session, where real tmux accepts a bare "=NAME" (no
# trailing ":") as an exact match; or "pane" for every other subcommand
# (display-message, capture-pane, send-keys, list-panes, ...), where real
# tmux additionally requires the trailing ":" on "=NAME" — a colon-less
# "=NAME" fails to resolve there (verified against tmux 3.7c; see plan 080's
# review). Getting this wrong let a broken implementation pass its own tests.
_fake_tmux_state_resolve() {
    local target="$1" mode="${2:-session}" exact=false id lname
    [[ -n "$target" ]] || return 1
    if [[ "$target" == "="* ]]; then
        exact=true
        target="${target#=}"
        if [[ "$mode" == "pane" ]]; then
            [[ "$target" == *:* ]] || return 1
        fi
    fi
    target="${target%%:*}"
    [[ -f "${TMUX_FAKE_STATE:-/dev/null}" ]] || return 1
    # A literal tmux session id ($N) is always an exact, non-prefix target —
    # real tmux never prefix-matches it, so it bypasses the name logic below.
    if [[ "$target" == '$'* ]]; then
        while IFS=: read -r id lname; do
            [[ -n "$id" ]] || continue
            [[ "$id" == "$target" ]] && { printf '%s:%s\n' "$id" "$lname"; return 0; }
        done < "$TMUX_FAKE_STATE"
        return 1
    fi
    while IFS=: read -r id lname; do
        [[ -n "$id" ]] || continue
        [[ "$lname" == "$target" ]] && { printf '%s:%s\n' "$id" "$lname"; return 0; }
    done < "$TMUX_FAKE_STATE"
    $exact && return 1
    while IFS=: read -r id lname; do
        [[ -n "$id" ]] || continue
        [[ "$lname" == "$target"* ]] && { printf '%s:%s\n' "$id" "$lname"; return 0; }
    done < "$TMUX_FAKE_STATE"
    return 1
}

case "${1:-}" in
    capture-pane)
        if [[ "${TMUX_FAKE_CAPTURE_FAIL:-}" == "1" ]]; then
            echo "capture failed" >&2
            exit 1
        fi
        printf '%s' "${TMUX_FAKE_CAPTURE_PANE:-}"
        exit 0
        ;;
    load-buffer)
        if [[ "${TMUX_FAKE_LOAD_FAIL:-}" == "1" ]]; then
            echo "load failed" >&2
            exit 1
        fi
        sentinel=$'\037'
        input="$(cat; printf '%s' "$sentinel")"
        input="${input%$sentinel}"
        printf 'BUFFER %s\n' "$input" >> "${TMUX_LOG:?}"
        # Raw-byte capture (plan 024): the `BUFFER %s\n` log line cannot prove
        # trailing-newline fidelity, so when asked, dump the exact load-buffer
        # payload bytes to a file for a byte-for-byte comparison.
        [[ -n "${TMUX_BUFFER_FILE:-}" ]] && printf '%s' "$input" > "$TMUX_BUFFER_FILE"
        exit 0
        ;;
    paste-buffer)
        if [[ "${TMUX_FAKE_PASTE_FAIL:-}" == "1" ]]; then
            echo "paste failed" >&2
            exit 1
        fi
        exit 0
        ;;
    send-keys)
        if [[ "${TMUX_FAKE_SEND_FAIL:-}" == "1" ]]; then
            echo "send failed" >&2
            exit 1
        fi
        exit 0
        ;;
    delete-buffer)
        exit 0
        ;;
    new-session)
        # D10b seam: fail a new-session for one named session.
        if [[ -n "${TMUX_FAKE_FAIL_NEW_SESSION:-}" ]]; then
            for ((_i = 1; _i < $#; _i++)); do
                if [[ "${!_i}" == "-s" ]]; then
                    _j=$((_i + 1))
                    if [[ "${!_j}" == "$TMUX_FAKE_FAIL_NEW_SESSION" ]]; then
                        echo "duplicate session: ${!_j}" >&2
                        exit 1
                    fi
                fi
            done
        fi
        # D10b seam: a started session becomes live in TMUX_FAKE_STATE, so a
        # real second launch sees the first one (real-flow tests).
        if [[ "${TMUX_FAKE_NEW_SESSION_LIVE:-}" == 1 && -n "${TMUX_FAKE_STATE:-}" ]]; then
            for ((_i = 1; _i < $#; _i++)); do
                if [[ "${!_i}" == "-s" ]]; then
                    _j=$((_i + 1))
                    printf '$%s:%s\n' "$((RANDOM + 100))" "${!_j}" >> "$TMUX_FAKE_STATE"
                fi
            done
        fi
        exit 0
        ;;
    has-session)
        if [[ -n "${TMUX_FAKE_STATE:-}" ]]; then
            _fake_tmux_state_resolve "$(_fake_tmux_target "$@")" >/dev/null && exit 0 || exit 1
        fi
        if [[ "${TMUX_FAKE_HAS_SESSION:-}" == "1" ]]; then
            exit 0
        fi
        if [[ -n "${TMUX_FAKE_HAS_SESSION:-}" ]]; then
            target="$(_fake_tmux_target "$@")"
            target="${target#=}"
            [[ " ${TMUX_FAKE_HAS_SESSION} " == *" ${target} "* ]] && exit 0
        fi
        exit 1
        ;;
    kill-session)
        if [[ -n "${TMUX_FAKE_STATE:-}" ]]; then
            match="$(_fake_tmux_state_resolve "$(_fake_tmux_target "$@")")" || { echo "can't find session" >&2; exit 1; }
            grep -v -x -F "$match" "$TMUX_FAKE_STATE" > "$TMUX_FAKE_STATE.tmp" 2>/dev/null || true
            mv "$TMUX_FAKE_STATE.tmp" "$TMUX_FAKE_STATE"
        fi
        exit 0
        ;;
    list-sessions)
        if [[ "${TMUX_FAKE_LIST_SESSIONS_FAIL:-}" == "1" ]]; then
            echo "no server running on this socket" >&2
            exit 1
        fi
        if [[ -n "${TMUX_FAKE_STATE:-}" && -f "${TMUX_FAKE_STATE:-/dev/null}" ]]; then
            cut -d: -f2- "$TMUX_FAKE_STATE"
        elif [[ -n "${TMUX_FAKE_SESSIONS:-}" ]]; then
            for session in $TMUX_FAKE_SESSIONS; do
                printf '%s\n' "$session"
            done
        else
            printf 'demo\n'
        fi
        exit 0
        ;;
    list-panes)
        if [[ "$*" == *pane_current_path* ]]; then
            printf '/tmp/demo\n'
        elif [[ "$*" == *pane_id* ]]; then
            printf '%s:%s\n' "${TMUX_FAKE_PANE_ID:-%0}" "${TMUX_FAKE_PANE_PID:-12345}"
        elif [[ "${TMUX_FAKE_PANE_PID:-}" == "__current__" ]]; then
            printf '%s\n' "${CCTRL_CURRENT_PID:?}"
        elif [[ -n "${TMUX_FAKE_PANE_PID:-}" ]]; then
            printf '%s\n' "$TMUX_FAKE_PANE_PID"
        else
            printf '12345\n'
        fi
        exit 0
        ;;
    display-message)
        if [[ -n "${TMUX_FAKE_STATE:-}" ]]; then
            match="$(_fake_tmux_state_resolve "$(_fake_tmux_target "$@")" pane)" || exit 1
            if [[ "$*" == *'session_id'* && "$*" == *'session_name'* ]]; then
                printf '%s %s\n' "${match%%:*}" "${match#*:}"
                exit 0
            elif [[ "$*" == *session_name* ]]; then
                printf '%s\n' "${match#*:}"
                exit 0
            elif [[ "$*" == *session_id* ]]; then
                printf '%s\n' "${match%%:*}"
                exit 0
            elif [[ "$*" == *'#{pane_id} #{pane_pid}'* ]]; then
                # D10b seam: the live pane anchor of a resolved session.
                printf '%s\n' "${TMUX_FAKE_ANCHOR:-%0 12345}"
                exit 0
            fi
        fi
        if [[ "$*" == *session_name* ]]; then
            printf '%s\n' "${TMUX_FAKE_SESSION_NAME:-demo}"
        elif [[ "$*" == *pane_in_mode* && "$*" == *session_created* ]]; then
            printf '%s %s\n' "${TMUX_FAKE_PANE_IN_MODE:-0}" "${TMUX_FAKE_SESSION_CREATED:-}"
        elif [[ "$*" == *pane_in_mode* ]]; then
            printf '%s\n' "${TMUX_FAKE_PANE_IN_MODE:-0}"
        else
            printf '0\n'
        fi
        exit 0
        ;;
    display)
        if [[ "$*" == *pane_in_mode* ]]; then
            printf '%s\n' "${TMUX_FAKE_PANE_IN_MODE:-0}"
        else
            printf '0\n'
        fi
        exit 0
        ;;
    show-option)
        printf '1\n'
        exit 0
        ;;
    *) exit 0 ;;
esac
SH
    chmod +x "$path"
}

make_fake_ps() {
    local path="$1"
    cat > "$path" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *12345* ]]; then
    printf 'codex --yolo\n'
    exit 0
fi
exec /bin/ps "$@"
SH
    chmod +x "$path"
}

make_fake_ssh() {
    local path="$1"
    cat > "$path" <<'SH'
#!/usr/bin/env bash
{
    printf 'SSH'
    for arg in "$@"; do
        printf ' %q' "$arg"
    done
    printf '\n'
} >> "${SSH_LOG:?}"
exit 0
SH
    chmod +x "$path"
}

test_syntax() {
    bash -n "$ROOT/cctrl"
    local rtf
    for rtf in "${_RT_FILES[@]}"; do bash -n "$rtf"; done
    bash -n "$ROOT/install.sh"
    zsh -n "$ROOT/completions/_cctrl"

    # Glob rather than a hand-kept list, so a new lib/hooks/install file is
    # checked automatically instead of silently exempted from the gate that
    # install/self-install.sh relies on to decide "safe to ship".
    local f
    for f in "$ROOT"/lib/*.sh "$ROOT"/hooks/*.sh "$ROOT"/install/*.sh; do
        [[ -f "$f" ]] || continue
        bash -n "$f"
    done
    for f in "$ROOT"/lib/*.py "$ROOT"/hooks/*.py; do
        [[ -f "$f" ]] || continue
        python3 -m py_compile "$f"
    done
    for f in "$ROOT"/lib/*.pl; do
        [[ -f "$f" ]] || continue
        perl -c "$f" 2>/dev/null
    done

    # Plugin entry scripts are dispatched by `cctrl <cmd>` exactly like a core
    # command, so a syntax error in one is a user-visible break. Both are
    # python3 (#!/usr/bin/env python3), same as lib/*.py above. py_compile needs
    # a .py name, so compile a suffixed copy rather than skipping them.
    local plugin dest
    mkdir -p "$TMPDIR/plugin-syntax"
    for plugin in "$ROOT"/plugins/cctrl-*; do
        [[ -f "$plugin" ]] || continue
        dest="$TMPDIR/plugin-syntax/$(basename "$plugin" | tr - _).py"
        cp "$plugin" "$dest"
        python3 -m py_compile "$dest"
    done
}

_registration_problems() { # <harness file> -> one problem per line; empty when the registry is sound
    # plan 105 P4. Reads the file as text (never sources it), so a fixture can
    # be checked the same way as the real harness.
    local f="$1" defs kind name entry
    defs="$(awk '/^test_[A-Za-z0-9_]+\(\)/ { n = $0; sub(/\(\).*/, "", n); print n }' "$f" | sort)"
    # 1. every SKIP / RUN_FIRST / RUN_LAST entry names a defined test and has a reason
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        if ! printf '%s\n' "$entry" | grep -Eq "^_rt_register (RUN_FIRST|SKIP|RUN_LAST) test_[A-Za-z0-9_]+ '.+'$"; then
            echo "registry entry without a name or reason: $entry"
            continue
        fi
        kind="$(printf '%s\n' "$entry" | awk '{print $2}')"
        name="$(printf '%s\n' "$entry" | awk '{print $3}')"
        grep -Fxq -- "$name" <<<"$defs" || echo "$kind entry names no defined test: $name"
    done < <(grep '^_rt_register [A-Z]' "$f" || true)
    # 2. every group entry names a defined, discoverable test (a test the
    # discovery pattern cannot see would be reachable only through a group)
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        grep -Fxq -- "$name" <<<"$defs" || echo "group entry names no defined (discoverable) test: $name"
    done < <(awk '/^_group_tests\(\) \{/ { g = 1; next } g && /^\}/ { g = 0 } g && /printf/ { while (match($0, /test_[A-Za-z0-9_]+/)) { print substr($0, RSTART, RLENGTH); $0 = substr($0, RSTART + RLENGTH) } }' "$f")
    # 3. discovery sees as many tests as a second, independent grep finds
    local n_awk n_grep
    n_awk="$(printf '%s\n' "$defs" | grep -c . || true)"
    n_grep="$(grep -Ec '^function +test_[A-Za-z0-9_]+|^test_[A-Za-z0-9_]+ *\(\)' "$f" || true)"
    [[ "$n_awk" == "$n_grep" ]] || echo "discovery found $n_awk tests but grep found $n_grep definitions (a test the discovery pattern cannot see)"
    # 4. no test defined twice
    printf '%s\n' "$defs" | uniq -d | sed 's/^/test defined twice: /'
}

test_every_defined_test_is_registered() {
    # A test_* function that is defined but never run is a dead test: it gives
    # false confidence (dbe923e silently dropped 31 tests that way, plan 097).
    # Since plan 105 P4 tests are discovered, so the risks that remain are
    # stale registry entries and tests the discovery pattern cannot see.
    # Checks (see _registration_problems): every SKIP/RUN_FIRST/RUN_LAST/group
    # entry names a defined test (SKIP and RUN_* entries carry a reason);
    # no test is reachable only through a group (undiscoverable); discovery equals an
    # independent grep count; no duplicates. Also: the files in tests/suite/
    # are exactly the ones _RT_FILES loads, and every discovered test is
    # defined (so a piece that was listed but never sourced cannot go quiet).
    local problems all="$TMPDIR/reg-real-all.sh" rtf want have n_disc
    _rt_cat > "$all"
    problems="$(_registration_problems "$all")"
    [[ -z "$problems" ]] || fail "test registry problems:
$problems"
    want="$(for rtf in "${_RT_FILES[@]}"; do
        [[ -f "$rtf" ]] || fail "a file in _RT_FILES does not exist: $rtf"
        [[ "$rtf" == "$_RT_SELF" ]] || printf '%s\n' "${rtf#"$ROOT/tests/suite/"}"
    done | sort)"
    have="$(find "$ROOT/tests/suite" -maxdepth 1 -name '*.sh' 2>/dev/null | sed 's|.*/||' | sort || true)"
    [[ "$want" == "$have" ]] || fail "tests/suite/*.sh and _RT_FILES differ
loaded: $want
on disk: $have"
    while IFS= read -r n_disc; do
        declare -F "$n_disc" >/dev/null || fail "discovered test is not defined: $n_disc"
    done < <(_rt_discover)
    # An emptied or cut-off file: every file other than this one must define a
    # test, and the total must not fall below the floor (_RT_MIN_TESTS).
    local n_file n_all=0
    for rtf in "${_RT_FILES[@]}"; do
        n_file="$(grep -Ec '^test_[A-Za-z0-9_]+\(\)' "$rtf" || true)"
        n_all=$(( n_all + n_file ))
        [[ "$rtf" == "$_RT_SELF" || "$n_file" -gt 0 ]] || fail "test file defines no test: $rtf"
    done
    [[ "$n_all" -ge "$_RT_MIN_TESTS" ]] || fail "only $n_all test definitions, floor is $_RT_MIN_TESTS (an emptied or cut-off file? if tests were removed on purpose, lower _RT_MIN_TESTS)"
    echo "ok: every defined test_* function is registered"
}

test_registration_guard_self_test() {
    # plan 105 P4: the guard must bite. Fixtures are written with the test
    # names assembled at runtime so none starts a line in this file.
    local d="$TMPDIR/reg-guard-fx" fx out t_a="test_fx""_a" t_b="test_fx""_b" t_g="test_fx""_gonly" t_sk="test_fx""_skipped"
    mkdir -p "$d"
    fx="$d/fx.sh"
    _fx_registry() { # skip-name group-names...  [GONLY=1 defines the group test in a form discovery cannot see]
        local skip="$1"; shift
        {
            printf '%s() { :; }\n%s() { :; }\n%s() { :; }\n' "$t_a" "$t_b" "$t_sk"
            if [[ "${GONLY:-0}" == "1" ]]; then printf '%s () { :; }\n' "$t_g"; fi
            printf "_rt_register SKIP %s 'fixture reason'\n" "$skip"
            printf "_rt_register RUN_LAST %s 'fixture reason'\n" "$t_b"
            printf '_group_tests() {\n    case "$1" in\n        g1) printf '"'"'%%s\\n'"'"' %s ;;\n    esac\n}\n' "$*"
        } > "$fx"
    }
    _fx_registry "$t_sk" "$t_a $t_b"
    out="$(_registration_problems "$fx")"
    [[ -z "$out" ]] || fail "guard flagged a sound fixture registry: $out"
    # a SKIP entry that names no defined test
    _fx_registry "test_fx_no_such_test" "$t_a"
    out="$(_registration_problems "$fx")"
    assert_contains "$out" "SKIP entry names no defined test: test_fx_no_such_test"
    # a SKIP-listed test may be named by a group (a manual focused run)
    _fx_registry "$t_sk" "$t_a $t_sk"
    out="$(_registration_problems "$fx")"
    [[ -z "$out" ]] || fail "guard flagged a SKIP-listed test named by a group: $out"
    # a group test the discovery pattern cannot see
    GONLY=1 _fx_registry "$t_sk" "$t_a $t_g"
    out="$(_registration_problems "$fx")"
    assert_contains "$out" "group entry names no defined (discoverable) test: $t_g"
    assert_contains "$out" "discovery found 3 tests but grep found 4 definitions"
    # a SKIP entry without a reason
    _fx_registry "$t_sk" "$t_a"
    printf "_rt_register SKIP %s\n" "$t_a" >> "$fx"
    out="$(_registration_problems "$fx")"
    assert_contains "$out" "registry entry without a name or reason"
    # the same test defined twice
    _fx_registry "$t_sk" "$t_a"
    printf '%s() { :; }\n' "$t_a" >> "$fx"
    out="$(_registration_problems "$fx")"
    assert_contains "$out" "test defined twice: $t_a"
    unset -f _fx_registry
    echo "ok: the registration guard flags bad SKIP names, group-only tests, hidden definitions, missing reasons and duplicates"
}

test_registration_guard_large_name_list() {
    # CI hardening: a defs list over the 64 KB pipe buffer must still find a
    # name. `printf | grep -Fxq` under pipefail SIGPIPEs once grep exits on an
    # early match, which reported a false "names no defined test". The helper
    # reads the list through a here-string, so size cannot matter.
    local d="$TMPDIR/reg-big-fx" fx i pad
    mkdir -p "$d"
    fx="$d/fx.sh"
    pad="$(printf 'x%.0s' {1..60})"
    {
        for ((i = 0; i < 1500; i++)); do printf 'test_fx''_big_%s_%04d() { :; }\n' "$pad" "$i"; done
        printf "_rt_register SKIP test_fx""_big_%s_0000 'fixture reason'\n" "$pad"
        printf '_group_tests() {\n    case "$1" in\n        g1) printf '"'"'%%s\\n'"'"' test_fx_big_%s_0001 ;;\n    esac\n}\n' "$pad"
    } > "$fx"
    local sz out k
    sz="$(awk '/^test_fx_big_/ { n += length($0) + 1 } END { print n }' "$fx")"
    (( sz > 65536 )) || fail "fixture too small to exceed a pipe buffer: $sz bytes"
    for k in 1 2 3 4 5; do
        out="$(_registration_problems "$fx")"
        [[ -z "$out" ]] || fail "large name list gave false problems (round $k): $out"
    done
    rm -rf "$d"
    echo "ok: a name list over 64 KB is searched without a pipe"
}

test_no_unreferenced_functions() {
    # plan 104: a top-level cctrl function whose name appears nowhere else (cctrl,
    # lib, hooks, completions, tests; whole-name match) is dead code. Intentional
    # entry points go in the allowlist WITH a reason (one "name  # reason" per
    # line). Approximate: any second mention (comment, string) keeps a function
    # alive; install/, contrib/, plugins/ and skills/ are not scanned, so a
    # function used only there must be allowlisted.
    local allow=" " dead="" f n files=("$ROOT/cctrl" "${_RT_FILES[@]}")
    [[ -d "$ROOT/lib" ]] && files+=("$ROOT/lib")
    [[ -d "$ROOT/hooks" ]] && files+=("$ROOT/hooks")
    [[ -d "$ROOT/completions" ]] && files+=("$ROOT/completions")
    while IFS= read -r f; do
        [[ "$allow" == *" $f "* ]] && continue
        n="$(grep -rwo -- "$f" "${files[@]}" 2>/dev/null | wc -l | tr -d ' ')"
        [[ "$n" -gt 1 ]] || dead+="$f"$'\n'
    done < <(grep -oE '^[A-Za-z_][A-Za-z0-9_]*\(\) \{' "$ROOT/cctrl" | sed 's/() {$//' | sort -u)
    [[ -z "$dead" ]] || fail "functions defined in cctrl but never referenced (delete them, or allowlist with a reason):
$dead"
    echo "ok: every top-level cctrl function is referenced"
}

test_runner_filter_and_list() {
    # plan 105 P3: the runner (timing, positional filter, --list, fail-fast,
    # keep-going) against a 3-test fixture built from the real runner block,
    # plus the real harness's own --list / unknown-name behaviour. The fixture
    # lines are indented so the dead-test scanner does not see them as tests.
    local d="$TMPDIR/runner-fx" fx out rc tsv
    mkdir -p "$d"
    fx="$d/fixture.sh"
    {
        printf '%s\n' 'set -euo pipefail'
        sed -n '/^# >>> test runner/,/^# <<< test runner/p' "$ROOT/tests/run-tests.sh"
        cat <<'FX'
    _RT_SELF="$0"
    fail() { echo "FAIL: $*" >&2; exit 1; }
    trap '_rt_fail_report "$?"' EXIT
    _runner_parse "$@"
    test_fx_pass() { echo "body: pass"; }
    test_fx_fail() { echo "body: before false"; false; echo "SET-E-NOT-LIVE"; }
    test_fx_after() { echo "body: after"; }
    _run_test test_fx_pass
    _run_test test_fx_fail
    _run_test test_fx_after
    _runner_finish
    echo "FULL-RUN-REACHED-END"
    _runner_report || exit 1
FX
    } > "$fx"
    [[ -n "$(sed -n '/^# >>> test runner/p' "$fx")" ]] || fail "runner block not extracted from the harness"
    local -a clean=(env -u CCTRL_TEST_ONLY -u CCTRL_TEST_NAMES -u CCTRL_TEST_KEEP_GOING -u CCTRL_TEST_TIMINGS)

    # --list: names in registry order, nothing executed, rc 0.
    rc=0; out="$("${clean[@]}" "$BASH" "$fx" --list 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "--list rc=$rc: $out"
    [[ "$out" == $'test_fx_pass\ntest_fx_fail\ntest_fx_after' ]] || fail "--list output wrong: $out"

    # Default: fail-fast. The bare `false` must abort the test (set -e live),
    # the third test never runs, and the FAIL line names the test and its rc.
    rc=0; out="$("${clean[@]}" "$BASH" "$fx" 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "fail-fast rc=$rc (want 1): $out"
    assert_contains "$out" "ok: test_fx_pass ("
    assert_contains "$out" "FAIL: test_fx_fail (rc=1,"
    assert_not_contains "$out" "SET-E-NOT-LIVE"
    assert_not_contains "$out" "body: after"
    assert_not_contains "$out" "FULL-RUN-REACHED-END"

    # Filter runs only the named tests, in registry order (not argument order),
    # skips the failing one, and does not reach the full-run tail.
    tsv="$d/timings.tsv"
    rc=0; out="$("${clean[@]}" CCTRL_TEST_TIMINGS="$tsv" "$BASH" "$fx" test_fx_after test_fx_pass 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "filter rc=$rc: $out"
    assert_not_contains "$out" "test_fx_fail"
    assert_not_contains "$out" "FULL-RUN-REACHED-END"
    [[ "${out%%body: after*}" == *"body: pass"* ]] || fail "filter ran in argument order, not registry order: $out"
    assert_contains "$out" "slowest 20"
    [[ "$(wc -l < "$tsv" | tr -d ' ')" -eq 2 ]] || fail "timings TSV should have one row per run test: $(cat "$tsv")"
    [[ "$(awk -F'\t' 'NF==3 && $1 ~ /^test_fx_/ && $2 ~ /^[0-9]+\.[0-9][0-9][0-9]$/ && $3=="ok"' "$tsv" | wc -l | tr -d ' ')" -eq 2 ]] \
        || fail "timings TSV rows are not name<TAB>seconds<TAB>ok: $(cat "$tsv")"
    # Same through CCTRL_TEST_NAMES.
    rc=0; out="$("${clean[@]}" CCTRL_TEST_NAMES="test_fx_pass" "$BASH" "$fx" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && "$out" == *"ok: test_fx_pass ("* && "$out" != *"body: after"* ]] || fail "CCTRL_TEST_NAMES filter wrong (rc=$rc): $out"

    # Unknown name: rc 64 with the near matches, before anything runs.
    rc=0; out="$("${clean[@]}" "$BASH" "$fx" test_fx_pas 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "unknown name rc=$rc (want 64): $out"
    assert_contains "$out" "unknown test name"
    assert_contains "$out" "test_fx_pass"
    assert_not_contains "$out" "body: pass"
    # A group and a test name together are refused.
    rc=0; out="$("${clean[@]}" CCTRL_TEST_ONLY=x "$BASH" "$fx" test_fx_pass 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "group+name rc=$rc (want 64): $out"

    # Empty / whitespace-only filters are refused (they would pass on zero
    # tests); newline- or tab-separated CCTRL_TEST_NAMES still select.
    rc=0; out="$("${clean[@]}" "$BASH" "$fx" '' 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "empty name rc=$rc (want 64): $out"
    rc=0; out="$("${clean[@]}" CCTRL_TEST_NAMES=" " "$BASH" "$fx" 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "blank CCTRL_TEST_NAMES rc=$rc (want 64): $out"
    rc=0; out="$("${clean[@]}" CCTRL_TEST_NAMES=$'test_fx_pass\ntest_fx_after' "$BASH" "$fx" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && "$out" == *"body: pass"* && "$out" == *"body: after"* ]] || fail "newline-separated CCTRL_TEST_NAMES wrong (rc=$rc): $out"
    assert_contains "$out" "FILTERED RUN: 2 of 3"

    # Keep-going (opt-in): the failing test is reported, the later one still
    # runs, the summary lists the failure, rc 1.
    rc=0; out="$("${clean[@]}" CCTRL_TEST_KEEP_GOING=1 "$BASH" "$fx" 2>&1)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "keep-going rc=$rc (want 1): $out"
    assert_contains "$out" "FAIL: test_fx_fail (rc=1,"
    assert_not_contains "$out" "SET-E-NOT-LIVE"
    assert_contains "$out" "ok: test_fx_after ("
    assert_contains "$out" "failed tests: test_fx_fail"

    # Isolation (P4): every test runs in its own subshell. An export, a cd, a
    # function redefinition and an EXIT trap set by one test must not leak
    # into the next, the trap fires at the end of that test, and a bare
    # `false` still aborts the test (set -e live) with the harness exiting
    # with the test's own status.
    local fx2="$d/fixture-iso.sh"
    {
        printf '%s\n' 'set -euo pipefail'
        sed -n '/^# >>> test runner/,/^# <<< test runner/p' "$ROOT/tests/run-tests.sh"
        cat <<'FX'
    _RT_SELF="$0"
    fail() { echo "FAIL: $*" >&2; exit 1; }
    trap '_rt_fail_report "$?"' EXIT
    _runner_parse "$@"
    fx_helper() { echo "helper: original"; }
    test_iso_dirty() { export FX_LEAK=1; cd /; fx_helper() { echo "helper: redefined"; }; trap 'echo "TRAP-FIRED-AT-TEST-END"' EXIT; echo "body: dirty"; }
    test_iso_clean() { [[ -z "${FX_LEAK:-}" && "$PWD" != "/" ]] || { echo "LEAKED"; return 1; }; [[ "$(fx_helper)" == "helper: original" ]] || { echo "LEAKED-FN"; return 1; }; echo "body: clean"; }
    test_iso_status() { echo "body: status"; ( exit 7 ); echo "SET-E-NOT-LIVE-7"; }
    test_iso_never() { echo "body: never"; }
    _run_test test_iso_dirty
    _run_test test_iso_clean
    _run_test test_iso_status
    _run_test test_iso_never
FX
    } > "$fx2"
    rc=0; out="$("${clean[@]}" "$BASH" "$fx2" 2>&1)" || rc=$?
    assert_contains "$out" "TRAP-FIRED-AT-TEST-END"
    assert_contains "$out" "ok: test_iso_clean ("
    assert_not_contains "$out" "LEAKED"
    [[ "$rc" -eq 7 ]] || fail "isolation fixture should exit with the failing test's status 7, got $rc: $out"
    assert_contains "$out" "FAIL: test_iso_status (rc=7,"
    assert_not_contains "$out" "SET-E-NOT-LIVE-7"
    assert_not_contains "$out" "body: never"

    # The real harness: --list is the registry (the first entries are the
    # always-on tests, this test is in it) and an unknown name is refused with rc 64.
    rc=0; out="$("${clean[@]}" "$BASH" "$ROOT/tests/run-tests.sh" --list 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "real --list rc=$rc"
    [[ "$(printf '%s\n' "$out" | sed -n 1p)" == "test_private_tmux_shim_contract" && "$(printf '%s\n' "$out" | sed -n 2p)" == "test_tmux_default_server_is_private" ]] \
        || fail "real --list should start with the two always-on tests (shim contract, then the private-server guard)"
    grep -Fxq test_runner_filter_and_list <<<"$out" || fail "real --list does not contain this test"
    # Discovery (P4): --list is every definition minus the SKIP entries, in
    # source order, with RUN_LAST last.
    local n_def n_skip
    n_def="$(_rt_cat | grep -Ec '^test_[A-Za-z0-9_]+\(\)')"
    n_skip="$(_rt_cat | grep -c '^_rt_register SKIP ')"
    [[ "$(printf '%s\n' "$out" | grep -c '^test_')" -eq $(( n_def - n_skip )) ]] || fail "real --list should be every definition minus the $n_skip SKIP entries"
    local n_sk
    while IFS= read -r n_sk; do
        if grep -Fxq -- "$n_sk" <<<"$out"; then fail "real --list contains the SKIP-listed test $n_sk"; fi
    done < <(_rt_cat | grep '^_rt_register SKIP ' | awk '{print $3}')
    [[ "$(printf '%s\n' "$out" | tail -n 1)" == "test_tmux_sockets_left_behind" ]] || fail "real --list should end with the RUN_LAST test"
    [[ "$(printf '%s\n' "$out" | grep -c '^test_')" -gt 400 ]] || fail "real --list has too few tests"
    rc=0; out="$("${clean[@]}" "$BASH" "$ROOT/tests/run-tests.sh" test_no_such_test_zz 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "real unknown name rc=$rc (want 64)"
    echo "ok: runner filter, --list, fail-fast, keep-going and live set -e work"
}

_helper_census_fixture() {
    # plan 106 P1: fixture ps tables only; never the live process table.
    local d="$1"
    local pl="PLAN""TED"   # assembled at runtime: no secret-shaped literal in the tree
    HC_NEEDLES=("${pl}-SECRET-123" "sk-${pl}" "${pl}PW" "${pl}-COMM" "${pl}3")
    mkdir -p "$d"
    cat > "$d/ps.txt" <<'E'
  100     1 2000000 /usr/local/bin/codex
  200     1 3000 /usr/local/bin/codex
  300     1 400000 /Users/x/.local/bin/claude
  400     1 100 /usr/sbin/cron
  500   100 1 /bin/zombie-thing
  not a row
E
    local i
    for i in $(seq 1 40); do
        echo "  $((1000 + i))   100 600000 /opt/my tools/mcp-server-$((i % 3))" >> "$d/ps.txt"
    done
    echo "  1500  1001 50000 /bin/sh" >> "$d/ps.txt"
    echo "  600     1 90000 /usr/local/bin/codex" >> "$d/ps.txt"
    for i in $(seq 1 400); do echo "  $((3000 + i))   600 100 /usr/bin/small-helper" >> "$d/ps.txt"; done
    echo "  700     1 100 /usr/bin/node /opt/x.js --token=${pl}-COMM-SECRET" >> "$d/ps.txt"
    echo "  701     600 100 ${pl}-COMM=oops" >> "$d/ps.txt"
    for i in $(seq 1 18); do printf '[mcp_servers.srv%s]\ncommand = "x"\n' "$i" >> "$d/codex-config.toml"; done
    echo "  301   300 40000 /usr/bin/node" >> "$d/ps.txt"
    echo "  201   200 40000 /usr/bin/node" >> "$d/ps.txt"
    printf '100 /usr/local/bin/codex app-server --remote-control --token=%s-SECRET-123 --api-key sk-%s\n200 codex --api-key=sk-%s2 https://user:%sPW@example.com\n600 codex app-server\n300 claude KEY=%s3\n' "$pl" "$pl" "$pl" "$pl" "$pl" > "$d/args.txt"
    printf '1 TMUX--ignored\n200 TMUX--demo--1\n' > "$d/panes.txt"
}

test_helper_census() {
    local d="$TMPDIR/helper-census" out rc=0 j
    _helper_census_fixture "$d"
    out="$(CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers 2>&1)" || rc=$?
    [[ $rc -eq 0 ]] || fail "helpers rc=$rc: $out"
    [[ "$out" == *"codex app-server (remote-control)"* ]] || fail "app-server label missing: $out"
    [[ "$out" == *"codex tui"* && "$out" == *"claude"* && "$out" == *"TMUX--demo--1"* ]] || fail "tui/claude/session rows missing: $out"
    [[ "$out" == *"FLAGGED pid 100"* ]] || fail "app-server not flagged: $out"
    [[ "$out" != *"cron"* ]] || fail "unrelated process leaked: $out"
    [[ "$out" == *"mcp-server-"* ]] || fail "spaces in comm path broke parsing: $out"
    [[ "$out" == *"cctrl does not reap helpers"* ]] || fail "reap sentence missing"
    j="$(CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers --json 2>&1)" || fail "helpers --json failed"
    [[ "$(jq -r '[.owners[]|select(.pid==100)][0]|"\(.direct_children) \(.label)"' <<< "$j")" == "41 codex app-server (remote-control)" ]] || fail "app-server counts wrong: $j"
    [[ "$(jq -r '.summary.owners' <<< "$j")" == "4" ]] || fail "owner count wrong"
    [[ "$(jq -r '[.owners[]|select(.pid==100)][0]|"\(.per_set) \(.est_sets) \(.flagged)"' <<< "$j")" == "18 2 true" ]] || fail "per_set/est_sets/memory flag wrong (18-server config)"
    [[ "$(jq -r '[.owners[]|select(.pid==600)][0]|"\(.flagged) \(.est_sets)"' <<< "$j")" == "true 22" ]] || fail "sets-only flag wrong"
    # --warn-sets lowered so the 40-helper owner is flagged whatever the per-set estimate
    rc=0; CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers --check --warn-sets 0 >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 1 ]] || fail "--check should exit 1 when flagged, got $rc"
    rc=0; CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers --check --warn-sets 9999 --warn-gb 9999 >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 0 ]] || fail "--check should exit 0 when nothing flagged, got $rc"
    # planted secrets in args never reach text or json output
    local needle
    for needle in "${HC_NEEDLES[@]}"; do
        grep -qF -- "$needle" "$d/args.txt" "$d/ps.txt" 2>/dev/null || fail "fixture lost its planted value $needle (test would prove nothing)"
        [[ "$out$j" != *"$needle"* ]] || fail "planted secret $needle leaked into output"
    done
    [[ "$out$j" != *example.com* ]] || fail "credential URL leaked into output"
    # empty / failed ps: exit 69, no traceback
    : > "$d/ps.txt"
    out="$(CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers 2>&1)" && rc=0 || rc=$?
    [[ $rc -eq 69 && "$out" != *Traceback* ]] || fail "empty ps: want rc 69 without traceback, got $rc: $out"
    printf 'garbage\n\x00\xff binary\n' > "$d/ps.txt"
    out="$(CCTRL_HELPERS_FIXTURE_DIR="$d" "$ROOT/cctrl" helpers --json 2>&1)" && rc=0 || rc=$?
    [[ $rc -eq 69 && "$out" != *Traceback* ]] || fail "odd ps: want rc 69 without traceback, got $rc: $out"
    rc=0; "$ROOT/cctrl" helpers --bogus >/dev/null 2>&1 || rc=$?
    [[ $rc -eq 64 ]] || fail "bad flag should exit 64, got $rc"
    echo "ok: helper census counts, labels, flags, redaction, soft failure"
}
