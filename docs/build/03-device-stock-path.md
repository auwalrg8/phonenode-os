# M3: From stock firmware to the first test boot (SM-G985F)

> Task T3.8. Written 2027-01-01 by Device-Kernel. **For the owner**, who decides when (and whether) to unlock and who runs every command here. Claude sessions never unlock, flash or wipe anything.
>
> Starting point (checked by the owner on 2027-01-01, see `docs/hardware.md`): Galaxy S20+ SM-G985F/DS, **stock One UI (Android 13), `G985FXXSNHYB1`, CSC XSP**. **Bootloader locked** (`ro.boot.flash.locked=1`, vbmeta locked). OEM unlocking is allowed (`sys.oem_unlock_allowed=1`). Knox warranty bit 0. Bootloader revision N. No root, no microSD card, about 68 GB of personal data on the phone.
>
> **Nothing in this document has been done yet.** The bootloader stays locked until the owner decides otherwise.

## What this costs, in one place

Read this before step 1. These consequences are not reversible:

| Step | Consequence | Reversible? |
|---|---|---|
| Unlocking the bootloader (step 2) | **Wipes all data on the phone** (factory reset). | The data, no: only what you backed up in step 1 comes back. The lock, yes: it can be re-locked later with stock firmware. |
| Flashing any non-Samsung image, including Lineage Recovery, TWRP or our test image (step 4) | **Trips the Knox warranty bit (0 → 1) permanently.** Samsung Pay/Wallet, Secure Folder, Samsung Pass and some Samsung Health features stop working for good, even after going back to stock. It may affect the warranty. | **No.** It is an eFuse. |
| Running an unlocked phone | Some banking apps and Google Play Integrity checks fail while unlocked. | Yes, by re-locking with stock firmware. |

Unlocking by itself is widely reported **not** to trip Knox. The first non-Samsung image does. After this path, **the phone should be treated as a test device**, not a daily phone.

## Decisions (and why)

1. **Root for the EFS backup: boot Lineage Recovery, not Magisk.**
   Lineage Recovery's `adb shell` is root, so it can `dd` the EFS partitions (backup guide §1.2). It changes nothing in Android: stock `boot`, `system` and `vbmeta` stay untouched. Magisk was rejected for this step. On Samsung it needs a *second* data wipe on first install, it patches `boot` and `vbmeta` inside the AP package, and its own docs warn never to restore stock `boot`/`recovery`/`vbmeta` afterwards without a full firmware flash ([Magisk install docs](https://github.com/topjohnwu/Magisk/blob/master/docs/install.md)). TWRP for `y2s` exists ([dl.twrp.me/y2s](https://dl.twrp.me/y2s/)) and works the same way (backup guide §1.3). It is the alternative if Lineage Recovery misbehaves.
2. **The Lineage Recovery boot is also our first kernel test.**
   Lineage Recovery for `y2s` is built from the same kernel tree we build (`android_kernel_samsung_universal9830`, 4.19.325). LineageOS itself requires the **latest stock Android 13 firmware** before install (`before_install: needs_specific_android_fw, version 13` in the [LineageOS wiki device data](https://github.com/LineageOS/lineage_wiki/blob/main/_data/devices/y2s.yml)). LineageOS ships no bootloader, so every LineageOS y2s user runs that kernel on the stock Android 13 bootloader. The owner's `G985FXXSNHYB1` *is* a stock Android 13 build, bootloader revision N. If Lineage Recovery boots on this phone, the kernel tree + this bootloader combination is proven before any PhoneNode image is flashed.
3. **Kernel base: stay on the LineageOS tree, not Samsung's `G985FXXSNHYB1` source.**
   Samsung's open-source drop for this firmware is 4.19.87 (the stock kernel's version). LineageOS's tree is the same Samsung code merged up to 4.19.325, with fixes. It builds with a documented public toolchain and already passes our gates (T3.6: 94/94 required options). Samsung's drop adds DEFEX/RKP/Knox code we don't want, and opensource.samsung.com refuses scripted downloads. Samsung's source is a **fallback only**, used if decision 2's test shows the LineageOS kernel doesn't boot on this bootloader. That is not expected.
4. **vbmeta: leave it stock for now.**
   LineageOS's own y2s install flashes **only** `recovery` after unlocking. It does not touch `vbmeta` before booting Lineage Recovery ([samloader install template](https://github.com/LineageOS/lineage_wiki/blob/main/_includes/templates/recovery_install_samloader_rs.md)). An unlocked bootloader boots an unverified `recovery` with a warning screen. Keeping stock `vbmeta` means stock Android keeps booting unchanged as the fallback. Disabling verification (§6) is a documented fallback, used only if the bootloader refuses our image.
5. **Flashing tool: samloader-rs first, Odin second, Heimdall last.**
   [samloader-rs](https://github.com/topjohnwu/samloader-rs) (Apache-2.0, release 3.0.0 of 2026-12-16) is what LineageOS now documents for y2s. It is a Rust port of the maintained Heimdall fork, runs on Windows, Linux and macOS, downloads official firmware from Samsung's servers, and checks by default that an image fits its partition. Odin3 (Windows, closed, unofficial downloads) is the fallback. Heimdall is unverified on this model (03-device.md §4).
6. **No `dd` from Android on this path.**
   Stock Android has no root, so test images are flashed from Download mode instead of with `dd` as 03-device-backup.md Part 2 describes for a rooted LineageOS.
7. **The stock ROM will replace a custom recovery on its next normal boot.** This is expected and fine. Stock Android restores its own recovery if the partition doesn't match (the LineageOS guide warns about it). So: always boot straight from Download mode into recovery after flashing. After any normal boot into stock Android, flash the recovery again before using it. For us it is a free safety net: a normal boot undoes our test image.

## Step 0: Prepare (no changes to the phone)

On the PC (Windows, commands for PowerShell; use `./samloader` on Linux/macOS):

1. Download samloader-rs `samloader-v3.0.0-windows-x86_64.zip` from <https://github.com/topjohnwu/samloader-rs/releases/tag/3.0.0> and unzip it into a folder such as `C:\phonenode\tools`. Install [adb (Android platform-tools)](https://developer.android.com/tools/releases/platform-tools) if it isn't installed yet.
2. Check which stock firmware Samsung offers, and **download the stock firmware now** so it can be flashed back later:
   ```powershell
   .\samloader.exe check-update -m SM-G985F -r XSP
   .\samloader.exe download -m SM-G985F -r XSP -d C:\phonenode\stock-fw
   ```
   If `check-update` shows a version newer than `G985FXXSNHYB1`, tell Device-Kernel before going on. If it shows HYB1 (expected: the S20 series is past its update period), this download is the exact firmware on the phone. Keep the folder: its `BL`, `AP`, `CP` and `CSC` files are the full way back to stock (§7).
3. Download Lineage Recovery for `y2s` from <https://download.lineageos.org/devices/y2s> (file `recovery.img` of the latest build). Check its SHA-256 against the one on that page:
   ```powershell
   Get-FileHash -Algorithm SHA256 .\recovery.img
   ```
   Build checked on 2027-01-01: LineageOS 24.0 nightly 20261226, `recovery.img` 69 009 408 bytes, SHA-256 `a27181e7266f32cab223e97cd41a25d8399bc8dc9706d747429831bf9ecd036a`. Nightlies are removed after a while, so a newer one is fine: just compare with the hash its page shows. Store it as `C:\phonenode\lineage-recovery-y2s.img`.
4. Buy or find a **microSD card** (≥ 32 GB, ≥ 64 GB is more comfortable). Not needed for steps 1–4. It holds the umbrelOS rootfs for the first PhoneNode boot.

## Step 1: Back up your personal data (the unlock wipes it)

1. Back up everything you want to keep, e.g. Samsung Smart Switch for PC (full backup to the PC), Google Photos / a copy of the DCIM folder, WhatsApp/Signal chat backups, 2FA authenticator export. About 68 GB is on the phone.
2. Make sure you know the passwords of the **Google account** and the **Samsung account** on the phone. After the wipe, Factory Reset Protection asks for the Google account. Alternatively remove both accounts before unlocking (Settings → Accounts and backup → Manage accounts).
3. Charge the phone above 60 %.

## Step 2: Unlock the bootloader (wipes the phone) — owner's decision

From the LineageOS Exynos 9xxx pre-install steps ([template](https://github.com/LineageOS/lineage_wiki/blob/main/_includes/templates/device_specific/before_recovery_install_samsung_exynos9xxx.md)) and the [Magisk Samsung notes](https://github.com/topjohnwu/Magisk/blob/master/docs/install.md):

1. Connect the phone to Wi-Fi.
2. Settings → About phone → Software information → tap **Build number** 7 times. Settings → Developer options → **OEM unlocking** on (it is already allowed).
3. Power off. Hold **Volume Up + Volume Down** and plug in the USB cable (connected to the PC). The Download mode warning screen appears.
4. **Before unlocking, read the status lines at the top left of that screen** and write them down:
   - `OEM LOCK`: expected `ON (U)` (locked, unlocking allowed). If no OEM LOCK line appears, stop and tell Device-Kernel.
   - `KG STATE` (or `RMM STATE`): `Checking`, `Completed` or `Broken` are fine. `Active`, `Locked` or `Prenormal` mean KnoxGuard blocks custom images. Stop and report it.
5. **Long-press Volume Up** (the "Device unlock mode" option on screen) and confirm with Volume Up. The phone wipes itself and reboots.
6. Go through setup, skipping everything you can, but **connect to Wi-Fi**. Then enable Developer options again and check that **OEM unlocking is still on and greyed out**. That means KnoxGuard accepted the unlock. If the switch is missing, do not flash anything: report it (the usual cause is KG "Prenormal", which clears after about 168 h online).
7. The boot screen now shows a "bootloader unlocked" warning on every boot. That is normal.

Report back: the OEM LOCK and KG STATE lines from step 4, and whether step 6 showed the greyed-out switch.

## Step 3: Boot Lineage Recovery (root shell, kernel test)

1. Power off. Enter Download mode (Volume Up + Volume Down, plug in USB). Press Volume Up to continue.
2. First a read-only check that samloader talks to the phone:
   ```powershell
   .\samloader.exe detect
   .\samloader.exe print-pit
   ```
   If the phone reboots after `print-pit`, that's normal: enter Download mode again. If `detect` finds nothing, install the [Samsung USB driver](https://developer.samsung.com/android-usb-driver) and try again, also with `--usb-backend vcom`. Save the `print-pit` output (it lists the partitions) for Device-Kernel.
3. Flash Lineage Recovery to `recovery` **without rebooting**:
   ```powershell
   .\samloader.exe flash --partition RECOVERY C:\phonenode\lineage-recovery-y2s.img --no-reboot
   ```
   The phone keeps showing "Downloading… Do not turn off target" after it finishes. That's expected.
4. Boot **directly** into recovery (otherwise stock Android restores its own recovery, decision 7): hold **Volume Down + Power** for about 8–10 s until the screen goes black, then immediately hold **Volume Up + Power** with the USB cable still connected, until Lineage Recovery appears.
5. **Kernel test result:** if Lineage Recovery's menu appears, the LineageOS 4.19 kernel boots on this bootloader (decision 2). Report it. If it bootloops or shows a black screen, force-restart (Volume Down + Power ~10 s, release) to get back to stock Android, and report what you saw.

## Step 4: Back up EFS and the boot-chain partitions

Follow **[03-device-backup.md](03-device-backup.md) Part 1, §1.2 (Lineage Recovery)**, then §1.4 and §1.5. The backup commands are unchanged. Notes for this path:

- Your backup's `recovery.img` is **Lineage Recovery**, not stock recovery (you just flashed it). The stock recovery is inside the stock `AP` file from step 0.
- `boot.img`, `dtbo.img`, `vbmeta.img` and `vbmeta_samsung.img` in the backup are the untouched stock ones.
- Send Device-Kernel: `SHA256SUMS`, the list of partitions and sizes from §1.4, `uname -a` from the recovery shell, and `cat /proc/cmdline`. **Never send the `efs`/`sec_efs` images themselves anywhere.** Keep them in at least two places you control (e.g. PC and an offline USB stick).

Then reboot normally (Lineage Recovery → Reboot system now). Stock Android starts and will probably put stock recovery back (decision 7).

## Step 5: First PhoneNode test boot (later, when T3.7 delivers the image)

Device-Kernel provides `phonenode-recovery.img` + its SHA-256 (T3.7), and OS-Build provides the microSD rootfs image (M2). Instructions for writing the card come with them.

1. Check the hash: `Get-FileHash -Algorithm SHA256 .\phonenode-recovery.img`.
2. Insert the prepared microSD card. Enter Download mode.
3. Flash to `recovery` only. samloader refuses a file larger than the partition by default. Never add its option that turns this check off:
   ```powershell
   .\samloader.exe flash --partition RECOVERY .\phonenode-recovery.img --no-reboot
   ```
4. Boot into recovery as in step 3.4 (Volume Down + Power until black, then Volume Up + Power, USB connected).
5. To go back to Android at any time: force-restart (Volume Down + Power ~10 s) and let go **without** holding Volume Up. Stock Android boots and restores stock recovery.
6. After a failed attempt, Device-Kernel will want the kernel log of that boot. Flash Lineage Recovery again (step 3.3–3.4) straight after the failed boot, without booting Android in between, then in its `adb shell`:
   ```sh
   mkdir -p /sys/fs/pstore 2>/dev/null; mount -t pstore pstore /sys/fs/pstore 2>/dev/null
   ls -l /sys/fs/pstore /proc/last_kmsg 2>/dev/null
   cat /sys/fs/pstore/console-ramoops* 2>/dev/null > /tmp/pstore-console.txt
   cat /proc/last_kmsg 2>/dev/null > /tmp/last_kmsg.txt
   ```
   and `adb pull` both files. Passing through Download mode may clear RAM-backed logs: send whatever is there.

## 6. Fallback if the bootloader refuses an unverified recovery

Only if step 3 or 5 fails with a verification error on screen (e.g. mentioning `vbmeta`, `AVB` or "verification failed"), and only after the step 4 backup exists. This disables AVB checks for every partition, using **your own backed-up stock `vbmeta.img`**:

```powershell
.\samloader.exe flash --partition VBMETA .\phonenode-backup-y2s\vbmeta.img --disable-verity --disable-verification --no-reboot
```

Consequences: stock Android still boots (unlocked, unverified). Per the Magisk docs, do **not** later flash the original `vbmeta` back on its own. The clean way back is a full stock firmware flash (§7), which wipes data again. Tell Device-Kernel before running this.

## 7. Full way back to stock (wipes data)

If anything is beyond repair, or to sell/return the phone: in Download mode, with the files from step 0:

```powershell
cd C:\phonenode\stock-fw\<folder created by samloader>
.\samloader.exe flash -b <BL_...tar.md5> -a <AP_...tar.md5> -c <CP_...tar.md5> -s <CSC_...tar.md5>
```

Use `CSC_…` (wipes data), not `HOME_CSC_…`, when going back from a modified state. This restores boot, recovery, vbmeta and Android. It does **not** reset the Knox bit, and it never touches EFS. If EFS ever got damaged, the step 4 images are the only copy: tell Device-Kernel before writing them back.

Re-locking the bootloader (optional, only on 100 % stock firmware): Download mode → long-press Volume Up → "lock". It wipes data again.

## What Device-Kernel needs back

| After | Send |
|---|---|
| Step 0 | Output of `check-update` |
| Step 2 | OEM LOCK and KG STATE lines; did the greyed-out OEM unlocking switch appear? |
| Step 3 | `print-pit` output; did Lineage Recovery boot? |
| Step 4 | `SHA256SUMS`, partition list/sizes, `uname -a`, `/proc/cmdline` from recovery (never the EFS images) |
| Step 5 | Photo of the screen, and the pstore/last_kmsg files if it failed |

## Sources

- LineageOS y2s device data (install method, firmware requirement, key combos, kernel repo): <https://github.com/LineageOS/lineage_wiki/blob/main/_data/devices/y2s.yml>
- LineageOS install templates: <https://github.com/LineageOS/lineage_wiki/tree/main/_includes/templates> (`recovery_install_samloader_rs.md`, `device_specific/before_recovery_install_samsung_exynos9xxx.md`)
- LineageOS y2s builds API (recovery.img hash): <https://download.lineageos.org/api/v2/devices/y2s/builds>
- samloader-rs README and CLI (`samloader/src/cli.rs` at tag 3.0.0): <https://github.com/topjohnwu/samloader-rs>
- Magisk Samsung install notes (OEM LOCK/KG states, Knox, vbmeta warning): <https://github.com/topjohnwu/Magisk/blob/master/docs/install.md>
- TWRP for y2s: <https://dl.twrp.me/y2s/>
- LineageOS kernel branches (`lineage-23.2` and `lineage-24.0` are both 4.19.325): <https://github.com/LineageOS/android_kernel_samsung_universal9830>
