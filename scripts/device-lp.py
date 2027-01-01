#!/usr/bin/env python3
"""Read Android dynamic-partition ("super", liblp) images: list or extract.

Used by scripts/device-extract-firmware.sh (T4.3) to pull the `vendor` logical
partition out of a Samsung super.img without AOSP's lpunpack. Format: AOSP
system/core fs_mgr/liblp/include/liblp/metadata_format.h (checked at
system/core a3b721a32242006b59cb12bd62c9133632af3a2d), metadata major version
10, minor 0-2. Every checksum (geometry, header, tables) is verified.

The input may be raw or an Android sparse image (as Samsung ships super.img
after lz4); sparse images are read in place, no full-size copy is made.

Usage:
  device-lp.py list IMAGE
  device-lp.py extract IMAGE PARTITION OUTFILE
"""
import hashlib
import struct
import sys

SECTOR = 512
RESERVED = 4096
GEOMETRY_SIZE = 4096
GEOMETRY_MAGIC = 0x616C4467
HEADER_MAGIC = 0x414C5030
SPARSE_MAGIC = 0xED26FF3A
TARGET_LINEAR, TARGET_ZERO = 0, 1


class Fail(Exception):
    pass


class RawImage:
    def __init__(self, path):
        self.f = open(path, "rb")
        self.f.seek(0, 2)
        self.size = self.f.tell()

    def read(self, offset, length):
        self.f.seek(offset)
        data = self.f.read(length)
        if len(data) != length:
            raise Fail(f"short read at {offset} (+{length}), image is {self.size} bytes")
        return data


class SparseImage:
    """Random access to an Android sparse image (libsparse format 1.0)."""

    def __init__(self, path):
        self.f = open(path, "rb")
        hdr = self.f.read(28)
        (magic, major, _minor, fhdr, chdr, blk, total_blks, total_chunks,
         _crc) = struct.unpack("<IHHHHIIII", hdr)
        if magic != SPARSE_MAGIC or major != 1:
            raise Fail("not a sparse image v1")
        self.blk = blk
        self.size = total_blks * blk
        self.chunks = []  # (out_start, out_len, kind, file_offset_or_fill)
        pos, out = fhdr, 0
        for _ in range(total_chunks):
            self.f.seek(pos)
            ctype, _r, nblk, total = struct.unpack("<HHII", self.f.read(12))
            body = pos + chdr
            n = nblk * blk
            if ctype == 0xCAC1:    # raw
                self.chunks.append((out, n, "raw", body))
            elif ctype == 0xCAC2:  # fill (4-byte pattern)
                self.f.seek(body)
                self.chunks.append((out, n, "fill", self.f.read(4)))
            elif ctype == 0xCAC3:  # don't care
                self.chunks.append((out, n, "zero", None))
            elif ctype == 0xCAC4:  # crc32, no output
                n = 0
            else:
                raise Fail(f"unknown sparse chunk type {ctype:#x}")
            out += n
            pos += total
        if out != self.size:
            raise Fail(f"sparse chunks cover {out} bytes, header says {self.size}")

    def read(self, offset, length):
        if offset + length > self.size:
            raise Fail(f"read past end of image at {offset} (+{length})")
        parts, end = [], offset + length
        for start, n, kind, src in self.chunks:
            if start + n <= offset or start >= end:
                continue
            lo, hi = max(offset, start), min(end, start + n)
            if kind == "raw":
                self.f.seek(src + lo - start)
                parts.append(self.f.read(hi - lo))
            elif kind == "fill":
                phase = (lo - start) % 4
                parts.append((src * ((hi - lo) // 4 + 2))[phase:phase + hi - lo])
            else:
                parts.append(bytes(hi - lo))
        data = b"".join(parts)
        if len(data) != length:
            raise Fail("sparse read came up short")
        return data


def open_image(path):
    with open(path, "rb") as f:
        magic = struct.unpack("<I", f.read(4))[0]
    return SparseImage(path) if magic == SPARSE_MAGIC else RawImage(path)


def cstr(b):
    return b.split(b"\0", 1)[0].decode("ascii", "replace")


def read_metadata(img):
    # A flashable super image has 4096 reserved bytes, then the geometry and its
    # backup, then the metadata slots. lpmake's metadata-only "super_empty.img"
    # (liblp images.cpp WriteToImageFile) is the geometry at 0, then one metadata
    # copy right after it.
    if struct.unpack("<I", img.read(0, 4))[0] == GEOMETRY_MAGIC:
        geo_off, base, layout = 0, GEOMETRY_SIZE, "empty"
    else:
        geo_off, base, layout = RESERVED, RESERVED + GEOMETRY_SIZE * 2, "full"
    geo = img.read(geo_off, GEOMETRY_SIZE)
    magic, struct_size = struct.unpack_from("<II", geo, 0)
    if magic != GEOMETRY_MAGIC:
        raise Fail("no LP geometry magic at 0 or 4096: not a super image")
    blank = bytearray(geo[:struct_size])
    blank[8:40] = bytes(32)
    if hashlib.sha256(blank).digest() != geo[8:40]:
        raise Fail("geometry checksum mismatch")
    max_size, slots, block_size = struct.unpack_from("<III", geo, 40)

    head = img.read(base, 256)
    (hmagic, major, minor, hsize) = struct.unpack_from("<IHHI", head, 0)
    if hmagic != HEADER_MAGIC:
        raise Fail("no LP metadata header magic")
    if major != 10 or minor > 2:
        raise Fail(f"unsupported metadata version {major}.{minor}")
    head = img.read(base, hsize)
    blank = bytearray(head)
    blank[12:44] = bytes(32)
    if hashlib.sha256(blank).digest() != head[12:44]:
        raise Fail("metadata header checksum mismatch")
    tables_size = struct.unpack_from("<I", head, 44)[0]
    tables = img.read(base + hsize, tables_size)
    if hashlib.sha256(tables).digest() != head[48:80]:
        raise Fail("metadata tables checksum mismatch")

    def table(idx):
        off, num, esize = struct.unpack_from("<III", head, 80 + 12 * idx)
        return [tables[off + i * esize: off + (i + 1) * esize] for i in range(num)]

    parts = [dict(zip(("name", "attributes", "first_extent", "num_extents", "group"),
                      (cstr(e[:36]),) + struct.unpack_from("<IIII", e, 36)))
             for e in table(0)]
    extents = [dict(zip(("sectors", "type", "data", "source"), struct.unpack_from("<QIQI", e, 0)))
               for e in table(1)]
    groups = [cstr(e[:36]) for e in table(2)]
    devices = [dict(first_sector=struct.unpack_from("<Q", e, 0)[0],
                    size=struct.unpack_from("<Q", e, 16)[0], name=cstr(e[24:60]))
               for e in table(3)]
    return dict(layout=layout, version=f"{major}.{minor}", max_size=max_size, slots=slots,
                block_size=block_size, partitions=parts, extents=extents,
                groups=groups, devices=devices)


def part_extents(meta, name):
    for p in meta["partitions"]:
        if p["name"] == name:
            return meta["extents"][p["first_extent"]:p["first_extent"] + p["num_extents"]]
    raise Fail(f"no partition named {name!r}; have: "
               + ", ".join(p["name"] for p in meta["partitions"]))


def cmd_list(path):
    img = open_image(path)
    meta = read_metadata(img)
    print(f"image: {type(img).__name__}, {img.size} bytes, {meta['layout']} layout; metadata {meta['version']}, "
          f"{meta['slots']} slot(s), block {meta['block_size']}")
    for d in meta["devices"]:
        print(f"block device: {d['name']} size {d['size']} first_sector {d['first_sector']}")
    for p in meta["partitions"]:
        ext = part_extents(meta, p["name"])
        size = sum(e["sectors"] for e in ext) * SECTOR
        group = meta["groups"][p["group"]] if p["group"] < len(meta["groups"]) else "?"
        print(f"partition: {p['name']} group {group} size {size} extents {len(ext)}")


def cmd_extract(path, name, out):
    img = open_image(path)
    meta = read_metadata(img)
    if meta["layout"] == "empty":
        raise Fail("this is a metadata-only super_empty image: it holds no partition data")
    ext = part_extents(meta, name)
    if not ext:
        raise Fail(f"partition {name!r} has no extents (empty)")
    total = 0
    with open(out, "wb") as f:
        for e in ext:
            n = e["sectors"] * SECTOR
            if e["type"] == TARGET_ZERO:
                f.write(bytes(n))
            elif e["type"] == TARGET_LINEAR:
                if e["source"] != 0:
                    raise Fail("extent on a second block device: not supported")
                off, left = e["data"] * SECTOR, n
                while left:
                    chunk = min(left, 64 << 20)
                    f.write(img.read(off, chunk))
                    off += chunk
                    left -= chunk
            else:
                raise Fail(f"unknown extent type {e['type']}")
            total += n
    print(f"extracted {name}: {total} bytes, {len(ext)} extent(s) -> {out}")


def main(argv):
    try:
        if len(argv) == 3 and argv[1] == "list":
            cmd_list(argv[2])
        elif len(argv) == 5 and argv[1] == "extract":
            cmd_extract(argv[2], argv[3], argv[4])
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except Fail as e:
        print(f"device-lp: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
