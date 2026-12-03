# phone_switch — two drivers, one W904

Stock firmware only ever reconnects to the **last** phone that used it (one
`bluetooth_sink_remote_address`), never tries any other paired phone, and kills
its Bluetooth once CarPlay is up. With two drivers that means manual reconnects
and the "turn off Bluetooth *and* Wi-Fi" dance. Background:
[../../docs/14-multi-phone.md](../../docs/14-multi-phone.md).

This adds, without patching any binary:

- **"Switch to <name>" home tile** — tap it and CarPlay moves to the other phone in
  ~10 s: only `sdvcam` is restarted, not the unit (falls back to a ~40 s reboot if
  that fails). No menu opens; the caption always names the phone the next tap
  connects to.
- **Wi-Fi gate** — only the selected phone can start CarPlay. Without it, the other
  iPhone (which remembers the hotspot) can rejoin and win CarPlay over Wi-Fi before
  the selected phone finishes its Bluetooth step.
- **Automatic fallback** — if the remembered phone fails twice (~50 s), the unit
  switches to the other phone and restarts. Covers "she drove last, I'm alone".
  Never falls back twice in a row, so an empty car costs at most one extra restart.
  A phone connecting disarms it for that boot.

## How it works

| Piece | Where on the unit | Role |
|---|---|---|
| `S11btswitch` | `/etc/init.d/` (overlay) | Before `S12app` starts `sdvcam`: applies a queued switch to `/data/setting.lua`, starts the watcher. Never blocks boot. |
| `btswitch-watch.sh` | `/data/btswitch/` | Streams `logcat`. `AudioOutputPanel.cpp Show` = tile tapped; `CONNECT_FAILED count=1` = second failure; `MANAGER_CONNECTED` = disarm. Learns each phone's Wi-Fi MAC. A switch writes `/data/btswitch/next` and runs `btswitch-fast.sh`. |
| `btswitch-fast.sh` | `/data/btswitch/` | Kills `sdvcam`, blanks the screen, applies the switch, flips the gate, restarts stale `hostapd`/`udhcpd` and `sdvcam` with its original environment (~2 s gap; the 10 s hardware watchdog is fed by `sdvcam`). Reboots on failure. |
| `btswitch-gate.sh` | `/data/btswitch/` | Every second: `route add -host <ip> reject` for the IP of each known phone that isn't selected. |
| `wifimap` | `/data/btswitch/` | Learned `BT address → Wi-Fi MAC` per phone (iPhones use a private Wi-Fi MAC). Never committed. |
| `btswitch.conf` | `/data/btswitch/` | The two phones' full addresses (written by the installer, or copied from the SD card). Never committed. |
| `btswitch-touch.sh` | `/data/btswitch/` | Runs **only while the home screen is up** (watcher starts it on `LauncherPanel.cpp Show`, kills it on any other panel). Reads `/dev/input/event2`; a tap released inside `tile.conf` writes `TILE_TAP` into the log. |
| `tile.conf` | `/data/btswitch/` | Tile touch area (screen coords 1600×600), measured on the 4-tile layout. |
| `launcher_view.lua` | `res/data/` (overlay) | Home: CarPlay, AirPlay, Settings, **Switch to …** (`panel = "NullPanel"`: opens nothing). |
| `ml_switch_phone` | `res/lang/zh-EN.xml` | Tile caption, rewritten by `S11btswitch` on every boot/switch to `Switch to <next phone>`. |

### Why the tile reads the touchscreen

Tiles are config-only, so a tile can't run code. v1 used `AudioOutputPanel` as the
trigger (opening it logs `AudioOutputPanel.cpp Show`), but that menu then stayed
frozen on screen during the restart — and the screen can't be blanked from a
script (`/dev/fb0` isn't the visible layer; the panel is rotated and the UI is a
separate display-engine buffer; `fb0/blank` is ignored). So the tile is now a
do-nothing `NullPanel` and the tap is read from the touchscreen directly:

- evdev delivers every event to every reader, so `sdvcam` is unaffected.
- busybox has no `od`/`xxd`; each 16-byte `input_event` is read with `dd` and
  decoded with `busybox hexdump -e '4/4 "%d "'` (`type | code<<16`, `value`).
- The reader signals the watcher by writing an entry straight into the log
  device: `printf '\004btswitch\000TILE_TAP\000' > /dev/log_main`.
- Never during CarPlay (frequent touches); stopped with `kill -TERM -<pgid>`
  (busybox `kill` rejects `--`).

## Install / uninstall (from your computer, unit on adb)

```sh
./install.sh AB:CD EF:01        # last two pairs of each phone's BLUETOOTH address
adb reboot
./uninstall.sh                  # restores the previous home layout; reboot after
```

Both phones must already be paired with the unit. Only the tails are passed in —
the full addresses are looked up in the unit's own paired list.

## Editing the phones from the SD card

Copy [`carpuride_phones.conf.example`](carpuride_phones.conf.example) to the card's
root as `carpuride_phones.conf`. The watcher re-reads it on every switch; valid
values are saved on the unit so they keep working without the card. Addresses can
be full or just the last two pairs; either way it must match exactly one phone
in the unit's paired list (a full address is checked too, not just a tail). The
file is **parsed, not executed** (the watcher is root and anyone can insert a
card); anything malformed, unpaired, ambiguous or duplicated is ignored and
logged.

Optional `NAME_A` / `NAME_B` set the tile caption ("Switch to <name>"; letters,
digits, space and `'._-`, max 18 chars). Without them the phone's Bluetooth name
from the paired list is used, else the address tail.

Use the phone's **Bluetooth** address (iPhone: Settings → General → About →
Bluetooth), not "Wi-Fi Address". Classic Bluetooth pairing uses the real address;
Apple's private addresses are a Wi-Fi/BLE thing.

## Logs

`/tmp/btswitch.log` on the unit (RAM; lost on reboot, kept across fast switches), e.g.

```
19:30:41 boot: target set to ...AA:AA
19:30:41 watcher up (target ...AA:AA, fallback=1, boot=tile, skip=0)
19:30:52 phone connected; fallback disarmed for this boot
```

## The Wi-Fi gate

Wireless CarPlay = Bluetooth introduction + a session over the unit's Wi-Fi, and
the unit takes whichever iPhone reaches it over Wi-Fi first. The firmware has no
`iptables`, `ip`, `iw` or `hostapd_cli`, but busybox `route ... reject` works: the
unit stops answering that IP, so the phone can sit on the Wi-Fi but can't start
CarPlay.

- **Learning:** the first station that joins within 20 s of the selected phone's
  Bluetooth connect is that phone. A MAC already linked to the other phone is never
  re-assigned. Unknown devices are never blocked.
- **Restarting the hotspot flushes ARP**, which briefly made a blocked phone look
  gone (seen live: the old phone grabbed CarPlay for a few seconds). The gate
  remembers IP→MAC in RAM; `udhcpd` gives each phone the same IP back.

## Limits / next

- The non-selected phone **stays associated** to the hotspot (it just can't do
  CarPlay) — same as stock, where any phone that knows the network auto-joins.
  Kicking it off needs `hostapd`'s control socket or a deny list (hostapd 2.7).
- Dashcam recording pauses for the ~10 s restart; the home screen stays frozen for
  ~3 s until `sdvcam` redraws.
- `tile.conf` matches the 4-tile layout; re-measure if the layout changes (without
  `tile.conf` the reader just logs tap coordinates).
- A true no-restart switch needs `sdvcam`'s in-memory target changed: the
  `sdvcam`↔`bts_daemon` pipe framing (command codes known, docs/14).
- Two phones. More would need a picker; the tile can only say "next".
