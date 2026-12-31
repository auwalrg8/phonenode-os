# M2: The "-phone" build variant

> Status: not started. Owner: OS-Build session.

## Goal
A `umbrelos-base-phone` stage that builds the same umbrelOS userland **without** the generic Debian kernel and bootloader, so a phone kernel, DTB and initramfs from `device/` can boot it.

## Design notes
- Don't edit `upstream/umbrel`. Use `os/patches/` or a wrapper Dockerfile in `os/`.
- Test under QEMU `virt` with `-kernel`/`-initrd` pointing at an external kernel, as close as possible to how a phone bootloader hands over.

## Steps
_To be filled in._
