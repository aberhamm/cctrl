# Fleet Manager — role doctrine

The canonical doctrine for the **fleet manager** role (orchestrating a fleet of
concurrent cctrl-managed Claude Code sessions) is the skill itself — a single source
of truth, no duplicated copy to drift:

➡️ **[`skills/cctrl-fleet-manager/SKILL.md`](../skills/cctrl-fleet-manager/SKILL.md)**

It opens with the role model (two kinds of orchestrator, the ask rule and exit
78) and covers the one-fleet-manager guard and `--succeeds` handover, the core
"manage, don't do hands-on work" rule, the two-mode **autonomy
model** (auto-pilot / manual) with its always-confirm set and session-close gate,
the monitor → decide → sequence loop, tmux driving gotchas, resource gating, and the
handoff / startup-hang lessons.

The doctrine is deliberately free of environment specifics (cctrl is public).
Concrete probe endpoints, service inventory, SSH map, and the standing role brief
live only in the operator's private infra repo.

## Native process discovery with chm

`cctrl fleet` can include a host that runs `chm sessions --json` instead of
`cctrl task ls --json`. Configure the host registry's optional `chm` object as
documented in the README. This source is inventory-only: Claude and OMP rows
retain chm's status evidence, but every action capability is unsupported because
no tmux owner was established. A chm warning or transport failure is visible in
the fleet-v2 host block; failures make the fleet partial without hiding healthy
hosts. This does not change `cctrl session ls` or grant the fleet manager a new
control path.

See also: [`skills/README.md`](../skills/README.md) and the per-repo counterpart,
[`docs/cctrl-repo-orchestrator.md`](./cctrl-repo-orchestrator.md). A companion stack-watcher
(sentinel) role is environment-specific and kept in the operator's private infra
repo, not here.
