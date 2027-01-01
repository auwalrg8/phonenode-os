#!/usr/bin/env bash
# Runs INSIDE the tooling container (as container root, not privileged), called
# by scripts/os-phone-image.sh. Turns the -phone rootfs tar into a GPT microSD
# image without loop devices: each ext4 filesystem is built from a directory
# with `mkfs.ext4 -d`, then written into the image file at its offset.
#
# Layout (docs/build/02-phone-variant.md, section 6):
#   p1 phonenode-root  ext4  ROOT_MIB   rootfs minus /data/*, phone fstab + hostname
#   p2 phonenode-data  ext4  DATA_MIB   /data/* from the tar; grown on first boot
#
# Args: <rootfs.tar> <out dir> <uid> <gid> <source date epoch> <root MiB> <data MiB> [initrd max bytes]
# Env (optional, read-only mounts set up by os-phone-image.sh):
#   DEVICE_OVERLAY  device overlay dir (device/<model>/overlay/), copied into the root
#   FIRMWARE_DIR    owner-supplied proprietary firmware, copied into /usr/lib/firmware

set -euo pipefail

TAR_IN="$1"; OUT="$2"; OUT_UID="$3"; OUT_GID="$4"; SDE="$5"; ROOT_MIB="$6"; DATA_MIB="$7"
INITRD_MAX_BYTES="${8:-23367680}"

# Fixed identifiers so the same tar gives the same image (as upstream's Rugix
# layout does). The kernel finds root by PARTLABEL, not by these.
DISK_GUID="6a1f2d3e-9b0c-4c1d-8e2f-70686f6e6f64"
ROOT_PART_UUID="6a1f2d3e-9b0c-4c1d-8e2f-726f6f740001"
DATA_PART_UUID="6a1f2d3e-9b0c-4c1d-8e2f-646174610002"
ROOT_FS_UUID="8d5c3f0a-1e2b-4a6c-9d7e-726f6f746673"
DATA_FS_UUID="8d5c3f0a-1e2b-4a6c-9d7e-646174616673"
ROOT_HASH_SEED="3b0e6a4c-52d1-4f8e-a9c7-726f6f746873"
DATA_HASH_SEED="3b0e6a4c-52d1-4f8e-a9c7-646174616873"
# GPT types: arm64 root (Discoverable Partitions Spec) and Linux filesystem.
TYPE_ROOT_ARM64="B921B045-1DF0-41C3-AF44-4C6F280D3FAE"
TYPE_LINUX="0FC63DAF-8483-4772-8E79-3D69D8477DE4"
# Kernel 4.19 predates orphan_file (5.15); metadata_csum_seed is left off too,
# as upstream does for its Mender-compatible images.
EXT4_FEATURES="^orphan_file,^metadata_csum_seed"

log() { echo "[make-sd-image] $*"; }

WORK=/work
ROOT_DIR="${WORK}/root"
mkdir -p "${ROOT_DIR}"
: > "${WORK}/image-info"

log "extracting $(basename "${TAR_IN}")"
tar --numeric-owner --xattrs --xattrs-include='*' -xpf "${TAR_IN}" -C "${ROOT_DIR}"

# /data goes to its own partition; the root keeps an empty mount point.
DATA_DIR="${WORK}/data"
if [ -d "${ROOT_DIR}/data" ]; then
    mv "${ROOT_DIR}/data" "${DATA_DIR}"
else
    mkdir -p "${DATA_DIR}"
fi
mkdir -p "${ROOT_DIR}/data"
test -d "${DATA_DIR}/umbrel-os/home" || { log "ERROR: /data/umbrel-os/home missing from the tar"; exit 1; }

KVER="$(cat "${ROOT_DIR}/etc/phonenode-kernel-version")"
INITRD="${ROOT_DIR}/boot/initrd.img-${KVER}"
test -s "${INITRD}" || { log "ERROR: ${INITRD#"${ROOT_DIR}"} missing"; exit 1; }

# The S20+ recovery image has room for at most INITRD_MAX_BYTES of initramfs
# next to the current kernel, and Device-Kernel's repack only takes gzip
# (docs/build/03). Check both here so every build reports them.
#
# initramfs-tools (0.148 in trixie) may prepend uncompressed "early" cpio
# archives: already-compressed modules (*.ko.xz) and firmware go there instead
# of being compressed twice. The kernel reads concatenated archives. So: walk
# the leading uncompressed newc cpio archives, then require gzip for the rest.
# read_at <offset> <count>: exact byte range (dd, so no SIGPIPE under pipefail).
read_at() { dd if="${INITRD}" bs=64K iflag=skip_bytes,count_bytes skip="$1" count="$2" status=none; }
hex_at() { read_at "$1" "$2" | od -An -tx1 -v | tr -d ' \n'; }
initrd_bytes="$(stat -c %s "${INITRD}")"
off=0; early_bytes=0; segments=""
while :; do
    m="$(hex_at "${off}" 6)"
    case "${m}" in
        303730373031*|303730373032*)   # "070701" / "070702": newc cpio, uncompressed
            seg_start="${off}"
            while :; do
                h="$(read_at "${off}" 110)"
                case "${h:0:6}" in 070701|070702) ;; *) log "ERROR: bad cpio header at byte ${off}"; exit 1 ;; esac
                fsz=$((16#${h:54:8})); nsz=$((16#${h:94:8}))
                name="$(read_at $((off + 110)) $((nsz - 1)))"
                off=$(( (off + 110 + nsz + 3) & ~3 ))
                off=$(( (off + fsz + 3) & ~3 ))
                [ "${name}" = "TRAILER!!!" ] && break
                [ "${off}" -lt "${initrd_bytes}" ] || { log "ERROR: cpio archive runs past the end of the file"; exit 1; }
            done
            # Skip the zero padding after the trailer.
            zeros="$(read_at "${off}" 65536 | od -An -tx1 -v | tr -s ' \n' '\n' | awk 'NF && !done { if ($1 == "00") n++; else done = 1 } END { print n + 0 }')"
            off=$((off + zeros))
            early_bytes=$((early_bytes + off - seg_start))
            segments="${segments}cpio:$((off - seg_start)) "
            ;;
        1f8b*)
            segments="${segments}gzip:$((initrd_bytes - off))"
            break
            ;;
        "")
            log "ERROR: initramfs has only uncompressed early archives, no gzip main archive"; exit 1 ;;
        *)
            log "ERROR: initramfs main archive at byte ${off} is not gzip (starts ${m:0:8}); COMPRESS=gzip missing? zstd/xz are refused by the recovery repack"
            exit 1 ;;
    esac
done
log "initramfs ${KVER}: ${initrd_bytes} bytes (limit ${INITRD_MAX_BYTES}); segments: ${segments}"
if [ "${early_bytes}" -gt 0 ]; then
    log "NOTE: ${early_bytes} bytes of uncompressed early cpio before the gzip archive (the recovery repack must accept this)"
fi
if [ "${initrd_bytes}" -gt "${INITRD_MAX_BYTES}" ]; then
    log "ERROR: initramfs is $((initrd_bytes - INITRD_MAX_BYTES)) bytes over the recovery image budget"
    exit 1
fi

# Device overlay (docs/decisions.md: device files live in device/<model>/overlay/
# and are copied in at packaging; the -phone rootfs stays device-neutral).
# Owned by root, existing directory modes kept. Must not touch /data (its own
# partition) or the files this script sets below.
enable_unit() {
    # Enable a unit the way `systemctl enable` does: a symlink per WantedBy=/
    # RequiredBy= target. The tooling image has no systemctl.
    local unit="$1" file="" d targets t
    case "${unit}" in *@*) log "WARNING: template unit ${unit} not enabled (enable an instance with a .wants symlink in the overlay)"; return 0 ;; esac
    for d in etc/systemd/system usr/lib/systemd/system; do
        if [ -f "${ROOT_DIR}/${d}/${unit}" ]; then file="/${d}/${unit}"; break; fi
    done
    [ -n "${file}" ] || { log "ERROR: preset enables ${unit}, but no such unit in the root"; exit 1; }
    targets="$(sed -n '/^\[Install\]/,/^\[/{s/^\(WantedBy\|RequiredBy\)=//p}' "${ROOT_DIR}${file}" | tr ' ' '\n' | sed '/^$/d')"
    [ -n "${targets}" ] || { log "WARNING: ${unit} has no WantedBy=/RequiredBy=, not enabled"; return 0; }
    for t in ${targets}; do
        local kind=wants
        sed -n '/^\[Install\]/,/^\[/p' "${ROOT_DIR}${file}" | grep -q "^RequiredBy=.*\b${t}\b" && kind=requires
        mkdir -p "${ROOT_DIR}/etc/systemd/system/${t}.${kind}"
        ln -sfn "${file}" "${ROOT_DIR}/etc/systemd/system/${t}.${kind}/${unit}"
        log "enabled ${unit} (${t}.${kind})"
    done
}

if [ -n "${DEVICE_OVERLAY:-}" ]; then
    [ -d "${DEVICE_OVERLAY}" ] || { log "ERROR: device overlay ${DEVICE_OVERLAY} missing"; exit 1; }
    for forbidden in data etc/fstab etc/hostname etc/hosts etc/phonenode-kernel-version; do
        if [ -e "${DEVICE_OVERLAY}/${forbidden}" ] || [ -L "${DEVICE_OVERLAY}/${forbidden}" ]; then
            log "ERROR: device overlay must not contain /${forbidden}"; exit 1
        fi
    done
    log "device overlay: $(find "${DEVICE_OVERLAY}" -mindepth 1 ! -type d | wc -l) files"
    tar -C "${DEVICE_OVERLAY}" --owner=0 --group=0 --numeric-owner -cf - . \
        | tar -C "${ROOT_DIR}" --no-overwrite-dir -xpf -
    # Units: a preset file in the overlay lists what to enable; without one,
    # every unit the overlay ships with an [Install] section is enabled.
    presets="$(find "${DEVICE_OVERLAY}/etc/systemd/system-preset" "${DEVICE_OVERLAY}/usr/lib/systemd/system-preset" \
        -maxdepth 1 -name '*.preset' -type f 2> /dev/null | sort || true)"
    if [ -n "${presets}" ]; then
        # shellcheck disable=SC2086
        units="$(sed -n 's/^[[:space:]]*enable[[:space:]]\+\([^[:space:]#]\+\).*/\1/p' ${presets} | sort -u)"
    else
        units="$(find "${DEVICE_OVERLAY}/etc/systemd/system" "${DEVICE_OVERLAY}/usr/lib/systemd/system" -maxdepth 1 -type f \
            \( -name '*.service' -o -name '*.timer' -o -name '*.path' -o -name '*.socket' \) 2> /dev/null \
            | xargs -r grep -l '^\[Install\]' | xargs -r -n1 basename | sort -u || true)"
    fi
    for u in ${units}; do enable_unit "${u}"; done
    echo "device_overlay=yes" >> "${WORK}/image-info"
fi

# Owner-supplied proprietary firmware (e.g. BCM4375 Wi-Fi). Never committed or
# distributed (docs/decisions.md): an image built with it is for the owner only.
if [ -n "${FIRMWARE_DIR:-}" ]; then
    [ -d "${FIRMWARE_DIR}" ] || { log "ERROR: firmware dir ${FIRMWARE_DIR} missing"; exit 1; }
    n="$(find "${FIRMWARE_DIR}" -type f | wc -l)"
    [ "${n}" -gt 0 ] || { log "ERROR: firmware dir ${FIRMWARE_DIR} is empty"; exit 1; }
    mkdir -p "${ROOT_DIR}/usr/lib/firmware"
    tar -C "${FIRMWARE_DIR}" --owner=0 --group=0 --numeric-owner --mode='u+rw,go+r,go-w' -cf - . \
        | tar -C "${ROOT_DIR}/usr/lib/firmware" --no-overwrite-dir -xpf -
    log "WARNING: ${n} owner-supplied firmware files copied into /usr/lib/firmware."
    log "WARNING: this image contains proprietary firmware. For the owner's own device only: never publish or share it."
    echo "firmware=owner-supplied" >> "${WORK}/image-info"
fi
if [ -s "${WORK}/image-info" ]; then
    install -m 0644 "${WORK}/image-info" "${ROOT_DIR}/etc/phonenode-image-info"
fi

# Phone configuration that must come after upstream's overlay.
echo phonenode > "${ROOT_DIR}/etc/hostname"
sed -i -E 's/^(127\.0\.0\.1[[:space:]]+)umbrel$/\1phonenode/' "${ROOT_DIR}/etc/hosts"
grep -q phonenode "${ROOT_DIR}/etc/hosts" || echo "127.0.0.1       phonenode" >> "${ROOT_DIR}/etc/hosts"
{
    echo "# PhoneNode OS phone variant: the data partition on the microSD card, then"
    echo "# upstream's bind mounts unchanged (they live under /data/umbrel-os)."
    echo "PARTLABEL=phonenode-data  /data  ext4  defaults,noatime  0  2"
    cat "${ROOT_DIR}/etc/fstab"
} > "${WORK}/fstab"
install -m 0644 "${WORK}/fstab" "${ROOT_DIR}/etc/fstab"

log "root uses $(du -sh --apparent-size "${ROOT_DIR}" | cut -f1), data $(du -sh --apparent-size "${DATA_DIR}" | cut -f1)"

export E2FSPROGS_FAKE_TIME="${SDE}"
truncate -s "${ROOT_MIB}M" "${WORK}/root.img"
mkfs.ext4 -q -F -L phonenode-root -U "${ROOT_FS_UUID}" -O "${EXT4_FEATURES}" \
    -E "hash_seed=${ROOT_HASH_SEED},root_owner=0:0" -d "${ROOT_DIR}" "${WORK}/root.img"
truncate -s "${DATA_MIB}M" "${WORK}/data.img"
mkfs.ext4 -q -F -L data -m 0.5 -U "${DATA_FS_UUID}" -O "${EXT4_FEATURES}" \
    -E "hash_seed=${DATA_HASH_SEED},root_owner=0:0" -d "${DATA_DIR}" "${WORK}/data.img"

IMG="${OUT}/phonenode-sd.img"
rm -f "${IMG}"
truncate -s "$((1 + ROOT_MIB + DATA_MIB + 1))M" "${IMG}"
sfdisk --quiet "${IMG}" << EOF
label: gpt
label-id: ${DISK_GUID}
first-lba: 2048
start=2048, size=$((ROOT_MIB * 2048)), type=${TYPE_ROOT_ARM64}, uuid=${ROOT_PART_UUID}, name="phonenode-root"
start=$(((1 + ROOT_MIB) * 2048)), size=$((DATA_MIB * 2048)), type=${TYPE_LINUX}, uuid=${DATA_PART_UUID}, name="phonenode-data"
EOF
dd if="${WORK}/root.img" of="${IMG}" bs=1M seek=1 conv=notrunc,sparse status=none
dd if="${WORK}/data.img" of="${IMG}" bs=1M seek="$((1 + ROOT_MIB))" conv=notrunc,sparse status=none
sfdisk --dump "${IMG}"

install -m 0644 "${INITRD}" "${OUT}/initrd.img-${KVER}"
echo "${KVER}" > "${OUT}/KERNEL_VERSION"
touch -d "@${SDE}" "${IMG}" "${OUT}/initrd.img-${KVER}" "${OUT}/KERNEL_VERSION"
(cd "${OUT}" && sha256sum phonenode-sd.img "initrd.img-${KVER}" KERNEL_VERSION > SHA256SUMS)
chown "${OUT_UID}:${OUT_GID}" "${IMG}" "${OUT}/initrd.img-${KVER}" "${OUT}/KERNEL_VERSION" "${OUT}/SHA256SUMS"
log "done: ${IMG}"
