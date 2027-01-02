# M2: The "-phone" build variant

> Status: **T2.1 design done; M2 tasks a–f implemented (commit below), task (a) proven on the server, b–f dry-run tested only.** Owner: OS-Build session. Real b–f runs wait for T1.3 (the build VM is busy).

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
- **Checked (task a, 2027-01-01):** BuildKit v0.34.1 resolves `FROM <stage>${BASE_VARIANT}` to the named context when the Dockerfile lacks that stage. See Steps.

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
2. `/etc/initramfs-tools/conf.d/phonenode.conf`: `COMPRESS=gzip` (kernel 4.19 < 5.9 has no zstd) and `MODULES=list` (only what `/etc/initramfs-tools/modules` names; see Decisions D1).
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
| `/etc/initramfs-tools/conf.d/phonenode.conf` | `COMPRESS=gzip`, `MODULES=list` |
| `/etc/systemd/system/phonenode-usb-gadget.service` + `/opt/phonenode/usb-gadget` | configfs USB **NCM** gadget (or RNDIS with `--usb-function rndis`, D11), UDC autodetected from `/sys/class/udc`, netdev renamed to `usb0` after bind. Needs `USB_CONFIGFS_NCM` (Device-Kernel fragment) |
| `/etc/NetworkManager/system-connections/phonenode-usb.nmconnection` (0600) | `usb0`, `ipv4.method=shared` (`10.42.0.1/24`, NM's dnsmasq hands the laptop an address). `dnsmasq-base` is already installed upstream |
| hostname | **`phonenode`** (Lead 2027-01-01), so it never collides with a real Umbrel on the LAN (`phonenode.local`). Set at packaging, because upstream's overlay (copied after the base) writes `/etc/hostname` = `umbrel`. UI and branding stay stock |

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
2. ~~Hostname and credentials~~: answered by Lead 2027-01-01. Hostname `phonenode`; credentials stay upstream behaviour (user created in onboarding). Umbrel Machines stays in the first image.
3. ~~Trim Umbrel Machines?~~ No (Lead 2027-01-01): keep the userland identical to stock until it boots.

## Implementation (tasks a–f)

| Task | Files |
|---|---|
| a | `os/phone/probe/` (Dockerfile, `base-phone.Dockerfile`, `docker-bake.hcl`); `scripts/os-build-phone.sh --probe` |
| b | `os/phone/umbrelos-base-phone.Dockerfile`, `os/phone/docker-bake.hcl`, `scripts/os-build-phone.sh --device-kernel <dir>` |
| c | `os/phone/stand-in-kernel.Dockerfile`; `scripts/os-build-phone.sh --stand-in-kernel` |
| d | `os/phone/overlay/`: `etc/initramfs-tools/conf.d/phonenode.conf`, `phonenode-usb-gadget.service` + `opt/phonenode/usb-gadget`, `phonenode-usb.nmconnection`, `phonenode-grow-data.service` + `opt/phonenode/grow-data` |
| e | `scripts/os-phone-image.sh` + `os/phone/make-sd-image.sh` (runs in `phonenode/kvm-builder:2`, which gains `e2fsprogs`, `fdisk`) |
| f | `scripts/os-vm-arm64.sh --kernel/--initrd/--append` (own overlay `overlay-arm64-phone.qcow2`; `reflash` clears both) |

Run order, in the build VM once T1.3 is done:
```bash
scripts/os-build-phone.sh --stand-in-kernel            # stand-in kernel, then the -phone rootfs tar
scripts/os-phone-image.sh --rootfs ~/phonenode/os-build/phone/<run>/umbrelos-root-arm64-phone.tar
# fetch phonenode-sd.img, initrd.img-<kver>, device-kernel-standin/vmlinuz to the host, then (tooling container):
scripts/os-kvm-builder.sh boot-arm64 -- --image <…>/phonenode-sd.img --kernel <…>/vmlinuz --initrd <…>/initrd.img-<kver>
```

## Decisions (made by OS-Build while the owner delegated to Lead, 2027-01-01)

| # | Decision | Why |
|---|---|---|
| D1 | `MODULES=list` instead of the designed `MODULES=dep` | `dep` works out the modules from the *running* system's root device. Inside a Docker build that's the build container, so the result would be wrong or the build would fail. `list` is deterministic. The device-kernel export can add an `initramfs-modules` file (the stand-in lists virtio + ext4; the y2s kernel has no modules, so nothing) |
| D2 | Empty `/lib/modules/<kver>` is supported: `mkdir -p`, `depmod`, then `update-initramfs -c` | Device-Kernel: the y2s kernel builds no modules (Image + DTB only). `depmod` writes an empty `modules.dep`, so initramfs-tools runs normally |
| D3 | Hostname and `/etc/fstab` are set at **packaging** (`make-sd-image.sh`), not in the base overlay | Upstream's final stage copies its overlay (`/etc/hostname` = `umbrel`, `/etc/fstab`) after our base, so base files at those paths would be overwritten |
| D4 | ext4 built with `-O ^orphan_file,^metadata_csum_seed` | e2fsprogs 1.47 turns on `orphan_file`, which Linux only knows from 5.15. The phone kernel is 4.19 |
| D5 | SD image built without loop devices (`mkfs.ext4 -d` + `sfdisk` on a file, container root, **no `--privileged`**) | Nothing privileged on shared hosts. Works the same on the host, in the VM or on a laptop |
| D6 | Root partition type = arm64 root (Discoverable Partitions GUID), data = Linux filesystem. Fixed disk, partition and filesystem UUIDs | Tools can tell root from data by type; reproducible images like upstream's. The kernel still finds root by `PARTLABEL=phonenode-root` (Device-Kernel's fixed cmdline) |
| D7 | First-boot data grow (`phonenode-grow-data`) only acts on a disk with **exactly** two partitions (counted by `TYPE=part` via `lsblk -P`, so unlabeled ones count, and again independently from `/sys/block/<disk>/*/partition`), labelled `phonenode-root` then `phonenode-data`, with root and data on the same disk | It can't ever touch the phone's UFS (dozens of Android partitions). ~~Uses `sfdisk` + online `resize2fs`, once (marker `/data/.phonenode-data-grown`)~~ **Corrected, see D7a** |
| D7a | **Design fix (2027-01-01, M2 first QEMU boot):** grow **offline, before `/data` is mounted**. `phonenode-grow-data.service` has `DefaultDependencies=no`, comes after the two by-partlabel `.device` units and before `systemd-fsck@…phonenode-data` and `data.mount`, and is wanted by `local-fs.target`. Steps: `sfdisk --no-reread` (relocate the backup GPT, then grow partition 2), `partx -u`, `udevadm settle`, `e2fsck -f -p`, `resize2fs`. It refuses if the partition is mounted. It is idempotent by geometry (the partition ends within 1 MiB of the disk end and ext4 fills it), so there's no marker file. `docker.service` and `umbrel.service` get `RequiresMountsFor=/data /var/lib/docker /home` drop-ins | The original online grow broke the boot. Growing while `/data` was mounted made udev re-announce `vda2`; `data.mount` is bound to its by-partlabel device, so systemd stopped it and every bind mount under it, grow-data included. Journal: `[32.428] EXT4-fs (vda2): resized filesystem to 14679803` → `[32.472] EXT4-fs: error -4 creating inode table initialization thread` → `[32.499] phonenode-grow-data.service: Failed with result 'signal'` → `Unmounted var-log.mount … data.mount`. `var-lib-docker.mount` stayed dead, so Docker wrote to the 8G root. Upstream never hits this because Rugix's pre-init mounts `/data` before systemd, and upstream's fstab has no `/data` line. The drop-ins make a missing data mount stop the node loudly instead of filling the root |
| D8 | The phone build defaults to upstream's builder name (`umbrelos-buildkit-v0.34.1`) | In the build VM this reuses T1.3's cache, so only the phone base and stages after it rebuild. Shared stages (UI, LiteRT-LM, avahi, watchman) come from cache |
| D9 | USB gadget: configfs NCM, Linux Foundation multifunction IDs (`1d6b:0104`), MACs derived from `/etc/machine-id`, skips cleanly without a UDC (QEMU) | Standard configfs setup; stable addresses per device; the same rootfs boots in QEMU |
| D10 | Probe (task a) ran on the **host** with a dedicated `phonenode` buildx builder, not in the build VM | Native amd64 and tiny, so no emulation and no binfmt are involved. The VM stays untouched while T1.3 runs |
| D11 | After binding, the gadget script renames the function's netdev to `usb0` (`ip link set … name usb0`). It reads `functions/<f>/ifname` only after the UDC bind. `--usb-function rndis` (build arg `USB_FUNCTION`, stored in `/etc/default/phonenode-usb-gadget`) adds RNDIS with Microsoft OS descriptors for older Windows hosts. NCM stays the default | Device-Kernel (T3.9): on the y2s kernel the NCM netdev only appears at bind, is named `ncm0`, and its ifname is read-only. Reading ifname before bind dereferences a NULL net_device. Renaming keeps one NetworkManager profile (`usb0`) for every kernel and function, and matches the debug initramfs. The phone's UDC is `10e00000.dwc3`; it is still auto-detected from `/sys/class/udc` |
| D12 | T2.6: `os-phone-image.sh --device-overlay <dir>` copies a device overlay into the root at packaging (root-owned, existing directory modes kept). It refuses an overlay that contains `/data`, `/etc/fstab`, `/etc/hostname`, `/etc/hosts` or `/etc/phonenode-kernel-version`. Units are enabled with symlinks built from their `[Install]` `WantedBy=`/`RequiredBy=`. If the overlay ships `*.preset` files, only their `enable` lines count; otherwise every unit it ships with an `[Install]` section is enabled. Template units need a `.wants` symlink in the overlay | docs/decisions.md: device files live in `device/<model>/overlay/`, and the rootfs stays device-neutral. The tooling image has no systemctl, and these symlinks are exactly what `systemctl enable` creates. The fixed files are set by packaging itself (D3) |
| D13 | T2.6: `--firmware-dir <dir>` copies owner-supplied firmware into `/usr/lib/firmware` (root, 0644). The directory must be outside the repository. Both scripts print a warning, BUILD-INFO gets `firmware=owner-supplied` (otherwise `firmware=none`), `/etc/phonenode-image-info` is written in the root, and `NOT-FOR-DISTRIBUTION.txt` is written next to the image (removed again by a packaging run without firmware) | docs/decisions.md: BCM4375 firmware is never committed or distributed. The markers keep an owner-only image from being mistaken for a publishable one. `/usr/lib` because the rootfs is usrmerged (`/lib` is a symlink) |
| D14 | A device kernel export may pin the USB gadget function with a `USB_FUNCTION` file. `os-build-phone.sh` takes it as the default and refuses a contradicting `--usb-function`. The y2s export pins `rndis` | The y2s kernel's f_ncm can't do OS descriptors (no `interface.ncm`; `use=1` with NCM panics), so Windows 10 can't bind NCM there. The choice travels with the kernel that causes it and can't be lost by forgetting a flag |

## How-to: run the `-phone` image as a demo VM and open it from a Windows PC (T2.9)

This is for walking through PhoneNode OS in a browser before it goes on a phone. It uses the image that ships (the `-phone` variant), not the stock M1 image. Reasons: the UI is the same umbrelOS 2.1.1, but the `-phone` image is what the S20+ runs. It has the phone's single-slot boot without Rugix, the `/data` partition that grows on first boot (D7a) and the phone overlay. The stock image only proves upstream builds (M1).

Use the newest stand-in-kernel build that has the D7a grow fix (at the time of writing `phone/20270101T225857Z`), on a fresh overlay so onboarding starts from zero.

**Update (all app ports):** the forwards now come from `tools/phone-viewer/ports.txt`. It has one `local:server` line for every app in `getumbrel/umbrel-apps` (463 ports at d2184ab1, plus the UI and app auth). `boot-arm64` reads it by default (`--ports-file`), and so does the owner's `start-tunnel.ps1`, so the `$PORTS` loop below is no longer needed. The guest port is the local port, except `8080`, which is guest 80. Regenerate the file on the server after the app store changes:

```bash
git -C ~/phonenode/os-build/tmp/umbrel-apps pull --ff-only
scripts/os-app-ports.sh --apps-dir ~/phonenode/os-build/tmp/umbrel-apps \
    --out tools/phone-viewer/ports.txt --keep tools/phone-viewer/ports.txt
```

Ports taken on the host are moved 10000 higher (8085 → 18085 as before). `--keep` keeps the server ports already in use by our running forwards.

**1. On the server: boot it** (TCG, 4 vCPU / 4 GiB, fresh 64G overlay). `boot-arm64` runs QEMU in a detached container (`docker run -d`), so it keeps running after SSH logs out. No tmux is needed. Use absolute paths, because the container doesn't share your working directory.

```bash
O=$HOME/phonenode/os-build; R=$O/phone/20270101T225857Z
# fresh overlay: move the old one aside (or: os-vm-arm64.sh reflash, which deletes it)
mv $O/vm-state/overlay-arm64-phone.qcow2 $O/vm-state/overlay-arm64-phone.old.qcow2 2>/dev/null || true
PORTS="2000 2100 2101 2102 2105 3006 3003 3007 3001 3000 2019 8081 2283 8096 32400 8123 8082 8095 8089 8384 8240 8385 9000 7421 4422 8087 5678 2876 9091 8094 4533 13378 8091 4848 1880 3030 9925 27829 7017 5007 8786 2349 7575 5056 4498 8088 8008 8989 7878 9696"
FW=""; for p in $PORTS; do FW="$FW --forward-port $p:$p"; done
FW="$FW --forward-port 18085:8085"   # Gitea: 8085 is taken on the shared host
$O/phonenode-os/scripts/os-kvm-builder.sh boot-arm64 -- \
    --image $R/phonenode-sd.img --kernel $O/phone/device-kernel-standin/vmlinuz \
    --initrd $R/initrd.img-6.12.118+deb13-arm64 $FW
```

`boot-arm64` stops before starting QEMU if any of these host ports is already taken, because one failed hostfwd makes QEMU exit. Every forward binds to 127.0.0.1 only. The UI answers on `127.0.0.1:8080` after about 1.5 min (TCG).

**Forwarded ports.** The UI on 8080 (guest 80) and guest SSH on 2222 (SSH stays off in umbrelOS until the owner enables it). The app-auth proxy on 2000. Each umbrelOS app is served on its own port, taken from `port:` in the app's `umbrel-app.yml` in `getumbrel/umbrel-apps` (read at d2184ab1, 2026-12-31). Forwarded apps: bitcoin 2100, lightning 2101, electrs 2102, bitcoin-knots 2105, mempool 3006, btcpay-server 3003, lnbits 3007, ride-the-lightning 3001, thunderhub 3000, public-pool 2019, nextcloud 8081, immich 2283, jellyfin 8096, plex 32400, home-assistant 8123, pi-hole 8082, adguard-home 8095, vaultwarden 8089, syncthing 8384, tailscale 8240, uptime-kuma 8385, portainer 9000, file-browser 7421, excalidraw 4422, photoprism 8087, n8n 5678, open-webui 2876, transmission 9091, qbittorrent 8094, navidrome 4533, audiobookshelf 13378, code-server 8091, nostr-relay 4848, node-red 1880, grafana 3030, mealie 9925, stirling-pdf 27829, libretranslate 7017, actual 5007, ittools 8786, paperless 2349, homarr 7575, jellyseerr 5056, nginx-proxy-manager 4498, element 8088, synapse 8008, sonarr 8989, radarr 7878, prowlarr 9696, and gitea on host 18085 → guest 8085. QEMU's hostfwd takes no port ranges, so each port is its own rule.

**Another app later.** Look up its `port:` and add a forward to the running VM (QMP `hostfwd_add`, 127.0.0.1 only). It refuses a host port that is already taken:

```bash
~/phonenode/os-build/phonenode-os/scripts/os-kvm-builder.sh forward 5000          # 127.0.0.1:5000 -> guest 5000
~/phonenode/os-build/phonenode-os/scripts/os-kvm-builder.sh forward 15000:5000    # if 5000 is taken on the host
~/phonenode/os-build/phonenode-os/scripts/os-kvm-builder.sh forwards              # list them
```

A runtime forward is lost when the VM restarts. Add it to `$PORTS` for the next boot. The owner's tunnel also needs the new port (step 2).

**2. On the Windows PC: one SSH tunnel for all ports** (PowerShell, uses the `phonenode-server` alias from `~/.ssh/config`):

```powershell
$p = 8080,2000,2100,2101,2102,2105,3006,3003,3007,3001,3000,2019,8081,2283,8096,32400,8123,8082,8095,8089,8384,8240,8385,9000,7421,4422,8087,5678,2876,9091,8094,4533,13378,8091,4848,1880,3030,9925,27829,7017,5007,8786,2349,7575,5056,4498,8088,8008,8989,7878,9696
$a = @($p | ForEach-Object { '-L'; "${_}:127.0.0.1:$_" }) + @('-L', '8085:127.0.0.1:18085')
ssh -N @a phonenode-server
```

Leave that window open, then browse to `http://localhost:8080`. Apps open on `http://localhost:<port>`, which is why the PC needs the same port numbers as the guest (Gitea's 8085 is mapped back here). If a port is already used on the PC, ssh prints `bind ... failed` for it and keeps the rest.

**3. Phone-sized view.** umbreld sends no `X-Frame-Options`, but every response (UI, `/trpc`, app-auth on 2000) carries `Content-Security-Policy: ... frame-ancestors 'self'`. So the UI can't be put in an `<iframe>` on a page from another origin (another port counts as another origin); the browser refuses to render it. Without changing umbreld, the easy option is the browser's device emulation: F12 → device toolbar (Ctrl+Shift+M) → a custom device 412 × 915, DPR 3.5 (the S20+ viewport). A phone-frame page would need a reverse proxy that serves the frame page and the UI on one origin, or that strips `frame-ancestors`. Neither is set up.

**Stop / reset:**
`os-kvm-builder.sh stop-arm64` stops it. The next `boot-arm64` reuses the overlay (the account is kept). For a fresh start, move the overlay aside as in step 1.

## Steps

### 2027-01-02: T2.9 forwards for every store app

The owner installed Cashu.me (port 3194, not forwarded). `os-kvm-builder.sh forward 3194` was added at 09:10:58Z. Then `scripts/os-app-ports.sh` generated `tools/phone-viewer/ports.txt` from getumbrel/umbrel-apps d2184ab1:
- 464 apps, 463 distinct `port:` values.
- 91 apps have dependencies, and all are apps in the same repo, so their ports are already covered.
- No app uses guest 80, 2000 or 2222; nothing was skipped.
- Remapped because the host port is taken: 3100→13100 (core-lightning-rtl), 4000→14000 (ordinals), 5037→15037 (changedetection-io), 5173→15173 (stash), 8000→18000 (zeronote), 8085→18085 (gitea), 8765→18765 (mattermost), 8787→18787 (readarr), 11434→21434 (ollama).

The other 412 forwards were added to the running VM with `forward` (log: `logs/t29-forward-all.log`). `forwards` now shows 466 `HOST_FORWARD` rules (SSH, UI, app auth and 463 app ports), so no app needed a restart. `boot-arm64 --dry-run` with the file gives `--http-port 8080` plus 464 `--forward-port`. `start-tunnel.ps1`'s parser reads 465 forwards, a command line of about 10.8k characters.

### 2027-01-02: T2.9 demo VM for the owner (`-phone` stand-in build, fresh overlay)

Booted `phone/20270101T225857Z` (phonenode_os 8ca5e7a1, D7a grow fix, stand-in kernel 6.12.118+deb13-arm64) on a fresh 64G overlay, following the how-to above. Scripts were at 2705e73, delivered to the server checkout as a git bundle (no push). The M2-gate overlay was kept as `vm-state/overlay-arm64-phone.m2-gate-20270101T225857Z.qcow2`. Results:
- The UI answered HTTP 200 on 127.0.0.1:8080 about 80 s after the container started. `phonenode-grow-data.service` finished before /data was mounted.
- `forwards` lists 53 `HOST_FORWARD` rules, all on 127.0.0.1. 11434 (ollama API, no UI) was left out and Gitea moved to 18085, because both ports are taken on the shared host.
- `curl -sI http://127.0.0.1:8080/`: no X-Frame-Options; CSP includes `frame-ancestors 'self'` (the same on `/trpc` and on :2000).
- No account was created and guest SSH was not enabled: the owner does onboarding.

### 2027-01-02: S20+ images use RNDIS; y2s SD image rebuilt for Test boot 1 step 5b

Lead decision (main 21aa4a0), from a Device-Kernel finding: the y2s `f_ncm.c` has only half an OS-descriptor backport. There's no `interface.ncm`, and `os_desc/use=1` with NCM is a NULL write in `ncm_bind` (f_ncm.c:1557-1559) that panics the kernel. ca1f731's guard only writes `use=1` when `functions/<f>/os_desc/interface.<f>` exists, so it avoids the panic, but Windows 10 can't bind NCM on this kernel. `f_rndis` is complete, **so S20+ images use RNDIS** (MS OS descriptor `RNDIS`/`5162001`). NCM with WINNCM stays the default for other devices. Device-Kernel tracks a proper backport as T3.12.

**Making it durable (D14).** The device kernel export can pin the function with a `USB_FUNCTION` file (one word, `ncm` or `rndis`, whitespace trimmed). `os-build-phone.sh` (a4957af) takes it as the default, refuses an explicit `--usb-function` that contradicts it, and writes `usb_function_source` to BUILD-INFO. Without the file the default stays ncm. Agreed with Device-Kernel: their export `device-kernel-y2s-20270102T063844Z` (device c8d3e8b, `EXPORT_USB_FUNCTION` in `scripts/device-build-kernel.sh`) carries `USB_FUNCTION=rndis`; its SHA256SUMS hashes to `c3177c76a05c1006fe3b1c5683919955685b6dd5c70dd7a6b7ac18303e2cb6cf`, and its kernel files are identical to 051753Z. It lives with the kernel because the kernel causes the limit, and every y2s build passes the export, so no flag or packaging option can be forgotten. Dry-run checks: no file → ncm (default); file rndis → rndis (device kernel export); file rndis + `--usb-function ncm` → refused; bogus value → refused.

Rebuild (started before a4957af existed, so it used the old export with an explicit flag):

```bash
# build VM, phonenode-os at clean origin/main 041cb7b
scripts/os-build-phone.sh --device-kernel ~/phonenode/os-build/phone/device-kernel-y2s-20270102T051753Z --usb-function rndis
scripts/os-phone-image.sh --rootfs ~/phonenode/os-build/phone/20270102T063800Z/umbrelos-root-arm64-phone.tar
```

| Output (`~/phonenode/os-build/phone/20270102T063800Z/`, host and VM) | sha256 |
|---|---|
| `phonenode-sd.img`: **the one for Test boot 1** (replaces `277fb653…` and `b10e26f5…`, both NCM) | `6a4ce04372a6bf70c4985768a27ce959938a6c02baccd7d24e582885025acfdc` |
| `initrd.img-4.19.325-cip126-st10-phonenode-g0d6cd86ea14b` (10,470,580 bytes, `gzip:10470580`) | `213f4e6f70d7a8383218652e92f38749f4908b6856d739c33070dcee73d4120f`, byte-identical across all three y2s runs |

The rootfs `/etc/default/phonenode-usb-gadget` says `USB_FUNCTION=rndis`, and BUILD-INFO has `usb_function=rndis`. Sent to Device-Kernel for step 5b. RNDIS on the phone is untestable in QEMU (no USB device controller); it's first verified at Test boot 1 on the owner's Windows 10 PC.

### 2027-01-02: WINNCM OS descriptor for NCM; y2s SD image rebuilt for Test boot 1

Found by Device-Kernel on the owner's Windows 10 Pro 22H2 (build 19045), read only. The inbox `C:\Windows\INF\usbncm.inf` matches only `USB\MS_COMP_WINNCM`; its generic `USB\Class_02&SubClass_0d&Prot_00` line is commented out. Our NCM gadget sent no Microsoft OS descriptor, so Windows 10 would show an unknown device and 10.42.0.1 would be unreachable. Fix ca1f731 (approved by Lead): `usb-gadget` sets the OS descriptor for both functions (`os_desc/use=1`, `b_vendor_code=0xcd`, `qw_sign=MSFT100`, `ln -s configs/c.1 os_desc/`, class EF/02/01). For ncm that's `interface.ncm/compatible_id=WINNCM` with no sub ID; for rndis it stays `RNDIS` + `5162001`. Without configfs OS descriptor support it logs a warning. Linux and macOS ignore OS descriptors. **RNDIS stays the documented fallback** (`os-build-phone.sh --usb-function rndis`).

**Not testable in QEMU** (no USB device controller). First verified on the owner's Windows 10 PC at Test boot 1: the gadget should appear as a network adapter, not an unknown device.

Rebuilt in the build VM (phonenode-os 4481889 with the two gadget files from ca1f731 copied in, as a note line in BUILD-INFO records), same y2s export. Run `~/phonenode/os-build/phone/20270102T055611Z/` (host and VM):

| Output | sha256 |
|---|---|
| `phonenode-sd.img` (replaces `b10e26f5…` from run 20270102T051904Z for Test boot 1) | `277fb6537384aab307661f591aa47a9d0110102da0e8e1bbc483ba3e0e0537ef` |
| `initrd.img-4.19.325-cip126-st10-phonenode-g0d6cd86ea14b` (10,470,580 bytes, `gzip:10470580`) | `213f4e6f70d7a8383218652e92f38749f4908b6856d739c33070dcee73d4120f`, **identical** to the previous run |

The rootfs copy of `/opt/phonenode/usb-gadget` contains the WINNCM block. Both paths and hashes went to Device-Kernel, who repacks the recovery image from this run's initrd.

### 2027-01-02: T2.7 `-phone` build with the real y2s kernel (for Test boot 1)

Device-Kernel export `device-kernel-y2s-20270102T051753Z` (made by `scripts/device-build-kernel.sh export` at 11d7363; its SHA256SUMS hashes to `30deaae95909a2488c5b5e5e976b5390985dde212926efd8afe902552527932b`, and `sha256sum -c` is OK). Kernel `4.19.325-cip126-st10-phonenode-g0d6cd86ea14b`, 0 `.ko` files (everything built in), no `initramfs-modules`. I read it in place on the host and copied it into the build VM.

```bash
# in the build VM, phonenode-os at origin/main e39e256
scripts/os-build-phone.sh --device-kernel ~/phonenode/os-build/phone/device-kernel-y2s-20270102T051753Z   # 28 min, exit 0
scripts/os-phone-image.sh --rootfs ~/phonenode/os-build/phone/20270102T051904Z/umbrelos-root-arm64-phone.tar
```

| Output (`~/phonenode/os-build/phone/20270102T051904Z/`, host and VM) | Size | sha256 |
|---|---|---|
| `initrd.img-4.19.325-cip126-st10-phonenode-g0d6cd86ea14b` | 10,470,580 bytes | `213f4e6f70d7a8383218652e92f38749f4908b6856d739c33070dcee73d4120f` |
| `phonenode-sd.img` | 11 GiB raw (4.4G sparse) | `b10e26f5a283b5a62509211fa2701040fffb9d5e8ade629d82312b7a34dfdebe` |

**Check 6 for the real kernel: pass.** The initramfs is `10470580 bytes (limit 23367680); segments: gzip:10470580`, a single gzip stream: **the early cpio segment is gone** (with the stand-in kernel it held the `*.ko.xz` modules). That leaves 12,897,100 bytes of headroom. The paths went to Device-Kernel for the Test boot 1 repack.

Kernel checks for umbrelOS on 4.19, from the export's `boot/config-*` (confirmed by Device-Kernel): cgroup v2 controllers cpu/io/memory/pids, `CGROUP_BPF`, `BPF_SYSCALL`, `CGROUP_DEVICE`, all namespaces, `OVERLAY_FS`, `VETH`, `BRIDGE(_NETFILTER)`, `IP_NF_NAT`, `IP_NF_TARGET_MASQUERADE`, xt addrtype/conntrack, `AUTOFS_FS`, `FHANDLE`, `DEVTMPFS` are all `=y`. systemd 257's README (v257, REQUIREMENTS) gives "Linux kernel ≥ 3.15" as the minimum baseline and 5.4 as the "recommended baseline" ("Taint flag 'old-kernel' will be set"). So 4.19 is supported, with the old-kernel taint. Expected 4.19 limits on the phone: no v2 cpuset (5.0) or v2 freezer (5.2), so `docker pause` and `--cpuset-*` won't work; no pidfd (5.4).

### 2027-01-01: M2 gate test in QEMU (checks 1–7): all pass

Gate set by the owner via Lead: the S20+ work starts only when the `-phone` SD image, booted in QEMU with an external kernel and initramfs, passes every check below. Each run started on a **fresh disk** (`os-vm-arm64.sh reflash`).

**Build under test.** `-phone` rootfs built in the build VM with the Debian stand-in kernel `6.12.118+deb13-arm64`. The checkout was `origin/main` 8ca5e7a plus the not-yet-merged fix 447c407 (copied in), with upstream 661230d1. Build time 29 min, reusing the T1.3 cache. Run `~/phonenode/os-build/phone/20270101T225857Z/` (server host and build VM). `phonenode-sd.img` sha256 `51e97cd5dca95f5e5cc81f76f3176ebd64493c3aaf87fc64f69debc854250404`; initrd sha256 `78cfd2043c70426d2f075a190ee15d345112bdbcacff02bd1744b724853f6787`.

**How it ran.** On the server host: `scripts/os-kvm-builder.sh boot-arm64 -- --image …/phonenode-sd.img --kernel …/device-kernel-standin/vmlinuz --initrd …/initrd.img-6.12.118+deb13-arm64`. That means TCG with 4 vCPU and 4 GiB, a **64G qcow2 overlay over the 10 GiB image** (bigger disk for check 5), and the default cmdline `root=PARTLABEL=phonenode-root rootwait rw selinux=0 console=ttyAMA0 loglevel=4`. The UI was reached over an SSH tunnel. The app's ports (4422, plus 2000 for umbrelOS app login) were added at runtime with QMP `hostfwd_add`, bound to 127.0.0.1. I drove the UI with headless Chromium (Playwright) and checked details through umbreld's tRPC API and SSH. **SSH was switched on** in the guest (`system.setSshEnabled` + `setSshPasswordAuthentication`; it's off by default in umbrelOS 2.1.1) for inspection, and switched back off at the end (`getSshSettings` → `enabled: false`). Throwaway account "PhoneNode Test", random password kept outside the repo.

| # | Check | Result | Evidence |
|---|---|---|---|
| 1 | Boots to the UI | **pass** | start 23:31:53Z, no answer at 23:33:45Z, HTTP 200 at 23:34:03Z (about 2 min). `system.version` → umbrelOS 2.1.1 |
| 2 | Onboarding works | **pass** | create account → "account created" → "Launch umbrelOS" → dashboard. Storage widget "301 MB / 59.1 GB" (the grown data partition). ![onboarded](02-m2-check2-onboarded.png) |
| 3 | One light app installs, opens and shows in `docker ps` | **pass** | Excalidraw (`excalidraw`, 0.18.0-7-patch.1), installed from the app store page. `apps.state` went installing → `ready` at 23:40:03Z. It opens on port 4422 after umbrelOS app login and the canvas renders. `docker ps`: `excalidraw_app_1  ghcr.io/ozencb/excalidraw-persist:0.18.0-persist.7  Up 9 minutes` (plus umbrelOS's `tor_proxy`). ![app open](02-m2-check3-app-open.png) |
| 4 | After a clean reboot, account and app are still there and the app starts again | **pass** | `system.restart` at 23:52:08Z. New boot ID (c59c26e9… → 5791ead0…), UI back at 23:54:00Z. Login with the same password works; `apps.list` shows excalidraw. `docker ps`: `excalidraw_app_1 … Up 32 seconds`. The app opens again, and the dashboard shows its icon and "500 MB / 59.1 GB". ![after reboot](02-m2-check4-dashboard-after-reboot.png) |
| 5 | `phonenode-grow-data` grows phonenode-data on first boot; the second boot doesn't change it | **pass** | Boot 1, before `systemd-fsck`/`data.mount`: `growing /dev/vda2 …: 2048 MiB, disk 65536 MiB` → `partition now 57342 MiB` → `resizing ext4 … 2048 MiB -> 57342 MiB` → `Resizing the filesystem on /dev/vda2 to 14679803 (4k) blocks` → `done`. Boot 2: `partition 2 already fills /dev/vda` and `ext4 … already fills the partition; nothing to do`. vda2 size 117438431 sectors and 14679803 blocks on both boots; ext4 mount count 1 → 2 |
| 6 | Initramfs size vs 23,367,680 bytes | **pass** | `initramfs 6.12.118+deb13-arm64: 11066165 bytes (limit 23367680); segments: cpio:534528 gzip:10531637`. Stand-in kernel: the y2s kernel has no modules, so its early cpio segment should be smaller or absent (not measured yet) |
| 7 | `/var/lib/docker` is on the phonenode-data partition | **pass** | `findmnt -no SOURCE /var/lib/docker` → `/dev/vda2[/umbrel-os/var/lib/docker]`, and `/dev/disk/by-partlabel/phonenode-data` → `/dev/vda2`, on both boots. `data.mount`, `var-lib-docker.mount`, `var-log.mount`, `home.mount`, `var-lib-systemd-timesync.mount`, `docker.service` and `umbrel.service` all active. `systemctl show -p RequiresMountsFor docker.service umbrel.service` → `/var/lib/docker /data /home` |

**Not testable in QEMU (not counted as a pass).** The USB network gadget (`phonenode-usb-gadget`): QEMU's `virt` machine has no USB device controller. The serial console shows `phonenode-usb-gadget.service` finishing on each boot, which is consistent with the script's no-UDC exit 0 path. I didn't capture its journal line before the VM was stopped. No gadget was created and the `ncm0`→`usb0` rename (D11) never ran. Also untested here: the Samsung recovery boot path, the real y2s kernel and its initramfs, and microSD behaviour. Those belong to the S20+ tests.

Noise seen and judged harmless: sfdisk prints `Re-reading the partition table failed.: Device or resource busy` because the root partition on the same disk is mounted; the `partx -u` that follows applies the change. The browser console shows a CSP note ("script-src was not explicitly set"), an aborted wallpaper video request, and one 401 from the app-auth page's unauthenticated probe.

### 2027-01-01: M2 first QEMU run: FAIL on check 5 (discarded)

Image from run `20270101T215924Z` (before 447c407). Checks 1 and 2 passed (UI in about 1m46s; onboarding reached the dashboard), but grow-data ran while `/data` was mounted and systemd tore the data mounts down (see D7a for the journal). `var-lib-docker.mount`, `var-log.mount` and `var-lib-systemd-timesync.mount` were "inactive dead", `/var/lib/docker` (540M) was on `/dev/vda1`, and the dashboard showed "4.97 GB / 8.35 GB", which is the root partition. About 15 minutes after a successful login, logging in with the same password failed with "Incorrect password". The cause wasn't found and may be related to the broken mounts; on the fixed image, check 4 shows the account persisting across a reboot. SSH was switched on in this boot for inspection and could not be switched off afterwards because of that login failure. The VM was then stopped and its disk overlay deleted. Nothing from this run counts.

The first packaging of that run also failed: `initramfs is not gzip (magic 3037)`. The check was wrong, not the initramfs; fixed in 1b982ea (early cpio + gzip accepted, zstd/xz refused).

### 2027-01-01: T2.6 packaging test, on the test server host

Fake usrmerged rootfs tar (about 100 KB) under `~/phonenode/os-build/t26-test/`, tool image `phonenode/kvm-builder:2` (3f9e9e5c742c, built on the host by the script, labelled), 64 + 16 MiB image. Checked the result with `debugfs` on the root partition. The test dir was removed afterwards.

| Case | Result |
|---|---|
| A: overlay with a preset + firmware | hostname and fstab set, overlay file present, only the preset's unit enabled (`multi-user.target.wants` symlink → `/etc/systemd/system/…`), firmware root 0644 (source was 0600), `/etc` stays 0755 (overlay's was 0777), `/etc/phonenode-image-info` written, BUILD-INFO `firmware=owner-supplied`, NOT-FOR-DISTRIBUTION.txt present, SHA256SUMS OK |
| B: no options | BUILD-INFO `firmware=none`, NOT-FOR-DISTRIBUTION.txt removed, earlier `image_*` lines replaced |
| C: overlay containing `data/` | refused |
| D: `--firmware-dir` inside the repo | refused |
| E: overlay without a preset | both units enabled, `RequiredBy=basic.target` → `basic.target.requires` |

### 2027-01-01: task (a) named-context probe, on the test server host
```bash
# files: os/phone/probe/ copied to ~/phonenode/os-build/probe
docker buildx create --name phonenode --driver docker-container \
  --driver-opt image=moby/buildkit:v0.34.1@sha256:99368f3e46177c6405b9740e4461d91cee004128daeecca78d4ceac50ec1da5c
PROBE_DIR=$PWD docker buildx bake --builder phonenode -f docker-bake.hcl
#   → "variant: phone", exit 0
docker buildx build --builder phonenode --build-arg BASE_VARIANT=-phone --target final --output type=cacheonly .
#   (negative control, no named context) → "failed to resolve source metadata for docker.io/library/probe-base-phone", exit 1
```
Result: ✅ BuildKit v0.34.1 (upstream's pin) takes a missing `FROM` stage name from the named context. The `-phone` variant needs no patch to upstream's Dockerfile.
