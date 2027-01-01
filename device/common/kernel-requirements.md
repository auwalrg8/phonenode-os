# Kernel requirements for PhoneNode OS

What a phone kernel must provide to boot the PhoneNode OS rootfs (umbrelOS built from upstream source) and run umbreld, Docker and the app store. This is task T3.1 of milestone M3 (see also M2).

- **Machine-readable version:** [`phonenode.config`](phonenode.config), a Kconfig fragment with the same options in four tiers.
- **Check a kernel:** `scripts/device-check-kconfig.sh <.config or config.gz>`. It prints every unmet line per tier and exits 1 if a `required` line is unmet.

## Sources

Everything below is derived from these, at the pinned versions:

| Source | Version | What it contributes |
|---|---|---|
| `upstream/umbrel/packages/os` (submodule) | `661230d1d43a04e73f9d3a611b590e7a518d344f` | Boot chain, overlay (`fstab`, initramfs scripts, modprobe/sysctl/udev files), Rugix config, package list |
| `upstream/umbrel/packages/umbreld/source` | same commit | Kernel interfaces umbreld uses at runtime (cgroup v2 files, PSI, `/dev/kvm`, `binder_linux`) |
| Docker `contrib/check-config.sh` | moby `master`, fetched 2027-01-01 | Docker's required/optional kernel options. <https://github.com/moby/moby/blob/master/contrib/check-config.sh> |
| systemd README "REQUIREMENTS" | v257 (the version in Debian trixie) | systemd's kernel options and version baselines. <https://github.com/systemd/systemd/blob/v257/README> |
| Docker and containerd packages | docker-ce 29.9.3, containerd.io 2.4.2 (from `packages/os/docker-packages.sha256`) | Versions the requirements apply to |

## Tiers

| Tier | Meaning |
|---|---|
| `required` | Without it the OS does not boot to a working umbreld, or Docker apps cannot start. |
| `bringup` | Needed for the first boots on the phone: a console, USB networking, crash logs. Keep them on until the port is stable. |
| `recommended` | umbrelOS works without it but a feature is missing or degraded (zram swap, memory pressure info, external SSD, WireGuard apps). |
| `optional` | Only specific apps or Umbrel Machines use it. |

## How umbrelOS boots (the contract the kernel joins)

Reading `umbrelos.Dockerfile`, `rugix/` and `overlay/` gives this chain on generic arm64/amd64:

1. **Bootloader** (GRUB on EFI, Pi firmware on Pi) loads `/vmlinuz` and `/initrd.img` from the active boot slot and adds Rugix's boot arguments (`rugix/recipes/umbrelos-boot/files/grub.cfg`: `linux /vmlinuz console=ttyS0 console=tty1 loglevel=3 panic=5 ${rugpi_bootargs}`).
2. **Initramfs**: Debian `initramfs-tools`, generated inside the rootfs by `update-initramfs -u -k all` (Dockerfile, last build steps). It includes umbrelOS's own `init-top` scripts: `umbrel-lowercase-partuuid` (normalises `root=PARTUUID=…`) and `umbrel-ttm-memory-limit` (GPU memory; harmless on a phone). It mounts the **system partition** as root.
3. **Rugix Ctrl** (v1.3.2) runs before systemd. Per `rugix/recipes/setup-rugix/files/`, it mounts the Rugix **config** partition (FAT32) at `/run/rugix/mounts/config`, runs `/opt/umbrel-data/umbrel-data-mount` to mount the **data** partition (ext4, or a ZFS pool if RAID is configured), and puts an **overlayfs** over the read-only root with `/data` persisted.
4. **systemd** starts Docker, libvirt sockets, NetworkManager, avahi and `umbrel.service` (umbreld, `Delegate=yes`, cgroup v2 subtree).

For a phone, steps 1–2 are replaced by the Samsung bootloader loading our `boot.img` (kernel + DTB + initramfs). Steps 3–4 stay as upstream. That gives the kernel these jobs: unpack an initramfs, find a GPT partition on UFS by PARTUUID, and provide overlayfs, ext4, vfat and everything systemd, Docker and umbreld need.

## Requirements by area

Each option is in `phonenode.config`. An option marked `=m` may also be built in (`=y`).

### Boot and initramfs (required)

| Options | Why |
|---|---|
| `BLK_DEV_INITRD`, `RD_GZIP` | The Debian initramfs must unpack. **Compression:** Debian's `initramfs-tools` default is zstd, which needs `RD_ZSTD` (Linux ≥ 5.9). On older kernels the `-phone` variant must set `COMPRESS=gzip` in `/etc/initramfs-tools/initramfs.conf` (action for OS-Build, see below). |
| `DEVTMPFS` | initramfs-tools and udev need it. |
| `EFI_PARTITION` | Samsung UFS uses GPT. Needed for `root=PARTUUID=` and for Rugix to find its config and data partitions. |
| `EXT4_FS` (+`_POSIX_ACL`, `_SECURITY`) | System partition (ext4, no journal), data partition (ext4), Docker's backing filesystem. |
| `OVERLAY_FS` | Rugix's writable root overlay **and** Docker's `overlay2` storage driver. Required twice over. |
| `VFAT_FS`, `NLS_CODEPAGE_437`, `NLS_ISO8859_1` | Rugix config partition is FAT32. |
| Storage driver for the boot disk (UFS on Samsung flagships) | Built in (`=y`), not a module, unless the initramfs carries the module. Device-specific, goes in the device fragment. |

### systemd v257 (required)

From the systemd v257 README: `CGROUPS`, `INOTIFY_USER`, `SIGNALFD`, `TIMERFD`, `EPOLL`, `UNIX`, `NET`, `SYSFS`, `PROC_FS`, `FHANDLE`, `NET_NS` ("effectively required"), `USER_NS`, `TMPFS_POSIX_ACL`, `TMPFS_XATTR`, `SECCOMP`, `SECCOMP_FILTER`, `IPV6`.

Must be **off**: `SYSFS_DEPRECATED`, `FW_LOADER_USER_HELPER`. `UEVENT_HELPER_PATH` must be `""` (a string option, so it is not in the fragment; check it by hand).

Must be **off**: `RT_GROUP_SCHED`. systemd recommends it off, and with it on the cgroup v2 `cpu` controller cannot be enabled while real-time tasks sit in non-root groups. Android kernels often turn it on, so check it.

**cgroup v2 only.** systemd 256 and later refuse to boot on cgroup v1 (legacy or hybrid) unless `SYSTEMD_CGROUP_ENABLE_LEGACY_FORCE=1` is passed (systemd NEWS for v256: <https://github.com/systemd/systemd/blob/v256/NEWS>). umbreld also reads cgroup v2 files directly (`memory.swap.current`, `memory.stat` under `/sys/fs/cgroup/...` in `modules/system/system.ts` and `modules/files/memory-room.ts`) and relies on `Delegate=yes` in `umbrel.service`. So the unified hierarchy is a hard requirement, not a preference.

Recommended for systemd: `AUTOFS_FS` (named `AUTOFS4_FS` before 4.18), `CHECKPOINT_RESTORE` (gives `kcmp()` on kernels before ~5.12), `NET_SCHED` + `NET_SCH_FQ_CODEL`, `BPF_JIT`, `PSI` (for systemd-oomd).

### cgroups and namespaces for Docker and umbreld (required)

| Options | Used by |
|---|---|
| `NAMESPACES`, `UTS_NS`, `IPC_NS`, `PID_NS`, `NET_NS` | Docker (check-config.sh "Generally Necessary") |
| `USER_NS` | systemd `PrivateUsers=`, umbreld's bubblewrap sandbox (`modules/utilities/sandbox.ts` runs every untrusted decoder as nobody in a user namespace) |
| (no option) | Docker on cgroup v2 gives each container a private cgroup namespace by default. Cgroup namespaces have no Kconfig symbol: they are always built with `CGROUPS` (Linux ≥ 4.6, `kernel/cgroup/Makefile`). |
| `SYSVIPC`, `POSIX_MQUEUE`, `KEYS` | Docker (`/dev/mqueue` bind-mount, keyring per container) |
| `MEMCG`, `CGROUP_SCHED`, `FAIR_GROUP_SCHED`, `CFS_BANDWIDTH`, `CGROUP_PIDS`, `CGROUP_FREEZER`, `CGROUP_DEVICE`, `CGROUP_CPUACCT`, `CPUSETS`, `BLK_CGROUP` | Docker resource limits. umbreld gives each sandboxed command its own cgroup with memory, CPU and pid limits. |
| `CGROUP_BPF`, `BPF`, `BPF_SYSCALL` | On cgroup v2, device access control for containers is a BPF program (runc). Also systemd `IPAddressDeny=` etc. |
| `SECCOMP`, `SECCOMP_FILTER` | Docker's default seccomp profile; umbreld's per-command system call filter (`modules/utilities/sandbox-system-calls.ts`) |

Swap accounting: on kernels before 5.8, `MEMCG_SWAP` plus `MEMCG_SWAP_ENABLED` or the `swapaccount=1` boot option (upstream's Pi `cmdline.txt` passes it). From 5.8 it is on by default and the option is gone, which is why it is not in the fragment.

### Docker and umbrelOS networking (required)

Debian trixie's `iptables` is the nf_tables backend (`iptables-nft`), and umbrelOS also uses nftables directly (libvirt is switched to its nftables backend in the Dockerfile). So the kernel needs **both** nf_tables and the xtables matches Docker uses, reached through `NFT_COMPAT`:

- Bridges and links: `VETH`, `BRIDGE`, `BRIDGE_NETFILTER`, `TUN` (libvirt taps, Tailscale and other VPN apps)
- nf_tables: `NF_TABLES`, `NF_TABLES_INET`, `NF_TABLES_IPV4`, `NF_TABLES_IPV6`, `NFT_COMPAT`, `NFT_CT`, `NFT_NAT`, `NFT_MASQ`, `NFT_REDIR`, `NFT_REJECT`, `NFT_FIB_IPV4`, `NFT_FIB_IPV6`
- Conntrack and NAT: `NF_CONNTRACK`, `NF_NAT`, `NETFILTER_XT_NAT` (Docker's port publishing is DNAT)
- xtables matches from check-config.sh: `NETFILTER_XT_MATCH_ADDRTYPE`, `NETFILTER_XT_MATCH_CONNTRACK`, `NETFILTER_XT_MATCH_IPVS` (needs `IP_VS`), `NETFILTER_XT_MARK`
- Legacy table options check-config.sh still lists: `IP_NF_IPTABLES`, `IP_NF_FILTER`, `IP_NF_MANGLE`, `IP_NF_NAT`, `IP_NF_RAW`, `IP_NF_TARGET_MASQUERADE` and the `IP6_NF_*` equivalents. On kernels ≤ 5.1 also `NF_NAT_IPV4`, on ≤ 5.2 `NF_NAT_NEEDED` (version-specific, not in the fragment).
- `PACKET` for DHCP clients (NetworkManager).

Note that upstream **blocks** some modules on purpose (`overlay/etc/modprobe.d/umbrel-hardening.conf`: `esp4/esp6`, `sctp`, `can`, `nfc`, `phonet` and others). Building them as modules is harmless. Building them **in** defeats the blocklist, so the device fragment should leave those off or modular.

### Android and Samsung options that must be off (required)

Downstream Android kernels carry options that break a normal Linux userspace:

| Option | Problem |
|---|---|
| `ANDROID_PARANOID_NETWORK` | Only processes in Android's `AID_INET` group (3003) may open internet sockets. Under Debian, every non-root daemon (avahi, Docker's userland proxy, apps) loses the network. In the fragment as must-be-off. |
| SELinux forced on (Samsung trees have an "always enforce" option) | Debian ships no SELinux policy. An enforcing SELinux without policy blocks boot. Either turn the force option off and boot with `selinux=0`, or switch the LSM to AppArmor (Debian's default; Docker uses it when present). |
| Samsung DEFEX (`SECURITY_DEFEX`) | Samsung LSM that kills root processes started outside Android's expected paths. Known to break chroots and Linux-on-Android setups. |
| Samsung RKP / uH / KDP (kernel and credential protection via Samsung's hypervisor) | Protects `cred` and page tables. Can conflict with Docker/namespaces and with loading out-of-tree modules. |
| Samsung FIVE / PROCA (integrity checks) | Designed around Android binaries. |
| Forced module signatures (`MODULE_SIG_FORCE`) | ZFS (DKMS, unsigned: upstream turns signing off on purpose) could never load. |

The exact Samsung symbol names differ between kernel trees, so they are **not in the fragment** yet. T3.3 confirms them against the SM-G985F defconfig (`exynos9830-x1slte_defconfig` or similar) and adds them to `device/<model>/`.

### Bring-up (bringup tier)

| Options | Why |
|---|---|
| `IKCONFIG`, `IKCONFIG_PROC` | `/proc/config.gz` on the running phone, so `device-check-kconfig.sh` and Docker's `check-config.sh` can check the real kernel. |
| `USB_GADGET`, `USB_CONFIGFS`, `CONFIGFS_FS`, `USB_CONFIGFS_NCM` / `_RNDIS` / `_ECM` | USB networking to the laptop for SSH and the web UI (M3 done-criterion). NCM for Linux/macOS hosts, RNDIS for Windows. |
| `PSTORE`, `PSTORE_RAM`, `PSTORE_CONSOLE` | Kernel log survives a reboot (ramoops), the only way to see a crash on a phone without UART. Needs a `ramoops` reserved-memory node in the device tree. |
| `VT`, `FRAMEBUFFER_CONSOLE`, `PRINTK`, `MAGIC_SYSRQ` | Console on the screen (via simplefb/decon framebuffer), emergency sync and reboot. |

### Recommended

| Options | Effect if missing |
|---|---|
| `ZRAM`, `CRYPTO_ZSTD`, `SWAP` | No zram swap. Upstream configures zram at 75% of RAM with zstd (`overlay/etc/systemd/zram-generator.conf`), `vm.swappiness=180`. Matters on an 8 GB phone. |
| `PSI` | `/proc/pressure/memory` missing. umbreld reads it (`memory-room.ts`) but treats a missing file as zero pressure, so it degrades quietly. systemd-oomd needs it. Android 4.19 kernels have it backported for `lmkd`. |
| `MODULES`, `MODULE_UNLOAD` | umbrelOS loads modules at runtime: `zfs` (data-mount script, RAID only), `snd-aloop` (`modules-load.d`), `binder_linux` (Waydroid machines, `machines.ts`). A fully built-in kernel works otherwise. |
| `SECURITY_APPARMOR` | Docker runs containers unconfined instead of with `docker-default`. |
| `USB`, `USB_XHCI_HCD`, `USB_STORAGE`, `USB_UAS`, `BLK_DEV_SD`, `EXFAT_FS` | No USB-OTG SSD as data drive (M4). Also needs the SoC's dual-role USB driver (device fragment). |
| `FUSE_FS` | kopia snapshot mounts and `bindfs` (both installed by upstream) fail. |
| `BLK_DEV_LOOP`, `SQUASHFS`, `SQUASHFS_ZSTD` | Loop mounts fail. squashfs becomes **required** if OS-Build chooses a squashfs system partition (upstream does on Pi). |
| `WIREGUARD` | WireGuard VPN apps fall back to userspace or fail. In-tree since 5.6. Some Android 4.19 trees carry a backport. |
| `CFG80211`, `BT` | No Wi-Fi/Bluetooth stack (driver and firmware are device-specific, M4). |
| `RD_ZSTD` | See initramfs compression above. |
| Remaining cgroup/IPVS/nft extras (`CGROUP_PERF`, `CGROUP_HUGETLB`, `NET_CLS_CGROUP`, `CGROUP_NET_PRIO`, `BLK_DEV_THROTTLING`, `IP_VS_*`, `NFT_FIB_INET`, `NETFILTER_XT_TARGET_REDIRECT`) | Docker check-config.sh "optional". Specific container options fail. |

### Optional

| Options | Used by |
|---|---|
| `MACVLAN`, `IPVLAN`, `VXLAN`, `DUMMY`, `BRIDGE_VLAN_FILTERING` | Docker network drivers a few apps use (e.g. DNS blockers on macvlan) |
| `NF_NAT_FTP/TFTP`, `NF_CONNTRACK_FTP/TFTP` | FTP/TFTP clients in containers |
| `KVM`, `VHOST_NET` | Umbrel Machines. umbreld checks `/dev/kvm` and falls back to TCG emulation (`modules/machines/libvirt.ts`). **Expect no KVM on Samsung phones:** the Samsung hypervisor holds EL2, so the kernel starts at EL1. |
| `SND`, `SND_ALOOP` | Machines audio (`modules-load.d/umbrel-machines-audio.conf`). Without it that one unit fails at boot, nothing else. |
| `XFRM_USER`, `CRYPTO_GCM` | Docker encrypted overlay networks (Swarm only). Upstream blocks `esp4/esp6` anyway. |

### Not needed on a phone

NVIDIA/AMD GPU drivers, `ttm` tuning, Intel/AMD microcode, `EFIVAR_FS`, `DMI*`, NVMe, SAS HBAs. The Dockerfile installs these for amd64 only or for hardware a phone does not have.

## Kernel version: what each baseline costs

The SM-G985F shipped with a downstream **Linux 4.19** kernel (Android 10 launch, Exynos 990). A mainline kernel would be 6.x. What changes between them for umbrelOS:

| Feature | Minimum Linux | Effect on 4.19 |
|---|---|---|
| cgroup v2 `cpu` controller, BPF device control | 4.15 | OK |
| PSI (`/proc/pressure`) | 4.20 | Android 4.19 has a backport. Check `CONFIG_PSI`. |
| cgroup v2 `cpuset` | 5.0 | Missing. `docker run --cpuset-cpus` fails. Rarely used by apps. |
| cgroup v2 freezer | 5.2 | Missing. `docker pause` fails. Docker recommends 5.2+ for cgroup v2 (needs 4.15+): <https://docs.docker.com/engine/containers/runmetrics/> |
| pidfd, systemd "recommended baseline" | 5.4 | Below it systemd sets the `old-kernel` taint. It still runs, with limited upstream testing. |
| `CLONE_INTO_CGROUP`, BPF links | 5.7 | systemd and container runtimes fall back to older paths. |
| Swap accounting on by default | 5.8 | Pass `swapaccount=1`. |
| zstd initramfs (`RD_ZSTD`) | 5.9 | Use a gzip initramfs. |
| `cpu.idle` (what systemd's `CPUWeight=idle` sets) | 5.15 | `umbrelbackground.slice` (photo/video indexing models) is not idle-prioritised and competes with apps for CPU. An upstream VM test expects `cpu.idle` = 1. |
| WireGuard in-tree | 5.6 | Needs a backport. |
| OpenZFS 2.3 (trixie) | 4.18 | Builds against 4.19 in principle. Samsung's clang/LTO/CFI config and forced module signing may block it. ZFS only matters for multi-disk RAID, so it is low priority on a phone. |

**Conclusion for T3.3:** a 4.19 downstream kernel can meet every `required` line if the Android/Samsung options are turned off. It loses `cpu.idle`, cgroup v2 cpuset and freezer, and runs systemd below its recommended baseline. A mainline 6.x kernel has none of these gaps but depends on how much of the Exynos 990 mainline support exists. T3.3 weighs this.

## Kernel command line

Start from upstream's GRUB line and Pi `cmdline.txt`, adapted to the phone:

```
root=PARTUUID=<system partition> rootwait <Rugix Ctrl boot args, from the -phone variant>
console=tty0 loglevel=7 panic=5
swapaccount=1            # kernels < 5.8 only
selinux=0                # or: security=apparmor apparmor=1 / lsm=...,apparmor
```

- Rugix boot args: on GRUB these come from `${rugpi_bootargs}` in Rugix's grub environment (they select the root slot and hand over to Rugix Ctrl). The phone has no GRUB, so OS-Build and Device-Kernel must build them into the kernel (see next point). The system partition stays read-only under Rugix's overlay, as upstream.
- `panic=5`: after a kernel panic the phone reboots. If we test-boot from the recovery partition, a normal reboot goes back to the existing Android ROM. That is the fallback path.
- **On the SM-G985F the bootloader ignores the command line in boot.img** (LineageOS `BoardConfigCommon.mk`, see `docs/build/03-device.md`). Put our arguments in `CONFIG_CMDLINE` with `CONFIG_CMDLINE_EXTEND=y`: the bootloader's own `androidboot.*` arguments come first and ours are appended. Debian ignores the unknown ones. A build-time command line can't carry a per-device UUID, so address the root with `root=PARTLABEL=…` or a PARTUUID we set ourselves when partitioning.
- `selinux=0` only works if `CONFIG_SECURITY_SELINUX_BOOTPARAM=y` (off in the LineageOS y2s config).
- Don't pass `systemd.unified_cgroup_hierarchy=0`. It is the default (`=1`) on systemd 257, and v1 is refused anyway.

## Coordination items

For **OS-Build** (via Lead), for the `-phone` variant (M2):

1. **Initramfs compression:** if the phone kernel is older than 5.9, set `COMPRESS=gzip` in `/etc/initramfs-tools/initramfs.conf`.
2. **Initramfs must match the phone kernel:** `update-initramfs -u -k all` runs for the kernels installed in the rootfs. The `-phone` variant has no Debian kernel, so our kernel's modules (`/lib/modules/<version>`) must be installed into the rootfs before that step. Otherwise we build the initramfs ourselves in `device/`.
3. **Rugix Ctrl:** needs a FAT32 config partition and a data partition. Its boot flow (A/B slot switching) is built for GRUB and Pi tryboot. On a Samsung phone we need either a custom boot flow or a single slot without OTA updates at first. To decide together in M2/T3.3.
4. **LSM:** decide SELinux off vs AppArmor on. Affects the kernel config and the command line.

For **Device-Kernel** (T3.3):

- Check the device's UFS against upstream's udev rule `99-umbrel-disk-by-id.rules`. It matches `DRIVERS=="ufshcd*"` for UFS without a serial number. The Exynos UFS driver has another name, so internal storage only gets a `/dev/disk/by-umbrel-id` link if it reports an `ID_SERIAL`. Check on the device. We can't change the rule in the submodule. If needed, we add a rule through our overlay.
- Confirm the Samsung symbol names listed above in the G985F defconfig.
- Add `device/<model>/<model>.config` with the SoC-specific drivers (UFS, USB DRD, display, Wi-Fi) and run the checker against the merged config.

## How to check

On a build machine, against a kernel tree's `.config`:

```bash
scripts/device-check-kconfig.sh path/to/kernel/.config
```

On the running phone (once booted, or on its current Android kernel if `/proc/config.gz` exists):

```bash
adb pull /proc/config.gz phone-config.gz      # Android, needs root on most ROMs
scripts/device-check-kconfig.sh phone-config.gz
```

Once umbrelOS is up, also run Docker's own script on the device for a second opinion:

```bash
curl -fsSLO https://raw.githubusercontent.com/moby/moby/master/contrib/check-config.sh
bash check-config.sh
```

To build a config from a defconfig plus this fragment (in the kernel tree):

```bash
ARCH=arm64 scripts/kconfig/merge_config.sh -m arch/arm64/configs/<defconfig> \
    /path/to/phonenode/device/common/phonenode.config \
    /path/to/phonenode/device/<model>/<model>.config
ARCH=arm64 make olddefconfig
/path/to/phonenode/scripts/device-check-kconfig.sh .config
```

`merge_config.sh` only warns when an option cannot be set (a missing dependency or a symbol that does not exist in that kernel version). Always run the checker after `olddefconfig`.
