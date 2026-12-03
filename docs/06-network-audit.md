# 06 — Network endpoint / "phone-home" audit (static)

This is a **static** audit — endpoints extracted from the firmware's scripts,
configs, and binaries. It shows what the firmware *can* contact. It does **not**
yet prove what it *does* contact at runtime; that needs on-device capture
(`netstat`, `logread`, a packet trace), which requires a shell first — see the
"Runtime verification" section.

## Boot-time network surface is small
`inittab` → `rcS boot` starts a short `S*` list (udev, MPP, partitions, `tca`,
`sdvcam`+`tc_daemon`, cron, adbd). Cron's only job is local log rotation. There is
**no auto-updater daemon** in `init.d`, and `/etc/hosts` and `/etc/resolv.conf`
are empty. So network activity is driven by the app (`sdvcam`) and the
cast/mirroring stack, not by background services.

## Endpoints found in firmware

| Endpoint | Found in | Classification | Notes |
| --- | --- | --- | --- |
| `v.triplecam.cn/tclink` | `usr/lib/eyesee-mpp/libtccast.so` | 🔴 phone-home candidate | The `tclink` wireless-projection ("cast") link service. Prime suspect for brokering the phone↔unit connection via a Chinese server. |
| `www.6zhentan.com/app/d0001/index.html` | `usr/bin/sdvcam` | 🔴 investigate | Embedded in the core app binary. Purpose unconfirmed (possibly an app/QR landing page). |
| `ntp5.aliyun.com` | `etc/init.d/ntpd` | 🟡 time sync | Alibaba NTP. Benign function, but a Chinese endpoint; trivially swapped to `pool.ntp.org`. |
| `httpbin.org/delay`, `httpbin.org/drip`, `www.apple.com` | `usr/lib/eyesee-mpp/libCoreUtils.so` | 🟡 connectivity probe | Classic "am I online / captive portal" checks. `httpbin.org` is a public echo service. |
| `10.0.20.1` | `usr/lib/eyesee-mpp/libCoreUtils.so` | 🟢 local | The unit's own AP gateway. |
| `camtree.cc/dl?...evelink` | `usr/share/minigui/res/data/setting.lua` | 🟢 UI link | Companion-app ("evelink") download link, user-tapped (likely a QR in settings). |
| `lamtto.com/pages/customer-service` | `usr/share/minigui/res/data/setting.lua` | 🟢 UI link | Customer-service page, user-tapped. |

Ignored as inert: Adobe XMP namespaces embedded in PNG/JPG assets, W3C RDF/plist
DTD URLs, GNU license URLs, `allwinnertech.com`, `libusb.info`, `lua.org`,
`audiocoding.com` — these are metadata/attribution strings, not network targets.

## Priorities for "stop the phone-home"
1. **`v.triplecam.cn`** (via `libtccast.so` / `tclink`) — understand whether
   wireless CarPlay/AndroidAuto projection *requires* it or merely reports to it.
   If CarPlay works without it, block/redirect it.
2. **`6zhentan.com`** (in `sdvcam`) — determine when/if it's contacted.
3. **`ntp5.aliyun.com`** — repoint to a neutral NTP pool.
4. Connectivity probes (`httpbin.org`, `apple.com`) — harmless but can be
   repointed or disabled for a fully offline appliance.

## Ways to neutralize (once a shell is available)
- **DNS/hosts blackhole:** add the domains to `/etc/hosts` as `127.0.0.1`
  (survives in the writable `overlay`), or run a local resolver that NXDOMAINs them.
- **Firewall:** OpenWrt ships `iptables`; drop outbound to the specific
  hosts/IPs, or default-deny egress and allow only what CarPlay needs.
- **Binary/asset edits:** repoint the Lua UI links; for library endpoints,
  hex-patch or shim `libtccast.so` (requires understanding the projection flow).
- **Rebuild:** bake the changes into the rootfs (doc 04) and reflash via FEL.

## Runtime verification (next step — needs a shell)
With a root shell (UART `root`/`tina`, or ADB after the doc-05 DTB patch):
```sh
logread &                       # watch service logs
netstat -tunp                   # live connections + owning pid
# or capture if tcpdump present / pushable:
tcpdump -n -i any -w /tmp/cap.pcap
```
Exercise wireless CarPlay and the dash-cam while capturing, then confirm which of
the endpoints above actually see traffic. That turns this static list into a
verified allow/deny policy.
