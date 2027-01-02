# 2027-01-02: M2: the umbrelOS phone build passes all 7 emulator checks

**Goal:** a `-phone` variant of umbrelOS with no PC kernel or bootloader inside, booted the way a phone bootloader hands over (external kernel + initramfs), and proven to work end to end before any phone is touched.
**Result:** ✅ worked, on the second run. The first run found a real bug (below), now fixed.

## What was done
- Build: `-phone` rootfs from upstream 661230d1 through a BuildKit named context, no edits to upstream. 29 min in the build VM, reusing the M1 cache. Debian stand-in kernel 6.12.118+deb13-arm64; the real S20+ kernel comes next.
- Image: `phonenode-sd.img` (two GPT partitions, phonenode-root 8G + phonenode-data), sha256 `51e97cd5dca95f5e5cc81f76f3176ebd64493c3aaf87fc64f69debc854250404`. Stays on the server.
- Test: QEMU TCG, 4 vCPU / 4 GiB, direct `-kernel/-initrd`, cmdline `root=PARTLABEL=phonenode-root`, a 64G disk over the 10 GiB image, fresh disk for each run.
- Commits: 447c407 (fix), 2fb42d2 (test record), merged as b6d5da0. Earlier in M2: 1b982ea (initramfs format check).

| # | Check | Result |
|---|---|---|
| 1 | Boots to the web UI | pass, ~2 min |
| 2 | Onboarding | pass |
| 3 | One app installs, opens, runs in Docker | pass (Excalidraw) |
| 4 | Account and app survive a reboot, app restarts | pass |
| 5 | Data partition grows to fill the disk on first boot, unchanged on the second | pass (2 GiB → 56 GiB) |
| 6 | Initramfs fits the S20+ recovery budget | pass, 11,066,165 of 23,367,680 bytes (stand-in kernel) |
| 7 | Docker data is on the data partition | pass |

Not testable in QEMU, so not counted: the USB network gadget, the recovery boot path, the real S20+ kernel, microSD.

## What broke / what we learned
- First run, check 5 failed: growing the data partition while it was mounted made udev re-announce the device, and systemd unmounted `/data` and every bind mount under it. Docker then wrote to the 8G root partition without any error. On a phone, the Bitcoin chain would have filled the root. Fix: grow offline, before `/data` is mounted (design D7a in docs/build/02).
- That failure was silent. Docker and umbreld now have `RequiresMountsFor=/data /var/lib/docker /home`, so a missing data partition stops the node instead.
- The initramfs starts with an uncompressed cpio (already-compressed modules) before the gzip archive. Both our image check and the S20+ recovery repack now accept this.
- Open: on the discarded first run, a login failed with "Incorrect password" about 15 minutes after it worked. Not reproduced on the fixed image. Watch for it on the phone.

## Next
- The owner's S20+ checklist is unblocked: [docs/build/03-owner-checklist.md](../build/03-owner-checklist.md).
- Build `-phone` against the real S20+ kernel and re-measure check 6; Device-Kernel builds the Test boot 1 recovery image.

## Evidence
- ![onboarded](../build/02-m2-check2-onboarded.png) ![app](../build/02-m2-check3-app-open.png) ![after reboot](../build/02-m2-check4-dashboard-after-reboot.png)
- Full record: [docs/build/02-phone-variant.md](../build/02-phone-variant.md)

## Post
- X post draft: `social/x/2027-01-02-m2-phone-build.md` · link once posted:
