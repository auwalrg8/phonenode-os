# Hardware

## Target test device

| Field | Value |
|---|---|
| Brand | Samsung |
| Model number | **SM-G985F/DS** (Galaxy S20+, international, dual SIM) |
| SoC | **Samsung Exynos 990** (spec sheet; confirm in the About screen or `getprop ro.board.platform`) |
| RAM / internal storage | 8 GB (7.3 GiB visible) / 128 GB, microSD slot |
| Current ROM / recovery | **Stock Samsung firmware** (One UI, Android 13), `G985FXXSNHYB1`, CSC XSP, security patch 2025-03-01, stock recovery. Docs cover Lineage Recovery and TWRP for later |
| Bootloader | **LOCKED** (`ro.boot.flash.locked=1`, verified boot green, vbmeta locked). OEM unlocking allowed (`sys.oem_unlock_allowed=1`). Knox warranty bit 0 (intact). Bootloader revision N (from `XXSN`). Checked 2027-01-01 |
| Stock kernel | 4.19.87 (Samsung, built 2025-02-27). Config saved in `device/samsung-y2s/stock-G985FXXSNHYB1.config`: **65/95** required options met |
| Root | none |
| Partitions | dynamic (`super`). Has `boot`, `recovery`, `dtbo`, `vbmeta`, `vbmeta_samsung`, `efs`, `sec_efs`, `param`, `up_param`, `userdata` (108 GB) |
| microSD | **none inserted** (slot available) |
| Battery removable? | TBD |
| USB-OTG works with powered SSD? | TBD |
| Charge while OTG? | TBD |
| postmarketOS port exists? | **No** (pmaports has no Exynos 990 package, 2027-01-01). Mainline has Exynos 990 DTs for x1s/x1slte/c1s/r8s but **not y2s**. See `docs/build/03-device.md` |
| Codename / downstream kernel | `y2s` / LineageOS `android_kernel_samsung_universal9830` (Linux 4.19.325) |
| Boot image | Android boot image header v2, page 2048, DTB in image, separate `dtbo`; bootloader ignores the boot.img cmdline |

## Second test device

| Field | Value |
|---|---|
| Model | **Samsung Galaxy Note 10 Lite** (exact model number TBD, e.g. SM-N770F) |
| SoC | Samsung Exynos 9810 (spec sheet; verify) |
| Status | planned after the S20+. Support both Lineage Recovery and TWRP |

## Why the SoC matters

- **Snapdragon:** many older Samsung Snapdragon devices (e.g. msm8916 generation) have good mainline support, and some can chainload `lk2nd` for `fastboot boot`.
- **Exynos:** mainline support is limited to a few models. Downstream Android kernels usually lack the config Docker needs and are hard to rebuild.

## Requirements umbrelOS puts on the device

- arm64 (aarch64) CPU
- Kernel ≥ 6.x preferred, with cgroup v2, namespaces, overlayfs, netfilter/nftables, veth, bridge (full list: `device/common/kernel-requirements.md`, M2)
- 4 GB+ RAM recommended (umbreld + Docker + bitcoind)
- External storage for the blockchain (USB-OTG SSD), or a pruned node on internal storage
- Working network: Wi-Fi firmware, or USB networking for bring-up

## Test server

Used for building and QEMU testing (M1–M2). Specs (CPU architecture, KVM availability, RAM, disk) go in `docs/build/01-umbrelos-arm64-qemu.md`. **Never record the server's address or credentials in the repo.**
