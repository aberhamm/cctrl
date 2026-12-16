#!/usr/bin/env bash
# health-check.sh — post-spawn health check for cctrl detached sessions.
#
# Polls the tmux pane, matches against known blocking prompts from the shared
# pattern table, auto-dismisses safe prompts, and reports the session's actual
# readiness via session metadata.
#
# Exports: _health_check_run <session_name> <agent_type> <timeout_seconds>
# Needs from cctrl: _tmux_run_with_timeout, _tmux_says_gone,
# _session_update_metadata_field.
#
# Returns 0, except 1 when the agent exited during startup (health_status
# "exited"). Status is also recorded in session metadata (health_status).
#
# "ready" needs positive evidence: the agent's input prompt visible, with no
# blocking modal, on consecutive polls. A blank or still-booting pane is not
# ready; the old "no modal seen for 3s" rule reported ready before Claude
# had drawn its composer, so a brief sent right after start was lost.
# The prompt alone is not enough either: an agent can draw it and die a few
# seconds later (a probe died 6 s in, after the check had said ready at 2 s).
# Ready therefore also needs the agent to be up CCTRL_HC_MIN_ALIVE_SECONDS
# (default 8; 0 turns the wait off) into the check; until then the check only
# watches for its end. A healthy launch takes about 8 s longer for it.
# An agent that dies after that window is not caught here.
#
# Compatible with bash 3.2 (macOS default) — no associative arrays.

# Source the shared pattern table (guard prevents double-source)
_HC_SCRIPT_DIR="${_HC_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
# shellcheck source=lib/health-check-patterns.sh
source "$_HC_SCRIPT_DIR/health-check-patterns.sh"

# Transition guard helpers — uses a delimiter-separated string instead of
# associative arrays for bash 3.2 compatibility.
_hc_is_dismissed() {
    local idx="$1" dismissed="$2"
    case ",$dismissed," in
        *,"$idx",*) return 0 ;;
        *) return 1 ;;
    esac
}

_hc_mark_dismissed() {
    local idx="$1" dismissed="$2"
    if [[ -z "$dismissed" ]]; then
        printf '%s' "$idx"
    else
        printf '%s,%s' "$dismissed" "$idx"
    fi
}

# The agent's input line: Claude Code draws "❯", Codex "›". Callers pass the
# visible screen only (scrollback keeps dismissed dialogs). Any numbered
# selector on screen ("❯ 1. Yes", Codex's "› 1. Update now") is a modal that
# would swallow input, even when a composer line is drawn behind it. So is an
# unnumbered one: its selected option ("❯ No, exit") looks exactly like a
# composer line, and only the selector footer tells them apart.
_hc_prompt_visible() {
    local screen="$1"
    printf '%s\n' "$screen" | grep -E '^[[:space:]│|]*[❯›][[:space:]]+[0-9]+\.' >/dev/null 2>&1 && return 1
    printf '%s\n' "$screen" | grep -E 'Enter to confirm|Esc to cancel|Press [Ee]nter to continue' >/dev/null 2>&1 && return 1
    printf '%s\n' "$screen" | grep -E '^[[:space:]│|]*[❯›]([[:space:]]|$)' >/dev/null 2>&1
}

# _hc_select_option <session> <option text>
# Press Down until "❯ <option text>" is the selected line of the visible
# screen, then Enter. Returns 1 without pressing Enter if the option never
# becomes selected.
_hc_select_option() {
    local session_name="$1" option="$2" tries=0 screen
    local selected="^[[:space:]│|]*[❯›][[:space:]]+${option}"
    while (( tries < 6 )); do
        if _tmux_run_with_timeout capture-pane -p -t "=$session_name:" 2>/dev/null; then
            screen="$TMUX_RUN_OUTPUT"
            if printf '%s\n' "$screen" | grep -E "$selected" >/dev/null 2>&1; then
                _tmux_run_with_timeout send-keys -t "=$session_name:" Enter 2>/dev/null || return 1
                return 0
            fi
        fi
        _tmux_run_with_timeout send-keys -t "=$session_name:" Down 2>/dev/null || return 1
        tries=$((tries + 1))
        sleep "${CCTRL_HC_SELECT_DELAY:-0.2}"
    done
    return 1
}

_hc_report_exit() {
    local session_name="$1" reason="$2" capture="$3"
    _session_update_metadata_field "$session_name" health_status "exited" 2>/dev/null || true
    _session_update_metadata_field "$session_name" health_reason "$reason" 2>/dev/null || true
    echo -e "${RED}✗${RESET}  Health check: agent exited during startup — $reason" >&2
    if [[ -n "$capture" ]]; then
        echo -e "${DIM}  Last 20 lines of pane:${RESET}" >&2
        printf '%s\n' "$capture" | grep -v '^[[:space:]]*$' | tail -20 >&2
    fi
}

_hc_report_ready() {
    _session_update_metadata_field "$1" health_status "ready" 2>/dev/null || true
    echo -e "${GREEN}✓${RESET}  Health check: session ready" >&2
}

_health_check_run() {
    local session_name="$1"
    local agent_type="${2:-claude}"
    local timeout_seconds="${3:-30}"
    # Read in base 10: bash arithmetic takes a leading 0 as octal, so "08"
    # was an error ("value too great for base") rather than 8. Anything that
    # is not all digits ("8s", "1.5", "abc") falls back to 30: in arithmetic
    # it would raise a bash error that abandons the caller under set -e.
    if [[ "$timeout_seconds" =~ ^[0-9]+$ ]]; then
        timeout_seconds=$(( 10#$timeout_seconds ))
    else
        timeout_seconds=30
    fi
    local poll_interval="${CCTRL_HC_POLL_INTERVAL:-1}"
    local stable_threshold="${CCTRL_HC_STABLE_THRESHOLD:-2}"
    # elapsed_incr: always at least 1 to prevent infinite loops when poll_interval=0
    local elapsed_incr="$poll_interval"
    (( elapsed_incr < 1 )) && elapsed_incr=1
    # Counted in the check's own poll time (elapsed), which never runs ahead
    # of the clock. Kept below the timeout, so the last look at the pane
    # comes before the window closes.
    local min_alive="${CCTRL_HC_MIN_ALIVE_SECONDS:-8}"
    [[ "$min_alive" =~ ^[0-9]+$ ]] || min_alive=8
    min_alive=$(( 10#$min_alive ))
    (( min_alive < timeout_seconds )) || min_alive=$(( timeout_seconds > 0 ? timeout_seconds - 1 : 0 ))
    local prompt_seen=false

    # Load patterns for this agent type
    _hc_patterns_for_agent "$agent_type"
    local pattern_count="${#HC_PATTERN[@]}"

    # Transition guard: comma-separated list of dismissed pattern indices
    local dismissed=""

    local elapsed=0
    local stable_count=0
    local capture="" last_capture=""

    # With routing on, ask the primary itself, where every launch is created:
    # the router asks another server when the primary does not answer.
    local gone=0 unanswered="" asked_at
    local -a ask=(has-session -t "=$session_name")
    [[ -z "${_CCTRL_TMUX_PRIMARY:-}" ]] || ask=(-S "$_CCTRL_TMUX_PRIMARY" "${ask[@]}")

    echo -e "${DIM}  Health check: polling $session_name (${timeout_seconds}s timeout)...${RESET}" >&2

    while (( elapsed < timeout_seconds )); do
        # A session that is gone died during startup; nothing will become ready.
        # That needs two answers in a row, a pause apart, that the session or
        # its server is gone. Any other failure is no answer: ask again at the
        # next poll, and count the time a hanging tmux took.
        asked_at=$SECONDS
        if _tmux_run_with_timeout "${ask[@]}" 2>/dev/null; then
            gone=0; unanswered=""
        elif _tmux_says_gone "${TMUX_RUN_ERROR:-}"; then
            gone=$((gone + 1))
            if (( gone >= 2 )); then
                _hc_report_exit "$session_name" "tmux session ended during startup" "$last_capture"
                return 1
            fi
            sleep 0.3
            continue
        else
            gone=0; unanswered=" (tmux did not answer)"
            elapsed=$((elapsed + elapsed_incr + SECONDS - asked_at))
            sleep "$poll_interval"
            continue
        fi
        # Capture the last 40 lines of pane output
        if ! _tmux_run_with_timeout capture-pane -p -S -40 -t "=$session_name:" 2>/dev/null; then
            # Pane not ready yet — keep trying
            sleep "$poll_interval"
            elapsed=$((elapsed + elapsed_incr))
            continue
        fi
        capture="$TMUX_RUN_OUTPUT"

        # session-wrapper.sh prints this line and holds the pane open when the
        # agent exits during startup, so its error output can be reported.
        local exit_line
        exit_line="$(printf '%s\n' "$capture" | grep -E '^cctrl: (claude|codex) exited with status' | tail -1)" || true
        if [[ -n "$exit_line" ]]; then
            _hc_report_exit "$session_name" "$exit_line" "$capture"
            return 1
        fi

        # The prompt was up on consecutive polls: only the agent's end can
        # change the answer now (the checks above), until it has stayed up.
        if $prompt_seen; then
            if (( elapsed >= min_alive )); then
                _hc_report_ready "$session_name"
                return 0
            fi
            last_capture="$capture"
            sleep "$poll_interval"
            elapsed=$((elapsed + elapsed_incr))
            continue
        fi

        # Match against pattern table
        local matched=false
        local i
        for (( i = 0; i < pattern_count; i++ )); do
            if printf '%s\n' "$capture" | grep -E "${HC_PATTERN[$i]}" >/dev/null 2>&1; then
                matched=true
                case "${HC_ACTION[$i]}" in
                    auto-dismiss)
                        if ! _hc_is_dismissed "$i" "$dismissed"; then
                            # First match — auto-dismiss
                            dismissed="$(_hc_mark_dismissed "$i" "$dismissed")"
                            echo -e "${DIM}  Health check: auto-dismissing ${HC_LABEL[$i]}${RESET}" >&2
                            _tmux_run_with_timeout send-keys -t "=$session_name:" "${HC_KEYS[$i]}" 2>/dev/null || true
                        fi
                        # Already dismissed — wait for prompt to clear
                        ;;
                    auto-select)
                        # Unnumbered selector whose default is destructive
                        # (folder trust defaults to "No, exit"). Move the
                        # selection down until KEYS (the wanted option) is the
                        # selected line, and press Enter only once the screen
                        # confirms it. Never Enter on anything else.
                        if ! _hc_is_dismissed "$i" "$dismissed"; then
                            dismissed="$(_hc_mark_dismissed "$i" "$dismissed")"
                            if _hc_select_option "$session_name" "${HC_KEYS[$i]}"; then
                                echo -e "${DIM}  Health check: answered ${HC_LABEL[$i]} with \"${HC_KEYS[$i]}\"${RESET}" >&2
                            else
                                _session_update_metadata_field "$session_name" health_status "needs-human" 2>/dev/null || true
                                _session_update_metadata_field "$session_name" health_reason "${HC_LABEL[$i]}" 2>/dev/null || true
                                [[ -n "${HC_HINT[$i]:-}" ]] && _session_update_metadata_field "$session_name" health_info "${HC_HINT[$i]}" 2>/dev/null
                                echo -e "${YELLOW}⚠${RESET}  Health check: ${HC_LABEL[$i]} — could not select \"${HC_KEYS[$i]}\"; requires human intervention" >&2
                                [[ -n "${HC_HINT[$i]:-}" ]] && echo -e "${DIM}  Info: ${HC_HINT[$i]}${RESET}" >&2
                                return 0
                            fi
                        fi
                        ;;
                    needs-human)
                        # Extract info if regex provided
                        local extracted=""
                        if [[ -n "${HC_KEYS[$i]}" ]]; then
                            extracted="$(printf '%s\n' "$capture" | grep -oE "${HC_KEYS[$i]}" | head -1)" || true
                        fi
                        _session_update_metadata_field "$session_name" health_status "needs-human" 2>/dev/null || true
                        _session_update_metadata_field "$session_name" health_reason "${HC_LABEL[$i]}" 2>/dev/null || true
                        echo -e "${YELLOW}⚠${RESET}  Health check: ${HC_LABEL[$i]} — requires human intervention" >&2
                        if [[ -z "$extracted" && -n "${HC_HINT[$i]:-}" ]]; then
                            extracted="${HC_HINT[$i]}"
                        fi
                        if [[ -n "$extracted" ]]; then
                            _session_update_metadata_field "$session_name" health_info "$extracted" 2>/dev/null || true
                            echo -e "${DIM}  Info: $extracted${RESET}" >&2
                        fi
                        return 0
                        ;;
                    info-only)
                        # Log and continue
                        ;;
                esac
                stable_count=0
                break
            fi
        done

        local screen=""
        if ! $matched && _tmux_run_with_timeout capture-pane -p -t "=$session_name:" 2>/dev/null; then
            screen="$TMUX_RUN_OUTPUT"
        fi
        if ! $matched && ! _hc_prompt_visible "$screen"; then
            stable_count=0
        elif ! $matched; then
            stable_count=$((stable_count + 1))
            if (( stable_count >= stable_threshold )); then
                if (( elapsed >= min_alive )); then
                    _hc_report_ready "$session_name"
                    return 0
                fi
                prompt_seen=true
                echo -e "${DIM}  Health check: prompt is up; watching that the agent stays up for ${min_alive}s...${RESET}" >&2
            fi
        fi

        last_capture="$capture"
        sleep "$poll_interval"
        elapsed=$((elapsed + elapsed_incr))
    done

    # The prompt was up and no end was seen (a hanging tmux can use up the
    # time before the window closes).
    if $prompt_seen; then
        _hc_report_ready "$session_name"
        return 0
    fi

    # Timeout
    _session_update_metadata_field "$session_name" health_status "timeout" 2>/dev/null || true
    echo -e "${YELLOW}⚠${RESET}  Health check: timed out after ${timeout_seconds}s${unanswered}" >&2
    if [[ -n "$last_capture" ]]; then
        echo -e "${DIM}  Last 20 lines of pane:${RESET}" >&2
        printf '%s\n' "$last_capture" | tail -20 >&2
    fi
    return 0
}
