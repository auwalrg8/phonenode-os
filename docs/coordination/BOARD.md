# Task board

Status: `todo` · `doing` · `blocked` · `review` · `done`. Only Lead edits this file on `main`. Sessions report changes to Lead.

| ID | Task | Owner | Status | Notes |
|---|---|---|---|---|
| T0.1 | Repo skeleton, docs, licence, submodule | Lead | done | M0 |
| T0.2 | Create public GitHub repo `phonenode-os` and push | Lead | blocked | waiting for owner approval |
| T0.3 | Kickoff X post | Owner | todo | draft in `social/x/` |
| T1.1 | Get SSH key access to the test server; record specs (arch, KVM, RAM, disk) | OS-Build | blocked | owner adds the public key |
| T1.2 | Read upstream `packages/os` build (build.sh, Dockerfile, vm.sh); write a build plan in docs/build/01 | OS-Build | todo | can start now, no server needed |
| T1.3 | Build stock generic arm64 umbrelOS on the server | OS-Build | todo | after T1.1, T1.2 |
| T1.4 | Boot it in QEMU, reach UI via SSH tunnel, screenshot | OS-Build | todo | |
| T2.1 | Design `-phone` variant without editing the submodule | OS-Build | todo | after M1 |
| T3.1 | Write `device/common/kernel-requirements.md` (Docker + umbrelOS needs) | Device-Kernel | todo | can start now |
| T3.2 | Research Samsung + postmarketOS: boot.img, Heimdall, recovery test boot, lk2nd | Device-Kernel | todo | can start now |
| T3.3 | Device-specific port plan | Device-Kernel | blocked | needs exact model number |

## Questions for the owner
- Exact phone model number, SoC, ROM and recovery
- Approve creating the public GitHub repo
- Add the Lead SSH public key to the test server
