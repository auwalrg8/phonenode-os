# M4: Samsung S20+ device overlay (T4.2)

> Written 2027-01-01 by Device-Kernel. For OS-Build (packaging, T2.6) and whoever debugs the phone. Background: [04-device-m4-notes.md](04-device-m4-notes.md). Decisions: `docs/decisions.md` (device files in `device/<model>/overlay/`, never write EFS, charge limit 80 %).

`device/samsung-y2s/overlay/` is copied over the `-phone` rootfs when the SD image is packaged. The rootfs itself stays device-neutral. Every script is a **no-op with one log line** when its sysfs node is missing, so the same overlay is harmless on other hardware and under QEMU.

| Unit | Script | What it does |
|---|---|---|
| `phonenode-charge-limit.service` (oneshot, `multi-user.target`) | `/opt/phonenode/device/charge-limit` | Writes `CHARGE_LIMIT` (default **80**) to `/sys/class/power_supply/battery/batt_full_capacity`: charging stops at 80 %, resumes at 78 %, the phone keeps running from the cable. The node resets to 0 at every boot, hence a boot unit. Reads back and fails loudly if the value didn't stick. If the node is missing and `CHARGE_LIMIT_STORE_MODE_FALLBACK=yes`, it turns on Samsung's `store_mode` instead (60–70 % on this non-factory kernel; one-way until reboot) |
| `phonenode-wifi-mac.service` (oneshot, `Before=network-pre.target NetworkManager.service wpa_supplicant.service`) | `/opt/phonenode/device/wifi-mac` | Writes a stable, locally administered unicast MAC to `/sys/wifi/mac_addr`: the first 6 bytes of `sha256("phonenode-wifi-mac:" + machine-id)`, first octet `xxxxxx10`. Never reads or writes EFS |
| `phonenode-thermal.timer` → `.service` (every minute, `timers.target`) | `/opt/phonenode/device/thermal` | One journal line per minute with every thermal zone in °C and the hottest one. Optional cap (`THERMAL_CAP_ENABLE=yes`): at or above `THERMAL_CAP_ABOVE_C` (75) it lowers `scaling_max_freq` of the listed clusters to the nearest step at or below `THERMAL_CAP_MAX_KHZ` (2.002 GHz), and restores `cpuinfo_max_freq` at or below `THERMAL_CAP_RELEASE_C` (65). Off by default: the kernel already throttles at 83 °C. The timer has `ConditionPathExistsGlob=/sys/class/thermal/thermal_zone*`, so under QEMU systemd skips it with one line |

Settings: `/etc/default/phonenode-power` (charge limit) and `/etc/default/phonenode-thermal` (cap). Both are commented.

## Why the Wi-Fi MAC ordering works

Source: `bcmdhd_101_16` in the kernel we build. For `CONFIG_BCM4375=y` the Makefile sets `ENABLE_INSMOD_NO_FW_LOAD`, so the driver registers at boot (`/sys/wifi/` exists from then on) but loads the firmware only when `wlan0` is first brought up. `dhd_process_cid_mac()` → `dhd_set_macaddr_from_file()` (the `DHD_MAC_ADDR_EXPORT` variant) copies the value written to `/sys/wifi/mac_addr` into the dongle during that firmware load (`dhd_msgbuf.c`, just before `dhd_preinit_ioctls`). So the unit only has to run before the first `ip link set wlan0 up`, which NetworkManager does. If `wlan0` is already up, the script says so: the address then applies from the next firmware load.

## Packaging (OS-Build, T2.6)

Copy the tree, then enable through the preset file shipped in the overlay (git can't carry the `.wants/` symlinks reliably from a Windows checkout):

```bash
cp -a device/samsung-y2s/overlay/. "$ROOTFS"/
systemctl --root="$ROOTFS" preset phonenode-charge-limit.service phonenode-wifi-mac.service phonenode-thermal.timer
```

Checked on the test server (systemd 249) against a copy of the overlay: `preset` creates exactly `multi-user.target.wants/phonenode-{charge-limit,wifi-mac}.service` and `timers.target.wants/phonenode-thermal.timer`. `systemd-analyze verify` reports no problems in the four units. Scripts need only bash, coreutils and awk.

## Tests

`scripts/device-test-overlay.sh` runs the scripts against fake sysfs trees (`PHONENODE_SYSFS` and config-path overrides). On the test server in our builder container: **26/26 pass**. Covered:

- no nodes at all: all three scripts are no-ops with one line each;
- charge limit 80, a custom value from the config, a bad value rejected, the store-mode fallback;
- MAC format, locally administered unicast, stable per machine-id, different per machine-id, not the raw machine-id, unset machine-id skipped, the warning when `wlan0` is already up;
- thermal log line, no cap when cool, cap to the nearest available step, hysteresis band, release.

`scripts/device-test-overlay-units.sh [--dtbs KERNEL_ARTIFACTS/dtbs]` checks the systemd and udev parts in a Debian trixie container (the rootfs release, systemd 257). Result 2027-01-02 with `--dtbs` from kernel build `20270102T115535Z`: **15/15 pass**:
- the four programs are executable;
- `systemd-analyze verify` passes all four units, with the overlay installed;
- `systemctl --root` preset enables exactly charge-limit, wifi-mac and the thermal timer (not `thermal.service` itself);
- `udevadm verify` accepts `70-phonenode-fb-panel.rules`;
- the SoC DTB has the node the rule matches.

The DTB check follows the kernel's naming. 4.19's `of_device_make_bus_id()` names a platform device `%llx.%pOFn`: the translated `reg` address, a dot, and the node name up to the `@`. Samsung writes the node as `decon_f@0x19050000`, so the device is `19050000.decon_f`, as the rule says. The check looks for node `decon_f` with `reg` at 0x19050000. A DTB with that address changed makes it fail (tested). Whether udev really creates `/dev/fb-panel` can only be seen on the phone.

Still to do on the phone (M4 order in the notes): confirm that charging stops at 80 % while powered, that the MAC shows up on `wlan0` after firmware load, and the thermal numbers under load.
