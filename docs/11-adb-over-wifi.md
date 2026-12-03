# 11 — Getting a root shell over Wi-Fi (adbd-over-TCP)

The practical way in, after USB ADB proved unreliable. **No USB needed.**

> Status: reflash **complete and verified** — DTB region reverted to stock
> (`f164ab7d…0da4`) and the modified rootfs reads back as `c8770905…d8adfbd` over the
> exact `0xAC1000` length. Pending only: remove the FEL SD, boot normally, and
> `adb connect 192.168.43.1:5555 → root shell`.

## Why not USB ADB
The device-mode DTB patch (doc 05) did not yield a stable USB ADB device. The cause
is the **USB OTG role** — the controller never came up as a peripheral — **not** the
read-only filesystem: the unit booted its full UI, proving `adbd` and every init
script run fine from the read-only SquashFS (normal OpenWrt). USB ADB is being
**deferred**: once a shell is available it can be diagnosed from live `dmesg`, the
`sunxi-otg-manager` role decision, and `setusbconfig` output, instead of guessing at
DTB bytes (which already cost a settings reset). The Wi-Fi route is independent of
USB role entirely.

## Why Wi-Fi works
- The unit is a Wi-Fi AP (SSID e.g. `Carlink-xxxxxx`); a laptop joining it is on the
  unit's LAN. Live recon: unit reachable at **`192.168.43.1`**, AirPlay port `7000`
  open; shell ports (22/23/5555) closed — so reachability is solved, only a shell
  service is missing.
- `adbd` on this build **supports TCP** (`restarting in TCP mode port: %d`,
  `service.adb.tcp.port`, `ADB_TRANSPORT_PORT`), it **auto-starts** (`/etc/rc.d/S80adbd`
  symlink + `M50usb` hotplug), runs as **root**, and TCP mode needs **no USB gadget**.
- The init script `/etc/init.d/adbd` already has the plumbing — just one line
  commented out.

## The change (one line)
In `/etc/init.d/adbd`, enable the TCP transport port:

```sh
ADB_TRANSPORT_PORT=5555      # was: #ADB_TRANSPORT_PORT=5555
```

The script already passes it to `adbd` via `procd_set_param env`. On boot, `adbd`
then listens on TCP 5555.

> Auth note: `adbd` has auth compiled in and reads authorized keys from
> `/mnt/UDISK/adb_keys` (a writable partition). No key ships and `ADB_AUTH_ENABLE`
> is not set, so it should be unauthenticated. If `adb connect` ever returns
> **`unauthorized`**, drop your client's ADB public key at `/mnt/UDISK/adb_keys` — no
> reflash needed.

## Delivering the change — rootfs reflash
`/etc/` is in the read-only SquashFS, and the writable overlay holds only UI settings
(see [03](03-flash-layout.md)), so the edit is delivered by repacking and reflashing
the `rootfs` partition. The repack path is the validated one in
[04](04-squashfs-unpack.md) / [09](09-deep-dissection.md).

Repack facts **[confirmed]** for the modified image:
- Valid SquashFS 4.0, **xz**, block 256 KiB, **908 inodes** — matches stock; the only
  superblock-flag difference is `NO_XATTRS` (from `-no-xattrs`), harmless.
- Reproduces stock faithfully (round-trip diff clean apart from cosmetic symlink mode
  bits, which the kernel ignores); macOS repack is faithful with `-all-root` + a
  `/dev/console` (char 5,1) pseudo-node — the stock tree is all `root:root` with that
  single device node.
- Size **11,276,288 bytes** (`0xAC1000`); the `rootfs` slot is `0x380000`–`0xF30000`
  = **`0xBB0000`** (12,255,232 B), leaving **978,944 B** headroom.
- Vendor 32-byte header permutation re-applied and verified to de-permute back
  exactly (see `scripts` / [04](04-squashfs-unpack.md)).

## Flash plan (FEL, two regions)
Both writes use the verified FEL path; each is read-back and hash-checked; rollback is
the stock backup. The `overlay` partition is **not** written (pairings/settings
preserved). All commands run **[Mac]** from `.../carplay/fel`.

```sh
FEL=sunxi-tools/sunxi-fel

# Write 1 — revert DTB region to stock (undo device-mode instability)
$FEL spiflash-read  0x10000 0xD0000 pre.bin        # sanity: current (device-mode) state
$FEL spiflash-write 0x10000 boot_package_host_0x10000.bin
$FEL spiflash-read  0x10000 0xD0000 back.bin       # verify -> stock DTB region hash f164ab7d…0da4

# Write 2 — modified rootfs with adbd-over-TCP
$FEL spiflash-write 0x380000 rootfs_vendor.squashfs
$FEL spiflash-read  0x380000 0xAC1000 rb.bin       # read EXACTLY the file length (0xAC1000)
                                                   # verify -> image hash (sha256 of the .squashfs file)
```

> Read-back length must equal the **file length** (`0xAC1000` = 11,276,288), not a
> rounded value — otherwise the hash compares extra trailing flash bytes and falsely
> fails even on a perfect write.

## Bring-up
1. After both read-backs verify, remove the FEL SD card and boot normally.
2. Join the unit's AP (e.g. `Carlink-xxxxxx`).
3. `adb connect 192.168.43.1:5555` → root shell.

## Rollback
Full FEL re-flash of the verified `stock_backup_*.bin` regions (DTB `0x10000`/`0xD0000`
and rootfs `0x380000`), per [02](02-fel-backup.md). The untouched overlay keeps
settings either way.

## Next (once the shell is up)
- Diagnose and properly enable **USB ADB** from live `dmesg` / `sunxi-otg-manager`.
- Runtime traffic capture to confirm the phone-home allow/deny list
  ([06](06-network-audit.md)) and that blocking `triplecam.cn` doesn't break CarPlay
  ([10](10-debloat-inventory.md)).
- Confirm the OTA trigger / version gate ([09](09-deep-dissection.md)).

## Live result (2026-12-02): reflash verified, but adbd did NOT open TCP

Both writes verified (DTB region `f164ab7d…`, rootfs `c8770905…` over exact
`0xAC1000`). Unit booted clean, overlay/pairings intact, and is reachable on the
AP (`Carlink-ed52fa`, unit `192.168.43.1`, port **7000/AirPlay open**, ping OK).
But `adb connect 192.168.43.1:5555` → **connection refused**, and a scan of the
adb range (5037, 5555–5585, …) shows **no adb listener on any port**. So setting
`ADB_TRANSPORT_PORT=5555` alone did not produce a TCP listener.

Static analysis of `/bin/adbd` (to avoid more blind guessing):
- adbd is the **only** network-capable listener on the device — busybox has no
  `telnetd`/`nc`/`httpd`, and there is no `dropbear`. Only `ash/sh/login/getty/
  setsid` applets. So no alternative shell service exists to fall back on.
- adbd does property lookups via **`getenv`** (it imports `getenv`/`setenv`, links
  only `libc`/`libgcc_s` — **no** libcutils/`__system_property_*`). Both
  `ADB_TRANSPORT_PORT` and `service.adb.tcp.port` strings are present, plus
  `restarting in TCP mode port: %d` / `restarting in USB mode`.

Two candidate causes, indistinguishable from the host side:
1. The TCP trigger is a **different env name** than the init script sets — likely
   `service.adb.tcp.port` (the AOSP-standard key, resolved here via `getenv`).
2. adbd **bailed during USB-ffs init**: the DTB is now stock (**host** mode), so
   the gadget/functionfs setup in `start_service` fails; if adbd aborts there it
   never reaches the TCP listener. (`restarting in USB mode` hints at a USB retry
   loop.)

### Next step — need on-device visibility (two deterministic options)
- **SD-card diagnostic reflash (no UART):** one more rootfs edit so boot writes
  `dmesg`, `ps w`, `/proc/net/tcp`, `/proc/<adbd>/environ`, and the output of an
  explicit `service.adb.tcp.port=5555 ADB_TRANSPORT_PORT=5555 adbd -D` (stderr
  captured) to `/mnt/extsd`. Pull the SD, read on the Mac — gives ground truth
  for *both* the adbd-TCP trigger and the USB-OTG/`setusbconfig` question, in one
  cycle. Also the cleanest place to set **both** env names at once.
- **UART console (PH7/PH8):** zero flash writes, immediate `dmesg` + an
  interactive shell to run adbd by hand and watch it fail. Fastest ground truth;
  requires a 3.3 V USB-UART adapter.

## RESOLVED (2026-12-02): root shell over Wi-Fi is live and persistent

Root cause: the stock adbd launchers never pass a TCP port. `M50usb` (the real
USB-gadget/adbd setup, an on-demand script — *not* an `S??` script, so
`rc.final` never auto-runs it) launches `adbd &` with **no env**; the
`/etc/init.d/adbd` service (where the first edit added the env) isn't on the
boot path either. Fix: a boot hook that `rc.final` *does* run.

`/etc/init.d/S99diagw904` (named `S??` so `rc.final`'s `/etc/init.d/S??* start`
loop runs it) launches `adbd -D` with `service.adb.tcp.port=5555` +
`ADB_TRANSPORT_PORT=5555`. Confirmed live:

- `adb connect 192.168.43.1:5555` → **`device`** (authorized, unauthenticated).
- shell is **Uid 0** (root). Listeners: `:15B3`(5555 adb), `:1B58`(7000 AirPlay),
  `:13AD`(5037), plus an AP-bound service on 192.168.43.1.
- `sdvcam`, `tc_daemon`, `bts_daemon` (is_sink=1), `hostapd`, `mdnsd` all running
  — CarPlay/BT/dashcam intact; `/data` pairings + `setting.lua` preserved.
- Persists across reboot (hook is in the flashed rootfs).

### USB-ADB (the DTB detour was the wrong lever) **[confirmed from shell]**
USB device mode is a **runtime** switch, not the DTB: `otg_role` currently reads
`usb_host`; `M50usb start` builds the gadget (loads `sunxi_usb_udc`/`sunxi_usbc`,
configfs `18d1:0002` + ffs.adb + UVC + mass_storage) and writes
`echo usb_device > /sys/devices/platform/soc/usbc0/otg_role`. So USB-ADB can be
enabled live from the Wi-Fi shell with no FEL/reflash — do this interactively
rather than baking gadget setup into boot.

### Note
`S99diagw904` currently doubles as a diagnostic dumper to `/mnt/extsd`. For a
clean production hook, trim it to just the adbd-TCP launch (rename e.g.
`S99adbtcp`) in the next rootfs cycle.

## USB-ADB made persistent WITHOUT reflash (2026-12-02) — confirmed across reboot

`/` is overlayfs (lower `/squashfs` ro + upper `/overlay/upperdir` jffs2 rw), and
writes to `/etc` copy-up and persist. So a boot hook needs no FEL: dropped
`/etc/init.d/S98usbadb` (lives in `/overlay/upperdir/etc/init.d/`) which `rc.final`
runs at boot. It builds a clean **adb-only** configfs gadget (18d1:0002 + ffs.adb,
dropping the stock `mass_storage`/`uvc` functions that fail to bind without a
backing store), mounts functionfs, relaunches one `adbd` with the TCP env, binds
the UDC, and sets `otg_role=usb_device`. One adbd serves **both** USB-ffs and
TCP:5555. `S98` sorts before `S99` (which then sees 5555 up and skips).

Confirmed: after a full reboot, `adb devices` shows BOTH `20080411` (USB) and
`192.168.43.1:5555` (Wi-Fi) as `device`, root, with no intervention. USB-ADB mode
(device gadget) is a **runtime** `otg_role` switch, never the DTB.

Minor: at boot the idempotent gadget build logs `UDC write rc=1 / Resource busy`
once (gadget partially pre-bound) but still ends with both transports up. A future
cleanup: tear down any pre-existing `g1` first, and move the hook *before* S12app
(e.g. `S11adbtcp`) so a shell survives even a `sdvcam` bootloop.
