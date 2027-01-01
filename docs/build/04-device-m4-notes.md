# M4 research notes: Wi-Fi, charging, USB-OTG power, thermal (SM-G985F)

> Task T4.1, notes only. Written 2027-01-01 by Device-Kernel from the kernel we build (LineageOS `android_kernel_samsung_universal9830` `lineage-23.2` at `0d6cd86e`, T3.6 `.config`) and LineageOS's y2s device trees (`lineage-24.0`). Nothing here has run on the phone. "Expected" means read from source, not tested.

## Summary

| Topic | Finding | What M4 needs |
|---|---|---|
| Wi-Fi chip | **Broadcom BCM4375 (rev B1) on PCIe**, Samsung's `bcmdhd_101_16` driver, **built in** (`CONFIG_BCM4375=y`, `CONFIG_BCMDHD_PCIE=y`), cfg80211 | Firmware files in `/lib/firmware`, a stable MAC via sysfs, NetworkManager/wpa_supplicant as usual |
| Wi-Fi firmware | Standard `request_firmware()` (`DHD_LINUX_STD_FW_API`): `bcmdhd_sta.bin`, `nvram.txt`, `bcmdhd_clm.blob`, with chip-rev / module suffixes | Extract from the owner's own stock firmware; never commit or ship |
| Wi-Fi MAC | Compiled variant reads the MAC from **`/sys/wifi/mac_addr`** (written by userspace), else random per boot. It **does not write to `/efs`** in this build | Write a stable, locally administered MAC from `machine-id` before `wlan0` comes up. Don't mount EFS |
| Charge limit | **`/sys/class/power_supply/battery/batt_full_capacity`** (0–100): stops charging at N %, resumes at N−2 %. Also `store_mode` (hard 60–70 % or 70–80 %) | A systemd unit that writes e.g. `80` at boot (resets to 0 every boot) |
| OTG + charging | MAX77705 Type-C/PD 3.0 controller does DR_SWAP/PR_SWAP in its own firmware; kernel `typec` class + Samsung notifier switch dwc3 to host | A **USB-PD hub that powers the phone** while the phone is USB host (the DeX-hub setup). Test with the owner's hub/SSD |
| Thermal | Kernel-side zones with cpufreq/GPU cooling: **passive at 83 °C, "hot" at 115 °C**; battery-temperature charge limiting is inside `sec_battery` | Works without Android. Android's skin-temperature policy is lost: add a conservative userspace cap later |
| Bluetooth | BCM4375B1 over UART, patch files `bcm4375B1_*.hcd`; kernel has Samsung's `BT_BCM43XX` but **no `BT_HCIUART`/`BT_HCIUART_BCM`** | Not needed for umbrelOS. If ever wanted: add those options + `btattach -P bcm` |

## Wi-Fi in detail

**Driver.** `drivers/net/wireless/broadcom/Makefile` builds `bcmdhd_101_16/` for `CONFIG_BCM4375` (it also builds 101_12 objects; 101_16 is the one in our build tree). Power and PCIe bring-up are in-kernel (`dhd_custom_exynos.c`, `BCMDHD_OOB_HOST_WAKE`). The network interface is a normal cfg80211 device (`wlan0`), so `wpa_supplicant`/NetworkManager work the standard way. Firmware is loaded when the interface is brought up, not at boot.

**Firmware names and lookup.** The Makefile sets `DHD_LINUX_STD_FW_API` with `DHD_FW_NAME="bcmdhd_sta.bin"`, `DHD_NVRAM_NAME="nvram.txt"`, `DHD_CLM_NAME="bcmdhd_clm.blob"`, and `dhd_os_get_img_fwreq()` calls `request_firmware()`. Under Debian that means `/lib/firmware/<name>`. (The `CONFIG_BCMDHD_FW_PATH=/etc/wifi/...` Kconfig values are not used by this path.) The driver adds suffixes by chip revision and by radio module read from the chip's OTP/CIS (`dhd_custom_cis.c`, table of `_ES0x_semco_b0`… and `_b1`). LineageOS's y2s `proprietary-files.txt` lists what Android ships in `/vendor/firmware`:

- `bcmdhd_sta.bin_b1` (plus `bcmdhd_mfg.bin_b1` factory test and `bcmdhd_mon.bin_b1` monitor firmware, not needed)
- `bcmdhd_clm.blob` (regulatory data)
- `nvram.txt_<module>_<rev>`: 12 variants (`_1rh_es11_b0` … `_CS01_semco_b1`, `_ES0x_semco_b0`). The driver picks one from the OTP data
- `/vendor/etc/wifi/indoorchannel.info` (optional channel info)

Plan: copy **all** of these, same names, into `/lib/firmware/` of the rootfs. On first Wi-Fi bring-up, `dmesg` shows the exact names requested. We keep only those afterwards, or keep all (a few MB).

**Where the files come from, and licensing.** They are Broadcom/Samsung proprietary binaries with no redistribution licence. LineageOS doesn't redistribute them either: it *extracts* them from the device or an official firmware package (`extract-files.py`). So:

- **Never commit these files to this repo, and never put them in an image we publish.**
- Extract them for the owner's own phone, from the stock firmware package the owner already downloads in stock-path step 0 (`AP_G985F….tar.md5` → `super.img.lz4` → `lz4 -d` → sparse `simg2img` → `lpunpack` the `vendor` logical partition → read `/firmware/*` from the vendor filesystem, ext4 or EROFS, whichever it is). The same files are on the phone's own `vendor` partition inside `super`. Reading them there needs the LP metadata parsed (`lpunpack` or device-mapper), which is more fragile than doing it on the PC/server from the package.
- Tool (T4.3, done): `scripts/device-extract-firmware.sh` takes the owner's AP package and writes a `firmware/` folder for `os-phone-image.sh --firmware-dir`, in our labelled container with no network. The output stays on the owner's machines. See [04-device-firmware.md](04-device-firmware.md).

**MAC address.** The build defines `CUSTOMER_HW4` and not `PLATFORM_SLP`, so `dhd.h` sets `DHD_MAC_ADDR_EXPORT`. In that variant `dhd_set_macaddr_from_file()` takes the MAC from the sysfs attribute `/sys/wifi/mac_addr` (kobject `"wifi"` in `dhd_linux_exportfs.c`). If nothing was written it generates a random MAC. The other variant, which reads and even *writes* `/efs/wifi/.mac.info`, is **not compiled**. Android's vendor userspace normally reads the real MAC from EFS and writes it to `/sys/wifi/mac_addr`. Decision for PhoneNode: **don't read EFS at all.** A boot unit writes a stable, locally administered MAC derived from `/etc/machine-id` (same scheme as OS-Build's USB gadget MACs) to `/sys/wifi/mac_addr` before NetworkManager starts. The phone then keeps one address across reboots, so DHCP reservations work, and EFS stays untouched.

**Country code.** The driver starts with `CUSTOM_COUNTRY_CODE_XZ` (world-safe channels). Setting the real country goes through cfg80211 regulatory hints; whether bcmdhd honours `iw reg set` needs testing. World-safe is fine for a home node.

## Charging

The compiled charger stack is `drivers/battery_v2/` (`sec_battery`, `max77705_charger`, `max77705_fuelgauge`, `sec_direct_charger` with `pca9468`), all in-kernel. Attributes live on the `battery` power supply (`/sys/class/power_supply/battery/`):

- **`batt_full_capacity`** (`sec_battery_sysfs.c`): accepts 0–100. In `sec_battery.c`, when it is between 1 and 99, charging stops once capacity reaches it and restarts at value − 2 %. This is the kernel side of One UI's "Protect battery" (85 %). The field is reset to 0 at boot, so M4 ships a small systemd unit writing e.g. **80** (OS-Build's rootfs; Device-Kernel can propose it). When charging stops, the charger still powers the phone from the cable. That is how Protect battery works; confirm with `batt_current_ua_now` on the phone.
- `store_mode`: retail demo mode, holds 60–70 % or 70–80 % (`STORE_MODE_CHARGING_MAX/MIN` in `include/sec_battery.h`). A fallback if `batt_full_capacity` misbehaves.
- `batt_slate_mode`: stops charging input completely (runs from battery). Not for a 24/7 node.
- `siop_level`: Android's thermal input-current reduction (100 = no limit). Leave at the default.
- Read-outs useful for the umbrelOS dashboard/monitoring: `capacity`, `status`, `batt_temp`, `batt_current_ua_now`, `voltage_now`, `batt_charging_source`.

Battery swelling protection (charging limited by battery temperature) is inside `sec_battery` and works without Android.

## USB-OTG host power while charging

- Controller: **MAX77705** (`CONFIG_CCIC_MAX77705`, `CONFIG_PDIC_PD30`), Type-C + USB-PD 3.0, with the PD state machine in the chip's own firmware. `max77705_pd.c` handles received DR_SWAP/PR_SWAP, and `max77705_usbc.c` can send them (the `typec` class with `CONFIG_TYPEC=y` exposes `data_role`/`power_role`). `dwc3` is dual-role (`CONFIG_USB_DWC3_DUAL_ROLE=y`), switched by Samsung's CCIC/USB notifier chain (`CONFIG_USB_TYPEC_MANAGER_NOTIFIER`, `CONFIG_USB_HOST_NOTIFY`).
- Plain OTG adapter: the phone is host and **sources** VBUS, so it drains the battery, and a powered SSD may still pull power from the phone. Not viable 24/7.
- **Viable: a USB-C hub with PD pass-through** (a DeX-style multiport adapter). The hub is the power source, the phone is the power sink and the USB host, and the SSD hangs off the hub (self-powered SSD, or the hub powers it). This is the setup DeX uses on stock One UI, and the PD negotiation happens in the MAX77705 firmware, so it should not depend on Android userspace. To test in M4: `cat /sys/class/typec/port0/{data_role,power_role}`, `batt_charging_source`, `lsusb`, and whether the SSD stays up when the charger is unplugged and replugged (a role renegotiation can reset the bus).
- Host-mode power budget: keep the SSD self-powered or hub-powered. Don't rely on the phone's VBUS.

## Thermal

- `CONFIG_EXYNOS_ACPM_THERMAL=y` with `THERMAL_OF`, `CPU_THERMAL`, `GPU_THERMAL`, `ISP_THERMAL`, `DEVFREQ_THERMAL`, governors `step_wise` (default) and `power_allocator`.
- `exynos9830.dts` `thermal-zones`: big/mid CPU zones with trips at 20, 55 (active), **83 °C (passive, throttling)**, 95–110 (active steps) and **115 °C (hot)**, mapped to `cpufreq_domain1/2`. A further zone (GPU/other) steps from 76 °C to 101 °C, hot at 115 °C. So SoC throttling is kernel-side and works under Debian.
- What we lose from Android: the thermal HAL's **skin/virtual sensor** policy, which throttles earlier to keep the case cool. For a node sitting in a corner that matters less than for a phone in a hand, but sustained load (bitcoind IBD, Docker builds) will run at 83 °C SoC throttling. M4 proposal: a userspace cap (e.g. limit the big cluster's `scaling_max_freq`, or a thermald config) and logging zone temperatures to the dashboard. `CONFIG_THERMAL_WRITABLE_TRIPS=y` also allows lowering trip points from userspace.
- Sensors: `/sys/class/thermal/thermal_zone*/{type,temp}`. `THERMAL_HWMON=y` also exposes them via hwmon for standard tools.

## Open items for M4 (in test order)

1. Wi-Fi: extract firmware (tool above), `ip link set wlan0 up`, read `dmesg` for the requested names, associate with `nmcli`.
2. MAC: write `/sys/wifi/mac_addr` before up. Check that it survives a firmware reload (`ip link set wlan0 down/up`).
3. Charging: `echo 80 > …/batt_full_capacity`, charge past 80 %, confirm it stops and the phone stays powered.
4. PD hub: the owner's hub + SSD, with charging, roles and replug behaviour as above.
5. Thermal: a stress run with zone temperatures logged, to decide the userspace cap.

## Sources

- Kernel (pinned): `drivers/net/wireless/broadcom/{Makefile,bcmdhd_101_16/{Makefile,dhd.h,dhd_common.c,dhd_linux.c,dhd_custom_cis.c,dhd_linux_exportfs.c}}`, `drivers/battery_v2/{sec_battery.c,sec_battery_sysfs.c,include/sec_battery.h}`, `drivers/usb/typec/maxim/max77705/{max77705_pd.c,max77705_usbc.c}`, `arch/arm64/boot/dts/exynos/exynos9830.dts`, T3.6 `.config`
- LineageOS y2s blobs list: <https://github.com/LineageOS/android_device_samsung_y2s/blob/lineage-24.0/proprietary-files.txt>
- LineageOS extraction model: `extract-files.py` in the same tree
