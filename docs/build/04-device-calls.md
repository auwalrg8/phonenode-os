# Phone calls and SMS on the S20+ (y2s): feasibility (T4.5)

Research only (Lead decision 2027-01-02). Nothing here is planned work. The kernel facts were read from our pinned source and `.config`. Statements about other projects come from the sources listed at the end; where a search found nothing, this note says so and does not guess.

## Verdict

**Not feasible with open software on this phone.**
- No open-source stack speaks the S20+ modem's protocol.
- The only known way to get calls and SMS is to run Samsung's own Android modem userspace (the CP boot daemon plus `libsec-ril`) in a container under Linux, Halium-style, and bridge it to oFono.
- Even then, voice in most networks now needs **VoLTE**, which on this phone lives in Samsung's Android IMS stack and not in the RIL. VoLTE is the hardest part.

Recommendation: drop calls from PhoneNode OS scope for now. If the owner wants messaging or voice on the node, use VoIP/SIP or Matrix apps over Wi-Fi, or a USB LTE modem that ModemManager supports, for SMS and data. Revisit if a Halium-based project ever ships working Exynos 990 telephony.

## The hardware and what our kernel already has

| | y2s, from source at pin `0d6cd86ea14b` |
|---|---|
| Modem | External **Exynos Modem 5123** (Samsung "Shannon" baseband), `CONFIG_SEC_MODEM_S5100=y`. y2s DTs include `exynos9830-universal9830-cp-s5123-sipc.dtsi` |
| Link | PCIe (`CONFIG_LINK_DEVICE_PCIE=y`, S2MPU), modem boot over SPI (`CONFIG_BOOT_DEVICE_SPI=y`) |
| Driver | Samsung `cpif` (`drivers/soc/samsung/cpif`, `CONFIG_EXYNOS_MODEM_IF=y`, `CONFIG_CP_PKTPROC_V2=y`) |
| Device nodes | `umts_boot0` (modem boot), `umts_ipc0/1` (Samsung IPC "SIPC" control channel used by the RIL), `umts_rfs0` (remote file system: the modem reads and writes its NV data through the AP), `umts_rcs*`, `umts_wfc*`, `umts_router`, `umts_dm0` (diagnostics), `rmnet0..7` + `multipdp` (packet data) |
| Binder | `CONFIG_ANDROID_BINDER_IPC=y`, `CONFIG_ANDROID_BINDERFS=y`, devices `binder,hwbinder,vndbinder` (what a Halium container needs) |
| Call audio | Samsung ABOX DSP (`CONFIG_SND_SOC_SAMSUNG_ABOX_V3=y`). Voice audio is routed between modem and codec by the vendor audio HAL |

So the kernel side is all there and built into our image already. Everything missing is userspace, and all of it is proprietary.

## What Android runs on top

- **CP boot daemon (`cbd`, vendor blob):** loads the modem firmware (`modem.bin`, from the stock firmware's CP package) through `umts_boot0`, then the modem's NV data is served over `umts_rfs0` by Samsung's vendor daemons (which binary does it on y2s is not checked here). **That service writes NV data to EFS.** Our rule is never to write EFS (decisions 2027-01-01), so any experiment would first need a read-only or copied EFS, and it is unknown whether the modem runs without persisting NV data.
- **`rild` + `libsec-ril.so` (vendor blobs):** speak Samsung IPC over `umts_ipc0` and expose the Android radio HAL over hwbinder.
- **IMS (VoLTE, VoWiFi, SMS over IMS):** Samsung's IMS service is part of the Android system and vendor images, tied to the Android telephony framework. The RIL alone gives circuit-switched calls and SMS only.
- **Audio HAL (vendor blob):** sets up the ABOX call path when a call starts.

## Open-source options checked

| Project | S20+ / Shannon? | Notes |
|---|---|---|
| **libsamsung-ipc** (Replicant) | **No** | Implements the Samsung IPC protocol for older devices: Galaxy S II/S III/Note/Note II/Galaxy Nexus/Tabs with Intel **XMM6260/XMM6262** modems. Nothing for Shannon or the 5123 turned up. It needs a RIL daemon or oFono with libsamsung-ipc support on top |
| **oFono** | Only via patches or Halium | Out-of-tree oFono patches for libsamsung-ipc existed (reportedly unmerged). The route that works on Android phones is oFono's **binder/RIL plugin** talking to the Android radio HAL, as Ubuntu Touch and Droidian do through Halium |
| **ModemManager** | **No** | Its "Samsung" plugin handles old Samsung USB AT-command modems. A search found nothing for the Samsung IPC/SIPC protocol, the `umts_ipc0` nodes or Shannon |
| **postmarketOS** (mainline) | **No** | The only Exynos Shannon entry found (Exynos 7870, Shannon 315) says the driver "does not work; the driver needs to be rewritten". The S20 5G (x1s) mainline page is a boot-level port (no modem). Those pages are community wikis of unknown date |
| **Halium ports** (Ubuntu Touch, Droidian) | Not for the S20 | No S20 (Exynos 990) port with telephony was found. The nearest precedent is a Halium 11 Galaxy S7 (Exynos 8890) Ubuntu Touch port reporting calls and SMS working (SIM 2: 2G only). That shows the container-plus-vendor-blobs approach can work on Exynos with effort |
| Shannon reverse engineering | Research tools only | Security research has emulated and analysed Shannon firmware; none of it is a usable Linux telephony stack |

## The one realistic path, and its cost

**Halium-style container.**
1. Run the S20+'s own Android vendor userspace in an LXC container on PhoneNode OS: servicemanager/hwservicemanager, `cbd`, `rild` with `libsec-ril`, the audio HAL. It would come from the owner's stock firmware, extracted like the Wi-Fi firmware (T4.3), and never be distributed.
2. Run oFono with the binder plugin on the host.
3. Add a UI (phone and SMS apps) to the kiosk.

What it would take:
- **Android 13 vendor image vs 4.19 kernel:** the vendor blobs come from the same One UI build as the kernel's Android version, so they should run. But they expect Android's init, property service, SELinux contexts and file layout. That's the bulk of a Halium port: weeks of work, done blind without a serial console.
- **EFS:** `cbd` and the RFS channel persist NV data to EFS. This conflicts with the never-write-EFS rule until someone shows a safe copy-on-write setup. **Risk: losing the IMEI, which is unrecoverable.**
- **VoLTE:** where 2G/3G is shut down, voice calls need VoLTE. The phone's CSC is XSP (Singapore), where all operators ended 3G by 2024 and non-VoLTE phones can no longer make calls, emergency calls included. Samsung's IMS stack is an Android system app and framework, not part of the RIL, and no Halium port reuses it. So even a working RIL likely gives **SMS and mobile data, but no voice** on those networks.
- **Audio:** call audio needs the vendor audio HAL driving ABOX during a call; another blob to run and bridge (pulseaudio-modules-droid in Halium ports).
- **Emergency calls** can't be guaranteed by such a stack. A phone that looks like it can call but can't reach emergency services is a safety problem. If we ever ship telephony, say this plainly to users.

**Estimate:** a multi-month side project with a high chance of ending at "SMS and data only". It doesn't fit PhoneNode OS's goal (umbrelOS as a server OS on the phone).

## Alternatives that do work

- **Voice and messaging over IP:** SIP (e.g. a SIP app or Asterisk in the umbrelOS app store) or Matrix/Signal-style apps over Wi-Fi.
- **USB LTE modem:** a ModemManager-supported USB LTE stick or hat, on the same USB-C PD hub as the SSD, gives SMS and mobile data with open drivers (QMI/MBIM). It adds power draw and a device on the hub.
- **Keep a second phone** for calls. The S20+ is a server.

## Sources

- Replicant, libsamsung-ipc: <https://redmine.replicant.us/projects/replicant/wiki/Libsamsung-ipc>, <https://redmine.replicant.us/projects/replicant/wiki/Samsung-ipc>, boot notes <https://redmine.replicant.us/projects/replicant/wiki/XMMBoot.txt>
- postmarketOS: Exynos 7870 page <https://wiki.postmarketos.org/wiki/Samsung_Exynos_7870_Octa>, Galaxy S20 5G (x1s) <https://wiki.postmarketos.org/wiki/Samsung_Galaxy_S20_5G_(samsung-x1s)>, libsamsung-ipc/oFono note <https://gitlab.com/postmarketOS/pmbootstrap/-/issues/598>
- Halium: <https://www.wikipedia.org/wiki/Halium>. Ubuntu Touch Galaxy S7 Exynos call for testing: <https://forums.ubports.com/post/66356>
- ModemManager supported devices: <https://www.freedesktop.org/projects/modem-manager/SupportedDevices/>
- Singapore 3G closure and VoLTE: <https://www.datacenterdynamics.com/en/news/singaporean-mnos-poised-to-fully-retire-3g-services-by-end-of-july-2024/>, <https://www.tuvsud.com/en-gb/resource-centre/blogs/uk/global-market-access-blog/authority-in-singapore-to-end-acceptance-of-3g-only-mobile-terminals-and-non-volte-phones>, <https://intercom.help/myrepublicsg/en/articles/8956047-cessation-of-3g-services>
- Kernel: LineageOS `android_kernel_samsung_universal9830` `0d6cd86ea14b`: `drivers/soc/samsung/cpif`, `arch/arm64/boot/dts/exynos/exynos9830-universal9830-cp-s5123-sipc.dtsi`, our build `.config`
