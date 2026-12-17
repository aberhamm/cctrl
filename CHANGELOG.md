# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/).

## [Unreleased] - 2026-10-02

### Added
- **Optional chm fleet sources for native Claude and OMP sessions.** A host registration can now run a configurable, bounded `chm sessions --json` command locally or over SSH, map its discovery rows into `fleet --json-v2`, preserve status source and confidence, and expose warnings. Chm rows never claim tmux actions; unreachable, timed-out, failed, malformed, or version-unknown sources mark the host and fleet partial without hiding healthy hosts.
- **`cctrl session restore --after-server-death`: restore after a tmux server died without a reboot.** Snapshots record each tmux server's identity (`boot_id`; per server label, pid, start time, process start; additive, schema stays 2), and a changed server keeps the last list of a server that changed (a newer capture replaces an early copy until a restore pins its bytes) under `snapshots/deaths/` (newest 5). The mode lists by default and launches nothing; a launch needs `--only-exact NAME` per session plus `--plan DIGEST` from a list at most 60 minutes old. It refuses a reboot (exit 64, use `--boot`), a server that never died (64), an old server that may still run or a new server that is not up (69), a gap over 15 minutes without `--accept-gap` and over 24 hours always, closed, archived, released or since-touched sessions, and rows with no server label. A Codex session idle so long that its rollout was compressed is refused too (its last use cannot be read, so it counts as unknown and is not final); start it by hand with `cctrl start DIR --agent codex -r ID` (DIR is the session's directory; without `--agent` the default agent is used, not Codex). Waves of 2 with the boot gates (an unreadable metric holds), at most 20 sessions, one attempt per row, `--again` after another restore within 6 hours, a third refused. Docs: README, `cctrl session restore --after-server-death --help`, the fleet-manager skill.
- **`cctrl session restore --only-exact NAME`, and the summary names deferred rows.** `--only` is a substring match, so `--only web` also restored `web--2` and anything else with `web` in its cwd. `--only-exact` (repeatable, union with `--only`) matches a row only when NAME equals, case-sensitively, its full tmux session name or that name without its `TMUX--` or `TMUX--<tag>--` prefix, where `<tag>` is this host's device tag or a tag cctrl knows (`ms`, `mbp`, a `hosts.json` alias; any other first segment is part of the name, so `portal` never reaches `TMUX--web--portal` from a host without that tag); a `--N` suffix is part of the name, and a bare name that fits rows of several known host tags selects all of them. A NAME that matches no row refuses the run (exit 64, nothing launched; the name is on stderr and in the `--json` `error`), so a typo cannot restore a subset in silence. The final summary now prints the names of every row left deferred by the live ceiling, `--limit` or the total timeout (waves and `--boot` included) with a one-line `--only-exact` hint; nothing is printed under `--quiet` or `--json`. `--only` behaviour is unchanged.

### Fixed
- **A chm fleet source on Windows starts from a path with spaces and never hangs `cctrl fleet`.** A local `chm.command` such as `"C:\Program Files\chm\chm.exe" sessions --json` kept its quotes inside the program name, so Windows could not find it and the host showed as partial. The quotes are now removed. After a timeout, the wait for the ended process tree had no limit, so a `taskkill` that failed or a child that kept the pipes open made `cctrl fleet` wait forever; it now gives up after a few seconds and reports the timeout. An `--ssh-bin` that names an existing program is no longer split at its spaces.
- **Renaming, tagging or resuming a session no longer changes another conversation's record.** A record kept the tmux name of its first launch. When its conversation was resumed under another name (a `--N` slot), everything that looked the record up by tmux name found the record of whichever conversation had used that name before. `cctrl rename`, `session set-role`, `session reconcile-names` and the launch's own MCP mode and pane receipt then wrote there, and the next resume of that other conversation showed the wrong label. A resume by id now stores its pane receipt in its own record, which also moves the record's tmux name to the session it runs in, so `session ls`, `peer ls` and the other lookups by name find the right record. It follows that the next resume reuses the latest name, not the first (a resume that changes the role family still gets a new name). Rename, set-role and reconcile-names use the record of the conversation that runs in the session now (the id Claude reports; for Codex the conversation last launched there), and they move the record of a session that an older cctrl resumed. If the running conversation has no record (after `/clear`, or a session cctrl did not start), no record is written: rename says so, `--succeeds` passes that note on, and set-role reports "tmux options only".
- **`cctrl rename` refuses an empty label.** An empty or whitespace-only label, also with `--self`, blanked the label and reported success. It is now a usage error (exit 64) and nothing is changed.
- **The one-fleet-manager guard and `session set-role` read and write the same role.** set-role writes the tmux options and the running conversation's record, while the guard, `session ls`, `peer ls`, `peer whois`, the sender attestation and the doorbell read the record found by tmux name. After a `/clear` or a `/resume` inside Claude those differ. The tmux options now win for a live session everywhere, set-role sets them first and fails if it cannot, and the name lookup follows the conversation that runs in the session. The guard is also fail-closed: when a tmux server does not answer or a live session's record cannot be read, the launch or tag is refused (exit 65). The message names the tmux socket or the record file that failed and the check to do next, and says before any command that a person has to confirm what the session is: an agent stops and reports. Session names in the printed commands are shell-quoted. `--succeeds` takes exactly one session name; an empty value or one with a line break or another control character is a usage error (exit 64), because two names on two lines matched two live fleet managers and started a third.
- **Restore and realign use a conversation's own launch flags.** Snapshots, restore plans and `session doctor --fix` looked profile, model, MCP mode, role and the other flags up by tmux name, so with two records on one name a conversation could be restored with the other's profile and MCP mode. They now go by conversation id. When a conversation has a v2 record (`task-*.json`), flags in an older legacy file (`<tmux name>.json`) of the same conversation are not used. Planning reads the conversation's current record again, which also corrects wrong flags in snapshots written before; without a record, an old snapshot's flags are dropped (with a note on stderr) when another record claims the name. Realign also takes the directory and purpose from that record, and skips a session whose conversation has none.
- **Resuming a conversation with another `--profile` is recorded.** The record kept the settings of the conversation's first launch, so after `cctrl start -d -r <id> --profile other` a later `session restore` or `session doctor --fix` went back to the old profile, and possibly to another account. The record now holds the last launch: profile, billing, model, launch command (permission mode, sandbox, bridge choice), MCP mode and folder, plus the peer name when `--peer` is given. A resume without `--profile` runs, as before, with the shortcut's or default profile or none, and now records that. A refused or failed resume leaves these fields, the label and the role as they were. A restore or realign keeps the recorded origin of the profile, and a realign now also passes the permission mode on. Words after `--` (the prompt) are no longer read as launch flags.
- **A restore or realign never starts with more permissions than the last launch had.** Codex `-s` and `-a`, and Claude's `--permission-mode=MODE`, were not always read back, so a conversation last launched with `-s read-only` was restored with `--yolo`; a prompt with a newline and an apostrophe lost all flags. All forms are now read, the stricter value is used next to `--yolo`, and a limit that cannot be repeated gives `--sandbox read-only` or `--permission-mode plan` with a note on stderr.
- **`session doctor --fix` no longer realigns a session without its profile.** When the profile file had been deleted or renamed, the relaunch silently left `--profile` out, so a session that got plan mode from its profile came back with bypassed permissions, possibly on another account. The profile (recorded, or the one a shortcut or the default gives) is now checked before anything is closed. A missing, unreadable or invalid file leaves that session running and untouched, names the profile and the next step, and makes the exit code 1; the other sessions are still realigned. The audit shows it too (`realign_blocked` in `--json`).
- **A launch no longer runs without its profile when the file is broken.** An invalid or unreadable profile file was noticed only while looking up the MCP mode. With `--mcp` given, or a mode recorded for a restore, nothing read it: `session restore` brought a plan-mode session back with bypassed permissions, or a Bedrock session without Bedrock, and reported success. `start`, `start -r`, `cctrl @key`, `--app-owned` and `session restore` now check the file before anything starts: exit 64 with the profile named, and for a restore a failed row (the other rows still restore).
- **`session doctor --fix` keeps a recorded `--profile none`.** The relaunch left it out, so a session started without a profile could come back with the one of its shortcut, its folder or the default, possibly on another account. It is passed on now, as `session restore` does.
- **`session doctor --fix` checks the whole relaunch before it closes a session.** With the folder gone, or a shortcut with an invalid `mcp` or role, it closed the session, could not start it again and exited 0. Such a session, and one whose peer name is held elsewhere or whose relaunch the memory guardrail refuses, is now left running and `--fix` exits 1. If the relaunch still fails after the close, `--fix` exits 1 too and prints the command that brings the session back. Messages of the relaunch go to stderr, so `--fix --json` stays valid JSON.
- **Launches work right after a crash.** A hard kill or a power cycle leaves the settings files of the old sessions behind. While the last one was younger than 10 minutes, the cleanup that runs inside every new pane returned an error and ended the launch before the agent started, so `start`, `session restore` and `session doctor --fix` could not bring a session back. The cleanup can no longer fail a launch.
- **`cctrl start` reports a launch that ends before its agent starts.** Without the health check (plain `cctrl start`, `--no-health-check`) it printed "detached session started" and exited 0 although nothing was running. It now waits until the pane reaches the agent, normally no extra time, and exits 1 if tmux confirms that the pane ended first. If tmux does not answer, it says so and leaves the record alone.
- **A plain `cctrl start` no longer switches off the startup check of later launches.** When it had to start the tmux server, its internal marker `CCTRL_ATTACH_AFTER_START=1` stayed in that server's environment, so `start -d` and `session restore` run inside it skipped the check and could report a dead session as started or restored. The marker is no longer exported, and a value a running server already holds is ignored.
- **The startup check reports an end only when tmux confirms it.** One failed `tmux has-session` made `start -d` and `session restore` report a live session as ended. It now takes two answers, 0.3 s apart, that the session or its server is gone. If tmux does not answer, the check goes on until its timeout and says so.
- **`session restore` reports an agent that dies right after it started.** The first attempt failed, but the retry found the dead agent's pane, which stays open for a few seconds, and recorded the row as already live: `restored=0 failed=0`, exit 0. Such a row is now failed with the agent's exit message as the reason, not the health check's "polling" line, and the restore exits non-zero. A conversation that was live before the restore is still already live.
- **A restore leaves no settings of its own in the tmux server.** When `session restore` started the tmux server, the server kept `CCTRL_LAUNCH_RECEIPT_FILE` (a file in the restore's scratch folder, deleted afterwards) and `CCTRL_ATTACH_PROMPT=never`. Every later `start -d`, `start -d --no-health-check` and plain `start` on that server then exited 1 on a failed `mktemp` although its session ran, and `session doctor --fix` misreported its relaunch. Restore and `launch-to-app` no longer export either value. A receipt that cannot be written is now a warning, so a server that already carries such a path fails no launch. `session restore` cannot tell a session's name without its receipt, so there such a row is failed with that reason and not retried, instead of being restored under its recorded name or, when its agent died, counted as already live. A `CCTRL_ATTACH_PROMPT=never` such a server holds still turns off the attach question; remove it with `tmux set-environment -gu CCTRL_ATTACH_PROMPT`.
- **`start -d` and `session restore` no longer call an agent ready that dies a few seconds after its prompt.** The startup check said ready once the prompt was up on two polls (about 2 s); an agent that died 6 s after start was then counted as restored, exit 0. Ready now also needs the agent to stay up 8 s into the check (`CCTRL_HC_MIN_ALIVE_SECONDS`, below the check's timeout); a death in that window fails the launch with the agent's exit message. A healthy launch takes about 8 s longer (measured 10.5 s against 2.27 s with the wait off), and `session restore` launches rows one after another, so a restore takes about 8 s more per row; `CCTRL_HC_MIN_ALIVE_SECONDS=0` turns the wait off. An agent that dies later is not caught.
- **`start -d --health-check-timeout` refuses a value that is not whole seconds.** `8s`, `1.5` or `abc` ended the launch with exit 1 and only "value too great for base", leaving the session running with no `health_status`. Such a value is now a usage error (exit 64) before anything starts; the startup check itself reads any non-digit timeout as its 30 s default.
- **`start -d` leaves its agent choice out of a tmux server it starts.** It exported `CCTRL_AGENT`; when it created the server, the value stayed in the server's environment, and a plain `cctrl start` in any later pane there took that agent over the configured default. The agent now reaches only the launched pane's command. A `CCTRL_AGENT` the user exported is left as it is.
- **A `--peer` launch with a profile leaves the profile's env out of a tmux server it starts.** `start -d --peer`, `@shortcut -d --peer`, `session restore` (with `--boot`) of a row recorded with a peer, and `session doctor` realign applied every profile env entry to cctrl's own environment before `tmux new-session`. When that call created the server, the server kept the values (possibly credentials) as its global environment and every later pane in it saw them. The launch now starts the session without them; the launched pane still gets the profile, which its own cctrl applies. `session doctor --fix` also kept one realign's profile env for the next realign in the same run; each relaunch now runs on its own.
- **The global `--agent` flag stays out of a tmux server the launch starts.** `cctrl --agent X start -d ...` exported `CCTRL_AGENT`; when the launch created the server, the server kept it and a plain `cctrl start` in any later pane took that agent over the configured default. The launch now starts the session with the caller's own `CCTRL_AGENT` (or none); the pane still gets the chosen agent through its command. `--host` now forwards the agent as the remote's `--agent` flag instead of an exported `CCTRL_AGENT`, so a remote launch leaves it out of the remote server too.
- **`CCTRL_RESTORE_TIMEOUT` with a leading zero works.** Bash read `0900` or `08` as octal, raised "value too great for base" and abandoned `session restore` (plain, `--boot` and `--after-server-death`) and its busy check. The value is now read in base 10; one that is not all digits still gets the default (2700 s with `--boot`, 900 s otherwise).
- **`CCTRL_RESTORE_WAVE_SIZE` and `CCTRL_RESTORE_FM_BOOT_TIMEOUT` with a leading zero work.** A wave size of `0900` or `08` raised "value too great for base" in the wave loop, which then launched nothing and spun until the run timeout; a fleet manager boot timeout of `0900` reached its launch as written. Both are now read in base 10 in `session restore` (plain, `--boot` and `--after-server-death`); a value that is not all digits still gets the default (2 and 180 s). A wave size of 0 is unchanged: it launches every queued row the live ceiling allows in one wave.
- **The other `CCTRL_RESTORE_*` numbers with a leading zero work too.** `CCTRL_RESTORE_MAX_ATTEMPTS`, `_GATE_SAMPLE`, `_GATE_POLL`, `_WAVE_PAUSE`, `_MAX_SWAPINS_PER_S`, `_DEATH_HOLD_MAX`, `_BOOT_MAX_AGE` and `_MAX_SNAPSHOT_AGE` of `0900` or `08` raised "value too great for base" or were read as octal: retries fell back to 2, a gate setting stopped the run before any launch, a hold limit after a server death never ended the hold, and an age limit of `08` let any snapshot through. They are now read in base 10 in `session restore` (plain, `--boot` and `--after-server-death`); a value that is not all digits, or has more than 18 significant digits (which bash wrapped to a negative number, here and for the settings fixed before), gets the default. A value of 0 keeps its meaning for each one.
- **`CCTRL_FLEET_LOCK_MAX_AGE` is read in base 10 and never run as an expression.** The fleet-manager launch lock compared its age with the raw value inside bash arithmetic, so `08` raised "value too great for base" (an old lock with a live pid then never went stale), a non-digit value such as `abc` made the command exit with "abc: unbound variable", and a value such as `BASH_VERSINFO[$(cmd)0]` ran `cmd`. It now goes through the same base-10 read as the restore settings: a value that is not all digits, or has more than 18 significant digits, gets the default of 120 s; 0 still makes any lock older than 0 s stale.
- **`start -d -r <id> --fork-session` leaves the record of `<id>` alone.** It wrote the fork's profile, MCP mode, label and role there. A fork now gets its own record (`lineage.forked_from_id` names its origin) and no longer takes the origin's label, role or tmux name.
- **A failed launch takes back only what it wrote.** With two launches of one conversation, the one that failed could overwrite the settings of the one that runs, a label or role given meanwhile, or delete the record. The check and the write now share the record lock, and nothing is taken back once another launch has recorded itself. A launcher killed before tmux starts still leaves its settings in the record.
- **Two open records on one dead tmux name: the newest pane decides when activity does not.** The snapshot refused both when their last activity was too close or their directories differed. It now compares the pane start times stored at launch, and still refuses when one is missing, they are equal, or the older pane's conversation was active last.
- **`cctrl rename` changes the title a running Claude shows.** It only appended a `custom-title` line to the transcript, but a running Claude shows the name it holds in memory, so the UI kept the old title while the command reported success. For an idle Claude session rename now types `/rename <label> (TMUX--...)` through `session say` and waits up to 3 seconds for Claude to report the name. A busy session, a dialog, a question, an unsent draft, the calling session itself (`--self`), or a label with control characters or over 199 characters including its suffix (Claude cuts longer names) is never typed: the transcript title is written as before and the output says "live title NOT changed" with the reason. A session with no transcript yet says so too, and renaming back to the title Claude already shows also corrects a different last title in the transcript. Codex sessions are unchanged.
- **A resume keeps the recorded label.** `cctrl start -d -r <id> -m '<prompt>'` titled the session from the prompt, and without `-m` from the directory name. It now uses the label recorded for the conversation. An explicit `-n` still wins and is now also stored in the record (the record kept the old label before), and a resume that changes the role takes the new role's label. Without a recorded label nothing changes. `cctrl --host X start` no longer adds a default `--purpose` to a resume or next to an explicit `-n` (it won over both), and a remote `@key` resume no longer forwards a worker role nobody stated. A resume with `--orch-kind fleet` drops the `☆ ..., handing over` label. Update all hosts together: an older local cctrl still sends the derived `--purpose`, and an updated remote stores it as the label.
- **A single `peer recv` prints the ready ack command.** The README promised that human `recv` output ends with the ack command, but only `--all` and `--limit` did; a single recv printed the bare message. It now ends with `cctrl peer ack ID --as NAME`, and its empty `--json` result carries `ack_token: null` like the batch forms (a single recv already stored and printed its token). Tests now pin the single-recv token stamp.
- **A failing `jq` can no longer empty or corrupt the mailbox.** Single `peer recv` ignored the exit status of the `jq` that builds the updated mailbox; an empty result went to the rewrite, whose fallback wrote it out, leaving `messages.jsonl` at 0 bytes. Every rewrite now refuses input that is not a JSON array of objects (nothing is written), and the fallback checks the `jq` status and the line count against the array before it renames a same-directory temp file over the mailbox. A failing `jq` in the steps that decide what to write now stops `recv`, `ack`, `send` and the peer-identity lookup before the store is changed: exit non-zero, mail still queued (or still delivered, for `ack`), store byte-identical; before, some of those failures printed `No messages.` or read mail as received with exit 0, and a failing binding or `created_at` lookup switched the sender and addressee checks off. `ack` also exits 1 when its jq cannot say whether anything needed acking. `send` appends nothing when its message could not be built. A `jq` that fails after the store was written (for example while printing the result) is not covered: `recv` may then exit non-zero with the mail already marked delivered (read it with `--status delivered`), and `ack` or `send` may exit non-zero although the change is stored; do not retry `send` blindly. `peer gc` is not rebuilt by this fix, but it is not byte-for-byte the previous release either: it now exits 1 when its status filter cannot be built, and its mailbox rewrite is the stricter shared one above. Known limitations of `peer gc`: it checks only that the archive append and the mailbox rewrite succeed, not that the archive holds whole rows, so a torn last archive line or a `jq` that cuts a row can still make gc drop mail that is not fully in the archive; a failing `jq` in its selection step gives exit 0 and "Eligible messages: 0"; an empty `jq` output can drop rows; a retry after a partial failure writes the same rows to the archive again. Covered by tests that fail each distinct `jq` call of recv, ack and send in turn, and by tests for the ack and binding cases.
- **`peer recv` checks the rewrite that marks mail delivered.** When both the `lib/mailbox.py` rewrite and the `mv` fallback failed, recv ignored the result and printed the mail as received (exit 0) while the disk still said `queued`. It now exits 1, prints nothing on stdout, says so on stderr and leaves the mail queued. A closed or broken stdout still gives a non-zero exit (covered by a regression test).
- **BREAKING: a bare `peer ack --all` acks nothing; `recv` prints an `ack_token`, and `peer ack --batch TOKEN` acks exactly that call's mail.** `ack --all` acked every `delivered` message, but "delivered" only means a recv marked it: a caller that discarded recv's output, or whose recv was killed or shared with another consumer of the same name, acked mail nobody had read. Now `ack --all` exits 64, acks nothing and lists id, sender, subject and delivered time of what waits, with a `peer show ID` hint. Ack by ids, or `ack --batch TOKEN`; the token is printed by `recv` (JSON `ack_token`, the human footer; null when the call delivered nothing) and stored per message at delivery (field `ack_batch`, outside the sealed fields, so older releases and verification are unaffected). A token never acks mail delivered after its recv; an unknown or foreign token exits 64. The nudge line, the Stop doorbell text, README, the MCP schema (`recv_message` returns `ack_token`; `ack_message` takes `batch`; `all` is refused with the waiting list), completions and the shipped skill text change with it. Scripts that ran `recv --all ...; ack --all` must switch to `ack --batch "$(... | jq -r .ack_token)"` or ids. Releases still running keep the old bare `ack --all`.
- **Upgrade every host together (mixed releases).** The bare-`ack --all` refusal and the addressee guard in `ack` apply only on the machine that runs the ack. A host still on an older release acks every `delivered` message on a bare `ack --all`, including rows a newer release stamped with a token, and a recv by an older release leaves no token (`ack --batch` then has nothing to match and exits 64). Until all hosts that read or ack the same mailbox run this release, treat `ack --all` on an older host as unsafe.
- **`peer ack` applies the addressee guard.** A name recycled to a new occupant could ack mail delivered to an earlier session of that name (recv, inbox and check already refused it). Ack by id now refuses such a row (exit 64, "addressed to an earlier session of this name"); a batch acks the valid ids, lists the others under `blocked` (human output: `Blocked: N`) and exits 0, unless every requested id was blocked: then nothing was acked and it exits 64 with the `blocked` list (single-id acks already did). Blocked rows stay `delivered`. `peer reply`'s auto-ack inherits the rule and reports it as a failed ack.
- **A lock that vanishes between the stat and the read is "gone", not "corrupt", and bash no longer prints the failed read.** `_cctrl_lock_judge` read the pid with `IFS= read -r pid < "$lock" 2>/dev/null`; bash prints a failed redirect before the `2>/dev/null` applies, so a reader that lost a race with a normal release saw `messages.jsonl.lock: No such file or directory` on stderr (a caller piping `2>&1` into `jq` broke its own JSON), and the empty pid was then judged `corrupt` (stale), unlike `lib/locks.py` (unreadable = `gone` = not stale). The judge now treats an unreadable lock as gone and the release path silences its read. Empty or junk content is still stale.
- **`cctrl hooks install` and `cctrl statusline claude install` no longer wipe an invalid `settings.json`.** Both used to read an unreadable or invalid file as `{}` and rewrite it with only cctrl's entries. They now refuse (exit 1, no "Installed", file byte-identical) and, on a valid file, merge atomically with a backup.
- **Bridge ledger follow-ups.** Two concurrent retries of a `failed` mailbox route can no longer both write: the failed-to-routing move is one conditional UPDATE, and the loser is refused with "already being retried". The confirm tick reads through a new `messages(dispatcher, delivery, status, created)` index (added to existing ledgers on open) instead of scanning the table, and its speed test now seeds rows inside the one-day band and EXPLAINs the real SQL. The SendMessage log no longer records a rejected send (structured `success: false` or `error`, or a "no agent named" rejection) as `sent`.
- **A failed `tmux new-session` no longer deletes a resumed conversation's canonical task record (D10b).** Only a provisional `launch-*.json` written by that launch is removed; a resume's `task-*.json` stays, with a warning, and the session index is pointed back at its previous target. A resume that created the record and then failed to start removes it again.
- **Bridge nits batch B (mdec-1117).** A Codex ACK now records what its retirement outcome proves about a late queue delivery: `already_consumed` adds `late-native-delivery-after-handled`; `absent`, `race`, `unknown`, `identity_mismatch` and `unknown_identity` add `late-native-delivery-possible` (`late_native_delivery_possible`), once each. The peer-messaging docs now list the inbox `view` key, the prefix-based receipt classification of native ingress and the `thread/read` round trip on send/reply. The restore lock refusal (exit 75) reads the lock's created time through the same reader as status, busy and acquire.
- **Boot restore step 2 fix round 3 and nits (mdec-1114).** The lock is judged by its holder's own recorded `max_age` (a lock without one falls back to 3300 s), which is now capped at 86400 s (an opt-out `CCTRL_RESTORE_TIMEOUT=0` holder records a year, so a reused pid could hold the lock for the rest of the boot). A lock dir with a pid but no `created` file is read the same by `restore status`, the busy check and acquire (by the dir mtime). `restore status` shows `boot_run: unfinished` (state file, no final outcome, no live holder) and `current_run` carries `pid`, `boot_id` and `max_age_seconds`; the fleet-manager skill says a `failed` last run wins over `unfinished`.
- **Self-install refuses before it writes.** A refused install (dirty tree, no primary checkout) no longer leaves an empty `$CCTRL_HOME/releases`; the test asserts `current` is untouched on refusal.
- **Native bridge: a stale daemon is detected and refused (B2).** The CLI reused any live endpoint row, so after an upgrade an old daemon handled `ack`/`reply` with no native queue retirement while the CLI reported success, and the stale Codex queue copy arrived later. Daemons now record a protocol (2) and capabilities (`native_retirement`, `reply_acks_original`, `sender_envelope`, `admission_gate`) in a new `endpoint_protocol` table (the `endpoints` table is unchanged, so old daemons still run); a row with no record is protocol 1. An outdated daemon allows only `stop`, `list`, `status` and `inbox`: `send`, `ack` and `reply` (and MCP `native_send`/`native_ack`/`native_reply`) exit 1 with error code `daemon-outdated` and do nothing; `enable` warns; `list` shows `daemon_outdated`. cctrl never restarts a daemon. **Rollout: right after install every running endpoint, including daemons started by the release before this one (they wrote no version record), refuses send/ack/reply until its session migrates.** Migration (drain held items first, `bridge stop`, `bridge enable`, repeat ACK for stale queue copies): `docs/bridge-daemon-migration.md`.
- **Native bridge fix round (review of mdec-1116 items 2+3).** `bridge ack|reply` now refuse (exit 1, no receipt, not marked handled) while a message is `held`, `refused`, `denied`, `expired` or `dropped`; `inbox --view stranded` withholds those bodies (`admitted: false`, `[NOT ADMITTED ...]`). The `Sender:` line is always emitted (`unknown (no envelope recorded)`) and values are JSON-quoted with charset-limited bases, so claimed names cannot forge provider-reported bases or the harness.
- **Native bridge: no double delivery, receipts are control facts, mailbox reply by ID, sender envelope (mdec-1116 items 2+3).** (1) `bridge inbox` listed every unhandled message, including ones native delivery had already accepted, so a busy Codex model could answer from the inbox while the same input stayed in the native queue and surfaced again as a fresh turn. The default view is now `actionable` (only `failed`, i.e. not accepted by native delivery); new `--view stranded` (held, refused, denied, expired, dropped, ambiguous, submitting, persisted; `actionable: false`) and `--view history` (everything sent or received, receipts included) are inspection only; `native_inbox` takes the same `view`. (2) `bridge ack` and `bridge reply` retire the recipient's pending native Codex queue item through `thread/queue/delete`, only after `thread/queue/list` shows exactly one entry whose `clientUserMessageId` and queue ID equal the persisted submission; body text is never matched. The result reports `native_retirement.outcome` (`retired`, `absent`, `already_consumed`, `race`, `identity_mismatch`, `unknown`, `unknown_identity`, `not_applicable`, `unsupported`; `original.native_retirement` on a reply); final outcomes are recorded once, unresolved ones stay retryable. Claude input has no retraction: the message is marked handled and a later release is recorded as `late-native-delivery-after-handled` (`late_native_delivery: true`). (3) Receipts are `kind: receipt` control facts: born handled, never dispatched, never in the actionable or stranded views, and `ack`, `reply` and `send` of receipt text are refused; receipt wire text now says `control=true` and not to reply. (4) New MCP tool `reply_message {id, body, subject?}` replies to one received mailbox message by ID (recipient bound to the original sender, original acked, send-failed acks nothing) over `cctrl peer reply`; the `send_message` and `recv_message` descriptions no longer tell callers to reply with `send_message`, which acks nothing, and `route` guidance says the same. (5) Every bridge message carries one sender `envelope` snapshot (provider, session ID, identity basis, display name, harness, provider-reported source, host; each uncertain field `{value, basis}` or `unknown`), taken at the owning boundary, kept on retry, shown on a `Sender:` line and in `status`/`inbox`; routing IDs come from the actor, the provider-reported source is never read as the harness, and nothing is inferred from cwd, title or labels. A Codex sender's title and origin come from a read-only `thread/read` (`provider-reported:thread/read`; no resume, no writer); `bridge send|reply --name/--harness` (MCP `name`, `harness`) give an explicit claim. New ledger columns `kind` and `envelope` migrate in place.
- **Remote attach goes through the remote cctrl.** `cctrl --host H start -d` used to finish with raw `tmux attach-session` on the remote, which ignores the remote's `tmuxServer` (it looked on the default server and found nothing). It now runs `cctrl session attach NAME` there, so server routing and exact-name matching apply; `session attach`/`peer attach` over `--host` fail with a clear message (exit 127) when cctrl is missing on the remote, never falling back to raw tmux. `session attach NAME` with no match now prints the tmux server searched, the closest live names (e.g. `NAME--2`) and a hint, and exits non-zero. The documented recipe for opening a tab on another machine is `cctrl --host <host> session attach <name>` (README, cctrl-spawn skill).
- **`session restore` after a reboot on a host with `CCTRL_HOST_PREFIX`, and `start -r` from inside a session.** (1) The host check compared the snapshot's recorded `hostname` (the display prefix, e.g. `ms`) with `hostname -s` in some paths and the prefix in others, so a prefixed host could refuse its own snapshot ("snapshot hostname mismatch"). It now compares the durable cctrl host id; a snapshot with no host id (legacy) is accepted when its hostname equals the real `hostname -s` or the configured prefix. A genuinely different host is still refused (exit 64) with a stderr message naming both hostnames and host ids and `--force-host`; `--json` carries `snapshot_host_id`/`local_host_id`. (2) Without a terminal and without `--yes`, restore used to exit 64 silently. It now follows the needs-user-decision convention: exit 78, first stderr line `cctrl: needs-user-decision: restore-confirmation`, then an explanation; nothing is launched. (3) `CCTRL_TMUX_CONTEXT=1` is inherited by everything an agent runs, so `cctrl start -r ID` (no `-d`) from an agent's Bash tool ran the resumed agent inline in the caller's pane under the caller's identity. Now, inside a session with no terminal (stdin or stdout not a tty), start prints a note and starts detached (the session name and attach command are printed as for `-d`). `cctrl @name -r ID` follows the same rule (one shared helper decides it for both). Explicit `--foreground`/`--no-tmux` (the in-pane launch command passes it), and interactive use from a real terminal, are unchanged. The host-mismatch refusal now says `--force-host` skips only that check and rows are still matched by host id.

### Added
- **Codex bridge sends tell the sender when the recipient will not run the message yet, and wake idle desktop-app threads.** A queued message to an idle thread nobody has loaded used to wait until someone opened it (measured: up to 23 h). (1) The send result now has `recipient_state` and a plain `note` ("queued; recipient idle and not loaded, runs when it is opened or woken", "queued; recipient busy, runs after its current turn", "... CLI or tmux session that is not running, delivered when that session is resumed"). (2) `cctrl bridge status` with no ID lists your Codex messages still in the recipient's native queue after `messaging.codex.queuedWarnMinutes` (default 10). (3) After queueing, the daemon resumes the recipient once with `thread/resume` (like `codex queue --resume`) only if it is an unloaded, unarchived desktop-app thread with no foreign writer lock; CLI, tmux, archived and foreign-written threads are never resumed. A failed wake leaves the message queued and says so. The state read, queue and wake share one connection and a 35 s budget (a spent budget skips the wake as `timeout`); ACK receipts never wake; a missing lock folder or an unknown archived state means no wake. Archived state is read from the Codex state database (`archived` column, read-only), then from the rollout `path` (`/archived_sessions/` or `<codexHome>/sessions/`); the Codex `Thread` has no `archived` field, so none is read from `thread/read`, and an undecidable thread is never woken. `--no-wake` skips it for one send; `messaging.codex.wakeOnSend` (default `true`) turns it off. The old "the bridge never resumes" rule is now "resumes only daemon-owned app threads, to drain the queue". Restart a running bridge daemon to pick it up.
- **`cctrl peer setup`: opt in to Claude cross-session messages.** Claude holds a message between sessions of different permission classes, and cctrl starts every Claude in bypass mode, so Codex sends and sends to or from a normal-mode session were held (and expired in Desktop, VS Code and `claude -p`, which cannot show the dialog). `peer setup [--scope user|spawned|both] [--value accept|hold|refuse|unset] [--dir PATH] [--dry-run] [--yes] [--override-user] [--json]` sets `crossSessionInbound` after a Claude Code version gate (refuse below 2.1.224, warn below 2.1.232 and 2.1.248), a managed/project/local/invalid-value check and a printed trade-off. User scope writes `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json` (JSON-safe merge, lock, atomic replace, backup, symlink-aware, idempotent, invalid JSON refused). Spawned scope sets the config key `messaging.claude.crossSessionInbound`, which cctrl adds to the `--settings` overlay of new launches (a no-profile launch gets a key-only overlay); the stricter of the overlay and a user value wins unless `--override-user`. Applies to new launches only; a profile-none session without an overlay needs a fresh start. See the README section "Cross-session messaging setup" and `docs/peer-messaging.md`.
- **`cctrl peer doctor` messaging-readiness checks (read-only; a warning never fails doctor).** `claude_cli_version`, `claude_inbound_own_sessions`, `claude_inbound_spawned`, `claude_inbound_managed`, `claude_inbound_project_stricter`, `claude_inbound_invalid`, `claude_isolate_peer_machines`, `claude_dialog_expiry`, `codex_bridge_endpoints`, `codex_bridge_orphans` and `codex_bridge_unseen_owner`. Each prints the exact fix plus the `cctrl --host ALIAS peer setup --yes` form for every other registered host. Orphan daemons are reported only for archived or missing Codex threads, and the remedy is `env -u CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID=<thread id> cctrl bridge stop`; daemons whose owner is not visible but whose thread is not archived are information only: they go on a separate passing `codex_bridge_unseen_owner` check when a real orphan is also reported, and stay in the passing `codex_bridge_orphans` summary otherwise. Doctor never stops a daemon and never advises `kill`. When `messaging.claude.overrideUser` is not the JSON boolean `true`, the spawned check warns and keeps the managed, project or local remedy alongside it.
- **Findings note on Codex bridge auto-enable** (`docs/findings/codex-bridge-auto-enable.md`): a hook-started daemon outlives the hook, the hook must pass the thread ID itself, untrusted hooks never run, and SessionEnd does not fire on a hard kill. Nothing is auto-enabled.
- `install.sh` ends with a hint to run `cctrl peer doctor`.
- **`bridge send|reply --steer`: correct a running Codex app turn (protocol 4).** A steer injects text into the recipient's running turn (`turn/steer`) instead of queuing it; use it only to correct or stop work, never for status or acks. Scope is Codex app threads the shared app server has loaded; tmux and CLI Codex always queue. Both sides opt in: the sender passes `--steer` (MCP `steer: true`), the recipient runs `bridge enable --accept-steer` or `bridge policy --steer allow [--steer-from ACTOR]` (default off; `bridge list` shows it). Anything else queues with a reported `steer.outcome` (`declined`, `stale`, `rate_limited` at 1 per pair per 2 minutes, `not_loaded`, `no_direct_input`, `idle`, `busy_flag`, `turn_unknown`, `stale_turn`, `unknown`); `--steer` to Claude or with `--urgent` is refused. New ledger statuses `steered` and `lost` (accepted but never seen in the turn history; not requeued), `delivery` column and `endpoint_policy` table migrate in place. Protocol 4 with capability `steer` is optional: an older daemon refuses only `--steer`. Findings: P0 and P0b probe evidence and the measured `-32600` error texts in `docs/findings/`.
- **Codex to Claude bridge sends go native by default; the mailbox is only a fallback (reverses mdec-1118 / 60c4425, Matthew 2026-11-19).** `cctrl bridge send claude:ID` from a Codex session now goes straight into the Claude's chat like a native message (`routed: native`; the approval check may hold it, `held_for_approval`). The mailbox is used only when native is impossible before anything was sent: the Claude has no live bridge endpoint or its session is unavailable or ambiguous, its peer key or identity did not match, the text is over the input limit, or this session's own bridge cannot be reached. Then the result says `routed: mailbox` with `fallback.native_reason`, and the Claude sees it when its current turn ends. Accepted, queued, submitted, held, ambiguous and timed-out native sends are never resent through the mailbox (reconcile them with `bridge status ID --reconcile`). If neither path works, the failed native row comes back with `fallback.refused`. `--urgent` / MCP `urgent` are accepted and no-ops. The fallback row id is derived from the native id, so a retry writes one mailbox item. The by-session details below are the fallback's peer lookup.
- **(superseded by the entry above) Codex to Claude bridge sends go to the mailbox unless `--urgent` (mdec-1118).** `cctrl bridge send claude:ID` from a Codex session now writes a mailbox item for the Claude's backing peer instead of a native admission prompt (it is delivered like any mailbox message: pushed if the recipient is idle and doorbell-enabled, otherwise it waits for the next turn end; no admission prompt either way). The peer comes from the new `cctrl peer by-session claude:ID [--json]` (exactly one live peer, found from the live Claude process in a registered peer pane (the `~/.claude/sessions` pid and start time; the pane is matched by pane id and process ancestry, so a tmux session renamed after launch still resolves), never from session records or peers.json ids; a session that is not live is refused as `not-live`). A Claude that is not in a tmux pane (no live pane-bound process, e.g. an external identity) has no mailbox route; zero or several peers is refused and nothing is written. `--urgent` (MCP `native_send` `urgent: true`) kept the native path. Results say which path ran (`routed: mailbox` with `mailbox_id` and `mailbox_peer`, or `routed: native`); a routed ledger row has `kind: routed`, is idempotent per `--id` (a timed-out mailbox write stays `routing` and a retry is refused until you check `peer outbox`), and cannot be ACKed or replied through the bridge (`peer reply MAILBOX_ID` reaches the Codex sender). Claude to Codex, Codex to Codex and the Claude to Claude rejection are unchanged.
- **Resume by id keeps the recorded tmux name (D10b).** `start -r <id>` (and `--resume=<id>`, `-r=<id>`, `@key -r <id>`) reuses the conversation's recorded tmux name when it is free (exact-match probe), refuses with exit 65 and an attach hint when the conversation is already live in any session, and takes the next free `--N` of the recorded base when another session holds it. Declined (derived name, dim reason) for archived/app-owned records, another device tag or host, placeholder names, a different cwd, a repo orchestrator outside its `orch-<repo>` family; fleet managers unchanged. The launch receipt gains `name_source`. A bare `--resume` prints a hint. `CCTRL_RESUME_KEEP_NAME=0` is the off switch.
- **Predecessor retire on relaunch (D10a).** A launch that puts conversation X into tmux name N, with N's pane proven to run X, closes the other open records still claiming N that are provably not running (`lib/conflict_resolve.py plan-predecessors`; background by default, `CCTRL_PREDECESSOR_CLOSE=off|sync`). Records live in the newest pre-boot or newest snapshot are never closed, and `task resolve-conflicts` gets the same protect set. The session-file walk now covers every live pid whatever argv0 is, with a `procStart` pid-reuse guard. Fresh Claude launches only (T2 is off for resume launches, whose picker id is not final); a Claude CLI process (argv0 `claude`, `claude/versions/`, `ccd-cli/`, `claude-code/`; not the Claude.app bundle) without a session file blocks the close; one unparseable record is skipped and audited, not fatal; the run removes its lock and scratch dir. Each row is audited in `predecessor-retire.jsonl`; `cctrl task predecessor-undo` reopens retired task records.
- **`cctrl costs` prices current Codex models and reports fallback pricing.** `gpt-6.1-sol`, `gpt-6.1-terra`, `gpt-6-astra`, `gpt-6-luna`, `gpt-6-sol` and `gpt-5.6-sol/terra/luna` now use the official Standard-tier rates (OpenAI pricing page, 2026-11-16), including cached-input and long-context rates; models absent from that page (`codex-auto-review`, `gpt-daybreak-blue-latest`) are not guessed. A checked-in `share/litellm-openai-prices.json` (LiteLLM public list, MIT) sits between the official table and the gpt-5 fallback; `cctrl costs --refresh-prices` regenerates it atomically (only network use; runtime is offline; missing/corrupt file is ignored). Usage priced at the fallback is now counted (tokens, cost, models) in the text report and in the new `cctrl costs --json` (`fallback_pricing`).
- **Boot restore step 2 fix round 2 (mdec-1114).** (S1, D6) Under `--boot` (and `--rerun`), if any fleet manager row of a runtime is already live (older, newer, or with no `last_active`), none of that runtime's fleet manager rows launches; they are conflicts and the run exits 75 naming them (with none live, the newest still launches and the others are conflicts). (N-a) The 900 s non-boot cap starts after the `[y/N]` confirmation. (N-b) Only a run that holds the lock writes `last-run.json` or `runs/<id>.json` (a declined prompt, a bad flag and a late-lock collision no longer overwrite a boot run's record); an early record at exit 75 is `locked`, not `failed`. (N-c) `restore status` reports `current_run` (`run_id`, `started_at` from the lock) while a run is in progress. (N-d) The lock stores the boot id; a lock whose boot id differs from this boot's is stale, and only locks without one fall back to comparing with the boot time.
- **Boot restore step 2 fix round (mdec-1114).** (SF1, D6) The fleet-manager pick looks at every fleet-manager row of a runtime, already-live ones included: when the newest is live, older rows still to restore are conflicts and are never launched, also with `--rerun`. (SF2) A restore lock, or a boot state without a final outcome, from before the current boot began is stale whatever process now holds its pid; the steal is logged (`lock_stolen`). (SF3, D9) `--boot` enforces `CCTRL_RESTORE_BOOT_MAX_AGE` for every source: `--from latest` and `--from PATH` over the cap exit 69. (SF4) A restore outside `--boot` gets a default total timeout of 900 s (`CCTRL_RESTORE_TIMEOUT=0` for none), and an interactive run takes the lock only after the `[y/N]` answer, so a waiting human no longer freezes `latest.json` or blocks a boot run. (SF5) The boot id keying `boot-<id>.json` is `kern.bootsessionuuid` (Linux `/proc/sys/kernel/random/boot_id`; seam `CCTRL_FAKE_BOOT_UUID`), not the `kern.boottime` seconds that macOS moves when the clock is corrected; the boot-time fallback is named in `restore.log` (`boot_id_source`). (N1) A fleet manager whose launch fails twice no longer makes the run exit 1: the rest is restored and the run is partial (75) with the failure in `results`. (N2) Under `--boot` the generic conversation-picker rule (Enter on the preselected option) is needs-human; only the exact "Resume from summary" picker auto-answers. (N3) `--boot` refuses (exit 1) when the lock cannot be taken. (N4) The pre-launch health mark touches a record only when its `provider_task_id` is the row's resume id. (N5) `--rerun` without `--boot` is exit 64; a run that ends before writing a run document (a refusal, a `--background` child) leaves a record `restore status` shows. (N6) `CCTRL_HC_AUTO_RESUME_SUMMARY` is a plain variable in the launch subshell, no longer exported into a tmux server started from it.
- **Boot restore, step 2: `session restore --boot` (mdec-1114).** `--boot` is the one-invocation approval a boot LaunchAgent passes: it implies `--yes` and `--from pre-boot` (never `--stale-ok`/`--force-host`; a snapshot older than `CCTRL_RESTORE_BOOT_MAX_AGE` or none gives exit 69, nothing launched), restores only rows that were live before the boot (other rows are informational and never count toward the exit code), launches the fleet manager first with `--health-check-timeout` `CCTRL_RESTORE_FM_BOOT_TIMEOUT` (180 s; booted = launch returned, the receipt names the session and that session's `health_status` written by this launch is `ready`; retried once, then the waves run anyway and the exit is 75), then orchestrators, then workers, skips a second fleet manager row of one runtime (conflict) and a recorded name another live session holds (no `--N` at boot), and auto-selects option 1 of the large-transcript "Resume from summary" picker in the health check (`CCTRL_HC_AUTO_RESUME_SUMMARY`, set for boot launches only). Rows launch in waves (`CCTRL_RESTORE_WAVE_SIZE` 2, pause `CCTRL_RESTORE_WAVE_PAUSE` 30 s) while live cctrl sessions stay under `CCTRL_RESTORE_MAX_ACTIVE` (now 20, was 8; re-read from a fresh catalogue before every wave); a row past the ceiling stays queued and is deferred only when the run times out (`CCTRL_RESTORE_TIMEOUT`, 2700 s with `--boot`, none otherwise), which exits 75, as does any cap or `--limit` deferral still pending at the end (it used to exit 0). Every wave waits for the gates instead of stopping the run: load1 <= 40, compressed memory <= 15 % of RAM or not growing, swap-ins <= 50 pages/s, and the memory_pressure floor (all env-overridable; new `_res_compressed_pct`, `_res_swapins`, seams `CCTRL_FAKE_LOAD1`, `CCTRL_FAKE_COMPRESSED_PCT`, `CCTRL_FAKE_SWAPINS`, each with a `_FILE` form). A failed launch is retried once; the live count is read fail-closed. Every row is re-planned from fresh evidence right before its launch (process table, live-elsewhere, Codex ownership), for Claude rows as well. Every launch runs in a subshell with `TMUX`, `TMUX_PANE`, `CCTRL_TMUX_CONTEXT` and `CCTRL_SESSION_*` removed; `--boot` inside a session needs `--background` (a detached re-run that returns the run id); a dead primary tmux server is exit 69 before anything else. One restore at a time (`<data>/restore/.restore.lock`, exit 75 `outcome: locked`, stale after the timeout plus 10 minutes or a dead pid); per-boot state (`boot-<boot id>.json`: pinned source, per-row results; a second run in one boot never resurrects a row, a finished boot exits 0, `--rerun` ignores stored rows), `restore.log` (JSONL, 5 MB rotation), `runs/<id>.json`, `last-run.json`, all mode 600. New read-only `session restore status [--json]`. `session snapshot` never replaces `latest.json` while a restore runs or this boot's restore has not finished (history only). `--json` gains `run_id`, `boot_id`, `gates`, `fm`, `outcome: locked|background`. The fleet-manager skill's post-power-cycle paragraph now says: read `status` first, the LaunchAgent's `--boot` carries the approval, re-run only `--boot --background` when the boot run is missing, never a bare `--yes`. The waves paragraph in the README no longer promises an interactive per-wave prompt (there never was one).

### Fixed
- **Boot restore step 2 carried review items (mdec-1114).** (NEW-S1) The unidentified-bare-`--resume` rule now demotes only rows that would otherwise be restored (not every row in the cwd) and the reason and `blocked_by_pid` name the pid; under `--boot` old dead rows stay informational. (NEW-S3) Live conversations are found by walking `<claude config dir>/sessions/<pid>.json` for every alive pid whose `procStart` equals `LC_ALL=C TZ=UTC ps -o lstart=` (the process table is now read in that locale and zone), whatever argv0 is; stale or reused-pid files are ignored. (NEW-S2) Bare detection: `-c`/`--continue` never takes a value, `--resume <value>` is bare unless the value is a UUID or a conversation id the snapshot or catalogue knows, `node .../cli.js --resume` counts. (NEW-N2) The cwd comparison uses real paths. (NEW-N1) `_scratch_rm` compares canonical paths and refuses `..`.

### Fixed
- **Boot restore step 1 review fixes (mdec-1114).** (B1) `--from pre-boot` read the microseconds of `kern.boottime` (`{ sec = N, usec = M } ...`) instead of the seconds, so every snapshot looked captured after boot and the command always exited 69; the parse now anchors on the opening brace (`_restore_parse_kern_boottime`, `_restore_parse_proc_btime` for Linux), with unit tests on the real format. `CCTRL_FAKE_BOOTTIME` (and `CCTRL_FAKE_BOOTTIME_SYSCTL`, `CCTRL_FAKE_PROC_STAT_FILE`) are test seams, honoured in production code but set by nothing. (S1) A conversation resumed with a bare `--resume` (no id in argv) is now found through `<claude config dir>/sessions/<pid>.json`; a live bare `--resume` or `--continue` claude that cannot be identified makes every candidate row in its cwd `ambiguous` (75) instead of `restore`, so a second claude is never started on a possibly running conversation. The process source records that claude's cwd. (S3) The capture tie-break refuses when an eligible claim without activity evidence has a newer record than the winner. (S4) Every `--json` refusal (host id, boot time, no pre-boot snapshot, schema, stale, host mismatch, bad flag, planner failure) prints the one document shape with `ok:false`, `outcome:"refused"`, `exit_code`, `error`, `reason`. (S2 part 1) `--only` now limits which rows count toward the exit code; an unmatched row's `attention` moves to `attention_filtered`. (N5) "Nothing to restore" is decided before the no-terminal 78 check. (N6) Every scratch cleanup in snapshot and restore goes through `_scratch_rm` (non-empty, non-symlink, under `$TMPDIR`). Docs: exit 0 includes a cap/`--limit` deferral until step 2, and the live-FM sentence no longer overstates.

### Changed
- **`session restore` judges each row on its own (boot restore, step 1; mdec-1114).** One conflicted, absent or ambiguous row no longer blocks the whole run. The planner (`lib/snapshot_restore.py plan`) gives every row its own disposition and marks a row a human should look at with `attention` (`conflict` or `ambiguous`); only the process table or a mandatory registry/tmux source being unavailable is run-level (`global_errors`, exit 69). `plan --strict` keeps the old 75/69 exit codes for outside callers. New first checks: a row is already live when a `claude`/`codex`/`cctrl` process carries its id (or a shadowed sibling's id) as a whole argv token after `--resume`/`-r`/`--session-id` (or `codex resume <id>`), or when the current catalogue shows the id live under another tmux name, so a live fleet manager with a conflicted record is reported already live. The exit code is chosen after every row was attempted: `0` complete, `1` a launch failed, `75` partial (at least one row skipped for a conflict or ambiguity; `--json` `outcome: partial`), `69`/`64`/`78` unchanged and nothing launched. `--json` prints one document at the end with `outcome`, `exit_code`, `source_snapshot`, per-row `results` (`result`, `reason`, `phase`, `attempts`, timestamps, `evidence`) and `result_counts`; the old `plan`, `counts` and `rows` keys stay. When every row is already live restore prints "Nothing to restore" and exits 0 without the memory gate. Restore only reads the host id (`data/host-id` missing: exit 69; it never mints one). An absent live identity and ambiguous Codex evidence are now per-row skips (75), not a run-wide 69. New `--from pre-boot` (newest complete snapshot with live sessions captured before this boot; `CCTRL_RESTORE_BOOT_MAX_AGE`, seam `CCTRL_FAKE_BOOTTIME`). `session snapshot` passes `--claude-projects-dir`, and `capture` breaks a tie between several open records on a dead tmux name by transcript activity (`--tie-margin`, default 120 s; refuses on a close race, different cwds or no transcript) and records `tie_break` evidence. Not in this step: `--boot`, waves, gates, the lock and the status command.
- **Mailbox hardening, lock-compatible (plan 116 A1).** The mailbox stays plain JSONL at the same path and the lock stays shlock's protocol (`messages.jsonl.lock` holds the owner pid, published with `link(2)`), so a previous release excludes the new writers. New: a tolerant read (a bad line, whether unparseable, NUL, invalid UTF-8 or not an object, goes to `messages.quarantine.jsonl` with its reason and line number instead of making the whole mailbox unreadable; `--strict` or `CCTRL_MAILBOX_STRICT=1` keeps exit 65); a safe rewrite (same-directory temp file, fsync, rename, fsync the directory, in `lib/mailbox.py`) with `messages.jsonl.bak` plus one 0600 dated copy per day kept 7 days; `cctrl peer repair [--dry-run]`; `v: 1` on new messages; a portable link-protocol lock in bash and `lib/locks.py` replacing the mkdir fallback (`CCTRL_MAILBOX_LOCK_KIND=dir` is now an alias), with a steal guard, a pid-reuse check, a release that checks the pid, and no age-based steal (a live holder is never taken; a hold over 120 s is a `peer doctor` warning); the same lock around `peers.json` and `shortcuts.json` rewrites; and the `<state root>/.migrating` sentinel (writers wait and exit 75, hooks skip their write, `peer doctor` shows the sentinel and the quarantine count). `cctrl peer repair` rebuilds from the current file and the quarantine only; `--from-backup` also reads `messages.jsonl.bak`, and never restores an id that `peer gc` archived. Every writer of the data and costs dirs (`_log_event`, session metadata, the doorbell and watch files, snapshots, `hosts.json`, `shortcuts.json`, and the statusline and session-log hooks) waits on the sentinel instead of `mkdir -p`; hooks wait at most 5 s and skip their write. Rollback caveat: an old release must not run with `CCTRL_MAILBOX_LOCK_KIND=dir`, or on a host without `shlock`, alongside a new one (the old directory lock would remove a live link-protocol lock). `test_peer_mailbox_concurrency_and_stale_lock` runs again. Also: `peer overview` no longer fails with "Argument list too long" on a big mailbox, `_host_is_local` is `set -e` safe, and the restore predecessor lookup no longer pipes into `head -n 1` under pipefail.
- **CI full suite reports every failure (plan 121 E0 follow-up).** The `full` job in `.github/workflows/ci.yml` sets `CCTRL_TEST_KEEP_GOING=1`, so one run lists all failing tests instead of aborting at the first; the suite still exits non-zero when any test failed. Smoke is unchanged (fail-fast). The `full` job timeout stays at 90 minutes (hosted legs take about 30-34 minutes).
- **Repo display names come from config, not source (plan 122 D6a).** `_session_pretty_repo_label` no longer carries a hard-coded map of repo names. An optional `repo_labels` object in any config layer (`{"my-repo": "My Repo"}`, later layers win) sets display names; an unmapped slug is title-cased from its basename. `tests/check-public-hygiene.py` gains a deny-pattern list (`tests/public-hygiene-deny.txt` plus an untracked `tests/public-hygiene-deny.local.txt`, or `--deny FILE`) as a standalone CI entry point. A stale operations note left `TODOS.md`, and README examples use neutral repo names.

### Security
- **tmux kill guard knows the fleet's servers (audit 2026-11 H3, mdec-1111).** `hooks/tmux_kill_guard.py` used to treat any `-L <name>` other than `default` and any `-S` path other than `/tmp/tmux-<uid>/default` as "a private server", so `tmux -L fleet kill-server` and `tmux -S /private/tmp/tmux-<uid>/fleet kill-server` passed and would have killed the whole primary server. The PreToolUse hook now resolves cctrl's servers the way `_tmux_srv_init` does (`CCTRL_TMUX_SERVER`, else `tmuxServer` from `config.local.json` > user config > `data/config.json`; `CCTRL_TMUX_EXTRA_SERVERS` / `tmuxExtraServers`; plus the exported `_CCTRL_TMUX_PRIMARY` / `_CCTRL_TMUX_EXTRA` and the `$TMUX` socket) and blocks a kill-server that names any of them by `-L` name or by `-S` path, normalised (`/tmp` vs `/private/tmp` and the directory's physical path, `//`, `./`, `..`, `~`, `$HOME`, `${VAR:-default}`); `-S /tmp//tmux-<uid>/default` is blocked too. `default` and `fleet` are built in. A config file that exists but cannot be read or parsed fails safe: any `-L` name, and any `-S` path inside a `tmux-<uid>` directory, is then blocked; private `-S "$D/sock"` sockets stay allowed. The regex fallback (parse error, too deep) knows the servers too.
- **`$'...'` pre-check gap closed (audit 2026-11 H3).** The cheap pre-check in `hooks/pre-tool-use.py` stripped quotes but not the `$` of ANSI-C quoting, so `tmux kill-$'server'` never reached the parser. Any `$'` or `$"` now goes to the parser, and the parser's own kill check decodes ANSI-C escapes (`\x73`, `\163`, `\u0073`).
- **Unknown attestation mode fails closed (audit 2026-11 H2, mdec-1111).** A `data/doorbell.json` `attestation` value other than `off`, `warn`, `enforce` or `null`/absent (a typo such as `"enforced"`, `"WARN"`, a number, a list, an object, `""`) used to read `warn`, so a typo silently turned gating off. It now reads `enforce` (push gate, Stop bell, inline, `say_peer`, send refusal) and `peer doctor` shows `mode INVALID ... (reads enforce: fail closed)`. A list such as `["warn"]` no longer passes the validity check (jq `index` matched it as a sub-list). Absent or `null` is unchanged (`warn`, the live default); `off` and `warn` are unchanged. No config was changed: the live mode stays `warn`.
- **Kill guard nit round (mdec-1111).** Names and socket paths now compare casefolded (APFS is case-insensitive, so `-L FLEET`, `-L Default` and `-S /tmp/tmux-<uid>/FLEET` reached the protected servers). A `-L` value holding a `/` is read as a path under the socket dir (`-L ./fleet`, `-L ../tmux-<uid>/fleet`). `$'...'` decodes `\U` too. A relative `-S` (the guard cannot know the cwd) blocks when its last part names a protected server or socket (`cd /tmp/tmux-<uid> && tmux -S fleet kill-server`); private relative sockets such as `-S ./x/sock` stay allowed. On the attestation side, `peer doorbell status` now marks a mistyped mode `INVALID` (JSON `attestation_valid`) as doctor does, and the mode check no longer uses jq `IN` (jq 1.6+), so it runs on jq 1.5.
- **Public-repo hygiene check.** Private infrastructure detail (a private address, a machine host name, absolute home paths) was scrubbed from tracked docs, test fixtures and test strings and replaced with placeholders (`~/`, `$HOME`, `/Users/<user>`, `<private-ip>`, `<studio-host>`, RFC 5737 addresses, fake fixture users). New `tests/check-public-hygiene.py` blocks private IPv4 (RFC 1918, 100.64/10, loopback other than 127.0.0.1, link-local), Tailscale IPv6, `*.ts.net` names and home paths naming a user (`/Users/<name>`, `/home/<name>`, `-Users-<name>`), printing matches masked. The test suite runs it over tracked files and `.githooks/pre-commit` runs it over the staged diff; justified exceptions live in `tests/public-hygiene-allowlist.txt`. The AGENTS.md peer-contract test now rejects any `home.<name>.` domain or `*.ts.net` name instead of one literal.

### Removed
- **Notify sounds removed from cctrl.** `hooks/notify.sh` no longer calls `afplay` or `say` (done / needs-input / needs-permission), and the `notifySounds` config key and `CCTRL_NOTIFY_SOUNDS` env var are gone, so no install can bring the sounds back. The script is now a silent stdin-draining entry point so existing hook registrations keep working. `cctrl hooks sounds [on|off|status]` stays as a no-op that says the sounds were removed; `cctrl hooks doctor` no longer prints a sounds line.

### Added
- **CI on GitHub-hosted macOS runners (plan 121 E0).** `.github/workflows/ci.yml`: lint (`py_compile` on Python 3.9 and 3.13, ruff for syntax errors and undefined names, `bash -n` on bash 3.2 and 5, shellcheck against the recorded baseline (extended analysis off to fit the runner's memory) in `tests/shellcheck-baseline.txt` via `tests/ci-shellcheck.sh`), the Python unittests, the public-hygiene check, gitleaks, a smoke subset on pushes to main and pull requests (`tests/smoke-tests.txt`, run on `/bin/bash` 3.2 and Homebrew bash 5) and the full suite on both bashes for pull requests and nightly. Hosted runners only, every action pinned by full commit SHA, read-only token, no secrets, `pull_request` only, concurrency cancel-in-progress, job timeouts. No Linux leg (macOS only).
- **Second tmux server (mdec-1110).** `CCTRL_TMUX_SERVER=fleet` or the config key `tmuxServer: "fleet"` (env > `data/config.local.json` > user config > `data/config.json`; a value with `/` is `tmux -S PATH`, else `tmux -L NAME`; `""` = off) names the primary server: `cctrl start`, shortcuts, spawns and a restore of a session that is not live anywhere create sessions there, while existing sessions stay on the old default server. Reads (`session ls`, peer ls/send/whois/doorbell, close, kill, stop-exact, snapshot, restore, doctor, name-collision checks, the plan 111 attest pane lookups, `helper-census`, release prune) see the primary, the `$TMUX` server, the default server and `tmuxExtraServers` / `CCTRL_TMUX_EXTRA_SERVERS`; each targeted action goes to the server that holds its session (a router behind a `tmux()` shell function plus `lib/tmux_servers.py`). New `cctrl session servers [--json]`; the same line ends `session ls` and heads `session doctor`. `session ls --json` and snapshot task rows carry `tmux_server` (absent = default server; older snapshots restore unchanged). Unset = no router at all: plain `tmux`, byte for byte, so rollback is unsetting it. It never stops or restarts a tmux server, and never starts the primary: a dead primary is refused on every launch path (exit 69, one line naming the server and how to start it from Terminal; `tmuxPrimaryStartHint` sets a site-specific hint over the generic default; `-N` on tmux 3.2+). Placeholder sessions (`tmuxPlaceholderSessions`, default `fleet-anchor`) are hidden from ls/peer ls/task ls/doctor/the attach picker/counts/snapshot/prune, never restored into, and close/kill refuse them without `--force`. A name on more than one server is refused by close/kill/prune/doctor realign, and text sends (peer delivery, `session say`, `/rc` repair) send nothing to it; self-close stays on the `$TMUX` server.
- **Cross-host attest claims (plan 111 phase 6, code only; the live mode stays warn).** A cross-host `peer send --deliver`, `reply` or MCP `send_message` now attests the caller on the origin (the same process-tree walk; read-only, refuses nothing) and passes it as `CCTRL_ORIGIN_ATTEST=<base64 JSON>` in the SSH remote command next to `CCTRL_HOST_PREFIX` (an env assignment, so an older receiver ignores it; a new flag would fail rc 64 during version skew). The origin always sends its real host label as `--sender-host` (CCTRL_HOST_PREFIX, else the `hosts.json` alias whose hostname is this machine, else the device tag or short hostname; never `local` unless nothing names the host). The receiver reads the variable once at startup and unsets it, so nothing it starts inherits it; on level remote only (no pane, a non-local `--sender-host`, a name that is not a local tmux-bound peer) it records `attest.origin_claims` (known keys only) or `origin_claims_error`, and `attest.ssh_client`, all sealed with its own key; recv/show text adds "(remote from H, claims not verified here: ...)". The variable never raises a level: a pane caller keeps its walk level, a local tmux-bound name stays none (refused in enforce). Old origin -> new receiver: remote with no claims; new origin -> old receiver: works as today. off/warn delivery is unchanged. `peer doctor` gains `sender_replay_archive` (the archive is absent, readable with its size, or UNREADABLE: every enforce push and Stop ring stops) and `sender_seal` now flags HOST ID MISSING / HOST ID UNREADABLE / OTHER HOST ID (a replaced data/host-id: old seals read other-host-seal for good).
- **Enforce-mode send refusal and archive replay check (plan 111 phase 5, code only; the live mode stays warn).** With `attestation: enforce`, `peer send --as <name>` for a local tmux-bound peer (a session, no Codex app thread, this host) at attest level none (no pane of that session in the caller's process tree: a script, a launchd job, `env -u TMUX`) is refused rc 66 `sender-unresolved` and logged to `attestation.log` (path `send`); `CCTRL_ORIGIN_ATTEST` is never read, so it cannot turn the refusal into a queued send. Not refused: `--impersonate`, `user`, mailbox-only and `--allow-unknown` names, and SSH arrivals naming the other host's peers (level remote). In enforce, a queued line whose id is already in `messages-archive.jsonl` (archived by `peer gc`) is a replay and never eligible (`duplicate-id`); an unreadable archive fails closed. off and warn: no new refusal, no new output, no archive read.
- **Configurable push allowlist (plan 111 phase 4, warn by default).** `data/doorbell.json` gains `push_senders: {roles: [...], peers: [...]}`, which replaces the phase 3 built-in default (roles orchestrator and fleet-manager) when set, and `recipients.<name>.push_senders`, a per-recipient override for mail addressed to `<name>`. A role matches the sender's sealed role (`fleet-manager` also matches an orchestrator of kind fleet); a peer name matches the sealed sender name or its attested session. Absent or null = not set; any other shape (not an object, a key other than roles/peers, a list item that is not a one-word string, a non-object `recipients` or entry) is malformed and matches nothing (fail closed, acted on only in enforce). Level-session workers still ring the Stop bell whatever the allowlist says. The push gate, `deliver --inline`, the Stop bell (enforce fast path = the union of every allowlist in the file plus workers; the slow path decides per recipient), MCP `say_peer` (the live caller, by role or session name) and `peer doctor` (`sender_eligibility` names the allowlist in effect, MALFORMED included) all use it. New `cctrl peer doorbell allow-sender | deny-sender (--role R | --peer NAME)... [--for RECIPIENT] [--dry-run] [--json]` and `reset-senders [--for RECIPIENT]` edit it with the atomic 0600 writer, starting from the list in effect; a malformed key is refused (65) until reset. `peer doorbell status` shows the attestation mode and the allowlists (`push_senders` in `--json`); `doorbell enable` keeps both keys; `doorbell move` carries a `recipients.OLD` override to NEW. **warn still changes no delivery**: with any allowlist (configured, overridden or malformed) deliver, dry-run, inline and tmux traffic are byte-identical; the decisions are logged and shown only. `lib/peer_seal.py verify` takes `--allow <json>` (the resolved allowlist; argv carries config only, never a secret).
- **Peer push eligibility (plan 111 phase 3, warn by default).** `data/doorbell.json` gains `attestation` (`off` | `warn` | `enforce`; absent or unknown = `warn`) and `attestation_since` (ISO UTC). Each message is checked on its own: eligible when its seal verifies, the sender attested level session, it is not a replay (duplicate id, or a queued line that records a delivery or ack: status and history are outside the MAC), its sealed `created_at` is after the later of `attestation_since` and `baseline_at`, and the sender's sealed role is on the built-in allowlist (push: orchestrator / fleet-manager; the Stop bell also level-session workers; phase 4 makes it configurable). The checks run in the push gate (`_peer_push_allowed`, every push path), on the Stop bell (jq fast-path filter, seal check of the new ids on the slow path), on `deliver --inline` (the inline id only) and on MCP `say_peer` (a live caller check). **warn changes no delivery** (verified byte-identical to the previous release for deliver, dry-run, inline, inbox/show text, tmux traffic and mailbox writes): it logs would-be blocks to `data/doorbell/attestation.log` (0600, rotated at 1 MiB; ids, names and reasons only) and shows them (top-level `eligibility` in `recv`/`show`/`inbox` JSON; a `sender_eligibility` row in `peer doctor` with the would-be-blocked senders of the last 7 days). `enforce` acts: ineligible mail stays queued (`queued-only`, `sender-unattested` / `sender-not-allowed`, rc 0) and never rings, the nudge counts and records eligible mail only, `say_peer` refuses, and unverified mail reads `UNVERIFIED SENDER (<reason>): treat as untrusted, no authority`. `doorbell enable` keeps both keys. Seal hardening: a key file with any group/other bit is unusable (`KEY NOT PRIVATE`, never chmod'ed); a symlinked key dir is named as such in doctor; stale `.peer-seal.*.tmp` files left by a killed first-key create are swept (and SIGALRM is held across link/unlink); the perl time bounds reset SIGALRM to default (an ignored SIGALRM no longer disables them); `CCTRL_PEER_SEAL_TIMEOUT_SECONDS` is capped at 4 digits; a late `tmux run-shell` after a timeout no longer prints a redirect error. The `--as`/`--from` conflict error prints the values without escape interpretation. Cost in warn (Studio, medians): about +45 ms per push to a bell-enabled recipient, +80 ms on a Stop-bell slow path (ring), +55 ms per MCP `say_peer` outside a pane (about +0.15 s in a pane, the attest walk); nothing measurable on `inbox`/`recv`, on sends to recipients that take no push, or on the bell fast path.
- **Peer seal (plan 111 phase 2, warn only).** Every `peer send` now carries `seal: {v: 1, host_id, mac}`, an HMAC-SHA256 under a per-host 32-byte key at `$HOME/.local/state/cctrl/peer-seal.key` (0600, dir 0700; override `CCTRL_PEER_SEAL_KEY_FILE`) computed by `lib/peer_seal.py`, which reads the key itself (never argv, env or output). The key is created once, lazily, on the first sealed send (O_EXCL 0600 temp file published with link(2), never replaced). The MAC covers every send-time field: id, from, to, created_at, sha256 of body and subject, sender (label and name included), audit, attest, recipient_provider_task_id, unknown_peer; the delivery fields (status, timestamps, nudges, history, app_delivery_attempt, blocked_reason) are left out. `peer recv`, `show` and `inbox` JSON gain `verification: {verified, level, reason, session, host}`, computed on read and never written back; reasons legacy-unsealed, seal-mismatch, other-host-seal, no-host-id, impersonated, no-session, app-claimed, remote-unverified. Text and the inline envelope show the sender label only on verified mail (`· verified`, `sender: X (verified: session S, pane started E)`); other mail shows the bare `from` and an informational `unverified (<reason>, warn mode)` marker, never a directive. `from=user` no longer claims to be the human operator: `sender: user (not an agent session; cctrl cannot confirm it is the operator)`, reply hint kept. A seal failure never blocks a send (it queues unsealed). Warn only: no refusal, push, Stop ring, inline or `say_peer` change. About +25 ms per send and +30 ms per recv/show/inbox. `peer doctor` gains an informational `sender_seal` row (key exists and mode, never the key; how mailbox lines verify; KEY MISSING when sealed mail exists without a key). The attest start-time check through `tmux run-shell` is now bounded (`CCTRL_TMUX_TIMEOUT_SECONDS`, default 5 s), so a wedged tmux server cannot hang a send.
- **Peer sender attest stamp (plan 111 phase 1, warn only).** Every `peer send` (and so `reply`, `--deliver`, MCP `send_message` and the remote side of a cross-host send) now stamps `attest` v1 on the message: `level` session | impersonated | app-claimed | remote | none, `method` claude-file | pane-walk | codex-env | ssh, the pane facts (`session`, `pane_id`, `pane_pid`, `pane_started`), `host_id`, `role` and `orch_kind` from the sender's session record, a `detail` token saying why a level is not session, and `walk_077` (agree / disagree / skipped vs the plan 077 check). Identity comes from one `ps -axo pid=,ppid=` walk (at most 12 levels) to the sender's pane, never from `$TMUX`, bound to the session record's launch anchor: `pane_id` and `pane_pid` exact, and the pane start time read through `_session_tmux_host_process_started` (the tmux server's own `ps`), so a caller's locale (de_DE, en_GB) never matters. `env -u TMUX` inside a pane is still session; outside every pane is none; a reused pid (start time off) is none; `--impersonate` is impersonated; `CODEX_THREAD_ID` and `--sender-host` can only give app-claimed / remote, never session; `from=user` is always none. Warn only: no new refusal and no delivery, push, Stop ring, inline or `say_peer` change; the plan 077/091 refusals are unchanged; a failed attest stamps none and the send still queues. Adds about 0.1-0.2 s per send. `peer doctor` gains an informational `sender_attest` row (level distribution, why mail is not session, walk/077 disagreements, live tmux records with no `pane_started` anchor) and `peer doctor --help`, which states the same-uid limit. The attest pane listing also parses tmux's `_` separators (tmux 3.8 prints tabs as `_` under a non-UTF-8 locale).
- Plan 110 G6: an idle Claude pane whose session file reports status `shell` (main loop idle, background Bash tasks running) is now push-ready, so `--deliver` pushes reach idle orchestrators instead of deferring. Copy-mode, dialog, draft and transcript checks still run; any other or unknown status still defers. `cctrl session state` is unchanged.
- **`cctrl peer whois` (plan 114).** `cctrl peer whois <uds:/path.sock|/path.sock|pid:N> [--name NAME] [--mode MODE] [--no-tmux] [--json]` checks a native `SendMessage` sender address against cctrl's records: the socket by `lstat` only (never opened), the one Claude session file naming it, the process (`procStart` vs `ps` in UTC, argv permission mode), the pane binding (one read-only `tmux list-panes`, skipped by `--no-tmux`) and the peer registry, session record and doorbell. Verdicts `consistent` (exit 0), `inconsistent` / `dead` / `unknown` / `not-local` (exit 3), usage 64; `authenticated` is always `false`. Read-only by construction (a lint test). The resolver `_peer_record_for_pid` is shared for plan 111. No MCP tool.
- **Native-send log (plan 114).** New hook `cctrl hooks run native-send-log` (`hooks/native-send-log.py`): `cctrl hooks install` adds it as separate `PreToolUse` and `PostToolUse` entries with matcher `SendMessage`, and `hooks doctor` checks both. Each built-in `SendMessage` call (subagent and teammate sends too, tagged `to_kind`) appends a pre and a post line to `data/native-sends.<host-id>.jsonl` (0600, one file per host): sender, recipient, kind, cctrl msg ids, body size, an HMAC-SHA256 under a per-host 0600 key, and an outcome. Never the body, first line, `summary` or raw response. Fail-open and silent always (1 s budget); rotates once at `CCTRL_NATIVE_LOG_MAX_BYTES` (10 MB). `cctrl peer native-log [--since ISO] [--to NAME] [--limit N] [--json]` reads it. Takes effect only after `cctrl hooks install` on a host.
- Peer doorbell (plan 108): `cctrl hooks run stop` (the already-registered global Stop hook) now first checks for NEW queued mail for the session's own peer and exits 2 with a one-line drain instruction (`peer recv --all` / `peer ack --all`), so a WORKING agent reads mail a deferred nudge never delivered (mail sent while the agent waits on a question/modal or holds an unsent draft stays queued, with no bell, until its next Stop). **Off until** `cctrl peer doorbell enable --peer NAME | --role R` writes `data/doorbell.json` (`baseline_at` set once; older mail never rings); `peer doorbell disable` / `rm data/doorbell.json` roll back at the next Stop; `peer doorbell status [--backlog]` is read-only. Identity is the hook's own `$TMUX_PANE` session, only when the hook's nearest Claude ancestor is that pane's Claude (a nested `claude -p` never rings its parent's mail); each message rings once; `stop_hook_active` never re-rings; recycled names never ring; all errors are silent no-ops. notify.sh and session-log.py still run (stderr no longer reaches the model; notify skips "done" while the turn continues). While enabled, `peer send` to a live orchestrator / fleet manager defaults to `--deliver` (new `--no-deliver`), and `peer watch` ignores mail older than `baseline_at` (new `--since`). `hooks/peer-doorbell.sh` is a thin wrapper around `cctrl peer doorbell --hook`. `peer doctor` checks registration structurally (`CCTRL_CLAUDE_SETTINGS` overrides the path) and reports `doorbell_enabled`. MCP `recv_message` takes `all`/`limit`; `ack_message` takes `ids`/`all`. `tests/bench-doorbell.sh` measures the per-Stop cost.
- Plan 108 verify fixes: the nested-Claude guard stops at the first `claude` process above the hook by process name (no sessions file needed) and checks the Stop `session_id` against the pane Claude's; the `--deliver` default covers only recipients the bell is enabled for and only an idle Claude pane, and a default delivery that fails exits 0 with a warning (the message is queued); a `stop_hook_active` Stop rings for mail that arrived during the forced turn (at most 3 in a row); `CCTRL_PEER` bound to another session no longer rings; re-enable after disable resets `baseline_at` (`--keep-baseline` keeps it); debug reasons go to `data/doorbell/debug.log` (`touch data/doorbell/debug`); `peer ack` takes ids after `--` and refuses flag-like ids, and MCP `ack_message` refuses an `id` starting with `-`.
- Plan 106 P3 follow-ups: the Codex `config.toml` scan no longer treats a triple quote inside a comment or a single-line string as a multi-line string (it used to skip every server after it, leaving them enabled under `--mcp none|minimal`); a file that ends inside an unterminated multi-line string now adds a WARNING to the launch line (launch continues with the names found). Claude `--mcp minimal` skips a kept server whose definition is not a JSON object and reports it with the not-found warning.
- App-owned Codex peers can bind to an exact task id with `peer register --thread-id`. Mailbox delivery uses the existing desktop App Server, preserves the peer address on terminal-to-app release, verifies the app caller's thread identity, and participates in watcher retries. Uncertain submissions retain durable receipts instead of being blindly resent.
- Hook guard (plan 107 part 1): `cctrl hooks run pre-tool-use` now **blocks** (exit 2) a Bash command that would run `tmux kill-server` without `-S <path>` / `-L <name>` on that same tmux invocation, in Claude Code and Codex sessions that have the cctrl hooks installed. Covers environment prefixes, absolute paths, `command`/`exec`/`sudo`, `\;` chains, `sh -c`, `eval`, `ssh`, pipes and here-documents into a shell, and command substitution; `-L default` and a `-S` built from `$TMUX` are blocked too. Text only (grep, echo, a commit message, a quoted here-document) passes. Errors fail open; no override. New files `hooks/pre-tool-use.py` (entry point; the git-commit warning still runs after it, unchanged) and `hooks/tmux_kill_guard.py`. Takes effect with the next install.
- Plan 106 P3 part B: a lean `mcp_mode` (`none`/`minimal`) now survives `session snapshot` / `restore` and the doctor realign (name only; a record without it replays as before). `--mcp` is refused with exit 64 for remote (`--host`) launches.
- `--mcp minimal` (plan 106 P3 part A): `none` plus the operator keep list `mcp.minimal.<agent>` in the cctrl config (empty by default, so `minimal` == `none`). Claude: kept servers' definitions are copied file-to-file (jq) from `$CLAUDE_CONFIG_DIR/.claude.json` / `$HOME/.claude.json`, `$PWD/.mcp.json` and the project entry into the per-session mode-600 file, never into argv; a missing kept name is a warning on the launch line, an unreadable config exits 70. Codex: kept names get no `enabled=false`. Profile key `agents.<agent>.mcp` and shortcut field `mcp` (`cctrl @add NAME DIR --mcp ...`); precedence flag > shortcut > profile > `CCTRL_MCP_MODE` > inherit; a bad value exits 64 naming the profile/key or shortcut. The Codex name scan now also sees inline-table and dotted-key declarations (`mcp_servers.foo = { ... }`, `foo = { ... }` under `[mcp_servers]`); quoted names and a whole inline `mcp_servers = { ... }` count as not controllable. `cctrl restart` rewrites the Claude file for `minimal` too. Default, `inherit` and `none` launches are unchanged.
- Lean MCP mode (plan 106 P2, opt-in): `--mcp none` / `CCTRL_MCP_MODE=none` on `cctrl start`, `cctrl @key` and `launch-to-app` starts a terminal-owned worker with only cctrl's own MCP server. Claude gets `--strict-mcp-config --mcp-config <per-session mode-600 file>`; Codex gets `-c mcp_servers.<name>.enabled=false` for each server named in `config.toml` (names only). Default `inherit` is byte-identical to before; `mcp_mode` is recorded and shown in `session ls --json`; `--app-owned` rejects `--mcp` (64). `_profile_settings_gc` now keeps a live session's `.mcp.json` file.

### Changed
- **Device tag from configuration, not a host name.** The device segment of session names (`TMUX--<tag>--<target>`) no longer matches one personal machine's host name. Precedence: `CCTRL_HOST_PREFIX` (the `--host` alias) > `CCTRL_DEVICE_TAG` > the `hosts.json` alias whose hostname is this machine (loopback entries never count) > the generic hostname patterns (`ms`, `ms-*`, `macbook-pro`, `mbp`, `mbp-*`) > no tag. A machine whose tag came only from the removed host name now needs `CCTRL_DEVICE_TAG` (or a `hosts.json` alias for itself) to keep it. `CCTRL_DEVICE_TAG` is now validated (letters, digits and single dashes, at most 32 characters); an invalid value is ignored with a warning instead of being slugified.
- **Paste-safe runbook hints.** `install/data-config-runbook.sh` no longer prints hinted commands with a trailing `# ...` comment, which an interactive zsh without `interactivecomments` passes to the command; the explanation is on its own line.
- **One path resolver, private modes, shipped config moved out of `data/` (plan 116 phase A0; the store does not move yet).** `lib/paths.sh` (sourced, bash 3.2, no subprocess) and its Python twin `lib/paths.py` resolve every data, costs, audit, snapshot, session-record and config path; cctrl embeds `lib/paths.sh` verbatim (a test fails if the copy drifts), and `hooks/statusline.sh`, `hooks/session-log.py`, `plugins/cctrl-ports` and `completions/_cctrl` source or import it and never spawn cctrl (`cctrl-ports` falls back to `<tree>/data` when `lib/` is missing, as the hooks do). Rules: state root `$CCTRL_STATE_DIR`, else `$XDG_STATE_HOME/cctrl`, else `~/.local/state/cctrl`; `audit_dir` = state root/`audit`; the store's own `data/` and `costs/` stay in the tree unless an installed release finds `<state root>/data/LAYOUT` (or `costs/LAYOUT`) saying layout 2 (dormant: nothing writes the marker until A2); `CCTRL_DATA_DIR` governs the peer and session family, and `SESSION_METADATA_DIR` now derives from it unless set; new overrides `CCTRL_COSTS_DIR` and `CCTRL_SHORTCUTS_FILE`; shortcuts, hosts, rate-limit files and config files stay with the store's data dir as before. `<state root>/.migrating` is reported (`migrating`), acted on from A1. The runtime mode is "installed" only when `.installed` sits next to the resolved script (`install/self-install.sh` writes it after the suite gate, just before activation); an inherited `CCTRL_RUNTIME_MODE` is ignored and unset, so no child carries it. A test-mode gate (`_cctrl_test_mode`, `paths.test_mode()`) is true only with `CCTRL_TEST_MODE=1` and every state path (including the hosts, shortcuts, needs-me, autoheal-log and LaunchAgents overrides), `TMUX_TMPDIR`, the seal key and every reachable tmux socket (`$TMUX`, a path in `CCTRL_TMUX_SERVER` / `CCTRL_TMUX_EXTRA_SERVERS`; a config `tmuxServer` / `tmuxExtraServers` with no env value fails closed) inside one `.cctrl-test-sandbox` directory, its reasons name no path, and cctrl refuses to run (exit 64) in test mode with the live seal key (path from the password database, never `HOME`); nothing uses the gate yet. New `cctrl paths [--json]` and `cctrl state fix-modes [--dry-run]` (dirs 0700, files lose group and other bits, symlinks not followed; run by `self-install.sh` after activation, never fatal). cctrl runs at `umask 077` and gives the agent it execs, and a tmux server its new-session may start, the caller's umask back; it exports `CCTRL_CALLER_UMASK` so its own children (plugins, a nested cctrl, the codex app-server proxy) get the real caller umask too (trusted only while the child's own umask is 077, and dropped from agent and tmux env); `cctrl statusline claude install` keeps settings.json's own mode; the peer registry, mailbox and session-record dirs are created 0600 / 0700 explicitly; the statusline and session-log hooks write 0600. The shipped default config moved to `share/config.default.json` (lowest layer: default < a legacy `data/config.json` < user config < `config.local.json`; the tmux kill guard reads the same list), and `data/config.json` is no longer tracked. **Untracking deletes an unmodified `data/config.json` in every other checkout on fast-forward**: on each checkout run `install/data-config-runbook.sh ff [--any-branch] <checkout> <ref>` (preferred: refuses a dirty tree, a path that is not the work tree's top level, and a branch other than main unless `--any-branch`, then save, `git rm --cached data/config.json`, `merge --ff-only --no-autostash`, verify, so the file is never absent; idempotent; a failed merge says what state the index is in; every dirty-tree refusal warns against `reset --hard`, `stash`, `checkout .` and `clean` whenever the checkout tracks or ignores the file, and a tree whose files already match `<ref>` while HEAD lags behind gets a `git reset --mixed <ref>` hint instead), or by hand `save` before and `restore` after the fast-forward (restore falls back to the last commit that tracked it, and never overwrites a differing file); git does not refuse a later move back across the untracking commit (an older checkout, a bisect, a branch switch): the file is ignored, so the move silently overwrites it and the next move forward deletes it, so run `save` before such a move and `check` / `restore` after it; `self-install.sh` warns when the file is missing, because a release from before A0 run without it loses `defaultAgent` (recorded by a test). The zsh completions find the tree through the checked-install launcher again.
- **Plain `peer send` says when it did not push (mdec-1110 part 2).** A `peer send` without `--deliver` that queues without pushing into the recipient's pane (for any reason: not doorbell-enabled, ring cap, pane not ready, no live pane, push failed, role without default delivery, ...) prints one `Notice:` line on stderr naming the recipient and the reason and saying it must collect its own mail or be woken. `--json` adds `pushed: false`, `push_skipped_reason` (code), `push_skipped_detail` (when known) and `push_notice` (the text) instead; existing fields are unchanged. The doorbell's default delivery and the explicit `--deliver` path use the same text (`_peer_not_pushed_text`); a successful push prints nothing new; `--no-deliver` stays quiet; exit codes are unchanged.
- **Consistent `--as` on the peer CLI (plan 112).** `--as NAME` now works on every mailbox subcommand: `peer show`, `peer ls` and `peer deliver` gain it (send, reply, recv, check, ack, inbox, outbox and overview already had it), and `peer reply` gains `--from` as an alias, as `peer send` has. `--as` and `--from` with different values on send or reply is a usage error (exit 64, nothing written, also with `--deliver`). `peer show ID --as NAME` returns the message only if NAME sent or received it (without `--as`, unscoped as before). `peer ls --as NAME` validates NAME and echoes it (`"as"` in the JSON, `(as NAME)` in the header); the listing is unchanged. `peer deliver --as NAME` delivers NAME's own queued mail in place of a target; a different target or `--all` is exit 64. Help text, README and the AGENTS.md peer contract updated. Plan 111 attest, seal and warn-mode verification are unchanged. `peer show` with a flag where the id belongs now prints its usage.
- `cctrl hooks install` now writes Claude Code hooks only by default and leaves `~/.codex/hooks.json` untouched (mdec-1103; the plan 114 install had also rewritten the Codex hooks, which made Codex mark them untrusted). New `--agent claude|codex|all` (default `claude`) opts Codex in; unknown options or values exit 64. `hooks doctor` notes that Codex hooks are managed separately, and its final hint names the command for the side with the issue (`cctrl hooks install` for Claude, `--agent codex` for Codex, `--agent all` for both; untrusted Codex hooks: review them in Codex). An empty `--agent=` also exits 64.
- **cctrl's own nudge no longer goes into a bypass session's socket (plan 114).** The raw socket frame claims no permission class, so a bypass recipient held it behind an approval dialog while cctrl logged it as delivered. The socket is now used only when the recipient's argv proves a prompting mode; a bypass or unknown-mode recipient (every cctrl spawn) gets the same nudge by the readiness-checked tmux paste, doorbell-enabled recipients only. Deliver results gain `socket_skipped_reason` (`recipient-bypass` / `recipient-mode-unknown`); history records `adapter: "tmux"`. The frame shape is unchanged. Plan 111 Design 4 now says the Claude Code hold guards native and foreign writers, not cctrl nudges.
- Tests: the plan 110 fixtures no longer use `$'\u...'` (unsupported by bash 3.2, which broke `test_peer_send_default_deliver_gated` on the MacBook); new `test_no_ansi_c_unicode_escapes` fails on any such escape in tracked shell files.
- **Doorbell ring cap.** The Stop bell rings at most `max_rings_per_hour` times per recipient in a rolling 60 minutes (new `doorbell.json` key, default 4 when absent or null; set with `peer doorbell enable --max-rings-per-hour N`, kept by later enables). At the cap the Stop is a silent no-op and the mail stays queued (status never changes); it rings once the oldest ring ages out. Ring times live in `data/doorbell/state/<session>.json` as `rings` (last hour only). An invalid value (not an integer 1..1000000; 0 included, it does not mean "no cap") fails closed: no ring. `peer doorbell status` reports `ring_cap` and per-recipient `rings_last_hour` ("AT CAP"); `peer doctor`'s `doorbell_enabled` row adds `max_rings_per_hour` / `ring_cap_valid`. Direct pushes share this budget (see "Direct pushes count against the doorbell ring cap").
- **Doorbell ring cap follow-ups.** `peer doctor` fails the `doorbell_enabled` row (`ok: false`, so the overall `ok` too; text `FAIL:`) with a `remedy` when an enabled bell has an invalid `max_rings_per_hour`, since such a bell never rings; a disabled bell with an invalid cap is still only reported (`ring_cap_valid: false`). The bell reads the clock inside its mailbox prefilter, so a Stop with no new mail forks no `date` again. New `peer doorbell move --from OLD --to NEW [--dry-run] [--json]` carries the bell across a handover: it replaces the `peers` entry OLD with NEW in place and changes nothing else (file stays mode 600); it refuses (exit 65) unless OLD is listed and NEW is not, so it never adds a peer. The fleet-manager and repo-orchestrator handover doctrine now runs it (a successor named `<old>--2` got no bell and a decision sat unread ~30h).
- **Direct pushes count against the doorbell ring cap.** A push that passes the plan 110 gate (`peer send/reply --deliver`, `peer deliver`/`nudge`/`watch`, MCP `send_message`; socket or tmux paste, Claude or Codex tmux recipient) now spends the same per-session `max_rings_per_hour` budget as the Stop bell, in the same `data/doorbell/state/<session>.json` `rings` list. At the cap the push is deferred like a pane that is not ready: deliver status `deferred` with `reason: "ring-cap"` and a `ring_cap {rings_last_hour, max_rings_per_hour}` object, no paste, no mailbox write, exit 0; send/reply report `sent-but-deferred` (`delivery_reason: ring-cap`, exit 0) with a hint that the mail stays queued and rings once the oldest ring ages out. `--dry-run` reports it too. An invalid cap defers every push (`ring-cap-invalid`), as it already silenced the bell. A successful push appends one ring time and marks the ids it announced as rung (with the session's `session_created`), so the next Stop neither rings nor counts the same mail; the bell re-reads the state file before its write so a concurrent push's ring is kept. Recipients the bell is not enabled for are unchanged (`queued-only`, no ring state). A recipient tmux cannot reach (dead session, no tmux capability) keeps its real outcome and exit code at the cap, not `ring-cap`. Codex app-server peers are not counted. `peer doorbell status` counts bell and pushes together.
- **Peer delivery follows the doorbell (plan 110).** One push gate inside `_peer_deliver_one_locked` covers `peer send --deliver`, `peer reply`, `peer deliver` (incl. `--all`, `--inline`, `--dry-run`), `peer nudge`, `peer watch`, the remote side of a cross-host send, MCP `send_message` and Codex app-server wake-ups: cctrl pushes only to a recipient the doorbell is enabled for. Anyone else gets deliver status `queued-only` / outcome `sent-and-queued` with `delivery_reason: "recipient-not-doorbell-enabled"` and a `warning` (JSON) or stderr notice (text), exit 0, mail left queued, no nudge recorded. No override flag. A Claude push also needs a fail-closed readiness check (`_peer_claude_push_ready`: pane not in copy-mode, the pane Claude's `<pid>.json` status `idle`, a non-empty capture, no modal, no unsent draft, not waiting on a question; ignores `CCTRL_STATE_DETECT_*`) before the socket and the tmux path; the socket now comes from that pid's file under `CLAUDE_SESSIONS_DIR` (no more `$HOME/.claude/sessions` name scan), and `--no-submit` never uses it. **Exit codes:** `sent-but-deferred` is now exit 0 (was 1); callers checking `delivered == true` or `outcome == "sent-and-nudged"` for non-doorbell recipients now see `false` / `sent-and-queued`. Hints no longer say "Retry DELIVERY ONLY: cctrl peer deliver". `peer reply` gains `--deliver` / `--no-deliver` (both: exit 64). `peer mcp` hands bridges the installed `$CCTRL_HOME/current/cctrl` so they follow installs and rollbacks (bridges started before this release stay pinned until restarted). MCP `say_peer` refuses a tmux recipient that is not doorbell-enabled (error `recipient-not-doorbell-enabled`; CLI `peer say` / `session say` unchanged), and its description drops "DEFAULT RULE".
- **Plan 110 verify fixes.** Readiness is fail-closed on the transcript too: a missing, unreadable or unparseable transcript defers, as does an assistant question. A doorbell-enabled recipient whose agent is empty or unknown gets the Claude readiness check, so `--force-busy` no longer pushes into it; only a known Codex pane keeps the modal-only check. `peer deliver --inline` never uses the socket (its frame is always submitted). Doorbell `.peers` / `.roles` entries must be single-word strings in an array; a space-joined entry or an object matches nothing, for the bell and the push gate alike.

### Fixed
- **Install gate no longer fails on the public-hygiene test.** `install/self-install.sh` runs the suite from a `git archive` release tree, which has no `.git`, so `test_public_hygiene_tracked_files_clean` failed with git's raw 128 and every self-install stopped at the gate. The test (and the tracked-file ANSI-C escape lint, which silently scanned nothing there) now prints a `SKIP:` line when `$ROOT` is not the top of a git checkout; in a checkout a hygiene hit still fails. `tests/check-public-hygiene.py` exits 3 with `not a git work tree` (documented) instead of a raw git error when its tracked or `--staged` mode runs outside a checkout. The pre-commit hook is unchanged.
- **Pre-enforce-flip fixes from the plan 111 phase 6 verify (enforce only unless noted; live mode stays warn).** M1: with `CODEX_THREAD_ID` set, a transient process or tmux read failure (level app-claimed, detail ps-failed / panes-unreadable / started-unreadable) is now retried once before a refusal and the refusal says "transient: retry the send"; before, the app-claimed override hid the transient detail, so there was no retry and the hint blamed `CODEX_THREAD_ID`. Without a transient failure the same caller is still refused as app-claimed on a local tmux-bound name. N1 (all modes): the receiver keeps `--sender-host` only as a host label (`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`); anything else (newlines, ANSI escapes, spaces, over 64 chars) is recorded as `invalid:<label chars>` in `sender.host` and never gives level remote, so it can no longer put a forged "sender: ... (verified ...)" line into `show`/`recv`. N2: the origin sends `CCTRL_HOST_PREFIX` as `--sender-host` only if it is a valid label and not the remote host's alias, else the derived label; new `peer doctor` row `sender_host_label` names the label sent and a rejected prefix. N3: the `hosts.json` self alias prefers an entry whose hostname is this machine's real name over `localhost`/`127.0.0.1` (SSH tunnel) entries, deterministically. N6: `peer doctor` `sender_replay_archive` adds the line count and warns `ARCHIVE LARGE` at 500k lines or 512 MiB (measured: the replay check reads 1.2M lines / 1.1 GB in 0.40 s as `peer gc` writes it, 2.3 s when every line needs a full parse, against its 5 s fail-closed limit); the README gives the manual pruning steps (raise `attestation_since` first). No automatic pruning.
- **User config writes through a dangling symlink.** `cctrl hooks sounds off|on` and `cctrl use` / profile migrate (one shared writer now) resolve a dotfiles symlink one hop at a time with plain `readlink`, so a link whose target does not exist yet is written at that target (its dir created), not into a junk directory whose name contained a newline (macOS `readlink -f` printed a partial path). A link loop or a directory at the target fails cleanly, and a failed `mv` removes its temp file.
- **Enforce-flip fixes from the plan 111 phase 5 verify (phase 6, enforce only unless noted).** The archive replay check no longer moves matching archive lines through jq's argv: over about 1 MiB of lines quoting a queued id (ordinary replies) it failed closed and silenced every push and Stop ring for that recipient. `lib/peer_seal.py seen` now reads the archive itself and matches the top-level id only, in one pass (20 candidate ids, Studio: 5k lines 511 -> 32 ms, 20k 2023 -> 37 ms, 50k 5290 -> 46 ms). `CODEX_THREAD_ID=x env -u TMUX peer send --as <tmux-bound peer>` (level app-claimed) is now refused rc 66 like level none. A ps-failed / panes-unreadable / started-unreadable walk is retried once before refusing, and the hint says "transient: retry the send" instead of "send from inside that session's pane". Orphaned `.attestation.log.rot.*` files (a writer killed mid-rotation) older than a minute are folded into `attestation.log.1` (any mode). `recipients.<name>: null` in `doorbell.json` now reads as not set (the documented rule), not malformed.
- **Stop bell after an unreadable seal key or host-id (plan 111 phase 5, enforce only).** An unreadable key (eligibility detail `key-unavailable`; recv/show still read `seal-mismatch`) or an unreadable `data/host-id` (`no-host-id`) for one Stop is no verdict: the id is neither rung nor recorded as blocked, so it rings once the file is back. A tampered seal is still recorded as blocked.
- **Allowlist and doorbell CLI edges (plan 111 phase 5).** `push_senders: false`, `recipients: false` and `recipients.X.push_senders: false` read as malformed (match nothing), not as unset. `peer doorbell move` no longer leaves OLD's override orphaned when NEW has one: an identical one is merged, a different one refuses (65). `reset-senders` removes a `recipients` that is not an object instead of refusing.
- **attestation.log stale-lock race (plan 111 phase 5).** Two writers that both cleared a stale rotation lock could both rotate, the second moving a fresh small log over the rotated `.1`. The rotation now renames the log to a private name first and moves it to `.1` only if it is still over 1 MiB; a small one is appended back.
- **Gate test bounds (plan 111 phase 5).** The hang-stub bound tests use a 3 s bound (was 2 s, and 1 s in the Stop-bell fix A test), and the fix A test also accepts a stub the alarm killed before it logged its start.
- **Stop bell after a seal-helper failure (plan 111 phase 4, enforce only).** In enforce, a transient `lib/peer_seal.py` failure (python3 missing, the helper gone or timed out) made the Stop bell record every new id as "blocked" in its ring state, so that mail never rang again while it stayed queued. Only ids with a definite verdict are recorded now; an id the helper could not judge (`verify-failed`) is judged again at the next Stop. warn and off were never affected.
- **attestation.log rotation race (plan 111 phase 4).** Concurrent writers that all saw the log over 1 MiB each moved it to `.1`, the later moves clobbering the rotated file and fresh lines. Rotation now runs under a mkdir lock with a size re-check; a writer that loses the race just appends; a lock left by a killed writer is cleared after a minute.
- **Load-robust gate tests (plan 111 phase 4).** The seal and run-shell bound tests no longer use tight wall-clock ceilings with a hanging `sh` stub (a load spike flaked the install gate): a perl stub logs its start and the SIGALRM that ends it, and the tests assert one call, ended by the alarm, within the configured bound (which also pins that `CCTRL_PEER_SEAL_TIMEOUT_SECONDS` is honoured); the FIFO-key test proves every helper call ended on its own. Ceilings stay only as generous "nothing waited out the hang" guards.
- **`peer ls` printed a literal `\033[0;32mlive` (plan 112).** The status colour reached a plain `%s` slot, as did the `shadows=` suffix; they now go through `%b`, so the output holds real escape bytes (with or without a tty) and the STATUS column pads on the visible word. A peer with no session no longer shifts its DIR and capabilities one column left (the row was split on tabs, which `read` merges), and capabilities and purpose are separated by a space.
- **Peer seal follow-ups (plan 111 phase 2 verify).** A FIFO or other special file at the seal key path no longer hangs `peer send` inside the mailbox lock: `lib/peer_seal.py` opens the key with `O_NONBLOCK|O_NOFOLLOW` and refuses anything but a regular file, and every `_peer_seal_helper` call (seal, verify, doctor) is hard-bounded by a perl alarm (`CCTRL_PEER_SEAL_TIMEOUT_SECONDS`, default 5 s); a timeout sends unsealed (rc 0) or reads unverified. A key dir that is not 0700 and owned by the user makes the key unusable (sends go unsealed) and `peer doctor` reports `KEY DIR NOT PRIVATE`; cctrl never chmods an existing dir. A reader with no data/host-id now reads `no-host-id`, not `other-host-seal`. recv/show text for `from=user` keeps the "reply in this conversation, not via cctrl" hint. The bounded attest `tmux run-shell` probe writes into a private temp dir removed on every path, so a late run after a timeout can no longer leave a file in TMPDIR. README inline-envelope text updated.
- Self-install gate ran MCP cases against the previous release (plan 110 install): `cctrl self-install` tests the candidate in `$CCTRL_HOME/releases/.tmp-$$`, and `peer mcp`'s plan 110 S8 re-point sent its bridge to `$CCTRL_HOME/current/cctrl`, so `test_peer_push_gate_blocks_every_path` saw the old release's `sent-and-nudged` and failed the install. `peer mcp` now keeps its own cctrl when running from a `releases/.tmp-*` staging dir (installed releases still follow `current`), and `tests/run-tests.sh` exports a scratch `CCTRL_HOME` so the suite never sees the live install. New test `test_peer_mcp_staging_release_runs_own_tree`.
- Peer mail drain (plan 108): `cctrl peer recv --all` (or `--limit N`) receives every guard-passing queued message in one call, oldest first, and flips them to delivered under one lock. **Behaviour change:** plain `peer recv` no longer re-returns the oldest delivered message once the queue is empty (a "recv until empty" loop never ended); it returns empty, and `--status delivered` re-reads delivered mail. `cctrl peer ack` takes several ids or `--all`; a batch reports `{acked, noop, errors}` per id, still acks the valid ids, and exits 64 if any id failed. A single id keeps the old output. `peer check` now applies the addressee guard (it counted mail on a recycled name that recv can never return) and reports `blocked_by_guard`. Nudges and the ack hint now say `recv --all` / `ack --all`.
- Peer mail stalled (2026-10-17 to 10-20): `cctrl peer send` resolved peers three times, each through a full `session list --json` (per-session pid walks, pane captures, bridge, transcript and model probes): about 6 s per resolve on 17 idle sessions and minutes under load, so senders' `timeout` / 2-minute tool limits killed sends before they were stored. Peer resolution now uses a lean internal listing (`session list --peer-lite`, only the fields peers read) and one `peer send` builds the peer document once (send ~18 s to ~1.3 s, `peer ls` 12 s to 4 s on the Studio fleet). `peer ls` rows for derived peers now come in tmux order instead of last-active order. The Claude socket adapter's node fallback (used when `socat` is absent) is bounded at 2 s like `socat -t2`; it used to wait forever for a listener that never closes.
- Codex App Server discovery prefers the validated managed desktop runtime over an older CLI on `PATH`. App mailbox delivery reads paginated tasks without unsupported full-history hydration and preserves omitted model, permission, and workspace settings.
- Test harness, open findings on the tmux isolation (plan 107): the shim contract test now runs first (`RUN_FIRST`), before any real tmux is called through the shim; the private-server guard no longer passes silently when no shim was installed while a tmux is on PATH; teardown no longer follows a symlink to a socket; the static lint accepts a socket flag only in front of the server-kill word, with a value that is not `default` and not built from `$TMUX`, and a file about the pattern itself opts out with a file marker in its first 20 lines; `_test_path` puts the shim in front of a system-dir tmux; the python tests that start shells (`tests/no_real_tmux.py`) put a refusing stub on PATH when run without the harness. Skill and AGENTS text now define `$D`.
- Test harness: a test can no longer reach a tmux server other than the suite's private one (2026-10-09 incident, where a validation sub-agent's cleanup line killed a fleet's tmux server). The `tmux` on the suite's PATH is now a shim that sends every call to an explicit socket under the suite's private dir (`-S`), drops a `TMUX` that points anywhere else, and refuses (exit 97) a socket outside that dir; the unset `TMUX` and private `TMUX_TMPDIR` remain as a second layer. New tests: `test_private_tmux_shim_contract` (the shim against a stub, no tmux started) and `test_no_unsafe_tmux_isolation` (static lint over `tests/`, `docs/`, `skills/`, `AGENTS.md` for a server kill without `-S`/`-L` and for `TMUX_TMPDIR` used as the only isolation). The orchestrator, fleet-manager and spawn skills now carry the sub-agent tmux rule (sub-agents inherit `$TMUX`; validation agents get no tmux work; explicit `-S` socket only; never kill a server). See `docs/findings/tmux-untargeted-default-server.md`.
- `cctrl peer mcp` answers `initialize` immediately: it no longer resolves the peer identity (a full session discovery, about 22 s per resolve, two of them, on a large fleet) before reading stdin, so Claude's 30 s MCP connect budget no longer drops the `cctrl-peer` tools. Identity checks still run at the first tool call.
- `cctrl restart` of a `--mcp minimal` Claude session reads project/local MCP definitions from the session's directory, not the caller's `$PWD`.
- `--peer` Claude launches on the default (inherit) MCP path: the inline peer `--mcp-config <json>` is now the first argument, so the always-present `--permission-mode` ends the real claude's variadic `--mcp-config` list; before, `cctrl start --peer NAME -m "<prompt>"` died with "MCP config file not found: <prompt words>". Launches without `--peer` are unchanged (plan 106 P2 follow-up A).
- `--mcp=VALUE` (equals form) is now parsed like `--mcp VALUE` at every site; tests now fail if any of the five value-skipping scanners loses its bare `--mcp` arm (the `--mcp=` arms are defensive and not mutation-covered) (plan 106 P2 follow-ups B, C). README and `cctrl help` note that `CCTRL_MCP_MODE` is ignored inside a cctrl pane and that a passthrough `--mcp-config` adds a second config (D).
- Lean MCP mode (plan 106 P2): the Claude argv is now `--mcp-config <file> --strict-mcp-config`; the real `claude` declares `--mcp-config <configs...>` (variadic), so the old order made it read the seed prompt as a second config file and exit. New test `test_launch_mcp_none_claude_variadic` models the variadic rule.
- `cctrl helpers`: a crafted `comm` can no longer surface its tail (or a credential-shaped token) as an executable name; the docstring no longer says "redaction" (arguments are simply never printed). (plan 106 P1 follow-up)

### Changed
- Test harness (plan 105 P4): tests are discovered from their definitions instead of two hand-kept call lists, run in source order, each in a subshell; `SKIP` / `RUN_FIRST` / `RUN_LAST` lists carry reasons; focused groups are data (`_group_tests`) and go through the runner. Five tests made self-sufficient (they only passed after a neighbour ran or with a local `profiles/work.json`); two more fixed for the new order. `test_task_inventory_provider_neutral_readonly` is SKIP-listed (it fails at HEAD, fixture drift).

### Fixed
- `_profile_settings_gc` no longer uses an associative array (`local -A`), which
  aborted launches under macOS `/bin/bash` 3.2. (plan 103)

### Changed
- Test harness runner: every test now runs through `_run_test` (one `ok:`/`FAIL:`
  line with duration on stderr, slowest-20 table, `CCTRL_TEST_TIMINGS` TSV);
  `tests/run-tests.sh test_a test_b` runs named tests, `--list` prints the
  registry, `CCTRL_TEST_KEEP_GOING=1` is opt-in. Same tests, same order, no test
  body changes. (plan 105 P3)
- Test harness: `_test_path` helper puts the bash shim first on every fixture
  PATH (38 sites converted, so those tests really run cctrl under the harness
  bash); new lint `test_no_shimless_test_path`. Fixed the `test_app_owned_launch`
  schema-probe timing flake (test timing only). (plan 105 P0-P2)
- Removed 8 unreachable functions from `cctrl` (240 lines) and added a guard test
  that fails on any unreferenced top-level function. (plan 104)
- The test suite now runs cctrl under the same bash as the harness (private
  PATH shim; `cctrl_source_eval` uses `"$BASH"`), so `/bin/bash
  tests/run-tests.sh` really exercises cctrl on bash 3.2. New guard test
  `test_bash_leg_is_honest`. (plan 103)

### Added
- `cctrl helpers [--json] [--check] [--warn-sets N] [--warn-gb G]`: read-only census
  of MCP helper processes per codex/claude owner (redacted: no command lines or
  environments; no kill path), plus a dim `task ls` footer when an owner is
  flagged. (plan 106 P1)
- `cctrl profile migrate [--dry-run] [--remove-old]` copies repo-tracked
  `profiles/*.json` into the new XDG profiles dir (`~/.config/cctrl/profiles/`,
  override with `XDG_CONFIG_HOME`), byte-verified and 0600, and migrates a
  legacy `data/.active-profile` into `defaultProfile` in
  `~/.config/cctrl/config.json`. It never overwrites a differing XDG copy;
  `--remove-old` deletes only byte-identical repo originals and needs `--yes`
  off a tty, since the repo `profiles/` dir may be livesynced across
  machines — migrate on every machine before removing originals on any one
  of them. `cctrl profile <ls|use|current|diff|save|edit|migrate>` now also
  works as an alias namespace alongside the existing top-level verbs. (plan
  071 phase 1)

### Added (plan 100, phase 1: roles)
- Sessions and shortcuts have a `role` (`orchestrator | worker`) and, for
  orchestrators, an `orch_kind` (`fleet | repo`): `cctrl start -d ... --role X
  --orch-kind Y [--succeeds NAME] [--no-input]`, `cctrl @add ... --role/--orch-kind`
  (an existing entry's role fields are kept on re-add), `cctrl session set-role
  <session> worker | orchestrator --orch-kind K | --clear`. Recorded in the session
  record and the `@cctrl_role` / `@cctrl_orch_kind` tmux options, shown in
  `session ls --json` and `peer ls --json`, carried in snapshot `launch_flags` and
  replayed by `session restore` and `session doctor --fix` (replay never asks).
- When the orchestrator kind is ambiguous cctrl prompts at a terminal and
  otherwise exits 78 with `cctrl: needs-user-decision: orchestrator-kind` as the
  first stderr line, nothing launched. Remote launches resolve the role with a
  read-only `_role-resolve` preflight and forward explicit flags; the remote side
  runs with `CCTRL_NO_INPUT=1`.
- `cctrl session restore` now prints `<session>: <first stderr line>` for a row
  whose launch failed.

### Changed (plan 100, phase 1)
- A plain `cctrl start -d <dir>` no longer adopts an `orch-*` shortcut (or any
  orchestrator shortcut: by role, with `fm-*` / `orch-*` keys as the legacy
  fallback). Visible effect today: `-d ~/dev/rentkompass` is named
  `TMUX--<host>--rentkompass` instead of `TMUX--<host>--orch-rentkompass`; a
  restore of that live session before the later naming phase also comes back under
  the worker name. No other session name or label changes in this phase.
- `session doctor --fix` (realign) now keeps the session's recorded tmux name.
- A cctrl tmux launch that states a role replaces the recorded role on the
  conversation's record (including `-r <id>` launches).
- `--role` / `--orch-kind` / `--succeeds` are rejected with exit 64 on foreground,
  `--app-owned` and `launch-to-app` launches. `session set-role --orch-kind
  fleet` has no one-fleet-manager guard until the next phase.

### Added (plan 100, phase 2: names, labels, the guard)
- New launches are role-named: a fleet manager is `TMUX--<host>--fleet-<runtime>`
  (label `★★ fleet manager (<runtime>)`), a repo orchestrator
  `TMUX--<host>--orch-<repo>` (label `★ orchestrator: <repo>`); workers are
  unchanged. An explicit `-n` / `--purpose` wins and gets the star once; an
  orchestrator never takes a prompt-derived label. `cctrl rename` keeps the star
  of a known-kind orchestrator. Existing sessions are not renamed or relabelled.
- One fleet manager per runtime per machine: a second `--orch-kind fleet` launch
  exits 65 (name-atomic; `fleet-<runtime>` is the lock, never an index suffix;
  a launch lock with pid and age checks guards the race). `--succeeds <session>`
  hands over beside exactly one live predecessor and relabels it `☆ ... handing
  over`. `CCTRL_ALLOW_SECOND_FLEET_MANAGER=1` overrides (env only, unset before
  tmux starts). `restore` / `doctor --fix` bypass the guard.
- `cctrl session set-role --relabel`; `set-role --orch-kind fleet` goes through
  the guard. `cctrl session ls` footers for unknown-kind orchestrators and for
  two live fleet managers. A remote orchestrator launch injects no default
  purpose. The Codex app title skips its repo prefix for a star label.

### Changed (plan 100, phase 2)
- A repo orchestrator launch is no longer named like a worker: `@fm-cctrl` is now
  `orch-cctrl`, not `cctrl`. A restore or realign never renames: it reuses the
  recorded tmux name (next free `--N` if a live session holds it), so the new
  names apply only to fresh launches.

### Added (plan 100, phase 3: label bookkeeping)
- `cctrl session reconcile-names --dry-run` (real argument loop: `--dry-run`,
  `--json`, `-h`/`--help`; an unknown flag exits 64; `--help` and `--dry-run`
  write nothing; the JSON carries `dry_run`, `baselines`, `full`).
- `cctrl rename --self "<label>"` (needs `CCTRL_SESSION_KIND=tmux` and
  `CCTRL_SESSION_NAME`, else exit 64).
- A worker launched with `resume from handoff <slug>` is labelled `<repo>: <slug>`.

### Changed (plan 100, phase 3)
- `reconcile-names` pulls Claude's name only if cctrl never launched, set or
  pulled it (record field `label_names_known`, seeded from every transcript
  title, suffix and star ignored). A record without the set is baselined and
  pulls nothing; a set over 32 names fails closed; a resumed launch never seeds
  the set from the purpose alone. cctrl's label wins after `cctrl rename`.

### Added (plan 100, phase 4: docs and skills)
- New skill `skills/cctrl-repo-orchestrator/SKILL.md` (per-repo orchestrator
  doctrine) and its pointer `docs/cctrl-repo-orchestrator.md`.
- `completions/_cctrl`: the `release` command, `start` role flags (`--role`,
  `--orch-kind`, `--succeeds`, `--no-input`), `@add --role/--orch-kind`,
  `session set-role`, `session reconcile-names --dry-run`, `rename --self`.

### Changed (plan 100, phase 4)
- `cctrl-fleet-manager` becomes the top-level (fleet) orchestrator doctrine: the
  role model, the ask rule (exit 78), the one-fleet-manager guard (exit 65),
  `--succeeds` handover, sole approvals writer. `cctrl-spawn` documents `--role`,
  `--orch-kind`, the `-n` rule, `rename --self`, exit 78 and the trust-folder
  dialog; `cctrl-session-end` adds the orchestrator close rule.
- Skill-content test requires the new skill and the ask rule / "exit 78" in both
  orchestrator skills and `cctrl-spawn`.
- Docs: on a build older than phase 3 never run `reconcile-names` in any form.

### Fixed (plan 102)
- `cctrl release prune` hardening, all fail closed (exit 69, nothing deleted,
  dry run and `--apply`): a `current` that is dangling or not a direct child of
  `releases/` is a scan error; the `ps` and `lsof` scans must each show the
  tool's own pid (exact match); a missing data or bin dir is a scan error (the
  lazily-created settings-overlay dir stays optional); the python module no
  longer accepts flag abbreviations.

### Added (plan 089)
- `cctrl release prune [--keep N] [--apply] [--json]`: manual, dry-run-by-default
  pruning of old releases under `~/.local/lib/cctrl/releases` (default keep 5,
  newest by build time). Always keeps `current`, the launcher target and any
  release still referenced by a live process (argv, open files, cwd), live
  session registry records, a `--settings` overlay, `~/.local/bin` or the user's Claude/Codex
  config; fails closed (exit 69, nothing deleted) when a reference scan cannot
  complete; deletes only exact direct-child release directories and never
  touches partial or unrecognised entries. Not run by `self-install.sh`.

### Fixed
- `cctrl session restore` honours `CCTRL_RESTORE_MAX_ACTIVE` again (default 8):
  restores beyond live + planned tasks reaching the cap are deferred as
  `insufficient-evidence`. The cap silently stopped working in the
  ownership-aware restore rewrite. (plan 097)

### Internal
- 28 restore/snapshot tests that had been defined but never called since the
  ownership-aware restore rewrite are registered again (fixtures ported to the
  v2 evidence model); 3 tests of removed behaviour were deleted. New guard
  `test_every_defined_test_is_registered` fails the suite when a `test_*`
  function is defined but never called. (plan 097)

### Changed
- Profiles and the user config move to XDG: `~/.config/cctrl/profiles/*.json`
  and `~/.config/cctrl/config.json` (both overridable — `CCTRL_USER_CONFIG`,
  `CCTRL_PROFILES_DIR`, or `XDG_CONFIG_HOME`). The repo's `profiles/` dir is
  now a legacy read fallback only: a same-named profile in the XDG dir always
  wins, and `cctrl ls`/`cctrl current` warn when a name exists in both.
  `cctrl save` and `cctrl edit` (copy-on-write for a repo-only profile) write
  only to the XDG dir, at 0600 in a 0700 directory. (plan 071 phase 1)
- Launch-time profile resolution now follows one explicit precedence —
  explicit `--profile` > a matched shortcut's `.profile` > the configured
  `defaultProfile` > the legacy `.active-profile` (read-only, warns to
  migrate) > none — used consistently by `cctrl start`, `cctrl @<shortcut>`,
  and `start --app-owned`. An unknown explicit or shortcut profile now fails
  closed (exit 64) instead of silently launching without it; an unknown
  configured default warns and falls through to none. Fixes a regression
  where `cctrl @<shortcut> --profile <name> --foreground` fell into the
  argument parser's catch-all and leaked `--profile <name>` straight into
  the agent's own argv while still applying the shortcut's own profile
  instead of the requested one. A detached `cctrl start -d <dir>` whose
  directory matches a configured shortcut now also adopts that shortcut's
  profile (previously only its session name/alias was adopted). (plan 071
  phase 2)
- `cctrl use` only writes `defaultProfile` into `~/.config/cctrl/config.json`
  now — it no longer merges a profile's model/env into
  `~/.claude/settings.json`, and no longer writes the legacy
  `data/.active-profile` (a pre-existing legacy file is migrated to
  `defaultProfile` the first time `cctrl use` or `cctrl profile migrate`
  runs). `cctrl ls`/`cctrl current` mark the configured default from this
  resolver, not the legacy file, and `cctrl ls` adds an auth-backend column.
  `cctrl current` names the config file that supplied `defaultProfile`, warns
  when `data/config.local.json` overrides the user config or when
  `~/.claude/settings.json`'s `env` sets a provider key, and lists live
  sessions (grouped under `unknown` until plan 071 phase 6 adds per-session
  profile metadata). `cctrl diff <profileA> [profileB]` now diffs two
  profiles (or a profile vs. the configured default) instead of a profile vs.
  `settings.json`, with credential-shaped env values redacted. `cctrl save`
  refuses the reserved name `none` and no longer writes `.active-profile`.
  Profile renames move to `cctrl profile rename <old> <new>` (plain `cctrl
  rename <name> "label"` was already, and remains, the session rename). (plan
  071 phase 3)
- Every launch (`cctrl start`, `cctrl @<shortcut>`, detached, and
  `--app-owned` Codex) now scrubs every exported `CLAUDE_*`/`ANTHROPIC_*`/
  `CLAUDECODE` env var inherited from the caller's shell or a leaky tmux
  server env, then applies the resolved profile's overlay on top — so a
  profile's own values always win, and an unprofiled launch never silently
  inherits a stray provider var leaked from elsewhere (e.g. Claude Desktop).
  `CLAUDE_CONFIG_DIR` is always kept; add more names to keep with
  `launchEnvKeep` in config (`~/.config/cctrl/config.json` or
  `data/config.local.json`). `CCTRL_KEEP_HOST_ENV=1` skips the scrub
  entirely. Every launch also now exports `CCTRL_SESSION_PROFILE`,
  `CCTRL_SESSION_PROFILE_SOURCE`, and `CCTRL_SESSION_AUTH_BACKEND` as
  hook/UI labels (they never feed profile resolution). A shortcut's own
  `.profile: "none"` is now an explicit no-overlay, matching `--profile
  none`, instead of failing closed as an unknown profile name. (plan 071
  phase 4)
- `cctrl restart` regenerates the session's `--settings` profile overlay
  file from its current profile before restarting, so a `cctrl profile
  save`/`use` edit actually takes effect on the restarted agent instead of
  the stale file the original launch wrote. If that regeneration fails (a
  refused or unwritable profile-settings dir), it warns and continues with
  the existing file rather than silently aborting the restart. (plan 071
  phase 5)
- A session's resolved profile is now part of its recorded identity, not
  just its launch argv: metadata gains `profile`, `profile_source`,
  `auth_backend`, `requested_model`, `claude_config_dir`, and `profile_file`,
  set for every detached launch (explicit, shortcut, config default, or
  none) rather than only the dir-adopts-a-shortcut's-profile case. `cctrl
  session ls`/fleet's `@cctrl_profile`/`@cctrl_auth_backend` tmux options
  mirror it as a display hint; metadata stays authoritative. A resumed
  conversation relaunched under a different profile now updates the stored
  identity instead of keeping the old one. Restore's `launch_flags_for`
  prefers a session's own recorded `profile` field over re-parsing
  `launch_command`, falling back to the old argv parse for pre-change
  records. `session doctor --fix`'s realign now carries the old session's
  profile/model/peer/no-bridge forward through the same resolver, instead of
  hand-adding only the corrected `--name`/`--resume` and silently dropping
  the rest. Known, accepted behavior: a realign or restore replay records
  the carried-forward profile's `profile_source` as `explicit` (it replays
  it as a literal `--profile` flag) rather than preserving the original
  session's shortcut/default/legacy source — the profile name itself is
  still correct, this is cosmetic. (plan 071 phase 6)
- `session ls`/`session doctor`/`session autoheal` now share one
  remote-control bridge classifier (`_session_bridge_state`), adding `na`
  (the session's profile uses a non-subscription backend — Bedrock, Vertex,
  Foundry, or a direct API key/token — which can't authenticate the app
  bridge), `na-inferred` (a pre-071 session with no recorded profile, no
  bridge, and a non-subscription provider var found in the claude process's
  own env), and `unknown` (same pre-071 case, but that env read couldn't be
  confirmed) alongside the existing `live`/`dead`/`off`/`collision`/`-`.
  Only `dead` is ever repaired by `doctor --fix` or autoheal; the new states
  are always skipped. Launch itself now skips `--remote-control` for a
  non-subscription backend unless the profile sets `"bridge": true`
  (`_profile_bridge_override`), so new sessions on those backends land
  straight in `na` territory instead of `dead`. (plan 071 phase 7)
- `session ls` gets a PROFILE column (`personal`, `work·bedrock`, `none` for
  an explicit `--profile none` no-overlay record, or `?` for a genuinely
  pre-071 record that never had a `profile` field at all) and `--json`
  carries `profile`/`profile_source`/`auth_backend` through; `cctrl task ls
  --json` and `cctrl fleet` gain the same `profile`/`auth_backend` fields.
  The statusline now shows a `[profile·backend]` prefix sourced from the
  launching session's own `CCTRL_SESSION_PROFILE`/`CCTRL_SESSION_AUTH_
  BACKEND` (never the configured default or the legacy single-machine
  `.active-profile` file), only when the backend isn't the subscription
  default. `hooks/session-log.py` now logs only the transcript the Stop
  hook's own stdin names (with the launching profile/auth_backend from
  env), instead of rglobbing every `~/.claude/projects/*.jsonl` touched in
  the last 120s — which could misattribute token usage between two
  concurrent sessions on different profiles. `cctrl hooks run stop` now
  captures that stdin once and tees it to both `notify.sh` and
  `session-log.py` (previously the second script always got nothing, since
  the first one being a `cat` already drained the pipe). (plan 071 phase 8)

- README gains a "Where cctrl keeps files" table (XDG config/profiles vs.
  the per-session `--settings` runtime dir vs. unchanged livesynced repo
  state) and `cctrl-spawn`/`cctrl-fleet-manager` document spawning a worker
  on its own `--profile` alongside other live sessions. (plan 071 phase 9,
  docs only; all 9 phases implemented and installed — live smoke still
  pending Matthew's go-ahead)

- `launch-to-app` is a new opt-in Codex compound workflow: create the normal
  detached cctrl/tmux owner, prove the exact provider identity (including
  guarded launch-ID recovery), attest it, and delegate the single-writer
  transition to `release-to-app`. `--keep-terminal-owned` verifies the same
  identity while deliberately retaining tmux ownership. Existing `start` and
  `session attach` behavior is unchanged. (plan 082)
- `task resolve-conflicts [--apply] [--json]` settles stale ownership
  conflicts from live evidence. A record whose pane is gone while another
  execution holds its tmux name is closed (`stale-anchor`). A record whose pane
  now runs another conversation is closed (`superseded-by`). A record whose
  pane runs exactly its task gets cctrl ownership back (`live-owner`). Codex
  changes also need App Server confirmed-absence. It is dry-run by default;
  `--apply` re-collects evidence and every write is guarded by the digest the
  decision was made against. (plan 070 S5)
- Stop a listed tmux execution through `session stop-exact` with its opaque
  `execution_id`. Exact server and session checks reject stale or reused names.
- Inspect local and cross-host coding-agent tasks with `task ls` and
  `fleet --json-v2`, including provider identity, ownership, lifecycle, and
  per-action capabilities. Stable task records and a locked event reducer
  preserve concurrent observations and expose ownership conflicts.
- Launch Codex tasks directly in the app with `start --agent codex --app-owned`,
  observe lifecycle events through additively installed hooks, and reconcile
  exact task ownership with `session reconcile-codex`. App Server calls use
  bounded transport and capability checks.
- Preview and perform an explicit single-writer terminal-to-app handoff with
  `session release-to-app`. Ownership-aware snapshots restore only authorized
  terminal workers; app tasks remain provider-managed references.
- Recover a provisional terminal receipt with `session recover-terminal-identity`,
  read-only by default. Recovery requires exact live process/root-rollout proof,
  atomically preserves its evidence, and refuses existing canonical destinations.
  Lossy historical commands additionally require a verified original launch event.

### Changed
- The bundled `cctrl-spawn` and `cctrl-fleet-manager` skills now document the
  shared fleet approvals contract (`~/.local/state/fleet/approvals.md`), so a
  worker can verify a scope-widening pasted follow-up against a recorded
  grant instead of trusting the paste on its own, and every new seed brief
  carries the contract by default. (plan 096)
- `cctrl start -d` answers Claude Code's folder-trust dialog with "Yes, I trust
  this folder". The health check moves the selection off the default
  "No, exit" and presses Enter only after the screen shows "Yes" selected. If
  it can't select it, it reports `needs-human` and presses nothing. The
  external-imports dialog and Codex's directory trust are still left to you.
  (plan 072)
- Spawn and fleet skills honor explicit provider selection and configured
  preferences for workers and reviewers. Agent-aware profiles isolate model
  settings, while explicit CLI model flags take precedence.
- Codex rollout discovery is bounded and leaves ambiguous identity unknown.
  Resource checks count managed tmux sessions without scanning transcripts.
  Model labels conservatively report command evidence rather than prompt text.

### Fixed
- `cctrl ls`/`cctrl current`'s `WARN: <name> exists in both; using
  ~/.config/cctrl/profiles/<name>.json` now stays silent once the repo
  and XDG copies are byte-identical (the normal post-`profile migrate`
  state) — it still prints when the two copies genuinely differ. No
  other WARN, precedence, or deletion behavior changed (plan 099).
- Only fleet-manager shortcuts get an `fm-` session name now. `cctrl start
  -d <dir>`'s reverse shortcut lookup (`_shortcut_for_dir`) picked the
  alphabetically-first key on a dir collision, and `fm-*` sorts before
  most plain names (`fm-homelab` < `homelab`), so a plain directory launch
  sharing a dir with a manager's own shortcut was silently named — and
  profiled — as that manager. The lookup now excludes `fm-*` keys
  entirely: a dir launch names from the first non-`fm-` match, or the dir
  basename if only `fm-` key(s) match. An explicit `cctrl @fm-<x>` launch
  is unaffected (plan 098).
- `cctrl restart`'s background agent kill no longer uses an untargeted
  `tmux display-message -p '#{pane_pid}'`. With `TMUX` unset (e.g. a test
  harness, or any caller outside a pane) that resolved to the default tmux
  server's *current* session and SIGTERMed an unrelated session's agent — in
  one incident, the session running the test suite itself. The agent pid is
  now resolved synchronously, before the marker is written, from this
  process's own verified ancestry (walking up to the pane process of the
  session `_session_current_name` confirms we're actually inside, requiring
  that pane to be `session-wrapper.sh`); if nothing qualifies, it warns and
  schedules no kill, leaving the marker so the next normal exit still
  restarts. The delayed kill re-checks the pid's parent before firing, to
  guard against pid reuse during the 3s window. The profile-settings orphan
  sweep (`_profile_settings_gc`) now skips entirely when `tmux list-sessions`
  fails (tmux missing, timed out, or a different socket — all of which look
  identical to "session absent" otherwise) and only removes a
  confirmed-absent session's file once it's at least 10 minutes old. The test
  harness now runs every `tmux` call against a private, initially empty
  server (`TMUX_TMPDIR` under a short `/tmp/...` path, since macOS's
  `AF_UNIX` `sun_path` is 104 bytes) and a new guard test
  (`test_tmux_default_server_is_private`) statically fails on any other
  untargeted `tmux display-message` in `cctrl`/`lib/*.sh`. See
  `docs/findings/tmux-untargeted-default-server.md`. (plan 071 phase 5)
- `_display_path` (the `~`-for-`$HOME` display helper used by `cctrl current`,
  `ls`, `profile migrate`, etc.) no longer leaks the REAL process's home
  directory when a caller runs cctrl with a different `$HOME` (every test
  fixture that sandboxes it; also any real invocation where `$HOME` differs
  from the inherited one). The bug: on bash >= 4.x (Homebrew bash 5, first on
  `PATH` on this fleet) an unquoted `~` in a parameter-expansion's
  *replacement* text is itself tilde-expanded against the live `$HOME`,
  rather than kept as a literal character — bash 3.2 doesn't do this, which
  is how it went unnoticed. (plan 071 phase 3)
- `cctrl` no longer aborts silently under bash >= 4.1 (e.g. Homebrew bash 5,
  now first on `PATH` on some hosts). A bare `((x++))` whose old value is 0
  evaluates to 0 and returns exit 1 under `set -e`, so several counters and
  scan loops (the remote-shortcut purpose scan, peer `--as`/`--from` flag
  scans, `session sync-titles`) could abort the whole command silently. The
  install gate's own silent-abort failure mode now has a named test too, so a
  future regression fails loudly instead of looking like host load. (plan 094)
- Codex panes now stop cleanly on a bare `tmux kill-session` or
  `respawn-pane -k`, not only through cctrl's own `kill`/`close`/
  `stop-exact` paths. The session wrapper runs Codex as a waited background
  child so its SIGHUP trap can escalate SIGTERM -> SIGKILL the same way it
  already does for Claude, instead of leaving Codex and the wrapper
  orphaned. (plan 076)
- `peer send --as` now refuses to send when the caller is inside a tmux
  session but its own identity can't be resolved (e.g. a stale or inherited
  `CCTRL_SESSION_NAME`), instead of silently treating "unresolvable" the same
  as "not in tmux at all" and letting the send through. (plan 091)
- The advisory-only git-commit hook's docstring and `cctrl hooks run` help
  text no longer overclaim that it blocks disallowed commands — the wording
  now matches that it only warns; no hook wired through `hooks run` exits 2
  today. (plan 088)
- `session close`/`kill`/`stop-exact` reaper hardening: the process snapshot
  and the kill now resolve the same session id instead of a prefix match in
  one path and an exact match in another; SIGCONT now precedes the delayed
  SIGTERM so a stopped process can act on it; the wrapper's SIGKILL now also
  kills the agent's descendant processes (MCP servers, tool processes); and a
  malformed `CCTRL_WRAPPER_TERM_GRACE` no longer skips signalling the agent.
  (plan 087)
- Fixed a regression from plan 086: `session ls` could show an idle session
  as `unsent-draft` (and autoheal would skip it) when its pane's only visible
  divider was tmux's own titled pane-border-status line. The single-border
  fallback now scopes the composer from the last glyph-start before that
  border, not the first. (plan 093)
- The unsent-draft detector now judges every composer line up to the bottom
  border, not just the first, so a wrapped or multi-line draft — or one that
  starts with placeholder-looking text — is still recognized. A composer
  that can't be found at all (a bash prompt, a pager, a crashed shell) now
  gets its own exit code so autoheal treats it as unverifiable instead of
  guessing. (plan 086)
- Remote `session attach` no longer risks the remote shell re-expanding an
  exact `=NAME` tmux target as a filename glob; the `=` is now escaped in
  the remote command string, not just shell-quoted. A malformed `pane_id`
  read from a launch baseline can no longer target the wrong pane. (plan 085)
- `session prune`/`mark-closed` and the provisional-close path got several
  fail-open corrections found in review: a transcript read or `grep` error
  no longer counts toward "never-prompted" in the destructive-prune
  classifier, a freshly launched session now gets the same 300s startup
  grace against a premature `mark-closed` that snapshot/restore already had,
  and a provisional close now honors the same digest guard a canonical close
  does. (plan 084)
- `session snapshot` (and `session restore --from latest`, and the doctor's
  timer staleness check) now default to `${CCTRL_DATA_DIR:-data}/snapshots`
  instead of always writing the real `data/snapshots`, so a test or script
  that sets `CCTRL_DATA_DIR` but forgets `--dir` can no longer touch the live
  store. The now-redundant static lint enforcing `--dir` on every test call
  is removed. (plan 078)
- Review fixes for plan 074:
  - A failed process snapshot no longer aborts `session kill`, `close` or
    `stop-exact`. The kill proceeds and a warning is printed.
  - Processes that survive the reap are reported as a warning, not an error,
    so `session prune --yes` no longer stops at the first such session.
  - The reap grace defaults to 12 s, longer than the wrapper's 10 s, so an
    agent's shutdown isn't cut short.
  - Start times are read with `LC_ALL=C TZ=UTC0`, so the tmux-server job
    matches them regardless of locale.
- The unsent-draft detector recognises placeholder text only at the start of
  the composer, so a typed draft containing words like "lib/ for" or "for
  commands" is no longer missed. That miss could have let autoheal's `C-u`
  erase the draft. The detector also parses colon SGR sub-parameters
  (`\e[4:3m`) and OSC 8 links ended by ST. If the detector fails, autoheal
  skips the session as `unverifiable-input` instead of treating the composer
  as empty. (plan 073 review)
- Closing a session no longer leaves its wrapper and agent running. On tmux
  hangup, `lib/session-wrapper.sh` stops a Claude agent with SIGTERM and then
  SIGKILL after `CCTRL_WRAPPER_TERM_GRACE` (10 s); before, it waited forever
  on an agent that didn't exit. Codex runs in the foreground and isn't covered
  by the wrapper (follow-up plan 076). `session kill`, `session close`
  (immediate and delayed) and `session stop-exact` record the pane's process
  tree before the kill and make sure it exits: SIGTERM, then SIGKILL after
  `CCTRL_CLOSE_REAP_GRACE` (12 s), matching on start time so a reused pid is
  never signalled. A delayed close of the last session reaps from a detached
  helper, because the tmux server exits with its run-shell job. (plan 074)
- `session ls` no longer reports `unsent-draft` for an empty composer. The
  draft detector reads the pane with escapes (`capture-pane -e`), ignores
  Claude Code's dimmed ghost suggestion (SGR 2) and the reverse-video cursor,
  and judges only the last prompt line (the composer), not submitted messages
  in the transcript above it. Autoheal's draft gate uses the same detector.
  (plan 073)
- A delayed `session close` (`--in N`, or a session closing itself) records
  the end from the tmux-server job that performs the kill, not from a
  background process started by the closing pane. The recorder can no longer
  die with the pane it is closing. If the session id can't be resolved, close
  warns and points to `session mark-closed` instead of skipping silently.
  (plan 070 re-review P3)
- `task resolve-conflicts` fails closed when a live Claude process has no
  readable session file: that process might be running the task, so nothing
  is closed. Claude Code launched through `node` (npm installs) is recognised
  as Claude. (plan 070 re-review P3)
- Snapshot rows for tmux sessions that are not live now carry their
  `launch_flags` too, so a capture taken while restore is only partly done
  still has what restore replays. The metadata index is read once per
  capture. A record owned by the Codex app no longer makes a cctrl record on
  the same dead tmux name ambiguous. (plan 070 re-review P3)
- Snapshot retention never prunes the newest history file by age. Because
  history is now written only on change, the newest file can be old and still
  be the last known state. (plan 070 review P3)
- `task resolve-conflicts` never closes a record whose conversation is running
  anywhere. Before closing it checks command lines and every live Claude
  process's session file, so a conversation resumed with `/resume` or
  relaunched in another pane is no longer closed as `stale-anchor` or
  `superseded-by`. (plan 070 review P2)
- `session kill` and `session close` record a task as `closed` only after the
  tmux kill succeeds. A failed kill leaves the records untouched and exits
  non-zero. A delayed close (`--in N`, or closing from inside the session)
  records the end once that exact tmux session is gone, via a detached waiter,
  instead of before the kill runs. When no record is anchored to the killed
  pane but older records still claim the name, the command says so and points
  to `session mark-closed`. (plan 070 review P2/P3)
- For a tmux name that is not live, which is the normal state after a reboot,
  `session snapshot` no longer lets catalogue order decide which record
  represents it. An ended record never hides the open one. Several open
  records claiming the name make the row `ambiguous-tmux-claim` (not
  restorable), with the others listed in `shadowed_task_ids`. (plan 070 review P1)
- `task resolve-conflicts` closes a Codex record only when the App Server
  confirms the app is not running that task (`confirmed-absence`). An
  `ambiguous` answer is still enough to hand a live pane back to cctrl, the
  same rule as `reconcile-codex`, but never enough to close. (plan 070 D6)
- The first `session snapshot` after a reboot no longer replaces the last good
  `latest.json`. With no tmux session live, the capture still holds surviving
  registry rows, so it slipped past the empty-fleet guard. `session restore`
  would then have started from it by default. A capture with no live session
  now goes to history only when `latest.json` has live sessions;
  `--allow-empty` overrides. (plan 070 D7)
- `task resolve-conflicts` never touches tasks owned by the Codex app. It
  accepts the App Server's `ambiguous` answer (the inventory answered with no
  live app-owner fact) as "the app is not writing", the same rule
  `reconcile-codex` uses. Before this it closed app-owned tasks whose old tmux
  pane was gone, and left live Codex conflicts unresolved even with the App
  Server running. (plan 070 S5)
- The post-spawn health check no longer reports "ready" while Claude Code or
  Codex waits on a startup selector. Covered: Claude's folder-trust and
  external CLAUDE.md import dialogs, Codex's directory trust dialog, and any
  selector footer ("Enter to confirm", "Press enter to continue"). Each is
  reported as `needs-human` with the dialog named. The message says which
  option keeps the session, because the default choice quits or denies. None
  of these dialogs is auto-answered. Peer delivery and dialog detection share
  the same patterns, so messages are no longer pasted into these dialogs.
  (plan 072)
- Relaunching a task in a cctrl terminal after handing it to the Codex app, or
  after it was recorded closed, takes ownership back (`cctrl-reclaim`
  evidence) instead of merging into an ownership `conflict`. A relaunch older
  than the handoff still conflicts. A pane-anchor receipt no longer promotes a
  legacy name-keyed record. That promotion gave an older conversation the live
  pane's anchor, which made two records contradict each other on one pane.
  (plan 070 S4)
- `session kill`, `session close`, and `session stop-exact` record the task as
  `closed`, so `session restore` no longer resurrects sessions ended on
  purpose. `kill --keep-restorable` opts out. The new
  `session mark-closed <name> [--apply]` backfills sessions that ended earlier;
  it is dry-run by default and refuses live names. Closed and archived tasks no
  longer claim their old tmux name, so a session reusing the name is not an
  ownership conflict. (plan 070 S3)
- `session snapshot` no longer grows without bound. On the live fleet a capture
  went from 40 MB to about 100 KB. The changes:
  - Labels are capped at 200 characters, with a hash of the full title.
  - Discovery-only Codex tasks are counted rather than stored.
  - A history file is written only when the restore-relevant `content_digest`
    changes.
  - History is capped by count and bytes.
  - A capture over `CCTRL_SNAPSHOT_MAX_BYTES` (default 5 MB) is refused with
    exit 69 and the existing files are kept. (plan 070 S2)
- `session snapshot` records the conversation actually running in a tmux
  session when several registry records claim the same name. The live
  session's provider id decides; if no record matches it, the row is marked
  `ambiguous-tmux-claim` and is never restorable. Rows it doesn't pick are
  listed in `shadowed_task_ids`. A cctrl/tmux/active record whose pane is gone
  is no longer labelled `already-live`. (plan 070 S1)
- The test suite's "did not touch the real live store" guards ignore
  `data/rate-limits.json` and `data/rate-limits-history.jsonl`. Live Claude
  sessions' statusline hook rewrites them every few seconds, which failed the
  suite whenever any session was active.
- Detached Codex sessions started with `--resume <id>` resume that task instead
  of opening a new one with the id as the first prompt. In-place restarts keep
  Codex `-c` config options and no longer resend the initial prompt.
- Relaunching an existing task under a different tmux session moves its record
  and name index to the new session, so `session ls` no longer shows another
  task's provider, purpose, or state for a reused tmux name.
- The read-only tmux inventory (task list, snapshots) parses sessions on
  tmux 3.7, which prints control-character field separators as `_`; every
  session was previously rejected and snapshots always reported degraded.
- Updating cctrl while it runs is now safe. `cctrl` and the session wrapper
  are each parsed as a single unit that ends in `exit`. A partially written
  file, such as one read during a git checkout, now fails before running
  anything; a cut at a function boundary used to exit 0 silently. A
  long-lived process also no longer executes bytes rewritten into its file
  after launch.
- `start -d` now reports a session ready only once the agent's input prompt is
  on screen, with no numbered selector such as Codex's update prompt. It used
  to report "ready" after 3 seconds of a blank, still-booting pane. An agent
  that exits during startup now fails the launch with its exit status and
  error output instead of printing "detached session started". The session
  wrapper keeps that pane open briefly (`CCTRL_EARLY_EXIT_HOLD_SECONDS`) so
  the error stays readable.
- Deliver long multi-line `session say`, `peer say`, nudge, and inline bodies
  exactly. Pastes now use bracketed paste with LF preserved, so newlines no
  longer reach Claude Code as Enter presses that split and dropped the message
  and swallowed the submit. Paste buffers are unique per invocation, and the
  Claude socket adapter no longer appends a newline to the payload.
- Restore passes the snapshot provider explicitly and refreshes exact Codex
  ownership immediately before each launch, including later restore waves.
- App handoff preserves provider writer-lock files after ownership transfer.
- Secret detection cannot be overridden by a legacy scanner fallback.
- Codex sessions no longer inherit stale Claude model, bridge, recency, or recap
  metadata. Prompted identity discovery cannot silently reuse an unrelated ID.
- Fresh launches save all terminal anchors atomically before provider identity
  is known. Unicode prompts survive detached-command serialization on older Bash.
- Snapshot restore explicitly selects each task's provider and rechecks exact
  Codex ownership before every launch, including after confirmation and wave
  pauses, so a newly app-owned task is not resumed as a second terminal writer.
- App Server proxy initialization uses validated WebSocket framing, with explicit
  legacy JSONL selection. Malformed tmux snapshots no longer imply absence, and
  ambiguous terminal evidence cannot authorize an app-only ownership claim.

### Internal
- Test-only: the three private-socket tests now unlink their own tmux socket
  file after `kill-server` (which doesn't remove it on this host), and a
  guard now catches any test that leaves a stray socket behind. (plan 095)
- Test-only: the "tests didn't touch the real live store" guard now names
  which paths changed on failure instead of reporting a bare pass/fail, and
  tolerates only known registry-churn files, so a flake caused by other live
  fleet sessions on a shared dev machine is distinguishable from a real
  leak. (plan 090)
- Test-only: fixed an intermittent full-suite teardown failure (a non-empty
  `$TMPDIR` at exit) in the `launch-to-app` workflow test; confirmed plan
  082's shared launch-code edits are safe for plain `cctrl start -d` too, not
  only the new compound workflow. (plan 092)

## [Unreleased] - 2026-09-17

### Added
- A deterministic `codex-ownership-matrix` integration group now exercises the
  three supported Codex ownership paths against the versioned lifecycle fixture
  boundary: native app observation, cctrl app-owned creation, cctrl/tmux launch,
  contested-writer refusal, verified release-to-app, provider-neutral fleet
  display, and ownership-aware snapshot restore.

### Changed
- README, CLI help, zsh completions, and the bundled spawn/end/fleet skills now
  share one ownership contract. `--remote unix://` is explicitly a terminal TUI
  transport, not simultaneous desktop-app access; app `+` tasks are observed
  only after creation; and only authorized terminal workers may be restored
  after reboot.

## [Unreleased] - 2026-08-23

Cross-machine messaging, session self-restart, portable hooks, and session
name reconciliation — four features that make the fleet work across machines
and survive config changes without losing conversation context.

### Added
- **Cross-machine peer messaging** (951f45f, 58ac604): `cctrl peer send`
  now routes transparently across machines via SSH. Remote peers appear in
  `cctrl peer ls` with their host label; no special flags needed. Sessions
  launched with `--peer` auto-register the peer MCP server so agents have
  peer tools available (the prior gap that caused agents to fall back to
  Claude Code's local-only SendMessage).
- **Session self-restart** (e09909f): `cctrl restart` lets an agent restart
  itself to pick up config changes (MCP servers, CLAUDE.md, settings, hooks).
  The conversation context is preserved via `--resume`. A new session wrapper
  (`lib/session-wrapper.sh`) runs as the tmux pane process and re-launches the
  agent on restart. Works for both Claude Code and Codex.
- **Portable hook installation** (53994fb): `cctrl hooks run <name>` resolves
  hooks via `$PATH` instead of absolute paths. `cctrl hooks install` writes
  configs for both Claude Code and Codex using portable commands.
  `cctrl hooks doctor` validates the setup. Moving cctrl to a different
  directory no longer breaks hooks.
- **Session name reconciliation** (53a6993): `cctrl rename <session> "label"`
  updates the display name across cctrl metadata, tmux, and Claude Code's
  transcript (syncs to desktop and iOS). `cctrl session reconcile-names`
  detects drift between Claude's UI and cctrl, correcting automatically
  (Claude wins by default; explicit `cctrl rename` wins explicitly).
- **Auto-generated session titles** (b0c1892): sessions started with `-m`
  get short, descriptive titles generated from the initial prompt via a
  local LLM (configurable endpoint) or a heuristic fallback.

### Changed
- AGENTS.md peer contract now documents cross-machine routing and warns
  against using Claude Code's built-in SendMessage/ListAgents for peer
  messaging (those are local-only).
- The `send_message` MCP tool description now mentions cross-machine
  capability.

### Fixed
- Peer MCP server was never registered on `--peer` sessions — agents had no
  peer tools and fell back to Claude Code's local-only messaging (58ac604).
- Stale comment in cross-host peer routing corrected (4ce9f94).

<!-- commits: 53a6993, 53994fb, b0c1892, cb56c55, e09909f, 58ac604, 4ce9f94, 951f45f -->

## [Unreleased] - 2026-08-06

### Added
- **Persisted `conversation_id`** (plan 051): session records now carry a
  `conversation_id` field (Claude's `sessionId` / transcript UUID) and
  `transcript_path`, both surviving process death. Populated at launch time for
  `--resume` launches and by a best-effort background poll for fresh launches.
  `session ls` and `session doctor` refresh the stored value when they observe a
  non-empty live value that differs from the record. Records with no recoverable
  UUID carry `null`.
- `cctrl session backfill-ids [--dry-run] [--apply] [--json]`: backfill
  `conversation_id` on all session records from `--resume`/`-r` UUIDs in the
  record's `launch_command`. Anchored on the flag (never matches bare UUIDs in
  paths). Reports three counts: filled, already-set, unrecoverable. Dry-run is
  the default.
- `_session_update_metadata_field`: read-modify-write of a single field via
  same-dir `mktemp` + `mv` for atomicity. Never creates a partial record.
- `cctrl session snapshot [--dir PATH] [--allow-empty] [--json] [--quiet]`
  captures the live fleet to `data/snapshots/latest.json` plus a timestamped
  history file, with atomic writes, an empty-fleet guard that preserves the
  last good snapshot when the fleet is empty (e.g. at boot), and retention
  pruning (7 days full, then daily up to 90). A `contrib/launchd/` template
  runs it every 5 minutes so the fleet state survives an unplanned power loss.
  `session doctor` warns when the timer is not installed or snapshots are stale.
- `cctrl session restore [--from PATH] [--only PATTERN] [--dry-run] [--limit N]
  [--yes] [--stale-ok] [--force-host] [--json] [--quiet]` reads a fleet
  snapshot and respawns sessions by resuming their conversations (plan 053).
  Human-in-the-loop: waves are operator-released (interactive) or gate-paced
  (`--yes`), never inferred from pane state. Launch configuration (model,
  permission-mode, peer, profile, etc.) is replayed from the snapshot.
  Idempotent: re-run the same command to continue where you left off.

### Fixed
- `_active_session_count` now counts only managed sessions (was counting all tmux
  sessions including unmanaged ones).
- Failed session metadata writes now show a warning on all launches, not just
  `--peer` launches.

## 2026-07-31

Peers became addressable as live agents, not just mailboxes: direct tmux chat by
peer name, a one-call orientation command, atomic reply, and an inline delivery
that no longer dead-ends the message lifecycle. Plus a docs and help-surface
catch-up, and a cost-reporting fix for anyone whose username isn't the author's.

### Added
- `cctrl peer say <peer> [--no-submit] [--force-busy] [--body-file PATH|-]
  [--json] -- <message>` is direct **live tmux chat** addressed by peer name or
  alias — the peer-addressed form of `session say`, sharing all its flags and its
  readiness/modal guard. It never writes `data/messages.jsonl`, never changes
  mailbox status, and never records nudge metadata. The companion
  `cctrl peer session <peer> [--json]` resolves a peer to its backing session
  (`{ok, name, label, session, tmux_target, host, live, status}`) and
  `cctrl peer attach <peer>` attaches to it. A peer whose `.host` is not this
  machine is refused with a `cctrl --host <host> peer …` hint rather than
  auto-SSHing from registry metadata, and human `cctrl peer ls` now shows each
  peer's backing SESSION with live/offline status by default (JSON unchanged).
- `cctrl peer overview [--as NAME] [--json]` is the orientation entry point: one
  call answers who you are, who you can reach, and whether you have unread mail
  (`{queued, delivered_unacked, oldest_queued_age_seconds}`), served from a
  single session enumeration instead of composing `whoami` + `list_peers` +
  `check_messages`. A matching `peer_overview` MCP tool passes through to it, and
  all eight pre-existing peer MCP tool descriptions were rewritten as
  workflow-aware instructions that cross-reference their siblings — no tool names
  changed.
- `cctrl peer reply <message-id> [--as NAME] [--subject TEXT]
  [--body-file PATH|-] [--no-ack] [--json] -- <body>` sends, delivers, and acks
  the original in one command, resolving the recipient from the referenced
  message's `sender` snapshot — so a replying agent never needs the sender's
  address. `cctrl peer send` gained `--deliver` for the same send-then-nudge
  behavior. Both report five named outcomes rather than failing silently:
  `sent-and-nudged` and `sent-and-queued` (exit 0), `send-failed`,
  `sent-but-undelivered`, and `sent-but-deferred` (non-zero). A delivery failure
  never rolls the send back — the message stays queued and the hint says to retry
  **delivery only**, because re-running would duplicate it. `--allow-unknown`
  cannot be combined with `--deliver`. MCP `send_message` now delivers too and
  surfaces the same five states, with only `send-failed` mapping to `ok:false`.
- `cctrl peer help-agent [--as NAME] [--json]` prints the compact agent-facing
  contract: when to `peer say` (live tmux agent, act now), when to `peer send`
  (durable async), and the `peer recv` / `peer ack` loop. A bare invocation gives
  generic guidance and never fails for a missing identity; `--as` or
  `CCTRL_PEER` canonicalizes through the same resolver the mailbox uses and
  tailors the examples. The contract is deliberately **not** auto-injected —
  `cctrl start --peer` adds no prompt text, so an agent gets it only by asking.
- MCP tool `say_peer` (`to`, `body`, optional `submit` defaulting true, optional
  `force_busy`) — the tool-call form of `cctrl peer say`. The body is piped
  through `cctrl peer say --body-file -` so multi-line and trailing-newline
  bodies survive byte-for-byte. It creates no mailbox message and fails rather
  than queueing when the peer has no live local tmux session.
- The peer operating contract now lives in `AGENTS.md` (with a `CLAUDE.md`
  routing pointer), not only in README — agents auto-load the former and not the
  latter.

### Changed
- `cctrl start -d <dir>` adopts a matching shortcut's alias for the session name,
  so `cctrl start -d ~/dev/unstructured-data-portal` and `cctrl start -d @portal`
  produce the identical `TMUX--<device>--portal` name and therefore the identical
  remote-control bridge prefix. On collision the first key by sorted order wins
  (deterministic). A directory with no matching shortcut keeps its repo-folder
  slug, foreground launches are unaffected, and duplicate-name auto-increment
  still runs afterward.
- `cctrl help` now lists the verbs the messaging and maintenance loops actually
  depend on and previously omitted: `peer overview`, `peer check`, `peer recv`,
  `peer reply`, `session say`, `session autoheal`, `session ls --recap`, and
  `start --profile` — the last being the flag the README leads with.
- `cctrl fleet`'s local resource header renders an unmeasurable probe as an
  explicit `n/a` instead of a bare `?`, so "this platform can't measure it" no
  longer reads as "the value is broken". The unit suffix travels with the number
  and is dropped alongside it. The Darwin `sysctl` parsing is unchanged.
- README documents the surface that shipped over the last month: `session
  doctor` / `autoheal` / `prune`, `session ls --recap` and the rich STATE column
  (with a sample regenerated from a fixture fleet rather than hand-written),
  `cctrl fleet`, `cctrl needs-me`, the low-memory launch guard, peer messaging in
  the feature list, and the fact that `ports` and `scan` are plugins rather than
  core commands.

### Fixed
- `cctrl costs` no longer hardcodes one machine's username when naming projects.
  `claude_project_name` matched the literal strings `-Users-<user>--projects-`
  and `-Users-<user>-`, so on any other machine — or any other home directory —
  every Claude project fell through to its raw encoded path. The encoded `$HOME`
  prefix is now derived at runtime, and `codex_project_name` lost its matching
  hardcoded `~/_projects/` special case.
- `cctrl peer deliver <peer> --inline <message-id>` no longer strands the message
  as `queued` forever. Inline delivery previously pasted the raw body with no
  sender context and never transitioned status, so `cctrl peer ack` — which
  rejects queued messages — could never complete the lifecycle. The paste now
  carries a compact envelope (sender label and canonical name, message id,
  optional subject, and ready-to-run `peer reply` and `peer ack` lines) and moves
  the message to `delivered` with a `delivered_at`. Sender reachability is
  resolved at delivery time: live and mailbox-only senders get a reply line, a
  dead or unresolvable one gets `SENDER IS NO LONGER LIVE` and no reply command,
  and a `from == "user"` sender routes the reply out of band. The body still
  arrives byte-for-byte after a `---` separator, and legacy messages carrying only
  a bare `from` fall back to that.
- `cctrl peer say` rejects `--as` and `--from` at the peer-say level with a
  message pointing at `cctrl peer send`, instead of forwarding them to the
  internal `session say` and leaking `Unknown session say flag: --as`. `peer say`
  has no sender identity, so the flags were never meaningful. The flag scan stops
  at `--`, so a message body that mentions `--as` is not misread.
- `peer session`, `peer say`, and `peer attach` report their own failures again.
  The first two called the resolver bare under `set -e`, so an unresolvable,
  remote, or stale peer aborted `cctrl` before the error JSON or message printed;
  `peer attach` returned the exit status of its error-printer (always 0), so a
  non-local or unknown peer printed the hint and exited **successfully**.
  `peer session` also stopped colorizing the name, so `name -> target` is one
  contiguous copyable string.
- `cctrl save`, `cctrl rename`, and `cctrl edit` force profiles to mode `600`.
  There was no `chmod` anywhere in `cctrl`: `save` wrote through a plain shell
  redirect and landed at the ambient umask, commonly `0644`. Profiles routinely
  carry `PORTKEY_API_KEY` and `ANTHROPIC_CUSTOM_HEADERS`, so a live key was
  readable by every local account — for about two and a half months. `rename`
  carried the source mode across with `mv` and `edit` lost the mode to
  write-and-replace editors, so all three write paths needed it.

<!-- commits: a028d2b, d77d4f6, ad314dd, ee048b2, d0464c5, be93bd0, b90d621, 1ec2638, 55de8ee, f7db9ab, d82260b -->

## [Unreleased] - 2026-07-26

Direct session messaging, durable sender identity on peer mail, bundled role
skills, and a cost-reporting correction.

### Added
- `cctrl session say <session> -- "message"` pastes an exact message straight
  into a live tmux session and submits it, without touching peer mailbox state
  — the direct live-chat path alongside `peer send`'s durable async mailbox.
  `--no-submit` skips the Enter, `--body-file PATH|-` sends multi-line bodies,
  and `--json` reports `{ok, session, submitted, status}`. A visible
  Claude/Codex approval modal is a hard stop that `--force-busy` won't override.
- Peer messages now carry a `sender` snapshot (name, label, tmux target, agent,
  host), so you can still tell who wrote a message after the sending session
  has closed — previously `from:` held only an ephemeral tmux name that became
  unresolvable. `peer show` and the inbox render the sender's label; legacy
  messages without the snapshot still display.
- Three bundled skills, invocable from any repo: `cctrl-spawn` (launch a
  managed session properly — runtime choice, detached-create then attach, brief
  seeding, boot verification, resource gate), `cctrl-session-end` (wind a
  session down cleanly: pre-close checklist, harvest what only that session
  knows, then self-close), and `cctrl-fleet-manager` (orchestrate many
  concurrent sessions under a two-mode autonomy model). All are
  environment-agnostic; pair them with a private brief for host specifics.

### Changed
- `cctrl-fleet-manager` doctrine (1.1.0) folds in three operational lessons:
  verification runs in both directions (verify triage claims before writing
  them into a dispatch brief, and write briefs so the receiving agent may
  refuse a wrong order); the brief is the only guardrail, since spawned
  sessions typically run with permissions bypassed, so every prohibition must
  be written in explicitly; and the `unsent-draft` session state carries no
  signal in either direction — only a pane or transcript read confirms whether
  a real draft is sitting in the input line.

### Fixed
- `cctrl` now actually detects an unsent draft in a Claude Code pane. The
  detector anchored on ASCII `>` while Claude Code's input line starts with `❯`
  (U+276F), so it never fired on a real pane — leaving two consumers silently
  inert: `session autoheal`'s draft safety gate ran unguarded (a scheduled
  `C-u` could wipe typed-but-unsent text), and the `unsent-draft` state never
  appeared in `session ls`. An empty input box still never reads as a draft.
- Cost reporting no longer overstates Opus spend by ~3x. The pricing table was
  still on Opus 4.1-era rates ($15/$75 per M tokens); Opus 4.5 through Opus 5
  are all $5/$25, with cache at $6.25/$0.50. Haiku was likewise still on Haiku
  3.5 rates and is now Haiku 4.5 ($1/$5, cache $1.25/$0.10). Because the rate
  keys match on model-name prefix, historical Opus 4.x rows are repriced too.

<!-- commits: 805299d, 42b097f, 943df6a, 8fa8086, 128854b, 1b10a29, e81c290, 9895abb, d7e539e, 7f7cd1e -->

## [Unreleased] - 2026-07-04

Session-title enforcement and a launch-time memory guardrail, both from a
fleet-management incident where friendly names hid the tmux session id and
too many heavy sessions exhausted RAM.

### Added
- `cctrl start` now enforces the tmux session id in every Claude Code pane
  title. The `--name` that reaches the agent is always the resolved tmux
  session id (`TMUX--…`); when a `--purpose`/`-n` description exists the title
  leads with it, e.g. `Plan: reference mstack plans by name (TMUX--ms--mstack)`,
  falling back to the bare id otherwise. The remote-control prefix and
  `session doctor` name-alignment continue to use the bare id.
- A friendly `-n`/`--name` on `cctrl start -d` is now recorded as the session
  **purpose** (shown in `session ls`) instead of leaking as the agent's
  `--name` — it no longer diverges from the tmux session id.
- `cctrl start` checks free memory before launching and refuses (with a clear
  warning, current numbers, and a `-f`/`--force` or `CCTRL_FORCE=1` override)
  when the machine is genuinely low on RAM. It uses the same metric as the
  fleet monitor (macOS `memory_pressure` free percentage); it gates on memory
  only, not session count, and factors swap when free RAM is already low.
- `cctrl fleet` prints a `local: mem …% free · swap …MB used · load … · N
  sessions` line for at-a-glance local health.

### Fixed
- `cctrl peer deliver` no longer silently misroutes a queued message to a
  different session that has taken over the recipient's tmux session name. A
  tmux name doubles as a mailbox address and freed name slots are reused, so a
  resumed or brand-new session can inherit a name and receive mail meant for the
  name's previous occupant — including hard-holds and corrections meant for
  someone else. Delivery, `peer recv`, and `peer inbox` now withhold a message
  whose current occupant was created after the message was sent: it is marked
  `addressee-replaced` (or `addressee-ambiguous` when the timestamps tie or the
  message stamp can't be parsed) and the sender is told, instead of the wrong
  session silently acting on it. Sessions with no recorded creation time (manual
  peers) and already-queued mail are unaffected.
- `cctrl session ls` and `cctrl peer ls` now identify a session's agent by its
  process name rather than scanning the whole command line, so a Claude session
  whose prompt happens to mention `codex` (or a `~/.codex/...` path) is no
  longer mislabeled `codex`. This was not cosmetic: the agent field selects
  which approval-modal pattern `peer deliver` scans for, so a mislabeled Claude
  session could have a delivery nudge pasted into an open modal. The agent
  runtime is now also recorded in session metadata at spawn.
- `cctrl peer deliver` no longer silently defers messages to Claude sessions
  that are emitting normal output. The claude modal-detector grepped the pane
  for `. 1\.` — whose `.` is a regex any-char, not the intended `❯` arrow — so
  it matched any markdown numbered list (which fleet-manager sessions emit
  constantly), plus bare `Do you want`/`Do you trust` prose. It now anchors on
  the modal's highlighted selection line `❯ 1.`, precise for all three Claude
  proceed/trust/permission modals.
- The same guard's codex branch is fixed too. Its markers
  (`Allow command`/`Approve`/`y/N`) were doubly wrong: `Allow command` never
  matched a real Codex modal (the header is ``Allow Codex to run `…` ``), while
  bare `Approve`/`y/N` false-flagged normal prose and shell `[y/N]` prompts.
  Verified against the Codex CLI TUI, it now anchors on real modal text:
  `Allow Codex to …`, the network-access prompt, and the `tell Codex what to do
  differently` option line (Codex modals have no `❯` cursor to key off).

## [Unreleased] - 2026-07-02

Fleet management: accurate session recency, real per-session state, and
triage/repair tooling for running many concurrent agent sessions.

### Added
- `cctrl session ls` now shows an accurate **last-active** time per session,
  sourced from the live Claude transcript instead of tmux terminal activity
  (which went stale when a session was driven remotely or finished quietly).
  Rows sort most-recently-active first.
- `cctrl session ls` now shows a **STATE** column: `working`/`idle`/`shell`,
  plus richer states — `waiting-input`, `blocked-dialog`, `unsent-draft`, and
  `idle-done` — so you can tell at a glance which sessions actually need you.
  (Each detector fails safe to the base state; toggle individual detectors with
  `CCTRL_STATE_DETECT_*`.)
- `cctrl session ls --recap` surfaces each session's one-line recap (what it's
  about) from the transcript's compact-summary; shows `-` when none exists.
- `cctrl session prune` proposes stale and never-used sessions for closing.
  Dry-run by default (`--yes`/`--close` to act); `--older-than 7d` to tune
  staleness. Never-prompted detection is agent-aware (Claude transcripts and
  Codex rollout logs) and never flags a busy session.
- `cctrl fleet` gives one unified view of sessions across all your machines,
  sorted by last-active, with offline hosts marked inline.
- `cctrl session autoheal` repairs dead remote-control bridges, with an opt-in
  `autoheal install` launchd timer. It skips busy sessions and never touches a
  session with an unsent draft.
- `cctrl needs-me` reports only the sessions that *newly* went waiting,
  blocked, or finished since you last looked — ideal for a phone glance.
- `cctrl session doctor --fix` can now **realign** sessions whose tmux and app
  names have drifted, relaunching them with `--resume` so the conversation is
  preserved (skips busy/copy-mode; report-only prints a copy-paste hint).

### Fixed
- Launching a detached session can no longer clobber a live session: index
  assignment now skips any name held by a live tmux session (and reuses freed
  indices instead of sprawling). Previously `cctrl start -d @shortcut` could
  overwrite a running session.

<!-- commits: 8cd755c, 7aada2c, 5a3867d, 9103294, 4dbab80, afc3163, 77f55a2, d1fccb6, b1b5d4f, 5f05bc9 -->
