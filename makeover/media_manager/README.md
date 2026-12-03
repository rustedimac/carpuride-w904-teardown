# media_manager — pick sounds, wallpapers, icons & tile layout from SD-card files

On-device scripts that let you **drop media on the SD card and have it become the unit's
sound effects / wallpapers / tile icons / home layout** at the next boot. They're
installed (by `apply.sh` into a repack, or `install-on-device.sh` onto a live unit)
alongside **`/etc/init.d/S11media`**, which `rc.final` runs **before `S12app` launches
the UI**, so the files are in place before anything plays or draws.

> Why an init script and not `/etc/tc_hook`? Stock `S12app` does
> `if [ -f /etc/tc_hook ]; then source /etc/tc_hook; else <launch sdvcam>`, so creating
> `/etc/tc_hook` makes S12app **skip its own `sdvcam` launch** (black screen) unless the
> hook relaunches it. `S11media` sorts after `S11dev` and before `S12app` in `rc.final`'s
> `S??*` loop, runs the managers, and leaves the stock UI launch untouched.

Writes land in the **overlay** (persistent), so the SD card doesn't have to stay
inserted (but see the overlay-size note below).

| | Native on-screen picker? | How you select |
| --- | --- | --- |
| **Sounds** (`sound_manager.sh`) | No (that UI is compiled into `sdvcam`) | By the files/conf you load |
| **Wallpapers** (`wallpaper_manager.sh`) | **Yes** — `WallpaperSelectPanel` (Settings → Wallpaper) | Load up to 3 images, then pick on-screen |
| **Tile icons** (`icon_manager.sh`) | No (the launcher just reads `launcher_<x>.png`) | By the files/conf you load (friendly names) |
| **Tile show/hide** (`layout_manager.sh`) | n/a | `carpuride_layout.conf`: `show`/`hide` per tile |

> Why the difference: the firmware has no sound-picker, so selection is by filename.
> It *does* have a wallpaper picker with three slots (`bg0/1/2`), so we just replace the
> slot images with yours and you pick among them with the stock on-screen picker.

---

## Sounds — `/mnt/extsd/carpuride_sounds/`
WAVs, **16000 Hz / mono / 16-bit PCM** (`ffmpeg -i in.mp3 -ac 1 -ar 16000 -sample_fmt s16 startup.wav`).

**By filename** (simplest):
```
startup.wav   key.wav   double_beep.wav   voice_respond.wav   cit.wav
shutdown.wav     <- NEW: stock ships no shutdown sound; adding one gives the unit one
```
**Or a mapping file** `sounds.conf` (keep any filenames):
```
startup  = my_chime.wav
key      = soft_click.wav
shutdown = default      # "default" restores the stock sound
```

## Wallpapers — `/mnt/extsd/carpuride_wallpapers/`
JPEGs, **1600 × 600** (the panel's native size; other sizes may be scaled/cropped).

**By filename** — fills the three picker slots:
```
bg0.jpg   bg1.jpg   bg2.jpg
```
**Or a mapping file** `wallpapers.conf`:
```
bg0 = sunset.jpg
bg1 = default           # restore the stock wallpaper for that slot
```
After boot, open **Settings → Wallpaper** and pick the slot you want.

## Tile icons — `/mnt/extsd/carpuride_icons/`
PNGs, **120 × 120** (transparent background recommended — tiles sit on the wallpaper).
Use the friendly name of each home tile:
```
carplay.png   airplay.png   audio_output.png   playback.png   settings.png
android_auto.png   mirror.png   wifi_video.png
```
(The script maps these to the real asset names, including the vendor's `launcher_audio_outout`
typo, so you never have to type it.) Or a mapping file `icons.conf`:
```
carplay  = my_carplay.png
settings = default        # restore the stock icon
```

## Home-screen tiles (show / hide) — `/mnt/extsd/carpuride_layout.conf`
Remove tiles you don't use (the home screen reflows — no gaps). Friendly names:
```
android_auto = hide       # remove the tile
mirror       = hide
airplay      = show       # keep it (same as leaving the line out; can't restore a
                          # tile a custom firmware build removed)
```
Tiles: `carplay airplay audio_output playback settings android_auto mirror wifi_video`.
**`settings` can't be hidden** — it's the only way back into the menus (the script
refuses it). Each boot the home screen is rebuilt from the stock file with the hidden
tiles' blocks removed, so deleting a `hide` line brings the tile back.
**No `carpuride_layout.conf` on the card = layout left alone** (a hand-edited
`launcher_view.lua` is kept); with one, the card's layout replaces it.
**Not while the phone switch is installed** ([`../phone_switch/`](../phone_switch/)): it
owns the home layout and taps a fixed screen area, so the conf is ignored (logged) until
phone_switch is uninstalled.

**What config can't do** (grid behaviour verified on hardware by the device agent; full
model in docs/18 §9 on the `worktree-adb-dtb-patch` branch):
- **The column count isn't settable** — it scales with the number of tiles (e.g. 3 → 2
  columns, 8 → 4). Hiding tiles changes the grid shape, not just which tiles show.
- **"A few tiles packed tightly on one row" is not reachable by config.** Packing needs
  padding to 8 blocks with blank spacers; that creates a second row whose blank cells
  show the UI's default "Text" caption, which config can't clear (only a top-row blank's
  caption can be blanked). That layout would need a binary patch to `sdvcam`.
- Hand-made spacer layouts (blank `NullPanel` blocks) work, but `layout_manager` only
  removes tiles; it doesn't add spacers or reorder.

---

## Then
**Reboot** — changes apply on that same boot (the card is read before the UI starts).
Change the files/conf and reboot again to switch. Map an entry to `default` to restore
the stock asset. A log is written to `/tmp/sound_manager.log`; `/data/s11media.boot`
records how the card was read (`mode=private` is normal).

## Overlay space
Runtime changes copy into the writable **overlay partition, which is only ~0.5 MB**
(shared with the unit's settings). A few swaps are fine; replacing many large assets
(several wallpapers + the startup WAV) can fill it. For an extensive reskin, bake the
assets into the SquashFS via a full makeover repack instead (then the overlay stays
free). Unchanged files are never rewritten, and a write that doesn't fit is abandoned
cleanly (the old file stays), so a full overlay can't leave a half-written asset.

## Safety
Config/asset only — **no `sdvcam` or binary changes.** No backups are needed: `default`
copies the pristine original from the read-only `/squashfs` layer.
`apply.sh <rootfs> revert` removes the whole feature.
