# 13 — Hidden / undocumented features

Things present in the firmware that are **not in the user manual** and not reachable
from the normal menus. Found by enumerating every UI panel class in `sdvcam` and
subtracting the ones referenced by the menu Lua (`launcher_view.lua` /
`setting_view.lua`), plus reading the config Lua that no menu exposes.

> Method (reproducible): `strings usr/bin/sdvcam` → extract `*Panel/*Dialog/*View`
> class names (RTTI typeinfo + plain), then `comm -23` against the panels named in
> `res/data/*.lua`. The remainder is code with no menu entry.

## Hidden screens (in the binary, no normal-menu path)

| Class | What it is | How reached |
| --- | --- | --- |
| `CitPanel` + `CitTesterDialog` | **CIT factory hardware-test suite** (`cit_view.lua`) | taps on **Settings → Firmware version** (trigger is in the binary) |
| `ShowUpgradeConfirmDialog` | **Local firmware-update** confirmation | shown when an update image is detected (the SD/IMAGEWTY path — see [09](09-deep-dissection.md)) |
| `SetupWizardPanel` | First-boot setup wizard (language/pairing) | only on a fresh unit / after factory reset (overlay wiped — see [03](03-flash-layout.md)) |

(The rest of the non-menu classes — `BasePanel`, `NativeWindow`, `StatusBarPanel`,
`PreviewPanel`, `LauncherPanel`, `PopPanel`/`PushPanel`, `Show*Dialog`, etc. — are the
always-on runtime UI and generic dialog framework, not hidden menus.)

### CIT factory-test suite — contents (`res/data/cit_view.lua`)
Data-driven list of hardware self-tests (each `{ name, text, enable, type }`;
`type = active|inactive`, `enable = 1|0`):

turn (front **+ rear** turn-signal lines) · brightness · light sensor · key (power
up/down) · tp (touchscreen) · mic (record+playback loopback) · speaker · **aux** ·
**fm** (transmit) · bluetooth · wifi · tf card · rtc · acc (ignition) · cast ·
**gsensor** (accelerometer). Entry/exit, "all test end", pass/fail prompts are in the
`ml_cit_*` strings.

Customization: the test list is editable (toggle `enable`, reorder, drop tests), and
because entry is just the `CitPanel`, the menu can be re-gated or left accessible.

## Hidden tunables — config Lua with **no menu at all**
Loaded by `sdvcam` at startup; the only way to change them is editing the file in the
rootfs (then repack — [04](04-squashfs-unpack.md)/[11](11-adb-over-wifi.md)).

### Audio DSP / "3A" — `res/data/voice3a_config.lua`
Separate profiles for **mic**, **speaker**, and **Bluetooth** audio paths. Affects
CarPlay call + Siri + voice-command quality — invisible in the UI. Mic profile defaults:

```
enable_aec=1  enable_aecm=0  enable_ns=1  enable_agc=1
aec_level=1   aecm_level=4   ns_level=2   agc_db=3  agc_targetdb=1
noise_buffer_size=32000   delay_time=0
save_dbg_{noise_mic,aecm,ns,agc}_file=0   # debug captures (off)
```
(`config_spk_project`: `agc_db=10, agc_targetdb=2`. `config_mic_bluetooth`: its own
AEC/NS/AGC set.) Knobs: AEC = echo cancel, NS = noise suppression, AGC = auto gain;
`*_level`/`*_db` set strength. The `save_dbg_*` flags dump raw DSP streams for
analysis.

### Camera / encoder pipeline — `res/data/dataflow_config.lua`
The actual recording profiles (`camera_format` 720P→4K): per-channel `width/height/
fps/bitrate/buf_num/isp_used`. Editing this changes record **bitrate**, channel
geometry, or adds profiles. Coupled to the binary — a header comment says *"keep in
sync with `PreviewPresenter::InitCamera()`"*, so changes must match what the code
expects (channel count/order).

## Hidden debug hooks
- **System-log capture** — `usr/bin/copy_system_log.sh` (flag-gated) copies
  `/tmp/log/sdvcam.INFO` + `logcat-log` to the TF card and lights the
  `launcher_status_system_log_on` status icon. Setting its flag is a clean way to pull
  live logs off the unit for debugging.
- **SoC register dump** — `sdvcam` runs baked-in `sunxi_dump` debug reads, e.g.
  `echo 0x07000000 > /sys/class/sunxi_dump/dump && cat /sys/class/sunxi_dump/dump`
  (and `0x14A8000,0x14A8100`). Pure engineering register inspection.

## Customization angles unlocked
- **Tune CarPlay call/Siri audio** — `voice3a_config.lua` (AGC/NS/AEC levels).
- **Change recording bitrate / profiles** — `dataflow_config.lua`.
- **Re-map or lock the CIT menu** — `cit_view.lua`.
- **Enable logging** for our own on-device debugging — the system-log flag.
- **Local-update flow** (`ShowUpgradeConfirmDialog` + IMAGEWTY) is the FEL-free
  custom-firmware delivery path to pin down — see [09](09-deep-dissection.md).

> Status: all **[confirmed]** from static analysis. The exact tap count/handler that
> opens `CitPanel` lives in the `sdvcam` binary (not a text file); it was not resolved
> by string search and would need disassembly to re-map.
