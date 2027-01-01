# M2: The "-phone" build variant

> Status: not started. Owner: OS-Build session.

## Goal
A `umbrelos-base-phone` stage that builds the same umbrelOS userland **without** the generic Debian kernel and bootloader, so a phone kernel, DTB and initramfs from `device/` can boot it.

## Design notes
- Don't edit `upstream/umbrel`. Use `os/patches/` or a wrapper Dockerfile in `os/`.
- Test under QEMU `virt` with `-kernel`/`-initrd` pointing at an external kernel, as close as possible to how a phone bootloader hands over.

## Inputs collected so far (for T2.1 design)
From the M1 build plan (`01-umbrelos-arm64-qemu.md` section 6) and Device-Kernel's T3.1 (`device/common/kernel-requirements.md`), relayed by Lead on 2027-01-01:
- **Stage swap without a submodule edit:** build with `BASE_VARIANT=-phone` and `--build-context umbrelos-base-phone=docker-image://…` built from our own Dockerfile in `os/` (`scripts/os-build-arm64.sh --base-variant -phone --build-context …`). Still to verify that BuildKit resolves the missing stage name to the named context.
- **Drop** from the base: `linux-image/headers-arm64`, firmware packages, ZFS DKMS, the GRUB/EFI Rugix target. Keep `initramfs-tools`, because the final upstream stage runs `update-initramfs -u -k all`.
- **Device kernel modules before initramfs (T2.3):** the device kernel's `/lib/modules/<ver>` must be in the rootfs before `update-initramfs` runs. Otherwise `-k all` has nothing to build.
- **Initramfs compression:** the S20+ downstream kernel is 4.19. Kernels older than 5.9 can't unpack zstd, and Debian defaults to zstd, so set `COMPRESS=gzip` in `/etc/initramfs-tools/initramfs.conf` (or a `conf.d` file) for the phone variant.
- **Rugix (T2.2):** first phone builds are **single-slot, with Rugix bootstrap/repartitioning disabled**, so nothing can repartition the phone's eMMC/UFS. The A/B slot choice normally comes from GRUB/Pi tryboot, and there's neither on the phone.
- **cgroup v2 is mandatory** (systemd 257), so the kernel config must provide it (Device-Kernel owns this).
- **No KVM on the phone:** Umbrel Machines (libvirt/QEMU) would be TCG-only. It's a candidate to slim out of the phone image later.

## Steps
_To be filled in._
