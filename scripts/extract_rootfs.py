#!/usr/bin/env python3
"""
extract_rootfs.py — carve the root filesystem out of a Carpuride W904 / T86PRO1
(Allwinner V536) SPI-NOR dump and rebuild a STANDARD SquashFS 4.0 superblock so
that stock `unsquashfs` can open it.

The vendor permutes the first 32 bytes of the SquashFS superblock (see
decode_squashfs_superblock.py). The data blocks are untouched, so we only need
to translate the 96-byte header back into standard field order and prepend it to
the original compressed body.

Usage:
    python3 -I extract_rootfs.py <dump.bin> [out.squashfs]

It locates the `rootfs` partition from the sunxi (softw411) table automatically;
if that fails it falls back to scanning for an 'hsqs' whose vendor-decoded fields
are self-consistent. Writes a standard SquashFS image you can then unpack:

    unsquashfs -no-xattrs -d rootfs_extracted out.squashfs
"""
import sys
import struct

COMP = {1: "gzip", 2: "lzma", 3: "lzo", 4: "xz", 5: "lz4", 6: "zstd"}


def find_rootfs_offset(data: bytes):
    """Return the flash offset of the 'rootfs' partition, or None.

    There can be a stray `softw411` copy in the boot region, so only accept a
    table with a sane partition count that actually contains a 'rootfs' entry.
    Partition start sectors are counted from the table's own base address.
    """
    i = 0
    while True:
        j = data.find(b"softw411", i)
        if j < 0:
            return None
        i = j + 1
        base = j - 8
        if base < 0:
            continue
        pcount = struct.unpack_from("<I", data, base + 24)[0]
        if not (1 <= pcount <= 64):
            continue
        for k in range(pcount):
            e = base + 0x20 + k * 0x80
            addr_lo = struct.unpack_from("<I", data, e + 4)[0]
            name = data[e + 32:e + 48].split(b"\x00")[0].decode("latin1")
            if name == "rootfs":
                return base + addr_lo * 512


def vendor_decode(data: bytes, off: int):
    sb = data[off:off + 96]
    if sb[0:4] != b"hsqs":
        return None
    v = {
        "mtime": struct.unpack_from("<I", sb, 4)[0],
        "block_size": struct.unpack_from("<I", sb, 8)[0],
        "fragments": struct.unpack_from("<I", sb, 12)[0],
        "compression": struct.unpack_from("<H", sb, 16)[0],
        "block_log": struct.unpack_from("<H", sb, 18)[0],
        "flags": struct.unpack_from("<H", sb, 20)[0],
        "no_ids": struct.unpack_from("<H", sb, 22)[0],
        "s_major": struct.unpack_from("<H", sb, 24)[0],
        "s_minor": struct.unpack_from("<H", sb, 26)[0],
        "inodes": struct.unpack_from("<I", sb, 28)[0],
    }
    v["tail"] = struct.unpack_from("<8Q", sb, 32)  # root,used,id,xattr,inode,dir,frag,lookup
    return v


def is_valid(v) -> bool:
    return (v and v["compression"] in COMP and (v["s_major"], v["s_minor"]) == (4, 0)
            and v["block_size"] == (1 << v["block_log"]))


def scan_for_rootfs(data: bytes):
    i = 0
    while True:
        j = data.find(b"hsqs", i)
        if j < 0:
            return None
        i = j + 1
        v = vendor_decode(data, j)
        if is_valid(v) and 0 < v["tail"][1] < len(data):
            return j


def rebuild_standard_superblock(v) -> bytes:
    # standard SquashFS 4.0 field order
    head = struct.pack(
        "<4sIIII HHHH HH",
        b"hsqs",
        v["inodes"], v["mtime"], v["block_size"], v["fragments"],
        v["compression"], v["block_log"], v["flags"], v["no_ids"],
        4, 0,
    )
    head += struct.pack("<8Q", *v["tail"])
    assert len(head) == 96, len(head)
    return head


def main() -> int:
    if len(sys.argv) not in (2, 3):
        print(__doc__)
        return 2
    data = open(sys.argv[1], "rb").read()
    out = sys.argv[2] if len(sys.argv) == 3 else "rootfs.squashfs"

    off = find_rootfs_offset(data)
    if off is not None and not is_valid(vendor_decode(data, off)):
        off = None
    if off is None:
        off = scan_for_rootfs(data)
    if off is None:
        print("could not locate a valid (vendor-reordered) rootfs SquashFS")
        return 1

    v = vendor_decode(data, off)
    bytes_used = v["tail"][1]
    print(f"rootfs @0x{off:x}  comp={COMP[v['compression']]}  "
          f"bytes_used={bytes_used} (0x{bytes_used:x})  inodes={v['inodes']}")

    image = rebuild_standard_superblock(v) + data[off + 96:off + bytes_used]
    open(out, "wb").write(image)
    print(f"wrote {out} ({len(image)} bytes)")
    print(f"next: unsquashfs -no-xattrs -d rootfs_extracted {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
