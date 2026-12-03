# 29 — Live runtime checks (read-only, 2026-12-03)

Docs [19](19-flash-map.md) to [28](28-hidden-debug-features.md) are mostly static and each ends with a needs-runtime
checklist. This doc records one round of **read-only** checks on the live unit (stock firmware plus the owner's overlay
adb hooks, root shell over adb as in [11](11-adb-over-wifi.md) and [16](16-live-unit-adb-findings.md)), and maps the
results back onto those checklists. Nothing was written to the unit: no flag files, no daemon restarts, no re-pairing,
no injected IPC frames. The checks were `ls -l` of device nodes and runtime files, reads of `/proc` and `/sys`, the
`/proc/<pid>/fd` links of the running daemons, `/proc/net/{tcp,tcp6,udp}`, and the unit's logcat ring buffer for the
current boot.

Evidence labels: **[live]** seen directly on the unit; **[live, inferred]** reasoned from a live observation but not
seen directly; **[absence]** something looked for and not found in one sample (a single state of the unit or a single
log buffer), which is weaker than proof that it never happens.

No MAC or Bluetooth address bytes, per-unit SSID suffix, Bluetooth name suffix, phone name, serial number or other
per-unit value appears here. Placeholders such as `XX:XX:XX:XX:XX:XX` and `<phone name>` stand in for them.
**Vendor default credentials (identical on every unit) are published on purpose**, as a security finding (§19).

## 1. Processes and mounts

**Processes of interest [live].** `sdvcam`, `bts_daemon`, `tclink`, `mdnsd`, `hostapd`, `udhcpd` and `adbd` were
running. `adbd` comes from the owner's overlay hooks, not from the stock image (doc [20](20-boot-chain.md) section 9).

**Mounts [live].**

| Mount point | Type | Role |
|---|---|---|
| `/squashfs` | squashfs | read-only base rootfs |
| `/overlay` | jffs2 | writable layer (the `overlay` MBR partition) |
| `/` | overlay | overlayfs of the two above |
| `/tmp`, `/run` | tmpfs | RAM |
| `/mnt/extsd` | vfat | SD card |

This matches the `/etc/preinit` overlay build in doc 20 section 9 step 4 (JFFS2 mounted, no tmpfs fallback in use).

## 2. Watchdog

| Item | Value | Tag |
|---|---|---|
| `/sys/class/watchdog/watchdog0/timeout` | 10 | [live] |
| `state` | active | [live] |
| `status` | 0x8000 (not decoded here) | [live] |
| `bootstatus` | 0 | [live] |
| `timeleft` | **no such attribute** | [live] |
| Holder of `/dev/watchdog` | `sdvcam`, and no other process | [live] |

- The 10 s timeout matches doc [23](23-sdvcam.md) (sdvcam's `WatchDogThread` sets 10 s) and doc
  [21](21-kernel-and-drivers.md) conflict X3 (16 s at kernel probe, 10 s once sdvcam runs).
- No `/etc/flag_watchdog` or `/etc/flag_system_log` exists (section 7), so `sdvcam` should be arming the watchdog
  (doc 23 "The watchdog is optional"), and it does hold `/dev/watchdog`. [live, inferred]
- Doc 21 section 5 lists `timeleft` among the sysfs attributes (from kernel strings). It is not present on the live
  unit. See the corrections table.
- **Still open:** whether the kernel feeds the watchdog before `sdvcam` opens it (doc 20 section 9 step 6). One look at
  the running state cannot answer that.

## 3. IPC endpoints in `/tmp/event`

| Path | Kind and mode | Owner | Held open by | Tag |
|---|---|---|---|---|
| `/tmp/event/btssinklink_cmd.domainread` | named pipe, `prw-r--r--` (**0644**) | root:root | `bts_daemon` and `sdvcam` | [live] |
| `/tmp/event/btssinklink_cmd.domainwrite` | named pipe, `prw-r--r--` (**0644**) | root:root | `bts_daemon` and `sdvcam` | [live] |
| `/tmp/event/unix.domain` | socket, `srwxr-xr-x` | | | [live] |

- Doc [26](26-ipc-protocols.md) section 4 (and its "Agreement" note), and doc [24](24-bts-daemon.md) section 8, give
  the cmd FIFOs as **mode 0666**. Live they are **0644**. That is what `mkfifo(…, 0666)` gives under a umask of 022,
  so the static reading of the call is fine, but the statement about the resulting mode is not. Only root can open
  them for writing. On this unit the daemons run as root, so a root shell can still write frames into
  `…domainread`; an unprivileged process cannot. [live]
- Both FIFOs are held open by both daemons, which fits the service/client pairing in doc 26 section 4. The access mode
  of each fd (which end reads, which writes) was not read, so the direction table there is consistent with, not
  confirmed by, this check. [live]
- `/tmp/event/unix.domain` is a socket, as doc 26 section 3 says (the `udev_handler` to `sdvcam` channel). [live]

## 4. Network listeners

Taken from `/proc/net/tcp`, `/proc/net/tcp6` and `/proc/net/udp`, with each socket inode matched against the
`/proc/<pid>/fd` links. No phone was connected at the time.

| Port | Proto | Process | Note | Tag |
|---|---|---|---|---|
| 5037, 5555 | TCP | `adbd` | from the owner's overlay hooks, not stock | [live] |
| 4334 | TCP | `tclink` | | [live] |
| 7000 | TCP (IPv4 and IPv6) | `tclink` | | [live] |
| 3721 | UDP | `tclink` | Apple CoreUtils DebugIPC agent (multicast 232.5.15.73); bound to all interfaces but accepts loopback only, see §15.2 | [live] |
| 5353, plus one ephemeral port | UDP | `mdnsd` | | [live] |
| 67 | UDP | `udhcpd` | DHCP server | [live] |
| two ephemeral ports | UDP (connected) | not identified | | [live] |

- Port ownership in doc 26 section 1 was inferred from literals (`tclink` for 7000 and 4334, `adbd` for 5037). The
  inode match confirms it.
- **Nothing listens on TCP 24465.** The `sdvcam` TcRPC server of doc 26 section 10 (port literal 90001, truncated to
  24465) is not running in this state. What sets RPC type 1 (doc 23 code `232323`, "Wireless Debug") was not tested.
  [live; absence]
- **No HTTP server.** Nothing listens on 80, 8080 or any other web port, so the embedded `EyeseeLinux::HttpServer`
  (doc [27](27-network.md) section 3) and the civetweb server noted in doc 18 section 4 do not bind a port in the stock
  configuration with no phone connected. [live; absence]
- These results are for the no-phone state only. A recheck during an active CarPlay session is still open.

## 5. Device nodes and LED class devices

| Node | Result | Tag |
|---|---|---|
| `/dev/transform` | **does not exist** | [live] |
| `/dev/googlevp9_dev` | **does not exist** | [live] |
| `/dev/ly_iap` | **does not exist** | [live] |
| `/dev/ts` | char device, major 10 (the misc-device major), minor 53, `crw-------` | [live] |

`/sys/class/leds` holds `ahd_pwr_en`, `aux_en`, `bt_en`, `spk_en`, `vcc_sec2_en` and `wlan_en` [live]. There is no
`bt_sink_en` or `bt_source_en`.

- `/dev/transform` and `/dev/googlevp9_dev` absent: confirms doc 21 section 4 (no kernel driver creates them) and its
  correction C4 of doc 18 section 2. Since the nodes do not exist, `sdvcam` cannot hold either open.
- `/dev/ts` exists with the misc major, which fits doc 21 section 6 ("misc `ts`").
- `bt_sink_en` / `bt_source_en` absent: confirms doc 21 section 12 item 4 and its correction C5 of doc 18 section 4.
- `/dev/ly_iap` absent: doc 21 section 8 gives `ly_iap` as the probable misc name of the `iap` gadget function
  (inferred). No such node exists on the running unit, so the name stays unconfirmed. Whether a node appears once the
  gadget function is instantiated was not tested.

## 6. Hotplug helper

`/proc/sys/kernel/hotplug` is **empty** [live]: no kernel usermode hotplug helper is registered, so `mdev` is not in
use as the hotplug helper at run time. This matches doc [22](22-userspace-inventory.md) (`S000udev` writes an empty
string there after `rcS` set `/sbin/mdev`). Which handler actually mounts SD and USB media (udevd rules or something
else) was not observed directly.

## 7. Flag and debug files

None present [live; absence]: no `/etc/flag_*` file, no `/etc/disable_watchdog`, no `/etc/btstack_hcidump`. The unit
runs the stock branches of `S12app`, `sdvcam` and `bts_daemon` for these switches (doc 28 section 1). Every checklist
item that needs one of these files created is in section 14.

## 8. Wi-Fi access point

**hostapd [live].** Runs as `hostapd -B /var/run/hostapd/hostapd.conf`. The config is generated at boot into
`/var/run/hostapd/hostapd.conf` (387 bytes, mode 0644). The control socket is `/var/run/hostapd/wlan0`
(`srwxrwx---`).

Keys present (the values of `ssid` and `wpa_passphrase` were not recorded): `ssid`, `interface`, `ctrl_interface`,
`channel`, `auth_algs`, `dtim_period`, `wpa`, `wpa_passphrase`, `driver`, `ieee80211n`, `hw_mode`,
`ignore_broadcast_ssid`, `wpa_key_mgmt`, `wpa_pairwise`, `rsn_pairwise`, `max_num_sta`, `wpa_group_rekey`,
`interworking`, `access_network_type`, `internet`, `asra`, `esr`, `uesa`, `venue_group`, `venue_type`.

Recorded values:

| Key | Value | Meaning |
|---|---|---|
| `hw_mode` / `channel` | `a` / `36` | 5 GHz |
| `ieee80211n` | 1 | 802.11n on |
| `wpa` / `wpa_key_mgmt` / `rsn_pairwise` | 2 / `WPA-PSK` / `CCMP` | WPA2-PSK, AES |
| `ignore_broadcast_ssid` | 0 | SSID is broadcast (not hidden) |

- The 802.11u interworking keys (`interworking`, `access_network_type`, `internet`, `asra`, `esr`, `uesa`,
  `venue_group`, `venue_type`) are present. [live]
- Doc 27 section 1 describes the generator's format string as ssid, interface, ctrl_interface, channel, auth_algs, wpa,
  passphrase, driver, ieee80211n, hw_mode, max_num_sta, venue_type, then one free-form line. The live file has more
  keys than that list (`dtim_period`, `ignore_broadcast_ssid`, `wpa_key_mgmt`, `wpa_pairwise`, `rsn_pairwise`,
  `wpa_group_rekey` and the interworking group). Either the format string carries more keys than doc 27 names, or the
  free-form line adds them. Not resolved here.
- Doc 27 conflict 1 (is the running file rendered from `/etc/hostapd.conf`?): the live file is 5 GHz channel 36, while
  that template is `hw_mode=g`, channel 6 (doc 27). So the running file is not a verbatim copy of the template.
  Whether some fields are taken from it was not checked.
- **Security note [live].** The generated file is world-readable (0644), so any local process can read the hotspot
  passphrase. Everything of interest runs as root on this unit, so in practice this adds little, but it matters for
  any added non-root service.
- Where the passphrase value comes from (doc 27 section 1, doc 22 section 8): settled later, §19. It is the
  compiled-in vendor default `12345678`.

**Addressing [live].** `wlan0` is 192.168.43.1/24. DHCP is `udhcpd /etc/udhcpd.conf`, the NET_AP row of doc 27
section 1. Which projection mode "owns" 192.168.43.x (doc 27 conflict 2) is not decided by this.

**Driver procfs [live].** The Wi-Fi driver exposes `/proc/net/rtl8733bs/wlan0/`. Entries seen include `rx_signal`,
`linked_info_dump`, `sta_tp_info`, `trx_info` and `rate_ctl`. Their contents were not recorded, so which one is the
best RSSI / PHY-rate source (doc 21 section 11) is still to be checked with a station associated.

## 9. Bluetooth address source and pairing store

**Firmware directory [live].** There is **no `/lib/firmware/bt/bdaddr` file**. `/lib/firmware/bt/` contains
`rtl8723fs_config` (33 bytes) and `rtl8723fs_fw` (50,940 bytes). The config blob (Realtek format: signature, then
offset/length/data entries) has three entries: offset `0x000c` (16 bytes), `0x008d` (1 byte) and `0x008f` (1 byte).
There is **no BD_ADDR entry (offset `0x0044`)**. This matches the static layout in doc 21 section 12 item 5.

**Address [live].** The address is **serial-derived**, as doc 24 section 3.4 describes (`GetSerialBtAddr`, set with
`hci_set_bd_addr`). It is not the chip eFuse. The local Bluetooth address that `bts_daemon` reports in the log was
compared on the unit with `sunxi_serial` from `/sys/class/sunxi_info/sys_info`, printing only the result. Address
bytes 2-5 equal the first 4 bytes of the serial. The address is also absent from the config blob and does not share
a vendor prefix with the Wi-Fi interface. One detail differs from doc 24: bytes 0-1 are **not zero** on the live
unit, so something fills them with a prefix. That prefix was not traced; a likely candidate is a fixed value in
`bts_daemon` or in Realtek init. Consequence: the BT address is predictable from the SoC serial, and the serial is
readable by any local process.

**Pairing store [live].** `/etc/bts_sink.tlv`: 176 bytes, mode 0644, root:root, held open by `bts_daemon`. Contents
were not read. It sits on the writable overlay (section 1), as docs 19, 22 and 24 say. Its size equals the entry in the
stock dump (doc 19 section 5); equal size says nothing about equal contents. Like `hostapd.conf`, the link-key store
is world-readable.

## 10. I2C and the MFi coprocessor

With no phone session active, **no process held any `/dev/i2c-*` open** [live]. Doc 21 section 9 places the MFi chip
on i2c-2 at `0x10` (inferred from boot-time NACKs) and expects `tclink` to open it. Whether `tclink` or `sdvcam` opens
the bus during a CarPlay session is still open: it needs a look at `/proc/<pid>/fd` while a session is up.
Statically it is `tclink` (via `libtccp` and `libCoreUtils`); `sdvcam` only passes bus and address, see §15.1.

## 11. Bluetooth IPC as seen in the log

All from the unit's logcat ring buffer for the current boot [live]. Addresses and names are replaced by placeholders.

### 11.1 Init sequence from `sdvcam`

1. `IPCBTSLINK_CMD_MANAGER_CONTROL_INIT base_name:Carpuride_BT-, serial_cnt:4`. The Bluetooth name is the base plus a
   4-character suffix (suffix value deliberately not published). The INIT string is mixed case, but the name that is
   set (`IPCBTSLINK_CMD_MANAGER_NAME_CHANGED`) is upper case, `CARPURIDE_BT-` plus the suffix. So the base is
   upper-cased somewhere on the way. This matches doc 26 section 6.1 (cmd 0) and the naming rule in doc 24 section 2.
2. `CONTROL_DISCOVERABLE`.
3. `CONTROL_CONNECT address:XX:XX:XX:XX:XX:XX`: reconnect to the last device.

### 11.2 READY gating confirmed

After `BTS_MANAGER_READY`, `sdvcam` sends `IPCBTSLINK_CMD_MANAGER_CONTROL_SYNC_COMMAND_PROCESS` and
`BtsManager::SyncCommandProcess` logs `Command size:N`. Commands queued before READY are replayed after it. This was
seen 3 times in the buffer, with N = 4, 3 and 3. It confirms the gating in doc 26 section 6.1 ("Commands wait until
BTstack is ready"), which had matched only one capture by inference. Whether anything other than cmd 1 opens the gate
was not tested.

### 11.3 Phone connect, SPP and iAP2

Order seen:

1. `PRE_REMOTE_ADDRESS_CHANGED`, then `REMOTE_ADDRESS_CHANGED`.
2. `MANAGER_CONNECTED name:<phone name>`.
3. `IPCBTSLINK_CMD_SPP_CONNECT id:5`.
4. A series of `IPCBTSLINK_CMD_SPP_WRITE id:5 buf:<hex>, len:<n>` lines (15 writes in one session).

- The `len` value in the SPP_WRITE log line counts hex characters (two per byte), so it is twice the byte count.
- The first write is `FF 55 02 00 EE 10`, the iAP2 link-detect sequence. The following writes start with `FF 5A`
  (iAP2 link packets).
- One write carries a DER PKCS#7 SignedData structure (`30 82 … 06 09 2A 86 48 86 F7 0D 01 07 02`), consistent with the
  Apple MFi authentication certificate. [live, inferred for what it is]
- So the wireless-CarPlay bootstrap (iAP2 over Bluetooth SPP/RFCOMM) arrives at `bts_daemon` from `sdvcam`'s side of
  the IPC and is carried by `bts_daemon`, which fits the SPP path in doc 26 section 6.1 (`tclink` event 16 to `sdvcam`,
  then BTS cmd 93). Which process reads the MFi chip is still open (section 10).
- **Privacy:** `bts_daemon` logs full SPP payloads at info level, so iAP2 identification and certificate bytes land in
  the log buffer. This confirms on the live unit the logging hazard of doc 28 section 3. Whether the Wi-Fi information
  frame (hotspot credentials) was among the 15 writes was not determined here; treat every saved logcat as sensitive.

### 11.4 Disconnect flow

Seen 3 times:

1. `IPCBTSLINK_CMD_MANAGER_CONTROL_DISCONNECT`
2. `BTS_MANAGER_CONTROL_DISCONNECT`
3. `BTS_MANAGER_HFP_DISCONNECT`, `BTS_MANAGER_A2DP_DISCONNECT`
4. `HCI_EVENT_DISCONNECTION_COMPLETE`
5. `BTS_MANAGER_DISCONNECTED`
6. on the `sdvcam` side, `IPCBTSLINK_CMD_MANAGER_DISCONNECTED`

So a DISCONNECT sent by `sdvcam` is acted on and tears down HFP, A2DP and the ACL. This bears on doc 26 conflict C1:
whatever `sdvcam` puts on the wire for DISCONNECT is effective. The wire bytes (a bare cmd 11, or cmd 100 with
sub-code `0x0B`) were not captured, so C1 itself stays open.

### 11.5 No IPC errors logged

No line containing `checksum` or `rewrite_count` appears anywhere in the buffer [absence]. No IPC checksum errors or
retransmit give-ups were logged this boot. That is absence in one buffer, not proof that those paths never run.

## 12. Corrections to earlier docs

Docs 01-18 are not edited (house rule); their rows are recorded here only. In docs 19-28 a short "Corrected (doc 29
§N)" or "Note (doc 29 §N)" sits next to each statement listed.

| Doc | Statement | Live result | Section |
|---|---|---|---|
| 26 §4 (lifecycle bullets) and "Agreement" note; 24 §8 | The BTS cmd FIFOs are mode 0666, so any local process can write frames | Mode **0644** (`prw-r--r--`), root:root. Only root can write them; the daemons run as root | 3 |
| 21 §5 | sysfs `watchdog0` has a `timeleft` attribute | No `timeleft` attribute on the live unit | 2 |
| 21 §8 | `iap` gadget misc node is probably `/dev/ly_iap` (inferred) | `/dev/ly_iap` does not exist on the running unit; the node name stays unconfirmed | 5 |
| 21 §12-13 | BD_ADDR comes from the RTL8733BS BT eFuse (inferred) | Serial-derived: address bytes 2-5 = first 4 bytes of `sunxi_serial` (doc 24's `GetSerialBtAddr`) | 9 |
| 24 §3.4 | `GetSerialBtAddr` leaves BD_ADDR bytes 0-1 at zero | Bytes 0-1 are non-zero live; a prefix is applied somewhere (not traced) | 9 |
| 27 §1 (first table row) | Key list of the generated `hostapd.conf` | Incomplete: the live file also has `dtim_period`, `ignore_broadcast_ssid`, `wpa_key_mgmt`, `wpa_pairwise`, `rsn_pairwise`, `wpa_group_rekey` and the 802.11u interworking keys (refinement, not a contradiction) | 8 |
| 18, 21 §9 | `libtclink` talks to the MFi chip over `/dev/i2c-%d` | `libtclink.so` has no I2C code; the I/O is in `libCoreUtils` inside `tclink`, and `sdvcam`'s `/dev/i2c-%d` is the CIT test | 15.1 |
| 18 §2 | `sdvcam` opens `/dev/transform`, so every frame is rotated; `/dev/googlevp9_dev` is a decoder it drives | Neither node exists (confirms doc 21 C4) | 5 |
| 18 §4 | `leds/bt_sink_en`, `bt_source_en` exist and `bt_source_en` arms BT-source mode | Neither LED exists; the list is `ahd_pwr_en`, `aux_en`, `bt_en`, `spk_en`, `vcc_sec2_en`, `wlan_en` (confirms doc 21 C5) | 5 |
| 18 §4 | `/tmp/event/*` are Unix-domain sockets | The `btssinklink_cmd` endpoints are named pipes; only `unix.domain` is a socket (confirms doc 26) | 3 |
| 18 §4 | Embedded civetweb HTTP server is "a real network/control surface" | The code is present, but nothing listens on 80, 8080 or any other web port in the stock config with no phone connected | 4 |

Live results that agree with earlier docs (no correction needed): watchdog 10 s once `sdvcam` runs (doc 21 X3, doc 23
conflict 1); overlay mount layout (doc 20 §9); empty kernel hotplug helper after `S000udev` (doc 22); `/dev/ts` as a
misc device (doc 21 §6); listener owners (doc 26 §1); Wi-Fi on 5 GHz channel 36 (docs 12, 16); Realtek BT config
layout with no BD_ADDR entry (doc 21 §12); `/etc/bts_sink.tlv` on the overlay (docs 19, 22, 24).

## 13. Answers to needs-runtime items

| Doc | Item | Result | Status |
|---|---|---|---|
| 21 | `ls -l /dev/transform /dev/googlevp9_dev`, check `sdvcam` fds | Both absent, so `sdvcam` cannot hold them (§5) | settled |
| 21 | `ls -l /dev/ly_iap /dev/ts /sys/class/leds` | `/dev/ts` is char 10:53; LEDs listed, no `bt_sink_en`/`bt_source_en`; `/dev/ly_iap` absent, so the iAP node name is not confirmed (§5) | partly settled |
| 21 §12 item 4 (inline) | `bt_sink_en`/`bt_source_en` absent | Absent (§5) | settled |
| 21 | `watchdog0` `bootstatus`, `timeout`, `timeleft`; compare after a watchdog reboot | `timeout` 10, `bootstatus` 0, no `timeleft`; the comparison after a watchdog reboot needs one (§2) | partly settled |
| 21 | `/proc/net/rtl8733bs/wlan0/*` paths for RSSI / PHY rate | Directory exists with `rx_signal`, `linked_info_dump`, `sta_tp_info`, `trx_info`, `rate_ctl`; contents not read (§8) | partly settled |
| 21 | MFi chip on i2c-2 `0x10` via `/proc/<tclink>/fd` | No process holds `/dev/i2c-*` without a phone session (§10). Statically the I/O is in `tclink` (`libCoreUtils` `_DoI2C`), and the CIT test hard-codes i2c-2 (§15.1); the live fd during a session is still open | partly settled |
| 21 | Userspace consumer of the `iap` gadget function | `/dev/ly_iap` does not exist on the running unit (§5) | partly settled |
| 22 | Which hotplug handler mounts SD/USB (C4) | Kernel hotplug helper is empty, so `mdev` is not the helper at run time; the actual mounter was not observed (§6) | partly settled |
| 22 | Where the live hostapd passphrase originates | File is generated at boot into `/var/run/hostapd/` and has a `wpa_passphrase` key; value and origin not checked (§8) | partly settled |
| 23 | RPC listener started by code A: port, transport, exposure | Not running in normal operation (nothing on 24465, no other unexplained TCP listener); code not entered (§4) | partly settled |
| 23 / 20 | Does the kernel or U-Boot arm/feed the watchdog before `sdvcam` | `sdvcam` is the only holder of `/dev/watchdog` and the timeout is its 10 s; the pre-`sdvcam` window was not observed (§2) | still open |
| 24 | Which BD address the RTL8733BS uses | Serial-derived (`GetSerialBtAddr`): bytes 2-5 = first 4 bytes of `sunxi_serial`. No `bdaddr` file, no BD_ADDR config entry (§9) | settled |
| 24 | HCI-dump flag and SPP_WRITE logging on the live unit | SPP_WRITE logging confirmed (full payloads at info level); HCI-dump flag absent and untested (§7, §11.3) | partly settled |
| 26 | Owners of 7000 and 4334 (`tclink`) and 5037 (adbd) | Confirmed by inode match; also `tclink` UDP 3721 (§4) | settled |
| 26 | What sets RPC type 1, and a listener on `<gateway>:24465` | No listener on 24465 (no phone connected); what sets type 1 not tested (§4) | partly settled |
| 26 | Settle C1: capture an actual DISCONNECT | DISCONNECT from `sdvcam` is acted on (HFP, A2DP, ACL torn down, 3 times); wire bytes not captured (§11.4) | partly settled |
| 26 | Stray ACK effect; watch for `rewrite_count` | No `rewrite_count` or `checksum` lines in one buffer without injection; the injection test needs a change (§11.5) | partly settled |
| 26 | `ls -l /tmp/event`: FIFOs 0666 and roles | Mode is 0644, not 0666 (corrected); both FIFOs held by both daemons, fd access modes not read (§3) | partly settled |
| 26 | READY gating (`Command size:` after READY) | Confirmed 3 times (N = 4, 3, 3); whether anything else opens the gate not tested (§11.2) | settled |
| 26 | Which hot-plug helper wins at boot (`/proc/sys/kernel/hotplug`) | Empty after boot; the udisk/hdmi/cvbs/usb2host/ts and `vin-hotplug` parts not checked (§6) | partly settled |
| 27 | Live `hostapd.conf`: which value feeds `wpa_passphrase` | Compiled-in vendor default `12345678` (§19) | settled |
| 27 | Does `EyeseeLinux::HttpServer` bind a port | No HTTP listener on any web port, stock config, no phone connected (§4) | settled |
| 27 | Conflicts 1 and 2 (hostapd config source; owner of 192.168.43.x) | Running file is 5 GHz ch 36, not a verbatim copy of the 2.4 GHz template; 192.168.43.1/24 with `/etc/udhcpd.conf`; mode ownership not decided (§8) | partly settled |
| 28 | Saved logcat holds the iAP2 frames | SPP payloads (iAP2 link packets, MFi certificate) are in the live buffer; the Wi-Fi information frame not identified; TF-card copies not checked (§11.3) | partly settled |

## 14. Still open — needs changes on the unit

Everything below needs the unit changed in some way, so it was out of scope for this read-only round.

**Creating flag files.**
- `/etc/btstack_hcidump`: output, framing, growth rate, read only at daemon start (doc 28 checklist, first three
  items); using the dump for doc 14's open questions.
- `/etc/disable_watchdog` semantics (doc 28); kernel watchdog state with `/etc/flag_watchdog` present (doc 23).
- `flag_capture` on SD/USB (doc 28); `/etc/flag_tclink_log` with wireless CarPlay to see the `ap_ssid_` /
  `bt_local_addr_` gate (doc 25).

**Restarting daemons or changing the boot.**
- Whether the kernel feeds `sunxi-wdt` until `sdvcam` opens it (doc 20); `tc_daemon reboot &` from an overlay
  `S12app` (doc 22).
- CarPlay with the Bluetooth daemon stopped or late (doc 25).
- `bootstatus` / `poweron_reason` after a deliberate watchdog reboot (doc 21).
- SD-card `tclink/tclink.sh` with and without `#!/bin/sh`, and the SD-mount race against `START-TCLINKAPP` (doc 22).
- `tc_debug_entry.sh` and SD removal (doc 28).

**Re-pairing or changing the pairing list.**
- Which deletion removed phone A's key, and `sdvcam`'s handling of event `0x25` (doc 24 C1 and checklist).
- The `ConnectBt` remove branch (doc 23); `sdvcam`'s own `rm /etc/bts_*.tlv` on forget-all (doc 24).

**Injecting IPC frames or commands.**
- Stray-ACK effect and `rewrite_count` under injection; oversized length field (doc 26, doc 24).
- CONNECT to a different phone and whether `sdvcam` retries (doc 26, doc 24).
- The wire bytes of DISCONNECT, REMOVEALL and SCAN (doc 26 C1), event wire form (C2) and internal ids (C11/C12).
- `/dev/tc-daemon-fifo` argument injection (doc 26).

**Corrupting env, boot or overlay, or removing libraries.**
- Blank and unmountable `overlay`, corrupt `env`, bad MBR CRC, corrupted `boot` payload, stale blocks, corrupted boot0
  and FEL (doc 19 checklist).
- Moving `libtcauto` / `libtccast` aside (docs 22, 25); a kernel without `/sys/kernel/tcnct` or a different board
  (doc 24).

**UART capture.**
- Full boot0 and U-Boot log, the `2`-key FEL path, `bootdelay=0` interrupt, reboot-to-FEL flag, LRADC keys and
  `[fel_key]` (doc 20 checklist).

**An active CarPlay session (or call, or media playback).**
- Catching the exact pid that opens `/dev/i2c-2` (the burst on i2c-2/0x10 at session setup is in §16.1).
- Whether the Wi-Fi information frame appears in the SPP_WRITE log (doc 28); the source of the repeated
  `SPP_CONNECT id:5` lines (doc 26 C8).
- Flow audio format during a call (doc 26); mDNS service registrations seen from another station (doc 27).
- RSSI / PHY-rate contents of `/proc/net/rtl8733bs/wlan0/*` with a station associated (doc 21).

Some read-only checks from the earlier checklists were not part of this round either, for example `/proc/<tclink>/maps`
(doc 25), the `soc_info` commands 0, 1 and 6 (doc 21) and the `otadata` read (doc 22). They need no change on the unit.

## 15. Static follow-ups (same day, from the gap-filled dumps)

Three questions raised by the live checks were answered from the Ghidra dumps (private repo `research/ghidra-v2/`,
which now includes `tclink`, `tc_daemon`, `udev_handler` and `libtclink.so`) and from the shipped libraries. No change
was made on the unit.

### 15.1 Which process talks to the MFi chip [static]

The MFi I/O runs **inside the `tclink` process**. `sdvcam` only supplies the bus and address.

```
sdvcam  LinkTcV2::doInit (0x36b5e4)
   tclink_setMfiInfo(bus, addr)        addr = configured value if 0x10 or 0x11,
                                       otherwise 0x10 when a bus is set, else 0x11
libtclink.so (RPC client, needs only libtclog + libtcrpc)
   Client::cacheMfiInfo, then a queued task ->
   TcLinkCmdPresenter::setMfiInfo (0x2b1c8): TcRPC call, method 3, args (bus, addr)
tclink process (DT_NEEDED: libtccp, libAirPlay, libCoreUtils, ...)
   libtccp.so   carplay_setMFIInfo -> MFIPlatform_SetI2cAdress
   libCoreUtils.so  MFiPlatform_Initialize / CopyCertificate / CreateSignature,
                    _DoI2C on "/dev/i2c-%d"
```

- The only other `/dev/i2c-%d` user is `sdvcam`'s factory test, `CitPresenter::IsMfiFound` (0x8c5f0, CIT menu). It opens
  **`/dev/i2c-2`**, sets the slave address (`ioctl` 0x703 = `I2C_SLAVE`), and reads registers 0x04 and 0x4E. On Apple's
  coprocessor those are the device-version and serial-number registers. This is a presence check, not authentication.
  The hard-coded bus 2 agrees with doc 21 section 9 (MFi on i2c-2).
- The MFi certificate seen in the SPP log (section 11.3) therefore comes from `tclink`. `libtccp` reads it via
  `MFiPlatform_CopyCertificate`, and the frames travel `tclink` -> `sdvcam` -> `bts_daemon` (doc 26 section 6.1).
- **Correction:** docs 18 and 21 said `libtclink` talks to the chip over `/dev/i2c-%d`. `libtclink.so` has no I2C code;
  the strings are in `sdvcam` (CIT test) and `libCoreUtils.so` (the real path).
- Still open, live: confirm `/proc/<tclink>/fd` shows `/dev/i2c-2` during a session (opens may be short-lived).

### 15.2 UDP 3721 is Apple CoreUtils DebugIPC [static + live]

- `libCoreUtils.so` `_IPCAgent_Start` (0x62f18) calls `ServerSocketOpen(AF_INET, ..., IPPROTO_UDP, 3721)` and then
  `SocketJoinMulticast` with group **232.5.15.73** (constant at 0x632d0).
- The agent belongs to CoreUtils' **DebugIPC** (`DebugIPC_EnsureInitialized`, `DebugIPC_Perform*`,
  `DebugIPC_LogControl`, all built on `IPCAgent_Create` / `SetMessageHandler` / `Perform`). `libAirPlay.so` imports
  `DebugIPC_EnsureInitialized` and `LogControl`, which is how it ends up running inside `tclink`.
- Live (section 4), the socket is bound to **0.0.0.0:3721**. **It is nevertheless local-only** (corrected the same day
  from the `libCoreUtils` decompile; an earlier version of this section said hotspot clients could reach it):
  - `_IPCAgent_Start` enables `IP_PKTINFO` (`SocketSetPacketReceiveInterface`), looks up the loopback interface
    (`GetLoopbackInterfaceInfo`), and sets the multicast interface, multicast loop and group membership on loopback.
  - `_IPCAgent_ReadHandler` (0x63ec8, `DebugIPCUtils.c` line 0x166) drops every datagram whose receive interface is not
    `agent->loopbackIfIndex`. That check comes before the signature check (`kIPCSignature`) and before any parsing.
  - A datagram from a hotspot client arrives on `wlan0` and is discarded. No packet was sent to test this: a remote
    probe would be dropped silently and so would prove nothing.
- What it does for local callers: the request handler (0x647f0, not a Ghidra function) reads a CF dictionary with a
  string opcode. Built-in branches call `LogControlCF` (change the log configuration) and `LogShow` (read it); other
  opcodes go to the handler that `libAirPlay` registered. This build's log code supports file outputs
  (`output`/`file`/`path`/`roll`), so a **local** process could redirect `tclink`'s logs. Every process on the unit
  already runs as root, so this adds no privilege.
- Source: the assert strings name Apple's AccessorySDK `Support/DebugIPCUtils.c`, from the vendor's
  "CarplayR14G17" SDK tree.

### 15.3 Bluetooth address bytes 0-1 [static, partly]

- `BtsManager::GetSerialBtAddr` (0x1a864) converts the first 8 hex characters of `sunxi_serial` and writes exactly four
  bytes, at offsets 2-5 of the buffer at `BtsManager+0x2c0`. Bytes 0-1 are not written there.
- The constructor (0x1ed78) then adds 1 to byte 5 when the config flag at `config[100]` is 0 (the source role, doc 24)
  and calls `hci_set_bd_addr` (0x6bd80). That copies the 6 bytes into BTstack's HCI state and sets a "custom address"
  flag. BTstack's init state 0x12 logs `Set Public BD ADDR to %s` (BTstack's own log, not logcat) and sends the
  address through the chipset driver.
- No write to bytes 0-1 was found in the constructor or the setter, yet they are non-zero live (section 9). Their
  origin (left-over object memory, the chipset command, or controller behaviour) is **not traced**. On this unit the
  role flag was non-zero, since bytes 2-5 matched the serial without the +1.

## 16. Checks during a wireless CarPlay session (same day, read-only)

The owner's phone was connected over **wireless CarPlay** (it joined the hotspot; no USB device was present).

### 16.1 MFi traffic on i2c-2 [live]

- Sampling `tclink`'s open files 200 times during the session found no `/dev/i2c-*`. The bus is opened only briefly.
- The kernel log shows a burst of **143 `incomplete xfer (status: 0x20, dev addr: 0x10)` lines on `[i2c2]`**, from 4395.96 s
  to 4401.66 s of uptime. In order: the phone finished the WPA2 handshake at 4393.4 s; the new `tclink` (restarted for
  the session) started at 4396.6 s per `/proc/<pid>/stat`; the video engine started at 4402.2 s (`cedar_ve`).
- So the MFi chip is on **i2c-2 at 0x10**, as doc 21 section 9 inferred, and it is accessed at session setup. The 0x20
  NACK retries fit an MFi coprocessor waking up. The burst starts 0.66 s before the recorded `tclink` start time, so
  the timing supports §15.1 but does not prove which pid issued the first transfers.

### 16.2 `bts_daemon` is killed for CarPlay [live]

- During the session `bts_daemon` was not running.
- The log shows the sequence doc 22 describes: `sdvcam` sends `START-TCLINKAPP`, then `BtsLinkClient::Stop`, then
  `tc_daemon` `onStopIpcBtsApp` runs `ps | grep "/usr/bin/bts_daemon is_sink=1" | ... | xargs kill -9`.
- `bts_daemon` is started again later (`main.cpp main: bts_daemon start`). This explains the changing `bts_daemon` pids
  in section 11.

### 16.3 Sockets with a phone connected [live]

| Port | Proto | Bind | Owner | Note |
|---|---|---|---|---|
| 7000 | TCP | all (v4 and v6) | `tclink` | AirPlay control; one connection established from the phone |
| 4334 | TCP | 192.168.43.1 (hotspot address) | `tclink` | cast port (doc 26) |
| two ephemeral ports | TCP, outbound | | `tclink` | connections to the phone; likely the session streams [inferred] |
| 38302 | UDP | all | `tclink` | new during the session; probably timing/audio [inferred] |
| 3721 | UDP | all (loopback-only in code) | `tclink` | DebugIPC, §15.2 |
| 5353 + ephemeral | UDP (v4 and v6) | all | `mdnsd` | |
| 67 | UDP | all | `udhcpd` | |
| 5037, 5555 | TCP | all | `adbd` | overlay hook, not stock |

Still nothing on 24465 and no HTTP server, with a phone connected too.

## 17. Third round (same day)

Read-only except §17.4, which used one vendor debug flag file (since removed). The active tests that followed, once the
owner cleared the unit for them, are in §18.

### 17.1 Libraries mapped in `tclink` [live]

`libAirPlay`, `libtccp`, `libtcap`, `libtcauto` and `libtccast` are all mapped in the running `tclink` (two segments
each, code and data), so the whole projection stack is loaded at startup. This settles doc 25 C1/C2.

### 17.2 `otadata` is not in the main flash array [live]

- `spi0.0` is bound to the stock `m25p80` driver. The vendor added sysfs attributes `cid`, `otadata`, `hardver`,
  `detect`, `force_ro` and `force_rw`.
- `otadata` reads back **20 bytes** (sysfs reports the usual 4096 as the size). `cid` is 33 printable characters;
  `hardver` and `detect` are 2 bytes each. Values are per-unit licence material and are not published.
- The whole live flash was read through the read-only mtd block devices (7 partitions, exactly 16 MiB). The 20 bytes
  occur **nowhere** in it, not even their first 6 bytes, and not in the doc 02 backup either. They are also not
  `cid` itself, nor its MD5 or SHA-1.
- So `otadata` is stored outside the main array, or computed by the driver. The most likely store is the NOR chip's
  OTP/security registers [inferred]. Practical consequence: **a full-image backup and restore (doc 02) does not
  carry `otadata`**. If `tca`'s licence state lives there (doc 22 section 6), it stays with the physical chip.
- Still open: whether the value changes across a boot, and the driver code behind the attribute (the kernel image
  was not decompiled for this).
- The private copies of the flash read were deleted after the search.

### 17.3 Wi-Fi statistics with stations associated [live]

- `rx_signal`: one reading for the interface: `rssi` in dBm (-46 at the time), `signal_strength` and `signal_qual`.
- `sta_tp_info`: one block per associated station (`mac_id`), with `tx_rate` and `rx_rate` (both MCS7 here, a single
  stream 802.11n rate), `rssi` as a percentage, and current and smoothed throughput in kbit/s. This is the
  per-station source for RSSI and PHY rate.
- `trx_info`: WMM EDCA parameters and queue/buffer counters. `rate_ctl`: only prints `RA`.
- Two stations were associated: the phone (about 0.9 Mbit/s from phone to unit during idle CarPlay) and the adb host.

### 17.4 `/etc/flag_tclink_log`: `tclink` debug log [live]

The flag (an empty file; `sdvcam` creates and removes the same file from its own menu) was set, `tclink` was restarted
through the `tc_daemon` FIFO (§18.1), and the flag was removed afterwards.

- The flag is what enables `tclink`'s `D/Tclink-` lines: 0 such lines in logcat before it was set, 281 after.
- Order of events at a CarPlay start, relative to `tclink` start (t=0):
  - t+1.9 s: `sdvcam` `LinkTcV2::OnRequestBluetoothInfo`;
  - same 10 ms: `ModulesManager::apOpen` logs the hotspot parameters, then `ModuleCarplay::startCarplay` logs
    `bt_local_addr_ not set yet!!!`;
  - t+2.9 s: `btLocalAddress` arrives (`Get btLocalAddress …`), `carplay_loop` starts, and `startCarplay` logs
    `start error flag_carplay_start_ not exit yet`;
  - t+4.7 s: `sdvcam` `OnEstablish`, then video start.
  So `bt_local_addr_` is delivered about 1 s after `tclink` asks `sdvcam` for Bluetooth info (the
  `OnRequestBluetoothInfo` callback), and the first `startCarplay` attempt simply loses that race and is retried. No
  `ap_ssid_ not set yet` line appeared: the AP data is in place before the first attempt.
- **Security note [live]:** with the flag set, `apOpen` writes the hotspot **SSID and WPA passphrase in plaintext** to
  logcat (`ap_ssid_=… ap_psk_=…`); the logged value matches the running `hostapd` passphrase. Anyone collecting
  logcat from a unit with this flag set gets the Wi-Fi key, which is in any case the vendor default (§19).

### 17.5 Not done, on purpose

- `btstack_hcidump`: the dump would contain the phone's Bluetooth link keys in plaintext.
- Re-pairing, forget-all: these would unpair the owner's phone. (IPC injection was done later, §18.2.)
- Boot, env or overlay corruption: brick risk. UART: owner's choice.
- `soc_info` ioctls 0, 1 and 6: nothing on the unit can issue an ioctl (no Python; busybox has no ioctl applet), and
  building a tool would mean pushing a cross-compiled binary. Left open.
- Watchdog-reboot and daemon-restart items: done in §18 once the owner cleared the unit for them.

## 18. Active tests (same day, owner-approved)

The owner confirmed the unit is on a bench and the CarPlay session may be dropped. Still excluded: anything that can
brick the unit (boot, env, overlay), `btstack_hcidump` (phone link keys), unpairing, and `reboot efex` (leaves the unit
in FEL until someone power-cycles it). The unit was left in its normal state: flag removed, test minidumps deleted,
one `tclink`, CarPlay re-established.

### 18.1 `tc_daemon` FIFO [live]

- **Mode correction:** `/dev/tc-daemon-fifo` is `prwxr-xr-x` (**0755**), owner root, not 0777 as doc 26 had it from the
  `mkfifo(…, 0x1ff)` call: the process umask (022) applies. Only root can write to it.
- **Argument injection confirmed.** Written to the FIFO:
  `STOP-IPCBTSAPP_nomatch" ; touch /tmp/inj_marker ; echo "x`. `tc_daemon` logged the command it built,
  `ps | grep "/usr/bin/bts_daemon_nomatch" ; touch /tmp/inj_marker ; echo "x" | grep -v grep | …`, and the marker
  file appeared, owned by root. No other process was affected; the marker was deleted. Note that the handler accepts
  any text after the 14-byte prefix, with no separator required. Because the FIFO is root-only (above), this gives
  nothing beyond what a root process already has; it matters for anything that relays text into the FIFO.
- `STOP-TCLINKAPP` / `START-TCLINKAPP` restart `tclink` as documented. `sdvcam` notices the disconnect and sends its own
  stop/start pair, and **`START-TCLINKAPP` does not check for a running instance**: a manual start plus `sdvcam`'s
  start left two `tclink` processes (both children of init) until the next stop. With a single stop, `sdvcam` restarts
  exactly one, and the phone reconnected within about 5 s.

### 18.2 `bts_daemon` command FIFO: two crashes [live]

`bts_daemon` was started through `tc_daemon` with `sdvcam`'s normal arguments, a reader was attached to
`…domainwrite` (the daemon blocks in `open()` until one exists), and single frames were written to `…domainread`.

| Frame | Reply | Result |
|---|---|---|
| `2e 0b 00 00 00 00 f4` (DISCONNECT, bare) | `ff` | logged, then **crash A** |
| `2e 64 01 00 00 00 0b 8f` (DISCONNECT in the cmd 100 envelope) | `ff` | crash A |
| envelope + `08` START_SCAN / `09` STOP_SCAN | `ff` / none | crash A |
| `2e 0b 00 00 00 00 ae` (bad checksum) | `f0` | survives |
| `2e 0b 00 00 10 00` + 4 bytes (declared length 1 MiB) | none | **crash B** |

The result did not depend on closing the writer, and STOP_SCAN sent 40 s after start crashed the same way.

- **Crash A:** a manager command received before `MANAGER_CONTROL_INIT`. The `OnParserInfo` handlers (0x3b05c)
  use a manager object at `this+0x74` that only INIT (case 0) sets up. The posting helper (0x1ca70) locks its mutex
  through the uninitialised pointer: SIGSEGV in libc `pthread_mutex_lock`, fault address `0x7fffe6dc`, caller
  0x22120. There is no state check, so any manager command before INIT kills the daemon. (`sdvcam` sends INIT first in
  normal use.)
- **Crash B:** the unchecked length (w5/0004), confirmed. `ParseIPCLinkFrame` (0x8cd08) passes the declared length
  to `IPCLinkDataLinkBase::Checksum` (0x91454), which reads until it hits an unmapped page: SIGSEGV at a page-aligned
  heap address. One 11-byte frame kills the daemon. It is a read overrun, not a write.
- **Crash dumps:** the daemon links Breakpad and writes minidumps to **`/tmp/log/*.dmp`** (tmpfs). There were also two
  dumps from before any test (09:37, one SIGABRT and one crash-A signature in a different call path), so `bts_daemon`
  also crashes in normal use. They were decoded locally for signal and crash site only. Stack contents were not
  examined or kept, since they can hold Bluetooth material.
- The parser ACKs (`ff`) a well-formed frame before handling it, so the sender cannot tell that the daemon then died.

### 18.3 Watchdog reboot [live]

- Before the test: `/dev/watchdog` was held by `sdvcam`; `timeout` 10, `nowayout` 0, `state` active, `bootstatus` 0.
- `kill -STOP` on `sdvcam`: the unit reset **6.5 to 7.6 s** later (USB adb dropped). This matches a 10 s timeout fed
  shortly before the freeze, and confirms `sdvcam` is the only userspace feeder. The unit was back in about 24 s.
- **After the watchdog reset, `bootstatus` is still 0**, so this driver does not report the reset cause there. The
  only power-on reason in `dmesg` is `ParkMonitor* powerOn status is 0`; whether it differs after a power loss is
  untested.
- Boot timing: `sunxi-wdt` is **armed by the kernel at 0.71 s with a 16 s timeout** (`Watchdog enabled
  (timeout=16 sec)`). `sdvcam` and `tc_daemon` start at 3.58 s, `tclink` at 7.75 s, `hostapd` at 11.1 s, the overlay
  `adbd` at 22.7 s. Unless the kernel feeds the watchdog itself (untested), init hooks that delay `sdvcam` past about
  16.7 s of uptime would trigger a reset loop.
- `otadata` (§17.2) is **unchanged across the watchdog reboot** (hash compared on the unit).

## 19. Vendor default credentials [static + live]

Published as a security finding. These values are compiled into or shipped with the stock firmware, are identical on
every unit, and were confirmed unchanged on the test unit. Per-unit values (SSID suffix, MACs, chip IDs, `otadata`,
pairing records) stay unpublished.

| Credential | Value | Where | Notes |
|---|---|---|---|
| Hotspot WPA2 passphrase (CarPlay, AirPlay, EVELink modes) | `12345678` | literal in `sdvcam` `CastPresenter::SwitchNet` (0x6e6d0, string at file offset 0x459591), written to `/var/run/hostapd/hostapd.conf` by `SoftApController::EnableSoftApStoneCfg` (0xe5944) | Assigned on every soft-AP path; only the SSID comes from settings. Not user-changeable. Live config matches. |
| RTSP-mode hotspot passphrase | `12345678` | `wifiap_rtsp_pwd` default in `/usr/share/minigui/res/data/setting.lua`; copied to `/data/setting.lua` | Unchanged on the test unit. |
| Stale hostapd template passphrase | `88888888` | `/etc/hostapd.conf` (squashfs) | Not used at run time (the live file is generated), but ships in every image. |
| **Root password, `/etc/passwd`** | **`te232`** (hash `$1$xvD2MFQL$mJLupzaSgmoFwggj1q6HC1`, MD5-crypt) | squashfs, same live | Guards `/bin/login` on the serial console (`ttyS0::respawn:/sbin/getty -n -L ttyS0 115200`). Cracked offline in seconds (hashcat, `rockyou` + `best66` rules, one GPU) and verified with `openssl passwd -1`. |
| **Root password, `/etc/shadow`** | **`tina`** (hash `91rMiZzGliXHM`, DES-crypt) | squashfs, same live | Allwinner's Tina Linux SDK default. busybox uses the `/etc/passwd` hash when that field is not `x`, so this one is probably unused [inferred]; `te232` is the effective console password. |

Impact:

- **Anyone in Wi-Fi range can join the hotspot** with the default passphrase. The SSID is broadcast and its prefix is
  fixed per mode (`CarLink-`, `Airplay-`, `EveLink-`, `Carpuride_wifi-` plus a per-unit suffix). A client on the
  hotspot reaches every listener in §4/§16.3, including AirPlay on TCP 7000.
- **Reproducing the crack** (macOS, Apple-silicon GPU; any hashcat host works):

  ```sh
  brew install hashcat
  echo '$1$xvD2MFQL$mJLupzaSgmoFwggj1q6HC1' > md5crypt.txt   # /etc/passwd root, mode 500
  echo '91rMiZzGliXHM' > descrypt.txt                       # /etc/shadow root, mode 1500
  # wordlist: rockyou.txt (SecLists, Passwords/Leaked-Databases); rules: hashcat's rules/best66.rule
  hashcat -m 500  -O -w 3 md5crypt.txt rockyou.txt -r best66.rule   # -> te232, in seconds
  printf 'tina\nallwinner\nroot\n' > vendor.txt
  hashcat -m 1500 -O -w 3 descrypt.txt vendor.txt                   # -> tina
  openssl passwd -1 -salt xvD2MFQL te232                             # reproduces the passwd hash
  ```

  The hashes come straight from the stock squashfs (`/etc/passwd`, `/etc/shadow`; doc 04 unpacks it), so no
  unit access is needed.
- **The root console password is `te232`.** With the UART pins (doc 03), anyone gets a root shell on a stock unit
  without FEL or flash access.
- In the stock image no adbd is running (the adb on this unit is an owner-added overlay hook), so joining the hotspot
  does not by itself give a shell. It does expose the CarPlay/AirPlay surface and the phone's session traffic
  endpoints to anyone nearby.
- The passphrase is also sent to the phone over iAP2 (doc 28, logged in hex by `bts_daemon`) and, with
  `/etc/flag_tclink_log`, logged in plaintext by `tclink` (§17.4).
- No hard-coded API keys or tokens were found in `sdvcam`, `tclink`, `bts_daemon`, `tc_daemon` or `libtclink.so`
  (string search for key/secret/token/password patterns).

## 20. Software FEL entry and power-on reason [live]

Same day, bench unit, owner present. No SD card, button or UART was used.

### 20.1 `reboot efex` does not work on this build

The stock busybox has Allwinner's patch (`reboot efex|recovery|bootloader|uboot|…`). Live output:

```
write misc: efex
write rtc: efex
E:can not access /sys/devices/platform/soc/rtc/flag
```

There is no `misc` partition (the 7 mtd partitions are listed in §17.2) and no RTC `flag` sysfs node, so both writes
fail. The command still returns 0 and the unit then **reboots normally** (after a delay of about 10 s). This answers
doc 20's "misc-partition efex path": it is inactive.

### 20.2 boot0's FEL flag, and entering FEL from Linux

- boot0 (backup, Thumb-2, base 0x20000), around 0x23b60: `0x23d18` reads **`0x07000108`** and logs any non-zero
  register in `0x07000100–0x07000114`. These are the R_PRCM general-purpose registers, which survive a warm reset.
  - Value **`0x5AA5A55A`**: boot0 clears the register (`0x23d48`), prints "eraly jump fel" and enters FEL.
  - Value **`0x5AA55AA5`**: crash-dump mode (not tested).
- `/dev/mem` refuses `read()`/`write()` on that address (`Bad address`), but **`mmap()` works**. busybox has no
  `devmem`, so a 21 KB static `devmem` (armv7, musl; built with `zig cc`) was pushed to `/tmp` (tmpfs).
- Before the write, all six registers were 0 except `0x0700010c = 0x0000b016`, which is rewritten at every boot,
  including after a power loss.
- Sequence: `devmem 0x07000108 0x5aa5a55a` (readback OK), then a plain `reboot`. **About 12 s later the BootROM FEL
  device was on USB**: `sunxi-fel version` gives `AWUSBFEX soc=00001816(V536)` (the SID it also prints is per-unit
  and not recorded). `sunxi-fel wdreset` then rebooted it straight back into Linux (28 s). boot0 had cleared the flag,
  so there was no FEL loop.
- **Prerequisite: root, which on a stock unit itself needs physical access.** On the test unit, root came from the
  owner's adb hook, installed earlier **through FEL**: doc 02 (FEL via the SD-card stub, full backup), then doc 08
  (USB adb through a DTB patch written with `sunxi-fel spiflash-write`), then doc 11 (adbd on TCP 5555 plus the
  `S98usbadb` overlay hook). A stock unit runs no adbd, the
  `tc_daemon` FIFO is root-only (§18.1), and DebugIPC is loopback-only (§15.2). No remote path to root was found.
  The other way in is the serial console with the default password (§19), which also needs the case open.
- **Impact, scoped accordingly:** for someone who already has root, the register write replaces the SD card or
  button step. The unit can be sent to FEL and re-flashed over USB (doc 02) without touching it again, which is
  convenient for development. It would matter for security only if a remote root path were found later.

### 20.3 Telling a power loss from a warm reboot

| Witness | Warm / watchdog reboot | After a 30 s power loss |
|---|---|---|
| `/sys/class/watchdog/watchdog0/bootstatus` | 0 | 0 |
| **`/sys/devices/platform/soc/pmu0/poweron_reason`** | **0x00** | **0x04** |
| **AXP2101 register 0x20** (power-on status) | **0x0** | **0x4**: bit 2, VBUS inserted (AXP2101 datasheet; inferred) |
| AXP2101 register 0x21 (power-off status) | 0x0 | 0x0 (power simply vanished; no off-reason latched) |
| `ParkMonitor* powerOn status` (dmesg) | 0 | 0 |
| R_PRCM GPR `0x0700010c` | 0xb016 | 0xb016 (rewritten every boot) |
| System clock | correct | **correct**: `rtc0` is an external PCF8563 (i2c-2, 0x51) that kept time with no power, so it has a backup supply |
| `otadata` (§17.2) | unchanged | unchanged |

So `poweron_reason` (the AXP2101 PMIC's power-on status) is the only reliable cold-start marker, and nothing records
why power went away. This fits a unit that is designed to lose power when the car stops.

**AXP register interface:** the kernel's `axp_regs_store` (Thumb-2, kernel 0xc01fced8) parses
`"<hex address> <decimal count>"`. An address of 0xff or below only selects registers for `cat axp_regs`; a value
above 0xff is treated as a **register write** (`addr = v >> 16`, two data bytes). A safe read is
`printf "20 2" > /sys/class/axp/axp_regs; cat /sys/class/axp/axp_regs`. Any other input fails with `EINVAL` and
`axp_regs_store: 146` in dmesg.
