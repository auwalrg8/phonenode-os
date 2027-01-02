# Host tools for cross-compiling the downstream Samsung kernel (T3.6).
#
# Only the host side of the build lives here: make, bison, flex, headers for
# the kernel's host programs, git to fetch pinned sources. The compiler itself
# is LineageOS's clang-r416183b prebuilt, fetched at a pinned commit by
# scripts/device-build-kernel.sh into ~/phonenode/device/src/ and mounted in.
# Everything runs on x86_64 and targets arm64 by cross-compiling, so no
# binfmt/QEMU is needed or touched.
#
# Tag :2 adds lz4, e2fsprogs, erofs-utils and android-sdk-libsparse-utils for
# scripts/device-extract-firmware.sh (T4.3); everything else is unchanged.
# Tag :3 adds kmod (depmod) for the device-kernel export (T3.7).
#
# Build: scripts/device-build-kernel.sh image
FROM debian:bookworm-slim@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c

RUN apt-get update && \
    apt-get install --yes --no-install-recommends \
        bash \
        bc \
        binutils \
        bison \
        ca-certificates \
        android-sdk-libsparse-utils \
        cpio \
        e2fsprogs \
        erofs-utils \
        flex \
        gcc \
        git \
        kmod \
        libc6-dev \
        libelf-dev \
        libssl-dev \
        lz4 \
        make \
        perl \
        python3 \
        rsync \
        util-linux \
        xz-utils && \
    rm -rf /var/lib/apt/lists/*

LABEL project="phonenode" \
      org.phonenode.owner="device" \
      org.phonenode.purpose="Host tools to cross-compile the downstream Exynos 990 kernel and unpack stock firmware"
