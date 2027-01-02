# y2s kernel patches

Applied in file-name order by `scripts/device-build-kernel.sh` on top of the
pinned LineageOS `android_kernel_samsung_universal9830` commit, before every
build. The build names the result in `uname -r` (`-p<hash>`, from these files)
so a patched kernel can't pass for a plain one.

These patches change Linux kernel source, so they are licensed **GPL-2.0**
like the kernel, not under the licence of the rest of this repository.

| Patch | Why |
|---|---|
| `0001-dpu30-pan-display-pixel-order.patch` | `FBIOPAN_DISPLAY` swapped red and blue for fbdev clients (T3.13, docs/build/03-device-display.md) |
| `0002-f_ncm-os-descriptors.patch` | `f_ncm` had half of the MS OS descriptor support: `os_desc/use=1` oopsed in `ncm_bind` and there was no `interface.ncm` for the `WINNCM` ID Windows 10 needs (T3.12) |

Keep patches small, one fix each, with the reason in the header.
