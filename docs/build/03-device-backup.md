# M3: Backup and test-boot procedures (SM-G985F)

> Task T3.4. For the **owner**, who runs every command here. Claude sessions never run these. Works with **Lineage Recovery** and with **TWRP**. Device: Galaxy S20+ SM-G985F (`y2s`). Background: `docs/build/03-device.md`.
>
> **The owner's phone runs stock firmware with a locked bootloader** (found 2027-01-01). Start with [`03-device-stock-path.md`](03-device-stock-path.md): it leads to §1.2 (Lineage Recovery) below for the backup. Sections that use a running LineageOS (§1.1, Parts 2–4 and the TWRP boot variant) apply only if LineageOS is installed later. On stock, test images are flashed from Download mode (stock-path step 5).

## Rules

1. **EFS first.** The `efs` and `sec_efs` partitions hold the IMEI and radio calibration. They are unique to this phone, and a lost EFS can't be downloaded anywhere. Back them up before anything else, keep **two copies off the phone**, and **never write to them**.
2. Never write `efs`, `sec_efs`, modem/radio partitions, `param`/`up_param`, S-Boot/bootloader partitions or the PIT. Our procedures only ever write **`recovery`** (and, in the TWRP variant, `boot`).
3. Every image gets a SHA-256 on the phone and again on the PC. If they differ, the copy is bad.
4. **Windows:** don't stream images through PowerShell redirection (`adb exec-out dd ... > file.img`). PowerShell 5.1 re-encodes the bytes and corrupts the image. This guide writes images on the phone, then uses `adb pull`, which is byte-exact.
5. Battery above 50%, a data-capable USB cable, platform-tools `adb` on the PC.

## Part 1: Backup

Choose **one** of the three ways to get a root shell. The backup commands (1.4) are the same for all three.

### 1.1 Root shell from LineageOS (no recovery needed; recommended)

1. Settings → About phone → tap *Build number* 7 times.
2. Settings → System → Developer options → enable **Android debugging** and **Rooted debugging**.
3. On the PC:
   ```bash
   adb root
   adb shell id          # must print uid=0(root)
   ```
4. Work folder on the phone: `B=/data/local/tmp/phonenode-backup`

### 1.2 Root shell from Lineage Recovery

1. Boot recovery: `adb reboot recovery`, or power off and hold **Volume Up + Power** with the USB cable connected. On stock firmware, Lineage Recovery is flashed and booted as in [`03-device-stock-path.md`](03-device-stock-path.md) step 3.
2. If `adb devices` doesn't list the phone as `recovery`, choose **Advanced → Enable ADB** in Lineage Recovery (menu name may differ by version).
3. `adb shell id` must print `uid=0(root)`.
4. Work folder: `B=/tmp/phonenode-backup`. `/tmp` is RAM, which is fine for these small partitions. `/data` is encrypted and not mounted in Lineage Recovery.

### 1.3 Root shell from TWRP

1. Boot TWRP as in 1.2. `adb shell` is root by default.
2. Work folder: `B=/tmp/phonenode-backup`, or the microSD card if TWRP mounted it (`/external_sd/phonenode-backup`).
3. Optional extra copy: TWRP → **Backup** → tick **EFS** (and Boot, Recovery) → store on the microSD card. Copy that folder to the PC too. It does not replace the `dd` images below.
4. Known issue on another Exynos 990 TWRP build: `adb push` looked successful but the file was missing, and streaming through `adb shell` truncated it (z3s project notes). Always verify by SHA-256 as below.

### 1.4 Back up the partitions (same for 1.1, 1.2 and 1.3)

Open a root shell (`adb shell`) and paste. Set `B` to the folder from your step above:

```sh
B=/data/local/tmp/phonenode-backup     # 1.1; use /tmp/phonenode-backup for 1.2 / 1.3
mkdir -p "$B" && cd /dev/block/by-name || exit 1
ls -l > "$B/by-name.txt"

# 1) EFS first, by name
for p in efs sec_efs; do
  [ -e "$p" ] && dd if="$p" of="$B/$p.img" bs=1048576 && echo "saved $p"
done

# 2) Everything the test boots may touch
for p in boot recovery dtbo vbmeta vbmeta_samsung misc; do
  [ -e "$p" ] && dd if="$p" of="$B/$p.img" bs=1048576 && echo "saved $p"
done

# 3) Every other partition up to 128 MiB (catches EFS/NV data under other names;
#    skips the big ones such as super, userdata, cache)
for p in *; do
  [ -e "$B/$p.img" ] && continue
  s=$(blockdev --getsize64 "$(readlink -f "$p")" 2>/dev/null) || continue
  [ "$s" -le 134217728 ] && dd if="$p" of="$B/$p.img" bs=1048576 2>/dev/null && echo "saved $p ($s bytes)"
done

cd "$B" && sha256sum *.img > SHA256SUMS && ls -l && df -h "$B"
exit
```

If `df` shows the folder is nearly full, stop and tell Device-Kernel. Don't delete anything on the phone to make room.

### 1.5 Copy to the PC and verify

```bash
adb pull /data/local/tmp/phonenode-backup/ phonenode-backup-y2s/     # or /tmp/phonenode-backup/ from recovery
```

Verify. **Git Bash** (or Linux/macOS):

```bash
cd phonenode-backup-y2s && sha256sum -c SHA256SUMS
```

**PowerShell** alternative:

```powershell
cd phonenode-backup-y2s
Get-Content SHA256SUMS | ForEach-Object {
  $h, $f = $_ -split '\s+', 2
  if ((Get-FileHash -Algorithm SHA256 $f).Hash.ToLower() -eq $h) { "OK   $f" } else { "BAD  $f" }
}
```

Every line must say OK. Then:

- Copy the folder to a **second** place (USB stick or cloud storage you control). This folder contains the IMEI, so **never put it in the git repo, a public place or a chat**.
- Delete the copy on the phone once both PC copies are verified: `adb shell rm -r /data/local/tmp/phonenode-backup` (recovery `/tmp` is cleared at reboot anyway).
- Tell Device-Kernel "backup done" and paste **only** `by-name.txt` (partition names; no IMEI in it). **Don't** send the images.

## Part 2: Test boot from the recovery partition (works with either recovery)

> On stock firmware use [`03-device-stock-path.md`](03-device-stock-path.md) step 5 instead: stock Android has no root shell for `dd`.

Our test image replaces the **recovery** partition. `boot` keeps LineageOS, so a normal boot always brings Android back. While testing, the phone has **no Lineage Recovery/TWRP**. Part 3 puts it back.

Device-Kernel provides `phonenode-recovery.img` and its SHA-256. Flash it from LineageOS (root shell as in 1.1):

```bash
adb push phonenode-recovery.img /data/local/tmp/
adb shell sha256sum /data/local/tmp/phonenode-recovery.img      # must match the published hash
# refuse if the image is larger than the partition (prints OK or TOO BIG):
adb shell 'i=$(stat -c %s /data/local/tmp/phonenode-recovery.img); p=$(blockdev --getsize64 /dev/block/by-name/recovery); echo "image $i, partition $p"; [ "$i" -le "$p" ] && echo OK || echo "TOO BIG - do not flash"'
# only if it printed OK:
adb shell 'dd if=/data/local/tmp/phonenode-recovery.img of=/dev/block/by-name/recovery bs=1048576 && sync'
# read back exactly the image's length and compare:
adb shell 'head -c $(stat -c %s /data/local/tmp/phonenode-recovery.img) /dev/block/by-name/recovery | sha256sum'
adb reboot recovery
```

The read-back hash must equal the image hash before you reboot. If it doesn't, **don't reboot**: flash your backup `recovery.img` the same way and tell Device-Kernel.

What to expect and what to record:

- Success means the phone shows our boot output or stays on the Samsung logo. After about a minute, a new network adapter appears on the PC (USB networking). Device-Kernel will say what address to `ssh` to.
- Note how long it sat on each screen, and take a photo of any text on screen.
- Getting back to LineageOS: hold **Volume Down + Power** for about 10 seconds until the screen goes off, then let go **without** holding Volume Up. The phone boots `boot`, which is LineageOS.
- After a failed attempt, boot LineageOS and collect the logs of the previous boot for Device-Kernel (root shell as in 1.1):
  ```bash
  adb shell 'cat /proc/last_kmsg' > last_kmsg.txt
  adb shell 'ls /sys/fs/pstore/ && cat /sys/fs/pstore/*' > pstore.txt
  ```
  These are text files, so normal redirection is fine here. If a file is missing, say so.

## Part 3: Put your recovery back

From LineageOS (root shell as in 1.1), with the `recovery.img` from your backup:

```bash
adb push phonenode-backup-y2s/recovery.img /data/local/tmp/recovery-orig.img
adb shell 'dd if=/data/local/tmp/recovery-orig.img of=/dev/block/by-name/recovery bs=1048576 && sync'
adb shell 'head -c $(stat -c %s /data/local/tmp/recovery-orig.img) /dev/block/by-name/recovery | sha256sum'
# must equal the recovery.img line in SHA256SUMS
adb shell rm /data/local/tmp/recovery-orig.img
```

The backup is the full partition, so its size equals the partition size and the hash covers all of it.

## Part 4: If LineageOS doesn't boot any more (Download mode)

Download mode lives in the Samsung bootloader and is not affected by anything in Parts 2–3.

1. Power off (Volume Down + Power ~10 s). Then hold **Volume Up + Volume Down** and plug in the USB cable. On the warning screen, press Volume Up to continue.
2. Flash `boot.img` and/or `recovery.img` from your backup with **one** of:
   - **Odin3 (Windows):** pack the image into a tar first (Git Bash: `tar -H ustar -cf restore.tar boot.img recovery.img`). In Odin, put it in **AP**, untick *Auto Reboot*, press Start.
   - **Heimdall:** `heimdall print-pit --no-reboot` first (read-only, shows whether Heimdall talks to this phone), then `heimdall flash --BOOT boot.img --RECOVERY recovery.img`. **Heimdall is not verified on the S20 family.** One S20 5G report describes `flash` hanging. On Windows, Heimdall needs its libusb driver (Zadig), which replaces the Samsung driver Odin uses.
3. Leave Download mode with Volume Down + Power ~7 s.

Never flash a stock Samsung firmware package or a stock `vbmeta` over LineageOS while testing. It re-locks verification and can trigger a data wipe.

## Variant for TWRP users: test from the boot partition

Only when a test needs LineageOS out of the way. **Not** for the first boots. TWRP stays in `recovery` and is the way back. Android can't start until `boot` is restored.

1. Backup (Part 1) done and verified.
2. In TWRP (root shell as in 1.3):
   ```bash
   adb push phonenode-boot.img /tmp/
   adb shell 'sha256sum /tmp/phonenode-boot.img'
   adb shell 'i=$(stat -c %s /tmp/phonenode-boot.img); p=$(blockdev --getsize64 /dev/block/by-name/boot); echo "image $i, partition $p"; [ "$i" -le "$p" ] && echo OK || echo "TOO BIG - do not flash"'
   adb shell 'dd if=/tmp/phonenode-boot.img of=/dev/block/by-name/boot bs=1048576 && sync'
   adb shell 'head -c $(stat -c %s /tmp/phonenode-boot.img) /dev/block/by-name/boot | sha256sum'
   adb reboot
   ```
3. Going back: force-restart into TWRP (Volume Down + Power ~10 s, then Volume Up + Power with USB connected). `adb push phonenode-backup-y2s/boot.img /tmp/boot-orig.img`, `dd` it to `boot` as above, verify, reboot. If `adb push` misbehaves (see 1.3), copy the file to the microSD card on the PC and `dd` it from there.

With Lineage Recovery, use Part 2 only. Lineage Recovery can't easily `dd` a file it can't receive, and it doesn't mount the encrypted `/data`.

## What Device-Kernel needs back after each step

| After | Send |
|---|---|
| Part 1 | "backup verified, 2 copies", plus `by-name.txt` |
| Each test boot | What the screen showed and for how long, whether a network adapter appeared, `last_kmsg.txt` and `pstore.txt` if it failed |
| Anything unexpected | Stop, don't retry, describe it |
