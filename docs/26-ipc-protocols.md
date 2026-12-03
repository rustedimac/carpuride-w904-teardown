# 26 — IPC protocols between the userspace daemons (FIFOs, UNIX sockets, TcRPC, BTS link)

Static analysis of how `sdvcam`, `tc_daemon`, `bts_daemon`, `tclink`, `udev_handler` and `libtcrpc` talk to each
other. It extends doc 14 (which decoded the BTS pipe framing and left the FIFO direction open) and doc 18 §4
(which lists the `/tmp/event` endpoints). Three workers covered overlapping ground (called W3, W4, W5 below, after
their finding ids `w3/NNNN`, `w4/NNNN`, `w5/NNNN`). Where they disagree, both claims are kept in
[Conflicts for review](#conflicts-for-review) and nothing is resolved.

Confidence tags: **[static]** read from binaries or rootfs files, **[inferred]** follows from static evidence but
was not seen directly, **[needs-runtime]** needs the powered unit. Addresses are in the stripped ARM binaries named
in each row. `sdvcam` and `bts_daemon` each carry their own copy of the `IPCLink*` classes, so the same function
has a different address in each binary. No secret values appear here; locations of secrets are cited by finding
only.

## 1. Endpoint map

| Endpoint | Kind | Created by | Direction | Protocol | Tag |
|---|---|---|---|---|---|
| `/dev/tc-daemon-fifo` | FIFO, created with mode 0777 but **0755 live** (umask; root-only writers, doc 29 §18.1), on devtmpfs (recreated every boot) | `tc_daemon` | `sdvcam` to `tc_daemon` | ASCII line plus CR LF (section 2) | static (w3/0005, w4/0009) |
| `/tmp/event/unix.domain` | AF_UNIX stream, `listen(5)` | `sdvcam` (`EventManager::InitUdevMonitor` 0xe1778) | `udev_handler` to `sdvcam` | 8-byte hot-plug message (section 3) | static (w3/0006, w4/0009) |
| `/tmp/event/btssinklink_cmd.domain{read,write}` | FIFO pair | `bts_daemon is_sink=1` (service) | `sdvcam` to `bts_daemon` on `…read`; replies and events back on `…write` | IPCLinkCmd frames (sections 4-6) | static (w3/0007, w4/0006, w5/0003) |
| `/tmp/event/btssourcelink_cmd.domain{read,write}` | FIFO pair | `bts_daemon is_sink=0` | same direction rule | same | static; exists only with BT audio-out enabled |
| `/tmp/event/btssourcelink_flow.domain{read,write}` | FIFO pair | source `bts_daemon`, told by BTS cmd 101 | `sdvcam` and source `bts_daemon` | IPCLinkFlow frames (section 7) | inferred (w3/0011) |
| `/tmp/event/btscrosslink_flow.domain{read,write}` | FIFO pair | source `bts_daemon` | sink and source `bts_daemon` | IPCLinkFlow frames | inferred (w3/0011) |
| `/tmp/tclink_cmd.domain`, `/tmp/tclink_data.domain` | AF_UNIX stream | `tclink` (`TcRPCServer::setLocalSocket` 0x199c8, 0x19aa0) | `sdvcam` (libtclink) is the client | TcRPC (sections 8, 9) | static (w3/0012, w3/0013) |
| TCP `<gateway>:24465` (literal 90001) | TCP | `sdvcam` `RpcManager::StartServer` 0x119cc8 | any station on the AP | TcRPC (section 10) | port static, not running in the live capture |
| `/var/run/mdnsd`, `/var/run/hostapd/wlan0`, `/var/run/wpa_supplicant/wlan0`, `/dev/log_main`, `/dev/watchdog` | sockets and devices (standard protocols) | various | various | dns_sd, hostapd ctrl, wpa_ctrl, Android logger | static (w3/0019) |

Files used as signalling [static, w3/0019]: `/var/run/udhcpd.leases` (udhcpd to libtccp inside `tclink`), the
`/etc/flag_*` debug switches, and `/mnt/{extsd,udisk}/tclink/tclink.sh` (run as root by `tc_daemon`, section 2).

TCP listeners in the one live capture (`diag/w904diag-20261202-0921/net_tcp_after.txt`): 5037 and 5555 on all
interfaces (adbd, the latter from the overlay hook), 4334 on the gateway address (literal in `libtccast.so` 0x1447c),
and 7000 on all interfaces (literal also in `sdvcam` 0x1cff0c/0x2bf494). Port-to-process ownership comes from
literals only [inferred, w3/0019].

## 2. `tc_daemon` command FIFO

Corrects doc 14 (Components table) and doc 18 §4; see [Doc corrections](#doc-corrections).

**Transport [static; w3/0005, w4/0009].** `tc_daemon` `mainNormal` 0x11400 does `mkfifo` (0x11498, mode 0x1ff, EEXIST
tolerated), then `open(O_RDWR)` (0x114bc) so the FIFO never reports EOF. It sleeps in `epoll_wait` (3 s timeout),
reads up to 2048 bytes (0x11690) and splits on CR LF (0x116b4-0x116d8). It imports no socket functions. `sdvcam`
`TcDaemonManager::getFd` 0x3474b0 and `sendCmd` 0x347510 (under a mutex) do `open(O_WRONLY)`, one `write()` of
`cmd + "\r\n"`, `close()`. Live log `diag/logcat-20261202-1105`: `sendCmd write len=88` for an 86-character command
(`onCmd … len=86` on the `tc_daemon` side). There is no reply channel.

**Framing [static; w3/0005].** Each line goes to `onCmd` 0x1134c without a terminating NUL. `onCmd` does a `strncmp`
prefix match against an 8-entry table at 0x23de8; the first match wins and trailing text is passed on as arguments.

| Prefix | Handler action |
|---|---|
| `START-LYLINKAPP` | `system("/usr/bin/lylink.sh &")`; target absent on this image |
| `STOP-LYLINKAPP` | `killall -9 mdnsd`, `killall -9 lylinkapp` |
| `START-IPCLYLINKAPP` | `/usr/bin/lylink_daemon &` (output to `/dev/null` unless `/etc/flag_lylink_daemon_log`); target absent |
| `STOP-IPCLYLINKAPP` | `killall -9 lylink_daemon` |
| `START-IPCBTSAPP<args>` | needs line length > 17; builds `/usr/bin/bts_daemon %s &` from the text after byte 15; `system()` |
| `STOP-IPCBTSAPP<args>` | needs line length > 16; builds a `ps`/`grep`/`xargs kill -9` pipeline from the text after byte 14 |
| `START-TCLINKAPP` | runs the first existing of `/mnt/extsd/tclink/tclink.sh`, `/mnt/udisk/tclink/tclink.sh`, else `/usr/bin/tclink` |
| `STOP-TCLINKAPP` | `killall -9 mdnsd`, `killall -9 tclink` |

Handlers sit at 0x10f78, 0x10fa0, 0x10fb0, 0x10fd8, 0x10fe8, 0x1102c, 0x111a0, 0x112e0.

Commands `sdvcam` actually sends (strings in `sdvcam`, confirmed by the live log): `START-IPCBTSAPP is_sink=1
rtl8733bs /dev/ttyS1 is_enable_music=1 is_enable_voicecall=1`, the same with `is_sink=0`, `STOP-IPCBTSAPP
is_sink=1|0`, `STOP-TCLINKAPP`, `START-TCLINKAPP`. Around a `tclink` restart `sdvcam` deletes
`/tmp/tclink_cmd.domain` and `/tmp/tclink_data.domain`; `LinkTcV2` (lambda 0x36adc8) repeats stop/start up to 5
times [static; w3/0005, w4/0009].

**Safety note [static; w3/0005, w4/0009].** `<args>` goes unescaped into a root `system()` line. The code asks for mode
0777, but live the FIFO is 0755 (doc 29 §18.1), so only root can write it; any process that can open it can run commands as root by putting shell metacharacters in the argument
text. Treat this as a documented hook, and as a reason not to expose a shell to untrusted users. The SD-card
`tclink.sh` path (root exec of a script from vfat media) is the same mechanism (summarised in w3/0022; the
underlying finding is outside this document's file list).

Encoding: ASCII text plus `0D 0A`, one `write()` (below PIPE_BUF, so atomic). Decoding: split the stream on `0D 0A`.

## 3. udev hot-plug messages (`udev_handler` to `sdvcam`)

**Path [static; w3/0006].** `udevd` runs `/usr/bin/udev_handler <action> <type> [arg3] [arg4]` from
`etc/udev/rules.d/10-local.rules`. `udev_handler` main 0x10878 connects as a non-blocking AF_UNIX stream client to
`/tmp/event/unix.domain` (sender 0x10d00), writes exactly 8 bytes and exits. `sdvcam` is the server
(`InitUdevMonitor` 0xe1778: unlink, bind, `listen(5)`, epoll; `TryEvent` 0xe1a18 accepts and reads up to 128 bytes,
log `udev msg:0x%02x, value:0x%02x`; `HandleEvent_` 0xe28c8).

**Message.** Byte 0 = TYPE or ACTION, byte 1 = value, bytes 2-7 zero. The sender copies with `strncpy(…, 8)`, so every
byte after the first 0x00 is forced to 0.

| `type` argv[2] | TYPE | `action` argv[1] | ACTION |
|---|---|---|---|
| `sd` | 0x10 | `add` | 1 |
| `udisk` | 0x20 | `remove` | 3 |
| `hdmi` | 0x30 | anything else | 5 |
| `cvbs` | 0x40 | | |
| `usb2host` | 0x50 | | |
| `vin` | 0x60 | | |
| `ts` | 0x80 | | |
| other | 0x00 | | |

Special cases [static]: `sd`/`udisk` with `add` first creates `/mnt/extsd` or `/mnt/udisk` (0755). `vin` is sent only
if argv[3] contains `video`; byte 1 is N from `sscanf("video%d")`. The `vin-hotplug` rule passes `%E{HOTPLUG}`, which
probably lacks `video`, so that rule likely sends nothing [inferred]. `ts` is sent only with argc == 5: argv[3] equal
to `"1"` gives byte 0 = 0x87, otherwise byte 0 = 0x86 and bytes 1.. carry argv[4] (at most 7 bytes survive).
Examples: SD inserted `11 00…`, SD removed `13 00…`, camera `video2` added `61 02 00…`, HDMI plugged `31 00…`.

`HandleEvent_` acts only on 0x11 and 0x13 (storage notifier, inserted or removed) and 0x61 and 0x63 (`VIN_INSERT`,
`VIN_REMOVE`, channel = byte 1). Codes for udisk, hdmi, cvbs, usb2host and ts are delivered but not acted on in this
handler [inferred from the compare chain].

## 4. IPCLinkPipe: which FIFO carries which direction

Answers the open item in doc 14. W3, W4 and W5 agree on everything in this section.

`IPCLinkPipe(path, is_service)` creates two FIFOs, `path + "read"` and `path + "write"`, named **from the service's
point of view** [static]:

| Role | opens O_RDONLY | opens O_WRONLY |
|---|---|---|
| service (`is_sevice:1`, `bts_daemon`) | `<path>read` | `<path>write` |
| client (`is_sevice:0`, `sdvcam`) | `<path>write` | `<path>read` |

So **`sdvcam` to `bts_daemon` commands go into `/tmp/event/btssinklink_cmd.domainread`**, and `bts_daemon` to `sdvcam`
events and ACK bytes come back on `…domainwrite`. The source role uses `/tmp/event/btssourcelink_cmd.domain`.

Evidence: `sdvcam` `IPCLinkPipe` ctor 0x2d62c0, `PipeInit` 0x2d5a8c, `Close` 0x2d5574 (w3/0007, w4/0006);
`bts_daemon` ctor 0x8fe98, `PipeInit` 0x8f664, `BtsLinkSevice` ctor 0x3a2e0-0x3a318 (`mov r2,#1` before the pipe
ctor) (w5/0003); vtables `_ZTV11IPCLinkPipe` 0x4cba30, `_ZTV18IPCLinkCmdDataLink` 0x4cb980 (w4/0006). Live log order
(`diag/logcat-20261202-1105`): `sevice mkfifo:…domainread`, then `client openfifo:…domainread` (the client's first
successful open is its write end).

Lifecycle [static]:

- The service does `mkfifo(…, 0666)` (umask applied) on the read FIFO and opens it, then the same for the write FIFO.
  `open()` on a FIFO blocks until the peer opens, so the two sides rendezvous on each FIFO in turn.
- The client retries `open()` 60 times at 200 ms (about 12 s), logging `open fifo(%s) wait(%d)` (w3/0007, w4/0006).
- `Close()` on either side removes both FIFO files (w3/0007; `bts_daemon` uses the same class, string
  `path:%s, is_sevice:%d` xref 0x8c540/0x8ff20). The files therefore exist only while `bts_daemon` runs.
- `SIGPIPE` is ignored, so a write after the peer died returns EPIPE.
- A third process can open `…domainread` O_WRONLY while it exists and will not block, because `bts_daemon` holds the
  read end (w4/0006). Replies and ACKs go to `…domainwrite`, which only `sdvcam` reads.
- `bts_daemon` field layout (w5/0003, static): read path at `+0x34` = `path+"read"`, write path at `+0x4c` = `path+"write"`
  for the service (swapped for a client); read fd at `+0x68`, write fd at `+0x6c`. The `BtsLinkSevice` ctor passes
  `is_service=1` for the cmd pipe (`mov r2,#1` before the call to 0x8fe98), so `bts_daemon` is always the service.
  The boot log shows `sevice openfifo:...domainread`, then `...domainwrite`, with `is_sevice:1`.
- Because the FIFOs are mode 0666 (minus umask), any local process can write frames into `...domainread` while
  `bts_daemon` runs (w5/0003, static). The live permissions are not yet checked (see checklist).
  **Corrected (doc 29 §3):** live they are 0644 (`prw-r--r--`, root:root), so only root can write them.
- An `IPCLinkSocket` transport exists in the same class (`sdvcam` 0x2d24f4..0x2d2c58); no use with a path was found in
  this image [static; w3/0007].

## 5. IPCLinkCmd frame format, ACK and retransmit

Doc 14's data frame is confirmed by all three workers (checksum routine at `sdvcam` 0x2d245c and `bts_daemon` 0x91454,
read in disassembly: byte sum, then `mvn`, `uxtb`). What doc 14 lacks is the control-byte layer.

```
data frame (msg type 0):   2E | cmd | len u32 LE | payload[len] | csum = ~(sum of bytes 1..5+len) & 0xFF
control frame (types 1-4): one byte, no header
```

| type | byte | Meaning per W3 and W5 (W4 disagrees, see C4) |
|---|---|---|
| 1 | 0xFF | ACK: receiver queued a good frame |
| 2 | 0xF0 | NAK, checksum error (`ParseIPCLinkFrame` returns -4) |
| 3 | 0xF3 | NAK, other parse failure |
| 4 | 0xFC | generator exists, no producer found, receivers ignore it |

Evidence [static]: `sdvcam` `GenerateIPCLinkFrame` 0x2d2ef8, `ParseIPCLinkFrame` 0x2d3080, stream scanner 0x2d3794,
`readThread` 0x2d3980, `writeThread` 0x2d3cfc/0x2d40cc (w3/0008, w4/0006); `bts_daemon` 0x8cb80, 0x8cd08, scanner
0x8d41c, `readThread` 0x8d608, `writeThread` 0x8dd54 (w5/0004). Strings `checksum error!` (0x8cdc0),
`id:%s, rewrite_count:%d` (0x8da44), `rewrite_count > 3` (0x8da80).

`bts_daemon` reaches the checksum through vtable `_ZTV18IPCLinkCmdDataLink` 0xe54bc, slot 6 (code at 0x91454; Ghidra's
first pass did not create the function, the second pass did, see doc 24 section 6). Decompiled, both copies (`sdvcam`
0x2d245c, `bts_daemon` 0x91454) are the same 44-byte routine: add up the bytes into an 8-bit sum and return its bitwise
NOT, which confirms the formula above [static]. The repeated `IPCBTSLINK_CMD_SPP_CONNECT id:5` lines in the live
capture are discussed in C8 (w5/0004).

**Receiver** (byte-by-byte scanner): `0x2E` parses a frame; a good frame is queued, then ACK 0xFF is sent; a checksum
mismatch sends 0xF0, another failure 0xF3, and the scanner skips one byte. An incoming 0xFF drops the pending frame and
wakes the writer. Incoming 0xF0, 0xF3 and 0xFC are consumed with no action (mask 0x1009 in `bts_daemon` 0x8d41c). Any
other byte is skipped (resynchronisation).

**Sender**: control frames go out before data and never wait for an ACK. One data frame is in flight at a time
(`bts_daemon` field +0xd8). With no ACK within about 100 ms it is written again (log `rewrite_count`); after
`rewrite_count > 3` it is dropped and the error callback fires with `(1,0)`. A `write()` error drops the frame and
calls `(0,0)`.

**Robustness [static; w3/0008, w5/0004].** `ParseIPCLinkFrame` reads `len` and the checksum at `6+len` without checking
how many bytes were received, so a partial frame shows up as a checksum error and a bad length reads past the buffer.
Frames carry no sequence number, so a retransmitted command runs again.

**Injection (doc 14 option B).** A frame injected into `…domainread` is ACKed by `bts_daemon` with 0xFF on
`…domainwrite`, which `sdvcam` reads. The injector gets no confirmation. How harmful the stray ACK is, is disputed
(conflict C3). Example with a fake address: CONNECT is `2e 0a 12 00 00 00`, the 18-byte string
`"AA:BB:CC:DD:EE:FF\0"`, then checksum `97` (recomputed by W3).

## 6. BTS link commands and events

These ride inside the frames of section 5 on the FIFOs of section 4. Message object in `sdvcam` (ctor 0xd3228):
28-byte allocation holding `{u8 type=0, u8 cmd, u32 len, u8 *data}`, command byte at +1 and length at +4
(w3/0009, w4/0011).

### 6.1 sdvcam to bts_daemon

Dispatcher `BtsLinkSevice::OnParserInfo` 0x3b05c, 107-way jump table at 0x3b0a4. Each case copies a **fixed** payload
size regardless of the frame `len`. Wrappers 0x3ac00-0x3ae70 call `BtsManager`; internal commands are queued until the
ready flag is set and flushed when `sdvcam` sends cmd 1 (w5/0005, `bts_daemon` 0x1afc0). W3 and W5 agree on this table
except where a conflict id is shown. Payload layouts [static] (w3/0009, w5/0005):

| cmd | Name (from log strings) | Payload | `sdvcam` sender | Notes |
|---|---|---|---|---|
| 0 | `MANAGER_CONTROL_INIT` | 516 B: `char name[256]; char base_name[256]; u32 serial_cnt` | 0xd53f8 | live base name `Carpuride_BT-`, count 4 |
| 1 | `…SYNC_COMMAND_PROCESS` | none | | flushes queued commands |
| 2 | `…SETBTFULLNAME` | 256 B name | 0xd3748 | |
| 3 / 4 | `…OPEN` / `…CLOSE` | none | | |
| 5 | `…DISCOVERABLE` | u32 | 0xd3858 | |
| 6 | `…REMOVEDEVICE` | 18 B `"XX:XX:XX:XX:XX:XX\0"` | 0xd39a0 | |
| 7 | `…REMOVEALLDEVICE` | none | | wipes all pairings; see C1 for how `sdvcam` sends it |
| 8 / 9 | `…START_SCAN` / `…STOP_SCAN` | none | | see C1 |
| 10 | `…CONNECT` | 18 B address | 0xd3c40 | address must be longer than 16 chars |
| 11 | `…DISCONNECT` | none | | see C1 |
| 12 | unnamed (UPDATE_UUIDS per W5: SDP query of the connected phone) | none | | |
| 13 / 14 | unnamed (A2DP-side connect / disconnect) | 18 B address | 0xd3e20 (13) | |
| 15 / 16 | unnamed | 18 B | | stubs that return 0 |
| 46 / 48 | unnamed | none | | set mode then start; 300 ms A2DP-sink player-status timer |
| 52 / 53 / 54 | unnamed (A2DP sink / AVRCP controls) | none | | |
| 55 | unnamed | u32 | 0xd3f74 | |
| 62 / 63 | unnamed (HFP-HF controls) | none | | |
| 64 / 65 | `VOICECALL_SINK_CONTROL_AUDIO_START_STREAM` / `_STOP_STREAM` | u32 mode / none | 0xd61b8 (64) | |
| 71 / 72 / 73 | unnamed (A2DP source); 73 takes u32 | none / none / u32 | 0xd40b4 (73) | |
| 78-82 | unnamed | none | | internal codes 98, 100-103 (0x62, 0x64-0x67) |
| 85 / 86 | `VOICECALL_SOURCE_CONTROL_AUDIO_START_STREAM` / `_STOP_STREAM` | none | 0xd6358 (85) | |
| 91 | `SPP_CONNECT` | 59 B: `u32 id; char a[18]; char b[37]` (address and UUID strings) | 0xd447c | |
| 92 | `SPP_DISCONNECT` | u32 id | 0xd458c | |
| 93 | `SPP_WRITE` | `u8 id; u32 len LE; data[len]; 0x00` (len+6 B) | 0xd332c | reshaped to `{id, ptr, len}` by the dispatch layer 0x3d94c (bounds check `len+5 < 0x9c4`) [static] |
| 97 / 98 / 99 | `BLE_ADV_ENABLE` (u32) / `BLE_ADV_PARAMS` (14 B) / `BLE_ADV_DATA` (`u8 len; data`) | | 0xd3414 (99); generic senders 0xd5dec, 0xd5c68 for 97, 98 [inferred] | |
| 100 | **1-byte envelope** | 1 B sub-command | 0xd32b8, 0xd32d4 | unwrapped by the dispatch layer 0x3d94c: `OnParserInfo` runs case `data[0]`, never case 100 (C1, resolved) |
| 101 / 102 | start / stop flow audio | 260 B `char flow_path[256]; u32 is_service` / none | 0xd6190, 0xd6250 | section 7 |
| 103 | unnamed | none | 0xd328c | ignored by `OnParserInfo` |
| 106 | raw passthrough | variable | | gating disputed, C9 |

Ignored codes in `bts_daemon` (fall to `break`): 17-45, 47, 49-51, 56-61, 66-70, 74-77, 83, 84, 87-90, 94-96, 100,
103-105. Case 100 is dead only because cmd 100 never reaches the switch as 100 (see below).

**Dispatch layer between the pipe and `OnParserInfo` [static; `bts_daemon` 0x3d94c, called from the receive consumer
0x3dabc].** It picks the code passed to `OnParserInfo` (vtable slot +8): cmd 100 becomes `data[0]` (the generic 1-byte
envelope); cmd 99 `BLE_ADV_DATA` is passed with `len+1`; cmd 93 `SPP_WRITE` is reshaped to `{id, u32 len, data}`; every
other cmd byte is passed as is. So on the wire, `sdvcam` sends DISCONNECT, REMOVEALL, START_SCAN and STOP_SCAN as cmd 100
with sub-codes 0x0b / 7 / 8 / 9 (builder 0xd32b8; 23 `sdvcam` call sites use it, including SYNC = 1 and the payload-less
A2DP / AVRCP / HFP / call controls). The "payload: none" entries above describe the handler, not the wire frame.

**Internal command codes and queueing [static; w5/0005, `bts_daemon` 0x21150, 0x1afc0, API 0x1bdac-0x1cbcc].**
`OnParserInfo` calls a wrapper (0x3ac00-0x3ae74) that calls a `BtsManager` API function, each of which pushes an
internal code; `BtsManager::CommandRecivedCallback` (CommandProcess, 0x21150) executes it. Mapping from W5:

| IPC cmd | internal code | IPC cmd | internal code |
|---|---|---|---|
| 0 INIT | DoInit 0x3a888 (not queued) | 52 / 53 / 54 | 0x42 / 0x43 / 0x44 |
| 2 SETBTFULLNAME | 0 | 55 | 0x45 |
| 3 / 4 OPEN / CLOSE | 1 / 2 | 62 / 63 | 0x4d / 0x4e |
| 5 DISCOVERABLE | 3 | 64 / 65 (voicecall sink start / stop) | 0x4f / 0x50 |
| 6 REMOVEDEVICE | 4 | 71 / 72 / 73 | 0x58 / 0x59 / 0x5a |
| 7 REMOVEALLDEVICE | 5 | 78-82 | 0x62, 0x64, 0x65, 0x66, 0x67 |
| 8 / 9 SCAN start / stop | 6 / 7 | 85 / 86 (voicecall source) | 0x68 / 0x69 |
| 10 CONNECT | 8 (also sets connect-pending flags +0x20/+0x24) | 91 / 92 / 93 SPP connect / disconnect / write | 0x30 / 0x31 / 0x35 |
| 11 DISCONNECT | 9 | 97 / 98 / 99 BLE adv enable / params / data | 0x2d / 0x2b / 0x2c |
| 12 | 10 (SDP query of the connected phone) | 106 (sink only) | 0x56 |
| 13 / 14 | 0xb / 0xc | 46 / 48 | 0x3a / 0x3d, plus 300 ms player-status timer |

Codes 15 and 16 are stubs that return 0; cmd 101 opens the flow link `BtsLinkSeviceFlowAudio` (0x3a580) and 102 stops it.
The name "UPDATE_UUIDS" for cmd 12 is W5's label; there is no log string for it (see C12).

**Commands wait until BTstack is ready.** Internal commands go into a deque (`+0xec`) and are signalled with a 1-byte
write to a self-pipe (`+0x2fc`), but only once the ready flag (`+0xc8`) is set (0x1afc0). Anything sent before READY
stays queued until `sdvcam` sends cmd 1 (SYNC_COMMAND_PROCESS). The capture shows this as `Command size:4` right after
READY [static; the capture match is inferred] (confirmed live, doc 29 §11.2). W5 also notes that the vendor binding object may gate the ready flag
(doc 24 section 4, inferred).

**CONNECT behaviour [static; w5/0005, `bts_daemon` 0x21150].** Not connected: `hci_create_connection`, target kept at
+0x94. Already connected: logs `CONNECT fail, it is connected`; **if the address differs it disconnects the current
phone** (0x72598) and raises event 0x21 (CONNECT_FAILED). Sending CONNECT for phone B while A is connected therefore
drops A. Whether `sdvcam` then retries is needs-runtime.

**SPP path [static; w3/0009, w3/0013].** The iAP2 handshake runs: `tclink` event 15 (`OnConnectSpp`) to `sdvcam`, BTS
cmd 91 to `bts_daemon`, iAP2 bytes in `tclink` event 16 then BTS cmd 93, and back as BTS event, then `ITcLinkCmd`
method 20 (`btSppData`). Doc 14's `btSPPConnect id:5` is this path. Wi-Fi credentials travel in these buffers, and
`bts_daemon` logs SPP buffers in hex, so saved logcats can hold them (location only; see w5 ledger 0009 and w3 ledger
0015, outside this list). (Live SPP_CONNECT / SPP_WRITE sequence with iAP2 markers: doc 29 §11.3.)

### 6.2 bts_daemon to sdvcam

Two descriptions exist and they are not reconciled (conflict C2). W3 reads the `sdvcam` dispatcher (`BtsLinkClient`
0xd6a54, jump table 0xd6a90, codes 17..108). W5 reads the sending side (`BtsLinkSevice::onInfo` 0x3c128; senders
0x39f08 status, 0x3de78 18 B, 0x3df40 256 B, 0x3db24 scan list; message ctor 0x3d904).

W3 names, as code numbers in the `sdvcam` dispatcher [static]: 17 `MANAGER_READY`, 18 `NAME_CHANGED` (lambda 0xd2424),
19 `REMOTE_NAME_CHANGED` (0xd261c), 20 `LOCAL_ADDRESS_CHANGED` (0xd2698), 21 `PRE_REMOTE_ADDRESS_CHANGED` (0xd2714),
22 `REMOTE_ADDRESS_CHANGED` (0xd2790), 23 `OPENED`, 24 `CLOSED`, 25 `SCAN_RESULT`, 26 `PAIRED_SUCCESS`, 27 `PAIRED_FAILED`,
30 `CONNECTED name:%s` (0xd248c), 31 `DISCONNECTED` (0xd2504). Codes 28, 29, 32-45, 47, 49, 51, 56-61, 66-70, 74-77, 83,
84, 87-90, 94-96, 108 are handled but unnamed (A2DP/AVRCP/HFP state, media metadata, SPP data,
`IPCBTSLINK_CMD_ERROR para0:%d` lambda 0xd259c, `MANAGER_CONNECT_FAILED`). The live boot order (`LOCAL_ADDRESS_CHANGED`,
`NAME_CHANGED`, `READY`, `PRE_REMOTE_ADDRESS_CHANGED`, `REMOTE_ADDRESS_CHANGED`, `CONNECTED`) fits this numbering.

W5 wire forms [static]: most state changes are a **status frame, cmd 0x64 (100) with a 1-byte payload** holding the
status code (sender 0x39f08); some events are dedicated commands with their own payload:

| `bts_daemon` event | Log name | Wire form (W5) |
|---|---|---|
| 0x0f | `BTS_MANAGER_READY` | status 0x11 |
| 0x10 | `NAME_CHANGED` | cmd 0x12, 256 B |
| 0x12 | `LOCAL_ADDRESS_CHANGED` | cmd 0x14, 18 B |
| 0x13 | `REMOTE_ADDRESS_CHANGED` (pre) | cmd 0x15, 18 B |
| 0x14 / 0x15 | `OPENED` / `CLOSED` | status 0x17 / 0x18 |
| 0x16 | `SCAN_RESULT` | cmd 0x19: u32 count, then count x `{name[256], addr[18], u32, u32}` |
| 0x17 / 0x18 | `PAIRED_SUCCESS` / `PAIRED_FAILED` | status 0x1a / 0x1b |
| 0x19 / 0x1a | `SCAN_STARTED` / `SCAN_STOPPED` | status 0x1c / 0x1d |
| 0x1b | `CONNECTED` | name stored, sent later as cmd 0x1e |
| 0x1c | `DISCONNECTED` (internal) | status 0x24 = `CONNECT_FAILED`, only if a CONNECT was pending; the IPC `DISCONNECTED` is status 0x1f (C5) |
| 0x1d / 0x1e / 0x1f | `UUIDS_UPDATE_START` / one uuid / `END` | status 0x20 / cmd 0x21 (37 B) / status 0x22 |
| 0x21 | `CONNECT_FAILED` | status 0x24 |
| 0x22 | `REMOTE_FORGET_THIS` | cmd 0x25 with 18 B address |
| 0x23 / 0x27 | A2DP / HFP connect | status 0x26 / 0x2a; first profile up also sends cmd 0x16 (address) and cmd 0x1e (name) |
| 0x24 / 0x28 | A2DP / HFP disconnect | status 0x27 / 0x2b; both down gives ACL disconnect and status 0x1f |
| 0x25 / 0x29 | A2DP / HFP connect failed | status 0x28 / 0x2c; HFP failure drops the ACL then sends status 0x24 |
| 0x26 / 0x2a | A2DP / HFP disconnect failed | status 0x29 / 0x2d |
| 0x3b, 0x3e, 0x41, 0x4b, 0x51-0x54, 0x5d-0x60, 0x6a, 0x6b, 0x6d-0x70 | profile and call states (no names in `bts_daemon`) | status 0x2f-0x5a |
| 0x46 / 0x47 / 0x48, 0x49 / 0x4a, 0x55 | call strings, u32 values, 128 B | cmd 0x38 / 0x39 / 0x3a (256 B), 0x3b / 0x3c (u32), 0x46 (128 B) |
| 0x71 | flow audio data | sent on the flow link |

Exact W5 mapping for the unnamed group: internal events 0x3b, 0x3e, 0x41, 0x4b, 0x51-0x54, 0x5d-0x60, 0x6a, 0x6b,
0x6d-0x70 go out as status 0x2f, 0x31, 0x33, 0x3d, 0x42-0x45, 0x4a-0x4d, 0x53, 0x54, 0x57-0x5a (w5/0006, static;
senders 0x39f08 status, 0x3de78 18 B, 0x3df40 256 B, 0x3db24 scan list, message ctor 0x3d904). The `CONNECTED` name is
only stored at event 0x1b and sent later as cmd 0x1e; internal event 0x1c is reported (as status 0x24, `CONNECT_FAILED`) only when a CONNECT was pending. The IPC
`DISCONNECTED` that `sdvcam` handles (case 0x1f, lambda 0xd2504) is status 0x1f, sent when both profiles are down and the
ACL drops. Status events travel as the same cmd-100 envelope (sender 0x39f08: cmd 100, `data[0]` = status) and are unwrapped
the same way on the `sdvcam` side.

Names for status codes 0x2f-0x5a would be in `sdvcam`'s `BtsLinkClient`, not `bts_daemon` (w5/0006).

## 7. Voice-call "flow" links (IPCLinkFlowDataLink)  [inferred]

Source: w3/0011 (w3/0010 is superseded and dropped). `sdvcam` `StartVoicecallAudioFlowStream` 0xd60cc (log
`cross_mode:%d, is_sink:%d`, `is_sink` = byte [this+0xb]); path strings at 0x407b38 (`btscrosslink_flow.domain`) and
0x407b5c (`btssourcelink_flow.domain`); `bts_daemon` flow start 0x3a580 (`BtsLinkSeviceFlowAudio`). The path is **not**
hard-coded in `bts_daemon`: `sdvcam` sends it in BTS cmd 101.

| cross_mode | is_sink | `sdvcam` sends | `sdvcam` flow link |
|---|---|---|---|
| 0 | 1 | cmd 64 `{mode=0}` only | none |
| 0 | 0 | cmd 101 `{btssourcelink_flow, is_service=1}` | yes (`IPCLinkPipe` client 0xd6274, flow link ctor 0x2d4e04) |
| 1 | 1 | cmd 101 `{btscrosslink_flow, is_service=0}`, then cmd 64 `{mode=1}` | none |
| 1 | 0 | cmd 101 `{btscrosslink_flow, is_service=1}`, then cmd 85 | none |

In cross mode the two `bts_daemon` processes would exchange call audio directly (sink as client, source as service);
this reading is inferred.

Frame (builder 0x2d46c0, parser 0x2d4904, scanner 0x2d4f0c using `memmem`): the 19 ASCII bytes `IPCLinkFlowDataLink`, a type
byte at offset 19, a u32 LE length at offset 20, payload from offset 24. Header and payload go out as two writes (doc
14 agrees). No checksum and no ACK; resync is by magic search; the reader needs `len > 0` and the full payload buffered.

## 8. TcRPC wire protocol (`libtcrpc.so`)  [static; service-id formula inferred]

Source: w3/0012. A byte stream (AF_UNIX stream on a filesystem path, `ConnectClientLocalSocket::connectServer` 0x16200,
or TCP). A message is a **32-byte raw struct header (little-endian)** plus a body.

| off | size | field | notes |
|---|---|---|---|
| 0 | 1 | magic 0x27 | reader (`Session::read_head` 0xf9f4) drops the session otherwise |
| 1 | 3 | pad | ignored |
| 4 | 4 | requestType | 0 heartbeat, 1 request or response, 2 one-way (notify, event) |
| 8 | 8 | requestId (u64) | 0 for heartbeat and one-way |
| 16 | 4 | bodyLen | reader rejects values of 0xA00000 (10 MiB) and above |
| 20 | 4 | serviceId | first 4 bytes of MD5(service name) as big-endian u32 (`IService` ctor 0xf404) [inferred: assumes `MD5CE` is standard MD5] |
| 24 | 4 | methodId | for server events (type 2) this holds the eventId |
| 28 | 4 | pad | ignored |

Header writer: `Session::write_loop` 0x10640 (build 0x1075c-0x107a8); field offsets from `RpcHeader::toStr` 0xf858.
Semantics: a request (type 1, new id) is answered by a response (type 1, same id; `TSIml::onRemote` 0x145b8);
`TcRPCClient::TCIml::call` waits 3000 ms (0x13ec0) then throws "timeout or deferred". One-way: `TcRPCClient::call`
0x126ac (type 2); server events via `IService::publishEvent` 0xf528. Heartbeat (type 0, empty body) is sent on a timer
and echoed; the client passes `2` (0x12620), unit unresolved.

Body: a msgpack array, one element per argument (`std::tuple` becomes an array; return values are typically
`[status]`). `tcrpc::Buffer::putInt/getInt` are big-endian (0xe3a0 / 0xe280), but the header is a plain struct copy, not
`Buffer`. Some data-service events put raw bytes after or instead of the tuple.

## 9. `sdvcam` and `tclink`: services, methods, events  [static]

Source: w3/0013. `tclink` is the server (`IService("service_ITcLinkCmd")` 0x1d200, `service_ITcLinkData` 0x25e10);
`sdvcam` is the client through `libtclink.so` (`tclink::Client::start` 0x25e24). Service ids (formula inferred):
`service_ITcLinkCmd` = 0x89093FE8, `service_ITcLinkData` = 0xF95944AB.

**ITcLinkCmd methods (`sdvcam` to `tclink`, reply `[int status]`)**, `TcLinkCmdPresenter` 0x29720..0x2c490:

| ids | Methods (args) |
|---|---|
| 0-2 | `setServerMaxBuffer` (u32), `setHuName` (string), `setHuIconPath` (string) |
| 3-7 | `setMfiInfo` (int,int), `setCarplayScreen` (5 short), `setAutoScreen` (7 short), `setAirplayScreen` (2 short), `setCastScreen` (3 short, u64) |
| 8-14 | `setCastInfo` (map), `setCastFlag` (int), `setDeviceInfo` (string), `btUUIDsUpdate` (vector of string), `setDriverPos` (short), `setVideoOnly` (bool), `setDayNight` (int) |
| 15-22 | `btLocalName`, `btLocalAddress`, `btRemoteAddress`, `btConnected` (strings), `btDisConnected`, `btSppData`, `btSppConnect`, `btSppDisconnect` (int id, 2 strings) |
| 23-30 | `apOpen` (5 strings, int; carries AP credentials), `apClose`, `apConnect`, `apDisconnect`, `staConnect`, `staDisconnect`, `p2pEnabled`, `p2pDisable` |
| 31-37 | `touch` (int,int,u16,u16), `key` (int,int), `foregroundOrBackground` (bool), `resStoragePath`, `resRecordFileList`, `resDeleteFile`, `resRequestStopRecord` |

**ITcLinkCmd events (`tclink` to `sdvcam`, one-way, `onEvent` 0x2c590, 34-way table 0x2c5a4):** 0 `OnReady`, 1
`OnLinkEstablish`, 2 `OnLinkDisconnect`, 3 `OnLinkConnectFailed`, 4/5 `OnPhoneConnect`/`Disconnect`, 6/7
`OnForeground`/`OnBackground`, 8 `OnAudioDuckUnduck`, 9/10 `OnUpdateTime`/`OnUpdateTime2`, 11 `OnAdjustVol`, 12
`OnRequestWiFiInfo`, 13 `OnRequestBluetoothInfo`, 14 `OnDisableBluetooth` (probably the `OnRequireBtStatusCmd state=0`
seen before `CloseBt`; inferred), 15 `OnConnectSpp`, 16 `OnWriteSppData`, 17 `OnAudioPlayerState`, 18 `OnAudioDuck`, 19
`OnCallState`, 20-22 `OnMediaSong/Artist/Album`, 23/24 `OnMediaDuration/Progress`, 25 `OnMediaArtCover`, 26
`OnMediaVolume`, 27 `OnShowDeviceType`, 28 `OnEveLinkVideoContentSize`, 29 `OnEveLinkStateChange`, 30-33 storage and
record queries (`OnQueryStoragePath`, `OnQueryRecordFileList`, `OnDeleteFile`, `OnRequestStopRecord`).

**ITcLinkData:** `sdvcam` to `tclink` method 0 `audio(buf, len)`, one-way (0x32328). `tclink` to `sdvcam` events 0-8
(`onEvent` 0x323e0); events 0-3 and 6 also read raw buffer bytes; names and layout are open (needs-runtime, or a
decode of the `TcLinkCB` struct in `sdvcam`).

## 10. `sdvcam` TcRPC network server  [inferred; port static]

Sources: w3/0014 (inferred), w3/0023 (static). `RpcManager::StartServer` 0x119cc8 (log `server start gateway=%s
port=%d!!!`) calls `setNetSocket(gateway, port)` at 0x119dc4 and publishes 13 services: `ICit`, `ISpeaker`,
`IAudioOutput`, `IPlayback`, `ILauncher`, `IPreview`, `ICast`, `IBluetoothSink`, `IAux`, `IBluetoothSource`, `ISettings`,
`IFm`, `ISystem` (name strings 0x1017dc-0x11d394). `SystemPresenter::SetRPCType` 0x812dc starts it only when type == 1
and changed. The port literal is **90001 (0x15F91)** at 0x813b4; libtcrpc `ConnectServerSocket` does `htons(port)` into
a 16-bit `sin_port` (0x16e98) and `inet_addr(gateway)` (0x16e8c), so the listener would be **`<gateway>:24465`** (hex
5F91 in `/proc/net/tcp`), bound to the hotspot gateway only. It was absent from the live capture. If enabled it is an
unauthenticated network API for the head-unit UI for any associated station (doc 09: no netfilter). Method tables of
the 13 services were not extracted.

## Doc corrections

Findings that change docs 01-18 (those docs are not edited here):

| Doc | Statement | Correction | Source |
|---|---|---|---|
| 14 (Components, `tc_daemon` row) | `sdvcam` sends `tc_daemon` commands over `/tmp/event/unix.domain` | The channel is the FIFO `/dev/tc-daemon-fifo`; `/tmp/event/unix.domain` is `sdvcam`'s own listener for `udev_handler` | w3/0005, w3/0006, w4/0009 |
| 18 §4 | `/tmp/event/*` are "Unix-domain sockets", `unix.domain` is the "main bus" | The btssink/btssource cmd and flow endpoints are FIFO pairs; `unix.domain` is the udev hot-plug socket (AF_UNIX stream) | w3/0007, w4/0009 |
| 14 ("Not yet verified live") | which `/tmp/event/*` FIFO carries `sdvcam` to `bts_daemon` is open | Answered statically: `…domainread` carries commands, `…domainwrite` events and ACKs. No live check yet | w3/0007, w4/0006, w5/0003 |
| 14 (Pipe framing) | frame layout and single `write()` | Layout confirmed. Omitted: ACK/NAK bytes, 100 ms retransmit, and that a third writer's frame is ACKed on the channel `sdvcam` reads | w3/0008, w5/0004 |
| 14 (message struct) | `sdvcam` builds `{u8 ?, u8 cmd, u16 pad, u32 len, char *data}` | W4 reads it as `{u8 type=0, u8 cmd, u32 len, u8 *data}` (cmd at +1, len at +4) | w4/0011, w3/0009 |
| 14 (cmd 11 example, "both sides agree") | `DISCONNECT 2e 0b 00 00 00 00 f4` | Disputed, see C1 | w4/0011 vs w3/0009 |
| 14 (SD-card side note) | `/usr/bin/tclink.sh` runs the SD copy of `tclink` | W3 reports `tc_daemon` itself runs `/mnt/{extsd,udisk}/tclink/tclink.sh` as root on `START-TCLINKAPP` and `/usr/bin/tclink.sh` is unused (underlying finding outside this list) | w3/0005, w3/0022 |
| 10, 14 (open questions) | CarPlay logic lives in `dlopen`ed plugins | W3 reports the AirPlay/Auto/Cast libs are `DT_NEEDED` by `tclink` (cited from w3/0022 only) | w3/0022 |

## Conflicts for review

Both claims are kept; none is chosen. The same list is in `_compiled/conflicts-08.md` of the research tree.
**Update 2026-12-03:** C1-C7 were resolved from the gap-filled Ghidra dump and checked against the live log (doc 29);
each carries a **Resolved** line. C8-C12 stay open.

**C1. How `sdvcam` sends DISCONNECT (and REMOVEALL, START_SCAN, STOP_SCAN).**
- W3 (w3/0009, static): cmd 11 is `MANAGER_CONTROL_DISCONNECT` with no payload, frame `2e 0b 00 00 00 00 f4`; codes 7, 8, 9, 11
  are listed as direct commands with no `sdvcam` sender address. The same finding lists cmd 100 as a 1-byte command (sender 0xd32d4)
  that is a no-op in `OnParserInfo`.
- W4 (w4/0011, static, disassembly of 0xd32b8): `DisconnectBt` (0xd3cf4) emits cmd **0x64 (100)**, length 1, payload `0x0B`,
  i.e. `2e 64 01 00 00 00 0b 8f`. `RemoveAllDevice` (0xd3a48), `StartScan` (0xd3abc), `StopScan` (0xd3b20) use the same
  cmd 100 with sub-codes 7, 8, 9. W4 says doc 14's DISCONNECT frame is not what `sdvcam` sends and defers to the `bts_daemon`
  owner on what cmd 100 does.
- W5 (w5/0005, static): case 11 is `DISCONNECT`; cmd 100 is in the ignored list. W5 also uses cmd 100 as the status-frame form of events (w5/0006).
- Open: if `bts_daemon` ignores cmd 100, W4's form would have no effect, unless a parser layer between the pipe and
  `OnParserInfo` expands cmd 100 into the 7/8/9/11 cases. No finding shows that.
- Live (doc 29 §11.4): a DISCONNECT from `sdvcam` is acted on (HFP, A2DP and ACL torn down); the wire bytes were not captured.
- **Resolved (static):** W4 is right about the wire bytes, and W3 and W5 are right about the handler. The "parser layer" exists:
  `bts_daemon` 0x3d94c unwraps cmd 100 to its payload byte before `OnParserInfo`. So `2e 64 01 00 00 00 0b 8f` runs case 0x0b
  (0x3ade0, logs `MANAGER_CONTROL_DISCONNECT`), and sub-codes 7, 8 and 9 run REMOVEALL (0x3ae08) and START/STOP_SCAN.
  This matches the live log. Doc 14's bare `2e 0b ...` frame is not what `sdvcam` sends. Injected, it would still
  disconnect: any other cmd byte is passed through to the same case.

**C2. Wire form of `bts_daemon` to `sdvcam` events.**
- W3 (w3/0009): events are frame command bytes 17..108 dispatched by `sdvcam` at 0xd6a54 (17 `READY`, 31 `DISCONNECTED`).
- W5 (w5/0006): most events are frame cmd 0x64 with a 1-byte status payload (READY is status 0x11 = 17); only some events have
  dedicated command bytes (0x12, 0x14, 0x15, 0x19, 0x1e, 0x21, 0x25, 0x38-0x3c, 0x46). The numbers overlap (status 0x11 versus
  command 17), so both may describe the same switch, but neither finding says so, and W3 never mentions the cmd 0x64 wrapper.
- **Resolved (static):** both describe the same switch. W5 gives the wire form (cmd 0x64 + status, sender 0x39f08) and W3 the
  code after unwrapping. Payload-bearing events use their own cmd bytes (0x15/0x16 18 B via 0x3de78, 0x1e 256 B via 0x3df40,
  0x19 scan list via 0x3db24). The `sdvcam` receiver 0xd6a54 has the same shape, including a dead `case 100`. The `sdvcam`-side
  unwrap is inferred from the shared IPCLink classes.

**C3. Effect of an injected frame on `sdvcam`'s ACK tracking.**
- W3 (w3/0008, inferred): the stray 0xFF is taken as the ACK for whatever frame `sdvcam` has pending, so that frame is marked delivered
  without a real ACK; advises keeping injected traffic away from moments when `sdvcam` is sending.
- W5 (w5/0004, inferred): `sdvcam` skips one retransmit and the frame still arrives because the FIFO does not lose data; low risk;
  listed as needs-runtime.
- **Resolved (static mechanism):** both are right. The scanner takes any incoming 0xFF as the ACK for the single in-flight
  frame (frees it and wakes the writer). That frame was already written once and the FIFO is lossless, so it still arrives.
  Only the observed effect under injection is untested.
**C4. Meaning of control bytes 0xFF / 0xF0 / 0xF3 / 0xFC.**
- W4 (w4/0006, static): sent as single bytes, meaning (ack, heartbeat, ...) "not resolved", listed as needs-runtime.
- W3 (w3/0008) and W5 (w5/0004), both static: 0xFF ACK, 0xF0 checksum NAK, 0xF3 other NAK, 0xFC unused, with the scanner traced.
  W4's note is not marked as superseded.
- **Resolved (static):** W3 and W5 are right. `GenerateIPCLinkFrame` (`bts_daemon` 0x8cb80 / `sdvcam` 0x2d2ef8) maps types 1-4
  to 0xFF / 0xF0 / 0xF3 / 0xFC. The scanner (0x8d41c / 0x2d3794) treats 0xFF as ACK and consumes the other three with no
  action. A checksum mismatch (parse result -4) gives 0xF0; other parse failures give 0xF3. W4's "not resolved" is superseded.

**C5. Which number means DISCONNECTED.**
- W3 (w3/0009): `sdvcam` code 31 = `MANAGER_DISCONNECTED` (lambda 0xd2504).
- W5 (w5/0006): `bts_daemon` event 0x1c DISCONNECTED goes out as status 0x24 (36), only if a CONNECT was pending, and status 0x24 is also
  what CONNECT_FAILED (0x21) sends; status 0x1f (31) is sent after both profiles are down and the ACL is dropped. W3 lists
  `MANAGER_CONNECT_FAILED` among its unnamed codes.
- **Resolved (static):** both are right, about different events. Status 0x24 (36) is `CONNECT_FAILED`. `onInfo` case 0x1c
  sends it, logging `IPCBTSLINK_CMD_MANAGER_CONNECT_FAILED`, when a connect was pending; case 0x21 sends it too. The IPC
  `DISCONNECTED` is status 0x1f (31), handled by `sdvcam` case 0x1f.

**C6. Port of the `sdvcam` RPC server: a later finding confirms an earlier one without a `supersedes` link.**
- w3/0014 (inferred): 90001 would be cut to 24465 "if `ConnectServerSocket` does the usual `htons`; not checked in libtcrpc".
- w3/0023 (static): `htons` at 0x16e98, 16-bit `sin_port`, so 24465, gateway only; says 0014 "stays as written".
- w3/0022 item 2 still reads "24465 if htons truncates", so the three documents carry different confidence. What stays needs-runtime
  is the live listener and what sets RPC type 1. (No listener on 24465 live with no phone connected, doc 29 §4.)
- **Resolved:** not a real conflict. 24465 is settled statically (w3/0023 supersedes w3/0014 and w3/0022 item 2). Only the
  listener and its trigger remain open.

**C7. Format of the `udev_handler` message: open versus decoded.**
- W4 (w4/0009): "Message format udev_handler writes to /tmp/event/unix.domain (sdvcam parser not traced)" is needs-runtime.
- W3 (w3/0006, static): fully decoded (8 bytes, TYPE or ACTION, values). It does not mark W4's item as closed.
- **Resolved (static):** W3 is right. The format follows from the sender (`udev_handler` 0x10d00) and the `sdvcam` parser
  (`TryEvent` / `HandleEvent_`), decoded in section 3. W4's item is closed.

**C8. Explanation of the four `SPP_CONNECT id:5` log lines.**
- W5 (w5/0004, inferred): four `IPCBTSLINK_CMD_SPP_CONNECT id:5` lines within 10 ms are retransmits.
- W3 (w3/0008) and W5 itself: the resend timer is at least 100 ms. Four copies in 10 ms do not fit that timer; another cause is
  possible (separate callers, duplicate logging). No finding checks it.

**C9. Condition for cmd 106.**
- W3 (w3/0009): raw passthrough only if `[this+0x70]` is set.
- W5 (w5/0005): "sink mode only", internal code 0x56. May be the same flag; not shown.

**C10. Effect of CONNECT to another phone versus what doc 14 observed.**
- W5 (w5/0005): CONNECT B while A is connected drops A and raises CONNECT_FAILED; whether `sdvcam` retries is open.
- Doc 14 (live): `sdvcam` retries only its stored target. No finding links the two, so planning of doc 14 option B depends on both.

**C11. Internal-code range and the W3 versus W5 command-to-code lists (new in the w5 audit).**
- W3 (w3/0009, static): generic post ids used by the wrappers are 58, 61, 66, 67, 68, 77, 78, 80, 88, 89, 91, 92, 98 and 100-105.
- W5 (w5/0005, static): the same mapping gives 0x3a, 0x3d, 0x42-0x44, 0x4d, 0x4e, 0x50, 0x58, 0x59, 0x62, 0x64-0x69, but also 0x4f (cmd 64),
  0x5a (cmd 73) and SPP codes 0x30/0x31/0x35. W5 elsewhere (doc 24 section 5) says the BtsManager API pushes codes 0 to 0x5a, which does
  not cover 0x62-0x69. W3's ids 91 and 92 (0x5b, 0x5c) have no counterpart in the W5 table.
- Open: whether 91/92 are a different generic post or a numbering slip. The "agreement" noted below holds for the common ids only.

**C12. Provenance of the command name for cmd 12.**
- W5 (w5/0005): cmd 12 is labelled UPDATE_UUIDS with "(no log)", i.e. a name chosen from behaviour.
- W3 (w3/0009): cmd 12 is "(unnamed)", target BtsManager 0x1c1d4; cmd 13 is called `ConnectBtA2dp` from the `sdvcam` side.
- Both are static; W5's name is an inference and is not a log name.

Agreement (not conflicts): FIFO direction (w3/0007, w4/0006, w5/0003 all say commands go to `<path>read`), frame layout and
checksum, port 90001 to 24465, FIFO modes (0666 for the pipes, 0777 for `/dev/tc-daemon-fifo`), and the command-to-internal-code
map (W3's decimal 58, 61, 66... equal W5's 0x3a, 0x3d, 0x42...). **Corrected (doc 29 §3):** the live cmd pipes are 0644, not 0666.

## Needs-runtime checklist

- [ ] Confirm `serviceId` 0x89093FE8 for `service_ITcLinkCmd` from one captured 32-byte header (w3/0012, w3/0022 item 3; suggested route: logging relay started from SD).
- [ ] Heartbeat interval units and session timeout handling (`StartTimeoutCheck`) in TcRPC (w3/0012).
- [x] Map `/proc/net/tcp{,6}` inodes to `/proc/<pid>/fd` to confirm owners of 7000 and 4334 (`tclink`) and 5037 (adbd) (w3/0019, w3/0022 item 1). — **settled live 2026-12-03, doc 29 §4:** confirmed: `tclink` owns TCP 7000 and 4334 (and UDP 3721), `adbd` owns 5037.
- [ ] What sets `sdvcam` RPC type 1, and whether a listener appears on `<gateway>:24465` (w3/0014, w3/0023, w3/0022 item 2). — partly answered, doc 29 §4: no listener on 24465 (no phone connected); what sets type 1 not tested.
- [ ] Names of the 13 `sdvcam` IService method tables and the 9 `ITcLinkData` events (`TcLinkCB` struct) (w3/0013, w3/0014).
- [ ] Names of unnamed BTS events 28-108 and unnamed commands 12-16, 46-82: `logcat -v time -d` after a call, media playback and an SPP session (w3/0009, w3/0022 item 4, w5/0006).
- [x] Settle C1: capture an actual DISCONNECT from `sdvcam` and check what `bts_daemon` does with cmd 100 sub-codes 7, 8, 9, 0x0B and with a bare cmd 11 (w4/0011). — **settled 2026-12-03:** the dispatch layer 0x3d94c unwraps cmd 100 (static), and the live DISCONNECT takes effect (doc 29 §11.4).
- [x] Settle C2: confirm whether events arrive as cmd byte N or as cmd 0x64 plus status byte N (w3/0009, w5/0006). — **settled 2026-12-03 (static):** cmd 0x64 plus status on the wire, unwrapped to N before the switch.
- [ ] Effect of an injected frame's stray ACK on `sdvcam`; watch `logcat` for `rewrite_count` (w3/0008, w5/0004, w3/0022 item 6). — partly answered, doc 29 §11.5: no `rewrite_count` or `checksum` lines in one buffer without injection; injection not tested.
- [ ] Whether `sdvcam` re-sends CONNECT after a CONNECT to a different phone drops the current link (w5/0005).
- [ ] Source of the four `SPP_CONNECT id:5` log lines within 10 ms (w5/0004).
- [ ] `ls -l /tmp/event` on the live unit: confirm the cmd FIFOs are mode 0666 and that `...domainread` / `...domainwrite` roles match section 4 (w5/0003). — partly answered, doc 29 §3: mode is 0644, not 0666 (corrected); both FIFOs held open by both daemons, fd access modes not read.
- [x] Confirm the READY gating: does `bts_daemon` hold commands until cmd 1 arrives (`Command size:` log after READY), and does anything else open the gate (w5/0005, 0x1afc0, 0x1cf34). — **settled live 2026-12-03, doc 29 §11.2:** confirmed, `Command size:N` after READY and SYNC_COMMAND_PROCESS (3 times, N = 4, 3, 3); other gate openers not tested.
- [ ] Settle C11/C12: log which internal ids the wrappers post for cmds 12, 64, 73, 91 and 92 (w3/0009, w5/0005).
- [x] Whether a length field larger than the data actually written crashes or stalls `bts_daemon` (`ParseIPCLinkFrame` 0x8cd08 does not check it; w5/0004). Do not test on a unit whose Bluetooth you cannot restore. **Crashes, doc 29 §18.2:** an 11-byte frame declaring 1 MiB makes `Checksum` (0x91454) read off the heap (SIGSEGV). Separately, any manager command before INIT crashes it too.
- [ ] Meaning of control byte 0xFC and whether anything produces it (w3/0008, w4/0006).
- [ ] Flow audio: meaning of the type byte, PCM format (rate, channels, SCO or mSBC) during a real call, and whether stock settings ever select cross mode (w3/0011, w3/0022 item 5).
- [ ] Which hot-plug helper wins at boot (`/proc/sys/kernel/hotplug` after boot), whether udisk, hdmi, cvbs, usb2host and ts messages ever matter, and whether the `vin-hotplug` rule sends anything (w3/0006, w3/0022 item 9). — partly answered, doc 29 §6: `/proc/sys/kernel/hotplug` is empty after boot (no kernel helper); the rest not checked.
- [x] Test the 0777 `/dev/tc-daemon-fifo` argument injection on the live unit before relying on it (w3/0005; static finding, not yet run). **Confirmed live, doc 29 §18.1** (marker file created as root); the FIFO is 0755 live, not 0777.

Out of area, carried in w3/0022 and not listed here: `tca` otadata write, `tc_daemon reboot` behaviour.
