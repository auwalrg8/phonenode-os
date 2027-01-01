# umbrelos-base-phone: the PhoneNode OS replacement for upstream's
# `umbrelos-base` stage (docs/build/02-phone-variant.md, section 2).
#
# Upstream's final stage is `FROM umbrelos-base${BASE_VARIANT} AS umbrelos`.
# We build it with BASE_VARIANT=-phone and hand BuildKit this image as the
# named context `umbrelos-base-phone` (os/phone/docker-bake.hcl). Upstream's
# Dockerfile is not modified.
#
# Same Debian base, apt snapshot and build-steps as upstream, minus the generic
# hardware layer (Debian kernel + headers, firmware, ZFS DKMS). Adds the device
# kernel's modules (may be empty) and creates the initramfs that upstream's
# final `update-initramfs -u -k all` then refreshes.
#
# Named contexts (supplied by the bake file):
#   upstream-os    upstream/umbrel/packages/os   (build-steps/)
#   device-kernel  device kernel export: lib/modules/<kver>/ (may be empty),
#                  boot/config-<kver>, KERNEL_VERSION, optional initramfs-modules
#   phone-overlay  os/phone/overlay
#
# Pins: the build script reads these from upstream's umbrelos.Dockerfile and
# passes them in, so this file never carries its own copy. No defaults on
# purpose: a build without them fails instead of drifting.

ARG DEBIAN_VERSION
ARG DEBIAN_IMAGE_SNAPSHOT_DATE
ARG DEBIAN_IMAGE_DIGEST

FROM debian:${DEBIAN_VERSION}-${DEBIAN_IMAGE_SNAPSHOT_DATE}@${DEBIAN_IMAGE_DIGEST}

ARG SOURCE_DATE_EPOCH
ARG APT_SNAPSHOT_DATE

RUN test -n "${APT_SNAPSHOT_DATE}" && test -n "${SOURCE_DATE_EPOCH}"

COPY --from=upstream-os build-steps /build-steps
RUN /build-steps/initialize.sh "${APT_SNAPSHOT_DATE}"

# initramfs-tools: upstream's final stage runs `update-initramfs -u -k all`.
# kmod: depmod for the device modules. fdisk: sfdisk for the first-boot data
# partition grow (phonenode-grow-data.service).
RUN apt-get install --yes --no-install-recommends initramfs-tools kmod fdisk

# Phone overlay: initramfs config, USB gadget, NetworkManager connection,
# first-boot data grow. Paths don't overlap upstream's overlay, which the final
# stage copies on top later.
# USB_FUNCTION: ncm (default) or rndis (older Windows hosts), written to
# /etc/default/phonenode-usb-gadget.
ARG USB_FUNCTION=ncm
COPY --from=phone-overlay / /
RUN case "${USB_FUNCTION}" in ncm|rndis) ;; *) echo "bad USB_FUNCTION ${USB_FUNCTION}" >&2; exit 1 ;; esac && \
    sed -i "s/^USB_FUNCTION=.*/USB_FUNCTION=${USB_FUNCTION}/" /etc/default/phonenode-usb-gadget && \
    chmod 0600 /etc/NetworkManager/system-connections/phonenode-usb.nmconnection && \
    chmod 0755 /opt/phonenode/usb-gadget /opt/phonenode/grow-data && \
    systemctl enable phonenode-usb-gadget.service phonenode-grow-data.service

# Device kernel: modules (possibly none, e.g. the S20+ y2s kernel builds
# everything in), its config for mkinitramfs' compression check, and an
# optional list of modules to put in the initramfs (MODULES=list).
# Then create the initramfs with -c: upstream gets its first one from the
# kernel package's postinst, and its final `update-initramfs -u` only refreshes
# existing ones.
COPY --from=device-kernel / /tmp/device-kernel/
RUN set -eu; \
    kver="$(tr -d '[:space:]' < /tmp/device-kernel/KERNEL_VERSION)"; \
    test -n "${kver}"; \
    mkdir -p "/lib/modules/${kver}"; \
    if [ -d "/tmp/device-kernel/lib/modules/${kver}" ]; then \
        cp -a "/tmp/device-kernel/lib/modules/${kver}/." "/lib/modules/${kver}/"; \
    fi; \
    if [ -f "/tmp/device-kernel/boot/config-${kver}" ]; then \
        install -m 0644 "/tmp/device-kernel/boot/config-${kver}" "/boot/config-${kver}"; \
    fi; \
    if [ -f /tmp/device-kernel/initramfs-modules ]; then \
        cat /tmp/device-kernel/initramfs-modules >> /etc/initramfs-tools/modules; \
    fi; \
    depmod "${kver}"; \
    echo "${kver}" > /etc/phonenode-kernel-version; \
    rm -rf /tmp/device-kernel; \
    update-initramfs -c -k "${kver}"; \
    test -s "/boot/initrd.img-${kver}"

RUN rm -rf /build-steps
