#!/usr/bin/env bash
# Statusline script for Claude Code
# Displays context window bar + captures rate_limits to disk

# Private modes for what this hook writes (plan 116 A0). It is a leaf: it
# starts nothing long-lived, so no child inherits the umask.
umask 077
# The tree, resolved (-P), so the shared resolver can see the .installed
# marker of an installed release. Paths come from lib/paths.sh, which runs no
# subprocess: this hook renders constantly and never spawns cctrl.
CCTRL_DIR="$(cd -P "$(dirname "$0")/.." && pwd -P)"
# A partial copy of the tree without lib/ keeps the old default.
if [[ -r "$CCTRL_DIR/lib/paths.sh" ]]; then
    # shellcheck source=../lib/paths.sh
    source "$CCTRL_DIR/lib/paths.sh"
    _cctrl_paths_resolve "$CCTRL_DIR"
else
    _CCTRL_P_STORE_DATA_DIR="$CCTRL_DIR/data"
    _CCTRL_P_RATE_LIMITS_FILE="$_CCTRL_P_STORE_DATA_DIR/rate-limits.json"
    _CCTRL_P_RATE_LIMITS_HISTORY="$_CCTRL_P_STORE_DATA_DIR/rate-limits-history.jsonl"
fi
DATA_DIR="$_CCTRL_P_STORE_DATA_DIR"

input=$(cat)

# ── Display: context window ──────────────────────────────────────────
model=$(echo "$input" | jq -r '.model.display_name // "?"')
project_path=$(echo "$input" | jq -r '.workspace.project_dir // .cwd // ""')
project_leaf="${project_path##*/}"
project_parent_path="${project_path%/*}"
project_parent="${project_parent_path##*/}"
if [[ "$project_parent" == "Obsidian Vault" || "$project_parent" == "obsidian-vault-work" ]]; then
    project="Obsidian/$project_leaf"
else
    project="$project_leaf"
fi
tokens=$(echo "$input" | jq -r '.context_window.total_input_tokens // 0')
tokens_fmt=$(awk -v t="$tokens" 'BEGIN {
    if (t >= 1000000) printf "%.1fM", t/1000000
    else if (t >= 1000) printf "%.1fk", t/1000
    else printf "%d", t
}')

# Bridge label (plan 071 phase 8): this session's own CCTRL_SESSION_PROFILE,
# never the configured default or the legacy single-machine .active-profile
# file (both would be wrong under concurrent profiles). Shown only when the
# auth backend isn't the subscription default, so a plain personal session's
# line stays unchanged.
bridge_prefix=""
if [[ -n "${CCTRL_SESSION_AUTH_BACKEND:-}" && "$CCTRL_SESSION_AUTH_BACKEND" != "subscription" ]]; then
    bridge_prefix="[${CCTRL_SESSION_PROFILE:-unknown}·${CCTRL_SESSION_AUTH_BACKEND}] "
fi

# Add rate limit hint if available
five_hr=$(echo "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty')
seven_day=$(echo "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty')

if [[ -n "$five_hr" && -n "$seven_day" ]]; then
    printf "%s%s | %s | %s | 5h: %s%% 7d: %s%%" "$bridge_prefix" "$model" "$project" "$tokens_fmt" "${five_hr%.*}" "${seven_day%.*}"
else
    printf "%s%s | %s | %s" "$bridge_prefix" "$model" "$project" "$tokens_fmt"
fi

# ── Capture: rate_limits to file (if present) ────────────────────────
rate_limits=$(echo "$input" | jq '.rate_limits // empty')

# Plan 116 A1: this writer honours <state root>/.migrating. It waits at most
# 5 s for the sentinel to clear and then SKIPS its write; the output above is
# already printed and the hook never fails. No process is spawned in the normal
# no-sentinel case. It never `mkdir -p`s the data dir: a data dir that is
# missing is made only as a leaf (never its parents), and not at all while a
# migration is in progress.
_sl_can_write() {
    local f="${_CCTRL_P_MIGRATING_FILE:-}" waited=0
    if [[ -n "$f" ]]; then
        while [[ -e "$f" || -L "$f" ]]; do
            (( waited >= 25 )) && return 1
            sleep 0.2
            waited=$((waited + 1))
        done
    fi
    [[ -d "$DATA_DIR" ]] && return 0
    mkdir -m 700 "$DATA_DIR" 2>/dev/null
}

if [[ -n "$rate_limits" ]] && _sl_can_write; then

    # Enrich with capture timestamp and profile
    profile=""
    [[ -f "$CCTRL_DIR/.active-profile" ]] && profile=$(cat "$CCTRL_DIR/.active-profile")

    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)

    # Latest snapshot (overwritten each time)
    echo "$input" | jq --arg ts "$ts" --arg profile "$profile" '{
        captured_at: $ts,
        profile: $profile,
        five_hour: .rate_limits.five_hour,
        seven_day: .rate_limits.seven_day
    }' > "$_CCTRL_P_RATE_LIMITS_FILE"

    # Append to history (one line per reading, compact)
    echo "$input" | jq -c --arg ts "$ts" --arg profile "$profile" '{
        ts: $ts,
        profile: $profile,
        five_hour: .rate_limits.five_hour.used_percentage,
        seven_day: .rate_limits.seven_day.used_percentage
    }' >> "$_CCTRL_P_RATE_LIMITS_HISTORY"
fi
