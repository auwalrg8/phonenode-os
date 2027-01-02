# Notices

Required Notice: Copyright 2026 PhoneNode OS contributors (https://github.com/auwalrg8/phonenode-os)

## umbrelOS

This project includes and modifies umbrelOS (https://github.com/getumbrel/umbrel), which is developed by Umbrel, Inc. and licensed under the PolyForm Noncommercial License 1.0.0. A copy of the license is in [LICENSE](LICENSE). The upstream source is included unmodified as a git submodule in `upstream/umbrel/`. PhoneNode OS changes live outside that directory.

## Trademarks

"Umbrel" and "umbrelOS" are trademarks of Umbrel, Inc. PhoneNode OS is not affiliated with, endorsed by, or sponsored by Umbrel, Inc. These names are used only to describe the software this project runs.

## Other components

Kernel sources, device trees and firmware used for specific devices keep their own licenses (mostly GPL-2.0). They are listed per device in `device/<device>/README.md`.

Kernel patches in `device/*/kernel-patches/` modify Linux kernel source and are licensed under **GPL-2.0-only**, like the kernel they apply to, not under the PolyForm Noncommercial License. Proprietary firmware is never included in this repository or its images.
