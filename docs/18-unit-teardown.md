# 18 — Unit teardown: hardware, boot, and the `sdvcam` firmware stack

Offline dissection of the extracted stock rootfs (`fel/rootfs_extracted`),
`board.dts`, DTBs, and `bootlogo.bin` — no device access required, so it was done
while the unit was in use by another task. Everything here is static analysis of
`usr/bin/sdvcam` (5.6 MB, ARM EABI5, musl, **stripped**), the DTS, and the packaged
libraries. Cross-reference: doc 12 (hardware/perf), doc 16 (live ADB findings),
doc 09 (dissection), doc 14 (multi-phone).

---

## 1. SoC, boot chain, flash layout
- **SoC:** Allwinner V536 (`sun8iw19p1`), dual Cortex-A7 @ ≤1008 MHz, **no GPU**.
- **Kernel cmdline** (from live `cmdline.txt`):
  `root=/dev/mtdblock2 init=/pseudo_init cma=20M ion_carveout_list=140M@256M
  disp_reserve=262144,0x42020000 console=ttyS0,115200 loglevel=1`
- **SPI-NAND, 7 MTD partitions** (`spi0.0`):
  `boot@mtdblock1 : rootfs@mtdblock2 : overlay@mtdblock3 : bootlogo@mtdblock4 :
  env@mtdblock5 : UDISK@mtdblock6` (+ a 0th).
  - **`bootlogo` = `mtdblock4` @ `0x000000fb0000–0x000000fd0000`** (128 KiB).
    The bootloader paints it (`[DISP] fb_deferred_bootlogo_work`). **`sdvcam`
    also opens `/dev/by-name/bootlogo`** → the boot splash can likely be set
    through the firmware's own path, not only by raw FEL flashing. (Shutdown
    splash is unrelated: just `/shutdown_logo.jpg` in the rootfs — trivial.)
- **Memory carveouts:** CMA 20 MiB @ `0x46000000`; ION 140 MiB @ `256M`; display
  reserve `0x40000` @ `0x42020000`.
- **Watchdog:** `30090a0.watchdog`, timeout **16 s**, `nowayout=0` → fed by
  `sdvcam`; kill it and the unit reboots unless
  `/sys/class/watchdog/watchdog0/switch` is cleared (doc 16).
- **Boot reason** readable at `/sys/devices/platform/soc/pmu0/poweron_reason`.

## 2. Display path (why it's choppy — hardware confirmation)
- **Panel is physically portrait, rotated in software.** dmesg:
  `disp_rot_sw_init: rot-degree=1, frame[1600,600]`, "Image size is 1600 x 600".
  `sdvcam` opens **`/dev/transform`** (the rotation engine) → every frame is
  rotated, extra DRAM traffic on top of CPU UI compositing.
- Engines `sdvcam` drives: **`/dev/disp`** (Display Engine, HW layers),
  **`/dev/fb0`**, **`/dev/g2d`** (2D blit), **`/dev/ion`** (dmabuf),
  **`/dev/cedar_dev`** + **`/dev/googlevp9_dev`** (VE decoders).
- **No GPU, no HDMI** (`dont support hdmi`; `/sys/class/switch/hdmi/state` always
  disconnected). DRAM freq observable at
  `/sys/class/devfreq/sunxi-ddrfreq/cur_freq` → the bandwidth story from doc 12.

## 3. Hardware inventory (from `board.dts`)
| Function | Part / node | Bus / addr | Notes |
|---|---|---|---|
| Touch | Goodix **`gt9xxnew_ts`** | TWI id 1 | `ctp_screen_max = 1600×600` |
| Audio amp | **`da380`** class-D | I²C (twi) | `pa_ctl_level`, `pa_msleep_time`, `gpio-spk`, `spk_en` GPIO/LED |
| Codec | `sunxi-internal-codec` + `sunxi-codec-machine` | — | AIF1/AIF2 routes (benign "Failed to add route" warns) |
| **FM transmitter** | **QN8027** (`/dev/qn8027`) | I²C | second audio-to-car path besides BT |
| Camera 0 (dashcam) | **`gc4653_mipi`** (GC4653, 4 MP) | CCI 0, **0x52**, rear, ISP | MIPI DPHY/CSI |
| Camera 1 (backup) | **`tp9950`** analog decoder | CCI 1 | AHD/TVI/CVBS reversing-cam input |
| Storage | SPI-NAND `spi0.0` (`cid`/`detect`/`hardver` sysfs) + SD/MMC `sdmmc0..2` | — | `/dev/vircard` → `mmcblk0` (appears **late, at mount time** — don't gate boot waits on `[ -e /dev/mmcblk* ]`) |
| Wi-Fi/BT | **RTL8733BS** (fw `/etc/firmware/rtl8733bs`; AP6334/AP6337 alt) | SDIO | `sta_ctrl.sh`/`ap_ctrl.sh`/`p2p_ctrl.sh` |
| Misc | RTC (`rtc0/1`), VE (`ve@01c0e000`), ISE (`ise@01c10000`), msgbox, hwspinlock, CIR (IR), `sunxi_soc_info` | — | |
- I²C/TWI controllers: `twi0..3` + secure `s_twi` (used by PMU/RSB). **No MFi/Apple
  node in the DTS** — the auth chip is driven from userspace (see §5).

## 4. The `sdvcam` monolith
One ~5.6 MB stripped binary owns **UI + media + CarPlay/AirPlay + dashcam + all
peripherals**. There is no separate window manager, media server, or BT daemon at
the UI layer — it is all `sdvcam`.
- **Embedded Lua** (`/usr/lib/lua/loadall.so`, `/tmp/lua_XXXXXX`): all config is
  Lua tables it `dofile`s. Data-driven surface it reads:
  `launcher_view.lua, cast_config.lua, dataflow_config.lua (media graph, 12 KB),
  setting.lua, setting_view.lua, net_config.lua, storage_config.lua,
  voice3a_config.lua, cit_view.lua, build_info.lua, img_config.cfg` — from
  `/usr/share/minigui/res/data/` (the copy `sdvcam` actually reads — see doc 16
  §8a) with `/data/` + `/tmp/data/` as (largely vestigial for some files) aliases.
- **Embedded civetweb HTTP server** with **Digest auth** (`CivetServer`,
  `authHandler`, `WWW-Authenticate: Digest`, `UserAuthenticationDatabase`) +
  **qrcodegen** (the wireless-pairing QR). A real network/control surface — note
  for the phone-home / egress work.
- **Device handles:** `/dev/{disp,fb0,g2d,transform,ion,cedar_dev,googlevp9_dev,
  media0,watchdog,rtc0,i2c-*,input/*,ts,da380,qn8027,by-name/bootlogo,mtd*,
  tc-daemon-fifo,ttyS1,sunxi_soc_info}`.
- **Runtime control = Unix-domain sockets** in `/tmp/event/`:
  `unix.domain` (main bus), **`btssinklink_cmd.domain`** (phone→unit BT audio),
  **`btssourcelink_cmd.domain`** (unit→car BT A2DP **source** — the feature the
  owner needs), `btscrosslink_flow.domain`, `btssourcelink_flow.domain`. Plus
  `/tmp/tclink_cmd.domain` + `/tmp/tclink_data.domain` + `/dev/tc-daemon-fifo`
  for the CarPlay link. **Phone/user switching (doc 14) is driven here.**
- **Debug flag files** (touch to enable logging): `/etc/flag_tclink_log`,
  `/etc/flag_lylink_log`, `/etc/flag_lylink_daemon_log`, `/etc/flag_system_log`,
  `/etc/flag_watchdog`.
- **sysfs pokes:** `sunxi-ddrfreq/cur_freq`, `leds/{bt_en,bt_sink_en,
  bt_source_en,spk_en}/brightness` (GPIO enables — `bt_source_en` arms BT-source
  mode), `sunxi_dump` (register poke, as in S12app QoS), `thermal_zone0/temp`,
  `power_supply/ac/online`, `vm/drop_caches`.
- **Audio DSP scratch:** `/tmp/{aec,agc,ns}_{before,after}`, `/tmp/mic`,
  `/tmp/noise` (echo-cancel / AGC / noise-suppress — the mic/voice path).

## 5. Closed stack — what cannot be rebuilt from source
- **`/usr/lib/eyesee-mpp/`** (Allwinner "eyesee" Media Processing Platform):
  `libtclink.so` (CarPlay/lylink transport), `libtxzEngineUSB.so` (USB/iAP
  engine), `libcdx_{base,common,parser,stream}.so` (CedarX), `libaw_{aac,mp3,
  wav}dec.so`, `libawmd.so`. Plus `/usr/lib/{libuapi.so,libawresample.so}`.
  Packaged as opkg: `eyesee-mpp-{system,middleware,external,awcdr}`, `libuapi`.
- **`lylink` projection framework** + per-unit secrets in **`/etc/lylink/`**:
  `hks_keystore`, `info1.data`, `info2.data`, `deviceInfo.txt`,
  `ext{ention,ernal}_component.dat`. **Keep private** (per-unit identity).
- **MFi auth = userspace**: symbol `tclink_setMfiInfo(int,int)` + `/dev/i2c-%d`
  → `libtclink` talks to the Apple auth coprocessor over I²C directly. No kernel
  driver, nothing in the DTS. Confirms CarPlay cannot be reproduced open-source.
- `sdvcam` itself + `bts_*` BT stack are closed too. ⇒ firmware-rebuild **Tier 2**
  (clean musl rootfs + these binaries carried forward) remains the sweet spot
  (doc 16 §9).

## 6. Dashcam / storage layout
- Records to **`/mnt/extsd/DCIM/{VIDEO,PARK,PHOTO,SOS}`** (PARK = parking mode,
  SOS = emergency-locked clips), thumbnails in `.thumb/`. MP4 muxing via
  `/mnt/extsd/mp4tmp/mov_{stco,stsc,stsz,stts}_muxer_*`. `awcdr` = the car-DVR
  recorder component. ISP/AWB logging gated by `*_log_save_enable.bin` flags and
  `/mnt/extsd/flag_capture`. `/mnt/udisk` is the USB-storage equivalent.

## 7. Wireless projection plumbing
- The unit is the **Wi-Fi AP**; phones join it. DHCP/AP configs:
  `/etc/{udhcpd,airplay_udhcpd,airplay_eve_udhcpd,rtsp_udhcpd,p2p_dhcpd}.conf`,
  `/etc/p2p_wpa.conf`. P2P/STA/AP toggled by the `*_ctrl.sh` scripts in
  `/etc/firmware/`.

## 8. Implications for modification
- **Tunable without touching the binary:** anything in the `.lua`/`.cfg` configs
  (tile *set* AND tile *order/position*, resolutions per cast mode, settings
  defaults, media graph, net). Edit the **`res/data` copy** `sdvcam` actually
  reads (doc 16 §8a).
  - **Tile placement = block order (VERIFIED).** The home grid is **2 columns,
    filled sequentially by block order**: slot1 = top-left, slot2 = top-right,
    slot3 = bottom-left, slot4 = bottom-right. Reordering blocks in
    `launcher_view.lua` moves tiles accordingly (owner-confirmed: file order
    `[settings,carplay,airplay]` → settings TL, carplay TR, airplay BL). An odd
    tile count simply leaves the last slot empty — that's not a "can't reflow"
    limit, just a half-empty final row.
- **Controllable at runtime:** BT sink/source, phone switching, link state — via
  the `/tmp/event/*.domain` sockets (protocol still to be captured).
- **Fixed (needs binary patch or is closed):** the home-grid *geometry* itself
  (column count / slot size), CarPlay internals, MFi, the media/VE codecs.
- **Higher-risk writes:** boot splash = `mtdblock4` (flash; back up first); the
  `/etc/lylink` secrets must never leave the unit.

---
*Method: `strings`/`nm` + DTS/dmesg/cmdline parsing on local copies. busybox on the
unit has **no `head` and no `od`** applet — any `head -c`/`head -1` pipe fails
silently; use builtin `read`+`case` for byte checks.*

---

## 9. Launcher home-screen customization — verified model & limits
Established through ~10 owner-confirmed live reboot tests (2026-12-02). The home
screen is an LVGL layout compiled into `sdvcam`; `launcher_view.lua` (the `res/data`
copy — doc 16 §8a) is a list of tile blocks `{panel, name, enable, icon_path, …}`.

What config CAN control:
- **Visibility = block presence.** Delete a tile's whole `{…}` block to hide it;
  `enable = 0` is a **no-op** for launcher tiles (contrast `setting_view.lua`, where
  `enable = 0` *does* disable a menu entry — different subsystem).
- **Order = fill order.** Tiles fill the grid sequentially in block order.
- **Caption = the localized `name`.** `name` is a key looked up in
  `/usr/share/minigui/res/lang/zh-XX.xml` (`<string name="KEY">text</string>`);
  active language from `setting.lua ["system_language"]` (English = `zh-EN.xml`,
  despite the `zh-` prefix on every file). A **missing** key renders *literally*
  (e.g. `blank_spacer` → "blank spacer"); an **empty** `name`/`" "`/NBSP renders
  the LVGL default placeholder **"Text"** (NBSP also shows a tofu box — font has no
  glyph). To get a blank caption you must add an empty string entry
  (`<string name="ml_blank"></string>`) and use `name = "ml_blank"`.

What config CANNOT control (compiled into the binary):
- **Column count is a function of tile count**, not fixed: 3 tiles → **2 columns**
  (3rd wraps to row 2); 8 tiles → **4 columns × 2 rows**. So few tiles **scatter**
  (wide inter-column spacing on the 1600px panel); you can only force tight packing
  by **padding to 8 blocks**.
- **Bottom-row blank captions can't be cleared.** A top-row blank (`name=ml_blank`,
  `icon_path` → a transparent PNG) renders fully invisible, but **bottom-row** blank
  cells always show "Text" regardless of `name`/`title`/`text` (empty *or* space) —
  the launcher only honors config captions for the first row's blank cells.
- Net result: **"N real tiles packed on one row, no filler labels" is NOT reachable
  by config** — packing needs 8 blocks (→ a 2nd row of "Text" blanks); a clean
  screen needs ≤4 blocks (→ scattered). Both-at-once would need a binary patch to
  the LVGL layout (column count + bottom-row label population). Deferred to Tier-2.

Reusable building blocks (verified working):
- **Transparent spacer icon:** a 64×64 fully-transparent RGBA PNG at
  `res/images/blank.png` (the stock `null.png` is NOT blank — it's a dev
  "missing-image" placeholder that draws a box reading "null"). Use `icon_path`,
  `normal_icon_path`, `high_icon_path = "blank"`.
- **Inert tile:** `panel = "NullPanel"` (a made-up panel name) → tile renders and is
  tappable (blue touch highlight, not suppressible) but has no handler → does
  nothing. Good for spacers.

Final layout left on the owner's unit: `[blank, carplay, airplay, settings]`
(4 blocks) — 3 real tiles, no "Text" junk, scattered (owner accepted this over the
packed-but-"Text" alternative). Pristine 8-tile original stays at
`/data/res_launcher_view.orig` for full revert.

## 10. Wallpaper, overlay budget & more busybox gaps (teammate's findings)
- **Wallpaper feature was gated off:** `setting_view.lua` had the Wallpaper menu
  entry at `enable = 0` → no picker in Settings AND the launcher never painted the
  background (home read black regardless of `bg0` contents). Flipping that one entry
  to `enable = 1` (res-copy edit) restores the Settings→Wallpaper picker
  (left/right + Confirm); active wallpaper tracked by `cur_wallpaper_path` /
  `system_wallpaper_id`; images at `res/images/bg{0,1,2}.jpg`.
- **UI JPEG decoder is picky:** wallpapers must be **baseline, 4:4:4, 1×1 sampling
  (0x11 on all components)**. ffmpeg's default `0x12` (1×2) subsampling renders
  **black**. Re-encode with PIL `subsampling=0`, baseline.
- **512 KB jffs2 `/overlay` is the real constraint.** All 3 wallpapers fit
  (~50–160 KB each; busy images compress worst), but `wallpaper_manager` also
  copying ~310 KB of *stock backups* into the overlay overflows it (hit 99% →
  truncated write). Keep stock backups on the **host**; restore "defaults" from the
  `/squashfs` lowerdir instead.
- **SD mount timing:** `sdvcam` mounts the card itself (udev `10-local.rules` →
  `udev_handler`), so an init-script pre-UI wait on the mount can never succeed
  (every boot burned the full 30 s, `mounted=no`). `/dev` is devtmpfs so
  `/dev/mmcblk0` exists at ~0.8 s; mount it **read-only** early (e.g.
  `/tmp/carpuride_sd`), do work, unmount (`umount -l` fallback), let `sdvcam` mount
  it rw later.
- **More missing busybox applets:** also no `od`, `rmdir`, `cmp`, `mknod` (on top of
  the earlier no-`head` list).
