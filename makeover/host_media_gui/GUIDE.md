# Carpuride Media Studio — full user guide

A start-to-finish walkthrough for customizing your unit's **sounds, wallpapers, tile
icons**, and **which home-screen tiles show** — using the point-and-click app on your
computer + an SD card. No terminal, no reflashing.

---

## 0. One-time setup (do this once per unit)
The unit needs five small helper scripts installed so it reads the SD card at boot.
This is a **one-time** step; after it, everything is done from the app.

With `adb` connected to the unit (USB if ADB is enabled on your unit, or Wi-Fi), run:
```sh
makeover/install-on-device.sh
```
It copies the managers into the unit's persistent storage (overlay) — the firmware is
otherwise untouched and never needs a reflash. (Full background: `../../docs/15-media-customization.md`.)
Remove anytime with `makeover/uninstall-on-device.sh`.

> If someone sent you the `carpuride-media-pack.zip`, the installer is in its top folder
> and the app is under `host-gui/`.

---

## 1. Launch the app
- **macOS:** double-click **`Carpuride Media Studio.command`**
  (first time: if macOS blocks it, right-click → **Open** once).
- **Windows:** double-click **`Carpuride Media Studio.bat`**.

A small dialog asks you to **choose a folder** — select your **SD card** (on macOS it
opens at `/Volumes`). A browser tab then opens at `http://127.0.0.1:8787/`. A little
Terminal/Console window stays open while you work; **close it to quit**.

The top of the page shows the SD path you picked, then four sections:
**Sound effects · Wallpapers · Tile icons · Home-screen tiles.**

---

## 2. How each row works
Every row is one "slot" (a sound event, a wallpaper slot, a tile):

- **Dropdown** — choose a file you've added, `default` (restore the stock item), or
  leave it `(unset — keep stock)`.
- **＋ add file…** — pick a file from your computer; it's copied onto the SD and becomes
  selectable in that section's dropdowns.
- **Preview** — an audio player (sounds) or thumbnail (wallpapers/icons).
- **Format badge** — **green** = matches the stock format, **amber** = off-spec warning
  (it still saves; it just may not play/display perfectly).

Changes save to the SD card **immediately** when you pick them — there's no "save" button.

---

## 3. Change the sounds
Section **Sound effects** (want: **16000 Hz, mono, 16-bit WAV**).

Slots: `startup` (the power-on chime), `key` (touch beep), `double_beep`,
`voice_respond`, `cit`, and `shutdown` (**not in stock** — add one to give the unit a
shutdown sound it never had).

1. Click **＋ add file…** on, say, the `startup` row and pick your WAV.
2. The dropdown now lists it — it's auto-selected. The badge should be green.
3. To revert later, set that row to `default`.

Convert anything to the right format on your computer first:
```sh
ffmpeg -i my_sound.mp3 -ac 1 -ar 16000 -sample_fmt s16 startup.wav
```

---

## 4. Change the wallpapers
Section **Wallpapers** (want: **1600 × 600 JPEG**).

There are three slots: `bg0`, `bg1`, `bg2`. These are the three choices in the unit's
**built-in** wallpaper picker.

1. Add up to three JPEGs (one per slot).
2. **After the unit boots, open Settings → Wallpaper on the device and tap the one you
   want.** (The app only loads the images into the slots; you choose between them
   on-screen.)

Resize/crop to 1600×600 first:
```sh
# ImageMagick
magick in.jpg -resize 1600x600^ -gravity center -extent 1600x600 bg0.jpg
# or macOS sips (height then width)
sips -z 600 1600 in.jpg --out bg0.jpg
```

---

## 5. Change the tile icons
Section **Tile icons** (want: **120 × 120 PNG**, transparent background looks best —
tiles sit on the wallpaper).

Friendly names: `carplay`, `airplay`, `audio_output`, `playback`, `settings`,
`android_auto`, `mirror`, `wifi_video`. (The app maps these to the real filenames for
you, including a vendor typo you'd otherwise have to match.)

1. **＋ add file…** on a tile row, pick your 120×120 PNG.
2. Set it in the dropdown; `default` restores the stock icon.

```sh
magick in.png -resize 120x120 -background none -gravity center -extent 120x120 carplay.png
```

---

## 6. Show / hide home-screen tiles
Section **Home-screen tiles**. Each tile has a dropdown:

- **firmware default** — leave it as the firmware ships it.
- **show** — force the tile visible (even if the firmware hid it).
- **hide** — remove the tile; the home screen reflows (no empty gap).

`settings` is **always visible** (it can't be hidden — it's the only way back into the
menus, including the wallpaper picker).

Typical "CarPlay appliance" setup: hide `android_auto`, `mirror`, and `wifi_video`.

---

## 7. Apply the changes
1. Quit the app (close the Terminal/Console window) and **eject the SD card** properly.
2. Put the card in the unit and **reboot** it.
3. On boot, the unit reads the card and applies everything. For wallpapers, do the
   one-time **Settings → Wallpaper** pick.

Changes are written into the unit's persistent storage, so they **stay applied even if
you remove the card** (your dashcam card normally stays in anyway). To switch, change
the card contents and reboot again.

---

## 8. Reset to stock
- **Per item:** set that row's dropdown to `default`, re-insert, reboot.
- **Everything:** run `makeover/uninstall-on-device.sh`, or FEL re-flash the backup for
  a guaranteed clean slate.

---

## 9. Troubleshooting
| Symptom | Likely cause / fix |
| --- | --- |
| Nothing changed after reboot | The one-time on-device install (step 0) wasn't done, or files aren't in the right `carpuride_*` folder on the card. |
| A new wallpaper isn't showing | You still need to pick it on the device: **Settings → Wallpaper**. |
| A sound plays wrong / silent | Format badge was amber — re-export as 16000 Hz / mono / 16-bit WAV. |
| A tile is still hidden/shown unexpectedly | `firmware default` inherits the shipped default (which may hide Android Auto/Mirror/Wi-Fi-video). Set it explicitly to `show` or `hide`. |
| Ran out of space / odd behavior with many changes | The writable overlay is only ~0.5 MB. Use fewer/smaller assets, or bake an extensive reskin into a firmware repack. |
| Want to see what the unit did | On the device, `/tmp/sound_manager.log` lists each applied item. |

---

## What the app writes to your SD card
So you know exactly what's happening:
```
<SD>/carpuride_sounds/      your WAVs + sounds.conf
<SD>/carpuride_wallpapers/  your JPEGs + wallpapers.conf
<SD>/carpuride_icons/       your PNGs + icons.conf
<SD>/carpuride_layout.conf  show/hide choices
```
Plain text `.conf` files (`slot = file`), so you can also edit them by hand if you ever
want to — the on-device scripts read exactly these.
