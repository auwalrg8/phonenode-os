# M2: The "-phone" build variant

> Status: **T2.1 design written (not implemented or tested yet).** Owner: OS-Build session. Depends on M1 finishing (T1.3 build running on the option-B VM).

## Goal
Build the same umbrelOS userland as stock, **without** the generic Debian kernel, firmware, ZFS DKMS and GRUB/Rugix image. A phone kernel, DTB and initramfs from `device/` then boot it from the microSD card. M2 is done when this rootfs boots under QEMU `virt` with a kernel that isn't in the rootfs (`-kernel/-initrd`), the same way the Samsung bootloader hands over.

## Inputs
- M1 build plan, `01-umbrelos-arm64-qemu.md` section 6: what ties stock to generic hardware.
- Device-Kernel: `device/common/kernel-requirements.md` (T3.1) and `docs/build/03-device.md` (T3.3):
  - first boot on LineageOS **4.19** downstream,
  - booted from **recovery**,
  - **rootfs on microSD**,
  - the bootloader **ignores the boot.img cmdline**, so arguments go in `CONFIG_CMDLINE` + `CMDLINE_EXTEND`, and the root device must be addressed by `PARTLABEL`/fixed PARTUUID,
  - access over a USB gadget + SSH.
- Owner decisions (BOARD T2.4, 2027-01-01): **SELinux off** for first boot (`selinux=0`), AppArmor later.
- umbreld source at `661230d`:
  - `rugix-ctrl` is only used for OTA updates (`update/rugix.ts`), `system commit` (`system/system.ts`, wrapped in try/catch), factory reset (`system/factory-reset.ts`) and the UAS blacklist (`blacklist-uas.ts`).
  - The data directory is `/home/umbrel/umbrel` (`umbrel.service`), reached through the upstream fstab's bind of `/data/umbrel-os/home`.
  - Device detection is SMBIOS or a Pi `cpuinfo` match. Anything else is treated as generic.

## Design

### 1. Build mechanics: swap one stage, don't edit upstream

Upstream's final stage is `FROM umbrelos-base${BASE_VARIANT} AS umbrelos`. With `BASE_VARIANT=-phone` it asks for `umbrelos-base-phone`, a stage upstream doesn't define. BuildKit resolves a `FROM` name from a **named build context** first, so we supply `umbrelos-base-phone` from our own Dockerfile. Upstream files stay untouched.

- `os/phone/umbrelos-base-phone.Dockerfile` (ours) defines the phone base (section 2).
- **Preferred wiring: `docker buildx bake`** with `os/phone/docker-bake.hcl`:
  - target `umbrelos-base-phone`: our Dockerfile; contexts `upstream-os = upstream/umbrel/packages/os` (for `build-steps/`) and `device-kernel = <dir from device/>` (section 3).
  - target `umbrelos-phone`: `dockerfile = upstream/umbrel/packages/os/umbrelos.Dockerfile`, `context = upstream/umbrel`, `target = "umbrelos"`, `args = { BASE_VARIANT = "-phone" }`, `contexts = { umbrelos-base-phone = "target:umbrelos-base-phone" }`, output `type=tar`.

  Bake links the two targets in one build graph: no registry, no image export/import, and one shared cache.
- Fallback if bake misbehaves: build the phone base with `--output type=oci,dest=…,tar=false`, then run `scripts/os-build-arm64.sh --base-variant -phone --root-fs-only --build-context umbrelos-base-phone=oci-layout://…`. The script's wrapper mode already exists.
- **Pins come from upstream, not copies.** Our Dockerfile declares the same `ARG`s (`DEBIAN_VERSION`, `DEBIAN_IMAGE_SNAPSHOT_DATE`, `DEBIAN_IMAGE_DIGEST`, `APT_SNAPSHOT_DATE`, `SOURCE_DATE_EPOCH`). The build script reads their values from `umbrelos.Dockerfile` with `sed` and passes them in, so a submodule bump can't leave the phone base on a different Debian snapshot.
- **First check in T2.x:** prove that BuildKit v0.34.1 resolves `FROM umbrelos-base-phone` to the named context, with a trivial base. If it doesn't, fall back to a generated copy of the Dockerfile plus a patch in `os/patches/`, applied outside the submodule.

### 2. What `umbrelos-base-phone` contains

Same as upstream `umbrelos-base`, minus the hardware layer:

| Upstream `umbrelos-base` | Phone base | Why |
|---|---|---|
| `debian:trixie@<digest>` + `build-steps/initialize.sh "${APT_SNAPSHOT_DATE}"` | **same** (copied from the `upstream-os` context) | identical apt snapshot, `RESUME=none`, systemd-sysv |
| DKMS no-signing config | drop | no DKMS |
| `linux-image-arm64`, `linux-headers-arm64` (backports 7.3) | **drop** | kernel comes from `device/` |
| `initramfs-tools` | **keep** | the final upstream stage runs `update-initramfs -u -k all` |
| `zfs-dkms` (rebuilt) + `zfsutils-linux` | **drop** both | no headers to build against. ZFS is only used for multi-disk RAID (`hardware/raid.ts`, the data-mount script); a phone has one data disk. The final stage guards `zgenhostid` with `command -v` |
| `firmware-linux`, `-intel-*`, `-mediatek`, `-nvidia-graphics` | **drop** | PC hardware. Phone Wi-Fi/GPU firmware comes from `device/` in M4 |
| NVIDIA/microcode/amdgpu checks | n/a | `TARGETARCH=amd64` only |
| — | **add** device kernel modules + initramfs (section 3) | T2.3 |
| — | **add** phone overlay (section 5) | boot/data mounts, USB gadget, initramfs config |

Everything after the base (networking, Docker, umbreld, UI, LiteRT-LM, watchman, libvirt) comes **unchanged** from upstream's `umbrelos` stage. **Known leftovers**, to trim only if they cause trouble: `acpid` (phones have no ACPI), libvirt/QEMU for Umbrel Machines (TCG only, no KVM on Samsung EL1), and the `nvidia-persistenced` drop-in (inert without the unit).

### 3. Device kernel, modules and initramfs (T2.3)

The phone base takes a named context **`device-kernel`**, produced by Device-Kernel (T3.6) as a directory:
```
device-kernel/
  lib/modules/<kver>/...     # `make modules_install INSTALL_MOD_PATH=…` incl. modules.dep
  boot/config-<kver>         # the kernel .config (mkinitramfs checks it for RD_* support)
  KERNEL_VERSION             # <kver>, one line
```
In the phone base:
1. `COPY --from=device-kernel lib/modules/ /lib/modules/`, then `COPY boot/config-*` to `/boot/`.
2. `/etc/initramfs-tools/conf.d/phonenode.conf`: `COMPRESS=gzip` (kernel 4.19 < 5.9 has no zstd) and `MODULES=dep` (only what this kernel needs, smaller).
3. **`update-initramfs -c -k "$(cat KERNEL_VERSION)"`.** This matters: upstream's final `update-initramfs -u -k all` only *updates* existing initramfs files. Upstream gets its first one from the kernel package's postinst. We have no kernel package, so the phone base must create it (`-c`). The final stage then regenerates it after copying the overlay, as upstream intends, so umbrelOS's `init-top` scripts and udev rules end up inside.
4. The initramfs `/boot/initrd.img-<kver>` is a build output: Device-Kernel packs it into `recovery.img` (T3.7) with the kernel and DTB.

For the **M2 QEMU test**, Debian's own `linux-image-arm64` kernel plays the "device kernel". A small helper stage installs it in a throwaway container and exports `vmlinuz`, `/lib/modules/<kver>` and `config-<kver>` in the same `device-kernel/` layout. That exercises exactly the path the phone uses, with a kernel that isn't in the rootfs. It also tests `COMPRESS=gzip`, which works with any kernel.

### 4. Boot without Rugix: single slot (phase 1 of T2.2)

Rugix Ctrl needs a boot flow (GRUB or Pi tryboot) to pick A/B slots, and its first-boot bootstrapping repartitions the boot disk. **Phase 1 ships no Rugix on the phone:**

- The rootfs tar from the bake is **not** fed to Rugix Bakery. `rugix-ctrl` is added by the Bakery layer, not the Dockerfile, so it's simply absent. We package the tar ourselves (section 6).
- Root: the kernel mounts the microSD root **read-write** directly. No overlay, no A/B:
  `CONFIG_CMDLINE` (Device-Kernel) = `root=PARTLABEL=phonenode-root rootwait rw selinux=0 console=tty0 loglevel=4`, appended after the bootloader's `androidboot.*` args.
- `/data`: our overlay replaces `/etc/fstab` with a `/data` mount first, then upstream's binds verbatim:
  `PARTLABEL=phonenode-data  /data  ext4  defaults,noatime  0  2`.
  systemd orders the bind mounts (`/home`, `/var/lib/docker`, `/var/log`, …) after `/data`. On first boot the directories `/data/umbrel-os/{var/log,home}` must exist. The image builder creates them by moving the rootfs's `/data` contents onto the data partition, which is what upstream's Dockerfile prepared (`mv /var/log /home → /data/umbrel-os/`).
- **What stops working without Rugix** (acceptable for first boot, must be listed in the release notes):
  - OTA updates (`rugix-ctrl update install`),
  - factory reset (`rugix-ctrl state reset`),
  - the `system commit` after updates (the error is caught and logged),
  - the UAS-blacklist commit.
  
  Recovery mode on a failed data mount (Rugix's in-RAM fallback) is also lost: a failed `/data` mount drops to systemd emergency mode instead.
- **Phase 2 (T2.2 proper, later):** Rugix Ctrl as init with bootstrapping **disabled** and fixed partitions on the SD card (`config`, `system-a/b`, `data` by PARTLABEL), and a custom boot flow that writes the next slot into a file the initramfs reads. Only after a design review with Device-Kernel. Never on UFS.

### 5. Phone overlay (`os/phone/overlay/`, copied in the phone base)

Applied **in the base**, so upstream's overlay (copied later in the final stage) still wins on any file both define. We therefore avoid overlapping paths, except `/etc/fstab`, which must be replaced **after** upstream's overlay. So the fstab change is done in the packaging step (section 6), not the base.

| File | Purpose |
|---|---|
| `/etc/initramfs-tools/conf.d/phonenode.conf` | `COMPRESS=gzip`, `MODULES=dep` |
| `/etc/systemd/system/phonenode-usb-gadget.service` + `/opt/phonenode/usb-gadget` | configfs USB **NCM** gadget (UDC autodetected from `/sys/class/udc`). Needs `USB_CONFIGFS_NCM` (Device-Kernel fragment) |
| `/etc/NetworkManager/system-connections/phonenode-usb.nmconnection` (0600) | `usb0`, `ipv4.method=shared` (`10.42.0.1/24`, NM's dnsmasq hands the laptop an address). `dnsmasq-base` is already installed upstream |
| `/etc/hostname`-style identity | leave upstream's `umbrel` for now. Rename only with the branding work |

SSH is already enabled upstream (user `umbrel`, default password `umbrel`, changed at onboarding). From the laptop: `ssh umbrel@10.42.0.1`, UI at `http://10.42.0.1`.

### 6. Packaging: rootfs tar → microSD image (`scripts/os-phone-image.sh`, OS-Build)

Input: the bake's tar. Output: `phonenode-sd.img` (raw, GPT) plus `SHA256SUMS`. Device-Kernel's recovery image (kernel + DTB + our initramfs) is separate.

| # | PARTLABEL | Size | FS | Content |
|---|---|---|---|---|
| 1 | `phonenode-root` | 8 GiB | ext4 | rootfs tar, minus `/data/*`, with the phone `/etc/fstab` |
| 2 | `phonenode-data` | 2 GiB in the image, grown to fill the card on first boot (`systemd-repart` or a one-shot `growpart` unit, **SD card only**, matched by PARTLABEL) | ext4 `-m 0.5`, label `data` | `/data/umbrel-os/…` from the tar |

- The image is built in a container with loop devices (no host sudo), the same way Rugix Bakery runs.
- The owner writes it to the **microSD** on the laptop (`dd`/Etcher), never to the phone's UFS. The exact command goes in `docs/build/03`, owned by Device-Kernel.
- Fixed filesystem UUIDs and `SOURCE_DATE_EPOCH`, as upstream does for reproducibility.

### 7. M2 test under QEMU

```
qemu-system-aarch64 -machine virt,gic-version=3 -cpu max -accel tcg,thread=multi -smp 4 -m 4096 \
  -kernel device-kernel/vmlinuz -initrd out/initrd.img-<kver> \
  -append "root=PARTLABEL=phonenode-root rootwait rw selinux=0 console=ttyAMA0" \
  -drive file=phonenode-sd.img,if=virtio,format=raw \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:8080-:80 -device virtio-net-pci,netdev=n0
```
No UEFI, no GRUB, and the kernel isn't inside the rootfs. `scripts/os-vm-arm64.sh` gets a `--direct-kernel` mode for this, run in the same tooling container. Done when the UI loads through the tunnel and `docker run hello-world` works in the VM.

### 8. Work breakdown (proposed board entries)

| # | Task | Owner |
|---|---|---|
| a | Prove named-context resolution of `FROM umbrelos-base-phone` (trivial base, bake) | OS-Build |
| b | `os/phone/umbrelos-base-phone.Dockerfile` + `docker-bake.hcl` + pin extraction, `scripts/os-build-phone.sh` | OS-Build |
| c | Debian-kernel stand-in for `device-kernel/` (QEMU) | OS-Build |
| d | Phone overlay: initramfs conf, USB NCM gadget, NM shared connection | OS-Build |
| e | `scripts/os-phone-image.sh` (GPT SD image, fstab, data grow) | OS-Build |
| f | `os-vm-arm64.sh --direct-kernel` + M2 QEMU boot | OS-Build |
| g | `device-kernel/` export from the y2s build (modules, config, KERNEL_VERSION) + `CONFIG_CMDLINE` above + `USB_CONFIGFS_NCM` | Device-Kernel |

## Open questions
1. **For Device-Kernel:** is `PARTLABEL=` resolution enough in the 4.19 kernel without an initramfs? Here the initramfs does it (`initramfs-tools` uses blkid/udev), so it should be fine. Confirm that `CONFIG_CMDLINE` can carry `root=PARTLABEL=…`.
2. **For Lead:** the image keeps upstream's hostname `umbrel` and default credentials. Is that OK for test builds, with a rename deferred to branding?
3. Is the Umbrel Machines stack (libvirt/QEMU, over 1 GB) worth trimming for the first phone image? Proposal: no, keep the userland identical to stock until it boots.

## Steps
_To be filled in when implementation starts._
