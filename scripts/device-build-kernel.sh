#!/usr/bin/env bash
# Build the downstream Galaxy S20+ (SM-G985F, y2s) kernel for PhoneNode OS (T3.6).
#
# Source:    LineageOS android_kernel_samsung_universal9830 (Linux 4.19.325),
#            pinned commit below.
# Config:    exynos9830_defconfig + y2s.config (both from the tree)
#            + device/common/phonenode.config (tiers required, bringup and
#              recommended; =m turned into =y so the initramfs needs no modules)
#            + device/samsung-y2s/y2s-phonenode.config (cmdline, SELinux bootparam,
#              no fbcon)
# Patches:   device/samsung-y2s/kernel-patches/*.patch, applied in name order
#            on a clean checkout before every build. uname -r then ends in
#            -g<commit>-p<hash of the patches> (written to .scmversion).
# Toolchain: LineageOS clang-r416183b prebuilt, LLVM=1 LLVM_IAS=1 (anything else
#            builds a kernel that never starts on this bootloader, see
#            docs/build/03-device.md), gcc-4.9 prebuilt on PATH as in the known-good
#            recipe. All pinned by commit.
#
# Runs on an x86_64 Linux host with Docker. Cross-compiles inside a container:
# no binfmt/QEMU, no sudo, nothing installed on the host.
#
# Host footprint (everything is ours):
#   image      phonenode/device-kernel-builder:3  (device/kernel-builder/Dockerfile)
#   containers phonenode-device-kernel-*, removed on exit (--rm),
#              labels org.phonenode.owner=device, project=phonenode
#   limits     --cpus 6 --memory 12g, nice 19 + ionice idle inside
#   files      ~/phonenode/device/{src,build,artifacts}/ and a lock file
#
# Usage:
#   scripts/device-build-kernel.sh image    [--dry-run]   build the tool image
#   scripts/device-build-kernel.sh fetch    [--dry-run]   fetch pinned kernel + toolchains
#   scripts/device-build-kernel.sh build    [--dry-run]   configure, check, compile, collect
#   scripts/device-build-kernel.sh all      [--dry-run]   image + fetch + build
#   scripts/device-build-kernel.sh status                 our containers, image, disk use
#   scripts/device-build-kernel.sh clean    [--dry-run]   remove the build dir (sources and artifacts kept)
#   scripts/device-build-kernel.sh export ARTIFACTS [--dry-run]
#                          device-kernel export for OS-Build (T3.7) from a build's
#                          artifacts dir; the build tree must still match it
#
# Outputs (artifacts/<UTC time>-<kernel commit>/): Image, dtbs/, config,
# patches/, kconfig-check.txt, merge-warnings.txt, build.log, manifest.txt,
# SHA256SUMS.
#
# Export (artifacts/device-kernel-y2s-<UTC time>/), the layout
# os/phone/umbrelos-base-phone.Dockerfile takes as its device-kernel context:
#   KERNEL_VERSION               <kver>
#   boot/config-<kver>           the kernel .config
#   lib/modules/<kver>/modules.* from modules_install + depmod. No .ko files:
#                                this config has no =m options, so it is only
#                                modules.builtin (lets modprobe accept built-in
#                                drivers), an empty modules.order, and depmod's
#                                index files
#   USB_FUNCTION                 USB gadget function this kernel supports for
#                                the rootfs gadget (EXPORT_USB_FUNCTION below);
#                                os-build-phone.sh takes it as its default
#   Image, vmlinuz -> Image      the kernel (the same bytes as in ARTIFACTS)
#   manifest.txt, modules.log, SHA256SUMS
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# --- Pins (resolved 2027-01-01) ---------------------------------------------
KERNEL_REPO="https://github.com/LineageOS/android_kernel_samsung_universal9830.git"
KERNEL_COMMIT="0d6cd86ea14b8ff28f9099a4c122cd7d96d71434"   # lineage-23.2 HEAD
CLANG_REPO="https://github.com/LineageOS/android_prebuilts_clang_kernel_linux-x86_clang-r416183b.git"
CLANG_COMMIT="54220fd601050b350b2af7adc913089ebf0e7aed"    # lineage-20.0 HEAD
GCC_REPO="https://github.com/LineageOS/android_prebuilts_gcc_linux-x86_aarch64_aarch64-linux-android-4.9.git"
GCC_COMMIT="5e030eafe024784a73cdf47e6936ac0dbfc763dc"      # lineage-19.1 HEAD

TOOL_IMAGE="phonenode/device-kernel-builder:3"
OWNER_LABEL="org.phonenode.owner=device"
DEFCONFIG="exynos9830_defconfig"
DEVICE_CONFIG="y2s.config"
COMMON_FRAGMENT="device/common/phonenode.config"
DEVICE_FRAGMENT="device/samsung-y2s/y2s-phonenode.config"
KERNEL_PATCH_DIR="device/samsung-y2s/kernel-patches"
MERGE_TIERS="required bringup recommended"
# USB gadget function for the rootfs (export file USB_FUNCTION). rndis, because
# this kernel's f_ncm has half an OS-descriptor backport: no interface.ncm, and
# os_desc/use=1 with NCM is a NULL write in ncm_bind() (f_ncm.c:1557-1559), so
# Windows 10 can't get WINNCM. Back to ncm after T3.12 (docs/decisions.md).
EXPORT_USB_FUNCTION="rndis"

PHONENODE_ROOT="${PHONENODE_ROOT:-${HOME}/phonenode/device}"
CPUS=6
MEMORY="12g"
JOBS=6
MIN_FREE_GB=20
# Stock LineageOS Image is ~42.5 MB. The recovery partition is 65.8 MiB and
# must also hold the initramfs and DTB, so refuse anything that can't fit.
IMAGE_MAX_BYTES=$((60 * 1024 * 1024))
IMAGE_WARN_BYTES=46000000
DRY_RUN="${DRY_RUN:-false}"

log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
warn() { printf '[%s] WARNING: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }

# Print a command, shell-quoted, and run it unless DRY_RUN=true.
run() {
    printf '+' >&2
    printf ' %q' "$@" >&2
    printf '\n' >&2
    if [[ "${DRY_RUN}" != "true" ]]; then
        "$@"
    fi
}

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

# Paths we write to must be strictly inside PHONENODE_ROOT.
require_inside_root() {
    local p root
    p="$(realpath -m -- "$1")"
    root="$(realpath -m -- "${PHONENODE_ROOT}")"
    [[ "${p}" == "${root}/"?* ]] || die "refusing: ${p} is not strictly inside ${root}"
}

SRC_DIR="${PHONENODE_ROOT}/src"
KERNEL_DIR="${SRC_DIR}/kernel"
CLANG_DIR="${SRC_DIR}/clang-r416183b"
GCC_DIR="${SRC_DIR}/aarch64-linux-android-4.9"
BUILD_DIR="${PHONENODE_ROOT}/build/y2s"
ARTIFACT_ROOT="${PHONENODE_ROOT}/artifacts"
LOCK_FILE="${PHONENODE_ROOT}/.device-build-kernel.lock"

# ============================================================================
# Inside the container
# ============================================================================

# Clone a repo at exactly one commit, or verify an existing checkout.
fetch_pinned() {
    local dir="$1" url="$2" commit="$3" have
    require_inside_root "${dir}"
    if [[ -d "${dir}/.git" ]]; then
        have="$(git -C "${dir}" rev-parse HEAD 2> /dev/null || true)"
        if [[ "${have}" == "${commit}" ]]; then
            log "${dir}: already at ${commit}"
        else
            log "${dir}: at ${have:-nothing}, moving to ${commit}"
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
}

inner_fetch() {
    # Undo the patches of an earlier build; the next build applies them again.
    if [[ -d "${KERNEL_DIR}/.git" ]]; then
        run git -C "${KERNEL_DIR}" reset --quiet --hard
        run rm -f "${KERNEL_DIR}/.scmversion"
    fi
    fetch_pinned "${KERNEL_DIR}" "${KERNEL_REPO}" "${KERNEL_COMMIT}"
    fetch_pinned "${CLANG_DIR}" "${CLANG_REPO}" "${CLANG_COMMIT}"
    fetch_pinned "${GCC_DIR}" "${GCC_REPO}" "${GCC_COMMIT}"
}

# Our kernel patches, in name order (NUL-free paths), into the named array.
kernel_patches() {
    local -n _list="$1"
    _list=()
    [[ -d "${REPO_DIR}/${KERNEL_PATCH_DIR}" ]] || return 0
    mapfile -d '' -t _list < <(find "${REPO_DIR}/${KERNEL_PATCH_DIR}" -maxdepth 1 -type f -name '*.patch' -print0 | LC_ALL=C sort -z)
}

# The local version the build gets from .scmversion: -g<commit>, plus
# -p<first 8 hex of sha256 over the patches> when there are any.
scm_version() {
    local patches
    kernel_patches patches
    printf -- '-g%s' "${KERNEL_COMMIT:0:12}"
    (( ${#patches[@]} == 0 )) || printf -- '-p%s' "$(cat -- "${patches[@]}" | sha256sum | cut -c1-8)"
}

# Start from the pinned commit, apply our patches, write .scmversion.
prepare_kernel_tree() {
    local patches p
    kernel_patches patches
    run git -C "${KERNEL_DIR}" reset --quiet --hard "${KERNEL_COMMIT}"
    run rm -f "${KERNEL_DIR}/.scmversion"
    [[ "${DRY_RUN}" == "true" || -z "$(git -C "${KERNEL_DIR}" status --porcelain)" ]] \
        || die "${KERNEL_DIR} has untracked files; not ours to delete, move them away"
    for p in "${patches[@]}"; do
        log "patch: ${p##*/}"
        run git -C "${KERNEL_DIR}" apply --whitespace=error-all "${p}"
    done
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would write $(scm_version) to ${KERNEL_DIR}/.scmversion"
    else
        scm_version > "${KERNEL_DIR}/.scmversion"
    fi
}

# The kernel tree must still hold exactly the build's patches (for export).
check_kernel_tree() {
    local patches i
    kernel_patches patches
    [[ "$(cat "${KERNEL_DIR}/.scmversion" 2> /dev/null)" == "$(scm_version)" ]] \
        || die "${KERNEL_DIR}/.scmversion is not $(scm_version): the patches changed since the build, rebuild first"
    for (( i = ${#patches[@]} - 1; i >= 0; i-- )); do
        git -C "${KERNEL_DIR}" apply --reverse --check "${patches[i]}" 2> /dev/null \
            || die "${patches[i]##*/} is not applied in ${KERNEL_DIR}: rebuild first"
    done
}

# The common fragment, reduced to the tiers we merge, with =m turned into =y.
write_common_fragment() {
    local out="$1"
    awk -v tiers=" ${MERGE_TIERS} " '
        /^# @tier / { keep = index(tiers, " " $3 " ") > 0; next }
        !keep { next }
        /^CONFIG_[A-Za-z0-9_]+=m$/ { sub(/=m$/, "=y"); print; next }
        /^CONFIG_[A-Za-z0-9_]+=/ { print; next }
        /^# CONFIG_[A-Za-z0-9_]+ is not set$/ { print; next }
    ' "${REPO_DIR}/${COMMON_FRAGMENT}" > "${out}"
}

inner_build() {
    local artifacts="$1"
    require_inside_root "${BUILD_DIR}"
    require_inside_root "${artifacts}"
    local checker="${REPO_DIR}/scripts/device-check-kconfig.sh"
    local kmake=(make -C "${KERNEL_DIR}" "O=${BUILD_DIR}" ARCH=arm64 LLVM=1 LLVM_IAS=1)
    local nice_kmake=(nice -n 19 ionice -c 3 "${kmake[@]}")

    export PATH="${CLANG_DIR}/bin:${GCC_DIR}/bin:${PATH}"
    export KBUILD_BUILD_USER="phonenode"
    export KBUILD_BUILD_HOST="phonenode-builder"
    if [[ "${DRY_RUN}" != "true" ]]; then
        KBUILD_BUILD_TIMESTAMP="$(git -C "${KERNEL_DIR}" log -1 --format=%cd --date=rfc2822)"
        export KBUILD_BUILD_TIMESTAMP
        [[ "$(git -C "${KERNEL_DIR}" rev-parse HEAD)" == "${KERNEL_COMMIT}" ]] || die "kernel source is not at ${KERNEL_COMMIT}, run fetch"
        [[ -x "${CLANG_DIR}/bin/clang" ]] || die "clang missing, run fetch"
        clang --version | head -n 1 >&2
    fi
    prepare_kernel_tree

    run mkdir -p "${BUILD_DIR}" "${artifacts}/dtbs" "${artifacts}/patches"

    log "configure: ${DEFCONFIG} + ${DEVICE_CONFIG} + ${COMMON_FRAGMENT} (${MERGE_TIERS}) + ${DEVICE_FRAGMENT}"
    local common="${BUILD_DIR}/phonenode-common.merge.config"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would write ${common}"
    else
        write_common_fragment "${common}"
    fi
    run "${kmake[@]}" "${DEFCONFIG}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        run "${KERNEL_DIR}/scripts/kconfig/merge_config.sh" -m -O "${BUILD_DIR}" "${BUILD_DIR}/.config" \
            "${KERNEL_DIR}/arch/arm64/configs/${DEVICE_CONFIG}" "${common}" "${REPO_DIR}/${DEVICE_FRAGMENT}"
    else
        # merge_config.sh resolves relative paths from the kernel tree
        (cd "${KERNEL_DIR}" && run ./scripts/kconfig/merge_config.sh -m -O "${BUILD_DIR}" "${BUILD_DIR}/.config" \
            "arch/arm64/configs/${DEVICE_CONFIG}" "${common}" "${REPO_DIR}/${DEVICE_FRAGMENT}") \
            > "${artifacts}/merge.log" 2>&1 || { cat "${artifacts}/merge.log" >&2; die "merge_config.sh failed"; }
    fi
    run "${kmake[@]}" olddefconfig

    # --- Gates: check the final .config, never what was asked for ---------
    if [[ "${DRY_RUN}" != "true" ]]; then
        # What olddefconfig dropped (missing dependency or symbol not in 4.19).
        local sym want
        : > "${artifacts}/merge-warnings.txt"
        grep -hE '^(CONFIG_[A-Za-z0-9_]+=|# CONFIG_[A-Za-z0-9_]+ is not set$)' \
            "${KERNEL_DIR}/arch/arm64/configs/${DEVICE_CONFIG}" "${common}" "${REPO_DIR}/${DEVICE_FRAGMENT}" |
        tr -d '\r' | sed 's/[[:space:]]*$//' |   # the tree's y2s.config has CRLF line endings
        while IFS= read -r want; do
            sym="$(sed -E 's/^# (CONFIG_[A-Za-z0-9_]+) is not set$/\1/; s/=.*//' <<< "${want}")"
            if [[ "${want}" == "# "* ]]; then
                grep -qE "^${sym}=[ym]" "${BUILD_DIR}/.config" && echo "wanted off, is on: $(grep -E "^${sym}=" "${BUILD_DIR}/.config")"
            else
                grep -qxF "${want}" "${BUILD_DIR}/.config" || echo "wanted ${want}, got: $(grep -E "^(# )?${sym}[= ]" "${BUILD_DIR}/.config" || echo 'absent')"
            fi
        done >> "${artifacts}/merge-warnings.txt" || true
        log "$(wc -l < "${artifacts}/merge-warnings.txt") requested options did not survive olddefconfig (see merge-warnings.txt)"

        grep -q '^CONFIG_LTO_CLANG=y$' "${BUILD_DIR}/.config" \
            || die "CONFIG_LTO_CLANG is not set after olddefconfig. Without LTO the image does not boot on this device. Is ld.lld in use?"

        {
            echo "== ${COMMON_FRAGMENT}"
            bash "${checker}" "${BUILD_DIR}/.config" "${REPO_DIR}/${COMMON_FRAGMENT}" || echo "RESULT: required options missing"
            echo
            echo "== ${DEVICE_FRAGMENT}"
            bash "${checker}" "${BUILD_DIR}/.config" "${REPO_DIR}/${DEVICE_FRAGMENT}" || echo "RESULT: required options missing"
        } > "${artifacts}/kconfig-check.txt"
        cat "${artifacts}/kconfig-check.txt" >&2
        grep -q '^RESULT: required options missing' "${artifacts}/kconfig-check.txt" \
            && die "required kernel options are missing (kconfig-check.txt). Not compiling."
        log "all required options met, LTO on"
    fi

    # --- Compile ------------------------------------------------------------
    log "compile: Image dtbs with -j${JOBS} (log: ${artifacts}/build.log)"
    if [[ "${DRY_RUN}" == "true" ]]; then
        run "${nice_kmake[@]}" -j"${JOBS}" Image dtbs
    else
        run "${nice_kmake[@]}" -j"${JOBS}" Image dtbs > "${artifacts}/build.log" 2>&1 || {
            grep -E 'error:|Error [0-9]' "${artifacts}/build.log" | tail -n 20 >&2
            die "build failed, see ${artifacts}/build.log"
        }
    fi

    # --- Collect ------------------------------------------------------------
    local image="${BUILD_DIR}/arch/arm64/boot/Image"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would check the Image size, copy Image, dtbs, .config, write manifest.txt and SHA256SUMS to ${artifacts}"
        return 0
    fi
    [[ -f "${image}" ]] || die "no Image produced"
    local size
    size="$(stat -c %s "${image}")"
    (( size <= IMAGE_MAX_BYTES )) || die "Image is ${size} bytes, over ${IMAGE_MAX_BYTES}: won't fit the recovery partition with an initramfs"
    (( size <= IMAGE_WARN_BYTES )) || warn "Image is ${size} bytes, stock is ~42.5 MB. Check LTO and what the fragment added."
    log "Image: ${size} bytes"

    cp "${image}" "${artifacts}/Image"
    cp "${BUILD_DIR}/.config" "${artifacts}/config"
    cp "${BUILD_DIR}/System.map" "${artifacts}/System.map"
    local patches p
    kernel_patches patches
    (( ${#patches[@]} == 0 )) || cp -- "${patches[@]}" "${artifacts}/patches/"
    (cd "${BUILD_DIR}/arch/arm64/boot/dts" && find . \( -name '*.dtb' -o -name '*.dtbo' \) -print0 |
        xargs -0 -r cp --parents -t "${artifacts}/dtbs/")
    {
        echo "PhoneNode OS downstream kernel build (T3.6)"
        echo "built_at_utc:    $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "kernel_release:  $(cat "${BUILD_DIR}/include/config/kernel.release")"
        echo "kernel_repo:     ${KERNEL_REPO}"
        echo "kernel_commit:   ${KERNEL_COMMIT}"
        echo "clang_repo:      ${CLANG_REPO}"
        echo "clang_commit:    ${CLANG_COMMIT}"
        echo "clang_version:   $(clang --version | head -n 1)"
        echo "gcc_repo:        ${GCC_REPO}"
        echo "gcc_commit:      ${GCC_COMMIT}"
        for p in "${patches[@]}"; do
            echo "kernel_patch:    ${p##*/} $(sha256sum "${p}" | cut -d' ' -f1)"
        done
        echo "scm_version:     $(scm_version)"
        echo "phonenode_repo:  $(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo unknown)$(git -C "${REPO_DIR}" diff --quiet 2> /dev/null || echo ' (dirty)')"
        echo "make:            make ARCH=arm64 LLVM=1 LLVM_IAS=1 ${DEFCONFIG} + merge_config ${DEVICE_CONFIG} ${COMMON_FRAGMENT}[${MERGE_TIERS}; m->y] ${DEVICE_FRAGMENT} + olddefconfig; Image dtbs"
        echo "cmdline:         $(grep '^CONFIG_CMDLINE=' "${BUILD_DIR}/.config")"
        echo "image_bytes:     ${size}"
        echo "tool_image:      ${TOOL_IMAGE}"
    } > "${artifacts}/manifest.txt"
    (cd "${artifacts}" && find . -type f ! -name SHA256SUMS -printf '%P\n' | sort | xargs -d '\n' sha256sum > SHA256SUMS)
    log "done: ${artifacts}"
    cat "${artifacts}/manifest.txt" >&2
}

inner_export() {
    local kart="$1" out="$2"
    require_inside_root "${BUILD_DIR}"
    require_inside_root "${kart}"
    require_inside_root "${out}"
    local kmake=(nice -n 19 ionice -c 3 make -C "${KERNEL_DIR}" "O=${BUILD_DIR}" ARCH=arm64 LLVM=1 LLVM_IAS=1)
    export PATH="${CLANG_DIR}/bin:${GCC_DIR}/bin:${PATH}"
    export KBUILD_BUILD_USER="phonenode"
    export KBUILD_BUILD_HOST="phonenode-builder"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would check ${kart} against ${BUILD_DIR}, make modules, modules_install + depmod into ${out}, add config, Image, KERNEL_VERSION, manifest, SHA256SUMS"
        return 0
    fi
    KBUILD_BUILD_TIMESTAMP="$(git -C "${KERNEL_DIR}" log -1 --format=%cd --date=rfc2822)"
    export KBUILD_BUILD_TIMESTAMP
    [[ "$(git -C "${KERNEL_DIR}" rev-parse HEAD)" == "${KERNEL_COMMIT}" ]] || die "kernel source is not at ${KERNEL_COMMIT}"
    check_kernel_tree
    [[ -f "${kart}/Image" && -f "${kart}/config" && -f "${kart}/SHA256SUMS" ]] || die "${kart} is not a kernel artifacts dir"
    (cd "${kart}" && sha256sum -c --quiet SHA256SUMS) || die "${kart}: SHA256SUMS does not verify"
    local image="${BUILD_DIR}/arch/arm64/boot/Image"
    cmp -s "${BUILD_DIR}/.config" "${kart}/config" || die "the build tree's .config is not ${kart}/config: rebuild, then export the new artifacts"
    cmp -s "${image}" "${kart}/Image" || die "the build tree's Image is not ${kart}/Image: rebuild, then export the new artifacts"
    [[ ! -e "${out}" ]] || die "${out} exists"
    grep -q '=m$' "${kart}/config" && warn "config has =m options: their .ko files will be in the export"

    local kver
    kver="$(cat "${BUILD_DIR}/include/config/kernel.release")"
    grep -qx "kernel_release:  ${kver}" "${kart}/manifest.txt" || die "kernel release ${kver} does not match ${kart}/manifest.txt"
    run mkdir -p "${out}/boot"
    log "make modules (log: ${out}/modules.log)"
    "${kmake[@]}" -j"${JOBS}" modules > "${out}/modules.log" 2>&1 || { tail -n 20 "${out}/modules.log" >&2; die "make modules failed"; }
    cmp -s "${image}" "${kart}/Image" || die "make modules changed the Image: the export would not match ${kart}"
    "${kmake[@]}" INSTALL_MOD_PATH="${out}" DEPMOD=/bin/true modules_install >> "${out}/modules.log" 2>&1 \
        || { tail -n 20 "${out}/modules.log" >&2; die "modules_install failed"; }
    # build/source point into this server's build tree: meaningless in the rootfs.
    rm -f "${out}/lib/modules/${kver}/build" "${out}/lib/modules/${kver}/source"
    /sbin/depmod -b "${out}" "${kver}"
    cp "${kart}/config" "${out}/boot/config-${kver}"
    cp "${kart}/Image" "${out}/Image"
    ln -s Image "${out}/vmlinuz"
    printf '%s\n' "${kver}" > "${out}/KERNEL_VERSION"
    printf '%s\n' "${EXPORT_USB_FUNCTION}" > "${out}/USB_FUNCTION"
    local nko nbuiltin
    nko="$(find "${out}/lib/modules" -name '*.ko*' | wc -l)"
    nbuiltin="$(wc -l < "${out}/lib/modules/${kver}/modules.builtin")"
    {
        echo "PhoneNode OS device-kernel export for OS-Build (T3.7)"
        echo "exported_at_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "kernel_release:  ${kver}"
        echo "from_artifacts:  ${kart}"
        echo "image_sha256:    $(sha256sum "${out}/Image" | cut -d' ' -f1)"
        echo "modules:         ${nko} loadable (.ko), ${nbuiltin} built-in listed in modules.builtin"
        echo "initramfs-modules: none (no loadable modules)"
        echo "usb_function:    ${EXPORT_USB_FUNCTION} (f_ncm lacks OS descriptors on this kernel; T3.12)"
        echo "phonenode_repo:  $(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo unknown)"
        echo "tool_image:      ${TOOL_IMAGE}"
        echo "depmod:          $(/sbin/depmod -V | head -n 1)"
    } > "${out}/manifest.txt"
    (cd "${out}" && find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS)
    log "done: ${out}"
    cat "${out}/manifest.txt" >&2
}

# ============================================================================
# On the host
# ============================================================================

require_docker() {
    [[ "${DRY_RUN}" == "true" ]] && return 0
    command -v docker > /dev/null || die "docker not found"
    docker info > /dev/null 2>&1 || die "this user can't reach the docker daemon"
}

require_tool_image() {
    [[ "${DRY_RUN}" == "true" ]] && return 0
    docker image inspect "${TOOL_IMAGE}" > /dev/null 2>&1 || die "tool image missing, run: $(basename "$0") image"
}

take_lock() {
    [[ "${DRY_RUN}" == "true" ]] && { log "dry run: would take lock ${LOCK_FILE}"; return 0; }
    command -v flock > /dev/null || die "flock not found (util-linux)"
    mkdir -p "${PHONENODE_ROOT}"
    exec 9> "${LOCK_FILE}"
    flock -n 9 || die "another run holds ${LOCK_FILE}"
}

check_free_space() {
    [[ "${DRY_RUN}" == "true" ]] && return 0
    mkdir -p "${PHONENODE_ROOT}"
    local free_kb
    free_kb="$(df -Pk "${PHONENODE_ROOT}" | awk 'NR == 2 { print $4 }')"
    (( free_kb >= MIN_FREE_GB * 1024 * 1024 )) || die "less than ${MIN_FREE_GB} GB free under ${PHONENODE_ROOT}"
}

# Run this script's inner command in a labelled, capped container as our uid.
# The repo checkout is mounted read-only; only PHONENODE_ROOT is writable.
in_container() {
    local name="$1" network="$2"; shift 2
    run docker run --rm --name "phonenode-device-kernel-${name}" \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --cpus "${CPUS}" --memory "${MEMORY}" --memory-swap "${MEMORY}" \
        --network "${network}" \
        --user "$(id -u):$(id -g)" \
        -e HOME=/tmp -e PHONENODE_ROOT="${PHONENODE_ROOT}" -e DRY_RUN=false \
        -v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" \
        -v "${REPO_DIR}:${REPO_DIR}:ro" \
        -w "${PHONENODE_ROOT}" \
        "${TOOL_IMAGE}" \
        bash "${REPO_DIR}/scripts/device-build-kernel.sh" "$@"
}

cmd_image() {
    require_docker
    run docker build \
        --label "${OWNER_LABEL}" --label project=phonenode \
        -t "${TOOL_IMAGE}" "${REPO_DIR}/device/kernel-builder"
}

cmd_fetch() {
    require_docker
    require_tool_image
    check_free_space
    take_lock
    in_container fetch bridge _inner-fetch
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: inside the container, _inner-fetch would do:"
        inner_fetch
    fi
}

cmd_build() {
    require_docker
    require_tool_image
    check_free_space
    take_lock
    local artifacts
    artifacts="${ARTIFACT_ROOT}/$(date -u +%Y%m%dT%H%M%SZ)-${KERNEL_COMMIT:0:12}"
    require_inside_root "${artifacts}"
    # The build needs no network: sources and toolchains are already fetched.
    in_container build none _inner-build "${artifacts}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: inside the container, _inner-build would do:"
        inner_build "${artifacts}"
    fi
}

cmd_export() {
    [[ ${#ARGS[@]} -eq 1 ]] || die "usage: $(basename "$0") export ARTIFACTS_DIR"
    require_docker
    require_tool_image
    take_lock
    local kart out
    kart="$(realpath -m -- "${ARGS[0]}")"
    out="${ARTIFACT_ROOT}/device-kernel-y2s-$(date -u +%Y%m%dT%H%M%SZ)"
    require_inside_root "${kart}"
    require_inside_root "${out}"
    in_container export none _inner-export "${kart}" "${out}"
    [[ "${DRY_RUN}" == "true" ]] && inner_export "${kart}" "${out}"
    return 0
}

cmd_status() {
    docker ps -a --filter "label=${OWNER_LABEL}" --format '{{.Names}}\t{{.Status}}\t{{.Image}}' || true
    docker image ls "${TOOL_IMAGE%%:*}" || true
    du -sh "${SRC_DIR}"/* "${BUILD_DIR}" "${ARTIFACT_ROOT}" 2> /dev/null || true
    ls -1d "${ARTIFACT_ROOT}"/*/ 2> /dev/null | tail -n 5 || true
}

cmd_clean() {
    require_inside_root "${BUILD_DIR}"
    take_lock
    run rm -rf -- "${BUILD_DIR}"
}

# ============================================================================

[[ $# -gt 0 ]] || { usage; exit 1; }
COMMAND="$1"; shift
ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done

case "${COMMAND}" in
    image)  cmd_image ;;
    fetch)  cmd_fetch ;;
    build)  cmd_build ;;
    all)    cmd_image; cmd_fetch; cmd_build ;;
    status) cmd_status ;;
    clean)  cmd_clean ;;
    export) cmd_export ;;
    _inner-fetch) inner_fetch ;;
    _inner-export) [[ ${#ARGS[@]} -eq 2 ]] || die "_inner-export needs the artifacts and output dirs"; inner_export "${ARGS[0]}" "${ARGS[1]}" ;;
    _inner-build) [[ ${#ARGS[@]} -eq 1 ]] || die "_inner-build needs the artifact dir"; inner_build "${ARGS[0]}" ;;
    -h|--help) usage ;;
    *) usage >&2; die "unknown command: ${COMMAND}" ;;
esac
