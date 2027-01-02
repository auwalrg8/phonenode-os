# S20+ (y2s) display, touch and kiosk on the 4.19 kernel (T3.13)

Goal (milestone M2b): umbrelOS full screen on the phone's own display (kiosk: X server, full-screen browser, touch, on-screen keyboard), proven first on the virtual phone (T2.10/T2.11). The real S20+ step should then be one simple step. Everything below was read from the kernel source at our pin (LineageOS `android_kernel_samsung_universal9830` `0d6cd86ea14b`) and our build's `.config`. Nothing here has run on the phone yet; the last section lists what the first real boot must confirm.

## Summary

| Question | Answer on y2s with our 4.19 kernel |
|---|---|
| DRM/KMS? | **No.** `CONFIG_DRM` is off, and no 4.19 driver offers DRM for the Exynos 990 display. wlroots (cage, phoc, sway) and current Weston can't run |
| What the display is | Samsung's **DECON fbdev** driver `drivers/video/fbdev/exynos/dpu30` (`CONFIG_EXYNOS_DPU30`), panel S6E3HAB (`CONFIG_EXYNOS_DECON_LCD_S6E3HAB`), MIPI **command mode** |
| Needs Android userspace? | **No** HWC, gralloc or sync fences needed for the plain fbdev path: `FBIOBLANK` + `mmap` + `FBIOPAN_DISPLAY`. But nothing appears until userspace makes those calls |
| simple-framebuffer from the bootloader? | **Not usable.** No `simple-framebuffer` node in the y2s DT. The bootloader's splash survives only through DECON's `fb_handover` reserved memory, and the stock S-LK leaves the DECON trigger unset, so CPU writes to that memory would never reach a command-mode panel |
| Backlight | `/sys/class/backlight/panel` (Samsung panel_bl, UI range 0–255; HBM above). Panel power follows `FBIOBLANK` |
| Touch | `sec_touchscreen` (`CONFIG_TOUCHSCREEN_SEC_TS_Y79A`, firmware built into the kernel): standard evdev **multitouch type B** with slots and `INPUT_PROP_DIRECT`. libinput treats it as a normal touchscreen |
| GPU | Software only. Mali-G77 (Valhall) runs Arm's kbase r38p1 here, whose userspace is Android's closed blob. Panfrost needs a mainline kernel |
| Kernel changes | fbcon **off** (it would have crashed the phone), and one patch so `FBIOPAN_DISPLAY` uses the right pixel order. Built, exported, Test boot images rebuilt |
| Recommended stack | **Xorg + xf86-video-fbdev (ShadowFB) + libinput + Chromium `--kiosk`**, the same on the virtual phone, plus a y2s-only **display refresher** that turns X damage into `FBIOPAN_DISPLAY` |

## What DECON offers a non-Android client

Read from `decon_core.c` and `decon_dsi.c`:

- **One framebuffer per DECON.** y2s enables three: `decon_f` (19050000, the panel), `decon_s` (DisplayPort) and `decon_t` (writeback). Each calls `register_framebuffer()`. The panel is usually `fb0`, but `decon_f` can defer its probe behind dsim/panel, so the number is not guaranteed. Our udev rule gives it a stable name, `/dev/fb-panel`.
- **Geometry:** 1440×3200, 32 bpp, `yres_virtual` = 6400 (two buffers), XRGB8888 per `decon_check_var()` (red at bit 16, i.e. bytes B,G,R,A in memory).
- **Memory:** `decon_fb_alloc_memory()` allocates the buffer from the ion system heap and maps it into the DPU's IOMMU. `fb_mmap` is `dma_buf_mmap()` with write-combine, so **mmap works**. The kernel mapping is dropped after probe (`screen_base = NULL`), and `fb_read`/`fb_write` are stubs that return 0. **Use mmap only.**
- **State after probe is INIT.** With `CONFIG_EXYNOS_COMMON_PANEL`, `decon_initial_display()` leaves the panel as the bootloader set it and stops. `decon_pan_display()` returns early in INIT or OFF ("UNBLANK missed"). So a client must `FBIOBLANK FB_BLANK_UNBLANK` once; that runs `decon_enable()`.
- **Command-mode panel:** the panel only shows a new frame when DECON is triggered. For fbdev that is `FBIOPAN_DISPLAY`: it programs the DPP channel with the fb address, requests a shadow update, starts DECON and waits for the vsync (so a pan blocks up to one frame). **Without a pan, pixels written to the buffer never reach the panel.** Xorg's fbdev driver never pans.
- **Closing the last fd powers the display off** (`decon_release()` calls `decon_disable()`). One process has to keep the fb open for the whole session.
- **Blanking:** `FB_BLANK_UNBLANK` and `FB_BLANK_POWERDOWN`/`NORMAL` work. `VSYNC_SUSPEND` and `HSYNC_SUSPEND` return `-EINVAL`. X DPMS Standby and Suspend map to those two, so the kiosk uses only On and Off.
- **Android's path** is the `S3CFB_WIN_CONFIG` ioctl with dma-buf fds and fences (HWC). We don't use it.

## Kernel changes (done)

### 1. Framebuffer console off on y2s

`CONFIG_VT` + `CONFIG_FRAMEBUFFER_CONSOLE` came from our common bring-up tier (the stock config has no VT). On DECON, fbcon binds to the framebuffer as soon as it registers and then draws through `fb_imageblit`, which `decon_fb_ops` does not set (NULL), and through `cfb_fillrect` on a NULL `screen_base`. The first character would oops, and with `CONFIG_PANIC_ON_OOPS=y` the phone reboots. **Test boot 0 and Test boot 1 as first built would have died at DECON probe.**

Fix: `device/samsung-y2s/y2s-phonenode.config` now has `# CONFIG_FRAMEBUFFER_CONSOLE is not set` (required tier). VT stays, with the dummy console, so X can own tty7. Boot messages still go to pstore (`PSTORE_CONSOLE`) and, in Test boot 0, to the USB link. The common fragment keeps fbcon for devices with a normal framebuffer. The only config differences from the previous build: fbcon and its fonts, and `VT_HW_CONSOLE_BINDING`.

### 2. Patch: pan in the pixel order fbdev reports

`decon_pan_display()` programmed `DECON_PIXEL_FORMAT_RGBA_8888` (IDMA ABGR8888, bytes R,G,B,A), while `decon_check_var()` tells clients XRGB (bytes B,G,R,A), and `decon_initial_display()` uses `BGRA_8888` (IDMA ARGB8888) for the same buffer. Any fbdev client would have shown red and blue swapped. `device/samsung-y2s/kernel-patches/0001-dpu30-pan-display-pixel-order.patch` changes that one line (GPL-2.0, like the kernel).

`scripts/device-build-kernel.sh` now applies `device/samsung-y2s/kernel-patches/*.patch` in name order on a clean checkout of the pin before every build. It writes `.scmversion`, so `uname -r` shows the patch set (`-p` + the first 8 hex of the SHA-256 over the patches). It also copies the patches into the artifacts dir and lists them in the manifest. `export` refuses a tree whose patches no longer match.

### Build and export (2027-01-02)

| | |
|---|---|
| Artifacts | `~/phonenode/device/artifacts/20270102T095223Z-0d6cd86ea14b`, phonenode repo `f7f2dd2` |
| kernel_release | `4.19.325-cip126-st10-phonenode-g0d6cd86ea14b-p0d90e4a7` |
| Image | 43 354 128 bytes, SHA-256 `21c45dabf60bfa1730da22c361ffc3d117613b1bcb01a3f0d709bbadfa60a097` |
| kconfig check | all required options met, LTO on. The only expected merge warning is the common fragment's fbcon request |
| Export for OS-Build | `~/phonenode/device/artifacts/device-kernel-y2s-20270102T095544Z` (USB_FUNCTION rndis, 738 built-ins) |
| Test boot 0 image | `~/phonenode/device/artifacts/recovery-20270102T095703Z/phonenode-recovery.img`, 69 009 408 bytes, SHA-256 `95912d41f46e6ede08482b1efb9a2733041bbac7029b5458b233d4d36759b94b`, same debug initramfs as before (`05cb539c…`), AVB verify OK |

The old Test boot 0 and Test boot 1 images (`76d7f0d0…`, `acbf49e8…`) contain the fbcon kernel. **Don't flash them.** The owner checklist now points at the new image. Test boot 1 needs OS-Build's y2s initrd rebuilt for the new kernel release; it gets a new image and hashes after that.

## Recommended path: Xorg fbdev kiosk + display refresher

Agreed with OS-Build (T2.11, os-build `20c9a83`, `6f1d2ce`). The stack is the same on the virtual phone and on y2s:

- **Xorg** with `xserver-xorg-video-fbdev` on `$FBDEV`, ShadowFB on, AutoAddGPU/AutoBindGPU off. It runs rootless as `phonenode-kiosk` (video group) in a logind session on tty7, with libinput for touch.
- **Chromium `--kiosk`** (X11, software compositing, no GPU flags) on `http://localhost`, `--force-device-scale-factor` 3.5 on 1440 px (411 CSS px wide, the S20+'s own Android DPR).
- **On-screen keyboard:** OS-Build's Chromium extension (insertText on focus; no AT-SPI).
- **DPMS:** `StandbyTime`/`SuspendTime` 0, `xset +dpms dpms 0 0 $KIOSK_BLANK_AFTER`. Only On and Off reach DECON; touch wakes the screen.
- **On the virtual phone:** virtio-gpu with `DRM_FBDEV_EMULATION` gives `/dev/fb0`, and the same fbdev driver runs there (never modesetting/glamor). That way the virtual phone tests the path the phone has.

What y2s adds, in `device/samsung-y2s/overlay/`:

| File | Does |
|---|---|
| `etc/udev/rules.d/70-phonenode-fb-panel.rules` | `/dev/fb-panel` → the fb of `19050000.decon_f` |
| `etc/phonenode/display.conf` | `FBDEV=/dev/fb-panel`. Read by the kiosk (Xorg `Option "fbdev"`) and by the refresher. Without the file both use `/dev/fb0` |
| `usr/lib/phonenode/display-refresh` | The **display refresher**. The kiosk session starts it after Xorg if it exists (DISPLAY, XAUTHORITY set; restarted 1 s after any exit). It holds the fb open, unblanks once, and pans on X damage (XDamage on the root window, at most 60 pans/s, plus one trailing pan 100 ms after a burst). It polls DPMS once a second: no pans while Off, one pan when it turns On. Python standard library + libX11/libXdamage/libXext via ctypes, no build step |

Why damage-driven: Xorg flushes its ShadowFB copy into the framebuffer in its block handler before it sends events to clients, so when the damage event arrives the pixels are already in the buffer. The trailing pan covers anything drawn during a pan. An idle screen costs no pans at all, so DECON can drop into its hibernation mode.

`scripts/device-test-display-refresh.sh` runs the refresher against a real Xorg (dummy driver) in a Debian trixie container, with the ioctls replaced by log lines (`PHONENODE_FB_DRYRUN=1`).
- **First run, no DPMS.** Xorg only offers DPMS when the video driver has a DPMS hook, and dummy has none. The first run checks:
  - it starts, unblanks and pans once;
  - it stays idle without damage and pans after damage;
  - a burst of drawing stays under 60 pans/s;
  - it falls back to "always on" when there is no DPMS.
- **Second run, stand-in libXext.** It uses a small libXext built in the container and found first through `LD_LIBRARY_PATH`. Its `DPMSInfo` reads the level and state from a file. This run checks:
  - no pans while Off, even with damage, and a pan when On again;
  - Standby also counts as off;
  - DPMS disabled counts as on, whatever the level.
- **Both runs:** the refresher exits when X goes away.

Result 2027-01-02 (phonenode-os beb9d03): **17 passed, 0 failed**. The production code isn't changed for the test.

The stand-in replaces only the DPMS query. The end-to-end path is covered by OS-Build's kiosk on Xorg fbdev (virtual phone) and then the device. On that path, `xset dpms force off` leads Xorg fbdev to call `FBIOBLANK` POWERDOWN, `DPMSInfo` reports Off, and the refresher stops panning.

**Virtual phone, 2027-01-02** (run by OS-Build). Setup: arm64 TCG, virtio-gpu 720×1600; the refresher ran as `phonenode-kiosk` with the kiosk's `DISPLAY` and `XAUTHORITY`, and `FBDEV=/dev/fb0`.
- It started, reporting `/dev/fb0: 720x1600, 32 bpp`.
- After `xset dpms force off` it logged "display off (DPMS)". After `force on` it logged "display on again (DPMS)". The kiosk picture stayed correct, and blank-and-wake on tap still worked afterwards.
- In the first run, every pan failed with `FBIOPAN_DISPLAY failed: [Errno 16] Device or resource busy`. This came from virtio-gpu's DRM fbdev emulation, which refuses pans while Xorg holds the DRM card. Xorg had opened card0 while probing for devices. The refresher logged each failure and kept running.
- With a test-only udev rule that took card0 off the seat, the second run had no `EBUSY`.
- DECON has no DRM, so this shouldn't happen on y2s. The device check below still looks for it.

### Performance estimate (software rendering)

- **Pixels:** 1440×3200 = 4.6 Mpx, 18.4 MB per frame. DECON scanning that out at 60 Hz reads ~1.1 GB/s, which is trivial for LPDDR5.
- **CPU per frame:**
  - ShadowFB copies only damaged rectangles, into write-combined memory. A full-screen copy is ~18 MB at a few GB/s: roughly 5–10 ms on one big core.
  - Chromium's software raster is tiled and cached, so scrolling mostly recomposites. A full-screen software composite at this size is ~10–20 ms on the Exynos 990's big cores (2× M5 at 2.73 GHz, 2× A76 at 2.5 GHz).
  - A pan waits for the next vsync.
- **Expected feel:**
  - static pages and forms: instant, no cost while idle;
  - full-screen scrolling and transitions: roughly **20–40 fps**;
  - heavy CSS animation, blur or video: choppy.
  - Good enough for umbrelOS's dashboard, settings and app store; not for video.
- **If it's too slow**, in order:
  1. reduce motion in the kiosk;
  2. a lower Chromium scale (fewer CSS effects, same device pixels);
  3. render at 720×1600 and let the DPP scale up in hardware (a further DECON patch: `src` ≠ `dst` in the pan config; the panel also supports FHD+/HD+ modes through `CONFIG_PANEL_DISPLAY_MODE`).
- The first numbers will come from the device.

## Fallbacks

1. **DRM shim over DECON (kernel work).** A small 4.19 DRM driver (simple display pipe + CMA GEM dumb buffers) whose page flip copies into the DECON buffer and pans. This would let wlroots/cage with the pixman renderer run unchanged. Cost: a new out-of-tree driver in our patch set, plus enabling DRM in a vendor tree. Only worth it if the X path hits a wall.
2. **The HWC ioctl path** (`S3CFB_WIN_CONFIG` with ion dma-bufs) from a custom presenter would allow zero-copy flips and hardware scaling. It's Android-specific and needs fences; not needed for a kiosk.
3. **Mainline + simpledrm + uniLoader** (phase 2): the community S20 mainline boots with a `simple-framebuffer` at `0xf1000000` only through the uniLoader shim, because S-LK leaves the DECON trigger unset. There's no UFS, PMIC or Wi-Fi there yet (docs/build/03-device.md). That's long-term.
4. **Headless:** if the display misbehaves, umbrelOS still works from the PC browser over the USB link (Test boot 1 path). The kiosk is an addition, not a dependency.

## What the first real boot must confirm

- `ls -l /dev/fb-panel /sys/class/graphics/fb*/device` and `cat /sys/class/graphics/fb*/name`: which fb is `decon_f`, and that the symlink exists.
- dmesg: `decon-0 UNBLANK`, no `UNBLANK missed`, no `wait_for_update_timeout`.
- The kiosk shows umbrelOS with the right colours (red is red: checks the patch).
- Touch: `libinput list-devices` shows `sec_touchscreen` as a touchscreen, and taps land where touched (no rotation or scaling needed: touch max_x/max_y vs 1440×3200).
- Blank after the DPMS timeout, wake on touch, and the picture comes back.
- The refresher's journal has no `FBIOPAN_DISPLAY failed` lines, in particular no `EBUSY` (it came up on the virtual phone from DRM fbdev emulation; DECON shouldn't return it).
- Brightness: `/sys/class/backlight/panel/{brightness,max_brightness}`.
- The panel's `fb_handover` reserved memory (`/proc/device-tree/reserved-memory`): whether the bootloader passes it (only affects the splash until the first unblank).
