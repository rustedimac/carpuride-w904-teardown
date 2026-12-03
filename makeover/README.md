# makeover — staged config edits

Reversible, config-only (Lua) edits that turn the stock UI into a CarPlay-focused
appliance and tune a couple of hidden parameters. **No binary is touched** — these
are independent of the adbd-over-TCP change and go into the same SquashFS repack
([../docs/11](../docs/11-adb-over-wifi.md) / [../docs/04](../docs/04-squashfs-unpack.md)).

## Usage
```sh
makeover/apply.sh  /path/to/extracted/rootfs            # apply (backs up *.orig)
makeover/apply.sh  /path/to/extracted/rootfs  revert    # undo
```
Apply onto the rootfs you intend to repack (ideally the one that already has
`ADB_TRANSPORT_PORT=5555`). Originals are saved outside the tree in
`<rootfs>.makeover-backup/`; `revert` restores them. Validated (2026-12-02) by an
apply → re-apply → revert round-trip on the stock files: revert is byte-identical.

## What it changes

**1. Home screen → CarPlay appliance** (`res/data/launcher_view.lua`)
**Removes the blocks** of three tiles, leaving CarPlay + AirPlay + Audio Output +
Playback + Settings. (`sdvcam` ignores the `enable` field; a tile shows iff its block is
present — verified on hardware, see [../docs/15](../docs/15-media-customization.md).)
Refuses to write a result without the Settings tile; re-running is a no-op.
- `ml_cast_mode_wireless_android_auto` — Android Auto (`libtcauto` is a `dlopen` plugin,
  so it's removable — but hiding here is the low-risk option; see [../docs/10](../docs/10-debloat-inventory.md))
- `ml_cast_mode_wireless_mirror_super_link` — Mirror SuperLink
- `ml_cast_mode_wireless_rtspapp` — RTSP / Wi-Fi video

**1b. Settings → Wallpaper** (`res/data/setting_view.lua`) — stock ships the wallpaper
menu entry at `enable = 0` (here `enable` *is* honoured), so there's no picker and the
home background is black. Flips that one entry to `enable = 1`.

**2. Mic audio tuning** (`res/data/voice3a_config.lua`) — hidden tunable
([../docs/17](../docs/17-hidden-features.md)). For the mic + BT-mic profiles only
(speaker profiles differ, so value-targeted edits don't touch them):
- `ns_level 2 → 3` (stronger noise suppression for a car cabin)
- `agc_db 3 → 6` (a little more mic gain for calls / Siri)

> Tuning is subjective — treat these as a sensible starting point and verify on-device
> (CarPlay call + "Hey Siri"). Revert if the far end sounds pumped/clipped.

**3. Record bitrate** (`res/data/dataflow_config.lua`) — hidden tunable. Raises
encoder bitrate for better dash-cam quality; `stream_bitrate` (the low-res substream)
is left alone, and the coupled channel geometry is **not** changed (so it stays in
sync with `PreviewPresenter::InitCamera`):
- `4M → 6M` (720P profiles), `8M → 12M` (1080P profile + the 2K/4K sub-channels)

Larger files are the only trade-off; the TF card fills faster.

**4. Sound effects** (`res/audio/*.wav`) — optional. Drop replacement WAVs in
[`sounds/`](sounds/) (match stock **16000 Hz / mono / 16-bit**; apply.sh warns if not)
and they're installed. Known names: `startup.wav` (the chime), `key.wav`,
`double_beep.wav`, `voice_respond.wav`, `cit.wav`. **`shutdown.wav` isn't shipped by
stock** — adding one gives the unit a shutdown sound it doesn't currently have.

**5. Media manager** (`media_manager/`) — optional on-device "app". Installs an
`/etc/init.d/S11media` boot hook + four scripts that **pick media from files you drop on
the SD card**, applied each boot (before the UI launches) and persisted via the overlay:
- **Sounds** — WAVs in `/mnt/extsd/carpuride_sounds/`. No native picker, so selection
  is by filename/conf.
- **Wallpapers** — JPEGs in `/mnt/extsd/carpuride_wallpapers/` replace the three slots
  of the firmware's **native on-screen `WallpaperSelectPanel`**, so you load your
  images and then pick among them in **Settings → Wallpaper**.
- **Tile icons** — 120×120 PNGs in `/mnt/extsd/carpuride_icons/` (friendly names like
  `carplay.png`, `settings.png`) replace the home-screen `launcher_*.png` tiles.
- **Hide tiles** — `carpuride_layout.conf` on the card (Settings is protected). Rebuilt
  each boot from the image's own `launcher_view.lua`, so tiles Edit 1 removed stay
  removed and the card can hide more on top. No conf on the card = layout untouched.

No binary changes. See [`media_manager/`](media_manager/).

**Authoring GUI** (`host_media_gui/`) — optional. A localhost web app that runs **on
your computer** with the SD card inserted: previews your sounds/wallpapers/icons,
checks their format, and writes the `carpuride_*` folders + `.conf` files the
`media_manager` scripts read. Nothing is installed on the unit (the firmware has no web
server). See [`host_media_gui/`](host_media_gui/).

## Install on a live unit (no repack) + packaging
The media manager works on **otherwise-stock firmware** — it's additive overlay files,
not a modified image. Install once over `adb` (USB if ADB is enabled, or Wi-Fi):
```sh
makeover/install-on-device.sh          # push scripts + S11media hook into the overlay
makeover/uninstall-on-device.sh        # remove them
```
To build a shareable download bundle (host GUI + device scripts + installers + README):
```sh
makeover/make-release.sh               # -> makeover/dist/carpuride-media-pack.zip
```
Full write-up, including the stock-firmware story and the boot mechanism, is in
[../docs/15](../docs/15-media-customization.md).

## Notes
- All of the above are **data-driven** config/assets the firmware reads at startup —
  no `sdvcam` patching, so they're low-risk and reversible.
- Backups are stored in `<rootfs>.makeover-backup` (a sibling dir **outside** the
  rootfs) so no `*.orig` files get packed into the image. `revert` restores from there
  and deletes it.
- Further UI reskin (wallpapers `bg0/1/2.jpg`, tile icons, locale trim) is described in
  [../docs/13](../docs/13-ui-map.md) and can be layered into the same repack.
