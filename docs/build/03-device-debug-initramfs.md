# M3: Bring-up debug initramfs (T3.9)

> Written 2027-01-01 by Device-Kernel. For Lead, OS-Build and whoever reads the first boot logs. The owner flashes images; nothing here has run on the phone yet.

The S20+ gives us no serial console, and the display may stay dark with a 4.19 kernel under Debian. This initramfs makes sure every boot of our recovery image gives us **a network link over the USB cable first**: a root shell and the boot logs, before anything else can go wrong.

## What it does

`/init` ([device/debug-initramfs/init](../../device/debug-initramfs/init), busybox ash, PID 1):

1. Mounts `/proc`, `/sys`, `/dev` (devtmpfs), `/dev/pts` and `/run`.
2. **USB network before root**: a configfs gadget `phonenode` with one function, **NCM** (default) or RNDIS (build option), Linux Foundation IDs `1d6b:0104` like OS-Build's `usb-gadget`. Microsoft OS descriptors (`WINNCM`, or `RNDIS`/`5162001`) let Windows bind its in-box driver without an `.inf`. The interface is renamed to **`usb0`** and gets **10.42.0.1/24**. Then:
   - `udhcpd` gives the PC an address in 10.42.0.2–20 (no default route, so the PC keeps its internet),
   - `telnetd` gives a **root shell without password** on 10.42.0.1:23 (bring-up only; the link is a point-to-point USB cable),
   - `httpd` serves the log folder at **http://10.42.0.1/**.
3. **Logs** to `/run/phonenode-debug/`, refreshed every 5 s: `init.log`, `dmesg.txt`, `status.txt` (kernel, cmdline, every block device with size and **GPT PARTLABEL**, MMC devices, USB controllers, addresses, mounts, memory) and `root.txt`. Each log line also goes to the kernel log, so it lands in **pstore/ramoops** and can be read after a reset from Lineage Recovery (stock-path step 5.6), and to `tty0` in case the display works.
4. Then by **mode** (fixed at build time):
   - `shell`: stays.
   - `root` (default): waits up to `ROOT_WAIT` s (60) for the partition with **PARTLABEL `phonenode-root`** (found through `/sys/class/block/*/uevent` `PARTNAME=`, no blkid or udev needed), mounts it ext4 `rw`, checks for `/sbin/init`, copies its logs to `/var/log/phonenode-initramfs/` on that root, moves `/dev /proc /sys /run` into it (so `/run/phonenode-debug` stays readable) and runs `switch_root` to `/sbin/init`.
   - `chain`: unpacks `/chain/initrd.img` (a gzip initramfs packed in at build time, e.g. Debian's from OS-Build) into a tmpfs and runs `switch_root` to its `/init`, after unmounting everything so it starts as clean as from the bootloader.
5. **Hold**: before switching, it waits `HOLD` s (15). `touch /run/phonenode-debug/stay` over telnet in that window keeps the debug shell. **Any failure** (no partition, mount error, no `/sbin/init`, bad chained initramfs) also ends in the debug shell, never in a kernel panic. The USB gadget is torn down right before `switch_root`, so the real system's `usb-gadget` starts from a clean state.

## Build

On the test server (labelled container, `--network none`):

```bash
scripts/device-build-debug-initramfs.sh fetch
scripts/device-build-debug-initramfs.sh build [--mode shell|root|chain] [--root-wait S] [--hold S] [--usb ncm|rndis] [--chain debian-initrd.img]
scripts/device-repack-recovery.sh repack --kernel-artifacts <kernel build> --ramdisk <…>/initramfs.cpio.gz
```

Output: `artifacts/debug-initramfs-<UTC>-<mode>/initramfs.cpio.gz` + `contents.txt`, `phonenode-debug.conf`, `manifest.txt`, `SHA256SUMS`.

Design decisions:

- **Busybox from Debian's `busybox-static` 1:1.37.0-6+b10 (trixie, arm64)**, pinned by package SHA-256 `f907596a…ca19c`. It has every applet needed (`telnetd`, `udhcpd`, `httpd`, `ip`, `switch_root`, `cpio`, `zcat`, `insmod`). There's no `blkid`, which we don't need. Building busybox from source would add a cross toolchain for no gain.
- **Packed with the kernel tree's `usr/gen_init_cpio`**: device nodes (`/dev/console`, `/dev/null`) without root. **Reproducible**: every file is staged with the mtime of the repo's HEAD commit (4.19's `gen_init_cpio -t` covers only directories, nodes and links), and `gzip -n -9` is used. Two builds are byte-identical (tested).
- **gzip**, because Linux 4.19 can't unpack zstd. Size: **~1.0 MB** against the 22.3 MiB budget. So it is also the fallback if Debian's initramfs doesn't fit: `root` mode replaces it entirely for a rootfs that needs no initramfs logic (plain ext4 on the microSD card).
- Modes are fixed at build time, not on the kernel command line, because the bootloader ignores the boot.img cmdline and `CONFIG_CMDLINE` is compiled in (03-device.md).
- Same idea as postmarketOS's initramfs debug-shell/telnet hook (Lead's suggested reference; not copied, written from scratch for this kernel): USB network first, telnet, logs readable over the link.

## Findings in the Samsung kernel (for OS-Build)

Checked in `drivers/usb/gadget/` of the LineageOS tree we build, and in LineageOS's y2s USB setup:

- The gadget uses plain configfs + `UDC` (controller **`10e00000.dwc3`**). Samsung's USB HAL does the same, and instance names are free-form, so OS-Build's `ncm.usb0` works.
- **Samsung's NCM creates its network device only when the gadget binds, named `ncm%d` → `ncm0`, not `usb0`** (`gether_setup_name_default("ncm")` in `ncm_bind`), and its `ifname` attribute is read-only. OS-Build's NetworkManager profile matches `interface-name=usb0`, so **on the phone it won't match unless the interface is renamed** (our init does `ip link set ncm0 name usb0`). Mainline kernels name it `usb0`.
- **Never read `functions/ncm.*/ifname` before binding to the UDC** on this kernel: it is read through a NULL `net_device` until bind (`gether_get_ifname(opts->net)`). OS-Build's script reads it only after binding, which is fine.

## Tests (QEMU, 2027-01-01)

`scripts/device-test-debug-initramfs.sh` boots test builds under QEMU `virt` (TCG, no KVM, no binfmt) with a pinned Debian arm64 cloud kernel (`6.12.117+deb13-cloud-arm64`, package SHA-256 `e0261b7e…ba879`). The phone kernel can't run there. virtio drivers are modules in that kernel, so test builds add them (`--insmod`, marked test-only in the manifest) and use the virtio NIC in place of USB (`--net-fallback eth0`). configfs is a module there too, so every run also exercises the "no USB gadget" path. Disks are GPT images made by [device-test-gpt.py](../../scripts/device-test-gpt.py), attached with `snapshot=on`. QEMU runs in OS-Build's `phonenode/kvm-builder:1` image, read-only, under our labels.

| Case | Result |
|---|---|
| `repro`: two builds, same options | byte-identical |
| `shell`: log page, `status.txt`, telnet port on 10.42.0.1 | PASS |
| `root`: PARTLABEL `phonenode-root` on `/dev/vda1`, logs copied, `switch_root` | PASS: stub `/sbin/init` ran as **PID 1** and listed the copied logs |
| `noroot`: disk without that label, `--root-wait 5` | PASS: "not found" after 5 s, then the debug shell |
| `stay`: `touch /run/phonenode-debug/stay` sent over telnet during the hold | PASS: stayed, no `switch_root` |
| `chain`: stub gzip initramfs packed in | PASS: its `/init` ran as **PID 1** |

Not testable off the phone: the USB gadget itself (no UDC in QEMU), Samsung's `ncm0` naming, Windows host drivers, and the display.

Phone build: `--mode root` defaults, **1 019 912 bytes**, SHA-256 `a9e608f6…d8b7`. Repacked with the T3.6 kernel: `artifacts/recovery-20270101T152530Z/phonenode-recovery.img`, SHA-256 `96c2a5fe…1549`, 21 886 KiB free. Not handed to the owner yet.

## Suggested first phone test (Lead's call)

That image is useful **before M2**: flashed without a microSD card (stock-path step 5), it waits 60 s for `phonenode-root`, doesn't find it, and stays in the debug shell. On the PC, a new network adapter should appear with an address in 10.42.0.x. Open http://10.42.0.1/ for the logs; `telnet 10.42.0.1` needs Windows' Telnet Client feature or PuTTY. That proves our kernel boots on the phone, USB networking works, and shows how the microSD card and UFS partitions are named, all before any Debian userspace is involved. If Windows 10 shows no adapter with NCM, the next image uses `--usb rndis`.

## Risks

- **Root shell without password** on the USB link. Fine for bring-up on a cable; never ship it in a release image.
- Windows 10's NCM host support: `WINNCM` OS descriptors are what LineageOS uses. If the owner's Windows 10 still shows no adapter, RNDIS is one rebuild away.
- If `switch_root` itself fails after the checks passed, PID 1 exits and the kernel reboots after 10 s (`panic=10`). All checks that can fail come before that point.
