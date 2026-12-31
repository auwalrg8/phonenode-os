# M1: Build stock arm64 umbrelOS and boot it in QEMU

> Status: not started. Owner: OS-Build session.

## Goal
Reproduce Umbrel's own generic arm64 build from `upstream/umbrel` at the pinned commit, and boot it in QEMU on the test server.

## Test server
| Field | Value |
|---|---|
| OS | Ubuntu (version TBD) |
| CPU arch | TBD (x86_64 → arm64 runs under QEMU TCG emulation, slow; aarch64 → KVM) |
| KVM | TBD (`ls /dev/kvm`) |
| RAM / free disk | TBD |

## Upstream entry points
- `upstream/umbrel/packages/os/build.sh`: builds images
- `upstream/umbrel/packages/os/umbrelos.Dockerfile`: rootfs definition (`BASE_VARIANT`, `TARGETARCH`)
- `upstream/umbrel/packages/os/vm.sh`, `qemu-machines.conf`: run images in QEMU

## Steps
_To be filled in by OS-Build with exact, tested commands._

## Results
_Build time, image size, boot time, screenshot, problems._
