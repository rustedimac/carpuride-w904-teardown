# 23 — sdvcam internals: update staging, DevPanel, Bluetooth unpair, watchdog, method map

Static analysis of the `sdvcam` binary (ARM ELF, about 5.6 MB), compiled from worker w4 findings 0002-0005,
0007 and 0012. Every claim carries a confidence tag (static / inferred / needs-runtime) and addresses so it can be
re-checked. Addresses are virtual addresses in `sdvcam` unless stated. Stock flash offsets refer to the stock backup image
(see doc 02).
Nothing in docs 01-18 was edited. Corrections to them are listed in "Corrections to earlier docs".

## 1. SD/USB firmware update: sdvcam only stages it, U-Boot flashes it (static)

This corrects doc 09 section 2, which placed the sprite/IMAGEWTY flashing engine "inside sdvcam".

### sdvcam side

| Addr | Name (from the `log_printf` function argument) | What it does | Tag |
|---|---|---|---|
| 0xcf48c | UpgradeManager::ParseImgPath | Path must start with `/mnt/extsd` or `/mnt/udisk`; the prefix is stripped. Otherwise logs "imgPath invalid!". | static |
| 0xcf6ec | UpgradeManager::ParseImgCfg | Parses `board= patch_= project_id= custom= git_hash= version= datetime= git_branch= supportota=` lines. | static |
| 0xcfa98 | (img cfg reader, no log) | Reads up to 20480 bytes and calls ParseImgCfg. Only caller paths seen use the installed `/usr/share/minigui/res/data/img_config.cfg`. | static |
| 0xcfb54 | UpgradeManager::IsFirmwareExist | File must exist, then 8 bytes are read and compared to `IMAGEWTY` over 7 bytes. **Only the magic is checked.** Bug: an `open()` failure is tested as `== 0` instead of `< 0`. | static |
| 0xcfd20 | UpgradeManager::DeleteFirmware | Deletes the image. | static |
| 0xcfe60 | UpgradeManager::ClearUpgradeResult | Deletes `tc_upgrade.cfg`. | static |
| 0xcff5c | logged as "IsNewVersion" | Actually reads `tc_upgrade.cfg` for `upgrade_finished=%d`. If 1 it calls ClearUpgradeResult and returns true. **No version comparison.** | static |
| 0xd0214 | UpgradeManager::StartUpgrade | If `tc_upgrade.cfg` exists, logs "why cfg_file exist???". Otherwise runs IsFirmwareExist and ParseImgPath, writes `tc_upgrade.cfg` at the storage root with `img_path=<relative path>`, `upgrade_finished=0`, `bootlogo=1`, then `sync()`. | static |
| 0x80d0c | SystemPresenter lambda | Calls StartUpgrade; on success logs "start ota update Reboot!!!" and posts the reboot (main later runs `reboot -f`). | static |
| 0x85e38 | SystemPresenter::CheckFirmwareTask_ | Logs "detect new firmware[%s] !" and fires a NotifyEvent with the path (UI confirm dialog). Posted as a task by 0x80344, which is reached indirectly (not traced). | static |
| 0x8587c | SystemPresenter (boot-time check) | Calls 0xcff5c; if an upgrade just finished, parses the installed img_config.cfg and notifies the UI. | static |

The `sprite update error ...` and `ota get image config ...` strings in sdvcam have **zero code references**. They are
dead strings and are not the updater (static; contradicts the reading in doc 09, see Corrections).

### U-Boot side (static, strings in the stock image)

Offsets in the stock backup: `tc_upgrade.cfg` 0xa433b, `upgrade_finished` 0xa434a, `img_path` 0xa435b,
`auto update firmware imgname:%s` 0xa4377, `IMAGEWTY` 0xa347f, sunxi sprite card-update strings from 0xa2088,
banner `U-Boot 2014.07 (Jul 01 2024 - 20:43:34) Allwinner Technology` at 0xa451e (inside TOC1). Other strings:
`uboot no changed, so ignore uboot partition!`, `ignore bootlogo partition!` / `NEED down bootlogo part`,
`app upgrade successful!`, `update firmware success`.

Reading (inferred from the strings; the control flow was not traced): U-Boot probes the SD card
(`sunxi_card_check`, `No sd-card insert`) and reads `tc_upgrade.cfg`. If `upgrade_finished=0` it opens `img_path`,
parses the IMAGEWTY container with the sprite engine and writes the partitions. The `bootlogo=` key controls whether the
bootlogo partition is written. U-Boot then marks the cfg finished (inferred from the `upgrade_finished` string; the
write-back itself is not traced).

### Consequences

- The "downgrade policy" open question in doc 09 is answered on the sdvcam side: **there is none** (static). Any file
  starting with `IMAGEWT` at a `/mnt/extsd` or `/mnt/udisk` path is staged. U-Boot may still have its own checks
  (board or item checksums); that belongs to the boot-chain area and was not traced here.
- Safety (inferred): a staged-but-broken image is flashed by the bootloader before Linux starts, with no enforced
  verification in sdvcam. A leftover `tc_upgrade.cfg` with `upgrade_finished=0` on a card would trigger a flash attempt
  at the next boot.
- Restoring from your own backup through this path needs an IMAGEWTY container; raw partition dumps alone are not
  enough (inferred).

## 2. Hidden "DevPanel": a 6-digit code pad with debug actions (static)

Not covered by doc 17, which lists CitPanel, SetupWizardPanel and ShowUpgradeConfirmDialog only. Doc 17's hidden-debug-hook
section mentions `copy_system_log.sh` and the log flag files without saying what triggers them; this panel is one trigger.
Evidence: vtable `_ZTVN11EyeseeLinux8DevPanelE` at 0x4cbee8; ctor 0x323404; UI build 0x323210; code handler 0x323478;
LVGL value-changed callback 0x3238c8; panel factory 0x2d9298 (id 8); SystemPresenter slots 0x7e3c8, 0x7e3f4, 0x7e434,
0x7e46c, 0x842b4, 0x812dc.

### Structure

- `EyeseeLinux::DevPanel` is created at start-up by the panel factory 0x2d9298 and registered as **panel id 8**
  (other ids seen: 0-7 and 9-13).
- 0x323210 builds an LVGL text area limited to 6 characters plus a keyboard in mode 3 (numeric in LVGL v8), and
  registers 0x3238c8 for event 28 (value changed). 0x3238c8 reads the text and calls 0x323478; on a match the field is
  cleared.
- The string "DevPanel" does not occur in the binary (only the mangled vtable name), so the panel is **not reachable by name
  from `launcher_view.lua` or `setting_view.lua`**. The code that shows panel id 8 was not traced.

### Codes and actions (handler 0x323478, string compares)

These are menu feature codes handled in the UI, not account credentials. They are listed because they are in the shipped
binary and because two of them change device state persistently.

| Code | Slot / function | Effect | Tag |
|---|---|---|---|
| 232323 | +0xb4 -> 0x812dc | Shows "Wireless Debug Enabled!!!" or "Debug Enabled Error". 0x812dc calls `RpcManager::StartServer` (0x119cc8), which creates a `tcrpc::TcRPCServer`: a network RPC listener is started. Port, transport and exposure not explored. | static |
| 787878 | +0xc0 check, then +0xb8 -> 0x7e46c or +0xbc -> 0x842b4 | Toggles debug logging by creating (`touch`) or removing (`rm`) `/etc/flag_system_log`, `/etc/flag_lylink_log`, `/etc/flag_lylink_daemon_log`, `/etc/flag_tclink_log` through `system()`. UI text says effective after reboot. | static |
| 888888 | +0xc4 -> 0x7e3f4 | If `/etc/flag_system_log` exists, runs `copy_system_log.sh &` (log export to the card); otherwise shows "System Debug not enable yet!!!". | static |
| 101010 | +0xc8 -> 0x7e434 | Shows boot-logo dimensions (`ml_logo_size: %dx%d`). | static |
| 898989 | 0x2efa80 | Toggles "ScreenCapture enabled/disabled". | static |

The flag files live in `/etc`, the writable overlay, so they persist (doc 14 overlay correction; see doc 03).

### Safety notes

- Code B writes four small files into the overlay (JFFS2, about 88% full per doc 14). Harmless but persistent. It also
  creates `flag_system_log`, which disables the sdvcam watchdog after the next boot (section 4).
- Code A opens a network service on the unit's access point (inferred risk). Treat it as attack surface and leave it off.

## 3. When sdvcam unpairs a phone, and what the "5 tries" limit is (static)

Extends doc 14 root causes 1 and 3 and its open questions.
Evidence: BluetoothCtrl::ConnectBt 0xbc7dc (disassembly 0xbc7dc-0xbcbf8 cross-checked with the Ghidra pseudocode);
SaveDeviceList 0xb7274; 0xbd5d0; BluetoothCtrl ctor-init 0xbd530; LinkTcV2 lambda 0x36ad4c-0x36ae40.

### BluetoothCtrl::ConnectBt(new_addr) at 0xbc7dc

Object fields: +0x264 `bt_remote_address_` (connected), +0x27c `target_bt_remote_address_`, +0x2c4 BtsLinkClient pointer,
+0x2c8 UI device list (entries with a state field at +0x38: 0, 2, 3), +0x2f8 `std::map<address,name>` = the
**saved device list**. SaveDeviceList (0xb7274) serialises it as `device.deviceN_name` and `device.deviceN_mac` in
`bluetooth_*_device_list.lua`.

1. `new_addr` empty: return -1.
2. A phone is connected (+0x264 non-empty): same as `new_addr` returns 0; different calls **BtsLinkClient::DisconnectBt**
   (0xd3cf4) first, then continues.
3. The previous target (+0x27c) is non-empty and **is not a key of the saved device map (+0x2f8)**: it is dropped from the UI
   list, the log line `target_bt_remote_address_:%s is not connected, remove it.` is written (source line 729), and
   **BtsLinkClient::RemoveDevice(old_target)** (0xd38e8) is called, which makes bts_daemon delete its link key.
4. UI list states are updated (an entry for `new_addr` becomes state 2, "connecting").
5. If `new_addr` differs from the target: target = new_addr and **BtsLinkClient::ConnectBt(new_addr)** (0xd3b84) is called.
   Otherwise it logs `... is connecting...` (source line 761) and sends nothing.

So the unpair branch is not a timeout or retry-budget effect. It runs only when ConnectBt is called with a different
address while the old target is missing from the saved device list (static). This is consistent with the doc 14 test where
an absent target was retried without being unpaired, because a retry re-uses the same address (inferred).
Practical rule for a phone switcher (inferred): keep every phone in `bluetooth_sink_device_list.lua`. A phone that is the
current `bluetooth_sink_remote_address` but missing from that list loses its pairing the next time a different phone is
targeted.

### The `try_reconnect_times_ >= 5` limit is the tclink link, not Bluetooth

The strings `Try reconnect, times:%d` and `try_reconnect_times_ >= 5, return.` are logged from **LinkTcV2.cpp** (lambda
0x36ad4c, source lines 788 and 785). Each try runs `rm -rf /tmp/tclink_cmd.domain` and `rm -rf /tmp/tclink_data.domain`,
then sends `STOP-TCLINKAPP` and `START-TCLINKAPP` to tc_daemon (singleton 0xd4d08, send 0x347510). It stops after 5 tries
(counter at +0x30). So the "5-retry budget" in doc 14 (test plan item 2) is about restarting tclink and does not apply to
Bluetooth reconnects (static). The Bluetooth retry is the separate `timeout, post reconnect` path (0x772ec and 0x93ca4)
with `MSG_BLUETOOTH_SETTING_CONNECT_FAILED count=%d` (0x7c224); its limit was not traced.

## 4. Watchdog: 10 s timeout, fed every 3 s, optional (static)

Evidence: main 0x4fc28; WatchDog ctor 0xda7c8, RunWatchDog 0xda7e8, StopWatchDog 0xda8dc, WatchDog::WatchDogThread 0xda468
(exported symbol).

- Ctor 0xda7c8 (called from main with 3): feed interval 3 s, timeout 10 s.
- WatchDogThread 0xda468 opens `/dev/watchdog` write-only, then issues WDIOC_SETOPTIONS (DISABLECARD), WDIOC_SETTIMEOUT(10),
  WDIOC_GETTIMEOUT (logs `recheck timeout: %d`), WDIOC_SETOPTIONS (ENABLECARD). The loop is KEEPALIVE then sleep(3) until
  the stop flag is set; it then issues **DISABLECARD** and closes. A clean stop therefore disarms the hardware watchdog.
- StopWatchDog 0xda8dc only sets the flag. main calls it after the UI loop returns, before power-off or reboot.

### The watchdog is optional

main (0x4fc28), in prose: it constructs `WatchDog(3)` and calls RunWatchDog only if **neither** `/etc/flag_system_log`
**nor** `/etc/flag_watchdog` exists (both tested with `access(F_OK)`). If either file exists, sdvcam never arms
`/dev/watchdog`. `/etc` is in the overlay, so the flag persists.
`flag_system_log` also raises logging: log_init gets level 10 and writes to `/tmp/log` with prefix `LOG-`.

Relevance (inferred): docs 12, 14 and 16 treat sdvcam as not hot-restartable because of the watchdog. Creating
`/etc/flag_watchdog` and rebooting should remove that constraint for development, at the price of no automatic recovery if
sdvcam hangs. Whether the kernel or U-Boot arms the watchdog before sdvcam (doc 14 saw `state=active`) is open
(needs-runtime).

### main lifecycle

Sequence: `BootTime after load sdvcam!`, log_init("sdvcam"), watchdog (above), MainModule, PresenterManager,
SettingsManager and Layer singletons, `UIThreadLoop` thread, wait on a condition variable, StopWatchDog, then the exit code
from MainModule (0x121de4): 1 = power-off, but reboot if ACC returned (`acc is connected again, so reboot`);
2 = `reboot -f`; 4 = `poweroff -f`. Commands run via `system()`. The OTA path (section 1) exits with the reboot code (static).

## 5. Method map from `log_printf` call sites (static)

Finding 0004 holds a 1,157-row table (`first_site, last_site, n, fstart_guess, file, method`); it is not reproduced here
and lives in the research findings (`w4/0004-sdvcam-method-map-from-log-calls.md`). Summary and method:

- `log_printf(file, func, line, level, fmt, ...)` is at PLT 0x4bf24 with 4,707 call sites (4,125 resolve both strings).
  r0 = source path, r1 = method name, r2 = line, r3 = level (0 info, 2 error), format at [sp]. Example: BluetoothCtrl::ConnectBt
  logs at 0xbc860 (file string 0x40591c, function string 0x405c0c, line 699).
- `first_site`/`last_site` bound a method's log calls; `fstart_guess` (nearest preceding `bl` target) is often the entry but
  can be 8-12 bytes late when the function loads the GOT before `push` (ConnectBt: true entry 0xbc7dc, guess 0xbc7e8).
  Take exact entries from the Ghidra index. `operator()` rows are lambdas.
- Caveat: some logged names do not match behaviour (0xcff5c logs `IsNewVersion` but checks the upgrade result).
- Cross-check against doc 14 seeds: BtsLinkClient RemoveDevice 0xd38e8, RemoveAllDevice 0xd3a48, DisconnectBt 0xd3cf4 match.
  BtsLinkClient::ConnectBt 0xd3b84 is consistent (the guess 0xd3c20 is an inner call target).
- Largest groups by named methods: VideoEnc_Component 67, VideoDec_Component 37, mpi_venc 33, LinkTcV2 29, mpi_vo 25,
  RecRenderSink 24, MediaFileManager 23, BtsLinkClient 21, videoInputHw 21, Demux_Component 21. Presenters: CastPresenter,
  BluetoothSinkPresenter, BluetoothSourcePresenter, SystemPresenter (14), PreviewPresenter, PlaybackPresenter, CitPresenter.

## 6. Ghidra dump status and tooling (static)

(Finding 0001 is superseded by 0012 and was not used separately.)

- REA `decompile-all` cannot process ARM ELF (sdvcam, bts_daemon) on the Windows host: the checkpoint directory must be an
  absolute POSIX path, and with such a path the Windows Ghidra provider rejects the target (`target_format_unsupported`,
  accepts only PE/MZ/raw-6502). Other disassemblers were unavailable on that host.
- The dump used Ghidra 12.2 `analyzeHeadless` directly, one JVM at a time with a 1800 MB heap: phase 1 import plus default
  auto-analysis into a saved project; phase 2 a read-only post-script writing one decompiled `.c` file per function plus an
  `index.tsv` (addr, name, size, status). It skips existing files, so it is resumable. JVM start-up takes several minutes.
- Result: **12,366 functions** = 11,152 decompiled, 1,213 thunks/externals, **1 failure** (0x209b8c, constructor p-code
  errors). 1,062 functions have real names from `.dynsym` (689 in `EyeseeLinux::`); the rest are `FUN_<addr>`.
- Known gaps: functions reached only through vtables are sometimes not created (checksum 0x2d245c, IPCLinkPipe::Write 0x2d57a0).
  Use the `.dynsym` vtable slots plus the disassembly listing.
- Annotations were not persisted; names established are recorded in section 5 and the other sections of this doc.

### Second pass (2026-12-03, "v2")

A gap-filling pass on the saved project (Ghidra 12.2 headless on macOS, JDK 25) closed the gaps above:

- **The failure at 0x209b8c is the embedded Lua 5.1 VM** (`luaV_execute`, the same code as `bts_daemon` 0x9d01c, see doc
  [24](24-bts-daemon.md) sections 1 and 6). The v1 note's error text is wrong: the stub Ghidra wrote says "Bad instruction
  count exceeded" with overlapping instructions. Cause: dispatch is `ldr pc, [table, op, lsl #2]` with the table address on the
  stack, so Ghidra sized the table from the 6-bit opcode mask (64) and decoded string data past its end. Lua 5.1 has 38
  opcodes; a 38-entry jump-table override (table at 0x4c857c) makes it decompile (4,936 bytes).
- **Missing functions recovered: 1,528.** Entries come from code pointers in data (vtables, callback tables, init arrays; the
  low bit selects Thumb), then from direct calls out of the new functions, accepted only in `.text`/`.init`/`.fini` (Ghidra
  marks `.rodata` executable because it shares the R-X segment). Every recovered entry was cross-checked against an objdump
  listing (in `.text`, instruction at the entry); 5 junk candidates (Thumb decodes inside ARM code, literal pools, one C++
  exception-cleanup fragment) were removed. Both examples above are now functions: the checksum 0x2d245c decompiles to "sum
  the bytes, return the bitwise NOT" (doc [26](26-ipc-protocols.md) section 5), and 0x2d57a0 (100 bytes) is recovered.
- **Section 5 names applied: 761.** Each name is put on the Ghidra function that contains the method's `log_printf` call
  sites, not on `fstart_guess`, and only where the function still had a default name. The doc 14 / section 3 seeds land on the
  exact entries (BluetoothCtrl::ConnectBt 0xbc7dc; BtsLinkClient RemoveDevice 0xd38e8, RemoveAllDevice 0xd3a48, ConnectBt
  0xd3b84, DisconnectBt 0xd3cf4). Where a function already had a `.dynsym` name (90 cases), the log name agrees with it
  (for example `EyeseeLinux::WatchDog::WatchDogThread`). Not applied: 89 conflicts (one function logs as two methods, usually
  inlining), 57 rows whose call sites fall in two functions, 122 with no function at the sites.
- Result: **13,894 functions** = 12,681 decompiled, 1,213 thunks, **0 failures**. Every v1 entry is still present.
- Remaining limits: code reached only through computed jumps, tail calls from unrecovered code, or exception tables can still
  be missing; class names derived from source-file names are usually, not always, the real class; lambdas are unnamed.

## Corrections to earlier docs

| Doc | Statement | Correction | Source |
|---|---|---|---|
| 09 section 2 | Real updater (sprite/IMAGEWTY engine) is inside `sdvcam`. | sdvcam only stages (`tc_upgrade.cfg`) and reboots; U-Boot 2014.07 flashes. The sprite strings in sdvcam are unreferenced. | 0002 |
| 09 section 2 | A `board`/`model`/`version` manifest gate may reject downgrades. | sdvcam checks only the IMAGEWT magic and the path prefix; no version compare. U-Boot checks not traced. | 0002 |
| 14 root causes 1 and 3, test plan item 2 | The 5-retry budget limits Bluetooth reconnects. | It belongs to tclink restart in LinkTcV2; the unpair branch depends on the saved device list, not on retries. | 0005 |
| 18 section 4 | `/etc/flag_watchdog` listed among "touch to enable logging" files. | It disables sdvcam's watchdog; `flag_system_log` does both (logging plus no watchdog). | 0007 |
| 17 | Hidden screens list omits DevPanel and the trigger of the log flags. | Section 2 here. | 0003 |
| 18 hardware summary | Watchdog timeout **16 s**. | 16 s only from kernel probe until sdvcam starts; sdvcam sets 10 s and feeds every 3 s (conflict 1 below). | 0007, captures |
| 09 section 2 | "Flash targets: `/dev/mtd%d`, `/dev/mtdblock%d`, `/dev/by-name/bootlogo`" as part of the IMAGEWTY engine. | Those belong to sdvcam's raw single-partition writer (0xfbd7c), probably the boot-logo save; there is no IMAGEWTY flasher in sdvcam (conflict 2 below). | gap-fill pass |

## Conflicts for review (resolved 2026-12-03)

All three were settled from the gap-filled Ghidra dump (section 6) and existing captures. The original claims are kept for
the record.

1. **Watchdog timeout (doc 18 vs finding 0007): both right, at different stages.** Doc 18 said 16 s; finding 0007 said
   sdvcam programs 10 s. The kernel's `sunxi-wdt` starts at 16 s at probe (dmesg: `Watchdog enabled (timeout=16 sec,
   nowayout=0)` at 0.70 s). sdvcam's WatchDog constructor (0xda7c8) stores 10, `main` creates it with a 3 s feed interval, and
   WatchDogThread (0xda468) issues WDIOC_SETTIMEOUT then reads it back; the boot logcat shows `recheck timeout: 10`.
   So: **16 s at kernel probe, 10 s once sdvcam runs, fed every 3 s.** Doc 12's "about 16 s" after relaunch fits 10 s plus
   restart latency. [static, confirmed by capture]
2. **Where the flashing engine lives (doc 09 vs finding 0002): finding 0002 is right for full-firmware updates.** sdvcam only
   stages an IMAGEWTY update (IsFirmwareExist 0xcfb54 checks the magic, StartUpgrade 0xd0214 writes `tc_upgrade.cfg`, then
   reboot). A scan of every PC-relative string load finds no reference to the `sprite update error` / `ota get image config`
   strings, so they are dead in sdvcam; the matching `tc_upgrade.cfg` / `upgrade_finished` / `IMAGEWTY` / `spinor sprite
   write fail` strings all lie inside the U-Boot item of the boot package (flash 0x35400-0xBD400). sdvcam does have one direct
   flash writer: a raw file-to-partition copy (0xfbd7c: MEMGETINFO, read/write, `fdatasync` on `/dev/mtd%d`), probably the
   boot-logo save path (`SystemPresenter::SaveBootLogo` 0x80704; link not traced). [static for sdvcam's side; U-Boot side
   inferred from string placement]
3. **Meaning of `flag_watchdog` (doc 18 vs finding 0007): finding 0007 is right; doc 18 is wrong.** `main` (0x4fc28) arms the
   watchdog only if neither `/etc/flag_system_log` nor `/etc/flag_watchdog` exists, and init script `S12app` writes
   `0` to `/sys/class/watchdog/watchdog0/switch` when `/etc/flag_watchdog` exists. **Present = hardware watchdog off and never
   armed by sdvcam.** It does not change logging. [static]

## Needs-runtime checklist

- [ ] What triggers CheckFirmwareTask_ (card insert versus boot scan) and which file name pattern it looks for (0xcf48c, 0x85e38, 0x80344).
- [ ] Whether U-Boot rewrites `upgrade_finished=1` itself, and where `tc_upgrade.cfg` must sit (card root assumed).
- [ ] How DevPanel (panel id 8) is opened from the UI (gesture, tap count or panel-type value).
- [ ] Whether the RPC listener started by code A survives a reboot, its port and transport, and what it exposes. — partly answered, doc 29 §4: in normal operation nothing listens on 24465 and no unexplained TCP listener exists; code A itself was not entered.
- [ ] Bluetooth reconnect limit, if any, in BluetoothSinkPresenter::HandleBluetoothAdapterMsg (0x7bd80 and following).
- [ ] Confirm the ConnectBt remove branch by temporarily dropping a non-essential paired device from the saved list (back up the bts sink TLV store first).
- [ ] Kernel watchdog state with `/etc/flag_watchdog` present (does the kernel or U-Boot arm it anyway?).
