# 28 - Hidden and debug switches (trigger files, scripts, logging hazards)

This extends [17](17-hidden-features.md), which covers hidden screens (CIT), hidden Lua tunables and the
`flag_system_log` log-capture hook. Only the new material is detailed here. The CIT suite is cross-checked
briefly in section 6. Confidence tags: **static** = read from the rootfs or binary strings,
**inferred** = reasoned from adjacent code or naming, **needs-runtime** = unverified on a live unit.
Source findings: w5 0008, 0009 and w6 0007 to 0010. Addresses are file offsets in the named binary string
dump (`sdvcam +0x...`) or function addresses (`bts_daemon 0x...`).

> Convention in this firmware: behaviour is switched by the **existence** of a file. Contents are never
> read. None of the files below ship in the stock rootfs. They are created at runtime or by the owner.

## 1. Trigger-file switches

| Trigger file | Checked by | Effect | Confidence | Evidence |
| --- | --- | --- | --- | --- |
| `/etc/flag_system_log` | `tc_daemon`, when `sdvcam` exits | Runs `copy_system_log.sh` to dump logs to the TF card (already in doc 17) | static | tc_daemon +0x12a6e |
| `/etc/flag_tclink_log` | `tclink`, `libtcap.so`, `libtccp.so` | Verbose logging for the live CarPlay/AirPlay plugin stack | static (consumers); inferred (verbosity) | sdvcam +0x4021ed (touch), +0x402277 (rm) |
| `/etc/flag_lylink_log` | legacy `lylinkapp` | Inert: the binary is absent from this build | static | sdvcam +0x4021b0, +0x402240 |
| `/etc/flag_lylink_daemon_log` | `tc_daemon` (decides whether `lylink_daemon` output goes to `/dev/null`) | Inert: the binary is absent | static | sdvcam +0x4021cb, +0x402258 |
| `/etc/disable_watchdog` | `tc_daemon`, next to its `/dev/watchdog` open and feed code | Probably stops `tc_daemon` feeding the hardware watchdog | inferred (branch not disassembled) | tc_daemon +0x12ac7, block at +0x12c5d |
| `/etc/flag_watchdog` | `sdvcam` `main` (0x4fc28; string at 0x4fd4c), and init script `S12app` | **Present = hardware watchdog off.** `S12app` writes `0` to `/sys/class/watchdog/watchdog0/switch`, and `main` skips arming `/dev/watchdog` (as it also does when `/etc/flag_system_log` exists). Not related to ACC power-down: the nearby `ready to poweroff.` / `acc is connected again` strings belong to other code. (Corrected 2026-12-03; was "ACC-loss function, direction unknown".) | static | `main` 0x4fc28; `S12app` line 95; doc [23](23-sdvcam.md) conflict 3 |
| `/mnt/extsd/flag_capture`, `/mnt/udisk/flag_capture` | `sdvcam` | Probably starts dumping raw NV21 frames (`yuv440_%05d-%dx%d.nv21`) to the same mount | inferred | sdvcam +0x409928, +0x409940; paths at +0x4098b6, +0x4098d8 |

Notes:

- The four `*_log` files are **one logical switch**. A single `sdvcam` routine (log line `enable: %d`, +0x402208)
  `touch`es all four. The matching routine (+0x402228 onward) `rm`s all four. Where the UI toggle lives was not
  resolved. Only `flag_system_log` and `flag_tclink_log` change anything on this build (static).
- `/etc/disable_watchdog` and `/etc/flag_watchdog` are **different files with different owners**. Do not
  conflate them. The kernel-level watchdog behaviour (`nowayout`, sysfs `switch`) is a separate mechanism
  documented from the driver side in [12](12-hardware-and-performance.md).
- `/etc` lives in the overlay, so a flag created there survives reboots until a factory reset wipes the
  overlay ([03](03-flash-layout.md)).
- Safety: test the watchdog flags only on the bench, with the unit's own backup in hand and the reset
  button or FEL recovery within reach. A "stop feeding the watchdog" effect would reboot the unit. Never
  test them while driving.

## 2. HCI packet log: `/etc/btstack_hcidump`

- If `/etc/btstack_hcidump` exists (contents ignored), the `BtsManager` constructor in `bts_daemon` calls
  `access()` on it (static, ctor 0x1ed78). It then opens BTstack's `hci_dump` in PacketLogger format (mode 2)
  via 0x65f18 (static).
- Output is `/tmp/hci_dump_sink.pklg`, or a `_source.pklg` variant in source mode. The log line is
  `Packet Log: %s`. The file opens in PacketLogger or Wireshark.
- The flag is in `/etc`, so it persists across reboots (static, overlay). The log is in `/tmp` (tmpfs/RAM).
  No size cap was found (static). A long session will use RAM, so remove the flag and file when done.
- **Privacy hazard:** a pairing captured this way contains link keys (static for the mechanism). Treat the
  `.pklg` as a credential: do not post it, and re-pair after sharing it.
- The flag is tested once, in the constructor (0x1ed78), so it must exist before `bts_daemon` starts; creating it
  later changes nothing until the next daemon start (inferred from a single `access()` call site; not run).
- Evidence trail: ctor 0x1ed78 `access("/etc/btstack_hcidump")`, `hci_dump_posix_fs_open` 0x65f18 called with mode 2
  (w5/0008, function map in doc 24 section 5).
- Use: this could answer the open runtime questions in [14](14-multi-phone.md) (what crosses HCI when a
  second phone connects) without patching anything. needs-runtime.

## 3. Logcat is a credential store

- Every SPP write (IPC command 93) is logged twice with the **whole buffer in hex**. The first log is in
  `OnParserInfo` (case 93, format string `IPCBTSLINK_CMD_SPP_WRITE id:%d buf:%s, len:%d`, 0x3b05c). The second
  is at `RFCOMM_EVENT_CAN_SEND_NOW` (function 0x1cf34) (static).
- During wireless CarPlay setup those buffers are iAP2 frames. They include the accessory identification and
  authentication exchange and the Wi-Fi information message that carries the **AP SSID and passphrase**
  (static for the logging, inferred for which frame carries what). (Full SPP_WRITE payloads seen live in the log
  buffer, including iAP2 frames and the MFi certificate, doc 29 §11.3.)
- The reporting worker confirmed these frames exist in a private on-unit capture. Nothing from it is
  reproduced here.
- A second worker independently reports that the live boot capture holds the hotspot credentials in hex, together with
  full MAC addresses and phone names (w3/0015, static); only the log location is cited here. Its address for the
  SPP_WRITE log string is 0x3bdf0, a case body inside `OnParserInfo` (the function is at 0x3b05c in w5/0009); treat
  the two as the same site (inferred).
- Consequence: **any saved `logcat` output from this unit is sensitive.** Mask it the same way as
  `hostapd.conf` before sharing. This covers the `logcat -v time -d` method in doc 14, the log tap used by the
  phone-switch watcher, and the two collectors that write logcat to the TF card: `copy_system_log.sh`
  (doc 17) and `tc_debug_entry.sh` (section 4). That the TF-card copies contain the same payloads is inferred
  from the logcat content, not separately observed.

## 4. Manual diagnostic scripts (present, never started by the stock image)

Both scripts were read in full. Nothing in the image references them (no init script, udev rule, mdev rule,
cron entry or binary string), so they run only when someone with a shell starts them (static, rootfs
`usr/bin/`).

### `/usr/bin/tc_debug_entry.sh` (SD-card diagnostic harness)

1. It guards against a double run with a marker file in `/tmp`, and raises kernel `printk` to 8.
2. It waits for `/mnt/extsd` to be mounted, then creates `log/log-<timestamp>/` on the card.
3. Inside, it writes `logcat/` (rotating, 10 files of 1024 KB, only if `/usr/bin/logcat` exists), raw
   `/proc/kmsg`, and a `log-monitor` file. Once a second, `log-monitor` appends meminfo, `top -n1 -b`, the
   thermal zone 0 temperature and `/proc/interrupts`, each with begin/end markers.
4. It self-terminates if `log-monitor` is deleted, so **pulling the SD card or deleting that file stops it**
   cleanly.

Use: get a shell ([08](08-adb-without-uart.md), [11](11-adb-over-wifi.md)), run it in the background,
reproduce the fault, then pull the card. The resulting logcat carries the section 3 hazard.

### `/usr/bin/monitor-selfboot.sh` (generic respawn watchdog)

It reads process names from `/tmp/processlog` (one per line), waits for the file, then loops: any listed
process with no `ps` match is re-`exec`ed. Nothing creates `/tmp/processlog` in stock operation, so the
script is permanently idle if started. Treat it as bring-up leftover tooling (static; purpose inferred).

### Other unreferenced manual tools

Per the binary inventory (w3 0003, not re-derived): `/usr/bin/reboot_efex` (reboot into Allwinner FEL, handy
to reflash when the UI hangs but a shell works), `mtop` (Android-style `top`), `getevent` (raw input events).

## 5. Maintenance notes (licence and binding checks, dead subsystem)

Locations only. No identity or licence values are recorded here.

- **Identity/binding checks that affect restores.** `S00tca` runs `/usr/bin/tca` with fixed uid/gid
  arguments at every boot, before the rest of `rc.final`. Code paths in `tca` can write a CRC'd record to the
  SPI-NOR `otadata` partition (or format eMMC boot1). The flash target was not confirmed (static for the code
  path, inferred for the effect; w3 0017). Separately, `bts_daemon` contains a vendor device-binding gate that
  can force a reboot (inferred; w5 0010). Rule of thumb: restore a flash dump only onto the unit it came from,
  and do not mix rootfs and boot0 across units. Neither check was seen to brick a unit in static analysis.
- **Legacy lylink subsystem is dead weight.** `tc_daemon` still accepts `START-/STOP-LYLINKAPP` and
  `START-/STOP-IPCLYLINKAPP` on its FIFO (w3 0005). `sdvcam` still has "rm all lylink files" cleanup and an
  `/etc/lylink/` directory. The binaries those commands launch (`lylinkapp`, `lylink.sh`, `lylink_daemon`) are
  absent (w3 0003), so sending those commands is a no-op (static). The two lylink log flags in section 1 are
  inert for the same reason.
- **`tc_daemon reboot` supervisor mode** (w3 0020, not re-derived): with a `reboot` argument `tc_daemon`
  owns the watchdog and restarts a crashed `sdvcam`. Stock boot runs it with no argument.

## 6. CIT factory test: cross-check of doc 17

The on-disk `res/data/cit_view.lua` matches doc 17: 16 tests (static). Additional detail:

- Five tests are not active by default: `tf_card`, `cast` and `gsensor` are `inactive`, and `rtc` and `acc`
  are `inactive` with `enable=0`. The other 11 are `active`. Whether `inactive` means "listed but not driven"
  is an interpretation (inferred).
- `sdvcam` references `usr/share/minigui/res/audio/cit.wav` (+0x40831f), beside the `cit_view.lua` path
  (+0x402af0). It is probably an audio cue for the speaker test or pass/fail feedback (inferred).
- `ml_cit_quit` and `ml_cit_quit_prompt` exit the suite. No destructive step was found in any test (static,
  from the `ml_cit_*` strings and the Lua).
- The entry trigger (Settings, Firmware version taps) is still unresolved past doc 17. It needs `sdvcam`
  disassembly.

## Conflicts for review

None between the findings in this area. Doc-level corrections are in section 7. Detail is in
`_compiled/conflicts-10.md`.

## 7. Notes on docs 01 to 18 (not edited)

- **Doc 14** (logcat method, watcher): add a warning that saved logcat contains iAP2 frames with the hotspot
  SSID and passphrase (section 3). Its open questions could use the `btstack_hcidump` switch (section 2).
- **Doc 17**: (a) its title line reads "13" although the file is number 17, so cross-references are
  inconsistent. (b) It calls the log flag a clean way to pull logs. That is true, but the output holds
  credentials (section 3). (c) It describes `flag_system_log` alone, which is one of a four-file group
  (section 1).

## Needs-runtime checklist

- [ ] Confirm `/etc/btstack_hcidump` produces `/tmp/hci_dump_sink.pklg` with PacketLogger framing, and measure
      the file's growth rate (no size cap found) (w5 0008).
- [ ] Use the HCI dump to answer the doc 14 open questions on a live unit (w5 0008, w5 ledger).
- [ ] Confirm the HCI dump flag is read only at `bts_daemon` start (create the file, restart the daemon, and compare with creating it while running) (w5/0008, inferred).
- [ ] Verify a saved logcat from a wireless CarPlay session contains the iAP2 Wi-Fi information frame, and
      that `copy_system_log.sh` and `tc_debug_entry.sh` output carry the same payloads (w5 0009, inferred).
      — partly answered, doc 29 §11.3: the live buffer holds full SPP_WRITE payloads (iAP2 link packets, MFi
      certificate); the Wi-Fi information frame was not identified and the TF-card copies were not checked.
- [ ] Determine semantics of `/etc/disable_watchdog` (present = feeding stopped?) on a bench unit with
      recovery to hand (w6 0007).
- [x] ~~Determine semantics of `/etc/flag_watchdog`~~: present = hardware watchdog off (settled statically 2026-12-03, see the table above and doc 23 conflict 3) (w6 0007).
- [ ] Confirm `flag_capture` on SD or USB starts raw NV21 dumps, and the file format and size (w6 0007).
- [ ] Locate the UI setting that touches the four `*_log` flags (w6 0007, unresolved).
- [ ] Confirm `tc_debug_entry.sh` runs on the live unit and stops on SD removal (w6 0008, not executed).
- [ ] Confirm the `tca` flash target and whether it re-stamps identity data on non-matching hardware (w6 0010 via w3 0017).
- [ ] Confirm what `cit.wav` is played for and the exact CIT entry trigger (w6 0009).
