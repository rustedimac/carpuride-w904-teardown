# host_media_gui — SD-card media studio (runs on your computer)

A small local web GUI for picking the unit's **sounds, wallpapers, and tile icons**
without hand-editing files. It runs **on your Mac/PC with the SD card inserted**, reads
the card, previews your media, and writes the `carpuride_sounds/`, `carpuride_wallpapers/`,
and `carpuride_icons/` folders + their `.conf` files that the on-device
[`media_manager`](../media_manager/) scripts consume at boot.

> **New here? Read [GUIDE.md](GUIDE.md)** — a full step-by-step walkthrough (one-time
> setup → making each kind of change → applying → troubleshooting). The rest of this
> file is a quick reference.

> Why host-side and not on the unit? The firmware has **no web server** (busybox is
> built without `httpd`; no uhttpd/lighttpd), so an on-device GUI would mean adding a
> network-facing binary — a new attack surface, against the point of this project. A
> host tool needs nothing on the device and can't be reached over the air.

## Run — just double-click
- **macOS:** double-click **`Carpuride Media Studio.command`**. A Finder dialog asks
  you to pick your SD card (it opens at `/Volumes`). Your browser then opens the app.
- **Windows:** double-click **`Carpuride Media Studio.bat`** and pick the SD folder.

No commands to type and nothing to install — it uses only Python 3 (already on macOS;
on Windows install once from python.org). To quit, close the little Terminal/Console
window. Eject the card and put it in the unit; changes apply at the next boot.

> First launch on macOS: if Finder blocks a downloaded `.command`, right-click it →
> **Open** once to approve it.

<details><summary>Advanced: run from a terminal with an explicit path</summary>

```sh
python3 -I carpuride_media_gui.py /Volumes/<YOUR_SD_CARD>
```
A path argument skips the folder dialog. Binds to `127.0.0.1:8787` (localhost only).
</details>

## What it does
- A **Home-screen tiles** section with a show / hide / firmware-default toggle per tile
  (writes `carpuride_layout.conf`; Settings can't be hidden).
- Lists each slot (sound event / wallpaper slot / tile) with its current selection.
- **＋ add file…** uploads a file into the right folder on the SD.
- A dropdown assigns any pooled file, `default` (restore stock), or unset (keep stock).
- Live **preview**: audio player for sounds, thumbnail for wallpapers/icons.
- A **format badge** flags anything off-spec (green = matches stock, amber = warning):
  - sounds → 16000 Hz / mono / 16-bit WAV
  - wallpapers → 1600 × 600 JPEG
  - icons → 120 × 120 PNG
- Writes `sounds.conf` / `wallpapers.conf` / `icons.conf` in the exact
  `slot = file` grammar the device scripts read (off-spec files are still written — the
  badge is advice, matching the device scripts' non-blocking behavior).

## Safety / scope
Touches only the SD card folder you point it at. Binds to `127.0.0.1` (no LAN
exposure). Upload/assign names are reduced to a basename (no path traversal). It never
talks to the unit.
