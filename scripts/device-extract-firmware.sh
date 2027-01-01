#!/usr/bin/env bash
# Extract the Galaxy S20+ (SM-G985F, y2s) Wi-Fi firmware from the owner's own
# stock firmware package (T4.3).
#
#   AP_G985F….tar.md5 --md5 check--> super.img.lz4 --lz4 -d--> super.img
#   (Android sparse) --scripts/device-lp.py--> vendor.img (ext4 or EROFS)
#   --debugfs rdump / fsck.erofs --extract--> /firmware/<Wi-Fi files>
#
# LICENCE NOTICE: the extracted files are proprietary Broadcom/Samsung
# firmware. They carry no redistribution licence. They are for use on the
# owner's own phone only: never commit, upload, publish or share them, and
# never put them in a release image. This script never writes them inside the
# git checkout.
#
# Runs on an x86_64 Linux host with Docker, in our pinned tool image
# phonenode/device-kernel-builder:2 (build it with
# `scripts/device-build-kernel.sh image`). The container runs with
# --network none, read-only input, --cpus 2 --memory 4g, labels
# org.phonenode.owner=device and project=phonenode, and is removed on exit.
#
# Usage:
#   scripts/device-extract-firmware.sh --ap AP_G985F….tar.md5 --out DIR
#   scripts/device-extract-firmware.sh --super super.img[.lz4] --out DIR
#   options: --no-md5 (accept a plain .tar or a .tar.md5 without a valid
#            trailer), --keep-work (keep the temporary vendor.img for debugging),
#            --dry-run
#
# Output DIR (must not exist or be empty, must be outside the repo):
#   firmware/        the files to install in /lib/firmware of the rootfs
#                    (what os-phone-image.sh --firmware-dir takes)
#   extra/           indoorchannel.info, if present (Android's /vendor/etc/wifi)
#   SHA256SUMS       of every file above
#   manifest.txt     input name, size and sha256, vendor fs type, tool versions
#   NOTICE.txt       the licence notice above
#
# Work space: needs about 2x the size of super.img free next to DIR
# (DIR/../.phonenode-extract-*), deleted at the end.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

TOOL_IMAGE="phonenode/device-kernel-builder:2"
OWNER_LABEL="org.phonenode.owner=device"
VENDOR_PARTITION="vendor"
# Files the bcmdhd_101_16 driver can request (docs/build/04-device-m4-notes.md).
# Not bcmdhd_mfg.bin* (factory test) or bcmdhd_mon.bin* (monitor mode).
FIRMWARE_GLOBS=("bcmdhd_sta.bin*" "bcmdhd_clm.blob" "nvram.txt*")
EXTRA_FILES=("etc/wifi/indoorchannel.info")
DRY_RUN="${DRY_RUN:-false}"
WORK=""

NOTICE='LICENCE NOTICE: these files are proprietary Broadcom/Samsung firmware taken
from the owner'"'"'s own stock firmware package. They carry no redistribution
licence. Use them only on that owner'"'"'s own phone. Never commit, upload,
publish or share them, and never put them in a release image of PhoneNode OS.'

log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
warn() { printf '[%s] WARNING: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'; }

print_notice() {
    printf '\n%s\n\n' "${NOTICE}" >&2
}

# --- Inside the container ----------------------------------------------------

# Check a Samsung .tar.md5: the tar, then one text line "<md5>  <name>\n".
# Prints "ok" or "none" (no trailer); exits 3 on a mismatch.
check_tar_md5() {
    python3 -I - "$1" <<'PY'
import hashlib, os, re, sys
path = sys.argv[1]
size = os.path.getsize(path)
with open(path, "rb") as f:
    f.seek(max(0, size - 512))
    tail = f.read()
    # The tar ends in NUL blocks, so the trailer starts after the last NUL or newline.
    body = tail[:-1] if tail.endswith(b"\n") else tail
    cut = max(body.rfind(b"\0"), body.rfind(b"\n")) + 1
    m = re.fullmatch(rb"([0-9a-f]{32}) [ *]?([^/\0\n]+)\r?\n?", tail[cut:])
    if not m:
        print("none")
        sys.exit(0)
    tar_size = size - (len(tail) - cut)
    f.seek(0)
    h, left = hashlib.md5(), tar_size
    while left:
        chunk = f.read(min(left, 8 << 20))
        if not chunk:
            break
        h.update(chunk)
        left -= len(chunk)
want, got = m.group(1).decode(), h.hexdigest()
if got != want:
    print(f"md5 mismatch in {os.path.basename(path)}: trailer {want}, tar {got}. "
          "The download is damaged.", file=sys.stderr)
    sys.exit(3)
print("ok")
PY
}

inner_extract() {
    local ap="$1" super_in="$2" out="$3" work="$4" check_md5="$5" keep="$6"
    local super="${work}/super.img" vendor="${work}/vendor.img" fs lz

    if [[ -n "${ap}" ]]; then
        log "input: ${ap##*/} ($(stat -c %s "${ap}") bytes)"
        local md5
        md5="$(check_tar_md5 "${ap}")" || die "md5 check failed: the download is damaged"
        case "${md5}" in
            ok)   log "md5 trailer matches" ;;
            none) [[ "${check_md5}" == "false" ]] || die "no md5 trailer in ${ap##*/}; pass --no-md5 for a plain .tar"
                  warn "no md5 trailer, not checked (--no-md5)" ;;
            *)    die "md5 check gave no answer" ;;
        esac
        lz="$(tar -tf "${ap}" 2>/dev/null | grep -E '^(\./)?super\.img(\.lz4)?$' | head -n 1 || true)"
        [[ -n "${lz}" ]] || die "no super.img(.lz4) in ${ap##*/}: is this the AP_ file of a Samsung package?"
        log "unpacking ${lz}"
        if [[ "${lz}" == *.lz4 ]]; then
            tar -xOf "${ap}" "${lz}" | lz4 -dc > "${super}"
        else
            tar -xOf "${ap}" "${lz}" > "${super}"
        fi
    else
        log "input: ${super_in##*/} ($(stat -c %s "${super_in}") bytes)"
        if [[ "$(head -c 4 "${super_in}" | od -An -tx1 | tr -d ' ')" == "04224d18" ]]; then
            lz4 -dc "${super_in}" > "${super}"
        else
            super="${super_in}"
        fi
    fi

    python3 -I "${REPO_DIR}/scripts/device-lp.py" list "${super}" | sed 's/^/  /' >&2
    python3 -I "${REPO_DIR}/scripts/device-lp.py" extract "${super}" "${VENDOR_PARTITION}" "${vendor}" >&2
    [[ "${super}" == "${work}/super.img" && "${keep}" != "true" ]] && rm -f "${super}"

    mkdir -p "${work}/vendor-fs" "${out}/firmware" "${out}/extra"
    if [[ "$(od -An -tx1 -j 1080 -N 2 "${vendor}" | tr -d ' ')" == "53ef" ]]; then
        fs="ext4"
        log "vendor is ext4: reading /firmware and /etc/wifi with debugfs"
        debugfs -R "rdump /firmware ${work}/vendor-fs" "${vendor}" 2>"${work}/debugfs.log" || true
        mkdir -p "${work}/vendor-fs/etc"
        debugfs -R "rdump /etc/wifi ${work}/vendor-fs/etc" "${vendor}" 2>>"${work}/debugfs.log" || true
        [[ -d "${work}/vendor-fs/firmware" ]] || { cat "${work}/debugfs.log" >&2; die "no /firmware on the vendor filesystem"; }
    elif [[ "$(od -An -tx1 -j 1024 -N 4 "${vendor}" | tr -d ' ')" == "e2e1f5e0" ]]; then
        fs="erofs"
        log "vendor is EROFS: extracting with fsck.erofs"
        fsck.erofs --extract="${work}/vendor-fs" --no-preserve "${vendor}" >"${work}/fsck.log" 2>&1 \
            || { tail -n 20 "${work}/fsck.log" >&2; die "fsck.erofs failed on vendor"; }
    else
        die "vendor filesystem is neither ext4 nor EROFS (unknown magic)"
    fi

    local g f n=0
    shopt -s nullglob
    for g in "${FIRMWARE_GLOBS[@]}"; do
        for f in "${work}/vendor-fs/firmware/"${g}; do
            [[ -f "${f}" && ! -L "${f}" ]] || continue
            install -m 0644 "${f}" "${out}/firmware/"
            n=$(( n + 1 ))
        done
    done
    for f in "${EXTRA_FILES[@]}"; do
        [[ -f "${work}/vendor-fs/${f}" ]] && install -m 0644 "${work}/vendor-fs/${f}" "${out}/extra/"
    done
    shopt -u nullglob
    [[ "${n}" -gt 0 ]] || die "no Wi-Fi firmware (${FIRMWARE_GLOBS[*]}) in vendor /firmware"
    compgen -G "${out}/firmware/bcmdhd_sta.bin*" >/dev/null || warn "no bcmdhd_sta.bin* found: Wi-Fi will not start"
    compgen -G "${out}/firmware/nvram.txt*" >/dev/null || warn "no nvram.txt* found: Wi-Fi will not start"
    rmdir "${out}/extra" 2>/dev/null || true

    local -a dirs=(firmware)
    [[ -d "${out}/extra" ]] && dirs+=(extra)
    (cd "${out}" && find "${dirs[@]}" -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) > "${out}/SHA256SUMS"
    printf '%s\n' "${NOTICE}" > "${out}/NOTICE.txt"
    {
        echo "tool: scripts/device-extract-firmware.sh (PhoneNode OS, T4.3)"
        echo "repo commit: ${PHONENODE_REPO_COMMIT:-unknown}"
        echo "extracted: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        if [[ -n "${ap}" ]]; then
            echo "input: ${ap##*/} $(stat -c %s "${ap}") bytes sha256 $(sha256sum "${ap}" | cut -d' ' -f1)"
        else
            echo "input: ${super_in##*/} $(stat -c %s "${super_in}") bytes sha256 $(sha256sum "${super_in}" | cut -d' ' -f1)"
        fi
        echo "vendor: ${VENDOR_PARTITION} $(stat -c %s "${vendor}") bytes, ${fs}"
        echo "tools: $(lz4 --version 2>&1 | head -n 1); $(debugfs -V 2>&1 | head -n 1); fsck.erofs $(fsck.erofs -V 2>&1 | head -n 1 | awk '{print $NF}'); python $(python3 -V 2>&1 | awk '{print $2}')"
        echo "files: ${n} in firmware/"
    } > "${out}/manifest.txt"
    [[ "${keep}" == "true" ]] || rm -rf "${work}/vendor-fs" "${vendor}"
    log "wrote ${n} firmware files:"
    sed 's/^/  /' "${out}/SHA256SUMS" >&2
}

# --- Host side ---------------------------------------------------------------

abspath() { (cd "$(dirname "$1")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$1")"); }

run() {
    printf '+' >&2
    printf ' %q' "$@" >&2
    printf '\n' >&2
    [[ "${DRY_RUN}" == "true" ]] || "$@"
}

main() {
    local ap="" super="" out="" check_md5=true keep=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --ap)        ap="${2:?--ap needs a file}"; shift 2 ;;
            --super)     super="${2:?--super needs a file}"; shift 2 ;;
            --out)       out="${2:?--out needs a directory}"; shift 2 ;;
            --no-md5)    check_md5=false; shift ;;
            --keep-work) keep=true; shift ;;
            --dry-run)   DRY_RUN=true; shift ;;
            -h|--help)   usage; exit 0 ;;
            _inner)      shift; inner_extract "$@"; exit 0 ;;
            *) usage >&2; die "unknown argument: $1" ;;
        esac
    done
    [[ -n "${ap}" || -n "${super}" ]] || { usage >&2; die "give --ap or --super"; }
    [[ -z "${ap}" || -z "${super}" ]] || die "give --ap or --super, not both"
    [[ -n "${out}" ]] || die "give --out DIR (outside the repo)"

    local input; input="${ap:-${super}}"
    [[ -f "${input}" ]] || die "no such file: ${input}"
    input="$(abspath "${input}")"

    # Check before creating anything: firmware never lands in the checkout.
    out="$(realpath -m "${out}")"
    local repo; repo="$(cd "${REPO_DIR}" && pwd -P)"
    case "${out}/" in "${repo}/"*) die "--out ${out} is inside the repo; firmware must never be written there" ;; esac
    mkdir -p "${out}"
    [[ -z "$(ls -A "${out}")" ]] || die "--out ${out} is not empty"

    command -v docker >/dev/null || die "docker not found"
    docker image inspect "${TOOL_IMAGE}" >/dev/null 2>&1 \
        || die "tool image ${TOOL_IMAGE} missing: run scripts/device-build-kernel.sh image"

    WORK="$(mktemp -d "$(dirname "${out}")/.phonenode-extract-XXXXXX")"
    [[ "${keep}" == "true" ]] || trap 'rm -rf "${WORK}"' EXIT

    print_notice
    local -a args=("" "" "/out" "/work" "${check_md5}" "${keep}")
    if [[ -n "${ap}" ]]; then args[0]="/input/${input##*/}"; else args[1]="/input/${input##*/}"; fi
    run docker run --rm --name "phonenode-device-fwextract-$$" \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --cpus 2 --memory 4g --memory-swap 4g \
        --network none \
        --user "$(id -u):$(id -g)" \
        -e HOME=/tmp \
        -e PHONENODE_REPO_COMMIT="$(git -C "${repo}" rev-parse HEAD 2>/dev/null || echo unknown)" \
        -v "${input}:/input/${input##*/}:ro" \
        -v "${repo}:${repo}:ro" \
        -v "${out}:/out" \
        -v "${WORK}:/work" \
        "${TOOL_IMAGE}" \
        nice -n 19 ionice -c 3 bash "${repo}/scripts/device-extract-firmware.sh" _inner "${args[@]}"
    [[ "${DRY_RUN}" == "true" ]] && return 0
    [[ "${keep}" == "true" ]] && log "work dir kept: ${WORK}"
    log "done: ${out}/firmware"
    print_notice
}

main "$@"
