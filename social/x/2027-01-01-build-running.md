# Update: build running + S20+ feasibility (2027-01-01)

## Single post (≤280 chars)

PhoneNode OS: first target is the Galaxy S20+ 📱⚡

• Exynos 990 on its own 4.19 kernel, rebuilt with all 94 options umbrelOS + Docker need
• Kernel in the recovery partition, umbrelOS on a microSD card
• Android stays untouched

https://github.com/auwalrg8/phonenode-os

## Thread version

1/ PhoneNode OS, day 1: getting umbrelOS to run as the main OS of an Android phone 📱⚡

First target: the Galaxy S20+.

2/ Mainline Linux isn't ready for the S20+: no storage, Wi-Fi or power drivers for Exynos 990 upstream yet.

But the phone's own 4.19 kernel only needed config switches, not driver work. Our rebuild now has all 94 options umbrelOS + Docker need.

3/ Plan for the first boot:
• our kernel in the recovery partition
• umbrelOS on a microSD card
• Android stays on the phone. A normal reboot goes back to it.

4/ Lesson of the day: our build server also runs ~50 Android containers. The standard arm64 build setup would have broken them, so the build runs in an isolated VM instead. Check shared machines first.

5/ Everything's in the repo: build plan, kernel requirements, backup guide (EFS/IMEI first!).

Noncommercial, umbrelOS under its own license, not affiliated with Umbrel.
https://github.com/auwalrg8/phonenode-os

## Notes
- Numbers are from `docs/build/03-device.md` and `docs/hardware.md`.
- Attach: `social/x/graphics/02-s20-plan.png` (local only, not in git).
