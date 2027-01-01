#!/usr/bin/env bash
# Build stock generic arm64 umbrelOS from upstream at the pinned commit (M1, T1.3).
#
# Runs on the Linux test server. All files go under ~/phonenode/os-build/:
#   umbrel/     upstream checkout at the pinned commit (never modified)
#   logs/       one log per run
#   artifacts/  copies of the image, bundle and SHA256SUMS
#
# Two modes:
#   default     upstream build.sh does everything (stock build).
#   wrapper     used when --build-context is given. We run the root fs buildx step
#               ourselves with the extra named contexts, then build.sh with
#               SKIP_ROOTS=true for the Rugix image. build.sh can't take extra
#               buildx flags, so this is the only way to override a stage
#               (e.g. litert-lm-build) without editing upstream.
#
# This script never calls sudo itself. Only with --rugix-sudo (the isolated
# build VM) does it let upstream build.sh use passwordless sudo for Rugix's
# root-owned outputs. See scripts/os-server-prereqs.md for what the owner must
# install first.
#
# Licence note: umbrelOS is source-available under PolyForm Noncommercial 1.0.0.
# This script only builds it; it doesn't change or redistribute it.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/os-common.sh
source "${SCRIPT_DIR}/os-common.sh"

usage() {
    cat << EOF
Usage: $(basename "$0") [options]

Build generic arm64 umbrelOS (root fs tar, Rugix disk image, update bundle)
from ${UMBREL_REPO_URL} at ${UMBREL_PINNED_COMMIT:0:12}.

Options:
  --dry-run                  Print the commands, run nothing (preflight checks
                             still run and only warn).
  --commit <sha>             Upstream commit to build (default: pinned ${UMBREL_PINNED_COMMIT:0:12}).
  --build-context <n>=<v>    Extra BuildKit named context, repeatable. Switches to
                             wrapper mode. Example, to replace the LiteRT-LM stage:
                               --build-context litert-lm-build=docker-image://<image>
                             A stage overridden like this is a deviation from stock:
                             record it in docs/build/01-umbrelos-arm64-qemu.md.
  --base-variant <v>         BASE_VARIANT build arg (default: "" = generic). Only
                             used in wrapper mode; for M2 experiments.
  --root-fs-only             Stop after the root fs tar (wrapper mode only).
  --keep-intermediates       Keep build/umbrelos-root-arm64.tar and Rugix state
                             (SKIP_OS_BUILD_CLEANUP=true).
  --allow-binfmt-install     Let upstream build.sh install binfmt handlers if arm64
                             emulation is missing. This changes the WHOLE HOST
                             (shared server). Only pass it after the owner approved.
  --rugix-sudo               Let upstream build.sh use passwordless sudo for Rugix
                             Bakery's root-owned outputs (sets GITHUB_ACTIONS=true,
                             which build.sh reads only for that and to skip its
                             intermediates cleanup). Without it a non-root build
                             fails at the final mv. ONLY in the isolated build VM
                             (os-kvm-builder.sh passes it), never on a shared host.
  -h, --help                 Show this help.

Run it inside tmux or nohup: a cold arm64 build on an x86 host can take many hours.
EOF
}

COMMIT="${UMBREL_PINNED_COMMIT}"
BASE_VARIANT=""
ROOT_FS_ONLY=false
KEEP_INTERMEDIATES=false
ALLOW_BINFMT=false
RUGIX_SUDO=false
BUILD_CONTEXTS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=true ;;
        --commit) COMMIT="${2:?--commit needs a value}"; shift ;;
        --build-context) BUILD_CONTEXTS+=("${2:?--build-context needs name=value}"); shift ;;
        --base-variant) BASE_VARIANT="${2?--base-variant needs a value}"; shift ;;
        --root-fs-only) ROOT_FS_ONLY=true ;;
        --keep-intermediates) KEEP_INTERMEDIATES=true ;;
        --allow-binfmt-install) ALLOW_BINFMT=true ;;
        --rugix-sudo) RUGIX_SUDO=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

WRAPPER_MODE=false
if [[ ${#BUILD_CONTEXTS[@]} -gt 0 || -n "${BASE_VARIANT}" ]]; then
    WRAPPER_MODE=true
fi
if [[ "${ROOT_FS_ONLY}" == "true" && "${WRAPPER_MODE}" != "true" ]]; then
    die "--root-fs-only needs wrapper mode (--build-context or --base-variant)"
fi
for ctx in ${BUILD_CONTEXTS[@]+"${BUILD_CONTEXTS[@]}"}; do
    [[ "${ctx}" == ?*=?* ]] || die "bad --build-context '${ctx}', expected name=value"
done

SRC_DIR="${PHONENODE_ROOT}/umbrel"
OS_DIR="${SRC_DIR}/packages/os"
LOG_DIR="${PHONENODE_ROOT}/logs"
ARTIFACT_DIR="${PHONENODE_ROOT}/artifacts"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"
LOG_FILE="${LOG_DIR}/build-arm64-${RUN_ID}.log"

require_strictly_under_root "${SRC_DIR}"
require_strictly_under_root "${LOG_DIR}"
require_strictly_under_root "${ARTIFACT_DIR}"

# ---------------------------------------------------------------------------
# Logging: everything from here on also goes to the run log.
# ---------------------------------------------------------------------------
if [[ "${DRY_RUN}" != "true" ]]; then
    mkdir -p "${LOG_DIR}"
    exec > >(tee -a "${LOG_FILE}") 2>&1
    log "logging to ${LOG_FILE}"
else
    log "dry run: nothing will be executed"
fi

take_lock "${PHONENODE_ROOT}/.build-arm64.lock"

# ---------------------------------------------------------------------------
# Preflight. Failures stop a real run; in a dry run they only warn.
# ---------------------------------------------------------------------------
PREFLIGHT_FAILED=false
fail_check() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        warn "preflight: $*"
    else
        printf '[%s] PREFLIGHT FAILED: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2
    fi
    PREFLIGHT_FAILED=true
}

log "preflight checks"
log "host: $(uname -srm), $(nproc 2> /dev/null || echo '?') CPUs"
[[ "$(uname -s)" == "Linux" ]] || fail_check "this script runs on Linux (the test server)"

for tool in git docker flock tee; do
    command -v "${tool}" > /dev/null || fail_check "'${tool}' not found. See scripts/os-server-prereqs.md"
done

DOCKER_OK=false
if command -v docker > /dev/null; then
    if docker info > /dev/null 2>&1; then
        DOCKER_OK=true
    else
        fail_check "docker is installed but this user can't reach the daemon (not in the 'docker' group?)"
        needs_root "usermod -aG docker ${USER:-<user>}   # then log out and in"
    fi
fi

if [[ "${DOCKER_OK}" == "true" ]]; then
    docker buildx version > /dev/null 2>&1 || fail_check "docker buildx plugin missing"
    log "docker $(docker version --format '{{.Server.Version}}' 2> /dev/null), $(docker buildx version 2> /dev/null)"

    # Same test as upstream build.sh host_emulation_is_good(). If it fails,
    # build.sh would install binfmt handlers for ALL architectures host-wide.
    amd64_ok=false; arm64_ok=false
    docker run --rm --platform linux/amd64 alpine grep -q ssse3 /proc/cpuinfo > /dev/null 2>&1 && amd64_ok=true
    docker run --rm --platform linux/arm64 alpine true > /dev/null 2>&1 && arm64_ok=true
    log "emulation check: amd64=${amd64_ok} arm64=${arm64_ok}"
    if [[ "${amd64_ok}" != "true" || "${arm64_ok}" != "true" ]]; then
        if [[ "${ALLOW_BINFMT}" == "true" ]]; then
            warn "build.sh will run 'tonistiigi/binfmt --install all': this changes binfmt_misc for the whole host"
        else
            fail_check "cross-arch emulation is missing (amd64=${amd64_ok} arm64=${arm64_ok}). upstream build.sh would install binfmt handlers host-wide. Ask the owner (scripts/os-server-prereqs.md, section binfmt), then rerun, or pass --allow-binfmt-install once approved."
        fi
    fi
fi

# Rugix Bakery runs as root in its container, so its outputs are root-owned and
# build.sh's final mv fails for a non-root user unless it may use sudo.
if [[ "$(id -u)" != "0" && "${ROOT_FS_ONLY}" != "true" ]]; then
    if [[ "${RUGIX_SUDO}" == "true" ]]; then
        sudo -n true 2> /dev/null || fail_check "--rugix-sudo needs passwordless sudo for $(id -un)"
    else
        fail_check "running as $(id -un), not root: upstream build.sh's final Rugix mv would fail (Permission denied) after hours of building. In the isolated build VM pass --rugix-sudo; never use sudo on a shared host."
    fi
fi

# Disk space: a cold build needs roughly 100 GB (Docker root + our workdir).
check_free_gb() {
    local path="$1" label="$2" need="$3" avail
    [[ -d "${path}" ]] || return 0
    avail="$(df -Pk "${path}" | awk 'NR==2 {print int($4/1024/1024)}')"
    log "free space on ${label} (${path}): ${avail} GB"
    if (( avail < need )); then
        warn "${label} has ${avail} GB free, a cold build wants about ${need} GB"
    fi
}
mkdir_p_maybe() { [[ "${DRY_RUN}" == "true" ]] || mkdir -p "$1"; }
mkdir_p_maybe "${PHONENODE_ROOT}"
check_free_gb "${PHONENODE_ROOT}" "workdir" 30
if [[ "${DOCKER_OK}" == "true" ]]; then
    docker_root="$(docker info --format '{{.DockerRootDir}}' 2> /dev/null || true)"
    # Docker's root dir is usually root-only; df still works on its mount.
    [[ -n "${docker_root}" ]] && check_free_gb "$(dirname "${docker_root}")" "docker root" 80
fi

if [[ "${PREFLIGHT_FAILED}" == "true" && "${DRY_RUN}" != "true" ]]; then
    die "preflight failed, nothing was built"
fi

# ---------------------------------------------------------------------------
# Source checkout at the pinned commit. Full clone: build.sh reads git history.
# ---------------------------------------------------------------------------
if [[ ! -d "${SRC_DIR}/.git" ]]; then
    run git clone "${UMBREL_REPO_URL}" "${SRC_DIR}"
else
    run git -C "${SRC_DIR}" fetch --quiet origin
fi
run git -C "${SRC_DIR}" checkout --quiet --detach "${COMMIT}"

if [[ "${DRY_RUN}" != "true" ]]; then
    head="$(git -C "${SRC_DIR}" rev-parse HEAD)"
    [[ "${head}" == "${COMMIT}"* ]] || die "checkout is at ${head}, expected ${COMMIT}"
    # Tracked files must match upstream exactly. build.sh writes only gitignored paths.
    if [[ -n "$(git -C "${SRC_DIR}" status --porcelain --untracked-files=no)" ]]; then
        die "tracked files in ${SRC_DIR} are modified. Upstream must stay read-only: reset it first."
    fi
    SOURCE_DATE_EPOCH_VALUE="$(git -C "${SRC_DIR}" log -1 --format=%ct)"
    log "upstream ${head}, SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH_VALUE}"
else
    SOURCE_DATE_EPOCH_VALUE='$(git log -1 --format=%ct)'
fi

BUILD_ENV=(SKIP_AMD64=true SKIP_PI=true SKIP_CACHE_EXPORT=true)
if [[ "${KEEP_INTERMEDIATES}" == "true" ]]; then
    BUILD_ENV+=(SKIP_OS_BUILD_CLEANUP=true)
fi
if [[ "${RUGIX_SUDO}" == "true" ]]; then
    # build.sh: maybe_sudo() uses sudo, and the intermediates cleanup is skipped
    # (remove rugix/.rugix, rugix/build and build/umbrelos-root-*.tar with sudo
    # in the VM when the disk fills).
    BUILD_ENV+=(GITHUB_ACTIONS=true)
fi

# ---------------------------------------------------------------------------
# Build.
# ---------------------------------------------------------------------------
start_ts="$(date +%s)"
cd "${OS_DIR}" 2> /dev/null || [[ "${DRY_RUN}" == "true" ]] || die "missing ${OS_DIR}"

if [[ "${WRAPPER_MODE}" != "true" ]]; then
    log "mode: stock (upstream build.sh does everything)"
    run env "${BUILD_ENV[@]}" ./build.sh
else
    log "mode: wrapper (own buildx root fs step, then build.sh SKIP_ROOTS=true)"
    for ctx in ${BUILD_CONTEXTS[@]+"${BUILD_CONTEXTS[@]}"}; do
        warn "stage override: ${ctx}. This is NOT a stock build; record it in the build doc."
    done

    # Reuse upstream's pinned BuildKit builder (same name and image as build.sh).
    if [[ "${DRY_RUN}" != "true" ]]; then
        buildkit_version="$(sed -n 's/^BUILDKIT_VERSION="\(.*\)"$/\1/p' build.sh)"
        buildkit_image="$(sed -n 's/^BUILDKIT_IMAGE="moby\/buildkit:\${BUILDKIT_VERSION}\(@sha256:[0-9a-f]*\)"$/\1/p' build.sh)"
        [[ -n "${buildkit_version}" && -n "${buildkit_image}" ]] || die "couldn't read the BuildKit pin from build.sh"
        buildkit_image="moby/buildkit:${buildkit_version}${buildkit_image}"
    else
        buildkit_version='<BUILDKIT_VERSION from build.sh>'
        buildkit_image='<BUILDKIT_IMAGE from build.sh>'
    fi
    builder="umbrelos-buildkit-${buildkit_version}"
    if [[ "${DRY_RUN}" == "true" ]] || ! docker buildx inspect "${builder}" > /dev/null 2>&1; then
        run docker buildx create --name "${builder}" --driver docker-container --driver-opt "image=${buildkit_image}"
    fi

    ctx_args=()
    for ctx in ${BUILD_CONTEXTS[@]+"${BUILD_CONTEXTS[@]}"}; do
        ctx_args+=(--build-context "${ctx}")
    done

    root_tar_name="umbrelos-root-arm64.tar"
    run mkdir -p build
    run docker buildx build \
        --builder "${builder}" \
        --platform linux/arm64 \
        --build-arg "BASE_VARIANT=${BASE_VARIANT}" \
        ${ctx_args[@]+"${ctx_args[@]}"} \
        --file umbrelos.Dockerfile \
        --target umbrelos \
        --output "type=tar,dest=build/${root_tar_name},source-date-epoch=${SOURCE_DATE_EPOCH_VALUE}" \
        ../../

    if [[ "${ROOT_FS_ONLY}" == "true" ]]; then
        log "root fs only: build/${root_tar_name}"
    else
        run env "${BUILD_ENV[@]}" SKIP_ROOTS=true ./build.sh
    fi
fi

# ---------------------------------------------------------------------------
# Collect artifacts.
# ---------------------------------------------------------------------------
if [[ "${ROOT_FS_ONLY}" != "true" ]]; then
    dest="${ARTIFACT_DIR}/${RUN_ID}"
    run mkdir -p "${dest}"
    for f in build/umbrelos-arm64.img build/umbrelos-arm64.update build/umbrelos-arm64.update.hash; do
        if [[ "${DRY_RUN}" == "true" || -e "${f}" ]]; then
            # Hard link (same filesystem, no extra ~9 GiB). build.sh may have
            # written the file as root via Rugix, so fall back to a copy.
            if ! run ln --force "${f}" "${dest}/"; then
                run cp --force "${f}" "${dest}/"
            fi
        else
            warn "expected output missing: ${f}"
        fi
    done
    if [[ "${DRY_RUN}" != "true" ]]; then
        (cd "${dest}" && sha256sum umbrelos-arm64.* > SHA256SUMS)
        cat "${dest}/SHA256SUMS"
        ls -lh "${dest}"
        printf 'upstream=%s\nsource_date_epoch=%s\nmode=%s\nbuild_contexts=%s\nbase_variant=%s\n' \
            "$(git -C "${SRC_DIR}" rev-parse HEAD)" "${SOURCE_DATE_EPOCH_VALUE}" \
            "$([[ "${WRAPPER_MODE}" == "true" ]] && echo wrapper || echo stock)" \
            "${BUILD_CONTEXTS[*]:-none}" "${BASE_VARIANT:-generic}" > "${dest}/BUILD-INFO"
    fi
fi

elapsed=$(( $(date +%s) - start_ts ))
log "done in $((elapsed / 3600))h $(((elapsed % 3600) / 60))m"
