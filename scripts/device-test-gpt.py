#!/usr/bin/env python3
"""Write a GPT disk image with one partition holding a given filesystem image.

Test helper for scripts/device-test-debug-initramfs.sh (T3.9): makes a disk
whose partition 1 carries a chosen GPT name (PARTLABEL), without root, loop
devices or sfdisk.

Usage: device-test-gpt.py OUT.img PART.img PARTLABEL
"""
import struct
import sys
import uuid
import zlib

SECTOR = 512
FIRST_LBA = 2048                      # 1 MiB aligned
ENTRIES = 128
ENTRY_SIZE = 128
LINUX_FS = uuid.UUID("0fc63daf-8483-4772-8e79-3d69d8477de4")
# Fixed GUIDs keep the test disks reproducible.
DISK_GUID = uuid.UUID("5048454e-4f44-4500-8000-000000000001")
PART_GUID = uuid.UUID("5048454e-4f44-4500-8000-000000000002")


def header(current, backup, entries_lba, last_usable, entries_crc):
    fields = [b"EFI PART", 0x00010000, 92, 0, 0, current, backup,
              FIRST_LBA, last_usable, DISK_GUID.bytes_le, entries_lba,
              ENTRIES, ENTRY_SIZE, entries_crc]
    fmt = "<8sIIIIQQQQ16sQIII"
    raw = struct.pack(fmt, *fields)
    fields[3] = zlib.crc32(raw)
    return struct.pack(fmt, *fields).ljust(SECTOR, b"\0")


def main():
    out, part_path, label = sys.argv[1:4]
    with open(part_path, "rb") as f:
        part = f.read()
    part_sectors = -(-len(part) // SECTOR)
    entry_sectors = ENTRIES * ENTRY_SIZE // SECTOR
    last_part = FIRST_LBA + part_sectors - 1
    total = last_part + 1 + entry_sectors + 1 + 2048
    last_usable = total - entry_sectors - 2

    name = label.encode("utf-16-le")
    if len(name) > 72:
        sys.exit("label too long")
    entry = struct.pack("<16s16sQQQ72s", LINUX_FS.bytes_le, PART_GUID.bytes_le,
                        FIRST_LBA, last_part, 0, name)
    entries = entry.ljust(ENTRIES * ENTRY_SIZE, b"\0")
    ecrc = zlib.crc32(entries)

    # Protective MBR
    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack("<B3sB3sII", 0, b"\x00\x02\x00", 0xEE, b"\xff\xff\xff",
                               1, min(total - 1, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xaa"

    with open(out, "wb") as f:
        f.truncate(total * SECTOR)
        f.seek(0)
        f.write(mbr)
        f.write(header(1, total - 1, 2, last_usable, ecrc))
        f.write(entries)
        f.seek(FIRST_LBA * SECTOR)
        f.write(part)
        f.seek((total - 1 - entry_sectors) * SECTOR)
        f.write(entries)
        f.write(header(total - 1, 1, total - 1 - entry_sectors, last_usable, ecrc))


if __name__ == "__main__":
    main()
