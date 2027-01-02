# Milestones

Each milestone ends with: committed code or docs, a progress entry in `docs/progress/` and an X post draft in `social/x/`.

## M0: Repository and plan
- [x] Name: PhoneNode OS
- [x] README, NOTICE, LICENSE (PolyForm Noncommercial 1.0.0), CONTRIBUTING
- [x] umbrelOS source pinned as submodule `upstream/umbrel`
- [x] Architecture, licensing, hardware docs
- [x] Coordination board and protocol for parallel sessions
- [x] Public GitHub repo `phonenode-os`
- [ ] Owner posts kickoff on X

## M1: Stock arm64 umbrelOS in QEMU (test server)
- [x] Record test server specs (CPU arch, KVM, RAM, disk) in `docs/build/01-umbrelos-arm64-qemu.md`. No IPs or secrets.
- [x] Build upstream umbrelOS for generic arm64 from the pinned commit
- [x] Boot it in QEMU (`vm.sh` or our own script) and reach the web UI through an SSH tunnel
- [x] Install one app to prove Docker works. Carried over to M2 and done there (Excalidraw on the `-phone` build)
- **Done when:** screenshot of umbrelOS running on emulated arm64, from our own build. ✅ 2027-01-01, [progress entry](progress/2027-01-01-m1-umbrelos-boots-in-qemu.md)

## M2: "-phone" variant
- [x] Add `umbrelos-base-phone` without the generic kernel/bootloader (as a patch or wrapper in `os/`)
- [x] Boot the result in QEMU `virt` with an external kernel + initramfs (`-kernel/-initrd`), the same way a phone bootloader would hand over
- [x] Document kernel config requirements (`device/common/kernel-requirements.md`)
- [x] Carried from M1: one app installs and runs in Docker
- **Done when:** our variant boots under QEMU with a kernel that isn't in the rootfs. ✅ 2027-01-02, 7/7 checks, [progress entry](progress/2027-01-02-m2-phone-build-passes-qemu-gate.md)

## M2b: On-screen umbrelOS, tested on a virtual phone
- [ ] Kiosk layer in the `-phone` image: umbrelOS UI full screen on the device display, touch, on-screen keyboard, auto-start, screen blank/wake
- [ ] Virtual phone on the server: QEMU arm64 with a portrait screen + touch, virtual microSD written from the release `.img.xz`, phone-style boot handover, web view for the owner
- [ ] Full user-journey QA on the virtual phone (onboarding on screen, apps, settings, reboot), issues fixed, Lead sign-off
- [ ] S20+ display + touch path researched (DRM/KMS or framebuffer, touch driver), so the kiosk works on the real screen
- **Done when:** a tester can use umbrelOS on the virtual phone's screen like a phone, from a fresh card image, with every checked feature working

## M3: First boot on the phone
- [ ] Confirm exact model and SoC (`docs/hardware.md`)
- [ ] Find mainline / postmarketOS support. Build a kernel with Docker requirements turned on.
- [ ] Build a Samsung `boot.img` (kernel + DTB + initramfs)
- [ ] Test boot from the **recovery** partition via Heimdall, keeping the current ROM as fallback
- [ ] USB networking + SSH into umbrelOS on the phone
- **Done when:** the umbrelOS UI loads in a laptop browser and is served by the phone

## M4: Usable node
- [ ] Wi-Fi (firmware), mDNS name
- [ ] USB-OTG SSD as the data drive
- [ ] Bitcoin Node app syncing
- [ ] Charge limiting / power management, 24h stability test

## M5: One-step flash and release
- [ ] `scripts/flash.sh` (Heimdall), release images + SHA256SUMS
- [ ] Install guide for the supported model(s)
- [ ] Launch the dedicated PhoneNode OS X account

## Later
- On-device touch UI (kiosk), Mobile-UX work in `packages/ui`-compatible overlays
- Lightning, Stratum V2 (SRI translator proxy / job declaration)
- More devices
