# Architecture

## Principle: change as little of umbrelOS as possible

umbrelOS 1.x is built from a single reproducible Dockerfile (`upstream/umbrel/packages/os/umbrelos.Dockerfile`):

- **Base:** Debian trixie, pinned to snapshot.debian.org dates and image digests.
- **Variants** through the `BASE_VARIANT` build arg:
  - `""` → `umbrelos-base`: amd64 and **generic arm64** (used by Umbrel for dev VMs), with the Debian backports kernel and firmware.
  - `-pi` → `umbrelos-base-pi`: Raspberry Pi kernel and firmware.
- **On top:** Node.js, umbreld (the umbrelOS daemon), the React web UI, Docker, avahi, kopia, rclone and others, then the exported root filesystem.
- **Images and updates:** rugix (A/B system partitions) and mender configuration. `vm.sh` + `qemu-machines.conf` run images in QEMU.

PhoneNode OS adds a third base variant, **`-phone`**, and keeps everything above the base layer unchanged.

```
upstream umbrelos.Dockerfile
 ├── umbrelos-base        (amd64 / generic arm64)   ← M1: build and boot as-is in QEMU
 ├── umbrelos-base-pi     (Raspberry Pi)
 └── umbrelos-base-phone  (PhoneNode OS)            ← M2: no generic kernel/bootloader,
                                                       kernel modules come from device/
                     ↓
              umbrelos (shared top layers: umbreld, UI, Docker, apps)
                     ↓
            rootfs.tar  ──►  device packaging (device/<model>/)
                               ├── kernel Image + DTB
                               ├── initramfs (finds and mounts the rootfs)
                               └── Samsung boot.img (flashed with Heimdall)
```

## Layers

| Layer | Source | Owner (session) |
|---|---|---|
| Apps (Bitcoin Node, Lightning, …) | Umbrel app store, unchanged | n/a |
| umbreld + web UI | `upstream/umbrel/packages/umbreld`, `packages/ui` | n/a (UI changes later in Mobile-UX) |
| Rootfs | upstream Dockerfile + `os/` phone variant | OS-Build |
| Kernel, DTB, initramfs, boot.img | mainline / postmarketOS work for the device | Device-Kernel |
| Flashing | Heimdall commands, documented | Device-Kernel → owner runs |

## Open technical questions

1. **How we add the variant without editing the submodule.** Options: a patch applied at build time (`os/patches/*.patch`), or a wrapper Dockerfile in `os/`. OS-Build decides in M2.
2. **Boot and rootfs layout on the phone.** Possible rootfs locations: `userdata` partition, SD card or USB SSD. Samsung bootloaders load `boot.img` (or recovery) only. The initramfs must find and mount the umbrelOS rootfs.
3. **rugix / A/B updates.** These assume a disk layout with A/B system partitions. The first phone builds will likely skip OTA updates.
4. **Kernel requirements for umbrelOS:** Docker (cgroup v2, namespaces, overlayfs, netfilter/nftables, veth, bridge), plus whatever umbreld expects (e.g. ZFS is optional and probably dropped on phones).
5. **Display.** umbrelOS is headless and the UI is used from another device's browser. An on-device kiosk UI comes later.
