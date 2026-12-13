# cctrl

A CLI for managing local coding-agent sessions, profiles, costs, and developer environment. The default runtime is configurable, and `cctrl` prompts for an agent when no default is set. Built for power users who run multiple projects, track token spend, and sometimes SSH into their Mac to kick off sessions remotely.

## Find the right documentation

[Documentation by task](docs/README.md) routes to command guidance, agent
contracts, role skills, and investigation findings. For messaging, start with
[peer commands](#peers) or the [agent peer contract](AGENTS.md#peer-messaging);
for provider integration, read the
[Claude/Codex protocol overview](docs/findings/native-agent-messaging-protocols.md).

## What it does

- **Profile switching** — swap between settings configs (API keys, models, hooks, permissions) with one command
- **Session launching** — start Claude Code or Codex with consistent flags, resume previous sessions, jump into projects via named shortcuts, or run detached so it survives SSH disconnect
- **Session health** — provider-specific evidence for per-session STATE (waiting-input, blocked-dialog, unsent-draft, idle-done), plus `session doctor`/`autoheal` to repair Claude remote-control bridges and `session prune` to retire stale sessions
- **Peer messaging** — native Claude/Codex bridge with exact session/thread addresses, correlated replies and handling receipts; plus a durable local mailbox (`peer send`/`check`/`recv`/`ack`/`reply`) for async work, direct live-tmux chat (`peer say`) for a running agent, tmux doorbell nudges, and a stdio MCP bridge so tool-calling agents get the same surface
- **Fleet view** — `cctrl fleet` merges every host's sessions into one recency-sorted list; `cctrl needs-me` reports only what newly needs your attention since the last check
- **Remote hosts** — run any cctrl command on another machine over SSH; start a detached session on your Mac from your phone and auto-attach
- **Usage & cost tracking** — token spend by model/project/day, rate limit monitoring, billing week breakdowns
- **Chrome CDP** — launch Chrome with remote debugging for browser automation workflows
- **Agent status lines** — Claude Code script statusline or Codex TUI footer setup from one command
- **Plugins** — port management (`cctrl ports`) and directory scanning (`cctrl scan`) ship as drop-in plugins, not core commands

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/aberhamm/cctrl/main/install.sh | bash
```

This clones the repo, symlinks the binary to `~/.local/bin`, adds it to your PATH, and sets up zsh completions. Re-run to update.

Or manually:

```bash
git clone https://github.com/aberhamm/cctrl.git ~/.local/share/cctrl
mkdir -p ~/.local/bin
ln -s ~/.local/share/cctrl/cctrl ~/.local/bin/cctrl
```

`~/.local/bin` does not exist on a fresh machine, so create it before symlinking
and make sure it is on your `PATH`.

### Installing from an existing checkout

If you already have this repo cloned (e.g. for development), don't symlink
`~/.local/bin/cctrl` straight into the working tree — an in-progress edit
would break every hook invocation live. Instead:

```bash
bash install/self-install.sh
```

This refuses to run against a dirty tree, builds a release from
`git archive HEAD` (only committed code, nothing uncommitted or untracked),
gates it on syntax checks and the full test suite (`tests/run-tests.sh`),
and only then atomically swaps in `~/.local/lib/cctrl/current` and
`~/.local/bin/cctrl`. `data/`, `costs/`, `profiles/`, and `.active-profile`
are symlinked back to this repo after validation, never copied, so nothing forks.
The test gate runs against isolated staged state rather than the live registry.
Re-run it after pulling or committing changes to update.

**Gate reuse and the suite lock.** The full suite takes about 25 minutes, so
`self-install.sh` does not rerun it on a tree that already passed it on this
host. A green, unfiltered `tests/run-tests.sh` (shell tests plus the Python
tests) on a clean tree records a pass stamp in
`~/.local/state/cctrl/suite-passes/` (override the directory with
`CCTRL_SUITE_STATE_DIR`), keyed on the git tree hash of the tested content, the
host, the bash major.minor and the python major.minor. The installer computes
the same key for the commit it installs. With a matching stamp it runs the
syntax checks and only the smoke subset in `tests/smoke-tests.txt` (the names CI
smoke runs) and prints `gate path = STAMP REUSE`; with no stamp, any mismatch or
a tree it cannot key it runs the full suite and prints `gate path = FULL SUITE`
with the reason. `bash install/self-install.sh --full-gate` (or
`CCTRL_INSTALL_FULL_GATE=1`) forces the full suite. A dirty tree is refused
before any of this. With a stamp from the worker's final-commit run, an install
takes one to three minutes of syntax and smoke checks instead of about 25 minutes.

A full run of `tests/run-tests.sh`, including the install gate, takes a
host-wide lock (`~/.local/state/cctrl/suite.lock/`, holding the pid and start
time) and waits, printing `waiting for suite lock held by PID ... since ...`,
instead of running concurrently with another full run. A lock is stale when its
holder is dead or is alive but not a `run-tests.sh` process; a live holder is
never broken. Filtered runs (`CCTRL_TEST_NAMES`, test names, `CCTRL_TEST_ONLY`)
and `--list` take no lock and write no stamp, so smoke checks never queue.
Workers need no `pgrep` loop before a full run: the lock does the waiting.

Rollback to a
plain symlink into the working tree:

```bash
ln -sf "$(pwd)/cctrl" ~/.local/bin/cctrl
```

#### Pruning old releases

Releases accumulate under `~/.local/lib/cctrl/releases/` and are never removed
by `self-install.sh`, because a long-lived session can still point at an old
release path (its `--mcp-config`, a `--settings` overlay, a running hook).
Prune them by hand:

```bash
cctrl release prune                 # dry run (default): what would go, what is kept and why
cctrl release prune --keep 3        # keep the newest 3 instead of 5
cctrl release prune --apply         # actually delete the listed releases
cctrl release prune --json          # machine-readable report
```

It always keeps the newest N complete releases (default 5, by build time), the
target of `current`, and whatever the launcher points at, and keeps any
release still referenced — found read-only from live process command lines and
open files and cwds (`ps` argv and `lsof` paths only, never environment values), the
registry records of live tmux sessions (records of closed sessions don't pin), per-session `--settings` overlay files,
`~/.local/bin`, and `~/.claude.json` / `~/.claude/settings.json` /
`~/.codex/config.toml` (only release paths are searched for, never printed).

The scan is fail closed (plan 102): a missing or dangling `current`, a `current`
that is not a direct child of `releases/`, `ps`/`lsof` output that does not
contain the tool's own pid, or a missing data or bin directory counts as a scan
error: exit 69 and nothing is deleted, in dry run and `--apply`. (The
`--settings` overlay directory is created on first profile launch, so its
absence just means no overlays.)
Referenced releases are listed as `kept (in use by ...)`. If any scan cannot
complete, every release counts as referenced, nothing is deleted, and the
command exits 69. Each delete must resolve to a direct child of the releases
dir and never follows a symlink; partial (`.tmp-*`, missing `cctrl`/`VERSION`)
and unrecognised entries are reported, not deleted. It is never run
automatically by the installer.

## Profiles

Each profile is a **model + env overlay** (e.g. one routed through an API
gateway, one on your subscription). Shared Claude settings — hooks,
permissions, MCP servers, statusline — live once in `~/.claude/settings.json`;
profiles only carry what differs.

Profiles and your default-profile choice live at `~/.config/cctrl/profiles/`
and `~/.config/cctrl/config.json` (XDG Base Directory spec — override the
root with `XDG_CONFIG_HOME`). This directory is machine-local, not synced
between machines. The repo's `profiles/` dir is a legacy fallback: a name
found in `~/.config/cctrl/profiles/` always wins over a same-named repo
profile. Run `cctrl profile migrate` once per machine to copy repo profiles
into `~/.config/cctrl/profiles/` (`--dry-run` to preview, `--remove-old` to
delete the repo originals afterward — do this on every machine before
`--remove-old` on any one of them, since the repo dir may be livesynced).

The concurrency-safe way to use a profile is to pick it at launch:

```bash
cctrl start --profile work        # launch with work's model + env, this session only
cctrl start --profile personal    # a second window can use a different profile at the same time
cctrl @myapp                       # a shortcut applies its profile the same way
```

`--profile` injects the profile env into the launched process and passes its
model as `--model` (CLI `--model` still wins). It does **not** touch global
state, so two windows can run different profiles simultaneously without conflict.

A launch that has a profile never runs without it. When the profile file (named
with `--profile`, or given by a shortcut or the default) cannot be read or is not
valid, `start`, `start -r` and `cctrl @key` exit `64`, name the profile and start
nothing; `session restore` counts that row as failed, as for a profile that no
longer exists, and restores the others. `--profile none` launches without one.

Every launch is hermetic: before applying the profile overlay (or launching
with none), cctrl scrubs every exported `CLAUDE_*`/`ANTHROPIC_*`/`CLAUDECODE`
env var inherited from your shell or a leaky tmux server env (e.g. a Claude
Desktop leak), so a stray provider var can never silently survive into a
launch that didn't ask for it. `CLAUDE_CONFIG_DIR` is always kept. Keep more
names with a `launchEnvKeep` array in config:

```json
{
  "launchEnvKeep": ["ANTHROPIC_LOG"]
}
```

Set `CCTRL_KEEP_HOST_ENV=1` to skip the scrub entirely for one launch.

Profiles can be agent-aware. Top-level `env` is shared only when an `agents`
block exists; `agents.<agent>.env`, `agents.<agent>.model`, and
`agents.<agent>.args` are selected for the runtime:

```json
{
  "env": {
    "SHARED_VAR": "value"
  },
  "agents": {
    "claude": {
      "model": "sonnet",
      "env": {
        "ANTHROPIC_MODEL": "us.anthropic.claude-sonnet-4-6",
        "CLAUDE_CODE_USE_BEDROCK": "1"
      }
    },
    "codex": {
      "model": "gpt-5.5",
      "reasoningEffort": "high",
      "env": {
        "CODEX_HOME": "/Users/me/.codex-work"
      },
      "args": ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
    }
  }
}
```

Profiles can also override the global agent default. Set `defaultAgent` to
`"claude"` or `"codex"` to choose automatically for that profile, or set it to
`null` to prompt every time that profile is active:

```json
{
  "defaultAgent": null,
  "env": {}
}
```

Shared defaults live in the tracked `data/config.json`. Machine-local defaults
belong in `~/.config/cctrl/config.json` or `data/config.local.json`; later files
override earlier ones, and `data/config.local.json` is ignored by git. Use the
local files for per-machine settings such as `titleEndpoint` and `titleModel` so
they do not sync to other machines:

```json
{
  "titleEndpoint": "http://127.0.0.1:8000/v1",
  "titleModel": "local-title-model"
}
```

Legacy profiles with no `agents` block keep their old Claude behavior: top-level
`env` and `model` apply to Claude. When launching Codex with a legacy profile,
CCTRL ignores the legacy top-level model and env. With an `agents` block,
models come only from `agents.<agent>.model`; an omitted model stays with the
runtime's default. Explicit per-agent model identifiers are passed through
without guessing their provider from the name.

**Provider-prefixed model ids don't move with `model`.** A profile routing through
Bedrock or an API gateway pins full provider ids in `env` (`ANTHROPIC_MODEL`,
`ANTHROPIC_DEFAULT_OPUS_MODEL`, …). These are independent of the top-level `model`
and of each other — bumping one does not bump the rest, and a gateway may not carry
a version the first-party API already has. Verify the id against the gateway before
changing it.

**Profiles are gitignored and machine-local.** `profiles/*.json` is not tracked, so
a profile edit — switching the model, adding an env var — reaches only the machine
you made it on. Pushing does not carry it. To run the same profile elsewhere, copy
the file across (as with `data/hosts.json`, each machine is its own source of
truth).

```bash
cctrl ls                        # list profiles (* = configured default, with auth backend)
cctrl use <profile>             # set defaultProfile in ~/.config/cctrl/config.json
cctrl current                   # show the resolved default, its source file, and live sessions by profile
cctrl save <name>                # capture current Claude model+env as a new agent-aware profile
cctrl diff <profileA> [profileB]  # diff two profiles, or a profile vs the configured default (secrets redacted)
cctrl profile rename <old> <new> # rename a profile (plain `cctrl rename` renames a SESSION, not a profile)
cctrl profile migrate            # one-time: copy repo profiles/ into ~/.config/cctrl/profiles/
cctrl edit <profile>             # open in $EDITOR
```

> `cctrl use` only sets the configured default for future launches that pick
> no explicit/shortcut profile. It never touches `~/.claude/settings.json` or
> any already-running session. For a one-off switch, prefer
> `cctrl start --profile <name>`.

## Sessions

A launch is described by three independent axes:

| Axis | Question | How you set it |
| --- | --- | --- |
| **Location** | which machine runs it? | `--host <alias>` (default: local) |
| **Durability** | does it survive disconnect? | tmux-backed by default; `--foreground` for direct one-offs; `-d` / `--detach` to start detached and return |
| **Agent** | which CLI runs? | `--agent codex`, `--agent claude`, or the configured default |
| **Transport** | how does the terminal agent connect? | Claude remote-control bridge on by default; Codex `--remote` selects TUI transport only and does not grant app ownership |

There's **one launch verb — `start`** — and the flags above pick the behavior. Interactive starts are tmux-backed by default so local and remote agents are durable and addressable. Managing tmux sessions (list/attach/kill) lives under `cctrl session`.

```bash
cctrl start                       # tmux-backed, current dir, configured default or prompt
cctrl start --agent claude        # launch Claude instead of Codex
cctrl --agent claude start        # same, useful with global flags
cctrl start --foreground          # direct one-off launch without tmux
cctrl start --resume              # resume a session (interactive picker)
cctrl start -d -r <id> <dir>      # resume by id: keeps the session's recorded tmux name when free
cctrl start --yolo                # full bypass: Claude bypassPermissions / Codex --yolo
cctrl start --permission-mode bypassPermissions  # also maps to Codex --yolo
cctrl start -m "fix bug"          # launch with an initial prompt
cctrl start --purpose "fix bug"   # store cleanup/review context without sending a prompt
cctrl start --no-bridge           # launch without the phone-control bridge
cctrl start --agent codex --remote unix://  # TUI transport; still one terminal writer
```

`cctrl start` uses `--agent` first, then `CCTRL_AGENT`, then the active profile's `defaultAgent`, then the merged config `defaultAgent` from `data/config.json`, `~/.config/cctrl/config.json`, and `data/config.local.json`. If no agent is selected and the command has a TTY, it prompts with the available agents; non-interactive launches should pass `--agent claude|codex` or configure a default. Multiple detached sessions in the same folder get unique suffixes (e.g. `TMUX--homelab--2`).

### Tmux sessions

By default, `cctrl start` and `cctrl @shortcut` create a **tmux** session and
ask whether to connect when launched from an interactive terminal. This gives
local and remote agents a stable session name and lets them survive SSH
disconnects. Use `--foreground` or `--no-tmux` for quick direct one-offs.

Add `-d` to start the tmux session and return without attaching. No GUI required — just tmux. An explicit detached launch requires an explicit target (a dir or `@shortcut`); defaulting to `$HOME` would drop a full-access agent into `~/.ssh`, `~/.aws`, etc.

A launch whose session ends before the agent starts is reported as failed (exit 1), with or without `-d`. To see what the pane printed, run the same start with `--foreground`.

When a directory launch (`cctrl start -d <dir>`) targets a directory that a configured shortcut points at, the session adopts that shortcut's short alias for its name — so `cctrl start -d ~/dev/my-portal` and `cctrl start -d @portal` produce the identical `TMUX--<device>--portal` name (and therefore the identical `--remote-control` bridge prefix). If several shortcuts point at the same directory, the first match by sorted key wins (deterministic), excluding any `fm-*` (fleet-manager) key — only an explicit `cctrl @fm-<x>` launch gets an `fm-` name. A directory with no matching non-`fm-` shortcut keeps its repo-folder slug (unchanged).

#### Display names for repos (`repo_labels`)

Session lists and the app title a session as `<Repo>: <purpose>`. The repo part is the
shortcut or folder name, title-cased by default (`my-portal` shows as `My Portal`). To
choose your own display names, add a `repo_labels` object to any config layer (the same
files as `defaultAgent`; later layers win, keys merge):

```json
{ "repo_labels": { "my-portal": "Portal", "docs-site": "Docs" } }
```

The key is the slug cctrl would otherwise title-case. cctrl ships no entries.

#### A second tmux server (`tmuxServer`)

cctrl can start new sessions on a named tmux server while existing sessions
stay where they are, on the old default server. Name the **primary** server
with the env var `CCTRL_TMUX_SERVER` or the config key `tmuxServer`:

```bash
export CCTRL_TMUX_SERVER=fleet          # tmux -L fleet
```

```json
{ "tmuxServer": "fleet" }
```

A value containing `/` is a socket path (`tmux -S PATH`); any other value is a
socket name (`tmux -L NAME`). Precedence: the env var, then `tmuxServer` in
`data/config.local.json`, the user config (`~/.config/cctrl/config.json`) and
`data/config.json`. `"tmuxServer": ""` in a higher file switches it off for
that host. Optional `tmuxExtraServers` (or `CCTRL_TMUX_EXTRA_SERVERS`, names
or paths, comma separated) lists more servers that cctrl reads.

With a primary set:

- `cctrl start`, shortcuts, spawns and a restore of a session that is not
  live anywhere create the session on the primary.
- `session ls`, `peer ls/send/whois`, the doorbell, `close`, `kill`,
  `stop-exact`, `snapshot`, `restore`, `doctor` and name-collision checks see
  every server: the primary, the server in `$TMUX`, the default server and
  any extras. A new name must be free on all of them.
- Every targeted action (send-keys, paste, capture, kill) goes to the server
  that actually holds that session. Inside a session, `$TMUX` still picks
  "my own session", on either server.
- `cctrl session servers [--json]` shows the primary, which servers are
  running and the session count on each; the same line ends `session ls`
  and heads `session doctor`.
- cctrl never starts the primary server. If it is not running, every launch
  path refuses with one stderr line (exit 69) saying it must be started from
  Terminal, plus a how-to hint (`tmuxPrimaryStartHint` /
  `CCTRL_TMUX_PRIMARY_START_HINT` override the default). With tmux 3.2+ the
  call also carries tmux's `-N`.
- Placeholder sessions (`tmuxPlaceholderSessions`, default `fleet-anchor`)
  that only keep a server alive are not listed (`session ls`, `task ls`,
  `session doctor`, the `session attach` picker), counted, snapshotted,
  pruned or restored into; `close` and `kill` refuse them unless `--force`.
- A name live on more than one server is refused by `close`/`kill`/`prune`
  and doctor's realign with an error naming the servers, and text sends
  (peer delivery, `session say`, `/rc` repair) send nothing to it;
  self-close stays on the `$TMUX` server.
- `session ls --json` rows and snapshot task rows carry `tmux_server`
  (`fleet`, `default`, or a path). A snapshot row without it means the
  default server, which is how every older snapshot reads.

cctrl never runs `kill-server` and never restarts a server for this.
**Rollback** is unsetting it: remove `tmuxServer` (or unset
`CCTRL_TMUX_SERVER`) and cctrl is plain `tmux` again, byte for byte. While
sessions still run on the named server, `"tmuxServer": "default"` plus
`"tmuxExtraServers": ["fleet"]` sends new sessions back to the default
server and keeps the named one visible until it drains.

For tmux-backed Codex sessions, `cctrl close` treats the terminal owner as
complete and archives the matching Codex app task automatically. Restarts stay
open. A plain Codex exit leaves the app task available; use
`cctrl session archive <name>` when archival is desired after an exit that was
not initiated by `cctrl close`.

New tmux-backed Codex sessions also receive a read-only `runtime_context` MCP
tool. It asks cctrl to verify the live tmux pane and agent process; it does not
trust `$TMUX`, which Codex command sandboxes may intentionally hide. Operators
can inspect the same record with `cctrl session attest <name> --json`.

Detached agent app titles are reconciled to `repo: description (TMUX--...)`.
Claude gets this at launch through its `--name`/remote-control title surface.
Codex has no equivalent title flag, so cctrl resolves the Codex rollout id and
updates the local Codex app state row after the session appears. When Codex
App Server transport is desired for the terminal TUI, opt in explicitly with
`--remote unix://` for one launch
or `CCTRL_CODEX_REMOTE_DEFAULT=unix://` for tmux-backed Codex launches in that
environment. This changes transport, not ownership: it does not let the desktop
app and tmux write the same task simultaneously. `--no-bridge` suppresses that
default. `cctrl rename <session> "new description"` uses the same title path for
live Codex sessions.

For now, tmux is the default Codex control surface. App ownership is explicit.
The following is the canonical decision table for the **three ownership paths**;
CLI help, completions, and bundled skills mirror these same invariants.

| Path | Creation command | Origin | Runtime owner | Control surface | Terminal/SSH disconnect | Host reboot | Safe transition | Unsupported actions |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| cctrl terminal worker | `cctrl start -d --agent codex <dir>` | `cctrl` | `cctrl` / `tmux` | attach to the cctrl tmux session | survives | tmux process stops; provider task remains resumable and only an authorized terminal-worker snapshot may restore it | `cctrl session release-to-app <name> --yes` | a second app writer, app `+` interception, or treating `--remote unix://` as shared control |
| cctrl-launched app task | `cctrl start --agent codex --app-owned <dir>` | `cctrl` | `app` / `app-server` | Codex app | unaffected | provider task is resumable after the app/host returns; cctrl never spawns tmux for it | continue in the app | tmux attach/restore, simultaneous writers, or cctrl overriding omitted app defaults |
| native app task (after first prompt) | press `+` and submit the first prompt in the Codex app | `codex-app` after an authoritative lifecycle signal | app control surface; cctrl records owner/runtime as unknown until an authoritative app snapshot proves `app` / `app-server` | Codex app | unaffected | provider task is resumable after the app/host returns; cctrl never spawns tmux for it | reconcile authoritative app evidence, then observe with `cctrl task ls` after Codex assigns an id | pre-creation interception, granting actions from SQLite discovery alone, tmux attach/restore, or cctrl overriding the app's model/permissions |

`--remote unix://` is only a transport option for a terminal TUI. It is not a
fourth ownership path and never enables simultaneous app and tmux access.

For an opt-in terminal-bootstrap workflow that ends in the app, use:

```bash
cctrl launch-to-app @myapp -n "Investigate the login flow"
cctrl --host studio launch-to-app @myapp --json
cctrl launch-to-app @myapp --keep-terminal-owned
```

`launch-to-app` is not a fourth ownership path and does not change `start` or
`session attach`. It creates the normal detached cctrl/Codex terminal owner,
waits for boot, binds only through that launch's exact provisional launch ID,
repairs the receipt through `recover-terminal-identity` when necessary, and
requires a matching `session attest`. It then delegates to the same
`release-to-app` state machine described below. Cwd, title, prompt, and recency
are never identity proof. `--keep-terminal-owned` performs the exact identity
verification but deliberately skips the handoff.

If any identity, attestation, provider preflight, anchored owner exit, or
postflight check fails, the command does not create a replacement task or claim
app ownership. Its result gives the exact session/launch identity and the safe
recovery action; attach to the retained terminal owner when it is still live.

An intentional app-owned launch can include settings and one first turn:

```bash
cctrl start --agent codex --app-owned @myapp \
  --model gpt-6-astra --reasoning-effort high -m "Investigate the login flow"
```

`--app-owned` creates exactly one task through the connected Codex App Server,
optionally starts one initial turn, records the exact returned provider task id,
and exits without creating tmux or leaving a Codex CLI/TUI writer. Only model,
reasoning effort, cwd, sandbox, and approval settings are normalized; CLI values
override the selected profile and omitted values remain provider defaults.
`--yolo` explicitly means `danger-full-access` plus `never` approval. It is not
inferred. App-owned launch cannot be combined with detach/foreground/resume,
`--remote`, peer/name/purpose options, raw `-c`, or arbitrary passthrough flags.

Use `--json` for the stable launch result, including creation/turn outcomes,
provider task id, connected host, owner/runtime, registry persistence, and the
app-opening hint. An ambiguous timeout is never retried. If task creation
succeeded but registry persistence did not, the result prints an exact
`session recover-app-owned` command for the creation host. Cross-device access
still depends on Codex remote connections and that host being awake; no path
promises two concurrent writers.

A native app `+` task is different: the empty composer has no provider id.
cctrl can register the task only after the first prompt gives Codex an id and
does not intercept its creation. Read-only SQLite discovery keeps owner/runtime
and app-open capability unknown; only a current authoritative app snapshot can
prove `app` / `app-server`. Once a tmux task has been
registered with the app-server, you can instead release that terminal owner and
continue in the ChatGPT/Codex app:

```bash
cctrl session release-to-app TMUX--myapp --yes
cctrl session release-to-app --all --yes
cctrl task ls
cctrl session app-ls
```

`release-to-app` is a one-way writer handoff, not simultaneous access. It
resolves the exact cctrl-launched provider task, verifies the anchored tmux/PID
owner and an app-openable App Server record, shows the provider id for
confirmation, sends one graceful EOF, and waits for that exact owner to end.
Only after a fresh App Server postflight does one digest-guarded registry event
set the owner/runtime to `app`/`app-server` with provider-managed restore. The
provider task id and `origin:cctrl` never change and no replacement task is
created. Provider writer-lock files remain untouched: an app writer may hold
them without exposing the task ID in process arguments. Lock presence alone is
not ownership proof.

If an approval or unsent input keeps the terminal alive, the command reports
`owner-exit-timeout` and leaves cctrl ownership unchanged. Reopen the terminal,
resolve the blocking prompt, exit normally, and retry. If the process exits
after EOF but before the registry commit, run `cctrl session reconcile-codex
--json` and retry the same `release-to-app` target; reconciliation preserves the
provider identity and origin. Once handed off, `cctrl session attach <old-name>`
prints an app-opening hint and will not recreate tmux automatically.

### Recover an idle Codex task stuck open elsewhere

Codex can leave an idle task loaded in the managed remote-control App Server
after its desktop client disconnects. The task may appear as `notLoaded` in an
inventory while the daemon still holds both its rollout and
`~/.codex/thread-writer-locks/<THREAD_ID>.lock`. Do not delete or move a lock
held by a live process, and do not stop the shared daemon to release one task.

First resolve the exact provider task id and inspect both holders:

```bash
THREAD_ID=<exact-provider-task-id>
LOCK="$HOME/.codex/thread-writer-locks/$THREAD_ID.lock"
ROLLOUT=$(find "$HOME/.codex/sessions" -type f -name "*-$THREAD_ID.jsonl" -print -quit)
lsof -nP -- "$LOCK"
test -n "$ROLLOUT" && lsof -nP -- "$ROLLOUT"
```

Proceed only when authoritative App Server evidence says there is no active
turn and the managed App Server owns both files after the client disconnected.
`notLoaded`, title, recency, or lock presence alone are not enough. Then connect
to that same App Server and perform a reversible archive/unarchive cycle:

```bash
python3 - "$THREAD_ID" <<'PY'
import sys

sys.path.insert(0, "lib")
from codex_app_server import AppServerClient, discover_runtime

thread_id = sys.argv[1]
runtime = discover_runtime(override=None)
with AppServerClient(runtime) as client:
    client.initialize()
    client.request("thread/archive", {"threadId": thread_id})
    client.request("thread/unarchive", {"threadId": thread_id})
PY
```

Run this from the cctrl repository. It preserves the chat and returns it to the
normal task list. Verify that `lsof` reports no holder for either file and that
the task is non-archived and `notLoaded`. If the lock file has no process holder
and no provider record or rollout, it is an orphan-lock case instead; use
`cctrl session doctor --fix --yes` and its evidence-gated quarantine flow.

`task ls` is the provider-neutral local catalogue. It shows tmux observations,
cctrl-registered tasks, and discoverable Codex tasks together, but keeps owner,
runtime, lifecycle, and per-action capabilities separate. Its `--json` form is
a versioned schema-v2 envelope with partial-source errors; listing is read-only
apart from creating the durable local host id on first use. `app-ls` is the
Codex filtered view (`--all` adds discovery-only and archived provider rows),
while `session ls` remains the compatibility view for live tmux targets.

`cctrl fleet` federates that same provider-neutral inventory across registered
hosts. Human output shows owner, runtime, origin, and the safe next action.
`fleet --json` remains the compatibility top-level array; `fleet --json-v2`
returns the versioned envelope with per-host schema, capabilities, and inline
partial/offline markers. A remote falls back to legacy `session ls --json` only
when it returns the exact old-client `Unknown command: task` signature. Legacy
rows remain visible with schema version 1 and unknown app ownership; malformed,
timed-out, or partially unavailable providers never masquerade as legacy data.

An optional `chm` object on a host registration replaces that host's cctrl/tmux
inventory with read-only `chm sessions --json` discovery. This is useful for a
native Windows machine that cannot run cctrl. The command is configurable because
Windows OpenSSH may start `cmd.exe` or PowerShell without `chm` on `PATH`:

```json
{
  "workstation": {
    "hostname": "workstation.example",
    "user": "operator",
    "chm": {
      "command": "C:\\Tools\\chm.exe sessions --json",
      "timeout": 10
    }
  },
  "local-processes": {
    "hostname": "localhost",
    "user": "",
    "chm": {
      "local": true,
      "command": "chm sessions --json",
      "timeout": 10
    }
  }
}
```

Remote sources run the command as the final SSH command; quote it for the remote
shell. Local sources split it as a command line without a shell. The timeout is
bounded by fleet's 10-second per-host maximum. Chm rows preserve `status`,
`status_source`, and `confidence`, while every action capability is unsupported
because discovery does not establish tmux control. Chm warnings appear under the
host capability block. An unreachable command, timeout, non-zero exit, invalid
JSON, or unsupported chm schema version marks the overall fleet and that host
`partial`; healthy hosts remain visible.

Host aliases are routing/display labels, not identity. New `host add`
registrations receive an immutable local federation id and an initially null
remote id. Use `cctrl host refresh-identity <alias>` to initialize a legacy
registration and map the remote host's authoritative id when its task inventory
supports one; `cctrl host rename <old> <new>` changes the alias without changing
either id. Fleet listing itself never migrates or rewrites host identity.

Session discovery is best-effort and read-only. Resource checks count tmux's
managed markers without collecting provider telemetry (legacy unmarked sessions
are omitted from that contextual count). Codex rollout correlation uses a single
read-only process with a 2-second limit, at most 10,000 files, 16 MiB total reads,
and 1 MiB per line. `CCTRL_CODEX_LOOKUP_TIMEOUT` can lower that limit (0 disables
rollout lookup). Partial scans and ambiguous matches remain unknown. Fresh
launches require the recorded cwd and, when supplied, the exact initial prompt;
explicit resume IDs retain their identity across older rollouts. Title polling
counts lookup time toward its deadline; an already-started registry/title write
can finish after that deadline. Model labels reflect known leading command
options only; missing or ambiguous model/state/recency evidence is not filled in
from another provider's files or from prompt text.

Fresh terminal launches persist pane/PID/start-time anchors atomically before
provider identity is available. For older provisional receipts missing those
anchors, `cctrl session recover-terminal-identity --launch-id <id> --dry-run --json`
can prove the exact root thread from live process and writable file-descriptor
evidence. It never joins by cwd/title/prompt. Explicit `--apply` repairs only the
local receipt under lock and retains terminal ownership; it does not perform app
handoff. See [the recovery procedure](docs/findings/terminal-receipt-recovery.md)
for evidence requirements, refusal conditions, and separate attestation/release
checks. A lossy historical bootstrap can optionally be checked against an exact
original Codex Desktop completed launch event using `--launch-event-file PATH`
and `--launch-event-id ID`. This narrow path verifies the original invocation,
session output, generation and full live bootstrap using a nonexecuting literal
parser. It never treats replacement characters as wildcards; unsupported launch
forms remain blocked.

### Codex App Server diagnostics

Before enabling app-owned task flows, inspect the installed runtime and the
already-running desktop App Server with:

```bash
cctrl codex capabilities
cctrl codex capabilities --json
```

This is read-only discovery: it connects through `codex app-server proxy`,
upgrades the raw proxy connection to WebSocket, performs
`initialize`/`initialized`, and generates the local protocol schema.
For a known legacy newline-JSON endpoint, explicitly set
`CCTRL_CODEX_APP_SERVER_TRANSPORT=jsonl` (default: `websocket`). Transport
failures never trigger automatic reconnects or request replay.
It never calls `thread/start`, `turn/start`, or any other task-mutating method.
This transport is the desktop daemon connection; it is deliberately distinct
from both a newly spawned standalone `codex app-server --stdio` process and a
terminal TUI started with `codex --remote unix://`.

The JSON output is `codex_capabilities_v1` (`schema_version: 1`). It reports
the selected executable and transport, CLI and connected-server versions,
runtime facts (`userAgent`, `codexHome`, platform, and endpoint), and
`supported`, `unsupported`, or `unknown` for `thread/start`, `thread/read`,
`thread/list`, and `turn/start`. Generated schema counts as evidence only when
the generating CLI version matches the connected server `userAgent`; a
version mismatch is reported as `unknown`.

Runtime discovery checks `CCTRL_CODEX_BIN` (or
`codex.appServerExecutable` in cctrl's merged JSON config), then the validated
managed desktop package under `CODEX_HOME`, then `PATH`, then a validated
platform installation such as the Codex runtime bundled with the
macOS ChatGPT app. This lets GUI hooks with a minimal `PATH` use the bundled
runtime without a user-specific bundle path. Set
`CCTRL_CODEX_APP_SERVER_SOCKET` only when the daemon uses a non-default control
socket. Separate connect, handshake, request, and inactivity deadlines are
available as `--connect-timeout`, `--handshake-timeout`, `--request-timeout`,
and `--inactivity-timeout`.

Stable exit codes:

| Code | Meaning |
| ---: | --- |
| 0 | Connected discovery completed |
| 64 | Invalid usage |
| 65 | Codex runtime missing or invalid |
| 66 | Desktop daemon connection failed/timed out |
| 67 | Initialize handshake failed/timed out |
| 68 | Request deadline expired |
| 69 | Connection inactivity deadline expired |
| 70 | Proxy exited or reached EOF |
| 71 | Malformed, mismatched, or incompatible protocol data |
| 72 | Structured App Server error |
| 73 | Server request lacked an explicit caller callback |
| 74 | Unexpected adapter failure |

```bash
cctrl start ~/dev/myapp           # tmux-backed; prompts to connect in a TTY
cctrl @myapp                      # shortcut launch, also tmux-backed
cctrl @myapp --foreground         # direct launch without tmux

cctrl start -d ~/dev/myapp        # launch detached; prompts with default "no"
cctrl start -d @myapp             # ...or via a saved shortcut
cctrl start -d @myapp --agent codex
cctrl start -d @myapp --purpose "review auth logs"

cctrl session ls                  # list sessions (see below)
cctrl task ls                     # list local tmux + provider tasks and capabilities
cctrl task ls --json              # normalized, versioned provider-neutral inventory
cctrl fleet --json                # compatibility array across all registered hosts
cctrl fleet --json-v2             # versioned task/ownership/capability envelope
cctrl session app-ls              # Codex tasks registered by cctrl
cctrl session app-ls --all        # include discovery-only and archived Codex tasks
cctrl session current --json      # machine-readable identity for the current agent/process
cctrl session attach myapp        # partial names work; full name is TMUX--myapp
cctrl session close TMUX--myapp   # gracefully close a session
cctrl session kill TMUX--myapp    # legacy/manual: kill by mutable name
cctrl session mark-closed TMUX--old          # dry run: records that would be closed
cctrl session mark-closed TMUX--old --apply  # record an already-ended session as closed
```

`session close`, `session kill`, and `session stop-exact` end a session on
purpose. Each records a `closed` lifecycle on the task records anchored to the
session's panes, so `session restore` never brings it back after a reboot.
`session kill --keep-restorable` skips that write.

`cctrl task resolve-conflicts [--apply] [--json]` settles task records whose
tmux claim is contradicted by live evidence. The evidence comes from one pass
over the tmux pane inventory, the process table, Claude's session files, and
Codex App Server ownership. It closes a record whose pane is gone while
another execution holds its tmux name (`stale-anchor`), or whose pane now runs
a different conversation (`superseded-by <id>`). It restores cctrl ownership
when the anchored pane runs exactly that task (`live-owner`). Codex changes
also need App Server evidence that the app is not running the task. A tmux
name with no live session is never touched here: that is restore's job.

It is dry-run by default. `--apply` collects evidence again, writes only the
actions that still hold, and rejects any write whose record changed since the
decision (exit `75`).

Records live in the newest pre-boot snapshot or the newest snapshot are never
closed by it (restore needs them); if snapshot files exist but none is
readable, it refuses (exit `69`).

**Predecessor retire (D10a).** When a launch puts conversation X into tmux
name N and N's pane is proven to run X, cctrl closes every other open record
on this host that still claims N and is provably not running (no process
mentions it, no live session file names it, not live in a protected snapshot,
not owned by the app, Codex needs App Server `confirmed-absence`). Provisional
`launch-*.json` receipts count once they are past the 300 s start-up grace.
Resume launches (`start -r`, `@name -r`, restore replay, realign) trigger it
right after the health check. A fresh Claude launch (no resume flag) triggers it
once the conversation id is learned, the id update is verified and the pane still
names it. A bare `-r` or `-c` launch, and any fresh Codex launch, does
not trigger it (a picker's first session id is not the user's pick). It runs in the background and never changes the
launch's exit code. Every row, applied or skipped, appends a line to
`$XDG_STATE_HOME/cctrl/audit/predecessor-retire.jsonl` (mode 600, ids and names
only). `CCTRL_PREDECESSOR_CLOSE=off` disables it (`sync` waits, for tests);
`CCTRL_PREDECESSOR_WAIT` (default 90 s) and `CCTRL_PREDECESSOR_POLL` (3 s, minimum 1)
bound the wait for proof. A task or launch file that does not parse is skipped and
audited on its own; the other records are still retired. A process that may be a Claude CLI (argv0 `claude`, `.../claude/versions/<v>`,
`ccd-cli/` or `claude-code/`) with no usable session file blocks the close; the
Claude desktop app bundle (`*.app/Contents/`) and plugin workers do not. `cctrl task predecessor-undo [--since ISO] [RECORD...]
[--apply] [--json]` reopens retired task records (dry run by default; refuses
a record something else touched since; provisional receipts are not
undoable). Fallback for one record: `cctrl start -d <cwd> -r <id>`. The
existing backlog of duplicate names is not cleaned automatically: run
`cctrl task resolve-conflicts` as a supervised dry run first.

Closing also makes sure the pane's processes exit. `tmux kill-session` only
hangs up the pty, and an agent that ignores SIGTERM used to keep the wrapper
and agent running after the session was gone. kill, close and stop-exact
record the pane's process tree first. They then send SIGTERM, and SIGKILL
after `CCTRL_CLOSE_REAP_GRACE` seconds (default 12), to processes whose start
time still matches. For Claude panes the wrapper also escalates to SIGKILL
after `CCTRL_WRAPPER_TERM_GRACE` seconds (default 10), which covers a plain
`tmux kill-session` too. Codex runs in the wrapper's foreground, so for Codex
panes only the cctrl paths above clean up. A bare `tmux kill-session` or
`respawn-pane -k` can still leave Codex processes behind (follow-up plan 076).

For sessions that ended before this existed, or were killed outside cctrl, run
`session mark-closed`. It is dry-run by default and refuses a name that is
still live. A closed task also gives up its old tmux name, so a new session
reusing the name is not an ownership conflict.

#### Letting the agent close its own session

`cctrl session current --json` tells an agent exactly what kind of cctrl launch
it is running under, the verified tmux session name if there is one, and whether
`cctrl close` can safely close the current session. `cctrl session close` (alias:
`cctrl close`) run with no arguments only self-closes after cctrl verifies the
caller is actually inside the cctrl tmux session's pane tree. When verified, it
schedules the kill a few seconds out so the calling process can finish its
output before the pane disappears.

```bash
cctrl close                       # inside a session: close it after a 5s grace period
cctrl close --in 15               # longer grace period
cctrl close --now                 # no grace period
cctrl close TMUX--myapp           # close a specific session (immediate from outside)
```

For a Codex session, `cctrl close` also archives its associated app task before
the tmux owner is closed. Use `cctrl session release-to-app <name> --yes` when
the app task should remain available instead.

Sessions not started by cctrl are refused unless you add `--force`. Stale or
inherited tmux-looking environment is refused for no-arg self-close; pass an
explicit session name only when you intentionally want to close another session.
The default grace period is 5 seconds (override per call with `--in`, or
globally with `CCTRL_CLOSE_GRACE`).

#### Talking to a live session directly

`cctrl session say` is the direct way to chat with an agent that is **already
running** in a known tmux session. It pastes the exact message into the session's
pane and presses Enter, the same way you would type into it yourself — no mailbox,
no queue, no delivery state. Reach for it when the session is live and you just
want it to act now; use `cctrl peer send` (below) for durable, async work that
should survive the recipient being away.

```bash
cctrl session say TMUX--myapp -- "run the test suite and report back"
cctrl session say TMUX--myapp --no-submit -- "draft reply, I'll hit enter"
printf 'multi\nline\nbody\n' | cctrl session say TMUX--myapp --body-file -
cctrl session say TMUX--myapp --json -- "status?"   # {ok, session, submitted, status}
```

Before pasting, `say` checks the pane is ready: if a Claude/Codex approval or
trust **modal** is on screen it refuses (`status: busy`, non-zero exit) rather
than injecting keystrokes into a dialog — and `--force-busy` does **not** override
a detected modal. `--force-busy` only permits pasting when the agent (and thus its
readiness) cannot be inferred from the pane. Unknown sessions, empty bodies,
body-file read errors, and tmux paste failures all fail loudly with a non-zero
exit. `session say` never reads or writes the peer mailbox.

When a tmux-backed launch runs in an interactive terminal, `cctrl` asks for a
session purpose before creating the session. Press Enter to accept the inferred
default, usually the initial `-m` prompt, shortcut name, or project folder. The
purpose is stored as local metadata for `cctrl session ls` and future cleanup
commands; it is not sent to Claude or Codex unless you also pass it as
`-m/--message`.

**Requires:** tmux (`brew install tmux`)

Detached sessions use segmented names so tmux, remote hosts, and Claude Code
display/bridge names line up:

```text
TMUX--myapp              # local detached session
TMUX--studio--myapp      # detached session launched with --host studio
```

The device segment (`studio` above) comes from the first of these that is set:

1. `CCTRL_HOST_PREFIX`: the `--host` alias a remote launch runs under.
2. `CCTRL_DEVICE_TAG`: an explicit per-machine tag, e.g. `export CCTRL_DEVICE_TAG=laptop`
   in a shell file that SSH commands read too (such as `~/.zshenv`).
3. `hosts.json`: the alias whose `hostname` is this machine (not a loopback
   entry; the first alias in sorted order if several match).
4. A generic hostname pattern: `ms`/`ms-*` gives `ms`; `macbook-pro`, `mbp`
   and `mbp-*` give `mbp`.
5. None: the name has no device segment (`TMUX--myapp`).

A tag is a letter or digit, then letters, digits or single dashes, at most 32
characters. An invalid `CCTRL_DEVICE_TAG` is ignored with a warning and the
next source is used; an invalid `hosts.json` alias is skipped.

`cctrl session ls` is self-describing. There is no header row — a legend line
explains the two markers, and each row reads left to right as: `✦` (cctrl
spawned it), session name, agent and model (or `shell (zsh)`), working
directory, **STATE**, attached/detached, time since last active, `rc` (the
remote-control bridge), and the session purpose. Rows are sorted by
last-active, most recent first. Anything unmeasurable renders `-` rather than
guessing.

`rc` is one shared classifier across `session ls`, `session doctor`, and
autoheal:
- `live` / `dead` — bridge established / not (subscription backend, or a
  session with no recorded profile at all).
- `off` — launched with `--no-bridge`.
- `na` — the session's profile uses a non-subscription backend (Bedrock,
  Vertex, Foundry, a direct API key); the remote-control bridge can't
  authenticate there, so `cctrl` skips it at launch unless the profile sets
  `"bridge": true`. Only `dead` bridges are ever repaired — `na` is never
  touched by `doctor --fix` or autoheal.
- `na-inferred` — a pre-plan-071 session (no `profile` recorded) with no
  bridge, where the claude process's own env shows a non-subscription
  provider var. Inferred, not repaired.
- `unknown` — a pre-plan-071 session with no bridge, where that env read
  itself couldn't be confirmed. Skipped, fail-safe.
- `-` — not a claude session.

```
$ cctrl session ls
✦ = cctrl-managed · rc = remote-control bridge (live/dead/off/na/na-inferred/unknown). Repair: cctrl session doctor --fix
✦ TMUX--homelab   claude (opus-5)    ~/dev/homelab                  working        detached  4m     live  deploy-poll flake
✦ TMUX--api       claude (sonnet-4-6) ~/dev/api                      idle           detached  3h     live  rate-limit middleware
  scratch         shell (zsh)        ~/tmp                          -              attached  -      -
```

STATE is richer than attached/detached. Beyond the base activity states
(`working`, `idle`, `shell`) it surfaces the ones worth acting on:
`waiting-input`, `blocked-dialog` (an approval or trust modal is up),
`unsent-draft` (text is sitting in the input line, unsubmitted), and
`idle-done` (finished its turn). Every detector fails safe — an ambiguous
signal falls back to the base state instead of asserting something false.

```bash
cctrl session ls --json           # machine-readable; adds execution_id, session_id, last_active, bridge, peer
cctrl session ls --recap          # add a one-line recap per session
```

`session_id` remains the Claude/Codex conversation identity. Automation that
needs to terminate the currently listed tmux process must instead carry the
opaque `execution_id` from that same row into `stop-exact`:

```bash
row="$(cctrl session ls --json | jq -c '.[] | select(.name=="TMUX--api")')"
name="$(jq -r .name <<< "$row")"
execution_id="$(jq -r .execution_id <<< "$row")"
cctrl session stop-exact "$name" --execution-id "$execution_id" --json
# {"ok":true,"status":"stopped",...}
```

The identity binds a random tmux-server guard plus tmux's immutable server PID,
server start time, and native session ID. `stop-exact` rechecks all four in the
same tmux command that performs the kill, and kills by native ID rather than by
name. A stale identity therefore cannot stop a same-name replacement, including
after a tmux server restart or restoration of the previous guard option.
Missing, malformed, unsupported, stale, and name-mismatched identities fail
closed with `ok:false`; no session is terminated. If cctrl cannot establish the
identity contract, `execution_id` is `null` and the row is not safely stoppable.
The legacy `session kill <name>` command remains available for interactive
compatibility, but automation should not use it.

`--recap` appends a compact summary of what each session was last doing, read
from the transcript's compact-summary entry. It costs a bounded transcript read
per session, so it is opt-in; sessions with no summary show `-`, and the JSON
`recap` key is absent entirely without the flag.

#### Keeping the fleet healthy

Three maintenance verbs, in increasing order of how much they touch:

```bash
cctrl session doctor                # audit remote-control bridges (read-only)
cctrl session doctor --fix          # repair them (--yes to skip prompts, --json)
cctrl session autoheal --dry-run    # show which dead bridges would be repaired
cctrl session autoheal              # repair them unattended
cctrl session prune                 # propose stale / never-prompted sessions
cctrl session prune --older-than 24h --yes   # ...and close them
```

`session doctor` classifies each Claude session's remote-control bridge as
`live`, `dead`, or `off`, and flags sessions whose bridge prefix has drifted out
of alignment with the tmux session name. `--fix` repairs what it can.

`--fix` realigns such a session by closing it and resuming the conversation with
its last launch's profile; a recorded `--profile none` stays `none`. What can be
checked is checked before the close: the folder, the shortcut, the profile (also
the one a shortcut or the default would give), the MCP mode, the role, the peer
name and free memory. If the relaunch would be refused, the session is left running and
unchanged, the reason and the next step go to stderr, and `--fix` exits 1 after
the other sessions were handled. `--json` carries the reason in `realign_blocked`.
A relaunch that still fails after the close also makes `--fix` exit 1; stderr and
`realign_hint` then give the command that brings the session back.

`session autoheal` is the unattended form: it repairs cleanly-dead bridges and
refuses to touch anything ambiguous. It skips a session that is busy, in copy
mode, or has an unsent draft sitting in its input line, because repairing means
relaunching and that would discard the draft. `cctrl session autoheal install
[--interval SECONDS]` registers a per-user launchd timer to run it periodically;
`uninstall` removes it. Nothing is installed automatically.

`session prune` proposes two kinds of candidate: sessions idle longer than the
staleness threshold (default 72h) and **never-prompted** ones that were launched
but never given a user turn. It is a dry run until `--yes`, always excludes the
session you are calling from, and excludes attached sessions unless you pass
`--force`.

#### Fleet snapshots

`cctrl session snapshot` captures the local provider-neutral task catalogue to
a schema-v2 JSON file. Every row keeps its provider identity, durable host id,
origin, runtime, control owner, lifecycle, restore strategy, launch/registration
provenance, lineage, and an informational recovery disposition. Native Codex
app tasks and tasks released to the app are retained as provider-managed
references; snapshotting never starts, resumes, opens, or archives them. A
launchd timer can run the capture every 5 minutes.

Snapshots stay small (about 100–160 KB for ~3,000 known tasks):

- Labels and purposes are capped at 200 characters. A cut label carries
  `display_label_sha256` of the full text.
- Discovery-only tasks that restore can never act on are counted in
  `omitted_task_references` rather than stored. These are tasks with no cctrl
  provenance, no tmux session, and unknown owner and runtime.
  `catalogue_task_count` is the full catalogue size.
- When several registry records claim one tmux session, the live session's
  provider id picks the row. Others are listed in `shadowed_task_ids`; if none
  matches, the row is `ambiguous-tmux-claim` and never restorable.
- A capture larger than `CCTRL_SNAPSHOT_MAX_BYTES` (default 5 MB) is refused
  with exit `69`, and the existing files are kept.

```bash
cctrl session snapshot                # write data/snapshots/latest.json
cctrl session snapshot --json         # also print the snapshot to stdout
cctrl session snapshot --dir /tmp/s   # custom snapshot directory
```

Snapshots are written atomically (same-dir `mktemp` + `mv`) and carry a capture
quality gate. Registry, tmux, process, and—when Codex rows exist—provider
inventory must all be readable before either history or `latest.json` is
replaced. A failed source exits `69` and preserves both files byte-for-byte;
`--allow-empty` does not bypass source failure. For a healthy, truly empty
capture, the existing empty-fleet guard remains and `--allow-empty` overrides
only that guard. `task_reference_count` and `restore_candidate_count` are
reported separately.

**History and retention:** `latest.json` is rewritten on every run. A
timestamped history file is written only when `content_digest` changes. That
digest covers just the fields restore uses, so timestamps and activity alone
never add history.

Retention rules:
- Every history file younger than 7 days is kept.
- Between 7 and 90 days old, only the first file of each UTC day is kept.
- History is then capped at `CCTRL_SNAPSHOT_HISTORY_MAX` files (default 200)
  and `CCTRL_SNAPSHOT_HISTORY_MAX_BYTES` (default 100 MB), removing the oldest
  first.
- The newest history file and `latest.json` are never removed.

After a reboot no tmux session is live, but registry rows survive. A capture
with no live session therefore never replaces a `latest.json` that had live
sessions; it is kept in history only, so `session restore` still starts from
the pre-reboot fleet. `--allow-empty` overrides this.

**Timer install** (per-user LaunchAgent, not installed automatically):

```bash
# Fill in placeholders
sed "s|@CCTRL_BIN@|$(which cctrl)|; s|@HOME@|$HOME|" \
    contrib/launchd/com.cctrl.session-snapshot.plist.template \
    > ~/Library/LaunchAgents/com.cctrl.session-snapshot.plist

# Load it
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.cctrl.session-snapshot.plist
```

#### Session restore

`cctrl session restore` reads schema-v1 or schema-v2 snapshots, then recomputes
every disposition from current exact-identity evidence before it can spawn
anything. Snapshot recovery actions are only hints. Registry plus tmux/process
evidence is mandatory for Claude; Codex additionally requires a complete App
Server ownership pass. App ownership overrides a stale pre-handoff snapshot,
contradictions are conflicts, and absent/ambiguous evidence fails closed.

```bash
cctrl session restore --dry-run          # show the plan; spawn nothing
cctrl session restore --yes              # run non-interactively (required for no TTY)
cctrl session restore --only homelab     # filter by name/label/purpose/cwd
cctrl session restore --only-exact web    # one whole session name (not web--2); repeatable
cctrl session restore --from <path>      # use a specific snapshot file
cctrl session restore --from pre-boot     # the newest complete snapshot with live sessions taken before this boot
cctrl session restore --limit 4          # cap spawns in this invocation
```

**Resume the conversation; never replay `initial_prompt`.** A spawn requires
the closed schema-v2 predicate: exact provider id and durable host id,
`cctrl` origin, both cctrl registration and launch provenance, cctrl/tmux
ownership, `tmux-resume`, a supported provider resume identity, a resumable
lifecycle, one unique current catalogue row, and no stronger live or conflict
evidence. Names, titles, cwd, tmux-looking strings, and `cctrl_managed:true`
never authorize restore. `--force-host` bypasses only an envelope hostname for
inspection; it cannot make a foreign durable-host row eligible.

The host check compares the snapshot's durable host id with this machine's, so
`CCTRL_HOST_PREFIX` does not cause a false refusal; a snapshot from a different
host exits `64`. Without a terminal and without `--yes`, restore launches
nothing and exits **78**; the first stderr line is
`cctrl: needs-user-decision: restore-confirmation`, followed by the reason. A
caller that gets 78 must ask the human, then re-run with `--yes`.

**Rows are judged one at a time.** A row with a conflict, a duplicate or absent
catalogue identity, a foreign host id or an ambiguous tmux claim is skipped on
its own; every other row still restores, and the exit code is chosen after all
rows were attempted. Only evidence no row can be judged without (the process
table, a mandatory registry/tmux source, the `data/host-id` file) stops the run
before anything launches. Before the usual checks, a row is already live when a
`claude`/`codex` process carries its id as a whole argv token after
`--resume`/`-r`/`--session-id` (or `codex resume <id>`), or when the current
catalogue shows the same task live under another tmux name. A conversation
resumed through the picker (`claude --resume` with no id) is found through
`<claude config dir>/sessions/<pid>.json` (`sessionId`), for the default config
dir and every `claude_config_dir` a launch record names. A live bare `--resume`
whose conversation cannot be read that way is an unidentified claude: any row
in its working directory that would otherwise be restored is skipped as
`ambiguous` (exit 75) rather than launched beside it, and the reason names the
pid. Session files are read for every live pid whose `procStart` matches
`LC_ALL=C TZ=UTC ps -o lstart=` (a stale or reused-pid file is ignored), whatever
the process is called. Bare means `-c`/`--continue`, `--resume` with no value, or
`--resume <value>` where the value is neither a UUID nor a conversation id the
snapshot or catalogue knows (a picker search term); `node .../cli.js --resume`
counts. Working directories are compared as real paths. A live fleet manager whose record is conflicted
is reported already live only when its id is in argv or in such a session file
or the catalogue; otherwise the row is skipped as a conflict (75), never
launched. `--only` limits which rows count toward the exit code.
`--only PATTERN` is a case-insensitive substring match on name, label, purpose
and cwd. `--only-exact NAME` is stricter: it matches a row only when NAME equals
(case-sensitive) the row's full tmux session name, or that name without its
`TMUX--` or `TMUX--<tag>--` prefix, where `<tag>` is this host's device tag or a
tag cctrl knows (`ms`, `mbp`, a `hosts.json` alias); any other first segment is
part of the name. A `--2` sequence suffix is part of the name,
so `web` does not match `TMUX--ms--web--2`; a bare name that fits rows of several
known host tags selects all of them (use the full name to pick one). Both flags are
repeatable and together they are a union. An `--only-exact` NAME that matches no
row refuses the whole run: exit `64`, nothing launched, the name is listed on
stderr (and as `error` under `--json`). When the run ends with rows still deferred
(live ceiling, `--limit` or the total timeout), the summary lists their names and
how to restore them with `--only-exact`. When no row
needs a launch (every row already live or skipped), restore prints "Nothing to
restore" and exits 0 (75 if a row needs attention) with no confirmation, no
terminal and no memory gate. Restore reads the durable host id and never
creates one (`data/host-id` missing: exit 69).

| Exit | Meaning |
|---|---|
| `0` | complete: every candidate restored or already live, nothing skipped for a conflict or ambiguity, nothing left deferred |
| `1` | at least one launch failed twice (the other rows were still attempted), or the live session count could not be read mid-run (stopped, fail closed), or a memory refusal before the first launch outside `--boot` |
| `75` | partial: finished, but a row was skipped as conflict or ambiguous, a row is still deferred (live ceiling, `--limit` or the total timeout), or the fleet manager did not come up; also `outcome: locked`: another restore holds the lock and nothing launched. Read `outcome` |
| `69` | mandatory evidence unavailable, the primary tmux server is down, no usable pre-boot snapshot (none within `CCTRL_RESTORE_BOOT_MAX_AGE`), or no `data/host-id`; nothing launched |
| `64` | invalid input, schema, stale snapshot or host mismatch |
| `78` | needs `--yes` and there is no terminal |

`--json` prints one document at the end: `ok`, `outcome`
(`complete|partial|failed|locked|refused|dry-run`; `background` for a detached start), `exit_code`, `run_id`, `boot_id`, `source_snapshot`
(`path`, `generated_at`, `content_digest`, `live_count`, `selection`, `why`),
`plan` (the planner rows; `attention` is `conflict` or `ambiguous` on a row a
human should look at), `results` (one entry per plan row: `result` is
`restored|already-live|skipped|deferred|failed`, plus `planned` in a dry run),
`result_counts`, `gates` (one entry per resource gate sample: `load1`,
`compressed_pct`, `swapins_per_s`, `mem_free_pct`, `verdict`, `reason`), `fm`
(the fleet manager row: `result`, `health_status`, `waited_s`) and
`global_errors`. Read `outcome`, not only the exit code: `75` means partial or
locked.

`--from pre-boot` picks the newest of `latest.json` and the history files that
was captured before this boot (`kern.boottime`), has live sessions, is a complete
capture, belongs to this host and is at most `CCTRL_RESTORE_BOOT_MAX_AGE` seconds
old (default 7 days); none qualifies: exit 69 with the reason for each file.
That keeps a capture taken after the boot (one session, or none live) from
becoming the restore source.

**Resuming by id keeps the recorded tmux name (D10b).** `cctrl start -d -r <id>`
(also `--resume=<id>`, `-r=<id>` and `cctrl @key -r <id>`) reuses the tmux name
the conversation's record holds, checked exact-match (`=NAME`), when that name is
free. If the conversation is already live in ANY session (a live session whose pane
is the recorded pane, or whose index entry resolves to the record AND whose name is
the one the conversation was last launched into; a record with no cctrl-launch
evidence falls back to the index entry alone) the launch
refuses with exit 65 and an attach hint, so there is never a second writer. Known
residual: if the conversation exited and a session made outside cctrl then took the
name it was last launched into, that session is taken for the conversation and the
resume refuses until a cctrl launch rewrites the index for that name. If another session holds the name, the launch
takes the next free `--N` of the recorded base, as restore does. The recorded
name is declined (derived name, one dim stderr reason) for an archived or
app-owned record, another device tag or host, a placeholder name, a different
cwd, or, for a repo orchestrator, a name outside the `orch-<repo>` family; fleet
managers keep their `fleet-<runtime>` name. The launch receipt
(`CCTRL_LAUNCH_RECEIPT_FILE`) gains `name_source` (`recorded`,
`recorded-suffixed`, `derived`, `pinned`). Once the session runs, the record's
tmux name follows it, so the next resume starts from the latest name (unless it
changes the role family, which gives a new name). A bare `--resume` (picker) cannot know the record, so it prints a hint and is otherwise
unchanged. `CCTRL_RESUME_KEEP_NAME=0` turns the whole behaviour off. A failed `tmux new-session` no longer deletes the
resumed conversation's task record.

**The record holds the conversation's last launch.** A resume replaces the
recorded profile (with its billing and profile file), model, launch command
(permission mode, sandbox, `--no-bridge`), MCP mode and folder with what it
really launched with, so a later `session restore` or `session doctor --fix`
comes back the same way. This also holds for a resume WITHOUT `--profile`: it
runs with the shortcut's or the default profile, or none, not with the one of
the earlier launch, and that is what is recorded. Pass `--profile` again to stay
on a profile that is not your default. The peer name changes only when a launch
gives `--peer`; the label and role keep their own rules. A resume that is
refused, that tmux cannot start, or whose agent exits during startup leaves all
of these as they were: it takes back only what it wrote itself, and nothing once
another launch of the conversation has recorded itself. Two limits: a launcher
that is killed after it wrote the record and before tmux starts leaves its
settings there, and when two launches of one conversation overlap and both fail,
the record can end with the settings of the first of them.

**A replay never starts with more permissions than the last launch had.** Codex
sandbox and approval are read in every form (`-s X`, `-sX`, `--sandbox=X`,
`-a X`, `--ask-for-approval X`, `--full-auto`, `-c sandbox_mode=X`,
`-c approval_policy=X`); next to `--yolo`, or when two values are given, the
stricter one is replayed. Claude's `--permission-mode` is read in both forms.
When the last launch had a limit that a replay cannot repeat (Codex
`-c sandbox_workspace_write.*` or `-p NAME`, Claude `--disallowedTools`,
`--tools` or `--settings`, an unreadable launch command), `session restore` uses
`--sandbox read-only` (with the given approval policy, else `untrusted`) or
`--permission-mode plan` and says so on stderr; `session doctor --fix` does the
same for Claude.

**A fork is a new conversation.** `cctrl start -d -r <id> --fork-session` gets a
record of its own, with `<id>` in `lineage.forked_from_id`, and leaves the record
of `<id>` unchanged. It takes neither the label, the role nor the tmux name
recorded there; pass `-n` and `--role` if you want them.

Several open records can claim one tmux name that is not live (a resume leaves
its predecessor open). `session snapshot` now settles that when the evidence is
clear: the claim with the newest transcript activity wins if it leads the next by
`--tie-margin` (120 s) and the claims share a cwd, and the row carries
`tie_break` evidence and lists the losers in `shadowed_task_ids`. Thin evidence
(no transcript, a close race, different cwds) falls back to the pane start
times cctrl stored at launch: when every claim has one for this name, the newest
pane held the name last and its conversation is chosen, unless another one was
active later. Otherwise the row stays `unknown`.
Restore skips a name whose losing sibling is running.

Separately, `cctrl start -r <id>` and `cctrl @name -r <id>` run from inside a
session with no terminal (an agent's Bash tool) never run the agent inline in
the caller's pane: they print a note and start detached. Pass `--foreground` to
force inline.

Schema-v1 remains readable through a conservative adapter. Legacy Codex rows
are always insufficient evidence. A legacy Claude row can become a candidate
only when it was managed, has a nonempty conversation id, an absolute cwd, and
matching host; it still needs the same unique current-identity evidence at
restore time.

Dry-run, JSON, and human output use the same planner and report `restore`,
`provider-managed`, `already-live`, `conflict`, `unknown`, or
`insufficient-evidence` for each task. Exit `0` means the plan/execution was
complete (including honest provider-managed skips), `64` means invalid input or
schema, `69` means mandatory evidence was unavailable or absent, `75` means
ownership conflict/stale evidence, and `1` means an internal or launch failure.

**Waves and the resource gate.** Rows launch in waves of
`CCTRL_RESTORE_WAVE_SIZE` (default 2) while the live cctrl sessions stay under
`CCTRL_RESTORE_MAX_ACTIVE` (default 20, re-read from a fresh catalogue before
every wave, counting sessions this run launched that the catalogue does not
show yet). A row past the ceiling stays queued for a later wave; it is deferred
only when the run ends (the total timeout) with it still queued, and that exit
is 75. Before every wave the gates must pass, sampled twice
`CCTRL_RESTORE_GATE_SAMPLE` (5) seconds apart: 1-minute load
<= `CCTRL_RESTORE_MAX_LOAD1` (40); compressed memory <= 
`CCTRL_RESTORE_MAX_COMPRESSED_PCT` (15) % of RAM, or not growing; swap-ins (pages)
<= `CCTRL_RESTORE_MAX_SWAPINS_PER_S` (50) per second; and the `cctrl start`
memory rule (`_res_pressure_reason`). A gate that trips holds the run and
re-samples every `CCTRL_RESTORE_GATE_POLL` (30) seconds, logging the number that
tripped; it never gives up on its own. An unreadable metric does not hold. A
pause of `CCTRL_RESTORE_WAVE_PAUSE` (default 30 s) separates waves.
`CCTRL_RESTORE_TIMEOUT` caps the whole run (default 2700 s with `--boot`, 900 s
otherwise so an interactive run never waits for ever; `0` means no cap). A launch that fails is retried once at the end of the queue
(`CCTRL_RESTORE_MAX_ATTEMPTS`, 2). Outside `--boot`, memory pressure before the
first launch is refused (exit 1) as `cctrl start` would. Test seams:
`CCTRL_FAKE_LOAD1[_FILE]`, `CCTRL_FAKE_COMPRESSED_PCT[_FILE]`,
`CCTRL_FAKE_SWAPINS[_FILE]`.

**Restore after the tmux server died (`--after-server-death`).** A tmux server
can die while the machine stays up (a crash, a stray kill); `--boot` does not
cover that, because the boot id is unchanged. Snapshots now record each tmux
server's identity (`boot_id`, and per server its label, pid, start time and
process start; additive fields, schema stays 2) and, when a server's identity
changes, the previous `latest.json` is kept under `snapshots/deaths/` (a newer
list replaces an earlier copy until a restore has started from it; the newest 5
are kept, and a copy whose restore has not finished is never pruned).
`cctrl session restore --after-server-death [--server LABEL] [--death KEY]`
only LISTS by default and launches nothing. It proves the server died (same
boot id; the old pid and start absent from a successful process-table read; the
same label answering with a different, later server), picks the newest complete
snapshot that carries the dead server's identity and was taken before the new
server started, and shows the rows that were live in it under that server's
label (a row without a server label is shown as "server unknown" and cannot be
launched). cctrl cannot tell a session closed by hand after the last snapshot
(between it and the server's death) from one that died with the server, so nothing is
pre-selected and there is no bulk option: a launch needs `--only-exact NAME`
for each session and `--plan DIGEST` from a list at most 60 minutes old (the
digest changes when anything the list showed changes). A name that matches no
row or more than one row refuses the whole launch (exit 64). Sessions recorded
as closed, archived or released, and sessions touched after the server died
(a changed launch record, Claude transcript or Codex rollout), are never
launched. When that evidence is missing or cannot be read (no launch record, no
transcript or rollout, a compressed rollout, an unreadable folder), the session
is refused too: unknown counts as touched. A snapshot more than 15 minutes older than the new
server needs `--accept-gap MINUTES` (at least the gap); more than 24 hours is
refused. A host with tmux routing off is not
supported: nothing is launchable there. Refused flags: `--only --yes --rerun --boot --from --stale-ok
--force-host`. Exit codes: 64 refused (a reboot, a server that never died, a
stale digest); 69 the evidence is unavailable, the old server may still be
running, or the new server is not up (cctrl never starts it); 75 partial or
another restore holds the lock; 78 needs a decision and there is no terminal.
Limits: at most 20 sessions (never more than were live at death), waves of 2
with the boot restore's load, memory and swap gates, where an unreadable metric
holds the wave; a hold of 10 minutes or a total of 45 minutes stops the run, and
a reached session cap stops it at once (exit 75; the rows that never started
stay listed); one
attempt per row; a row whose launch started but whose outcome is unknown is
never retried. Another restore in the last 6 hours needs `--again` (cap 10, one
session per wave); a third is refused. If the tmux server changes during the
run it stops with outcome `server-died-again`. Inside a session a launch needs
`--background`. Test seams: `CCTRL_FAKE_SERVER_IDENTITY_FILE`,
`CCTRL_FAKE_SERVER_IDENTITY_AFTER_FILE`, `CCTRL_RESTORE_NOW`.

**Boot restore (`--boot`, mdec-1114).** `cctrl session restore --boot` is what a
LaunchAgent runs after a power cycle once the tmux server is up. It is the
human approval for that one invocation: it implies `--yes` and `--from pre-boot`
(never `--stale-ok` or `--force-host`), so a snapshot older than
`CCTRL_RESTORE_BOOT_MAX_AGE` (7 days) or none at all exits 69 with nothing
launched; the cap holds for every source (`--from latest` or a path as well). Only rows that were live in the source snapshot are restored; every
other row is informational and never counts toward the exit code. Order: the
fleet manager first (launched with `--health-check-timeout`
`CCTRL_RESTORE_FM_BOOT_TIMEOUT`, 180 s; "booted" means the launch returned, the
receipt names the session and its metadata `health_status` was written by this
launch and is `ready`; retried once; if it still does not come up, or its launch
fails twice, the other rows are still restored and the exit is 75 with the
fleet manager named in `results`), then orchestrators, then workers. Of several fleet
manager rows of one runtime only the newest restores; the others are skipped as
conflicts, and when ANY fleet manager row of that runtime is already live (older,
newer, or without a `last_active`) none of its rows is launched: they are all
conflicts and the run exits 75 naming them. A recorded tmux name another live session holds is skipped and
reported (no `--N` suffix at boot). During `--boot` only, the health check
picks option 1 ("Resume from summary") of the large-transcript resume picker.
Every launch runs with `TMUX`, `CCTRL_TMUX_CONTEXT` and the caller's session
identity removed. Inside a session, `--boot` needs `--background` (a detached
re-run that prints its run id and returns at once; a tool timeout cannot kill
it). One restore runs at a time (`<data>/restore/.restore.lock`: exit 75,
`outcome: locked`; a lock whose pid is dead, older than the holder's own recorded
max age (its run cap plus 10 minutes, never more than a day), or made before this
boot began is taken over, and the steal is logged;
an interactive run takes the lock only after you confirm, and `--boot` refuses
(exit 1) rather than run unlocked). `--rerun` needs `--boot` (else exit 64). State lives in `<data>/restore/` (mode 600): the pinned
source and per-row results in `boot-<boot id>.json` (the boot id is
`kern.bootsessionuuid`, stable for the whole boot; only when macOS does not give
one is the boot-time in seconds used, and `restore.log` says so; a second run in the same
boot reads the same snapshot, never resurrects a row it restored, and a
finished boot exits 0 at once; `--rerun` ignores the stored row results),
`restore.log` (JSONL events, rotated at 5 MB), `runs/<run id>.json` and
`last-run.json`. `session snapshot` never replaces `latest.json` while a restore
runs or this boot's restore has not finished; it writes history only.
`cctrl session restore status [--json]` prints the last run, the rows that did
not come back, the fleet manager line and whether this boot's run is
`complete`, `partial`, `failed`, `running`, `unfinished` (this boot's state file
has no final outcome and no live holder: a crashed run) or `missing`. While a run
holds the lock, `current_run` (`run_id`, `started_at`, `pid`, `boot_id`,
`max_age_seconds`, from the lock) says when that run started; the top-level `started_at` is still the last finished run's. The lock
records the boot id, and a lock from another boot id is stale whatever the clocks
say. The non-boot 900 s cap starts after the `[y/N]` answer; only a run that holds
the lock writes `last-run.json`.

**Launch configuration replay.** Restore threads `model`, `permission-mode`,
`profile`, `peer`, `sandbox`, `--no-bridge`, and `agent` from the snapshot's
`launch_flags` back onto the spawn argv. A third of the fleet runs with
explicit `--model`; without replay every session comes back on defaults.

The durability layers are deliberately separate: tmux keeps a terminal writer
alive only while the host and tmux server survive; a cctrl snapshot can recreate
only an explicitly cctrl-owned terminal task after reboot; Codex provider tasks
persist in Codex independently of tmux and are never duplicated by cctrl
restore. None of these mechanisms wakes a powered-off host or makes an app task
portable to another device on its own.

#### Provider-neutral task records

New records in `data/sessions/` use task schema version 2. They separate stable
identity (`provider`, `provider_task_id`, `host_id`, and immutable `origin`) from
the mutable runtime, control owner, lifecycle state, and restore strategy. A
bounded `ownership_evidence` array records where each claim came from and its
authority class; competing authoritative claims produce `conflict` rather than
letting timestamps pick a winner. Fork ancestry and subagent ancestry are kept
separate in `lineage.forked_from_id` and `lineage.parent_thread_id`. Any
`derived_root_id` is explicitly labeled as traversal-derived, never as a
provider-exposed root field.

`host_id` is a durable random machine id stored in `data/host-id` (override with
`CCTRL_HOST_ID_FILE`). The file is created once with mode `0600`; symlinks,
non-regular files, and malformed ids are rejected. Canonical filenames are
fixed-format SHA-256 digests of provider, host id, and provider task id, so raw
provider ids, cwd values, titles, and mutable host aliases never enter the path.
A fresh launch with no provider id starts as `launch-<id>.json` and is promoted
atomically once identity is observed.

During the schema-v2 compatibility period, public JSON and stored records retain
legacy keys such as `conversation_id`, `cctrl_managed`, and `control_surface`.
Those keys are compatibility aliases, not ownership proof:
`cctrl_managed:true` does not mean app-owned, and `control_surface:"app"` in an
old record may describe release intent rather than observed acquisition. Removal
of these keys requires a separately reviewed future schema version.

Records without `schema_version` remain immutable legacy inputs. Reads normalize
them in memory and prefer an existing canonical v2 record. An explicit mutation
promotes only a record with a stable provider id; the legacy file is left
untouched. `session ls` and `session doctor` no longer backfill task metadata as
a side effect. JSON session listing may lazily establish an in-memory tmux server
guard used only for exact execution identities. Identity-dependent operations
such as archive, app release, and Codex title updates refuse records without
stable provider identity, while an identity-independent tmux close still
completes and reports that provider metadata was not updated.

`conversation_id` remains the compatibility name for `provider_task_id`
(Claude's `sessionId` / transcript UUID). Records whose provider identity has
not appeared yet carry both values as `null`; `transcript_path` remains the
compatibility location for a Claude transcript.

Refresh registered Codex ownership from live evidence with:

```bash
cctrl session reconcile-codex --dry-run --json  # proposal only; no writes
cctrl session reconcile-codex --json            # digest-guarded registry events
```

One pass snapshots the registry, App Server, tmux, process table, and writer
lock directory once each, then joins only exact provider task ids. A live,
anchored cctrl tmux writer wins when App Server confirms absence; an explicit
live App Server owner wins when tmux confirms absence; simultaneous claims are
`conflict`. Available but inconclusive authority becomes `unknown`. If an
authoritative source is unavailable or times out, reconciliation preserves the
last owner and records stale/error evidence instead of treating failure as
absence. Lock presence, cwd, title, recency, hooks, and argv matches remain
corroborating or diagnostic and never select an owner.

The command is non-destructive: it never sends EOF, kills a process, moves a
writer lock, archives a task, changes provider settings, or rewrites immutable
origin/launch provenance or lineage. The default waits until the complete
evidence/result document exists before applying registry-only events; each
event carries the canonical record digest so a concurrent hook or handoff makes
the pass stale rather than overwriting newer state. Exit `0` means the proposal
was built (and, outside dry-run, applied); `64` is usage, `65` is snapshot
construction failure, and `75` means at least one registry CAS was rejected.

`cctrl session reconcile` remains a deprecated alias for the legacy
doctor-oriented flow and may inherit doctor repair flags. It is intentionally
separate from `reconcile-codex`; use `session doctor --fix` only when destructive
bridge/lock repair is actually intended.

```bash
cctrl session backfill-ids              # preview: show what would be filled (dry-run, default)
cctrl session backfill-ids --apply      # actually write the backfilled ids
cctrl session backfill-ids --json       # structured output with per-record status
```

`backfill-ids` operates on all session records (live and dead). It extracts
conversation UUIDs only from `--resume`/`-r` flags in the record's
`launch_command`, never from bare UUIDs that may appear elsewhere (e.g. in
scratchpad paths). With `--apply`, a recoverable legacy record is lazily
promoted to its canonical digest-keyed v2 record; the legacy input remains
byte-for-byte unchanged. Records with no recoverable UUID remain unpromoted.
The verb reports three counts: filled, already-set, and unrecoverable.

#### The low-memory launch guard

Before creating another session, `cctrl start` checks free memory and refuses to
launch when the machine is genuinely low, printing the same resource line
`cctrl fleet` shows. It refuses when free memory is below
`CCTRL_MEM_FREE_MIN_PCT` (15%), or below `CCTRL_MEM_FREE_SOFT_PCT` (20%) while
swap used is at or above `CCTRL_SWAP_USED_HI_MB` (8192 MB). Swap on its own
never blocks: macOS keeps stale swap for days with plenty of RAM free. It
deliberately does not gate on session count — idle sessions cost almost
nothing, so counting them would block launches while memory is fine. Bypass
with `-f` / `--force` or `CCTRL_FORCE=1`. On a platform where memory cannot be
measured the guard never fires, and the resource line renders the unavailable
probe as `n/a`.

`cctrl session restore` applies the same rule (one shared helper) before its
first wave and again before each later wave. A refusal names the number that
tripped it; a stop between waves reports `stopped: N of M restored, <reason>;
re-run to continue`.

### Shortcuts

Named jump targets — cd into a directory, optionally switch profile or agent, and launch in one command.

```bash
cctrl @<name>                # cd + switch profile + start
cctrl @<name> -m "fix bug"  # with an initial prompt
cctrl @<name> --resume       # resume picker for that project
cctrl @                      # list shortcuts
cctrl shortcuts              # same listing, spelled out

cctrl @add myapp ~/dev/myapp --profile work
cctrl @add cctrl ~/dev/cctrl --agent codex
cctrl @rm myapp
```

#### Roles: orchestrators and workers

Every session has a role. A **worker** does the work. An **orchestrator**
manages other sessions, and comes in two kinds: `fleet` (the fleet-manager
orchestrator, at most one per runtime per machine) and `repo` (a repo-level
orchestrator). A shortcut or a launch declares it; cctrl records it on the
session (`role`, `orch_kind`, shown in `cctrl session ls --json`) and replays it
on `restore` and `session doctor --fix`. Phase 1 changed no existing session label; its two name effects were that `-d ~/dev/my-app` now launches as the `my-app` worker name (no longer adopting the orchestrator shortcut) and that `session doctor --fix` realign pins the recorded tmux name.

```bash
cctrl start -d ~/dev/myapp --orch-kind repo       # an orchestrator of kind repo
cctrl start -d ~/dev/myapp --role worker          # the default
cctrl @add mgr ~/dev/ops --role orchestrator --orch-kind fleet
cctrl session set-role TMUX--host--mgr orchestrator --orch-kind repo   # tag a live session
cctrl session set-role TMUX--host--mgr --clear
```

A plain `cctrl start -d <dir>` is always a worker: roles are never inherited
from a shortcut that happens to share the directory, and a shortcut whose role
is `orchestrator` (or whose key starts with `fm-` / `orch-` and has no role,
the legacy fallback) is never adopted for the session name. `--role`,
`--orch-kind` and `--succeeds` need a tmux-backed launch (`-d`), are consumed by
cctrl and never reach the agent.

**When the kind is ambiguous cctrl asks and never guesses.** That is: an
orchestrator with no kind from the flags or the shortcut. At a terminal it
prompts (`1` fleet, `2` repo, `q` abort). Anywhere else (an agent, a pipe, `--no-input`
or `CCTRL_NO_INPUT=1`) it exits **78** with nothing launched and, as the first
stderr line, `cctrl: needs-user-decision: orchestrator-kind`, followed by the
flags to re-run with. A caller that gets 78 must ask the human, then re-run
with `--orch-kind fleet|repo` or `--role worker`. `restore`, `doctor --fix` and
other replays never ask: an unknown kind stays unknown. Remote launches
(`cctrl --host <alias> ...`) resolve the role first with a read-only preflight on the
remote, ask on the local terminal and forward explicit flags; the remote side
never asks. `CCTRL_ASK_TIMEOUT` (default 120 s) bounds the prompt.

**Names and labels of new launches (plan 100 phase 2).** A new fleet manager is
`TMUX--<host>--fleet-<runtime>` and carries the label `★★ fleet manager
(<runtime>)`; a new repo orchestrator is `TMUX--<host>--orch-<repo>` (`<repo>`:
the dir's worker shortcut alias, else the shortcut key without `fm-` / `orch-`,
else the dir basename) with `★ orchestrator: <repo>`; workers are unchanged. An
orchestrator never takes a prompt-derived label; an explicit `-n` / `--purpose`
wins and gets the star prepended once (unless it already starts with `★` or
`☆`). `cctrl rename` does the same for an orchestrator of known kind. Existing
sessions keep their names and labels, and `restore` / `session doctor --fix`
keep replaying recorded labels verbatim, and a restore or realign never renames:
it reuses the recorded tmux name (the next free `--N` if a live session holds
it). The new names apply only to fresh launches.

**One fleet manager per runtime per machine.** Launching a second one
(`--orch-kind fleet`) exits **65** and names the live one. The tmux name
`fleet-<runtime>` is the lock (no `--2` is ever handed out), plus a short
launch lock in the registry dir (pid and age checked, so a stale lock never
blocks). Handover: `--orch-kind fleet --succeeds <live-session>` starts the
successor beside it, relabels the predecessor `☆ fleet manager (<runtime>),
handing over` and closes nothing. Override, for the rare deliberate case:
`CCTRL_ALLOW_SECOND_FLEET_MANAGER=1` (environment only; cctrl unsets it before
it starts tmux, and prints one line naming the live fleet manager). `restore`
and `doctor --fix` bypass the guard (a restored fleet manager beside a live one
comes back under its recorded name with the next free `--N` and the restore summary says so). `cctrl
session ls` prints a footer line for orchestrators of unknown kind and a
warning when two fleet managers of a runtime are live. The guard counts a
session by its tmux options and by the record of the conversation running in it.
When it cannot tell (a tmux server that does not answer, a record that cannot be
read) the launch or `set-role` is refused with exit 65; the message names the
socket or the record file and the check to do before running it again. A person
does that check: an agent stops and reports, and runs no `set-role` to get past
the refusal, because a fleet manager tagged as a worker lets a second one start.

`session set-role` sets the `@cctrl_role` / `@cctrl_orch_kind` tmux options, then
writes the record of the conversation that runs in the session. If that
conversation has no record (after `/clear`), it says `tmux options only`. Every
reader of a live session's role takes the tmux options first. If the options
cannot be set, set-role fails and the record is not written. A role held only in
the options ends with the session: a restore cannot replay it. set-role never
renames or restarts a session and relabels only with `--relabel` (the canonical star label, for an orchestrator of known kind).
`--orch-kind fleet` goes through the guard (the session itself excluded).

**Labels stay put (`reconcile-names`).** `cctrl session reconcile-names` pulls a
name typed inside Claude into cctrl's label only if cctrl has never seen that
name: each record keeps a set of known names (the launch label, every
`cctrl rename`, every title already in the transcript, every name already
pulled), compared without the ` (TMUX--...)` suffix and without the star. So
cctrl's label wins after `cctrl rename`, even while the running Claude keeps
re-stamping its older name. A record with no set (every session from before this
change, and a resumed launch) gets a baseline on its first reconcile and pulls
nothing. A set of more than 32 names fails closed: nothing is pulled and the
session is reported. `--dry-run` prints what would change and writes nothing;
`--json` carries `"dry_run":true|false`, `baselines` and `full`; an unknown
flag exits 64. `cctrl start -r <id>` keeps the label recorded for that
conversation, also with `-m` and through `--host`; `-n "<label>"` replaces it,
and a changed role brings its own label. `--orch-kind fleet` on a predecessor
replaces the `☆ ..., handing over` label with the manager label. Update cctrl on
every host together: an older cctrl still sends a derived label with a `--host`
resume, and an updated host stores it as if you had typed it.

**Renaming a running Claude.** A running Claude shows the name it holds in
memory, so `cctrl rename` types `/rename <label> (TMUX--...)` into the session
and waits up to 3 seconds for Claude to report the new name ("live Claude
title"). It types nothing when the session is busy, shows a dialog, has an unsent
draft or ended on a question, or when the label has control characters or is over
199 characters with its `(TMUX--...)` suffix (Claude cuts longer names). Then
only the transcript title is written and the output says "live title NOT
changed" with the reason. A Claude that has had no turn yet has no transcript;
the output says that too.

`cctrl rename --self "<label>"` renames the session this process
runs in (`CCTRL_SESSION_KIND=tmux` and `CCTRL_SESSION_NAME` set; otherwise exit
64). That session is in its own turn, so `--self` never changes the live title:
run `cctrl rename` from outside when it is idle, or type `/rename` there. A
worker launched with a prompt starting `resume from handoff <slug>` gets
the label `<repo>: <slug>`.

On a build older than this bookkeeping (before plan 100 phase 3), never run
`cctrl session reconcile-names` in any form: every invocation, `--dry-run`,
`--json` and `--help` included, writes. From phase 3 on, run `--dry-run` first;
a real run on a live fleet is an explicit decision. The doctrine for these roles
(what a fleet manager, a repo orchestrator and a worker each do, the ask rule
and exit 78, handover with `--succeeds`) lives in
[`skills/cctrl-fleet-manager`](./skills/cctrl-fleet-manager/SKILL.md),
[`skills/cctrl-repo-orchestrator`](./skills/cctrl-repo-orchestrator/SKILL.md) and
[`skills/cctrl-spawn`](./skills/cctrl-spawn/SKILL.md).

### Peers

**Native bridge across Claude Code and Codex sessions.** Enable the bridge in
an actual session and discover exact addresses. Bridge sends support
Claude→Codex, Codex→Claude, and Codex→Codex. Claude→Claude uses actual native
`ListAgents`/`SendMessage`; bridge sends reject that route before submission. A Codex endpoint advertises a cctrl-owned Claude-compatible socket,
so native Claude `ListAgents`/`SendMessage` can reach it too.
A Codex `bridge send` to Claude goes native by default, straight into the Claude's
chat (`routed: native`; the approval check may hold it, reported as `held_for_approval`).
The mailbox is only a fallback when native delivery is impossible before anything is sent
(`routed: mailbox` with `fallback.native_reason`); an accepted, queued, held or ambiguous
native send is never resent there. `--urgent` is accepted and is a no-op. Codex bridge messages to
Claude declare prompting provenance; a bypass recipient
may hold them. No mode spoofing or admission override is applied. Claude actor
proxies refuse raw native ingress, preserving actual Claude admission context.

```sh
cctrl bridge enable
cctrl bridge list
# From Codex (native by default; the mailbox is only a fallback; --urgent is a no-op):
cctrl bridge send claude:ACTUAL_SESSION_ID -- "Please review"
# From Claude or Codex:
cctrl bridge send codex:ACTUAL_THREAD_ID -- "Please review"
cctrl bridge inbox
cctrl bridge reply MESSAGE_ID -- "Reviewed"
cctrl bridge ack MESSAGE_ID
cctrl bridge status MESSAGE_ID
cctrl bridge stop
```

Submitted means completed socket write, not native admission ACK; queued proves
Codex queue acceptance. Explicit received/replied confirms handling; ordinary Claude accepts emit no positive receipt, and native delivered
means release of previously held mail. Never replay an ambiguous send or fall
back after possible submission. Codex delivery uses the connected server's native shared queue without resuming
a second history writer; queue acceptance is not proof of owner consumption. See the
[operating guide](docs/peer-messaging.md) for receipt semantics and recovery.

Existing `cctrl peer` mailbox commands remain available for an unavailable route
or explicitly requested mailbox records. Their identity, receive/reply/ACK and
cross-host contracts are unchanged:

```sh
cctrl peer identify --json        # own identity, even when launched outside cctrl
cctrl peer route RECIPIENT --json # guidance only; not a native bridge send
```

External mailbox identities receive no app ownership, role, or approval
authority. See [identity recovery](docs/peer-messaging.md#sessions-started-outside-cctrl).
For version-pinned wire evidence and the distinction between historical adapters
and the new bridge, see the
[native protocol overview](docs/findings/native-agent-messaging-protocols.md).

Peers are named coding agents that other cctrl workflows can address. The peer
registry combines manual entries from `data/peers.json` with live cctrl-managed
tmux sessions derived from `cctrl session ls --json`. An app-owned Codex peer
can instead bind to its exact provider task id.

```bash
cctrl peer register comet --dir ~/dev/my-project --agent codex
cctrl peer register reviewer --agent codex --capability polling
cctrl peer alias comet comet-agent

cctrl peer ls
cctrl peer ls --json
cctrl peer resolve comet-agent --json
cctrl peer whoami --as comet --json
CCTRL_PEER=comet cctrl peer whoami --json
cctrl peer unregister comet
```

A built-in `SendMessage` arrives as `<cross-session-message
from="uds:/tmp/cc-socks/<pid>.sock" from-name="..." from-mode="...">`.
`from-name` is a free label and `from-mode` is self-asserted. `cctrl peer whois`
checks such an address against cctrl's records (plan 114). It is a consistency
check, never proof of identity (`authenticated` is always `false`):

```bash
cctrl peer whois uds:/tmp/cc-socks/93036.sock --name "worker (TMUX--ms--w)" --mode bypass
cctrl peer whois pid:93036 --no-tmux --json
```

It checks the socket with `lstat` only (exists, is a socket, not a symlink,
owned by you, in a dir only you can write; it is never opened), the one Claude
session file naming it, the process (`procStart` against `ps` in UTC, the argv
permission mode), the pane binding (one read-only `tmux list-panes`;
`--no-tmux` skips it), and the peer registry, session record and doorbell.
Verdicts: `consistent` (exit 0), `inconsistent`, `dead` (gone or pid reused),
`unknown` (no or several session files), `not-local` (a Remote Control or
cloud sender: check via the mailbox), all exit 3; usage errors exit 64. It
writes nothing and signals nothing. There is no MCP tool for it.

`cctrl peer native-log [--since ISO] [--to NAME] [--limit N] [--json]` reads
this host's log of built-in `SendMessage` calls (see Hooks,
`native-send-log.py`): who sent, to whom, when, the outcome, the size and any
cctrl message ids, never the body.

### Cross-session messaging setup

**Why Claude holds a message.** Claude Code admits a message from another
session by permission-mode class. cctrl starts every Claude in bypass mode, so a
message between a cctrl worker and a normal-mode session (yours, or a Codex
sender, which always claims the prompting class) is held until a person
approves it. Claude Desktop, VS Code and `claude -p` cannot show that dialog, so
a held message there expires (5 minutes by default) and never arrives. The
bridge reports it as `held_for_approval`.

**`cctrl peer setup`** is the one opt-in that fixes this. It sets Claude's
`crossSessionInbound` to `accept` (or `hold`, `refuse`, `unset` with `--value`):

```sh
cctrl peer setup                       # --scope user (default)
cctrl peer setup --scope spawned       # only the Claude sessions cctrl starts
cctrl peer setup --scope both --yes
cctrl peer setup --dry-run             # show the change, write nothing
```

- `--scope user` writes `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json`. It
  covers every session you run, Desktop and VS Code included, and also the
  sessions cctrl spawns (Claude merges user settings into them).
- `--scope spawned` writes the cctrl config key
  `messaging.claude.crossSessionInbound`; cctrl then adds it to the `--settings`
  overlay of the Claude sessions it starts. Your own sessions are unchanged.
  The stricter of the overlay and a user value wins unless `--override-user`
  (only the JSON boolean `true` counts). Setup refuses, naming the file, when
  `data/config.local.json` sets the key; edit that file by hand.
- The file is backed up, replaced atomically, and left alone when nothing
  changes. An invalid `settings.json` is refused, never read as empty. Setup
  checks the Claude Code version and any managed, project or local value that
  would override yours, and prints those warnings before it asks to proceed.

**Security trade-off.** `accept` lets your other sessions on this Mac start a
turn in the receiving session. So can any process running as your user that
writes the session socket. Permission prompts still fire in a receiving session
that is not in bypass mode, and a message can never approve one. The larger
escalation is on bypass workers: a guarded session, or a Codex sender, can then
make a bypass worker act with no prompt. Setup prints this and asks first
(`--yes` skips the question). It never touches `permissions`, `dialogExpiry` or
`isolatePeerMachines`.

**`cctrl peer doctor`** reports messaging readiness for Claude and Codex (version,
effective value for your sessions and for cctrl spawns, managed, project and
invalid values, `isolatePeerMachines`, `dialogExpiry`, Codex bridge endpoints and
orphan daemons). A missing opt-in is a warning, never a failure, and every
problem prints the exact command that fixes it.

**Another Mac.** Setup changes only the Mac it runs on. For a registered host:
`cctrl --host ALIAS peer setup --yes`; doctor prints that line for each host.

**A new launch is needed.** A running Claude session keeps the value it started
with. Spawned scope applies to new launches. `cctrl restart` re-reads it only
for a session that already has an overlay (a profile session, or one started
with the key set); a session started with no profile and no overlay gets it when
you close it and start a new one. Details: [docs/peer-messaging.md](docs/peer-messaging.md#cross-session-messaging-setup).

### App-owned Codex peers

Create an app-owned task, then register the returned `provider_task_id`:

```bash
cctrl start --agent codex --app-owned /path/to/project --json
cctrl peer register planner --agent codex --thread-id THREAD_ID --dir /path/to/project
```

Registration requires a canonical cctrl record proving app/App Server ownership
and a fresh exact-thread check against the connected server. An app inventory
row alone does not grant ownership. A peer cannot be silently rebound to another
thread. A successful terminal-to-app release preserves the existing peer name
and binds it to the same provider id, so its mailbox remains reachable.

Inside the registered app task, cctrl resolves its sender from `CODEX_THREAD_ID`
(or `CODEX_SESSION_ID`) and the exact peer binding. An explicit `--as` must match
that thread. Use the usual mailbox commands:

```bash
cctrl peer overview --json
cctrl peer send reviewer --json -- "Please review the change."
cctrl peer recv --json
cctrl peer reply MESSAGE_ID --json -- "Review complete."
cctrl peer ack MESSAGE_ID --json
```

App delivery submits a fixed mailbox notification through the existing managed
desktop App Server. Message bodies remain in the durable mailbox until received;
a submitted notification does not mean the recipient has received or acknowledged
the message. Busy or approval-waiting tasks defer delivery. Run `cctrl peer watch`
in a supervising process to retry deferred deliveries, or `cctrl peer watch
--once --json` for one pass. No watcher is started automatically.

Each submission has a durable attempt receipt. A lost response is reported as
ambiguous and is never blindly retried; the original notification and its marker
are retained for reconciliation. If the server cannot read the necessary history,
the attempt remains ambiguous. App delivery preserves omitted model, permission,
and workspace settings and never creates another runtime writer or deletes a
writer lock. A lock is accepted only when the exact task is loaded in the same
connected server.

The server has no atomic "start only if idle" operation: user input can race with
the idle check, in which case the notification may join an active turn. Observed
busy state is deferred, but strict ordering against simultaneous app input is not
guaranteed. This cctrl transport does not restore missing native Codex thread-send
tools. App `peer say` uses durable mailbox delivery; `--no-submit` queues only.
App `peer deliver --inline` defers with `app-inline-unsupported`; use the durable
mailbox notification path instead.

Manual peers can carry `--host`, `--dir`, `--agent`, `--session`,
`--purpose`, and repeated `--capability` metadata. Live tmux peers are derived
at read time and include `mailbox` and `tmux` capabilities plus a computed
`tmux_target`; pane targets are not stored because they go stale. If a manual
peer has the same name as a live session, the manual entry wins and `peer ls
--json` marks it with `shadows`.

Human `cctrl peer ls` shows each peer's backing `SESSION` and a live/offline
status by default, so the peer-to-session mapping is visible without `--json`.
Mailbox queue counts stay in `cctrl peer status`.

Peer names and aliases may contain letters, numbers, dots, underscores, and
dashes. Whitespace, shell metacharacters, and the reserved name `user` are
rejected. Peer state is machine-local. Tests and isolated workflows can set
`CCTRL_DATA_DIR` to move only peer-messaging runtime files; existing shortcuts,
hosts, profiles, and cost data keep using their normal cctrl paths.

#### Talking to a peer's live session

Because a peer resolves to a live tmux session, you can chat with it directly
the same way `session say` talks to a session — but addressed by peer name or
alias instead of a raw tmux target. This is **live tmux chat**, not mailbox
delivery: use `peer say` when the agent is running and you want it to act now,
and `peer send` (below) for durable, async work that should survive the
recipient being away.

```bash
cctrl peer session comet            # comet -> TMUX--comet   (its backing session)
cctrl peer session comet --json     # {ok, name, label, session, tmux_target, host, live, status}
cctrl peer attach comet             # attach to comet's live tmux session (interactive)
cctrl peer say comet -- "run the test suite and report back"
cctrl peer say comet --no-submit -- "draft reply, I'll hit enter"
cctrl peer say comet --json -- "status?"   # same result shape as session say
```

`peer say` resolves the peer/alias to a live local tmux session and delegates to
`session say`, sharing all of its flags (`--body-file PATH|-`, `--no-submit`,
`--json`, `--force-busy`) and its readiness/modal checks. Like `session say`, it
**never** writes `data/messages.jsonl`, changes mailbox status, or records nudge
metadata.

Peer host metadata is descriptive, not a transport. If a peer's `.host` is not
the current host label, `peer session`/`peer attach`/`peer say` fail with a hint
to run the command through the top-level `--host` layer
(`cctrl --host studio peer say comet -- ...`) rather than auto-SSHing from
registry metadata. `cctrl --host <host> peer attach <peer>` is forwarded as an
interactive, TTY-requesting command, the same as `session attach`. Peers with no
live session (polling/MCP-only) and stale recorded sessions fail with a clear
error.

#### Agent operating contract (`peer help-agent`)

Humans learn `peer say` from the examples above, but an agent needs a compact
contract for selecting native routes and using the mailbox fallback. The
[native bridge operating guide](docs/peer-messaging.md) covers `cctrl bridge`;
`peer help-agent` describes route selection, identity establishment, and the
existing `peer recv` / `peer ack` loop. Explicit `peer say`
remains a low-level live-tmux operation.

```bash
cctrl peer help-agent                 # generic guidance (no identity needed)
cctrl peer help-agent --as comet      # examples phrased for peer comet
CCTRL_PEER=comet cctrl peer help-agent # same, from the ambient identity
cctrl peer help-agent --json          # structured contract for prompt builders/tests
```

A bare `peer help-agent` prints generic guidance and never fails for a missing
identity; `--as NAME` and `CCTRL_PEER` canonicalize the peer through the same
resolver the mailbox and `peer say` use, then tailor the examples. The
**peer guidance** covers native same-provider tools and mailbox fallback. For
cross-provider native delivery, use `cctrl bridge` as documented above;
`peer route` itself does not perform a bridge send.

This contract is **not** injected automatically. `cctrl start --peer` does not
add any prompt text; an agent receives the contract only when it asks
(`peer help-agent`), when a user prompt includes it, or through the MCP tool
descriptions. Automatic startup injection would change model behavior and prompt
size for every peer session, so it stays an explicit opt-in left to a future
plan rather than a hidden default here.

Mailbox messages are stored as JSON Lines in `data/messages.jsonl` under the
same peer data root. The lifecycle is intentionally small:
`queued -> delivered -> acked`. Sending creates `queued` messages; later receive
commands mark messages `delivered`; `ack` only succeeds for delivered messages
addressed to the acking peer.

```bash
cctrl peer send comet --from orchestrator --subject "Check" -- "Please check XYZ"
cctrl peer send comet --from orchestrator --body-file prompt.txt --json
printf 'Handle this\n' | cctrl peer send comet --from orchestrator --body-file - --json
cctrl peer inbox --as comet --json          # queued + delivered messages for comet
cctrl peer check --as comet --json          # compact unread summary
cctrl peer recv --all --as comet --json     # receive every queued message in one call
cctrl peer recv --limit 5 --as comet --json # at most 5, oldest first
cctrl peer recv --as comet --json           # just the next queued message
cctrl peer outbox --as orchestrator --json  # messages sent by orchestrator
cctrl peer show msg_20260608_070000_abc123 --json
cctrl peer show msg_20260608_070000_abc123 --as comet --json   # only if comet sent or received it
cctrl peer ack msg_20260608_070000_abc123 --as comet --json
cctrl peer ack ID1 ID2 --as comet --json    # per-id {acked, noop, blocked, errors}
cctrl peer ack --batch TOKEN --as comet --json   # ack exactly the mail the recv that printed TOKEN delivered
cctrl peer ack --all --as comet            # refused: acks nothing, exit 64, lists what waits
```

Plain `recv` returns empty once nothing is queued: it never re-returns
delivered mail (pass `--status delivered` to re-read it), so never loop
"recv until empty"; use `recv --all`. `peer check` counts only mail `recv`
can return (the addressee guard applies) and reports the rest as
`blocked_by_guard`.

Senders and recipients must resolve to known peers unless `peer send` is given
`--allow-unknown`, which marks the message with `unknown_peer: true`. `--from`
can be omitted when `--as` or `CCTRL_PEER` identifies the sender; JSON sends
without an identity fail instead of silently defaulting.

`--as NAME` names you on every mailbox subcommand: `send`, `reply`, `show`,
`recv`, `check`, `ack`, `inbox`, `outbox`, `ls`, `overview` and `deliver`.
`--from NAME` stays an alias on `send` and `reply` for existing scripts;
passing both with different values is a usage error (exit 64, nothing is
written). On `show`, `--as` returns the message only if NAME sent or received
it (without `--as`, `show` is unscoped as before). On `ls`, `--as` is validated
and echoed (`"as"` in the JSON, `(as NAME)` in the header); the listing is the
same. On `deliver`, `--as NAME` delivers NAME's own queued mail, standing in
for the peer target; a different target, or `--all`, is exit 64. Mailbox writes use an
exclusive lock and atomic rewrites for state transitions; stale fallback lock
directories record their holder PID and are reclaimed automatically.

#### Sending and delivering in one step

A bare `peer send` only **queues**; the recipient collects its own mail
(`peer recv`, or its doorbell at Stop). `--deliver` and `peer reply` also ask
cctrl to push a nudge into the recipient's pane, but cctrl pushes (plan 110)
only to a recipient the doorbell is enabled for, and only when its pane is
ready. A Claude pane (or one whose agent is unknown) is ready when its session
file is `idle`, it is not in copy-mode, and it shows no modal and no unsent
draft, and its transcript is readable and not waiting on a question. A Codex
tmux pane only gets the modal check. Every other recipient gets `sent-and-queued` with
`delivery_reason: recipient-not-doorbell-enabled`, exit 0. There is no
override flag: to push to a peer, enable the bell for it.

```bash
cctrl peer send comet --as orchestrator --json -- "Please check XYZ"
cctrl peer reply msg_20260608_070000_abc123 --as comet --json -- "Checked, all green"
```

`--deliver` sends and then tries a nudge in one command. `peer reply` goes
further: it resolves the recipient from the referenced message itself (via its
`sender` snapshot, falling back to a legacy bare `from`), sends, tries delivery,
and acks the original — so a replying agent never needs to know the sender's
address. `peer reply --no-deliver` only queues; `--deliver` (the default) and
`--no-deliver` together is exit 64. Pass `--no-ack` to leave the original
unacked. `--allow-unknown` cannot be combined with `--deliver`.

Both report one of five named outcomes so a failure is never silent:

| Outcome | Exit | Meaning |
|---|---:|---|
| `sent-and-nudged` | 0 | queued and the recipient was nudged |
| `sent-and-queued` | 0 | queued; mailbox-only peer, `reply --no-deliver`, or not doorbell-enabled (`delivery_reason`) |
| `send-failed` | ≠0 | nothing was written |
| `sent-but-undelivered` | ≠0 | the message is queued; the push failed |
| `sent-but-deferred` | 0 | queued; the pane was not ready (its Stop bell picks it up) |

A delivery failure never rolls the send back. The message stays queued; do not
re-send, which would duplicate it. MCP `send_message` reports the same outcome.

A plain `peer send` (no `--deliver`) that queues without pushing says so: one
`Notice:` line on stderr names the recipient and the reason (not
doorbell-enabled, ring cap, pane not ready, no live pane, push failed, ...)
and says the recipient must collect its own mail or be woken. With `--json`
the same send adds `pushed: false`, `push_skipped_reason` (a code such as
`recipient-not-doorbell-enabled`, `ring-cap`, `pane-not-ready`,
`no-live-pane`, `push-failed`), `push_skipped_detail` when there is one, and
`push_notice` (the text); every other field is unchanged and no stderr line is
printed. A send that pushed prints nothing new, exit codes do not change, and
`--no-deliver` stays quiet (the sender chose not to push).

Agents that do not have a tmux session can poll the mailbox directly:

```bash
export CCTRL_PEER=comet

if cctrl peer check --json --exit-on-empty >/tmp/cctrl-check.json; then
  batch="$(cctrl peer recv --all --json)"     # every queued message, oldest first
  printf '%s\n' "$batch" | jq -r '.messages[].body'   # handle each body
  tok="$(printf '%s\n' "$batch" | jq -r '.ack_token')"
  cctrl peer ack --batch "$tok" --json >/dev/null   # ack exactly the mail that recv delivered, after handling it
elif [ "$?" -eq 2 ]; then
  : # no queued or delivered-unacked messages
fi
```

`peer recv` transitions the oldest queued message for the peer to
`delivered` and leaves it unacked. If no queued message exists, it returns
empty (plan 108; it used to re-return the oldest delivered message forever). A
crashed agent re-reads unacked mail with `peer recv --status delivered`. JSON
errors use
`{"ok":false,"error":{"code":"...","message":"..."}}`.

The preferred setup is an idle doorbell: launch the session with a peer
identity, then let the agent check its mailbox at natural pause points.

```bash
cctrl start -d --peer comet ~/dev/my-project
cctrl start --foreground --peer comet --agent codex
```

`--peer` exports `CCTRL_PEER` into the agent process and stores the peer in
session metadata. Commands such as `cctrl peer recv --json`, `cctrl peer ack
<id> --json`, and `cctrl peer mcp` can then resolve the identity without
manual `--as` flags. Detached launches may use a new valid peer name because
the tmux session metadata makes it discoverable; direct foreground launches
should use an already registered peer name.

Claude Code needs no extra hook: the global Stop hook `cctrl hooks run stop`
(installed by `cctrl hooks install`) carries the doorbell; see "Peer doorbell"
below. Do not also register `hooks/peer-doorbell.sh` as a Stop hook, or it
rings twice. That script is now a thin wrapper around `cctrl peer doorbell
--hook <claude|codex>`.

Codex has notification-only `notify` semantics, so it cannot force the model to
run `peer recv`, but it can surface the same doorbell:

```toml
notify = ["/path/to/cctrl/hooks/peer-doorbell.sh", "codex"]
```

If you already use a Codex `notify` command, wrap both notifications in a small
local script and configure `notify` to call that wrapper.

Tmux-backed peers can also be nudged when they have queued messages. This is a
fallback for sessions without hooks, not message transport: the pasted text is
a fixed one-line command that tells the agent to poll its mailbox, and message
bodies stay in `peer recv`.

```bash
cctrl peer deliver comet --dry-run       # show the nudge without mutation
cctrl peer deliver comet                 # paste and submit one nudge
cctrl peer deliver comet --no-submit     # paste without pressing Enter
cctrl peer deliver --all --json          # nudge every queued tmux-capable peer
```

`peer deliver`, `peer nudge` and `peer watch` go through the same push gate
(plan 110): a recipient the doorbell is not enabled for reports
`{status:"queued-only", reason:"recipient-not-doorbell-enabled"}`, exit 0, with
no nudge recorded; `--dry-run`, `--force-busy`, `--no-submit` and `--inline`
never bypass it. `--no-submit` never uses the Claude socket (a socket frame is
always submitted). One exception (plan 123 P3): `peer send`, `peer reply` and
`peer deliver <peer>` to a local Codex app-server peer try delivery at once with
no doorbell entry: a chat the daemon hosts (`app_host: daemon`) gets a turn
directly, any other chat is queued and the running desktop app is woken (never
launched, never resumed on the daemon). This delivery ignores the doorbell
entirely, so a doorbell switched off (`enabled: false`) does not stop it. MCP
`say_peer` to such a peer is a send with delivery and delivers the same way as
`send_message`; it is not doorbell-gated. The sender check (`enforce`) still
applies to all of these, an archived chat is refused with `thread is archived`,
and `peer deliver --all` and `peer watch` stay doorbell-gated.

cctrl's raw socket frame claims no permission class, so a session in bypass
mode would hold it behind an approval dialog. Since plan 114 the socket is used
only when the recipient's argv proves a prompting mode (`--permission-mode
default|acceptEdits|auto|plan|dontAsk`). A bypass session (every cctrl spawn),
or one whose mode cctrl cannot prove (no flag, conflicting flags,
`--allow-dangerously-skip-permissions`, ps failure), gets the same nudge line by
the readiness-checked tmux paste instead: the result carries
`socket_skipped_reason` (`recipient-bypass` / `recipient-mode-unknown`) and
history records `adapter: "tmux"`. There is no override, and the frame never
claims a mode.

The nudge format is constant:

```text
[cctrl] N new peer message(s) for comet. Read them all: cctrl peer recv --all --as comet --json ; then ack only what you read and handled: cctrl peer ack <id> <id> ... --as comet  (or: cctrl peer ack --batch <ack_token from that recv> --as comet)
```

`recv` prints an `ack_token` (JSON field `ack_token`; the human output ends with the
ready command) and stores it on every message that call delivered. `ack --batch
TOKEN` acks exactly those messages, never mail delivered later; a token that is
unknown or belongs to another peer exits 64. A bare `ack --all` acks nothing: it
exits 64 and lists id, sender, subject and delivered time of what waits, with a
`cctrl peer show ID` hint, because "delivered" only means a recv marked the mail,
not that anyone read it. `ack` also refuses mail addressed to an earlier session
of a recycled name: by id it exits 64; in a batch it acks the valid ids and lists
the rest under `blocked`, exit 0 (they stay delivered); when every id was blocked nothing was acked and it exits 64 with the `blocked` list. Do not chain an ack
behind a recv whose output you did not read.

### Peer doorbell (Stop hook, plan 108)

A nudge only reaches an idle pane; a busy one is deferred and nothing retries.
The doorbell is that retry: at the end of a Claude turn, `cctrl hooks run stop`
(already the registered global Stop hook) first checks for NEW queued mail for
the session's own peer and, if there is some, exits 2 with the line above, so
the agent reads its mail before it stops. It is **off** until enabled:

```bash
cctrl peer doorbell status [--json] [--backlog]   # read-only
cctrl peer doorbell enable --peer TMUX--ms--orch-x --dry-run   # show the file
cctrl peer doorbell enable --peer TMUX--ms--orch-x             # write it
cctrl peer doorbell enable --role orchestrator --role fleet-manager   # widen
cctrl peer doorbell enable --max-rings-per-hour 2  # ring cap (default 4)
cctrl peer doorbell move --from TMUX--ms--orch-x --to TMUX--ms--orch-x--2   # handover
cctrl peer doorbell disable                       # enabled:false
cctrl peer doorbell enable --keep-baseline        # re-enable without a new baseline
rm "$CCTRL_DATA_DIR/doorbell.json"                # hard rollback (data/doorbell.json)
```

- `doorbell.json` holds `enabled`, `baseline_at`, `peers`, `roles`, `mode`
  (`blocking` exits 2; `advisory` only prints) and `deliver_default_roles`.
  `baseline_at` is set to now on first enable and on every enable from
  disabled (mail queued while the bell was off never rings) unless
  `--keep-baseline`; adding peers/roles to a running bell keeps it.
- Identity: the tmux session of the hook's own pane (`$TMUX_PANE`, an exact
  `%N` target), only when the FIRST Claude process above the hook (found by
  process name, whether or not it wrote a sessions file) is that pane's
  Claude, and, when the Stop input carries `session_id`, it equals that
  Claude's `sessionId`. A nested `claude -p` never rings its parent's mail;
  anything unknown fails closed. `CCTRL_PEER` (unless that peer is now bound
  to another session) and manual peers bound to the session widen the
  candidate names.
- Each message rings once (state in `data/doorbell/state/<session>.json`);
  mail for a recycled name never rings. A `stop_hook_active: true` Stop (the
  end of a turn the bell forced) never re-rings mail, but rings for mail that
  arrived during that turn, at most 3 times in a row; past that the mail waits
  for the next ordinary Stop. Any error is a silent no-op.
- Ring cap: at most `max_rings_per_hour` rings per recipient (session name)
  in a rolling 60 minutes; default 4 when the key is absent or null. At the
  cap the Stop is a silent no-op: the mail stays queued (no message status
  changes) and rings once the oldest ring ages out. The ring times are kept
  in the recipient's state file (`rings`, last hour only; kept when the name
  is recycled). The value must be an integer from 1 to 1000000; anything
  else (0, a negative, a fraction, a string) is invalid and fails closed: the
  bell never rings until it is fixed. 0 does not mean "no cap". `peer
  doorbell status` shows the cap (`ring_cap`) and each recipient's
  `rings_last_hour` (text: "AT CAP"); `peer doctor` reports it on the
  `doorbell_enabled` row, and fails that row (`ok: false`, text `FAIL:`, with
  a remedy) when an enabled bell has an invalid cap, since the bell is then
  silently dead. `enable` keeps a value already in the file. Direct
  pushes (`send`/`reply --deliver`, `deliver`, `nudge`, `watch`, MCP
  `send_message`) spend the same budget: a successful push records a ring
  and marks the mail it announced as rung (the next Stop does not ring it
  again), and at the cap the push is deferred (`reason: ring-cap`, exit 0,
  mail stays queued; send/reply: `sent-but-deferred`). An invalid cap
  defers every push too. Codex app-server peers are not counted.
- Handover: `peer doorbell move --from OLD --to NEW` replaces the `peers`
  entry OLD with NEW in place and changes nothing else (`enabled`,
  `baseline_at`, `roles`, `mode`, the cap; the file stays mode 600). It
  refuses (exit 65) unless OLD is in `peers` and NEW is not, so it never adds
  a peer; a role is not a `peers` entry. `--dry-run` shows the result. The
  bell is per session name, so without the move a successor (often the old
  name plus `--N`) gets no bell. NEW's ring state starts empty;
  `baseline_at` still keeps older mail from ringing.
- Debug: `touch data/doorbell/debug` (or `CCTRL_DOORBELL_DEBUG=1` in the
  hook's env) appends one reason line per Stop to `data/doorbell/debug.log`
  (names, pids, counts; no message text). It works inside `hooks run stop`.
  Remove both files when done; the log is not rotated.
- While enabled, `peer send` defaults to `--deliver` only for a recipient the
  bell is enabled for (its name in `peers`, or its role in `roles`) whose role
  is in `deliver_default_roles`, and only while its Claude pane is idle (not
  working, no modal, no unsent draft). A working recipient gets a plain send,
  and its Stop bell rings at the end of the turn; a recipient waiting on a
  question/modal or holding an unsent draft also gets a plain send, but no Stop
  is pending, so the mail stays queued with no bell and no nudge until its next Stop. A default delivery that
  still cannot reach the pane exits 0 (`deliver_default: true`, a `warning`):
  the message is queued; do not re-send. An explicit `--deliver` gets the same
  push gate as every path (plan 110); `--no-deliver` opts out. `peer watch` ignores
  mail older than `baseline_at` (`--since ISO` overrides).
- No settings change: `peer doctor` checks that Stop runs `cctrl hooks run
  stop` (remedy: `cctrl hooks install`) and reports `doorbell_enabled`.
- `tests/bench-doorbell.sh [DATA_DIR]` measures the per-Stop cost on a copy of
  the mailbox and a private tmux socket.

Before pasting, cctrl captures the last lines of the target pane and defers
delivery when it sees known Claude/Codex approval or permission prompts. A
deferred nudge leaves messages queued for the next pass. Successful and failed
nudge attempts update `nudge_count`, `last_nudge_at`, `last_nudge_error`, and
message history without changing message status.

`--inline <message-id>` is explicit paste-only delivery for a full message
body. It never presses Enter and should not be used for unattended sessions,
because it pastes arbitrary message content into the target pane. The pasted
text is prefixed with a compact envelope carrying the sender, the message id,
a verification marker, and ready-to-run `cctrl peer reply` and `cctrl peer ack`
commands; the original body follows verbatim. Inline delivery also transitions
the message to `delivered`, so it can then be acked. The envelope prints only
sealed fields (plan 111): verified mail shows the sender's label and canonical
name with `· verified`; any other message (legacy or unsealed lines, a seal
mismatch, a sender not attested to a session pane) shows the bare `from` name,
no label, and `· verification: unverified (<reason>, warn mode)`. In warn mode
the marker is informational only; it carries no instruction. Mail from `user`
reads `sender: user (not an agent session; cctrl cannot confirm it is the
operator) - reply in this conversation, not via cctrl`.

Attestation mode (plan 111 phase 3) is `attestation` in `data/doorbell.json`:
`off`, `warn` or `enforce`; absent (or `null`) means `warn`, the live
default. Any other value (a typo such as `"enforced"`, `"WARN"`, a number, a
list, `""`) **fails closed**: it reads `enforce`, and `peer doctor` shows it as
`mode INVALID ... (reads enforce: fail closed)` (audit 2026-11 H2). A message is eligible when its seal verifies, its sender attested
level session, it is not a replay (a duplicate id, or a queued line that
records a delivery or ack), it was created after `attestation_since` and
`baseline_at`, and its sender is on the recipient's push allowlist: pushes
(`--deliver`, `deliver`, `nudge`, `watch`, `deliver --inline`, MCP
`say_peer`) take orchestrator and fleet-manager senders by default; the Stop
bell also takes level-session workers. The allowlist (plan 111 phase 4) is
`push_senders: {roles: [...], peers: [...]}` in `data/doorbell.json`, with a
per-recipient override in `recipients.<name>.push_senders` (`<name>` is the
address the mail is sent to). A role matches the sender's sealed role
(`fleet-manager` also matches an orchestrator of kind fleet); a peer name
matches the sealed sender name or its attested session. Prefer roles: a name
goes stale at a handover. Absent or null is not set (a `recipients.<name>:
null` entry included: that recipient uses the default); a key of any other shape
(`false` included) matches nothing. Edit it
with `cctrl peer doorbell allow-sender|deny-sender (--role R | --peer NAME)...
[--for RECIPIENT]` and `reset-senders [--for RECIPIENT]` (which also removes a
`recipients` that is not an object); `doorbell move` carries an override to
the new name and refuses when both names have different ones; `peer doorbell
status` and `peer doctor` show what is in effect. `warn` changes no delivery: it computes
eligibility, shows it (`eligibility` in `recv`/`show`/`inbox` JSON, the
`sender_eligibility` row of `peer doctor`) and logs would-be blocks to
`data/doorbell/attestation.log`. Only `enforce` acts: ineligible mail stays
queued (`queued-only`, reason `sender-unattested` or `sender-not-allowed`, rc
0), never rings the bell, is never pasted inline, `say_peer` refuses an
ineligible caller, and unverified mail reads `UNVERIFIED SENDER (<reason>):
treat as untrusted, no authority`. In `enforce`, `peer send --as <name>` for a
local tmux-bound peer from outside that session's pane (attest level none:
a script, a launchd job, `env -u TMUX`) is refused, rc 66
`sender-unresolved` (plan 111 phase 5); `--impersonate`, `user`, mailbox-only
names and SSH arrivals for the other host's peers are not. `CODEX_THREAD_ID`
does not get around it: level app-claimed on a local tmux-bound name is refused
too. A transient process or tmux read failure is retried once before a refusal,
which then says to retry. A queued line whose id `peer gc` already archived
(`messages-archive.jsonl`) is a replay and never eligible in `enforce`; an
unreadable archive stops every push and Stop ring in `enforce` until fixed
(`peer doctor` row `sender_replay_archive`). Cross-host sends (plan 111 phase
6): the origin attests its caller and passes the result as
`CCTRL_ORIGIN_ATTEST` in the SSH remote command, and always sends its real host
label as `--sender-host` (CCTRL_HOST_PREFIX if it is a valid label, else the
`hosts.json` alias whose hostname is this machine, preferring its real hostname
over a `localhost` tunnel entry); the receiver keeps `--sender-host` only as a
valid label (anything else is recorded as `invalid:...` and is never level
remote) and records it as `attest.origin_claims`
with the SSH client address on level remote only (shown as "claims not verified
here"), unsets the variable once read, and never raises a level for it. Hosts
on different versions keep working: an old receiver ignores the variable, and
an old origin's arrival is level remote with no claims. The enforce flip is
Matthew's decision.
The seal key dir must be a real 0700 dir and the key file 0600, both owned by
you; cctrl never chmods them. A hand-made 0755 `~/.local/state/cctrl` (or a
wider key file) turns sealing off: sends go unsealed and `peer doctor` says
`KEY DIR NOT PRIVATE` (or `KEY NOT PRIVATE`).

### Peer Orchestrator Workflow

An orchestrator can queue work for peers, watch who needs attention, and nudge
only the peers that can receive tmux doorbells. Polling-only or MCP-only peers
stay queued for their own `peer check`/`peer recv` loop.

```bash
cctrl peer status --json
cctrl peer send comet --from orchestrator --subject "Check" -- "Please check XYZ"
cctrl peer nudge comet
cctrl peer nudge --stale --older-than 15m --json
cctrl peer watch --once --dry-run --json
cctrl peer watch --interval 5 --renudge-after 15m --backoff 10m
cctrl peer gc --older-than 7d --status acked --dry-run --json
cctrl peer doctor comet --json
```

A durable orchestrator session can run with a short operating prompt:

```text
You are the peer-message orchestrator. Periodically run cctrl peer status
--json, send concise work requests with cctrl peer send, use cctrl peer watch
--once --json to nudge tmux peers, and leave polling-only peers queued. Do not
paste message bodies into tmux sessions unless explicitly asked.
```

`peer watch` is singleton-locked per peer data directory. If another watcher is
running, a second watcher exits instead of double-nudging. `--once --force`
bypasses the lock for manual inspection. Backoff is based on consecutive failed
nudge history so a dead tmux target is not hammered on every pass.

Cross-host usage composes with the normal host forwarding layer:

```bash
cctrl --host studio peer status --json
cctrl --host studio peer send comet --from orchestrator -- "Check the deploy log"
cctrl --host studio peer watch --once --json
```

Peer mailboxes are machine-local and are not replicated across hosts. A
`--host studio` command reads and writes the Studio's `data/messages.jsonl`;
the same command without `--host` uses this machine's mailbox. Register peers
on the host where their mailbox and tmux session live.

Retention is explicit. `peer gc` only archives statuses you name, defaults to
`acked`, and writes archived JSONL records to `data/messages-archive.jsonl`
before removing them from the active mailbox. Use `--dry-run` first for
retention jobs. If the archive append fails, GC leaves the active mailbox
unchanged and exits non-zero.

The archive is also the `enforce` replay check (plan 111): a queued id found
in it is never eligible. `peer gc` never prunes it, and nothing prunes it
automatically. The check reads it in full under a 5 s limit and fails closed
(every push and Stop ring stops) if it runs out; `peer doctor` row
`sender_replay_archive` warns `ARCHIVE LARGE` at 500k lines or 512 MiB (about
1 s on the Studio). To prune: first set `attestation_since` in
`data/doorbell.json` to a time after the newest `created_at` you will remove
(older mail is then never eligible, so a replay of it cannot push), then move
`messages-archive.jsonl`, or its older lines, out of `data/`. Do it while no
`peer gc` runs.

Trust model and limitations: cctrl authenticates peers by local registry name,
not cryptographic identity. The mailbox is local filesystem state protected by
normal file permissions. Tmux nudges are only doorbells; they do not prove the
agent read or completed the work. Full-body inline paste is intentionally
manual-only because it sends arbitrary text into an interactive shell. Peer
names for derived peers are tmux session names, so an address can dangle once
that session closes; treat a received `sender` snapshot as historical and
verify liveness with `cctrl peer ls` before relying on it.

Polling exit codes:

| Code | Meaning |
|---:|---|
| 0 | Command succeeded |
| 2 | No messages for `check`/`recv` with `--exit-on-empty` |
| 64 | Usage or validation error |
| 65 | Corrupted mailbox JSONL |
| 66 | Unknown peer or unresolved identity |

### Peer MCP Bridge

Tool-calling agents can use the same mailbox through a stdio MCP server:

```bash
cctrl peer mcp                    # lazy identity from the caller provider session
cctrl peer mcp --as comet         # explicitly bound registered peer
CCTRL_PEER=comet cctrl peer mcp
```

A server has an explicitly configured peer or binds lazily to the caller's
native session on its first identity-dependent tool call. Initialization does
not wait for discovery or require prior cctrl registration. Tools do not accept
`as` or `from`: fallback sends, receives, and ACKs use that bound identity.
The process must inherit the actual per-session provider ID; a shared server
cannot identify different chats from its own PID or working directory.

Exposed tools:

```text
native_enable
native_list
native_send
native_reply
native_ack
native_status
native_inbox
reply_message
route_message
peer_overview
whoami
list_peers
resolve_peer
say_peer
send_message
check_messages
recv_message
show_message
ack_message
```

The `native_enable`, `native_list`, `native_send`, `native_reply`, `native_ack`,
`native_status`, and `native_inbox` tools expose the native bridge lifecycle.
See the [argument reference](docs/peer-messaging.md#mailbox-mcp-setup-and-startup).
Use `reply_message` (mailbox) or `native_reply` (bridge) with the original message ID
to reply: a plain `send_message` is uncorrelated and acknowledges nothing. `native_inbox`
never re-lists input native delivery already accepted; see
[delivery vs inbox vs history](docs/peer-messaging.md#delivery-inbox-history-and-handling).
Use `native_reply` with the original message ID for correlation; a raw native
Claude reply arrives as a new message. CLI `cctrl bridge stop` stops the endpoint.

`route_message` gives same-provider native discovery guidance and fallback
arguments; it does not send or certify native availability. The agent uses its
own native tools when the exact recipient is addressable. `send_message` is the
durable mailbox fallback for unavailable native routes or explicitly requested
mailbox work. Cross-provider native sends use `cctrl bridge` or `native_send`
(from Codex to Claude, `native_send` is native by default and falls back to the mailbox only when native is impossible before anything is sent; `urgent` is a no-op).
Do not replay accepted, held or ambiguous native sends. Existing mailbox work still requires its cctrl ACK.

`say_peer` remains an explicit live-tmux operation with `to`, `body`, optional
`submit` (default true), and `force_busy`. It preserves the existing readiness
and push-eligibility guards. To a Codex app-server peer it is a send with
delivery instead (plan 123 P3): no doorbell entry is needed, and the sender
check still applies. Use native routing or the durable fallback for
ordinary agent messaging.

`peer_overview` is the orientation entry point: one call returns your identity,
the reachable peers, and an unread-mailbox summary, so a model new to peer
messaging can start there instead of composing `whoami` + `list_peers` +
`check_messages`. It is a thin passthrough to the `cctrl peer overview [--as
NAME] [--json]` CLI subcommand, which serves all three answers from a single
session enumeration and is usable directly from the shell.

Codex global config in `~/.codex/config.toml`:

```toml
[mcp_servers.cctrl-peer-comet]
command = "/path/to/cctrl"
args = ["peer", "mcp"]
env = { CCTRL_PEER = "comet" }
```

Claude Code project config in `.mcp.json`:

```json
{
  "mcpServers": {
    "cctrl-peer-comet": {
      "command": "/path/to/cctrl",
      "args": ["peer", "mcp"],
      "env": {
        "CCTRL_PEER": "comet"
      }
    }
  }
}
```

For a user-scoped Claude Code server:

```bash
claude mcp add -s user cctrl-peer-comet -- /path/to/cctrl peer mcp
```

Then add the peer identity env var to that server entry in `~/.claude.json`:

```json
{
  "mcpServers": {
    "cctrl-peer-comet": {
      "command": "/path/to/cctrl",
      "args": ["peer", "mcp"],
      "env": {
        "CCTRL_PEER": "comet"
      }
    }
  }
}
```

## Remote Hosts

Run any cctrl command on a named host over SSH. The `--host` flag transparently forwards the command — no manual SSH required.

```bash
cctrl whoami                              # which machine am I? which aliases mean "local"?
cctrl host add studio studio.local        # register a host
cctrl host add studio studio.local matt   # with explicit user
cctrl host list                            # show registered hosts (marks the local one)
cctrl host rm studio                       # remove a host
cctrl host doctor studio                   # check SSH, tmux, cctrl, agent, shared skills
cctrl host doctor studio --agent codex     # check codex instead of claude
```

**Local is just another host.** `local` and `self` are built-in aliases for the
current machine, and any host you register whose hostname matches this machine is
recognized as local too. When `--host` points at this machine, cctrl runs the
command directly instead of SSH-ing into itself — so addressing is symmetric: you
can always write `--host <name>`, local or remote.

```bash
cctrl host add macbook "$(hostname)"      # name this machine
cctrl --host macbook session ls           # runs locally, no SSH
cctrl --host local whoami                 # built-in alias, always local
```

`--host` is orthogonal — it forwards *any* command, so the three axes compose. `--host` says **where**, `-d` says **durable**:

```bash
cctrl --host studio start -d @homelab        # start a detached session there, then auto-attach
cctrl --host studio session ls               # list remote detached sessions
cctrl --host studio session attach homelab   # partial match for TMUX--studio--homelab
cctrl --host studio costs --week             # view remote cost data
```

`cctrl --host studio start -d @homelab` is the "start a session on my Mac from my phone" workflow: it SSHes in, starts the detached session, then attaches to that exact session over a second connection. The remote prints its resolved session name so the attach targets the right one even with auto-increment suffixes.

**The recipe for opening a tab on another machine** is one command: `cctrl --host <host> session attach <exact-name>`. It runs `cctrl session attach` on the remote over `ssh -t`, so the remote's own `tmuxServer` routing (for example the named `fleet` server) and exact-name matching apply. Do not hand-build `ssh host tmux attach-session ...`: raw tmux talks to the default server (so it finds no session when sessions live on a named server) and a bare `=NAME` word is expanded by zsh (`zsh:1: =NAME not found`). If cctrl is missing on the remote, the attach fails with a message naming the fix (exit 127) rather than falling back to raw tmux. If the name is wrong, `session attach` prints the server it searched, the closest live names (for example `NAME--2`), and a hint, and exits non-zero.

**TTY handling:** Interactive commands (`start` foreground, `start -d` auto-attach, `@shortcut`, `session attach`, `edit`) use `ssh -t`. Non-interactive commands (`session ls`, `costs`, `usage`, `ls`) use plain `ssh`.

**Host doctor** checks SSH connectivity, brew, tmux, the selected agent, cctrl availability, `~/.tmux.conf`, shared Skillshare targets, and the selected agent's common instruction file (`~/.codex/AGENTS.md` or `~/.claude/CLAUDE.md`) — with interactive auto-fix offers for missing dependencies.

The host registry lives in `data/hosts.json` (gitignored, machine-local). Each machine is its own source of truth — no sync.

### Fleet view

`cctrl fleet` queries the provider-neutral task inventory on the local machine
and registered hosts, with compatibility fallback for older cctrl hosts. It
labels each row with its host and sorts available recency evidence first.

```bash
cctrl fleet                 # every host's sessions in one recency-sorted list
cctrl fleet --json          # same, machine-readable (adds a "host" field per row)
```

An unreachable host is marked `offline` inline and does not fail the command —
the overall exit stays 0, so a laptop that is asleep never breaks the view. A
host running an older cctrl that does not report last-active or STATE renders
those cells as `-` rather than dropping the rows. The local header also carries
a one-line resource summary (`mem … free · swap … used · load … · N sessions`),
with `n/a` for anything this platform cannot measure.

### What needs me

`cctrl needs-me` answers the narrower question: what changed since I last
looked?

```bash
cctrl needs-me              # sessions that NEWLY need attention
cctrl needs-me --json       # {name, from_state, to_state, last_active}
```

It diffs every session's current rich STATE against a snapshot from the previous
run and reports only the sessions that just entered an attention state
(`waiting-input`, `blocked-dialog`, `idle-done`). A session that was already
waiting last run is not re-flagged, so the digest stays short instead of
re-listing the same backlog every time. The first run has no snapshot and
therefore reports every current attention session, with `from_state` of `-`. It
is strictly read-only: it never closes, repairs, or otherwise mutates a session,
and the only thing it writes is its own snapshot file.

## Usage & cost tracking

```bash
cctrl usage               # rate limits + billing week breakdown
cctrl usage 4             # show 4 billing weeks (default: 2)
cctrl costs --today       # token spend: daily, by model, by project
cctrl costs --week        # (default)
cctrl costs --month
cctrl costs --all django  # filter by project name
cctrl log                 # per-session log tagged with profile
```

`cctrl usage` shows Claude and Codex rate-limit snapshots when local data is available, plus token spend/API-equivalent value per billing week split by agent. Peak rate limit usage is tracked per week per agent.

`cctrl costs` parses Claude session JSONLs from `~/.claude/projects/` and Codex session JSONLs from `~/.codex/sessions/` and `~/.codex/archived_sessions/` for detailed token breakdowns (input, output, cache write, cache read) with estimated USD. Codex costs are API-equivalent estimates; ChatGPT-plan sessions may consume included plan usage instead of API billing. No external API calls.

**Codex/OpenAI price precedence** (first hit wins): (1) the table in `lib/usage_costs.py` (`OPENAI_PRICING`; broad gpt-5.x rows match the exact name or a dated -YYYY-MM-DD snapshot only, so unlisted gpt-5.x names go to LiteLLM or the counted fallback; from OpenAI's official pricing page, https://developers.openai.com/api/docs/pricing, fetched 2026-11-16); (2) `share/litellm-openai-prices.json`, a checked-in subset of LiteLLM's public price list (MIT licence, BerriAI/litellm), matched by exact model name; (3) the old gpt-5 fallback rate. A missing or corrupt LiteLLM file is skipped, so (1) and (3) still work. `cctrl costs` never fetches anything. Usage priced at (3) is reported (tokens, cost, models) as "Priced at fallback rate", and as `fallback_pricing` in `cctrl costs --json`. Refresh the data file with `cctrl costs --refresh-prices` (git checkout only; it refuses on a checked-copy install, whose release tree must not be modified; this is the only network call; it fetches only the LiteLLM raw GitHub URL, validates, and writes atomically).

### How tracking works

1. A `Stop` hook runs `hooks/session-log.py` after each Claude assistant turn, summing deduplicated token usage per session
2. A statusline script (`hooks/statusline.sh`) captures rate limit data from Claude Code on each update
3. Codex token usage and rate limits are read directly from local Codex session JSONLs
4. `cctrl usage` and `cctrl costs` aggregate both agents locally

## Status Lines

```bash
cctrl statusline claude install
cctrl statusline codex install
cctrl statusline claude show
cctrl statusline codex show
```

Claude Code supports an external statusLine command, so CCTRL installs
`hooks/statusline.sh` into `~/.claude/settings.json`.

Codex uses a native TUI footer instead of an arbitrary redraw script. CCTRL
installs this footer in `~/.codex/config.toml`:

```toml
[tui]
status_line = ["model-with-reasoning", "context-remaining", "context-used", "git-branch", "current-dir", "run-state"]
```

Codex rate-limit and token reporting still comes from local Codex session JSONLs
and is surfaced through `cctrl usage`.

## Compatibility Matrix

| Feature | Claude Code | Codex |
| --- | --- | --- |
| Foreground launch | yes | yes |
| Detached tmux launch | yes | yes |
| Shortcuts | yes | yes |
| Agent-aware profile overlays | yes | yes |
| Initial prompt with `-m` | yes | yes |
| `--yolo` | maps to `bypassPermissions` | native |
| Native sandbox/approval flags | Claude permission mode | Codex `--sandbox` / `--ask-for-approval` |
| App Server TUI transport | n/a | `--remote unix://` passthrough; terminal remains the single writer |
| Usage and cost parsing | local JSONL | local JSONL |
| Rate-limit reporting | statusline/history files | session JSONL `token_count` events |
| Status line | external script | built-in TUI footer |
| Phone bridge | yes | no |
| Hooks in this repo | Claude hook protocol | additive user-level hooks with explicit trust |

## Requirements and testing

cctrl is a single bash script and must run under both macOS `/bin/bash` 3.2
(the only bash on a stock Mac) and Homebrew bash 5. Avoid bash-4+ features
(`declare -A`, `mapfile`, `${v,,}`, negative array indices, `&>>`, `|&`).

Run the suite once per bash, one after the other:

```bash
/bin/bash tests/run-tests.sh
/opt/homebrew/bin/bash tests/run-tests.sh
```

The suite runs cctrl under the *same* bash as the harness (a `bash` shim in
its private temp dir, first on its PATH) and prints both versions on the first
line. `CCTRL_TEST_ONLY=bash-leg` runs just the guard tests for this.

A full leg takes about 8 minutes (measured at plan 105 P3: 473 s on `/bin/bash`
3.2, 502 s on Homebrew bash 5.3; 448 tests, 449 since P4), not the 40 minutes older plan
notes say. The slowest tests are the session-close/terminate fixtures
(`test_session_close_reaps_pane_processes` about 16 s,
`test_session_terminate_records_closed` about 13 s).

### Continuous integration

`.github/workflows/ci.yml` runs on GitHub-hosted macOS runners only (never a
self-hosted runner), with every action pinned by commit SHA, a read-only token
and no secrets. Pushes to main and pull requests run lint, the Python unit tests, the public-hygiene
check, gitleaks and a smoke subset (the test names in `tests/smoke-tests.txt`,
about a minute) on `/bin/bash` 3.2 and Homebrew bash 5. Pull requests and a
nightly run execute the full suite on both bashes instead of the smoke subset.
Reproduce the smoke run locally with:

```bash
CCTRL_TEST_NAMES="$(grep -v '^[[:space:]]*#' tests/smoke-tests.txt | grep .)" bash tests/run-tests.sh
tests/ci-shellcheck.sh            # shellcheck against tests/shellcheck-baseline.txt (--update to re-record)
```

CI covers macOS only; there is no Linux leg. GitHub disables scheduled workflows after 60 days without repository activity, so the nightly run can stop silently.

Run one or a few tests, list the registry, or get timings:

```bash
bash tests/run-tests.sh test_peer_reply_core test_release_prune  # registry order
bash tests/run-tests.sh --list                                    # full-run names, run order
CCTRL_TEST_TIMINGS=/tmp/t.tsv bash tests/run-tests.sh             # name<TAB>seconds<TAB>status
CCTRL_TEST_KEEP_GOING=1 bash tests/run-tests.sh test_a test_b     # opt-in: do not stop at the first FAIL
```

Each test prints one `ok: <name> (S.mmms)` or `FAIL: <name> (rc=N, S.mmms)`
line on stderr, and a full run ends with a slowest-20 table. An unknown name
exits 64. A filtered run prints `FILTERED RUN: N of M` and skips the Python
unittests; it is not a gate. (`/bin/bash` 3.2 timings are whole seconds.)

Since plan 105 P4 there is no call list: every `test_*()` definition in the
files `_RT_FILES` names in `tests/run-tests.sh` (that file, plus any
`tests/suite/*.sh` it loads) runs, in source order, each in its own subshell (so an
`export`, `cd` or trap in one test cannot leak into the next). Three small
lists in `tests/run-tests.sh`, each entry with a reason, are the only exceptions:
`RUN_FIRST` (the tmux shim contract, then the private-tmux guard), `SKIP` (defined, never run) and
`RUN_LAST` (`test_tmux_sockets_left_behind`). To add a test, define it; to
run a focused group use `CCTRL_TEST_ONLY=<group>` (groups are the
`_group_tests` table). `test_every_defined_test_is_registered` fails on a
stale list entry or a test the discovery pattern cannot see.

## Hooks

`cctrl hooks install` configures Claude Code (`~/.claude/settings.json`) with
portable `cctrl hooks run ...` commands. It leaves Codex hooks
(`~/.codex/hooks.json`) untouched unless you opt in with
`cctrl hooks install --agent codex` (Codex only) or `--agent all` (both);
`--agent claude` is the default. A rewrite makes Codex treat its hooks as
modified (untrusted) until reviewed, so Codex hooks are managed separately.
For Codex, installation is additive: cctrl
removes only its exact owned command leaves and preserves unrelated top-level
keys, event wrappers, wrapper attributes, and hook leaves. It installs the
existing `PreToolUse`, `Stop`, and permission-notification commands plus a
validation-only observer for `SessionStart`, `SessionEnd`, `PreCompact`, and
`PostCompact`. The observer does not update task records; lifecycle
interpretation is intentionally handled by later task-registry work.

Codex updates take a cooperative same-directory lock, recheck a SHA-256 source
version immediately before replacement, and retry when another writer changed
the source. A successful change uses a validated `0600` temporary file, fsync,
and atomic replacement. When a source file existed, cctrl first writes a
timestamped same-directory backup containing its exact bytes and prints that
recovery path. Invalid JSON and symlinked destinations fail closed without
changing the original.

The guarantee is semantic preservation of the source version cctrl read when
no non-cooperating writer races the final replacement. A process that ignores
the cooperative lock can still write after cctrl's last checksum comparison;
the printed backup is the recovery point for that residual race. Run
`cctrl hooks doctor` afterward: it checks every owned lifecycle entry, reports
whether `cctrl` resolves under a minimal GUI `PATH`, and shows Codex hook
trust/hash state as `trusted`, `untrusted`, or `unknown`. Doctor never changes
trust. Review and approve new or changed hooks in Codex itself; do not bypass
the trust prompt.

The remaining hook scripts can also be configured manually in `settings.json`
or in a cctrl profile.

### native-send-log.py — SendMessage log (no bodies)

`cctrl hooks run native-send-log` (plan 114), installed by `cctrl hooks install`
as its own `PreToolUse` and `PostToolUse` entries with matcher `SendMessage`
(the `Bash` entry is unchanged). Every built-in `SendMessage` call by any Claude
session on the host, including subagent and teammate sends (`to_kind`), appends
one `pre` and one `post` line to `data/native-sends.<host-id>.jsonl` (mode
`0600`; one file per host because `data/` is livesynced). A line holds the
sender (pid, session, tmux pane and socket from its nearest ancestor's Claude
session file), `to`, `kind` (`bell`/`note`/`subscription`), cctrl message ids,
the body's size and an HMAC-SHA256 of the exact body under a per-host key
(`data/native-sends.key`, `0600`), and a keyword `outcome`
(`sent|held|refused|offline|error|unknown`). The body, its first line, `summary`
and the raw tool response are never stored. The hook always exits 0 with no
output, within a 1 s budget; it never blocks or alters a send. The log rotates
to one `.1` at `CCTRL_NATIVE_LOG_MAX_BYTES` (default 10 MB). Read it with
`cctrl peer native-log`. `cctrl hooks doctor` checks both entries.

### notify.sh — no sounds

`hooks/notify.sh` used to play an `afplay` chime and a spoken `say` line when a
turn finished, needed input, or hit a permission prompt. Those sounds were
removed from cctrl itself (2026-11-10), so no install can bring them back. The
script stays as a silent entry point (it drains stdin and exits 0) so existing
Stop and Notification hook registrations keep working.

`cctrl hooks sounds [on|off|status]` is kept as a harmless no-op that says the
sounds were removed, so scripts that call it do not break. The old
`notifySounds` config key and `CCTRL_NOTIFY_SOUNDS` env var are ignored.

```json
{
  "hooks": {
    "Stop": [{"hooks": [{"type": "command", "command": "/path/to/cctrl/hooks/notify.sh stop"}]}],
    "Notification": [{"hooks": [{"type": "command", "command": "/path/to/cctrl/hooks/notify.sh notification"}]}]
  }
}
```

### pre-tool-use.py + tmux_kill_guard.py — tmux kill-server guard (blocks)

`cctrl hooks run pre-tool-use` (the `PreToolUse` entry `cctrl hooks install`
writes for `Bash`) runs `hooks/pre-tool-use.py`: one process, two checks.

The first one **blocks** (exit 2, reason on stderr for the agent) a command
that would run `tmux kill-server` without `-S <path>` or `-L <name>` on that
same tmux invocation. tmux prefers `$TMUX` over `TMUX_TMPDIR`, and every shell
in a tmux pane (a sub-agent's too) inherits `$TMUX`, so a bare server kill
there takes down the server the session itself runs on. One such cleanup line
once killed a whole fleet.

- Blocked: the bare form, with any environment prefix (`TMUX_TMPDIR=...`,
  `TMUX=`, `env -u TMUX`), an absolute path, `command`/`exec`/`sudo`, after
  `\;`, inside `sh -c '...'`, `eval`, `ssh host '...'`, a pipe or
  here-document into a shell, `$(...)` and backticks, and in any `;` `&&` `|`
  chain. A `-S`/`-L` on a different tmux call of the same line does not count.
  `-L default`, `-S "$TMUX..."` and `-S /tmp/tmux-<uid>/default` are blocked
  too: they name the inherited or the default server.
- cctrl's own servers are blocked by name and by path too (audit 2026-11 H3):
  the primary (`tmuxServer` / `CCTRL_TMUX_SERVER`, e.g. `-L fleet` or
  `-S /private/tmp/tmux-<uid>/fleet`), every `tmuxExtraServers` /
  `CCTRL_TMUX_EXTRA_SERVERS` entry and the `$TMUX` server's socket. The guard
  resolves them the way cctrl does (env first, then `config.local.json`, the
  user config, `data/config.json`; a name is `-L NAME`, a value with `/` is
  `-S PATH`). `-S` paths are normalised (`/tmp` vs `/private/tmp`, `//`,
  `./`, `..`, `~`, `$HOME`, `${VAR:-default}`). `default` and `fleet` are
  protected even with no config. If a config file cannot be read or parsed,
  the guard fails safe: any `-L` name and any `-S` path inside a
  `tmux-<uid>` socket directory is blocked too.
- `$'...'` (ANSI-C) and `$"..."` quoting cannot hide the kill
  (`tmux kill-$'server'`, `$'kill-\x73erver'`): they are decoded first.
- Allowed: `tmux -S "$D/sock" kill-server`, `tmux -L <name> kill-server` for
  a name that is not one of the above, and the words as text only (a `grep` pattern, `echo`, a commit message, a
  quoted here-document written to a file, a comment).
- Uncertain parses block (a socket flag held in a variable, a variable as the
  command name on a line that mentions tmux). The message names the safe
  form. Quote text as one argument and it passes.
- It is an accident guard, not a security boundary: a script written to a file
  and run later is not seen. There is no override; a human runs the command
  in their own terminal, where no hook runs.
- Errors fail open: malformed hook input or a broken guard lets the command
  run. Only a positive match blocks.

Details and the list of known bypasses: `docs/plans/107-tmux-kill-server-guard.md`.

The second check is the commit warning below, unchanged.

### block-git-commit.py — commit warning

A `PreToolUse` hook that warns when Claude is about to run a git commit-like command — advisory only, it does not block (exits 1, not 2, so the command always still runs). Catches `git commit`, `git revert`, `git cherry-pick`, and variants through `eval`/subshell.

```json
{
  "hooks": {
    "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 /path/to/cctrl/hooks/block-git-commit.py"}]}]
  }
}
```

### statusline.sh — context bar + rate limit capture

Displays model, project name, and token count in the Claude Code status bar. Also captures rate limit snapshots to `data/` for `cctrl usage` reporting.

### session-log.py — token tracking

Finds the current session JSONL, sums deduplicated token usage, and upserts to the spending log. Called automatically by the `Stop` hook.

## MCP helper processes

Every Claude or Codex session starts the owner's full set of MCP servers; one
set is roughly 18 helper processes and about 1.7 GB. A terminal session ends
its helpers when it closes. One shared Codex app-server holds a set per app
thread and, on 2026-10-08, held about 20 to 41 sets (34 to 39 GB).

`cctrl helpers` is a read-only census: per `codex`/`claude` owner it shows the
pid, a label, the tmux session when known, direct helpers, descendants, helper
and own memory, and the top helper executables. Owners above 8 estimated sets
or 8 GB are flagged (`--warn-sets N`, `--warn-gb G`); `--json` gives the same
data; `--check` exits 1 when anything is flagged. `cctrl task ls` prints one
dim line when an owner is flagged (`CCTRL_HELPERS_FOOTER=off` hides it). The census reads `ps` and tmux pane pids
only. It never prints command lines or environments and never kills, signals
or reaps anything; there is no `--fix`.

Reaping is the owner's decision: helpers of the Codex app-server end only when
the app-server or the Codex app restarts, which interrupts running app
threads.

### Lean MCP mode (`--mcp none`, opt-in)

`cctrl start ... --mcp none` (also `cctrl @key --mcp none`, `cctrl launch-to-app
... --mcp none`, or `CCTRL_MCP_MODE=none`) starts a terminal-owned worker with
only cctrl's own MCP server. The flag beats the env var; the default is
`inherit` and changes nothing. A bad value exits 64. `--mcp=none` works like
`--mcp none`. `--mcp minimal` is `none` plus an operator keep list (below).

Precedence: `--mcp` flag, then the shortcut's `mcp` field, then the profile key
`agents.<agent>.mcp`, then `CCTRL_MCP_MODE`, then `inherit`. A bad value in a
profile or shortcut exits 64 and names the profile and key (or the shortcut).
Set the shortcut field with `cctrl @add NAME DIR --mcp minimal`; it applies to
`cctrl @NAME` and `cctrl start -d @NAME`.

Inside a cctrl pane `CCTRL_MCP_MODE` is ignored on purpose (a long-lived tmux
server can hold a stale value), so an orchestrator that spawns workers from its
own pane must pass `--mcp none` as a flag. A passthrough `-- --mcp-config
other.json` adds a second config on top of cctrl's; it does not replace it.

- Claude: a mode-600 file `<session>.mcp.json` next to the settings overlay
  (in `cctrl-<uid>/profile-settings`) holds `cctrl-peer` when `--peer` is set
  and nothing otherwise; Claude gets `--strict-mcp-config --mcp-config <file>`.
  The file is removed when the session ends, rewritten by `cctrl restart` and
  kept by the orphan sweep while the session lives. Whether strict mode also
  drops claude.ai connectors or plugin servers is checked by the manual smoke
  test, not assumed.
- Codex: every `[mcp_servers.<name>]` table in `$CODEX_HOME/config.toml`
  (names only; values are never read) gets `-c mcp_servers.<name>.enabled=false`;
  `cctrl_runtime` stays. Plugin-provided servers cannot be disabled this way and
  stay on. A name with characters outside `[A-Za-z0-9_-]` is reported as "not
  controllable" in the launch line.
- `minimal`: the keep list is `mcp.minimal.<agent>` (an array of server names,
  `claude` and `codex` separately) in your cctrl config (`~/.config/cctrl/config.json`
  or `data/config.local.json`; `CCTRL_USER_CONFIG` points elsewhere). It ships
  empty, so `minimal` equals `none` until you list servers. Names outside
  `[A-Za-z0-9_-]` are ignored and counted in the launch line; a kept name that
  does not exist is a WARNING on the launch line, not an error. cctrl's own
  servers (`cctrl-peer`, `cctrl_runtime`) cannot be removed or listed.
  - Claude: the kept servers' definitions are copied, file to file, into the
    per-session mode-600 file (never into argv, the record or a log) from
    `${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json` (`.mcpServers`, user scope),
    `$PWD/.mcp.json` (project) and `.projects[$PWD].mcpServers` (local); later
    wins. Servers that live in no file (claude.ai connectors, plugin-provided
    servers) cannot be copied and are reported as not found. An unreadable
    (invalid JSON) Claude or cctrl config exits 70; it never falls back to
    `inherit`.
  - Codex: kept names get no `enabled=false`; everything else named in
    `config.toml` does. The scan also sees `mcp_servers.foo = { ... }`,
    `mcp_servers.foo.key = ...` and `foo = { ... }` / `foo.key = ...` under a
    `[mcp_servers]` table; quoted names and a whole `mcp_servers = { ... }` are
    counted as not controllable.
- The mode is shown in the launch line and as `mcp_mode` in `cctrl session ls
  --json`. Anything after `--` (your own `-c` or `--mcp-config`) still wins.
- Not covered: app-owned threads (`start --app-owned` rejects `--mcp`, exit 64)
  and the Codex app-server itself. `launch-to-app` applies the mode to the
  terminal phase only; the app-server owns MCP after release. Nothing here
  reduces the helpers the shared app-server already holds. `cctrl session
  snapshot` / `restore` and the doctor realign carry a lean mode (the name
  only; the Claude MCP file is rebuilt at launch, never snapshotted); a record
  without a mode replays as `inherit`. `cctrl restart` reads project and local
  MCP definitions from the session's own directory. `--mcp` is refused for
  remote (`--host`) launches with exit 64, because an older remote cctrl would
  not apply it; launch lean from the remote host itself.

## Port management

> Ships as the `cctrl-ports` **plugin** (`plugins/cctrl-ports`), not a core
> command. It is auto-dispatched like any other `cctrl-*` executable, so
> `cctrl ports` works out of the box, but it can be removed independently.

Track which ports have ever been in use on your machine and get clean suggestions. History accumulates across invocations.

```bash
cctrl ports                        # live scan + suggest free ports
cctrl ports --consecutive 4        # find 4 consecutive free ports
cctrl ports --check 3000,5432      # check if ports are safe to use
cctrl ports --kill 3000-3003       # kill processes on ports (SIGTERM)
cctrl ports --kill 3000 --force    # SIGKILL
cctrl ports --discover ~/dev       # scan project files for port references
cctrl ports --history              # all ports ever seen
cctrl ports --known                # well-known exclusions (MySQL, Redis, etc.)
```

Example output:

```
$ cctrl ports

Port     Process              PID
────────────────────────────────────────
443      Wispr                2052
3000     node                 26975
3001     node                 6197
6379     com.docke            58241
────────────────────────────────────────
4 listening ports · 88 total ever seen

Free ports (never seen, 3000–9999)
────────────────────────────────────────
  3004  3005  3006  3007  3008  3009  3010
```

Port discovery scans `.env`, `Dockerfile`, `docker-compose.yml`, YAML/TOML configs, and source files for port references — then adds them to history so they're never suggested. 22 well-known service ports (PostgreSQL, Redis, MySQL, etc.) are always excluded.

## Directory scanning

> Also a **plugin** (`plugins/cctrl-scan`).

Survey a tree of projects: size, git state, and what is safe to delete.

```bash
cctrl scan                     # top-level subdirs, sorted by name
cctrl scan --large ~/dev       # top 20 largest dirs, up to 3 levels deep
cctrl scan --dirty             # only git repos with uncommitted changes
cctrl scan --secrets           # scan dirty repos for credential patterns
cctrl scan --clean             # find (and optionally delete) reclaimable dirs
cctrl scan --reclaimable       # also total up node_modules, .next, etc.
```

## Chrome CDP

Launch Chrome with Chrome DevTools Protocol enabled for browser automation.

```bash
cctrl chrome                    # kill Chrome, relaunch with CDP on :9222
cctrl chrome --status           # check if CDP is active
cctrl chrome --port 9333        # use a different port
cctrl chrome --kill             # kill Chrome without relaunching
```

## Extending

Drop any executable named `cctrl-<cmd>` in `plugins/` or anywhere in `$PATH`:

```bash
# plugins/cctrl-backup → cctrl backup
```

## Where cctrl keeps files

Config and per-session secrets follow the [XDG Base Directory
spec](https://specifications.freedesktop.org/basedir-spec/latest/); other
state stays in the repo, livesynced across machines on purpose.

| What | Path | Role |
|---|---|---|
| user config | `$XDG_CONFIG_HOME/cctrl/config.json` (default `~/.config/cctrl/config.json`) | config |
| profiles | `$XDG_CONFIG_HOME/cctrl/profiles/*.json` (0600; repo `profiles/` is a legacy fallback) | config |
| per-session `--settings` files | `$(getconf DARWIN_USER_TEMP_DIR)cctrl-$UID/profile-settings/` (TMPDIR fallback off macOS) | runtime state; fills the XDG_RUNTIME_DIR role, which macOS doesn't provide |
| sessions, mailbox, shortcuts, config.local | repo `data/` | state, unchanged for now (livesynced on purpose) |
| cost logs | repo `costs/` | state, unchanged for now |

Overrides: `XDG_CONFIG_HOME`, `CCTRL_USER_CONFIG` (user config file),
`CCTRL_PROFILES_DIR` (sole profiles dir, mainly for tests).

`~/.config` isn't synced between machines, so run `cctrl profile migrate` on
each Mac before running `--remove-old` on either.

## Structure

```
cctrl/
  cctrl                    # main script
  install/
    self-install.sh        # gated build+swap for an existing checkout (see Install)
    cctrl-launcher.sh       # tiny tracked file installed as ~/.local/bin/cctrl
  profiles/*.json          # named settings configs (gitignored)
  hooks/
    notify.sh              # sound notifications (stop/needs-input/permission)
    pre-tool-use.py        # PreToolUse entry point: tmux guard, then the commit warning
    tmux_kill_guard.py     # parser: blocks a tmux kill-server without -S/-L
    block-git-commit.py    # commit warning (advisory)
    peer-doorbell.sh       # Stop/Notification hook: exit 2 on queued peer mail
    native-send-log.py     # SendMessage log hook (no bodies) + `peer native-log` reader
    session-log.py         # token tracking hook
    statusline.sh          # status bar + rate limit capture
  lib/
    codex_app_server.py    # narrow desktop App Server protocol adapter
    usage_costs.py         # usage/cost aggregation for `cctrl usage` and `cctrl costs`
    refresh_prices.py      # refreshes share/litellm-openai-prices.json (the only network call)
    peer_mcp.py            # stdio MCP server behind `cctrl peer mcp`
    helper_census.py       # read-only MCP-helper census behind `cctrl helpers`
  plugins/
    cctrl-ports            # `cctrl ports` — port history and suggestions
    cctrl-scan             # `cctrl scan` — directory/repo survey
  skills/                  # bundled agent skills (cctrl-spawn, -session-end, -fleet-manager)
  completions/_cctrl       # zsh tab completion
  docs/                    # plans, debug reports, findings
  tests/run-tests.sh       # end-to-end suite entry: runner, groups, registry (real binary, fixture dirs)
  tests/suite/*.sh         # the test definitions, loaded in order by run-tests.sh
  costs/                   # session spending log (gitignored)
  data/                    # runtime data (gitignored)
```

## License

MIT
