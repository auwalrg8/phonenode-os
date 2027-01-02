# Owner checklist: from stock phone to Test boot 1 (Galaxy S20+ SM-G985F)

One page to tick off. The detailed steps are in [03-device-stock-path.md](03-device-stock-path.md) ("stock path" below); this page only says what to do in which order, what to have ready, and what to send back. Send everything to Device-Kernel through the Lead session.

**Two points of no return.** They are marked ⚠️ below. Everything else can be undone.

- ⚠️ **Step 2, unlocking, erases the phone.** Only what you backed up in step 1 comes back.
- ⚠️ **Step 3, the first non-Samsung image, trips Knox for good.** Samsung Pay/Wallet, Secure Folder, Samsung Pass and some Samsung Health features stop working permanently, even after going back to stock. It may affect the warranty.

Until you start step 2, nothing has changed on the phone. You can stop at any step and decide later.

## Have ready

- [ ] A **Windows 10/11 PC** with about **80 GB free** for your data backup and about **8 GB** for the stock firmware.
- [ ] A **USB-C data cable** (the one that came with the phone; some charge-only cables don't work). Plug it into the PC directly, not through a hub.
- [ ] **samloader-rs 3.0.0**: `samloader-v3.0.0-windows-x86_64.zip` from <https://github.com/topjohnwu/samloader-rs/releases/tag/3.0.0>. **Odin3** is only a fallback (stock path, step 5a.3).
- [ ] **adb** (Android platform-tools): <https://developer.android.com/tools/releases/platform-tools>
- [ ] **Samsung USB driver**, only if samloader doesn't find the phone: <https://developer.samsung.com/android-usb-driver>
- [ ] The passwords of the **Google account** and the **Samsung account** on the phone. After the wipe, the phone asks for the Google account.
- [ ] A **USB stick** or second disk that you keep offline, for the second copy of the EFS backup.
- [ ] Wi-Fi for the phone (needed after the unlock).
- [ ] For step 5b only: a **microSD card** of at least 16 GB (64 GB or more is better: PhoneNode grows its data partition to fill the card; everything on the card is erased), a **card reader** for the PC, and **balenaEtcher** (<https://etcher.balena.io/>) or **Rufus** (<https://rufus.ie/>) to write the card.

## Steps

| # | Step | Time | Changes the phone? | Way back |
|---|---|---|---|---|
| 0 | Prepare | ~1 h (mostly the download) | No | Nothing to undo |
| 1 | Back up your data | 1–3 h | No | Nothing to undo |
| 2 | ⚠️ Unlock | ~30 min (+ up to 7 days if KG waits) | **Erases everything** | Data: only your backup. Lock: stock path §7 |
| 3 | ⚠️ Boot Lineage Recovery | ~20 min | **Knox 0 → 1, permanently** | Normal restart; Android puts stock recovery back |
| 4 | Back up EFS and boot partitions | 30–45 min | No (read only) | Nothing to undo |
| 5a | Test boot 0 (our kernel) | ~20 min | Recovery partition only | Normal restart |
| 5b | Test boot 1 (PhoneNode OS from the microSD card) | ~1 h (download, card, first boot) | Recovery partition and the microSD card | Normal restart, card out |

### Step 0: Prepare (nothing changes on the phone)

Stock path, [Step 0](03-device-stock-path.md#step-0-prepare-no-changes-to-the-phone).

- [ ] Unzip samloader into `C:\phonenode\tools`. Install adb.
- [ ] Run `check-update`, then download the stock firmware to `C:\phonenode\stock-fw`. **Keep this folder**: it is your complete way back to stock, and it is also where the Wi-Fi firmware comes from later ([04-device-firmware.md](04-device-firmware.md)).
- [ ] Download Lineage Recovery for y2s and check its SHA-256.
- [ ] **Send:** the output of `check-update`. If it shows a version newer than `G985FXXSNHYB1`, **stop here and wait for an answer.**

### Step 1: Back up your data (nothing changes on the phone)

Stock path, [Step 1](03-device-stock-path.md#step-1-back-up-your-personal-data-the-unlock-wipes-it).

- [ ] Use Smart Switch for PC (full backup), and copy photos/DCIM.
- [ ] Back up your WhatsApp/Signal chats and export your **2FA authenticator** codes.
- [ ] Open the backup on the PC and check that it is really there.
- [ ] Charge the phone above 60 %.

### Step 2: ⚠️ Unlock the bootloader — ERASES THE PHONE

Stock path, [Step 2](03-device-stock-path.md#step-2-unlock-the-bootloader-wipes-the-phone--owners-decision). This is your decision. Nobody will ask you to hurry.

- [ ] In Download mode, **write down the status lines before unlocking** (OEM LOCK, KG STATE).
- [ ] Unlock (long-press Volume Up). The phone erases itself.
- [ ] Set up the phone with Wi-Fi on. Check that **OEM unlocking is on and greyed out**. If the switch is missing, **do not flash anything** and report it. It usually clears after about 7 days online.
- [ ] **Send:** the OEM LOCK and KG STATE lines, and whether the greyed-out switch appeared.
- **Way back:** your data comes back only from the step 1 backup. The bootloader can be re-locked later on full stock firmware (stock path §7; that erases the phone again).

### Step 3: ⚠️ Boot Lineage Recovery — KNOX TRIPS, PERMANENTLY

Stock path, [Step 3](03-device-stock-path.md#step-3-boot-lineage-recovery-root-shell-kernel-test).

- [ ] Run `samloader detect` and `print-pit` first. Both are read-only.
- [ ] Flash Lineage Recovery to RECOVERY with `--no-reboot`.
- [ ] Boot **straight** into recovery: Volume Down + Power until the screen goes black, then at once Volume Up + Power.
- [ ] **Send:** the `print-pit` output, and whether Lineage Recovery's menu appeared (or what the screen showed).
- **Way back:** hold Volume Down + Power for ~10 s and let go. Android starts normally and replaces Lineage Recovery with stock recovery. The Knox bit stays tripped.
- If the screen mentions `vbmeta`, `AVB` or "verification failed": **stop and report.** The fix (stock path §6) comes only after step 4.

### Step 4: Back up EFS and the boot partitions (read only)

Stock path, [Step 4](03-device-stock-path.md#step-4-back-up-efs-and-the-boot-chain-partitions). The commands are in [03-device-backup.md](03-device-backup.md), §1.2, then §1.4 and §1.5.

- [ ] Run the backup from Lineage Recovery's adb shell and copy it to the PC. Check it against `SHA256SUMS`.
- [ ] Put a **second copy on the offline USB stick.** EFS holds the phone's IMEI. If it is ever lost, nothing can recreate it.
- [ ] **Send:** `SHA256SUMS`, the partition list with sizes, `uname -a` and `cat /proc/cmdline`. **Never send the `efs` or `sec_efs` images to anyone, including us.**
- [ ] Then choose Reboot system now. Android starts as usual.

### Step 5a: Test boot 0 — our kernel, no microSD card

Stock path, [Step 5a](03-device-stock-path.md#step-5a-test-boot-0--our-kernel-no-microsd-card-t310). This step only writes the recovery partition. Your Android, data and EFS are not touched.

- [ ] Copy `phonenode-recovery.img` from the server (`~/phonenode/device/artifacts/recovery-20270102T095703Z/`) to the PC. Check its SHA-256 with `Get-FileHash`: it must be `95912d41f46e6ede08482b1efb9a2733041bbac7029b5458b233d4d36759b94b`. (The earlier image `76d7f0d0…` has a kernel that would crash at display start: don't use it. See [03-device-display.md](03-device-display.md).)
- [ ] Make sure there is **no microSD card** in the phone. Flash the image to RECOVERY with `--no-reboot`, then boot straight into recovery (same key sequence as step 3). The screen may stay black; that is expected.
- [ ] After ~30 s, look for a **"Remote NDIS Compatible Device"** on the PC. Open <http://10.42.0.1/> and save `init.log`, `status.txt` and `dmesg.txt` (the commands are in the stock path).
- [ ] **Send:** those three files, a photo of the phone screen, and the adapter name from Device Manager. If an unknown device appears instead, send its Hardware Ids. If nothing appears after 2 minutes, report that too; it still tells us something.
- **Way back:** hold Volume Down + Power for ~10 s and let go **without** Volume Up. Android starts and puts stock recovery back.

**Done with 5a:** Test boot 0 result sent. **Wait for Device-Kernel's go before 5b**: the Test boot 0 logs decide whether 5b is ready.

### Step 5b: Test boot 1 — PhoneNode OS from the microSD card

> **Not ready: the card image is still coming.** The new recovery image is built (`~/phonenode/device/artifacts/recovery-20270102T115018Z/`, SHA-256 `2e6ca10c96760a380c0f45c630a163e6a37d3da6f35acc9cc796801c6620e948`, kernel without fbcon). OS-Build rebuilds the microSD image after its kiosk QA round; Device-Kernel then puts both files in a new hand-over folder and replaces the paths and hashes below. The files listed below now have a kernel that would crash at display start ([03-device-display.md](03-device-display.md)). Don't download or flash them.

The first real PhoneNode OS boot: our kernel in the recovery partition, the system on the microSD card. It writes only the recovery partition and the card. Your Android, its data and EFS are not touched, and the phone's internal storage is never written.

**Get the two files** onto the PC (PowerShell, in a folder such as `C:\phonenode\testboot1`) and check them:

```powershell
scp phonenode-server:phonenode/device/artifacts/testboot1-20270102/phonenode-recovery.img .
scp phonenode-server:phonenode/device/artifacts/testboot1-20270102/phonenode-sd.img.xz .
Get-FileHash -Algorithm SHA256 .\phonenode-recovery.img, .\phonenode-sd.img.xz
```

| File | Size | SHA-256 |
|---|---|---|
| `phonenode-recovery.img` | 69 009 408 bytes | `acbf49e82db5e7bed5ec2957dc3f7398b23f9c6319750de726998ce068aca032` |
| `phonenode-sd.img.xz` | 1 102 515 632 bytes (unpacks to 11 GiB) | `64b2dac7abfb9af0378866b21ae001f29e10e913f73f566b81fa81dbbf358694` |

If a hash differs, stop and report it.

- [ ] **Write the card.** Put the microSD card in the PC's card reader. In balenaEtcher: *Flash from file* → `phonenode-sd.img.xz` (no need to unpack it) → *Select target* → **the microSD card, check the size** → *Flash*. Etcher checks what it wrote. With Rufus: *Device* = the card, *SELECT* the `.xz` file, *START*, confirm. **Pick the card, not a USB stick or disk: everything on the chosen drive is erased.** Afterwards Windows may offer to format the card: click **Cancel**. Eject it.
- [ ] **Card in the phone.** Power off. Open the SIM tray with the eject tool and put the card in the tray's microSD slot.
- [ ] **Flash and boot** as in 5a: Download mode, then `.\samloader.exe flash --partition RECOVERY .\phonenode-recovery.img --no-reboot`, then straight into recovery (Volume Down + Power until the screen goes black, then at once Volume Up + Power, USB cable still in the PC).
- [ ] **What to expect.** The screen keeps the Samsung logo or goes black; both are fine (there is no text console on this kernel). The first boot takes a few minutes: PhoneNode grows its data partition to fill the card, then starts Docker and umbrelOS.
  - After 1–3 minutes, Device Manager shows **"Remote NDIS Compatible Device"** under *Network adapters*, and `ipconfig` gives it an address **10.42.0.x**.
  - Then open **<http://10.42.0.1/>** in a browser. The umbrelOS setup page can take up to ~10 minutes to appear the first time. Reload now and then.
  - If it appears, you may create an account (a throwaway name and password; this is a test and the card gets rewritten later). Don't install apps yet.
- [ ] **Send:**
  - a photo of the phone screen;
  - the adapter name shown in Device Manager (or its Hardware Ids if it's an unknown device);
  - whether <http://10.42.0.1/> opened, with a screenshot, and about how long it took.
- **If it fails:** the phone then **restarts by itself after about 10 seconds**. Its normal restart goes to Android, which overwrites the log we need.
  - Keep the USB cable in. As soon as the screen goes black, **hold Volume Up + Volume Down** until the Download mode screen appears.
  - Flash Lineage Recovery and boot into it (step 3), then save the log of the failed boot as in stock path [step 5.6](03-device-stock-path.md#step-5-first-phonenode-test-boot-later-when-t37-delivers-the-image).
  - **Send** the two files, a photo of the last screen you saw, and how long it ran.
  - "Nothing on the PC after 5 minutes, but the phone doesn't restart" is also a result: send a photo and then go back.
- **Way back:** hold Volume Down + Power for ~10 s and let go **without** Volume Up. Android starts and puts stock recovery back. Take the card out. Android may show an "unsupported SD card" message about it: ignore it, don't format the card.

**Done:** Test boot 1 result sent.

## If something goes badly wrong

- **Phone won't start Android:** hold Volume Down + Power for ~10 s. If it still won't start, enter Download mode (power off, hold Volume Up + Volume Down, plug in USB) and flash the full stock firmware from step 0 (stock path [§7](03-device-stock-path.md#7-full-way-back-to-stock-wipes-data); erases data). Download mode lives in the bootloader, and none of these steps touches the bootloader.
- **Unsure at any point:** stop and ask. Nothing on this page needs to happen quickly.
