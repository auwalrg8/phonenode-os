# M3: Booting on the Samsung test phone

> Status: **T3.3 port plan (research only, nothing built or flashed).** Target: **SM-G985F/DS** (Galaxy S20+, Exynos 990, codename `y2s`). **Correction (T3.8):** the phone runs **stock One UI (Android 13, `G985FXXSNHYB1`) with a locked bootloader**, not LineageOS as first assumed. The path from stock to a test boot is in [`03-device-stock-path.md`](03-device-stock-path.md). Owner: Device-Kernel session. Research date: 2027-01-01.

## Summary for Lead

**Recommendation: do the first boot on the downstream 4.19 kernel** (LineageOS `android_kernel_samsung_universal9830`, branch `lineage-23.2`, Linux 4.19.325). Rebuild it with our Kconfig fragment and boot it from the **recovery** partition, with the umbrelOS rootfs on the **microSD card**. Run mainline as a parallel track and plan to switch in M4/M5.

Why:

- **Mainline is not ready for the S20+ in the near term.** Upstream Linux (up to 7.3) has Exynos 990 SoC support and device trees for four siblings, but **no S20+ (`y2s`) device tree** and **no Exynos 990 UFS, PMIC, PCIe/Wi-Fi or serial support**. A near-complete port exists for the S20 Ultra (`z3s`), but it is a single-person, out-of-tree 6.12-next fork that needs a shim bootloader (uniLoader). Bringing that to the S20+ is real porting work with no upstream to lean on.
- **The downstream kernel already runs this exact phone model** (LineageOS y2s builds), with UFS, USB, display, Wi-Fi and charging. Its config misses **28 of our 94 required options**, all plain Kconfig toggles: namespaces, nftables, bridge, `FHANDLE`, VFAT and so on. No driver work is needed. A third-party project reports Docker **validated on an SM-G985F** with this kernel plus similar toggles.
- **The 4.19 gaps are warnings, not breakage,** for umbrelOS (details below). Nothing in umbreld uses cpuset or the freezer. systemd handles a missing `cpu.idle` by logging a warning.

Main risks: 4.19 is end-of-life upstream, and the Samsung drivers were written for Android userspace (USB gadget, Wi-Fi firmware paths). Also, the bootloader **ignores the boot.img command line**, so `root=` and the rest must be compiled into the kernel.

## 1. Mainline Linux

### What upstream has

Checked by fetching `arch/arm64/boot/dts/exynos/` at each release tag from <https://github.com/torvalds/linux> (mirror of torvalds/linux):

| File | First in |
|---|---|
| `exynos990.dtsi`, `exynos990-pinctrl.dtsi`, `exynos990-c1s.dts` (Note20 5G) | **v6.13** |
| `exynos990-x1s-common.dtsi`, `exynos990-x1s.dts` (S20 5G), `exynos990-x1slte.dts` (S20 LTE), `exynos990-r8s.dts` (S20 FE) | **v6.14** |
| `exynos990-y2s.dts` (S20+) or `exynos990-z3s.dts` (S20 Ultra) | **not present** in any tag up to v7.3, nor in `master` on 2027-01-01 |

`exynos990.dtsi` (v7.3, identical on master) describes CPUs (4×A55, 2×A76, 2×Mongoose M5), GIC, MCT timer, watchdogs, clock controllers (top, peris, peric0/1, hsi0), pinctrl, chipid, PMU with syscon reboot, and the USB 3.1 DRD controller (dwc3) with its PHY.

The S20 board files (`exynos990-x1s-common.dtsi`) add a **simple-framebuffer** (1440×3200 at `0xf1000000`, lit by the bootloader), gpio-keys, reserved memory, and enable USB DRD with a **dummy regulator** ("TODO: Remove this once PMIC is implemented"). The cover letter of the series that added them says the bring-up reaches **a shell in an initramfs** and recommends booting via the uniLoader shim, because the stock S-LK bootloader "leaves the decon trigger control unset" ([patch v6 cover letter](https://patchew.org/linux/20241206184609.2437-1-umer.uddin@mentallysanemainliners.org/)).

### Drivers upstream does not have for Exynos 990 (v7.3)

| Block | Upstream state (v7.3) | Why it matters |
|---|---|---|
| UFS host (`drivers/ufs/host/ufs-exynos.c`) | compatibles only for exynos7, exynosautov9/v920. **No exynos990.** UFS PHY: no exynos990 variant | Internal storage: rootfs and data |
| Serial (`samsung_tty.c`) / USI | no exynos990 compatibles | UART console (not reachable without opening the phone anyway) |
| PMIC S2MPS19 via ACPM (`exynos-acpm.c`, `sec-acpm.c`) | ACPM exists for Google gs101 only | microSD power, regulators, clean power-off |
| PCIe (`pci-exynos.c`) + brcmfmac PCIe for BCM4375 | no exynos990 support | Wi-Fi |
| cpufreq / DVFS | none | CPUs stuck at boot clock |
| Clocks (`clk-exynos990.c`), USB DRD PHY (`phy-exynos5-usbdrd.c`) | **present** | USB gadget networking is the one upstream path |

### Community work (not upstream)

| Project | Device | Kernel | Claims (from its README) |
|---|---|---|---|
| [Bentlybro/z3s-mainline-linux](https://github.com/Bentlybro/z3s-mainline-linux) | S20 Ultra (z3s) | 6.12-rc5-next fork of `exynos990-mainline/linux` | Debian on internal **UFS root**, display (simpledrm), USB RNDIS+ACM gadget, **Wi-Fi (BCM4375)**, all-core DVFS, battery/charging, Bluetooth, clean power-off. Boots via **uniLoader**. Audio, modem and cameras not done. |
| [omnipha/linux-samsung-s20-note20-exynos990](https://github.com/omnipha/linux-samsung-s20-note20-exynos990) | Note20 Ultra (c2s) measured. x1s/x1slte/r8s/c1s "upstream DT, builds; not measured" | vanilla **v7.3.8** + patches | Rescue kernel with USB gadget + SSH. Debian on the c2s UFS. **No y2s.** |
| [exynos990-mainline/linux](https://github.com/exynos990-mainline/linux) (branch `ufs-testing`) | SoC bring-up | mainline fork | Base for both projects above. Last push 2026-05-18. |

The S20+ is the same SoC and the same "hubble" board family as x1s and z3s (same UFS/PMIC/Wi-Fi chips as z3s per its hardware map, to be confirmed), so a `y2s` port would start from `exynos990-x1s-common.dtsi` plus the z3s driver patches. That means carrying roughly eight out-of-tree drivers (UFS PHY quirk, ACPM/S2MPS19, PCIe host, brcmfmac fix, cpufreq, S2DOS05, clock fixes) on a non-upstream tree, verified by one person per device.

**Answer to "is mainline 5.15+ realistic in the near term?":** Realistic as a **second phase**, not for the first boot. The parts umbrelOS needs (UFS, USB networking, Wi-Fi, charging) have all been shown working on a sibling phone. But none of it is upstream, nobody has booted a y2s, and we would be the first to run and maintain it. Upstream progress has been slow: no new Exynos 990 board DTs since v6.14.

## 2. postmarketOS

- `wiki.postmarketos.org` and `gitlab.postmarketos.org` now redirect to `wiki.nura.eco` and `gitlab.nura.eco`. pmaports lives at <https://gitlab.nura.eco/nura/pmaports> (branch `main`).
- **pmaports has no Exynos 990 package.** No `device-samsung-x1s/y2s/z3s/c1s/r8s`, no `linux-postmarketos-exynos990` in `device/{main,community,testing,downstream}` (GitLab API tree listing, 2027-01-01). The nearest is `exynos9820` (Galaxy S10).
- The Nura wiki has pages for the S20 5G (x1s), the S20+ (`samsung-y2s`) and the Exynos 990 SoC. We could not read them directly (the site serves a bot challenge to scripts). Per search-result summaries, the **y2s page lists the device as "non-booting"**, and the SoC page lists UART, I²C and pinctrl as working and audio, video acceleration, thermal, Wi-Fi and Bluetooth as broken. It gives mainline support as added in v6.13, which matches the tag check above. The owner can confirm in a browser: <https://wiki.nura.eco/wiki/Samsung_Galaxy_S20+_(samsung-y2s)>.

So there is **no postmarketOS port to reuse**, either mainline or downstream.

## 3. Downstream kernel

### Source

| Tree | Version | Notes |
|---|---|---|
| **[LineageOS/android_kernel_samsung_universal9830](https://github.com/LineageOS/android_kernel_samsung_universal9830)**, branch `lineage-23.2` | **4.19.325** (the final 4.19 upstream stable release; 4.19 is EOL) | What LineageOS y2s builds run (current builds use `lineage-24.0`, also 4.19.325). `arch/arm64/configs/exynos9830_defconfig` + `y2s.config` fragment. Device config: [android_device_samsung_universal9830-common](https://github.com/LineageOS/android_device_samsung_universal9830-common) (default branch now `lineage-24.0`) |
| Samsung Open Source (`opensource.samsung.com`, search SM-G985F) | 4.19.87 (per community mirrors of Samsung's OSRC drop, e.g. [GoRhanHee/…_x1s@OSRC](https://github.com/GoRhanHee/android_kernel_samsung_exynos990_x1s)) | The site refuses scripted access, so we did not verify it directly. Stock Samsung kernels carry DEFEX/RKP/Knox. LineageOS's tree is the better base. |
| [ExtremeXT/android_kernel_samsung_exynos990](https://github.com/ExtremeXT/android_kernel_samsung_exynos990) | 4.19.87 | Popular custom kernel, has `extreme_y2s_defconfig` |
| [N1709/…exynos990@openela-5.4](https://github.com/N1709/android_kernel_samsung_exynos990) | **5.4.304-openela** | Forward-port with a `y2s.config`. Unverified, single maintainer, 0 stars. Worth watching: 5.4 would close the cpuset/freezer gaps and meet systemd's baseline. |

Build note from a project that rebuilt this exact kernel for an SM-G985F ([Emerichek/exynos990-docker-kernel](https://github.com/Emerichek/exynos990-docker-kernel)): it must be built with `make LLVM=1 LLVM_IAS=1` and clang `r416183b` (what the LineageOS BoardConfig declares). With the GNU assembler the image "loads but does not execute": the bootloader log stops at `Starting kernel...`.

### Can Docker's config be enabled? Yes.

We ran `scripts/device-check-kconfig.sh` on `exynos9830_defconfig` + `y2s.config` from `lineage-23.2`:

| Tier | Met | Missing |
|---|---|---|
| required | 66/94 | `FHANDLE`, `IPC_NS`, `USER_NS`, `SYSVIPC`, `POSIX_MQUEUE`, `CGROUP_PIDS`, `CGROUP_DEVICE`, `VFAT_FS`, `BRIDGE`, `BRIDGE_NETFILTER`, the nf_tables set (`NF_TABLES`, `_INET`, `_IPV4`, `_IPV6`, `NFT_COMPAT`, `NFT_CT/NAT/MASQ/REDIR/REJECT/FIB_IPV4/FIB_IPV6`), `NETFILTER_XT_MATCH_ADDRTYPE`, `NETFILTER_XT_MATCH_IPVS`, `IP_VS`, `IP6_NF_NAT`, `IP6_NF_TARGET_MASQUERADE`. Must be off but is on: `FW_LOADER_USER_HELPER` |
| bringup | 12/15 | `VT`, `FRAMEBUFFER_CONSOLE`, `USB_CONFIGFS_ECM` (NCM and RNDIS are already on) |
| recommended | 17/37 | AppArmor, zstd (crypto + initramfs), squashfs, `AUTOFS_FS`, `CHECKPOINT_RESTORE`, UAS, exFAT, cgroup extras |

All are in-tree options of a 4.19 kernel. None needs a backport. Already good: `OVERLAY_FS`, `VETH`, `MEMCG`, `CGROUP_BPF`, `PSI`, `WIREGUARD` (backported), `ZRAM`, `IKCONFIG_PROC`, `USB_CONFIGFS_NCM/RNDIS`, `MODULE_SIG` off, `RT_GROUP_SCHED` off.

Samsung/Android options: **the LineageOS tree has no DEFEX, RKP, KDP, FIVE or PROCA symbols at all** (LineageOS stripped them). `SECURITY_SELINUX_ALWAYS_ENFORCE` exists and is off, and `ANDROID_PARANOID_NETWORK` is absent. For "SELinux off" (Lead's decision T2.4), note that `SECURITY_SELINUX_BOOTPARAM` is off, so `selinux=0` on the command line would be ignored. Either enable `SECURITY_SELINUX_BOOTPARAM` and pass `selinux=0`, or build without `SECURITY_SELINUX` (and set `CONFIG_LSM` without it). The first is the smaller change. Without a loaded policy SELinux enforces nothing anyway, but an explicit off is easier to reason about.

The defconfig also bakes in `CONFIG_CMDLINE="androidboot.boot_devices=13100000.ufs cgroup_disable=pressure"` with `CMDLINE_EXTEND`. That disables PSI even though `CONFIG_PSI=y`. Drop `cgroup_disable=pressure` in our build.

## 4. Boot chain

From the LineageOS [`BoardConfigCommon.mk`](https://github.com/LineageOS/android_device_samsung_universal9830-common/blob/lineage-23.2/BoardConfigCommon.mk) (branch `lineage-23.2`):

| Item | Value |
|---|---|
| boot.img format | Android boot image **header v2**, page size 2048, `--base 0x10000000 --kernel_offset 0x00008000 --ramdisk_offset 0x01000000 --tags_offset 0x00000100 --dtb_offset 0x00000000` |
| Kernel | uncompressed `Image` |
| DTB | **inside boot.img** (`BOARD_INCLUDE_DTB_IN_BOOTIMG`), built as a DT table from `configs/kernel/exynos990.cfg` |
| DTBO | separate **`dtbo` partition** (8 MiB). The recovery image carries its **own** DTBO (`BOARD_INCLUDE_RECOVERY_DTBO`) |
| Kernel command line | **"The bootloader ignores the cmdline from the boot.img."** Use `CONFIG_CMDLINE` (+`CMDLINE_EXTEND`) in the kernel |
| Partition sizes | boot 61 865 984 B (59 MiB), **recovery 69 009 408 B (65.8 MiB)**, dtbo 8 MiB |
| Recovery | full image (`BOARD_USES_FULL_RECOVERY_IMAGE`): its own kernel + ramdisk + DTB + DTBO. It is a normal boot target for the bootloader, so **test-booting our image from the recovery partition works** |
| AVB | `vbmeta` built with `--flags 3` (verification disabled). Recovery is a chained partition signed with the AVB test key. With flags 3 on the device, a custom recovery boots |

Chain: BootROM → BL1/BL2 → **S-Boot / S-LK** (Samsung bootloader; Download mode lives here and can't be overwritten by flashing boot/recovery) → picks `boot` or `recovery` (recovery if the key combo is held) → applies DTBO to the DTB from the image → starts the kernel.

Mainline kernels can't be started by S-LK as-is (display trigger, DTBO application, memory map), which is why the mainline projects chain through a payload. **uniLoader** ([ivoszbg/uniLoader](https://github.com/ivoszbg/uniLoader)) is packed as the "kernel" of a v2 boot image and carries the Linux Image, DTB and ramdisk. **lk3rd** ([exynos990-mainline/lk3rd](https://github.com/exynos990-mainline/lk3rd)) is a third-stage bootloader for the "hubble" (S20) and "canvas" (Note20) families with a **fastboot interface (`fastboot boot`)**. That would make kernel testing much safer later, but its README says it is **no longer actively developed**.

### Flashing tools

- **Download mode** (Odin protocol): no fastboot on Samsung. Flash with Odin3 (Windows), Odin4 (Linux), or **Heimdall**.
- **Heimdall:** upstream [Benjamin-Dobell/Heimdall](https://github.com/Benjamin-Dobell/Heimdall) is old (last release 1.4.2). Debian/Ubuntu ship `heimdall-flash` **2.0.2** ([Debian trixie manpage](https://manpages.debian.org/trixie/heimdall-flash/heimdall.1.en.html)) from the maintained fork (git.sr.ht/~grimler/Heimdall, which did not load during research). There is **no confirmed report of Heimdall flashing an S20+**. One 2026 report on an S20 5G (SM-G981B, same family) says `heimdall print-pit` works but `heimdall flash --RECOVERY` hangs with no progress bar, unresolved ([/e/ forum](https://community.e.foundation/t/installation-on-samsung-galaxy-s20-5g-failed/81520)). Treat Heimdall as **unverified on this model**. First test it read-only with `heimdall print-pit`.
- **[samloader-rs](https://github.com/topjohnwu/samloader-rs)** (Rust port of the maintained Heimdall fork, Apache-2.0, 3.0.0 of 2026-12-16): what LineageOS now documents for y2s. Downloads official firmware too. **Primary method on the owner's stock phone** (T3.8, [`03-device-stock-path.md`](03-device-stock-path.md)), Odin as fallback.
- **`dd` from a root shell** (rooted LineageOS, or a custom recovery's adb shell): writes `/dev/block/by-name/<partition>` directly. The Docker-kernel project used this on an SM-G985F, and the z3s project uses it too. Stock Android has no root, so on the owner's phone this only works from a custom recovery.
- **Key combos** (to confirm on the device): **recovery** = power off, then hold **Volume Up + Power** with the **USB cable connected** (force-restart first with Volume Down + Power ~10 s). Source: Emerichek README. **Download mode** = power off, hold **Volume Up + Volume Down** and plug in the USB cable. This is the usual combo for Samsung phones of this generation, not confirmed from a primary source for y2s.
- **After a failed boot:** the bootloader/kernel log of the previous boot is in `/proc/last_kmsg` (readable from recovery or rooted Android) and `/sys/fs/pstore/`. `panic=` / a watchdog reset brings the phone back to the normal boot (Android).

## 5. What the 4.19 gaps actually break (Lead's question)

| Gap on 4.19 | Who would use it | Effect | Verdict |
|---|---|---|---|
| cgroup v2 **cpuset** (needs 5.0) | Docker `--cpuset-cpus/--cpuset-mems`. umbreld: **not used** (its sandbox enables only `+memory +cpu +pids`, `modules/utilities/sandbox.ts`) | `docker info` warns "No cpuset support". A container or app compose file that sets `cpuset` fails to start. `--cpus` (cpu.max) still works | **Warning.** Breaks only apps that pin CPUs, which is rare. |
| cgroup v2 **freezer** (needs 5.2) | `docker pause/unpause`, `systemctl freeze`. umbreld: **not used** (its only "pause" is libvirt pausing a VM, which QEMU does itself) | `docker pause` errors | **Warning.** Nothing in the umbrelOS flow pauses containers. |
| **`cpu.idle`** (needs 5.15) | `umbrelbackground.slice` (`CPUWeight=idle`) for the photo/video/document indexing models | systemd 257 skips writing `cpu.weight` for idle and logs "Failed to set 'cpu.idle'" (`src/core/cgroup.c`, `cgroup_apply_unified_cpu_idle`). The slice runs at default weight 100 | **Degraded.** Indexing competes with apps for CPU instead of yielding. Upstream's VM test that expects `cpu.idle=1` would fail, but that is a test, not the runtime. |
| **memory.oom.group** | umbreld sandbox | Added in **4.19**, so available | OK |
| systemd below its 5.4 "recommended baseline" (pidfd, new mount API, `CLONE_INTO_CGROUP` 5.7) | systemd | `old-kernel` taint, fallback code paths | **Warning.** systemd supports ≥3.15. Fallbacks are less tested upstream. |
| zstd initramfs (5.9) | Debian initramfs-tools default | Kernel can't unpack it | **Must fix:** `COMPRESS=gzip` (OS-Build item T2.3) |
| Kernel 4.19 EOL | everything | No upstream security fixes since the last 4.19 release. LineageOS/CIP-style backports only | **Risk to accept** for a test/bring-up device, not for a long-running node |

Bottom line: on 4.19 umbreld and Docker **run**. Two Docker features (CPU pinning, pause) return errors if something asks for them, and background indexing is not CPU-deprioritised. None of it blocks M3 ("UI served by the phone").

## 6. Recommendation and risks

**First boot (M3): downstream 4.19 from LineageOS `lineage-23.2`.**

1. Build `Image` from `android_kernel_samsung_universal9830@lineage-23.2` with `exynos9830_defconfig` + `y2s.config` + `device/common/phonenode.config` + a y2s fragment that holds:
   - `CONFIG_CMDLINE` (root, init, console, `swapaccount=1`, `selinux=0`)
   - SELinux bootparam on, drop `cgroup_disable=pressure`
   - everything built in (`=y`), so the initramfs needs no modules. That sidesteps OS-Build item T2.3 for now
   Build with `LLVM=1 LLVM_IAS=1`, clang r416183b.
2. Make the test image by **repacking the LineageOS recovery image**: keep its header v2 layout, DTB and recovery DTBO, and replace the kernel and ramdisk with ours (`unpack_bootimg`/`mkbootimg` or `magiskboot`). It must fit in 65.8 MiB. That limits the initramfs, so use `MODULES=dep` and gzip.
3. Put the umbrelOS rootfs (the `-phone` variant from OS-Build) and the data partition on the **microSD card**. This touches no Android partition, so stock Android stays intact as the fallback.
4. After the owner has unlocked the bootloader (their decision; it wipes the phone), flash the image to `recovery` from Download mode with samloader-rs (T3.8, [`03-device-stock-path.md`](03-device-stock-path.md) step 5). Boot it with the recovery key combo. A normal reboot returns to stock Android, which also restores stock recovery.
5. Access via USB NCM/RNDIS gadget + SSH (configured in the initramfs or rootfs), then the umbrelOS web UI over the USB link.

**Parallel track (M4/M5): mainline.** Start a `y2s` device tree from `exynos990-x1s-common.dtsi` and try the omnipha 7.3 / z3s trees' UFS, PMIC and Wi-Fi patches. Revisit lk3rd (`fastboot boot`) or uniLoader for safer test boots. Switch when UFS + USB networking + Wi-Fi + charging work on the y2s.

| Risk | Mitigation |
|---|---|
| The recovery image replaces the current recovery while we test | Stock Android restores stock recovery on its next normal boot. Lineage Recovery is re-flashed from Download mode when needed. Download mode itself cannot be overwritten this way. |
| Kernel built with the wrong toolchain dies silently | `LLVM=1 LLVM_IAS=1`, clang r416183b. Verify the image size is close to stock. |
| The bootloader ignores the boot.img cmdline | `CONFIG_CMDLINE` + `CMDLINE_EXTEND`. The root device must be addressable without a build-time UUID: `root=PARTLABEL=…` or a fixed PARTUUID we set when partitioning the SD card |
| Samsung drivers expect Android userspace (USB gadget via configfs + Samsung USB notifier, Wi-Fi firmware from `/vendor`, charging) | First boot needs only USB networking. Wi-Fi firmware and the charging behaviour belong in M4. |
| Heimdall may not work with this model | samloader-rs as the primary tool, tested read-only (`print-pit`) first. Odin as the fallback |
| Unlocking wipes the phone and the first custom image trips Knox permanently | The owner decides when. Consequences and the stock-firmware way back are in [`03-device-stock-path.md`](03-device-stock-path.md) |
| 4.19 is EOL | Acceptable for M3. It is the main reason to pursue mainline for a long-running node. |
| Rugix first-boot bootstrap repartitions the disk it boots from (board T2.2) | With the rootfs on the microSD card, the worst case is a repartitioned SD card, never UFS. Still, ship the phone image without Rugix bootstrapping (single slot) until T2.2 is designed. |
| EFS / IMEI loss | Never write to `efs`, `sec_efs`, modem, S-Boot or PIT. Back up EFS first (T3.4). |

## T3.6: Building the downstream kernel

Script: [`scripts/device-build-kernel.sh`](../../scripts/device-build-kernel.sh). Tool image: [`device/kernel-builder/Dockerfile`](../../device/kernel-builder/Dockerfile) (Debian bookworm-slim, pinned by digest). Device fragment: [`device/samsung-y2s/y2s-phonenode.config`](../../device/samsung-y2s/y2s-phonenode.config).

| Pin | Value |
|---|---|
| Kernel | `LineageOS/android_kernel_samsung_universal9830` @ `0d6cd86ea14b8ff28f9099a4c122cd7d96d71434` (lineage-23.2 HEAD on 2027-01-01) |
| clang | `LineageOS/android_prebuilts_clang_kernel_linux-x86_clang-r416183b` @ `54220fd601050b350b2af7adc913089ebf0e7aed` |
| gcc-4.9 prebuilt (on PATH, as in the known-good recipe) | `LineageOS/android_prebuilts_gcc_linux-x86_aarch64_aarch64-linux-android-4.9` @ `5e030eafe024784a73cdf47e6936ac0dbfc763dc` |

Config = `exynos9830_defconfig` + `y2s.config` + `phonenode.config` (tiers required, bringup, recommended, with `=m` turned into `=y`) + the y2s fragment, then `olddefconfig`. The LineageOS y2s config has **no modules** (`=m`) at all, so `Image` + DTBs is the whole kernel and the initramfs needs no `/lib/modules`.

Gates (the build stops before compiling if any fails):

1. `CONFIG_LTO_CLANG=y` after `olddefconfig`. Without LTO the image doesn't boot on this device.
2. `device-check-kconfig.sh`: every `required` line of both fragments is met in the **final** `.config`.
3. Image ≤ 60 MiB (recovery is 65.8 MiB and also holds the initramfs). Warn above 46 MB (stock ~42.5 MB).

`merge-warnings.txt` lists every requested option that didn't survive `olddefconfig` (for example `EXFAT_FS` and `RD_ZSTD`, which don't exist in 4.19).

Notable config changes versus LineageOS, beyond the Docker/systemd options:

- `FW_LOADER_USER_HELPER` off. LineageOS also forces `FW_LOADER_USER_HELPER_FALLBACK=y`, which hands every firmware request to Android's ueventd. Under Debian nothing answers, and each firmware load would stall until its timeout.
- `CONFIG_CMDLINE` replaced. `cgroup_disable=pressure` is dropped, and `root=PARTLABEL=phonenode-root rootwait rw selinux=0` etc. are added. The microSD system partition must carry that GPT name (T3.7 and OS-Build).
- `SECURITY_SELINUX_BOOTPARAM=y`, so `selinux=0` takes effect. AppArmor is built in but inactive until `security=apparmor` (later).
- `USER_NS=y` (needed by systemd and umbreld's sandbox). The Docker-kernel project left it off, citing Samsung RKP. This tree has no RKP, so the risk is only the usual user-namespace attack surface.

Server run (after Lead review; Docker group rights only, no sudo):

```bash
# in a checkout of this repo on the server, e.g. ~/phonenode/device/phonenode-os
scripts/device-build-kernel.sh all --dry-run    # print every step
scripts/device-build-kernel.sh image
scripts/device-build-kernel.sh fetch            # ~2-3 GB, network on
scripts/device-build-kernel.sh build            # --network none, 6 CPUs, 12 GB, nice/ionice idle
scripts/device-build-kernel.sh status
```

Outputs in `~/phonenode/device/artifacts/<UTC time>-0d6cd86ea14b/`: `Image`, `dtbs/`, `config`, `System.map`, `kconfig-check.txt`, `merge-warnings.txt`, `merge.log`, `build.log`, `manifest.txt` (pins, toolchain version, cmdline, image size), `SHA256SUMS`.

### First build result (2027-01-01)

Run on the test server from repo commit `bf96d02` (artifacts `~/phonenode/device/artifacts/20270101T141220Z-0d6cd86ea14b/`):

| Item | Result |
|---|---|
| Gates | LTO_CLANG on. `phonenode.config` required **94/94**, bringup 15/15, recommended 34/37. y2s fragment 4/4 |
| Not applied (don't exist or can't apply on 4.19) | `RD_ZSTD` (needs 5.9, so a gzip initramfs), `CGROUP_HUGETLB` (no `HUGETLBFS` in this config), `EXFAT_FS` (needs 5.7) |
| `uname -r` | `4.19.325-cip126-st10-phonenode-g0d6cd86ea14b` |
| Image | **43 419 664 bytes**, SHA-256 `a2910858a76a2858e7de6dd3c450f4465131e13edc17bbe321b36921ae29813a`. Leaves ~22 MiB of the 65.8 MiB recovery partition for initramfs + DTB |
| DTBs | `exynos9830.dtb` + 8 board `.dtbo` |
| Compile time | ~8 min at 6 CPUs (nice/ionice idle, host load ~11) |
| Toolchain | Android clang 12.0.5 (r416183b, build 7284624) |

The first attempt (same day) stopped at the required-options gate on `CGROUP_NS`. That option doesn't exist in any kernel: cgroup namespaces are always built in. It was removed from the fragment in `bf96d02`. So the gate works as intended.

Not known yet: whether this LineageOS kernel boots on the owner's **stock** bootloader (rev N). Expected yes: LineageOS requires the latest stock Android 13 firmware underneath, and ships no bootloader of its own. Booting Lineage Recovery (same kernel tree) is the first test. See [`03-device-stock-path.md`](03-device-stock-path.md), decisions 2–3.

## T3.7 prep: recovery repack (2027-01-01)

`scripts/device-repack-recovery.sh` makes the test image. Run on the test server like the kernel build (labelled container, `--network none` for repack, files under `~/phonenode/device/`):

```bash
scripts/device-repack-recovery.sh fetch       # pinned AOSP tools + pinned Lineage Recovery base
scripts/device-repack-recovery.sh selftest    # proves the tools and our .cfg files reproduce the base
scripts/device-repack-recovery.sh repack --kernel-artifacts ~/phonenode/device/artifacts/<kernel build> --ramdisk <initramfs.gz>
```

Decisions:

- **Base: Lineage Recovery y2s, LineageOS 24.0 nightly 20261226** (`recovery.img`, SHA-256 `a27181e7…d036a`, exactly the 69 009 408-byte partition). 23.2 builds are no longer on the download server. We keep only its header layout (header v2, base `0x10000000`, kernel `+0x8000`, ramdisk `+0x01000000`, tags `+0x100`, page 2048, os_version 17.0.0, patch level 2026-12) and its AVB footer parameters. Kernel, ramdisk, DTB and recovery DTBO are all ours.
- **DTB and recovery DTBO are Android DT tables** (magic `d7b7ab1e`), not raw DTBs. They are built with AOSP `mkdtboimg cfg_create` from our kernel build's `dtbs/` and `device/samsung-y2s/dtb.cfg` / `recovery-dtbo.cfg`. Those are LineageOS's `configs/kernel/exynos990.cfg` and `y2s.cfg` (board revision ranges in `custom0`/`custom1`), copied at device-tree commit `4d69724f` on `lineage-24.0`. LineageOS pads each table with zeros to a whole 2048-byte page; the script does the same.
- **AVB hash footer signed with the AOSP public test key**, with the base's algorithm (SHA256_RSA4096) and rollback index (1), the same way LineageOS signs its recovery. On the owner's path the stock `vbmeta` stays, so the signature isn't what lets it boot (the unlocked bootloader is). Matching Lineage's image keeps the one variable we test to kernel + ramdisk. There is no `SEANDROIDENFORCE` trailer in Lineage's image, so we add none.
- Pinned tools: AOSP `mkbootimg` `d2bb0af5`, `libufdt` `9b70f594`, `avb` `76117860`. They run with `python3 -E -s` (not `-I`: mkbootimg imports its own modules).
- Gates: base image hash; kernel artifacts' `SHA256SUMS`; ramdisk main archive must be gzip (or legacy lz4), optionally after uncompressed early cpio segments (see below): zstd is refused because 4.19 can't unpack it; xz, lzma, bzip2 and lzo are refused because gzip is the agreed format (board T2.3; this config has `RD_XZ=y`, so xz is a policy choice, not a kernel limit); payload + 64 KiB must fit the partition; output exactly partition-sized; `avbtool verify_image` passes.

Results on the server:

| Check | Result |
|---|---|
| `selftest` 1: rebuild the base from its own parts | Header and payload **byte-identical** (62 676 992 bytes). Footer differs only by avbtool's random salt, its version string and Lineage's build-fingerprint property |
| `selftest` 2: our `.cfg` files vs Lineage's DT tables | **Byte-identical** for both DTB and recovery DTBO after page padding |
| Trial `repack`: T3.6 kernel (`a2910858…`) + our DT tables + Lineage's own ramdisk as a stand-in | OK: 63 647 744-byte payload, AVB verifies, `artifacts/recovery-20270101T151126Z/`. **Server-only smoke test, not for flashing**: Android's init in that ramdisk is unlikely to accept our `selinux=0` command line |

**Initramfs budget for OS-Build (T2.3):** with the current 43 419 664-byte kernel, the ramdisk may be at most **23 367 680 bytes (~22.3 MiB)**. That is 69 009 408 minus the header page, the page-padded kernel, recovery DTBO (1 810 432) and DTB (342 016), minus 64 KiB for the AVB footer. Lineage's own ramdisk is 18.1 MB (lz4).

**Early cpio segments (2027-01-01, from OS-Build 6445229).**
- **What OS-Build produces.** initramfs-tools 0.148 can write an uncompressed newc cpio ("070701") in front of the gzip main archive. It holds files that are already compressed (`*.ko.xz`, microcode). OS-Build's stand-in kernel export is 11 066 201 bytes: a 534 528-byte cpio, then 10 531 673 bytes of gzip.
- **4.19 unpacks this.** `init/initramfs.c` `unpack_to_rootfs()` at our pin `0d6cd86e` handles it:
  - a `'0'` at a 4-aligned offset starts an uncompressed cpio;
  - NUL padding is skipped;
  - every other segment goes to `decompress_method()`, so archives of mixed compression can follow each other.
- **The one condition.** After a cpio trailer, the next archive must start at a 4-aligned offset. Otherwise `do_reset()` stops with "broken padding".
- **The repack's check.** `scripts/device-ramdisk-segments.py` walks the file the same way. It logs each segment (`cpio 0 534528; gzip 534528 10531673` for the stand-in file), refuses a misaligned archive, refuses a cpio-only file, and applies the rules above to the main archive.
- **Tests.** `scripts/device-test-ramdisk-segments.sh` passes 10/10:
  - accepted: gzip alone, one early cpio + gzip, two early cpio + gzip;
  - refused: early cpio + zstd, early cpio + xz, zstd alone, cpio alone, misaligned gzip, truncated cpio.
- **End to end.** A full repack with an early cpio in front of our debug initramfs passed, and an early cpio + zstd ramdisk was refused.
- **Expected for the real y2s export:** the y2s kernel is built with no modules (`=m` turned into `=y`, T3.6), so it should have no early segment, or only a tiny one (microcode doesn't apply on arm64). OS-Build will confirm once a y2s export exists. The early segment counts against the 23 367 680-byte budget like everything else.

## T3.7: Test boot 1 image (2027-01-02)

**Device-kernel export for OS-Build.** `scripts/device-build-kernel.sh export ARTIFACTS` produces the layout that `os/phone/umbrelos-base-phone.Dockerfile` takes. It refuses to run unless the build tree's `.config` and `Image` match ARTIFACTS, and it checks that `make modules` leaves the Image byte-identical. The builder image is now `:3`, which adds kmod for depmod.

Export: `~/phonenode/device/artifacts/device-kernel-y2s-20270102T051753Z` (commit 11d7363). The SHA-256 of its `SHA256SUMS` file is `30deaae95909a2488c5b5e5e976b5390985dde212926efd8afe902552527932b`.

| Part | Content |
|---|---|
| `KERNEL_VERSION` | `4.19.325-cip126-st10-phonenode-g0d6cd86ea14b` |
| `boot/config-<kver>` | SHA-256 `223ef7c4…e13a` |
| `lib/modules/<kver>/` | No `.ko` files: the config has no `=m`. `modules.builtin` lists 739 built-in drivers, so `modprobe ext4` and the like succeed quietly. `modules.order` is empty. depmod (kmod 30) writes the indexes. There is no `modules.builtin.modinfo`: that file only exists from Linux 5.2 on, and depmod just warns. |
| `Image`, `vmlinuz -> Image` | `a2910858…813a`, the same kernel as Test boot 0 |

**Userspace on 4.19 (checked with OS-Build).**
- Everything Docker needs on cgroup v2 is `=y`:
  - memory: `MEMCG`, `MEMCG_SWAP`
  - cpu: `CGROUP_SCHED`, `FAIR_GROUP_SCHED`, `CFS_BANDWIDTH`
  - io: `BLK_CGROUP`, `BLK_DEV_THROTTLING`
  - pids: `CGROUP_PIDS`
  - device control: `CGROUP_BPF`, `BPF_SYSCALL`
  - plus every namespace, `SECCOMP_FILTER`, overlayfs, veth, bridge and NAT, and `PSI` (an Android backport; mainline has it from 4.20).
- systemd 257 (trixie):
  - Its README, REQUIREMENTS section, sets the hard minimum at Linux 3.15 and only *recommends* 5.4.
  - On 4.19 it sets the "old-kernel" taint and warns, but runs.
  - Missing on 4.19: pidfd (5.4), and `CLONE_INTO_CGROUP` and BPF links (5.7).
- Kernel limits, not config:
  - cgroup v2 has no cpuset controller (5.0) and no freezer (5.2). So `docker pause` and `--cpuset-*` fail, and Docker logs warnings about it.

**The Test boot 1 recovery image.**

| Field | Value |
|---|---|
| Kernel | `artifacts/20270101T141220Z-0d6cd86ea14b` (Image `a2910858…813a`) |
| Initramfs | OS-Build run `20270102T051904Z` (phonenode-os e39e256, upstream 661230d1). `initrd.img-4.19.325-cip126-st10-phonenode-g0d6cd86ea14b`, 10 470 580 bytes, SHA-256 `213f4e6f70d7a8383218652e92f38749f4908b6856d739c33070dcee73d4120f`. Segments: `gzip 0 10470580`, no early cpio. It contains initramfs-tools `init` and `scripts/local`, udevadm, blkid and the `modules.builtin` indexes, and finds root by `PARTLABEL=phonenode-root`. |
| Image | `~/phonenode/device/artifacts/recovery-20270102T055359Z/phonenode-recovery.img`, 69 009 408 bytes, SHA-256 `acbf49e82db5e7bed5ec2957dc3f7398b23f9c6319750de726998ce068aca032`. 12 658 KiB free; `avbtool verify_image` OK |
| Kernel side of the microSD | `MMC_DW_EXYNOS`, `MMC_BLOCK`, `EFI_PARTITION`, `EXT4_FS` built in. No framebuffer console on y2s (it crashed on DECON, see [03-device-display.md](03-device-display.md)); `PSTORE_RAM` and `PSTORE_CONSOLE` for the log of a failed boot |

> **Superseded (T3.13):** this kernel has the framebuffer console, which would crash at DECON probe. A new Test boot 1 image follows from the `-p0d90e4a7` kernel and OS-Build's rebuilt initrd ([03-device-display.md](03-device-display.md)). Don't flash the files below.
>
> **Replacement recovery image (2027-01-02):** `~/phonenode/device/artifacts/recovery-20270102T115018Z/phonenode-recovery.img`, 69 009 408 bytes, SHA-256 `2e6ca10c96760a380c0f45c630a163e6a37d3da6f35acc9cc796801c6620e948`; 12 712 KiB free, `avbtool verify_image` OK. Kernel `20270102T095223Z-0d6cd86ea14b` (`4.19.325-cip126-st10-phonenode-g0d6cd86ea14b-p0d90e4a7`, Image SHA-256 `21c45dab…0a097`), our DT. Initrd: OS-Build run `20270102T103451Z` (rootfs built at 6f1d2ce, packaged at 40d6b6e) from export `device-kernel-y2s-20270102T095544Z`, 10 480 025 bytes, one gzip stream, SHA-256 `a4f34a96495943626526e8508d3c289148c0392d1ab1b71967196050af2756e9`. The microSD image of that run has the first kiosk without OS-Build's QA fixes, so it is not handed out; the new hand-over waits for OS-Build's next y2s SD image, whose initrd must be byte-identical to this one (or the recovery image is repacked).

**Hand-over (2027-01-02):** `~/phonenode/device/artifacts/testboot1-20270102/` holds the recovery image above and `phonenode-sd.img.xz`:
- `phonenode-sd.img.xz`: 1 102 515 632 bytes, SHA-256 `64b2dac7abfb9af0378866b21ae001f29e10e913f73f566b81fa81dbbf358694` (`xz -T6 -3`).
- It unpacks to OS-Build's `phonenode-sd.img`: run `20270102T063800Z`, phonenode-os 041cb7b, USB function rndis, SHA-256 `6a4ce04372a6bf70c4985768a27ce959938a6c02baccd7d24e582885025acfdc`, 11 GiB, p1 `phonenode-root` 8 GiB, p2 `phonenode-data` 2 GiB, grown on first boot.
- The initrd of that run is byte-identical to the one in the recovery image.
- The owner steps are [03-owner-checklist.md](03-owner-checklist.md) step 5b.
- Earlier SD images `b10e26f5…` and `277fb653…` are NCM: **don't use them.**

**Failure behaviour.** The compiled-in `panic=10` applies to kernel panics, and also to initramfs-tools: its `panic()` reboots after 10 s when `panic=` is set, instead of opening a shell. A failed boot therefore restarts the phone by itself, normally into stock Android. Android's boot overwrites the pstore console from our boot. To keep the log, the owner holds the Download mode keys while the phone restarts, then boots Lineage Recovery and reads `/sys/fs/pstore` ([03-owner-checklist.md](03-owner-checklist.md), step 5b). Keep `panic=10`: an unattended phone that reboots into Android is safer than one stuck at a shell nobody can type into.

**NCM has no usable OS descriptors on this kernel (checked 2027-01-02).**
- **The source.** The y2s `drivers/usb/gadget/function/f_ncm.c` at pin `0d6cd86e` has half a backport:
  - `u_ncm.h:27-29` has the `ncm_interf_group`, `ncm_os_desc` and `ncm_ext_compat_id` fields;
  - `ncm_alloc_inst()` (`f_ncm.c:1892-1908`) never calls `usb_os_desc_prepare_interf_dir()`, so there is no `functions/ncm.*/os_desc/interface.ncm`;
  - nothing allocates `f->os_desc_table`, but `ncm_bind()` at `f_ncm.c:1557-1559` writes `f->os_desc_table[0].if_id` whenever `cdev->use_os_string` is set.
- **The consequence.** Setting `os_desc/use=1` with NCM in the configuration is a NULL write at UDC bind. With `CONFIG_PANIC_ON_OOPS=y` that panics the kernel and reboots the phone. `f_rndis.c` is complete: it allocates the table at lines 734-739 and creates `interface.rndis` at line 1023.
- **Who is affected.**
  - OS-Build's gadget (ca1f731) sets `use=1` only when `interface.<f>` exists. On y2s it skips the descriptor and logs a warning: safe, but Windows 10 still sees an unknown device.
  - The debug initramfs set `use=1` whenever `os_desc` existed, so `--usb ncm` would have panicked at bind. It now applies the same guard. The Test boot 0 hand-over is `--usb rndis`, built before the fix, and unaffected.
- **Decision for Test boot 1:** RNDIS (docs/decisions.md). The device-kernel export carries it as `USB_FUNCTION=rndis` (c8d3e8b, export `20270102T063844Z`, SHA256SUMS `c3177c76…2cb6cf`). OS-Build's build takes it as the default and refuses a conflicting `--usb-function` (a4957af). `USB_CONFIGFS_RNDIS=y`. Backporting the upstream f_ncm OS-descriptor patch is possible later: allocate the table in bind, create the interface dir in `alloc_inst`, free both. NCM then gets WINNCM.

**Found while preparing it: the USB network on Windows 10.**
- **The problem.** The owner's Windows 10 22H2 ships `usbncm.inf`, and it binds only devices that announce `USB\MS_COMP_WINNCM`. The generic class line is commented out. OS-Build's rootfs gadget set Microsoft OS descriptors only for RNDIS, so with NCM the owner's PC would see an unknown device.
- **The fix.** It was reported to OS-Build: announce compatible ID `WINNCM` for NCM, as the debug initramfs does. Linux and macOS ignore the descriptor. The fallback is `--usb-function rndis`.

## T3.12: f_ncm OS descriptors (2027-01-02)

The backport described above is done as kernel patch `device/samsung-y2s/kernel-patches/0002-f_ncm-os-descriptors.patch` (GPL-2.0, sha256 `130070c7…53a75c`). It changes only `f_ncm.c`, the same way `f_rndis.c` in this tree does it:
- `ncm_alloc_inst()` initialises the `ext_prop` list and creates `functions/ncm.<name>/os_desc/interface.ncm` with `usb_os_desc_prepare_interf_dir()`. `ncm_free_inst()` frees that group.
- `ncm_bind()` allocates a one-entry `os_desc_table` when the gadget uses OS strings, before the `if_id` write that used to hit NULL. Bind failure (the `netdev_cleanup` label, which every later failure reaches) and `ncm_unbind()` free it.

OS-Build's gadget guard (ca1f731) already looks for `os_desc/interface.ncm` and then writes `WINNCM`, so no userspace change is needed once this kernel is in use.

**Build (server only, not exported, nothing for the device yet):** `artifacts/20270102T115535Z-0d6cd86ea14b`, `uname -r` `4.19.325-cip126-st10-phonenode-g0d6cd86ea14b-p0e2046a2`, Image 43 354 128 bytes, phonenode_repo c3f3186. Required options 5/5, LTO on, 0 compiler warnings (as before), `config` byte-identical to `20270102T095223Z`. `llvm-nm` on the LTO bitcode `f_ncm.o` shows the new undefined reference to `usb_os_desc_prepare_interf_dir`.

**Not yet tested at run time.** This is vendor 4.19 Exynos code that doesn't boot in QEMU, so the first run is on the phone, after Test boot 1 (which stays on the `-p0d90e4a7` kernel and RNDIS). Checks for that run, with `USB_FUNCTION=ncm`:
1. `ls /sys/kernel/config/usb_gadget/*/functions/ncm.*/os_desc/` lists `interface.ncm`.
2. The gadget binds with `os_desc/use=1` and the phone doesn't reboot (pstore clean).
3. On the owner's Windows 10 PC, Device Manager shows the phone under *Network adapters* as *UsbNcm Host Device*, and `ping` over the link works.
4. Unplug and replug five times (unbind/bind frees and reallocates the table).

If all four pass, Lead can switch y2s back to NCM (the decision record in docs/decisions.md); until then RNDIS stays.

## Safety plan (updated)

1. **Back up first**: EFS first, then boot, recovery, dtbo, vbmeta. On the owner's stock phone this needs the unlock + Lineage Recovery route in [`03-device-stock-path.md`](03-device-stock-path.md), then [`03-device-backup.md`](03-device-backup.md) Part 1.
2. Only ever write `recovery` (test images) and the microSD card. `boot` keeps stock Android.
3. Boot recovery with the key combo. If it fails, force-restart (Volume Down + Power ~10 s) and the phone boots stock Android.
4. Only after repeated good test boots do we discuss moving umbrelOS to `boot` and internal storage.

## Open questions for the owner

1. Answered 2027-01-01: stock firmware, stock recovery, no root, bootloader locked (see `docs/hardware.md`). Next owner steps and report-backs: [`03-device-stock-path.md`](03-device-stock-path.md).
2. Is a microSD card available (≥ 32 GB; ≥ 64 GB is more comfortable)?
3. Read-only checks, safe to run now:
   ```bash
   adb shell getprop ro.product.device          # expect y2s
   adb shell getprop ro.boot.bootloader         # bootloader version
   adb shell uname -a                           # kernel version
   adb shell ls -l /dev/block/by-name/          # partition names (no writes)
   ```

## Sources

- Linux DT and drivers: <https://github.com/torvalds/linux> (tags v6.12–v7.3 and `master`, fetched 2027-01-01): `arch/arm64/boot/dts/exynos/`, `drivers/ufs/host/ufs-exynos.c`, `drivers/phy/samsung/`, `drivers/tty/serial/samsung_tty.c`, `drivers/clk/samsung/clk-exynos990.c`
- S20 board DT series: <https://patchew.org/linux/20241206184609.2437-1-umer.uddin@mentallysanemainliners.org/>
- z3s mainline port: <https://github.com/Bentlybro/z3s-mainline-linux> (README, `docs/build-and-flash.md`)
- Note20/S20 mainline tree: <https://github.com/omnipha/linux-samsung-s20-note20-exynos990>
- exynos990-mainline org (linux, lk3rd): <https://github.com/exynos990-mainline>
- uniLoader: <https://github.com/ivoszbg/uniLoader>
- pmaports: <https://gitlab.nura.eco/nura/pmaports>. Nura wiki y2s page: <https://wiki.nura.eco/wiki/Samsung_Galaxy_S20+_(samsung-y2s)> (via search summary only)
- LineageOS kernel: <https://github.com/LineageOS/android_kernel_samsung_universal9830/tree/lineage-23.2>
- LineageOS device config: <https://github.com/LineageOS/android_device_samsung_universal9830-common/blob/lineage-23.2/BoardConfigCommon.mk>
- Docker on the SM-G985F downstream kernel: <https://github.com/Emerichek/exynos990-docker-kernel>
- Other downstream trees: <https://github.com/ExtremeXT/android_kernel_samsung_exynos990>, <https://github.com/N1709/android_kernel_samsung_exynos990/tree/openela-5.4>
- systemd `cpu.idle` handling: <https://github.com/systemd/systemd/blob/v257/src/core/cgroup.c>
- Heimdall: <https://github.com/Benjamin-Dobell/Heimdall>, <https://manpages.debian.org/trixie/heimdall-flash/heimdall.1.en.html>. S20 5G report: <https://community.e.foundation/t/installation-on-samsung-galaxy-s20-5g-failed/81520>
- TWRP for Exynos S20: <https://www.xda-developers.com/unofficial-twrp-now-available-exynos-samsung-galaxy-s20-s20-plus-s20-ultra/>
