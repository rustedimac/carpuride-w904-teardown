# 20 — Boot chain: boot0, TOC1, U-Boot, kernel, init

Source: static analysis of the stock 16 MiB SPI-NOR backup (image sha256 prefix `becf28e3`). No device was touched.
This doc extends 02, 03, 05, 08 and 09 and corrects a few statements in them (see "Corrections to docs 01-18").
Confidence tags: **[static]** read directly from the image, **[inferred]** follows from static evidence but is not
shown by code, **[needs-runtime]** cannot be settled without a live unit (UART log is the cheapest source). Offsets
are flash/image offsets unless noted.

## 1. Chain at a glance

| Stage | Where | What runs it | Notes |
|---|---|---|---|
| BootROM | mask ROM | SoC reset | offers FEL when the SD stub is present (doc 02) |
| boot0 (`eGON.BT0`) | 0x0-0xC000, loads at 0x20000 (SRAM A1) | BootROM | DRAM init, SPI-NOR init, reads TOC1 |
| TOC1 `sunxi-package` | 0x10000-0xE0000 | boot0 | scp, optee, u-boot, soc-cfg, dtb |
| U-Boot 2014.07 | item at 0x35400, runs at 0x43100000 | boot0 | reads MBR/env/bootlogo, loads kernel |
| Kernel uImage | `boot` at 0x100000, entry 0x40008000 | U-Boot `bootm` | Linux 4.9.118 |
| Init | rootfs (SquashFS) + JFFS2 overlay | kernel | `/pseudo_init` -> busybox init -> preinit -> rcS -> S12app -> `sdvcam` |

## 2. Platform name: sun8iw16p1 (V536) [static]

- DTB `compatible` is `allwinner,sun8iw16p1` (@0xC7494); pinctrl `sun8iw16p1-pinctrl`, nand `sun8iw16-nand`.
  dmesg prints "OF: fdt:Machine model: sun8iw16" and "sun8iw16p1-pinctrl pio". The FEL SoC ID 0x1816 is V536.
- The only `sun8iw19` string in the image is inside the OP-TEE item, at 0x345E6 (build tag, 2022-09-06). The vendor
  reused an OP-TEE built for sun8iw19 (V831/V833) on this SoC.
- Docs 01, 12, 16 and 18 give the family as `sun8iw19p1`. It should be `sun8iw16p1`. This matters when matching BSP
  sources, kernels or boot0 builds.

## 3. boot0 at 0x0 [static unless tagged]

| Field | Value |
|---|---|
| jump / magic | 0xEA0000CC / `eGON.BT0` |
| check_sum | 0xED289136, recomputed over 0xC000 bytes with the stamp: matches |
| length / pub_head_size | 0xC000 / 0x30 |
| ret_addr = run_addr | 0x00020000, boot_cpu 0, version tag "4.0", driver string "V0.41" |
| layout | header 0x00-0x30, private head 0x30-0x200, build commit string @0x2F8 (a build ID, not a unit ID), strings 0x60F4-0x6D65 |

- The private head holds DRAM parameters, UART0 = PH7/PH8 (matches the pads in doc 01) and the SPI-NOR GPIO list.
- **The DRAM block in boot0 differs from the soc-cfg `[dram_para]` template.** clk 0x390 (912 MHz) and type DDR3
  match. para1 is 0x30EA vs 0x30FA, para2 0x01000001 vs 0 (top half 0x100 = 256 MiB), mr0 0x1F14 vs 0x840, and tpr0-2
  and tpr13 (0x08006843 vs 0x08000840) differ. Detected and trained DRAM values were written back into boot0 after
  packing and the checksum recomputed. **[inferred]** (usual Allwinner write-back). Consequence: restore boot0 from
  this unit's own backup, not from a vendor image or another unit.
- From strings (no disassembler was available): PMU probe (AXP2101 / AXP809), DRAM init, "chip id check OK" (a
  SoC-variant check), SPI-NOR init ("Quad Mode Enable OK"), TOC1 read ("toc1 magic error", "The size of toc is %x"),
  item walk (u-boot / optee / soc-cfg), arisc release, "Jump to secend Boot".
- **FEL paths built into boot0:** "detected user input 2" (a `2` on the debug UART at power-on, standard Allwinner),
  "eraly jump fel" (software reboot-to-FEL flag, normally an RTC general-purpose register), "carshdump mode , jump
  fel", plus power-key paths ("detected power key unit"). None needs the SD stub. **[needs-runtime]** on this unit.
- **Secure-bit burn code exists** ("ready to burn secure bit"). Once the eFuse secure bit is burnt, the BootROM
  accepts only signed TOC0 images, irreversibly. The condition under which this code runs is **not established**
  (decompiler needed). soc-cfg `[target]` has no `burn_secure_mode` key. Treat any vendor image or tool that mentions
  secure mode, TOC0 or `burn_secure_mode` as dangerous.

Further boot0 strings (w1/0006, image 0x60F4-0x6D65, all **[static]**): "ic cant match axp" (PMU probe failure),
"Please assign a legal ID number!" (follows "the chip id is 0x%x"), "Succeed in reading toc file head.", "Entry_name = %s"
(item walk), "set arisc reset to de-assert state", "you can loosen the key to update now" (key-driven update path).
The TOC1 magic 0x89119800 literal sits at boot0+0x550C.

### Does boot0 check the TOC1 add_sum? Not shown [inferred]
boot0 contains the TOC1 magic 0x89119800 (literal at boot0+0x550C) but **no 0x5F0A6C39 stamp** (no literal and no
ARM/Thumb-2 movw/movt pair) and no checksum error string. U-Boot does contain the stamp (literal at 0x3D304) and the
sprite strings "toc1 checksum is error flash_sum=0x%x". So the add_sum check proven in code belongs to the flasher
(sprite) path. Practical advice is unchanged: keep recomputing add_sum on any TOC1 edit (`patch_usb_mode.py` does).

## 4. TOC1 package at 0x10000 [static]

Header: name `sunxi-package`, magic 0x89119800, add_sum 0x6C74070F (recomputed: matches), 5 items, valid_len 0xD0000,
end marker `MIE;`. Item records at 0x10040 + k*368, each with encrypt=0, type=3, ending `IIE;`. The sha256 of the
0xD0000 region starts `f164ab7d` (the rollback hash in doc 08).

| Item | Flash | Length | Run addr | Notes |
|---|---|---|---|---|
| scp | 0x10800 | 0x1E56C | 0 | AR100/arisc CPUS firmware; strings byte-swapped per 32-bit word (stored big-endian) |
| optee | 0x2F000 | 0x6190 | 0x419E4000 | head version "2.5"; tag sun8iw19p1_v0.6.0-33-g3fd8db4e. DTB reserves 0x419E4000+0x13000, 0x419F7000+0x4000, 0x419FB000+0x5000. Kernel sees PSCI v1.0 over SMC, so a secure monitor is resident |
| u-boot | 0x35400 | 0x88000 | 0x43100000 | own sunxi head checksum 0xE4F5D25A matches over 0x88000; banner `U-Boot 2014.07 (Jul 01 2024 - 20:43:34) Allwinner Technology` (@0xA451E) |
| soc-cfg | 0xBD400 | 0xA000 | 0 | binary sys_config (script.bin v1.2, 102 sections): `[target]` storage_type=3 (SPI-NOR), `[uart_para]` PH7/PH8, `[jtag_para]` jtag_enable=0, `[usbc0]` usb_port_type=1 |
| dtb | 0xC7400 | 0x1592A | 0 | kernel FDT; `/chosen/bootargs` is a placeholder that U-Boot replaces |

- No item is encrypted or signed; there are no `*-cert` or rotpk items (a secure TOC1 would have them).
- The u-boot item checksum is independent of add_sum, so editing only the dtb item leaves it valid.
- Header fields beyond the table: serial 0, status 0, version 0.0 (w1/0007). The `uboot` head carries versions
  "3.0.0" / "1.0.0"; the `optee` head sits at 0x2F000 and the scp item at 0x10800. The DTB's memreserve map holds the
  three OP-TEE reservations listed above. **[static]**
- **soc-cfg and dtb both carry `usbc0`.** `patch_usb_mode.py` patches only the dtb. The kernel reads the FDT, and
  U-Boot 2014 fixes up only selected nodes (dram, display, mmc), so the dtb copy should win. **[inferred]** See
  section 9 for a simpler explanation of the doc 08 failure.

## 5. U-Boot environment (0xFD0000) [static]

CRC32 valid (0x305576DF over 0xFD0004-0xFF0000), 23 variables, 1242 B, **no per-unit values** (no serial, MAC or
ethaddr). Key variables: `bootdelay=0`, `bootcmd=run setargs_nand boot_normal`,
`boot_normal=sunxi_flash read 45000000 boot;bootm 45000000`, `setargs_nand/mmc/nor`, `nor_root=/dev/mtdblock2`,
`init=/pseudo_init`, `loglevel=1`, `console=ttyS0,115200`, `cma=20M`, `ion_carveout_list=140M@256M`,
**`verify=N`**, `fastboot_key_value_min/max=0x2/0x8`, `recovery_key_value_min/max=0x10/0x13`.

Runtime rewrites by U-Boot (strings at 0x93B4E "base bootcmd=%s", 0x93B78 "bootcmd set setargs_mmc", 0x93B91
"setargs_nor", 0x9469D " disp_reserve=%s"; confirmed by the live cmdline):
- storage_type=3 (NOR) makes U-Boot pick `setargs_nor`, giving `root=/dev/mtdblock2` although the stored bootcmd
  names `setargs_nand`.
- `partitions=` is generated from the MBR (`boot@mtdblock1:...:UDISK@mtdblock6`). `disp_reserve=262144,0x42020000`
  is appended so the kernel keeps the splash framebuffer.
- `verify=N` makes `bootm` skip the uImage data CRC (string "verify" @0x947C2).

Remaining stored variables (w1/0009, image 0xFD0000): `boot_recovery=sunxi_flash read 45000000 recovery;boota 45000000
recovery`, `boot_fastboot=fastboot`, `nand_root=/dev/nandd`, `mmc_root=/dev/mmcblk0p2`, `earlyprintk=sunxi-uart,0x05000000`,
`initcall_debug=0`. `setargs_nand/mmc/nor` each assemble earlyprintk, initcall_debug, console, loglevel, root, init,
partitions, cma and ion_carveout_list. The `disp_reserve` append is visible in dmesg as `fb_deferred_bootlogo_work`.
**[static]**

Unused: `boot_recovery` and `boot_fastboot` refer to a `recovery` partition and fastboot path that do not exist in
the MBR. The key thresholds are LRADC values U-Boot compares at boot ("recovery key high %d, low %d"). Whether any
LRADC key is wired is **[needs-runtime]**.

**A corrupt env is not safe.** On CRC failure U-Boot uses its built-in default env (two copies at 0x8F73B and
0x91C1C; message "Using default environment" @0x9746A): `boot_normal=sunxi_flash read 4007f800 boot;boota 4007f800`,
`init=/init`, `loglevel=8`, no `setargs_nor`. `boota` expects an Android `ANDROID!` image, `boot` holds a legacy
uImage, and `/init` does not exist (rootfs has `/pseudo_init`). So an env erase should leave the unit unable to boot
Linux until the env is rewritten over FEL. **[inferred]** from strings, not run. Any tool writing the env must keep the
0x20000-byte CRC layout; `fw_setenv` exists in userspace. The byte-identical stale env copy at 0xFC0000 is never read.

## 6. U-Boot boot flow [static; order inferred]

String offsets: "fel key detected" 0x93078, "find efex cmd" 0x93A0E, "Recovery detected, will boot recovery" 0x93A1D,
"sysrecovery detected" 0x93B10, "Hit any key to stop autoboot" 0x94452, "## Booting kernel from Legacy Image" 0x947C9,
"secure enable bit: %d" 0x9214F, "bootlogo.jpg" 0x92EC8, "toc1 magic error" / "error:can't find dtb" 0xA09F3 / 0xA0AFB,
"update_fdt_dram_para" 0x91A96.

1. Starts at 0x43100000, prints the secure state ("secure enable bit: %d", then "secure mode: with secureos" /
   "no secureos" / "normal mode: with secure monitor"). Which one prints is **[needs-runtime]**. Arisc/SCP starts.
2. Finds the DTB inside the TOC1 package already in DRAM and uses it as its own control FDT. There is no separate
   U-Boot DTB (see the doc 03 correction in section 11).
3. PMU/charger checks, then mode selection: `fel_key` ADC range ("fel key detected"; `[fel_key]` is absent from
   soc-cfg, so probably inactive **[inferred]**), recovery/fastboot key ranges, misc-partition commands ("find efex
   cmd", "sysrecovery"; no `misc` partition exists, so inactive **[inferred]**).
4. Reads the MBR (CRC), sets `partitions=`, rewrites bootcmd for NOR, reads `bootlogo` and shows the JPEG, adds
   `disp_reserve`.
   Further strings (w1/0010, **[static]**): "boot package size: 0x%x", "[ARISC] :arisc initialize", "pre charge mode",
   "PowerBus = %d", "power trigger", "[boot efex] set misc", "ir-efex", "board_display_update_para_for_kernel".
5. Autoboot at `bootdelay=0`. Whether a UART key can still interrupt depends on CONFIG_ZERO_BOOTDELAY_CHECK.
   **[needs-runtime]**
6. `sunxi_flash read 45000000 boot` (whole 2.5 MiB partition) then `bootm 45000000`: legacy uImage, header CRC
   checked, data CRC skipped. FDT fix-ups (dram, display, mmc, `/chosen/bootargs`), "Starting kernel ...".

Flasher (sprite) code is linked in ("card_verify_boot0", "toc0/toc1 checksum is error", "download part[%d] verify");
it runs only in sprite/efex mode. An eFuse/key-burn path exists ("try to burn key", "burn_secure_mode",
"rotpk_status"), reached through sprite/efex flows with a secure image. **[inferred]** Never feed this unit a vendor
image whose config enables secure mode.

## 7. Kernel image in `boot` (0x100000) [static]

- Legacy uImage: magic 0x27051956, name `ARM OpenWrt Linux-4.9.118`, os=Linux, arch=ARM, type=kernel, **comp=none**
  (payload is a self-decompressing zImage, magic 0x016F2818), load = entry = 0x40008000, size 0x25F688, header CRC
  0xF3E7FC38, data CRC 0x25B00141 (both recompute correctly).
- The compressed kernel is an XZ stream at uImage data +0x26C0 (image 0x102700); the XZ magic at +0x25E3 is a false
  hit inside the decompressor. It decompresses to 0x4C2008 bytes with banner `Linux version 4.9.118 ... (gcc 6.4.1
  OpenWrt/Linaro 6.4-2017.11) #1 SMP PREEMPT Mon Mar 16 17:35:49 CST 2026`, identical to the running unit's dmesg.
  So the flash kernel is the running kernel.
- Oddity: the uImage header time (2026-03-13 12:18:37 UTC) is three days before the kernel build stamp (fixed mkimage
  time or re-wrap). No functional effect.
- No CONFIG_IKCONFIG, no initramfs, no device-mapper/verity/IMA/LSM strings, no module signing. `root=/dev/mtdblock2`
  is mounted directly, read-only, without rootwait; `init=/pseudo_init` comes from the env.
- Space: the kernel ends at 0x35F6C8; about 0x10000 of slack before the stale block at 0x370000, 0x20938 to the end
  of `boot`.
- The kernel mounts the vendor-permuted SquashFS superblock (doc 04), so its squashfs driver must be vendor-modified.
  **[inferred]** (driver not disassembled; dmesg "VFS: Mounted root (squashfs filesystem) readonly on device 31:2",
  and permuted rebuilds booted in docs 11/16).

## 8. Verification matrix: who checks what [static unless tagged]

| Step | Checker -> object | Check | Crypto | Evidence |
|---|---|---|---|---|
| 1 | BootROM -> boot0 | eGON magic + additive checksum (0xED289136) | no | plain `eGON.BT0` would be refused in secure mode, so the eFuse secure bit is **not burnt** [inferred, strong] |
| 2 | boot0 -> TOC1 | magic 0x89119800 and length; add_sum **not shown** | no | no 0x5F0A6C39 stamp in boot0 |
| 2b | boot0 -> items | none seen | no | u-boot head checksum valid but no boot0 check shown |
| 3 | U-Boot -> MBR (0xFC000) | CRC32, one copy | no | "crc mbr copy[%d] failed" |
| 3b | U-Boot -> env (0xFD0000) | CRC32 over 0x20000-4 | no | "*** Warning - bad CRC, using default environment"; default is not bootable (section 5) |
| 3c | U-Boot -> DTB | none, used as-is and fixed up | no | - |
| 4 | U-Boot -> uImage | header CRC only; data CRC skipped (`verify=N`) | no | both stock CRCs valid anyway |
| 4b | U-Boot -> bootlogo | JPEG decode only | no | bad splash does not stop boot (doc 09) |
| 5 | kernel -> rootfs (mtdblock2) | none (no verity/dm/IMA/initramfs); permuted superblock only obscures | no | dmesg mount line |
| 5b | kernel -> modules | none; all 12 `.ko` in /lib/modules/4.9.118 unsigned, no X.509 strings | no | only the generic `module.sig_enforce` name |
| 6 | preinit -> overlay JFFS2 | per-node JFFS2 CRCs; on mount failure falls back to tmpfs overlay (no format) | no | /etc/preinit |
| 7 | rcS -> scripts, `sdvcam` | none (`S00tca` runs a licence check, areas 4/10) | - | /etc/init.d/rcS, rc.final |
| - | OP-TEE | resident (PSCI over SMC); not part of normal-world verification | - | which U-Boot secure string prints is [needs-runtime] |

**Safety fact.** No step has enforced cryptographic verification; every check is a recomputable checksum or CRC and
some are not enforced. Modified images boot, but nothing stops a bad write bricking the unit (truncated kernel, broken
MBR, corrupt env or boot0 makes it unbootable rather than being rejected). Recovery is FEL via the SD stub (doc 02);
the BootROM is mask ROM so FEL survives any SPI-NOR content. **[inferred]** (boot order SD before SPI is standard
sunxi behaviour, not shown in this image.) The per-region bad-write outcome table is in doc 19 section 7 (w1/0016);
never burn eFuses.

## 9. Init chain [static unless tagged]

Files: `/pseudo_init`, `/rdinit` (link), `/etc/inittab`, `/etc/preinit`, `/etc/init.d/{rcS,rc.preboot,rc.modules,
rc.final,S000udev,M50udev,S00mpp,S00part,S00tca,S11dev,S12app,rcK}` in the extracted rootfs; live state from the
diag `mount.txt`, `cmdline.txt` and dmesg.

1. **Kernel** mounts mtdblock2 read-only as `/`, runs `init=/pseudo_init` (`/rdinit` unused, no initramfs).
2. **`/pseudo_init`** (Tina generic): mounts proc, tmpfs /tmp, sysfs, devtmpfs, pstore; creates `/dev/by-name/*` from
   `partitions=`. `mount_sec_storage/usr/app` are no-ops. `MOUNT_ETC=0` and `MOUNT_OVERLAY=0`, so its generic overlay
   logic is dead. Then `exec /sbin/init` (busybox).
3. **inittab**: `::sysinit:/etc/preinit`, mount proc and /run, remount / rw, `mount -a` (fstab: devpts only),
   hostname, `::sysinit:/etc/init.d/rcS boot`; getty on ttyS0 (respawn); shutdown via rcK (stops S12app first, then the
   `S??` scripts in reverse, then swapoff and umount).
4. **`/etc/preinit`** builds the real overlay: bind `/` to `/squashfs`, `mount -t jffs2 /dev/by-name/overlay
   /overlay`, overlayfs (lower `/squashfs`, upper `/overlay/upperdir`, work `/overlay/workdir`, cleared first) on
   /mnt, pivot_root, re-exec `/sbin/init`. The second pass does nothing. If the JFFS2 mount fails it prints "Can't do
   normal switch, and do ramfs switch" and uses a tmpfs upper layer (boots, nothing persists, never formats). The live
   mount table matches.
5. **`rcS boot`**: `rc.preboot` (echo only), hostname TinaLinux, `lo` up, mdev as hotplug plus `mdev -s`, `rc.modules`
   (no-op), `load_script.conf` (absent), then **rc.final**, which exports
   `LD_LIBRARY_PATH=/usr/lib/eyesee-mpp`, `ulimit -c unlimited`, and runs `/etc/init.d/S??*` in glob order:

| Script | Does |
|---|---|
| `S000udev` | `M50udev start &` (udevd, trigger, settle 30 s, background) |
| `S00mpp` | insmod snd-aloop, videobuf2-*, vin_io, gc4653_mipi or gc2083_mipi, tp9950, vin_v4l2, ltr303als, da380 |
| `S00part` | `/dev/mtd_name/*` links (background) |
| `S00tca` | `/usr/bin/tca -k 1000 -j 1001` licence check, foreground (areas 4/10) |
| `S11dev` | devpts/shm |
| `S12app` | see below |

   `S12app`: creates /tmp/event/, sets vm tunables, FB_SYNC=1, tslib env; first run copies default
   `/usr/share/minigui/res/data` to `/data`, and moves `/ts_calibrate.lua`, `/lylink.lic` (to `/etc/lylink/`) and
   `/shutdown_logo.jpg` if present; mbus QoS and `sunxi_dump` writes; `rm /overlay/.firstboot`; `tc_daemon &`.
   **If `/etc/tc_hook` exists: watchdog off and `source /etc/tc_hook` (stock sdvcam skipped).** Else with
   `/etc/flag_system_log`: crond + logcat + watchdog off + `logwrapper sdvcam`. Else (stock): watchdog off only if
   `/etc/flag_watchdog`, then `/usr/bin/sdvcam &`. Afterwards `hwclock -s`, and the year is forced to 2026-01-01 if
   earlier. Any `S??*` file added through the overlay (e.g. `S98usbadb`, doc 16) runs after S12app.
6. **Watchdog**: `sunxi-wdt` is enabled by the kernel at about 0.70 s (16 s, nowayout=0); sdvcam (started around 4 s)
   must feed it. Anything running before or instead of sdvcam must stay within that budget or turn the watchdog off
   (docs 12/16). Whether the kernel feeds it until first open is **[needs-runtime]**.

Hooks that change the boot path without touching boot0/U-Boot/kernel: `/etc/tc_hook`, `/etc/flag_system_log`,
`/etc/flag_watchdog`, and new `/etc/init.d/S??*` scripts; all can live in the overlay.

### Stock adbd and cron never start [static; causal link inferred]
- `rc.final` runs only `/etc/init.d/S??*`. `adbd` and `cron` are enabled only as OpenWrt-style links in
  `/etc/rc.d/` (S80adbd, K99adbd, S50cron, S80udev, K80udev; text files pointing to `../init.d/*`). Nothing in the
  stock image runs `/etc/rc.d` (rcS uses only the absent `load_script.conf`; only `rc.common` and an opkg list
  mention the path).
- `/etc/init.d/adbd` is a procd service (`USE_PROCD=1`, `procd_open_instance`) and there is no procd in /sbin, so
  even a manual `rc.common` start could not launch adbd (its `start_service` would only set up the USB gadget).
- The only stock cron start is `crond start` inside S12app when `/etc/flag_system_log` exists.
- This gives a simpler explanation of the doc 08 result (device-mode DTB patch boots but no gadget enumerates):
  nothing runs the adbd script. It matches doc 08 candidate #2 (userspace) and fits the later working setups (doc 16
  `S98usbadb`, adb-over-TCP rootfs) which start adbd from an `S??*` script. **[inferred]** for the causal link.

## 10. Where per-unit secrets live (locations only) [static]

No secret value is recorded here. None is in boot0, TOC1, the env or the bootlogo.

| Item | Region | Location |
|---|---|---|
| Wi-Fi AP passphrase | rootfs (0x380000-0xF30000, compressed) | `/etc/hostapd.conf`, DHCP in `/etc/udhcpd.conf` |
| CarPlay pairing keychain | overlay (0xF30000-0xFB0000) | `/etc/tclink/carplay.keychain` (dirent @0xF3E224), `carplay.address` (@0xF9F874) |
| BT link keys | overlay | `/etc/bts_sink.tlv` (dirent @0xF95B78) |
| Paired-phone names/addresses | overlay | `/data/bluetooth_sink_device_list.lua`, `/data/setting.lua` |
| Licence | rootfs `/etc/lylink/` | only the 0-byte `tc.txt` in the extraction; `lylink.lic` not found (open: check the raw SquashFS) |
| Wi-Fi MACs, chip ID / SID | not in flash | SoC eFuse (`sunxi-sid@03006000`, `sunxi-chipid@03006200`); boot0 prints the chip ID only at runtime |
| USB serial | DTB 0xD16C8 / soc-cfg | BSP default string; `usb_serial_unique=1` derives the real one from SID at runtime |
| Env | 0xFD0000 | no serial/MAC/ethaddr variables |

Overlay file list with sizes and dirent offsets: doc 19 section 5 (w1/0014). The `uboot` MTD (0x0-0x100000), `boot`, `env` and `bootlogo` hold no per-unit secrets (the trained DRAM values in
boot0 are calibration, not secrets). Keep `overlay` out of any shared image and leave it alone when reflashing other
regions.

## 11. Corrections to docs 01-18

| Doc | Statement | Correction | Evidence |
|---|---|---|---|
| 01, 12, 16, 18 | SoC family / OP-TEE `sun8iw19p1` | family is `sun8iw16p1`; `sun8iw19p1` is only the OP-TEE build tag | DTB 0xC7494, OP-TEE tag 0x345E6 |
| 05 | "`adbd` is enabled at boot (`S80adbd`)", boot table lists `S50cron`, `S80adbd` | not started by the stock init; `/etc/rc.d` is unused and adbd needs procd | rc.final, `/etc/rc.d/*`, no procd |
| 18 | lists S50cron/S80adbd as boot services | same | same |
| 08 | "a DTB edit without fixing add_sum would be rejected by boot0" | the add_sum check is proven only in U-Boot's sprite path; boot0 shows only a magic check. Keep recomputing it anyway | boot0 literal 0x550C, U-Boot literal 0x3D304 |
| 03 (region map) | `~0x88960` SPL DTB, `~0x95000` bootimg + eGON + IMAGEWTY, `0xA0F5F` `TOC0.GLH` | those are U-Boot code/strings, not containers; the only DTB is the TOC1 item at 0xC7400 (w1/0004) | U-Boot item strings |
| 03 (Secure boot) | secure-boot format "present but not enforced" | no TOC0 container exists; the stock chain is plain (non-secure) eGON + TOC1 | sections 3, 4, 8 |
| 03 (overlay) | overlay holds "only UI settings" | it also holds the CarPlay keychain/address, `bts_sink.tlv` and `/data/*.lua` (w1/0014) | section 10 |
| 04 | "the stock bootloader expects the vendor layout" | the kernel needs the permuted SquashFS; U-Boot never reads the rootfs | section 7 |
| 09 | boot-time verification statements | consistent: no cryptographic check anywhere; adds that the uImage data CRC is skipped (`verify=N`) | section 8 |

## 12. Conflicts for review

No two workers disagree in this area. Two items present competing explanations that are not mutually exclusive:

| Topic | Claim A | Claim B |
|---|---|---|
| Why the doc 08 device-mode patch gave no gadget | soc-cfg and dtb both carry `usbc0`; the soc-cfg copy might be the one the OTG manager obeys (w1/0007, inferred, dtb copy should win) | nothing in the stock init starts adbd, so no gadget appears regardless (w1/0013, static + inferred causal link) |
| Who verifies TOC1 add_sum | docs 05/08: boot0 rejects a bad package | w1/0006: no evidence in boot0; only the U-Boot sprite path is shown |
| FEL after a bad boot0 | w1/0016: BootROM rejects or hangs on a bad boot0 and "falls to FEL/other media" | w1/0008 and doc 02: FEL is offered when the SD stub is inserted; w1/0017 items 2 and 4 treat SD-free FEL as unproven |

## 13. Needs-runtime checklist

UART console on PH7/PH8 at 115200 is the cheapest source (zero flash writes).

- [ ] Capture the full boot0 + U-Boot UART log: DRAM line, "the chip id is", the secure line ("secure enable bit: %d" /
      "normal mode: with secure monitor"), boot mode, bootcmd rewrite. Settles whether the eFuse secure bit is burnt.
- [ ] Does typing `2` on the UART during boot0 enter FEL ("detected user input 2")? (SD-free recovery path)
- [ ] Can autoboot be interrupted at `bootdelay=0` (CONFIG_ZERO_BOOTDELAY_CHECK)? (U-Boot shell without FEL)
- [x] Does the software reboot-to-FEL flag ("eraly jump fel") work from Linux (`reboot efex` or the RTC GPR magic)? **Yes, via the register, doc 29 §20.2:** writing `0x5AA5A55A` to R_PRCM GPR `0x07000108` (mmap of `/dev/mem`) and rebooting lands in FEL; `reboot efex` itself does not work on this build (§20.1).
- [ ] Are LRADC recovery/fastboot keys wired (thresholds 0x10-0x13 / 0x2-0x8)? Holding one would select a nonexistent
      `recovery` partition.
- [ ] Is the `[fel_key]` / misc-partition efex path really inactive (section 6 step 3)? Misc part **confirmed inactive live, doc 29 §20.1** (no misc partition; busybox `write misc` fails). `[fel_key]` not tested.
- [ ] Does the kernel feed `sunxi-wdt` until sdvcam opens it? (sets the real budget for init hooks) Partly answered, doc 29 §18.3: the kernel arms it at 0.71 s with a 16 s timeout and `sdvcam` takes it over at about 3.6 s; whether the kernel feeds it in between is untested.
- [ ] Confirm on the stock rootfs that `ps` shows no adbd and no crond and `/etc/rc.d` is ignored.
- [ ] Decompiler check of boot0 (0x0-0xC000, Thumb-2, base 0x20000): add_sum / u-boot head checksum checks, and when
      "ready to burn secure bit" runs.
- [ ] Decompiler check of U-Boot: where the single 0x5F0A6C39 literal (0x3D304) is used (sprite only, or normal boot).
- [ ] Disassemble `squashfs_fill_super` to confirm the superblock field permutation (section 7).
- [ ] Compare the raw `rootfs.squashfs` listing of `/etc/lylink/` with the extraction (only a 0-byte `tc.txt`; no
      `lylink.lic`) (section 10; w1/0015, 0017 item 11).
- [ ] Confirm which `usbc0` copy (soc-cfg or dtb) the kernel OTG manager obeys, e.g. by reading the live DT under
      `/proc/device-tree` after a dtb-only patch (section 4; w1/0007, inferred only).
- [ ] Confirm whether a unit with a corrupted boot0 reaches FEL without the SD stub (section 12 conflict; w1/0016 vs
      0008).

## 14. Source findings (worker w1)

| Finding | Topic | Where covered |
|---|---|---|
| w1/0001 | full flash region map | doc 19 section 1 (and section 4 of this doc for the chain view) |
| w1/0002 | sunxi MBR (superseded by 0018, dropped) | doc 19 section 3 |
| w1/0003 | stale previous-layout remnants | doc 19 section 4; section 5 and 7 here (stale env, slack) |
| w1/0004 | no DTB at 0x88960; u-boot strings | doc 19 section 2; section 11 here |
| w1/0005 | platform sun8iw16p1 | section 2 |
| w1/0006 | boot0 | section 3 |
| w1/0007 | TOC1 boot package | section 4 |
| w1/0008 | verification matrix | section 8 |
| w1/0009 | U-Boot env | section 5 |
| w1/0010 | U-Boot boot flow | section 6 |
| w1/0011 | kernel image | section 7 |
| w1/0012 | init chain | section 9 |
| w1/0013 | stock adbd never started | section 9 (last subsection) |
| w1/0014 | overlay contents | doc 19 section 5; section 10 here |
| w1/0015 | credential locations | doc 19 section 6; section 10 here |
| w1/0016 | region write risk and recovery | doc 19 section 7; section 8 here |
| w1/0017 | open items, needs-runtime | section 13 (items 1-11); item 12 (regenerate the decompressed kernel for the area-3 worker) is a hand-off, not a check |
| w1/0018 | sunxi MBR r2 | doc 19 section 3 |
| w1/ledger | summary | cross-check only; no claim taken from it alone |
