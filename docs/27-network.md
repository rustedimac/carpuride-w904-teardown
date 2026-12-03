# 27 — Network: SoftAP generation, DHCP/mode matrix, mDNS, URL inventory (static)

Extends [06](06-network-audit.md), [09](09-deep-dissection.md) §4, [12](12-hardware-and-performance.md) and
[14](14-multi-phone.md). All items are from static analysis of the extracted rootfs and the `sdvcam` /
`tclink` plugin libraries unless tagged otherwise. Evidence addresses are `sdvcam` virtual addresses
(function entries) or string-table file offsets. No credential values, SSIDs or full MACs are reproduced;
only the **location** of each is given.

Confidence tags: **static** (read directly from the image), **inferred** (reasoned from names/arguments),
**needs-runtime** (cannot be settled offline).

## 1. How `sdvcam` builds the hotspot

| Claim | Confidence | Evidence |
| --- | --- | --- |
| `SoftApController::EnableSoftApStoneCfg` writes `/var/run/hostapd/hostapd.conf` (tmpfs) from one format string: ssid, `interface=wlan0`, `ctrl_interface=/var/run/hostapd`, channel, `auth_algs=3`, `wpa=2`, passphrase, `driver=nl80211`, `ieee80211n=1`, `hw_mode=a` (5 GHz), `max_num_sta`, `venue_type=1`, then one free-form `%s` line from the caller's struct (+0x68). AirPlay mode passes a `vendor_elements=` line there. | static. **Note (doc 29 §8):** the live file has more keys than this list (e.g. `wpa_key_mgmt`, `rsn_pairwise`, `ignore_broadcast_ssid`, 802.11u interworking keys). | `EnableSoftApStoneCfg` 0xe5944; string `/var/run/hostapd/hostapd.conf` at +0x4094f4 |
| The file is written **only if it does not already exist** (`access(...) != 0`); an existing file is used as-is. | static | 0xe5944 |
| `wifi_ap_start_with_stone_cfg` sets FD_CLOEXEC on all fds, runs `/usr/sbin/hostapd -B /var/run/hostapd/hostapd.conf &` via `system()`, then waits up to 50 x 200 ms for the control socket `/var/run/hostapd/wlan0`. | static | 0x1fab08 (`wifi_ap.c`); string `/usr/sbin/hostapd -B %s &` +0x455845 |
| `sdvcam` is the sole owner of the Wi-Fi AP stack: it loads the driver via `etc/firmware/{ap,sta,p2p}_ctrl.sh`, then itself `system()`-execs `hostapd` and `udhcpd` with a config path it chooses per mode (`/usr/sbin/udhcpd %s` +0x40a83c). `hostapd`/`udhcpd` read no config sdvcam does not pass explicitly. | static | strings listed; driver side is outside this doc |
| `wpa_supplicant` (`-Dnl80211 -i%s -c%s`) is only used for STA/P2P; its runtime config is `/var/run/wpa_supplicant/wpa.conf` (ctrl_interface only). Wi-Fi credential fields in `net_config.lua` are empty in this image. | static | string +0x454ae8 |

### Per-mode selection (`CastPresenter::SwitchNet`, 0x6e6d0)

| Mode | SSID setting key (location only) | DHCP config | Gateway | Confidence |
| --- | --- | --- | --- | --- |
| NET_AP (CarPlay / "CARLINK") | `wifiap_carlink_ssid` (base key `wifiap_carlink_base_ssid`) | `/etc/udhcpd.conf` | 192.168.43.1 | static |
| NET_AP_AIRPLAY | `wifiap_airplay_ssid` / `wifiap_evelink_apple_ssid` | `/etc/airplay_udhcpd.conf` / `/etc/airplay_eve_udhcpd.conf` | 192.168.10.1 / 192.168.8.1 | static |
| NET_AP_RTSP | `wifiap_rtsp_ssid`; passphrase key `wifiap_rtsp_pwd` | `/etc/rtsp_udhcpd.conf` | 192.168.10.1 | static |
| NET_P2P | `wifip2p_evelink_ssid` | `/etc/p2p_wpa.conf` (+ `/etc/p2p_dhcpd.conf`) | not fixed | static |

- SSID keys live in the settings Lua (`setting.lua` / `cast_config.lua`, read by the cast config reader at
  0x72bcc); `softap_channel` comes from the same place. (static)
- For the CarPlay, AirPlay and evelink modes the passphrase argument is a **string literal compiled into
  `sdvcam`**: **`12345678`**, identical on every unit, not a per-unit setting and not user-changeable. Only RTSP
  reads a passphrase key, and its stock default is the same `12345678`. Confirmed in `CastPresenter::SwitchNet`
  (0x6e6d0), which assigns the literal on every soft-AP path, and live (doc 29 §19). (**static + live**)
- The phone learns the credentials over iAP2 (doc 14), so the user never types them.

### DHCP templates on disk

| File | Pool (/24) | Used for | Confidence |
| --- | --- | --- | --- |
| `/etc/udhcpd.conf` | 192.168.43.150–.200 | default hotspot; live capture shows `wlan0` at 192.168.43.1 | static (+live diag capture) |
| `/etc/airplay_udhcpd.conf` | 192.168.10.150–.200 | AirPlay AP mode | static / inferred for use |
| `/etc/airplay_eve_udhcpd.conf` | 192.168.8.150–.200 | "eve" AirPlay variant | static; selector needs-runtime |
| `/etc/rtsp_udhcpd.conf` | 192.168.10.100–.254 | RTSP screen-mirroring mode (otherwise the untouched busybox sample) | static |
| `/etc/p2p_wpa.conf`, `/etc/p2p_dhcpd.conf` | 192.168.10.100–.254 | Wi-Fi Direct; **not files in the image**, generated at runtime from templates embedded in `sdvcam` (strings +0x4076cc, +0x4076e2.., +0x407897, +0x4078be/+0x4078dd), `p2p_go_intent=15`, `device_type=10-0050F204-5` | static |
| `/etc/dnsmasq.conf` | 192.168.1.102–.200, `port=0` | **nothing**: no reference in `sdvcam`/`tclink`/`tc_daemon`/scripts and no `dnsmasq` binary in the image; vestigial template | static (absence of reference) |

String evidence for the per-mode paths: `/etc/udhcpd.conf` +0x400f1f, `/etc/airplay_eve_udhcpd.conf` +0x400f94,
`/etc/airplay_udhcpd.conf` +0x400fcb, `/etc/rtsp_udhcpd.conf` +0x401040 (all `sdvcam`).

Live corroboration: `diag/w904diag-20261202-0921/ifconfig.txt` shows `wlan0` at 192.168.43.1 (HWaddr masked
xx:xx:..:99; the unmasked value is in that capture on disk, so mind that when sharing it). That matches the
default pool, so the unit was in plain-hotspot mode. Listener detail (7000, 4334, 5037, 5555, 5353) is
covered in the earlier network/listener docs.

### Consequences

- **Hook for doc 14's "kick the non-selected phone" idea (inferred, untested):** a self-written
  `/var/run/hostapd/hostapd.conf` (with `macaddr_acl` / `deny_mac_file`) created **before** `sdvcam` starts the
  AP will not be overwritten. It is tmpfs, so it must be recreated every boot (an early `S*` script), and it
  must reproduce SSID and passphrase exactly or phones cannot join.
- **Security note (inferred):** for those modes the hotspot key is effectively a fixed vendor default and the
  kernel has no netfilter (doc 09), so anyone in range who knows it can join. Weigh this before exposing
  debug services.
- `/etc/hostapd.conf` (hw_mode=g, channel 6, `max_num_sta=8`) is an on-disk template; whether `sdvcam` runs
  it is disputed, see Conflicts for review, item 1.

## 2. mDNS / Bonjour

`/usr/bin/mdnsd` is an unmodified Apple mDNSResponder (static). There is no `/etc/mdnsd*` config file.
`tclink` starts it and restarts it with `system("killall -9 mdnsd; sleep 1; mdnsd &")` through
`libtcap.so`/`libtccp.so`; registrations arrive over the UNIX socket `/var/run/mdnsd` via `libdns_sd.so`.
(static; lifecycle cited from the tclink/mdnsd findings of the process-lifecycle area.)

| Service type | Found in (string offset) | Meaning | Confidence |
| --- | --- | --- | --- |
| `_airplay._tcp` | libAirPlay +0x654, libtcap +0x763, libCoreUtils | AirPlay 2 receiver | static |
| `_carplay-ctrl._tcp` | libAirPlay +0x1309 | CarPlay control channel | static |
| `_raop._tcp` | libtcap +0x756, libCoreUtils +0x1541/+0x1621 | audio-only AirPlay | static |
| `_airport._tcp`, `_http._tcp` | libCoreUtils +0x1463, +0x1465 | present in shared Apple SDK code; no evidence they are registered | inferred (likely dead) |
| `_mfi-config._tcp`, `_hap._tcp` | libCoreUtils +0x1562, +0x1565 | MFi config / HomeKit types from the shared AccessorySDK; HomeKit is not a feature of this unit | inferred (likely dead) |

Other strings: `_keepalive._dns-sd._udp.local` (libdns_sd +0x162), `.local` (mdnsd +0x381), `_dns-sd._udp`
(mdnsd +0x573), `_dns-update._udp` (mdnsd +0x720): stock mDNSResponder. No vendor-specific type and no
`_googlecast._tcp`; Android Auto uses its own `wifi_discovery` handshake, not mDNS. (static)
A `_hap._tcp` sighting on a LAN should not be mistaken for a HomeKit device.

**UDP 3721 (DebugIPC) [static + live, doc 29 §15.2].** Besides mDNS, `tclink` runs Apple CoreUtils' DebugIPC agent
(`libAirPlay` -> `DebugIPC_EnsureInitialized`). It listens on UDP 3721, bound to `0.0.0.0`, and joins multicast
232.5.15.73. Despite the 0.0.0.0 bind it accepts **loopback only**: the read handler drops datagrams that did not
arrive on the loopback interface, so hotspot clients cannot use it.

## 3. Hostname / URL inventory

| String | Holder (offset) | What it does | Confidence |
| --- | --- | --- | --- |
| `https://www.6zhentan.com/app/d0001/index.html` | `sdvcam` +0x469940 (sole reference at 0x2e8c90) | Shown to the user as a **QR code** in the RTSP / Wi-Fi-video link hint (`CastPanel::UpdateLinkHint` 0x2e8a20, `active_mode == 8`); passed via 0x2e2d58 to `lv_qrcode_update` 0x3a8cc0 (LVGL 8 `lv_qrcode.c`). No socket, HTTP or DNS call uses it, so the **unit never fetches it**; only a scanning phone would. Sits among `wireless_rtspapp_link_faq_hint` / `airplay_step_hint` strings. | static |
| `https://v.triplecam.cn/tclink` | `libtccast.so` +0x1914a | Next to `CarKit`, `CamTree`, `CarKit Application`, `download_url` and libusb hotplug strings: accessory-descriptor metadata offered to a USB-attached phone so it can be prompted to install the companion app. Reported passively, not dialed by the firmware. | inferred |
| `www.allwinnertech.com` | `/etc/device_info` (`DEVICE_MANUFACTURER_URL`) | SoC-vendor boilerplate | static |
| apple.com / httpbin.org / `bj.apple.com:80` / loopback and example IP literals | `libCoreUtils.so` +0x1032dd.., +0x10333c, +0x1077a9 | Apple `HTTPClientTest` / assert fixtures shipped in the release SDK build; never dialed | static (fixtures), purpose inferred |
| URL-parser vectors (ftp/http URLs with dummy userinfo, mailto, urn, ics.uci.edu) | `libCoreUtils.so` +0x1133bb, +0x1134ac, +0x11390a, +0x113b4b | RFC 3986 self-test vectors. The dummy userinfo is a test fixture, **not** a leaked credential. | static |
| `mydomain.com` | `sdvcam` +0x472ca4, among option names `cgi_pattern` +0x472c2a, `authentication_domain` +0x472c8e, `ssi_pattern`, `put_delete_auth_file`, `access_log_file` | Unconfigured default value of an embedded CivetWeb/Mongoose-style httpd option set; not a contacted host | static / inferred |
| a developer e-mail address (redacted) | `sdvcam` +0x43937c | copyright/about string, not a network destination | static |

### No network OTA endpoint

No update-server hostname exists in `sdvcam`, the only component with upgrade logic. The OTA-related strings
(`"ota":"` in the local device-info blob, `supportota=1` in `img_config.cfg`, `UpgradeManager.cpp`,
`tc_upgrade.cfg`, `ParseImgCfg`, `LoadImageCfg`, Allwinner `IMAGEWTY`/sprite strings) all point at
`/mnt/extsd` and `/mnt/udisk` with `opendir`/`.img` scanning and no socket code nearby. Updates are
sideload-only. (static; absence-of-evidence, strings only)

### Embedded local HTTP server

`sdvcam` embeds the vendor class `EyeseeLinux::HttpServer` (`DownloadHandler` vtable +0x378a9,
`GetDeviceInfoHandler` +0x33c3d, `SetDeviceInfoHandler` +0x35852, `initSocketServer`). It looks like a local
control/status API for a companion app on the unit's own AP, not an outbound client. Whether it binds a port
in the stock config is unknown: the existing diag TCP capture shows only 7000/4334/5037/5555/5353, so it is
probably disabled or conditional. Bound port/path not found in strings. (inferred; port needs-runtime or
needs-disassembly) (Live, no phone connected: no HTTP listener on any web port, doc 29 §4.)

## 4. Corrections to docs 01–18

| Doc | Statement | Correction |
| --- | --- | --- |
| 06 (table row and Priority 2) | `6zhentan.com` is "investigate", "determine when/if it's contacted" | Answered: used only as QR-code content in the RTSP hint (section 3). The unit makes no request. Downgrade from phone-home candidate to UI link. |
| 09 §4 | `www.6zhentan.com` is "referenced from `sdvcam` near the OTA code — an OTA/landing endpoint" | Its neighbours are the cast-hint UI strings, and no OTA server exists anywhere (section 3). It is a landing page behind a QR code, not an OTA endpoint. |
| 06 / 09 | Classification of `v.triplecam.cn` as a phone-home candidate that may sit on the CarPlay handshake | Refinement only (inferred): it reads as passive accessory-descriptor `download_url` data in `libtccast.so`. Re-testing CarPlay while blocking it is still prudent. |
| 14 | `/etc/hostapd.conf` implied as the source of the running AP config ("generated by sdvcam from format strings") | Consistent. Adds the exact generation point and the "write only if absent" hook (section 1). |

## 5. Conflicts for review

1. **Role of `/etc/hostapd.conf`.** One finding says `sdvcam` generates the 5 GHz file from format strings and
   `/etc/hostapd.conf` (hw_mode=g, channel 6) is a stale template that is not what runs (consistent with doc
   12 §4, which saw `channel=36, hw_mode=a` live). The other says `sdvcam` "copies/renders" `/etc/hostapd.conf`
   to `/var/run/hostapd/hostapd.conf`. Both are kept; neither is picked. Check: disassemble the callers of
   0xe5944 for any read of `/etc/hostapd.conf`, or compare the live runtime file to the template.
2. **What `/etc/udhcpd.conf` (192.168.43.x) means.** One finding maps it to NET_AP, the CarPlay/"CARLINK" mode.
   The other calls it the default/generic hotspot mode "for Android Auto / BT-first pairing". Both agree on the
   subnet and on the live capture; they differ on which projection mode owns it.
3. **Purpose of the 6zhentan URL.** One finding: QR code in the RTSP hint, proven by the `lv_qrcode_update`
   call (static). The other: help/FAQ link shown as text or QR, not proven (inferred). Compatible, but kept
   separate. The table above records the static QR claim.

## Needs-runtime checklist

- [x] Read the live `/var/run/hostapd/hostapd.conf` to confirm which value feeds `wpa_passphrase` for each mode. **Settled, doc 29 §19:** the compiled-in vendor default `12345678`. — partly answered, doc 29 §8: file read for the current hotspot mode (keys and non-secret values recorded); the passphrase value was not read or compared.
- [ ] Find the code path that selects `airplay_eve_udhcpd.conf` (192.168.8.x) over `airplay_udhcpd.conf` (192.168.10.x).
- [ ] Confirm whether `/etc/dnsmasq.conf` is truly unreachable (for example a build variant that ships a `dnsmasq` binary).
- [ ] Capture mDNS from another device on your own unit's AP and see which of `_airport`, `_http`, `_mfi-config`, `_hap` are actually registered.
- [x] Check with `netstat`/`ss` while `sdvcam` runs whether `EyeseeLinux::HttpServer` binds a port in the stock config, and which. — **settled live 2026-12-03, doc 29 §4:** it binds no port; nothing listens on 80, 8080 or any other web port (no phone connected).
- [ ] Test the pre-created `/var/run/hostapd/hostapd.conf` (deny list) hook on a spare boot cycle without dropping an active CarPlay session.
- [ ] Settle conflicts 1 and 2 above (config source for hostapd; which mode owns 192.168.43.x). — partly answered, doc 29 §8: the running file is 5 GHz channel 36, not a verbatim copy of the 2.4 GHz template; `wlan0` 192.168.43.1/24 with `udhcpd /etc/udhcpd.conf`; mode ownership not decided.
