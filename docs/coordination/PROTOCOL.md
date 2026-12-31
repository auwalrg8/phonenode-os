# Coordination protocol

PhoneNode OS is worked on by several Claude Code sessions in parallel, coordinated by the **Lead** session.

## Sessions, branches, owned paths

| Session | Branch | Worktree | Owns (may edit) |
|---|---|---|---|
| Lead | `main` | main repo folder | everything. Merges other branches, edits BOARD.md, README, docs/progress, social/ |
| OS-Build | `os-build` | `../phonenode-worktrees/os-build` | `os/`, `scripts/os-*`, `docs/build/01-*`, `docs/build/02-*` |
| Device-Kernel | `device` | `../phonenode-worktrees/device` | `device/`, `scripts/device-*`, `scripts/flash*`, `docs/build/03-*`, `docs/hardware.md` |
| Mobile-UX (later) | `mobile-ux` | `../phonenode-worktrees/mobile-ux` | `ui/` (overlays only) |

Need a change outside your paths? Ask Lead.

## Messaging

- Sessions find each other with `ListAgents` and talk with `SendMessage`.
- When a session starts, it sends Lead: `"<Role> online. Read BOARD.md. Picking up <task id>."`
- Report on: task done, blocked, or a decision needed. Keep messages short: what, result, commit hash, next step.
- Lead assigns tasks by message **and** by updating BOARD.md. BOARD.md is the source of truth if they disagree.
- If Lead is unreachable, write the question under "Questions for Lead" in your own branch's `docs/coordination/inbox-<role>.md` and continue with other work.

## Branch flow

1. Work and commit on your own branch only.
2. Before reporting done, rebase on `main` (`git fetch` isn't needed: worktrees share the repo, so just `git rebase main`).
3. Lead reviews and merges into `main`. Sessions never merge into `main` themselves.
4. Nobody pushes to GitHub except Lead, and only with owner approval.

## Shared resources

- **Test server:** only OS-Build uses it unless Lead assigns otherwise. SSH host alias `phonenode-server`. Work in `~/phonenode/<role>/` on the server. Don't touch other users' files or services.
- **Phone:** nobody flashes it. Device-Kernel writes commands; the owner runs them.
