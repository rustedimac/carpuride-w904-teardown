# 03 — SPI-NOR flash layout

16 MiB SPI-NOR. The authoritative partition table is the Allwinner "sunxi MBR",
marked by the ASCII magic `softw411`, located at flash offset **`0xFC000`**, with
512-byte sectors. Partition start sectors are counted from the table's base
(`0xFC000`).

> Note: a stray `softw411` string also appears in the boot/recovery region around
> `0x92E6B`; it is **not** the real table. Parse only the one with a sane
> partition count that contains a `rootfs` entry (see `scripts/find_partitions.py`).

## Partition table

| Partition | Start | End | Size | Contents |
| --- | --- | --- | --- | --- |
| `boot` | `0x100000` | `0x380000` | 2.50 MB | legacy uImage kernel (`ARM OpenWrt Linux-4.9.118`) + an embedded SquashFS |
| `rootfs` | `0x380000` | `0xF30000` | 11.69 MB | main SquashFS root filesystem (XZ) |
| `overlay` | `0xF30000` | `0xFB0000` | 0.50 MB | writable overlay (user data / settings) |
| `bootlogo` | `0xFB0000` | `0xFD0000` | 0.12 MB | boot splash |
| `env` | `0xFD0000` | `0xFF0000` | 0.12 MB | U-Boot environment |
| `UDISK` | `0xFF0000` | — | 0 | (empty) |

These six names match the kernel's boot-log partition list.

### Overlay partition (writable layer) — **[confirmed]**
The `overlay` partition (`0xF30000`, 0.5 MB) is a **JFFS2** filesystem (magic
`0x1985`) used as the **overlayfs upperdir** over the read-only SquashFS root — the
standard OpenWrt layout. Enumerated contents of a real unit's overlay: **only UI
settings** (`.../minigui/res/data/setting.lua`, `setting_view.lua`) — i.e. language,
CarPlay pairings, and preferences. It holds **no** `init.d` / `adbd` / system files,
so a modified file in the reflashed SquashFS lower layer is **not shadowed** by the
overlay and takes effect cleanly. (A factory/`device-full` reset wipes this
partition — which is why it drops back to the language-select screen.) Leaving this
partition untouched during a rootfs reflash preserves pairings and settings.

## Region map (below the partition table, `0x0`–`0x100000`)
This is the SPL / bootloader / secure-boot area (not covered by the partition table):

| Offset | What |
| --- | --- |
| `0x000000` | `eGON.BT0` boot0 (SPL) |
| `0x010000` | `sunxi-package` container |
| `~0x088960` | SPL device tree (DTB; does **not** contain `usb_port_type`) |
| `~0x095000` | Android-style bootimg + a second `eGON` + an `IMAGEWTY` header |
| `0x0A0F5F` | `TOC0.GLH` secure-boot container header |
| **`0x0C7400`** | **board DTB** (the live one — contains `usb_port_type`; see doc 05) |
| `0x0FC000` | `softw411` partition table |

## Secure boot
`TOC0`/`eGON` secure-boot container format is present (normal for Allwinner),
but there is **no AVB `vbmeta`, no `dm-verity`, and no `sha256`/cert structures**,
and the board DTB sits in plain zero padding rather than behind a hash. This
strongly suggests secure-boot verification is **present in format but not
enforced** (RSA keys not burned to eFuse) — i.e. a patched DTB/rootfs boots.

**Now confirmed in practice:** a patched board DTB (the `usb_port_type` device-mode
change) booted the UI normally, and the `rootfs` partition (`0x380000`) sits
**outside** the checksummed TOC1 boot package — the kernel simply mounts it. So a
modified SquashFS root boots and persists with no signature/verity to satisfy. Keep
a verified backup regardless.

## Firmware container vs. raw flash
The vendor's update package (what support / community mirrors distribute) is an
Allwinner **`IMAGEWTY`** container, unpacked with `awutils` / `OpenixCard`. The
dump described here is the **raw deployed flash**, which is more directly useful:
the partitions above can be carved out of it with the scripts in this repo.
