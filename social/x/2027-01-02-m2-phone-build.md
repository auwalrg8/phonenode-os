# Update: M2, the phone build passes every emulator check (2027-01-02)

## Single post (≤280 chars)

PhoneNode OS milestone 2 ✅

Our phone build of umbrelOS boots the way a phone bootloader would start it, in an emulator: setup, an app from the store, reboot, storage growth. 7/7 checks pass.

The emulator caught a bug that would have filled the phone. Fixed.

https://github.com/auwalrg8/phonenode-os

## Thread version

1/ PhoneNode OS milestone 2 ✅

A "phone" build of umbrelOS: no PC kernel or bootloader inside, started with an external kernel the way a phone hands over. We tested it in an emulator before touching a phone 📱⚡

2/ 7 checks, all pass:
• UI up in ~2 min
• onboarding
• an app from the store installs and runs in Docker
• account + app survive a reboot
• storage grows to fill the card
• boot image fits the S20+ recovery partition (11 of 23 MB)
• Docker data lands on the data partition

3/ The first run failed, and that's the good part. Growing the storage partition while it was mounted made Linux unmount it. Docker quietly wrote to the small system partition instead. On a phone, the Bitcoin chain would have filled it.

4/ Fix: grow before mounting. And it can't fail silently any more: the node won't start without its data partition.

5/ Next: the same build with the real Galaxy S20+ kernel, then the first boot on the phone.

Noncommercial. umbrelOS is source-available under its own licence. Not affiliated with Umbrel.
https://github.com/auwalrg8/phonenode-os

## Notes
- Numbers from `docs/progress/2027-01-02-m2-phone-build-passes-qemu-gate.md`.
- Attach: `social/x/graphics/05-m2-checks.png` (local only, not in git).
