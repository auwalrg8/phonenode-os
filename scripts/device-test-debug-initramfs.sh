#!/usr/bin/env bash
# QEMU test of the bring-up debug initramfs (T3.9), on the test server.
#
# The phone's kernel can't run under QEMU, so this boots a pinned Debian arm64
# "cloud" kernel (QEMU virt, TCG, no KVM, no binfmt) with test builds of the
# debug initramfs. virtio-blk/net are modules in that kernel, so the test
# builds add them with --insmod, and use the virtio NIC in place of USB
# (--net-fallback eth0): the USB path itself is only testable on the phone.
# configfs is also a module there, so each run also shows the "no USB" path.
#
# Cases:
#   shell   web page and telnet answer on 10.42.0.1 (port-forwarded)
#   root    finds PARTLABEL=phonenode-root on a GPT disk, copies its logs into
#           it, switch_root to its /sbin/init (a stub that prints and powers off)
#   noroot  no such partition: gives up after --root-wait, stays in the shell
#   stay    root mode, but `touch /run/phonenode-debug/stay` over telnet keeps it
#   chain   unpacks a stub initramfs and switch_root to its /init
#   repro   two builds of the same options are byte-identical
#
# Tool images: phonenode/device-kernel-builder:2 (ours) for inputs and
# phonenode/kvm-builder:1 (OS-Build's, used read-only) for qemu-system-aarch64.
# Containers carry our labels and limits. Disks are attached with snapshot=on.
#
# Usage: scripts/device-test-debug-initramfs.sh [case ...]   (default: all)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PHONENODE_ROOT="${PHONENODE_ROOT:-${HOME}/phonenode/device}"

KDEB="linux-image-6.12.117+deb13-cloud-arm64-unsigned_6.12.117-1_arm64.deb"
KDEB_URL="https://deb.debian.org/debian/pool/main/l/linux/${KDEB}"
KDEB_SHA256="e0261b7e2ab499379b8b2c384fc28d9a51f762f40d071c8ed51e05e6e83ba879"
KVER="6.12.117+deb13-cloud-arm64"
MODULES=(drivers/block/virtio_blk net/core/failover drivers/net/net_failover drivers/net/virtio_net)

BUILDER="phonenode/device-kernel-builder:2"
QEMU_IMAGE="phonenode/kvm-builder:1"
KDIR="${PHONENODE_ROOT}/src/qemu-test-kernel"
T="${PHONENODE_ROOT}/build/debug-initramfs-test"
BUILD="${REPO_DIR}/scripts/device-build-debug-initramfs.sh"
BUSYBOX_DEB="${PHONENODE_ROOT}/src/busybox-static-1.37.0-6+b10/busybox-static_1.37.0-6+b10_arm64.deb"

require_inside_root() {
    local p root
    p="$(realpath -m -- "$1")"; root="$(realpath -m -- "${PHONENODE_ROOT}")"
    [[ "${p}" == "${root}/"?* ]] || die "refusing: ${p} is not strictly inside ${root}"
}

log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }

dock() {
    local image="$1" name="$2"; shift 2
    docker run --rm --name "phonenode-device-dbgtest-${name}" \
        --label org.phonenode.owner=device --label project=phonenode \
        --cpus 2 --memory 2g --memory-swap 2g --network none \
        --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" -v "${REPO_DIR}:${REPO_DIR}:ro" \
        -w "${T}" "${image}" "$@"
}

# --- Inputs -------------------------------------------------------------------
prepare() {
    mkdir -p "${KDIR}" "${T}"
    if [[ ! -f "${KDIR}/${KDEB}" ]]; then
        curl -fsSL --retry 3 -o "${KDIR}/${KDEB}.part" "${KDEB_URL}"
        mv "${KDIR}/${KDEB}.part" "${KDIR}/${KDEB}"
    fi
    echo "${KDEB_SHA256}  ${KDIR}/${KDEB}" | sha256sum -c --quiet - || die "test kernel hash mismatch"
    "${BUILD}" fetch > /dev/null

    require_inside_root "${T}"
    rm -rf "${T:?}"/*
    # Kernel, decompressed modules, stub root filesystem, stub chain initramfs, GPT disks.
    dock "${BUILDER}" prep bash -euo pipefail -c '
        KDIR=$1 KDEB=$2 KVER=$3 BB=$4 T=$5 REPO=$6 KSRC=$7; shift 7
        dpkg-deb -x "$KDIR/$KDEB" k
        cp "k/boot/vmlinuz-$KVER" vmlinuz
        mkdir -p mods
        for m in "$@"; do xz -dc "k/usr/lib/modules/$KVER/kernel/$m.ko.xz" > "mods/${m##*/}.ko"; done
        rm -rf k
        dpkg-deb -x "$BB" bb

        # Stub root: proves switch_root reached it and the logs were copied.
        mkdir -p root/bin root/sbin root/dev root/proc root/sys root/run root/var/log
        cp bb/usr/bin/busybox root/bin/busybox
        printf "%s\n" "#!/bin/busybox sh" \
            "echo \"PHONENODE-TEST root-init pid=\$\$\"" \
            "echo \"PHONENODE-TEST copied-logs: \$(/bin/busybox ls /var/log/phonenode-initramfs | /bin/busybox tr \"\\n\" \" \")\"" \
            "/bin/busybox poweroff -f" > root/sbin/init
        chmod 755 root/sbin/init
        mkfs.ext4 -q -F -L stub -d root root.ext4 48M

        # Stub chained initramfs (gzip cpio made by gen_init_cpio).
        gcc -O2 -o gen_init_cpio "$KSRC/usr/gen_init_cpio.c"
        printf "%s\n" "#!/bin/busybox sh" "echo \"PHONENODE-TEST chain-init pid=\$\$\"" "/bin/busybox poweroff -f" > chain-init
        printf "%s\n" "dir /bin 0755 0 0" "file /bin/busybox $T/bb/usr/bin/busybox 0755 0 0" \
            "file /init $T/chain-init 0755 0 0" > chain.list
        ./gen_init_cpio -t 0 chain.list | gzip -n -9 > chain.cpio.gz

        # GPT disks with the stub root in partition 1: one named phonenode-root, one not.
        python3 -I "$REPO/scripts/device-test-gpt.py" disk-root.img root.ext4 phonenode-root
        python3 -I "$REPO/scripts/device-test-gpt.py" disk-other.img root.ext4 other-name
    ' prep "${KDIR}" "${KDEB}" "${KVER}" "${BUSYBOX_DEB}" "${T}" "${REPO_DIR}" "${PHONENODE_ROOT}/src/kernel" "${MODULES[@]}"
}

# Build a test initramfs into $T/<name>.gz with the given options.
build_variant() {
    local name="$1"; shift
    local -a ins=() m
    for m in "${MODULES[@]}"; do ins+=(--insmod "${T}/mods/${m##*/}.ko"); done
    "${BUILD}" build "$@" "${ins[@]}" --net-fallback eth0 --out "${T}/out-${name}" > "${T}/build-${name}.log" 2>&1 \
        || { cat "${T}/build-${name}.log" >&2; die "build ${name} failed"; }
    cp "${T}/out-${name}/initramfs.cpio.gz" "${T}/${name}.gz"
}

# Boot QEMU in the background: qemu_start <initramfs> <disk|-> <logname>
qemu_start() {
    local initrd="$1" disk="$2" name="$3"
    local -a drive=()
    [[ "${disk}" == "-" ]] || drive=(-drive "file=${T}/${disk},if=none,id=d0,format=raw,snapshot=on" -device virtio-blk-pci,drive=d0)
    docker run -d --name "phonenode-device-dbgtest-qemu-${name}" \
        --label org.phonenode.owner=device --label project=phonenode \
        --cpus 2 --memory 2g --memory-swap 2g --network none \
        --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "${T}:${T}" -w "${T}" "${QEMU_IMAGE}" \
        timeout 300 qemu-system-aarch64 -M virt -cpu cortex-a57 -m 512 -smp 2 -nographic -no-reboot \
            -kernel "${T}/vmlinuz" -initrd "${T}/${initrd}" -append "console=ttyAMA0 panic=5" \
            "${drive[@]}" \
            -netdev "user,id=n0,net=10.42.0.0/24,host=10.42.0.2,dhcpstart=10.42.0.50,hostfwd=tcp:127.0.0.1:18080-10.42.0.1:80,hostfwd=tcp:127.0.0.1:18023-10.42.0.1:23" \
            -device virtio-net-pci,netdev=n0 > /dev/null
}

qemu_log()  { docker logs "phonenode-device-dbgtest-qemu-$1" 2>&1 | tr -d '\r'; }
qemu_stop() {
    qemu_log "$1" > "${T}/serial-$1.txt" || true
    docker rm -f "phonenode-device-dbgtest-qemu-$1" > /dev/null 2>&1 || true
}
# Wait until the serial log matches a regex (or the VM exits / times out).
wait_for() {
    local name="$1" re="$2" secs="${3:-240}" i=0
    while (( i < secs )); do
        qemu_log "${name}" | grep -qE "${re}" && return 0
        docker ps -q --filter "name=^phonenode-device-dbgtest-qemu-${name}$" | grep -q . || break
        sleep 2; i=$((i + 2))
    done
    return 1
}
# Run a command inside the running QEMU container (it has curl and bash).
in_qemu() { local name="$1"; shift; docker exec "phonenode-device-dbgtest-qemu-${name}" "$@"; }

PASS=(); FAIL=()
result() { if [[ "$2" == ok ]]; then PASS+=("$1"); log "PASS $1"; else FAIL+=("$1"); log "FAIL $1: $3"; fi; }

case_shell() {
    build_variant shell --mode shell --hold 0
    qemu_start shell.gz - shell
    if wait_for shell 'phonenode-debug: debug shell'; then
        local page status port
        page="$(in_qemu shell curl -fsS http://127.0.0.1:18080/ || true)"
        status="$(in_qemu shell curl -fsS http://127.0.0.1:18080/status.txt || true)"
        port="$(in_qemu shell bash -c 'exec 3<>/dev/tcp/127.0.0.1/18023 && echo open' 2> /dev/null || true)"
        printf '%s\n' "${status}" > "${T}/status-shell.txt"
        if [[ "${page}" == *"status.txt"* && "${status}" == *"# block devices"* && "${port}" == open ]]; then
            result shell ok
        else
            result shell fail "index/status/telnet: $([[ -n "${page}" ]] && echo y || echo n)/$([[ -n "${status}" ]] && echo y || echo n)/${port:-closed}"
        fi
    else
        result shell fail "never reached the debug shell"
    fi
    qemu_stop shell
}

case_root() {
    build_variant root --mode root --root-wait 30 --hold 2
    qemu_start root.gz disk-root.img root
    if wait_for root 'PHONENODE-TEST copied-logs'; then
        if qemu_log root | grep -q 'PHONENODE-TEST root-init pid=1' && qemu_log root | grep -q 'copied-logs: .*init.log'; then
            result root ok
        else
            result root fail "switched, but not as PID 1 or without logs"
        fi
    else
        result root fail "did not reach the stub root"
    fi
    qemu_stop root
}

case_noroot() {
    build_variant noroot --mode root --root-wait 5 --hold 0
    qemu_start noroot.gz disk-other.img noroot
    if wait_for noroot 'phonenode-debug: debug shell' && qemu_log noroot | grep -q 'PARTLABEL=phonenode-root not found'; then
        result noroot ok
    else
        result noroot fail "expected 'not found' then the debug shell"
    fi
    qemu_stop noroot
}

case_stay() {
    build_variant stay --mode root --root-wait 30 --hold 90
    qemu_start stay.gz disk-root.img stay
    if wait_for stay 'To stay here'; then
        in_qemu stay bash -c 'exec 3<>/dev/tcp/127.0.0.1/18023; sleep 2; printf "touch /run/phonenode-debug/stay\r\n" >&3; sleep 3' || true
        if wait_for stay 'phonenode-debug: debug shell' 60 && qemu_log stay | grep -q 'stay requested' \
            && ! qemu_log stay | grep -q 'PHONENODE-TEST root-init'; then
            result stay ok
        else
            result stay fail "stay file over telnet did not keep the shell"
        fi
    else
        result stay fail "never offered the hold"
    fi
    qemu_stop stay
}

case_chain() {
    build_variant chain --chain "${T}/chain.cpio.gz" --hold 0
    qemu_start chain.gz - chain
    if wait_for chain 'PHONENODE-TEST chain-init' && qemu_log chain | grep -q 'PHONENODE-TEST chain-init pid=1'; then
        result chain ok
    else
        result chain fail "did not reach the chained /init as PID 1"
    fi
    qemu_stop chain
}

case_repro() {
    "${BUILD}" build --mode root --out "${T}/repro-a" > /dev/null 2>&1
    "${BUILD}" build --mode root --out "${T}/repro-b" > /dev/null 2>&1
    if cmp -s "${T}/repro-a/initramfs.cpio.gz" "${T}/repro-b/initramfs.cpio.gz"; then
        result repro ok
    else
        result repro fail "two builds differ"
    fi
}

CASES=("$@")
[[ ${#CASES[@]} -gt 0 ]] || CASES=(repro shell root noroot stay chain)
prepare
for c in "${CASES[@]}"; do
    declare -F "case_${c}" > /dev/null || die "unknown case: ${c}"
    log "case ${c}"
    "case_${c}"
done
log "passed: ${PASS[*]:-none}"
log "failed: ${FAIL[*]:-none}"
log "serial logs: ${T}/serial-*.txt"
[[ ${#FAIL[@]} -eq 0 ]]
