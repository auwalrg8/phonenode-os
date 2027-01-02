#!/usr/bin/env bash
# Build the PhoneNode OS -phone rootfs (M2, docs/build/02-phone-variant.md).
#
# Upstream's umbrelos.Dockerfile is built unmodified with BASE_VARIANT=-phone;
# its `FROM umbrelos-base-phone` is supplied by our os/phone/ Dockerfile through
# a BuildKit named context (docker buildx bake, os/phone/docker-bake.hcl).
#
# Runs where arm64 builds work (the option-B build VM, or a native arm64 host).
# Output under ~/phonenode/os-build/phone/<run>/:
#   umbrelos-root-arm64-phone.tar   rootfs for scripts/os-phone-image.sh
#   BUILD-INFO                      commits, pins, kernel version
#
# Never calls sudo. --dry-run prints the commands.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/os-common.sh
source "${SCRIPT_DIR}/os-common.sh"

UPSTREAM_DIR="${REPO_ROOT}/upstream/umbrel"
UPSTREAM_OS="${UPSTREAM_DIR}/packages/os"
PHONE_DIR="${PHONENODE_ROOT}/phone"
STANDIN_DIR="${PHONE_DIR}/device-kernel-standin"

usage() {
    cat << EOF
Usage: $(basename "$0") [options]

  --probe                 Only run the named-context probe (task a), native platform.
  --stand-in-kernel       Build Debian's arm64 kernel as the device kernel (M2 QEMU test)
                          into ${STANDIN_DIR}, and use it.
  --device-kernel <dir>   Use a device kernel export (lib/modules/<kver>/ may be empty,
                          boot/config-<kver>, KERNEL_VERSION, optional initramfs-modules).
  --usb-function <f>      USB network gadget: ncm (default) or rndis. A device kernel export
                          with a USB_FUNCTION file pins it (the S20+ y2s export: rndis);
                          a contradicting --usb-function is refused.
  --builder <name>        buildx builder (default: upstream's pinned one, so the cache from
                          the stock build is reused; created with the pinned BuildKit image
                          if missing).
  --dry-run               Print the commands, run nothing.
  -h, --help

One of --probe, --stand-in-kernel or --device-kernel is required.
EOF
}

MODE=""
DEVICE_KERNEL_DIR=""
BUILDER=""
USB_FUNCTION=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --probe) MODE=probe ;;
        --stand-in-kernel) MODE=standin ;;
        --device-kernel) MODE=device; DEVICE_KERNEL_DIR="${2:?}"; shift ;;
        --builder) BUILDER="${2:?}"; shift ;;
        --usb-function) USB_FUNCTION="${2:?}"; shift ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done
[[ -n "${MODE}" ]] || { usage >&2; die "choose --probe, --stand-in-kernel or --device-kernel"; }
[[ -z "${USB_FUNCTION}" || "${USB_FUNCTION}" == ncm || "${USB_FUNCTION}" == rndis ]] || die "--usb-function must be ncm or rndis"

require_strictly_under_root "${PHONE_DIR}"

if [[ "${DRY_RUN}" != "true" ]]; then
    command -v docker > /dev/null || die "docker not found"
    docker buildx version > /dev/null 2>&1 || die "docker buildx missing"
fi

# ---------------------------------------------------------------------------
# Builder: upstream's pinned BuildKit (same name as build.sh, reuses its cache).
# ---------------------------------------------------------------------------
buildkit_version="$(sed -n 's/^BUILDKIT_VERSION="\(.*\)"$/\1/p' "${UPSTREAM_OS}/build.sh" 2> /dev/null || true)"
buildkit_digest="$(sed -n 's/^BUILDKIT_IMAGE="moby\/buildkit:\${BUILDKIT_VERSION}\(@sha256:[0-9a-f]*\)"$/\1/p' "${UPSTREAM_OS}/build.sh" 2> /dev/null || true)"
[[ -n "${buildkit_version}" && -n "${buildkit_digest}" ]] || die "couldn't read the BuildKit pin from ${UPSTREAM_OS}/build.sh (submodule not checked out?)"
BUILDER="${BUILDER:-umbrelos-buildkit-${buildkit_version}}"
if [[ "${DRY_RUN}" == "true" ]] || ! docker buildx inspect "${BUILDER}" > /dev/null 2>&1; then
    run docker buildx create --name "${BUILDER}" --driver docker-container \
        --driver-opt "image=moby/buildkit:${buildkit_version}${buildkit_digest}"
fi

# ---------------------------------------------------------------------------
# Task (a): named-context probe.
# ---------------------------------------------------------------------------
if [[ "${MODE}" == "probe" ]]; then
    cd "${REPO_ROOT}"
    run env PROBE_DIR="${REPO_ROOT}/os/phone/probe" \
        docker buildx bake --builder "${BUILDER}" --progress plain \
        -f os/phone/probe/docker-bake.hcl
    log "probe passed: FROM probe-base\${BASE_VARIANT} resolved to the named context"
    exit 0
fi

# ---------------------------------------------------------------------------
# Upstream submodule must be at the pinned commit and unmodified.
# ---------------------------------------------------------------------------
if [[ "${DRY_RUN}" != "true" ]]; then
    head="$(git -C "${UPSTREAM_DIR}" rev-parse HEAD)"
    [[ "${head}" == "${UMBREL_PINNED_COMMIT}" ]] || die "upstream/umbrel is at ${head}, expected ${UMBREL_PINNED_COMMIT} (git submodule update --init)"
    [[ -z "$(git -C "${UPSTREAM_DIR}" status --porcelain --untracked-files=no)" ]] || die "upstream/umbrel has modified tracked files"
fi

# Pins from upstream's Dockerfile (never copied into ours).
pin() {
    local v
    v="$(sed -n "s/^ARG $1=//p" "${UPSTREAM_OS}/umbrelos.Dockerfile" | head -n 1)"
    [[ -n "${v}" ]] || die "ARG $1 not found in umbrelos.Dockerfile"
    printf '%s' "${v}"
}
PIN_ENV=(
    "DEBIAN_VERSION=$(pin DEBIAN_VERSION)"
    "DEBIAN_IMAGE_SNAPSHOT_DATE=$(pin DEBIAN_IMAGE_SNAPSHOT_DATE)"
    "DEBIAN_IMAGE_DIGEST=$(pin DEBIAN_IMAGE_DIGEST)"
    "APT_SNAPSHOT_DATE=$(pin APT_SNAPSHOT_DATE)"
    "SOURCE_DATE_EPOCH=$(pin SOURCE_DATE_EPOCH)"
)
log "pins: ${PIN_ENV[*]}"

# ---------------------------------------------------------------------------
# Task (c): stand-in device kernel.
# ---------------------------------------------------------------------------
if [[ "${MODE}" == "standin" ]]; then
    run mkdir -p "${PHONE_DIR}"
    build_args=()
    for kv in "${PIN_ENV[@]}"; do build_args+=(--build-arg "${kv}"); done
    run docker buildx build --builder "${BUILDER}" --platform linux/arm64 \
        "${build_args[@]}" \
        --build-context "upstream-os=${UPSTREAM_OS}" \
        --file "${REPO_ROOT}/os/phone/stand-in-kernel.Dockerfile" \
        --target export \
        --output "type=local,dest=${STANDIN_DIR}" \
        "${REPO_ROOT}/os/phone"
    DEVICE_KERNEL_DIR="${STANDIN_DIR}"
fi

DEVICE_KERNEL_DIR="$(canonical_path "${DEVICE_KERNEL_DIR}")"
if [[ "${DRY_RUN}" != "true" ]]; then
    [[ -s "${DEVICE_KERNEL_DIR}/KERNEL_VERSION" ]] || die "${DEVICE_KERNEL_DIR}/KERNEL_VERSION missing"
    KVER="$(tr -d '[:space:]' < "${DEVICE_KERNEL_DIR}/KERNEL_VERSION")"
    log "device kernel ${KVER} from ${DEVICE_KERNEL_DIR} ($(find "${DEVICE_KERNEL_DIR}/lib/modules" -name '*.ko*' 2> /dev/null | wc -l) modules)"
else
    KVER="<kver>"
fi

# USB gadget function. A device kernel export may pin it with a USB_FUNCTION
# file (one word, ncm or rndis) when its kernel can't do the other one, e.g.
# the S20+ y2s kernel: its f_ncm has no usable OS descriptor, so Windows can't
# bind NCM and os_desc/use=1 with NCM panics it. The export's choice is the
# default, and an explicit --usb-function that contradicts it is refused.
USB_FUNCTION_SOURCE="--usb-function"
pinned=""
if [[ -f "${DEVICE_KERNEL_DIR}/USB_FUNCTION" ]]; then
    pinned="$(tr -d '[:space:]' < "${DEVICE_KERNEL_DIR}/USB_FUNCTION")"
    [[ "${pinned}" == ncm || "${pinned}" == rndis ]] || die "${DEVICE_KERNEL_DIR}/USB_FUNCTION must say ncm or rndis, not '${pinned}'"
fi
if [[ -n "${pinned}" ]]; then
    if [[ -n "${USB_FUNCTION}" && "${USB_FUNCTION}" != "${pinned}" ]]; then
        die "--usb-function ${USB_FUNCTION} contradicts the device kernel export, which pins ${pinned} (${DEVICE_KERNEL_DIR}/USB_FUNCTION)"
    fi
    [[ -n "${USB_FUNCTION}" ]] || USB_FUNCTION_SOURCE="device kernel export"
    USB_FUNCTION="${pinned}"
elif [[ -z "${USB_FUNCTION}" ]]; then
    USB_FUNCTION=ncm
    USB_FUNCTION_SOURCE="default"
fi
log "USB gadget function: ${USB_FUNCTION} (${USB_FUNCTION_SOURCE})"

# ---------------------------------------------------------------------------
# Task (b): the -phone rootfs.
# ---------------------------------------------------------------------------
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"
OUT_DIR="${PHONE_DIR}/${RUN_ID}"
OUT_TAR="${OUT_DIR}/umbrelos-root-arm64-phone.tar"
require_strictly_under_root "${OUT_DIR}"
run mkdir -p "${OUT_DIR}"

if [[ "${DRY_RUN}" != "true" ]]; then
    TAR_EPOCH="$(git -C "${UPSTREAM_DIR}" log -1 --format=%ct)"
else
    TAR_EPOCH="<upstream commit time>"
fi

cd "${REPO_ROOT}"
start_ts="$(date +%s)"
# Bake denies filesystem access outside the working directory unless allowed.
run env \
    REPO_ROOT="${REPO_ROOT}" \
    DEVICE_KERNEL_DIR="${DEVICE_KERNEL_DIR}" \
    OUTPUT_TAR="${OUT_TAR}" \
    TAR_SOURCE_DATE_EPOCH="${TAR_EPOCH}" \
    USB_FUNCTION="${USB_FUNCTION}" \
    "${PIN_ENV[@]}" \
    docker buildx bake --builder "${BUILDER}" --progress plain \
        --allow "fs.read=${DEVICE_KERNEL_DIR}" \
        --allow "fs.write=${OUT_DIR}" \
        -f os/phone/docker-bake.hcl

if [[ "${DRY_RUN}" != "true" ]]; then
    printf 'phonenode_os=%s\nupstream=%s\ndevice_kernel=%s\ndevice_kernel_dir=%s\nsource_date_epoch=%s\nusb_function=%s\nusb_function_source=%s\n%s\nelapsed_s=%s\n' \
        "$(git -C "${REPO_ROOT}" rev-parse HEAD)" "$(git -C "${UPSTREAM_DIR}" rev-parse HEAD)" \
        "${KVER}" "${DEVICE_KERNEL_DIR}" "${TAR_EPOCH}" "${USB_FUNCTION}" "${USB_FUNCTION_SOURCE}" "$(printf '%s\n' "${PIN_ENV[@]}")" \
        "$(( $(date +%s) - start_ts ))" > "${OUT_DIR}/BUILD-INFO"
    ls -lh "${OUT_TAR}"
fi
log "rootfs: ${OUT_TAR}. Next: scripts/os-phone-image.sh --rootfs ${OUT_TAR}"
