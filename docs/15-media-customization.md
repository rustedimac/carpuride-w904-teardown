# 14 — Media customization (sounds, wallpapers, icons, tile layout)

A reversible, **config/asset-only** customization layer that lets an owner change the
unit's **sound effects**, **wallpapers**, **home-screen tile icons**, and **which tiles
show/hide** — driven by an SD card and a point-and-click app on a computer. No `sdvcam`
or binary patching, and **no firmware repack required** (though it can also be baked into
a repack). Tooling lives in [`../makeover/`](../makeover/).

## Pieces

| Piece | Runs on | Role |
| --- | --- | --- |
| `media_manager/sound_manager.sh` | unit (boot) | install SD WAVs over `res/audio/*.wav` |
| `media_manager/wallpaper_manager.sh` | unit (boot) | install SD JPEGs over the 3 wallpaper slots |
| `media_manager/icon_manager.sh` | unit (boot) | install SD PNGs over `launcher_*.png` tiles |
| `media_manager/layout_manager.sh` | unit (boot) | show/hide tiles by rewriting `launcher_view.lua` |
| `media_manager/S11media` | unit (boot) | init hook that runs the four managers before the UI |
| `host_media_gui/` | your computer | GUI to author the SD card (previews, format checks, writes `.conf`) |
| `install-on-device.sh` / `uninstall-on-device.sh` | your computer | one-time install/remove over `adb` |
| `make-release.sh` | your computer | build a shareable `carpuride-media-pack.zip` |

## SD-card layout (what the managers read)
```
/mnt/extsd/
  carpuride_sounds/      startup.wav key.wav double_beep.wav voice_respond.wav cit.wav
                        shutdown.wav   (+ optional sounds.conf)      16000 Hz/mono/16-bit
  carpuride_wallpapers/ bg0.jpg bg1.jpg bg2.jpg   (+ optional wallpapers.conf)  1600x600
  carpuride_icons/      carplay.png airplay.png audio_output.png playback.png settings.png
                        android_auto.png mirror.png wifi_video.png  (+ icons.conf)  120x120
  carpuride_layout.conf  android_auto = hide / airplay = show / ...  (show|hide per tile)
```
Each category takes either **filename convention** or a **`slot = file`** mapping file.
`= default` restores the stock asset. Full per-category detail:
[`../makeover/media_manager/README.md`](../makeover/media_manager/README.md).

## How it runs at boot (and why not `tc_hook`)
`inittab` → `rcS` → `rc.final`, and **`rc.final` runs `/etc/init.d/S??*` in sorted
order**, each in the foreground:
```
S000udev  S00mpp  S00part  S00tca  S11dev  [S11media]  S12app
```
`S11media` is named to sort **after `S11dev` and before `S12app`**. It mounts the card
**read-only at a private mount point** (`/tmp/carpuride_sd`), runs the four managers,
unmounts, and returns — then `S12app` launches `sdvcam` exactly as stock, which mounts the
card read-write at `/mnt/extsd` as usual. Changes apply **on the same boot**, and the whole
step takes well under a second. (Why not wait for `/mnt/extsd`? See "Verified" below.)

The vendor *does* provide an earlier hook, `/etc/tc_hook`, sourced by `S12app`:
```sh
if [ -f /etc/tc_hook ]; then source /etc/tc_hook; else <launch sdvcam>; fi
```
**But creating `/etc/tc_hook` makes `S12app` skip its own `sdvcam` launch** — a black
screen unless the hook relaunches the UI itself. An ordinary `S11media` init script
avoids that trap entirely, so this is the safer mechanism and the one we ship.

Writes go to the root **overlayfs** (upperdir = the JFFS2 `overlay` partition), so they
persist across reboots. **No backups are kept**: the overlay's lower layer is mounted at
`/squashfs`, so `default` (and `uninstall`) copy the pristine original from there. The
managers also skip files that are already identical (no flash write on every boot) and
write via a temp file + rename, so a full overlay leaves the old file intact instead of a
truncated one.

## Does it run on stock firmware?
**Yes** — this is additive overlay content, not a modified image; the firmware stays
otherwise stock and never needs a reflash. The one prerequisite is a **one-time `adb`
foothold** to copy the five small files in (a plain retail unit doesn't expose `adb` by
itself). On this project ADB has been enabled on the unit (USB, persistent; Wi-Fi via
[11-adb-over-wifi.md](11-adb-over-wifi.md) also works) — `adb` is identical over either
transport. Then:
```sh
makeover/install-on-device.sh        # writes /usr/bin/*_manager.sh + /etc/init.d/S11media
```
After that, **everything is SD-card + GUI driven** — no further device access.

The **host GUI needs no device access at all**; it only authors the SD card. (An
*on-device* web GUI was considered and rejected: the firmware ships no web server —
busybox has no `httpd`, there's no uhttpd/lighttpd — so it would mean adding a
network-facing binary, an attack surface at odds with the de-telemetry goal.)

## Constraints / caveats
- **Overlay is ~0.5 MB** (`0xF30000`–`0xFB0000`), shared with settings. Fine for a few
  swaps; an extensive reskin (many large wallpapers + WAVs) can fill it — bake those into the SquashFS via a repack instead ([07](07-makeover-plan.md)).
- **Settings tile can't be hidden** (`layout_manager` refuses it) — it's the only way
  back into the menus / the wallpaper picker.

### Verified on the live unit (device agent, 2026-12-02)
- **`launcher_view.lua` is safe to pre-edit.** `sdvcam` reads it but does **not** rewrite
  it (mtime unchanged across boots), so `layout_manager`'s edit-before-`S12app` is safe.
  **Contrast:** `sdvcam` *does* rewrite `/data/setting.lua` on start — so `setting.lua`-
  class files must **not** be pre-edited this way (they'd be clobbered). The managers
  here only touch `res/` assets + `launcher_view.lua`, never `setting.lua`.
- **The SD mount is asynchronous** (vfat via `mdev`→`hotplug.sh`, not `fstab`), so it may
  not be mounted when `S11media` runs — the bounded wait in `S11media` is **required**,
  not superfluous.
- **Tiles: `enable` is ignored; block presence and order are what count.** Setting
  `enable = 0` hid nothing (all 8 tiles still rendered). The device agent verified that
  a tile shows iff its `{ … }` block is present, and tiles fill the grid in block order
  (geometry is hard-coded in `sdvcam`). `layout_manager` now regenerates
  `launcher_view.lua` from the pristine `/squashfs` copy, **dropping the blocks** of tiles
  marked `hide` (Settings is refused; a result without it is never written). It does
  nothing unless `carpuride_layout.conf` is on the card, so hand-made layouts survive,
  and also nothing while the phone switch is installed (`/data/btswitch/tile.conf`
  present): its touch reader taps a fixed area, which a rebuilt layout would put over a
  different tile.
  Tested on-unit in a RAM sandbox (incl. CRLF conf lines and idempotent re-runs).
  `apply.sh` Edit 1 (repack path) removes blocks the same way, so in a repacked image
  its result *is* the `/squashfs` original `layout_manager` rebuilds from: build-time
  hides persist and the card can hide more on top (verified by running the unit's
  `layout_manager` on `apply.sh`'s output). `apply.sh` also enables the Wallpaper menu.
- **✅ Sound swap verified end-to-end (2026-12-02).** A user WAV placed at
  `carpuride_sounds/startup.wav` was applied over `res/audio/startup.wav` and played at
  boot. (Older managers also saved the stock file to `/usr/share/sound_defaults/`; that
  is no longer done — see "How it runs at boot".) Two firmware gaps
  were found and fixed in the process:
  - **This busybox has no `head` and no `od` applet.** `sound_manager`'s original
    `is_wav()` (`head -c4 | grep RIFF`) silently rejected a valid WAV. Rewritten to a
    pure shell-builtin magic check (`IFS= read -r m < file; case "$m" in RIFF*)`), with a
    `.wav`/`.WAV` extension fallback. The `.conf` parsers likewise dropped `| head -1` in
    favour of sed `/key/{s/…//p;q}` (print first match, quit). Rule of thumb for this
    platform: **assume `head`/`od`/`cut` may be absent; prefer builtins or `sed`.**
  - **`sdvcam` mounts the card itself, so nothing before it can wait for that mount.**
    udev's `/etc/udev/rules.d/10-local.rules` links `/dev/vircard → /dev/mmcblk0` and
    runs `udev_handler add sd`, which hands the card to `sdvcam`; the vfat mount at
    `/mnt/extsd` happens only once `sdvcam` is up (~39 s into a cold boot). An
    intermediate `S11media` that polled for `/mnt/extsd` therefore **always** timed out
    (marker: `waited=30s mounted=no`) and delayed UI start by 30 s on every boot.
    (`hotplug.sh`/mdev would mount at `/mnt/SDCARD`, but udev owns hotplug here.)
  - **Fix (verified 2026-12-02):** `/dev` is devtmpfs, so the kernel creates
    `/dev/mmcblk0` ~0.8 s into boot. `S11media` mounts it `-o ro` at
    `/tmp/carpuride_sd` (partition 1 if present, else the whole disk), runs the managers
    with `SD_ROOT` pointing there, and unmounts (`umount -l` fallback) — it **must**
    release the card, or `sdvcam`'s read-write mount of the same device would fail and
    the dashcam couldn't record. Hardware result: marker `uptime=3.36 mode=private
    dev=/dev/mmcblk0`, private mount gone, `/mnt/extsd` mounted **rw** by `sdvcam`,
    launcher file unchanged. If `/mnt/extsd` is already mounted (re-running
    `/etc/init.d/S11media start` by hand with the UI up), it uses that instead.
  - This busybox also lacks **`rmdir`**, **`cmp`** and **`mknod`**.
- **Sounds are loaded once, when `sdvcam` starts.** Replacing `key.wav` (tap sound) live
  — `/etc/init.d/S11media start` with the UI up — wrote the file, but the old click kept
  playing until the next reboot. Normal use (card read at boot, before `sdvcam`) is
  unaffected. Verified 2026-12-02 with a 16 kHz mono `key.wav` (converted from 22.05 kHz
  stereo).

### Wallpapers — verified on the live unit (2026-12-02)
All three slots displayed and were switchable on-screen after these fixes:
- **The wallpaper feature ships disabled.** `setting_view.lua` has the `wallpaper` entry
  (`panel_type = "WallpaperSelectPanel"`) at `enable = 0`, so there's no Settings →
  Wallpaper item and the launcher background is plain black. Setting that one entry to
  `enable = 1` brings the picker back (left/right steps through `bg0`–`bg2`, Confirm
  applies). `install-on-device.sh` now does this; `uninstall` reverts it.
  - `enable` means different things in different files: in `setting_view.lua` it really
    hides a menu item; in `launcher_view.lua` it is ignored (tile visibility = block
    presence).
- **Selection state** lives in `/data/setting.lua`: Confirm writes
  `cur_wallpaper_path = "/usr/share/minigui/res/images/bgN.jpg"`. Don't pre-edit that
  file — `sdvcam` rewrites it; use the picker.
- **JPEG format is strict.** The decoder renders only what the stock wallpapers use:
  **1600×600, baseline (SOF0), 4:4:4 — 1×1 sampling (`0x11`) on every component.**
  Anything else (progressive, 4:2:0, or ffmpeg's `yuvj444p` output, which writes `0x12`)
  draws **black** with no error. Re-encode with e.g. Pillow:
  `im.save(out, "JPEG", quality=80, subsampling=0, progressive=False)`.
  The host GUI now flags non-conforming JPEGs.
- **Overlay budget.** An older `wallpaper_manager` kept stock backups in the 512 KB
  overlay (~310 KB for all three); with the new images that hit 99% and truncated a
  write. Backups are gone now (restore comes from `/squashfs`). Three wallpapers fit
  (161 + 49 + 69 KB live, overlay ~82%); keep each ≲100–160 KB — busy images compress
  worst.

## Reversal
`uninstall-on-device.sh` removes the scripts + hook and copies every manageable asset
back from `/squashfs` (a hand-made `launcher_view.lua` is left alone unless
`layout_manager` wrote it).
For a guaranteed clean slate, FEL re-flash the verified backup ([02](02-fel-backup.md)).
In a repack, `makeover/apply.sh <rootfs> revert` removes the whole layer.
