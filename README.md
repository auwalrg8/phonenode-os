# PhoneNode OS

**umbrelOS on an Android phone, as the phone's main operating system.**

PhoneNode OS is a public, noncommercial experiment: take a spare Android phone with an unlocked bootloader, wipe Android, and boot [umbrelOS](https://github.com/getumbrel/umbrel) on it, with the same UI, app store and Bitcoin node apps you get on an Umbrel Home or a Raspberry Pi. The end goal is a one-step flash.

> **Status (2027-01-02):** M2 done: our phone build of umbrelOS boots in QEMU with an external kernel, the way a phone hands over, and passes all 7 checks (setup, an app, reboot, storage). Next: M3, the first boot on the Galaxy S20+. Its kernel is built and the first test image is ready. Nothing boots on a phone yet. Follow along in [docs/progress/](docs/progress/). Decisions are in [docs/decisions.md](docs/decisions.md).

> **Not affiliated with Umbrel.** umbrelOS is developed by Umbrel, Inc. and licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE). PhoneNode OS is an independent community port. "Umbrel" and "umbrelOS" are used here only to describe what this project runs. See [NOTICE.md](NOTICE.md).

## Why

Old phones are small ARM computers with a built-in battery backup, Wi-Fi and USB, and most of them end up in drawers. umbrelOS already runs on arm64 (Raspberry Pi and generic arm64). The missing piece is the bottom layer: a kernel, device tree and boot image that let a phone boot it.

## How it works

```
┌──────────────────────────────────────────────┐
│  umbrelOS apps (Bitcoin Node, Lightning, …)  │  unchanged, Docker
├──────────────────────────────────────────────┤
│  umbreld + umbrelOS web UI                   │  unchanged, from upstream
├──────────────────────────────────────────────┤
│  umbrelOS Debian rootfs (arm64)              │  upstream build, "-phone" variant
├──────────────────────────────────────────────┤
│  Phone kernel + device tree + boot.img       │  ← PhoneNode OS work
├──────────────────────────────────────────────┤
│  Phone hardware (Samsung test device)        │
└──────────────────────────────────────────────┘
```

Details: [docs/architecture.md](docs/architecture.md).

## Roadmap

| # | Milestone | Status |
|---|---|---|
| M0 | Repo, docs, licensing, coordination | done |
| M1 | Build stock arm64 umbrelOS from source, boot in QEMU | done ([screenshot](docs/build/01-t14-umbrelos-ui.png)) |
| M2 | "-phone" build variant with a swappable kernel, boots in QEMU | done (7/7 checks) |
| M3 | Boot on the Galaxy S20+ (test boot via recovery partition, umbrelOS on microSD) | feasibility done; **S20+ kernel built** with all umbrelOS/Docker requirements |
| M4 | Usable node: Wi-Fi, USB-OTG SSD, Bitcoin Node syncing | planned |
| M5 | One-step flash + release images | planned |

Full plan: [docs/milestones.md](docs/milestones.md).

## Repository layout

| Path | What |
|---|---|
| `upstream/umbrel/` | umbrelOS source (git submodule, pinned commit) |
| `os/` | PhoneNode OS build changes on top of umbrelOS (phone variant) |
| `device/` | Device-specific kernel config, device trees, boot image tooling |
| `scripts/` | Build, QEMU and flashing scripts |
| `docs/` | Architecture, build guides, hardware notes, progress log |
| `social/x/` | Drafts of public progress posts |

## Getting the source

```bash
git clone --recurse-submodules https://github.com/auwalrg8/phonenode-os.git
cd phonenode-os
```

Build instructions will land in [docs/build/](docs/build/) as each milestone works.

## Hardware reality check

- **Storage:** the full Bitcoin blockchain is far larger than phone storage. A real node needs an external SSD over USB-OTG. A pruned node may fit internally.
- **Kernel support:** Docker needs cgroups, namespaces, overlayfs and netfilter in the kernel. Many phone kernels lack these, and Samsung Exynos mainline support is limited.
- **Flashing:** Samsung phones use Download mode (Odin/Heimdall), not `fastboot`.
- **Battery:** charging 24/7 can swell lithium batteries, so charge limiting is required.

## Contributing

Phone Linux, postmarketOS, Bitcoin and umbrelOS people are very welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

PolyForm Noncommercial 1.0.0, the same as umbrelOS. See [LICENSE](LICENSE), [NOTICE.md](NOTICE.md) and [docs/licensing.md](docs/licensing.md).
