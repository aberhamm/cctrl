---
name: cctrl-session-end
version: 1.1.1
description: Gracefully wind down and close a cctrl-managed agent session — save state, check for uncommitted work, optionally hand off, then self-close. Generic doctrine, no environment specifics.
triggers:
  - end this session
  - close this session
  - wind down
  - wrap up and close
  - session is done
  - shut down this agent
allowed-tools:
  - Bash
  - Read
  - Write
  - AskUserQuestion
---

# cctrl-session-end

How to **properly** wind down a `cctrl`-managed agent session from the inside.
This is the counterpart to `cctrl-spawn` — spawn gets you in, this gets you out
cleanly. **Generic doctrine only** (no hostnames, paths, or env specifics).

## When to end a session

End when the work is **done and verified**, or when the session has hit a natural
stopping point (context limit, no further work, user said to close). Do **not**
end mid-task — finish or hand off first.

## Pre-close checklist

Run through this before closing. Every step is fast; skipping one is how work
gets lost.

### 1. Check for uncommitted work

```
git status
```

If there are uncommitted changes in the working directory:
- **Meaningful work:** commit it (with a clear message) or stash it. Never
  close with uncommitted work product sitting in the tree.
- **Scratch / experiments:** discard or stash. If uncertain, stash — it is
  cheap and reversible.
- **Not your repo / read-only session:** skip this step.

If the harvest in step 3 is available, it drives its own commit/stash/defer
disposition over this same tree. Looking here is still worth it, but you need
not resolve everything before step 3.

### 2. Check for unsent drafts or pending actions

If the session was drafting an email, PR, message, or any outward-facing
artifact that hasn't been sent/created yet — surface it to the user before
closing. Don't let drafts evaporate with the session.

If this session enabled a native messaging endpoint, inspect `cctrl bridge inbox
--view stranded` (the default view lists only unaccepted work) and the status of
outstanding messages. Reply or acknowledge only work actually
handled; preserve unresolved/ambiguous message IDs in the handoff. Submitted or
queued is not a handling receipt. After final authorized replies, run
`cctrl bridge stop` before the final self-close so its advertised endpoint no
longer claims this session is available. Existing mailbox work still requires
its separate `cctrl peer recv` / `cctrl peer ack` lifecycle (ack by id or by the `ack_token` recv printed, only for mail you read; a bare `ack --all` acks nothing). Do not replay pending
native mail through the mailbox merely because this session is ending.

### 3. Harvest the session (soft dependency — skip silently if absent)

Steps 1 and 2 catch what is *visible* in the tree. They cannot catch what only
this session knows: scaffolding it created that should now be deleted, work it
obsoleted, docs its own changes made wrong, a pitfall it hit and worked around,
a decision the user made that a future session would otherwise re-litigate. That
knowledge is about to be destroyed — a closing session is the last moment it
exists.

If an end-of-session harvest skill is installed, invoke it now. Probe for it;
**if it is not installed, skip this step silently** — never error, never mention
it. It is optional by design.

```bash
for _base in "${HOME}/.config/skillshare/skills" "${HOME}/.agents/skills" \
             "${HOME}/.codex/skills" "${HOME}/.claude/skills"; do
  [ -f "${_base}/mstack-wrap-up/SKILL.md" ] && { echo "harvest=available"; break; }
done
```

If it reports `harvest=available`, invoke `/mstack-wrap-up` and let it run to its
verdict. It never deletes and never pushes. It may commit exactly once — a
git-hygiene disposition over an explicit, displayed file list, and only on your
approval — so it finishes the job step 1 starts rather than undoing it.

**If the harvest routed a handoff, step 4 is already done — do not ask twice.**
The harvest skill offers a handoff as its own ending when it finds follow-on
work. A session that accepts that offer has already persisted its context, and
re-running `/context-save` or `/mstack-handoff` in step 4 would prompt the user
a second time for the same thing.

### 4. Save context (if there is follow-on work)

Skip this entirely if step 3's harvest already routed a handoff (see above).

Otherwise, if there is remaining work or the session was part of a larger effort:
- Use `/context-save` (if available) or `/mstack-handoff` to persist a
  resumable summary.
- If neither is available, print a concise handoff block to the console so the
  user can paste it into the next session.

If the session is truly done (all work complete, nothing to hand off), skip
this.

### 5. Report completion

First account for every worktree created for this task, including delegated
workers' worktrees. Inspect `git worktree list --porcelain`, tracked/untracked
changes, and ignored files. Only a task-owned checkout whose work is integrated
or explicitly discarded, whose needed evidence/media/config is preserved, and
whose users and configured dependencies are gone may be removed. A clean
status alone is not enough; never force-remove or unlock other tasks' checkouts.

From the primary checkout, remove eligible paths with `git worktree remove
<exact-path>`; remove an empty dedicated container with `rmdir`. Respect the
harness's archive mechanism for harness-managed worktrees. If this session is
still using the checkout, or merge is pending, keep it and include the exact
path, reason, cleanup owner, and trigger (merge or verified session exit) in
the handoff. The parent/integrating agent performs that cleanup afterward.
Do not close another session merely to free a directory.

State clearly what was accomplished and what (if anything) remains:
> Done — [one-line summary of what shipped/changed]. [Any follow-up needed.]

Include `Worktrees: removed <paths>` or `Worktrees: retained <path> — <reason>;
cleanup owner <owner>, after <trigger>` when applicable. The user reads this
in the pane capture after the session is gone.

### 6. Self-close

```
cctrl close
```

This closes the tmux session the agent is running inside, with a 5-second grace
period (enough for the final output to render before the pane disappears). The
agent process terminates with the pane — no cleanup needed after this command.
For Codex sessions, this normal close also archives the associated Codex app
task. Use `cctrl session release-to-app <name> --yes` when the app task should
remain available for continued app use. `release-to-app` is a verified,
one-way ownership handoff: it checks the exact provider id and anchored tmux/PID
owner, requests graceful exit, refreshes App Server and process evidence, and
only then records app ownership. It never creates a replacement task or permits
two writers. Inspect the structured `owner_exit` result when it fails. When it
is `false`, the terminal owner remains and the command's remediation can be
followed before retrying. When it is `true`, the old writer has exited but app
ownership was not safely committed: run `cctrl session reconcile-codex --json`,
follow the reported remediation, and do not open another writer while ownership
is unknown or conflicted. Never force app ownership from a stale lock or cached
registry state.

**Do not use `cctrl session kill`** — that is an immediate hard kill with no
grace period, meant for external cleanup, not self-close.

## Fleet-manager integration

When running under a fleet manager, the **session-close gate** applies:

- **Work sessions** (produced code, commits, artifacts): the fleet manager
  surfaces the session as done and **leaves it open** for human review. The
  human says "close" — the fleet manager then tells you to end, or closes you
  remotely. You do not self-close without the human's word.
- **Orchestrators** (role `orchestrator`, either kind) are never closed on their
  own word or on a clean `git status`: before the close, run the wrap-up/harvest
  step, write a **handoff note of your loose ends to a file** (running workers,
  open decisions, the exact next step), and report its path. The fleet manager
  or human closes you; a repo orchestrator's workers are listed in its status
  file first so none is orphaned. A fleet manager hands over with
  `--orch-kind fleet --succeeds <old>` before it is closed.
- **Ephemeral throwaways** (health probes, read-only scouts, validators with no
  work product): close freely — no gate needed.

If you are a fleet-managed work session that has finished: run steps 1–5 of the
checklist, report done, then **wait**. Do not `cctrl close` until the fleet
manager or human says to.

## Handoff-then-close (context limit)

When context is approaching ~200k and there is follow-on work:

1. Finish the current atomic unit of work (don't stop mid-task).
2. Run the pre-close checklist (steps 1–5).
3. Note that you are handing off due to context length.
4. Report the handoff (its file path, or the block) and the fleet manager or
   user spawns the continuation with it as its first prompt. If you are
   fleet-managed or an orchestrator, **wait to be closed** (see above). Only a
   standalone session runs `cctrl close` itself.

## Gotchas

- **`cctrl close` runs async.** The 5-second grace lets your final output
  print, but don't start new work after calling it — the pane dies in seconds.
  Make `cctrl close` the very last thing you do.
- **Check `git status` before closing.** A session labelled "spare" or
  "scratch" may have accumulated real uncommitted work. Look before you close.
- **Don't close someone else's session.** `cctrl close` (no args) is self-close
  only. To close another session, use `cctrl session close <name>` — but that
  is the fleet manager's job, not yours.
- **Pane capture is the only record.** After close, the only trace of what the
  session said is the tmux scrollback (if captured) and any commits/files it
  wrote. Make your completion report clear enough to stand alone.
