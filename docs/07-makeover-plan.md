# 07 — Firmware makeover plan (spec)

Goal: turn the stock W904 firmware into a lean, good-looking, privacy-respecting
appliance, while preserving how the unit is actually used. This is the working
spec for the rebuild; it's a plan, not a finished result.

## How the device is actually used (functional requirements)
These define "must still work" — nothing below may regress.

- **Wireless Apple CarPlay** from an iPhone to the unit (primary function).
- **Bluetooth as an audio *source* to the car stereo (A2DP source).** The unit
  sends its audio **out** over Bluetooth to the car speakers. Full path:

  ```
  iPhone  --(wireless CarPlay)-->  unit  --(Bluetooth A2DP)-->  car audio
  ```

- **Dashcam** recording — keep it.

### Essential components (must survive)
Wi-Fi (CarPlay transport) · wireless CarPlay projection · Bluetooth A2DP-source
stack (`bts_daemon` etc.) · the audio pipeline · camera/dashcam + the Allwinner
**MPP** media stack · whatever `sdvcam` genuinely needs for the above.

### Candidates to remove (only if not entangled with the essentials)
Android Auto · extra casting/projection modes · telemetry/analytics · unused UI
screens · bundled sample media · unused locales · dead assets.

## Goals

### 1. Rebuild / decouple (aspiration, with a caveat)
Prefer running CarPlay + dashcam as **decoupled components on a minimal
Tina/OpenWrt base**, rather than leaving them welded to the vendor launcher and
telemetry — so the result doesn't depend on vendor cruft.

> Reality check: `sdvcam`, the CarPlay/projection libs (`libtccast.so`, `tclink`),
> and the Bluetooth stack are **closed vendor binaries** tied to the Allwinner MPP
> media framework. A full from-scratch reimplementation of those is almost
> certainly out of scope. The realistic target is a **clean, minimal rootfs that
> carries only the essential vendor binaries plus their true runtime
> dependencies** — everything else stripped. Each component should be assessed for
> what it actually needs; fall back to subtractive debloat where a clean rebuild
> isn't viable.

### 2. Kill phone-home / telemetry
See [06-network-audit.md](06-network-audit.md). Endpoints to verify and
neutralize: `v.triplecam.cn/tclink`, `www.6zhentan.com`, `ntp5.aliyun.com`, and
the `httpbin.org` / `apple.com` connectivity probes.

> Caution: `v.triplecam.cn` (via `libtccast.so`/`tclink`) may sit on the wireless
> CarPlay/Android Auto **handshake** path. Confirm CarPlay still connects with it
> blocked **before** baking the block in.

Layered approach, lowest risk first:
1. Hosts/DNS blackhole of the unwanted domains. Note: the rootfs image ships
   **no** `/etc/hosts` or `/etc/resolv.conf` — confirm how name resolution is
   set up at runtime before choosing where to persist this (writable `overlay`).
2. **Blackhole/reject routes** for resolved IPs (`ip route add blackhole …` or
   busybox `route add -host … reject`). This replaces the originally planned
   iptables policy: the stock kernel has **no netfilter at all** (no
   `ip_tables`/`nf_conntrack`/`nf_tables`, no modules, no `iptables` binary —
   see [08](08-adb-without-uart.md)), so iptables is impossible without a
   kernel rebuild. Plain routing needs no netfilter.
3. Binary/asset repoint or shim where a library hard-codes an endpoint.
4. Bake the final policy into the rebuilt rootfs.

### 3. UI makeover
The stock UI and the boot/shutdown splash look bad; redesign them into something
clean and cohesive.
- **UI:** MiniGUI — image assets in `/usr/share/minigui/res/images/`
  (`bg0.jpg`/`bg1.jpg`/`bg2.jpg`, `home.png`, `cast_assistive_*.png`, …), layout/
  config in `/usr/share/minigui/res/data/setting.lua`. Restyle by replacing assets
  and tuning the Lua where needed.
- **Boot splash:** the `bootlogo` flash partition (`0xFB0000`, `0x20000` bytes).
- **Shutdown logo:** `shutdown_logo.jpg` (relocated to `/etc/` by `S12app`).
- **Display:** 1600 × 600. Design all assets to that.

## Staged execution plan
Each stage ends in a testable state; **no device flash write without explicit
per-write approval, and never without the verified backup present.**

1. **Shell + runtime capture.** Get root (UART `root`/`tina`, or enable ADB via
   the `usb_port_type` DTB patch — the DTB lives in a checksummed TOC1 package,
   so use `scripts/patch_usb_mode.py`; see [08](08-adb-without-uart.md)). Capture
   live traffic while exercising CarPlay + BT-to-car + dashcam, to confirm real
   endpoints and real dependencies. The device has **no** `tcpdump`/`netstat`/
   `ss`/`logread`: read `/proc/net/{tcp,udp,route,arp}` directly, run static
   armv7 tools from the SD card out of `/tmp` (no flash write), and capture
   WAN traffic on the Mac by making it the unit's upstream (macOS Internet
   Sharing → Wireshark on `bridge100`). Chosen route on this unit: ADB in
   `device` mode (the port only ever sees USB-C power; host mode is unused).
2. **Inventory + keep/cut classification** against the requirements above. Flag
   anything whose removal risks boot or the CarPlay/BT/dashcam paths.
3. **Phone-home neutralization** (hosts/DNS + blackhole routes first), re-verify
   CarPlay.
4. **UI + splash redesign** at 1600×600.
5. **Rebuild + reflash.** Repack rootfs as XZ SquashFS (block size 262144),
   **re-apply the vendor 32-byte superblock permutation** (see
   [04](04-squashfs-unpack.md)), keep size ≤ 11.69 MB, reflash via FEL, verify
   against backup, one partition at a time, test after each change.

## Rollback
At every step the fallback is a full FEL re-flash of the verified backup
(`stock_backup_*.bin`) — see [02-fel-backup.md](02-fel-backup.md) (the same FEL
access that reads the flash can write it). Keep that backup present and verified
throughout.

## Status
- [x] Backup, rootfs extraction, fingerprint, credentials, network static audit
- [x] Offline deep-dissection (boot splash, OTA/SD-update, DRM, repack) — see [09](09-deep-dissection.md)
- [x] Custom boot splash generated + flashed via FEL (verified) — see [../ui/](../ui/)
- [ ] Runtime traffic capture
- [ ] Component keep/cut inventory
- [ ] Phone-home neutralization (verified against CarPlay)
- [~] UI redesign — **staged config edits ready** in [`../makeover/apply.sh`](../makeover/)
      (CarPlay-only home screen, mic tuning, record bitrate); assets/reskin still open
- [ ] Rebuilt rootfs flashed + validated

> Staged, reversible edits (apply onto the repack rootfs): see
> [`makeover/`](../makeover/) — hides Android Auto/Mirror/RTSP tiles
> ([13](13-ui-map.md)), tunes the hidden `voice3a`/`dataflow` params
> ([17](17-hidden-features.md)). Validated apply→revert; no binary changes.

> **Corrections from [09](09-deep-dissection.md):** (1) `iptables` is **not**
> available (no netfilter in-kernel) — use `/etc/hosts` + routes instead of the
> firewall option above. (2) A **signature-free IMAGEWTY SD-update path** exists
> (`sdvcam` sprite updater) that may allow FEL-free deployment — preferred over
> FEL reflash once its trigger/version gate are confirmed.
