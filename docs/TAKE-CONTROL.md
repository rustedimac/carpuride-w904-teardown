# Taking control of a W904: root shell in one flash write

An operator's guide. It takes a **stock** W904 / 904-L (T86PRO1, Allwinner V536) to a **root `adb` shell over USB and
Wi-Fi** that survives reboots, so you can start on makeovers. Background and evidence are in the numbered docs; this
page is only the procedure.

| | |
|---|---|
| Time | about 1 hour the first time (half of it is waiting on USB reads) |
| Flash writes | **one**, to the `rootfs` partition. Bootloader, settings, phone pairings and calibration are untouched |
| Undo | full, from the backup you take in step 3 (see [Undo](#undo)) |
| Soldering / opening the case | none |
| Skill needed | comfortable in a terminal; able to tell which `/dev/diskN` is your SD card |

> **Read before starting.** You are modifying firmware on a device you own, at your own risk (see
> [NOTICE.md](../NOTICE.md)). The procedure has been run on one unit; every build command was re-checked on
> 2026-12-03. **Do not skip the backup (step 3) or the read-back checks (step 5).** They are what makes this safe.

---

## What you need

**Hardware**
- A Mac or Linux PC.
- A **USB-A → USB-C cable**. A USB-C ↔ USB-C cable does **not** work for FEL. On a USB-C-only Mac, use a
  USB-C → USB-A adapter at the computer end and then the USB-A → USB-C cable to the unit.
- A **spare microSD card** of any size. Only 8 KiB at offset 8 KiB gets overwritten, but treat it as a dedicated
  "FEL card" from now on.

**Software** (macOS shown; on Linux use your package manager)

```sh
brew install libusb pkg-config squashfs android-platform-tools   # Linux: libusb-1.0-0-dev squashfs-tools adb
git clone https://github.com/rustedimac/carpuride-w904-teardown.git
git clone --depth 1 https://github.com/linux-sunxi/sunxi-tools.git
make -C sunxi-tools sunxi-fel
FEL=$PWD/sunxi-tools/sunxi-fel                                   # used below
REPO=$PWD/carpuride-w904-teardown
```

`unsquashfs`/`mksquashfs` must be version **4.5 or newer** with XZ (`mksquashfs -version`).

---

## Step 1: Make the FEL card

FEL is the chip's built-in USB recovery mode. The card's only job is to make the unit boot into it.

```sh
diskutil list                                   # find the SD card's /dev/diskN BY SIZE. Wrong disk = data loss.
diskutil unmountDisk /dev/diskN
sudo dd if=sunxi-tools/bin/fel-sdboot.sunxi of=/dev/rdiskN bs=1024 seek=8 && sync
diskutil eject /dev/diskN
```

(Linux: the card is `/dev/sdX` or `/dev/mmcblkN`; same `dd` arguments.) Label the card "FEL".

## Step 2: Boot the unit into FEL

1. **Disconnect all power** from the unit.
2. Insert the FEL card.
3. Connect the USB-A → USB-C cable from the computer to the unit. This also powers it.

**The screen stays black. That is success.** Check:

```sh
$FEL version
# AWUSBFEX soc=00001816(V536) ...
```

If nothing is found, it is almost always the cable: use USB-A → USB-C, not C-to-C. On Linux you may need `sudo`.

## Step 3: Back up the whole flash (twice)

```sh
$FEL spiflash-info                                         # 16 MiB, manufacturer 0x85
$FEL spiflash-read 0 0x1000000 stock_backup.bin            # about 2 minutes
$FEL spiflash-read 0 0x1000000 verify.bin
cmp stock_backup.bin verify.bin && echo "backup verified" && rm verify.bin
shasum -a 256 stock_backup.bin > stock_backup.sha256
```

**Stop if `cmp` reports a difference.** Re-seat the cable and repeat.

Keep `stock_backup.bin` somewhere safe and **private**: it contains your unit's MAC addresses, Wi-Fi calibration and
chip ID. It is your only way back to stock.

You can leave the unit in FEL while you do step 4.

## Step 4: Build a rootfs with the adb hook (on the computer)

This edits a copy of the firmware on your computer. Nothing touches the unit.

```sh
mkdir build && cd build
python3 -I $REPO/scripts/extract_rootfs.py ../stock_backup.bin rootfs.squashfs
#   rootfs @0x380000  comp=xz  ...  inodes=908
unsquashfs -no-xattrs -d rootfs_extracted rootfs.squashfs
#   "could not create character device .../dev/console, because you're not superuser!" is expected;
#   the mksquashfs line below puts it back

install -m 755 $REPO/scripts/S98usbadb rootfs_extracted/etc/init.d/S98usbadb

# optional: other build-time makeovers go here, e.g.  sh $REPO/makeover/apply.sh rootfs_extracted

mksquashfs rootfs_extracted new_std.squashfs -comp xz -b 262144 -noappend -no-xattrs -all-root \
    -p '/dev/console c 600 0 0 5 1' -quiet
python3 -I $REPO/scripts/repack_rootfs.py new_std.squashfs rootfs_vendor.squashfs 0xBB0000
#   wrote rootfs_vendor.squashfs (11276288 bytes)  budget 0xBB0000, headroom 978944
shasum -a 256 rootfs_vendor.squashfs
cd ..
```

What each part does:

- `extract_rootfs.py` / `repack_rootfs.py`: the vendor scrambles the first 32 bytes of the filesystem header. These
  undo and redo that ([doc 04](04-squashfs-unpack.md)).
- `-all-root` and the `/dev/console` line make the image identical in ownership to stock. **Keep both.**
- `S98usbadb` is the boot hook. It builds a USB adb gadget and starts one `adbd` serving USB and Wi-Fi (TCP 5555).
  The stock firmware ships `adbd` but never starts it in a usable way ([doc 11](11-adb-over-wifi.md)). On the
  reference unit this exact hook has run from the writable overlay across many reboots. Built into the rootfs,
  as here, it runs the same way (same path, same boot loop), but that placement is newer.

Expected result with only the hook added: **909 inodes, file size `0xAC1000` (11,276,288 bytes)**. `repack_rootfs.py`
refuses to write an image that would not fit the partition.

## Step 5: Flash it (the one write)

The unit must be in FEL (step 2).

```sh
# 5a. Confirm the flash still matches your backup (guards against flashing a unit you didn't back up)
$FEL spiflash-read 0x380000 0xBB0000 pre.bin
dd if=stock_backup.bin bs=4096 skip=$((0x380000/4096)) count=$((0xBB0000/4096)) 2>/dev/null | cmp - pre.bin \
  && echo "flash matches backup"

# 5b. Write
$FEL spiflash-write 0x380000 build/rootfs_vendor.squashfs

# 5c. Read back EXACTLY the image length and compare
$FEL spiflash-read 0x380000 $(stat -f%z build/rootfs_vendor.squashfs) rb.bin     # Linux: stat -c%s
cmp rb.bin build/rootfs_vendor.squashfs && echo "WRITE VERIFIED"
```

- **Stop if 5a fails.** Your backup is not of this unit's current flash.
- **If 5c fails, do not reboot.** Run 5b and 5c again. If it still fails, restore stock from the backup
  ([Undo](#undo)) while still in FEL.

The read-back must use the **file's length**, not the partition size. Otherwise the comparison includes leftover
bytes after the image and fails even on a perfect write.

## Step 6: Boot and connect

1. Disconnect USB, **remove the FEL card** (otherwise it boots into FEL again), and power the unit normally. The
   UI should come up as usual.
2. Wait **about 40 seconds** after power-on (the hook waits 18 s for the system to settle first).

**Over USB** (same USB-A → USB-C cable):

```sh
adb devices                  # w904adb   device
adb -s w904adb shell
```

**Over Wi-Fi:** join the unit's hotspot (SSID starts with `CarLink-` and similar; password **`12345678`**, the
vendor default on every unit), then:

```sh
adb connect 192.168.43.1:5555
adb -s 192.168.43.1:5555 shell
```

Check that you are root:

```sh
id                                   # uid=0(root)
cat /tmp/S98usbadb.log               # otg_role=usb_device, tcp5555=LISTEN
```

A single `UDC write rc=1` / "Resource busy" line in that log is normal; both transports still come up.

**You now have control of the unit.**

---

## Playing around safely

**How changes persist.** `/` is an overlay: the read-only firmware underneath, plus a small writable layer (the
`overlay` partition, **512 KiB**). Anything you change under `/etc`, `/data` and so on is stored in that layer and
survives reboots. Deleting a firmware file just hides it. That means:

- most makeovers need **no more flashing**: copy files over adb (`adb push`), add init hooks to `/etc/init.d/`;
- the writable layer is **small**. Keep large media on the SD card, not in `/etc` or `/data`;
- to undo a change to a firmware file, delete your copy in `/overlay/upperdir/...` and reboot.

**Where to go next**

| Want to... | Start with |
|---|---|
| Change sounds, wallpapers, icons, home tiles from the SD card | [`makeover/`](../makeover/README.md) (`install-on-device.sh`), [doc 15](15-media-customization.md) |
| Switch between two drivers' phones | [`makeover/phone_switch`](../makeover/phone_switch/README.md), [doc 14](14-multi-phone.md) |
| Understand / restyle the UI | [doc 13](13-ui-map.md), [doc 18](18-unit-teardown.md) |
| Debloat, block phone-home | [doc 07](07-makeover-plan.md), [doc 10](10-debloat-inventory.md), [doc 06](06-network-audit.md) |
| Hidden menus, debug switches | [doc 17](17-hidden-features.md), [doc 28](28-hidden-debug-features.md) |
| Internals (daemons, IPC, boot) | docs [20](20-boot-chain.md)-[29](29-live-runtime-checks.md) |

**Things that will bite you** (all observed on a live unit, [doc 29](29-live-runtime-checks.md))

- **Do not stop or freeze `sdvcam`.** It is the only thing feeding the hardware watchdog; the unit resets about 7 s
  later.
- **Do not run `disp` `capture_dump`** on the live unit (it crashes it).
- `reboot efex` does nothing useful on this build. Use the FEL card for FEL.
- Restarting `tclink` by hand: send one `STOP-TCLINKAPP` and let `sdvcam` restart it. A manual `START-TCLINKAPP` can
  leave two copies running.
- Don't inject `bts_daemon` IPC frames unless the daemon has been initialised by `sdvcam`; it crashes otherwise.
- `/tmp` is RAM: anything you put there is gone after a reboot.

## Security note: adb is now open on the hotspot

`adbd` has **no authentication**, and the hotspot password is the **public vendor default** `12345678`. After this
mod, anyone within Wi-Fi range who knows that gets a root shell. On a bench this is fine. Before the unit goes back in
a car, do one of these:

- **USB only:** in `/etc/init.d/S98usbadb` on the unit, remove `'service.adb.tcp.port=5555' 'ADB_TRANSPORT_PORT=5555'`
  from the `env` line, then reboot.
- **Remove the hook:** `rm /etc/init.d/S98usbadb` and reboot. adb is gone; re-enable it by pushing the hook again from
  a USB or FEL session.

## Undo

**Back to stock firmware** (keeps your settings and pairings, which live in the overlay):

```sh
# unit in FEL (steps 1-2)
dd if=stock_backup.bin of=rootfs_stock.bin bs=4096 skip=$((0x380000/4096)) count=$((0xBB0000/4096))
$FEL spiflash-write 0x380000 rootfs_stock.bin
$FEL spiflash-read  0x380000 0xBB0000 rb.bin && cmp rb.bin rootfs_stock.bin && echo "stock rootfs restored"
```

**Back to exactly how it left the factory** (also wipes settings and pairings): write the whole
`stock_backup.bin` at offset 0 the same way and verify it.

**If the unit doesn't boot after flashing:** don't panic. The chip checks the SD card **before** its own flash, so the
FEL card always gets you back into FEL, and the commands above restore it.

## Alternative without any flash write (untested here)

The serial console (3.3 V UART, 115200 8N1) gives a root login with the vendor password **`te232`** (try `tina` if
that fails; [doc 29 §19](29-live-runtime-checks.md)). From that shell you could copy `S98usbadb` into
`/etc/init.d/` (it persists in the overlay) with no flash write at all. This needs the case open and a USB-UART
adapter, and it has not been tried on this unit. The FEL route above is the proven one.

## Why not the DTB patch?

[Doc 08](08-adb-without-uart.md) describes patching the device tree to force USB device mode. That turned out to be
the wrong lever: USB device mode is a runtime switch (`otg_role`), which the hook sets. You don't need doc 08.
