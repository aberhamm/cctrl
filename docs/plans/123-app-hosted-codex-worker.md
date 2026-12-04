---
id: 123
title: App-hosted Codex worker - create in the daemon, hand the chat to the desktop app, never resume it on the daemon
status: blocked
blocked-by: []
priority: 20
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-03
approval: "Operator approval on record (plan-only grant): PLAN ONLY. No code, no installs, no restarts, no daemon or app changes. P0 probe approved separately (operator decisions on record, 2026-12-04, two throwaway chats) and completed; every install needs its own yes."
approved-by: pending (Matthew)
reviews: []
related: 065, 067, 069, 082, 114
---

## Summary

**What is wrong.** Since 2026-12-03 the ChatGPT desktop app is the only Codex host with
remote control (phone and laptop) and the only one with the browser tool. The boot-time
Codex daemon that cctrl talks to has remote control off. A chat can be open in only one
Codex server at a time. So every Codex chat cctrl creates today lives in the daemon: it
cannot be steered from the phone and it has no browser.

**How Matthew notices.** A cctrl-started Codex worker does not show up as steerable on
the phone, and any task that needs the browser fails or asks for help.

**What this plan does.** Adds an opt-in "app-hosted" mode. cctrl still creates the chat
in the daemon (the only server it can drive), then lets go of it, queues the message, and
asks the desktop app to pick it up with a wake link. After that cctrl only queues
messages and reads the rollout file. It never resumes an app-hosted chat on the daemon,
because that would take the chat back from the app (no phone, no browser).

**Biggest risk found while planning.** Two existing code paths would silently pull an
app-hosted chat back into the daemon the moment the desktop app is closed: the bridge
wake-on-send and the mailbox app delivery. Both call `thread/resume` on the daemon when
the chat is `notLoaded` and no writer lock exists. The same holds for chats Matthew
opens or creates in the desktop app himself. A third path, the mailbox ownership check,
fails the other way: while the app holds the chat it reports "not app-owned", so the
worker cannot register as a peer, send as itself, or be shown reachable. Phase P1 closes
all three before anything else ships.

## Evidence (reported, not re-verified by this plan)

Live test on the always-on Mac, 2026-12-03, reported by the operator's infra session:

1. Chat created in the daemon (`thread/start` with cwd, `turn/start`), waited until idle,
   then `thread/unsubscribe`. About 60 s later the daemon released the writer lock (the
   file under `~/.codex/thread-writer-locks/` was gone).
2. `codex queue --thread <id> --message ...` (the app's bundled codex 0.173; the daemon's
   0.167 has the same command) queued a message. Nothing ran it by itself.
3. `open codex://threads/wake/<id>`: the app's app-server took the writer lock, ran the
   queued message, and the queue emptied.
4. While the app holds the chat, a later `codex queue` runs on its own, no wake needed.
5. In that handed-over chat the browser tool opened example.com and returned "Example
   Domain".
6. Unverified: `codex://threads/new?prompt=...&path=...` created no chat (it probably only
   fills the composer). This plan does not rely on it.

## P0 probe results (2026-12-04, complete)

Run on the always-on Mac with the desktop app running: daemon codex 0.167.0, the app's
bundled app-server codex 0.173.0-alpha.4.1. Two runs, one throwaway chat each, each in
an empty temp dir. No restarts, no app launch or quit, no browser-gate change, no other
chat touched. The daemon was driven through this repo's adapter (`AppServerClient` over
`codex app-server proxy`).

Run 1 (empty chat):

- **(c) Empty chat: no.** `thread/start` without a turn, then `thread/unsubscribe`:
  the daemon released the writer lock after 60 s. But the chat was never written to
  disk (no rollout file, no state row). After that, daemon `thread/read` says
  "thread not loaded"; `thread/queue/add`, `thread/queue/list`, `codex queue` (exit 1)
  and `thread/resume` all fail with "no rollout found"; the wake link returned 0 but the
  app took no lock within 30 s. `thread/archive` fails the same way; the chat left
  nothing behind in any store. **Consequence:** the bootstrap turn is required, and must
  run on the creating connection before `thread/unsubscribe` (start step 1).

Run 2 (chat with a bootstrap turn): `thread/start`, then `turn/start` "reply with the
word PONG" on the same connection; idle with the reply after about 4 s; the rollout file
existed. Then `thread/unsubscribe`; the daemon released the lock 61 s later.

- **(a) Daemon queue reaches the app: yes.** With the chat released (daemon `thread/read`:
  `notLoaded`, no lock), daemon `thread/queue/add` returned a `queuedSubmission` and
  `thread/queue/list` showed it. Nothing ran and no lock appeared until the wake. After
  the wake the app ran exactly that item and the daemon's `thread/queue/list` was empty.
  While the app held the chat, a second daemon `thread/queue/add` ran in the app on its
  own within about 10 s, no wake. So the daemon's queue is the queue the app drains;
  `codex queue` as a subprocess is not needed.
- **(b) Daemon reads an app-held chat without loading it: yes.** While the app held the
  lock: daemon `thread/read` (no turns) returned `notLoaded`; `thread/read` with turns
  returned all turns, including the ones the app ran; `thread/queue/list` worked. The lock
  holder did not change and the daemon held no lock for the chat afterwards.
- **(d) `open -g` wakes: yes.** `open -g codex://threads/wake/<id>` returned 0 and the
  app's app-server took the writer lock within 2 s, then ran the queued item. Whether `-g`
  keeps focus was not shown: the desktop app was already the frontmost app before and
  after.
- **(e) Lock holder after the handover: the app.** `lsof` on the lock file: the holder is
  the codex binary inside the desktop app bundle (the app's app-server process). The
  daemon's PID differs and its binary lives in the user's Codex package folder, outside
  the bundle. So start step 5's PID test and bundle-path test both work.
- **(f) Wake link when the app already holds the chat: no-op.** `open -g` returned 0;
  no new turn, rollout unchanged, same lock holder. The CLI-holder case was not run (it
  needs a terminal CLI writer on the chat; out of this probe's limits).
- **Archive of an app-held chat: refused.** Daemon `thread/archive` returns "thread
  ... already has an active writer"; `codex archive <id>` (bundled CLI) exits 1
  ("failed to archive session"). The app did not release the idle chat within 3 minutes.
  So an app-hosted chat can only be archived from the desktop app, or (not tested) by the
  daemon once the app has let go, e.g. after the app quits. Run 2's chat is left for
  archiving in the app.
- **Source value.** A daemon-created chat reports `source: vscode` (not `appServer`),
  with `originator: cctrl`; the rollout's session metadata says the same after the app
  ran turns in it. `vscode` is already in `APP_SOURCES`, so the gate analysis below holds.

## Where it fits today (file:line on main at 93be45d)

- README "three ownership paths" table: `README.md:402-408`. The row "cctrl-launched app
  task" (`--app-owned`) records owner/runtime `app`/`app-server`. Its server is the one
  cctrl connects to through `codex app-server proxy` (`lib/codex_app_server.py:342`,
  endpoint `managed-control-socket` at `:292`), which README calls the desktop daemon
  connection (`README.md:607-610`). Since 12-03 that is the daemon, not the desktop app.
- `--app-owned` start: dispatch `cctrl:3914-3916`, shell `_launch_app_owned_codex`
  `cctrl:3762-3887`, adapter `launch_report` `lib/codex_app_server.py:1112-1225`
  (`thread/start` then optional `turn/start`), registry events
  `_task_register_app_owned_launch` `cctrl:3699-3742`. The launch event already has an
  empty `set:{}` payload slot (`cctrl:3737`).
- Release to app: README `README.md:466-491`, state machine
  `_session_release_to_app_one_on_server` `cctrl:19407` and `_session_release_to_app`
  `cctrl:19647`. It ends with owner `app`/`app-server` on the daemon-connected server; it
  does not reach the desktop app either.
- Bridge wake on send: `wake_candidate` `lib/bridge_codex.py:278-282`, `wake`
  `lib/bridge_codex.py:285-333` (the `thread/resume` is at `:317`), `send_and_wake`
  `lib/bridge_codex.py:336-387`, called from `deliver_codex` `lib/native_bridge.py:980-998`.
  `APP_SOURCES` (`lib/bridge_codex.py:136`) includes `appServer`, which is what a
  daemon-created chat reports.
- Mailbox app delivery: `lib/codex_peer_delivery.py:154-158` resumes a `notLoaded` thread
  on the daemon and then `turn/start`s it; called from `_peer_app_deliver_locked`
  `cctrl:12113-12169`. Its lock check (`:102-124`) raises (status `failed`) only when a
  lock exists that the daemon has not loaded; with no lock it falls through to the resume.
- Mailbox ownership check: `_peer_app_owned_verify` `cctrl:10013-10025` runs
  `codex_peer_delivery.py --verify-only`, which hits the same lock check and raises at
  `:123-124` whenever the desktop app holds the chat. Callers: peer register
  (`cctrl:7899`), sender binding (`cctrl:10056`), reachability (`cctrl:11646`), app
  delivery (`cctrl:12123`).
- Lock evidence limits: `notLoaded` can show while the daemon still holds the lock
  (`README.md:495-499`); lock presence alone is not ownership proof, and an app writer may
  hold it without the task id in its argv (`README.md:483-485`).
- Steer: `turn/steer` runs on the daemon (`lib/bridge_codex.py:774`); a skip or failure
  falls back to the queue path (`lib/native_bridge.py:1078-1082`).
- Stale queue report: `stale_queued` `lib/native_bridge.py:1433-1478`, reads
  `thread/queue/list` through the daemon (`lib/bridge_codex.py:390-425`).
- Snapshot restore picks only `control_owner == cctrl` and `execution_runtime == tmux`
  (`cctrl:23836`). `session ls` maps owner `app` to state `app-owned` (`cctrl:19251`).
- The adapter has no `thread/unsubscribe` call today (no match in `lib/`).

## Design

### Not a fourth ownership path

App-hosted is a variant of the "cctrl-launched app task" row: owner stays `app`, the
provider task id and `origin:cctrl` never change. The record gains one field,
`app_host`, with `daemon` (today's meaning, the default when absent) or `desktop`. It is
set through the existing launch event `set:{}` slot, so no schema version bump. The
README table gets a note on that row, not a new row.

### Opt-in

- Flag: `cctrl start --agent codex --app-hosted <dir> [-m "first message"]`. It implies
  `--app-owned` and accepts the same options (model, effort, sandbox, approval, `--json`).
- Per start only (operator decision on record): there is no config key to make
  app-hosted the default. Plain `--app-owned` and terminal workers (`cctrl start -d`)
  are never affected.
- Executable: `codex.appHosted.openExecutable` (default `open`); tests override it.
  No queue executable: P0 showed the daemon's `thread/queue/add` reaches the queue the
  app drains, so queueing stays on the daemon connection.

### Worker start (new step after `launch_report`)

A new adapter subcommand, `codex_app_server.py handoff`, runs after the existing launch:

1. **Create** in the daemon (`thread/start`, cwd, settings). The shell calls the existing
   `launch` adapter **without** `--message` in app-hosted mode, because `launch_report`
   runs `turn/start` whenever a message is given (`lib/codex_app_server.py:1141`), and the
   first message must not run in the daemon: it would run without the browser. P0 showed
   an empty chat is never persisted and cannot be queued, woken, resumed or archived
   after unsubscribe. So the `handoff` step always `turn/start`s a fixed, harmless
   bootstrap line on the creating connection (mandatory, not a fallback) and waits for
   `turn/completed` plus idle (`thread/read`, bounded 60 s; P0: about 4 s) and for the
   rollout path to exist before step 2. Bootstrap failure or timeout: result `handoff: bootstrap-failed`, the
   chat stays daemon-hosted (`app_host: daemon`), nothing is queued.
2. **Release**: `thread/unsubscribe` on the same connection. Poll for the lock file
   `<codexHome>/thread-writer-locks/<id>.lock` to disappear, every 2 s, up to 120 s
   (P0: 61 s). Timeout: result `handoff: release-timeout`; the chat stays a
   normal daemon-hosted app-owned task (`app_host: daemon`), the first message is not
   queued, and the output says so. No retry.
3. **Queue** the first message with daemon `thread/queue/add` (reuse
   `bridge_codex.enqueue`, with a client message id), never `thread/resume`. P0: the
   item stays queued, nothing runs and no lock is taken until the wake. With no `-m`,
   queue nothing.
4. **Wake**: `open -g codex://threads/wake/<id>` (P0: wakes; the app took the lock
   within 2 s; whether `-g` keeps focus is unproven), only when the desktop app process is running. If it is not running, cctrl does
   not launch it (operator decision on record): result `handoff: app-not-running`, the
   first message stays queued, the record gets `app_host: desktop`, and the output says
   the message runs when the chat is opened in the app. cctrl starts nothing and keeps
   nothing alive.
5. **Confirm** the app took the chat, polling every 2 s up to 60 s. Only the `lsof`
   holder decides; `notLoaded` from the daemon is recorded but is not proof
   (`README.md:495-499`). Confirmed when all hold:
   - the lock file exists again;
   - its `lsof` holder PID differs from the daemon's PID and from the `app-server proxy`
     child cctrl started, and the holder's executable is inside the desktop app bundle
     (P0: the daemon's binary is outside the bundle and the app's holder is inside it,
     so both tests apply);
   - no live cctrl tmux owner and no argv match exist. Those checks are the shell
     functions `_codex_thread_has_live_tmux_owner` (`cctrl:17520`) and
     `_codex_thread_has_live_process` (`cctrl:17511`), so the shell runs them after the
     adapter returns its holder facts; they are not ported to Python.

   With a first message, the queue (`thread/queue/list`) also drains.
6. **Record**: only after confirmation, one registry event sets `app_host: desktop`.
   On timeout the result is `handoff: unconfirmed`; the record still gets
   `app_host: desktop` (the daemon must not resume it either way), the queued message is
   left in place, and the output prints the recovery: open the chat in the desktop app,
   or `cctrl session wake-app <id>` (step 4 and 5 only). Never fall back to a daemon
   resume.

The `--json` result gains `handoff` (`confirmed | unconfirmed | app-not-running |
bootstrap-failed | release-timeout | not-requested`), `app_host`, and the wake/queue sub-results. Exit code is 0 only for
`confirmed`. A non-zero `unconfirmed` still wrote a record and created a chat, so the
output says: do not re-run `start` (that makes a second worker); run
`cctrl session wake-app <id>` instead.

### Later messages

`cctrl bridge send codex:<id>` and mailbox app delivery check the registry first. For
`app_host: desktop`:

1. Read state through the daemon with `thread/read` (no turns, no resume) for archived
   and `notLoaded`, exactly as `probe` does today.
2. Queue once with `bridge_codex.enqueue` (daemon `thread/queue/add`; keeps the existing
   ambiguous-result handling and client ids). P0 showed it lands in the queue the app
   drains, and an app-held chat runs it within about 10 s with no wake.
3. Wake only if the chat is **not** loaded in the app and wake is allowed
   (`--no-wake` and `messaging.codex.wakeOnSend` still apply):
   - "Loaded in the app" uses the same test as start step 5 (lock exists, holder PID is
     not the daemon's, holder is the desktop app). Loaded: no wake; the app runs the
     queue itself (P0 confirmed). A wake would be a harmless no-op (P0 (f)), but is
     skipped anyway.
   - Lock held by anything else (a CLI or tmux writer): no wake, note `foreign_writer`.
   - No lock and the desktop app process is running: `open -g codex://threads/wake/<id>`.
   - No lock and the app is not running: no wake, never launch the app (operator
     decision on record); note "queued; desktop app not running, runs when the chat is
     opened".
   - `lsof` missing or failing: unknown, no wake, say so.
4. ACK and reply receipts only queue, as today.
5. `--steer` to an app-hosted recipient is refused up front with outcome `app-hosted`
   and queued instead, rather than relying on the daemon's `turn/steer` skip falling back
   (`lib/native_bridge.py:1078-1082`). The sender is told it was queued.

### Never resume app-hosted chats on the daemon (P1)

Both resume sites get the same hard gate, checked from the cctrl registry, not from
provider facts:

- `lib/bridge_codex.py`: `wake_candidate` returns `False` and `wake()` returns
  `skipped`, reason `app-hosted chat: never resumed on the daemon`, when the thread's
  record has `app_host: desktop`. `deliver_codex` (`lib/native_bridge.py:980`) passes the
  flag in; `wake()` re-reads it itself just before line 317, so a stale caller cannot skip
  the gate. The app-hosted wake (`open`) is a separate function and never shares code with
  `thread/resume`.
- `lib/codex_peer_delivery.py`: for `app_host: desktop`, refuse the
  `thread/resume` + `turn/start` path (`:154-165`) with `deferred`, reason
  `app-hosted`, and let the shell route the notification through the queue path above.
- Unknown registry state (record unreadable) fails closed: no daemon resume.

Why the gate is needed even with today's lock check: when the desktop app quits, its lock
goes away, the chat reads `notLoaded`, source `appServer`, unarchived, so today's gate
says "wake" and the daemon takes the chat back.

**Chats cctrl did not create: inverted gate (operator decision on record).** Chats
Matthew opens or creates in the desktop app (the README "native app task" row,
`README.md:408`) carry an app source but no cctrl record, so a registry-only gate would
miss them. So the gate is inverted: a daemon resume (bridge wake or mailbox delivery) is
allowed only when the cctrl record says `app_host: daemon` explicitly (cctrl-created,
daemon-hosted). Every other chat, including untagged app chats and records without the
field, is never reopened on the daemon: queue-only, with a wake link instead of a resume
when the desktop app is running. This changes today's behaviour for untagged app chats
and for existing `--app-owned` records written before the field existed; P1 sets
`app_host: daemon` on new `--app-owned` launches, and the README notes that older
records are queue-only.

**Mailbox ownership check.** `_peer_app_owned_verify` (`cctrl:10013-10025`) gets an
app-hosted branch: for `app_host: desktop` it passes on the registry record, a daemon
`thread/read` cwd match (no turns, no resume), and either "loaded in the app" (step 5
test) or "no lock" (app closed, message waits in the queue). It never calls the
`--verify-only` lock check that raises at `codex_peer_delivery.py:123-124`. A lock held
by anything other than the desktop app still fails. This fixes all four callers: register
(`cctrl:7899`), sender binding (`cctrl:10056`), reachability (`cctrl:11646`), delivery
(`cctrl:12123`).

**Not guarded, out of scope.** `cctrl start -r <id> --agent codex` (terminal resume would
take the chat as a CLI writer) and `cctrl session archive` on an app-hosted id are not
refused today (the same gap exists for `--app-owned`). P5 lists them as unsupported
actions in the README note. P0 showed archive fails safely while the app holds the chat:
daemon `thread/archive` returns "already has an active writer" and `codex archive` exits
1. The README note says to archive app-hosted chats in the desktop app.

### Status and output: rollout jsonl

Chosen: read the chat's rollout jsonl file (read-only), path taken once from the daemon's
`thread/read` at creation and stored in the record; re-resolved with
`lib/codex_rollout.py` if the file moved.

Why: the rollout is written by whichever server holds the writer lock, so it reflects the
app's turns. It needs no server connection, works when the daemon is down, and never
risks a load. The daemon's `thread/read` only reports `notLoaded` for an app-held chat, so
it cannot say busy or idle. Queue state says what is waiting, not what ran.

Derived facts: `busy` (last turn started, not completed), `idle`, last agent message
(first 500 chars), last event time. Failure modes and handling:

- Format drift between codex versions: parse only known event types; anything else gives
  `unknown`, never a guess. Fixtures from both 0.167 and 0.173 in tests.
- Half-written last line: ignore an unterminated final line.
- Write lag: report the last event time so a reader can see staleness.
- File moved to archived sessions or missing: state `archived` or `unknown`.
- Size: reuse the existing byte and line caps (`lib/codex_rollout.py:16-18`); read from
  the end.

### `cctrl session ls`, restore and bridge status

- `session ls` (`cctrl:19251`): state `app-hosted` for `app_host: desktop`, with the
  rollout's `busy | idle | unknown` and `loaded-in-app | not-loaded | unknown` from the
  lock test. Existing `app-owned` stays for daemon-hosted ones.
- Snapshot restore already skips app-owned records (`cctrl:23836`). Restore must also not
  send wake links at boot; queued items wait until the chat is opened or the next send.
- `cctrl bridge status` stale items (`lib/native_bridge.py:1433`): no change. P0 showed
  the daemon's `thread/queue/list` reads an app-held chat's queue without loading it.
  The "never resend" note stays.
- `session attach` on an app-hosted chat prints the app-opening hint, as for app-owned.
- The archive/unarchive recovery recipe (`README.md:493`) must say it does not apply to
  app-hosted chats.

### Desktop app caveat

`open` launches the desktop app if it is not running, so cctrl runs it only after
checking the app process is up. cctrl never starts the app (not on start, send or
`session wake-app`; operator decision on record), and never keeps it running, restarts
it or watches it. Between the check and `open` the app could quit; then `open` would
launch it, which is accepted as a narrow race. `open` needs the logged-in GUI
session; over plain SSH with nobody logged in it fails, which is reported as a wake
failure with the message left queued.

## Phases

- **P0 live probe (done 2026-12-04, see P0 probe results).** On the always-on Mac, with a
  throwaway chat: (a) does daemon `thread/queue/add` reach the queue the app drains;
  (b) can the daemon `thread/queue/list` and `thread/read` an app-held chat without
  loading it; (c) can an empty chat (no turn) be unsubscribed, queued and woken;
  (d) does `open -g` still wake; (e) the lock holder's PID and executable path from
  `lsof`, and the daemon's PID and executable path, to confirm the daemon binary is
  outside the app bundle; (f) what does a wake link do when the app already holds the
  chat, and when a CLI holds it. Results go into this plan as reported facts.
- **P1 gates (ships alone, safe without the rest).** Registry read helper for
  `app_host`; the two resume gates, inverted (only `app_host: daemon` may be resumed);
  `app_host: daemon` on new `--app-owned` launches; the app-hosted branch of
  `_peer_app_owned_verify`; tests. This changes behaviour for chats without the field:
  they are no longer resumed on the daemon.
- **P2 start flow.** `--app-hosted`, adapter `handoff` with the bootstrap turn,
  `thread/unsubscribe`, lock polling, queue, wake (only when the app runs), confirm,
  `session wake-app`.
- **P3 later messages.** Bridge and mailbox routing for app-hosted recipients (queue via
  the daemon; no stale-report change needed).
- **P4 status.** Rollout reader, `session ls` state, attach hint.
- **P5 docs.** README table note (with unsupported actions: terminal resume, archive),
  `--app-hosted` section, recovery recipe caveat, help and completions. Stale since
  12-03 and to be rewritten: `docs/peer-messaging.md:276-281` and `:451-461` ("the shared
  app server owns" desktop-app threads; "cannot create a second writer") and
  `AGENTS.md:128` (the bridge "resumes only a daemon-owned desktop-app thread"), which
  all assume the daemon is the desktop app.

Each phase: one commit, targeted tests, then the full suite before push; installs need
Matthew's yes.

## Tests (no live app, no live daemon, no real `open`)

- A fake `open` executable (via the config key) that records its argv and can be told
  to fail, hang or succeed; assert `open` gets only `codex://threads/wake/<id>`.
- The handoff against a fake app-server client: bootstrap `turn/start` is sent before
  `thread/unsubscribe` on the same connection; a missing `turn/completed` gives
  `bootstrap-failed` with no unsubscribe and no queue; the first message goes through
  `thread/queue/add`, never `thread/resume`.
- Fake app-server client (as in `tests/test_bridge_codex.py`) that records every method;
  assert `thread/resume` and `turn/start` are never sent for an `app_host: desktop`
  record, in `send_and_wake`, `wake`, and `codex_peer_delivery.deliver`, including the
  app-closed case (no lock, `notLoaded`, source `appServer`).
- `_peer_app_owned_verify` with an `app_host: desktop` record and the app holding the
  lock: passes for all four callers (register, sender binding, reachability, delivery);
  fails when a CLI holds the lock.
- `--steer` to an app-hosted recipient: refused, queued, no `turn/steer` sent.
- Fake `CODEX_HOME` with a lock folder; a fake `lsof` that reports a holder PID and path
  inside or outside a fake app bundle. Cover: release timeout, confirm timeout, holder is
  a CLI, holder PID equals the daemon's PID (not confirmed, even with `notLoaded`),
  `lsof` missing.
- Start flow end to end against fakes: confirmed, unconfirmed, release-timeout, no `-m`.
- Rollout reader on fixtures: busy, idle, partial last line, unknown events, archived
  path, both codex versions.
- `session ls` JSON shows `app-hosted`; snapshot restore ignores the record and sends no
  wake.
- Lints: the tmux isolation and public-hygiene checks cover the new docs.

## Rollout and rollback

Rollout: P1 first and installed on its own. Then P2-P4 behind the per-start flag. Try
one worker with `--app-hosted` and a browser task; check the phone sees it. App-hosted
stays per start (operator decision on record).

Rollback: stop passing the flag; new workers go back to daemon-hosted. Existing
app-hosted chats stay in the app and keep working there. **Hazard:** a cctrl build
without the P1 gate ignores `app_host` and would wake those chats on the daemon when the
app is closed. `messaging.codex.wakeOnSend: false` covers only the bridge
(`lib/native_bridge.py:994-997`); the mailbox app delivery (`codex_peer_delivery.py:154-158`)
has no switch. Before downgrading below P1: set `wakeOnSend: false`, and either archive
the app-hosted chats (in the desktop app; the daemon refuses while the app holds them)
or deregister them as app peers (`cctrl peer` registration) so no
mailbox delivery targets them.

## Open questions for Matthew

Decided (operator decision on record, 2026-12-04):

- Q1 default: app-hosted stays per start; no default switch.
- Q2 app not running: wait; cctrl never launches the desktop app (start or send).
- Q5 P0: approved, then one more throwaway chat approved; completed in two runs (see P0
  probe results). Only the CLI-holder half of (f) was not run.
- Q6 untagged chats: inverted gate; only records marked `app_host: daemon` may be
  resumed on the daemon; never reopen others.

Still open, to be asked again with the P0 results:

3. Should `release-to-app` and `launch-to-app` also hand over to the desktop app (they
   end in the daemon today), or stay as they are? P0 adds: a handover needs a chat with
   at least one completed turn, so an empty `launch-to-app` chat could not be handed over
   as is.
4. Is a way back needed (hand an app-hosted chat back to the daemon or a terminal), or is
   the handoff one-way like release-to-app?
