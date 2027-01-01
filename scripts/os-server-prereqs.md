# Test server prerequisites for M1 (owner approval needed)

`scripts/os-build-arm64.sh` and `scripts/os-vm-arm64.sh` never call `sudo`. Everything below needs root, so **the owner runs it, or approves it, first.** Claude sessions must not run these commands themselves.

> ⚠️ **The test server is shared with other users.** Three items below change the **whole host**, not only our account: the Docker group, the **binfmt handlers**, and system packages. Each section says what it affects and how to undo it.

Replace `<user>` with the account the OS-Build session logs in as. No IPs or secrets belong in this file.

## 0. Check first (no sudo, safe to run)

```bash
uname -m                        # x86_64 = arm64 runs under emulation; aarch64 = native + KVM
lsb_release -ds; nproc; free -h; df -h ~ /var/lib/docker 2>/dev/null
ls -l /dev/kvm                  # only useful on an aarch64 host
docker version && docker buildx version
docker info >/dev/null && echo "docker: this user can reach the daemon"
ls /proc/sys/fs/binfmt_misc/    # qemu-aarch64 listed = arm64 emulation already registered
command -v qemu-system-aarch64 qemu-img git tmux flock
ls /usr/share/AAVMF/AAVMF_CODE.fd
```

Skip any section below whose check already passes.

## 1. Docker Engine + buildx (needed for the build)

Docker's own packages are recommended: they ship a current buildx, and `--build-context` needs buildx ≥ 0.8. Follow Docker's official install steps for Ubuntu (add Docker's apt repository and key), then:

```bash
sudo apt-get install docker-ce docker-ce-cli containerd.io docker-buildx-plugin
```

If Docker is already installed from Ubuntu's `docker.io`, only the plugin may be missing: `sudo apt-get install docker-buildx` (Ubuntu package name).

**Access for our user:**
```bash
sudo usermod -aG docker <user>   # takes effect at next login
```
- **Host-wide impact:** membership in `docker` is **equivalent to root on the host**. The build also needs **privileged containers**: `build.sh` runs Rugix Bakery with `--privileged -v /dev:/dev` to use loop devices. Rootless Docker can't do that, so it won't work for the image step.
- Undo: `sudo gpasswd -d <user> docker`.
- The build creates these (all removable): a buildx builder container `umbrelos-buildkit-v0.34.1` (`docker buildx rm umbrelos-buildkit-v0.34.1`), a volume `rugix-build-cache` (`docker volume rm rugix-build-cache`), and images `moby/buildkit`, `ghcr.io/rugix/rugix-bakery`, `alpine`.

## 2. binfmt handlers for arm64 (needed on an x86_64 host only)

The arm64 `RUN` steps of the Dockerfile execute arm64 binaries. On an x86_64 host the kernel needs a `binfmt_misc` handler that runs them through `qemu-aarch64`.

> ⚠️ **HOST-WIDE CHANGE on a shared server.** A binfmt handler is registered in the kernel for **every user, process and container on the machine**, not only ours. After this, any arm64 ELF anyone runs on the host executes through QEMU instead of failing with "exec format error". This is usually harmless, but other users' tools may notice, and it's the owner's call.

Check first: if `/proc/sys/fs/binfmt_misc/qemu-aarch64` already exists, someone already registered it. Don't register it again.

> 🛑 **Current test server: don't do this section at all** (checked 2027-01-01). The host already has `arm64_*`/`arm_*` handlers pointing to Android's NDK translation runner, used by about 52 running `redroid` containers belonging to another workload. A QEMU arm64 handler would likely take over arm64 execution inside those containers. Build in an isolated VM or on a native arm64 machine instead: see "Finding" in `docs/build/01-umbrelos-arm64-qemu.md`. Cat every existing handler in `/proc/sys/fs/binfmt_misc/` before adding one on any shared host.

**Option A (recommended, nothing installed, gone after reboot):** the exact pinned image upstream `build.sh` uses, but **arm64 only**. `build.sh` would install *all* architectures.
```bash
sudo docker run --privileged --rm \
  tonistiigi/binfmt@sha256:400a4873b838d1b89194d982c45e5fb3cda4593fbfd7e08a02e76b03b21166f0 \
  --install arm64
# (no sudo needed if <user> is already in the docker group)
```
- Lasts until reboot. Rerun after each reboot before building.
- Undo now: `docker run --privileged --rm tonistiigi/binfmt@sha256:400a4873b838d1b89194d982c45e5fb3cda4593fbfd7e08a02e76b03b21166f0 --uninstall qemu-aarch64`

**Option B (persistent across reboots):**
```bash
sudo apt-get install qemu-user-static binfmt-support
```
- Registers handlers for many architectures, permanently. Undo: `sudo apt-get remove qemu-user-static`.

**Why the script asks:** if emulation is missing, upstream `build.sh` silently runs `binfmt --install all` itself. `os-build-arm64.sh` stops before that happens, unless it's given `--allow-binfmt-install`, which only the owner may approve.

On an **aarch64 host** nothing is needed for the arm64 build.

## 3. QEMU + arm64 UEFI firmware (needed for the VM boot, T1.4)

```bash
sudo apt-get install --no-install-recommends qemu-system-arm qemu-utils qemu-efi-aarch64
```
- `qemu-system-arm` provides `qemu-system-aarch64`. `qemu-efi-aarch64` provides `/usr/share/AAVMF/AAVMF_CODE.fd`.
- Host-wide impact: system packages only. No services are started (we don't use libvirt).
- Undo: `sudo apt-get remove qemu-system-arm qemu-utils qemu-efi-aarch64`.

**KVM (aarch64 host only):** `sudo usermod -aG kvm <user>`. On an x86_64 host KVM can't run arm64 guests, so the VM uses TCG emulation and this isn't needed.

## 4. Small tools

```bash
sudo apt-get install git tmux util-linux   # util-linux provides flock; usually already present
```

## 5. Resources (estimates, to be confirmed in T1.3)

| Resource | Needed | Where |
|---|---|---|
| Disk | about 100 GB free: about 80 GB where Docker keeps its data (`docker info -f '{{.DockerRootDir}}'`), about 30 GB under `~/phonenode/os-build/` | the image is about 9.3 GiB, the VM overlay grows up to 64G (sparse) |
| RAM | 16 GB or more for the build, 4 GB for the VM | |
| Time | hours. Runs inside `tmux` | x86_64 cold build est. 6–12+ h |

## 6. Network access needed from the server

Outbound HTTPS to: `github.com`, `ghcr.io`, `registry-1.docker.io`, `snapshot.debian.org`, `download.docker.com`, `nodejs.org`, `registry.npmjs.org`, `downloads.rclone.org`, `storage.googleapis.com`/Bazel mirrors (LiteRT-LM build).

## Summary for the owner

| # | Command | Host-wide? | Needed when |
|---|---|---|---|
| 1 | Docker + buildx install, `usermod -aG docker <user>` | yes (docker group = root) | always |
| 2 | `tonistiigi/binfmt … --install arm64` | **yes, affects all users** | x86_64 host only |
| 3 | `apt-get install qemu-system-arm qemu-utils qemu-efi-aarch64` | packages only | VM boot |
| 3b | `usermod -aG kvm <user>` | minor | aarch64 host only |
| 4 | `apt-get install git tmux` | packages only | if missing |
