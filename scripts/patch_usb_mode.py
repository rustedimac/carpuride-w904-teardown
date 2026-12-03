#!/usr/bin/env python3
"""
patch_usb_mode.py — flip the W904 / T86PRO1 (Allwinner V536) USB OTG port from
HOST to DEVICE (or OTG) mode so the stock, unauthenticated `adbd` enumerates
to a PC. Works entirely offline on a copy of the SPI-NOR dump; it never talks
to the device.

Why this is more than a one-byte patch
--------------------------------------
The board DTB that the kernel boots with is *not* a free-standing blob. It is
the `dtb` item inside the `sunxi-package` (TOC1) container at flash 0x10000,
next to scp / optee / u-boot / soc-cfg. boot0 validates that container with an
additive checksum before jumping to it:

    add_sum = sum(all little-endian u32 words of the package, with the
                  add_sum field itself replaced by 0x5F0A6C39)  mod 2**32

Change one DTB byte without fixing add_sum and boot0 rejects the package
(the unit then falls back to FEL — recoverable, but not what we want).

What it does
------------
1. Verifies the stock TOC1 header + checksum (refuses to continue otherwise).
2. Walks the FDT structure block of the `dtb` item to find node `usbc0@0`
   and the exact offsets of `usb_port_type` / `usb_host_init_state`.
3. Patches them, recomputes add_sum, re-verifies.
4. Diffs stock vs patched and aborts if anything other than those value
   bytes and the add_sum field changed.
5. Writes the patched boot_package region (minimal FEL write) and a full
   patched image, and prints sha256s + the FEL commands to review.

Modes
-----
  device : usb_port_type=0                         (ADB works; no USB host)
  otg    : usb_port_type=2, usb_host_init_state=0  (starts as device; NOTE
           usb_detect_type=0 on this board, so automatic role switching may
           not happen — treat as experimental)
  host   : usb_port_type=1, usb_host_init_state=1  (stock values; for revert)

Usage:
    python3 -I patch_usb_mode.py <stock_dump.bin> <mode> <out_dir>
"""
import hashlib
import os
import struct
import sys

TOC1_OFFSET = 0x10000
TOC1_MAGIC = 0x89119800
TOC1_STAMP = 0x5F0A6C39
TOC1_HEAD_SIZE = 64
TOC1_ITEM_SIZE = 368
CKSUM_FIELD = 20          # offset of add_sum inside the TOC1 header

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE, FDT_END_NODE, FDT_PROP, FDT_NOP, FDT_END = 1, 2, 3, 4, 9

TARGET_NODE = "usbc0@0"
MODES = {
    "device": {"usb_port_type": 0},
    "device-full": {"usb_port_type": 0, "usb_host_init_state": 0},
    "otg":    {"usb_port_type": 2, "usb_host_init_state": 0},
    "host":   {"usb_port_type": 1, "usb_host_init_state": 1},
}


def toc1_checksum(pkg: bytes) -> int:
    buf = bytearray(pkg)
    struct.pack_into("<I", buf, CKSUM_FIELD, TOC1_STAMP)
    n = len(buf) // 4
    return sum(struct.unpack_from("<%dI" % n, buf)) & 0xFFFFFFFF


def parse_toc1(img: bytes):
    name = img[TOC1_OFFSET:TOC1_OFFSET + 16].split(b"\0")[0]
    magic, add_sum, _serial, _status, items, valid_len = struct.unpack_from(
        "<6I", img, TOC1_OFFSET + 16)
    if name != b"sunxi-package" or magic != TOC1_MAGIC:
        sys.exit("no sunxi-package TOC1 at 0x%X — wrong dump?" % TOC1_OFFSET)
    if valid_len % 4 or valid_len > 0x100000:
        sys.exit("implausible TOC1 valid_len 0x%X" % valid_len)
    entries = {}
    for k in range(items):
        e = TOC1_OFFSET + TOC1_HEAD_SIZE + k * TOC1_ITEM_SIZE
        nm = img[e:e + 64].split(b"\0")[0].decode()
        dofs, dlen = struct.unpack_from("<II", img, e + 64)
        entries[nm] = (TOC1_OFFSET + dofs, dlen)
    return add_sum, valid_len, entries


def find_props(img: bytes, dtb_off: int, node_name: str, wanted):
    """Return {prop_name: absolute_offset_of_u32_value} inside node_name."""
    (magic, totalsize, off_struct, off_strings, _mem, _ver, _lc, _bcpu,
     size_strings, size_struct) = struct.unpack_from(">10I", img, dtb_off)
    if magic != FDT_MAGIC:
        sys.exit("dtb item does not start with FDT magic")
    strings = img[dtb_off + off_strings: dtb_off + off_strings + size_strings]
    p = dtb_off + off_struct
    end = p + size_struct
    stack, found, hits = [], {}, 0
    while p < end:
        tok = struct.unpack_from(">I", img, p)[0]
        p += 4
        if tok == FDT_BEGIN_NODE:
            z = img.index(b"\0", p)
            stack.append(img[p:z].decode(errors="replace"))
            if stack[-1] == node_name:
                hits += 1
            p = (z + 1 + 3) & ~3
        elif tok == FDT_END_NODE:
            stack.pop()
        elif tok == FDT_PROP:
            ln, nameoff = struct.unpack_from(">II", img, p)
            p += 8
            pname = strings[nameoff:strings.index(b"\0", nameoff)].decode()
            if stack and stack[-1] == node_name and pname in wanted:
                if ln != 4:
                    sys.exit("%s/%s is %d bytes, expected u32" % (node_name, pname, ln))
                found[pname] = p
            p = (p + ln + 3) & ~3
        elif tok == FDT_NOP:
            continue
        elif tok == FDT_END:
            break
        else:
            sys.exit("bad FDT token 0x%X at 0x%X" % (tok, p - 4))
    if hits != 1:
        sys.exit("expected exactly one %s node, found %d" % (node_name, hits))
    missing = set(wanted) - set(found)
    if missing:
        sys.exit("properties not found in %s: %s" % (node_name, sorted(missing)))
    return found


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def main():
    if len(sys.argv) != 4 or sys.argv[2] not in MODES:
        sys.exit(__doc__)
    src, mode, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    stock = open(src, "rb").read()
    if len(stock) != 16 * 1024 * 1024:
        sys.exit("expected a 16 MiB full dump, got %d bytes" % len(stock))

    add_sum, valid_len, entries = parse_toc1(stock)
    pkg = slice(TOC1_OFFSET, TOC1_OFFSET + valid_len)
    if toc1_checksum(stock[pkg]) != add_sum:
        sys.exit("stock TOC1 checksum mismatch — refusing to patch")
    print("stock TOC1 ok: add_sum 0x%08X, valid_len 0x%X" % (add_sum, valid_len))
    dtb_off, dtb_len = entries["dtb"]
    print("dtb item @ 0x%X (len 0x%X)" % (dtb_off, dtb_len))

    wanted = MODES[mode]
    all_props = ("usb_port_type", "usb_host_init_state", "usb_detect_type")
    offs = find_props(stock, dtb_off, TARGET_NODE, all_props)
    for k in all_props:
        print("  %-20s @ 0x%06X = %d" % (k, offs[k], struct.unpack_from(">I", stock, offs[k])[0]))

    img = bytearray(stock)
    for k, v in wanted.items():
        struct.pack_into(">I", img, offs[k], v)
    new_sum = toc1_checksum(img[pkg])
    struct.pack_into("<I", img, TOC1_OFFSET + CKSUM_FIELD, new_sum)
    if toc1_checksum(img[pkg]) != new_sum:
        sys.exit("internal error: checksum does not re-verify")

    # Safety gate: only the patched u32 values and the add_sum field may differ.
    allowed = set(range(TOC1_OFFSET + CKSUM_FIELD, TOC1_OFFSET + CKSUM_FIELD + 4))
    for k in wanted:
        allowed |= set(range(offs[k], offs[k] + 4))
    changed = [i for i in range(len(stock)) if stock[i] != img[i]]
    stray = [i for i in changed if i not in allowed]
    if stray:
        sys.exit("unexpected byte changes at %s — aborting" % [hex(i) for i in stray[:8]])
    print("mode=%s  add_sum 0x%08X -> 0x%08X" % (mode, add_sum, new_sum))
    for i in changed:
        print("  0x%06X: %02X -> %02X" % (i, stock[i], img[i]))

    os.makedirs(out_dir, exist_ok=True)
    region = bytes(img[pkg])
    region_path = os.path.join(out_dir, "boot_package_%s_0x%X.bin" % (mode, TOC1_OFFSET))
    full_path = os.path.join(out_dir, "full_%s.bin" % mode)
    open(region_path, "wb").write(region)
    open(full_path, "wb").write(bytes(img))
    print("\nwrote %s\n  sha256 %s" % (region_path, sha(region)))
    print("wrote %s\n  sha256 %s" % (full_path, sha(bytes(img))))
    print("stock region sha256 %s (rollback = write this back)" % sha(stock[pkg]))
    print("\nReview, then (Mac, device in FEL) — NOT run by this script:")
    print("  sunxi-fel spiflash-write 0x%X %s" % (TOC1_OFFSET, region_path))
    print("  sunxi-fel spiflash-read 0x%X 0x%X readback.bin && shasum -a 256 readback.bin"
          % (TOC1_OFFSET, valid_len))


if __name__ == "__main__":
    main()
