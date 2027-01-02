#!/usr/bin/env bash
# Tests for scripts/device-ramdisk-segments.py, the ramdisk format check of
# scripts/device-repack-recovery.sh: uncompressed early newc cpio segments
# followed by a gzip main archive pass; zstd/xz main archives, misaligned
# archives and cpio-only files are refused.
#
# Runs on the x86_64 Docker host, in phonenode/device-kernel-builder:3 with
# --network none, labelled org.phonenode.owner=device / project=phonenode.
# Files: ~/phonenode/device/test/ramdisk-segments/ (recreated each run).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
TOOL_IMAGE="phonenode/device-kernel-builder:3"
PHONENODE_ROOT="${PHONENODE_ROOT:-${HOME}/phonenode/device}"
T="${PHONENODE_ROOT}/test/ramdisk-segments"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

case "$(realpath -m "${T}")/" in "$(realpath -m "${PHONENODE_ROOT}")/"*) ;; *) die "refusing ${T}" ;; esac
docker image inspect "${TOOL_IMAGE}" >/dev/null 2>&1 || die "missing ${TOOL_IMAGE}: run scripts/device-build-kernel.sh image"
rm -rf "${T:?}"
mkdir -p "${T}"

docker run --rm --name "phonenode-device-rdtest-$$" \
    --label org.phonenode.owner=device --label project=phonenode \
    --cpus 2 --memory 2g --memory-swap 2g --network none \
    --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "${REPO_DIR}:${REPO_DIR}:ro" -v "${T}:${T}" -w "${T}" \
    "${TOOL_IMAGE}" bash -euo pipefail -c '
SEG="$1/scripts/device-ramdisk-segments.py"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS  $*"; }
bad() { fail=$((fail + 1)); echo "FAIL  $*"; }

# Inputs: an early cpio as initramfs-tools makes it (kernel/.../*.ko.xz,
# stored uncompressed), a second early cpio, and a main cpio.
mkdir -p early/kernel/x86/microcode early2/usr/lib/modules/k/kernel main/scripts
head -c 70001 /dev/urandom | xz -q > early2/usr/lib/modules/k/kernel/a.ko.xz
head -c 1234 /dev/urandom > early/kernel/x86/microcode/GenuineIntel.bin
printf "#!/bin/sh\n" > main/init
(cd early && find . | LC_ALL=C sort | cpio -o -H newc --quiet) > early.cpio
(cd early2 && find . | LC_ALL=C sort | cpio -o -H newc --quiet) > early2.cpio
(cd main && find . | LC_ALL=C sort | cpio -o -H newc --quiet) > main.cpio
gzip -n -9 -c main.cpio > main.gz
xz -q --check=crc32 -c main.cpio > main.xz
printf "\x28\xb5\x2f\xfd fake zstd frame" > main.zst
cat main.gz > only-gzip.img
cat early.cpio main.gz > early-gzip.img
cat early.cpio early2.cpio main.gz > early2-gzip.img
cat early.cpio main.zst > early-zstd.img
cat early.cpio main.xz > early-xz.img
cat main.zst > only-zstd.img
cat early.cpio > only-cpio.img
{ cat early.cpio; printf "\0\0"; cat main.gz; } > misaligned.img
{ head -c 300 early.cpio; } > truncated.img

expect_ok() {  # name file kinds...
    local name="$1" f="$2"; shift 2
    local out kinds
    if out="$(python3 -I "$SEG" "$f" 2>&1)"; then
        kinds="$(awk "{print \$1}" <<<"$out" | tr "\n" " " | sed "s/ $//")"
        if [[ "$kinds" == "$*" ]]; then ok "$name ($(tr "\n" ";" <<<"$out"))"; else bad "$name: got $kinds"; fi
    else bad "$name: refused: $out"; fi
}
expect_refused() {  # name file pattern
    local out
    if out="$(python3 -I "$SEG" "$2" 2>&1)"; then bad "$1: accepted: $out"
    elif grep -q -- "$3" <<<"$out"; then ok "$1 ($out)"
    else bad "$1: wrong reason: $out"; fi
}

expect_ok      "gzip only"                    only-gzip.img   gzip
expect_ok      "early cpio + gzip"            early-gzip.img  cpio gzip
expect_ok      "two early cpio + gzip"        early2-gzip.img cpio cpio gzip
expect_refused "early cpio + zstd refused"    early-zstd.img  "is zstd"
expect_refused "early cpio + xz refused"      early-xz.img    "is xz"
expect_refused "zstd only refused"            only-zstd.img   "is zstd"
expect_refused "cpio only refused"            only-cpio.img   "no compressed main archive"
expect_refused "misaligned gzip refused"      misaligned.img  "broken padding"
expect_refused "truncated cpio refused"       truncated.img   "runs past the end\|bad cpio header"

# Segment lengths must add up to the file size.
sum="$(python3 -I "$SEG" early2-gzip.img | awk "{s += \$3} END {print s}")"
if [[ "$sum" -eq "$(stat -c %s early2-gzip.img)" ]]; then ok "segments cover the whole file ($sum bytes)"; else bad "segments sum $sum"; fi

echo; echo "$pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
' _ "${REPO_DIR}"
