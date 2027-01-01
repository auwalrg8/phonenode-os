# Decision log

Newest first. Each entry: what was decided, why, and who decided (owner or Lead, under delegated authority).

| Date | Decision | Why | By |
|---|---|---|---|
| 2027-01-01 | The owner starts the S20+ checklist only after umbrelOS runs fully in the emulator: M2 done, i.e. the `-phone` build boots with an external kernel, onboarding works and an app installs and runs | Unlocking wipes the phone and trips Knox. Prove the software first so phone time is spent only on hardware problems | Owner |
| 2027-01-01 | M1 counts as done on the screenshot of our own build. Its "install one app" check moves to M2 and runs on the `-phone` build in QEMU | The -phone image is what ships to the phone, so the Docker proof matters there. Repeating it on the stock image costs hours of TCG time | Lead |
| 2027-01-01 | Device-specific files (systemd units, udev rules, configs) live in `device/<model>/overlay/` and are copied into the SD image at packaging. The umbrelOS `-phone` rootfs stays device-neutral | One rootfs for every phone; the device layer stays with Device-Kernel | Lead |
| 2027-01-01 | Proprietary Wi-Fi firmware (BCM4375) is **never committed or distributed**. An extraction script pulls it from the owner's own stock firmware, the same model as LineageOS's extract-files | Vendor licence forbids redistribution | Lead |
| 2027-01-01 | Never write to EFS. The Wi-Fi MAC is a locally administered address derived from machine-id | EFS is irreplaceable, and the kernel variant we build reads the MAC from sysfs | Lead |
| 2027-01-01 | 24/7 power: charge limit at 80%. Recommended hardware is a USB-C PD hub that powers the phone while it is USB host for the SSD | A plain OTG adapter drains the battery. A full battery on 24/7 charge ages fast | Lead |
| 2027-01-01 | First phone test is **Test boot 0**: our kernel + the busybox debug initramfs in recovery, with no microSD. Debian/umbrelOS come in the next test | Smallest possible first step. Proves kernel boot, USB networking and device naming, and gives a shell for diagnosing the real boot. No Debian involved | Lead |
| 2027-01-01 | The debug initramfs' passwordless root telnet is allowed **only** in bring-up builds, over the USB link (no default route). Never in release images | Needed for headless bring-up. Unacceptable in anything users flash | Lead |
| 2027-01-01 | S20+ path from stock: unlock (owner's call) → Lineage Recovery y2s for a root shell and EFS backup → test boot from recovery. Flash with samloader-rs (Odin second, Heimdall last). Keep stock vbmeta. Stay on the LineageOS kernel tree | Least invasive: Android boot/system/vbmeta untouched. Magisk needs a second wipe and patches vbmeta. This is the flow LineageOS itself documents for y2s | Lead (from Device-Kernel T3.8) |
| 2027-01-01 | Note 10 Lite parked. The S20+ is the only target until it boots | Its 4.9 kernel lacks what cgroup v2 needs for the cpu controller and device control, and its mainline port hangs at boot | Lead (from T3.5) |
| 2027-01-01 | Lead makes project decisions while the owner is away. Irreversible or public actions still wait for the owner: unlocking or flashing phones, deleting on the shared server, posting on X | Keep the work moving without risking data, devices or other people's workloads | Owner |
| 2027-01-01 | Phone image hostname `phonenode` (`phonenode.local`). umbrelOS UI, credentials flow and apps unchanged | Avoid colliding with a real Umbrel on the same LAN, and keep umbrelOS stock | Lead |
| 2027-01-01 | Keep Umbrel Machines in the first phone image | Stock userland until the phone boots; slim down later | Lead |
| 2027-01-01 | First phone builds are single-slot without Rugix bootstrapping. Root is found by `root=PARTLABEL=phonenode-root` | Rugix's first boot repartitions the boot disk, and it needs GRUB or Pi tryboot, which Samsung phones lack | Lead |
| 2027-01-01 | umbrelOS rootfs lives on a **microSD card**. Test boots go through the **recovery** partition; `boot` stays Android | Nothing on internal Android storage is touched, and a normal reboot returns to Android | Lead |
| 2027-01-01 | Start on the **downstream 4.19 kernel** (LineageOS universal9830 source plus our Kconfig fragment). Mainline is phase 2 | Mainline has no Exynos 990 UFS, PMIC, Wi-Fi or UART drivers and no y2s device tree. Downstream needs only Kconfig toggles | Lead (from Device-Kernel's T3.3 report) |
| 2027-01-01 | SELinux off for the first boot (`selinux=0`, SELINUX_BOOTPARAM), AppArmor later | Simplest path to a first boot | Owner |
| 2027-01-01 | Document both Lineage Recovery and TWRP; second device is the Galaxy Note 10 Lite | The owner will use more than one Samsung | Owner |
| 2027-01-01 | Build umbrelOS inside an **isolated x86 KVM VM** on the test server (containerised QEMU, capped at 8 vCPU / 32 GB). Host-wide binfmt is forbidden | The server runs ~52 redroid containers that depend on the host's arm64 binfmt handlers | Owner |
| 2027-01-01 | Lead pushes reviewed merges to `main` without asking each time | Keep the public repo current for X posts | Owner |
| 2026-12-31 | Reuse real umbrelOS (UI, umbreld, apps) under PolyForm Noncommercial. The whole repo uses the same licence. Project name **PhoneNode OS**, with a not-affiliated disclaimer | Goal is umbrelOS itself on a phone. The name avoids implying an official Umbrel product | Owner |
| 2026-12-31 | umbrelOS source pinned as submodule `upstream/umbrel` @ `661230d`, never edited. Changes live in `os/` | Reproducibility and a clean licence boundary | Lead |
