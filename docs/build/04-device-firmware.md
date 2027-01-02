# 04 · S20+ Wi-Fi firmware from the owner's stock package (T4.3)

Status: script and tests done. Not yet run on the owner's real AP package.
Device: Galaxy S20+ SM-G985F (y2s). Background: [04-device-m4-notes.md](04-device-m4-notes.md) (which files the driver asks for and why).

> **Licence notice.** The Wi-Fi files are proprietary Broadcom/Samsung firmware. They carry no redistribution licence. We never commit, upload, publish or share them, and never put them in a release image. The owner extracts them from their own stock firmware package for their own phone. The script refuses to write inside the git checkout, and `.gitignore` also blocks `/firmware-extract/`, `bcmdhd_*`, `nvram.txt_*` and `*.blob`.

## What it does

`scripts/device-extract-firmware.sh` takes the owner's `AP_G985F….tar.md5` and writes the Wi-Fi files to a folder outside the repo:

```
AP_….tar.md5  ── md5 trailer check ──►  super.img.lz4  ── lz4 -d ──►  super.img (Android sparse)
   ── scripts/device-lp.py extract vendor ──►  vendor.img (ext4 or EROFS)
   ── debugfs rdump /firmware  |  fsck.erofs --extract ──►  firmware/bcmdhd_sta.bin*, bcmdhd_clm.blob, nvram.txt*
```

| Output | Contents |
|---|---|
| `firmware/` | The files to put in `/lib/firmware` of the rootfs. This is the folder OS-Build's `os-phone-image.sh --firmware-dir` takes (T2.6). |
| `extra/indoorchannel.info` | Android's `/vendor/etc/wifi/indoorchannel.info`, if present. Optional; not needed to start Wi-Fi. |
| `SHA256SUMS` | Checksums of every file above. |
| `manifest.txt` | Input name, size and SHA-256, vendor size and filesystem, tool versions, repo commit. |
| `NOTICE.txt` | The licence notice. |

Only `bcmdhd_sta.bin*` (station firmware), `bcmdhd_clm.blob` (regulatory data) and all `nvram.txt*` variants are copied: the driver picks the nvram variant from the chip's OTP at runtime. The factory-test (`bcmdhd_mfg.bin*`) and monitor (`bcmdhd_mon.bin*`) firmware, subfolders and symlinks are left out.

### Decisions

1. **Our own LP reader instead of AOSP `lpunpack`.** Debian bookworm doesn't package `lpunpack`, and building it means pulling a large part of AOSP (libbase, liblp, libsparse, ext4_utils). `scripts/device-lp.py` is about 240 lines of Python 3 with no dependencies. It follows AOSP `system/core/fs_mgr/liblp/include/liblp/metadata_format.h` (checked at system/core `a3b721a32242006b59cb12bd62c9133632af3a2d`), metadata 10.0 to 10.2, and verifies all three SHA-256 checksums (geometry, header, tables). It reads Android sparse images in place, so the 9.4 GB raw super is never written out. Checked against LineageOS's real y2s `super_empty.img` (below).
2. **Both vendor filesystems.** The stock vendor is read with `debugfs` (ext4) or `fsck.erofs --extract` (EROFS, lz4/lz4hc), chosen from the superblock magic. One UI 5/6 for this phone is expected to be ext4, but the script doesn't depend on it.
3. **Pinned tools, no network.** Everything runs in `phonenode/device-kernel-builder:3` (Debian bookworm-slim at a pinned digest; `:2` added `lz4` 1.9.4-1, `e2fsprogs` 1.47.0-2+b2, `erofs-utils` 1.5-1 and `android-sdk-libsparse-utils` 1:29.0.6-28) with `--network none`. The input is mounted read-only.
4. **The md5 trailer is checked by default.** Samsung appends `<md5>  <name>` to the tar. A mismatch stops the run, because it means the download is damaged. A plain `.tar` needs `--no-md5`.
5. **The output must be outside the repo and empty.** This is checked before anything is created. Temporary files (the unpacked sparse `super.img`, a few GB, then `vendor.img`) go in a hidden folder next to the output and are deleted at the end.

## Commands for the owner

Needs a Linux machine with Docker and about 15 GB free: the test server, or Windows with WSL2 + Docker Desktop. The AP file comes from stock-path step 0 ([03-device-stock-path.md](03-device-stock-path.md): `samloader download … -d C:\phonenode\stock-fw`). Use the file whose name starts with `AP_G985F`. If it came as a `.zip`, unzip it first.

```bash
cd phonenode-os                              # the PhoneNode OS checkout
scripts/device-build-kernel.sh image         # once: builds phonenode/device-kernel-builder:3
scripts/device-extract-firmware.sh \
    --ap ~/stock-fw/AP_G985FXXSNHYB1_….tar.md5 \
    --out ~/phonenode-firmware-y2s
cat ~/phonenode-firmware-y2s/SHA256SUMS
```

On the test server, put the AP file under `~/phonenode/` and the output in a folder there too, for example `~/phonenode/firmware-y2s`, never inside `phonenode-os/`. Then give that folder to `os-phone-image.sh --firmware-dir ~/phonenode-firmware-y2s/firmware` (T2.6).

If something fails, the script stops with a message. `--keep-work` keeps `vendor.img` and the unpacked files for a look. To send a report, share the log and `manifest.txt`, **never the files**.

After the first Wi-Fi start on the phone, `dmesg | grep -i -e bcmdhd -e firmware` shows which `nvram.txt_*` the driver chose.

## Tests

`scripts/device-test-extract-firmware.sh` runs on the Docker host. It creates files only under `~/phonenode/device/test/extract-firmware/` and starts containers labelled `org.phonenode.owner=device`, `project=phonenode`, with `--network none`. No real firmware is involved.

1. **Real metadata.** LineageOS's y2s `super_empty.img` (build 20261226, 4,592 bytes, SHA-256 `cdf4c6d076d0c72cee1962969dde69fbe0e3c4e426828266c2a818a1387fbf73`, from `https://mirrorbits.lineageos.org/full/y2s/20261226/super_empty.img`) parses with all checksums valid: metadata 10.0, 2 slots, block size 4096, block device `super` of 9,437,184,000 bytes, partitions `system`, `system_ext`, `vendor` and `product` in group `samsung_dynamic_partitions`. This is the same layout the stock super has. A file with one byte flipped in the tables is rejected (`tables checksum mismatch`).
2. **Synthetic end to end.**
   - A fake vendor tree holds dummy files with the real names, plus decoys: `bcmdhd_mfg.bin_b1`, `other_chip.bin`, an `nvram.txt` symlink and one in a subfolder.
   - It is built as ext4 (`mkfs.ext4 -d`) and as EROFS (`mkfs.erofs -zlz4hc`).
   - It is put in a super image with full LP metadata: vendor split into two extents with `system` between them.
   - That image goes through the real `img2simg` and `lz4`, into a ustar tar with a `md5sum` trailer.
   - The extractor must return exactly the five Wi-Fi files and `indoorchannel.info`, byte for byte, for `--ap` (ext4 and EROFS), `--super super.img.lz4`, `--super` raw, and a plain tar with `--no-md5`.
3. **Refusals.** A damaged md5, a plain tar without `--no-md5`, `--out` inside the repo (nothing is created there), a non-empty `--out`, and a super image without `vendor` are all refused.

Result on the test server, 2027-01-01, image `phonenode/device-kernel-builder:2` (`sha256:ddfb116e5103…`): **23 passed, 0 failed**. After the move to `:2`, `device-test-debug-initramfs.sh` still passes 6/6 (repro included) and `device-repack-recovery.sh selftest` is still byte-identical.

Limits of the synthetic test: the LP writer in the test is ours too, so only the real `super_empty.img` checks the reader against Google's writer. The first real run on the owner's AP package is the final check. The expected output is `vendor … ext4` in `manifest.txt` and six to twelve `nvram.txt_*` files.
