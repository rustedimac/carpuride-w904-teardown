# 19 - Flash map: every byte of the 16 MiB SPI-NOR

This doc extends [03](03-flash-layout.md). Doc 03 lists the six MBR partitions and a rough region map of
`0x0-0x100000`. This one accounts for **every byte range** of the stock dump, says who reads each range at boot,
maps the secrets by location, and gives a per-region bad-write and recovery table.

Source image: the stock full backup of this unit (sha256 prefix `becf28e3`, verified), parsed offline with stdlib
scripts (boot0, TOC1, MBR, env, uImage and JFFS2 parsers plus a fill/entropy classifier of 0x400/0x1000-byte
blocks). No device was touched for the static findings. Kernel evidence is from the live unit's dmesg capture.

Confidence tags: **[static]** read directly from the image, **[inferred]** follows from static evidence but was
not observed, **[needs-runtime]** has to be confirmed on a unit. All offsets are image/flash offsets in hex.

## 1. Full byte-range map **[static]**

"Owner" is the code that reads the range at boot. The flash chip is a **P25Q128HA** (Puya, JEDEC 0x852018): the
kernel prints `m25p80 spi0.0: found p25q128ha` (dmesg lines 158-172 of the live capture). Doc 01 gives only the
manufacturer byte 0x85.

| Range | Size | Contents | Owner at boot | Integrity check |
|---|---|---|---|---|
| 0x000000-0x00C000 | 48 KiB | `eGON.BT0` boot0 (SPL). Header length field 0xC000 | BootROM | sunxi additive checksum, stored 0xED289136, recomputed: matches |
| 0x00C000-0x010000 | 16 KiB | 0xFF padding | - | - |
| 0x010000-0x0E0000 | 0xD0000 | `sunxi-package` TOC1 boot package, `valid_len` 0xD0000 | boot0 | add_sum 0x6C74070F, recomputed: matches |
| . 0x010000-0x010800 | | TOC1 header (64 B), 5 item records (368 B each, each ends in `IIE;`), zero fill | | |
| . 0x010800-0x02ED6C | 0x1E56C | `scp`: AR100/arisc (OpenRISC) firmware, stored as big-endian words | boot0 -> arisc | none of its own |
| . 0x02ED6C-0x02F000 | | zero | | |
| . 0x02F000-0x035190 | 0x6190 | `optee`: OP-TEE OS with an "optee" head, run_addr 0x419E4000 | boot0 | none seen |
| . 0x035190-0x035400 | | zero | | |
| . 0x035400-0x0BD400 | 0x88000 | `u-boot`: U-Boot 2014.07, "uboot" head, run_addr 0x43100000 | boot0 | own head checksum 0xE4F5D25A: matches |
| . 0x0BD400-0x0C7400 | 0xA000 | `soc-cfg`: binary sys_config (script.bin v1.2, 102 sections) | boot0 / u-boot | - |
| . 0x0C7400-0x0DCD2A | 0x1592A | `dtb`: the board/kernel FDT v17. The **only** real DTB in the image (451 nodes) | u-boot -> kernel | - |
| . 0x0DCD2A-0x0E0000 | | zero | | |
| 0x0E0000-0x0FC000 | 112 KiB | 0xFF, unused | - | - |
| 0x0FC000-0x100000 | 16 KiB | sunxi MBR `softw411` v0x200, one copy, 6 partitions. Only the first 0x400 bytes are non-zero | u-boot, kernel `sunxipart` | CRC32 matches (section 3) |
| **0x100000-0x380000** | 2.5 MiB | MBR `boot` (mtdblock1) | u-boot `bootm` | uImage header CRC ok; data CRC ok but skipped (env `verify=N`) |
| . 0x100000-0x35F6C8 | | legacy uImage "ARM OpenWrt Linux-4.9.118" (header + zImage with XZ payload) | | |
| . 0x35F6C8-0x370000 | | tail of the last block, then 0xFF | | |
| . 0x370000-0x380000 | 64 KiB | **stale** first 64 KiB of an older rootfs SquashFS (vendor-permuted, mkfs 2025-06-04) (section 4) | nobody | - |
| **0x380000-0xF30000** | 11.69 MiB | MBR `rootfs` (mtdblock2) | kernel `root=` | none |
| . 0x380000-0xE40B0C | 0xAC0B0C | vendor-permuted XZ SquashFS 4.0, 908 inodes, mkfs 2026-03-19 13:55:45 UTC | | |
| . 0xE40B0C-0xE50000 | | zero padding to a 64 KiB boundary | | |
| . 0xE50000-0xF20000 | 832 KiB | 0xFF, free space for a larger rootfs | | |
| . 0xF20000-0xF30000 | 64 KiB | **stale** JFFS2 fragment, an old overlay snapshot (section 4) | nobody | - |
| **0xF30000-0xFB0000** | 512 KiB | MBR `overlay` (mtdblock3): JFFS2, upperdir/workdir of the root overlayfs (section 5) | `/etc/preinit` | JFFS2 node CRCs |
| **0xFB0000-0xFD0000** | 128 KiB | MBR `bootlogo` (mtdblock4) | u-boot (splash) | none |
| . 0xFB0000-~0xFB8000 | | JPEG splash (SOI at 0xFB0000) | | |
| . ~0xFB8000-0xFC0000 | | zero | | |
| . 0xFC0000-0xFC1000 | | **stale** byte-identical copy of the first 64 KiB of the U-Boot env (section 4) | nobody | its stored CRC does not verify here |
| . 0xFC1000-0xFD0000 | | zero | | |
| **0xFD0000-0xFF0000** | 128 KiB | MBR `env` (mtdblock5): U-Boot environment, 0x20000 bytes, 1242 used | u-boot | CRC32 matches |
| **0xFF0000-0x1000000** | 64 KiB | MBR `UDISK` (length 0 in the MBR; the kernel stretches it to the end of flash as mtdblock6), all 0xFF | nobody | - |

Kernel MTD view (dmesg lines 158-172 of the live capture, "7 sunxipart partitions found"): the `sunxipart` parser
adds `uboot` = 0x000000-0x100000 (mtdblock0, covering boot0 + TOC1 + MBR) in front of the six MBR partitions and
ends UDISK at 0x1000000. **[static]**

Nothing but 0xFF/zero padding sits between the listed ranges. The only data outside a parsed structure is the three
stale remnants (0x370000, 0xF20000, 0xFC0000). **[static]** (w1/0001)

## 2. Corrections to the TOC1 / pre-MBR region (no DTB at 0x88960) **[static]**

Doc 03 lists a DTB at ~0x88960, an Android bootimg plus a second eGON plus an IMAGEWTY header at ~0x95000, and a
`TOC0.GLH` secure-boot header at 0x0A0F5F. None of these is a real structure. (w1/0004)

- **0x88960 is ARM code inside the `u-boot` item** (0x35400-0xBD400). The FDT magic there is a 32-bit constant in
  u-boot's FDT code. The next word, `0000 50e3`, is the instruction `cmp r0,#0`, which a DTB parser reads as
  totalsize 0x50E3.
- `fel/dtb_088960.dtb` is exactly 20707 (0x50E3) bytes and byte-identical to the image at 0x88960. It is a
  mis-carve of code. Do not patch it or reason from it. u-boot uses the TOC1 `dtb` item (it carries the string
  "error:can't find dtb" in its boot-package code).
- The **only** device tree in the image is the TOC1 `dtb` item at 0xC7400 (FDT v17, totalsize 0x1592A).
- The other "headers" are string literals in u-boot's sprite/flasher code. Context bytes:

| Offset | String | Neighbouring text |
|---|---|---|
| 0x9515B | `ANDROID!` | between "dest buffer addr=%lx" and "try to read par..." |
| 0x9A36E | `eGON.BT0` | follows "spinor sprite write fail" |
| 0xA0F5F | `TOC0.GLH` | follows ": boot0 magic is error" |
| 0xA2504 / 0xA2620 | `TOC1_00000000000` / `TOC0_00000000000` | IMAGEWTY item names |
| 0xA347F | `IMAGEWTY` | follows ": read iamge head fail" |

The flash holds no TOC0 container, no Android boot image and no IMAGEWTY container. The `softw411` string at 0x92E6B
(doc 03's "stray" one) is likewise a u-boot string literal, between the MBR messages at 0x92E51 / 0x92E74 /
0x92E8F. (w1/0018)

## 3. The sunxi MBR at 0xFC000 **[static]**

Evidence: image 0xFC000-0x100000, `sunxi_mbr_t`; u-boot messages "read mbr copy[%d] failed" (0x92E51), "used mbr
[%d], count = %d" (0x92E74), "crc mbr copy[%d] failed" (0x92E8F); soc-cfg `[partitions/*]`; dmesg "7 sunxipart
partitions found". (w1/0018)

- Header: crc32 0xBBE4E8C1 (verified over bytes 4..0x4000), version 0x200, magic `softw411`, copy=1, PartCount=6,
  512-byte sectors counted from 0xFC000.
- `boot` 0x100000-0x380000 (sig_verify=0x8000), `rootfs` 0x380000-0xF30000, `overlay` 0xF30000-0xFB0000, `bootlogo`
  0xFB0000-0xFD0000, `env` 0xFD0000-0xFF0000, `UDISK` 0xFF0000 (length 0, sig_erase=0x8000). user_type=0x8000 on all
  but UDISK.
- **Single copy**, CRC-checked by u-boot. The kernel `sunxipart` parser builds the MTD table from it. A bad MBR
  therefore breaks both u-boot (cannot find `boot`) and the kernel (cannot find `rootfs`).
- `sig_verify=0x8000` on `boot` is the packer's `verify` flag, used by the sprite flasher's download verification,
  not a boot-time signature. **[inferred]**

## 4. Three stale remnants from an earlier layout **[inferred]**

Three blocks belong to no current partition. Each sits exactly 0x10000 below where the same kind of data starts
now. (w1/0003)

| Remnant | Now inside | What it is | Matching current item |
|---|---|---|---|
| 0x370000-0x380000 | tail of `boot` | first 64 KiB of a vendor-permuted SquashFS; 65510 of 65536 bytes equal the live rootfs head (26 differ, mainly the superblock: inode count, bytes_used 0xA7C9E8 vs 0xAC0B0C, mkfs time **2025-06-04 06:27:19**) | rootfs at 0x380000 |
| 0xF20000-0xF30000 | tail of `rootfs`, beyond the SquashFS end 0xE40B0C | JFFS2 fragment: `.firstboot`, `/upperdir/data/{autostart, bluetooth_*_device_list.lua, build_info.lua, cast_config.lua, cit_view.lua, dataflow_config.lua}`, `/workdir`. Timestamps 2019-11 to 2025-06-04 06:27:19 (nodes seen at 0xF20000-0xF21100). No credential files | overlay at 0xF30000 |
| 0xFC0000-0xFD0000 | second half of `bootlogo` | the first 64 KiB of the U-Boot env, byte-identical to 0xFD0000. Its stored CRC does not verify because the 0x20000-byte CRC span runs into the live env | env at 0xFD0000 |

The SquashFS head and the JFFS2 fragment carry the same timestamp. The simplest explanation is an earlier (about
June 2025) firmware with boot 0x100000-0x370000, rootfs 0x370000-0xF20000, overlay 0xF20000-0xFA0000, bootlogo
0xFA0000-0xFC0000 and env 0xFC0000-0xFE0000. The 20260319 update grew `boot` by 64 KiB and shifted every later
partition up 64 KiB, but rewrote only the bytes it needed. **[inferred]** The flash history itself cannot be
observed.

Why it matters:
- None of these is read at boot. U-Boot reads env only at 0xFD0000, the kernel SquashFS stops at `bytes_used`, and
  preinit mounts only `/dev/by-name/overlay`. Overwriting them (a full 128 KiB bootlogo write, a larger rootfs)
  should be harmless. **[inferred]**
- They explain the "decoy hsqs at 0x370000" in [04](04-squashfs-unpack.md) and the "stray env". Use the MBR
  offsets, never a magic scan.
- A byte-exact restore of the full 16 MiB backup puts them back as they were, which is harmless.

## 5. What the stock overlay really holds **[static]**

JFFS2 walk of 0xF30000-0xFB0000 using the latest-version dirents: 23 live dirents, 30 inodes, 58 obsolete dirent
nodes, 305 obsolete inode nodes, 98 cleanmarkers. File contents were deliberately not decoded. (w1/0014)

| Path (upperdir/...) | Size (B) | dirent @ | Sensitivity |
|---|---|---|---|
| /data/autostart | 1 | 0xF38F88 | - |
| /data/bluetooth_sink_device_list.lua | 330 | 0xF95BAC | phone names and addresses (personal) |
| /data/bluetooth_source_device_list.lua | 55 | 0xF49B8C | - |
| /data/build_info.lua | 262 | 0xF7FEC0 | - |
| /data/cast_config.lua | 1592 | 0xFA9D80 | - |
| /data/cit_view.lua | 2067 | 0xF5C7C0 | factory CIT test UI |
| /data/dataflow_config.lua | 12072 | 0xF91440 | - |
| /data/img_config.cfg | 220 | 0xF32950 | - |
| /data/launcher_view.lua | 1234 | 0xF31938 | - |
| /data/net_config.lua | 478 | 0xF30D94 | possibly network settings, check before sharing |
| /data/setting.lua | 4459 | 0xF4E748 | settings, including the BT sink address |
| /data/setting_view.lua | 9877 | 0xF7FE88 | - |
| /data/storage_config.lua | 249 | 0xF7C8A0 | - |
| /data/voice3a_config.lua | 985 | 0xF318FC | - |
| **/etc/bts_sink.tlv** | 176 | 0xF95B78 | **Bluetooth link keys (credential)** |
| **/etc/tclink/carplay.keychain** | 1033 | 0xF3E224 | **CarPlay pairing keychain (credential)** |
| /etc/tclink/carplay.address | 4 | 0xF9F874 | CarPlay pairing state |
| /upperdir, /workdir/work | dirs | | overlayfs bookkeeping |

- Doc 03 says the overlay holds "only UI settings" and no `/etc` files. In this dump it also holds the phones' BT
  link keys and the CarPlay pairing keychain. Doc 14 already corrects doc 03 from a live unit; this adds the flash
  offsets. Erasing or replacing the overlay (factory reset, or a full image with another overlay) drops all phone
  pairings. Restoring the stock full image brings back the March-2026 pairings.
- `/data` lives in the overlay. S12app copies defaults there when `/data` is empty, so an erased overlay comes back
  as factory defaults (language picker). **[inferred]**
- Overlay files **shadow** rootfs files of the same path, which matches doc 16 and doc 14.
- 512 KiB of JFFS2 with many obsolete nodes leaves little headroom. Doc 18 saw overflow at 99%.
- The stale JFFS2 fragment at 0xF20000 is a separate, older snapshot and holds none of the credential files.

## 6. Where per-unit secrets live (locations only) **[static]**

No values were read out for this doc. (w1/0015)

| Secret | Flash region | Path / offset | Notes |
|---|---|---|---|
| Wi-Fi AP passphrase | `rootfs` 0x380000-0xF30000 (compressed SquashFS) | `/etc/hostapd.conf` (and `/etc/udhcpd.conf` for DHCP) | A rootfs built from a different tree changes it. An overlay copy would shadow it (none in the stock overlay). |
| CarPlay pairing keychain | `overlay` | `/etc/tclink/carplay.keychain` (dirent 0xF3E224), `carplay.address` (0xF9F874) | Lost on any overlay erase |
| BT link keys | `overlay` | `/etc/bts_sink.tlv` (dirent 0xF95B78) | Present in the stock dump |
| Paired-phone names / addresses | `overlay` | `/data/bluetooth_sink_device_list.lua`, `/data/setting.lua` | personal data |
| CarPlay / lylink licence | rootfs `/etc/lylink/` | In this extraction only `etc/lylink/tc.txt` (0 bytes) exists. S12app moves `/lylink.lic` to `/etc/lylink/` on first boot if present. No `lylink.lic` was found in the extracted rootfs or the stock overlay | See "Open discrepancy" below |
| Wi-Fi MACs | **not in flash**, raw or text form (whole 16 MiB searched; compressed JFFS2 nodes excluded) | - | Probably Wi-Fi module eFuse/OTP or derived at runtime |
| Chip ID / SID | **not in flash**: SoC eFuse (`sunxi-sid@03006000`, `sunxi-chipid@03006200` DT nodes) | - | boot0 prints "the chip id is 0x%x" at runtime only |
| USB serial | DTB 0xD16C8 / soc-cfg `usb_serial_number` is the BSP default string, **not per-unit**. `usb_serial_unique=1`, so the kernel derives the real serial from the SID at runtime | DTB 0xD16C8, `usb_serial_unique` at 0xD16B8 | **[inferred]** for the runtime derivation |
| U-Boot env | no serial, MAC or ethaddr variables | 0xFD0000 | - |
| boot0 / TOC1 | only build commit hashes, no unit identifiers. boot0 carries trained DRAM values (calibration, not a secret) | boot0 0x2F8 (commit), u-boot item +0x600 (hash string) | - |

Rule of thumb: the 1 MiB `uboot` MTD (0x0-0x100000), `boot`, `env` and `bootlogo` hold no per-unit secrets.
`rootfs` holds the AP passphrase. `overlay` holds the pairings. Keep `overlay` out of any shared image and leave it
alone when reflashing other regions.

**Open discrepancy (static, not runtime).** The licence identity that doc 09 says `S12app` relocates into
`/etc/lylink/` is not visible in the extracted rootfs. The raw `rootfs.squashfs` directory listing should be
checked to see whether the extraction dropped it.

## 7. Bad-write risk and recovery, per region **[inferred]**

All recovery goes through FEL: the BootROM is mask ROM and checks the SD card before SPI, so FEL stays reachable
whatever is in SPI-NOR (doc 02). Recovery source is this unit's own verified full backup. Write only the affected
region and read it back before and after (doc 08 tip). Outcomes below are derived from the static parse and from
doc 08's run log (a rewritten TOC1 dtb booted); only that last case was observed. (w1/0016)

| Region (write unit) | Bad write -> expected result | Severity | Notes |
|---|---|---|---|
| boot0 0x0-0xC000 | BootROM rejects it (checksum) or it hangs, so no boot; falls to FEL/other media (see conflict 3) | brick until FEL | Restore **this unit's own** boot0: it holds trained DRAM values. Never write a boot0 from another board or a sun8iw19 BSP. |
| TOC1 0x10000-0xE0000 | wrong magic means no u-boot. A bad add_sum alone is maybe tolerated by boot0, but do not rely on it. A broken u-boot or DTB means no boot | brick until FEL | Keep add_sum and the u-boot head checksum correct. Doc 08's dtb rewrite proved the path. |
| MBR 0xFC000 (16 KiB) | CRC fail: u-boot cannot find `boot`, kernel cannot find `rootfs` | brick until FEL | single copy |
| `boot` 0x100000-0x380000 | bad uImage header: bootm fails. A bad payload is **not** caught (data CRC skipped), so the kernel crashes | brick until FEL | Header must be valid. Payload <= 0x27FFC0 bytes. |
| `rootfs` 0x380000-0xF30000 | kernel panic (cannot mount root) or broken userspace. SquashFS must use the vendor-permuted superblock | brick until FEL | Keep `bytes_used` within 0xBB0000. Space above the SquashFS is free. |
| `overlay` 0xF30000-0xFB0000 | a mount failure gives a tmpfs fallback (boots, nothing persists). A blank (0xFF) partition mounts as empty JFFS2, i.e. a factory reset | **boots** | loses pairings and settings |
| `bootlogo` 0xFB0000-0xFD0000 | splash missing or garbled | **boots** | tested in doc 09 |
| `env` 0xFD0000-0xFF0000 | CRC fail: built-in default env (`boota`, `init=/init`), so no Linux boot | brick until FEL | Easy to forget: "it is just env" |
| `UDISK` 0xFF0000-0x1000000 | unused | none | - |
| stale blocks 0x370000, 0xF20000, 0xFC0000 | never read | none | section 4 |

Absolute no-go: anything that burns eFuses (secure bit, rotpk, keys). boot0 and u-boot strings show such code
paths exist. It is irreversible and FEL cannot undo it. Use only raw `spiflash-write` of known regions, and do not
run vendor PhoenixSuit/LiveSuit/card-product images whose config is unknown.

## 8. Corrections to docs 01-18

| Doc | What it says | What the findings say |
|---|---|---|
| 01 | Flash JEDEC "manufacturer 0x85, type 0x20, capacity 0x18" only | The chip is a Puya **P25Q128HA** (JEDEC 0x852018, from dmesg) |
| 03 | SPL device tree at ~0x88960 | Not a DTB: ARM code in u-boot. Only DTB is the TOC1 item at 0xC7400 (section 2) |
| 03 | Android bootimg, second eGON, IMAGEWTY header at ~0x95000; `TOC0.GLH` at 0x0A0F5F | u-boot string literals, not containers (section 2) |
| 03 | Secure boot "TOC0/eGON container format is present" | There is no TOC0 container in flash. The TOC1 package is unencrypted and unsigned. eGON is boot0's own header. |
| 03 | `boot` contains "an embedded SquashFS" | The SquashFS head at 0x370000 is a stale 64 KiB remnant of an older rootfs, not part of the kernel image (section 4) |
| 03 | Overlay holds "only UI settings", no `/etc` files | It also holds BT link keys and the CarPlay keychain (section 5). Doc 14 already corrects this on a live unit. |
| 04 | A "decoy" SquashFS near 0x370000 with garbage table pointers | It is a 64 KiB truncated copy of an older rootfs head, so its table pointers point past the data (section 4). The conclusion (use the MBR) stands. |
| 08 | "~0x88960 is U-Boot's own control DTB" | There is no such DTB (section 2) |
| 18 | "SPI-NAND, 7 MTD partitions" | The device is SPI-**NOR** (m25p80, P25Q128HA; doc 01 says 16 MiB SPI-NOR). The seven-partition count is right. |

## 9. Conflicts for review

No two findings in this area contradict each other. 0018 replaces 0002 (same content, corrected u-boot string
offsets), so 0002 is dropped. Items the reviewer may want to weigh:

- Doc 04's description of the 0x370000 SquashFS as a decoy with garbage table pointers versus w1/0003, which says
  it is the genuine first 64 KiB of an older rootfs. Both can be true if the pointers are garbage because the data
  is truncated. Kept side by side, not resolved.
- Docs 09 and 16 say `S12app` relocates `/lylink.lic` into `/etc/lylink/`; w1/0015 finds no licence in the
  extraction (section 6). Not resolved.

- Whether a bad boot0 reaches FEL on its own: w1/0016 says the BootROM "falls to FEL/other media". w1/0008 and doc
  02 say FEL is offered when the SD stub is inserted, and w1/0017 treats SD-free FEL as unproven. Recovery in this doc
  assumes the SD stub. Not resolved.

Related chain detail for the boot0 and env rows of section 7 is in doc 20 sections 3 and 5 (w1/0006, 0009).

## Needs-runtime checklist

- [ ] Confirm on a unit that a blank (0xFF) `overlay` mounts as empty JFFS2 and S12app repopulates `/data` with
  factory defaults (sections 5 and 7).
- [ ] Confirm the overlay mount-failure path falls back to tmpfs and still boots (section 7).
- [ ] Confirm that a corrupt `env` falls back to the default env and fails to boot Linux (section 7).
- [ ] Confirm that a bad MBR CRC leaves the unit unbootable but recoverable by FEL (section 7).
- [ ] Confirm that a corrupted `boot` payload is not caught by u-boot (data CRC skipped, `verify=N`) (section 7).
- [ ] Confirm that overwriting the stale blocks (0x370000, 0xF20000, 0xFC0000) has no effect on boot (section 4).
- [ ] Confirm the real USB serial is derived from the SID at runtime (`usb_serial_unique=1`) (section 6).
- [ ] Compare the raw `rootfs.squashfs` listing of `/etc/lylink/` with the live unit's `/etc/lylink/` to resolve the
  missing licence (section 6).
- [ ] Locate the runtime source of the Wi-Fi MACs (module eFuse/OTP or derived), since they are not in flash
  (section 6).
- [ ] Confirm `sig_verify=0x8000` on `boot` has no boot-time signature effect (section 3).
- [ ] Confirm whether a unit with a corrupted boot0 reaches FEL without the SD stub (section 7, conflict 3).
