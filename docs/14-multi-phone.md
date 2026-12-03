# 14 — Multiple phones: why the last user always wins

**Symptom.** Two people share the car. The unit auto-connects only to whoever
used it last. When both phones are in the car, the other person has to turn off
Bluetooth *and* Wi-Fi on the connected phone, wait for their own phone to finish
the Bluetooth → Wi-Fi CarPlay handoff, and sometimes pair again from scratch.

**Is this normal?** Only partly. Every CarPlay head unit, factory or aftermarket,
runs **one CarPlay session at a time**; that limit is in Apple's protocol. Factory
systems (Honda, VW, Toyota, Hyundai/Kia, BMW, …) keep a list of paired phones and
let you **switch from the car's screen** with a tap. Many also keep a second phone
connected over Bluetooth for calls. The W904 has the pieces for this but no screen
that uses them.

Sources: static analysis of the stock rootfs (`sdvcam`, `bts_daemon`,
`libtclink.so`) and a **read-only** inspection of a live unit over ADB (see
[11](11-adb-over-wifi.md)). Claims marked **[live]** were seen on the running
unit. **[static]** means read from the binaries.

## Components

| Piece | Role |
|---|---|
| `sdvcam` | Main app. Owns the device list, reconnect policy and UI (`BluetoothCtrl.cpp`, `BtsLinkClient.cpp`). |
| `bts_daemon` | Bluetooth daemon built on the open-source **BTstack**. Runs one instance per role. |
| `bts_daemon is_sink=1 rtl8733bs /dev/ttyS1` | **Phone-facing role.** Advertises as `CARPURIDE_BT-xxxx`. Runs **only until a CarPlay session is up** — then it is killed (see [Live trace](#live-trace-what-actually-happens-at-boot)). Earlier "always running" observation was from a boot with no session. |
| `tc_daemon` | Root command runner. `sdvcam` sends it plain-text commands over `/tmp/event/unix.domain` (`START-IPCBTSAPP …`, `STOP-IPCBTSAPP is_sink=1`, `START-/STOP-TCLINKAPP`); it launches/kills `bts_daemon` and `tclink` **[live]**. |
| source role (`BTTX-xxxx`) | Unit → car-stereo transmitter. Off: `cfg_audio_output_bluetooth_source = 0`, no saved address, no daemon running **[live]**. |
| `tclink` | CarPlay/AirPlay link program. Has its own pairing store in `/etc/tclink/`. |

`sdvcam` talks to the phone-side daemon over **named pipes**
`/tmp/event/btssinklink_cmd.domainread` / `…domainwrite` **[live]**. These are
FIFOs, not sockets. `bts_daemon` (the "service") creates them when it starts and
they vanish with it, so they exist **only in the pre-CarPlay window**. `tclink` uses `/tmp/tclink_cmd.domain` and
`/tmp/tclink_data.domain`.

## Where pairings are stored

All of these live in the writable overlay (`/overlay/upperdir`, JFFS2), so they
survive a rootfs reflash that leaves `overlay` alone **[live]**:

| File | Contents |
|---|---|
| `/etc/bts_sink.tlv` | BTstack Bluetooth pairing keys for phones (176 bytes on the test unit). |
| `/data/bluetooth_sink_device_list.lua` | The phone list shown/used by `sdvcam` (`deviceN_name` / `deviceN_mac`, ended by `END`). |
| `/data/setting.lua` | The **single** reconnect target: `bluetooth_sink_remote_address`. |
| `/etc/tclink/carplay.keychain` | CarPlay pairing records, stored as a binary property list (`bplist00`). Its top level looks like a 3-item array **[live, header only]**. |
| `/etc/tclink/carplay.address` | 4 bytes, ASCII `0x10`. Not a phone address. Purpose unknown. |

> **Correction to [03](03-flash-layout.md):** the overlay holds more than "only UI
> settings". On a live unit it also contains `/etc/bts_sink.tlv`,
> `/etc/tclink/carplay.*`, `/etc/resolv.conf`, and any `init.d` scripts you add
> (e.g. an ADB-enable script). A file added to `init.d` in the overlay **does**
> shadow the SquashFS copy.

### Decoding `bts_sink.tlv`

BTstack's `btstack_tlv_posix` format: an 8-byte magic `BTstack\0`, then an
**append-only log** of records:

```
tag   : 4 bytes  'B' 'T' 'L' <slot>      (link-key slot, counts down from 0x0f)
len   : 4 bytes  big-endian              (0 = record deleted)
value : len bytes
          [0..3]   seq_nr, little-endian   (LRU counter, used to evict the oldest)
          [4..9]   bd_addr
          [10..25] link key                (secret, do not publish)
          [26]     link-key type
```

Replaying the log gives both the current state and the history. On the test unit
**[live]**, with addresses shortened to their last two octets:

| seq | slot | event | phone |
|---|---|---|---|
| 1 | `0x0f` | paired | `…:AA:AA` (phone A) |
| 2 | `0x0e` | paired | `…:BB:BB` |
| — | `0x0f` | **deleted** | phone A |
| 3 | `0x0f` | **paired again** | `…:AA:AA` (phone A) |
| 4 | `0x0d` | paired | `…:CC:CC` |

So **three phones are currently paired**. Storage is not the limit.

## Root cause

1. **One reconnect slot.** `setting.lua` holds a single
   `bluetooth_sink_remote_address` (on the test unit, phone A). Every new
   connection overwrites it. At boot `sdvcam` reconnects only to that address
   (`Try reconnect, times:%d`, giving up at `try_reconnect_times_ >= 5`, plus
   `bluetooth_sink_auto_reconnect_60s = 1`) **[live + static]**.
2. **The second phone is refused.** `bts_daemon` logs
   `HCI_EVENT_CONNECTION_COMPLETE it is already connected! Send cmd hci_disconnect`
   and drops any second phone while one is connected **[static]**. That is why
   the other phone has to drop both radios before a handover.
3. **A failed connection can delete the pairing.** `BluetoothCtrl::ConnectBt`
   logs `target_bt_remote_address_:%s is not connected, remove it.` and then calls
   `BtsLinkClient::RemoveDevice` **[static]**. The daemon also has a
   `BTS_MANAGER_REMOTE_FORGET_THIS, Need delete device` path. The delete-then-re-pair
   of phone A in the key log above is consistent with this **[live]**.
   *Which branch deleted that key is inferred, not traced.*

## Control surface already in `sdvcam`

Identified by resolving string references (position-independent ARM:
`ldr rX,[pc,#imm]` + `add rY,pc,rX`) back to their functions in the stripped binary
**[static]**:

| Address | Function | Notes |
|---|---|---|
| `0xbc7dc` | `BluetoothCtrl::ConnectBt` | Compares `bt_remote_address_` with `target_bt_remote_address_`. Disconnects / removes / connects. |
| `0xd38e8` | `BtsLinkClient::RemoveDevice` | Unpairs one device. |
| `0xd3a48` | `BtsLinkClient::RemoveAllDevice` | Also runs `rm /etc/bts_*.tlv`. **Wipes every pairing.** |
| `0xd3b84` | `BtsLinkClient::ConnectBt` | Connect to a given address. |
| `0xd3cf4` | `BtsLinkClient::DisconnectBt` | |
| `0xd3d68` | `BtsLinkClient::ConnectBtA2dp` | |

`bts_daemon` accepts, among others: `IPCBTSLINK_CMD_MANAGER_CONTROL_CONNECT`,
`…_DISCONNECT`, `…_REMOVEDEVICE`, `…_REMOVEALLDEVICE`, `…_DISCOVERABLE`,
`…_START_SCAN` / `…_STOP_SCAN`, `…_SETBTFULLNAME`. The wire format on the FIFOs
has **not** been captured yet.

The settings UI has Connect / Disconnect / Unpair / Scan strings
(`ml_bluetooth_setting_dialog_connect_button_*`), but scan results are labelled
`SOURCE_SCAN_RESULT`. That dialog appears to be for the **car-stereo** role, not
for choosing a phone.

## Live trace: what actually happens at boot

`sdvcam` and `bts_daemon` log through `log_printf` into the kernel logger
`/dev/log_main` (stdout is `/dev/null`). **`logcat -v time -d`** on the unit dumps
the whole boot's history, non-destructively. This is the best tool for this work:
both ends of every IPC message are logged by name. Trace from 2026-12-02, one
phone (A, `…:AA:AA`) in range, times relative to `sdvcam` start:

| t | Who | What |
|---|---|---|
| 0.00 s | `sdvcam` | Loads `bluetooth_sink_device_list.lua` (3 phones), sends `START-IPCBTSAPP is_sink=1 rtl8733bs /dev/ttyS1 is_enable_music=1 is_enable_voicecall=1` to `tc_daemon`. |
| 0.53 s | `bts_daemon` | Starts as the FIFO *service* (`mkfifo …domainread`, `…domainwrite`); `sdvcam` attaches as *client*. |
| 0.81 s | `sdvcam`→`bts_daemon` | `INIT`, `DISCOVERABLE`, then **`CONNECT address:…AA:AA`** — the single `bluetooth_sink_remote_address`. No other phone is ever tried. |
| 2.56 s | `bts_daemon` | BTstack up, `hci_create_connection` → phone A. |
| 3.8 s | `bts_daemon` | `BTS_MANAGER_CONNECTED`; HFP + A2DP + AVRCP up; SDP shows the iAP2 UUID `00000000-DECA-FADE-DECA-DEAFDECACAFE`. |
| 4.6 s | `sdvcam` | Soft-AP `CARLINK-xxxxxx` up; phone joins Wi-Fi (`AP-STA-CONNECTED`). Note: the iPhone uses a **different (private) MAC on Wi-Fi** than on Bluetooth. |
| 6.3 s | `sdvcam` | `btSPPConnect id:5` — iAP2 over RFCOMM exchanges the Wi-Fi credentials. |
| 8.6 s | `sdvcam` | `LYLINK_LINK_ESTABLISH` — CarPlay session up (1280×480). |
| 9.0 s | `tclink`→`sdvcam` | **`OnRequireBtStatusCmd state=0`** — the session no longer needs Bluetooth. |
| 9.0 s | `sdvcam` | `CloseBt` → `DISCONNECT` → `STOP-IPCBTSAPP is_sink=1`. |
| 9.2 s | `tc_daemon` | `ps \| grep "/usr/bin/bts_daemon is_sink=1" … \| xargs kill -9`. |

**Consequences for multiple phones:**

- **During a CarPlay session the unit has no Bluetooth at all.** A second phone
  cannot see or page it; this — more than the "already connected" refusal — is why
  the other phone must drop *both* Bluetooth and Wi-Fi before a handover.
- **The phone choice happens in one ~3 s window**: right after `bts_daemon`
  starts (boot, or presumably when a session ends and `tclink` reports
  `state=1`). Whoever `sdvcam` `CONNECT`s to in that window gets CarPlay.
- Any fix has to act **before or inside that window** — i.e. decide the target
  address before `sdvcam` sends `CONNECT`.

### IPC command codes (`sdvcam` → `bts_daemon`)

From `bts_daemon`'s dispatcher (`0x3b05c`, a 107-way `switch` on the command byte;
each case logs its name) cross-checked against the codes `sdvcam`'s
`BtsLinkClient` methods store **[static, both sides agree]**:

| cmd | Name | Payload |
|---|---|---|
| 0 | `MANAGER_CONTROL_INIT` | base name, serial count |
| 1 | `…SYNC_COMMAND_PROCESS` | |
| 2 | `…SETBTFULLNAME` | name |
| 3 / 4 | `…OPEN` / `…CLOSE` | |
| 5 | `…DISCOVERABLE` | |
| 6 | `…REMOVEDEVICE` | `"XX:XX:XX:XX:XX:XX\0"` (18 B) |
| 7 | `…REMOVEALLDEVICE` | — ⚠️ wipes every pairing |
| 8 / 9 | `…START_SCAN` / `…STOP_SCAN` | |
| 10 | `…CONNECT` | `"XX:XX:XX:XX:XX:XX\0"` (18 B) |
| 11 | `…DISCONNECT` | |

`sdvcam` builds `{u8 ?, u8 cmd, u16 pad, u32 len, char *data}` and hands it to
`IPCLinkCmdDataLink`.

#### Pipe framing (decoded, static)

Both binaries carry the same `IPCLink*` classes; their vtables are in the dynamic
symbol table (`_ZTV18IPCLinkCmdDataLink`, `_ZTV11IPCLinkPipe`, …) even though the
code is stripped. That gives the method addresses directly:

- `IPCLinkCmdDataLink::Send` (`sdvcam` `0x2d3b74`) only queues the message and
  signals a condition variable. A worker thread encodes it (`0x2d2f60`) and issues
  **one** `IPCLinkPipe::Write` (vtable `+0x18`, `0x2d57a0`) for the whole frame.
- The decoder (`0x2d3080`) mirrors the encoder and checks the checksum.
- `bts_daemon` has the identical code (start byte compare `cmp r3,#46`, the same
  `~sum` routine).

```
offset  0      1     2..5           6 .. 5+len     6+len
        0x2E   cmd   len (u32 LE)   payload        csum = ~(sum of bytes 1..5+len) & 0xFF
```

Examples (fake address):

```
CONNECT    2e 0a 12 00 00 00 "AA:BB:CC:DD:EE:FF\0" 97
DISCONNECT 2e 0b 00 00 00 00 f4
```

- `bts_daemon`'s case 10 copies exactly 18 bytes and logs
  `CONTROL_CONNECT address:%s`.
- Because each frame is a single `write()` well under `PIPE_BUF`, a third writer
  could insert a frame between `sdvcam`'s without corrupting the stream.

**Not yet verified live:**

- which `/tmp/event/*` FIFO carries this direction (the unit was off);
- whether `sdvcam` adopts a connection it did not request. `sdvcam` keeps its own
  target and retry loop, so an injected `CONNECT` may be fought by `sdvcam`
  re-paging its stored phone.

Unlike the `sdvcam` restart, this would need care. It is the basis for a possible
no-restart switch, not something the build uses.

The other flow-type link (`IPCLinkFlowDataLink`, used for bulk data) uses a
different header: the ASCII text `IPCLinkFlowDataLink` (19 B), 1 type byte, a
u32 length, then the payload, written as two writes.

### Does an absent target get unpaired? (tested)

2026-12-02: reconnect target pointed at an expendable paired device (a laptop)
with its Bluetooth **off**, then reboot; pairing log backed up first.

| t after BT start | Event |
|---|---|
| 0 s | `CONTROL_CONNECT address:…CC:CC` |
| 17 s | `HCI_EVENT_CONNECTION_COMPLETE error, status:0x4` (page timeout) → `CONNECT_FAILED count=0` |
| +30 s | `timeout, post reconnect` → `CONNECT` again → fails, `count=1` |
| +20 s | third `CONNECT` … |

Another paired phone (the owner's iPhone) was **in range with Bluetooth on** the
whole time: the unit never paged it, and the iPhone never connected on its own.
This reproduces the everyday complaint exactly — the non-target phone is ignored
even when the target is absent; only a manual connect from the phone breaks the
loop.

No `remove it` line, and `/etc/bts_sink.tlv` was **byte-identical** to the backup
after ~2 min (3 attempts). So an absent target is simply retried, not unpaired.
**Not yet observed:** the end of the retry budget (`try_reconnect_times_ >= 5,
return.`) — the delete path may sit there or in the "another phone is already
connected" branch instead.

### An on-screen trigger without patching `sdvcam`

Home-screen tiles are config-only (see [18](18-unit-teardown.md) §9), so a tile
can't run our code. But opening a panel logs `<Class>.cpp Show <line>` to
`logcat`, and a watcher script tailing `logcat` can react to that. Tested live
2026-12-02, CarPlay connected:

| Tile panel | Logged on tap | Usable as a trigger? |
|---|---|---|
| `NullPanel` (made-up name) | nothing | ✗ invisible to a watcher |
| `CastPanel` | `CastPanel.cpp Show 1242` | ✗ shared by CarPlay/AirPlay tiles |
| `PlaybackPanel` | nothing — refuses while CarPlay is connected ("Carplay is connected, please disconnect first") | ✗ |
| `SettingsPanel` | `SettingsPanel.cpp Show 347` (also **pauses dashcam recording**) | ✗ needed as Settings |
| **`AudioOutputPanel`** | **`AudioOutputPanel.cpp Show 1054`** | ✓ distinct, opens during CarPlay, and `setting_view.lua` has no route to it |

`CameraDirectionPanel`, `TurnPreviewPanel` and `WallpaperSelectPanel` are
reachable from Settings (`setting_view.lua` `panel_type`), so they'd fire on
normal use. One clean trigger → one **"Switch phone"** tile (with two drivers,
"switch" = "the other person").

> **Superseded.** `AudioOutputPanel` worked as a trigger, but the menu then stayed
> frozen on screen during the switch. The final tile is a `NullPanel` whose taps are
> read from the touchscreen instead — see [The tile](#the-tile-no-menu-touch-read)
> below.

## Fix options

| | Approach | Effort | Notes |
|---|---|---|---|
| **A** | **Rewrite the reconnect target.** Set `bluetooth_sink_remote_address` in `/data/setting.lua` to the other (already paired) phone, then reboot. | Low | **Implemented** — and then improved to restart only `sdvcam` (~10 s) instead of rebooting (~40 s); see [What was built](#what-was-built-makeoverphone_switch). |
| **A+** | **Boot-time target policy.** An overlay init script that runs *before* `S12app` starts `sdvcam` and rewrites `bluetooth_sink_remote_address` per a policy (e.g. alternate, or "the phone not used last"). | Low–Med | **Implemented** as `S11btswitch` + automatic fallback ("target failed twice → the other phone, never twice in a row"). |
| **B** | **Send commands to `bts_daemon` directly.** `DISCONNECT` the current phone, then `CONNECT` the chosen address, on the sink FIFO. | Medium | Codes are now known (10 / 11 above); the byte framing is not. Only usable in the pre-CarPlay window, while the FIFOs exist. Two writers on one FIFO are safe only for writes ≤ `PIPE_BUF`. |
| **C** | **On-screen phone picker** in the `sdvcam` UI. | High | Closed C++/MiniGUI. A hidden panel or a Lua-driven menu entry would be the way in. |

Avoid anything that reaches `RemoveAllDevice`: it deletes every phone's key.

### Open questions

- Does the CarPlay keychain actually hold one record per phone, and does the
  CarPlay plugin have its own "last device" preference in addition to the
  Bluetooth slot? (`tclink` and `libtclink.so` are thin RPC shells; the logic is in
  the `dlopen`ed plugins — see [10](10-debloat-inventory.md).)
- **What happens when a session ends?** Partly answered: when the Wi-Fi gate cut
  a running session, `sdvcam` restarted Bluetooth by itself and the stored target
  reconnected and took over CarPlay ~11 s later, with no restart. A clean "phone
  leaves the car" capture is still to do.
- **What happens when the target phone is absent?** Partly answered: with the
  target absent and another paired phone in range with Bluetooth on, the unit
  retried only the target (3 attempts seen) and **never paged the other phone**.
  Not yet observed: the end of the 5-try budget.
- Confirm the delete path: no `remove it` and an unchanged `bts_sink.tlv` across 3
  failed attempts; the 5th attempt is unobserved.

## What was built (`makeover/phone_switch/`)

A two-driver switch with no binary patching, installed on the live unit and
tested with both phones present (2026-12-02). Install, uninstall and file layout:
[`makeover/phone_switch/README.md`](../makeover/phone_switch/README.md).

| Feature | Behaviour | Status |
|---|---|---|
| Home tile **"Switch to &lt;name&gt;"** | Tap → CarPlay moves to the other phone in ~10 s; no menu opens; caption names the phone the next tap connects to | ✅ verified both directions |
| Fast switch | Restart `sdvcam` only (not the unit); full reboot only if that fails | ✅ tap → CarPlay 9–12 s (reboot: ~40 s) |
| Wi-Fi gate | Only the selected phone can start CarPlay | ✅ verified with both phones on the hotspot |
| Automatic fallback | Target fails twice → switch to the other phone; never twice in a row; never during a running session | ⚠️ logic in place, **not yet exercised live** |
| SD-card config | `carpuride_phones.conf`: phones (full address or last two pairs), names, fallback on/off. Parsed, never executed | ✅ parser tested incl. injection attempts |

### Pieces

| File (on the unit) | Role |
|---|---|
| `/etc/init.d/S11btswitch` | Runs before `S12app`. Applies a queued switch (`/data/btswitch/next`) to `setting.lua`, writes the tile caption, starts the gate and the watcher. `apply` = the first two steps only (used by the fast switch). |
| `/data/btswitch/btswitch-watch.sh` | Streams `logcat`. Events: tile tap, Bluetooth connect, CarPlay established, connect failures, Wi-Fi station joins, home screen shown/left. Triggers switches, the fallback, Wi-Fi MAC learning, and the touch reader. |
| `/data/btswitch/btswitch-fast.sh` | The restart (below). |
| `/data/btswitch/btswitch-gate.sh` | The Wi-Fi gate (below), one pass per second. |
| `/data/btswitch/btswitch-touch.sh` | Touchscreen reader for the tile, home screen only (below). |
| `/data/btswitch/{btswitch.conf, wifimap, tile.conf}` | Phones + names, learned BT→Wi-Fi MACs, tile touch area. |
| `/tmp/btswitch.log` | Every switch, block, connect and learn event (RAM: kept across fast switches, lost on reboot). |

### Fast switch: restarting `sdvcam` alone

Measured: kill `sdvcam` → Bluetooth connected +8 s → CarPlay up **+11 s**. The
restart had to clear three hurdles, each found the hard way:

1. **Hardware watchdog.** `sunxi-wdt`, 10 s timeout, `state=active`, fed by
   `sdvcam`'s `WatchDog` thread. Writing `0` to `/sys/class/watchdog/watchdog0/switch`
   does **not** disarm it. The first attempt died between killing and restarting
   `sdvcam` (the script was tied to the `adb shell` session) and the watchdog
   rebooted the unit. Rule: run detached (`setsid`) and keep the gap short — the
   final script's gap is ~2–3 s. A failure is harmless: the switch is written to
   `setting.lua` before the kill, so even a watchdog reboot lands on the new phone.
2. **Stale hotspot.** `sdvcam` starts its own `hostapd`/`udhcpd`. If the old ones are
   still running, they keep `wlan0` and the control socket: the new `sdvcam` logs
   `wpa_ctrl_open error! PATH:/var/run/hostapd/wlan0` every 2 s, Bluetooth connects
   but **CarPlay never comes up**. Kill both first.
3. **Environment.** `sdvcam` needs `LD_LIBRARY_PATH=/usr/lib/eyesee-mpp:`, the
   `TSLIB_*` variables, `SCREEN_INFO`, etc. Copied from `/proc/<pid>/environ` of the
   running instance and replayed with `env -i`, rather than hard-coded.

`sdvcam` also restarts its helpers itself (`STOP-/START-TCLINKAPP`,
`START-IPCBTSAPP` via `tc_daemon`), so nothing else needs restarting.

The new watcher is started **before** the new `sdvcam`: a phone reconnected ~1 s
after `sdvcam` started, before a later-started watcher had begun reading, and the
"connected" event was missed.

### Wireless CarPlay is decided on Wi-Fi, not Bluetooth

The first fast-switch test "switched" but CarPlay stayed on the other phone.
`/proc/net/tcp` showed every CarPlay connection going to the *old* phone's IP,
although Bluetooth and the CarPlay handshake had gone to the new one.

- Bluetooth is only the introduction (it hands the phone the hotspot
  credentials). The CarPlay session runs over the unit's Wi-Fi, and **the unit
  accepts whichever iPhone reaches it there first.**
- An iPhone that remembers the `CARLINK-…` hotspot rejoins on its own within
  seconds of the hotspot coming back, and can win.
- After a reboot, a phone even started CarPlay **purely over Wi-Fi with no
  Bluetooth connect at all** (`AP-STA-CONNECTED` → `LYLINK_LINK_ESTABLISH` 4 s later).

So the Bluetooth target alone does not decide which phone gets CarPlay — the
stock firmware has the same race, which is part of why the "turn off Wi-Fi"
dance was needed.

### The Wi-Fi gate

The firmware has no `iptables`, `ebtables`, `ip`, `iw`, `arp`, `nc`, `od` or
`hostapd_cli`. What works: **busybox `route add -host <ip> reject`**. The unit
stops answering that IP, so the phone can stay on the hotspot but cannot start
CarPlay (a running session drops within seconds).

- **Learning which Wi-Fi MAC belongs to which phone.** iPhones use a private Wi-Fi
  MAC unrelated to the Bluetooth address. Rule: the first station that joins
  within 20 s of the selected phone's Bluetooth connect is that phone. A MAC
  already linked to the *other* phone is never re-assigned (a phone that rejoins
  on its own can't get itself mislearned). Unknown devices are never blocked.
- **ARP flush.** Restarting the hotspot flushes the kernel ARP table, so a blocked
  phone looked "gone" and was unblocked for the ~8 s it took to rejoin — long
  enough to grab CarPlay (seen live). The gate now remembers IP→MAC in RAM;
  `udhcpd` hands each phone the same IP again.
- **Single source of truth.** Two gate passes (the loop and a one-off pass during a
  switch) once overlapped and undid each other's blocks. The gate now reads the
  kernel route table on every pass, and the fast switch stops the loop around its
  own pass.
- awk pitfall: with an empty first file, `FNR == NR` is also true for the second
  file; use `FILENAME == ARGV[1]`.

Limit: the non-selected phone **stays associated** to the hotspot — same as stock.
Removing it needs `hostapd`'s deny list (`hostapd v2.7-devel`, no CLI on the unit).

### The tile: no menu, touch-read

Tiles are config-only, so the first tile was an `AudioOutputPanel` (its opening is
logged). But the menu then stayed on screen, frozen, for the ~3.4 s until the new
`sdvcam` drew — killing `sdvcam` quickly didn't help, because what's visible is the
last frame. Blanking it from a script is not possible:

- The panel is mounted rotated. `/dev/fb0` (1600×600×32) is **not** the visible
  layer; the display engine shows a separate 600×1600 UI buffer (`ch2`) over the
  video layer (`ch0`) — see `/sys/class/disp/disp/attr/sys`. Zeroing `fb0` has no
  visible effect; `fb0/blank` is ignored; there is no backlight sysfs.
- ⚠️ **Do not use `/sys/class/disp/disp/attr/capture_dump`** on a live unit: one
  write froze the video layer and dropped the running CarPlay session until a
  reboot.

Final design: the tile is a do-nothing **`NullPanel`**, and taps are read from the
touchscreen directly.

- Touchscreen: `/dev/input/event2` (`gt9xxnew_ts`, Goodix, protocol-A multitouch:
  `BTN_TOUCH`, `ABS_MT_POSITION_X/Y`, `SYN_MT_REPORT`), coordinates in landscape
  1600×600 like the UI. (`TSLIB_TSDEVICE=/dev/input/event3` in `sdvcam`'s
  environment is the ambient light sensor, not the touchscreen.) Every reader gets
  every event, so `sdvcam` is unaffected.
- Decoding without `od`/`xxd`: read one 16-byte `input_event` with
  `dd bs=16 count=1` and print it with `busybox hexdump -v -e '4/4 "%d "'`
  (sec, usec, `type | code<<16`, value).
- The reader runs **only while the home screen is up** (`LauncherPanel.cpp Show`
  starts it; any other `*Panel.cpp Show` stops it), never during CarPlay.
- It signals the watcher by writing straight into the log device:
  `printf '\004btswitch\000TILE_TAP\000' > /dev/log_main` → `I/btswitch: TILE_TAP`.
- Tile area measured from taps at the tile's edges (`tile.conf`, 4-tile layout).
- busybox `kill` rejects `--`; a process group is killed with `kill -TERM -<pgid>`
  (the wrong form once left a second reader running, so each tap fired twice).

An earlier stopgap replayed a recorded tap on the side home button into
`/dev/input/event2` to close the menu before the restart. It worked, but was
dropped: during an automatic fallback the screen is CarPlay, where an injected tap
would land in CarPlay's dock.

### Caption with names

`sdvcam` re-reads `res/lang/zh-EN.xml` on every start, and every switch restarts
it. `S11btswitch` rewrites `ml_switch_phone` to `Switch to <name of the other
phone>` before `sdvcam` starts. Name: `NAME_A`/`NAME_B` from the SD card (reduced
to `[A-Za-z0-9 '._-]`, max 18 chars, safe to source and to put in XML), else the
phone's Bluetooth name from `bluetooth_sink_device_list.lua` (one phone was stored
without a name — just its address), else the address tail. The file is rewritten
only when the caption changes (flash wear; the overlay is ~88 % full).

### Timings (live, 2026-12-02)

| | Tap → BT connected | Tap → CarPlay |
|---|---|---|
| Fast switch, to second phone | 7 s | 12 s |
| Fast switch, back | 6 s | 9 s |
| Full reboot (v1) | — | ~40 s |
| Gate cuts a wrong-phone session → target takes over | — | 11 s, no restart |

### Test plan (still to do)

1. **Automatic fallback, for real.** Select the phone that isn't in the car (or has
   Bluetooth off), restart, and wait ~3 min without touching anything. Expected
   in `/tmp/btswitch.log`: two connect failures → `switch (fallback)` → the present
   phone connects. Then make the present phone fail too and confirm it does **not**
   fall back a second time.
   *Logic already checked in a sandbox:* a copy of the watcher was run with all
   paths under `/tmp` and the switch stubbed, fed fake log lines on the unit.
   All 7 scenarios behaved as designed:
   - two failures → switch;
   - already a fallback boot → stay;
   - phone connected first → no switch;
   - CarPlay over Wi-Fi first → no switch;
   - `AUTO_FALLBACK=0` → nothing;
   - one failure only → wait;
   - after a tile switch → fallback allowed.

   What remains is the real radio behaviour.
2. **The 5-retry budget.** Leave an absent target retrying past the 5th attempt;
   check for `remove it` in `logcat` and compare `bts_sink.tlv` against the backup
   (must be byte-identical).
3. **Session end.** With CarPlay running, take the phone out of range; capture
   what the unit does (`OnRequireBtStatusCmd state=1`? re-page the target?).
4. **Cold boot with both phones in the car**, several times: CarPlay must land on
   the selected phone every time (Wi-Fi race at boot; the gate's IP memory is
   empty after a reboot until it sees each phone once).
5. **SD-card edits on the road:** change names / swap A and B / `AUTO_FALLBACK=0`;
   confirm the next switch picks them up and a malformed file is ignored.
6. **Wi-Fi MAC rotation:** if iOS rotates a phone's private Wi-Fi address, confirm
   the watcher re-learns it (log: `learned Wi-Fi address of …`).
7. Optional builds:
   - **Kick the non-selected phone off the hotspot.** The `hostapd` here is
     v2.7-devel. It accepts `macaddr_acl`/`deny_mac_file` and the control commands
     `DEAUTHENTICATE`/`DISASSOCIATE`, but has no `DENY_ACL`. There is also no
     `hostapd_cli`, so it would have to be done through the
     `/var/run/hostapd/wlan0` socket.
   - The conf is generated by `sdvcam` from format strings in the binary, with no
     template on disk. A deny list would have to be appended after `sdvcam`
     writes it.
   - Not tested live yet: CarPlay was active, and a `hostapd` restart would drop it.
   - **A true no-restart switch:** the pipe framing is now decoded (see above).
     What remains is the live check described there.

## Side note: SD-card code execution

`/usr/bin/tclink.sh` runs `/mnt/extsd/tclink/tclink` (SD card) or
`/mnt/udisk/tclink/tclink` (USB stick) **as root** if present, before falling back
to `/usr/bin/tclink`. That is useful for testing a modified `tclink` without
reflashing. It also means anyone who can insert a card can run code on the unit.
