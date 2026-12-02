# shellcheck shell=bash

# --- plan 030: unsent-draft detector must fire on the real ❯ (U+276F) glyph ---
# The detector anchored on ASCII '>' but Claude Code's input line begins with
# '❯', so it never fired on a real pane. These tests exercise the fixed detector
# against fixtures MODELED ON real `tmux capture-pane` output (committed under
# tests/fixtures/), through the pure function, the rich-state path, and the
# autoheal safety gate.
test_session_pane_has_draft_glyph_fixtures() {
    # Unit test: source the pure detector out of cctrl and assert it against the
    # committed real-pane fixtures. A draft line beginning with '❯' (and the
    # legacy ASCII '>') must be detected; an empty box showing only placeholder /
    # hint text must NOT be — the glyph-independent exclusion filter still holds.
    local fn="$TMPDIR/pane-draft-fn.sh" SCRIPT_DIR="$ROOT"
    awk '/^_session_pane_has_draft\(\) \{/,/^}/' "$ROOT/cctrl" > "$fn"
    # shellcheck source=/dev/null
    source "$fn"

    local fx="$ROOT/tests/fixtures"
    # (a) real ❯ draft pane → detected.
    _session_pane_has_draft "$(cat "$fx/pane-draft.txt")" \
        || fail "expected ❯ (U+276F) draft fixture to be detected as a draft"
    # legacy ASCII '>' form → still detected (no regression).
    _session_pane_has_draft "> commit the plans" \
        || fail "expected ASCII '>' draft to remain detected"
    # (b) empty box with placeholder/hint text → NOT a draft.
    ! _session_pane_has_draft "$(cat "$fx/pane-empty-hint.txt")" \
        || fail "expected empty/hint fixture to NOT read as a draft"
    # A bare placeholder line under the ❯ glyph is excluded too.
    ! _session_pane_has_draft '❯ Try "write a test for the parser"' \
        || fail "expected ❯ placeholder 'Try ...' line to be excluded"
    # Plan 073: Claude Code's predicted next prompt is dimmed ghost text in an
    # EMPTY composer (the exact bytes it draws: ❯, U+00A0, SGR 2 … SGR 0).
    ! _session_pane_has_draft "$(cat "$fx/pane-ghost-suggestion.txt")" \
        || fail "dimmed ghost suggestion was read as an unsent draft"
    ! _session_pane_has_draft $'\xe2\x9d\xaf\xc2\xa0\e[7my\e[27m\e[2meah clean up the scaffolded project\e[0m' \
        || fail "ghost suggestion under a reverse-video cursor was read as a draft"
    _session_pane_has_draft $'\xe2\x9d\xaf\xc2\xa0fix the tests\e[7m \e[27m' \
        || fail "typed text in an escaped capture was not detected as a draft"
    _session_pane_has_draft $'\xe2\x9d\xaf\xc2\xa0\e[2myeah\e[0m\e[38;5;231m and more\e[39m' \
        || fail "typed text after ghost text was not detected as a draft"
    # Review P2: hint words inside a typed draft don't make it a placeholder.
    _session_pane_has_draft '❯ check lib/ for the retry bug' \
        || fail "a draft containing 'lib/ for' was read as a placeholder"
    _session_pane_has_draft '❯ list the for commands we support' \
        || fail "a draft containing 'for commands' was read as a placeholder"
    # Review P3: colon SGR sub-parameters and OSC 8 links ended by ST.
    ! _session_pane_has_draft $'\xe2\x9d\xaf\xc2\xa0\e[2;4:3myeah clean up\e[0m' \
        || fail "ghost text with a colon SGR code was read as a draft"
    ! _session_pane_has_draft $'\e]8;;https://example.com\e\\link\e]8;;\e\\\n\xe2\x9d\xaf\xc2\xa0\e[2mghost\e[0m' \
        || fail "an OSC 8 link ended by ST broke ghost-text parsing"
    # A failing detector is neither "draft" (0) nor "no draft" (1).
    local rc=0
    SCRIPT_DIR="$TMPDIR/no-such-cctrl" _session_pane_has_draft '❯ hi' || rc=$?
    (( rc > 1 )) || fail "a failing draft detector returned $rc instead of an unverifiable status"
    # Only the last prompt line is the composer: a submitted "❯ yes" in the
    # transcript above an empty composer is not a draft (seen live 2026-09-27).
    ! _session_pane_has_draft $'\e[38;5;239m\e[48;5;237m\xe2\x9d\xaf \e[38;5;231myes\e[39m\n  answer text\n\e[39m\xe2\x9d\xaf\xc2\xa0' \
        || fail "a submitted transcript line above an empty composer was read as a draft"
    echo "ok: _session_pane_has_draft fires on ❯ and > drafts, ignores hint text and dimmed ghost suggestions"
}

test_session_rich_state_detects_glyph_draft() {
    # A pane holding a real ❯ (U+276F) input line must surface as unsent-draft
    # through the full `session ls` rich-state path — proving the glyph fix
    # reaches the fleet view, not just the unit detector.
    local bin="$TMPDIR/glyphdraft-bin" sdir="$TMPDIR/glyphdraft-sessions"
    mkdir -p "$bin" "$sdir"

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
        echo 9310; exit 0;;
    display-message) echo 0; exit 0;;
    display) echo 0; exit 0;;
    capture-pane) cat "$DRAFT_FIXTURE"; exit 0;;
    show-option) echo 1; exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"

    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
    *9310*) echo "claude"; exit 0;;
esac
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"

    cat > "$sdir/9310.json" <<'JSON'
{"pid":9310,"sessionId":"glyphdraft-uuid","status":"idle"}
JSON

    local out state
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        DRAFT_FIXTURE="$ROOT/tests/fixtures/pane-draft.txt" \
        TMUX_FAKE_SESSIONS="TMUX--glyphdraft" "$ROOT/cctrl" session ls --json)"
    state="$(printf '%s' "$out" | jq -r '.[0].state')"
    [[ "$state" == "unsent-draft" ]] \
        || fail "expected ❯ draft pane to surface as unsent-draft; got: $state"
    # An empty composer showing only the dimmed ghost suggestion is not a draft.
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        DRAFT_FIXTURE="$ROOT/tests/fixtures/pane-ghost-suggestion.txt" \
        TMUX_FAKE_SESSIONS="TMUX--glyphdraft" "$ROOT/cctrl" session ls --json)"
    state="$(printf '%s' "$out" | jq -r '.[0].state')"
    [[ "$state" != "unsent-draft" ]] || fail "dimmed ghost suggestion surfaced as unsent-draft in session ls"

    # Plan 086: a wrapped/multi-line draft whose first composer line is empty
    # still surfaces as unsent-draft through the full rich-state path.
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        DRAFT_FIXTURE="$ROOT/tests/fixtures/pane-draft-multiline.txt" \
        TMUX_FAKE_SESSIONS="TMUX--glyphdraft" "$ROOT/cctrl" session ls --json)"
    state="$(printf '%s' "$out" | jq -r '.[0].state')"
    [[ "$state" == "unsent-draft" ]] \
        || fail "expected a multi-line draft with an empty first composer line to surface as unsent-draft; got: $state"

    # Plan 086: a bash-mode "!" prompt with an older submitted "❯ ..." line
    # still visible in scrollback must NOT surface as unsent-draft — the
    # detector's "no composer found" (rc=2) falls through to the base state,
    # same as any other rc it doesn't recognize as a draft.
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        DRAFT_FIXTURE="$ROOT/tests/fixtures/pane-bashmode-with-history.txt" \
        TMUX_FAKE_SESSIONS="TMUX--glyphdraft" "$ROOT/cctrl" session ls --json)"
    state="$(printf '%s' "$out" | jq -r '.[0].state')"
    [[ "$state" == "idle" ]] \
        || fail "expected a glyph-less bash-mode composer with older scrollback to keep the base 'idle' state; got: $state"

    echo "ok: rich-state surfaces a ❯ (U+276F) input line as unsent-draft, but not a dimmed ghost suggestion"
}

test_session_autoheal_skips_glyph_draft() {
    # SAFETY GATE (plan 030): a dead bridge whose input line holds a real ❯
    # (U+276F) draft must be SKIPPED — /rc begins with C-u, which would erase it.
    # Before the glyph fix this gate never fired against a real pane, so the
    # scheduled C-u ran unguarded. Proven here against the real-pane fixture.
    local bin="$TMPDIR/ah-glyph-bin" sdir="$TMPDIR/ah-glyph-sessions"
    local rlog="$TMPDIR/ah-glyph-repair.log" hlog="$TMPDIR/ah-glyph-heal.log"
    _autoheal_fixture "$bin" "$sdir" "idle"
    : > "$rlog"

    local out
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE="$(cat "$ROOT/tests/fixtures/pane-draft.txt")" \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"action": "skipped"'
    assert_contains "$out" '"reason": "unsent-draft"'
    [[ -s "$rlog" ]] && fail "❯ draft session must NOT be repaired (repair log non-empty)"
    assert_contains "$(cat "$hlog")" "skipped TMUX--ms--portal (unsent-draft)"

    # Plan 073: if the draft detector itself fails, the gate fails closed —
    # it can't confirm the input line is empty, so it never sends C-u.
    local brokebin="$TMPDIR/ah-glyph-brokeperl"
    mkdir -p "$brokebin"
    printf '#!/usr/bin/env bash
exit 2
' > "$brokebin/perl"; chmod +x "$brokebin/perl"
    : > "$rlog"
    out="$(PATH="$brokebin:$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE="$(cat "$ROOT/tests/fixtures/pane-empty-hint.txt")" \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"reason": "unverifiable-input"'
    [[ -s "$rlog" ]] && fail "autoheal repaired a session although the draft detector failed"

    # Plan 086: a real "no composer found" pane (bash-mode "!" prompt, an
    # older submitted "❯ ..." line still in scrollback) must fail closed the
    # same way, via rc=2 rather than a broken detector.
    : > "$rlog"
    out="$(PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" \
        TMUX_FAKE_SESSIONS="TMUX--ms--portal" TMUX_FAKE_PANE_PID=4242 \
        TMUX_FAKE_CAPTURE_PANE="$(cat "$ROOT/tests/fixtures/pane-bashmode-with-history.txt")" \
        CCTRL_AUTOHEAL_LOG="$hlog" CCTRL_AUTOHEAL_REPAIR_LOG="$rlog" \
        "$ROOT/cctrl" session autoheal --json)"
    assert_contains "$out" '"action": "skipped"'
    assert_contains "$out" '"reason": "unverifiable-input"'
    [[ -s "$rlog" ]] && fail "autoheal repaired a session with no composer found (bash-mode prompt)"

    echo "ok: autoheal safety gate skips a ❯ (U+276F) real-pane draft and fails closed when the detector fails or finds no composer"
}

# --- plan 086: draft detector follow-ups from the 073 re-review ---
# Fixtures below are real `tmux capture-pane -e` output harvested from a live
# Claude Code v2.1.281 pane (see docs/plans/086), not hand-crafted: the plain
# dash-divider composer style, a wrapped long line, a newline-then-type
# multi-line draft whose first composer line is empty, and a bash-mode "!"
# prompt with a real submitted "❯ ..." line still visible higher in
# scrollback (the exact shape that used to misreport as a draft).
test_pane_draft_plan086_followups() {
    local fn="$TMPDIR/pane-draft-fn086.sh" SCRIPT_DIR="$ROOT"
    awk '/^_session_pane_has_draft\(\) \{/,/^}/' "$ROOT/cctrl" > "$fn"
    # shellcheck source=/dev/null
    source "$fn"
    local fx="$ROOT/tests/fixtures"

    # Wrapped/multi-line drafts (requirement 1): every composer line up to the
    # bottom border is judged, not just the first.
    _session_pane_has_draft "$(cat "$fx/pane-draft-wrapped.txt")" \
        || fail "a long wrapped composer line was not detected as a draft"
    # Eng-review regression (border-pair scoping): when the capture window
    # cuts off the composer's TOP border (only the bottom border and footer
    # remain in view), the single-border fallback must still find the draft
    # on the side that actually holds a glyph line, not blindly assume
    # "after the border" (that used to mean the footer here, losing the draft).
    _session_pane_has_draft "$(cat "$fx/pane-draft-wrapped-truncated-top.txt")" \
        || fail "a draft was missed when its composer's top border scrolled out of the capture window"
    _session_pane_has_draft "$(cat "$fx/pane-draft-multiline.txt")" \
        || fail "a draft whose first composer line is empty but a wrapped continuation line holds real text was not detected"

    # "no composer found" gets its own exit code (requirement 2), distinct
    # from both draft (0) and empty composer (1): a bash-mode "!" prompt with
    # an older submitted "❯ ..." line still in scrollback above it must not
    # be misread as a live draft just because it's the last glyph line seen.
    local rc=0
    _session_pane_has_draft "$(cat "$fx/pane-bashmode-with-history.txt")" || rc=$?
    (( rc == 2 )) || fail "expected 'no composer found' (rc=2) for a bash-mode prompt with older scrollback; got rc=$rc"

    # A draft whose entire typed content is the single character '>' or '|'
    # must still be detected — neither is border/whitespace filler once it is
    # the composer's own typed text, not the box's own drawing.
    _session_pane_has_draft $'\xe2\x9d\xaf >' \
        || fail "a draft consisting only of '>' was not detected"
    _session_pane_has_draft $'\xe2\x9d\xaf |' \
        || fail "a draft consisting only of '|' was not detected"

    # requirement 5: the hint-word fallback only fires on a composer line with
    # NO escape sequences at all. An escaped capture already excludes a real
    # dimmed placeholder by dimness, so real typed text starting with "Try "
    # must not be excluded just because some (non-dim) SGR appears on the
    # line.
    _session_pane_has_draft $'\xe2\x9d\xaf \e[38;5;231mTry "foo" as the new name\e[39m' \
        || fail "escaped typed text starting with 'Try ' was misread as the placeholder"
    # Plain capture (no SGR at all): the hint-word fallback still applies and
    # this remains a known, accepted limitation (073 review) — not exercised
    # by either production caller, which always pass an escaped capture.
    ! _session_pane_has_draft '❯ Try "foo" as the new name' \
        || fail "plain-capture 'Try ' hint fallback regressed (should still exclude, by design)"

    # requirement 3: verified live against a real Claude Code v2.1.281 pane
    # (docs/plans/086) that the "[Pasted text #N +M lines]" placeholder is
    # drawn in the default foreground, not dim — so it already reads as a
    # draft with no detector change needed. Pinned here against the real
    # captured bytes so a future rendering change would be caught.
    _session_pane_has_draft "$(cat "$fx/pane-pasted-text.txt")" \
        || fail "the '[Pasted text ...]' placeholder was not detected as a draft"

    echo "ok: plan 086 draft-detector follow-ups (multi-line, >/| content, no-composer exit code, hint/SGR gating, pasted-text placeholder)"
}

# --- plan 086 hotfix: single-border fallback misread an empty composer as a
# draft when its top edge is a plain-dash divider carrying a title (tmux's
# own pane-border-status line, e.g. "── portal: resume from handoff ... ──"),
# because that line isn't ALL border-drawing characters so only the bottom
# divider registered as a border. The single-border fallback then scoped the
# composer from index 0 (the FIRST glyph line anywhere in the whole captured
# scrollback) through the border, instead of the LAST glyph line immediately
# above it, so real conversation text in between read as "typed" content.
# Found live 2026-09-29: 3 idle fleet sessions showed as unsent-draft.
test_pane_draft_plan086_hotfix_titled_divider() {
    local fn="$TMPDIR/pane-draft-fn086hotfix.sh" SCRIPT_DIR="$ROOT"
    awk '/^_session_pane_has_draft\(\) \{/,/^}/' "$ROOT/cctrl" > "$fn"
    # shellcheck source=/dev/null
    source "$fn"
    local fx="$ROOT/tests/fixtures"

    ! _session_pane_has_draft "$(cat "$fx/pane-draft-titled-divider-empty.txt")" \
        || fail "an empty composer (❯ + NBSP only) under a titled top divider was read as a draft"
    ! _session_pane_has_draft "$(cat "$fx/pane-draft-titled-divider-ghost.txt")" \
        || fail "a dimmed ghost suggestion under a titled top divider was read as a draft"

    echo "ok: plan 086 hotfix — single-border fallback uses the last glyph line, not the first, so a titled top divider doesn't misread scrollback as a draft"
}

test_strip_sgr_shared_regex() {
    # requirement 4: _strip_sgr and lib/pane_draft.pl share one escape regex
    # (lib/ansi_escape.pl, plan 086). Probe _strip_sgr with the same
    # colon-SGR-subparameter and ST-terminated-OSC shapes plan 073 hardened
    # pane_draft.pl against, so the two can't silently drift apart again.
    # shellcheck disable=SC2034 # read by _strip_sgr, which is sourced from cctrl
    local fn="$TMPDIR/strip-sgr-fn086.sh" SCRIPT_DIR="$ROOT"
    awk '/^_strip_sgr\(\) \{/,/^}/' "$ROOT/cctrl" > "$fn"
    # shellcheck source=/dev/null
    source "$fn"

    local out
    out="$(_strip_sgr $'\e[2;4:3myeah\e[0m plain text')"
    [[ "$out" == "yeah plain text" ]] \
        || fail "_strip_sgr did not strip a colon-SGR-subparameter sequence; got: $out"
    out="$(_strip_sgr $'\e]8;;https://example.com\e\\link\e]8;;\e\\ trailing')"
    [[ "$out" == "link trailing" ]] \
        || fail "_strip_sgr did not strip an ST-terminated OSC 8 link; got: $out"
    echo "ok: _strip_sgr shares lib/pane_draft.pl's escape regex (colon SGR sub-params, ST-terminated OSC)"
}

test_needs_me_digest() {
    # needs-me (plan 022) diffs each session's rich STATE (plan 016) against a
    # snapshot from the previous run and reports only sessions that NEWLY entered
    # an attention state. Reuses the plan 016 fixture machinery (fake tmux +
    # per-pid session files + transcript tails). Snapshot path is test-overridden.
    local bin="$TMPDIR/needbin" sdir="$TMPDIR/need-sessions" pdir="$TMPDIR/need-projects"
    local snap="$TMPDIR/need-snapshot.json"
    mkdir -p "$bin" "$sdir" "$pdir/some-proj"
    rm -f "$snap"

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
            TMUX--needwait) echo 9301;;
            TMUX--trans)    echo 9302;;
            *) echo 93999;;
        esac
        exit 0;;
    display-message) echo 0; exit 0;;
    display) echo 0; exit 0;;
    capture-pane) exit 0;;
    show-option) echo 1; exit 0;;
    *) exit 0;;
esac
SH
    chmod +x "$bin/tmux"

    cat > "$bin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in *9301*|*9302*) echo "claude"; exit 0;; esac
exec /bin/ps "$@"
SH
    chmod +x "$bin/ps"

    # Both sessions idle at the status level; the rich state is refined by the
    # transcript tail. needwait always resolves to waiting-input; trans starts
    # with no transcript (bare idle) and gains an assistant-question before run 2.
    cat > "$sdir/9301.json" <<'JSON'
{"pid":9301,"sessionId":"needwait-uuid","status":"idle"}
JSON
    cat > "$sdir/9302.json" <<'JSON'
{"pid":9302,"sessionId":"trans-uuid","status":"idle"}
JSON
    {
        jq -cn '{type:"user",message:{role:"user",content:"run the migration"}}'
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"Do you want me to proceed now?"}]}}'
    } > "$pdir/some-proj/needwait-uuid.jsonl"

    local sessions="TMUX--needwait TMUX--trans"
    run_needs_me() {
        PATH="$bin:$PATH" CCTRL_CLAUDE_SESSIONS_DIR="$sdir" CCTRL_CLAUDE_PROJECTS_DIR="$pdir" \
            CCTRL_NEEDS_ME_SNAPSHOT="$snap" TMUX_FAKE_SESSIONS="$sessions" "$ROOT/cctrl" needs-me "$@"
    }

    # (c) First run, no prior snapshot: reports current attention-state sessions
    # (needwait) as new, without error. (d) writes the snapshot file.
    local run1
    run1="$(run_needs_me)"
    assert_contains "$run1" "TMUX--needwait"
    assert_contains "$run1" "waiting-input"
    [[ -f "$snap" ]] || fail "expected needs-me to write a snapshot file"
    # trans (bare idle) is not an attention state, so it is not flagged.
    assert_not_contains "$run1" "TMUX--trans"
    # Snapshot records the full current state of every session for the next diff.
    [[ "$(jq -r '."TMUX--needwait"' "$snap")" == "waiting-input" ]] \
        || fail "snapshot should record needwait=waiting-input; got: $(cat "$snap")"
    [[ "$(jq -r '."TMUX--trans"' "$snap")" == "idle" ]] \
        || fail "snapshot should record trans=idle; got: $(cat "$snap")"

    # Now flip trans idle→waiting-input by giving it an assistant-question tail.
    {
        jq -cn '{type:"user",message:{role:"user",content:"which option?"}}'
        jq -cn '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:"Which approach do you prefer?"}]}}'
    } > "$pdir/some-proj/trans-uuid.jsonl"

    # (a) needwait was already waiting-input in the snapshot → NOT re-flagged.
    # (b) trans transitioned idle→waiting-input → reported with from/to states.
    local run2
    run2="$(run_needs_me --json)"
    local names
    names="$(printf '%s' "$run2" | jq -c 'map(.name) | sort')"
    [[ "$names" == '["TMUX--trans"]' ]] \
        || fail "expected only the newly-transitioned session; got: $names"
    [[ "$(printf '%s' "$run2" | jq -r '.[0].from_state')" == "idle" ]] \
        || fail "expected from_state idle; got: $(printf '%s' "$run2" | jq -r '.[0].from_state')"
    [[ "$(printf '%s' "$run2" | jq -r '.[0].to_state')" == "waiting-input" ]] \
        || fail "expected to_state waiting-input; got: $(printf '%s' "$run2" | jq -r '.[0].to_state')"
    printf '%s' "$run2" | jq -e '.[0] | has("last_active")' >/dev/null \
        || fail "expected --json entry to carry last_active"

    # (a, continued) A third run with no further changes flags nothing — both
    # sessions are already waiting-input in the snapshot.
    local run3
    run3="$(run_needs_me --json)"
    [[ "$(printf '%s' "$run3" | jq 'length')" == "0" ]] \
        || fail "expected no new attention transitions on a stable run; got: $run3"

    echo "ok: needs-me flags only newly-attention sessions, diffs a snapshot, first-run safe"
}

test_peer_registry_manual_alias_and_identity() {
    local data="$TMPDIR/peer-manual-data"
    local project="$TMPDIR/comet-automation"
    mkdir -p "$project"

    local out
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet \
        --dir "$project" --agent codex --purpose "PiKVM automation work" \
        --capability polling)"
    assert_contains "$out" "Registered peer"
    assert_contains "$(cat "$data/peers.json")" '"comet"'
    assert_contains "$(cat "$data/peers.json")" '"dir": "'"$project"'"'

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet comet-agent)"
    assert_contains "$out" "Added alias"

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ls --json)"
    assert_contains "$out" '"name": "comet"'
    assert_contains "$out" '"purpose": "PiKVM automation work"'
    assert_contains "$out" '"polling"'

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer resolve comet-agent --json)"
    assert_contains "$out" '"name": "comet"'
    assert_contains "$out" '"source": "manual"'

    out="$(CCTRL_DATA_DIR="$data" CCTRL_PEER=comet "$ROOT/cctrl" peer whoami --json)"
    assert_contains "$out" '"name": "comet"'

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer unregister comet)"
    assert_contains "$out" "Unregistered peer"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ls --json)"
    assert_not_contains "$out" '"name": "comet"'
}

test_peer_derived_tmux_and_shadowing() {
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local data="$TMPDIR/peer-derived-data"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"review stale session cleanup","created_at":"2026-06-11T10:00:00Z"}
JSON

    local out
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ls --json)"
    assert_contains "$out" '"name": "demo"'
    assert_contains "$out" '"source": "derived"'
    assert_contains "$out" '"session": "demo"'
    assert_contains "$out" '"tmux_target": "demo"'
    assert_contains "$out" '"purpose": "review stale session cleanup"'

    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer resolve demo --json)"
    assert_contains "$out" '"capabilities": ['
    assert_contains "$out" '"tmux"'

    cat > "$CCTRL_SESSION_METADATA_DIR/bootstrap.json" <<'JSON'
{"purpose":"bootstrapping peer","created_at":"2026-06-11T10:00:00Z","peer":"rover","cctrl_managed":true}
JSON
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" TMUX_FAKE_SESSIONS="bootstrap" TMUX_FAKE_PANE_PID=99999 "$ROOT/cctrl" peer resolve rover --json)"
    assert_contains "$out" '"name": "rover"'
    assert_contains "$out" '"source": "derived"'

    local rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --alias demo 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected alias collision with derived peer to fail"
    assert_contains "$out" "collides with a live tmux peer"

    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register demo --dir /manual/demo --agent other)"
    assert_contains "$out" "Registered peer"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ls --json)"
    assert_contains "$out" '"name": "demo"'
    assert_contains "$out" '"source": "manual"'
    assert_contains "$out" '"shadows": "demo"'
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer resolve demo --json)"
    assert_contains "$out" '"dir": "/manual/demo"'
    assert_contains "$out" '"source": "manual"'

    local peer_data="$TMPDIR/peer-derived-metadata-data"
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"peer session","created_at":"2026-06-11T10:00:00Z","peer":"comet"}
JSON
    CCTRL_DATA_DIR="$peer_data" "$ROOT/cctrl" peer register comet --dir /manual/comet --agent codex --capability polling >/dev/null
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$peer_data" "$ROOT/cctrl" peer resolve comet --json)"
    assert_contains "$out" '"name": "comet"'
    assert_contains "$out" '"source": "manual"'
    assert_contains "$out" '"session": "demo"'
    assert_contains "$out" '"tmux_target": "demo"'
    assert_contains "$out" '"tmux"'
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$peer_data" "$ROOT/cctrl" peer resolve demo --json)"
    assert_contains "$out" '"name": "comet"'

    local backfill_data="$TMPDIR/peer-derived-agent-backfill-data"
    CCTRL_DATA_DIR="$backfill_data" "$ROOT/cctrl" peer register comet --dir /manual/comet >/dev/null
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$backfill_data" "$ROOT/cctrl" peer resolve comet --json)"
    assert_contains "$out" '"name": "comet"'
    assert_contains "$out" '"source": "manual"'
    assert_contains "$out" '"agent": "codex"'

    CCTRL_DATA_DIR="$peer_data" "$ROOT/cctrl" peer register demo --dir /manual/demo --agent other >/dev/null
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$peer_data" "$ROOT/cctrl" peer resolve demo --json)"
    assert_contains "$out" '"name": "demo"'
    assert_contains "$out" '"dir": "/manual/demo"'
    assert_contains "$out" '"source": "manual"'
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$peer_data" "$ROOT/cctrl" peer resolve comet --json)"
    assert_contains "$out" '"name": "comet"'
    printf '%s\n' "$out" | jq -e '(.aliases // []) | index("demo") | not' >/dev/null || fail "expected manual demo to shadow derived demo alias"

    local alias_data="$TMPDIR/peer-derived-manual-alias-data"
    local quiet_tmux_dir="$TMPDIR/quiet-tmux-bin"
    mkdir -p "$quiet_tmux_dir"
    cat > "$quiet_tmux_dir/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions) exit 0 ;;
    *) exit 1 ;;
esac
SH
    chmod +x "$quiet_tmux_dir/tmux"
    PATH="$quiet_tmux_dir:$PATH" CCTRL_DATA_DIR="$alias_data" "$ROOT/cctrl" peer register reviewer --alias demo --agent codex >/dev/null
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$alias_data" "$ROOT/cctrl" peer resolve demo --json)"
    assert_contains "$out" '"name": "reviewer"'
    assert_contains "$out" '"source": "manual"'
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$alias_data" "$ROOT/cctrl" peer resolve comet --json)"
    assert_contains "$out" '"name": "comet"'
    printf '%s\n' "$out" | jq -e '(.aliases // []) | index("demo") | not' >/dev/null || fail "expected manual demo alias to shadow derived demo alias"

    local alias_name_data="$TMPDIR/peer-derived-manual-alias-name-data"
    PATH="$quiet_tmux_dir:$PATH" CCTRL_DATA_DIR="$alias_name_data" "$ROOT/cctrl" peer register comet --alias c --agent codex >/dev/null
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"alias-name session","created_at":"2026-06-11T10:00:00Z","peer":"c"}
JSON
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$alias_name_data" "$ROOT/cctrl" peer resolve c --json)"
    assert_contains "$out" '"name": "comet"'
    assert_contains "$out" '"source": "manual"'
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$alias_name_data" "$ROOT/cctrl" peer ls --json)"
    printf '%s\n' "$out" | jq -e '[.peers[] | select(.source == "derived" and .name == "c")] | length == 0' >/dev/null || fail "expected manual alias c to shadow derived peer name c"
}

test_peer_validation_and_errors() {
    local data="$TMPDIR/peer-validation-data"
    local out rc

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bad/name 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected invalid peer name to fail"
    assert_contains "$out" "Invalid peer name"
    assert_contains "$out" "no whitespace or shell metacharacters"

    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet comet-agent >/dev/null

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register other --alias comet-agent 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected alias collision to fail"
    assert_contains "$out" "collides"

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer resolve missing --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected missing peer resolve to fail"
    assert_contains "$out" "Unknown peer"
}

test_peer_alias_derived_requires_manual_registration() {
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    local data="$TMPDIR/peer-derived-alias-data"
    local out rc=0
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"review stale session cleanup","created_at":"2026-06-11T10:00:00Z"}
JSON

    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias demo demo-agent 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected derived-only alias to fail"
    assert_contains "$out" "register this peer first"
}

test_peer_tmux_missing_still_resolves_manual() {
    local data="$TMPDIR/peer-no-tmux-data"

    local out
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register offline --agent codex --capability polling)"
    assert_contains "$out" "Registered peer"

    out="$(PATH="$(_test_path --sbin)" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ls --json)"
    assert_contains "$out" '"derived_skipped": true'
    assert_contains "$out" '"derived_skip_reason": "tmux unavailable"'
    assert_contains "$out" '"name": "offline"'

    out="$(PATH="$(_test_path --sbin)" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer resolve offline --json)"
    assert_contains "$out" '"name": "offline"'
    assert_contains "$out" '"polling"'
}

setup_mailbox_peers() {
    local data="$1"
    mkdir -p "$TMPDIR/comet" "$TMPDIR/orchestrator" "$TMPDIR/wrong-peer"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent codex >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orchestrator --dir "$TMPDIR/orchestrator" --agent codex >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register wrong-peer --dir "$TMPDIR/wrong-peer" --agent codex >/dev/null
}

setup_delivery_peers() {
    local data="$1"
    mkdir -p "$TMPDIR/comet" "$TMPDIR/orchestrator" "$TMPDIR/offline"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent codex --session TMUX--comet >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orchestrator --dir "$TMPDIR/orchestrator" --agent codex >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register offline --dir "$TMPDIR/offline" --agent codex >/dev/null
    # Plan 110: cctrl pushes only to doorbell-enabled recipients, so the
    # delivery fixtures enable the bell for the peers they deliver to. Tests
    # of the gate itself remove or narrow it (enable_delivery_bell).
    enable_delivery_bell "$data" comet orchestrator offline cq
}

# Plan 110 T0: write $data/doorbell.json enabling the bell for the named
# peers. deliver_default_roles is empty, so plain sends keep their plan-108
# behaviour (no implicit --deliver); only the push gate opens.
enable_delivery_bell() {
    local data="$1"; shift
    mkdir -p "$data"
    jq -n --args '{enabled:true, mode:"blocking", peers:$ARGS.positional, roles:[], deliver_default_roles:[], baseline_at:"2000-01-01T00:00:00Z"}' "$@" > "$data/doorbell.json"
}

# Plan 110 T0: a Claude Code session file for a fake pane pid in a scratch
# sessions dir (never ~/.claude/sessions). Args: dir pid status [socket]
# [turn]. The push readiness check is fail-closed on the transcript too, so
# the file carries a sessionId unique to dir+pid and a transcript under the
# scratch projects dir (CCTRL_CLAUDE_PROJECTS_DIR, else the suite's
# CLAUDE_CONFIG_DIR) whose last turn is: done (default, a finished answer),
# question (an assistant question: waiting for input) or none (no
# transcript at all).
write_claude_session_file() {
    local dir="$1" pid="$2" status="$3" sock="${4:-}" turn="${5:-done}" sid pdir
    mkdir -p "$dir"
    sid="fixture-$(printf '%s' "$dir/$pid" | cksum | awk '{print $1}')"
    pdir="${CCTRL_CLAUDE_PROJECTS_DIR:-${CLAUDE_CONFIG_DIR:?}/projects}/fixture"
    jq -n --arg st "$status" --arg sock "$sock" --arg pid "$pid" --arg sid "$sid" \
        '{pid:($pid|tonumber), status:$st, name:"fixture", sessionId:$sid} + (if $sock != "" then {messagingSocketPath:$sock} else {} end)' > "$dir/$pid.json"
    rm -f "$pdir/$sid.jsonl"
    case "$turn" in
        none) return 0 ;;
        question) write_claude_transcript "$pdir/$sid.jsonl" "Which option should I take?" ;;
        *) write_claude_transcript "$pdir/$sid.jsonl" "Done." ;;
    esac
}

# Plan 110 T0: a one-turn Claude transcript whose last turn is an assistant
# text message. Args: path text.
write_claude_transcript() {
    mkdir -p "$(dirname "$1")"
    jq -nc '{type:"user",message:{role:"user",content:"go"}}' > "$1"
    jq -nc --arg t "$2" '{type:"assistant",message:{role:"assistant",content:[{type:"text",text:$t}]}}' >> "$1"
}

# Shared body for the per-agent modal-detector regression tests. Asserts that a
# real approval modal DEFERS delivery (no paste) while benign output that merely
# resembles one still NUDGES (pastes + submits). The two callers differ only in
# peer/session and the modal/benign pane fixtures.
assert_modal_detection() {
    local data="$1" log="$2" peer="$3" session="$4" modal_pane="$5" benign_pane="$6"
    local out
    # (a) A real modal must DEFER: message stays queued, nothing is pasted.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send "$peer" --from orchestrator --json -- "hold for modal" >/dev/null
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="$session" TMUX_FAKE_CAPTURE_PANE="$modal_pane" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver "$peer" --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "deferred" and .results[0].reason == "modal prompt visible"' >/dev/null || fail "expected real $peer modal to defer"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    # (b) Benign output with no real modal marker must NOT defer — it nudges.
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="$session" TMUX_FAKE_CAPTURE_PANE="$benign_pane" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:05Z" "$ROOT/cctrl" peer deliver "$peer" --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "nudged" and .results[0].submitted == true' >/dev/null || fail "expected benign $peer output (no modal marker) to nudge, not defer"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-nudge-$peer-"
    assert_contains "$(cat "$log")" "send-keys -t =$session: Enter"
}

mark_message_delivered() {
    local file="$1" id="$2"
    jq -c --arg id "$id" '
        if .id == $id then
            .status = "delivered"
            | .updated_at = "2026-06-13T00:00:00Z"
            | .delivered_at = "2026-06-13T00:00:00Z"
            | .history = ((.history // []) + [{at:"2026-06-13T00:00:00Z", status:"delivered", by:"comet"}])
        else . end
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}

test_peer_mailbox_send_list_show() {
    local data="$TMPDIR/mailbox-send-data"
    setup_mailbox_peers "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet halley >/dev/null

    local out id alias_id inbox outbox shown
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --subject "Check" --json -- "Please check XYZ")"
    assert_contains "$out" '"status": "queued"'
    assert_contains "$out" '"body": "Please check XYZ"'
    id="$(printf '%s\n' "$out" | jq -r '.id')"
    [[ "$id" == msg_* ]] || fail "expected stable msg_ id, got $id"
    assert_contains "$(cat "$data/messages.jsonl")" '"status":"queued"'

    inbox="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer inbox --as comet --json)"
    assert_contains "$inbox" '"to": "comet"'
    assert_contains "$inbox" '"status": "queued"'

    outbox="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer outbox --as orchestrator --json)"
    assert_contains "$outbox" '"from": "orchestrator"'
    assert_contains "$outbox" "$id"

    shown="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json)"
    assert_contains "$shown" '"subject": "Check"'
    assert_contains "$shown" '"nudge_count": 0'
    assert_contains "$shown" '"last_nudge_error": null'

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send halley --from orchestrator --json -- "via alias")"
    printf '%s\n' "$out" | jq -e '.to == "comet"' >/dev/null || fail "expected peer send to canonicalize recipient aliases"
    alias_id="$(printf '%s\n' "$out" | jq -r '.id')"
    inbox="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer inbox --as comet --json)"
    assert_contains "$inbox" "$alias_id"
    assert_contains "$inbox" '"body": "via alias"'
}

test_peer_sender_snapshot() {
    # Plan 023: peer send persists an additive `sender` snapshot so a receiver
    # keeps unambiguous identity after the sender's ephemeral tmux session closes.
    local data="$TMPDIR/sender-snapshot-data"
    local quiet="$TMPDIR/quiet-tmux-bin"
    mkdir -p "$TMPDIR/comet" "$TMPDIR/orchestrator" "$quiet"
    cat > "$quiet/tmux" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "-u" ]]; then shift; fi
case "${1:-}" in
    list-sessions) exit 0 ;;
    *) exit 1 ;;
esac
SH
    chmod +x "$quiet/tmux"
    PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent codex >/dev/null
    PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orchestrator --dir "$TMPDIR/orchestrator" --agent codex --purpose "fleet orchestration" >/dev/null

    local out
    # (1) resolved manual sender: full object, label from purpose, no invented tmux_target.
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "hi")"
    printf '%s\n' "$out" | jq -e '.sender.name == "orchestrator"' >/dev/null || fail "expected sender.name == orchestrator"
    printf '%s\n' "$out" | jq -e '.sender.label == "fleet orchestration"' >/dev/null || fail "expected sender.label from purpose"
    printf '%s\n' "$out" | jq -e '.sender.agent == "codex"' >/dev/null || fail "expected sender.agent codex"
    printf '%s\n' "$out" | jq -e '.sender.host == "local"' >/dev/null || fail "expected sender.host local"
    printf '%s\n' "$out" | jq -e '(.sender | has("tmux_target")) | not' >/dev/null || fail "manual-only sender must not invent tmux_target"
    # (2) top-level `from` byte-identical (no field removed/renamed).
    printf '%s\n' "$out" | jq -e '.from == "orchestrator"' >/dev/null || fail "top-level from must be unchanged"
    printf '%s\n' "$out" | jq -e '.sender.name == .from' >/dev/null || fail "sender.name must equal canonical from"

    # (3) --from user: name + label only, no invented tmux/agent/host.
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from user --allow-unknown --json -- "hi")"
    printf '%s\n' "$out" | jq -e '.sender == {name:"user",label:"user"}' >/dev/null || fail "user sender must be name+label only"

    # (4) unresolved --allow-unknown sender: name only, still succeeds.
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send ghost --from phantom --allow-unknown --json -- "hi")"
    printf '%s\n' "$out" | jq -e '.sender == {name:"phantom"}' >/dev/null || fail "unresolved sender must carry name only"
    printf '%s\n' "$out" | jq -e '.from == "phantom"' >/dev/null || fail "from preserved for unresolved sender"

    # (5)+(7guard) legacy message without `sender` still renders, and `peer show`
    # emits NOTHING on stderr (regression pin for the .history jq join bug).
    printf '%s\n' '{"id":"msg_legacy_no_sender","from":"orchestrator","to":"comet","status":"queued","subject":"legacy","body":"old body","created_at":"2026-06-13T00:00:00Z","updated_at":"2026-06-13T00:00:00Z","delivered_at":null,"acked_at":null,"nudge_count":0,"last_nudge_at":null,"last_nudge_error":null,"history":[{"at":"2026-06-13T00:00:00Z","status":"queued","by":"orchestrator"}]}' >> "$data/messages.jsonl"
    PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show msg_legacy_no_sender 1>"$TMPDIR/legacy-show.out" 2>"$TMPDIR/legacy-show.err"
    assert_contains "$(cat "$TMPDIR/legacy-show.out")" "from: orchestrator"
    assert_contains "$(cat "$TMPDIR/legacy-show.out")" "body: old body"
    [[ -s "$TMPDIR/legacy-show.err" ]] && fail "peer show must emit nothing on stderr (join bug), got: $(cat "$TMPDIR/legacy-show.err")"

    # legacy-shape message parses without error via the sender fallback.
    printf '%s\n' '{"from":"a","to":"b"}' | jq -e '(.sender // "absent") == "absent"' >/dev/null || fail "legacy message without sender must parse"

    # (6) `sender` renders on ONE readable line in human `peer show` (not a blob).
    local sid
    sid="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "render me" | jq -r '.id')"
    # Plan 111 phase 2: recv/show/inbox carry `verification`; this sender is
    # outside any pane (unverified), so the line shows the bare `from` and no
    # label. The label line is still the renderer for mail without
    # `verification` (outbox, below).
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$sid")"
    assert_contains "$out" "  sender: orchestrator unverified (no-session, warn mode)"
    assert_not_contains "$out" "fleet orchestration"
    assert_not_contains "$out" '"tmux_target"'

    # inbox shows the label only on verified mail; outbox (no verification)
    # keeps the label, falling back to bare from.
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer inbox --as comet)"
    assert_contains "$out" "orchestrator unverified (no-session, warn mode) -> comet"
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer outbox --as orchestrator)"
    assert_contains "$out" "fleet orchestration -> comet"

    # (8a) renderer edits do not reshape whoami / resolve output.
    PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register cap --dir "$TMPDIR/comet" --agent codex --capability polling --capability review >/dev/null
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" CCTRL_PEER=cap "$ROOT/cctrl" peer whoami --json)"
    printf '%s\n' "$out" | jq -e '.name == "cap"' >/dev/null || fail "whoami --json must be unchanged"
    printf '%s\n' "$out" | jq -e '(has("sender")) | not' >/dev/null || fail "peer identity must not gain a sender key"
    out="$(PATH="$quiet:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer resolve cap)"
    assert_contains "$out" "  name: cap"
    assert_contains "$out" "  capabilities: mailbox, polling, review"
    assert_not_contains "$out" "  sender:"

    # (8) empty display_label + no purpose must fall through to name, never "".
    local empty_data="$TMPDIR/sender-empty-label-data"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"peer":"rover","display_label":"","created_at":"2026-06-11T10:00:00Z","cctrl_managed":true}
JSON
    make_fake_tmux "$TMPDIR/tmux"
    make_fake_ps "$TMPDIR/ps"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$empty_data" "$ROOT/cctrl" peer send rover --from rover --allow-unknown --json -- "hi")"
    printf '%s\n' "$out" | jq -e '.sender.label == "rover"' >/dev/null || fail "empty display_label must fall through to name"
    printf '%s\n' "$out" | jq -e '.sender.label != ""' >/dev/null || fail "sender.label must never be empty string"

    # display_label surfaces additively in `_session_list --json`.
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"demo work","display_label":"@demo","created_at":"2026-06-11T10:00:00Z","cctrl_managed":true}
JSON
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$empty_data" "$ROOT/cctrl" session ls --json)"
    assert_contains "$out" '"display_label": "@demo"'

    # (7) a peer that is BOTH manually registered AND has a live session resolves a
    # real label via the _peer_all_json merge block (not purpose//name fallback).
    local live_data="$TMPDIR/sender-live-session-data"
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"peer":"comet","display_label":"@comet","created_at":"2026-06-11T10:00:00Z","cctrl_managed":true}
JSON
    PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$live_data" "$ROOT/cctrl" peer register comet --dir /manual/comet --agent codex >/dev/null
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$live_data" "$ROOT/cctrl" peer resolve comet --json)"
    printf '%s\n' "$out" | jq -e '.source == "manual"' >/dev/null || fail "expected registered comet to merge with live demo session"
    printf '%s\n' "$out" | jq -e '.display_label == "@comet"' >/dev/null || fail "expected _peer_all_json to carry display_label from live session"
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$live_data" "$ROOT/cctrl" peer send comet --from comet --json -- "self")"
    printf '%s\n' "$out" | jq -e '.sender.label == "@comet"' >/dev/null || fail "expected sender.label to resolve display_label via _peer_all_json merge"
    printf '%s\n' "$out" | jq -e '.sender.tmux_target == "demo"' >/dev/null || fail "expected tmux_target for live-session sender"

    # Restore the SHARED session-metadata dir to a benign state. This test
    # overwrote demo.json with peer=comet; left in place, a later test whose
    # fake tmux surfaces the default "demo" session would derive a peer named
    # "comet" that merges with the manual "comet" and rewrites its session to
    # "demo" — breaking `peer deliver comet` in test_peer_deliver_tmux_nudge_lifecycle.
    # Matches the benign content the prior derived-peer tests leave behind.
    cat > "$CCTRL_SESSION_METADATA_DIR/demo.json" <<'JSON'
{"purpose":"review stale session cleanup","created_at":"2026-06-11T10:00:00Z"}
JSON
}

test_peer_mailbox_ack_authorization_and_states() {
    local data="$TMPDIR/mailbox-ack-data"
    setup_mailbox_peers "$data"

    local id out rc status
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "queued message" | jq -r '.id')"

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as comet 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected ack of queued message to fail"
    assert_contains "$out" "receive it first: cctrl peer recv --all --as"
    status="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json | jq -r '.status')"
    [[ "$status" == "queued" ]] || fail "expected queued status to remain queued"

    mark_message_delivered "$data/messages.jsonl" "$id"

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as wrong-peer 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected wrong-peer ack to fail"
    assert_contains "$out" "not addressed to 'wrong-peer'"
    status="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json | jq -r '.status')"
    [[ "$status" == "delivered" ]] || fail "expected wrong-peer ack to leave delivered state unchanged"

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as comet)"
    assert_contains "$out" "Acked message"
    status="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json | jq -r '.status')"
    [[ "$status" == "acked" ]] || fail "expected message to be acked"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as comet)"
    assert_contains "$out" "Acked message"
}

test_peer_mailbox_unknowns_and_identity() {
    local data="$TMPDIR/mailbox-unknown-data"
    mkdir -p "$TMPDIR/comet" "$TMPDIR/orchestrator"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet --dir "$TMPDIR/comet" --agent codex >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orchestrator --dir "$TMPDIR/orchestrator" --agent codex >/dev/null

    local out rc
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send missing --from orchestrator -- "hello" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected unknown recipient to fail"
    assert_contains "$out" "Unknown recipient"

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from missing -- "hello" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected unknown sender to fail"
    assert_contains "$out" "Unknown sender"

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --json -- "hello" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected JSON send without sender to fail"
    assert_contains "$out" '"code": "missing-identity"'

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send missing --from missing --allow-unknown --json -- "hello")"
    assert_contains "$out" '"unknown_peer": true'

    out="$(CCTRL_DATA_DIR="$data" CCTRL_PEER=orchestrator "$ROOT/cctrl" peer send comet --json -- "from env")"
    assert_contains "$out" '"from": "orchestrator"'
}

# Plan 116 A1 (SH-S1): this test used to be SKIPped as "hangs on macOS bash 3.2
# (flock issue)". The hang was the mkdir/shlock lock fallback, which a crashed
# holder could wedge; the link-protocol lock steals only from a dead pid, so it
# runs again. The stale lock below is the legacy directory form the old
# CCTRL_MAILBOX_LOCK_KIND=dir fallback left behind; it is still reclaimed.
test_peer_mailbox_concurrency_and_stale_lock() {
    local data="$TMPDIR/mailbox-concurrency-data"
    setup_mailbox_peers "$data"

    local delivered_id
    delivered_id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "to ack" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$delivered_id"

    local -a pids=()
    local i pid failed=0
    for i in 1 2 3 4 5 6 7 8 9 10; do
        CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "parallel $i" >/dev/null &
        pids+=("$!")
    done
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$delivered_id" --as comet >/dev/null &
    pids+=("$!")

    for pid in "${pids[@]}"; do
        wait "$pid" || failed=1
    done
    [[ "$failed" -eq 0 ]] || fail "parallel mailbox operations failed"

    jq empty "$data/messages.jsonl" >/dev/null
    local count acked_count
    count="$(jq -s 'length' "$data/messages.jsonl")"
    [[ "$count" -eq 11 ]] || fail "expected 11 mailbox records after parallel operations, got $count"
    acked_count="$(jq -s --arg id "$delivered_id" '[.[] | select(.id == $id and .status == "acked")] | length' "$data/messages.jsonl")"
    [[ "$acked_count" -eq 1 ]] || fail "expected delivered message to be acked after parallel operations"

    local stale_data="$TMPDIR/mailbox-stale-lock-data"
    mkdir -p "$stale_data/messages.jsonl.lock"
    printf '999999\n' > "$stale_data/messages.jsonl.lock/pid"
    out="$(CCTRL_MAILBOX_LOCK_KIND=dir CCTRL_DATA_DIR="$stale_data" "$ROOT/cctrl" peer send ghost --from phantom --allow-unknown --json -- "stale lock")"
    assert_contains "$out" '"status": "queued"'
    [[ ! -d "$stale_data/messages.jsonl.lock" ]] || fail "expected stale lock directory to be reclaimed and released"
}

# ── Plan 116 A1: mailbox hardening, lock-compatible ─────────────────────
#
# A1_ENV is a test-mode sandbox (A0's gate): the fault-injection and hook
# variables below bite only while it holds. Every path lives under one
# .cctrl-test-sandbox directory under $TMPDIR; nothing touches a live store.
# Run bash code with the sandbox tree's cctrl sourced (functions only).
_a1_eval() {
    local code="$1"; shift
    "${A1_ENV[@]}" CCTRL_NO_MAIN=1 "$BASH" -c 'code="$1"; shift; source "$0"; eval "$code"' "$A1_CCTRL" "$code" "$@"
}

_a1_sandbox() { # NAME  (sets A1_SB A1_DATA A1_STATE A1_ENV)
    A1_SB="$TMPDIR/a1-$1"
    rm -rf "$A1_SB"
    mkdir -p "$A1_SB/state" "$A1_SB/data" "$A1_SB/tmux" "$A1_SB/home"
    : > "$A1_SB/.cctrl-test-sandbox"
    A1_SB="$(cd -P "$A1_SB" && pwd -P)"
    # A0's gate also wants <root>/data inside the sandbox, so test-mode runs
    # use a copy of the tree that lives there.
    mkdir -p "$A1_SB/root"
    cp -R "$ROOT/cctrl" "$ROOT/lib" "$ROOT/share" "$ROOT/hooks" "$A1_SB/root/"
    A1_CCTRL="$A1_SB/root/cctrl"
    A1_LIB="$A1_SB/root/lib"
    A1_DATA="$A1_SB/data"
    A1_STATE="$A1_SB/state"
    A1_ENV=(env -u TMUX -u TMUX_PANE -u CCTRL_SHORTCUTS_FILE -u CCTRL_HOSTS_FILE -u CCTRL_NEEDS_ME_SNAPSHOT
        -u CCTRL_AUTOHEAL_LOG -u CCTRL_LAUNCH_AGENTS_DIR -u CCTRL_TMUX_SERVER -u CCTRL_TMUX_EXTRA_SERVERS
        -u CCTRL_COSTS_DIR -u CCTRL_PEER CCTRL_HOST_ID_FILE="$A1_DATA/host-id"
        CCTRL_TEST_MODE=1 HOME="$A1_SB/home"
        CCTRL_STATE_DIR="$A1_STATE" CCTRL_DATA_DIR="$A1_DATA" CCTRL_SESSION_METADATA_DIR="$A1_SB/meta"
        CCTRL_USER_CONFIG="$A1_SB/user.json" CCTRL_CONFIG_LOCAL="$A1_SB/local.json"
        CCTRL_PEER_SEAL_KEY_FILE="$A1_STATE/peer-seal.key" TMUX_TMPDIR="$A1_SB/tmux")
}

_a1_register_peers() {
    mkdir -p "$A1_SB/comet" "$A1_SB/orchestrator"
    "${A1_ENV[@]}" "$A1_CCTRL" peer register comet --dir "$A1_SB/comet" --agent codex >/dev/null
    "${A1_ENV[@]}" "$A1_CCTRL" peer register orchestrator --dir "$A1_SB/orchestrator" --agent codex >/dev/null
}

# Run python code with lib/ importable: args after the code are sys.argv[1:].
_a1_py() {
    local code="$1"; shift
    "${A1_ENV[@]}" python3 -c "import sys; sys.path.insert(0, '$A1_LIB'); $code" "$@"
}

# A live process to stand in as a lock holder / sentinel owner. Prints its pid.
_a1_sleeper() {
    sleep 300 >/dev/null 2>&1 &
    echo $!
}

test_mailbox_tolerant_read_and_quarantine() {
    _a1_sandbox tolerant
    _a1_register_peers
    local mbx="$A1_DATA/messages.jsonl" good out rc q
    good='{"v":1,"id":"msg_good1","from":"orchestrator","to":"comet","status":"queued","subject":"","body":"ok","created_at":"2026-11-01T00:00:00Z","updated_at":"2026-11-01T00:00:00Z"}'
    {
        printf '%s\n' "$good"
        printf '{"id":"msg_trunc","from":"orche'                 # (replaced below: truncated line in the middle)
        printf '\n'
        printf '{"id":"msg_nul","body":"a\000b"}\n'
        printf '{"id":"msg_utf8","body":"\377\376bad"}\n'
        printf '[1,2,3]\n'
        printf '"just a string"\n'
        python3 - <<'PY'
import json
big = {"v": 1, "id": "msg_big", "from": "orchestrator", "to": "comet", "status": "queued", "subject": "", "body": "x" * (1024 * 1024),
       "created_at": "2026-11-01T00:00:01Z", "updated_at": "2026-11-01T00:00:01Z"}
print(json.dumps(big))
PY
        printf '{"id":"msg_dup","from":"orchestrator","to":"comet","status":"queued","body":"first","created_at":"2026-11-01T00:00:02Z","updated_at":"2026-11-01T00:00:02Z"}\n'
        printf '{"id":"msg_dup","from":"orchestrator","to":"comet","status":"delivered","body":"first","created_at":"2026-11-01T00:00:02Z","updated_at":"2026-11-01T00:00:09Z"}\n'
        printf '{"id":"msg_tail","from":"orchestrator","to":"comet","status":"queued","body":"cut off here'   # truncated last line, no newline
    } > "$mbx"
    chmod 600 "$mbx"

    # Good lines stay readable; the bad ones are set aside, not fatal.
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer inbox --as comet --json 2>&1)" || fail "tolerant read failed: $out"
    jq -e '[.. | objects | select(.id? == "msg_good1")] | length >= 1' <<< "$out" >/dev/null || fail "good line not readable: ${out:0:300}"
    jq -e '[.. | objects | select(.id? == "msg_big")] | length >= 1' <<< "$out" >/dev/null || fail "1 MB line not readable"

    q="$A1_DATA/messages.quarantine.jsonl"
    [[ -f "$q" ]] || fail "no quarantine file"
    [[ "$(_mcp_file_mode "$q")" == 600 ]] || fail "quarantine is not 0600: $(_mcp_file_mode "$q")"
    jq -e -s 'map(.reason) | (index("unparseable") != null) and (index("nul-byte") != null) and (index("invalid-utf8") != null) and (index("wrong-type") != null)' "$q" >/dev/null \
        || fail "quarantine reasons missing: $(jq -c '.reason' "$q" | tr '\n' ' ')"
    jq -e -s 'all(.[]; (.line | type) == "number" and (.raw | type) == "string")' "$q" >/dev/null || fail "quarantine records lack line numbers"
    jq -e -s 'map(select(.reason == "nul-byte"))[0].line == 3' "$q" >/dev/null || fail "NUL line number wrong: $(jq -c '[.reason,.line]' "$q" | tr '\n' ' ')"

    # A second read does not quarantine the same lines again.
    local n1 n2
    n1="$(grep -c . "$q")"
    "${A1_ENV[@]}" "$A1_CCTRL" peer inbox --as comet --json >/dev/null 2>&1 || true
    n2="$(grep -c . "$q")"
    [[ "$n1" == "$n2" ]] || fail "quarantine grew on re-read: $n1 -> $n2"

    # Strict mode (flag or env) keeps the exit 65.
    rc=0; out="$("${A1_ENV[@]}" "$A1_CCTRL" peer inbox --as comet --json --strict 2>&1)" || rc=$?
    [[ "$rc" == 65 ]] || fail "--strict should exit 65, got $rc"
    rc=0; out="$("${A1_ENV[@]}" CCTRL_MAILBOX_STRICT=1 "$A1_CCTRL" peer check --as comet --json 2>&1)" || rc=$?
    [[ "$rc" == 65 ]] || fail "CCTRL_MAILBOX_STRICT=1 should exit 65, got $rc"

    # peer doctor reports the quarantine count.
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer doctor --json 2>/dev/null)" || true
    jq -e '.checks[] | select(.name == "mailbox_quarantine") | .quarantined >= 5' <<< "$out" >/dev/null \
        || fail "doctor does not report the quarantine count: $(jq -c '.checks[] | select(.name == "mailbox_quarantine")' <<< "$out")"

    # A write after a tolerant read keeps every good line and drops the bad ones.
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "after bad lines" >/dev/null || fail "send over a damaged mailbox failed"
    # (the append must not glue onto the truncated last line)
    [[ "$(grep -c '"body": *"after bad lines"\|"body":"after bad lines"' "$mbx")" == 1 ]] || fail "the new message was swallowed by the truncated tail"
    "${A1_ENV[@]}" "$A1_CCTRL" peer recv --as comet --json >/dev/null || fail "recv (a rewrite) failed on a damaged mailbox"
    jq -e . "$mbx" >/dev/null || fail "mailbox still has bad lines after a rewrite"
    [[ "$(jq -s '[.[] | select(.id == "msg_good1" or .id == "msg_big")] | length' "$mbx")" == 2 ]] || fail "good lines lost across the rewrite"
    [[ "$(jq -s '[.[] | select(.body == "after bad lines")] | length' "$mbx")" == 1 ]] || fail "the new message is missing after the rewrite"
    echo "ok: tolerant read quarantines bad lines (truncated, NUL, bad UTF-8, wrong type), strict keeps 65, doctor reports the count"
}

test_mailbox_safe_rewrite_backups_and_crash() {
    _a1_sandbox rewrite
    _a1_register_peers
    local mbx="$A1_DATA/messages.jsonl" id before out rc
    # Static: the rewrite is no longer mktemp-in-$TMPDIR plus mv.
    ! sed -n '/^_mailbox_rewrite_json_locked()/,/^}/p' "$ROOT/cctrl" | grep -q 'mktemp)' || fail "_mailbox_rewrite_json_locked still uses mktemp in \$TMPDIR"
    sed -n '/^_mailbox_rewrite_json_locked()/,/^}/p' "$ROOT/cctrl" | grep -q 'mktemp "\$MESSAGES_FILE' || fail "the fallback temp file is not in the mailbox directory"
    sed -n '/^_mailbox_rewrite_json_locked()/,/^}/p' "$ROOT/cctrl" | grep -q 'lib/mailbox.py' || fail "_mailbox_rewrite_json_locked does not use lib/mailbox.py"

    id="$("${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "one" | jq -r '.id')"
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "two" >/dev/null
    jq -e -s 'all(.[]; .v == 1)' "$mbx" >/dev/null || fail "new messages lack v: 1"
    "${A1_ENV[@]}" "$A1_CCTRL" peer recv --as comet --json >/dev/null          # a rewrite
    [[ -f "$mbx.bak" ]] || fail "no messages.jsonl.bak after a rewrite"
    local dated
    dated="$(compgen -G "$A1_DATA/messages.jsonl.bak.[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]" | wc -l | tr -d ' ' || true)"
    [[ "$dated" == 1 ]] || fail "expected one dated backup, found $dated"
    local f
    for f in "$mbx" "$mbx.bak" "$A1_DATA"/messages.jsonl.bak.*; do
        [[ "$(_mcp_file_mode "$f")" == 600 ]] || fail "$f is not 0600"
    done
    # Dated copies are pruned after 7 days; today's is kept.
    : > "$mbx.bak.20200101"
    "${A1_ENV[@]}" "$A1_CCTRL" peer ack "$id" --as comet --json >/dev/null 2>&1 || true
    [[ ! -e "$mbx.bak.20200101" ]] || fail "an old dated backup was not pruned"
    compgen -G "$A1_DATA/.messages.jsonl.tmp.*" >/dev/null && fail "temp file left in the data dir after a clean rewrite"

    # Crash between the temp write and the rename (test-mode fault): the
    # mailbox is intact, and the next writer recovers.
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "to be received" >/dev/null
    before="$(cat "$mbx")"
    # recv rewrites the mailbox (queued -> delivered): crash it after the temp write.
    rc=0
    "${A1_ENV[@]}" CCTRL_TEST_MAILBOX_FAULT=after-tmp "$A1_CCTRL" peer recv --as comet --json >"$A1_SB/fault.out" 2>&1 || rc=$?
    [[ "$rc" != 0 ]] || fail "the after-tmp fault did not fire in test mode"
    compgen -G "$A1_DATA/.messages.jsonl.tmp.*" >/dev/null || fail "expected a stray temp file from the crashed rewrite"
    [[ "$(cat "$mbx")" == "$before" ]] || fail "the mailbox changed although the writer died before the rename"
    jq -e . "$mbx" >/dev/null || fail "mailbox corrupt after a crash between temp write and rename"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer inbox --as comet --json 2>&1)" || fail "mailbox unreadable after a crash: $out"
    # The next writer steals the dead holder's lock and sweeps the stray temp.
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "after crash" >/dev/null || fail "writer could not recover after a crash"
    "${A1_ENV[@]}" "$A1_CCTRL" peer recv --as comet --json >/dev/null || fail "recv after a crash failed"
    compgen -G "$A1_DATA/.messages.jsonl.tmp.*" >/dev/null && fail "stray temp file not swept by the next rewrite"
    # The fault variable is ignored outside test mode.
    out="$(env -u TMUX CCTRL_DATA_DIR="$A1_DATA" CCTRL_TEST_MAILBOX_FAULT=after-tmp "$A1_CCTRL" peer recv --as comet --json 2>&1)" || fail "fault variable bit outside test mode: $out"
    echo "ok: rewrite is same-dir temp + fsync + rename with 0600 backups (.bak + dated, pruned); a crash mid-rewrite leaves the mailbox intact"
}

test_mailbox_restore_and_repair() {
    _a1_sandbox repair
    _a1_register_peers
    local mbx="$A1_DATA/messages.jsonl" out ids i
    for i in 1 2 3; do
        "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "m$i" >/dev/null
    done
    ids="$(jq -r '.id' "$mbx")"
    local first
    first="$(printf '%s\n' "$ids" | head -n 1)"
    "${A1_ENV[@]}" "$A1_CCTRL" peer recv --as comet --json >/dev/null          # rewrite: .bak = pre-recv state
    # Damage: truncate the mailbox mid-line, and add a duplicate id with an
    # older status. Backup restore: repair rebuilds from .bak + current.
    local keep
    keep="$(head -n 1 "$mbx")"
    {
        printf '%s\n' "$keep"
        printf '%s\n' "$keep" | jq -c '.status = "queued" | .updated_at = "2000-01-01T00:00:00Z"'
        printf '{"id":"cut'
    } > "$mbx"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer repair --dry-run --from-backup --json)" || fail "repair --dry-run failed"
    jq -e '.dry_run == true' <<< "$out" >/dev/null || fail "dry run not flagged: $out"
    [[ "$(grep -c . "$mbx")" == 3 ]] || fail "repair --dry-run changed the mailbox"
    # S1: the default repair never reads the .bak, so it restores nothing from it.
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer repair --dry-run --json)" || fail "default dry run failed"
    jq -e '.from_backup == 0 and .result == 1' <<< "$out" >/dev/null || fail "default repair must not use the backup: $out"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer repair --help)"
    [[ "$out" == *--from-backup* ]] || fail "help does not mention --from-backup"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer repair --from-backup --json)" || fail "repair failed: $out"
    [[ "$(jq -s 'length' "$mbx")" == 3 ]] || fail "repair --from-backup did not restore all 3 messages: $(jq -s 'length' "$mbx")"
    [[ "$(jq -s 'map(.id) | length - (unique | length)' "$mbx")" == 0 ]] || fail "repair left duplicate ids"
    [[ "$(jq -s --arg id "$first" '.[] | select(.id == $id) | .status' "$mbx")" == '"delivered"' ]] \
        || fail "newest status did not win: $(jq -s --arg id "$first" '.[] | select(.id == $id) | .status' "$mbx")"
    # Idempotent: a second repair changes nothing.
    local snap
    snap="$(cat "$mbx")"
    "${A1_ENV[@]}" "$A1_CCTRL" peer repair --from-backup --json >/dev/null || fail "second repair failed"
    [[ "$(cat "$mbx")" == "$snap" ]] || fail "repair is not idempotent"
    # S1: a message gc removed on purpose is not brought back, with or without --from-backup.
    "${A1_ENV[@]}" "$A1_CCTRL" peer gc --status queued,delivered,acked --older-than 0 --json >/dev/null 2>&1 \
        || "${A1_ENV[@]}" "$A1_CCTRL" peer gc --status queued --older-than 0 >/dev/null 2>&1 || true
    [[ "$(jq -s 'length' "$mbx")" == 0 ]] || fail "gc did not empty the mailbox for the S1 check: $(cat "$mbx")"
    [[ -s "$A1_DATA/messages-archive.jsonl" ]] || fail "gc wrote no archive"
    "${A1_ENV[@]}" "$A1_CCTRL" peer repair --json >/dev/null || fail "repair after gc failed"
    [[ "$(jq -s 'length' "$mbx")" == 0 ]] || fail "S1: default repair resurrected gc'd messages"
    "${A1_ENV[@]}" "$A1_CCTRL" peer repair --from-backup --json >/dev/null || fail "repair --from-backup after gc failed"
    [[ "$(jq -s 'length' "$mbx")" == 0 ]] || fail "S1: --from-backup resurrected gc'd messages"
    echo "ok: peer repair (--from-backup for the .bak, never gc-archived ids), one id each, newest status wins, idempotent, --dry-run writes nothing"
}

test_mailbox_concurrent_senders_ack_gc() {
    _a1_sandbox concurrent
    _a1_register_peers
    # Atomicity stress, not a requirement that 65 contending CLI operations
    # finish inside the production 10s lock deadline. That deadline can refuse
    # sends without losing a write; test finite timeout behavior separately.
    A1_ENV+=(CCTRL_MAILBOX_LOCK_TIMEOUT=300)
    local mbx="$A1_DATA/messages.jsonl" i failed=0 pid
    local -a pids=()
    local delivered
    delivered="$("${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "to ack" | jq -r '.id')"
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "old, to gc" >/dev/null
    for i in $(seq 1 50); do
        (
            local send_rc=0
            "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "parallel $i" \
                >"$A1_SB/send-$i.out" 2>"$A1_SB/send-$i.err" || send_rc=$?
            printf '%s\n' "$send_rc" > "$A1_SB/send-$i.rc"
        ) &
        pids+=("$!")
        if (( i % 10 == 0 )); then
            "${A1_ENV[@]}" "$A1_CCTRL" peer recv --as comet --json >/dev/null 2>&1 &
            pids+=("$!")
            "${A1_ENV[@]}" "$A1_CCTRL" peer ack "$delivered" --as comet --json >/dev/null 2>&1 &
            pids+=("$!")
            "${A1_ENV[@]}" "$A1_CCTRL" peer gc --older-than 1000d --dry-run --json >/dev/null 2>&1 &
            pids+=("$!")
        fi
    done
    for pid in "${pids[@]}"; do wait "$pid" || true; done
    for i in $(seq 1 50); do
        if [[ "$(cat "$A1_SB/send-$i.rc" 2>/dev/null)" != 0 ]]; then
            printf 'sender %s failed: ' "$i" >&2
            cat "$A1_SB/send-$i.out" "$A1_SB/send-$i.err" >&2
            failed=1
        fi
    done
    [[ "$failed" == 0 ]] || fail "one or more stress senders failed (operations logged above)"
    jq -e . "$mbx" >/dev/null || fail "mailbox corrupt after concurrent writers"
    out="$(jq -s '[.[] | select(.body | startswith("parallel "))] | length' "$mbx")"
    [[ "$out" == 50 ]] || fail "lost messages under concurrency: $out of 50 senders landed"
    [[ "$(jq -s 'map(.id) | length - (unique | length)' "$mbx")" == 0 ]] || fail "duplicate ids after concurrent writers"
    echo "ok: 50 concurrent senders with recv/ack/gc lose no message"
}

test_lock_protocol_cross_implementation() {
    _a1_sandbox lockx
    local target="$A1_SB/data/box.jsonl" lock holder rc out
    lock="$target.lock"
    # A lock is a file holding a pid, published with link(2) (shlock's form).
    _a1_eval "_cctrl_lock_acquire '$target' 2" || fail "bash acquire failed"
    # (that shell exited, so the lock now holds a dead pid)
    [[ "$(_a1_py "import locks; print(locks.read_pid('$lock')[0] is not None)")" == True ]] || fail "lock file does not hold a pid"
    # bash holder against the Python locker.
    holder="$A1_SB/holder.sh"
    cat > "$holder" <<EOF
CCTRL_NO_MAIN=1 source "$A1_CCTRL"
_cctrl_lock_acquire "$target" 5 || exit 9
echo held
sleep \${1:-3}
_cctrl_lock_release "\$_CCTRL_LOCK_PATH"
EOF
    "$BASH" "$holder" 3 > "$A1_SB/holder.out" &
    holder=$!
    local waited=0
    while ! grep -q held "$A1_SB/holder.out" 2>/dev/null; do sleep 0.1; waited=$((waited + 1)); (( waited < 100 )) || fail "bash holder never took the lock"; done
    rc=0; _a1_py "
import locks, sys
try:
    locks.acquire('$target', timeout=1)
    sys.exit(0)
except locks.LockTimeout:
    sys.exit(7)" || rc=$?
    [[ "$rc" == 7 ]] || fail "the Python locker took a lock a bash holder has (rc=$rc)"
    wait "$holder"
    _a1_py "import locks; l = locks.acquire('$target', timeout=5); locks.release(l)" || fail "Python locker could not take the lock after the bash holder released"
    # Python holder against the bash locker.
    _a1_py "import locks, time; locks.acquire('$target', timeout=5); print('held', flush=True); time.sleep(3)" > "$A1_SB/pyholder.out" &
    holder=$!
    waited=0
    while ! grep -q held "$A1_SB/pyholder.out" 2>/dev/null; do sleep 0.1; waited=$((waited + 1)); (( waited < 100 )) || fail "python holder never took the lock"; done
    rc=0; _a1_eval "_cctrl_lock_acquire '$target' 1" >/dev/null 2>&1 || rc=$?
    [[ "$rc" != 0 ]] || fail "the bash locker took a lock a Python holder has"
    wait "$holder" || true
    # Release is refused when the file holds another pid.
    printf '%10d\n' "$$" > "$lock"
    _a1_py "import locks, sys; sys.exit(0 if not locks.release('$lock', pid=999991) else 1)" || fail "Python released a lock that holds another pid"
    [[ -f "$lock" ]] || fail "lock vanished"
    _a1_eval "_cctrl_lock_release_path '$lock'" && fail "bash released a lock that holds another pid" || true
    [[ -f "$lock" ]] || fail "lock vanished after a refused bash release"
    rm -f "$lock"
    echo "ok: bash and Python lockers exclude each other on one lock path; release refused when the pid does not match"
}

test_lock_stale_steal_two_waiters() {
    _a1_sandbox steal
    local target="$A1_SB/data/box.jsonl" lock log i
    lock="$target.lock"
    log="$A1_SB/crit.log"
    : > "$log"
    # A stale lock: a pid that is not running.
    printf '%10d\n' 999983 > "$lock"
    # Two waiters (one bash, one Python) race to steal it, each runs a critical
    # section 5 times; the sections must never overlap.
    cat > "$A1_SB/waiter.sh" <<EOF
CCTRL_NO_MAIN=1 source "$A1_CCTRL"
for i in 1 2 3 4 5; do
    _cctrl_lock_acquire "$target" 20 || exit 9
    echo "in bash" >> "$log"; sleep 0.05; echo "out bash" >> "$log"
    _cctrl_lock_release "\$_CCTRL_LOCK_PATH"
done
EOF
    "$BASH" "$A1_SB/waiter.sh" &
    local w1=$!
    _a1_py "
import locks, time
for i in range(5):
    with locks.locked('$target', timeout=20):
        open('$log', 'a').write('in py\n'); time.sleep(0.05); open('$log', 'a').write('out py\n')" &
    local w2=$!
    wait "$w1" || fail "bash waiter failed"
    wait "$w2" || fail "python waiter failed"
    [[ "$(grep -c '^in ' "$log")" == 10 ]] || fail "not every critical section ran: $(grep -c '^in ' "$log")"
    awk '/^in /{ if (open) bad=1; open=1 } /^out /{ open=0 } END{ exit bad }' "$log" || fail "critical sections overlapped"
    [[ ! -e "$lock" ]] || fail "lock left behind"
    [[ ! -e "$lock.steal" ]] || fail "steal guard left behind"
    echo "ok: a stale lock is stolen once under the steal guard; two waiters never overlap"
}

test_lock_pid_reuse_is_stale() {
    _a1_sandbox pidreuse
    local target="$A1_SB/data/box.jsonl" lock sp
    lock="$target.lock"
    sleep 300 &
    sp=$!
    # The pid is alive, but the lock is older than the process: pid reuse.
    printf '%10d\n' "$sp" > "$lock"
    touch -t 202001010000 "$lock"
    _a1_eval "_cctrl_lock_judge '$lock' && [[ \$_LK_WHY == pid-reuse ]]" || { kill "$sp" 2>/dev/null; fail "a lock older than its pid's process was not judged stale (pid reuse)"; }
    _a1_py "import locks, sys; s = locks.judge_stale('$lock'); sys.exit(0 if s[0] and s[1] == 'pid-reuse' else 1)" || { kill "$sp" 2>/dev/null; fail "python: pid reuse not judged stale"; }
    _a1_eval "_cctrl_lock_acquire '$target' 5" || { kill "$sp" 2>/dev/null; fail "could not steal a pid-reuse lock"; }
    # Age alone never makes a live, same-start holder stale: a lock whose mtime
    # is just after the process start is live.
    rm -f "$lock"
    printf '%10d\n' "$sp" > "$lock"
    if _a1_eval "_cctrl_lock_judge '$lock'"; then kill "$sp" 2>/dev/null; fail "a live holder's fresh lock was judged stale"; fi
    kill "$sp" 2>/dev/null || true
    echo "ok: pid reuse (process newer than the lock) is stale; a live holder is not"
}

# An unreadable lock (released, stolen or chmod-ed since the stat) is "gone": not
# stale, silent. The old bash read printed the failed redirect and then judged
# the empty pid "corrupt" (stale), so a guard could be taken from a live holder.
test_lock_judge_unreadable_is_gone_and_silent() {
    _a1_sandbox judgegone
    local target="$A1_SB/data/box.jsonl" lock live out errf="$A1_SB/err" rc py
    lock="$target.lock"
    live="$(_a1_sleeper)"
    # 1. The lock vanishes between the stat and the read (stat shim removes it).
    printf '%10d\n' "$live" > "$lock"
    out="$(_a1_eval '
        eval "$(declare -f _cctrl_lock_stat | sed "1s/_cctrl_lock_stat/_orig_lock_stat/")"
        _cctrl_lock_stat() { _orig_lock_stat "$@" && rm -f "$1"; }
        rc=0; _cctrl_lock_judge "'"$lock"'" || rc=$?; echo "rc=$rc why=$_LK_WHY"' 2>"$errf")" || true
    [[ "$out" == "rc=1 why=gone" ]] || { kill "$live" 2>/dev/null; fail "vanished lock: expected rc=1 why=gone, got: $out"; }
    [[ ! -s "$errf" ]] || { kill "$live" 2>/dev/null; fail "vanished lock: judge printed to stderr: $(cat "$errf")"; }
    # 2. Release of a lock that is gone: rc 1, silent.
    rc=0
    _a1_eval "_cctrl_lock_release_path '$lock'" 2>"$errf" || rc=$?
    [[ "$rc" == 1 ]] || fail "release of a missing lock: rc $rc, expected 1"
    [[ ! -s "$errf" ]] || fail "release of a missing lock printed: $(cat "$errf")"
    # 3. A live holder's unreadable steal guard is never taken.
    printf '%10d\n' "$live" > "$lock.steal"
    chmod 000 "$lock.steal"
    rc=0
    _a1_eval "_cctrl_lock_simple_acquire '$lock.steal'" >/dev/null 2>"$errf" || rc=$?
    [[ -e "$lock.steal" ]] || { kill "$live" 2>/dev/null; fail "guard of a live holder was removed"; }
    chmod 600 "$lock.steal"
    [[ "$rc" == 1 ]] || { kill "$live" 2>/dev/null; fail "guard of a live holder was taken (rc $rc)"; }
    [[ ! -s "$errf" ]] || { kill "$live" 2>/dev/null; fail "unreadable guard printed: $(cat "$errf")"; }
    rm -f "$lock.steal" "$lock".*.tmp
    # 4. Empty, junk and dead content stay stale; live stays live; bash == python.
    local name want_bash want_py
    for name in empty junk dead firstline live; do
        case "$name" in
            empty) : > "$lock"; want_bash="rc=0 why=corrupt"; want_py="True corrupt" ;;
            junk) echo "not-a-pid" > "$lock"; want_bash="rc=0 why=corrupt"; want_py="True corrupt" ;;
            dead) printf '%10d\n' 999983 > "$lock"; want_bash="rc=0 why=dead"; want_py="True dead" ;;
            firstline) printf '%10d\njunk\n' 999983 > "$lock"; want_bash="rc=0 why=dead"; want_py="" ;;
            live) printf '%10d\n' "$live" > "$lock"; want_bash="rc=1 why="; want_py="False live" ;;
        esac
        out="$(_a1_eval "rc=0; _cctrl_lock_judge '$lock' || rc=\$?; echo \"rc=\$rc why=\$_LK_WHY\"")" || true
        [[ "$out" == "$want_bash" ]] || { kill "$live" 2>/dev/null; fail "$name: bash judge said '$out', expected '$want_bash'"; }
        if [[ -n "$want_py" ]]; then
            py="$(_a1_py "import locks; s = locks.judge_stale('$lock'); print(s[0], s[1])")"
            [[ "$py" == "$want_py" ]] || { kill "$live" 2>/dev/null; fail "$name: python judge said '$py', expected '$want_py'"; }
        fi
    done
    rm -f "$lock"
    py="$(_a1_py "import locks; s = locks.judge_stale('$lock'); print(s[0], s[1])")"
    [[ "$py" == "False gone" ]] || { kill "$live" 2>/dev/null; fail "python judge of a missing lock: $py"; }
    # 5. End to end: a recv whose lock vanishes after the stat returns the mail,
    #    rc 0, nothing on stderr (the lock path is held by a live pid at first).
    _a1_register_peers
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "judge race" >/dev/null || fail "send failed"
    mkdir -p "$A1_SB/shim"
    cat > "$A1_SB/shim/stat" <<SHIM
#!/bin/bash
/usr/bin/stat "\$@"; rc=\$?
last="\${!#}"
if [[ "\$last" == */messages.jsonl.lock && ! -e "$A1_SB/shim/fired" ]]; then : > "$A1_SB/shim/fired"; rm -f "\$last"; fi
exit \$rc
SHIM
    chmod +x "$A1_SB/shim/stat"
    printf '%10d\n' "$live" > "$A1_DATA/messages.jsonl.lock"
    rc=0
    out="$("${A1_ENV[@]}" PATH="$A1_SB/shim:$PATH" "$A1_CCTRL" peer recv --all --as comet --json 2>"$errf")" || rc=$?
    kill "$live" 2>/dev/null || true
    [[ -e "$A1_SB/shim/fired" ]] || fail "the stat shim never ran (race not injected)"
    [[ "$rc" == 0 ]] || fail "recv under the lock race: rc $rc: $(cat "$errf")"
    [[ ! -s "$errf" ]] || fail "recv under the lock race printed to stderr: $(cat "$errf")"
    jq -e '(.messages // .) | length == 1' <<<"$out" >/dev/null || fail "recv under the lock race lost the mail: $out"
    echo "ok: an unreadable lock is gone (not stale, silent) in bash as in python; empty, junk and dead content stay stale; recv under the race is silent"
}

test_lock_three_party_steal() {
    _a1_sandbox threeparty
    local target="$A1_SB/data/box.jsonl" lock hook live impl
    lock="$target.lock"
    live="$(_a1_sleeper)"
    # Hook script: at after-judge a third process takes the stale lock
    # legitimately (so the rename finds a different inode); at after-aside
    # (second scenario) it takes the path again so putting the lock back fails.
    hook="$A1_SB/hook.sh"
    cat > "$hook" <<EOF
#!/usr/bin/env bash
lock="\$1"; stage="\$2"
case "\$stage:\${HOOK_SCENARIO:-}" in
    after-judge:*)
        rm -f "\$lock"
        printf '%10d\n' $live > "\$lock.third"
        ln "\$lock.third" "\$lock"; rm -f "\$lock.third" ;;
    after-aside:collide)
        printf '%10d\n' $live > "\$lock.fourth"
        ln "\$lock.fourth" "\$lock"; rm -f "\$lock.fourth" ;;
esac
EOF
    chmod +x "$hook"
    for impl in bash python; do
        rm -f "$lock" "$lock".* 2>/dev/null || true
        printf '%10d\n' 999983 > "$lock"
        # Scenario 1: found live; the waiter puts the lock back and waits (times out).
        local rc=0
        if [[ "$impl" == bash ]]; then
            _a1_eval "export HOOK_SCENARIO=back CCTRL_TEST_STEAL_HOOK='$hook'; _cctrl_lock_acquire '$target' 2" >/dev/null 2>&1 || rc=$?
        else
            "${A1_ENV[@]}" HOOK_SCENARIO=back CCTRL_TEST_STEAL_HOOK="$hook" python3 -c "
import sys; sys.path.insert(0, '$A1_LIB'); import locks
try:
    locks.acquire('$target', timeout=2); sys.exit(0)
except locks.LockTimeout:
    sys.exit(7)" || rc=$?
        fi
        [[ "$rc" != 0 ]] || fail "$impl: a waiter acquired a lock a third process took legitimately"
        [[ "$(tr -d ' \n' < "$lock")" == "$live" ]] || fail "$impl: the live holder's lock was not put back (holds: $(cat "$lock" 2>/dev/null))"
        ls "$lock".aside.* >/dev/null 2>&1 && fail "$impl: aside file left after a clean put-back"
        [[ ! -e "$lock.collisions" ]] || fail "$impl: collision recorded on a clean put-back"
        # Scenario 2: a fourth process takes the path after the rename: the
        # put-back fails with EEXIST. The waiter must not acquire, must leave
        # the aside file, and must write a lock-steal-collision record.
        rm -f "$lock" "$lock".* 2>/dev/null || true
        printf '%10d\n' 999983 > "$lock"
        rc=0
        if [[ "$impl" == bash ]]; then
            _a1_eval "export HOOK_SCENARIO=collide CCTRL_TEST_STEAL_HOOK='$hook'; _cctrl_lock_acquire '$target' 2" >/dev/null 2>&1 || rc=$?
        else
            "${A1_ENV[@]}" HOOK_SCENARIO=collide CCTRL_TEST_STEAL_HOOK="$hook" python3 -c "
import sys; sys.path.insert(0, '$A1_LIB'); import locks
try:
    locks.acquire('$target', timeout=2); sys.exit(0)
except locks.LockTimeout:
    sys.exit(7)" || rc=$?
        fi
        [[ "$rc" != 0 ]] || fail "$impl: waiter acquired in the collision branch"
        [[ -f "$lock.collisions" ]] || fail "$impl: no lock-steal-collision record"
        grep -q 'lock-steal-collision' "$lock.collisions" || fail "$impl: collision record has the wrong kind"
        ls "$lock".aside.* >/dev/null 2>&1 || fail "$impl: aside file not left for doctor"
    done
    kill "$live" 2>/dev/null || true
    echo "ok: three-party steal: found-live puts the lock back; EEXIST on put-back writes lock-steal-collision and does not acquire (bash and python)"
}

test_lock_live_holder_never_stolen() {
    _a1_sandbox sigstop
    _a1_register_peers
    local target="$A1_DATA/messages.jsonl" holder out waiter
    # The holder takes the mailbox lock, then is SIGSTOPped (Ctrl-Z, memory
    # pressure, a sleeping laptop) past the warning age.
    _a1_py "import locks, os, time; locks.acquire('$target', timeout=5); print('held', os.getpid(), flush=True); time.sleep(4)" > "$A1_SB/h.out" &
    local waited=0
    while ! grep -q held "$A1_SB/h.out" 2>/dev/null; do sleep 0.1; waited=$((waited + 1)); (( waited < 100 )) || fail "holder never took the lock"; done
    # The holder is the python process, not "$!": a backgrounded shell function
    # runs in a subshell, and bash 3.2 (macOS /bin/bash) does not exec the last
    # command in it, so "$!" is the subshell and is not the lock's pid.
    holder="$(awk '/^held /{print $2; exit}' "$A1_SB/h.out")"
    [[ "$holder" =~ ^[0-9]+$ ]] || fail "holder pid unreadable: $(cat "$A1_SB/h.out")"
    kill -STOP "$holder"
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "waiting behind a stopped holder" >"$A1_SB/w.out" 2>&1 &
    waiter=$!
    sleep 3
    kill -0 "$waiter" 2>/dev/null || { kill -CONT "$holder" 2>/dev/null; fail "the waiter finished (stole or lost) while the live holder was stopped: $(cat "$A1_SB/w.out")"; }
    [[ "$(tr -d ' \n' < "$target.lock")" == "$holder" ]] || { kill -CONT "$holder"; fail "the stopped holder's lock was taken"; }
    # Doctor shows the age warning (test-mode override: 2 s) without failing.
    out="$("${A1_ENV[@]}" CCTRL_TEST_LOCK_WARN_AGE=2 "$A1_CCTRL" peer doctor --json 2>/dev/null)" || true
    jq -e '.checks[] | select(.name == "mailbox_lock_age") | (.remedy // "") | test("held for [0-9]+s by pid")' <<< "$out" >/dev/null \
        || { kill -CONT "$holder"; fail "doctor shows no age warning: $(jq -c '.checks[] | select(.name == "mailbox_lock_age")' <<< "$out")"; }
    jq -e '.checks[] | select(.name == "stale_mailbox_lock") | .ok' <<< "$out" >/dev/null || { kill -CONT "$holder"; fail "a live old lock was reported stale"; }
    kill -CONT "$holder"
    wait "$holder" || true
    wait "$waiter" || fail "the waiter's write did not land after SIGCONT: $(cat "$A1_SB/w.out")"
    [[ "$(jq -s '[.[] | select(.body | startswith("waiting behind"))] | length' "$target")" == 1 ]] || fail "the waiter's message is missing"
    echo "ok: a SIGSTOPped live holder past the warning age is never stolen; doctor warns; both writes land after SIGCONT"
}

test_lock_kinds_on_both_bashes() {
    local kind sh n pid failed
    local -a shells=(/bin/bash)
    command -v bash >/dev/null 2>&1 && [[ "$(command -v bash)" != /bin/bash ]] && shells+=("$(command -v bash)")
    for sh in "${shells[@]}"; do
        for kind in auto dir; do
            _a1_sandbox "kinds"
            _a1_register_peers
            local -a pids=()
            for n in 1 2 3 4 5 6; do
                "${A1_ENV[@]}" CCTRL_MAILBOX_LOCK_KIND="$kind" "$sh" "$A1_CCTRL" peer send comet --from orchestrator --json -- "kind $kind $n" >/dev/null 2>&1 &
                pids+=("$!")
            done
            failed=0
            for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
            [[ "$failed" == 0 ]] || fail "concurrent senders failed under $sh kind=$kind"
            [[ "$(jq -s 'length' "$A1_DATA/messages.jsonl")" == 6 ]] || fail "lost messages under $sh kind=$kind: $(jq -s 'length' "$A1_DATA/messages.jsonl")"
            [[ ! -d "$A1_DATA/messages.jsonl.lock" ]] || fail "kind=dir still made a lock directory under $sh"
        done
    done
    echo "ok: the lock holds on /bin/bash 3.2 and PATH bash for kind=auto and the dir alias (${#shells[@]} shell(s))"
}

test_mailbox_old_release_interop() {
    command -v shlock >/dev/null 2>&1 || { echo "ok (skipped: no shlock; the installed release locks with mkdir there)"; return 0; }
    git -C "$ROOT" cat-file -e 7742883 2>/dev/null || { echo "ok (skipped: commit 7742883 not in this clone)"; return 0; }
    _a1_sandbox oldnew
    local old="$A1_SB/oldrelease" i pid failed=0
    mkdir -p "$old"
    git -C "$ROOT" archive 7742883 | tar -x -C "$old" || fail "could not extract the 7742883 tree"
    [[ -x "$old/cctrl" ]] || chmod +x "$old/cctrl"
    # Register through the new code (same file format), then hammer the same
    # mailbox from the old release (shlock) and the new one together.
    _a1_register_peers
    local -a pids=()
    for i in $(seq 1 15); do
        env -u TMUX CCTRL_DATA_DIR="$A1_DATA" "$old/cctrl" peer send comet --from orchestrator --json -- "old $i" >/dev/null 2>"$A1_SB/old.$i.err" &
        pids+=("$!")
        "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "new $i" >/dev/null 2>"$A1_SB/new.$i.err" &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
    [[ "$failed" == 0 ]] || fail "a sender failed: $(cat "$A1_SB"/old.*.err "$A1_SB"/new.*.err | head -5)"
    [[ "$(jq -s '[.[] | select(.body | startswith("old "))] | length' "$A1_DATA/messages.jsonl")" == 15 ]] || fail "old-release messages lost"
    [[ "$(jq -s '[.[] | select(.body | startswith("new "))] | length' "$A1_DATA/messages.jsonl")" == 15 ]] || fail "new-release messages lost"
    # An old-release reader on a file with v: 1 and a quarantine present.
    printf 'garbage\n' > "$A1_DATA/messages.quarantine.jsonl"
    : > "$A1_DATA/messages.jsonl.bak"
    out="$(env -u TMUX CCTRL_DATA_DIR="$A1_DATA" "$old/cctrl" peer check --as comet --json 2>&1)" || fail "old release cannot read a mailbox with v and a quarantine: $out"
    jq -e '.queued == 30' <<< "$out" >/dev/null || fail "old reader miscounts: $out"
    echo "ok: old-release (7742883, shlock) and new-release writers share one mailbox with no loss; the old reader tolerates v and the quarantine"
}

test_migration_sentinel_writers() {
    _a1_sandbox sentinel
    _a1_register_peers
    local mbx="$A1_DATA/messages.jsonl" sent="$A1_STATE/.migrating" out rc live
    live="$(_a1_sleeper)"
    local started
    started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    # The checkout run (no .installed) honours the sentinel like an installed one.
    [[ ! -e "$ROOT/.installed" ]] || fail "the suite tree has .installed; this test needs checkout mode"
    printf '{"pid":%s,"pid_start":"x","host":"%s","step":"copy","created_at":"%s"}\n' "$live" "$(hostname)" "$started" > "$sent"
    # 1. A writer waits and creates nothing: cap shortened by the test-mode override.
    rm -f "$mbx" "$mbx.lock"
    rc=0
    out="$("${A1_ENV[@]}" CCTRL_TEST_SENTINEL_WAIT=1 "$A1_CCTRL" peer send comet --from orchestrator --json -- "blocked" 2>&1)" || rc=$?
    [[ "$rc" == 75 ]] || fail "a writer under the sentinel should exit 75, got $rc: $out"
    [[ ! -e "$mbx" && ! -e "$mbx.lock" ]] || fail "a waiting writer created files"
    assert_contains "$out" "state-migrating"
    assert_contains "$out" "$live"
    assert_contains "$out" "step copy"
    assert_contains "$out" "alive"
    assert_contains "$out" "state migrate --apply"
    assert_contains "$out" "--rollback"
    # 2. The override is ignored outside test mode (the cap stays 120 s).
    ( env -u TMUX CCTRL_DATA_DIR="$A1_DATA" CCTRL_STATE_DIR="$A1_STATE" CCTRL_TEST_SENTINEL_WAIT=1 "$A1_CCTRL" peer send comet --from orchestrator --json -- "x" >/dev/null 2>&1; echo $? > "$A1_SB/nt.rc" ) &
    local nt=$!
    sleep 3
    if kill -0 "$nt" 2>/dev/null; then
        pkill -P "$nt" 2>/dev/null || true; kill "$nt" 2>/dev/null || true
    else
        fail "the cap override bit outside test mode (exit $(cat "$A1_SB/nt.rc"))"
    fi
    # 3. A writer waits, then proceeds when the sentinel is removed.
    "${A1_ENV[@]}" "$A1_CCTRL" peer send comet --from orchestrator --json -- "after the move" >"$A1_SB/w.out" 2>&1 &
    local w=$!
    sleep 1
    kill -0 "$w" 2>/dev/null || fail "the writer did not wait for the sentinel"
    rm -f "$sent"
    wait "$w" || fail "the writer failed after the sentinel went: $(cat "$A1_SB/w.out")"
    [[ "$(jq -s '[.[] | select(.body == "after the move")] | length' "$mbx")" == 1 ]] || fail "the waiting write did not land"
    # 4. A crash-left sentinel (dead owner): exit 75 names pid, age, step and
    #    says the owner is not running; doctor shows an issue.
    printf '{"pid":999979,"pid_start":"x","host":"%s","step":"swap","created_at":"2026-01-01T00:00:00Z"}\n' "$(hostname)" > "$sent"
    rc=0
    out="$("${A1_ENV[@]}" CCTRL_TEST_SENTINEL_WAIT=1 "$A1_CCTRL" peer send comet --from orchestrator --json -- "x" 2>&1)" || rc=$?
    [[ "$rc" == 75 ]] || fail "crash-left sentinel: expected 75, got $rc"
    assert_contains "$out" "999979"
    assert_contains "$out" "step swap"
    assert_contains "$out" "not running"
    assert_contains "$out" "age "
    assert_contains "$out" "--apply"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer doctor --json 2>/dev/null)" || true
    jq -e '.checks[] | select(.name == "migration_sentinel") | .ok == false' <<< "$out" >/dev/null || fail "doctor: a dead-owner sentinel is not an issue: $(jq -c '.checks[] | select(.name == "migration_sentinel")' <<< "$out")"
    # 5. A live owner and a young sentinel is info only.
    printf '{"pid":%s,"pid_start":"x","host":"%s","step":"copy","created_at":"%s"}\n' "$live" "$(hostname)" "$started" > "$sent"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer doctor --json 2>/dev/null)" || true
    jq -e '.checks[] | select(.name == "migration_sentinel") | .ok == true and .owner_alive == true' <<< "$out" >/dev/null || fail "doctor: live young sentinel is not info: $(jq -c '.checks[] | select(.name == "migration_sentinel")' <<< "$out")"
    # ... and an old one (age past 2 minutes) is an issue even with a live owner.
    touch -t 202001010000 "$sent"
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer doctor --json 2>/dev/null)" || true
    jq -e '.checks[] | select(.name == "migration_sentinel") | .ok == false' <<< "$out" >/dev/null || fail "doctor: an old sentinel is not an issue"
    rm -f "$sent"
    kill "$live" 2>/dev/null || true

    # 6. Never mkdir -p the data dir: a missing dir under the sentinel stays missing.
    _a1_sandbox sentinel2
    printf '{"pid":999979,"host":"%s","step":"copy"}\n' "$(hostname)" > "$A1_STATE/.migrating"
    rm -rf "$A1_SB/data/deeper"
    "${A1_ENV[@]}" CCTRL_DATA_DIR="$A1_SB/data/deeper/leaf" CCTRL_TEST_SENTINEL_WAIT=1 "$A1_CCTRL" peer send x --from y --allow-unknown --json -- "z" >/dev/null 2>&1 && fail "a writer ran under the sentinel"
    [[ ! -e "$A1_SB/data/deeper" ]] || fail "a writer created the data dir under the sentinel"
    echo "ok: sentinel (checkout mode): writers wait and create nothing, exit 75 with pid/age/step/owner and the resume/rollback hint; doctor info/issue rows"
}

test_migration_sentinel_after_lock_revalidation() {
    _a1_sandbox revalidate
    local mbx="$A1_DATA/messages.jsonl" hook log leaf out
    # The data dir does not exist yet, so the writer creates the leaf, takes the
    # lock, and only then does the sentinel appear (test-mode hook). It must
    # release, remove the empty dir it created, wait, and retry.
    leaf="$A1_SB/data/newleaf"
    log="$A1_SB/hook.log"
    hook="$A1_SB/afterlock.sh"
    cat > "$hook" <<EOF
#!/usr/bin/env bash
[[ -e "$A1_SB/hook.done" ]] && exit 0
: > "$A1_SB/hook.done"
printf '{"pid":$$,"host":"$(hostname)","step":"copy"}\n' > "$A1_STATE/.migrating"
( sleep 1.2
  if [[ -d "$leaf" ]]; then echo "dir present while waiting" >> "$log"; else echo "dir absent while waiting" >> "$log"; fi
  rm -f "$A1_STATE/.migrating" ) &
EOF
    chmod +x "$hook"
    # peer gc takes the mailbox lock first thing, so the lock path itself
    # creates the leaf (a send would have made it earlier, via the registry).
    out="$("${A1_ENV[@]}" CCTRL_DATA_DIR="$leaf" CCTRL_TEST_AFTER_LOCK_HOOK="$hook" "$A1_CCTRL" peer gc --older-than 1d --json 2>&1)" || fail "revalidating writer failed: $out"
    [[ "$(cat "$log" 2>/dev/null)" == "dir absent while waiting" ]] || fail "the writer did not remove its own empty dir while waiting: $(cat "$log" 2>/dev/null)"
    [[ -d "$leaf" && -f "$leaf/messages.jsonl" ]] || fail "the retried writer did not recreate the mailbox"
    [[ ! -e "$leaf/messages.jsonl.lock" ]] || fail "lock left behind"
    echo "ok: a sentinel that appears after the lock makes the writer release, remove its own empty dir, wait and retry"
}

test_json_update_revalidates_after_lock() {
    _a1_sandbox jsonreval
    local hook log out
    mkdir -p "$A1_SB/p"
    "${A1_ENV[@]}" "$A1_CCTRL" peer register firstpeer --dir "$A1_SB/p" --agent codex >/dev/null 2>&1 || fail "setup register failed"
    log="$A1_SB/hook.log"
    hook="$A1_SB/afterlock.sh"
    cat > "$hook" <<EOF
#!/usr/bin/env bash
[[ -e "$A1_SB/hook.done" ]] && exit 0
: > "$A1_SB/hook.done"
printf '{"pid":$$,"host":"$(hostname)","step":"copy"}\n' > "$A1_STATE/.migrating"
( sleep 1.2
  if [[ -e "$A1_DATA/peers.json.lock" ]]; then echo "lock held while waiting" >> "$log"; else echo "lock released while waiting" >> "$log"; fi
  rm -f "$A1_STATE/.migrating" ) &
EOF
    chmod +x "$hook"
    out="$("${A1_ENV[@]}" CCTRL_TEST_AFTER_LOCK_HOOK="$hook" "$A1_CCTRL" peer register secondpeer --dir "$A1_SB/p" --agent codex 2>&1)" || fail "register under a late sentinel failed: $out"
    [[ "$(cat "$log" 2>/dev/null)" == "lock released while waiting" ]] || fail "S5: _cctrl_json_update kept its lock across the sentinel: $(cat "$log" 2>/dev/null)"
    [[ "$(jq 'keys | length' "$A1_DATA/peers.json")" == 2 ]] || fail "retried update lost a peer: $(jq -c 'keys' "$A1_DATA/peers.json")"
    echo "ok: _cctrl_json_update re-validates after the lock (late sentinel: release, wait, retry)"
}

test_lock_link_refuses_directory_swap() {
    _a1_sandbox linkdir
    local lock="$A1_SB/x.lock" tmp="$A1_SB/x.lock.1.2.tmp" rc=0
    eval "$(sed -n '/^_cctrl_lock_link() {/,/^}/p' "$ROOT/cctrl")"
    printf '%10d\n' "$$" > "$tmp"
    # Simulate an old dir-mode process mkdir-ing the lock path between the -d test and ln.
    ln() { mkdir "$2"; command ln "$@"; }
    _cctrl_lock_link "$tmp" "$lock" || rc=$?
    unset -f ln
    [[ "$rc" != 0 ]] || fail "S6: link into a directory was taken as the lock"
    [[ -d "$lock" ]] || fail "setup: the lock path should be the directory"
    [[ -z "$(ls -A "$lock")" ]] || fail "S6: stray link left inside the directory: $(ls -A "$lock")"
    rm -rf "$lock"
    _cctrl_lock_link "$tmp" "$lock" || fail "a normal link failed"
    [[ -f "$lock" && "$lock" -ef "$tmp" ]] || fail "lock is not the tmp inode"
    echo "ok: the bash lock link verifies a regular file with the tmp inode and undoes a link made inside a directory"
}

test_peers_and_shortcuts_updates_are_locked() {
    _a1_sandbox jsonlock
    local i pid failed=0
    local -a pids=()
    mkdir -p "$A1_SB/p"
    for i in 1 2 3 4 5 6 7 8; do
        "${A1_ENV[@]}" "$A1_CCTRL" peer register "lockpeer$i" --dir "$A1_SB/p" --agent codex >/dev/null 2>&1 &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
    [[ "$failed" == 0 ]] || fail "a concurrent register failed"
    [[ "$(jq 'keys | length' "$A1_DATA/peers.json")" == 8 ]] || fail "concurrent registers lost peers: $(jq -c 'keys' "$A1_DATA/peers.json")"
    # Static: every peers.json / shortcuts.json rewrite goes through the locked helper.
    ! grep -n 'mv "\$tmp" "\$PEERS_FILE"\|mv "\$tmp" "\$SHORTCUTS_FILE"' "$ROOT/cctrl" || fail "an unlocked peers/shortcuts rewrite remains"
    [[ "$(grep -c '_cctrl_json_update "\$\(PEERS\|SHORTCUTS\)_FILE"' "$ROOT/cctrl")" -ge 7 ]] || fail "the locked helper is not used at all seven rewrite sites"
    echo "ok: peers.json and shortcuts.json rewrites take the shared lock (8 concurrent registers keep all 8)"
}

test_peer_overview_large_inputs() {
    _a1_sandbox overview
    _a1_register_peers
    # A mailbox far over the argv limit used to fail with "jq: Argument list too long".
    python3 - "$A1_DATA/messages.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w") as f:
    for i in range(1500):
        f.write(json.dumps({"v": 1, "id": "msg_%d" % i, "from": "orchestrator", "to": "comet", "status": "queued",
                            "subject": "", "body": "x" * 2000, "created_at": "2026-11-01T00:00:00Z",
                            "updated_at": "2026-11-01T00:00:00Z"}) + "\n")
PY
    local out
    out="$("${A1_ENV[@]}" "$A1_CCTRL" peer overview --as comet --json 2>&1)" || fail "peer overview failed on a large mailbox: ${out:0:300}"
    jq -e '.mailbox.queued == 1500' <<< "$out" >/dev/null || fail "overview miscounted: ${out:0:300}"
    echo "ok: peer overview passes the doc and mailbox by file, not argv"
}

test_migration_sentinel_hooks_skip_write() {
    # Hooks fail open: under the sentinel the SendMessage log hook waits briefly,
    # then skips its write; with the sentinel gone it writes.
    _a1_sandbox hooksent
    mkdir -p "$A1_DATA"
    printf '0123456789abcdef0123456789abcdef\n' > "$A1_DATA/host-id"
    local log="$A1_DATA/native-sends.0123456789abcdef0123456789abcdef.jsonl" rc=0
    printf '{"pid":999979,"host":"%s","step":"copy"}\n' "$(hostname)" > "$A1_STATE/.migrating"
    _nsl_post toolu_S ok | "${A1_ENV[@]}" CCTRL_HOST_ID_FILE="$A1_DATA/host-id" "$A1_CCTRL" hooks run native-send-log >/dev/null 2>&1 || rc=$?
    [[ "$rc" == 0 ]] || fail "the hook must fail open under the sentinel, got $rc"
    [[ ! -e "$log" ]] || fail "the hook wrote under the migration sentinel"
    rm -f "$A1_STATE/.migrating"
    _nsl_post toolu_S ok | "${A1_ENV[@]}" CCTRL_HOST_ID_FILE="$A1_DATA/host-id" "$A1_CCTRL" hooks run native-send-log >/dev/null 2>&1 || true
    [[ -s "$log" ]] || fail "the hook did not write once the sentinel was gone"
    echo "ok: hooks wait briefly under the migration sentinel, then skip the write and exit 0"
}

test_migration_sentinel_statusline_and_session_log() {
    # B2: statusline and session-log wait <= 5 s under the sentinel, then skip
    # their write, never mkdir the data/costs dir, and never fail the hook.
    _a1_sandbox hookwr
    local payload out rc=0 t0 t1 transcript
    payload='{"model":{"display_name":"Opus"},"cwd":"/tmp/demo","context_window":{"total_input_tokens":500},"rate_limits":{"five_hour":{"used_percentage":12.5},"seven_day":{"used_percentage":3.5}}}'
    printf '{"pid":999979,"host":"%s","step":"copy"}\n' "$(hostname)" > "$A1_STATE/.migrating"
    t0="$(date +%s)"
    out="$("${A1_ENV[@]}" "$A1_SB/root/hooks/statusline.sh" <<< "$payload")" || rc=$?
    t1="$(date +%s)"
    [[ "$rc" == 0 ]] || fail "statusline failed under the sentinel: $rc"
    [[ "$out" == *"Opus | demo | 500"* ]] || fail "statusline must still render under the sentinel: $out"
    (( t1 - t0 <= 9 )) || fail "statusline waited more than the 5 s cap: $((t1 - t0)) s"
    [[ ! -e "$A1_SB/root/data" ]] || fail "statusline re-created the data dir under the sentinel"
    # session-log
    transcript="$A1_SB/t.jsonl"
    printf '%s\n' '{"sessionId":"s1","message":{"role":"assistant","model":"claude-opus-4-8","usage":{"input_tokens":11,"output_tokens":2}}}' > "$transcript"
    rc=0
    jq -nc --arg tp "$transcript" '{transcript_path:$tp, session_id:"s1"}' \
        | "${A1_ENV[@]}" CCTRL_COSTS_DIR="$A1_STATE/costs-moved/costs" python3 "$A1_SB/root/hooks/session-log.py" || rc=$?
    [[ "$rc" == 0 ]] || fail "session-log failed under the sentinel: $rc"
    [[ ! -e "$A1_STATE/costs-moved" ]] || fail "session-log created the costs dir under the sentinel"
    rm -f "$A1_STATE/.migrating"
    "${A1_ENV[@]}" "$A1_SB/root/hooks/statusline.sh" <<< "$payload" >/dev/null || fail "statusline failed after the sentinel cleared"
    [[ -s "$A1_SB/root/data/rate-limits.json" ]] || fail "statusline did not write rate-limits.json once the sentinel was gone"
    jq -nc --arg tp "$transcript" '{transcript_path:$tp, session_id:"s1"}' \
        | "${A1_ENV[@]}" CCTRL_COSTS_DIR="$A1_STATE/costs-ok/costs" python3 "$A1_SB/root/hooks/session-log.py" || fail "session-log failed after the sentinel cleared"
    [[ -s "$A1_STATE/costs-ok/costs/spending.jsonl" ]] || fail "session-log did not write once the sentinel was gone"
    echo "ok: statusline and session-log skip their write (<= 5 s) under the migration sentinel, make no dir, and write after it clears"
}

test_data_dir_writers_honour_sentinel() {
    # B2: no writer of the data/costs dirs may mkdir -p behind a migration.
    _a1_sandbox datamk
    local rc=0 out
    ! grep -nE 'mkdir -p( -m [0-9]+)? "\$(COSTS_DIR|SESSION_METADATA_DIR|PEER_DATA_DIR|snapshot_dir|receipt_dir|lock_root|state_dir|AUTOHEAL_LOG)' "$ROOT/cctrl" \
        || fail "a raw mkdir -p of a data/costs dir remains in cctrl"
    ! grep -nE 'mkdir -p "\$\(dirname "\$(HOSTS_FILE|SHORTCUTS_FILE|archive_file|AUTOHEAL_LOG)"\)"' "$ROOT/cctrl" \
        || fail "a raw mkdir -p of the hosts/shortcuts/archive dir remains in cctrl"
    rm -rf "$A1_DATA"
    printf '{"pid":999979,"host":"%s","step":"copy"}\n' "$(hostname)" > "$A1_STATE/.migrating"
    out="$("${A1_ENV[@]}" CCTRL_TEST_SENTINEL_WAIT=1 "$A1_CCTRL" @add Foo "$A1_SB/home" 2>&1)" || rc=$?
    [[ "$rc" == 75 ]] || fail "@add under the sentinel must exit 75, got $rc: $out"
    [[ ! -e "$A1_DATA" ]] || fail "_shortcuts_init created the data dir under the sentinel"
    rm -f "$A1_STATE/.migrating"
    echo "ok: data/costs-dir writers wait for the sentinel (exit 75) and create nothing; no raw mkdir -p of those dirs remains"
}

test_lock_sweeps_stray_tmp_of_dead_pids() {
    _a1_sandbox straytmp
    local dead=999989 live
    live="$(_a1_sleeper)"
    : > "$A1_DATA/messages.jsonl"
    : > "$A1_DATA/messages.jsonl.lock.$dead.1234.tmp"
    : > "$A1_DATA/messages.jsonl.lock.$live.5678.tmp"
    "${A1_ENV[@]}" "$A1_CCTRL" peer gc --older-than 1d --json >/dev/null 2>&1 || fail "gc failed"
    [[ ! -e "$A1_DATA/messages.jsonl.lock.$dead.1234.tmp" ]] || fail "N4: a dead pid's stray lock temp file was not swept"
    [[ -e "$A1_DATA/messages.jsonl.lock.$live.5678.tmp" ]] || fail "N4: a live pid's temp file was swept"
    kill "$live" 2>/dev/null || true
    echo "ok: acquire sweeps <lock>.<pid>.<rand>.tmp files of dead pids and leaves live ones"
}

test_a1_small_fold_ins() {
    # _host_is_local survives a failing _local_names under set -e (and keeps
    # the read-all-names-first SIGPIPE fix).
    local out
    out="$(cctrl_source_eval '
        _local_names() { printf "%s\n" localhost; return 1; }
        ( set -e; _host_is_local localhost; echo reached )')" || fail "_host_is_local aborted under set -e when _local_names failed"
    [[ "$out" == reached ]] || fail "_host_is_local did not return 0 for localhost: $out"
    sed -n '/^_host_is_local()/,/^}/p' "$ROOT/cctrl" | grep -v '^[[:space:]]*#' | grep -q '< <(_local_names)' && fail "_host_is_local is fed by process substitution again"
    # The restore predecessor lookup no longer pipes a producer into head -n 1.
    ! grep -n '_fleet_live_managers .*| head -n 1' "$ROOT/cctrl" || fail "a producer is still piped into head -n 1 under pipefail"
    echo "ok: _host_is_local is set -e safe; no producer | head -n 1 left at the restore predecessor lookup"
}

test_peer_polling_json_contracts() {
    local data="$TMPDIR/polling-json-data"
    setup_mailbox_peers "$data"

    local out id check recv shown acked rc body_file
    out="$(printf 'hello from stdin\n' | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --body-file - --json)"
    printf '%s\n' "$out" | jq -e '.body == "hello from stdin\n"' >/dev/null || fail "expected stdin body to preserve trailing newline"
    assert_contains "$out" '"status": "queued"'
    assert_not_contains "$out" $'\033['
    id="$(printf '%s\n' "$out" | jq -r '.id')"

    check="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json)"
    assert_contains "$check" '"peer": "comet"'
    assert_contains "$check" '"queued": 1'
    assert_contains "$check" '"delivered_unacked": 0'
    assert_contains "$check" '"oldest_queued_age_seconds":'
    assert_not_contains "$check" $'\033['
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json --exit-on-empty 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected check --exit-on-empty to return 0 while messages are available, got $rc"

    recv="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as comet --json)"
    assert_contains "$recv" '"empty": false'
    printf '%s\n' "$recv" | jq -e '.message.body == "hello from stdin\n"' >/dev/null || fail "expected recv to preserve stdin body"
    assert_contains "$recv" '"status": "delivered"'
    assert_not_contains "$recv" '"status": "acked"'
    shown="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json)"
    assert_contains "$shown" '"status": "delivered"'
    assert_contains "$shown" '"delivered_at": "'
    assert_not_contains "$shown" '"acked_at": "'

    check="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json)"
    assert_contains "$check" '"queued": 0'
    assert_contains "$check" '"delivered_unacked": 1'

    acked="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as comet --json)"
    assert_contains "$acked" '"status": "acked"'
    assert_contains "$acked" '"message": {'
    assert_not_contains "$acked" $'\033['

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json --exit-on-empty 2>&1)" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "expected check --exit-on-empty to return 2 for empty mailbox, got $rc"
    assert_contains "$out" '"queued": 0'
    assert_contains "$out" '"delivered_unacked": 0'

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as comet --json)"
    assert_contains "$out" '"empty": true'
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as comet --json --exit-on-empty 2>&1)" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "expected recv --exit-on-empty to return 2 for empty mailbox, got $rc"
    assert_contains "$out" '"empty": true'

    body_file="$data/body.txt"
    printf 'file body\nsecond line\n' > "$body_file"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --body-file "$body_file" --json)"
    printf '%s\n' "$out" | jq -e '.body == "file body\nsecond line\n"' >/dev/null || fail "expected file body to preserve content"
}

test_peer_polling_identity_and_errors() {
    local data="$TMPDIR/polling-identity-data"
    setup_mailbox_peers "$data"

    local out rc
    out="$(printf 'from env' | CCTRL_DATA_DIR="$data" CCTRL_PEER=orchestrator "$ROOT/cctrl" peer send comet --body-file - --json)"
    assert_contains "$out" '"from": "orchestrator"'
    out="$(CCTRL_DATA_DIR="$data" CCTRL_PEER=comet "$ROOT/cctrl" peer recv --json)"
    assert_contains "$out" '"body": "from env"'
    assert_contains "$out" '"status": "delivered"'

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as missing --json 2>&1)" || rc=$?
    [[ "$rc" -eq 66 ]] || fail "expected unknown peer to exit 66, got $rc"
    assert_contains "$out" '"code": "unknown-peer"'
    assert_not_contains "$out" $'\033['

    # Plan 116 A1: a bad line no longer makes the mailbox unreadable; strict
    # mode (CCTRL_MAILBOX_STRICT=1, for scripts) keeps the exit 65.
    printf '{not-json\n' > "$data/messages.jsonl"
    rc=0
    out="$(CCTRL_MAILBOX_STRICT=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected strict corrupt mailbox to exit 65, got $rc"
    assert_contains "$out" '"code": "mailbox-corrupt"'
    assert_not_contains "$out" $'\033['

    rc=0
    out="$(CCTRL_MAILBOX_STRICT=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as comet --json 2>&1)" || rc=$?
    [[ "$rc" -eq 65 ]] || fail "expected corrupt mailbox recv to exit 65, got $rc"
    assert_contains "$out" '"code": "mailbox-corrupt"'
}

test_peer_mcp_bridge_stdio() {
    local data="$TMPDIR/mcp-bridge-data"
    setup_mailbox_peers "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet halley >/dev/null

    local out rc send_req recv_req show_req bad_req extra_req alias_req message_id shown
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp 2>&1 </dev/null)" || rc=$?
    [[ "$rc" -eq 0 && -z "$out" ]] || fail "expected unconfigured peer mcp to start lazily and exit cleanly on EOF, got $rc: $out"

    out="$(
        {
            printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
            printf '%s\n' '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}'
            printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
        } | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as comet
    )"
    # Assert tool names by MEMBERSHIP, never an exact count/set: plan 025 adds
    # `peer_overview` and pending plan 011 may independently add `say_peer` to the
    # same TOOLS list, so a hardcoded total would be brittle. All 8 original names
    # must remain present (renaming breaks the ~16 live sessions with the current
    # list loaded), plus the new `peer_overview` entry point.
    # Parenthesised `as $names | ...`: jq 1.8 parses `A and B and X as $v | body` as
    # `(A and B and X) as $v | body`, making $names a boolean (broke the CI runner).
    printf '%s\n' "$out" | jq -s -e '
      length == 2
      and .[0].id == 1
      and .[1].id == 2
      and (([.[1].result.tools[].name]) as $names
      | (["whoami","list_peers","resolve_peer","send_message","check_messages","recv_message","show_message","ack_message","peer_overview"] | all(. as $n | $names | index($n) != null)))
    ' >/dev/null || fail "expected MCP tools/list to advertise all 8 original tools plus peer_overview by name"

    local overview_req
    overview_req="$(jq -cn '{jsonrpc:"2.0",id:9,method:"tools/call",params:{name:"peer_overview",arguments:{}}}')"
    out="$(printf '%s\n' "$overview_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as comet)"
    printf '%s\n' "$out" | jq -e '
      .result.structuredContent.ok == true
      and .result.structuredContent.data.identity.name == "comet"
      and (.result.structuredContent.data.peers | type == "array")
      and (.result.structuredContent.data.mailbox | has("queued") and has("delivered_unacked") and has("oldest_queued_age_seconds"))
    ' >/dev/null || fail "expected MCP peer_overview to return identity + peers + mailbox sections"

    send_req="$(jq -cn --arg to comet --arg subject "MCP" --arg body $'hello from mcp\n' '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"send_message",arguments:{to:$to,subject:$subject,body:$body}}}')"
    out="$(printf '%s\n' "$send_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.from == "orchestrator" and .result.structuredContent.data.to == "comet" and .result.structuredContent.data.body == "hello from mcp\n"' >/dev/null || fail "expected MCP send_message to queue body from server identity"
    message_id="$(printf '%s\n' "$out" | jq -r '.result.structuredContent.data.id')"

    show_req="$(jq -cn --arg id "$message_id" '{jsonrpc:"2.0",id:8,method:"tools/call",params:{name:"show_message",arguments:{id:$id}}}')"
    out="$(printf '%s\n' "$show_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as comet)"
    printf '%s\n' "$out" | jq -e --arg id "$message_id" '.result.structuredContent.ok == true and .result.structuredContent.data.id == $id' >/dev/null || fail "expected MCP show_message to allow addressed peer"
    out="$(printf '%s\n' "$show_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as wrong-peer)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.error.code == "forbidden"' >/dev/null || fail "expected MCP show_message to reject unrelated peer"

    recv_req="$(jq -cn '{jsonrpc:"2.0",id:4,method:"tools/call",params:{name:"recv_message",arguments:{}}}')"
    out="$(printf '%s\n' "$recv_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as comet)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.empty == false and .result.structuredContent.data.message.body == "hello from mcp\n" and .result.structuredContent.data.message.status == "delivered"' >/dev/null || fail "expected MCP recv_message to deliver queued message"
    shown="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$message_id" --json)"
    printf '%s\n' "$shown" | jq -e '.status == "delivered" and .acked_at == null' >/dev/null || fail "expected MCP recv side effect to match CLI delivered state"

    bad_req="$(jq -cn '{jsonrpc:"2.0",id:5,method:"tools/call",params:{name:"send_message",arguments:{to:"comet",from:"wrong",body:"bad"}}}')"
    out="$(printf '%s\n' "$bad_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.ok == false and .result.structuredContent.error.code == "validation"' >/dev/null || fail "expected MCP tools to reject from/as arguments"

    extra_req="$(jq -cn '{jsonrpc:"2.0",id:6,method:"tools/call",params:{name:"whoami",arguments:{unexpected:"value"}}}')"
    out="$(printf '%s\n' "$extra_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.ok == false and .result.structuredContent.error.message == "Unexpected argument: unexpected"' >/dev/null || fail "expected MCP tools to reject unexpected arguments"

    alias_req="$(jq -cn --arg to halley --arg body "via alias" '{jsonrpc:"2.0",id:7,method:"tools/call",params:{name:"send_message",arguments:{to:$to,body:$body}}}')"
    out="$(printf '%s\n' "$alias_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true and .result.structuredContent.data.to == "comet"' >/dev/null || fail "expected MCP send_message to canonicalize recipient aliases through CLI"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json)"
    printf '%s\n' "$out" | jq -e '.queued == 1 and .delivered_unacked == 1' >/dev/null || fail "expected alias-addressed MCP message to be visible to canonical peer"
}

test_peer_mcp_initialize_not_blocked_by_discovery() {
    # plan 106 P3b (B4): `peer mcp` must answer `initialize` without waiting on
    # session discovery (22 s on a big fleet; Claude's MCP budget is 30 s). A tmux
    # that stalls 15 s stands in for the slow discovery; the unknown-identity case
    # must still be refused at the first tool call, and nothing may be queued.
    local stall="$TMPDIR/stall-bin" data="$TMPDIR/mcp-init-data" out t0 t1 init
    mkdir -p "$stall"
    printf '#!/bin/sh\nsleep 15\nexit 1\n' > "$stall/tmux"
    chmod +x "$stall/tmux"
    printf '#!/bin/sh\nsleep 15\nexit 1\n' > "$stall/fake-cctrl"
    chmod +x "$stall/fake-cctrl"
    setup_mailbox_peers "$data"
    init='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'

    # (a) the cctrl entry point: no pre-resolve before exec
    t0="$(date +%s)"
    out="$(printf '%s\n' "$init" | PATH="$(_test_path "$stall")" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as ghost-never-registered)"
    t1="$(date +%s)"
    printf '%s\n' "$out" | jq -e '.id == 1 and (.result | has("protocolVersion"))' >/dev/null || fail "expected initialize answer from peer mcp with a stalled tmux, got: $out"
    [[ $((t1 - t0)) -lt 8 ]] || fail "peer mcp initialize waited $((t1 - t0))s on discovery (cctrl entry point)"

    # (b) the python server on its own: no eager whoami against a stalled cctrl
    t0="$(date +%s)"
    out="$(printf '%s\n' "$init" | python3 "$ROOT/lib/peer_mcp.py" --as ghost-never-registered --cctrl "$stall/fake-cctrl")"
    t1="$(date +%s)"
    printf '%s\n' "$out" | jq -e '.id == 1 and (.result | has("protocolVersion"))' >/dev/null || fail "expected initialize answer from peer_mcp.py with a stalled cctrl, got: $out"
    [[ $((t1 - t0)) -lt 8 ]] || fail "peer_mcp.py initialize waited $((t1 - t0))s on cctrl (eager whoami)"

    # (d) show_message with an ALIAS identity sees its own messages; an unknown
    # identity cannot read stored messages
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet halley2 >/dev/null
    local mid show_req
    mid="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --as orchestrator --impersonate --body-file - --json <<< "for comet" | jq -r '.id')"
    show_req="$(jq -cn --arg id "$mid" '{jsonrpc:"2.0",id:5,method:"tools/call",params:{name:"show_message",arguments:{id:$id}}}')"
    out="$(printf '%s\n' "$show_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as halley2)"
    printf '%s\n' "$out" | jq -e '.result.structuredContent.ok == true' >/dev/null || fail "alias identity must see its own message: $out"
    out="$(printf '%s\n' "$show_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as ghost-never-registered)"
    printf '%s\n' "$out" | jq -e '.result.isError == true' >/dev/null || fail "unknown identity must not read messages: $out"

    # (c) an unknown identity cannot send: the first tool call is refused, nothing queued
    local before after send_req
    before="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json | jq -c '[.queued,.delivered_unacked]')"
    send_req="$(jq -cn '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"send_message",arguments:{to:"comet",body:"from a ghost"}}}')"
    out="$(printf '%s\n' "$send_req" | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as ghost-never-registered)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.ok == false' >/dev/null || fail "expected an unknown identity to be refused at send_message, got: $out"
    after="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as comet --json | jq -c '[.queued,.delivered_unacked]')"
    [[ "$before" == "$after" ]] || fail "unknown identity queued a message: $before -> $after"
}

test_peer_overview() {
    # plan 025: `cctrl peer overview` answers who-am-I / who-can-I-reach /
    # do-I-have-mail from a SINGLE session enumeration. Assert all three sections,
    # single enumeration via the fake-tmux list-sessions COUNTER (never timing),
    # and the derived_skipped passthrough when tmux is unavailable.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/overview-data"
    local log="$TMPDIR/overview-enum.log"
    setup_delivery_peers "$data"   # comet(session TMUX--comet), orchestrator(none), offline(none)

    # Queue a message to comet so the mailbox summary is non-trivial.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "orient me" >/dev/null

    # (1) All three sections present, correct identity + mailbox counts.
    local out
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer overview --as comet --json)"
    printf '%s\n' "$out" | jq -e '
        .identity.name == "comet"
        and (.peers | type == "array")
        and .mailbox.queued == 1
        and .mailbox.delivered_unacked == 0
        and (.mailbox | has("oldest_queued_age_seconds"))
    ' >/dev/null || fail "expected peer overview to return identity + peers + mailbox in one call"

    # (2) SINGLE enumeration: exactly one tmux list-sessions for the whole command.
    # Counting the enumeration proves the code path; timing would prove nothing.
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer overview --as comet --json >/dev/null
    local count
    count="$(grep -Ec 'TMUX (-u )?list-sessions' "$log" || true)"
    [[ "$count" -eq 1 ]] || fail "expected exactly 1 session enumeration for peer overview, got $count"

    # (3) derived_skipped passthrough: with tmux unavailable the manual identity and
    # mailbox counts still resolve, no derived peers appear, and the skip reason is
    # surfaced instead of failing the whole call.
    out="$(PATH="$(_test_path --sbin)" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer overview --as comet --json)"
    printf '%s\n' "$out" | jq -e '
        .derived_skipped == true
        and .derived_skip_reason == "tmux unavailable"
        and .identity.name == "comet"
        and .mailbox.queued == 1
        and ([.peers[] | select(.source == "derived")] | length) == 0
    ' >/dev/null || fail "expected peer overview to pass through derived_skipped with identity + mailbox intact"

    echo "ok: peer overview — one enumeration, three sections, derived_skipped passthrough"
}

test_peer_send_deliver_outcomes() {
    # plan 027: `peer send --deliver` classifies into five named outcomes with the
    # exact exit codes the plan specifies.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/send-deliver-outcomes-data"
    local log="$TMPDIR/send-deliver-outcomes.log"; : > "$log"
    setup_delivery_peers "$data"   # comet(session TMUX--comet), orchestrator(none), offline(none)
    local out rc

    # (1) live tmux peer -> sent-and-nudged, exit 0.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --deliver --json -- "live one")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected live nudge to exit 0, got $rc"
    printf '%s\n' "$out" | jq -e '.ok == true and .outcome == "sent-and-nudged" and .delivered == true and .to == "comet" and (.message_id | startswith("msg_"))' >/dev/null || fail "expected sent-and-nudged outcome"

    # (2) mailbox-only peer -> sent-and-queued, exit 0.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --deliver --json -- "queue one")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected mailbox-only send-deliver to exit 0, got $rc"
    printf '%s\n' "$out" | jq -e '.ok == true and .outcome == "sent-and-queued" and .delivered == false and (.message_id | startswith("msg_"))' >/dev/null || fail "expected sent-and-queued outcome"

    # (3) busy/modal pane -> sent-but-deferred, exit 0 since plan 110 (the
    # recipient is bell-enabled, so its Stop bell rings), do-not-resend hint.
    local codex_modal
    codex_modal="$(printf '%s\n' '● working' $'│ Allow Codex to run `npm test`? │' '│ No, and tell Codex what to do differently │')"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_CAPTURE_PANE="$codex_modal" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --deliver --json -- "busy one")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected sent-but-deferred to exit 0 (plan 110), got $rc"
    printf '%s\n' "$out" | jq -e '.ok == true and .outcome == "sent-but-deferred" and .delivered == false and (.message_id | startswith("msg_"))' >/dev/null || fail "expected sent-but-deferred outcome"
    printf '%s\n' "$out" | jq -e '(.hint | contains("do not re-send")) and (.hint | contains("peer deliver") | not)' >/dev/null || fail "expected deferred hint to say queued, do not re-send: $out"

    # (4) paste failure -> sent-but-undelivered, message still queued, exit non-zero.
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_PASTE_FAIL=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --deliver --json -- "paste fail one")" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected sent-but-undelivered to exit non-zero"
    printf '%s\n' "$out" | jq -e '.ok == false and .outcome == "sent-but-undelivered" and (.message_id | startswith("msg_"))' >/dev/null || fail "expected sent-but-undelivered outcome"
    printf '%s\n' "$out" | jq -e '(.hint | contains("do not re-send")) and (.hint | contains("peer deliver") | not)' >/dev/null || fail "expected undelivered hint to say queued, do not re-send: $out"
    local pf_id; pf_id="$(printf '%s\n' "$out" | jq -r '.message_id')"
    jq -s -e --arg id "$pf_id" 'any(.[]; .id == $id and .status == "queued")' "$data/messages.jsonl" >/dev/null || fail "expected paste-failed reply to stay queued"

    # (5) send failure -> send-failed, nothing queued, exit non-zero.
    local before after
    before="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send ghostnobody --from orchestrator --deliver --json -- "nope")" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected send-failed to exit non-zero"
    printf '%s\n' "$out" | jq -e '.ok == false and .outcome == "send-failed"' >/dev/null || fail "expected send-failed outcome"
    after="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    [[ "$before" == "$after" ]] || fail "expected send-failed to queue nothing (was $before, now $after)"

    echo "ok: peer send --deliver classifies all five outcomes with correct exit codes"
}

test_peer_send_sender_binding_refuses_mismatch() {
    # plan 077: a tmux-hosted caller can only send AS its own live tmux session
    # (or a role alias bound to it) — never a literal, possibly-stale/reused
    # session name — unless --impersonate is given. Closes msg_20260927_175609_8f2f78.
    # TMUX_FAKE_PANE_PID=__current__ makes the fake tmux report this test
    # process's own pid as the pane pid, so _session_current_name's pane-
    # ancestry check (it doesn't trust bare $TMUX alone) resolves trivially.
    local bin="$TMPDIR/bindbin" data="$TMPDIR/peer-bind-data"
    mkdir -p "$bin" "$data" "$CCTRL_SESSION_METADATA_DIR"
    make_fake_tmux "$bin/tmux"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--sender-a.json" <<'JSON'
{"name":"TMUX--sender-a","agent":"claude","created_at":"2026-09-27T10:00:00Z","cctrl_managed":true}
JSON
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--sender-b.json" <<'JSON'
{"name":"TMUX--sender-b","agent":"claude","created_at":"2026-09-27T10:05:00Z","cctrl_managed":true}
JSON
    PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register mailbox-only --dir /tmp/mo --agent codex >/dev/null

    local before=0 after=0 out rc=0
    [[ -f "$data/messages.jsonl" ]] && before="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--sender-a TMUX--sender-b" TMUX_FAKE_SESSION_NAME="TMUX--sender-a" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as TMUX--sender-b --json -- "impersonation attempt" 2>&1)" || rc=$?
    [[ "$rc" -eq 66 ]] || fail "expected exit 66 for a sender that isn't the caller's own tmux session, got $rc"
    assert_contains "$out" "not your session"
    [[ -f "$data/messages.jsonl" ]] && after="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    [[ "$before" == "$after" ]] || fail "expected no message written on sender-binding refusal (was $before, now $after)"

    # Sending as yourself still works, and records the plan-077 audit fields.
    rc=0
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--sender-a TMUX--sender-b" TMUX_FAKE_SESSION_NAME="TMUX--sender-a" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as TMUX--sender-a --json -- "as myself")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected send as own session to succeed"
    printf '%s\n' "$out" | jq -e '.audit.requested_from == "TMUX--sender-a"' >/dev/null || fail "expected requested_from audit field"
    printf '%s\n' "$out" | jq -e '.audit.requested_to == "mailbox-only"' >/dev/null || fail "expected requested_to audit field"
    printf '%s\n' "$out" | jq -e '.audit.caller_tmux_session == "TMUX--sender-a"' >/dev/null || fail "expected caller_tmux_session audit field"
    printf '%s\n' "$out" | jq -e '(.audit | has("impersonated")) | not' >/dev/null || fail "expected no impersonated audit field when --impersonate wasn't used"

    # --impersonate overrides the binding refusal on purpose, and is recorded.
    rc=0
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--sender-a TMUX--sender-b" TMUX_FAKE_SESSION_NAME="TMUX--sender-a" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as TMUX--sender-b --impersonate --json -- "on purpose")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected --impersonate to override the sender-binding refusal"
    printf '%s\n' "$out" | jq -e '.audit.impersonated == true' >/dev/null || fail "expected impersonated audit field to record the override"

    echo "ok: peer send binds the sender to the caller's own tmux session unless --impersonate"
}

test_peer_send_refuses_when_caller_tmux_session_unresolved() {
    # plan 091: `_peer_cmd_send` used to swallow `_session_current_name`'s
    # failure (`|| true`) into the SAME empty-string fail-open path used for
    # the legitimate "not in tmux at all" case -- so a caller whose own
    # identity couldn't be verified (a stale/inherited session state) could
    # still `--as` any peer, exactly the misroute shape plan 077 was meant to
    # close. Reproduces the validator's sandbox scenario: $TMUX is set
    # (genuinely in a tmux pane) but the process isn't a descendant of any
    # pane in the session tmux reports as current (no
    # TMUX_FAKE_PANE_PID=__current__, so the fake pane pid never matches this
    # test's own pid) -- the same shape `_session_process_in_session` is
    # meant to catch for a stale/inherited CCTRL_SESSION_NAME.
    local bin="$TMPDIR/unresolvedbin" data="$TMPDIR/peer-unresolved-data"
    mkdir -p "$bin" "$data" "$CCTRL_SESSION_METADATA_DIR"
    make_fake_tmux "$bin/tmux"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--sender-b.json" <<'JSON'
{"name":"TMUX--sender-b","agent":"claude","created_at":"2026-09-27T10:05:00Z","cctrl_managed":true}
JSON
    PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register mailbox-only --dir /tmp/mo --agent codex >/dev/null
    PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register mailbox-sender --dir /tmp/ms --agent codex >/dev/null

    local before=0 after=0 out rc=0
    [[ -f "$data/messages.jsonl" ]] && before="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_SESSION_NAME="TMUX--stale-inherited" TMUX_FAKE_SESSIONS="TMUX--sender-b" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as TMUX--sender-b --json -- "unresolved caller attempt" 2>&1)" || rc=$?
    [[ "$rc" -eq 66 ]] || fail "expected exit 66 when the caller's own tmux session can't be resolved, got $rc"
    assert_contains "$out" "Cannot verify"
    [[ -f "$data/messages.jsonl" ]] && after="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
    [[ "$before" == "$after" ]] || fail "expected no message written when the caller is unresolved (was $before, now $after)"

    # --impersonate still overrides it, on purpose, and the anomaly is audited.
    rc=0
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_SESSION_NAME="TMUX--stale-inherited" TMUX_FAKE_SESSIONS="TMUX--sender-b" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as TMUX--sender-b --impersonate --json -- "on purpose")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected --impersonate to override the unresolved-caller refusal"
    printf '%s\n' "$out" | jq -e '.audit.caller_unresolved == true' >/dev/null || fail "expected caller_unresolved audit field to record the anomaly even when overridden"
    printf '%s\n' "$out" | jq -e '(.audit | has("caller_tmux_session")) | not' >/dev/null || fail "expected no caller_tmux_session audit field when it couldn't be resolved"

    # Genuinely not in tmux at all (no $TMUX) is completely unaffected --
    # still the pre-091 fail-open behavior, per plan 091's "not in scope".
    rc=0
    out="$(PATH="$bin:$PATH" TMUX_FAKE_SESSIONS="TMUX--sender-b" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as TMUX--sender-b --json -- "not in tmux at all")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected a send with no \$TMUX at all to still fail open, got $rc"
    printf '%s\n' "$out" | jq -e '(.audit | has("caller_unresolved")) | not' >/dev/null || fail "expected no caller_unresolved audit field for the legitimate not-in-tmux case"

    # An unresolved caller sending AS a peer with no tmux binding at all
    # (mailbox-only, no --session at registration) has nothing to
    # impersonate, so it must stay exempt exactly like a resolved caller
    # sending as one already is (2026-09-29 eng review: an earlier version of
    # this fix refused this case too, which was stricter than the known-
    # caller case and outside plan 091's scope).
    rc=0
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_SESSION_NAME="TMUX--stale-inherited" TMUX_FAKE_SESSIONS="TMUX--sender-b" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send mailbox-only --as mailbox-sender --json -- "unresolved caller, mailbox-only sender" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected an unresolved caller sending as a peer with no tmux binding to still succeed, got $rc: $out"

    echo "ok: peer send refuses rather than silently fail-opening when the caller's own tmux session can't be resolved"
}

test_peer_send_recipient_created_at_is_audit_only() {
    # plan 077 (2026-09-28 eng review): an earlier version of this change
    # refused sending to any recipient whose derived-peer created_at postdated
    # the caller's own session start, on the theory that it might have been
    # reissued. That's also true of every ordinary session spawned after the
    # caller (a fleet manager messaging a freshly spawned worker, a reply to
    # it, restore-order-dependent sends), so it refused normal fleet traffic
    # far more often than it caught an actual reissue. Dropped; the field is
    # recorded for audit only. See docs/plans/075 for the open design
    # question on a real, non-false-positive-prone freshness check.
    local bin="$TMPDIR/reissuebin" data="$TMPDIR/peer-reissue-data"
    mkdir -p "$bin" "$data" "$CCTRL_SESSION_METADATA_DIR"
    make_fake_tmux "$bin/tmux"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--recip-a.json" <<'JSON'
{"name":"TMUX--recip-a","agent":"claude","created_at":"2026-09-20T10:00:00Z","cctrl_managed":true}
JSON
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--recip-b.json" <<'JSON'
{"name":"TMUX--recip-b","agent":"claude","created_at":"2026-09-25T10:00:00Z","cctrl_managed":true}
JSON

    # A recipient session created AFTER the caller's own session started (the
    # shape that used to be refused) sends fine, and the audit field reflects
    # the recipient's actual registration time.
    local out rc=0
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--recip-a TMUX--recip-b" TMUX_FAKE_SESSION_NAME="TMUX--recip-a" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send TMUX--recip-b --from TMUX--recip-a --json -- "newer worker")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected send to a recipient newer than the caller's own session to succeed (got $rc)"
    printf '%s\n' "$out" | jq -e '.audit.recipient_created_at == "2026-09-25T10:00:00Z"' >/dev/null || fail "expected recipient_created_at audit field to reflect the recipient's own created_at"

    # A recipient older than the caller also sends fine, with its own audit value.
    rc=0
    out="$(PATH="$bin:$PATH" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--recip-a TMUX--recip-b" TMUX_FAKE_SESSION_NAME="TMUX--recip-b" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send TMUX--recip-a --from TMUX--recip-b --json -- "older peer")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected send to a recipient older than the caller's own session to succeed"
    printf '%s\n' "$out" | jq -e '.audit.recipient_created_at == "2026-09-20T10:00:00Z"' >/dev/null || fail "expected recipient_created_at audit field for the older recipient"

    echo "ok: peer send records recipient_created_at for audit without refusing on recency"
}

test_peer_send_sender_binding_applies_to_remote_recipients() {
    # plan 077 (2026-09-28 eng review, finding #2): the sender-binding check
    # must not be bypassable just by sending to a peer that lives on another
    # host. `_peer_send_and_deliver`'s cross-machine hop used to SSH straight
    # out to `_peer_send_and_deliver_remote`, skipping the local
    # `_peer_cmd_send` path entirely — the only vantage point where
    # `$TMUX`/pane ancestry are meaningful (the remote host never sees them
    # over a non-interactive SSH command).
    make_fake_ssh "$TMPDIR/ssh"
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/peer-remote-bind-data" hosts="$TMPDIR/peer-remote-bind-hosts.json"
    local log="$TMPDIR/peer-remote-bind-ssh.log"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    : > "$log"
    printf '{"studio":{"hostname":"studio.invalid","user":"tester"}}\n' > "$hosts"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--remotebind-a.json" <<'JSON'
{"name":"TMUX--remotebind-a","agent":"claude","created_at":"2026-09-27T10:00:00Z","cctrl_managed":true}
JSON
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--remotebind-b.json" <<'JSON'
{"name":"TMUX--remotebind-b","agent":"claude","created_at":"2026-09-27T10:05:00Z","cctrl_managed":true}
JSON
    CCTRL_DATA_DIR="$data" CCTRL_HOSTS_FILE="$hosts" "$ROOT/cctrl" peer register faraway --host studio --agent codex --session TMUX--faraway >/dev/null

    # Impersonating a different (also live) session while messaging a remote
    # peer is refused, and SSH is never invoked.
    local out rc=0
    out="$(PATH="$TMPDIR:$PATH" SSH_LOG="$log" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--remotebind-a TMUX--remotebind-b" TMUX_FAKE_SESSION_NAME="TMUX--remotebind-a" CCTRL_DATA_DIR="$data" CCTRL_HOSTS_FILE="$hosts" "$ROOT/cctrl" peer send faraway --as TMUX--remotebind-b --deliver --json -- "should not ssh" 2>&1)" || rc=$?
    [[ "$rc" -eq 66 ]] || fail "expected exit 66 for a mismatched sender routed to a remote peer, got $rc"
    assert_not_contains "$(cat "$log")" "SSH"

    # Sending as yourself still proceeds to the remote hop (SSH gets called).
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" SSH_LOG="$log" TMUX="fake,1,0" TMUX_FAKE_PANE_PID=__current__ TMUX_FAKE_SESSIONS="TMUX--remotebind-a TMUX--remotebind-b" TMUX_FAKE_SESSION_NAME="TMUX--remotebind-a" CCTRL_DATA_DIR="$data" CCTRL_HOSTS_FILE="$hosts" "$ROOT/cctrl" peer send faraway --as TMUX--remotebind-a --deliver --json -- "should ssh" 2>&1)" || true
    assert_contains "$(cat "$log")" "SSH"

    # Plan 091: an unresolved caller (here, no TMUX_FAKE_PANE_PID=__current__,
    # so pane ancestry can't confirm this process belongs to
    # TMUX--remotebind-a even though $TMUX/TMUX_FAKE_SESSION_NAME claim it)
    # is refused before the remote hop too, not just a real mismatch.
    : > "$log"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" SSH_LOG="$log" TMUX="fake,1,0" TMUX_FAKE_SESSIONS="TMUX--remotebind-a TMUX--remotebind-b" TMUX_FAKE_SESSION_NAME="TMUX--remotebind-a" CCTRL_DATA_DIR="$data" CCTRL_HOSTS_FILE="$hosts" "$ROOT/cctrl" peer send faraway --as TMUX--remotebind-a --deliver --json -- "unresolved, should not ssh" 2>&1)" || rc=$?
    [[ "$rc" -eq 66 ]] || fail "expected exit 66 for an unresolved caller routed to a remote peer, got $rc"
    assert_contains "$out" "sender-unresolved"
    assert_not_contains "$(cat "$log")" "SSH"

    echo "ok: peer send's sender-binding check also applies before a cross-machine SSH hop"
}
