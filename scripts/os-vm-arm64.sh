#!/usr/bin/env bash
# Boot an arm64 umbrelOS disk image in QEMU on the test server (M1, T1.4).
#
# Replaces upstream vm.sh for our case. On Linux, vm.sh always uses
# `sudo qemu-system-aarch64 -enable-kvm -cpu host` for arm64, so it can't run on
# an x86_64 server. This script:
#   - uses KVM only on an aarch64 host with a usable /dev/kvm, else TCG,
#   - never calls sudo,
#   - binds every forwarded port to 127.0.0.1 only,
#   - keeps all state in ~/phonenode/os-build/vm-state/,
#   - uses a generic SMBIOS profile (same as vm.sh's "nas" device), not one
#     that pretends to be Umbrel hardware.
#
# Reach the UI from a laptop:
#   ssh -N -L 8080:127.0.0.1:8080 phonenode-server    # then open http://localhost:8080

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/os-common.sh
source "${SCRIPT_DIR}/os-common.sh"

STATE_DIR="${PHONENODE_ROOT}/vm-state"
DEFAULT_IMAGE="${PHONENODE_ROOT}/umbrel/packages/os/build/umbrelos-arm64.img"
# Same root/SELinux arguments as the phone's CONFIG_CMDLINE (docs/build/02),
# with QEMU virt's PL011 UART as console instead of tty0.
DEFAULT_PHONE_APPEND="root=PARTLABEL=phonenode-root rootwait rw selinux=0 console=ttyAMA0 loglevel=4"

usage() {
    cat << EOF
Usage: $(basename "$0") <command> [options]

Commands:
  boot            Boot the VM (default). Foreground, serial console on stdio.
  reflash         Delete the disk overlay (like reflashing the OS). Keeps UEFI vars.
  reset           Delete all VM state in ${STATE_DIR}.
  status          Show whether the VM is running.
  stop            Stop a VM started with --daemonize (SIGTERM to its PID).

Boot options:
  --image <path>          Raw disk image (default: ${DEFAULT_IMAGE})
  --memory <MiB>          RAM (default: 4096)
  --cores <n>             vCPUs (default: 4)
  --disk-size <size>      Size of the qcow2 overlay the OS sees (default: 64G).
                          Rugix grows the partitions into it on first boot.
  --ssh-port <port>       Host port for guest :22 on 127.0.0.1 (default: 2222)
  --http-port <port>      Host port for guest :80 on 127.0.0.1 (default: 8080)
  --forward-port <h:g>    Extra 127.0.0.1:<h> -> guest:<g>, repeatable
  --accel <auto|kvm|tcg>  Acceleration (default: auto)
  --cpu <model>           Override the CPU model (default: host with KVM, max with TCG)
  --daemonize             Run in the background: serial log to file, PID file in state dir
  --kernel <path>         Direct kernel boot (M2 -phone test): no UEFI/GRUB, the kernel is
                          outside the image, as the phone bootloader hands over.
                          Uses its own overlay (overlay-arm64-phone.qcow2).
  --initrd <path>         Initramfs for --kernel
  --append <cmdline>      Kernel command line for --kernel (default:
                          "${DEFAULT_PHONE_APPEND}")
  --dry-run               Print the commands, run nothing
  -h, --help              Show this help

State: ${STATE_DIR}
EOF
}

COMMAND="boot"
if [[ $# -gt 0 && "$1" != -* ]]; then
    COMMAND="$1"; shift
fi

IMAGE="${DEFAULT_IMAGE}"
MEMORY=4096
CORES=4
DISK_SIZE="64G"
SSH_PORT=2222
HTTP_PORT=8080
FORWARDS=()
ACCEL="auto"
CPU=""
DAEMONIZE=false
KERNEL=""
INITRD=""
APPEND=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --image) IMAGE="${2:?}"; shift ;;
        --memory) MEMORY="${2:?}"; shift ;;
        --cores) CORES="${2:?}"; shift ;;
        --disk-size) DISK_SIZE="${2:?}"; shift ;;
        --ssh-port) SSH_PORT="${2:?}"; shift ;;
        --http-port) HTTP_PORT="${2:?}"; shift ;;
        --forward-port) FORWARDS+=("${2:?}"); shift ;;
        --accel) ACCEL="${2:?}"; shift ;;
        --cpu) CPU="${2:?}"; shift ;;
        --daemonize) DAEMONIZE=true ;;
        --kernel) KERNEL="${2:?}"; shift ;;
        --initrd) INITRD="${2:?}"; shift ;;
        --append) APPEND="${2:?}"; shift ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

require_strictly_under_root "${STATE_DIR}"

if [[ -n "${INITRD}" || -n "${APPEND}" ]] && [[ -z "${KERNEL}" ]]; then
    die "--initrd and --append need --kernel"
fi

OVERLAY="${STATE_DIR}/overlay-arm64.qcow2"
if [[ -n "${KERNEL}" ]]; then
    # Keep the phone test's disk apart from the stock image's.
    OVERLAY="${STATE_DIR}/overlay-arm64-phone.qcow2"
fi
UEFI_VARS="${STATE_DIR}/uefi-vars-arm64.fd"
QMP_SOCKET="${STATE_DIR}/qmp.sock"
PID_FILE="${STATE_DIR}/qemu.pid"
SERIAL_LOG="${STATE_DIR}/serial.log"

vm_pid() {
    [[ -f "${PID_FILE}" ]] || return 1
    local pid
    pid="$(cat "${PID_FILE}")"
    [[ -n "${pid}" ]] && kill -0 "${pid}" 2> /dev/null && printf '%s\n' "${pid}"
}

case "${COMMAND}" in
    status)
        if pid="$(vm_pid)"; then echo "running (pid ${pid})"; else echo "not running (or not started with --daemonize)"; fi
        exit 0
        ;;
    stop)
        pid="$(vm_pid)" || die "no running daemonized VM found (${PID_FILE})"
        run kill -TERM "${pid}"
        exit 0
        ;;
    reflash)
        vm_pid > /dev/null && die "VM is running, stop it first"
        # Both the stock overlay and the --kernel (phone) one.
        for ov in "${STATE_DIR}/overlay-arm64.qcow2" "${STATE_DIR}/overlay-arm64-phone.qcow2"; do
            require_strictly_under_root "${ov}"
            run rm -f -- "$(canonical_path "${ov}")"
        done
        exit 0
        ;;
    reset)
        vm_pid > /dev/null && die "VM is running, stop it first"
        # Delete the resolved path, re-checked right before the delete.
        require_strictly_under_root "${STATE_DIR}"
        run rm -rf -- "$(canonical_path "${STATE_DIR}")"
        exit 0
        ;;
    boot) ;;
    *) usage >&2; die "unknown command: ${COMMAND}" ;;
esac

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
missing=()
for tool in qemu-system-aarch64 qemu-img; do
    command -v "${tool}" > /dev/null || missing+=("${tool}")
done
if [[ ${#missing[@]} -gt 0 ]]; then
    msg="missing: ${missing[*]}. See scripts/os-server-prereqs.md (qemu-system-arm qemu-utils qemu-efi-aarch64)"
    [[ "${DRY_RUN}" == "true" ]] && warn "${msg}" || die "${msg}"
fi

if [[ ! -f "${IMAGE}" ]]; then
    [[ "${DRY_RUN}" == "true" ]] && warn "image not found: ${IMAGE}" || die "image not found: ${IMAGE} (build it with scripts/os-build-arm64.sh)"
fi
IMAGE="$(abs_path "${IMAGE}")"

if [[ "${DRY_RUN}" != "true" ]]; then
    vm_pid > /dev/null && die "a VM from this state dir is already running (pid $(vm_pid))"
    check_port_free "${SSH_PORT}"
    check_port_free "${HTTP_PORT}"
    for fwd in ${FORWARDS[@]+"${FORWARDS[@]}"}; do
        check_port_free "${fwd%%:*}"
    done
fi

# --- acceleration ---------------------------------------------------------
host_arch="$(uname -m)"
kvm_usable=false
if [[ "${host_arch}" == "aarch64" || "${host_arch}" == "arm64" ]]; then
    if [[ -r /dev/kvm && -w /dev/kvm ]]; then
        kvm_usable=true
    elif [[ -e /dev/kvm ]]; then
        warn "/dev/kvm exists but this user can't open it, so falling back to TCG"
        needs_root "usermod -aG kvm ${USER:-<user>}   # then log out and in"
    fi
fi

case "${ACCEL}" in
    auto) [[ "${kvm_usable}" == "true" ]] && ACCEL=kvm || ACCEL=tcg ;;
    kvm) [[ "${kvm_usable}" == "true" ]] || die "KVM not usable here (host ${host_arch}; KVM only runs arm64 guests on an aarch64 host)" ;;
    tcg) ;;
    *) die "--accel must be auto, kvm or tcg" ;;
esac

if [[ "${ACCEL}" == "kvm" ]]; then
    accel_args=(-accel kvm)
    CPU="${CPU:-host}"
else
    # Multi-threaded TCG: one host thread per vCPU.
    accel_args=(-accel tcg,thread=multi)
    CPU="${CPU:-max}"
    warn "using TCG emulation (host ${host_arch}): expect a slow first boot, minutes to tens of minutes"
fi

# --- UEFI firmware ---------------------------------------------------------
# AAVMF_CODE.fd is padded to the 64 MiB pflash size. Debian/Ubuntu's plain
# QEMU_EFI.fd isn't, so it goes through -bios instead (no persistent vars).
#
# With --kernel there's no firmware at all: QEMU loads the kernel and initramfs
# itself and jumps in, like the Samsung bootloader does with boot.img/recovery.img.
firmware_args=()
if [[ -n "${KERNEL}" ]]; then
    for f in "${KERNEL}" ${INITRD:+"${INITRD}"}; do
        [[ -f "${f}" || "${DRY_RUN}" == "true" ]] || die "not found: ${f}"
    done
    firmware_args=(-kernel "${KERNEL}" -append "${APPEND:-${DEFAULT_PHONE_APPEND}}")
    if [[ -n "${INITRD}" ]]; then
        firmware_args+=(-initrd "${INITRD}")
    fi
    log "direct kernel boot: ${KERNEL}${INITRD:+ + ${INITRD}}"
elif [[ -f /usr/share/AAVMF/AAVMF_CODE.fd && -f /usr/share/AAVMF/AAVMF_VARS.fd ]]; then
    if [[ ! -f "${UEFI_VARS}" ]]; then
        run mkdir -p "${STATE_DIR}"
        run cp /usr/share/AAVMF/AAVMF_VARS.fd "${UEFI_VARS}"
    fi
    firmware_args=(
        -drive "if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.fd"
        -drive "if=pflash,format=raw,file=${UEFI_VARS}"
    )
elif [[ -f /usr/share/qemu-efi-aarch64/QEMU_EFI.fd ]]; then
    firmware_args=(-bios /usr/share/qemu-efi-aarch64/QEMU_EFI.fd)
else
    msg="no arm64 UEFI firmware found (package qemu-efi-aarch64). See scripts/os-server-prereqs.md"
    [[ "${DRY_RUN}" == "true" ]] && { warn "${msg}"; firmware_args=(-drive "if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.fd" -drive "if=pflash,format=raw,file=${UEFI_VARS}"); } || die "${msg}"
fi

# --- disk overlay ------------------------------------------------------------
run mkdir -p "${STATE_DIR}"
if [[ ! -f "${OVERLAY}" ]]; then
    log "creating ${DISK_SIZE} overlay on top of ${IMAGE}"
    run qemu-img create -q -f qcow2 -F raw -b "${IMAGE}" "${OVERLAY}" "${DISK_SIZE}"
else
    log "using existing overlay ${OVERLAY} (run 'reflash' for a clean first boot)"
fi

# --- network: every forward bound to 127.0.0.1 -------------------------------
netdev="user,id=net0,hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22,hostfwd=tcp:127.0.0.1:${HTTP_PORT}-:80"
for fwd in ${FORWARDS[@]+"${FORWARDS[@]}"}; do
    [[ "${fwd}" =~ ^[0-9]+:[0-9]+$ ]] || die "bad --forward-port '${fwd}', expected host:guest"
    netdev+=",hostfwd=tcp:127.0.0.1:${fwd%%:*}-:${fwd#*:}"
done

# --- console -----------------------------------------------------------------
if [[ "${DAEMONIZE}" == "true" ]]; then
    console_args=(-display none -serial "file:${SERIAL_LOG}" -monitor none -daemonize -pidfile "${PID_FILE}")
else
    # Serial on stdio, also copied to serial.log. Ctrl-A X quits (signal=off
    # keeps Ctrl-C going to the guest).
    console_args=(-nographic -monitor none
        -chardev "stdio,id=char0,signal=off,mux=on,logfile=${SERIAL_LOG}"
        -serial chardev:char0)
fi

log "booting: ${ACCEL}, cpu ${CPU}, ${CORES} vCPU, ${MEMORY} MiB, disk ${DISK_SIZE}"
log "  SSH : ssh -p ${SSH_PORT} umbrel@127.0.0.1   (on the server)"
log "  HTTP: http://127.0.0.1:${HTTP_PORT}          (tunnel: ssh -N -L ${HTTP_PORT}:127.0.0.1:${HTTP_PORT} phonenode-server)"
log "  serial log: ${SERIAL_LOG}"

run qemu-system-aarch64 \
    -name phonenode-umbrelos-arm64 \
    -machine virt,gic-version=3 \
    "${accel_args[@]}" \
    -cpu "${CPU}" \
    -smp "${CORES}" \
    -m "${MEMORY}" \
    -rtc base=utc \
    -smbios "type=1,manufacturer=Generic,product=NAS,family=NAS" \
    "${firmware_args[@]}" \
    -drive "file=${OVERLAY},if=none,id=boot,format=qcow2,cache=none,discard=unmap,aio=threads" \
    -device virtio-blk-pci,drive=boot,bootindex=0 \
    -netdev "${netdev}" \
    -device virtio-net-pci,netdev=net0 \
    -device virtio-rng-pci \
    -qmp "unix:${QMP_SOCKET},server=on,wait=off" \
    "${console_args[@]}"

if [[ "${DAEMONIZE}" == "true" && "${DRY_RUN}" != "true" ]]; then
    log "started in background, pid $(cat "${PID_FILE}"). Follow: tail -f ${SERIAL_LOG}"
fi
