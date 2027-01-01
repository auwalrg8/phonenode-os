# Update: M1, umbrelOS built from source boots in QEMU (2027-01-01)

Framing: this is **stock umbrelOS built from source**, not PhoneNode branding. The screenshot is upstream's own onboarding screen with the Umbrel logo. Say so.

## Single post (≤280 chars)

PhoneNode OS milestone 1 ✅

We built stock umbrelOS 2.1.1 for arm64 from source and booted it in an emulator: web UI up in ~2 min.

Next: a phone build with a swappable kernel, then the Galaxy S20+.

https://github.com/auwalrg8/phonenode-os

## Thread version

1/ PhoneNode OS milestone 1 ✅

Stock umbrelOS 2.1.1, built from source for arm64, boots to its web UI in QEMU. Step one toward running it as the main OS of a Galaxy S20+ 📱⚡

2/ The build: ~7 hours cold inside a VM on our test server. The emulated boot: firmware → GRUB → Debian → umbreld serving the UI in about 2 minutes.

3/ Lesson: upstream's build assumes you're root. As a normal user it fails at the very last step, after 7 hours. Our script now checks that first.

4/ Next (M2): a "-phone" variant of the same OS, with no PC kernel or bootloader inside, booted the way a phone bootloader would hand over. Then the S20+.

5/ Noncommercial. umbrelOS is source-available under its own licence. Not affiliated with Umbrel.
https://github.com/auwalrg8/phonenode-os

## Notes
- Numbers from `docs/progress/2027-01-01-m1-umbrelos-boots-in-qemu.md`.
- Attach: `social/x/graphics/03-m1-boots.png` (local only, not in git). It contains the Umbrel logo in the screenshot, so the text must say it's stock umbrelOS. Optional second image: `social/x/graphics/04-roadmap.png`.
