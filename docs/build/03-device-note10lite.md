# Second device: Galaxy Note 10 Lite (Exynos 9810): feasibility notes

> Task T3.5. Short notes only. Research date 2027-01-01. Exact model number still TBD. The international Exynos model is **SM-N770F**, codename **`r7`** ("star2" family, same SoC as the Galaxy S9/S9+/Note9).

## Verdict

**Much harder than the S20+, and not recommended before the S20+ works.** The blocker is the kernel version.

- The downstream kernel is **Linux 4.9** (4.9.191). umbrelOS needs cgroup v2 (systemd 257 refuses v1 by default, and umbreld reads cgroup v2 files). On 4.9, cgroup v2 has **no `cpu` controller and no BPF device control**, both added in 4.15 (systemd README; Docker documents 4.15 as the minimum for cgroup v2). So Docker on 4.9 would need cgroup v1. That means forcing systemd with `SYSTEMD_CGROUP_ENABLE_LEGACY_FORCE=1` and losing umbreld's cgroup v2 features (sandbox limits, memory accounting). That path is fragile and goes against where upstream is heading.
- **Mainline** for this phone is at an early stage: one developer, and the kernel hangs before the console comes up.

If the owner wants a second device soon, another Exynos 990 phone (S20, S20 Ultra, Note20) would reuse almost all of the S20+ work. The Note 10 Lite becomes realistic only if its mainline port reaches UFS + USB.

## Details

| Topic | State |
|---|---|
| Upstream mainline | `exynos9810.dtsi`, `exynos9810-pinctrl.dtsi` and `exynos9810-starlte.dts` (Galaxy S9) since **v6.14** (checked by tag). **No `r7` DT upstream.** |
| Community mainline | [9810-linux/note10lite-r7-mainline](https://github.com/9810-linux/note10lite-r7-mainline) with kernel branch [`exynos9810-r7`](https://github.com/9810-linux/linux-exynos9810/tree/exynos9810-r7) (based on v7.2-rc2). Status per its README: boots through **uniLoader**, simple-framebuffer up, then the **kernel hangs before the framebuffer console**. UART earlycon and a new CMU clock driver were just ported. UFS/USB nodes are staged but untested. |
| postmarketOS (pmaports, `nura/pmaports` main) | No `r7` package. The same SoC has `device-samsung-crownlte` (Note9) under `device/downstream`, a downstream-kernel port. |
| LineageOS | Official `android_kernel_samsung_exynos9810` (4.9.118) covers **starlte, star2lte and crownlte only**, not `r7`. |
| Downstream kernel for r7 | Samsung-based 4.9.191 trees with `exynos9810-r7_defconfig`: [9810-linux/android_kernel_samsung_n770f](https://github.com/9810-linux/android_kernel_samsung_n770f) (branch `droidian-r7`), [note10lite-droidian/linux-android-samsung-r7](https://github.com/note10lite-droidian/linux-android-samsung-r7). |
| Linux userspace today | A **Droidian** (Halium) port exists ([9810-linux/note10lite-droidian](https://github.com/9810-linux/note10lite-droidian)). It shows a Debian-based userspace running on the 4.9 Android kernel, though with Android's HAL stack, not a plain systemd + Docker setup. |
| Flashing | Download mode. The r7 mainline project flashes and restores with **Heimdall** (`heimdall flash --BOOT …`), which is better evidence for Heimdall than we have for the S20. |
| Boot image | Samsung DT-table handoff with a "SEANDROID" padded image (per the r7 project). Header version and cmdline handling not yet checked. |

## What 4.9 costs, compared with the S20+'s 4.19

On top of everything listed for 4.19 in `docs/build/03-device.md` §5:

| Missing on 4.9 | Added in | Effect |
|---|---|---|
| cgroup v2 `cpu` controller | 4.15 | umbreld's sandbox writes `+memory +cpu +pids` to `cgroup.subtree_control`. That fails, and its commands run without cgroup limits. systemd `CPUWeight=`/`CPUQuota=` don't apply. |
| cgroup-BPF device hook | 4.15 | Container runtimes on cgroup v2 can't enforce device access. Docker documents 4.15 as the minimum for cgroup v2. |
| PSI | 4.20 | Android 4.9 kernels sometimes have a backport for `lmkd`. Check the defconfig. |
| OpenZFS | min 4.18 | No ZFS (only used for multi-disk RAID) |
| `memory.oom.group` | 4.19 | umbreld's sandbox can't kill a runaway command as a whole |

## If we go ahead later

1. Owner confirms the exact model (`adb shell getprop ro.product.model`, expecting SM-N770F), bootloader state and ROM.
2. Run `scripts/device-check-kconfig.sh` on the phone's `/proc/config.gz` and on `exynos9810-r7_defconfig`, to see the gap.
3. Decide between the 4.9 + cgroup v1 experiment and waiting on or joining the mainline r7 effort.
