#!/usr/bin/env bash
# Isolated x86_64 KVM build VM for arm64 umbrelOS on a shared host (M1, option B).
#
# Why: the shared test server's binfmt_misc already has arm64 handlers used by
# another workload (redroid), so we can't register QEMU user emulation on the
# host. Instead we run our own VM with its own kernel and register arm64
# emulation inside it only. QEMU itself runs in a container, so nothing is
# installed on the host and no sudo is needed (docker group rights only).
#
# Host footprint (everything is ours, nothing else is touched):
#   image      phonenode/kvm-builder:2            (os/kvm-builder/Dockerfile)
#   containers phonenode-kvm-builder, phonenode-arm64-vm (label org.phonenode.owner=os-build)
#   files      ~/phonenode/os-build/kvm-builder/  (cloud image, 200G sparse qcow2, seed, ssh key, logs)
#   ports      127.0.0.1 only (QEMU user-mode forwards, container uses --network host)
#
# Typical flow (after Lead/owner approval):
#   os-kvm-builder.sh image        # build the QEMU tooling image
#   os-kvm-builder.sh init         # download + verify cloud image, create disk and cloud-init seed
#   os-kvm-builder.sh start        # boot the build VM (background, capped)
#   os-kvm-builder.sh wait         # wait for cloud-init (Docker, buildx, git, tmux)
#   os-kvm-builder.sh build        # clone our repo in the VM, run os-build-arm64.sh in tmux
#   os-kvm-builder.sh ssh -- tmux attach -t phonenode-build     # watch it
#   os-kvm-builder.sh fetch        # copy the newest artifacts to ~/phonenode/os-build/artifacts/
#   os-kvm-builder.sh stop
#   os-kvm-builder.sh boot-arm64   # T1.4: boot the fetched image with TCG in the same tooling image

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/os-common.sh
source "${SCRIPT_DIR}/os-common.sh"

TOOL_IMAGE="phonenode/kvm-builder:2"
BUILDER_CONTAINER="phonenode-kvm-builder"
ARM64_CONTAINER="phonenode-arm64-vm"
OWNER_LABEL="org.phonenode.owner=os-build"

KVM_DIR="${PHONENODE_ROOT}/kvm-builder"
SSH_DIR="${KVM_DIR}/ssh"
SSH_KEY="${SSH_DIR}/id_ed25519"
KNOWN_HOSTS="${SSH_DIR}/known_hosts"
BASE_IMG="${KVM_DIR}/base-cloudimg-amd64.img"
VM_DISK="${KVM_DIR}/builder.qcow2"
SEED_IMG="${KVM_DIR}/seed.img"
USER_DATA="${KVM_DIR}/user-data.yaml"
META_DATA="${KVM_DIR}/meta-data.yaml"
SERIAL_LOG="${KVM_DIR}/serial.log"
ARTIFACT_DIR="${PHONENODE_ROOT}/artifacts"

# Defaults (all configurable).
VM_CPUS=8
VM_MEMORY_MB=32768
DISK_SIZE="200G"
SSH_PORT=2223
VM_USER="ubuntu"
CLOUD_IMAGE_URL="https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-amd64.img"
REPO_URL="https://github.com/auwalrg8/phonenode-os.git"
REF="main"
BUILD_ARGS=""
ARM64_CPUS=4
ARM64_MEMORY_MB=4096
PORTS_FILE="${REPO_DIR}/tools/phone-viewer/ports.txt"
ASSUME_YES=false

usage() {
    cat << EOF
Usage: $(basename "$0") <command> [options] [-- extra args]

Build VM commands:
  image         Build the QEMU tooling image ${TOOL_IMAGE}
  init          Download + verify the cloud image, create the ${DISK_SIZE} sparse disk,
                an SSH key and the cloud-init seed (no VM started)
  start         Boot the build VM in container ${BUILDER_CONTAINER} (background)
  wait          Wait until SSH works and cloud-init has finished
  ssh [-- cmd]  SSH into the build VM (127.0.0.1:${SSH_PORT})
  build         Clone our repo in the VM (--ref) and start scripts/os-build-arm64.sh
                in tmux session 'phonenode-build' (args after -- go to it)
  fetch         Copy the newest artifacts from the VM to ${ARTIFACT_DIR}/
  stop          Shut the build VM down (poweroff in the guest, then stop the container)
  status        Show our containers and disk usage
  destroy       Remove our containers and ${KVM_DIR} (needs --yes). Artifacts are kept.

Boot test (T1.4):
  boot-arm64 [-- os-vm-arm64.sh options]
                Run scripts/os-vm-arm64.sh (TCG) inside ${TOOL_IMAGE} as container
                ${ARM64_CONTAINER}. Default image: the newest fetched artifact.
                Adds a forward for every line of --ports-file (local:server; the
                guest port is the local one, and 8080 is the UI on guest 80).
  stop-arm64    Stop that container
  forward <port>[:<guest>]...
                Add forwards to the running arm64 VM through QMP, bound to 127.0.0.1
                only: 127.0.0.1:<port> -> guest:<guest> (guest defaults to <port>).
                Refuses a host port that something already listens on.
  forwards      List the running arm64 VM's forwards (QEMU 'info usernet')

Options:
  --vm-cpus <n>          Build VM vCPUs and container CPU cap (default: ${VM_CPUS})
  --vm-memory <MiB>      Build VM RAM; container cap is this + 2048 (default: ${VM_MEMORY_MB})
  --disk-size <size>     Build VM disk, sparse qcow2 (default: ${DISK_SIZE}; only used by init)
  --ssh-port <port>      127.0.0.1 port for the build VM's SSH (default: ${SSH_PORT})
  --cloud-image-url <u>  Ubuntu cloud image; SHA256SUMS is read from the same directory
                         (default: Ubuntu 24.04 noble amd64 release)
  --repo-url <url>       Our repo (default: ${REPO_URL})
  --ref <ref>            Branch, tag or commit to build (default: ${REF})
  --arm64-cpus <n>       boot-arm64 vCPUs and container CPU cap (default: ${ARM64_CPUS})
  --arm64-memory <MiB>   boot-arm64 RAM; container cap is this + 1024 (default: ${ARM64_MEMORY_MB})
  --ports-file <path>    boot-arm64 forwards (default: ${PORTS_FILE});
                         "none" for only the UI and SSH forwards
  --yes                  Confirm destroy
  --dry-run              Print the commands, run nothing
  -h, --help             Show this help

All files live under ${KVM_DIR}. Nothing calls sudo on the host.
EOF
}

[[ $# -gt 0 ]] || { usage; exit 1; }
COMMAND="$1"; shift
EXTRA=()
FWD_SPECS=()
if [[ "${COMMAND}" == "forward" ]]; then
    while [[ $# -gt 0 && "$1" != -* ]]; do FWD_SPECS+=("$1"); shift; done
fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        --vm-cpus) VM_CPUS="${2:?}"; shift ;;
        --vm-memory) VM_MEMORY_MB="${2:?}"; shift ;;
        --disk-size) DISK_SIZE="${2:?}"; shift ;;
        --ssh-port) SSH_PORT="${2:?}"; shift ;;
        --cloud-image-url) CLOUD_IMAGE_URL="${2:?}"; shift ;;
        --repo-url) REPO_URL="${2:?}"; shift ;;
        --ref) REF="${2:?}"; shift ;;
        --arm64-cpus) ARM64_CPUS="${2:?}"; shift ;;
        --arm64-memory) ARM64_MEMORY_MB="${2:?}"; shift ;;
        --ports-file) PORTS_FILE="${2:?}"; shift ;;
        --yes) ASSUME_YES=true ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        --) shift; EXTRA=("$@"); break ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

for n in "${VM_CPUS}" "${VM_MEMORY_MB}" "${SSH_PORT}" "${ARM64_CPUS}" "${ARM64_MEMORY_MB}"; do
    [[ "${n}" =~ ^[0-9]+$ ]] || die "expected a number, got '${n}'"
done

require_strictly_under_root "${KVM_DIR}"
require_strictly_under_root "${ARTIFACT_DIR}"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
ssh_opts=(-i "${SSH_KEY}" -p "${SSH_PORT}"
    -o "UserKnownHostsFile=${KNOWN_HOSTS}" -o StrictHostKeyChecking=accept-new
    -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5)

vm_ssh() { run ssh "${ssh_opts[@]}" "${VM_USER}@127.0.0.1" "$@"; }

container_running() {
    [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2> /dev/null || true)" == "true" ]]
}

# Only ever remove containers that carry our label.
remove_our_container() {
    local name="$1" label
    label="$(docker inspect -f '{{index .Config.Labels "org.phonenode.owner"}}' "${name}" 2> /dev/null || true)"
    if [[ -z "${label}" ]]; then
        docker inspect "${name}" > /dev/null 2>&1 && die "container ${name} exists without our label, not touching it"
        return 0
    fi
    [[ "${label}" == "os-build" ]] || die "container ${name} isn't ours (owner=${label}), not touching it"
    run docker rm -f "${name}"
}

require_docker() {
    if [[ "${DRY_RUN}" == "true" ]]; then return 0; fi
    command -v docker > /dev/null || die "docker not found"
    docker info > /dev/null 2>&1 || die "this user can't reach the docker daemon"
}

require_tool_image() {
    if [[ "${DRY_RUN}" == "true" ]]; then return 0; fi
    docker image inspect "${TOOL_IMAGE}" > /dev/null 2>&1 || die "tooling image missing, run: $(basename "$0") image"
}

# Run a short-lived command in the tooling image as our own uid, with our
# workdir mounted at the same absolute path (so paths match inside and out).
in_tool() {
    run docker run --rm \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --user "$(id -u):$(id -g)" \
        -e "HOME=${HOME}" \
        -v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" \
        -w "${KVM_DIR}" \
        "${TOOL_IMAGE}" "$@"
}

newest_artifact_dir() {
    local d
    d="$(ls -1d "${ARTIFACT_DIR}"/*/ 2> /dev/null | sort | tail -n 1 || true)"
    printf '%s\n' "${d%/}"
}

write_cloud_init() {
    local pubkey="$1"
    if [[ "${DRY_RUN}" == "true" ]]; then
        log "dry run: would write ${USER_DATA} and ${META_DATA}"
        return 0
    fi
    # Docker's apt key fingerprint: 9DC8 5822 9FC7 DD38 854A E2D8 8D81 803C 0EBF CD88
    cat > "${USER_DATA}" << EOF
#cloud-config
# PhoneNode OS build VM (generated by scripts/os-kvm-builder.sh). Everything
# here happens inside the VM only.
hostname: phonenode-builder
ssh_pwauth: false
users:
  - name: ${VM_USER}
    groups: [sudo, docker]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: true
    ssh_authorized_keys:
      - ${pubkey}
apt:
  sources:
    docker.list:
      source: "deb [arch=amd64 signed-by=\$KEY_FILE] https://download.docker.com/linux/ubuntu \$RELEASE stable"
      keyid: 9DC858229FC7DD38854AE2D88D81803C0EBFCD88
package_update: true
packages:
  - docker-ce
  - docker-ce-cli
  - containerd.io
  - docker-buildx-plugin
  - git
  - tmux
runcmd:
  - [usermod, -aG, docker, ${VM_USER}]
  - [systemctl, enable, --now, docker]
  - [touch, /var/lib/phonenode-builder-ready]
EOF
    printf 'instance-id: phonenode-builder-1\nlocal-hostname: phonenode-builder\n' > "${META_DATA}"
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------
cmd_image() {
    require_docker
    run docker build --label "${OWNER_LABEL}" --label project=phonenode -t "${TOOL_IMAGE}" "${REPO_DIR}/os/kvm-builder"
}

cmd_init() {
    require_docker
    require_tool_image
    run mkdir -p "${KVM_DIR}" "${SSH_DIR}"
    [[ "${DRY_RUN}" == "true" ]] || chmod 700 "${SSH_DIR}"

    # Cloud image, verified against the SHA256SUMS next to it.
    local base_url file sums_file
    base_url="${CLOUD_IMAGE_URL%/*}"
    file="${CLOUD_IMAGE_URL##*/}"
    sums_file="${KVM_DIR}/SHA256SUMS"
    if [[ ! -f "${BASE_IMG}" ]]; then
        run curl -fL --retry 3 -o "${BASE_IMG}.part" "${CLOUD_IMAGE_URL}"
        run curl -fsSL --retry 3 -o "${sums_file}" "${base_url}/SHA256SUMS"
        if [[ "${DRY_RUN}" != "true" ]]; then
            local want got
            want="$(awk -v f="${file}" '$2 == f || $2 == "*"f {print $1}' "${sums_file}")"
            [[ -n "${want}" ]] || die "${file} not listed in ${base_url}/SHA256SUMS"
            got="$(sha256sum "${BASE_IMG}.part" | awk '{print $1}')"
            [[ "${want}" == "${got}" ]] || die "checksum mismatch for ${file}: want ${want}, got ${got}"
            log "cloud image verified: sha256 ${got}"
            printf '%s  %s\n' "${got}" "${CLOUD_IMAGE_URL}" > "${KVM_DIR}/cloud-image.sha256"
        fi
        run mv "${BASE_IMG}.part" "${BASE_IMG}"
    else
        log "using existing ${BASE_IMG}"
    fi

    if [[ ! -f "${SSH_KEY}" ]]; then
        run ssh-keygen -q -t ed25519 -N "" -C "phonenode-kvm-builder" -f "${SSH_KEY}"
    fi
    local pubkey="<contents of ${SSH_KEY}.pub>"
    [[ "${DRY_RUN}" == "true" ]] || pubkey="$(cat "${SSH_KEY}.pub")"
    write_cloud_init "${pubkey}"
    in_tool cloud-localds "${SEED_IMG}" "${USER_DATA}" "${META_DATA}"

    if [[ ! -f "${VM_DISK}" ]]; then
        in_tool qemu-img create -q -f qcow2 -F qcow2 -b "${BASE_IMG}" "${VM_DISK}" "${DISK_SIZE}"
    else
        log "using existing ${VM_DISK} (destroy to start over)"
    fi
    log "init done. Next: $(basename "$0") start"
}

cmd_start() {
    require_docker
    require_tool_image
    if [[ "${DRY_RUN}" != "true" ]]; then
        [[ -f "${VM_DISK}" && -f "${SEED_IMG}" ]] || die "run init first"
        [[ -e /dev/kvm ]] || die "/dev/kvm missing on this host"
        container_running "${BUILDER_CONTAINER}" && die "${BUILDER_CONTAINER} is already running"
        remove_our_container "${BUILDER_CONTAINER}"   # a stopped leftover of ours
        check_port_free "${SSH_PORT}"
    fi
    local kvm_gid
    kvm_gid="$(getent group kvm 2> /dev/null | cut -d: -f3 || true)"
    [[ -n "${kvm_gid}" ]] || kvm_gid="<kvm gid>"

    # --network host + hostfwd on 127.0.0.1: the forward is reachable on the
    # host's loopback only. nice/ionice lower our priority on the shared host;
    # --cpus/--memory are the hard caps.
    run docker run -d \
        --name "${BUILDER_CONTAINER}" \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --user "$(id -u):$(id -g)" --group-add "${kvm_gid}" \
        --device /dev/kvm \
        --cpus "${VM_CPUS}" \
        --memory "$((VM_MEMORY_MB + 2048))m" \
        --network host \
        -e "HOME=${HOME}" \
        -v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" \
        "${TOOL_IMAGE}" \
        nice -n 10 ionice -c3 \
        qemu-system-x86_64 \
            -name phonenode-kvm-builder \
            -machine q35,accel=kvm \
            -cpu host \
            -smp "${VM_CPUS}" \
            -m "${VM_MEMORY_MB}" \
            -drive "file=${VM_DISK},if=virtio,format=qcow2,discard=unmap,cache=none,aio=threads" \
            -drive "file=${SEED_IMG},if=virtio,format=raw,readonly=on" \
            -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22" \
            -device virtio-net-pci,netdev=net0 \
            -device virtio-rng-pci \
            -display none -monitor none \
            -serial "file:${SERIAL_LOG}"
    log "build VM starting: ${VM_CPUS} vCPU, ${VM_MEMORY_MB} MiB. Serial log: ${SERIAL_LOG}"
    log "next: $(basename "$0") wait"
}

cmd_wait() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        vm_ssh cloud-init status --wait
        return 0
    fi
    container_running "${BUILDER_CONTAINER}" || die "${BUILDER_CONTAINER} isn't running"
    log "waiting for SSH on 127.0.0.1:${SSH_PORT} (first boot installs Docker, several minutes)"
    local i
    for i in $(seq 1 120); do
        if ssh "${ssh_opts[@]}" "${VM_USER}@127.0.0.1" true 2> /dev/null; then
            break
        fi
        container_running "${BUILDER_CONTAINER}" || die "VM container exited, see ${SERIAL_LOG} and: docker logs ${BUILDER_CONTAINER}"
        sleep 10
    done
    vm_ssh cloud-init status --wait
    vm_ssh 'test -f /var/lib/phonenode-builder-ready && docker version --format "docker {{.Server.Version}}" && docker buildx version && nproc && free -h && df -h /'
    log "build VM ready"
}

cmd_ssh() {
    if [[ ${#EXTRA[@]} -gt 0 ]]; then
        vm_ssh "${EXTRA[@]}"
    else
        run ssh -t "${ssh_opts[@]/BatchMode=yes/BatchMode=no}" "${VM_USER}@127.0.0.1"
    fi
}

cmd_build() {
    local build_args="" a
    for a in ${EXTRA[@]+"${EXTRA[@]}"}; do
        build_args+=" $(printf '%q' "${a}")"
    done
    # Inside the VM binfmt is ours: let upstream build.sh register its pinned
    # tonistiigi/binfmt emulators (same as Umbrel's own builds).
    local remote
    remote="set -euo pipefail
cd ~
if [ ! -d phonenode-os/.git ]; then git clone $(printf '%q' "${REPO_URL}") phonenode-os; fi
cd phonenode-os
git fetch --quiet origin
# Prefer the freshly fetched branch; fall back to a tag or commit.
git checkout --quiet --detach origin/$(printf '%q' "${REF}") 2>/dev/null || git checkout --quiet --detach $(printf '%q' "${REF}")
echo \"building phonenode-os at \$(git rev-parse HEAD)\"
if tmux has-session -t phonenode-build 2>/dev/null; then echo 'tmux session phonenode-build already exists' >&2; exit 1; fi
tmux new-session -d -s phonenode-build \"scripts/os-build-arm64.sh --allow-binfmt-install --rugix-sudo${build_args}; echo build exit code \\\$?; exec bash\"
echo 'started. Watch: os-kvm-builder.sh ssh -- tmux attach -t phonenode-build'"
    vm_ssh "${remote}"
}

cmd_fetch() {
    local latest
    if [[ "${DRY_RUN}" == "true" ]]; then
        latest="<newest run id>"
    else
        latest="$(ssh "${ssh_opts[@]}" "${VM_USER}@127.0.0.1" 'ls -1 ~/phonenode/os-build/artifacts 2>/dev/null | sort | tail -n 1')"
        [[ -n "${latest}" ]] || die "no artifacts in the VM yet"
    fi
    run mkdir -p "${ARTIFACT_DIR}"
    run scp -r -i "${SSH_KEY}" -P "${SSH_PORT}" -o "UserKnownHostsFile=${KNOWN_HOSTS}" -o BatchMode=yes \
        "${VM_USER}@127.0.0.1:phonenode/os-build/artifacts/${latest}" "${ARTIFACT_DIR}/"
    if [[ "${DRY_RUN}" != "true" ]]; then
        (cd "${ARTIFACT_DIR}/${latest}" && sha256sum -c SHA256SUMS)
    fi
    log "fetched to ${ARTIFACT_DIR}/${latest}"
}

cmd_stop() {
    if [[ "${DRY_RUN}" != "true" ]] && ! container_running "${BUILDER_CONTAINER}"; then
        log "${BUILDER_CONTAINER} isn't running"
        return 0
    fi
    # sudo here runs inside our own VM, not on the host.
    vm_ssh sudo systemctl poweroff || true
    run docker stop --time 120 "${BUILDER_CONTAINER}"
}

cmd_status() {
    require_docker
    run docker ps -a --filter "label=${OWNER_LABEL}" --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
    [[ -d "${KVM_DIR}" ]] && run du -sh --apparent-size "${KVM_DIR}" && run du -sh "${KVM_DIR}"
    return 0
}

cmd_destroy() {
    [[ "${ASSUME_YES}" == "true" ]] || die "destroy removes ${KVM_DIR} and our containers; rerun with --yes"
    require_docker
    if [[ "${DRY_RUN}" != "true" ]]; then
        container_running "${BUILDER_CONTAINER}" && die "stop the build VM first"
        container_running "${ARM64_CONTAINER}" && die "stop the arm64 VM first"
    fi
    remove_our_container "${BUILDER_CONTAINER}"
    remove_our_container "${ARM64_CONTAINER}"
    require_strictly_under_root "${KVM_DIR}"
    run rm -rf -- "$(canonical_path "${KVM_DIR}")"
    log "kept ${ARTIFACT_DIR} and the tooling image (docker rmi ${TOOL_IMAGE} to remove it)"
}

cmd_boot_arm64() {
    require_docker
    require_tool_image
    local args=(${EXTRA[@]+"${EXTRA[@]}"}) has_image=false a
    for a in ${args[@]+"${args[@]}"}; do [[ "${a}" == "--image" ]] && has_image=true; done
    if [[ "${has_image}" != "true" ]]; then
        local d
        d="$(newest_artifact_dir)"
        [[ -n "${d}" || "${DRY_RUN}" == "true" ]] || die "no fetched artifact; run fetch or pass -- --image <path>"
        args+=(--image "${d:-<newest artifact dir>}/umbrelos-arm64.img")
    fi
    args+=(--cores "${ARM64_CPUS}" --memory "${ARM64_MEMORY_MB}" --accel tcg)
    # Forwards from the shared list (tools/phone-viewer/ports.txt), the same
    # file the owner's tunnel reads, so a VM restart keeps every app port.
    if [[ "${PORTS_FILE}" != "none" ]]; then
        [[ -f "${PORTS_FILE}" ]] || die "no ports file ${PORTS_FILE} (pass --ports-file none to skip)"
        local line lport sport n=0
        while IFS= read -r line || [[ -n "${line}" ]]; do
            line="${line%%#*}"; line="${line//[[:space:]]/}"
            [[ -n "${line}" ]] || continue
            [[ "${line}" =~ ^([0-9]+):([0-9]+)$ ]] || die "bad line in ${PORTS_FILE}: '${line}'"
            lport="${BASH_REMATCH[1]}"; sport="${BASH_REMATCH[2]}"
            if [[ "${lport}" == "8080" ]]; then
                args+=(--http-port "${sport}")
            else
                args+=(--forward-port "${sport}:${lport}")
            fi
            n=$((n + 1))
        done < "${PORTS_FILE}"
        log "${n} forwards from ${PORTS_FILE}"
    fi
    # A hostfwd whose host port is taken makes QEMU exit at start; fail early
    # with a clear message instead. Host ports: --ssh-port/--http-port (the VM
    # script's defaults 2222/8080) and every --forward-port.
    local ports=(2222 8080) i
    for ((i = 0; i < ${#args[@]}; i++)); do
        case "${args[i]}" in
            --forward-port) ports+=("${args[i+1]%%:*}") ;;
            --ssh-port) ports[0]="${args[i+1]}" ;;
            --http-port) ports[1]="${args[i+1]}" ;;
        esac
    done
    if [[ "${DRY_RUN}" != "true" ]]; then
        for i in "${ports[@]}"; do
            host_port_busy "${i}" && die "host port ${i} is already in use; change that forward"
        done
    fi
    if [[ "${DRY_RUN}" != "true" ]]; then
        container_running "${ARM64_CONTAINER}" && die "${ARM64_CONTAINER} is already running"
        remove_our_container "${ARM64_CONTAINER}"
    fi
    # Same tooling image, TCG only (no /dev/kvm). --network host + the script's
    # 127.0.0.1 hostfwd keeps the UI on the host's loopback.
    run docker run -d \
        --name "${ARM64_CONTAINER}" \
        --label "${OWNER_LABEL}" --label project=phonenode \
        --user "$(id -u):$(id -g)" \
        --cpus "${ARM64_CPUS}" \
        --memory "$((ARM64_MEMORY_MB + 1024))m" \
        --network host \
        -e "HOME=${HOME}" \
        -v "${PHONENODE_ROOT}:${PHONENODE_ROOT}" \
        -v "${SCRIPT_DIR}:${SCRIPT_DIR}:ro" \
        "${TOOL_IMAGE}" \
        nice -n 10 ionice -c3 "${SCRIPT_DIR}/os-vm-arm64.sh" boot "${args[@]}"
    log "arm64 VM starting (TCG). Console: docker logs -f ${ARM64_CONTAINER}"
    log "UI from a laptop: ssh -N -L 8080:127.0.0.1:8080 phonenode-server, then http://localhost:8080"
}

ARM64_QMP_SOCKET="${PHONENODE_ROOT}/vm-state/qmp.sock"

# True if something on the host already listens on TCP <port>.
host_port_busy() {
    ss -ltnH 2> /dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"
}

# human-monitor-command over the arm64 VM's QMP socket; prints the reply text.
arm64_hmp() {
    [[ -S "${ARM64_QMP_SOCKET}" ]] || die "no QMP socket at ${ARM64_QMP_SOCKET}; is the arm64 VM running?"
    python3 - "${ARM64_QMP_SOCKET}" "$1" << 'PY'
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
f = s.makefile("rw")
def call(cmd, **args):
    f.write(json.dumps({"execute": cmd, "arguments": args} if args else {"execute": cmd}) + "\n")
    f.flush()
    while True:
        msg = json.loads(f.readline())
        if "return" in msg:
            return msg["return"]
        if "error" in msg:
            sys.exit("QMP error: " + msg["error"].get("desc", str(msg)))
json.loads(f.readline())  # greeting
call("qmp_capabilities")
out = call("human-monitor-command", **{"command-line": sys.argv[2]})
sys.stdout.write(out)
sys.exit(1 if out.strip() else 0)
PY
}

cmd_forward() {
    [[ ${#FWD_SPECS[@]} -gt 0 ]] || die "usage: forward <port>[:<guest>]..."
    if [[ "${DRY_RUN}" != "true" ]]; then
        require_docker
        container_running "${ARM64_CONTAINER}" || die "${ARM64_CONTAINER} isn't running"
    fi
    local spec host guest
    for spec in "${FWD_SPECS[@]}"; do
        [[ "${spec}" =~ ^([0-9]+)(:([0-9]+))?$ ]] || die "bad forward '${spec}', expected <port> or <port>:<guest>"
        host="${BASH_REMATCH[1]}"; guest="${BASH_REMATCH[3]:-${host}}"
        if [[ "${DRY_RUN}" == "true" ]]; then
            log "would run QMP: hostfwd_add net0 tcp:127.0.0.1:${host}-:${guest}"
            continue
        fi
        host_port_busy "${host}" && die "host port ${host} is already in use; pick another, e.g. forward 1${host}:${guest}"
        # hostfwd_add prints nothing on success, an error message otherwise.
        arm64_hmp "hostfwd_add net0 tcp:127.0.0.1:${host}-:${guest}" || die "hostfwd_add ${host}:${guest} failed"
        log "forwarded 127.0.0.1:${host} -> guest:${guest}"
    done
}

cmd_forwards() {
    arm64_hmp "info usernet" || true
}

cmd_stop_arm64() {
    require_docker
    if [[ "${DRY_RUN}" != "true" ]] && ! container_running "${ARM64_CONTAINER}"; then
        log "${ARM64_CONTAINER} isn't running"
        return 0
    fi
    run docker stop --time 60 "${ARM64_CONTAINER}"
}

case "${COMMAND}" in
    image) cmd_image ;;
    init) cmd_init ;;
    start) cmd_start ;;
    wait) cmd_wait ;;
    ssh) cmd_ssh ;;
    build) cmd_build ;;
    fetch) cmd_fetch ;;
    stop) cmd_stop ;;
    status) cmd_status ;;
    destroy) cmd_destroy ;;
    boot-arm64) cmd_boot_arm64 ;;
    stop-arm64) cmd_stop_arm64 ;;
    forward) cmd_forward ;;
    forwards) cmd_forwards ;;
    -h|--help|help) usage ;;
    *) usage >&2; die "unknown command: ${COMMAND}" ;;
esac
