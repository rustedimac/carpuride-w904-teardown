# 02 — Non-destructive full-flash backup over USB (FEL)

Goal: dump all 16 MiB of SPI-NOR to a file, **without soldering, without a SOIC
clip, and without writing anything to the unit's flash**. We use Allwinner FEL
(the in-SoC USB recovery mode), triggered from a removable SD card.

> The only write in this procedure is an 8 KiB boot stub to a **spare SD card**.
> The unit's own flash is only ever read.

## Why earlier attempts fail (two common mistakes)
1. **Wrong SD stub.** The `d1s-melis` / F133 `sd_fel_switcher.bin` is for a
   RISC-V chip and will not execute on the V536 (ARM). Use `fel-sdboot.sunxi`
   from `linux-sunxi/sunxi-tools`.
2. **Wrong cable.** FEL on this unit enumerates only over a **USB-A → USB-C**
   cable. A USB-C ↔ USB-C cable does **not** enumerate FEL. On a USB-C-only host
   (e.g. an Apple-silicon Mac) use a USB-C→USB-A adapter at the host end plus a
   USB-A→USB-C cable to the unit.

## Tools
```sh
# sunxi-fel: build from source (it ships the fel-sdboot.sunxi stub in bin/)
git clone --depth 1 https://github.com/linux-sunxi/sunxi-tools.git
cd sunxi-tools && make sunxi-fel     # needs libusb-1.0 + pkg-config
# the stub is at: sunxi-tools/bin/fel-sdboot.sunxi  (starts with "eGON.BT0")
```

## Step 1 — write the FEL trigger to a spare SD card
Identify the card carefully (wrong target = data loss). On macOS:
```sh
diskutil list                         # find the SD card's diskN by size
diskutil unmountDisk /dev/diskN
sudo dd if=sunxi-tools/bin/fel-sdboot.sunxi of=/dev/rdiskN bs=1024 seek=8 && sync
diskutil eject /dev/diskN
```
On Linux the device is `/dev/sdX` (or `/dev/mmcblkN`); same `bs=1024 seek=8`.
The stub lands at byte offset 8192, the Allwinner SD boot-stub location; the
card's partition table at offset 0 is left intact.

## Step 2 — boot the unit into FEL
1. Power the unit **fully off** (disconnect all power).
2. Insert the FEL SD card.
3. Connect the unit to the host with the **USB-A → USB-C** cable (this also
   powers it). The BootROM reads the SD stub and parks in FEL.

**The screen stays black in FEL — that is success, not failure.** Confirm:
```sh
# USB should enumerate 1f3a:efe8
sunxi-tools/sunxi-fel version
# -> AWUSBFEX soc=00001816(V536) ...
```
(On macOS, `sunxi-fel` works without `sudo`; on Linux you may need a udev rule
or `sudo`.)

## Step 3 — read the flash
```sh
sunxi-tools/sunxi-fel spiflash-info
# -> Manufacturer: Unknown (85h), model: 20h, size: 16777216 bytes
sunxi-tools/sunxi-fel spiflash-read 0 0x1000000 stock_backup.bin   # 16 MiB
```
This takes ~2 minutes.

## Step 4 — verify the dump
Read it a second time and confirm the two are byte-identical (guards against a
silent USB read glitch):
```sh
sunxi-tools/sunxi-fel spiflash-read 0 0x1000000 verify.bin
cmp stock_backup.bin verify.bin && echo "backup verified" && rm verify.bin
```
Sanity signs of a good dump:
- starts with `eGON.BT0` at offset 0,
- mixed entropy (not all `0x00`/`0xff`),
- contains `IMAGEWTY`, `ANDROID!`, `hsqs`, `U-Boot`, and the kernel version string.

## Step 5 — return the unit to normal
Disconnect USB, **remove the FEL SD card** (otherwise every boot re-enters FEL),
power on normally. The unit's flash was never modified.

## Notes
- `xfel` (a separate tool) also works and reports `0x00181600 (V536)`; either tool is fine.
- Keep `stock_backup.bin` private — it holds per-unit MAC/calibration/SID (see NOTICE.md).
