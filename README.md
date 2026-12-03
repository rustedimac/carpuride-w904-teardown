# Carpuride W904 / W903 (T86PRO1, Allwinner V536) — reverse-engineering notes

Research notes and tooling for the **Carpuride W904 / 904-L** portable wireless
CarPlay / Android Auto head unit with dash-cam (also sold under other names;
internal platform **T86PRO1_1026**, SoC **Allwinner V536**, OS **Tina Linux**,
an OpenWrt-based BSP).

This repository documents, for a device the author owns:

- the hardware/firmware fingerprint,
- a **non-destructive full-flash backup over USB via FEL** (no soldering, no clip),
- the **flash layout / partition table**,
- how to **unpack the vendor's (deliberately obfuscated) SquashFS root filesystem** —
  the part most public guides get stuck on,
- the root login and how the system boots,
- why **ADB-over-USB does not enumerate** on a stock unit, and what controls it,
- a **static audit of network endpoints / "phone-home" behavior**.

> Goal of the project: strip the unit down to a lean, well-optimized CarPlay
> appliance and neutralize unwanted network call-home, with a verified backup to
> fall back on.

> **Want a root shell to start customizing your unit?** Follow
> **[docs/TAKE-CONTROL.md](docs/TAKE-CONTROL.md)**: a step-by-step operator guide (one verified flash write,
> fully reversible).

## TL;DR findings

| Item | Value |
| --- | --- |
| Retail model | Carpuride **W904 / 904-L** |
| Internal platform | `T86PRO1_1026` (board silkscreen `T86PRO_V101`) |
| Camera variant | `CPAPAARC` → **GC4653** sensor (the other variant, `CPAPAAMC`/GC2093, is **not** interchangeable) |
| SoC | **Allwinner V536** (ARM Cortex-A7, `sun8iw19p1`), FEL id `0x00181600` / soc_id `0x1816` |
| Storage | 16 MiB SPI-NOR (JEDEC id `0x85 0x20 0x18`) |
| OS | Tina Linux (OpenWrt), kernel 4.9.118, `tina.jenkins.*` / target `v536-tccdr/generic` |
| Secure boot | TOC0/eGON container present; **no AVB vbmeta, no dm-verity** → verification appears **not enforced** |
| Root login | `root` / **`tina`** (recovered from the `/etc/shadow` DES hash) |
| USB in normal boot | device-tree `usb_port_type = <0x01>` → **host mode**, so no USB gadget / ADB appears to a PC |
| FEL recovery | works over a **USB-A → USB-C** cable (C-to-C does **not** enumerate FEL) |

## Repository layout

```
docs/
  TAKE-CONTROL.md               START HERE: stock unit -> root adb shell (USB + Wi-Fi), step by step
  01-device-fingerprint.md      hardware + firmware identification
  02-fel-backup.md              non-destructive full backup over USB (with read/dump)
  03-flash-layout.md            SPI-NOR partition table + region map
  04-squashfs-unpack.md         unpacking the vendor-reordered SquashFS superblock
  05-rootfs-credentials-usb.md  boot flow, root password, USB host-mode / ADB
  06-network-audit.md           static audit of baked-in network endpoints
  07-makeover-plan.md           spec for the debloat / de-telemetry / UI rebuild
  08-adb-without-uart.md        enabling ADB via a checksummed DTB patch (documented dead-end)
  09-deep-dissection.md         offline deep-dive: boot splash, OTA/SD-update, DRM, repack
  10-debloat-inventory.md       dependency graph (dlopen plugins) + keep/cut map
  11-adb-over-wifi.md           root shell over Wi-Fi (adbd-over-TCP) + persistent USB-ADB
  12-hardware-and-performance.md  hardware specifications & performance analysis
  13-ui-map.md                  MiniGUI UI: restylable Lua/assets vs. binary-baked layout
  14-multi-phone.md             multi-phone reconnect behaviour, the Wi-Fi CarPlay race, and the
                                implemented two-driver switch (fast restart, Wi-Fi gate, touch tile)
  15-media-customization.md     SD-driven sound/wallpaper/icon/tile customization (+ host GUI, stock-fw)
  16-live-unit-adb-findings.md  complete live-unit findings (root ADB session)
  17-hidden-features.md         undocumented menus (CIT test), audio/camera tunables, debug hooks
  18-unit-teardown.md           whole-unit teardown + verified launcher-tile customization model
  19-flash-map.md               flash map of the 16 MiB SPI-NOR image
  20-boot-chain.md              boot chain: boot0, TOC1, U-Boot, kernel, init
  21-kernel-and-drivers.md      kernel and drivers
  22-userspace-inventory.md     userspace inventory and process graph
  23-sdvcam.md                  sdvcam internals
  24-bts-daemon.md              Bluetooth daemon internals
  25-carplay-aa-stack.md        CarPlay / Android Auto libraries
  26-ipc-protocols.md           IPC protocols between the daemons
  27-network.md                 network: SoftAP, DHCP modes, mDNS, URL inventory
  28-hidden-debug-features.md   hidden and debug switches
  29-live-runtime-checks.md     live read-only runtime checks (2026-12-03)
scripts/
  find_partitions.py            parse the sunxi (softw411) partition table from a dump
  decode_squashfs_superblock.py decode the vendor-reordered SquashFS header
  extract_rootfs.py             carve the rootfs and rebuild a standard, mountable SquashFS
  patch_usb_mode.py             flip usbc0 host->device in the DTB + fix the TOC1 checksum
  repack_rootfs.py              re-apply the vendor superblock permutation to a rebuilt rootfs
  S98usbadb                     boot hook: adb over USB + Wi-Fi (used by TAKE-CONTROL.md)
ui/
  make_bootsplash.py            SVG -> 1600x600 boot splash + flash-ready 128 KiB blob
                                (bring your own logo SVG; generated output is git-ignored)
makeover/
  apply.sh                      reversible config edits (CarPlay-only home, mic + bitrate tuning,
                                sound swaps, media_manager install)
  media_manager/                on-device boot scripts (+ S11media hook): sounds/wallpapers/icons/layout
  host_media_gui/               localhost web GUI (runs on your PC) to author the SD media + .conf
  install-on-device.sh          one-time install of the on-device scripts over adb (+ uninstall)
  make-release.sh               build a shareable carpuride-media-pack.zip
  phone_switch/                 two-driver phone switch: "Switch phone" home tile + auto-fallback
```

## Tooling used

- [`sunxi-tools`](https://github.com/linux-sunxi/sunxi-tools) (`sunxi-fel`, `fel-sdboot.sunxi`)
- `squashfs-tools` (`unsquashfs` ≥ 4.5), `dtc`/`fdtput`, Python 3
- host used here was macOS (Apple Silicon); the FEL/USB steps are the same on Linux

See **[NOTICE.md](NOTICE.md)** for the legal/safety disclaimer, and in particular
**do not publish a raw dump of your own unit** — it contains per-device identifiers
(MAC, Wi-Fi calibration, chip SID). The scripts here operate on a dump *you* make.
