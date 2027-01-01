#!/usr/bin/env python3
"""Walk an initramfs file the way Linux 4.19 unpacks it, and check the format.

Used by scripts/device-repack-recovery.sh. Accepted layout:
  zero or more uncompressed newc cpio archives ("070701"/"070702"), each
  optionally followed by NUL padding, then exactly one main archive that is
  gzip (or legacy lz4, as Lineage's own ramdisk). Anything after the main
  archive's start is left to the decompressor, as the kernel does.

Why this layout: initramfs-tools puts already-compressed modules/firmware in
an uncompressed "early" cpio in front of the compressed main archive. Linux
4.19 init/initramfs.c unpack_to_rootfs() reads such concatenations: a '0' at a
4-aligned offset starts an uncompressed cpio, NULs are skipped, anything else
goes to decompress_method(). After a cpio trailer the next archive must start
4-aligned, or do_reset() fails with "broken padding"; that is checked here.

Refused main archives: zstd (4.19 has no zstd), xz/lzma/bzip2/lzo (the kernel
has them, but gzip is the agreed format, board T2.3), anything unknown.

Output, one line per segment: "<kind> <offset> <length>"; exit 1 on refusal.
Usage: device-ramdisk-segments.py FILE
"""
import sys

MAIN_OK = {b"\x1f\x8b": "gzip", b"\x1f\x9e": "gzip", b"\x02\x21\x4c\x18": "lz4-legacy"}
MAIN_REFUSED = {
    b"\x28\xb5\x2f\xfd": "zstd: Linux 4.19 can't unpack it. Use COMPRESS=gzip (board T2.3)",
    b"\xfd7zXZ": "xz: refused, gzip is the agreed format. Use COMPRESS=gzip (board T2.3)",
    b"\x5d\x00\x00": "lzma: refused, gzip is the agreed format. Use COMPRESS=gzip",
    b"BZh": "bzip2: refused, gzip is the agreed format. Use COMPRESS=gzip",
    b"\x89LZO": "lzo: refused, gzip is the agreed format. Use COMPRESS=gzip",
}


class Fail(Exception):
    pass


def align4(n):
    return (n + 3) & ~3


def walk_cpio(data, off):
    """Return the offset just after the TRAILER!!! entry (and its padding)."""
    while True:
        h = data[off:off + 110]
        if len(h) < 110 or h[:6] not in (b"070701", b"070702"):
            raise Fail(f"bad cpio header at byte {off}")
        try:
            fsize = int(h[54:62], 16)
            nsize = int(h[94:102], 16)
        except ValueError:
            raise Fail(f"bad cpio header fields at byte {off}")
        name = data[off + 110:off + 110 + nsize - 1]
        off = align4(off + 110 + nsize)
        off = align4(off + fsize)
        if off > len(data):
            raise Fail("cpio archive runs past the end of the file")
        if name == b"TRAILER!!!":
            return off


def segments(data):
    out, off = [], 0
    while True:
        start = off
        while off < len(data) and data[off] == 0:
            off += 1
        if off > start and out:
            kind, s, n = out[-1]
            out[-1] = (kind, s, n + off - start)     # padding belongs to the archive before it
        elif off > start:
            out.append(("zeros", start, off - start))
        if off >= len(data):
            raise Fail("no compressed main archive after the uncompressed cpio segments")
        if off & 3:
            raise Fail(f"archive at byte {off} is not 4-byte aligned: the kernel would stop with 'broken padding'")
        if data[off:off + 6] in (b"070701", b"070702"):
            end = walk_cpio(data, off)
            out.append(("cpio", off, end - off))
            off = end
            continue
        for magic, kind in MAIN_OK.items():
            if data.startswith(magic, off):
                out.append((kind, off, len(data) - off))
                return out
        for magic, why in MAIN_REFUSED.items():
            if data.startswith(magic, off):
                raise Fail(f"main archive at byte {off} is {why}")
        raise Fail(f"unknown format at byte {off} (starts {data[off:off + 4].hex()}); expected a gzip cpio")


def main(argv):
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    with open(argv[1], "rb") as f:
        data = f.read()
    try:
        for kind, off, n in segments(data):
            print(kind, off, n)
    except Fail as e:
        print(f"ramdisk: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
