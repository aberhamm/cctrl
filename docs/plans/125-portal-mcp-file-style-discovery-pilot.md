---
id: 125
title: E05 pilot - read-only, file-style discovery of the Portal MCP search and detail tools, measured against today's tool search
status: pending
blocked-by: []
priority: 125
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-07
approval: "Planning grant mdec-1207-enhancement-backlog-planning (planning only: research and this draft; no implementation, install, push, restart, live change or new branch). Every phase below needs its own yes."
approved-by: pending (Matthew)
reviews: []
related: 106; homelab-mcp-servers codexToolTrim; unstructured-data-portal plans 94-96; App Enhancement Backlog E05
---

## Summary

**The idea.** Instead of the agent's client loading Portal's MCP tool definitions, a
cctrl worker reads a small folder of plain files (`INDEX.md`, one file per tool) only
when it needs Portal, then calls the tool. The backlog asks whether the context saved
pays for the extra discovery step.

**What planning found.** Most of that saving already exists on the Studio:

- Claude Code's MCP tool search is on. Portal's 13 tools are deferred: only their names
  are listed until the agent searches (this planning session itself shows every
  `mcp__portal__*` tool as deferred). Reported in
  `~/.local/state/fleet/reviews/token-reduction-tools-2026-11-16.md:8,17`.
- Codex on the Studio has `omit_tools_from = ["direct"]` for portal, so its tools are
  reachable only through tool search (`token-reduction-tools-2026-11-17-applied.md:6`;
  persisted by homelab-mcp-servers `scripts/sync-hosts.json`,
  the Studio host's `codexToolTrim.portal`).

So the honest comparison is file index against tool search, not file index against
"all schemas loaded up front". The expected saving is small. This plan therefore
measures first (P0, no new code) and builds the prototype only if a stated threshold is
met.

**How Matthew notices.** Today: he does not; Portal costs a name list per session and a
schema load the first time a worker searches for it. If the pilot pays off: slightly
lower token use on Portal-heavy workers. If it does not: a short report, and E05 closes.

## Where this lives

- **cctrl**: the measurement harness, the fixed task set, and (if built) the index
  generator and read-only call shim for lean workers (`--mcp none`). Kept under
  `contrib/tool-index/` until proven, not a public command.
- **unstructured-data-portal**: no change. The tool definitions are read from
  `apps/portal/api/src/routes/mcp.ts`; the server is untouched.
- **homelab-mcp-servers**: no change. It owns the client configs; adoption for all
  sessions would be a plan there.

## Existing overlap (path:line)

| What exists | Where | Relation to E05 |
|---|---|---|
| Claude Code MCP tool search on (deferred schemas) | `~/.local/state/fleet/reviews/token-reduction-tools-2026-11-16.md:8,17,29` | Already does on-demand discovery for Claude. Main baseline arm. |
| Codex portal tools via tool search only (Studio) | `token-reduction-tools-2026-11-17-applied.md:6,10`; homelab-mcp-servers `README.md:121`, `scripts/sync-direct-mcp.mjs:187,278-290` | Same for Codex on the Studio. The MacBook entry has no trim (`sync-hosts.json`, the laptop host's `codexToolTrim` empty): Codex there loads Portal up front (unverified at runtime). |
| Lean worker MCP: `--mcp inherit|minimal|none`, keep list | cctrl `cctrl:2214-2300`, `:2755-2880`; `docs/plans/106-lean-mcp-and-helper-census.md:25-60` | Gives the "no Portal schema at all" arm (`--mcp none`) and the "Portal only" arm (`minimal`). |
| MCP-to-CLI evaluation: "not all of them"; proxies duplicate tool search | `~/.local/state/fleet/reviews/mcp-to-cli-evaluation-2026-10-16.md` (recommendation), `token-reduction-tools-2026-11-16.md:11,62,65` | Prior decision this pilot must not silently reverse. |
| Portal `get_item` compact mode, `fields`, `maxContentChars` | unstructured-data-portal `apps/portal/api/src/routes/mcp.ts:494-500` | Result-size lever already in the server; the tasks use it in every arm. |
| Portal tool set: 13 tools; read-only: `search_items` (:190), `get_item` (:494), `similar_items` (:872), `export_items` (:1361), `search_suggestions` (:1455) | same file | Pilot scope is `search_items` and `get_item` only. |
| `search_items` with a query in `auto`/`semantic` mode calls OpenRouter embeddings | same file `:341` | A paid call. Pilot tasks use `searchMode: "keyword"` or no-query filters. |
| Token baseline (ccusage, 2026-11-03..17) | `~/.local/state/fleet/reviews/token-reduction-tools-2026-11-17-applied.md:19-23`, `token-baseline/` | Fleet-wide only; does not isolate Portal. The pilot needs its own per-task baseline. |
| Process-scoped bearer for the call shim | cctrl plan 124 (E04 pilot) | The shim needs the Portal bearer outside the agent. Reuse 124's helper form; do not invent a second mechanism. |

## Smallest pilot scope

- Tools: `search_items` and `get_item` only, read-only.
- Runtime: Claude workers only (Sonnet), cctrl-launched, on the Studio.
- Tasks: 6 fixed tasks, 3 search (keyword mode or filters) and 3 detail (`compact:
  true`), each with a checkable answer (expected item ids or field values).
- Arms:
  - **A, today:** `--mcp minimal` keeping `portal`, tool search on (default).
  - **B, file index:** `--mcp none`, plus a read-only index folder and a call shim that
    accepts only the two tool names.
  - **R, reference (optional):** A with tool search off, to show what tool search
    already saves.
- Runs: 3 per task per arm.

## Non-goals

- Write tools (create, update, delete, item_actions, share, generate_title,
  summarize_item, refetch_item). The shim refuses them.
- Codex, the desktop apps, and the MacBook.
- Changing Portal, `~/.claude.json`, `~/.codex/config.toml` or the MCP sync.
- A general MCP-to-file gateway for other servers.
- Any OpenRouter-backed call (semantic search, title, summary).

## Success measure and baseline

Measured per run from the worker's transcript JSONL `usage` fields (no ccusage needed):
input tokens, cache-read tokens, cache-write tokens, output tokens, number of turns,
number of discovery steps (ToolSearch calls in A, index file reads in B), wall time,
and task success (answer matches the expected ids or values).

Baseline: arm A as it runs today.

**P0 gate (offline, before any code):** compute the size in tokens of (1) the deferred
name list entries for Portal in A and (2) the full `search_items` and `get_item` schemas
that tool search loads on first use, from a one-time `tools/list` snapshot or from
`mcp.ts`. If (1) + (2) is under about 3,000 tokens per Portal-using session, B can save
at most that much, which is under 1% of a typical session's re-read context
(`token-reduction-tools-2026-11-17-applied.md:21`). Then stop and report, unless
Matthew wants the live comparison anyway (Q1).

**Pilot pass (if run):** B's median total tokens per task at least 15% below A
(the same threshold as `token-reduction-tools-2026-11-16.md:101`), task success equal or
better (no task drops below 3/3), and no more than one extra turn per task.

## Test approach

- No live Portal call in P0. P0 reads `mcp.ts` and, with Matthew's yes, one
  `tools/list` request (metadata only, free).
- Live runs (P2) use read-only calls only, keyword mode or filters, through the
  existing key. The key is never printed, logged or written into the index folder,
  the shim's argv, the transcript or the report. The shim gets the bearer through
  plan 124's helper form, or the pilot waits for 124 (Q3).
- Shim tests (fake HTTP server on loopback, dummy bearer): allowlist refuses every
  tool except the two; refuses `searchMode` `auto`/`semantic` and any query without
  `searchMode: "keyword"`; never puts the bearer in argv or output; times out cleanly.
- Index generator test: generated from a fixture `tools/list` JSON; output contains
  only names, descriptions and parameter schemas; byte-stable.
- Fair comparison: same model, same brief text (except the one line that says where
  Portal lives), same tasks, fresh worker per run, runs interleaved A/B.

## Phases

- **P0 measure offline (no code, no live call unless Q2 says yes).** Token sizes as in
  the gate. Write the six tasks and expected answers. Report; stop if under the gate.
- **P1 prototype (only after the gate and Matthew's yes).** `contrib/tool-index/`: an
  index generator (fixture in, folder out) and a read-only shim; tests above. No change
  to `cctrl` itself.
- **P2 live comparison (needs its own yes).** 6 tasks x 3 runs x 2 (or 3) arms = 36-54
  short Sonnet workers, run a few at a time under the fleet memory gate. Collect the
  metrics. Close every worker.
- **P3 decision.** Report with the numbers. Matthew decides: adopt for lean workers
  (follow-up plan), widen to other servers, or close E05.

## Risks

- **The saving is already taken.** Tool search covers most of it. Mitigated by the P0
  gate.
- **More turns cost more than schemas save.** The extra "read the index" step adds a
  turn and its re-read context. Measured in P2.
- **Shim becomes a second, weaker Portal client** (no MCP error envelopes, drifts from
  `mcp.ts`). Kept in `contrib/`, read-only, two tools, generated from a snapshot.
- **Paid calls by mistake.** The shim refuses non-keyword queries.
- **Bearer handling.** Depends on plan 124; until then P2 cannot run without a second
  plaintext copy, which this plan forbids.
- **Fleet load.** Up to 54 workers; run in small batches and check memory pressure.

## Open questions for Matthew

1. If P0 shows the saving is under the gate, close E05 with the report, or run the live
   comparison anyway?
2. OK to send one `tools/list` request to production Portal for P0 (metadata only, no
   item data, no paid call)? Otherwise P0 derives schemas from `mcp.ts`, which may differ
   slightly from what the client sees.
3. Should P2 wait for plan 124's helper, so the shim never holds a plaintext Portal key?
   Recommended: yes.
4. Is Sonnet the right worker model for the comparison, and is 3 runs per task enough?
5. Should Codex (where `omit_tools_from` already applies) be a second arm later, and
   should the MacBook's untrimmed Codex Portal entry be fixed separately in
   homelab-mcp-servers?
