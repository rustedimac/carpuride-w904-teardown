#!/usr/bin/env python3
"""
decode_squashfs_superblock.py — decode the DELIBERATELY REORDERED SquashFS
superblock used by the Carpuride W904 / T86PRO1 root filesystem.

Background
----------
The vendor ships a standard XZ-compressed SquashFS 4.0 image, but with the
fields in the first 32 bytes of the superblock permuted. Standard tools
(`unsquashfs`, `squashfs-tools-ng`, `sasquatch`) read `compression` and
`version` from the standard offsets, get garbage (e.g. compression=192,
version=906.0), and refuse the image. The data blocks themselves are
untouched (an XZ stream begins at byte 96, exactly where a standard image
puts its first block), so the image is fully recoverable.

Observed vendor field order vs. standard SquashFS 4.0:

    off  standard field        vendor field at this offset
    ---  --------------------  ----------------------------
      0  magic 'hsqs'          magic 'hsqs'
      4  inodes (u32)          mkfs_time (u32)
      8  mkfs_time (u32)       block_size (u32)
     12  block_size (u32)      fragments (u32)
     16  fragments (u32)       compression (u16) + block_log (u16)
     20  compression (u16)     flags (u16) + no_ids (u16)
     22  block_log (u16)         ^
     24  flags (u16)           s_major (u16) + s_minor (u16)
     26  no_ids (u16)            ^
     28  s_major (u16)         inodes (u32)
     30  s_minor (u16)           ^
     32  root_inode (u64)      root_inode (u64)   <- 64-bit tail is STANDARD
     40  bytes_used (u64)      bytes_used (u64)
     48  id_table (u64)        ... (unchanged) ...

Usage:
    python3 -I decode_squashfs_superblock.py <dump.bin> <offset_hex>
    e.g. python3 -I decode_squashfs_superblock.py stock.bin 0x380000
"""
import sys
import struct
import datetime

COMP = {1: "gzip", 2: "lzma", 3: "lzo", 4: "xz", 5: "lz4", 6: "zstd"}


def decode(data: bytes, off: int) -> dict:
    sb = data[off:off + 96]
    if sb[0:4] != b"hsqs":
        raise ValueError("no 'hsqs' magic at that offset")
    f = {}
    f["mtime"] = struct.unpack_from("<I", sb, 4)[0]
    f["block_size"] = struct.unpack_from("<I", sb, 8)[0]
    f["fragments"] = struct.unpack_from("<I", sb, 12)[0]
    f["compression"] = struct.unpack_from("<H", sb, 16)[0]
    f["block_log"] = struct.unpack_from("<H", sb, 18)[0]
    f["flags"] = struct.unpack_from("<H", sb, 20)[0]
    f["no_ids"] = struct.unpack_from("<H", sb, 22)[0]
    f["s_major"] = struct.unpack_from("<H", sb, 24)[0]
    f["s_minor"] = struct.unpack_from("<H", sb, 26)[0]
    f["inodes"] = struct.unpack_from("<I", sb, 28)[0]
    (f["root_inode"], f["bytes_used"], f["id_table"], f["xattr_table"],
     f["inode_table"], f["dir_table"], f["frag_table"],
     f["lookup_table"]) = struct.unpack_from("<8Q", sb, 32)
    f["xz_at_96"] = data[off + 96:off + 102] == b"\xfd7zXZ\x00"
    return f


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    data = open(sys.argv[1], "rb").read()
    off = int(sys.argv[2], 0)
    f = decode(data, off)

    print(f"superblock @0x{off:x} (vendor field order)")
    print(f"  mtime        : {datetime.datetime.utcfromtimestamp(f['mtime'])} UTC")
    print(f"  compression  : {f['compression']} ({COMP.get(f['compression'], '??')})")
    print(f"  block_size   : {f['block_size']} (2^{f['block_log']})")
    print(f"  version      : {f['s_major']}.{f['s_minor']}")
    print(f"  inodes       : {f['inodes']}   fragments: {f['fragments']}   ids: {f['no_ids']}")
    print(f"  bytes_used   : {f['bytes_used']} (0x{f['bytes_used']:x})")
    print(f"  tables       : inode=0x{f['inode_table']:x} dir=0x{f['dir_table']:x} "
          f"frag=0x{f['frag_table']:x} lookup=0x{f['lookup_table']:x} id=0x{f['id_table']:x}")

    ok = (f["compression"] in COMP and (f["s_major"], f["s_minor"]) == (4, 0)
          and f["block_size"] == (1 << f["block_log"]) and f["xz_at_96"]
          and f["xattr_table"] == 0xFFFFFFFFFFFFFFFF)
    print(f"\n  looks like a valid vendor-reordered SquashFS 4.0: {ok}")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
