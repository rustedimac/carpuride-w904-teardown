# 12 — Hardware Specifications & Performance Analysis

All data gathered live over the Wi-Fi root shell (`adb connect 192.168.43.1:5555`,
see [doc 11](11-adb-over-wifi.md)) on 2026-12-02, with the unit powered normally
and (for the performance section) an iPhone actively running wireless CarPlay.

---

## 1. Hardware specifications

### Identity / build
| | |
|---|---|
| Product | Carpuride W904 (904-L) |
| Board | `t86pro1_1026-Carpuride-p1` (base `t86pro1_1026`) |
| Firmware patch | `tccdr-1600x600m95_cpapaarc` |
| Build | version `1773928382084`, dated `20260319`, git `0a3ea6545` (branch `public-t86pro1_1026`) |
| OTA | `supportota=1` (OTA enabled in `/data/img_config.cfg`) |

### SoC / CPU
| | |
|---|---|
| SoC | Allwinner **V536** (`sun8iw19p1`) — a camera/DVR-class SoC |
| CPU | **ARMv7 Cortex-A7, dual-core** (`0-1`, both online) |
| Clock | steps 600 / 816 / 912 / **1008 MHz**; hw max = 1008 MHz |
| Governor | **`performance`** — pinned at max 1008 MHz (govs available: ondemand, userspace, powersave, performance) |
| **GPU** | **NONE.** No Mali/PowerVR, no `/dev/mali*`, no GPU devfreq node. All 2D is **software-rendered**. |

### Memory
| | |
|---|---|
| Total RAM | **108,764 kB (~106 MB)** |
| Available under CarPlay | ~57 MB (incl. reclaimable cache) |
| Userspace resident (RSS), all procs | ~37 MB (`sdvcam` 20.9 MB, `tclink` 7.0 MB, `hostapd` 1.2 MB, `mdnsd` 0.85 MB) |
| Swap | none |
| DRAM freq | fixed (no devfreq; set at boot, not runtime-tunable) |

### Display
| | |
|---|---|
| Panel | **1600 × 600**, mode `U:1600x600p-63` |
| Framebuffer | `/dev/fb0`, **32 bpp** |
| Buffering | **single buffer** — `fb0/virtual_size = 1600,600` (equals visible size → no page-flip double buffering) |
| Vsync | `FB_SYNC=1` (vsync-locked; set in `S12app`) |
| Per-frame cost | 1600×600×4 B = **3.84 MB blit per full repaint**, on CPU, over DRAM |

### Input devices (`/proc/bus/input/devices`)
| event | device | role |
|---|---|---|
| event0 | `sunxi-gpadc0` | ADC buttons |
| event1 | `axp2101-powerkey` | power key (PMIC = **AXP2101**) |
| **event2** | **`gt9xxnew_ts`** | **touchscreen (Goodix GT9xx)** |
| event3 | `ltr303als` | ambient-light sensor |
| event4 | `da380` | accelerometer / G-sensor (dashcam impact) |

> Note: `S12app` sets `TSLIB_TSDEVICE=/dev/input/event3` (the ALS), which is the
> *wrong* node for touch — so the app does **not** use tslib for touch; it reads
> `event2` directly. The tslib env is vestigial.

### Media / camera stack
- Allwinner **MPP** ("eyesee-mpp", `LD_LIBRARY_PATH=/usr/lib/eyesee-mpp`).
- **CedarX** codecs — threads `MPP_VDec` (decode, used by CarPlay), `VEncComp_*`
  (H.264 encode, dashcam), `VICaptureThread` / `ViComponentThread` (camera capture),
  `CDX_VRender`, `AEncComp` (audio encode), `MuxerComp`, `RecSink` (file writer).
- ISP present (`isp_thermal_zone`).

### Connectivity
| | |
|---|---|
| Wi-Fi/BT combo | **Realtek RTL8733BS** (`/dev/ttyS1`; `RTW_RECV_THREAD`) |
| Wi-Fi mode | AP (`hostapd` + `udhcpd`); SSID `Carlink-ed52fa`, unit `192.168.43.1`, DHCP `.150–.200` |
| Wi-Fi MAC | `XX:XX:XX:XX:XX:XX` |
| Bluetooth | `bts_daemon is_sink=1` — ⚠ flagged: project needs A2DP **source** (unit→car); revisit this flag |
| Audio codec | `sunxi-internal-codec` (ALSA; `LIBASOUND_THREAD_SAFE=0`) |

### Thermals (idle-ish, under CarPlay)
`cpu 53 °C · ve 57 °C · isp 56 °C · ddr 57 °C` — far from throttling. Not a factor.

### Storage / flash
Flash partitions (from `partitions=` env):
`boot@mtdblock1 : rootfs@mtdblock2 : overlay@mtdblock3 : bootlogo@mtdblock4 : env@mtdblock5 : UDISK@mtdblock6`

- `/` = **overlayfs**: lower `/squashfs` (`/dev/root`, squashfs ro) + upper
  `/overlay/upperdir` (jffs2 rw) + `/overlay/workdir`. **Writes to `/etc` etc.
  copy-up and persist in the jffs2 overlay** — this is how we add boot scripts
  without reflashing (see [doc 11](11-adb-over-wifi.md), `S98usbadb`).
- SD card: vfat, UUID `D6C2-1705`, mounted for dashcam recordings.

### Kernel / userland
`Linux tina 4.9.118 #1 SMP PREEMPT Mon Mar 16 17:35:49 CST 2026 armv7l` ·
Tina Linux (OpenWrt) · **busybox 1.27.2** (no `renice`/`taskset`/`chrt`/`nice`/
`head`/`id`; `ps` takes no options) · **no netfilter/iptables** (egress control
must use hosts/DNS + blackhole routes, see [doc 06](06-network-audit.md)).

---

## 2. Performance analysis — why the UI feels sluggish

**Symptom:** ~0.5 s tap-to-response latency; visibly choppy, sub-30fps graphics.

### Method
Root shell probing of cpufreq/thermal/devfreq; per-thread CPU accounting of the
52-thread `sdvcam` process via `/proc/859/task/*/stat`, including a **before/after
tap test**: baseline snapshot → user taps the UI for ~3 min → second snapshot →
per-thread delta.

### What it is NOT
- **Not a governor/clock problem** — already `performance` @ max 1008 MHz, both cores online.
- **Not thermal** — 53–57 °C, no throttling.
- **Not I/O-bound** — `/proc/stat` `iowait=254` vs `idle=222331` (≈0). Rules out
  slow-flash / XZ-squashfs decompression stalls on screen changes.
- **Not CPU starvation of the UI** — during the tap test the heavy CPU users were
  all the **always-on dashcam pipeline** (`tid 975` ≈14% of a core continuously;
  `RecSink`, `VEncComp`, `AEncComp`, `VICaptureThread`). The **UI threads barely
  moved** (tens of ticks over 3 min). A heavy per-tap software redraw would have
  shown hundreds of ticks on a draw thread; it did not.
- **Not a priority issue we can simply fix** — every `sdvcam` thread is at the
  default **nice 0 / prio 20**; the vendor never prioritized input/UI over
  background recording. But since the UI isn't CPU-starved, `renice`/affinity is
  expected to help little (and busybox lacks those tools anyway).

### What it most likely IS (root causes)
1. **No GPU → software rendering.** Every repaint is the CPU blitting/blending
   3.84 MB over DRAM. This is the hard ceiling on frame rate.
2. **Single, vsync-locked framebuffer** (`FB_SYNC=1`, no page-flip). Draws
   serialize against scan-out → stalls + tearing risk.
3. **Closed-app event loop.** The ~0.5 s latency is dominated by the app
   *waiting* (its own input/animation pacing), not by lack of CPU.
4. **DRAM bandwidth contention.** Software blits compete with the constant
   camera-capture + H.264 encode traffic on one memory controller.

### Boot-time tuning the vendor already applies (`/etc/init.d/S12app`)
- **MBUS DRAM QoS** via `mbus_pmu` hwmon — assigns per-master memory-bus
  priority and a bandwidth limit, then pokes MBUS registers directly:
  ```
  echo "12 3" > port_qos ; echo "0 2" ; echo "2 2" ; echo "4 2" ; echo "11 3"
  echo "12 4096" > port_bwl1
  echo 0x04002398 0x80c00004 > /sys/class/sunxi_dump/write
  echo 0x040023b8 0x80c00004 > /sys/class/sunxi_dump/write
  ```
  (MBUS controller base ≈ `0x04002000`. Ports map to CPU/DE/VE/CSI masters —
  exact map TBD for V536.) This is the one bandwidth lever that exists at runtime.
- VM writeback pacing for recording: `vm.dirty_writeback_centisecs=100`,
  `vm.dirty_expire_centisecs=50`, `vm.overcommit_memory=1`.
- `sdvcam` launched with **no nice/RT priority** and **holds `/dev/watchdog`**
  (so killing it will reboot the unit unless the watchdog is disabled first:
  `echo 0 > /sys/class/watchdog/watchdog0/switch`).

### Tunable levers, ranked (payoff vs risk)
| Lever | How | Payoff | Risk |
|---|---|---|---|
| Lower dashcam record res/fps/bitrate | UI settings | Low–med (frees DRAM/locks) | None, reversible |
| `FB_SYNC=0` + restart app | relaunch `sdvcam` | Low–med (less input latency) | Tearing; app restart drops CarPlay ~15 s. **Reversible.** |
| MBUS QoS retune (favor display/CPU) | `port_qos` writes | Med (bandwidth-bound) | Camera/display glitch if wrong ports. Reboot reverts. |
| DRAM clock up | boot0/dram params | High (blit is bandwidth-bound) | **High** — boot edit, stability/thermal |
| CPU 1008→~1200 MHz | OPP table (DTB/driver) | Low–med (~20%) | Med — heat/stability |

### Honest bottom line
There is **no single runtime switch that makes this snappy**. The sluggishness is
largely **structural** (GPU-less software rendering + single vsync-locked fb +
closed app). The biggest, safest wins belong to the **UI-redesign/rebuild stage**
of the makeover: a lighter theme, smaller/fewer full-screen image repaints,
dirty-rectangle updates, and (if the display stack allows) double-buffering or
DE hardware layers. Runtime pokes (MBUS, FB_SYNC) may give modest smoothing and
are worth A/B-testing, but won't transform it.

---

## 3. Experiment log

### Exp 1 — `FB_SYNC=0` (vsync off) — 2026-12-02: FAILED TO RUN, auto-reverted
Attempted to A/B input latency by killing `sdvcam` and relaunching with
`FB_SYNC=0`. **`sdvcam` is not hot-restartable:** it is a watchdog-feeding
singleton holding exclusive handles on `/dev/fb0`, the MPP/CedarX pipeline, and
`/dev/watchdog`. The relaunched instance could not re-acquire those resources,
never fed the watchdog, and the HW watchdog rebooted the unit (~16 s). No vsync
A/B data obtained. Boot restored stock (`FB_SYNC=1`, governor `performance`,
both cores) and both adb hooks (`S98`/`S99`) re-established USB + Wi-Fi shells.

**Consequences for future experiments:**
- Do not try to hot-restart `sdvcam`; changes that require it must go through a
  **reboot** (edit the overlay copy of the relevant init script, then reboot).
- Before any reboot-tested change that touches `sdvcam`/display, add a safety
  net: an adb hook that runs **before** `S12app` (e.g. `S11adbtcp`) so a recovery
  shell survives a `sdvcam` bootloop. Otherwise the watchdog can reboot before
  `S98`/`S99` (which `sleep` 18/25 s) ever start adbd → bootloop with no shell,
  recoverable only via FEL/SD.
- `FB_SYNC` A/B remains unproven; given the low expected payoff (UI is not
  CPU/bandwidth-starved) it is **deprioritized**.

---

## 4. Refined rendering model (corrects §1–§2) — 2026-12-02, live

Deeper live probing (mbus_pmu counters + `/dev/disp` handle inspection + an
fb0-vs-CPU capture during page slides) **corrects the earlier "software-blit to
/dev/fb0" framing**:

- **`sdvcam` renders through the sunxi Display Engine (`/dev/disp`), not the
  legacy framebuffer.** It holds `/dev/disp` open (two fds) and uses DE **hardware
  layers**; `/dev/fb0` stays static even while the UI animates. There are 8 fb
  nodes (`fb0`–`fb7`) exposed by the DE. (So any "measure the UI via `/dev/fb0`"
  approach is blind — the UI surface is a DE layer buffer, reachable only via the
  disp ioctl / the right `fbN`.)
- **Three distinct paths, three behaviors:**
  | Path | Filled by | Observed |
  |---|---|---|
  | Camera preview | DE **video layer**, ISP/VE **hardware** | smooth (no CPU) |
  | Static menus | DE **UI layer**, CPU draws once | cheap at rest |
  | **Page-slide transition** | CPU **software-composites every frame** into the UI-layer buffer | **84% CPU + heavy DRAM** → the main choppiness |
- **The machine is DRAM-bandwidth-bound, not CPU-clock-bound.** `mbus_pmu` shows
  the big memory consumers are hardware DMA engines — **ISP (camera)**, **DE
  (scan-out)**, **VE** — and `port_bw_satu` trips on several masters at once
  (genuine bus contention). The **always-on dashcam ISP** is a large constant
  consumer even while its CPU threads are idle (hardware does the work).
- **Two symptoms, two mechanisms (measured):**
  - *Tap latency on static screens* → UI threads near-idle on a tap → the app is
    **waiting** (event-loop/animation pacing). Not CPU-bound; only binary-patchable.
  - *Page-slide choppiness* → **84% CPU** during the slide → genuinely CPU-bound
    software compositing of a full-screen animation. **Improvable by UI design.**
- **Wi-Fi is on 5 GHz (hostapd `channel=36, hw_mode=a`)** — the good band for
  CarPlay; the stale `/etc/hostapd.conf` (ch6/g) is not the running config. RF
  link is likely not the bottleneck (no `iw` tool to read RSSI/PHY rate).

### Actionable conclusions
1. **Biggest controllable win:** in the UI makeover, **eliminate or shrink
   full-screen slide transitions** (instant page switch, or animate only a small
   region). That deletes the 84% CPU spike that causes the worst choppiness.
2. **Shared-bus relief:** lowering the dashcam record resolution/fps cuts ISP/VE
   DRAM draw and should ease *everything* (A/B pending). Or an **MBUS QoS retune**
   giving DE/CPU priority over ISP (reversible on reboot) — needs the V536
   master→engine index map first.
3. **Tap latency** is effectively fixed unless `sdvcam` is binary-patched.
