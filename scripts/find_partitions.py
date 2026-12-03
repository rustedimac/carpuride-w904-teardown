#!/usr/bin/env python3
"""
find_partitions.py — parse the Allwinner "sunxi MBR" partition table out of a
raw SPI-NOR dump of a Carpuride W904 / T86PRO1 (Allwinner V536) unit.

The table is marked by the ASCII magic `softw411`. On this device it lives at
flash offset 0xFC000 and uses 512-byte sectors. Each 0x80-byte entry carries a
start sector and length (in sectors) plus a name.

Usage:
    python3 -I find_partitions.py <dump.bin>

Output: one line per partition with byte offsets and sizes.
"""
import sys
import struct


def find_mbr(data: bytes):
    """Return the base offset of the real sunxi partition table.

    There can be more than one `softw411` string in a dump (a stray copy lives
    in the boot/recovery region). The real table has a sane partition count and
    contains a 'rootfs' entry. Magic sits at header offset +8.
    """
    best = None
    i = 0
    while True:
        j = data.find(b"softw411", i)
        if j < 0:
            break
        i = j + 1
        base = j - 8
        if base < 0:
            continue
        pcount = struct.unpack_from("<I", data, base + 24)[0]
        if not (1 <= pcount <= 64):
            continue
        names = {
            data[base + 0x20 + k * 0x80 + 32:base + 0x20 + k * 0x80 + 48]
            .split(b"\x00")[0].decode("latin1")
            for k in range(pcount)
        }
        if "rootfs" in names:
            return base
        best = best or base
    return best


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    data = open(sys.argv[1], "rb").read()

    base = find_mbr(data)
    if base is None:
        print("no valid softw411 partition table found — not a matching dump?")
        return 1
    crc, ver = struct.unpack_from("<II", data, base)
    pcount = struct.unpack_from("<I", data, base + 24)[0]
    print(f"sunxi MBR @0x{base:x}  version=0x{ver:08x}  partitions={pcount}")
    print(f"{'name':<14}{'start':>12}{'end':>12}{'size':>12}")

    SECTOR = 512
    # Partition start sectors are counted from the table's own base address.
    region_base = base
    for i in range(pcount):
        e = base + 0x20 + i * 0x80
        addr_lo = struct.unpack_from("<I", data, e + 4)[0]
        len_lo = struct.unpack_from("<I", data, e + 12)[0]
        name = data[e + 32:e + 48].split(b"\x00")[0].decode("latin1")
        start = region_base + addr_lo * SECTOR
        size = len_lo * SECTOR
        print(f"{name:<14}0x{start:>10x}0x{start + size:>10x}{size / 1048576:>9.2f}MB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
