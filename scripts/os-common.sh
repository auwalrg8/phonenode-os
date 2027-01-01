#!/usr/bin/env bash
# Shared helpers for the PhoneNode OS build scripts (scripts/os-*.sh).
# Source this file; don't run it.
#
# Rules these helpers enforce:
# - Nothing here calls sudo. Steps that need root are printed for the owner.
# - All state lives under ~/phonenode/os-build/ (PHONENODE_ROOT).
# - With DRY_RUN=true, commands are printed and not run.

# Pinned upstream commit (keep in sync with the upstream/umbrel submodule).
UMBREL_PINNED_COMMIT="661230d1d43a04e73f9d3a611b590e7a518d344f"
UMBREL_REPO_URL="https://github.com/getumbrel/umbrel.git"

PHONENODE_ROOT="${HOME}/phonenode/os-build"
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

# Print a step that needs root. Never runs it.
needs_root() {
    printf '  [needs sudo, ask the owner] %s\n' "$*" >&2
}

# Resolve a path to an absolute one without requiring it to exist.
abs_path() {
    local p="$1"
    if [[ "${p}" != /* ]]; then
        p="$(pwd)/${p}"
    fi
    # Normalise . and .. without touching the filesystem.
    local -a parts=() out=()
    local IFS='/'
    read -r -a parts <<< "${p}"
    local part
    for part in "${parts[@]}"; do
        case "${part}" in
            ''|.) ;;
            ..) [[ ${#out[@]} -gt 0 ]] && unset 'out[${#out[@]}-1]' ;;
            *) out+=("${part}") ;;
        esac
    done
    printf '/%s\n' "${out[*]}"
}

# Fail unless the given path is PHONENODE_ROOT or inside it.
require_under_root() {
    local p root
    p="$(abs_path "$1")"
    root="$(abs_path "${PHONENODE_ROOT}")"
    if [[ "${p}" != "${root}" && "${p}" != "${root}/"* ]]; then
        die "${p} is outside ${root}. All state must stay under ${root}."
    fi
}

# Take an exclusive lock for the rest of the script, so two runs don't share state.
take_lock() {
    local lock_file="$1"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would take lock ${lock_file}"
        return 0
    fi
    command -v flock > /dev/null || die "flock not found (util-linux)"
    mkdir -p "$(dirname "${lock_file}")"
    exec 9> "${lock_file}"
    flock -n 9 || die "another run holds ${lock_file}"
}

# Warn if a TCP port on 127.0.0.1 is already taken (the server is shared).
check_port_free() {
    local port="$1"
    if command -v ss > /dev/null && ss -Hltn "sport = :${port}" 2> /dev/null | grep -q .; then
        die "port ${port} is already in use on this host, pick another"
    fi
}
