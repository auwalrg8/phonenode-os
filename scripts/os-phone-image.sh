#!/usr/bin/env bash
# Package the -phone rootfs tar into a microSD image (M2 task e,
# docs/build/02-phone-variant.md section 6).
#
# Output next to the tar (~/phonenode/os-build/phone/<run>/):
#   phonenode-sd.img        raw GPT image: phonenode-root + phonenode-data
#   initrd.img-<kver>       the gzip initramfs built into the rootfs (for
#                           recovery.img on the phone, -initrd in QEMU)
#   KERNEL_VERSION, SHA256SUMS
#
# The work runs in the tooling container as container root WITHOUT
# --privileged: no loop devices, no host sudo. Write the image to a microSD
# card only, never to the phone's internal storage.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/os-common.sh
source "${SCRIPT_DIR}/os-common.sh"

TOOL_IMAGE="phonenode/kvm-builder:2"
ROOT_MIB=8192
DATA_MIB=2048
# S20+ recovery.img room for the initramfs next to the current kernel (Device-Kernel, T3.7).
INITRD_MAX=23367680
ROOTFS=""

usage() {
    cat << EOF
Usage: $(basename "$0") --rootfs <umbrelos-root-arm64-phone.tar> [options]

  --rootfs <tar>     Output of scripts/os-build-phone.sh (under ${PHONENODE_ROOT}/phone/)
  --root-size <MiB>  phonenode-root size (default: ${ROOT_MIB}, same as upstream's system partition)
  --data-size <MiB>  phonenode-data size in the image (default: ${DATA_MIB}; grown on first boot)
  --initrd-max <bytes>  Fail if the gzip initramfs is bigger (default: ${INITRD_MAX}, S20+ recovery budget)
  --dry-run          Print the commands, run nothing
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rootfs) ROOTFS="${2:?}"; shift ;;
        --root-size) ROOT_MIB="${2:?}"; shift ;;
        --data-size) DATA_MIB="${2:?}"; shift ;;
        --initrd-max) INITRD_MAX="${2:?}"; shift ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done
[[ -n "${ROOTFS}" ]] || { usage >&2; die "--rootfs is required"; }
[[ "${ROOT_MIB}" =~ ^[0-9]+$ && "${DATA_MIB}" =~ ^[0-9]+$ && "${INITRD_MAX}" =~ ^[0-9]+$ ]] || die "sizes must be numbers"

ROOTFS="$(canonical_path "${ROOTFS}")"
require_strictly_under_root "${ROOTFS}"
OUT_DIR="$(dirname "${ROOTFS}")"
if [[ "${DRY_RUN}" != "true" ]]; then
    [[ -f "${ROOTFS}" ]] || die "no such file: ${ROOTFS}"
    command -v docker > /dev/null || die "docker not found"
fi

# Build the tooling image (QEMU + e2fsprogs + fdisk) if this host lacks it.
if [[ "${DRY_RUN}" == "true" ]] || ! docker image inspect "${TOOL_IMAGE}" > /dev/null 2>&1; then
    run docker build --label org.phonenode.owner=os-build --label project=phonenode \
        -t "${TOOL_IMAGE}" "${REPO_ROOT}/os/kvm-builder"
fi

SDE="$(sed -n 's/^source_date_epoch=//p' "${OUT_DIR}/BUILD-INFO" 2> /dev/null || true)"
if [[ -z "${SDE}" && "${DRY_RUN}" != "true" ]]; then
    SDE="$(git -C "${REPO_ROOT}/upstream/umbrel" log -1 --format=%ct)"
fi
SDE="${SDE:-<upstream commit time>}"

run docker run --rm \
    --label org.phonenode.owner=os-build --label project=phonenode \
    -v "${OUT_DIR}:${OUT_DIR}" \
    -v "${REPO_ROOT}/os/phone/make-sd-image.sh:/make-sd-image.sh:ro" \
    "${TOOL_IMAGE}" \
    bash /make-sd-image.sh "${ROOTFS}" "${OUT_DIR}" "$(id -u)" "$(id -g)" "${SDE}" "${ROOT_MIB}" "${DATA_MIB}" "${INITRD_MAX}"

if [[ "${DRY_RUN}" != "true" ]]; then
    (cd "${OUT_DIR}" && sha256sum -c SHA256SUMS)
    ls -lhs "${OUT_DIR}"
fi
log "next (QEMU, M2): scripts/os-vm-arm64.sh boot --image ${OUT_DIR}/phonenode-sd.img --kernel <vmlinuz> --initrd ${OUT_DIR}/initrd.img-<kver>"
