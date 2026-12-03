# 10 — Debloat inventory & dependency graph (static)

Built from the extracted rootfs with `objdump -p` (DT_NEEDED closure), `du`, and
string analysis. Goal: separate **what the CarPlay + dash-cam + BT-out appliance
needs** from **what can go**, with honest effort/payoff. Sizes are **uncompressed**;
the partition budget is on the **XZ** image, so real savings are smaller (text/locale
compresses well; PNG/font atlases barely compress). Tags: **[confirmed]** /
**[needs runtime]**.

## Where the space goes (uncompressed)

| Item | Size | Keep? |
| --- | --- | --- |
| `usr/bin/sdvcam` | 5.5 MB | **keep** — the app (dash-cam + CarPlay/AA UI) |
| `lib/modules/.../rtl8733bs.ko` | 2.77 MB | **keep** — the Wi-Fi/BT chip driver (see below) |
| `usr/lib/eyesee-mpp/libtcauto.so` | 1.47 MB | cut candidate — **Android Auto** (entangled, see below) |
| `libcrypto.so.1.1` + `libssl.so.1.1` | 1.78 MB | **keep** — MFi/TLS for CarPlay |
| `usr/share/minigui/res/font/*arialuni*` | 1.6 MB | shrinkable — Arial-Unicode atlas (Latin-only if locales cut) |
| `libtccp.so` | 1.27 MB | **keep** — projection transport |
| `libCoreUtils.so` | 1.16 MB | **keep** — used by CarPlay path |
| `libstdc++` / `libasound` / `wpa_supplicant` / `hostapd` | ~0.7–1 MB each | **keep** |
| `libtxzEngineUSB.so` | 762 KB | **keep (verify)** — NEEDED by `sdvcam` directly |
| `libtccast.so` | 268 KB | cut candidate — cast/mirror path (holds `triplecam.cn`) |

MiniGUI `res/` (≈5 MB): `images` 1.86 MB (171 files), `font` 1.84 MB, `osd` 760 KB,
`lang` 376 KB (12 locales), `audio` 212 KB, `data` 72 KB.

## Dependency graph (the keep-set) **[confirmed]**

```
sdvcam ──(DT_NEEDED)─┬─ libtclink ─(DT_NEEDED)─ libtcrpc, libtclog, libstdc++  KEEP
          │          ├─ libtxzEngineUSB  (CarPlay engine; + local `txz` key)   KEEP/verify
          │          ├─ libcdx_* / libawmd / libuapi / libawresample  (MPP)    KEEP
          │          ├─ libasound (ALSA)   liblog/libz/libpng12/libts/libusb   KEEP
          │
          └──(dlopen at RUNTIME — names built dynamically, present only in the
              opkg manifest, NOT linked by any binary; see correction below)
                ├─ libAirPlay  (Apple CarPlay) ─(DT_NEEDED)─ libdns_sd (mDNS)  KEEP
                ├─ libtcauto   (Android Auto)                            CUT candidate
                └─ libtccast   (cast/mirror; holds triplecam.cn)         CUT candidate
bts_daemon ── libasound        (Bluetooth A2DP-source → car audio)             KEEP
mdnsd / tca / tc_daemon        (mDNS / local DRM / launcher)                    KEEP
```

> Earlier revisions drew `libAirPlay`/`libtcauto`/`libtccast` as children of
> `libtclink`. That was wrong — see the corrected entanglement note below.

### The AA/cast libs are dlopen plugins, not hard links **[confirmed by objdump]**
Corrected from an earlier claim that `libtclink` **DT_NEEDED**s these. The real
link edges (`objdump -p`) are:

- `sdvcam` NEEDED → `libtclink` (only; of this family)
- `libtclink` NEEDED → `libtcrpc, libtclog, libstdc++, libgcc_s, libc` — **not**
  `libAirPlay`/`libtcauto`/`libtccast`
- `libAirPlay` NEEDED → `libdns_sd` (+ system libs); `libtcauto`, `libtccast`,
  `libtccp` are NEEDED by **nothing**

`sdvcam` has a `dlopen` path and the three `.so` names appear only in the opkg
`.list` manifest (no literal link reference), so **CarPlay (`libAirPlay`),
Android Auto (`libtcauto`) and cast (`libtccast`) are runtime-loaded plugins**.

**Consequence (reversed risk):** deleting `libtcauto`/`libtccast` does **not**
stop `libtclink` loading, `sdvcam` starting, or CarPlay (those are independent
plugins). So the saving is a plain `rm` of the two `.so` files, not a stub/
patchelf exercise. The only open risk is whether `sdvcam` **eagerly** dlopens
them at startup and treats a failed load as fatal — **[needs runtime]** confirm
(boot once with them removed, exercise CarPlay + BT-out). Options, simplest first:

1. **`rm libtcauto.so` + `libtccast.so`** (~1.7 MB): likely safe; boot-test. This
   is the biggest binary win and also drops the `triplecam.cn`-bearing lib.
2. **Config-disable AA** in `setting.lua`: zero risk, zero space (libs stay) —
   use as a belt-and-braces alongside #1, or if #1's boot-test regresses.

## Wi-Fi chip = RTL8733BS — nothing to cut there **[confirmed]**
`/etc/firmware/` ships only `rtl8733bs/`; the `ap63xx` Broadcom branches in
`ap_ctrl.sh` are **dead code** (no `bcmdhd.ko`, no `ap6xxx/` dirs). The one driver
`rtl8733bs.ko` (2.77 MB) is the combo Wi-Fi+BT part — **essential** for the CarPlay
transport and BT-out. (Corrects any "strip unused Wi-Fi blobs" assumption.)

## Phone-home block is likely CarPlay-safe **[needs runtime confirm]**
CarPlay = `libAirPlay + libdns_sd + libCoreUtils + OpenSSL`. `v.triplecam.cn` lives
in `libtccast` (the **cast/Android-Auto** sibling), not the CarPlay handshake path.
So the `/etc/hosts` blackhole from [06](06-network-audit.md) should not break CarPlay
— verify by blocking it and starting CarPlay once a shell is up.

## Kernel modules **[confirmed]**
| Module | Purpose | Keep? |
| --- | --- | --- |
| `rtl8733bs.ko` | Wi-Fi + BT | **keep** |
| `gc4653_mipi.ko`, `vin_*`, `videobuf2-*` | GC4653 front dash-cam capture (V4L2) | **keep** |
| `snd-aloop.ko` | ALSA loopback — likely the CarPlay→BT audio route | **keep** |
| `da380.ko` | audio codec/amp | **keep** |
| `tp9950.ko` | **AHD analog reverse camera** decoder (`AHD_CH1`) | cut only if no backup cam (entangled in `sdvcam`) |
| `ltr303als.ko` | LTR-303 ambient-light sensor (auto-brightness) | keep (or cut if unused) |

## Safe cuts list (ranked by payoff/risk)

| Cut | ~Uncompressed | Risk | Notes |
| --- | --- | --- | --- |
| 11 extra language packs (keep `zh-EN.xml`) | ~345 KB | low | 12 locales ship (EN/DE/ES/FR/IT/JA/KO/PT/RU/TR/TW/CN) |
| 13 Android-Auto / mirror UI images (+ OSD) | ~tens of KB | low | only after AA is config-disabled/stubbed |
| Arial-Unicode font → Latin-only atlas | ~1.5 MB | med | couple with cutting CJK/JA/KO/RU locales; regen LVGL `.bin` |
| Android Auto libs (`libtcauto`+`libtccast`) | ~1.7 MB | low–med | plain **`rm`** (dlopen plugins, not linked — see entanglement); biggest binary win; boot-test once |
| `tp9950.ko` + AHD assets | small | med | only if backup camera never used |

## Bottom line
The vendor image is already fairly tight: the large files are load-bearing. The
honest debloat ceiling is roughly **AA libs (~1.7 MB) + font/locale (~1.8 MB) +
assorted UI** uncompressed — and less after XZ. The highest-value, lowest-risk moves
are **config-disabling Android Auto + cutting extra locales/UI assets**; the binary
AA removal and font slimming are follow-on tasks with a boot test each. None of this
blocks the adbd-over-TCP bring-up (that repack can stay byte-faithful); debloat is a
**later, separate repack cycle** once a shell confirms what's truly unused at runtime.
