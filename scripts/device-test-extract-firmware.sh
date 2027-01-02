#!/usr/bin/env bash
# Tests for scripts/device-extract-firmware.sh and scripts/device-lp.py (T4.3).
#
# 1. Real metadata: LineageOS's y2s super_empty.img (pinned sha256) must parse,
#    with every checksum verified, and show the expected layout.
# 2. Synthetic end to end, with no real firmware: a fake vendor filesystem
#    (ext4 and EROFS) holding dummy files with the real names, packed into a
#    super image with LP metadata (vendor in two extents, a second partition in
#    between), made sparse by the real img2simg, compressed by the real lz4,
#    put in a tar with a Samsung-style md5 trailer. The extractor must return
#    exactly the Wi-Fi files, byte for byte.
# 3. Refusals: damaged md5, --out inside the repo, --out not empty, damaged LP
#    tables checksum, a super image without a vendor partition.
#
# Runs on the x86_64 Docker host. Generation runs in our tool image
# phonenode/device-kernel-builder:3 with --network none; only the pinned
# super_empty.img download (step 1) uses the network, on the host.
# Files: ~/phonenode/device/test/extract-firmware/ (recreated each run).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
TOOL_IMAGE="phonenode/device-kernel-builder:3"
PHONENODE_ROOT="${PHONENODE_ROOT:-${HOME}/phonenode/device}"
T="${PHONENODE_ROOT}/test/extract-firmware"
EMPTY_URL="https://mirrorbits.lineageos.org/full/y2s/20261226/super_empty.img"
EMPTY_SHA256="cdf4c6d076d0c72cee1962969dde69fbe0e3c4e426828266c2a818a1387fbf73"
EMPTY_IMG="${PHONENODE_ROOT}/src/lineage-y2s-20261226/super_empty.img"

PASS=0
FAIL=0
log()  { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 1; }
ok()   { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*"; }
check() { local name="$1"; shift; if "$@"; then ok "${name}"; else bad "${name}"; fi; }

require_inside_root() {
    case "$(realpath -m "$1")/" in "$(realpath -m "${PHONENODE_ROOT}")/"*) ;; *) die "refusing path outside ${PHONENODE_ROOT}: $1" ;; esac
}

in_tool() {
    docker run --rm --name "phonenode-device-fwtest-$$-${RANDOM}" \
        --label org.phonenode.owner=device --label project=phonenode \
        --cpus 2 --memory 2g --memory-swap 2g --network none \
        --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "${REPO_DIR}:${REPO_DIR}:ro" -v "${T}:${T}" -w "${T}" \
        "${TOOL_IMAGE}" "$@"
}

extract() { "${REPO_DIR}/scripts/device-extract-firmware.sh" "$@" >"${T}/last.log" 2>&1; }

# --- 1. real super_empty.img -------------------------------------------------
test_super_empty() {
    require_inside_root "${EMPTY_IMG}"
    if [[ ! -f "${EMPTY_IMG}" ]]; then
        mkdir -p "$(dirname "${EMPTY_IMG}")"
        curl -fsSL --retry 3 -o "${EMPTY_IMG}.part" "${EMPTY_URL}"
        mv "${EMPTY_IMG}.part" "${EMPTY_IMG}"
    fi
    echo "${EMPTY_SHA256}  ${EMPTY_IMG}" | sha256sum -c --quiet - || die "super_empty.img hash mismatch"
    cp "${EMPTY_IMG}" "${T}/super_empty.img"
    local out
    out="$(in_tool python3 -I "${REPO_DIR}/scripts/device-lp.py" list "${T}/super_empty.img")"
    printf '%s\n' "${out}" | sed 's/^/    /'
    check "super_empty: metadata 10.0, 2 slots, block 4096" grep -q "empty layout; metadata 10.0, 2 slot(s), block 4096" <<<"${out}"
    check "super_empty: block device super 9437184000" grep -q "block device: super size 9437184000 first_sector 2048" <<<"${out}"
    check "super_empty: vendor in samsung_dynamic_partitions" grep -q "partition: vendor group samsung_dynamic_partitions" <<<"${out}"
    # Flip one byte in the tables: the tables checksum must catch it.
    in_tool python3 -I -c 'import sys; b=bytearray(open(sys.argv[1],"rb").read()); b[4096+256+4]^=1; open(sys.argv[2],"wb").write(b)' \
        "${T}/super_empty.img" "${T}/super_empty-bad.img"
    if in_tool python3 -I "${REPO_DIR}/scripts/device-lp.py" list "${T}/super_empty-bad.img" 2>"${T}/bad.log"; then
        bad "super_empty: damaged tables rejected"
    else
        check "super_empty: damaged tables rejected" grep -q "tables checksum mismatch" "${T}/bad.log"
    fi
}

# --- 2. synthetic packages ---------------------------------------------------
# Writes a full-layout super image (liblp metadata 10.0, 2 slots) holding the
# given partitions. Extents are given as lists of (image_file_offset, length)
# pieces of each partition's content, so one partition can be split around
# another.
write_mklp() {
    cat > "${T}/mklp.py" <<'PY'
import hashlib, struct, sys
SECTOR, RESERVED, GEO = 512, 4096, 4096
out, size = sys.argv[1], int(sys.argv[2])
# args: name:file:piece1size,piece2size ...  (pieces laid out round-robin)
parts = []
for a in sys.argv[3:]:
    name, path, pieces = a.split(":")
    parts.append((name, open(path, "rb").read(), [int(p) for p in pieces.split(",")]))
max_meta, slots = 65536, 2
data_start = RESERVED + GEO * 2 + max_meta * slots * 2   # primary + backup slots
data_start = (data_start + 1048575) // 1048576 * 1048576
img = bytearray(size)
cursor = data_start
extents, pentries = [], []
for name, blob, pieces in parts:
    assert sum(pieces) == len(blob), (name, pieces, len(blob))
pext = {i: [] for i in range(len(parts))}
# interleave: piece 0 of each partition, then piece 1 of each, ...
depth = max(len(p[2]) for p in parts)
for d in range(depth):
    for i, (name, blob, pieces) in enumerate(parts):
        if d < len(pieces):
            off = sum(pieces[:d])
            chunk = blob[off:off + pieces[d]]
            assert len(chunk) % SECTOR == 0
            img[cursor:cursor + len(chunk)] = chunk
            pext[i].append((len(chunk) // SECTOR, 0, cursor // SECTOR, 0))
            cursor += len(chunk)
assert cursor <= size
ptab = b""; etab = b""
for i, (name, blob, pieces) in enumerate(parts):
    ptab += struct.pack("<36sIIII", name.encode(), 1, len(extents), len(pext[i]), 1)
    extents += pext[i]
for e in extents:
    etab += struct.pack("<QIQI", *e)
gtab = struct.pack("<36sIQ", b"default", 0, 0) + struct.pack("<36sIQ", b"samsung_dynamic_partitions", 0, size)
btab = struct.pack("<QIIQ36sI", data_start // SECTOR, 0, 0, size, b"super", 0)
tables = ptab + etab + gtab + btab
hdr = bytearray(struct.pack("<IHHI32sI32s", 0x414C5030, 10, 0, 128, bytes(32), len(tables), hashlib.sha256(tables).digest()))
o = 0
for tab, esize in ((ptab, 52), (etab, 24), (gtab, 48), (btab, 64)):
    hdr += struct.pack("<III", o, len(tab) // esize, esize); o += len(tab)
assert len(hdr) == 128
hdr[12:44] = hashlib.sha256(bytes(hdr)).digest()
meta = bytes(hdr) + tables
geo = bytearray(struct.pack("<II32sIII", 0x616C4467, 52, bytes(32), max_meta, slots, 4096))
geo[8:40] = hashlib.sha256(bytes(geo)).digest()
geo += bytes(GEO - len(geo))
img[RESERVED:RESERVED + GEO] = geo
img[RESERVED + GEO:RESERVED + 2 * GEO] = geo
for s in range(slots * 2):
    off = RESERVED + 2 * GEO + s * max_meta
    img[off:off + len(meta)] = meta
open(out, "wb").write(img)
PY
}

make_tree() {
    local d="${T}/tree"
    mkdir -p "${d}/firmware/extra-dir" "${d}/etc/wifi" "${d}/lib"
    in_tool python3 -I -c '
import os, sys
d = sys.argv[1]
names = ["bcmdhd_sta.bin_b1", "bcmdhd_mfg.bin_b1", "bcmdhd_clm.blob",
         "nvram.txt_1rh_es11_b0", "nvram.txt_CS01_semco_b1", "nvram.txt_ES0x_semco_b0"]
for i, n in enumerate(names):
    with open(os.path.join(d, "firmware", n), "wb") as f:
        f.write(("PHONENODE-TEST-DUMMY " + n + "\n").encode() + os.urandom(3000 + 700 * i))
open(os.path.join(d, "firmware", "other_chip.bin"), "wb").write(b"not wifi\n")
open(os.path.join(d, "firmware", "extra-dir", "nvram.txt_decoy"), "wb").write(b"decoy\n")
open(os.path.join(d, "etc", "wifi", "indoorchannel.info"), "w").write("KR 36 40\n")
open(os.path.join(d, "lib", "libdummy.so"), "wb").write(os.urandom(5000))
' "${d}"
    ln -s bcmdhd_sta.bin_b1 "${d}/firmware/nvram.txt_symlink"
}

build_packages() {
    write_mklp
    make_tree
    in_tool bash -euo pipefail -c '
        cd "$1"
        mkfs.ext4 -q -F -b 4096 -L vendor -O ^has_journal,^metadata_csum -d tree -E root_owner=0:0 vendor-ext4.img 8M
        mkfs.erofs -zlz4hc -T 1700000000 vendor-erofs.img tree >/dev/null
        truncate -s %4096 vendor-erofs.img
        head -c 3145728 /dev/urandom > system.img
        for fs in ext4 erofs; do
            v="vendor-${fs}.img"; half=$(( $(stat -c %s "$v") / 8192 * 4096 ))
            python3 -I mklp.py "super-${fs}.raw" 33554432 \
                "vendor:${v}:${half},$(( $(stat -c %s "$v") - half ))" "system:system.img:1048576,2097152"
            img2simg "super-${fs}.raw" "super-${fs}.img"
            lz4 -q -f -B6 super-${fs}.img "super-${fs}.img.lz4"
            mkdir -p "pkg-${fs}"; cp "super-${fs}.img.lz4" "pkg-${fs}/super.img.lz4"
            printf "dummy\n" > "pkg-${fs}/boot.img.lz4"
            tar -C "pkg-${fs}" -H ustar -cf "AP_TEST_${fs}.tar" boot.img.lz4 super.img.lz4
            cp "AP_TEST_${fs}.tar" "AP_TEST_${fs}.tar.md5"
            md5sum "AP_TEST_${fs}.tar" >> "AP_TEST_${fs}.tar.md5"
        done
        # Damaged copy: same trailer, one tar byte changed.
        cp AP_TEST_ext4.tar.md5 AP_TEST_bad.tar.md5
        printf "X" | dd of=AP_TEST_bad.tar.md5 bs=1 seek=600 conv=notrunc status=none
        python3 -I mklp.py super-novendor.raw 8388608 "system:system.img:3145728"
    ' _ "${T}"
    in_tool python3 -I "${REPO_DIR}/scripts/device-lp.py" list "${T}/super-ext4.img" | sed 's/^/    /'
}

expect_files() {
    local out="$1" want got
    # Not bcmdhd_mfg.bin_b1 (factory test firmware), not the decoy, symlink or other files.
    want="bcmdhd_clm.blob bcmdhd_sta.bin_b1 nvram.txt_1rh_es11_b0 nvram.txt_CS01_semco_b1 nvram.txt_ES0x_semco_b0"
    got="$(cd "${out}/firmware" && ls | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
    [[ "${got}" == "${want}" ]] || { echo "    got: ${got}"; return 1; }
    local f
    for f in ${want}; do cmp -s "${out}/firmware/${f}" "${T}/tree/firmware/${f}" || { echo "    differs: ${f}"; return 1; }; done
    cmp -s "${out}/extra/indoorchannel.info" "${T}/tree/etc/wifi/indoorchannel.info" || { echo "    extra differs"; return 1; }
    (cd "${out}" && sha256sum -c --quiet SHA256SUMS) || return 1
    grep -q "LICENCE NOTICE" "${out}/NOTICE.txt"
}

test_end_to_end() {
    local fs
    for fs in ext4 erofs; do
        if extract --ap "${T}/AP_TEST_${fs}.tar.md5" --out "${T}/out-${fs}"; then
            check "${fs}: AP tar.md5 gives exactly the Wi-Fi files, byte for byte" expect_files "${T}/out-${fs}"
            check "${fs}: md5 trailer checked" grep -q "md5 trailer matches" "${T}/last.log"
            check "${fs}: licence notice printed" grep -q "LICENCE NOTICE" "${T}/last.log"
            check "${fs}: manifest names the fs" grep -q "bytes, ${fs}$" "${T}/out-${fs}/manifest.txt"
            check "${fs}: work dir removed" bash -c '! compgen -G "$1/.phonenode-extract-*" >/dev/null' _ "${T}"
        else
            bad "${fs}: extraction ran"; sed 's/^/    /' "${T}/last.log"
        fi
    done
    if extract --super "${T}/super-ext4.img.lz4" --out "${T}/out-super-lz4"; then
        check "--super super.img.lz4" expect_files "${T}/out-super-lz4"
    else bad "--super super.img.lz4"; sed 's/^/    /' "${T}/last.log"; fi
    if extract --super "${T}/super-erofs.raw" --out "${T}/out-super-raw"; then
        check "--super raw super.img" expect_files "${T}/out-super-raw"
    else bad "--super raw super.img"; sed 's/^/    /' "${T}/last.log"; fi
    if extract --ap "${T}/AP_TEST_ext4.tar" --no-md5 --out "${T}/out-plain"; then
        check "plain .tar with --no-md5" expect_files "${T}/out-plain"
    else bad "plain .tar with --no-md5"; sed 's/^/    /' "${T}/last.log"; fi
}

refuses() {
    local name="$1" pattern="$2"; shift 2
    if extract "$@"; then bad "${name}"; return; fi
    if grep -q -- "${pattern}" "${T}/last.log"; then ok "${name}"; else bad "${name}"; sed 's/^/    /' "${T}/last.log"; fi
}

test_refusals() {
    refuses "damaged md5 refused" "md5 mismatch" --ap "${T}/AP_TEST_bad.tar.md5" --out "${T}/out-bad"
    refuses "plain .tar without --no-md5 refused" "no md5 trailer" --ap "${T}/AP_TEST_ext4.tar" --out "${T}/out-plain2"
    refuses "--out inside the repo refused" "inside the repo" --ap "${T}/AP_TEST_ext4.tar.md5" --out "${REPO_DIR}/firmware-extract"
    mkdir -p "${T}/out-full"; touch "${T}/out-full/x"
    refuses "--out not empty refused" "is not empty" --ap "${T}/AP_TEST_ext4.tar.md5" --out "${T}/out-full"
    refuses "super without vendor refused" "no partition named 'vendor'" --super "${T}/super-novendor.raw" --out "${T}/out-novendor"
    check "nothing written into the repo" bash -c '[[ ! -e "$1/firmware-extract" ]]' _ "${REPO_DIR}"
}

main() {
    command -v docker >/dev/null || die "docker not found"
    docker image inspect "${TOOL_IMAGE}" >/dev/null 2>&1 || die "missing ${TOOL_IMAGE}: run scripts/device-build-kernel.sh image"
    require_inside_root "${T}"
    rm -rf "${T:?}"
    mkdir -p "${T}"
    log "1. real super_empty.img"
    test_super_empty
    log "2. synthetic packages"
    build_packages
    test_end_to_end
    log "3. refusals"
    test_refusals
    printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
    [[ "${FAIL}" -eq 0 ]]
}

main "$@"
