#!/usr/bin/env bash
# Build the PhoneNode bring-up debug initramfs (T3.9): a small busybox
# initramfs that brings up USB networking + telnet + log web page before it
# mounts the real root, for first boots where the screen stays dark and there
# is no serial console. The output (gzip cpio) goes straight into
# scripts/device-repack-recovery.sh --ramdisk. The /init itself is
# device/debug-initramfs/init; read its header for what it does at boot.
#
# Reproducible: busybox is Debian's busybox-static (arm64, pinned by hash),
# the cpio is written by the kernel tree's usr/gen_init_cpio (device nodes
# without root, fixed timestamp = commit time of this repo's HEAD), and gzip
# runs with -n. Two builds of the same commit and options give the same bytes.
#
# Usage:
#   scripts/device-build-debug-initramfs.sh fetch [--dry-run]
#   scripts/device-build-debug-initramfs.sh build [options] [--dry-run]
#     --mode shell|root|chain   what /init does after USB is up (default: root)
#     --root-wait SECONDS       how long root mode waits for the partition (default: 60)
#     --hold SECONDS            pause before switch_root, to telnet in and stay (default: 15)
#     --usb ncm|rndis           USB network function (default: ncm; rndis for old Windows)
#     --chain FILE              gzip initramfs to chain to (e.g. Debian's); implies --mode chain
#   Test-only options (used by the QEMU test; never for the phone):
#     --insmod FILE             kernel module to load at start, repeatable, in order
#     --net-fallback IFACE      network interface to use when there is no USB controller
#
# Outputs (artifacts/debug-initramfs-<UTC time>-<mode>/): initramfs.cpio.gz,
# contents.txt, phonenode-debug.conf, manifest.txt, SHA256SUMS.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# --- Pins (resolved 2027-01-01) ---------------------------------------------
BUSYBOX_VERSION="1:1.37.0-6+b10"     # Debian trixie
BUSYBOX_DEB="busybox-static_1.37.0-6+b10_arm64.deb"
# If the pool drops it, find the same file by its hash on snapshot.debian.org.
BUSYBOX_URLS=("https://deb.debian.org/debian/pool/main/b/busybox/${BUSYBOX_DEB}")
BUSYBOX_SHA256="f907596aa4d8756d0cf26295b59cdbed56b30710ebab4b98bca3fa4e793ca19c"
# gen_init_cpio comes from the kernel checkout of scripts/device-build-kernel.sh.

TOOL_IMAGE="phonenode/device-kernel-builder:2"
OWNER_LABEL="org.phonenode.owner=device"
INIT_SRC="device/debug-initramfs/init"
# Ramdisk budget in the recovery image with the T3.6 kernel (docs/build/03-device.md).
RAMDISK_BUDGET=23367680
PHONENODE_ROOT="${PHONENODE_ROOT:-${HOME}/phonenode/device}"
DRY_RUN="${DRY_RUN:-false}"

SRC_DIR="${PHONENODE_ROOT}/src"
BUSYBOX_DIR="${SRC_DIR}/busybox-static-1.37.0-6+b10"
KERNEL_DIR="${SRC_DIR}/kernel"
ARTIFACT_ROOT="${PHONENODE_ROOT}/artifacts"
WORK_ROOT="${PHONENODE_ROOT}/build/debug-initramfs"
LOCK_FILE="${PHONENODE_ROOT}/.device-build-debug-initramfs.lock"

log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }
run() {
    printf '+' >&2; printf ' %q' "$@" >&2; printf '\n' >&2
    [[ "${DRY_RUN}" == "true" ]] || "$@"
}
usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }
require_inside_root() {
    local p root
    p="$(realpath -m -- "$1")"; root="$(realpath -m -- "${PHONENODE_ROOT}")"
    [[ "${p}" == "${root}/"?* ]] || die "refusing: ${p} is not strictly inside ${root}"
}

# --- Options ----------------------------------------------------------------
MODE=root; ROOT_WAIT=60; HOLD=15; USB=ncm; CHAIN=""; NET_FALLBACK=""; OUT=""
INSMOD=()
parse_options() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run) DRY_RUN=true ;;
            --mode) MODE="${2:?}"; shift ;;
            --root-wait) ROOT_WAIT="${2:?}"; shift ;;
            --hold) HOLD="${2:?}"; shift ;;
            --usb) USB="${2:?}"; shift ;;
            --chain) CHAIN="$(realpath -m -- "${2:?}")"; MODE=chain; shift ;;
            --insmod) INSMOD+=("$(realpath -m -- "${2:?}")"); shift ;;
            --net-fallback) NET_FALLBACK="${2:?}"; shift ;;
            --out) OUT="${2:?}"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown argument: $1" ;;
        esac
        shift
    done
    [[ "${MODE}" =~ ^(shell|root|chain)$ ]] || die "--mode must be shell, root or chain"
    [[ "${USB}" =~ ^(ncm|rndis)$ ]] || die "--usb must be ncm or rndis"
    [[ "${ROOT_WAIT}" =~ ^[0-9]+$ && "${HOLD}" =~ ^[0-9]+$ ]] || die "--root-wait and --hold take seconds"
    [[ -z "${NET_FALLBACK}" || "${NET_FALLBACK}" =~ ^[a-z0-9]+$ ]] || die "bad --net-fallback"
    [[ "${MODE}" != chain || -n "${CHAIN}" ]] || die "--mode chain needs --chain FILE"
}

# ============================================================================
# Inside the container
# ============================================================================

inner_fetch() {
    require_inside_root "${BUSYBOX_DIR}"
    run mkdir -p "${BUSYBOX_DIR}"
    local deb="${BUSYBOX_DIR}/${BUSYBOX_DEB}" url
    if [[ ! -f "${deb}" ]]; then
        for url in "${BUSYBOX_URLS[@]}"; do
            run curl -fsSL --retry 3 -o "${deb}.part" "${url}" && break
        done
        [[ "${DRY_RUN}" == "true" ]] || [[ -f "${deb}.part" ]] || die "download failed: ${BUSYBOX_DEB}"
        run mv "${deb}.part" "${deb}"
    fi
    [[ "${DRY_RUN}" == "true" ]] && return 0
    echo "${BUSYBOX_SHA256}  ${deb}" | sha256sum -c --quiet - || die "busybox package hash mismatch"
    log "busybox package OK: ${deb}"
}

inner_build() {
    local artifacts="$1"
    require_inside_root "${artifacts}"
    local w="${WORK_ROOT}/$(basename "${artifacts}")"
    require_inside_root "${w}"
    local deb="${BUSYBOX_DIR}/${BUSYBOX_DEB}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would extract ${deb}, build gen_init_cpio, write the cpio list and ${artifacts}/initramfs.cpio.gz"
        return 0
    fi
    echo "${BUSYBOX_SHA256}  ${deb}" | sha256sum -c --quiet - || die "busybox package missing or changed, run fetch"
    [[ -f "${KERNEL_DIR}/usr/gen_init_cpio.c" ]] || die "kernel checkout missing (scripts/device-build-kernel.sh fetch)"
    [[ -z "${CHAIN}" || -f "${CHAIN}" ]] || die "chain initramfs not found: ${CHAIN}"
    if [[ -n "${CHAIN}" ]]; then
        [[ "$(od -An -tx1 -N2 "${CHAIN}" | tr -d ' \n')" == "1f8b" ]] \
            || die "${CHAIN} is not gzip: the debug init unpacks it with zcat (and 4.19 needs gzip anyway)"
    fi

    rm -rf -- "${w}"
    mkdir -p "${w}" "${artifacts}"
    dpkg-deb -x "${deb}" "${w}/bb"
    local busybox="${w}/bb/usr/bin/busybox"
    [[ "$(od -An -tx1 -j18 -N2 "${busybox}" | tr -d ' \n')" == "b700" ]] || die "busybox is not an arm64 ELF"
    gcc -O2 -o "${w}/gen_init_cpio" "${KERNEL_DIR}/usr/gen_init_cpio.c"

    # Build-time settings for /init (sourced by it).
    local conf="${w}/phonenode-debug.conf" mods="" m
    for m in "${INSMOD[@]}"; do mods+="${mods:+ }$(basename "${m}")"; done
    {
        echo "# written by scripts/device-build-debug-initramfs.sh"
        echo "MODE=${MODE}"
        echo "ROOT_WAIT=${ROOT_WAIT}"
        echo "HOLD=${HOLD}"
        echo "USB_FUNCTION=${USB}"
        echo "NET_FALLBACK=${NET_FALLBACK}"
        echo "MODULES=\"${mods}\""
    } > "${conf}"

    # Stage every file with the same mtime: gen_init_cpio -t only covers
    # directories, nodes and links in 4.19; regular files keep their own.
    local epoch
    epoch="$(git -C "${REPO_DIR}" log -1 --format=%ct 2> /dev/null || echo 0)"
    mkdir -p "${w}/stage/mods"
    cp "${busybox}" "${w}/stage/busybox"
    cp "${REPO_DIR}/${INIT_SRC}" "${w}/stage/init"
    cp "${conf}" "${w}/stage/phonenode-debug.conf"
    for m in "${INSMOD[@]}"; do cp "${m}" "${w}/stage/mods/"; done
    [[ -z "${CHAIN}" ]] || cp "${CHAIN}" "${w}/stage/chain-initrd.img"
    find "${w}/stage" -exec touch -h -d "@${epoch}" {} +

    local list="${w}/cpio.list" d
    {
        for d in /bin /dev /etc /lib /newroot /proc /run /sbin /sys /tmp /usr /usr/bin /usr/sbin /var; do
            echo "dir ${d} 0755 0 0"
        done
        echo "nod /dev/console 0600 0 0 c 5 1"
        echo "nod /dev/null 0666 0 0 c 1 3"
        echo "file /bin/busybox ${w}/stage/busybox 0755 0 0"
        echo "slink /bin/sh busybox 0777 0 0"
        echo "file /init ${w}/stage/init 0755 0 0"
        echo "file /etc/phonenode-debug.conf ${w}/stage/phonenode-debug.conf 0644 0 0"
        if [[ ${#INSMOD[@]} -gt 0 ]]; then
            echo "dir /lib/modules 0755 0 0"
            for m in "${INSMOD[@]}"; do echo "file /lib/modules/$(basename "${m}") ${w}/stage/mods/$(basename "${m}") 0644 0 0"; done
        fi
        if [[ -n "${CHAIN}" ]]; then
            echo "dir /chain 0755 0 0"
            echo "file /chain/initrd.img ${w}/stage/chain-initrd.img 0644 0 0"
        fi
    } > "${list}"

    "${w}/gen_init_cpio" -t "${epoch}" "${list}" > "${w}/initramfs.cpio"
    gzip -n -9 < "${w}/initramfs.cpio" > "${artifacts}/initramfs.cpio.gz"
    cpio -itv --quiet < "${w}/initramfs.cpio" > "${artifacts}/contents.txt" 2>&1 || true
    cp "${conf}" "${artifacts}/phonenode-debug.conf"

    local size
    size="$(stat -c %s "${artifacts}/initramfs.cpio.gz")"
    (( size <= RAMDISK_BUDGET )) || die "initramfs is ${size} bytes, over the ${RAMDISK_BUDGET}-byte recovery budget"
    {
        echo "PhoneNode OS bring-up debug initramfs (T3.9)"
        echo "built_at_utc:    $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "mode:            ${MODE} (root_wait ${ROOT_WAIT} s, hold ${HOLD} s, usb ${USB})"
        echo "chain:           ${CHAIN:-none}${CHAIN:+ sha256 $(sha256sum "${CHAIN}" | cut -d' ' -f1)}"
        echo "test_only:       $([[ ${#INSMOD[@]} -gt 0 || -n "${NET_FALLBACK}" ]] && echo "YES (insmod: ${mods:-none}; net fallback: ${NET_FALLBACK:-none}). Not for the phone." || echo no)"
        echo "busybox:         Debian busybox-static ${BUSYBOX_VERSION} arm64, deb sha256 ${BUSYBOX_SHA256}"
        echo "gen_init_cpio:   ${KERNEL_DIR}/usr/gen_init_cpio.c at $(git -C "${KERNEL_DIR}" rev-parse HEAD 2> /dev/null || echo unknown)"
        echo "cpio_mtime:      ${epoch}"
        echo "bytes:           ${size} (budget ${RAMDISK_BUDGET})"
        echo "phonenode_repo:  $(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo unknown)$(git -C "${REPO_DIR}" diff --quiet 2> /dev/null || echo ' (dirty)')"
    } > "${artifacts}/manifest.txt"
    (cd "${artifacts}" && sha256sum initramfs.cpio.gz contents.txt phonenode-debug.conf manifest.txt > SHA256SUMS)
    cat "${artifacts}/manifest.txt" >&2
    log "done: ${artifacts}/initramfs.cpio.gz"
}

# ============================================================================
# On the host
# ============================================================================

in_container() {
    local name="$1" network="$2"; shift 2
    local -a mounts=(-v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" -v "${REPO_DIR}:${REPO_DIR}:ro")
    local f
    for f in "${CHAIN}" "${INSMOD[@]}"; do
        [[ -n "${f}" && "${f}/" != "$(realpath -m -- "${PHONENODE_ROOT}")/"* ]] && mounts+=(-v "${f}:${f}:ro")
    done
    run docker run --rm --name "phonenode-device-dbginit-${name}" \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --cpus 2 --memory 2g --memory-swap 2g --network "${network}" \
        --user "$(id -u):$(id -g)" -e HOME=/tmp -e PHONENODE_ROOT="${PHONENODE_ROOT}" -e DRY_RUN=false \
        "${mounts[@]}" -w "${PHONENODE_ROOT}" "${TOOL_IMAGE}" \
        nice -n 19 ionice -c 3 bash "${REPO_DIR}/scripts/device-build-debug-initramfs.sh" "$@"
}

take_lock() {
    [[ "${DRY_RUN}" == "true" ]] && return 0
    mkdir -p "${PHONENODE_ROOT}"
    exec 9> "${LOCK_FILE}"
    flock -n 9 || die "another run holds ${LOCK_FILE}"
}

[[ $# -gt 0 ]] || { usage; exit 1; }
COMMAND="$1"; shift
parse_options "$@"

# Arguments to pass on to the container, rebuilt from the parsed options.
inner_args() {
    local -a a=(--mode "${MODE}" --root-wait "${ROOT_WAIT}" --hold "${HOLD}" --usb "${USB}")
    local m
    [[ -n "${CHAIN}" ]] && a+=(--chain "${CHAIN}")
    [[ -n "${NET_FALLBACK}" ]] && a+=(--net-fallback "${NET_FALLBACK}")
    for m in "${INSMOD[@]}"; do a+=(--insmod "${m}"); done
    printf '%s\0' "${a[@]}"
}

case "${COMMAND}" in
    fetch)
        # A plain download into our folder: runs on the host (the tool image has no curl).
        take_lock
        inner_fetch
        ;;
    build)
        take_lock
        artifacts="${OUT:-${ARTIFACT_ROOT}/debug-initramfs-$(date -u +%Y%m%dT%H%M%SZ)-${MODE}}"
        require_inside_root "${artifacts}"
        mapfile -d '' args < <(inner_args)
        in_container build none _inner-build "${args[@]}" --out "${artifacts}"
        [[ "${DRY_RUN}" != "true" ]] || inner_build "${artifacts}"
        ;;
    _inner-fetch) inner_fetch ;;
    _inner-build) [[ -n "${OUT}" ]] || die "_inner-build needs --out"; inner_build "${OUT}" ;;
    *) usage >&2; die "unknown command: ${COMMAND}" ;;
esac
