# 25. CarPlay / Android Auto stack: what each projection library is, what it reads, what it waits for

Static, string-level analysis of the `tclink` projection plugins (area 7). It extends
[10](10-debloat-inventory.md) (library inventory and link graph), [14](14-multi-phone.md) and
[16](16-live-unit-adb-findings.md) (keychain/address files on the live unit). Nothing here was run on a unit;
live checks are collected in the final checklist. Secrets are cited by location only.

Confidence tags: **static** (read from the binary or rootfs), **inferred** (reasoned from static evidence),
**needs-runtime** (cannot be settled without a running unit).

## 1. Link graph correction (read this first)

| Claim | Source | Tag |
|---|---|---|
| `libAirPlay`, `libCoreUtils`, `libdns_sd`, `libtcap`, `libtccp`, `libtcauto` and `libtccast` are `DT_NEEDED` by `/usr/bin/tclink`, not `dlopen` plugins | w3 0004 (PT_DYNAMIC of `usr/bin/tclink`), relied on by w6 0001 | static |

This corrects the "runtime-loaded plugins" and "`rm libtcauto.so`/`libtccast.so` is likely safe" wording in
[10](10-debloat-inventory.md) and the `dlopen` note in [13](13-ui-map.md). See "Conflicts for review" for the
exact points. Removing any of these libraries is therefore a loader-failure risk for `tclink`, not a clean cut.

## 2. What each library is

Pedigree was recovered from build-path strings that survive stripping (`__FILE__`/assert strings).

| Shared library | tclink module class | Protocol | Pedigree | Evidence (offset in the library) | Tag |
|---|---|---|---|---|---|
| `libAirPlay.so` | engine, no `tclink::Module*` wrapper seen | AirPlay 2 receiver plus CarPlay control channel | Apple reference source tree `TcLink2/CarplayR14G17/PlatformPOSIX/Sources/` (`AirPlayReceiverPOSIX.c`, `AirPlayReceiverServer.c`, `AirPlayReceiverSession.c`, `AirPlayReceiverSessionScreen.c`, `AirTunesClock.c`, `CarPlayControlClient.c`) | +0x28583, +0x2925b, +0x2aed8, +0x2cfa3, +0x2d486, +0x2d9c1, +0x2df51 | static |
| `libCoreUtils.so` | none (utility layer) | Bonjour browsing, HTTP client/server, MFi SRP pairing, keychain store | Apple AccessorySDK reference source `CarplayR14G17/AccessorySDK/PlatformPOSIX/Support/` (`MFiSAP.c`, `PairingUtils.c`, `SRPUtils.c`, `ChaCha20Poly1305.c`, `KeychainLiteFile.c`, `KeychainUtils.c`, `BonjourBrowser.c`, `HTTPServer.c`, `HTTPClient.c`, `NetworkChangeListener.c`, `TLVUtils.c`, `UUIDUtils.c`) | +0xea237 onward | static |
| `libdns_sd.so` | none | DNS-SD client used by the two above to reach `mdnsd` | Apple standard `dns_sd.h` client | w3 0004 link graph | static |
| `libtcap.so` | `tclink::ModuleAirplay` | generic (non-CarPlay) AirPlay mirroring/audio session control | vendor wrapper (`tclink_modules/tclink_airplay/src/ModuleAirplay.cpp`) around libAirPlay | +0x31a81 | static |
| `libtccp.so` | `tclink::ModuleCarplay` (`N6tclink13ModuleCarplayE`) | wireless CarPlay session glue (AP SSID, BT identity, phone IP lookup) | vendor wrapper (`tclink_modules/tclink_carplay/src/ModuleCarplay.cpp`) | +0x1007ea | static |
| `libtcauto.so` | `tclink::ModuleAuto` / `tclink::AutoApp` | Android Auto (GAL protocol plus wireless discovery) | vendored Google receiver stack under a vendor wrapper (`tclink_auto/src/ModuleAuto.cpp`, `AutoApp.cpp`, `TcTransport.cpp`, `TcpServer.cpp`, `TcpTrans.cpp`) | +0x14fa9b | static |
| `libtccast.so` | `tclink::ModuleCast` | generic screen cast and wired accessory ("CarKit") detection over USB bulk or TCP | vendor's own code (`Accessory.cpp`, `AccessoryManager.cpp`, `Transport.cpp`, `TransportBulk.cpp`, `TransportSocket.cpp`, `Touch.cpp`, `Msg.cpp`, `Service.cpp`, `ModuleCast.cpp`) | +0x190b9, +0x194ee, +0x1959d, +0x1967d, +0x19837, +0x199cc, +0x19bf3, +0x19c94, +0x1aab7 | static |

Android Auto details (`libtcauto.so`, static):

- Receiver endpoints present as `receiver-lib/*.cc`: AudioSource, BluetoothEndpoint, ChannelManager, Controller,
  InputSource, MediaBrowserEndpoint, MediaPlaybackStatusEndpoint, NavigationStatusEndpoint, NotificationEndpoint,
  PhoneStatusEndpoint, RadioEndpoint, SensorSource, SslWrapper, WifiProjectionEndpoint.
- Protobuf messages live in two namespaces. `gal::` (for example `GalVerificationBugReportRequest/Response`,
  `GoogleDiagnosticsBugReportRequest/Response`, `InputReport`) is the Android Auto wire protocol. `wifi_discovery::`
  (`WifiStartRequest/Response`, `WifiInfoRequest/Response`, `WifiVersionRequest/Response`, `WifiConnectStatus`) is
  the wireless-AA handshake. Example symbol: `_ZN14wifi_discovery16WifiStartRequestC1Ev`.
- Reading (inferred, from namespace and file names): this is a genuine, vendored build of Google's receiver
  protocol, not a reimplementation.

Area 8 (TcRPC method/event tables between `tclink` and `sdvcam`, FIFO/socket framing) is covered by w3 0012/0013 and
is not repeated here.

## 3. Files the projection stack reads (paths and formats only)

No file contents that could hold per-unit secrets were opened for this section.

| File | Format | Read by | Purpose | Tag | Evidence |
|---|---|---|---|---|---|
| `/etc/airplay.conf` | unknown, vendor text | `libAirPlay.so` | referenced but absent from this rootfs; AirPlay presumably falls back to compiled-in defaults | static (absence), inferred (fallback) | libAirPlay +0x299f1; rootfs listing |
| `/etc/tclink/carplay.keychain` | Apple `KeychainLiteFile` store (see doc 14 for the observed on-disk form) | `libCoreUtils.so`, used by `libAirPlay.so` and `libtccp.so` | CarPlay long-term pairing identity; location only, value not read here | static | libCoreUtils +0x1049af |
| `/etc/tclink/carplay.address` | small record, not decoded here | same | companion to the keychain; purpose disputed, see conflicts | static (path), unresolved (purpose) | libCoreUtils +0x105782 |
| `/etc/lylink/{deviceInfo.txt, extention_component.dat, external_component.dat, hks_keystore, info1.data, info2.data}` | mixed | legacy `lylinkapp` / `lylink_daemon`, both absent from the image (w3 0003) | dead paths; referenced by `sdvcam` cleanup code and by `tc_daemon` FIFO commands `START-/STOP-IPCLYLINKAPP` and `START-/STOP-LYLINKAPP` (w3 0005). `/etc/lylink/tc.txt` exists at 0 bytes (w1 0015) | static | w3 0003/0005, w1 0015 |
| `/var/run/udhcpd.leases` | busybox `udhcpd` lease text | `libtccp.so` | looked up by MAC to find the IP of the phone on the AP for the control channel (log string "Found mac:%s, item_ip:%s, item_mac:%s."); the file is written by the `udhcpd` that `sdvcam` runs (w3 0019), `tclink` only reads it | static | libtccp +0x1001bc |
| `/etc/flag_tclink_log` | existence-only trigger file | `tclink`, `libtcap.so`, `libtccp.so` | verbose-logging switch for the projection modules; one of four sibling flags covered in area 10 (w6 0007) | static | tclink +0x3dac0; libtcap +0x31c9a; libtccp +0x100777 |
| `/usr/share/minigui/res/data/net_config.lua` | Lua table, `network.wifi` with ssid, bssid, pwd, alg_type, security | `sdvcam` | template or last-known Wi-Fi station settings; all fields empty in this image, consistent with AP-only operation. AP credentials for CarPlay/AA come over RPC (`ITcLinkCmd::apOpen`, w3 0013/0015) | static | file in rootfs |
| `/usr/share/minigui/res/data/cast_config.lua` | Lua table, one entry per protocol | `sdvcam` | virtual screen geometry per protocol (below) | static | file in rootfs |
| `/usr/share/minigui/res/data/img_config.cfg` | flat key=value | `sdvcam` | build identity: board string, patch suffix, git branch, version, datetime, `supportota=1`. No secrets | static | file in rootfs |

### Protocol geometry from `cast_config.lua` (static)

| Protocol | Profiles |
|---|---|
| `carplay` | 2: full-screen 1280x480, half-screen 800x480 |
| `android_auto` | 2 x 1280x720 |
| `hicar`, `carlife`, `mirror`, `airplay` | one entry each (width/height/phy_width/phy_height, `dpi` on some) |

New relative to docs 01-18: the configuration names **HiCar** and **CarLife** (Chinese-market projection
protocols) and a plain **Mirror** mode in addition to CarPlay, Android Auto and AirPlay. Whether any of these is
implemented in the shipped libraries is not established: no HiCar or CarLife library appears in the area 7 list, so
treat them as config entries only (inferred). The `img_config.cfg` patch suffix reads as "CarPlay plus Android Auto,
ARC/wireless" (inferred, interpretation of an abbreviation).

## 4. Startup gate: `ModuleCarplay` needs an AP SSID and a Bluetooth address

`libtccp.so` contains the log strings `ap_ssid_ not set yet!!!` (+0x1006f1) and `bt_local_addr_ not set yet!!!`
(+0x1006bb), next to accessor names `btLocalAddress` (+0x10066a) and `btUUIDsUpdate` (+0x100641), the progress
strings `carplay main>>>>>>` (+0x100692) and `carplay net enable!!!` (+0x1006a5), and a sentinel-looking UUID string
at +0x10071e (a compiled-in placeholder, not a real pairing identifier; value not repeated here).

Reading (inferred): wireless CarPlay does not start until both the AP SSID and the unit's own Bluetooth address have
been supplied to `tclink`, so Bluetooth must be live first. This fits the usual CarPlay wireless flow (Bluetooth
for the trigger, Wi-Fi for the session). The call that delivers `bt_local_addr_` was not found; that needs
disassembly of the `ModuleCarplay` init path or a runtime trace.

Transport context, already documented elsewhere: `tclink` and `sdvcam` talk TcRPC over `/tmp/tclink_{cmd,data}.domain`
with `ITcLinkCmd::apOpen` carrying the AP settings (w3 0012/0013/0015). `tc_daemon` starts the Bluetooth daemon via
the FIFO command `START-IPCBTSAPP` with sink role and `/dev/ttyS1` on the `rtl8733bs` part (w3 0005); the BTS
command/event tables are in w3 0009/0011 and w5 0001-0009.

Troubleshooting hint (inferred, low confidence): if wireless CarPlay will not start while Bluetooth pairing looks
healthy, check the `ap_ssid_` / `bt_local_addr_` gate first. Enabling `/etc/flag_tclink_log` should surface those
messages (needs-runtime).

## 5. Conflicts for review

Both claims are kept; none is resolved here. Detail in `_compiled/conflicts-07.md`.

| # | Topic | Claim A | Claim B |
|---|---|---|---|
| C1 | How the projection libraries load | Doc 10 (and 13): `libAirPlay`, `libtcauto`, `libtccast` are runtime `dlopen` plugins; `libtccp`, `libtcauto`, `libtccast` are `DT_NEEDED` by nothing; `rm libtcauto.so libtccast.so` is likely safe | w3 0004 / w6 0001: all are `DT_NEEDED` by `/usr/bin/tclink` (static, PT_DYNAMIC) |
| C2 | Link parent | Doc 10: `sdvcam` NEEDS `libtclink`, which is the hub | w6 0001 evidence names `/usr/bin/tclink` (the daemon binary) as the NEEDED-er of the plugin libraries. Possibly both true (libtclink for the RPC client side, tclink for the plugins); not checked in area 7 |
| C3 | What `libtccast` is | Docs 06/10: holds `v.triplecam.cn`, described as the "cast/Android-Auto sibling" | w6 0001: `libtccast` is a generic cast and USB accessory module; Android Auto is `libtcauto` |
| C4 | `carplay.address` | Doc 14 / 16: 4 bytes, ASCII 0x10, "not a phone address" (live unit) | w6 0002: "paired-phone address/identity record" (inferred from the name only; contents not read) |
| C5 | Keychain format | Doc 14 / 16: binary property list (`bplist00`) | w6 0002: opaque `KeychainLiteFile` blob. Probably compatible (the store may be serialized as a bplist); not confirmed |

Doc corrections (docs not edited): doc 10 link-graph and cut-candidate sections (C1, C2); doc 13 `libtcauto`
dlopen note (C1); docs 06/10 description of `libtccast` (C3).

## 6. Needs-runtime checklist

- [x] Confirm on a live unit, from `/proc/<pid>/maps` of `tclink`, that `libAirPlay`, `libtccp`, `libtcap`, `libtcauto` and `libtccast` are all mapped at startup (settles C1/C2). — **settled live 2026-12-03, doc 29 §17.1:** all five are mapped in the running `tclink` (2 segments each).
- [ ] Check `readelf -d` of both `/usr/bin/tclink` and `libtclink` to see which one carries the plugin `DT_NEEDED` entries (C2).
- [ ] Boot once with `libtcauto.so` / `libtccast.so` moved aside and record whether `tclink` starts (only after the link graph is confirmed).
- [x] Touch `/etc/flag_tclink_log`, start wireless CarPlay, and capture the `ap_ssid_` / `bt_local_addr_` messages and the order of events. **Done, doc 29 §17.4:** `bt_local_addr_` arrives about 1 s after the `OnRequestBluetoothInfo` callback; the first `startCarplay` loses that race. With the flag set, the hotspot PSK is logged in plaintext.
- [ ] Identify which RPC or FIFO call supplies `bt_local_addr_` to `ModuleCarplay` (disassemble its init path or trace TcRPC). Partly answered, doc 29 §17.4: it is the reply path of `sdvcam`'s `LinkTcV2::OnRequestBluetoothInfo`; the exact TcRPC method is not identified.
- [ ] Confirm whether CarPlay starts when the Bluetooth daemon is stopped or not yet up (tests the gate in section 4).
- [ ] Confirm whether `/etc/airplay.conf` is truly absent at runtime and which defaults AirPlay then uses.
- [ ] Decode the structure (not the values) of `carplay.address` and decide between the doc 14 and w6 0002 descriptions (C4).
- [ ] Confirm that `carplay.keychain` is a bplist-serialized `KeychainLiteFile` store, structure only (C5).
- [ ] Check whether the HiCar, CarLife and Mirror entries in `cast_config.lua` correspond to any working feature or UI tile.
- [ ] Confirm `libtccp` reads `/var/run/udhcpd.leases` by MAC at runtime and handles a missing or stale lease.
