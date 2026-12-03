# 04 — Unpacking the vendor's SquashFS root filesystem

The root filesystem is a standard **XZ-compressed SquashFS 4.0** image — but the
vendor **permutes the fields in the first 32 bytes of the superblock**, so stock
`unsquashfs`, `squashfs-tools-ng`, and `sasquatch` all read garbage for the
`compression` and `version` fields and refuse to open it. This is the point most
public W904 guides get stuck on ("no tool can unpack the rootfs").

The fix is small: the **data blocks are untouched** (an XZ stream begins at byte
96, exactly where a standard image puts its first block), so we only need to
rewrite the 96-byte header into standard field order.

## The field permutation

```
off  standard SquashFS 4.0     vendor layout
---  -----------------------   -----------------------
  0  magic 'hsqs'              magic 'hsqs'
  4  inodes (u32)              mkfs_time (u32)
  8  mkfs_time (u32)           block_size (u32)
 12  block_size (u32)          fragments (u32)
 16  fragments (u32)           compression (u16), block_log (u16)
 20  compression (u16)         flags (u16), no_ids (u16)
 22  block_log (u16)
 24  flags (u16)               s_major (u16), s_minor (u16)
 26  no_ids (u16)
 28  s_major (u16)             inodes (u32)
 30  s_minor (u16)
 32  root_inode (u64)          root_inode (u64)   <-- 64-bit tail is STANDARD
 40  bytes_used  (u64)         bytes_used  (u64)
 48  id/xattr/inode/dir/       (unchanged)
     frag/lookup tables
```

Read with standard offsets you get e.g. `compression=192`, `version=906.0`
(garbage). Read with the vendor offsets you get a coherent image:
`compression=4 (xz)`, `block_size=262144 (2^18)`, `version=4.0`, and — the tell —
`mkfs_time` equal to the firmware build date.

## How to tell you've found the real rootfs (not a decoy)
The `boot` partition also contains an embedded SquashFS (around `0x370000`) whose
header decodes as "valid-looking" but whose internal table pointers are garbage —
it is **not** the root fs. The real rootfs is the one whose metadata-table
offsets (`inode/dir/frag/lookup/id`) point at plausible 2-byte metadata block
headers (size ≤ 8192). Locate it from the **partition table** (`rootfs` entry),
not by grabbing the first `hsqs` you find.

## Procedure (tested)

```sh
# 1. carve rootfs + rebuild a standard superblock (auto-locates via partition table)
python3 -I scripts/extract_rootfs.py stock_backup.bin rootfs.squashfs

# 2. confirm the header now reads cleanly
unsquashfs -s rootfs.squashfs
#   Found a valid SQUASHFS 4:0 superblock ...
#   Compression xz   Block size 262144

# 3. extract
unsquashfs -no-xattrs -d rootfs_extracted rootfs.squashfs
#   created 722 files / 87 directories / 98 symlinks   (example unit)
```

Requires `squashfs-tools` with XZ support (`unsquashfs` ≥ 4.5).

## Repacking (for a modified firmware)
To rebuild after editing, `mksquashfs rootfs_extracted new_rootfs -comp xz -b
262144 -noappend`, then **re-apply the vendor field permutation to the first 32
bytes** (invert the table above) before writing the partition back — the stock
bootloader expects the vendor layout. Keep `bytes_used` ≤ the `rootfs` partition
size (11.69 MB). This is the path for the debloat/rebuild work; always flash via
FEL with a verified backup on hand.
