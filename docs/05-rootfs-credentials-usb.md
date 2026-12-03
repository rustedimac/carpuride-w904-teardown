# 05 — Boot flow, root login, and USB / ADB

## Root login
From `/etc/shadow`, the `root` entry is a traditional **DES crypt** hash
`91rMiZzGliXHM`. It cracks to:

```
root : tina
```

(i.e. `crypt("tina", "91") == "91rMiZzGliXHM"`). Shell is `/bin/ash`. `/etc/passwd`
also carries a separate `$1$` MD5 hash, but `/etc/shadow` wins at login. This
password is shared across units of this build (it ships in the image), so it's
not a per-device secret.

Other accounts (`daemon`, `ftp`, `network`, `nobody`) are `*` (locked).

## How the system boots
`inittab` → `/etc/preinit` and `/etc/init.d/rcS boot`, which runs the `S*` scripts
in `/etc/init.d`:

| Script | Starts |
| --- | --- |
| `S000udev`, `S11dev`, `udev` | device nodes / hotplug |
| `S00mpp` | Allwinner media (MPP) platform |
| `S00part` | partition/mount setup |
| `S00tca` | `tca -k 1000 -j 1001` (license/anti-tamper check) |
| `S12app` | `tc_daemon` and the main app **`sdvcam`** |
| `S50cron` | cron (only job: log rotation every 10 min — benign) |
| `S80adbd` | `adbd` (see below) |

A getty runs on `ttyS0` (serial console, `tina login:`). `rdinit`/`pseudo_init`
is the early init; `/etc/init.d/S12app` also pins several `vm.dirty_*` and
`mbus_pmu` QoS tunables and sets the clock (defaults to 2026-01-01 if RTC < 2026).

The main application is **`sdvcam`** (~5.6 MB) — the dash-cam + CarPlay/AndroidAuto
UI. Supporting daemons: `tc_daemon`, `tca`, `tclink`, `bts_daemon` (Bluetooth),
`mdnsd` (mDNS/Bonjour for AirPlay). UI is MiniGUI (`/usr/share/minigui`), with Lua
config under `/usr/share/minigui/res/data/`.

## USB: why ADB does not appear on a PC
`adbd` **is** enabled at boot (`S80adbd`) and calls `/bin/setusbconfig adb`, which
would bring up a USB gadget at **`18d1:D002`** (Google ADB). There is **no
`adb_keys` and nothing sets `ADB_AUTH_ENABLE`/`service.adb.root`/`ro.secure`** — so
if the gadget came up, `adb shell` would likely give an unauthenticated **root**
shell.

But it never enumerates, because the **device tree forces the USB port to host
mode**. In the board DTB (`usbc0@0`, `allwinner,sunxi-otg-manager`):

```dts
usb_port_type       = <0x01>;   // 0 = device, 1 = HOST, 2 = OTG
usb_host_init_state = <0x01>;   // boots as host
usb_detect_type     = <0x00>;   // no automatic role switching
```

So in normal boot the kernel owns the controller as a **host** (for reading USB
flash drives), the ADB gadget can't bind, and nothing shows up to a PC. FEL works
over the same cable only because the BootROM forces the controller into
peripheral mode **before** the kernel/DTB loads.

### Enabling ADB (requires a firmware write)
Patch `usb_port_type` in the board DTB at flash `~0x0C7400` (change `<0x01>` →
`<0x00>` for device-only, or `<0x02>` with `usb_host_init_state=<0x00>` for
OTG-starting-as-device), then reflash that region via FEL. The DTB is not behind
a verified-boot hash on this unit (see doc 03), **but** it is an item inside the
`sunxi-package` (TOC1) at 0x10000, which boot0 validates with an additive
checksum — so the package `add_sum` must be recomputed too. A bare one-field
patch would fail boot0's check. Use `scripts/patch_usb_mode.py`, which does
both and refuses any other byte change; full details in
[08](08-adb-without-uart.md).
After that, a normal boot should enumerate `18d1:D002` and `adb shell` should land
a root shell over the USB-A→USB-C cable. **Device-only** disables USB-host
(flash-drive) use until reverted — trade-off to be aware of.

## Live access options summary
| Route | Writes to device? | Notes |
| --- | --- | --- |
| UART serial login (`root`/`tina`) | no | needs a working RX wire to pad PH8 |
| ADB over USB | yes (DTB patch + reflash) | most convenient once enabled; root, no auth |
| Modify rootfs (telnet/dropbear/adb-tcp over Wi-Fi) | yes (rootfs repack + reflash) | wireless shell; see doc 04 for repack |
