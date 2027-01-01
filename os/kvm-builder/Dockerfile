# QEMU tooling image for scripts/os-kvm-builder.sh.
#
# Runs our VMs on a shared host without installing anything on it:
#   - the isolated x86_64 KVM build VM (qemu-system-x86),
#   - the arm64 TCG boot test of the built image (qemu-system-aarch64 + AAVMF),
#   - cloud-init seed creation (cloud-localds) and disk handling (qemu-img),
#   - the -phone microSD image (mkfs.ext4 -d, sfdisk; scripts/os-phone-image.sh).
#
# Build: scripts/os-kvm-builder.sh image
# Base pinned by index digest (docker.io/library/debian:trixie-slim as pulled
# on 2027-01-01 for the first server build).
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

RUN apt-get update && \
    apt-get install --yes --no-install-recommends \
        qemu-system-x86 \
        qemu-system-arm \
        qemu-utils \
        qemu-efi-aarch64 \
        cloud-image-utils \
        e2fsprogs \
        fdisk \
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
