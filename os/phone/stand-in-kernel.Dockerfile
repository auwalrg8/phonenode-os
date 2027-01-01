# Stand-in "device kernel" for the M2 QEMU test (docs/build/02-phone-variant.md,
# section 3). Exports Debian's arm64 kernel in the same `device-kernel/` layout
# the real phone kernel export uses, so the -phone build path is exercised with
# a kernel that is NOT installed in the rootfs:
#
#   vmlinuz                 kernel for qemu -kernel (QEMU unpacks gzip)
#   lib/modules/<kver>/     modules + modules.dep
#   boot/config-<kver>      kernel config
#   KERNEL_VERSION          <kver>
#   initramfs-modules       virtio disk/net + ext4, so the initramfs can find root in QEMU
#
# Built by scripts/os-build-phone.sh --stand-in-kernel (linux/arm64, output type=local).
# Pins are passed in from upstream's umbrelos.Dockerfile, like the phone base.

ARG DEBIAN_VERSION
ARG DEBIAN_IMAGE_SNAPSHOT_DATE
ARG DEBIAN_IMAGE_DIGEST

FROM debian:${DEBIAN_VERSION}-${DEBIAN_IMAGE_SNAPSHOT_DATE}@${DEBIAN_IMAGE_DIGEST} AS kernel

ARG APT_SNAPSHOT_DATE
RUN test -n "${APT_SNAPSHOT_DATE}"

COPY --from=upstream-os build-steps /build-steps
RUN /build-steps/initialize.sh "${APT_SNAPSHOT_DATE}"

# initramfs-tools explicitly: newer kernels pull dracut on arm64 otherwise.
RUN apt-get install --yes --no-install-recommends linux-image-arm64 initramfs-tools kmod

RUN set -eu; \
    kver="$(ls /lib/modules | sort -V | tail -n 1)"; \
    mkdir -p /export/lib/modules /export/boot; \
    cp -L "/boot/vmlinuz-${kver}" /export/vmlinuz; \
    cp -a "/lib/modules/${kver}" /export/lib/modules/; \
    cp "/boot/config-${kver}" /export/boot/; \
    echo "${kver}" > /export/KERNEL_VERSION; \
    for m in virtio_pci virtio_blk virtio_net virtio_rng ext4 crc32c_generic; do \
        if modinfo -k "${kver}" "${m}" > /dev/null 2>&1; then echo "${m}"; fi; \
    done > /export/initramfs-modules; \
    cat /export/KERNEL_VERSION /export/initramfs-modules

FROM scratch AS export
COPY --from=kernel /export/ /
