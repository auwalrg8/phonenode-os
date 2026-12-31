# PhoneNode OS: instructions for Claude Code sessions

## Project goal
Run **real umbrelOS** (getumbrel/umbrel: umbreld, web UI, app store, Docker apps) as the **main OS of an Android phone**. Approach: build umbrelOS from upstream source (`upstream/umbrel/packages/os`), add a `-phone` build variant without the generic Debian kernel/bootloader, and pair it with a phone kernel + device tree + Samsung boot image.

## Hard rules
- **Licence:** umbrelOS is PolyForm Noncommercial 1.0.0. Keep it noncommercial. Keep LICENSE and NOTICE.md intact. Never remove copyright or `Required Notice:` lines. Call it "source-available", not "open source".
- **Branding:** the project is "PhoneNode OS". Never present it as an official Umbrel product. Don't use the Umbrel logo as our brand.
- **upstream/umbrel is read-only.** Never edit files inside the submodule. Put changes in `os/` (patches, overlays, Dockerfile stages that build on upstream).
- **Secrets:** never write passwords, keys, IPs or tokens into the repo, docs, commit messages or memory. The test server is reached with SSH key auth via the host alias `phonenode-server` in `~/.ssh/config`.
- **Devices:** never flash a phone yourself. Write exact commands for the owner to run.
- **Git:** Conventional Commits (`feat(os): …`, `docs: …`, `fix(device): …`). Small commits. Never push or open PRs unless the Lead session or the owner says so.
- Scripts run on Linux: LF line endings, `#!/usr/bin/env bash`, `set -euo pipefail`.

## Sessions and coordination
Several Claude Code sessions work in parallel, each in its own git worktree and branch. The **Lead** session (main branch) coordinates and merges.
- Read `docs/coordination/BOARD.md` at the start of every session. It lists tasks, owners and status.
- Follow `docs/coordination/PROTOCOL.md` for messaging, branches and handoffs.
- Only edit the paths your role owns (listed in the protocol). Ask Lead for anything else.

## Documentation habit
Every meaningful step should leave something committable: a script, a doc section or a progress entry (`docs/progress/TEMPLATE.md`). Record exact commands, versions and commit hashes so anyone can reproduce it.
