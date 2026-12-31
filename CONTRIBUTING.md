# Contributing to PhoneNode OS

Thanks for your interest. This is an early experiment, so the most useful contributions right now are:

- **Device knowledge:** mainline / postmarketOS support for Samsung phones, kernel configs, device trees, Heimdall flashing.
- **umbrelOS internals:** how the build, umbreld and the update system (rugix / mender) can work on a phone.
- **Testing:** reproducing builds and reporting exactly what happened.

## Ground rules

1. **Noncommercial.** Everything here is under the PolyForm Noncommercial License 1.0.0 (see [LICENSE](LICENSE)). By contributing you agree your contribution is licensed the same way.
2. **Don't edit `upstream/umbrel/`.** It is a pinned copy of umbrelOS. Put changes in `os/` as patches, overlays or extra build stages.
3. **Reproducible or it didn't happen.** Include exact commands, versions, logs and the commit you tested.
4. **No secrets** in issues, PRs or logs. Redact IPs, keys and passwords.

## Commits

We use [Conventional Commits](https://www.conventionalcommits.org/):

```
feat(os): add -phone base variant without generic kernel
fix(device): enable CONFIG_OVERLAY_FS for docker
docs(progress): M1 stock arm64 umbrelOS boots in QEMU
```

## Reporting a device

Open an issue with the model number (e.g. `SM-A505F`), the SoC (Exynos or Snapdragon), RAM and storage, bootloader state, and whether postmarketOS has a port for it.
