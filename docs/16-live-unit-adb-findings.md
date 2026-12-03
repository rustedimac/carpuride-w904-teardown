# 16 — Complete live-unit findings (root ADB session, 2026-12-02)

Everything learned from a **live root shell** on the running W904 this session.
Access method and persistence are in [11](11-adb-over-wifi.md); hardware/perf
summary in [12](12-hardware-and-performance.md) (this branch). This doc is the
exhaustive record, including the parts not yet captured elsewhere. All of it was
read **read-only or via reversible runtime pokes**; the only persistent change
made was adding the `S98usbadb`/`S99diagw904` overlay hooks (adb enablement).

> **Doc-numbering conflict (reconcile at merge):** branch `media-customization`
> (PR #2) has `09,10,11,12-ui-map,13-hidden-features,15-media-customization`;
> this branch (`worktree-adb-dtb-patch`) has `08-adb-without-uart, 09, 10, 11,
> 12-hardware-and-performance`. `09/10/11` overlap (likely divergent content) and
> **`12` is a hard collision** (two different docs). One side must renumber.
> `14-multi-phone` (PR #1) is merged to main.

---

## 1. Access (summary; detail in doc 11)
- Unit is its own Wi-Fi AP `Carlink-ed52fa`, `192.168.43.1`. Root shell:
  `adb connect 192.168.43.1:5555` → **root (Uid 0), unauthenticated**.
- **USB-ADB also live and persistent** (serial `20080411`, `18d1:0002`): both
  transports survive reboot via overlay hooks `S98usbadb` (USB gadget + adbd) and
  `S99diagw904` (TCP adbd). One `adbd` serves both USB-ffs and TCP:5555.
- adb binary on the Mac: `~/Library/Android/sdk/platform-tools/adb`.

## 2. System / OS
- **Kernel:** `Linux 4.9.118 #1 SMP PREEMPT`, built `jenkins@tcsrv` with
  `OpenWrt/Linaro GCC 6.4 (2017.11)`. → **Allwinner Tina Linux (OpenWrt)**.
- **libc:** **musl** — `/lib/ld-musl-armhf.so.1 -> libc.so` (419 KB). Hard-float
  ARM. (Any rebuilt userland must be musl armhf.)
- **Userland:** busybox 1.27.2. Missing applets that bit us repeatedly: no
  `head`, no `od`, `id`, `renice`, `taskset`, `chrt`, `nice`, `strings`, `iw`,
  `command`; `ps` takes no options; `declare` absent. `md5sum`, `sort`, `awk`,
  `dd`, `setsid`, `sleep` present.
  - **Consequence (teammate + us, confirmed twice):** any `head -c N`/`head -1` in
    a pipe fails **silently** — e.g. `head -c4 | grep RIFF` for a WAV magic check,
    or `cmd | head -1`. Use builtin **`read`+`case`** for magic bytes, and
    `sed -n '1{p;q}'` / `sed '…;q'` instead of `| head -1`.
- **No netfilter/iptables** (kernel + binaries absent) — egress control must be
  hosts/DNS + blackhole routes (see [06](06-network-audit.md)).
- **Rootfs = overlayfs:** lower `/squashfs` (`/dev/root`, squashfs ro) + upper
  `/overlay/upperdir` (jffs2 rw) + `/overlay/workdir`. Writes to `/etc`, `/data`
  copy-up and **persist**; an `init.d` file in the overlay **shadows** the
  squashfs copy (this is how the adb hooks persist with no reflash).
- **Flash partitions:** `boot@mtdblock1 : rootfs@mtdblock2 : overlay@mtdblock3 :
  bootlogo@mtdblock4 : env@mtdblock5 : UDISK@mtdblock6`.

## 3. Hardware (full inventory)
- **SoC:** Allwinner **V536** (`sun8iw19p1`), camera/DVR class.
- **CPU:** ARMv7 **Cortex-A7 dual-core**, both online. Freqs 600/816/912/**1008
  MHz** (hw max 1008). Governor **`performance`** → pinned at max. Govs avail:
  ondemand/userspace/powersave/performance.
- **GPU: none** (no Mali/PVR, no GPU devfreq). 2D UI is CPU/DE, not GPU.
- **RAM:** `MemTotal 108,764 kB (~106 MB)`; ~57 MB available under CarPlay;
  userspace RSS ~37 MB (`sdvcam` 20.9, `tclink` 7.0, `hostapd` 1.2, `mdnsd` 0.85).
  No swap. DRAM freq fixed (no devfreq).
- **PMIC:** AXP2101 (`axp2101-powerkey` = event1).
- **Display/panel:** **1600×600**, mode `U:1600x600p-63`, **60.3 Hz** measured
  (display IRQ 310 "dispaly"). `/dev/fb0` 32 bpp, **single buffer**
  (`virtual_size 1600,600`). `FB_SYNC=1` (vsync). fb0–fb7 exist (DE layers).
- **Input:** event0 `sunxi-gpadc0` (ADC keys), event1 `axp2101-powerkey`,
  **event2 `gt9xxnew_ts` (Goodix touch)**, event3 `ltr303als` (ALS), event4
  `da380` (accel/G-sensor). Note: `S12app` sets `TSLIB_TSDEVICE=event3` (the ALS!)
  — wrong node; `sdvcam` reads event2 directly, tslib env is vestigial.
- **Camera/media:** Allwinner MPP (`/usr/lib/eyesee-mpp`), CedarX codecs.
  Loaded modules: `vin_v4l2 vin_io videobuf2_* tp9950 gc4653_mipi` →
  **GC4653 MIPI sensor** (main) + **TP9950** (analog AHD decoder, rear cam),
  plus ISP. Encode = VE (H.264).
- **Wi-Fi/BT:** **Realtek RTL8733BS** (`/dev/ttyS1`). Modules `rtl8733bs`.
  `snd_aloop` (ALSA loopback for audio routing). Audio codec
  `sunxi-internal-codec` (`LIBASOUND_THREAD_SAFE=0`).
- **Thermal:** cpu 53 / ve 57 / isp 56 / ddr 57 °C — no throttling.
- **Storage:** SD = `/dev/vircard` vfat at `/mnt/extsd`, mounted **async via mdev
  hotplug** (`/etc/mdev.conf: mmcblk… → /usr/bin/hotplug.sh`), not fstab.
  - **Timing (teammate):** `/dev/vircard` → `/dev/mmcblk0`, and the `mmcblk0`
    node is created **late, at mount time (~09:30 boot)**, not at early boot. So
    a boot-time wait gated on `[ -e /dev/mmcblk* ]` finds nothing and skips →
    **poll the mountpoint `/mnt/extsd` directly** (teammate bumped S11media's
    wait to 30 s). Relevant to any init hook that needs the SD before it runs.

## 4. Rendering model & performance (detail/corrections in doc 12 §4)
- **`sdvcam` renders through the sunxi Display Engine `/dev/disp`** (holds 2 fds),
  using **hardware layers** — NOT by writing `/dev/fb0` (fb0 stayed static while
  the UI animated). Camera preview = DE **video layer** (ISP/VE hardware → smooth).
  Native UI = DE **UI layer** the CPU composites (software).
- **DRAM-bandwidth-bound, not CPU-clock-bound.** `mbus_pmu` (hwmon0) per-engine
  DRAM usage sample: **ISP 8327** (dashcam, biggest), **DE 6997**, **VE 4389**,
  **CPU 1842**, **CSI 1836**. `port_bw_satu` trips saturation (=4) on several
  masters at once → genuine bus contention. Vendor `S12app` bandwidth-limits
  master 12 to 4096 and sets `port_qos` on masters 0/2/4/11/12 (master→engine map
  for V536 still TBD).
- **`sdvcam` = 52-thread monolith**, all **nice 0 / prio 20** (nothing
  prioritized). Hot thread during use = one "sdvcam" capture/main thread (~14% of
  a core continuously); dashcam pipeline (`VICaptureThread`, `VEncComp`,
  `AEncComp`, `RecSink`, `MuxerComp`) is DMA-heavy but CPU-light.
- **Two symptoms, two mechanisms (measured):**
  - *Tap latency on static screens:* UI threads near-idle on tap → app is
    **waiting** (event-loop pacing). Not CPU-bound. Binary-patch only.
  - *Native page-slide choppiness:* **84% CPU** during a full-screen slide →
    CPU-bound software compositing. Improvable by lighter UI design — *but* user
    says they don't care about the native-settings slide.
- **`sdvcam` feeds `/dev/watchdog`** → it is NOT hot-restartable; kill it and the
  HW watchdog reboots (~16 s) unless `echo 0 > /sys/class/watchdog/watchdog0/switch`
  first. Any change requiring an `sdvcam` restart must go via **reboot**.
- **`S12app` boot tuning:** MBUS QoS pokes (above) + `sunxi_dump` reg writes
  (`0x04002398/0x040023b8 = 0x80c00004`); `vm.dirty_writeback_centisecs=100`,
  `dirty_expire=50`, `overcommit_memory=1`; `FB_SYNC=1`; handles
  `/lylink.lic`→`/etc/lylink/`, `/shutdown_logo.jpg`→`/etc/`; **`if [ -f
  /etc/tc_hook ]; then source /etc/tc_hook; else <launch sdvcam>`** (so creating
  `/etc/tc_hook` SKIPS the stock sdvcam launch → black screen unless the hook
  relaunches it — do NOT use tc_hook for add-ons; use an `S11*` script instead).

### Experiment log
- **Exp 1 — `FB_SYNC=0` live relaunch: FAILED.** `sdvcam` not hot-restartable
  (watchdog + exclusive fb/MPP/`/dev/disp` handles) → watchdog rebooted the unit;
  stock auto-restored (`FB_SYNC=1`). No vsync A/B obtained. Deprioritized (low
  expected payoff; UI not CPU/bandwidth-starved at rest).

## 5. CarPlay streaming analysis (NEW)
Pipeline: iPhone renders+H.264-encodes CarPlay UI → Wi-Fi → unit **VE hardware
decode** → **DE video layer** (dmabuf, not an fb we can read). Touches go
unit→iPhone over the CarPlay control channel.

Measured while using CarPlay:
- **Wi-Fi: 5 GHz, channel 36, hw_mode=a** (running `/var/run/hostapd/hostapd.conf`;
  the `/etc/hostapd.conf` ch6/g is stale). Good band for CarPlay.
- **iPhone station link (live):** PHY **tx/rx = 65 Mbit/s**, **RSSI 55**, AMPDU
  on (size 64, tids 0/1/6). Driver counters: `RX packets dropped by driver 722`,
  `seq < reorder-ctrl 611` (minor reorder churn). Link is healthy.
- **Stream throughput:** ~**7.8 Mbit/s** when actively scrolling a list; ~**5 KB/s**
  idle. CPU during CarPlay ~16–29%; decode is hardware (near-0 CPU).
- **Key finding:** with the user **sliding continuously**, Wi-Fi delivered only
  ~5 KB/s and the decoder stayed idle → **the iPhone was not sending frames for
  the motion**, despite a capable link. So CarPlay choppiness is **not** a
  unit-side bottleneck (link, CPU, decode, bus all had headroom; lowering the
  dashcam to 720p did **not** help).
- **Verdict:** CarPlay smoothness is governed by the **closed `tclink` stack + the
  iPhone + the wireless round-trip**, not by anything tunable on the unit. No
  fps/resolution config file exists (negotiated/compiled). Honest conclusion:
  little room to improve CarPlay on the box itself.

## 6. CarPlay licensing / MFi
- `/etc/lylink/tc.txt` — **0 bytes** (empty). `/lylink.lic` handled by `S12app`.
- `/etc/tclink/` (mode 700): `carplay.keychain` (1033 B, `bplist00` — CarPlay
  pairing records), `carplay.address` (4 B, ASCII `0x10`).
- **Hypothesis:** `0x10` = the I²C address of an **Apple MFi authentication
  coprocessor** (wireless CarPlay needs MFi). If so, CarPlay is a *hardware*
  dependency, not just the `tclink` binary. Unverified (no `i2cdetect`).
- **`/usr/bin/tclink.sh` runs `/mnt/extsd/tclink/tclink` or `/mnt/udisk/...` as
  root if present** (before `/usr/bin/tclink`). Lets us test a modified `tclink`
  from SD/USB with no reflash — and is a code-exec surface (also in doc 14).

## 7. Bluetooth & phone/user switching (live state; see doc 14 for mechanism)
- **Sink role running:** `bts_daemon is_sink=1 rtl8733bs /dev/ttyS1` (phone-facing,
  advertises `CARPURIDE_BT-…`). **Source role (unit→car `BTTX`) is OFF** — no
  daemon, `bluetooth_source_remote_address=""`, source device list empty.
  ⚠ The project's "BT **source** to car stereo" requirement is **not currently
  active** — confirm whether car audio is actually used over BT or via wired out.
- **Reconnect target (`/data/setting.lua`):**
  `bluetooth_sink_remote_address = "…:AA:AA"` (**"Phone A"**),
  `bluetooth_sink_auto_reconnect_60s = 1`. Single slot — last phone wins.
- **Paired phones (`/data/bluetooth_sink_device_list.lua`)** — 3, last 2 octets:
  `…:CC:CC`, `…:BB:BB`, `…:AA:AA` ("Phone A"). `/etc/bts_sink.tlv` = 176 B
  (BTstack keys; link keys are secret — not recorded).
- **Phone-switch Option A (lowest risk, from doc 14):** set
  `bluetooth_sink_remote_address` to the other paired MAC, then **reboot**
  (edit must land right before boot since `sdvcam` rewrites `setting.lua` on
  start). Option B = send `CONNECT`/`DISCONNECT` on the sink FIFO
  `/tmp/event/btssinklink_cmd.domainwrite` (wire format not yet captured — now
  doable live). Avoid `RemoveAllDevice` (wipes all keys).

## 8. UI customization facts (for the media-customization toolkit / PR #2)
- Home tiles are defined in `launcher_view.lua` = 8 blocks, each
  `{panel=..., name="ml_cast_mode_wireless_<x>", enable=1, icon_path=...}`:
  `launcher_carplay, launcher_auto, launcher_airplay, launcher_mirrorlink,
  launcher_wifi_video, launcher_audio_outout, launcher_playback,
  launcher_settings`.

### 8a. VERIFIED tile-hide mechanism (2026-12-02, three live reboot tests)
Owner-approved on-device experiments settled how to add/remove home tiles. The
earlier assumption ("edit `/data/launcher_view.lua`") is **WRONG** — corrected here:

- **`sdvcam` reads the squashfs copy `/usr/share/minigui/res/data/launcher_view.lua`,
  NOT `/data/launcher_view.lua`.** `/data` (and its alias `/tmp/data` → symlink to
  `/data`) is effectively **vestigial** for the tile list.
  - Proof: removed the `android_auto` block from `/data` → edit persisted across
    reboot (confirmed 7 tiles in `/data`, mtime stable = `sdvcam` doesn't rewrite
    it) yet **all 8 tiles still displayed**. Removed the same block from the `res`
    copy (overlay copy-up) → **tile disappeared**.
- **The `enable` flag does NOT control visibility.** Setting `enable = 0` in `/data`
  had zero effect. **Visibility = block PRESENCE**, not the flag. Do not use
  `enable=0` to hide anything.
- **Working method:** overlay-shadow `/usr/share/minigui/res/data/launcher_view.lua`
  (plain write triggers copy-up since `/` is overlayfs) and **delete the entire
  `{ … },` block** for each tile to hide. Match blocks by unique `icon_path` /
  `name`. Reboot to apply (`sdvcam` reads it once at startup; not hot-reloadable).
- **Reflow:** removing blocks reflows the grid cleanly — **no gap/hole/placeholder,
  no crash**. Verified down to 3 tiles (CarPlay + AirPlay + Settings); owner at 7
  tiles: "the bottom row is shifted by one to the left" (= repacked). CarPlay
  streaming unaffected throughout.
- **Revert safely:** do **NOT** `rm` the overlay file — that creates a whiteout that
  hides the squashfs original. Instead keep a pristine copy of the original `res`
  file and restore by **overwriting content**. (On this unit the pristine original
  is stashed at `/data/res_launcher_view.orig`.)
- **busybox `awk` gotcha:** it treats `{` in a regex as an interval operator and
  errors ("Invalid contents of {}"). Use field compares `$1=="{"` / `$1=="},"` to
  detect block boundaries, and a **write guard** (refuse unless the result is
  non-empty and still contains `launcher_settings` + `launcher_carplay`) — an
  unguarded `mv` of empty `awk` output once clobbered the file to 0 bytes.
- `sdvcam` does **not** rewrite `launcher_view.lua` (either copy) at runtime — mtime
  stays at the edit time across boots (contrast `setting.lua`, which it *does*
  rewrite on start — doc 14).
- **`/mnt/extsd` is mounted async via mdev hotplug**, not at a fixed boot step →
  a **bounded wait in `S11media` is correct/necessary**, not superfluous.
- Overlay is the writable surface for assets/config; respect the ~0.5 MB jffs2
  budget.

## 9. Complete firmware rebuild / alternative firmware — feasibility
- **Fully open, from-source, keeping CarPlay: NO.** CarPlay = Apple-proprietary +
  MFi-gated + the licensed closed `tclink`/`libtclink` stack. `sdvcam`,
  `bts_daemon`, `eyesee-mpp` are closed too. Must be carried forward as binaries.
- **Base is reproducible:** Tina Linux (OpenWrt) + musl armhf + V536 BSP
  (`longan`), same toolchain family (GCC 6.4).
- **Realistic tiers:**
  1. **Subtractive debloat** of the stock rootfs + repack squashfs (FEL pipeline
     proven). Keeps everything. Lowest risk.
  2. **Clean minimal rootfs + vendor binaries:** new OpenWrt/Buildroot musl
     userland, reuse stock kernel + `.ko` (rtl8733bs, da380, ltr303als, vin/
     gc4653/tp9950, snd_aloop) + DTB + the closed app stack and its lib closure
     (`sdvcam` ~21 libs, `libtclink`, eyesee-mpp, BTstack) + MFi + keychain. The
     sweet spot for a truly lean, understood firmware. Moderate–high effort.
  3. **Rebuild kernel** from BSP — risky (must preserve out-of-tree touch/panel/
     camera/MBUS drivers).
  4. **Alternative OS (mainline/custom), drop vendor stack** — huge effort, loses
     CarPlay + dashcam ISP. Not worth it.
- **Safety net:** FEL + the verified backup
  (`fel/stock_backup_T86PRO1_M95_20260319.bin`) make all of this recoverable.

## 10. Open questions / next steps
- Verify the MFi `0x10` chip (`i2cdetect`/dmesg).
- Phone-switch: implement Option A (setting.lua swap + reboot) and/or capture the
  sink FIFO wire format (Option B) for an in-place switcher.
- Confirm whether BT **source** (unit→car) is a live requirement; the role is off.
- Full phone-home capture needs the unit given a controlled uplink + a trigger
  (OTA; `supportota=1`) + the Mac sinkhole — path must be re-established (the unit
  has no DNS/default route in normal use → cannot phone home as shipped).
