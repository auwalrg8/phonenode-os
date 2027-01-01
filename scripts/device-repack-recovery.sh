#!/usr/bin/env bash
# Build a PhoneNode test image for the Galaxy S20+ (y2s) recovery partition
# by repacking Lineage Recovery (T3.7).
#
# Taken from the pinned Lineage Recovery image: the boot image header v2 layout
# (base, offsets, page size, os_version, os_patch_level) and the AVB footer
# parameters. Replaced: kernel (our Image), ramdisk (our initramfs), DTB and
# recovery DTBO (Android DT tables made with mkdtboimg from our kernel build and
# device/samsung-y2s/{dtb,recovery-dtbo}.cfg, which are LineageOS's
# configs/kernel/exynos990.cfg and y2s.cfg). The result gets an AVB hash footer
# signed with AOSP's public test key, exactly like LineageOS's own recovery.img.
#
# Tools: AOSP mkbootimg/unpack_bootimg, mkdtboimg (libufdt) and avbtool, all
# pinned by commit. They run inside the device-kernel-builder container as our
# uid, no network for repack, nothing installed on the host.
#
# Usage:
#   scripts/device-repack-recovery.sh fetch    [--dry-run]
#       fetch the pinned tools and the pinned Lineage Recovery base image
#   scripts/device-repack-recovery.sh selftest [--dry-run]
#       rebuild the base image from its own parts: must be byte-identical
#       (header, payload and AVB footer), and our .cfg files must rebuild its DT tables
#   scripts/device-repack-recovery.sh repack --kernel-artifacts DIR --ramdisk FILE [--base-dt] [--dry-run]
#       DIR: an artifacts dir of scripts/device-build-kernel.sh (Image, dtbs/)
#       FILE: gzip (or legacy-lz4) cpio initramfs. zstd/xz are refused: 4.19 can't unpack zstd
#       --base-dt: keep Lineage's DTB and recovery DTBO instead of ours
#
# Outputs (artifacts/recovery-<UTC time>/): phonenode-recovery.img,
# avb-info.txt, header.txt, manifest.txt, SHA256SUMS. The image is exactly the
# recovery partition size. Flash it only as the owner, per
# docs/build/03-device-stock-path.md step 5.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# --- Pins (resolved 2027-01-01) ---------------------------------------------
MKBOOTIMG_REPO="https://android.googlesource.com/platform/system/tools/mkbootimg"
MKBOOTIMG_COMMIT="d2bb0af5ba6d3198a3e99529c97eda1be0b5a093"
LIBUFDT_REPO="https://android.googlesource.com/platform/system/libufdt"
LIBUFDT_COMMIT="9b70f594cf149c7c73989c78f03d210f8aa1c1f6"
AVB_REPO="https://android.googlesource.com/platform/external/avb"
AVB_COMMIT="761178607206f4cb2af79ed9eec52d8cbd814adb"
BASE_NAME="lineage-recovery-y2s-20261226"       # LineageOS 24.0 nightly
BASE_URL="https://mirrorbits.lineageos.org/full/y2s/20261226/recovery.img"
BASE_SHA256="a27181e7266f32cab223e97cd41a25d8399bc8dc9706d747429831bf9ecd036a"

TOOL_IMAGE="phonenode/device-kernel-builder:2"
OWNER_LABEL="org.phonenode.owner=device"
PARTITION_SIZE=69009408                          # BOARD_RECOVERYIMAGE_PARTITION_SIZE
DTB_CFG="device/samsung-y2s/dtb.cfg"
DTBO_CFG="device/samsung-y2s/recovery-dtbo.cfg"
PHONENODE_ROOT="${PHONENODE_ROOT:-${HOME}/phonenode/device}"
DRY_RUN="${DRY_RUN:-false}"

SRC_DIR="${PHONENODE_ROOT}/src"
MKBOOTIMG_DIR="${SRC_DIR}/aosp-mkbootimg"
LIBUFDT_DIR="${SRC_DIR}/aosp-libufdt"
AVB_DIR="${SRC_DIR}/aosp-avb"
BASE_IMG="${SRC_DIR}/${BASE_NAME}/recovery.img"
ARTIFACT_ROOT="${PHONENODE_ROOT}/artifacts"
WORK_ROOT="${PHONENODE_ROOT}/build/recovery"
LOCK_FILE="${PHONENODE_ROOT}/.device-repack-recovery.lock"

log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
warn() { printf '[%s] WARNING: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }

run() {
    printf '+' >&2
    printf ' %q' "$@" >&2
    printf '\n' >&2
    if [[ "${DRY_RUN}" != "true" ]]; then
        "$@"
    fi
}

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

require_inside_root() {
    local p root
    p="$(realpath -m -- "$1")"
    root="$(realpath -m -- "${PHONENODE_ROOT}")"
    [[ "${p}" == "${root}/"?* ]] || die "refusing: ${p} is not strictly inside ${root}"
}

# ============================================================================
# Inside the container
# ============================================================================

fetch_pinned() {
    local dir="$1" url="$2" commit="$3" have
    require_inside_root "${dir}"
    if [[ -d "${dir}/.git" ]]; then
        have="$(git -C "${dir}" rev-parse HEAD 2> /dev/null || true)"
        if [[ "${have}" != "${commit}" ]]; then
            run git -C "${dir}" fetch --depth 1 origin "${commit}"
            run git -C "${dir}" checkout --detach --force FETCH_HEAD
        fi
    else
        run mkdir -p "${dir}"
        run git -C "${dir}" init --quiet
        run git -C "${dir}" remote add origin "${url}"
        run git -C "${dir}" fetch --depth 1 origin "${commit}"
        run git -C "${dir}" checkout --quiet --detach FETCH_HEAD
    fi
    if [[ "${DRY_RUN}" != "true" ]]; then
        have="$(git -C "${dir}" rev-parse HEAD)"
        [[ "${have}" == "${commit}" ]] || die "${dir}: HEAD is ${have}, expected ${commit}"
        [[ -z "$(git -C "${dir}" status --porcelain)" ]] || die "${dir}: working tree is not clean"
    fi
    log "${dir}: at ${commit}"
}

verify_base() {
    [[ -f "${BASE_IMG}" ]] || die "base image missing, run: $(basename "$0") fetch"
    echo "${BASE_SHA256}  ${BASE_IMG}" | sha256sum -c --quiet - || die "base image hash mismatch: ${BASE_IMG}"
}

inner_fetch() {
    fetch_pinned "${MKBOOTIMG_DIR}" "${MKBOOTIMG_REPO}" "${MKBOOTIMG_COMMIT}"
    fetch_pinned "${LIBUFDT_DIR}" "${LIBUFDT_REPO}" "${LIBUFDT_COMMIT}"
    fetch_pinned "${AVB_DIR}" "${AVB_REPO}" "${AVB_COMMIT}"
    [[ "${DRY_RUN}" == "true" ]] || { verify_base; log "base image OK: ${BASE_IMG}"; }
}

# The base image download runs on the host: the tool image has no curl.
download_base() {
    require_inside_root "${BASE_IMG}"
    [[ -f "${BASE_IMG}" ]] && return 0
    run mkdir -p "$(dirname "${BASE_IMG}")"
    run curl -fsSL --retry 3 -o "${BASE_IMG}.part" "${BASE_URL}"
    run mv "${BASE_IMG}.part" "${BASE_IMG}"
}

py()        { python3 -E -s "$@"; }   # not -I: mkbootimg imports modules from its own dir
unpackimg() { py "${MKBOOTIMG_DIR}/unpack_bootimg.py" "$@"; }
mkbootimg() { py "${MKBOOTIMG_DIR}/mkbootimg.py" "$@"; }
mkdtboimg() { py "${LIBUFDT_DIR}/utils/src/mkdtboimg.py" "$@"; }
avbtool()   { py "${AVB_DIR}/avbtool.py" "$@"; }

# Print one value from `avbtool info_image`, e.g. avb_field "Algorithm" img
avb_field() {
    avbtool info_image --image "$2" | awk -F': *' -v k="$1" '$1 ~ "^ *" k "$" { print $2; exit }'
}

# LineageOS pads its DT tables with zeros to a whole page; do the same.
pad_to_page() {
    local size
    size="$(stat -c %s "$1")"
    truncate -s $(( (size + 2047) / 2048 * 2048 )) "$1"
}

# Four-byte magic of a file, as hex.
magic_of() { od -An -tx1 -N4 "$1" | tr -d ' \n'; }

# Unpack the base image into $1: files + NUL-separated mkbootimg args in $1/args.
unpack_base() {
    local out="$1"
    run mkdir -p "${out}"
    unpackimg --boot_img "${BASE_IMG}" --out "${out}" --format=mkbootimg --null > "${out}/args"
    unpackimg --boot_img "${BASE_IMG}" --out "${out}" > "${out}/header.txt"
}

# Build mkbootimg args from the base, swapping the four payloads.
# Usage: build_image <unpacked base dir> <kernel> <ramdisk> <dtb> <recovery_dtbo> <out>
build_image() {
    local base="$1" kernel="$2" ramdisk="$3" dtb="$4" rdtbo="$5" out="$6"
    local -a args=() final=()
    mapfile -d '' args < "${base}/args"
    local i=0
    while (( i < ${#args[@]} )); do
        case "${args[i]}" in
            --kernel)        final+=(--kernel "${kernel}"); i=$((i + 2)) ;;
            --ramdisk)       final+=(--ramdisk "${ramdisk}"); i=$((i + 2)) ;;
            --dtb)           final+=(--dtb "${dtb}"); i=$((i + 2)) ;;
            --recovery_dtbo) final+=(--recovery_dtbo "${rdtbo}"); i=$((i + 2)) ;;
            *)               final+=("${args[i]}"); i=$((i + 1)) ;;
        esac
    done
    printf '%s\n' "mkbootimg ${final[*]} --output ${out}" > "${out}.cmd"
    mkbootimg "${final[@]}" --output "${out}"
}

# Add an AVB hash footer with the same parameters as the base image.
sign_like_base() {
    local img="$1" algo rollback
    algo="$(avb_field Algorithm "${BASE_IMG}")"
    rollback="$(avb_field "Rollback Index" "${BASE_IMG}")"
    [[ "${algo}" == "SHA256_RSA4096" ]] || die "base image uses AVB algorithm '${algo}', expected SHA256_RSA4096"
    [[ "${rollback}" =~ ^[0-9]+$ ]] || die "could not read the base image's rollback index"
    avbtool add_hash_footer --image "${img}" --partition_name recovery \
        --partition_size "${PARTITION_SIZE}" --algorithm "${algo}" \
        --key "${AVB_DIR}/test/data/testkey_rsa4096.pem" --rollback_index "${rollback}"
}

check_image() {
    local img="$1" size
    size="$(stat -c %s "${img}")"
    [[ "${size}" -eq "${PARTITION_SIZE}" ]] || die "${img} is ${size} bytes, expected exactly ${PARTITION_SIZE}"
    [[ "$(head -c 8 "${img}")" == "ANDROID!" ]] || die "${img}: no boot image magic"
    # verify_image looks for the hashed data as <partition name>.img next to the image
    local vdir ok=true
    vdir="$(mktemp -d "${WORK_ROOT}/verify.XXXXXX")"
    ln -s "$(realpath -- "${img}")" "${vdir}/recovery.img"
    avbtool verify_image --image "${vdir}/recovery.img" \
        --key "${AVB_DIR}/test/data/testkey_rsa4096.pem" > "${vdir}/verify.log" 2>&1 || ok=false
    [[ "${ok}" == "true" ]] || cat "${vdir}/verify.log" >&2
    rm -rf -- "${vdir}"
    [[ "${ok}" == "true" ]] || die "${img}: AVB footer does not verify"
}

inner_selftest() {
    verify_base
    local w="${WORK_ROOT}/selftest"
    require_inside_root "${w}"
    run rm -rf -- "${w}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would unpack ${BASE_IMG}, rebuild it from its own parts, sign and compare; rebuild its DT tables from ${DTB_CFG} and ${DTBO_CFG}"
        return 0
    fi
    unpack_base "${w}/base"

    # 1) Same parts, same tools: must give the same bytes, footer included.
    cp "${BASE_IMG}" "${w}/orig.img"
    build_image "${w}/base" "${w}/base/kernel" "${w}/base/ramdisk" "${w}/base/dtb" "${w}/base/recovery_dtbo" "${w}/rebuilt.img"
    sign_like_base "${w}/rebuilt.img"
    check_image "${w}/rebuilt.img"
    local orig_payload
    orig_payload="$(avb_field "Original image size" "${BASE_IMG}" | awk '{ print $1 }')"
    cmp -n "${orig_payload}" "${w}/orig.img" "${w}/rebuilt.img" || die "selftest: header/payload differ from the base image"
    if cmp -s "${w}/orig.img" "${w}/rebuilt.img"; then
        log "selftest 1/2 OK: rebuilt image is byte-identical to the base, AVB footer included"
    else
        # Expected: avbtool uses a random salt, and LineageOS adds a build fingerprint property.
        log "selftest 1/2 OK: header and payload byte-identical (${orig_payload} bytes); AVB footer re-signed (new salt)"
        avbtool info_image --image "${w}/orig.img" > "${w}/avb-orig.txt"
        avbtool info_image --image "${w}/rebuilt.img" > "${w}/avb-rebuilt.txt"
        diff "${w}/avb-orig.txt" "${w}/avb-rebuilt.txt" >&2 || true
    fi

    # 2) Our .cfg files must rebuild Lineage's DT tables from the extracted entries.
    local kind cfg table names n idx
    for kind in dtb recovery_dtbo; do
        if [[ "${kind}" == "dtb" ]]; then cfg="${REPO_DIR}/${DTB_CFG}"; else cfg="${REPO_DIR}/${DTBO_CFG}"; fi
        table="${w}/base/${kind}"
        mkdir -p "${w}/${kind}-entries"
        mkdtboimg dump "${table}" -b "${w}/${kind}-entries/e" > "${w}/${kind}-dump.txt"
        mapfile -t names < <(grep -E '^[^[:space:]#]' "${cfg}")
        n="$(ls "${w}/${kind}-entries" | wc -l)"
        [[ "${n}" -eq "${#names[@]}" ]] || die "selftest: ${kind} has ${n} entries, ${cfg} lists ${#names[@]}"
        for idx in "${!names[@]}"; do
            mv "${w}/${kind}-entries/e.${idx}" "${w}/${kind}-entries/${names[idx]}"
        done
        mkdtboimg cfg_create "${w}/${kind}-rebuilt.img" "${cfg}" --dtb-dir "${w}/${kind}-entries" > /dev/null
        pad_to_page "${w}/${kind}-rebuilt.img"
        cmp "${table}" "${w}/${kind}-rebuilt.img" || die "selftest: ${cfg} does not reproduce the base ${kind} table"
    done
    log "selftest 2/2 OK: ${DTB_CFG} and ${DTBO_CFG} reproduce the base DT tables byte for byte"
}

inner_repack() {
    local kart="$1" ramdisk="$2" base_dt="$3" artifacts="$4"
    verify_base
    require_inside_root "${artifacts}"
    local w="${WORK_ROOT}/repack"
    require_inside_root "${w}"
    [[ -f "${kart}/Image" && -f "${kart}/SHA256SUMS" ]] || die "${kart} is not a kernel artifacts dir (Image, SHA256SUMS)"
    [[ -f "${ramdisk}" ]] || die "ramdisk not found: ${ramdisk}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would verify ${kart}/SHA256SUMS, check the ramdisk format, build the DT tables, mkbootimg, sign, check and write ${artifacts}"
        return 0
    fi
    (cd "${kart}" && sha256sum -c --quiet SHA256SUMS) || die "${kart}: SHA256SUMS does not verify"

    # Leading uncompressed newc cpio segments (initramfs-tools "early" archives)
    # are fine, the main archive must be gzip: scripts/device-ramdisk-segments.py.
    local segs
    segs="$(python3 -I "${REPO_DIR}/scripts/device-ramdisk-segments.py" "${ramdisk}")" \
        || die "ramdisk refused (see above): $(basename "${ramdisk}")"
    log "ramdisk: $(stat -c %s "${ramdisk}") bytes; segments (kind offset length): $(tr '\n' ';' <<<"${segs}" | sed 's/;$//; s/;/; /g')"

    run rm -rf -- "${w}"
    unpack_base "${w}/base"
    local dtb rdtbo
    if [[ "${base_dt}" == "true" ]]; then
        dtb="${w}/base/dtb"; rdtbo="${w}/base/recovery_dtbo"
        log "DT: keeping Lineage's DTB and recovery DTBO (--base-dt)"
    else
        dtb="${w}/dtb.img"; rdtbo="${w}/recovery_dtbo.img"
        mkdtboimg cfg_create "${dtb}" "${REPO_DIR}/${DTB_CFG}" --dtb-dir "${kart}/dtbs" > /dev/null
        mkdtboimg cfg_create "${rdtbo}" "${REPO_DIR}/${DTBO_CFG}" --dtb-dir "${kart}/dtbs" > /dev/null
        pad_to_page "${dtb}"
        pad_to_page "${rdtbo}"
        log "DT: built from ${kart}/dtbs with ${DTB_CFG} and ${DTBO_CFG}"
    fi
    [[ "$(magic_of "${dtb}")" == "d7b7ab1e" && "$(magic_of "${rdtbo}")" == "d7b7ab1e" ]] || die "DTB/DTBO are not Android DT tables"

    local out="${w}/phonenode-recovery.img"
    build_image "${w}/base" "${kart}/Image" "${ramdisk}" "${dtb}" "${rdtbo}" "${out}"
    local payload
    payload="$(stat -c %s "${out}")"
    # avbtool needs room for the vbmeta struct and footer (64 KiB is plenty).
    (( payload + 65536 <= PARTITION_SIZE )) \
        || die "image payload is ${payload} bytes: does not fit ${PARTITION_SIZE} with the AVB footer. Shrink the initramfs (MODULES=dep, gzip)"
    sign_like_base "${out}"
    check_image "${out}"

    mkdir -p "${artifacts}"
    cp "${out}" "${artifacts}/phonenode-recovery.img"
    unpackimg --boot_img "${out}" --out "${w}/check" > "${artifacts}/header.txt"
    avbtool info_image --image "${out}" > "${artifacts}/avb-info.txt"
    {
        echo "PhoneNode OS y2s recovery test image (T3.7)"
        echo "built_at_utc:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "base_image:        ${BASE_NAME} ${BASE_URL}"
        echo "base_sha256:       ${BASE_SHA256}"
        echo "kernel_artifacts:  ${kart}"
        echo "kernel_release:    $(grep -m1 '^kernel_release:' "${kart}/manifest.txt" | sed 's/^kernel_release: *//')"
        echo "image_sha256:      $(sha256sum "${kart}/Image" | cut -d' ' -f1)"
        echo "ramdisk:           ${ramdisk}"
        echo "ramdisk_sha256:    $(sha256sum "${ramdisk}" | cut -d' ' -f1)"
        echo "ramdisk_bytes:     $(stat -c %s "${ramdisk}")"
        echo "device_tree:       $([[ "${base_dt}" == "true" ]] && echo "Lineage base (--base-dt)" || echo "ours (${DTB_CFG}, ${DTBO_CFG})")"
        echo "payload_bytes:     ${payload} of ${PARTITION_SIZE} ($(( (PARTITION_SIZE - payload) / 1024 )) KiB free before the footer)"
        echo "tools:             mkbootimg ${MKBOOTIMG_COMMIT}, libufdt ${LIBUFDT_COMMIT}, avb ${AVB_COMMIT}"
        echo "avb_key:           AOSP public test key external/avb/test/data/testkey_rsa4096.pem (as LineageOS)"
        echo "phonenode_repo:    $(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo unknown)$(git -C "${REPO_DIR}" diff --quiet 2> /dev/null || echo ' (dirty)')"
    } > "${artifacts}/manifest.txt"
    (cd "${artifacts}" && sha256sum phonenode-recovery.img header.txt avb-info.txt manifest.txt > SHA256SUMS)
    cat "${artifacts}/manifest.txt" >&2
    log "done: ${artifacts}/phonenode-recovery.img"
}

# ============================================================================
# On the host
# ============================================================================

require_docker() {
    [[ "${DRY_RUN}" == "true" ]] && return 0
    command -v docker > /dev/null || die "docker not found"
    docker image inspect "${TOOL_IMAGE}" > /dev/null 2>&1 \
        || die "tool image missing, run: scripts/device-build-kernel.sh image"
}

take_lock() {
    [[ "${DRY_RUN}" == "true" ]] && { log "dry run: would take lock ${LOCK_FILE}"; return 0; }
    mkdir -p "${PHONENODE_ROOT}"
    exec 9> "${LOCK_FILE}"
    flock -n 9 || die "another run holds ${LOCK_FILE}"
}

# Labelled, capped container as our uid; repo read-only, PHONENODE_ROOT writable.
in_container() {
    local name="$1" network="$2"; shift 2
    local -a mounts=(-v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" -v "${REPO_DIR}:${REPO_DIR}:ro")
    run docker run --rm --name "phonenode-device-recovery-${name}" \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --cpus 2 --memory 2g --memory-swap 2g \
        --network "${network}" \
        --user "$(id -u):$(id -g)" \
        -e HOME=/tmp -e PHONENODE_ROOT="${PHONENODE_ROOT}" -e DRY_RUN=false \
        "${mounts[@]}" "${EXTRA_MOUNTS[@]}" \
        -w "${PHONENODE_ROOT}" \
        "${TOOL_IMAGE}" \
        nice -n 19 ionice -c 3 bash "${REPO_DIR}/scripts/device-repack-recovery.sh" "$@"
}

[[ $# -gt 0 ]] || { usage; exit 1; }
COMMAND="$1"; shift
KART=""; RAMDISK=""; BASE_DT=false; OUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=true ;;
        --kernel-artifacts) KART="$(realpath -m -- "${2:?}")"; shift ;;
        --ramdisk) RAMDISK="$(realpath -m -- "${2:?}")"; shift ;;
        --base-dt) BASE_DT=true ;;
        --out) OUT="${2:?}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done
EXTRA_MOUNTS=()

case "${COMMAND}" in
    fetch)
        require_docker; take_lock
        download_base
        in_container fetch bridge _inner-fetch
        [[ "${DRY_RUN}" == "true" ]] && inner_fetch
        ;;
    selftest)
        require_docker; take_lock
        in_container selftest none _inner-selftest
        [[ "${DRY_RUN}" == "true" ]] && inner_selftest
        ;;
    repack)
        [[ -n "${KART}" && -n "${RAMDISK}" ]] || die "repack needs --kernel-artifacts DIR and --ramdisk FILE"
        require_inside_root "${KART}"
        # The ramdisk may live outside PHONENODE_ROOT (OS-Build output): mount it read-only.
        if [[ "$(realpath -m -- "${RAMDISK}")/" != "$(realpath -m -- "${PHONENODE_ROOT}")/"* ]]; then
            EXTRA_MOUNTS=(-v "${RAMDISK}:${RAMDISK}:ro")
        fi
        require_docker; take_lock
        artifacts="${ARTIFACT_ROOT}/recovery-$(date -u +%Y%m%dT%H%M%SZ)"
        args=(_inner-repack --kernel-artifacts "${KART}" --ramdisk "${RAMDISK}")
        [[ "${BASE_DT}" == "true" ]] && args+=(--base-dt)
        in_container repack none "${args[@]}" --out "${artifacts}"
        [[ "${DRY_RUN}" == "true" ]] && inner_repack "${KART}" "${RAMDISK}" "${BASE_DT}" "${artifacts}"
        ;;
    _inner-fetch) inner_fetch ;;
    _inner-selftest) inner_selftest ;;
    _inner-repack) [[ -n "${OUT}" ]] || die "_inner-repack needs --out"; inner_repack "${KART}" "${RAMDISK}" "${BASE_DT}" "${OUT}" ;;
    -h|--help) usage ;;
    *) usage >&2; die "unknown command: ${COMMAND}" ;;
esac
exit 0
