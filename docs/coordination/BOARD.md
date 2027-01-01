# Task board

Status: `todo` · `doing` · `blocked` · `review` · `done`. Only Lead edits this file on `main`. Sessions report changes to Lead.

| ID | Task | Owner | Status | Notes |
|---|---|---|---|---|
| T0.1 | Repo skeleton, docs, licence, submodule | Lead | done | M0 |
| T0.2 | Create public GitHub repo `phonenode-os` and push | Lead | done | approved by owner 2027-01-01 |
| T0.3 | Kickoff X post | Owner | todo | draft in `social/x/` |
| T1.1 | Get SSH key access to the test server; record specs (arch, KVM, RAM, disk) | OS-Build | doing | key access works 2027-01-01. x86_64, 16 cores, Docker + buildx present, arm64 binfmt already registered, no qemu-system-aarch64 |
| T1.2 | Read upstream `packages/os` build (build.sh, Dockerfile, vm.sh); write a build plan in docs/build/01 | OS-Build | done | f91a420: plan in docs/build/01 |
| T1.3 | Build stock generic arm64 umbrelOS on the server | OS-Build | todo | after T1.1, T1.2 |
| T1.4 | Boot it in QEMU, reach UI via SSH tunnel, screenshot | OS-Build | todo | |
| T1.5 | Draft scripts/os-build-arm64.sh and scripts/os-vm-arm64.sh (TCG fallback, no sudo, 127.0.0.1-only ports) | OS-Build | done | 9f36a3e, dry-run tested on Windows only |
| T2.1 | Design `-phone` variant without editing the submodule | OS-Build | todo | after M1 |
| T2.2 | **Risk:** Rugix first boot repartitions the whole boot disk. Design a non-repartitioning bootstrap for the phone before anything touches it | OS-Build + Device-Kernel | todo | blocker for M3. Rugix A/B assumes GRUB or Pi tryboot. Proposal: single slot, no Rugix on the phone at first |
| T2.3 | -phone rootfs: install the device kernel's /lib/modules before `update-initramfs`. Use gzip initramfs (COMPRESS=gzip) if the kernel is older than 5.9 | OS-Build | todo | from T3.1 |
| T2.4 | Decide security module for the phone: SELinux off, or AppArmor | Lead (decision) | todo | from T3.1 |
| T3.1 | Write `device/common/kernel-requirements.md` (Docker + umbrelOS needs) | Device-Kernel | done | 8621512 + scripts/device-check-kconfig.sh |
| T3.2 | Research Samsung + postmarketOS: boot.img, Heimdall, recovery test boot, lk2nd | Device-Kernel | todo | folded into T3.3 for the S20+ |
| T3.3 | Port plan for SM-G985F (Galaxy S20+, Exynos 990): state of mainline/postmarketOS support, kernel source, boot.img format, Download mode, Heimdall support | Device-Kernel | doing | model confirmed 2027-01-01 |

## Questions for the owner
- Recovery on the S20+: Lineage Recovery or TWRP? (ROM is LineageOS)
- Approve installing qemu-system-arm, qemu-utils, qemu-efi-aarch64 on the server (for T1.4)
