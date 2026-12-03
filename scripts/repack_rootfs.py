#!/usr/bin/env python3
"""
repack_rootfs.py — turn a STANDARD SquashFS 4.0 image (what mksquashfs emits)
into the vendor on-flash layout the W904 / T86PRO1 bootloader + kernel expect,
by re-applying the vendor permutation of the first 32 superblock bytes.

This is the inverse of the decode in extract_rootfs.py / decode_squashfs_
superblock.py. The data blocks (from byte 32 onward: root_inode, bytes_used,
the table pointers, and the XZ stream at byte 96) are byte-identical; only the
first 32 bytes are reordered.

Field map (standard offset -> vendor offset):
    magic        std[0:4]   -> ven[0:4]
    mkfs_time    std[8:12]  -> ven[4:8]
    block_size   std[12:16] -> ven[8:12]
    fragments    std[16:20] -> ven[12:16]
    compression  std[20:22] -> ven[16:18]
    block_log    std[22:24] -> ven[18:20]
    flags        std[24:26] -> ven[20:22]
    no_ids       std[26:28] -> ven[22:24]
    s_major      std[28:30] -> ven[24:26]
    s_minor      std[30:32] -> ven[26:28]
    inodes       std[4:8]   -> ven[28:32]
    (bytes 32..end unchanged)

Usage:
    python3 -I repack_rootfs.py <standard.squashfs> <out_vendor.squashfs> [part_size_hex]

part_size_hex (optional): the rootfs partition size (e.g. 0xBB0000). If given,
the tool refuses to write an image larger than it.
"""
import sys

MAGIC = b"hsqs"
# (vendor_offset, length, standard_offset)
PERMUTE = [
    (0, 4, 0),    # magic
    (4, 4, 8),    # mkfs_time
    (8, 4, 12),   # block_size
    (12, 4, 16),  # fragments
    (16, 2, 20),  # compression
    (18, 2, 22),  # block_log
    (20, 2, 24),  # flags
    (22, 2, 26),  # no_ids
    (24, 2, 28),  # s_major
    (26, 2, 30),  # s_minor
    (28, 4, 4),   # inodes
]


def std_to_vendor(std_hdr: bytes) -> bytes:
    """Permute the first 32 bytes of a standard SquashFS header into vendor order.
    Bytes 32.. are returned appended unchanged by the caller."""
    assert std_hdr[:4] == MAGIC, "input is not a standard SquashFS image"
    ven = bytearray(32)
    for voff, ln, soff in PERMUTE:
        ven[voff:voff + ln] = std_hdr[soff:soff + ln]
    return bytes(ven)


def main() -> int:
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]
    limit = int(sys.argv[3], 0) if len(sys.argv) == 4 else None
    data = open(src, "rb").read()
    if data[:4] != MAGIC:
        sys.exit("source does not start with 'hsqs' — not a standard SquashFS")
    if limit is not None and len(data) > limit:
        sys.exit("image %d bytes exceeds partition limit 0x%X (%d)" %
                 (len(data), limit, limit))
    out = std_to_vendor(data[:32]) + data[32:]
    assert len(out) == len(data)
    open(dst, "wb").write(out)
    print("wrote %s (%d bytes)%s" %
          (dst, len(out),
           "" if limit is None else "  budget 0x%X, headroom %d" % (limit, limit - len(out))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
