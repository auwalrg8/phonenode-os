# 2027-01-01: M1 build running, S20+ feasibility report, device facts

**Goal:** Start building umbrelOS for arm64 from source, and find out how realistic the Galaxy S20+ is.
**Result:** 🟡 in progress. The build is running; the S20+ looks feasible on the downstream kernel.

## What was done
- **Build plan** for stock arm64 umbrelOS from upstream `packages/os` (`docs/build/01`). Upstream already has a generic arm64 variant and a `BASE_VARIANT` switch.
- **Shared-server problem found before it caused damage:** the test server runs ~52 redroid (Android-in-Docker) containers that depend on the host's arm64 binfmt handlers. The normal build path (`binfmt --install all`) would likely have broken them.
- **Fix:** an isolated x86 KVM VM inside a container (`scripts/os-kvm-builder.sh`). arm64 emulation is registered only inside the VM. The host was verified unchanged.
- **Stock arm64 umbrelOS build started** at 2027-01-01T13:57Z (upstream `661230d`).
- **`-phone` variant designed** (`docs/build/02`): swap only the base stage (no kernel/firmware/ZFS), gzip initramfs, no Rugix on the phone at first, root by partition label, USB networking for bring-up.
- **Kernel requirements** for umbrelOS + Docker (`device/common/`) and a checker script.
- **S20+ (SM-G985F) feasibility** (`docs/build/03-device.md`): mainline Linux isn't ready for this board. The LineageOS 4.19 kernel needs only Kconfig toggles (66/95 required options already met).
- **Read-only check of the real phone** over wireless adb: stock One UI (Android 13), bootloader locked but OEM unlocking allowed, stock kernel 4.19.87 meets 65/95 required options. Its config is saved in the repo.
- **Backup and test-boot guide** (`docs/build/03-device-backup.md`), with EFS/IMEI first.
- **Containerised kernel build** for the S20+ (`scripts/device-build-kernel.sh`).

## What we learned
- Check what else runs on a shared machine before any host-wide change.
- umbrelOS on a 4.19 kernel loses only minor Docker features (CPU pinning, `docker pause`). Nothing umbreld needs.
- Samsung's bootloader ignores the boot image's command line, so it must be compiled into the kernel.

## Next
- Finish the M1 build and boot it in QEMU (web UI screenshot).
- Build the S20+ kernel and check every required option is met.
- Write the stock → unlock → test-boot path (the unlock wipes the phone; the owner decides when).

## Post
- X post draft: `social/x/2027-01-01-build-running.md`
