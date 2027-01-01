# M1: Build stock arm64 umbrelOS and boot it in QEMU

> Status: T1.2 plan done, T1.1 server specs recorded. **T1.3 blocked: no safe arm64 emulation on the shared server** (see Finding). Owner: OS-Build session.

## Goal
Reproduce Umbrel's own generic arm64 build from `upstream/umbrel` at the pinned commit, and boot it in QEMU on the test server.

## Pinned upstream

| Field | Value |
|---|---|
| Submodule | `upstream/umbrel` (getumbrel/umbrel) |
| Commit | `661230d1d43a04e73f9d3a611b590e7a518d344f` (2026-12-24, "Merge the README picture fix") |
| Debian | trixie, base image `debian:trixie-20261123@sha256:3cda3ca4…`, apt snapshot `20261201` |
| Kernel | `linux-image-arm64` from trixie-backports snapshot `20261201T000000Z` (Linux 7.3) |
| BuildKit | `moby/buildkit:v0.34.1` (pinned by digest in `build.sh`) |
| Rugix Bakery | `ghcr.io/rugix/rugix-bakery` v0.9.4 (pinned by digest), rugix-ctrl v1.3.2 |
| Node | 26.15.1 (UI build + umbreld runtime) |

## Test server

Checked 2027-01-01 (section 0 of `scripts/os-server-prereqs.md`, read-only, no sudo):

| Field | Value |
|---|---|
| OS / kernel | Ubuntu 22.04.5 LTS, kernel 5.15.0-204-generic |
| CPU arch | **x86_64**, 16 cores. arm64 must be emulated. |
| KVM | `/dev/kvm` present (group `kvm`, our user isn't in it). x86 guests only, so it can't accelerate arm64. |
| RAM | 125 GiB total, about 71 GiB available (**shared**, other users' workloads) |
| Free disk | 501 GB on `/` (Docker root `/var/lib/docker` is on `/`) |
| Docker | 29.10.0, buildx v0.39.1, default builder BuildKit v0.35.0, overlayfs, cgroup v2. Our user is in `docker`. |
| LXD | 5.0.13 installed but **not initialised** (no storage pool), so unusable without `lxd init` |
| Tools | git, tmux, flock, realpath, nice, ionice present. **`qemu-system-aarch64`, `qemu-img` and AAVMF missing.** |
| binfmt_misc | `arm64_dyn`, `arm64_exe`, `arm_dyn`, `arm_exe` → `/system/bin/ndk_translation_program_runner_binfmt_misc_arm64`, flags `P` (**no `F`**). No `qemu-aarch64`. |

No IPs or hostnames here. The server is reached with the SSH alias `phonenode-server`.

### Finding: arm64 emulation isn't available here, and must not be added host-wide (T1.3 blocked)

- `docker run --rm --platform linux/arm64 alpine uname -m` fails with `exec /bin/uname: no such file or directory`. The registered arm64 interpreter is Android's NDK translation runner. It only exists *inside* Android containers, and without the `F` flag the kernel looks for it in each container's own filesystem.
- The server runs **52 `redroid/redroid` (Android-in-Docker) containers**. These handlers are how those containers run ARM apps on x86, so they're live and belong to another workload.
- Registering QEMU handlers on the host (`tonistiigi/binfmt --install arm64`, which upstream `build.sh` would do automatically as `--install all`, or `qemu-user-static`) adds a second arm64 entry, and the newest matching entry usually wins. That would **likely take over arm64 execution inside all redroid containers**. Under the shared-server rules that's off the table. `scripts/os-build-arm64.sh` already refuses to let `build.sh` do it.
- Rugix Bakery (the disk-image step) also runs arm64 commands in the image (`apt-get install fdisk parted`), so the image step needs arm64 emulation too, not only the Docker build.
- Kernel 5.15 has no per-namespace binfmt_misc (that arrived in 6.7), so it can't be scoped to our user.

Options that don't touch the host's binfmt (decision for Lead/owner):

| Option | How | Host changes | Notes |
|---|---|---|---|
| **A. Native arm64 machine** (recommended) | cloud arm64 VM (Ampere/Graviton class) or any arm64 box, ≥ 8 cores, 16–32 GB, 150 GB disk | none here | fastest build (no emulation), and KVM for T1.4. Costs money |
| **B. Our own x86 VM on this server, QEMU run from a Docker container** | run `qemu-system-x86_64 -enable-kvm` inside a container with `--device /dev/kvm`, capped with `--cpus`/`--memory`. Boot an Ubuntu cloud image, register binfmt **inside the VM only** and build there | none (uses docker-group rights, no sudo, no packages) | the VM has its own kernel, so its binfmt can't affect redroid. The same containerised QEMU could also run the arm64 TCG boot for T1.4 without installing `qemu-system-arm` on the host. Uses shared CPU/RAM, so it needs a cap |
| C. LXD VM | `lxd init` + `lxc launch --vm` | **yes**: storage pool, `lxdbr0` bridge/NAT next to Docker and redroid networking | more invasive than B |
| ~~D. Host binfmt~~ | ~~`binfmt --install arm64`~~ | host-wide | **rejected**: would likely break the redroid containers |

### Option B in detail: isolated KVM build VM (`scripts/os-kvm-builder.sh`)

> Status: **prepared and dry-run tested locally only. Not run on the server.** Waiting for the owner to choose between A and B, then Lead's go.

**How it works**
- **QEMU runs in a container**, image `phonenode/kvm-builder:1` built from [`os/kvm-builder/Dockerfile`](../../os/kvm-builder/Dockerfile): Debian trixie-slim with `qemu-system-x86`, `qemu-system-arm`, `qemu-utils`, `qemu-efi-aarch64` and `cloud-image-utils`. Nothing is installed on the host, and no sudo is used (docker-group rights only).
- **Build VM:** container `phonenode-kvm-builder`, run as our own uid with `--group-add kvm --device /dev/kvm`. It runs `qemu-system-x86_64 -machine q35,accel=kvm -cpu host` under `nice -n 10 ionice -c3`. Hard caps are `--cpus <vm-cpus>` and `--memory <vm-memory + 2 GiB>` (defaults **8 vCPU / 32 GiB**, set with `--vm-cpus`/`--vm-memory`).
- **Network:** the container uses `--network host`, and QEMU's user-mode network forwards only `127.0.0.1:2223 → VM:22`, so nothing listens beyond the host's loopback. There's no bridge, no iptables change and no published Docker port.
- **Guest:** Ubuntu 24.04 cloud image, verified against `SHA256SUMS` from the same directory, with the verified hash saved to `kvm-builder/cloud-image.sha256`. On top sits a **200G sparse qcow2** overlay (`--disk-size`), which cloud-init's growpart expands into. cloud-init adds Docker's apt repo (key fingerprint `9DC8 5822 9FC7 DD38 854A E2D8 8D81 803C 0EBF CD88`) and installs `docker-ce`, `docker-buildx-plugin`, `git` and `tmux` **inside the VM**. SSH uses a key generated into `kvm-builder/ssh/`: it stays on the server, never in the repo, and password login is off.
- **binfmt inside the VM only:** `build` runs `scripts/os-build-arm64.sh --allow-binfmt-install` in the VM. Upstream `build.sh` then registers the **same pinned `tonistiigi/binfmt` emulators Umbrel's CI uses**, in the VM's own kernel. This deliberately differs from Lead's `qemu-user-static` suggestion: it matches upstream's QEMU version and needs no extra package. The host's redroid handlers are unaffected.
- **Our repo + build inside the VM:** `build` clones `phonenode-os` in the VM, checks out `--ref` (default `main`, preferring the freshly fetched `origin/<ref>`) and starts the build in tmux session `phonenode-build`. `fetch` copies the newest `artifacts/<run>/` back to the host's `~/phonenode/os-build/artifacts/` and checks `SHA256SUMS`.
- **T1.4 with the same image:** `boot-arm64` runs container `phonenode-arm64-vm` from the same tooling image (no `/dev/kvm`, `--cpus 4`, 5 GiB cap) and executes our `scripts/os-vm-arm64.sh --accel tcg` inside it. The workdir and scripts are mounted at the same absolute paths, so its 127.0.0.1 forwards (`2222→22`, `8080→80`) and its path checks behave exactly as on the host. This avoids installing `qemu-system-arm` on the host.

**Host footprint (all ours, all removable):** image `phonenode/kvm-builder:1`; containers `phonenode-kvm-builder` and `phonenode-arm64-vm`, labelled `org.phonenode.owner=os-build`. The script removes only containers with that label and refuses any container of the same name without it. Files live in `~/phonenode/os-build/{kvm-builder,artifacts,vm-state}`. `destroy --yes` removes only `kvm-builder/` and our containers. It keeps the artifacts and the image (`docker rmi phonenode/kvm-builder:1` removes the image).

**Commands (after approval):**
```bash
# on the server, once: our repo (provides the scripts and the Dockerfile)
git clone https://github.com/auwalrg8/phonenode-os.git ~/phonenode/os-build/phonenode-os
cd ~/phonenode/os-build/phonenode-os
K=scripts/os-kvm-builder.sh
$K image                        # build QEMU tooling image
$K init                         # cloud image + SHA256 check, 200G sparse disk, ssh key, cloud-init seed
$K start                        # 8 vCPU / 32 GiB build VM in the background
$K wait                         # cloud-init done: prints docker/buildx versions, nproc, RAM, disk
$K build                        # our repo in the VM, os-build-arm64.sh in tmux
$K ssh -- tmux capture-pane -pt phonenode-build | tail   # progress
$K fetch                        # artifacts → ~/phonenode/os-build/artifacts/<run>/
$K stop
$K boot-arm64                   # T1.4: TCG boot of the fetched image; UI via ssh -L 8080:127.0.0.1:8080
```
Every command takes `--dry-run`. Arguments after `--` go to `os-build-arm64.sh` (`build`) or `os-vm-arm64.sh` (`boot-arm64`).

**Known limits / to verify on first run:** cloud-init pulls Docker's key from a keyserver (retry if it times out); the user-mode network caps download speed (fine for this build); the build VM's own `df`/`nproc` printed by `wait` go into the results below.

---

# Build plan (T1.2)

This section is based on reading the upstream source at the pinned commit. **Nothing here has been run yet.** T1.3 and T1.4 will replace the estimates with measured numbers.

## 1. How the upstream build works

`packages/os/build.sh` runs in two phases:

1. **Root filesystem (Docker BuildKit).** `build_root_fs arm64` runs
   `docker buildx build --platform linux/arm64 --build-arg BASE_VARIANT="" --file umbrelos.Dockerfile --target umbrelos --output type=tar,dest=build/umbrelos-root-arm64.tar ../../`.
   The build context is the whole repo root (`../../`), because the image includes `packages/umbreld` and `packages/ui`.
2. **Disk image and update bundle (Rugix Bakery).** `build_rugix_artifacts` hard-links the tar into `rugix/build/umbrelos-root/`. It then runs the Rugix Bakery container (`--privileged`, `-v /dev:/dev`, using loop devices) to bake system `umbrelos-arm64` into a GPT disk image, and to build a `.rugixb` A/B update bundle.

Mender artifacts and the Pi 4 image are off by default (`SKIP_MENDER_ARTIFACTS=true`, `SKIP_PI4=true`). For arm64 only, use `SKIP_AMD64=true SKIP_PI=true`, which is the same as `npm run build:arm64` in `package.json`.

### Dockerfile stages (`umbrelos.Dockerfile`)

| Stage | Runs on | What it does | Cost on an x86 server |
|---|---|---|---|
| `source` | build platform (native) | copies ui/umbreld/overlay, normalises modes and mtimes | cheap |
| `ui-build` | native | `npm ci && npm run build` of `packages/ui` (4 GiB Node heap) | moderate, native |
| `bundled-images` | native | skopeo pulls the arm64 `ghcr.io/getumbrel/tor` image | cheap |
| `zfs-dkms-build` | native | rebuilds trixie `zfs-dkms` 2.3.9 with Linux 7.3 patches (arch-independent source deb) | moderate, native |
| `umbrelos-base` | **target (arm64, emulated)** | apt: kernel, headers, initramfs-tools, firmware, zfsutils, **DKMS compiles the ZFS module for arm64** | **high**: a kernel-module compile under qemu-user |
| `watchman-build` | target (emulated) | Homebrew bottle install of watchman, patchelf | moderate (git + Ruby under emulation) |
| `avahi-build` | target (emulated) | rebuilds Debian avahi with an IPv6 DAD patch | moderate to high (C compile emulated) |
| `litert-lm-build` | target (emulated) | builds **Dawn** (large C++ project, ninja) and **LiteRT-LM with Bazel** (JVM) from source | **very high, risk of failure**: Bazel/JVM under qemu-user is slow and known to be flaky |
| `umbrelos` | target (emulated) | `FROM umbrelos-base${BASE_VARIANT}`. Installs network/avahi/bluez, libvirt + QEMU (Umbrel Machines), Docker 29 (checksum-pinned debs), Node, kopia, rclone, yq, ONNX runtime, transcribe.cpp, watchman, umbreld (`npm clean-install`). Copies the overlay, runs `update-initramfs -u -k all`, cleans up, moves `/var/log` and `/home` to `/data/umbrel-os` | high (lots of dpkg work emulated) |

`umbrelos-base-pi` (Raspberry Pi) is only used when `BASE_VARIANT=-pi`. It shows the pattern M2 follows: the variant stage replaces only the kernel, firmware and bootloader layer, and the `umbrelos` stage is shared.

## 2. Prerequisites on the server

| Need | Why | Check | Needs sudo? |
|---|---|---|---|
| Docker Engine with the buildx plugin | phase 1, and Rugix Bakery runs in Docker | `docker buildx version` | install: yes. Use: the user must be in the `docker` group, which is effectively root |
| Privileged containers allowed | `binfmt --install all` and Rugix Bakery (`--privileged -v /dev:/dev`, loop devices) | `docker run --rm --privileged alpine true` | no, once Docker works |
| binfmt_misc handlers for arm64 | cross-arch RUN steps on an x86 host | `build.sh` installs them with pinned `tonistiigi/binfmt` if `docker run --platform linux/arm64 alpine true` fails | no (it's a privileged container), but it changes **host-wide** kernel binfmt state: ask the owner first |
| git | `build.sh` takes `SOURCE_DATE_EPOCH` and the release name from `git log`/`git rev-parse` | `git --version` | maybe |
| `qemu-system-aarch64` + `qemu-utils` | T1.4 boot | `qemu-system-aarch64 --version` | install: yes (`qemu-system-arm qemu-utils`) |
| arm64 UEFI firmware | T1.4 boot (`/usr/share/AAVMF/AAVMF_CODE.fd`) | `ls /usr/share/AAVMF` | install: yes (`qemu-efi-aarch64`) |
| Outbound HTTPS | snapshot.debian.org, download.docker.com, nodejs.org, github.com, ghcr.io, registry.npmjs.org, nvidia (amd64 only) | | no |

Ask the owner before installing any of these. Don't install them without approval.

**Resource estimates (unverified, to be measured in T1.3):**
- **Disk:** at least **100 GB free** recommended. Roughly: BuildKit cache and layers 30–60 GB (LiteRT-LM/Dawn/Bazel trees are large, though they're deleted inside the stage), the root tar "several GB" (upstream comment), the raw disk image about 9.3 GiB (256M + 512MiB + 512M + 8GiB partitions), the `.rugixb` bundle a few GB (uncompressed in dev builds), plus the Rugix cache volume `rugix-build-cache`.
- **RAM:** 16 GB or more recommended. The UI build alone asks for a 4 GiB Node heap, and Dawn/Bazel link steps are memory-hungry. Under emulation, less RAM mostly means OOM kills in `litert-lm-build`.
- **Time:** native arm64 host: probably 1–3 h for a cold build. x86_64 host under qemu-user: **probably 6–12+ h** cold, dominated by `litert-lm-build`, `umbrelos-base` (ZFS DKMS) and `avahi-build`. Rebuilds with a warm BuildKit cache are much faster, as long as the `umbrelos.Dockerfile` inputs don't change.

## 3. Exact command sequence (to run in T1.3)

Everything lives in `~/phonenode/os-build/` on the server. Our repo is public ([phonenode-os](https://github.com/auwalrg8/phonenode-os)), so the server can get our scripts with `git clone --recurse-submodules`. The build itself uses a separate clone of upstream at the pinned commit (`~/phonenode/os-build/umbrel`). That clone is equivalent to our submodule, and it keeps build output out of our checkout. `scripts/os-build-arm64.sh` automates everything below, and `--dry-run` prints the commands. Install the prerequisites first (they need sudo, so the owner does it): [scripts/os-server-prereqs.md](../../scripts/os-server-prereqs.md).

```bash
# --- on the server (ssh phonenode-server) ---
set -euo pipefail
mkdir -p ~/phonenode/os-build && cd ~/phonenode/os-build

# 0. Record specs for T1.1 (paste into the table above, no IPs)
uname -m; lsb_release -ds; nproc; free -h; df -h ~; ls -l /dev/kvm || true
docker version --format '{{.Server.Version}}'; docker buildx version

# 1. Source at the pinned commit (full clone: build.sh reads git history for SOURCE_DATE_EPOCH)
git clone https://github.com/getumbrel/umbrel.git umbrel
git -C umbrel checkout --detach 661230d1d43a04e73f9d3a611b590e7a518d344f
git -C umbrel log -1 --format='%H %ct'   # %ct = SOURCE_DATE_EPOCH build.sh will use

# 2. Build generic arm64 (root fs + Rugix image + bundle), logging everything
cd umbrel/packages/os
time ( SKIP_AMD64=true SKIP_PI=true SKIP_CACHE_EXPORT=true ./build.sh ) 2>&1 | tee ~/phonenode/os-build/build-arm64-$(date -u +%Y%m%dT%H%M%SZ).log

# 3. Check outputs
ls -lh build/
sha256sum build/umbrelos-arm64.img build/umbrelos-arm64.update | tee ~/phonenode/os-build/SHA256SUMS-arm64
```

Notes on the flags:
- `SKIP_CACHE_EXPORT=true` drops `--cache-to type=gha,...`. Outside GitHub Actions there's no Actions cache token, so exporting to `type=gha` is expected to fail the build. `--cache-from type=gha` should only warn and carry on. **Verify in T1.3.** If `--cache-from` also errors, we need our own wrapper script (see below).
- `build.sh` creates and keeps a buildx builder named `umbrelos-buildkit-v0.34.1`. Leave it in place so the cache survives between attempts.
- With no release argument, `build.sh` makes a **dev** build: release name `<git-hash>-<epoch>`, bundle compression disabled. That's what we want for M1.
- `build.sh` wipes `rugix/.rugix`, `rugix/build` and `build/umbrelos-root-*.tar` on exit (`cleanup_os_build_intermediates`). Set `SKIP_OS_BUILD_CLEANUP=true` if we want to keep the root tar for inspection or for M2 experiments.
- Use `tmux`/`nohup` for the build. It takes hours and must survive an SSH disconnect.

**Fallback wrapper (`scripts/os-build-arm64.sh`, to write in T1.3 if needed).** `build.sh` hardcodes its buildx flags, so it can't take extra args. If we need to change buildx flags (drop `type=gha` entirely, add `--build-context` overrides, use a local cache), the wrapper will:
1. run the same `docker buildx build ... --target umbrelos --output type=tar,dest=build/umbrelos-root-arm64.tar ../../` with our flags, then
2. call `SKIP_ROOTS=true SKIP_AMD64=true SKIP_PI=true ./build.sh` to do only the Rugix phase from that tar.

### Stages we may want to skip or cache

| Stage | Option | Impact |
|---|---|---|
| `litert-lm-build` | Override it with a BuildKit named context: `--build-context litert-lm-build=<dir or docker-image://…>`. BuildKit replaces a same-named stage with the named context, so **no Dockerfile edit** is needed. Either feed it a stub dir containing `opt/litert-lm/` (the library search feature won't work), or build the stage once (e.g. on any arm64 machine) and reuse it as an image. | Embeddings/semantic search (`umbrel-embeddings-*` units) can't run with a stub. Boot, UI, app store and Docker are unaffected. This is a **documented deviation from stock** and must be recorded if used. |
| `avahi-build`, `watchman-build` | Let the BuildKit cache keep them after the first success | none |
| `umbrelos-base` (ZFS DKMS) | Keep it cached. Changes to it invalidate everything downstream | none for M1 |
| Whole build | Build on a native arm64 host (cloud arm64 VM or an arm64 server) | Fastest and most reliable. Owner decision (cost) |

**Recommendation:** try the full stock build first (M1 should be "our own build of stock"). If `litert-lm-build` hasn't finished in about 6 h, or it fails under emulation, stop and ask Lead/owner whether to (a) use a native arm64 builder, or (b) use the named-context override and record the deviation.

## 4. What build.sh outputs (arm64)

| File | What |
|---|---|
| `build/umbrelos-root-arm64.tar` | the full root filesystem from the `umbrelos` stage (intermediate, deleted on exit unless `SKIP_OS_BUILD_CLEANUP=true`) |
| `build/umbrelos-arm64.img` | raw GPT disk image, Rugix target `generic-grub-efi` |
| `build/umbrelos-arm64.update` | Rugix update bundle (renamed from `.rugixb`), for OTA/A-B updates |
| `build/umbrelos-arm64.update.hash` | bundle hash for the signed release manifest (`hash-update-bundle.sh`) |

### Disk image layout (as built, `rugix/rugix-bakery.toml`)

| # | Role | Size | FS | Notes |
|---|---|---|---|---|
| 1 | `config` (EFI system partition) | 256M | FAT32 | Rugix's GRUB first stage, `umbrel.yaml` config |
| 2 | `boot` (boot-a) | 512MiB | ext4 (fixed UUID) | `vmlinuz`, `initrd.img`, second-stage `grub.cfg` (from `umbrelos-boot` recipe) |
| 3 | (boot-b) | 512M | empty | |
| 4 | `system` (system-a) | 8GiB | ext4, no journal, fixed UUID | read-only root fs |

### First boot: Rugix repartitions (`setup-rugix/files/bootstrapping.toml`)
On first boot, rugix-ctrl (which runs as init before systemd) grows the layout to:
`EFI 256M | boot-a 512MiB | boot-b 512MiB | system-a 10GiB | system-b 10GiB | data (rest, ext4, label "data", -m 0.5)`.
The `data` partition is persisted at `/data` and holds Docker, logs, home and app data (see `overlay/etc/fstab`, which bind-mounts `/data/umbrel-os/...`). So the **boot disk must be much bigger than the image**. `vm.sh` uses a 64G qcow2 overlay on top of the raw image. If the data mount fails, Rugix boots with in-memory state and umbreld shows recovery mode (`fail-on-mount-error = false`).

Boot chain (generic arm64): UEFI → GRUB on `config` (Rugix A/B selector) → `boot-X/grub.cfg` → `linux /vmlinuz console=ttyS0 console=tty1 loglevel=3 panic=5 ${rugpi_bootargs}` + `initrd.img` → rugix-ctrl init (mounts system-X read-only, overlay, `/data`) → systemd → `umbrel.service` (umbreld on :80).

## 5. How vm.sh boots arm64

From `vm.sh boot --arch arm64` (or an image named `*arm64*`):
- **Firmware:** UEFI via pflash. It looks in order for Homebrew edk2, then `/usr/share/AAVMF/AAVMF_CODE.fd` + `AAVMF_VARS.fd`, then `/usr/share/qemu-efi-aarch64/QEMU_EFI.fd`. The vars are copied to `vm-state/uefi-vars-arm64.fd`.
- **Machine:** `-machine virt,gic-version=3`, 4 cores, 2048 MiB, `-nographic`, serial on stdio, QMP socket in `vm-state/`.
- **Disk:** a qcow2 overlay `vm-state/overlay-arm64.qcow2` (64G) backed by the raw image. The default device `umbrel-pro` attaches it as virtio-blk ("eMMC").
- **Network:** user-mode `virtio-net-pci` with `hostfwd` 127.0.0.1:2222→22 and 127.0.0.1:8080→80.
- **Device profile:** SMBIOS type-1 strings. `umbrel-pro` / `umbrel-home` pretend to be Umbrel hardware. **`nas` = `manufacturer=Generic,product=NAS`** plus virtio-blk boot, which is the right profile for a generic test and doesn't impersonate Umbrel products.
- **Acceleration:** on **Linux, arm64 always gets `-enable-kvm -cpu host` and runs QEMU under `sudo`.** There's no TCG fallback on Linux (only macOS falls back to TCG). **So `vm.sh` can't boot arm64 on an x86_64 Linux server**, and on an arm64 server it needs sudo.

### Our launcher for T1.4: `scripts/os-vm-arm64.sh` (to write)
A small script in our paths that runs the same QEMU command as `vm.sh`, with these changes:
- `-accel tcg,thread=multi -cpu max` when `/dev/kvm` is missing or the host isn't aarch64. Otherwise `-enable-kvm -cpu host`, **without sudo** (the user needs `kvm` group access instead).
- `nas` SMBIOS profile, virtio-blk boot disk, 4 cores, **4096 MiB** (TCG + Docker + umbreld need headroom), 64G overlay.
- State in `~/phonenode/os-build/vm-state` (`VM_STATE_DIR`), serial log to a file.
- Ports bound to 127.0.0.1 only. We reach the UI from the laptop with `ssh -L 8080:127.0.0.1:8080 phonenode-server`, then open `http://localhost:8080`.

Expect a TCG first boot (Rugix repartition, first systemd boot, umbreld start) to take **several minutes to tens of minutes** on x86. Measure it in T1.4.

**Console caveat:** `grub.cfg` hardcodes `console=ttyS0`. On QEMU `virt` the UART is `ttyAMA0` (PL011), so kernel/systemd output may not show on the serial console after GRUB. Debian kernels often pick the UART up from ACPI SPCR anyway. If the screen stays blank, rely on the SSH/HTTP port forwards and `journalctl` inside the VM rather than patching the image. Note it in results.

## 6. What ties the image to generic hardware (input for M2 / T2.1)

| Item | Where | Generic-hardware tie | For `-phone` |
|---|---|---|---|
| Debian kernel `linux-image-arm64` + `linux-headers-arm64` (backports 7.3) | `umbrelos-base` | generic EFI arm64 kernel, modules in `/lib/modules` | **drop.** The phone kernel and modules come from `device/` |
| `initramfs-tools` + `update-initramfs -u -k all` | `umbrelos-base`, last part of `umbrelos` | initramfs built per installed kernel. Overlay adds `init-top` scripts (`umbrel-lowercase-partuuid`, `umbrel-ttm-memory-limit`) and udev rules that must be in early boot | keep initramfs-tools installed so the final stage's `update-initramfs` doesn't fail (with no kernel, `-k all` should do nothing: **verify**). Build the phone initramfs with the phone's modules, or use an external initramfs |
| Firmware: `firmware-linux`, `-intel-graphics`, `-intel-misc`, `-mediatek`, `-nvidia-graphics` (+ amd64 extras) | `umbrelos-base` | PC GPUs/Wi-Fi | drop. Add the phone's firmware (Wi-Fi, modem, GPU) from `device/` in M4 |
| ZFS: rebuilt `zfs-dkms` + `zfsutils-linux`, `overlay/etc/modprobe.d/zfs.conf`, `zgenhostid` | `zfs-dkms-build`, `umbrelos-base`, cleanup step | DKMS module built for the Debian kernel. umbreld uses ZFS for RAID/multi-disk storage | drop DKMS (no headers to build against). **Check whether umbreld needs `zfsutils` at runtime** or handles it missing. The final stage guards `zgenhostid` with `command -v` |
| NVIDIA driver, container toolkit, CDI masks | `umbrelos-base`, `umbrelos` | amd64 only (`TARGETARCH` guard) | none on arm64 |
| Microcode | `umbrelos-base` | amd64 only | none |
| Bootloader: Rugix `generic-grub-efi` target, `umbrelos-boot` recipe (copies `/vmlinuz`, `/initrd.img`, `grub.cfg`), EFI `config` partition | `rugix/` | UEFI + GRUB A/B | **replace.** The phone bootloader (Samsung `boot.img`: kernel + DTB + ramdisk) does the kernel handover. The A/B slot choice and `rugpi_bootargs` must come from the kernel cmdline or the initramfs instead of GRUB |
| Rugix A/B + data partition (`bootstrapping.toml`: repartitions the boot disk on first boot) | `setup-rugix` recipe | assumes it owns a whole GPT disk | **dangerous on a phone.** It must never repartition eMMC/UFS holding Samsung partitions. M2/M3 need a different bootstrapping config (existing partition or image file as `data`, no repartition) |
| Mender legacy (`setup-rugix-mender`, patched `/sbin/init`) | `rugix/` | amd64 legacy devices only | not used |
| ACPI: `acpid`, power-button/lid configs, `umbrel-ttm-memory-limit` | `umbrelos`, overlay | ACPI events | phones use device-tree, not ACPI. Harmless but dead; power key needs evdev handling later |
| SMBIOS/DMI: `dmidecode`, umbreld device detection (SMBIOS product / DT model) | `umbrelos`, umbreld | identifies Umbrel Home/Pro/Pi | phone reports a DT model, so umbreld should treat it as a generic device. **Check umbreld's detection code** |
| Umbrel Machines: libvirt, `qemu-system-x86`/`-arm`, OVMF/AAVMF, swtpm, snd-aloop audio | `umbrelos`, overlay | needs KVM for usable speed | keep for now (userland). Candidate for slimming (over 1 GB) later |
| `serial-getty` skip-missing-UART drop-in, `console=ttyS0` | overlay, `grub.cfg` | PC UART naming | phone cmdline sets its own console |

**M2 approach this implies (for T2.1, not decided yet):** add a `umbrelos-base-phone` stage that uses the same Debian base, `initialize.sh`, no-DKMS-signing and no kernel/firmware/ZFS-DKMS. Then build with `BASE_VARIANT=-phone`, supplying that stage **without editing the submodule**, via either:
- `--build-context umbrelos-base-phone=docker-image://phonenode/umbrelos-base-phone:<tag>` (a stage name missing from the Dockerfile resolves to the named context), built from our own `os/umbrelos-base-phone.Dockerfile`, or
- a generated copy of the Dockerfile with a patch from `os/patches/` applied at build time, outside the submodule.

The named-context route needs no patch maintenance and is the first thing to test in T2.1. Either way the output is the root tar, and we skip the `generic-grub-efi` Rugix image: M2 boots it with QEMU `-kernel/-initrd/-append`.

---

## Steps (measured)

### 2027-01-01: option B build VM up, T1.3 build started
Run on the shared test server as our user. No sudo, no host binfmt change.

```bash
git clone https://github.com/auwalrg8/phonenode-os.git ~/phonenode/os-build/phonenode-os   # at 1e7c28c
cd ~/phonenode/os-build/phonenode-os
scripts/os-kvm-builder.sh start --dry-run        # checked the docker/qemu command first
scripts/os-kvm-builder.sh image                  # 19 s; phonenode/kvm-builder:1 = sha256:f9acb01f…b066c, 868 MB
scripts/os-kvm-builder.sh init                   # 579 MB cloud image in ~6 s
scripts/os-kvm-builder.sh start                  # 13:55:46Z, 8 vCPU / 32 GiB, container cap 34 GiB
scripts/os-kvm-builder.sh wait                   # SSH + cloud-init done 13:56:38Z (< 1 min)
scripts/os-kvm-builder.sh build --ref main       # 13:57:11Z, phonenode-os 1f3b00e, tmux phonenode-build
```

| Item | Value |
|---|---|
| Host load before start | load avg ~31 on 16 cores, but CPU 96% idle (many short redroid threads), CPU PSI some ~12%. 71–73 GiB RAM available |
| Host after start (+2 min) | load avg ~12.5, 59 GiB available. Thresholds: drop to 6 vCPU / 24 GiB if available < 20 GiB |
| Cloud image | `ubuntu-24.04-server-cloudimg-amd64.img`, sha256 `ce8aacfc51dca2628edf87901336f21d0443bb9961d8523e727f33d76c2c77e2` (verified against Ubuntu's SHA256SUMS) |
| Tooling base | `debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979` (now pinned in `os/kvm-builder/Dockerfile`) |
| Build VM | Ubuntu 24.04, kernel 6.8.0-155, 8 vCPU, 31 GiB, 193 GB root (qcow2 sparse), Docker 29.10.2, buildx v0.39.1 |
| binfmt | VM: upstream `build.sh` installed pinned `tonistiigi/binfmt@sha256:400a4873…` (`qemu-aarch64` etc.) **inside the VM**. Host: unchanged (`arm64_*`/`arm_*` redroid handlers only) |
| Upstream | `661230d1d43a04e73f9d3a611b590e7a518d344f`, `SOURCE_DATE_EPOCH=1798108478` |
| Build mode | stock `build.sh` (`SKIP_AMD64=true SKIP_PI=true SKIP_CACHE_EXPORT=true`), log `~/phonenode/os-build/logs/build-arm64-20270101T135711Z.log` **in the VM** |

### 2027-01-01: T1.3 build finished (after one manual step)

`build.sh` ran for about 7 hours (13:57Z → about 21:00Z) and built everything, then exited 1 at the very end:

```
mv: cannot move 'build/umbrelos-arm64/system.img' to '../build/umbrelos-arm64.img': Permission denied
```

Cause: Rugix Bakery runs as root in its container, so `rugix/build/` is root-owned. `build.sh` runs that `mv` through `maybe_sudo`, which only uses sudo when `GITHUB_ACTIONS=true`; locally upstream assumes root. The intermediates cleanup failed the same way, so nothing was lost. I finished the last steps by hand **inside the build VM** (the VM is ours; no sudo on the host):

```bash
cd ~/phonenode/os-build/umbrel/packages/os
sudo -n mv -f rugix/build/umbrelos-arm64/system.img build/umbrelos-arm64.img
sudo -n mv -f rugix/build/umbrelos-arm64/system.rugixb build/umbrelos-arm64.update   # build.sh's later rename
sudo -n chown ubuntu:ubuntu build/umbrelos-arm64.img build/umbrelos-arm64.update
chmod 0644 build/umbrelos-arm64.img build/umbrelos-arm64.update
./hash-update-bundle.sh build/umbrelos-arm64.update > build/umbrelos-arm64.update.hash
# then linked into ~/phonenode/os-build/artifacts/20270101T135711Z/ with SHA256SUMS + BUILD-INFO
```

Fix for later runs: `os-build-arm64.sh --rugix-sudo` sets `GITHUB_ACTIONS=true` for `build.sh`. In `build.sh` that variable only switches `maybe_sudo` to sudo and skips the intermediates cleanup; nothing else in `packages/os` reads it. `os-kvm-builder.sh build` passes the flag. Without it, a non-root run now fails in preflight instead of after hours.

| Output (in the VM, `artifacts/20270101T135711Z/`) | Size | sha256 |
|---|---|---|
| `umbrelos-arm64.img` | 9.3 GiB (9,934,209,024 bytes) | `782ccebced03800c28495f54347d886cc6515fd42d004efb5262c84b93b64a80` |
| `umbrelos-arm64.update` (Rugix bundle) | 4.7 GiB | `ea785c5ad752580a7a5f9365b89ca1b68d5eadacf9852d54a641b1dc277f5d10` |
| `umbrelos-arm64.update.hash` | 76 B | `f2b41ca8a9e2bff9bed2308e4e0f3cb1ec4b7f89b08d87d232a07c1f0d082b7b` |

| Timeline (UTC) | |
|---|---|
| 13:57 | build start |
| ~15:30 | umbrelos stage waiting on LiteRT-LM; Dawn at 773/1006 |
| 18:01 | LiteRT-LM Bazel at 4,964/5,838 actions |
| ~20:57 | disk image written; bundle 20:59; `mv` failure right after |

Notes: the `ssh2` optional crypto binding fails to compile against the bundled Node (`v8::Context::GetIsolate` removed). It is optional and upstream falls back to JS, so this is not a blocker. VM disk 59 GiB used of 193 GiB after the build. Host memory never went under 38 GiB available.

### 2027-01-01: T1.4 boot under QEMU TCG and UI screenshot

On the server **host** (arm64 full-system emulation doesn't use binfmt, so the redroid handlers don't matter). Tool image `phonenode/kvm-builder:2`, container `phonenode-arm64-vm` (labelled, `--cpus 4`, 5 GiB cap, `nice`/`ionice`):

```bash
cd ~/phonenode/os-build/phonenode-os            # at origin/main 32a17ec
mkdir -p ~/phonenode/os-build/logs
scripts/os-kvm-builder.sh fetch                  # scp from the VM, ~85 MB/s, all 3 files "OK" against SHA256SUMS
scripts/os-kvm-builder.sh boot-arm64             # 21:45:53Z
# laptop: ssh -N -L 18080:127.0.0.1:8080 phonenode-server
chrome --headless=new --window-size=1440,900 --virtual-time-budget=30000 --screenshot=t14-ui.png http://127.0.0.1:18080/
```

| Item | Value |
|---|---|
| Image | `~/phonenode/os-build/artifacts/20270101T135711Z/umbrelos-arm64.img` on the server (not committed), booted through a 64G qcow2 overlay in `vm-state/` |
| VM | `qemu-system-aarch64 -machine virt,gic-version=3 -accel tcg,thread=multi -cpu max -smp 4 -m 4096`, AAVMF UEFI, SMBIOS `Generic NAS`, virtio-blk/net/rng, hostfwd 127.0.0.1:2222→22 and 127.0.0.1:8080→80 only |
| Boot path | UEFI → GRUB (Rugix `primary/secondary.grubenv` OK) → Debian → `umbrel login:` on serial |
| **Boot to UI under TCG** | **about 2 minutes**: HTTP 200 on port 8080 at 21:48:02Z; 21:47:28Z still had no answer (30 s polling). Start 21:45:53Z |
| umbreld | `GET /trpc/system.version` → `{"version":"2.1.1","name":"umbrelOS 2.1.1"}` |
| Load | VM container ~220% CPU, 4.0 of 5 GiB. Host 36 GiB available |

![umbrelOS onboarding screen, arm64 build under QEMU TCG](01-t14-umbrelos-ui.png)

The screenshot shows upstream umbrelOS's own onboarding screen. It documents the stock build and is not PhoneNode OS branding.

## Results

**M1 done (2027-01-01).** Stock umbrelOS 2.1.1 for generic arm64, built from upstream `661230d1` in the isolated KVM build VM (about 7 h cold, one manual end step, fixed in f8c70ea), boots in QEMU TCG on the x86 test server to the web UI in about 2 minutes.
