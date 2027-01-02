# Task board

Status: `todo` · `doing` · `blocked` · `review` · `done`. Only Lead edits this file on `main`. Sessions report changes to Lead.

| ID | Task | Owner | Status | Notes |
|---|---|---|---|---|
| T0.1 | Repo skeleton, docs, licence, submodule | Lead | done | M0 |
| T0.2 | Create public GitHub repo `phonenode-os` and push | Lead | done | approved by owner 2027-01-01 |
| T0.3 | Kickoff X post | Owner | todo | draft in `social/x/` |
| T1.1 | Get SSH key access to the test server; record specs (arch, KVM, RAM, disk) | OS-Build | done | key access works 2027-01-01. x86_64, 16 cores, Docker + buildx present, arm64 binfmt already registered, no qemu-system-aarch64 |
| T1.2 | Read upstream `packages/os` build (build.sh, Dockerfile, vm.sh); write a build plan in docs/build/01 | OS-Build | done | f91a420: plan in docs/build/01 |
| T1.3 | Build stock generic arm64 umbrelOS on the server | OS-Build | done | 2027-01-01, ~7 h in the isolated VM: umbrelos-arm64.img 9.3 GiB + .update bundle. Final Rugix mv needed sudo; fixed in f8c70ea (--rugix-sudo, VM only). Record in docs/build/01 |
| T1.4 | Boot it in QEMU, reach UI via SSH tunnel, screenshot | OS-Build | done | 8db6bee: umbrelOS 2.1.1 UI in ~2 min under TCG, screenshot docs/build/01-t14-umbrelos-ui.png. **M1 done.** App install carried to M2 |
| T1.5 | Draft scripts/os-build-arm64.sh and scripts/os-vm-arm64.sh (TCG fallback, no sudo, 127.0.0.1-only ports) | OS-Build | done | 9f36a3e, dry-run tested on Windows only |
| T2.1 | Design `-phone` variant without editing the submodule | OS-Build | done | a583b7e, docs/build/02 |
| T2.5 | Implement -phone (M2 a–f): bake + named context (proven), phone base, stand-in kernel, overlay, SD image, direct-kernel boot | OS-Build | done | b6d5da0: **M2 gate 7/7 pass** in QEMU (docs/build/02). D7a fix: grow offline before /data |
| T2.2 | **Risk:** Rugix first boot repartitions the whole boot disk. Design a non-repartitioning bootstrap for the phone before anything touches it | OS-Build + Device-Kernel | done | single slot, no Rugix on the phone; our grow-data only touches our own two-partition disk (M2 check 5) |
| T2.3 | -phone rootfs: install the device kernel's /lib/modules before `update-initramfs`. Use gzip initramfs (COMPRESS=gzip) if the kernel is older than 5.9 | OS-Build | todo | from T3.1 |
| T2.4 | Decide security module for the phone: SELinux off, or AppArmor | Lead (decision) | done | owner 2027-01-01: SELinux off for first boot, AppArmor later |
| T3.1 | Write `device/common/kernel-requirements.md` (Docker + umbrelOS needs) | Device-Kernel | done | 8621512 + scripts/device-check-kconfig.sh |
| T3.2 | Research Samsung + postmarketOS: boot.img, Heimdall, recovery test boot, lk2nd | Device-Kernel | todo | folded into T3.3 for the S20+ |
| T3.4 | Backup and test-boot procedures for **both** Lineage Recovery and TWRP (docs/build/03) | Device-Kernel | done | 5007dd9: docs/build/03-device-backup.md | owner decision 2027-01-01 |
| T3.5 | Second device: Galaxy Note 10 Lite (Exynos 9810). Quick feasibility notes after T3.3 | Device-Kernel | done | 39f7787: docs/build/03-device-note10lite.md |
| T3.6 | Build the LineageOS universal9830 kernel (y2s) with our fragment + SELINUX_BOOTPARAM + CONFIG_CMDLINE, LLVM=1 LLVM_IAS=1, in a labelled container on the server (cross-compile, no binfmt) | Device-Kernel | done | 691f533: 94/94 required, LTO on, Image 43.4 MB, built in ~8 min |
| T3.7 | Repack LineageOS recovery.img (24.0 base, 69,009,408 B = partition size) with our kernel + initramfs (rootfs on microSD) | Device-Kernel | in progress | New recovery image without fbcon: recovery-20270102T115018Z (2e6ca10c…, kernel -p0d90e4a7, initrd a4f34a96…), 04244e2. Waiting for OS-Build's post-QA y2s SD image; then new hand-over folder + 5b hashes. Old testboot1 files (acbf49e8…) superseded. Owner testing on hold |
| T3.3 | Port plan for SM-G985F (Galaxy S20+, Exynos 990): state of mainline/postmarketOS support, kernel source, boot.img format, Download mode, Heimdall support | Device-Kernel | done | 1eecc9d: start on downstream LineageOS 4.19 (66/95 required options met, all gaps are Kconfig toggles). Mainline is phase 2 |

| T3.8 | S20+ is on **stock firmware with a locked bootloader**. Write the unlock + vbmeta-disable + Odin/Heimdall recovery-flash path, and get root for the EFS backup (TWRP or Magisk) | Device-Kernel | done | 6afaead: docs/build/03-device-stock-path.md. Lineage Recovery for root/EFS, samloader-rs to flash, stock vbmeta kept |
| T3.9 | Bring-up debug initramfs (busybox): USB NCM + telnet/shell **before** mounting root, logs root-mount failures, optional "boot the real initramfs" chain. Also the size fallback if Debian's initramfs is over budget | Device-Kernel | done | cf73617..77f86af: 1.0 MB busybox, reproducible, 6/6 QEMU tests. Phone test image built (recovery-20270101T152530Z) |
| T3.10 | **Test boot 0** (first phone test, after the owner unlocks): debug initramfs + our kernel in recovery, **no microSD**. Proves the kernel boots, USB NCM + telnet, SD/UFS naming. Add it as step 5a in docs/build/03-device-stock-path.md | Device-Kernel | done | 3c8f65e. Image built at 63e70fb: RNDIS + shell mode, sha256 76d7f0d0…41a4, on the server. Waits for the owner's unlock |
| T3.11 | Owner checklist, one page from stock to Test boot 0 | Device-Kernel | done | 213a6c9: docs/build/03-owner-checklist.md |
| T4.1 | M4 research: S20+ Wi-Fi chip, driver and firmware loading outside Android (vendor blobs, NVRAM), charging/charge-limit sysfs, USB-OTG host + power, thermal. Which work on the 4.19 kernel under Debian | Device-Kernel | done | 6fab9de: docs/build/04-device-m4-notes.md |

| T4.2 | y2s device overlay in `device/samsung-y2s/overlay/` (copied into the SD image at packaging): charge limit (batt_full_capacity=80), locally administered Wi-Fi MAC from machine-id → /sys/wifi/mac_addr before NetworkManager, thermal logging + userspace cap | Device-Kernel | done | 1597843..f57e3c8: charge limit, Wi-Fi MAC, thermal; 26/26 tests |
| T4.3 | Wi-Fi firmware extraction script: owner's own stock AP package → lpunpack vendor → /lib/firmware files. Output stays on the owner's machines, never committed (.gitignore guard) | Device-Kernel | done | 3ebcb31..12a2595: 23/23 tests, own liblp reader; first real run needs the owner's AP package |
| T2.7 | -phone build with the real y2s kernel (`os-build-phone.sh --device-kernel`), re-measure check 6, SD image for Test boot 1 | OS-Build | done | d409dc0: initramfs 10,470,580 B of 23,367,680, pure gzip. SD image (≥ 11 GiB card) handed to Device-Kernel |
| T2.8 | Watch for the "Incorrect password" seen once on the discarded M2 run | OS-Build | open | not reproduced on the fixed image |
| T3.12 | Backport f_ncm OS-descriptor support (interface.ncm + os_desc_table) into the y2s kernel, so NCM + WINNCM works on Windows 10 | Device-Kernel | built, device test pending | Patch 0002 (c3f3186), build -p0e2046a2 on the server, not exported. 4 device checks in 03-device.md after Test boot 1; RNDIS stays until they pass. **Test boot 1 stays on -p0d90e4a7: OS-Build's post-QA SD image must use export device-kernel-y2s-20270102T095544Z** |
| T2.10 | Virtual phone rig: QEMU arm64 `virt`, virtio-gpu portrait screen, virtual touch, virtual microSD from the release .img.xz, phone-style boot, noVNC web view (localhost + tunnel), QMP screenshot/touch automation | OS-Build | todo | M2b. Owner decision 2027-01-02 |
| T2.11 | Kiosk layer in the -phone image: full-screen umbrelOS on the device display, touch, on-screen keyboard, auto-start, blank/wake; device-neutral, can be turned off | OS-Build | todo | M2b |
| T2.12 | User-journey QA on the virtual phone: onboarding on screen, install/open/uninstall apps, settings, reboot, power cycle; report, fix, retest until Lead signs off | OS-Build + Lead | todo | M2b, after T2.10 + T2.11 |
| T3.13 | S20+ display + touch on the 4.19 kernel: DRM/KMS or fbdev, simple-framebuffer, backlight, touch driver; what the kiosk needs on y2s | Device-Kernel | done | f7f2dd2 + 3836187: fbdev only (dpu30 DECON, command-mode panel, userspace pans), evdev MT touch, software rendering. **fbcon crash found and fixed**: old Test boot 0/1 images replaced (new TB0 95912d41…). docs/build/03-device-display.md |
| T4.5 | Phone calls feasibility on the S20+ (Shannon modem, RIL, ModemManager/oFono): research note only | Device-Kernel | done | c60e0cc: **not feasible with open software** (no Shannon stack; Halium route = months + EFS risk; no VoLTE). Alternatives: VoIP/Matrix over Wi-Fi, USB LTE modem. docs/build/04-device-calls.md |
| T2.6 | `os-phone-image.sh --device-overlay <dir>` copies a device overlay into the rootfs at packaging, plus optional `--firmware-dir` for owner-supplied blobs (never in published artifacts) | OS-Build | done | b200160 + 1149b79, server-tested (5 cases) |

## Questions for the owner
- **Real-device testing is ON HOLD (owner, 2027-01-02)** until the virtual phone passes M2b. The checklist stays ready: docs/build/03-owner-checklist.md
- Demo VM (tunnel, localhost:8080) was restarted on `-cpu cortex-a76` (2027-01-02); your account and apps are kept. Please try one file search in Files to confirm search works now
- Back up personal data on the S20+ (68 GB used) before any bootloader unlock, which wipes the phone
- microSD card ≥ 64 GB for the S20+
- Note 10 Lite: exact model number and what it runs
- Exact model number of the Note 10 Lite (Settings → About phone)
