# 2027-01-01: M1: stock arm64 umbrelOS, built from source, boots to its web UI in QEMU

**Goal:** build upstream umbrelOS for generic arm64 from the pinned source, boot it in an emulator and reach the web UI.
**Result:** ✅ worked. The "install one app" check is carried over to M2 (see below).

## What was done
- Source: `upstream/umbrel` pinned at 661230d1d43a04e73f9d3a611b590e7a518d344f. umbrelOS 2.1.1.
- Build host: an isolated x86 KVM VM on the shared test server (`scripts/os-kvm-builder.sh`), so no host-wide binfmt change. Build script: `scripts/os-build-arm64.sh --allow-binfmt-install --rugix-sudo` (both apply inside the VM only).
- T1.3 build: 2027-01-01 13:57Z → ~21:00Z, about 7 h cold on 8 vCPU. Slowest parts: Dawn and the LiteRT-LM Bazel build.
  - `umbrelos-arm64.img`: 9,934,209,024 bytes, sha256 `782ccebced03800c28495f54347d886cc6515fd42d004efb5262c84b93b64a80`
  - `.update` bundle (4.7 GiB) and `.update.hash` in the same directory. All three pass `sha256sum -c`.
  - Artifacts stay on the server and are not published.
- T1.4 boot: QEMU TCG, 4 vCPU, 4 GiB, `-cpu max`, multi-threaded TCG. UEFI (AAVMF) → GRUB with the Rugix grubenv → Debian → `umbrel login:` on serial. HTTP 200 on 127.0.0.1:8080 about 2 minutes after start (between 1:35 and 2:09).
- Proof it is umbreld and not static files: `GET /trpc/system.version` → `{"version":"2.1.1","name":"umbrelOS 2.1.1"}`.
- Commits: f8c70ea (Rugix sudo fix + T1.3 record), 8db6bee (T1.4 record + screenshot). Full record: [docs/build/01-umbrelos-arm64-qemu.md](../build/01-umbrelos-arm64-qemu.md).

## What broke / what we learned
- The shared server runs ~50 Android (redroid) containers that depend on the host's arm64 binfmt handlers. Upstream's build would replace them. Building inside our own VM avoided that.
- Upstream `build.sh` assumes a root user locally: Rugix Bakery's outputs are root-owned and the final `mv` fails otherwise, after 7 hours. Fixed with `--rugix-sudo` (VM only), and a non-root run without it now fails in preflight, not at the end.
- The optional ssh2 native crypto binding doesn't compile against the bundled Node; upstream falls back to the JS implementation. Not blocking.

## Next
- M2: real `-phone` build (stand-in kernel), SD image, initramfs size check against the S20+ recovery budget (23,367,680 bytes), direct-kernel QEMU boot.
- Carried over: install one app to prove Docker works. It will run on the `-phone` build in QEMU (the image that matters) instead of the stock one.
- The owner: S20+ checklist in [docs/build/03-owner-checklist.md](../build/03-owner-checklist.md).

## Evidence
- Screenshot: [docs/build/01-t14-umbrelos-ui.png](../build/01-t14-umbrelos-ui.png) (upstream's onboarding screen; onboarding not clicked through, no account created)

## Post
- X post draft: `social/x/2027-01-01-m1-umbrelos-boots.md` · link once posted:
