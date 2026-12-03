# 24 — `bts_daemon` (Bluetooth daemon): structure, startup, pairing store, restore risks

Static analysis of `usr/bin/bts_daemon` (sha256 prefix `45177219`) from worker w5, area 6. It extends [14](14-multi-phone.md) (multi-phone behaviour, IPC codes and framing) and [16](16-live-unit-adb-findings.md) §7 (live state). It does not repeat them. Addresses are virtual addresses in the stripped binary unless a path is given.

Confidence tags: **static** (read from the binary), **inferred** (reasoned from static evidence or a match with a capture), **needs-runtime** (cannot be settled offline). Pairing keys, the BD_ADDR and the per-unit name suffix are credentials or identity; this doc records where they live and how they are derived, never their values.

## 1. What the binary is

| Fact | Confidence | Evidence |
|---|---|---|
| 32-bit ARM ET_EXEC built position-independent (string refs are `ldr rX,[pc]` + `add rX,pc,rX`, not absolute pool words). musl interpreter. Stripped, but 279 dynamic symbols expose the C++ classes and vtables. | static | `.dynamic`, `.dynsym` |
| NEEDED: `liblog.so`, `libasound.so.2`, `libstdc++.so.6`, `libgcc_s.so.1`, `libc.so`. | static | `.dynamic` |
| Vendor C++ layer: `BtsManager.cpp`, `BtsLinkSevice.cpp` (sic), `BtsA2dpSink*`/`BtsA2dpSource*`, `BtsHfpHf*`/`BtsHfpAg*` (plus Acall/Aplay/Arecord managers), `main.cpp`. | static | source-path strings `0xb8776`-`0xd0200` |
| Shared IPC library compiled in: `ipc/IPCLinkPipe.cpp`, `IPCLinkSocket.cpp`, `datalink/IPCLinkCmdDataLink.cpp`, `IPCLinkFlowDataLink.cpp`, `parser/IPCLinkParserBase.cpp`, `utils/IPCThread.cpp`, `IPCMessageQueue.cpp`. | static | source-path strings; vtables `_ZTV13BtsLinkSevice` `0xe5354`, `_ZTV18IPCLinkCmdDataLink` `0xe54bc`, `_ZTV11IPCLinkPipe` `0xe556c` |
| A LuaConfig helper with embedded Lua reads `/usr/share/minigui/res/data/voice3a_config.lua` (the "3A" file in [17](17-hidden-features.md)). The interpreter is **Lua 5.1**: its VM loop `luaV_execute` is at `0x9d01c` (instruction fields `op = i & 63`, `A = (i>>6)&0xff`, `C = (i>>14)&0x1ff`, `B = i>>23`; 38-entry opcode jump table at `0xe4584`). `sdvcam` carries the same VM (doc [23](23-sdvcam.md) section 6). | static | path string; VM decode and jump table (section 6) |
| Statically linked BTstack: hci, l2cap, rfcomm, sdp, sm, avdtp/a2dp/avrcp/hfp, `btstack_tlv_posix`, `btstack_link_key_db_tlv`, `hci_transport_h4`/`h5`, `btstack_uart_posix`, `hci_dump_posix_fs`. | static | strings and function map (section 5) |
| Chipset code for Realtek (`RTK_EPATCH`, `/lib/firmware/bt/rtk_btconfig.txt`, `/lib/firmware/bt/bdaddr`), Broadcom and RDA `rda5876`; SBC (bluedroid), mSBC/CVSD PLC, and WebRTC AEC/NS/AGC (`voice_3a*.c`) for calls. | static | strings |
| Chip table `glb_bt_device` at `0xe6004`, 4 entries of 0x54 bytes. `rtl8733bs` and `rtl8761b` use the H5 (3-wire) transport at 1,500,000 baud; `ap6330`/`ap6334` use H4 (115200 init, then 1,500,000). The BtsManager ctor (`0x1ed78`) picks the transport: `0x64ff4` returns the "H5" transport, `0x63bdc` returns "H4". | static | `0xe6004`, `0x64ff4`, `0x63bdc` |
| Live chip agrees: manufacturer `0x005d`, "Realtek - using realtek driver", LMP subversion `0x0b50`. | static (capture) | private capture `diag/logcat-20261202-1105`, pid 925 |

Reading for [10](10-debloat-inventory.md)/[12](12-hardware-and-performance.md): the Bluetooth side of the RTL8733BS combo is on UART `/dev/ttyS1` using H5. The daemon also carries drivers for chips this board does not use (ap6330/6334, rtl8761b, RDA), which are dead code here (inferred).

## 2. Command line and startup

`bts_daemon <is_sink=N> <chip> <tty> <is_enable_music=N> <is_enable_voicecall=N>` **[static]**, `main` at `0x19d4c`.

- `argc` must be at least 6, otherwise it logs "argc:%d not enough!" and returns -1.
- Each flag defaults to 1 and becomes 0 only if the argument contains the substring `is_sink=0` / `is_enable_music=0` / `is_enable_voicecall=0` (`strstr`). Anything else means sink mode (phone-facing). A typo therefore silently selects sink mode.
- The config struct handed to the `BtsLinkSevice` ctor (`0x3a144`) is {string chip, string tty, u8 is_sink, u8 music, u8 voicecall}. `main` then calls `Start` (`0x3a434`) and sleeps forever.
- Logs go through liblog to the kernel logger as `(File.cpp Function line)`. The line numbers match the decompiled code, so they work as anchors.
- Live command line **[static, matches capture]**: `is_sink=1 rtl8733bs /dev/ttyS1 is_enable_music=1 is_enable_voicecall=1`.

### Services and RFCOMM channels (sink mode) **[static]**

Sink mode registers SDP records for 0x110c, 0x110e, 0x110b and 0x111e and listens for SPP on three channels. The capture shows the same three LISTEN lines.

| SDP id | RFCOMM ch | UUID | Name | Purpose |
|---|---|---|---|---|
| 6 | 10 | `4de17a00-52cb-11e6-bdf4-0800200c9a66` | "Auto" | Android Auto wireless |
| 7 | 8 | `0000fe35-...` | "HiCar1" | Huawei HiCar |
| 8 | 9 | `0000fe36-...` | "HiCar2" | Huawei HiCar |

The client-UUID set also holds `ec884348-cd41-40a2-9727-575d50bf1fd3` and the iAP2 UUID. The string `ffcacade-...` is `00000000-DECA-FADE-DECA-DEAFDECACAFE` written byte-reversed. Source mode registers 0x110A/0x111F instead. Evidence: `ListenSpp_` `0x1cc40`, `HandleQueryRfcommEvent` `0x1ac00`.

### Bluetooth name **[static]**

Name = INIT base name + the first `serial_cnt` upper-case hex characters of md5(SoC serial). `GetCpuSerial` (`0x1a580`) obtains the serial by running `cat /sys/class/sunxi_info/sys_info` and `echo %s | md5sum` through the shell. That is the per-unit `CARPURIDE_BT-xxxx` suffix. The value was not recorded. (Live, doc 29 §11.1: the INIT base string is `Carpuride_BT-`, `serial_cnt` 4; the name actually set, per `MANAGER_NAME_CHANGED`, is upper case `CARPURIDE_BT-` plus 4 characters, as stated here.) Because the name derives from the SoC serial, a restore onto a different board changes the name (inferred).

## 3. Where pairing keys live, and the delete path

### 3.1 Key store **[static]**

- The BTstack TLV log is `"/etc/bts_" + ("sink"|"source") + ".tlv"`, chosen by the `is_sink` flag at object offset `+0x18` (initialised inside `HandlePacketCallback` `0x1cf34`). This is the file decoded in [14](14-multi-phone.md).
- It is opened once HCI is working through `btstack_tlv_posix_init_instance` (`0x62ec8`) and the link-key DB (`btstack_link_key_db_tlv_get_instance` `0x625f4`; vtable `+0x14` deletes a key, `+0x18`/`+0x1c`/`+0x20` iterate).
- `/etc` is in the writable overlay, so the keys survive a rootfs reflash that leaves the overlay alone (agrees with the "Where pairings are stored" section of [14](14-multi-phone.md)). Values were not read.

### 3.2 Which branch deletes a phone's key (answers a doc 14 open question) **[static; the match with the live log is inferred]**

When `HCI_EVENT_USER_CONFIRMATION_REQUEST` (event 0x33) arrives and a key already exists for the current remote address (test in `HasLinkKey` `0x1b0b4`, name inferred), `HandlePacketCallback` (`0x1cf34`) does three things:

1. Raises `REMOTE_FORGET_THIS`, which goes to `sdvcam` as event cmd `0x25` carrying the address.
2. Deletes its own copy of the key (`DeleteBtDevice` `0x1b1a8`, log "delete_link_key ..."). This appends a delete record to the TLV log.
3. Auto-accepts the SSP confirmation (`gap_ssp_confirmation_response` `0x723f0`). Nobody confirms anything on the unit.

So when a phone has "forgotten" the head unit and pairs again, its old key is replaced. That fits the delete-then-re-pair pattern for phone A in the live key log in [14](14-multi-phone.md) (**inferred** match, not traced live). The page-timeout retry path deletes nothing in `bts_daemon`, which agrees with the live test in doc 14 ("Does an absent target get unpaired?").

### 3.3 `REMOVEALLDEVICE` (cmd 7, internal code 5) does not remove the file **[static]**

Evidence: `CommandProcess` case 5 in `CommandRecivedCallback` `0x21150`.

- It walks the link-key DB and deletes every key. That part works, so doc 14's warning "wipes every pairing" stands.
- It then runs `rm` on `/etc/btstack_sink.tlv` when `is_sink==0` and on `/etc/btstack_source.tlv` when `is_sink==1`, via `system()`. Both the prefix (`btstack_` instead of `bts_`) and the role are wrong, so the `rm` does nothing. The file stays and holds delete records.
- The finding states that `sdvcam`'s own `rm /etc/bts_*.tlv` is what actually removes the file. W5 gave no address for it. Another worker lists the string `rm /etc/bts_*.tlv` at `sdvcam` `0x407b0c` and the legacy `btstack_*.tlv` strings in `bts_daemon` at `0xb9590`/`0xb95ab` (w3/0015, static; strings only, the caller in `sdvcam` was not traced). The `sdvcam` call path is still needs-runtime.

### 3.4 Bluetooth address derivation **[static]**

- `GetSerialBtAddr` (`0x1a864`) parses the `sunxi_serial` line of `/sys/class/sunxi_info/sys_info` and copies 4 bytes of it into `bd_addr[2..5]`. Bytes 0-1 stay 0. The address is set with `hci_set_bd_addr` (`0x6bd80`).
- The source role adds 1 to the last byte. (Doc 29 §15.3: the flag is `config[100]` == 0; no code found writing bytes 0-1,
  which are non-zero live, so their origin is not traced.)
- Realtek init also reads `/lib/firmware/bt/bdaddr` and `rtk_btconfig.txt`. Which address the chip finally uses is **needs-runtime**. (Settled live, doc 29 §9: serial-derived. Address bytes 2-5 equal the first 4 serial bytes; there is no `bdaddr` file and no BD_ADDR config entry. **Corrected:** bytes 0-1 are not zero live.)
- This is per-unit identity. Location only is recorded here; no value.

## 4. Vendor device-binding gate and restore safety **[inferred]**

Recorded at a high level for restore planning. The check itself was not analysed.

- The vendor modified BTstack's run-loop entry (`btstack_run_loop_execute` `0x68968`) to call a check (`0x67bcc`) first. If it fails, the loop never starts and Bluetooth is silently dead.
- An obfuscated `EyeseeLinux::TcaTools` singleton (`Singleton<TcaTools>::instance` `0x22e9c`, thread `0x250e8`, obfuscated `obf::` code), created in the BtsManager ctor, runs a second check in a background thread. On failure it schedules a forced reboot about 60 s later. The same object appears to gate the "BTstack ready" flag that releases queued commands.
- Both checks use per-device inputs: a token the kernel exposes at `/sys/kernel/tcnct` (string at `0xb86d1`), the SoC serial and the boot flash ID.

Restore implications (all inferred):

| Scenario | Expected result |
|---|---|
| This unit's own full image back onto the same board | Fine. The stock unit runs Bluetooth normally in the capture. |
| A kernel that lacks `/sys/kernel/tcnct` | Bluetooth probably dead, possible reboot loop each time `bts_daemon` starts |
| A replaced flash chip | Same |
| The image moved to another board | Same |

Keep the stock kernel's provider of `/sys/kernel/tcnct`; where it comes from belongs to the kernel/boot area (area 3, not covered here). This matters for any rebuild plan in [07](07-makeover-plan.md) and the feasibility discussion in [16](16-live-unit-adb-findings.md) §9.

## 5. Function address map (all **static** unless noted)

Names come from `log_printf` function-name arguments, `.dynsym` and vtables.

| Address | Name | Evidence |
|---|---|---|
| `0x19d4c` | `main` | log "main.cpp main" |
| `0x1a410` / `0x1a4f0` | `BtsManager::String2Byte` / `Byte2String` | log |
| `0x1a580` | `BtsManager::GetCpuSerial` | log |
| `0x1a864` | `BtsManager::GetSerialBtAddr` | log |
| `0x1a9e8` | `BtsManager::LocalVersionInformationHandler` | log |
| `0x1ac00` | `BtsManager::HandleQueryRfcommEvent` | log |
| `0x1afc0` | BtsManager command signal (self-pipe write when ready) | code |
| `0x1b0b4` | `BtsManager::HasLinkKey` (inferred name) | link-key iterate + compare |
| `0x1b1a8` | `BtsManager::DeleteBtDevice` | log |
| `0x1bdac`-`0x1cbcc` | BtsManager control API (each pushes internal code 0..0x5a) | code |
| `0x1cc40` | `BtsManager::ListenSpp_` | log |
| `0x1cf34` | `BtsManager::HandlePacketCallback` | log |
| `0x1ed78` | `BtsManager::BtsManager` | log |
| `0x21150` | `BtsManager::CommandRecivedCallback` (CommandProcess) | dynsym + log |
| `0x22118` / `0x22cec` | mutex lock / unlock guard | usage |
| `0x22c08` | `std::string` equality | code |
| `0x22e9c` | `Singleton<TcaTools>::instance` | symbol |
| `0x39f08` | BtsLinkSevice send status (cmd 0x64) | code |
| `0x3a144` | `BtsLinkSevice::BtsLinkSevice` | log "+++" |
| `0x3a434` / `0x3a4dc` | `BtsLinkSevice::Start` / `Stop` | log |
| `0x3a580` / `0x3a758` | `StartFlowStream` / `StopFlowStream` | log |
| `0x3a888` | BtsLinkSevice DoInit (cmd 0) | call site |
| `0x3aa14` | `BtsLinkSevice::DoDeInit` | log |
| `0x3aa84` / `0x3abd8` | `startA2dpSinkPlayerStatusCheckTimer` / timer delete | log |
| `0x3ae74` | `CheckA2dpSinkPlayerStatusTimerHandler` | dynsym |
| `0x39c88` | `BtsLinkSevice::OnParserError` | log |
| `0x3b05c` | `BtsLinkSevice::OnParserInfo` (command dispatcher, see [14](14-multi-phone.md)) | log |
| `0x3c128` | `BtsLinkSevice::onInfo` (event to IPC) | log |
| `0x3d904` | IPCMessage ctor {u8 type, u8 cmd, u32 len, ptr data} | code |
| `0x3de78` / `0x3df40` / `0x3db24` | send 18 B / 256 B / scan-list message | code |
| `0x62ec8` | `btstack_tlv_posix_init_instance` | TLV path argument |
| `0x625f4` | `btstack_link_key_db_tlv_get_instance` | vtable use |
| `0x63bdc` / `0x64ff4` | `hci_transport_h4_instance` / `h5_instance` | "H4"/"H5" names |
| `0x65f18` | `hci_dump_posix_fs_open` | .pklg path |
| `0x67bcc` | vendor device-binding check | section 4 |
| `0x68968` | `btstack_run_loop_execute` (vendor-modified) | assert string |
| `0x6bd80` | `hci_set_bd_addr` | usage |
| `0x72598` | disconnect current ACL | usage |
| `0x723f0` | `gap_ssp_confirmation_response` | log |
| `0x8cb80` / `0x8cd08` | `IPCLinkCmdDataLink::GenerateIPCLinkFrame` / `ParseIPCLinkFrame` | log |
| `0x8d41c` | IPCLinkCmdDataLink frame scanner / ACK handling | code |
| `0x8d608` / `0x8dd54` | `readThread` / `writeThread` | log |
| `0x8d074` / `0x8d24c` / `0x8d7fc` | `Open` / `Close` / `Send` | vtable + log |
| `0x8f378` | `IPCLinkPipe::Write` | vtable slot |
| `0x8f664` / `0x8fe98` | `IPCLinkPipe::PipeInit` / ctor | log |
| `0x91454` | `IPCLinkDataLinkBase::Checksum` (`~sum & 0xFF`, the same as the frame description in doc 14) | disassembly; decompiled once the function was created (section 6) |
| `0x9d01c` | `luaV_execute` (embedded Lua 5.1 VM) | opcode decode + 38-entry jump table (section 1, 6) |

## 6. Analysis artefact status

A local headless Ghidra 12.2 dump of `bts_daemon` is complete: 3011 functions, 2422 decompiled ok, 588 thunks/externals, 1 failed (`0x9d01c`, "Bad instruction count exceeded", caused by overlapping instructions at `0xcd716`/`0xcd718`, i.e. data inside code). Code reachable only through vtables (for example the checksum at `0x91454`) was not turned into functions **[static]**. (`0x91480` is in that dump as a 4-byte function; only the checksum was missing.)

**Second pass (2026-12-03), "v2"** **[static]**. A gap-filling pass on the saved Ghidra project closed both gaps:

- **The failure was the Lua VM.** `0x9d01c` is Lua 5.1 `luaV_execute`. Its dispatch is `ldr pc, [table, op, lsl #2]` with the table address kept on the stack, so Ghidra sized the table from the 6-bit opcode mask (64 entries) and read 26 string pointers past its end; decoding those strings as code caused the overlap at `0xcd716`. Lua 5.1 has 38 opcodes: entries 0-37 at `0xe4584` all land inside the function, entry 38 onward points into `.rodata`. With a 38-entry jump-table override the function decompiles (4,936 bytes).
- **Missing functions.** Function entries were recovered from code pointers stored in data (vtables, callback tables, init arrays; low bit selects Thumb) and from direct calls out of the new functions. Only `.text`/`.init`/`.fini` targets were accepted, because Ghidra marks `.rodata` executable here (it shares the R-X load segment) and odd string pointers otherwise decode as Thumb. All 241 recovered entries were cross-checked against an objdump listing: each is in `.text` with an instruction at the entry. Total: 3,252 functions (2,664 decompiled, 588 thunks, **0 failures**). The checksum at `0x91454` now decompiles to "sum the bytes, return the bitwise NOT", matching doc 14 and doc [26](26-ipc-protocols.md) section 5.
- **Names.** The section 5 names were applied in the project (30 functions; 2 already had the same `.dynsym` name).

Neither dump is part of this repo.

## 7. Privacy and handling notes

- The TLV log (location in 3.1) contains link keys. Do not publish it or paste its records. Doc 14 already shows only masked addresses.
- Two further w5 findings (0008, 0009; detailed in doc 28 sections 2 and 3) report that an optional HCI dump (flag file in `/etc`, output in `/tmp`) records link keys, and that SPP_WRITE logging copies iAP2 frames into logcat, where they can include hotspot credentials. Treat saved logcats from this unit as sensitive and scrub them before sharing. Mechanism only; no payloads are recorded here.
- BD_ADDR, serial and the name suffix derive from the SoC serial (section 2, 3.4). Mask them completely in any report (no bytes at all, not even the vendor prefix or the last byte): use placeholders such as `XX:XX:XX:XX:XX:XX`.

## 8. IPC and debug findings (pointers)

The w5 findings on the IPC side live in other docs. Where each claim, with its confidence and evidence addresses, sits:

- FIFO direction, service/client roles, FIFO mode 0666 (w5/0003): [26](26-ipc-protocols.md) section 4. **Corrected (doc 29 §3):** live mode is 0644.
- Frame format, ACK/NAK bytes, 100 ms retransmit with at most 3 rewrites, no sequence number, unchecked length (w5/0004): [26](26-ipc-protocols.md) section 5.
- Command table with internal codes, READY gating, CONNECT to another phone drops the current link (w5/0005): [26](26-ipc-protocols.md) section 6.1.
- Event table and wire forms (status frame cmd 0x64 versus dedicated commands) (w5/0006): [26](26-ipc-protocols.md) section 6.2.
- HCI dump flag `/etc/btstack_hcidump` (w5/0008) and logcat carrying iAP2 frames (w5/0009): [28](28-hidden-debug-features.md) sections 2 and 3. Section 7 above lists them only as privacy notes.

## Conflicts for review

No finding in this list contradicts another. Corrections and tensions against the existing docs:

| # | Doc | Doc says | This area says | Status |
|---|---|---|---|---|
| C1 | [14](14-multi-phone.md) Root cause 3 | The delete-then-re-pair of phone A is consistent with the `BluetoothCtrl::ConnectBt` "remove it" path; which branch is inferred, not traced. | Statically, `bts_daemon` itself deletes the key in the `USER_CONFIRMATION_REQUEST` branch when a key already exists (3.2, `0x1cf34`/`0x1b1a8`). Both mechanisms exist in the binaries; which one produced the logged delete is unproven. | Both kept; needs-runtime |
| C2 | [14](14-multi-phone.md) Open questions (where the delete path sits) | Unresolved: maybe at the end of the retry budget or in the already-connected branch. | Page-timeout retry deletes nothing in the daemon; the daemon's delete is on SSP re-pair (3.2). | Partial answer, kept alongside |
| C3 | [14](14-multi-phone.md) command table, cmd 7 | "wipes every pairing". | True for keys, but the daemon's file removal is a no-op (wrong filename); the TLV file persists with delete records (3.3). | Clarification |

## Needs-runtime checklist

- [ ] Which deletion removed phone A's key in the doc 14 log: the daemon's SSP re-pair branch (`0x1cf34`) or sdvcam's `ConnectBt` "remove it" path (C1)? Trace by forgetting the unit on the phone and re-pairing, with logcat running.
- [ ] Does the `HandlePacketCallback` delete branch fire only when a key already exists, and does `sdvcam` then drop its own list entry on event cmd `0x25`?
- [x] Which BD address does the RTL8733BS actually use: the serial-derived one (`GetSerialBtAddr`) or `/lib/firmware/bt/bdaddr` / `rtk_btconfig.txt` (3.4)? — **settled live 2026-12-03, doc 29 §9:** serial-derived (bytes 2-5 = first 4 serial bytes; bytes 0-1 non-zero, so there is a prefix). Neither `bdaddr` nor `rtk_btconfig.txt` exists on the unit.
- [ ] Does `sdvcam` itself remove `/etc/bts_*.tlv` on a forget-all, as the finding claims (3.3)? Only the daemon's no-op `rm` is established statically.
- [ ] Does a kernel without `/sys/kernel/tcnct`, a different flash chip or a different board really break Bluetooth and force a reboot about 60 s later (section 4)? Test only with a FEL backup in hand.
- [ ] Do the HCI-dump flag file and the iAP2 SPP_WRITE logging behave on the live unit as the static findings say (section 7)? Check before sharing any capture. — partly answered, doc 29 §11.3: SPP_WRITE payloads are logged in full at info level (iAP2 frames and the MFi certificate); the HCI-dump flag is absent and untested.
- [ ] See also the IPC and debug checklists in [26](26-ipc-protocols.md) and [28](28-hidden-debug-features.md) (READY gating, FIFO modes, HCI dump timing, internal-code ids), which carry the needs-runtime items of w5/0003 to 0009.
- [ ] Does `sdvcam` send CONNECT again after a CONNECT to a different phone drops the current one (relevant to doc 14 option B)?
- [ ] How do stray ACKs from an injected IPC frame affect `sdvcam` (stop-and-wait ACK path at `0x8d41c`; relevant to doc 14 option B)?

## Source findings

All w5 findings (`findings/w5/0001` to `0012` and the ledger) and where they are covered.

| Finding | Topic | Confidence | Covered in |
|---|---|---|---|
| 0001 | Binary inventory, chip table | static | doc 24 section 1 |
| 0002 | argv, startup, SDP/SPP services, BT name | static | doc 24 section 2 |
| 0003 | FIFO direction (commands on `...domainread`) | static | [26](26-ipc-protocols.md) section 4 |
| 0004 | Frame, ACK/NAK, retransmit, injection effect | static (injection effect inferred) | [26](26-ipc-protocols.md) section 5; conflicts C3, C4, C8 |
| 0005 | Command table, READY gating, CONNECT behaviour | static | [26](26-ipc-protocols.md) section 6.1; conflicts C1, C9, C10, C11, C12 |
| 0006 | Event table | static | [26](26-ipc-protocols.md) section 6.2; conflicts C2, C5 |
| 0007 | Pairing store, forget path, REMOVEALLDEVICE, BD address | static | doc 24 section 3 |
| 0008 | `/etc/btstack_hcidump` HCI dump flag | static | [28](28-hidden-debug-features.md) section 2; doc 24 section 7 |
| 0009 | Logcat carries iAP2 frames and hotspot credentials | static | [28](28-hidden-debug-features.md) section 3; doc 24 section 7 |
| 0010 | Vendor device-binding gate | inferred | doc 24 section 4 |
| 0011 | Function name map | static | doc 24 section 5 |
| 0012 | Ghidra dump status | static | doc 24 section 6 |
| ledger | needs-runtime list (4 items) | | doc 24 checklist; [26](26-ipc-protocols.md) and [28](28-hidden-debug-features.md) checklists |

