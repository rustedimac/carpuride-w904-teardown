# 12 — UI map (MiniGUI): what's restylable vs. baked in

The UI is **data-driven**: `sdvcam` reads Lua layout files and PNG/JPG assets from
`/usr/share/minigui/res/`. This means most of the makeover is **file edits, no
recompile** — within one hard boundary (geometry/colors live in the binary).

## Three layers

| Layer | Lives in | Change difficulty |
| --- | --- | --- |
| **Content & structure** — which home tiles/settings items exist, defaults, text | Lua (`res/data/*.lua`) + `lang/*.xml` | **easy** (edit text files) |
| **Theme/look** — icons, backgrounds, status-bar glyphs | PNG/JPG in `res/images/` | **medium** (swap assets, keep sizes) |
| **Geometry/colors/animation** — tile grid positions, spacing, fonts, color scheme, transitions | `sdvcam` C++ panel classes (`CastPanel`, `SettingsPanel`, …) | **hard** (binary patch) |

`launcher_view.lua` has **zero** `x/y/color/width` keys (confirmed) — layout geometry
is entirely in `sdvcam`. So the vendor's grid/positioning is a fixed constraint unless
you patch the binary; custom icons + backgrounds + chosen tile set are free.

## Home screen — `res/data/launcher_view.lua`

8 tiles, each `{ panel, name (i18n key), enable, icon_path }`. **`enable = 0` hides a
tile** (zero-risk, no binary change):

| # | Tile | panel | icon | For a CarPlay appliance |
| --- | --- | --- | --- | --- |
| 1 | Wireless CarPlay | CastPanel | `launcher_carplay` | **keep** |
| 2 | Wireless Android Auto | CastPanel | `launcher_auto` | `enable=0` (hides AA — see [10](10-debloat-inventory.md)) |
| 3 | Wireless AirPlay | CastPanel | `launcher_airplay` | optional (keep if you AirPlay to it) |
| 4 | Mirror SuperLink | CastPanel | `launcher_mirrorlink` | `enable=0` |
| 5 | RTSP / Wi-Fi video | CastPanel | `launcher_wifi_video` | `enable=0` |
| 6 | Audio Output | AudioOutputPanel | `launcher_audio_outout` | **keep** (BT-out routing control) |
| 7 | Playback | PlaybackPanel | `launcher_playback` | **keep** (dash-cam playback) |
| 8 | Settings | SettingsPanel | `launcher_settings` | **keep** |

> Hiding AA here complements the debloat analysis in
> [10](10-debloat-inventory.md): `libtcauto` is a `dlopen` plugin (not `DT_NEEDED`), so
> it *can* be removed — but making Android Auto unreachable from the UI with one line is
> the lower-risk option.

## Settings screen — `res/data/setting_view.lua`
Hierarchical menu with 3 top sections — **display**, **camera**, **system** — each
with sub-items declared as `{ name, text/title (i18n key), panel_type, top_type }`.
`panel_type` picks the editor widget (`Sublist`, `OKDialog`, `NightModeSettingDialog`,
`AutoBrightnessLimitDialog`, `HalfScreenModeDialog`, …). Items can be hidden/reordered
by editing this file. Current values/defaults live separately in `setting.lua`
(record resolution 720P–4K, record length, screen-saver, reversing-line guidelines,
`system_wallpaper_id`, `system_language`, time format, split-screen, etc.).

## Theme assets — `res/images/` (171 files)
- **Backgrounds / wallpapers:** `bg0.jpg` (131 KB), `bg1.jpg`, `bg2.jpg` — selectable
  via `setting.lua: system_wallpaper_id` (0/1/2) or `cur_wallpaper_path`. Replace
  these (1600×600) to reskin the home background.
- **Home tile icons:** `launcher_carplay/auto/airplay/mirrorlink/wifi_video/
  audio_outout/playback/settings.png` — swap to restyle tiles (keep dimensions).
- **Top status bar:** `launcher_status_*.png` (carplay/bluetooth/wifi/record/tfcard
  states).
- **Dash-cam preview overlay:** `preview_statusbar_*.png` (record on/off, mic, lock,
  photo, home, cast).
- **Settings/cast glyphs:** `setting_*` (56), `cast_*` (15), `icon_*`, slider
  brightness/volume, voicecall controls.
- Fonts: `res/font/` (Arial-Unicode atlases — see [10](10-debloat-inventory.md) for
  the Latin-only slimming option). UI sounds: `res/audio/` (`key.wav`, `startup.wav`,
  `double_beep.wav`, …).

## Boot / loading splash
The boot splash is the `bootlogo` flash partition — **already replaced** (white Apple
logo, see [`../ui/`](../ui/)). There is **no separate MiniGUI "loading" image asset**
(searched: none) — so the "loading splash" is the bootlogo, which is done. `sdvcam`
may draw a transition at startup, but it's not an editable asset.

## `img_config.cfg` (build metadata, not a theme map)
`board=t86pro1_1026-Carpuride-p1`, `patch_=tccdr-1600x600m95_cpapaarc` (confirms
1600×600 + the `cpapaarc`/GC4653 variant), `version=1773928382084`,
`datetime=20260319`, `supportota=1`. Image names resolve directly from `icon_path` →
`res/images/<name>.png`; there is no indirection layer to theme through.

## Makeover recipe (ordered by risk)
1. **Tile set** — `launcher_view.lua`: `enable=0` on Android Auto / Mirror / RTSP
   (and AirPlay if unused). *(no risk)*
2. **Backgrounds** — replace `bg0/1/2.jpg` (1600×600). *(no risk)*
3. **Icons & status glyphs** — replace `launcher_*`, `preview_statusbar_*`, `setting_*`
   PNGs at their native sizes. *(low risk)*
4. **Trim settings menu / locales** — prune `setting_view.lua` items; keep `zh-EN.xml`,
   cut other `lang/*.xml` (`system_language=2` = English). *(low risk; see
   [10](10-debloat-inventory.md))*
5. **Geometry/colors/fonts** — only via `sdvcam` binary patching; treat the vendor
   grid as fixed otherwise. *(high risk — defer, needs the shell + testing)*

All of steps 1–4 are editable now and ship in the same rootfs repack used for the
adbd-over-TCP change ([11](11-adb-over-wifi.md)); validate on-device after the shell
is up.
