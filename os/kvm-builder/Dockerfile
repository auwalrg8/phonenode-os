# QEMU tooling image for scripts/os-kvm-builder.sh.
#
# Runs our VMs on a shared host without installing anything on it:
#   - the isolated x86_64 KVM build VM (qemu-system-x86),
#   - the arm64 TCG boot test of the built image (qemu-system-aarch64 + AAVMF),
#   - cloud-init seed creation (cloud-localds) and disk handling (qemu-img).
#
# Build: scripts/os-kvm-builder.sh image
# TODO: pin the base by digest after the first pull and record it in
# docs/build/01-umbrelos-arm64-qemu.md.
FROM debian:trixie-slim

RUN apt-get update && \
    apt-get install --yes --no-install-recommends \
        qemu-system-x86 \
        qemu-system-arm \
        qemu-utils \
        qemu-efi-aarch64 \
        cloud-image-utils \
        ca-certificates \
        curl \
        openssh-client \
        iproute2 \
        util-linux \
        procps \
        bash && \
    rm -rf /var/lib/apt/lists/*

LABEL project="phonenode" \
      org.phonenode.owner="os-build" \
      org.phonenode.purpose="QEMU tooling for the PhoneNode OS build VM and arm64 boot test"
