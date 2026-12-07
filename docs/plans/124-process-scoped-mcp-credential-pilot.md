---
id: 124
title: E04 pilot - process-scoped credential for one HTTP MCP server in a lean cctrl worker, proved with dummy credentials
status: pending
blocked-by: []
priority: 124
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-07
approval: "Planning grant mdec-1207-enhancement-backlog-planning (planning only: research and this draft; no implementation, install, push, restart, live change or new branch). Every phase below needs its own yes."
approved-by: pending (Matthew)
reviews: []
related: 071, 106, 038; homelab-mcp-servers plans 012, 022 (archived); App Enhancement Backlog E04
---

## Summary

**What is wrong.** A cctrl worker can read, as plain text, the credentials its tools
use. Three copies sit where the worker's own shell can `cat` them:

1. The bearer tokens of the HTTP MCP servers (scraper, portal, beeper) are written as a
   literal `Authorization` header into `~/.claude.json` and `~/.codex/config.toml` by
   the homelab-mcp-servers sync (Codex: its `docs/direct-clients.md:24-26`; Claude:
   the sync reads them back from `mcpServers.<name>.headers.Authorization`,
   `scripts/sync-direct-mcp.mjs:814-824`).
2. `cctrl start --mcp minimal` copies each kept server's definition, header included,
   into a per-session `<key>.mcp.json` (mode 600) in the runtime dir
   (`cctrl:2301-2345`; the test fixture at `tests/suite/05-launch-mcp.sh:482-495`
   checks the secret is in that file and not in argv).
3. A profile's `env` (for example the work profile's gateway key) is exported into the
   agent process (`cctrl:1891-1902`), so every Bash command the agent runs inherits it,
   and it is also written in plain text to the `--settings` overlay file
   (`cctrl:2070-2075`, `cctrl:2176`).

Mode 600 stops other users. It does not stop the agent, which runs as the same user.

**How Matthew notices.** He mostly does not, which is the problem. He would notice only
if a token turned up in a transcript, a pasted log, a handoff file or a commit, or if a
worker spent scraper credits by calling the API with the token it found.

**What this pilot does.** For ONE workflow (a lean cctrl Claude worker that calls ONE
HTTP MCP server), the token reaches only the Claude CLI's MCP connection. It never
reaches a file the worker can read, the worker's shell environment, argv, the pane or
the transcript. The token is fetched at connect time by a small helper. The pilot is
proved end to end with a DUMMY token against a local stub MCP server, never with the
scraper or portal token.

**What it does not claim.** The agent and its helper run as the same macOS user. A
determined agent can run the helper itself. The pilot proves "not handed to the
agent", not "unreachable by the agent". A real boundary needs a different user or a
broker; that is out of scope and listed under open questions.

## Where this lives

- **cctrl** (this plan): the launch path that writes the per-session MCP file and the
  pilot's tests. That is the one place where cctrl itself makes a plaintext copy.
- **homelab-mcp-servers** (follow-up, not this plan): if the pilot works, the same helper
  form could replace the literal header the sync writes into `~/.claude.json`. That repo
  owns that file's MCP section.
- **django-celery-scraper**: not touched. Its MCP token is the motivating case (it can
  spend money), but the pilot uses a stub server. A scraper-side pilot (Celery worker
  reads its third-party key from a store instead of the repo `.env`) is a separate
  alternative, see Q1.

## Existing overlap (path:line, origin/main 20f0241 unless noted)

| What exists | Where | Relation to E04 |
|---|---|---|
| Hermetic launch env: scrubs inherited `CLAUDE_*`/`ANTHROPIC_*` from the caller, then applies the profile overlay | `cctrl:1904-1955` (plan 071 P4, done) | Cleans what comes IN. Then deliberately puts the profile's env into the agent process. Not process-scoped. |
| Profile env written to a 0600 `--settings` overlay file "for the agent to read" | `cctrl:2070-2075`, `cctrl:2176` (plan 071 P5) | Plaintext copy the worker can read. Candidate for the pilot's second half (Q2). |
| Provider key list, `cmd_diff` redaction | `cctrl:2004`, `cctrl:3261` | Names-only and redaction helpers to reuse. |
| Per-session MCP file, file-not-argv, mode 600; copies kept servers with headers | `cctrl:2301-2345` (plan 106 P2/P3) | The exact copy this pilot replaces with a helper reference. |
| Guard: no secret in argv, launch line, record, tmux command | `tests/suite/05-launch-mcp.sh:482` and following | Test pattern to extend: also assert no secret in the FILE. |
| Lean MCP flag `--mcp inherit|minimal|none`, keep list `mcp.minimal.<agent>` | `cctrl:2214-2300`, `docs/plans/106-lean-mcp-and-helper-census.md:25-60` | Gives the one-server worker the pilot needs. |
| Census hides credential-shaped process names | `lib/helper_census.py:38`, `:70` | Same "never print" rule. |
| Per-session policy at the tool boundary (`credential-write` deny category) | `docs/plans/038-enforce-session-policy-at-the-tool-boundary.md:149` (pending) | Complementary: blocks actions, not reads. |
| Codex MCP bearers removed from the Codex shell env | homelab-mcp-servers `docs/plans/archive/012-codex-shell-env-bearer-removal.md` (done), `docs/direct-clients.md:26` | Already removed one leak path for Codex. Literal headers in the config files remain. |
| `bearer_token_env_var` NOT adopted for Codex | `~/.local/state/fleet/reviews/token-reduction-tools-2026-11-17-applied.md:12` | Launchd-started Codex app-server would not see the variable. Codex is a non-goal here. |
| Secret lookup order env, then store (Docker Desktop `pass`), then existing configs | homelab-mcp-servers `scripts/sync-direct-mcp.mjs:827-837` | An existing store the helper could read (Q3). |
| "Pass via file, never argv or env"; match by fingerprint | homelab `docs/credentials-lessons.md:135-140` | House rule the pilot follows. |
| Scraper: hardcoded-credential removal, encrypt social creds at rest, redaction review | django-celery-scraper `docs/plans/097-*.md`, `075-*.md`; `~/.local/state/fleet/reviews/scraper-cred-redaction-review-2026-11-19.md` | App-side secret hygiene; no runtime injection plan. |
| Infisical | none: no reference in cctrl, homelab, homelab-mcp-servers or the scraper | The backlog's suggested option has no foothold yet. |

Client capabilities (string presence in the installed binaries only; behaviour
UNVERIFIED, P0 checks it): Claude Code 2.1.337 contains `headersHelper`,
`apiKeyHelper` and `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`; the Codex daemon binary contains
`bearer_token_env_var`, `env_http_headers` and `shell_environment_policy`.

## Smallest pilot scope

One workflow: `cctrl start --agent claude --mcp minimal` with the keep list holding ONE
HTTP MCP server, `e04stub`, a local stub on `127.0.0.1` that accepts exactly one dummy
bearer and exposes one tool (`echo_canary_free`) that returns a fixed string.

The stub server's entry in the test's Claude config uses a `headersHelper` command
instead of a literal header. cctrl's `--mcp minimal` copy then carries the helper
reference, not a token. The helper reads the dummy token from a dummy store item and
prints the header to stdout for Claude only.

## Non-goals

- Codex workers (launchd env issue above; separate design).
- Changing `~/.claude.json`, `~/.codex/config.toml` or the homelab-mcp-servers sync.
- Touching any real token: scraper, portal, beeper, profile gateway keys.
- Profile `env` secrets (the work profile path). Candidate for a second pilot (Q2).
- A secret manager rollout (Infisical or other). The pilot picks one existing store.
- Making the boundary hold against a hostile same-user agent.

## Success measure and baseline

Baseline (today, on the fixture, no code change): with a literal header in the fixture
config, `--mcp minimal` puts the dummy token in `<key>.mcp.json`. The existing test
already proves it (`tests/suite/05-launch-mcp.sh:493`). So the baseline is "1 readable
plaintext copy per worker, plus the source config".

Pass, all of:

1. **Workflow works:** the worker calls `e04stub/echo_canary_free` and gets the fixed
   string (the stub saw the correct dummy bearer).
2. **Boundary holds:** the dummy token (a fresh random canary per run, e.g.
   `e04-canary-<16 hex>`) appears in none of: the per-session MCP file, the settings
   overlay, the cctrl record and data dir, the snapshot, `ps` argv, the tmux pane
   capture, the session transcript JSONL, Claude's debug log if enabled, the worker's
   cwd (git worktree), and the output of `printenv E04_DUMMY_TOKEN` run by the worker's
   Bash tool.
3. **Negative control:** the same check with a literal header finds the canary in the
   MCP file. If the control does not find it, the check is broken and the run fails.

Fail or stop: `headersHelper` does not exist or is not honoured for HTTP servers in the
installed Claude, or the helper's output is logged into any checked location.

## Test approach (dummy credentials only)

- No real secret is read, printed, copied or fingerprinted. The canary is generated per
  run, lives only in the dummy store item and the stub's expected value, and is deleted
  at the end of the run.
- Grep for the canary with `grep -rlF` (file names only), never print matching lines.
- Fake-agent tests (no live Claude, no network beyond loopback): extend
  `tests/suite/05-launch-mcp.sh` with
  - `test_launch_mcp_minimal_helper_copied_not_token`: fixture config with a
    `headersHelper` entry; the per-session file holds the helper reference and no
    canary; mode 600; argv holds a path only.
  - `test_launch_mcp_minimal_literal_header_control`: the negative control above.
  - `test_mcp_helper_never_in_record_or_snapshot`: record, snapshot and launch line
    are canary-free.
- One live smoke (P2, needs its own yes): a throwaway Sonnet worker, the loopback stub,
  the dummy store item, the checks in "Success measure", then close the worker and
  delete the dummy item and stub.

## Phases

- **P0 probe (read-only plus one throwaway, needs Matthew's yes).** With a loopback stub
  and a dummy token only: does Claude 2.1.337 run `headersHelper` for an HTTP MCP server
  in a `--mcp-config` file under `--strict-mcp-config`; when (once per connect or per
  request); with what env and cwd; is its stdout or stderr written to the transcript or
  debug log; does `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1` change what the Bash tool sees.
  Output: facts added to this plan. No cctrl change.
- **P1 cctrl (ships alone, opt-in by config).** `_profile_mcp_write` keeps a kept
  server's `headersHelper` as is (it already copies the object, so this may need no
  code) and gains an opt-in guard: config `mcp.minimal.refuseLiteralHeaders: true`
  makes a kept server with a literal `Authorization` header fail the launch with
  exit 64 and a names-only message, instead of copying the token. Tests above.
- **P2 live smoke (needs its own yes).** As in "Test approach". Report to
  `~/.local/state/fleet/orch-cctrl-reports/`.
- **P3 decision.** Matthew decides: adopt for real servers via homelab-mcp-servers
  (separate plan there), try the profile-env path (Q2), or drop.

Each code phase: one commit, targeted tests, then both full suites (bash 3.2 and 5.3)
before any push; installs need Matthew's yes.

## Risks

- **Same-user boundary.** The worker can run the helper or read the store itself. The
  pilot reduces accidental exposure (transcripts, handoffs, commits), not a deliberate
  read. Stated in the summary so nobody over-reads the result.
- **Helper output logged.** If Claude logs helper stdout (debug mode), the token lands
  in a log. P0 checks; the pilot fails on it.
- **Helper latency or failure** breaks the MCP connection at start. The stub run shows
  the failure mode; a missing store item must fail closed (no header), never fall back
  to a literal.
- **Store choice creates a dependency.** Keychain prompts can block a headless helper;
  Docker `pass` needs Docker Desktop running. Q3.
- **Drift from homelab-mcp-servers.** If the sync later writes helpers, cctrl's guard
  must not reject them. Test covers helper entries passing the guard.

## Open questions for Matthew

1. **Which workflow?** Recommended: the lean cctrl worker plus one HTTP MCP server
   (this plan). Alternatives: (b) the cctrl profile `env` path (gateway key in the
   agent env and the settings file); (c) a scraper-side pilot where one Celery job
   reads its third-party key from a store at process start instead of the repo `.env`
   (would live in django-celery-scraper).
2. Should a second phase also stop writing secret-class profile `env` keys into the
   `--settings` overlay file (`cctrl:2070-2075`)? It is belt-and-braces today (plan 071
   P5); removing it changes a done plan's design.
3. **Which store holds the dummy token for the pilot** (and the real one later): macOS
   Keychain, the Docker Desktop `pass` store the MCP sync already reads, a 0600 file
   outside every workspace, or Infisical (no foothold today)?
4. P0 and P2 each start one throwaway Claude worker and a loopback stub on the Studio.
   OK to run them, and on which Mac?
5. Is "not handed to the agent" enough for adoption, or does Matthew want a real
   boundary (separate macOS user or a local broker) before any real token moves?
