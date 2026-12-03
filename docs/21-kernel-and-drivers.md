# 21 — Kernel and drivers (static analysis of the stock 4.9.118 kernel)

Scope: the kernel image, its reconstructed configuration, the built-in drivers,
the 12 loadable modules, and the userspace-visible interfaces (ioctls, sysfs,
device nodes) that matter for modifying or interoperating with the unit. It
extends docs 01, 05, 10, 12, 16 and 18 and corrects some of them (see
"Corrections to docs 01-18").

Method and confidence tags:

- **static**: read directly from the flash image, rootfs, module files or a
  captured boot log (dmesg).
- **inferred**: deduced from static evidence (symbol presence or absence,
  public BSP headers, code size). Could be wrong.
- **needs-runtime**: cannot be settled without a powered unit.

There is no embedded kernel config, so everything about config is inferred from
the kallsyms text-symbol table. Symbol addresses are virtual addresses
(`VA = Image file offset + 0xc0008000`). Flash offsets are in the 16 MiB SPI-NOR
dump. Ioctl command numbers are constants collected from the Thumb-2 handlers;
the *names* of display ioctls are matched to public Allwinner BSP headers and
are therefore inferred. No decompiler was used; a small stdlib Thumb-2 decoder
was written for this work, so a few "not decoded" branches remain.

Privacy: this doc records where per-unit identifiers live, never their values.

## 1. Kernel image

| Item | Value | Conf. |
|---|---|---|
| Container | legacy U-Boot uImage, 64-byte header at flash `0x100000` (start of the `boot` partition); name field says "ARM OpenWrt Linux-4.9.118" | static |
| uImage fields | os=Linux, arch=ARM, type=kernel, comp=none; load = entry = `0x40008000`; data size `0x25f688`; data ends at flash `0x35f6c8` | static |
| CRCs | header CRC and data CRC both verify (zlib crc32) | static |
| Payload | ARM zImage, magic `0x016f2818` at flash `0x100064`; XZ stream at flash `0x102700` (boot + `0x2700`) | static |
| Decompressed | raw `Image`, 4,988,936 bytes, sha256 prefix `926aee53` | static |
| Banner | `Linux version 4.9.118 ... (gcc 6.4.1 OpenWrt/Linaro GCC 6.4-2017.11) #1 SMP PREEMPT Mon Mar 16 2026` at Image offset `0x30506f` | static |
| Link address | `.text` at `0xc0008000` (dmesg: `.text : 0xc0008000 - 0xc030c25c`) | static |
| Instruction set | **Thumb-2 kernel** (`THUMB2_KERNEL=y`): kallsyms addresses are mostly odd; module vermagic says `thumb2` | static |
| Signature / AVB / verity | none on the kernel (consistent with doc 03) | static |

Notes:

- The first XZ magic at boot + `0x2623` is a false hit (corrupt); the real
  stream starts at boot + `0x2700`. Reproduce with stdlib `lzma` on the slice
  `[0x100000:0x380000]`.
- A modified kernel needs both uImage CRCs recomputed (zlib crc32), or U-Boot
  `bootm` will probably refuse it. Whether this U-Boot actually checks them is a
  boot-chain question (needs-runtime / boot analysis).
- Any disassembly must decode as Thumb-2. ARM-mode decoding produces garbage.
- A second `hsqs` magic sits at boot + `0x270000` (flash `0x370000`), after the
  uImage data end. Its superblock fields do not look like standard SquashFS
  (possibly the vendor-permuted format of doc 04). Unresolved flash-map question.

### kallsyms

`CONFIG_KALLSYMS=y`, `KALLSYMS_BASE_RELATIVE=y`, `KALLSYMS_ALL=n`: 24,829 text
symbols (`T`/`t`/`W`), no data symbols. `CONFIG_IKCONFIG` is off: no `IKCFG_ST`
marker in the Image, and an REA build-config inspection reports config absent
(banner present). — static

| Table | Image offset |
|---|---|
| `kallsyms_offsets[24829]` (s32) | `0x347730`-`0x35fb24` |
| `kallsyms_relative_base` (= `0xc0008000`) | `0x35fb30` |
| `kallsyms_num_syms` | `0x35fb40` |
| `kallsyms_names` | `0x35fb50` |
| `kallsyms_markers[97]` | `0x3a5d20` |
| `kallsyms_token_table` | `0x3a5ea4` |

The labels are 16-byte aligned, so a generic extractor that assumes 4-byte
alignment misses them. `names` was found by brute force against `markers`.
The Image also holds an `__ksymtab_strings` region (`0x40e987`-`0x4303db`) with
about 7,134 exported symbol names. — static

## 2. Reconstructed kernel configuration (inferred)

A subsystem counts as present if its characteristic global functions are in
kallsyms, absent if none of several key entry points exist. Tiny static helpers
can be inlined, so judgement is at subsystem level only. A syscall aliased to
`sys_ni_syscall` (`0xc0029728`) is a hard "not built" (static).

### Core and security surface

| Option | State | Basis | Conf. |
|---|---|---|---|
| ARMv7, `THUMB2_KERNEL`, `ARM_PATCH_PHYS_VIRT` | y | vermagic `p2v8`, odd addresses | static |
| SMP / PREEMPT | y / y (2 CPUs) | vermagic, banner | static |
| IKCONFIG | n | no marker | static |
| MODULES / MODULE_UNLOAD | y / y | `sys_init_module`, `sys_finit_module`, `sys_delete_module` | inferred |
| MODULE_SIG, MODVERSIONS | n / n | no `mod_verify_sig`/`module_sig_check`, no `check_version`; vermagic lacks `modversions`; no appended signatures on any .ko | inferred |
| CC_STACKPROTECTOR | y | `__stack_chk_fail` widely used | inferred |
| `loglevel=1` | console near-silent after boot | cmdline | static |
| Any LSM (SELinux/AppArmor/Smack/Yama) | n | no `security_init` or LSM init symbols | inferred |
| SECCOMP, BPF syscall, PERF_EVENTS, KEYS, KEXEC | n | the syscalls alias `sys_ni_syscall` | static |
| KPROBES, FTRACE, MAGIC_SYSRQ, COREDUMP, CGROUPS | n | no `register_kprobe`, ftrace core, `__handle_sysrq`, `do_coredump`, `cgroup_init` | inferred |
| DEVMEM (`/dev/mem`) | y | `mmap_mem` present | inferred |
| STRICT_DEVMEM | n | no global `devmem_is_allowed` | inferred |
| DEVKMEM, PROC_KCORE | n | no `read_kmem`, `read_kcore` | inferred |
| DEBUG_FS, PTRACE | y | `debugfs_create_file`, `sys_ptrace` | inferred |
| Namespaces | UTS/IPC only | `create_new_namespaces` present; no `copy_net_ns`, `create_user_ns` | inferred |

### Compiled-out syscalls (ENOSYS), relevant to any rebuilt userland

`madvise`, `fadvise64`, `fanotify_*`, `name_to_handle_at`/`open_by_handle_at`,
`mq_*`, `membarrier`, `userfaultfd`, `kcmp`, `quotactl`, `sysfs`, `seccomp`,
`bpf`, `perf_event_open`, `kexec_*`, `add_key`/`keyctl`, `request_key`.
SysV `msgget`/`semget`/`shmget`, `memfd_create` and `process_vm_readv` are
present. — static

### Filesystems, networking, buses

- Filesystems: squashfs (XZ), jffs2, overlayfs, vfat, tmpfs, configfs, debugfs,
  loop: present. ext4, exFAT, NTFS, FUSE, NFS, CIFS, UBIFS: absent. Swap
  syscalls present but no swap device or zram. — inferred
- Networking: IPv4, IPv6, AF_PACKET, AF_UNIX, XFRM/PF_KEY, ipip/gre core, SIT,
  ip6_tunnel, VTI6, IPv4 multicast routing present. **No netfilter** (no
  `nf_hook_slow`; agrees with docs 08/09/16), no bridge, no TUN/TAP, no PPP,
  **no qdisc/traffic control** (`tc` shaping impossible). **cfg80211 + nl80211
  built in; mac80211 and WEXT absent** (no `wireless_send_event`). rfkill
  present. **No Bluetooth stack** (no `hci_register_dev`). — inferred
- Buses and misc: MTD + m25p80/spi-nor, mtdchar + mtdblock, sunxi SPI and MMC/SDIO,
  USB EHCI/OHCI host + DWC2 + sunxi UDC/OTG manager, USB gadget configfs
  (section 8), usb-storage, HID core, evdev (built in), I2C core + i2c-dev, GPIO
  chardev + sysfs, gpio-leds, V4L2 + media core (built in; vin and videobuf2 are
  modules), ALSA + ASoC + seq, ION + dma-buf, Android `logger` (`log_main`,
  1 MiB), cpufreq, thermal, PM sleep, gpio-IR RX. — inferred

## 3. Built-in drivers and what they bind to

"Bound" = a successful probe line in the captured boot log (static). Symbol
names are from kallsyms.

### SoC platform

| Driver | Device / node | Notes |
|---|---|---|
| `sun8iw16p1_pinctrl_probe`, `sun8iw16p1_r_pinctrl_probe` | `pio`, `r_pio` | **Kernel SoC family is `sun8iw16p1`**, DT machine model `sun8iw16`. See correction C1. |
| `sunxi_pwm_probe`, `sunxi_reset_probe`, `sunxi_hwspinlock_probe`, `dummy_regulator_probe` | - | bound |
| `sw_uart_probe` | ttyS0 `0x05000000` (console), **ttyS1 `0x05000400` (BT HCI UART)**, ttyS3 `0x05000c00` | bound |
| `sunxi_spi_probe` + `m25p_probe`/`spi_nor_scan` | spi0, **SPI-NOR Puya `p25q128ha`, JEDEC `0x852018`, 16 MiB** | 7 `sunxipart` MTD partitions: uboot, boot, rootfs, overlay, bootlogo, env, UDISK. NOR, not NAND (C2). |
| `sunxi_i2c_probe` | twi0, twi1, twi2 (twi3 disabled) | bus map in section 9 |
| `sunxi_mmc_probe` | sdc0 = SD card (`mmcblk0`), sdc1 = **SDIO** (RTL8733BS) | bound |
| `sunxi_ehci_hcd_probe`/`sunxi_ohci_hcd_probe`, `dwc2_driver_probe`, `sunxi_udc_probe`, `sunxi_otg_manager_probe` | usbc0 | role switched at run time: dmesg at 24.98 s `rmmod_host_driver` then `insmod_device_driver` (the adb hook, doc 11) |
| `sunxi_gpadc_probe` | `sunxi-gpadc0` -> input0 | ADC keys |
| `sunxi_rtc_probe` (rtc1) + `pcf8563_probe` (rtc0, twi2 `0x51`) | - | system clock comes from the external PCF8563 |
| `sunxi_cedar_probe` | `/dev/cedar_dev` (video engine, irq 294, 510 MHz) | `compat_cedardev_ioctl` |
| `g2d_probe` | `/dev/g2d` (major 253) | `g2d_ioctl` `0xc016ba78` |
| `disp_probe` + `sunxi_fb_ioctl` | `/dev/disp`, `/dev/fb0..7` | section 4 |
| `sunxi_ion_probe` | `/dev/ion` (heaps: sys_user, sys_contig, carveout 140 MiB @ `0x47400000`, cma) | bound |
| `mbus_pmu_probe` | MBUS QoS/PMU hwmon (doc 12 `port_qos` writes) | `mbus_port_setqos`/`setbwl*` |
| `sunxi_ths_probe`, `sunxi_ths_combine_init` | thermal sensors | bound |
| `sunxi_wdt_probe` | `30090a0.watchdog` | section 5 |
| `axp2101_probe`, `_regulator_`, `_powerkey_` (input1), `_charger_` | PMIC on s_twi/RSB | log: `bat_param node not found` |
| `sunxi_internal_codec_probe`, `sunxi_machine_probe`, `sunxi_daudio_probe`, `sunxi_snddaudio_dev_probe`, `sunxi_i2s_probe` | ALSA card 0 audiocodec, cards 1/2 snddaudio (dummy codecs) | bound |
| `gpio_led_probe` | gpio-leds: `ahd_pwr_en`, `vcc_sec2_en`, `spk_en`, `aux_en`, `wlan_en`, `bt_en`, ... | GPIO power enables exposed as `/sys/class/leds/*` |
| `gpio_ir_rx_probe` | CIR receiver | no dmesg line |

### Vendor / board peripherals built into the kernel

| Driver | Bus | Node / interface |
|---|---|---|
| Goodix GT9xx touch (`goodix_ts_probe`, input `gt9xxnew_ts`) | twi1 `0x5d` | input2, `/dev/ts`, `/proc/gt9xx_config` (section 6) |
| QN8027 FM transmitter (`qn8027_probe`) | twi1 `0x2c` | `/dev/qn8027` (section 6) |
| `sunxi_wlan_probe` ("sunxi-rf-wlan") | - | Wi-Fi power/reg-on GPIO, bus index 1; exports `sunxi_wlan_set_power`, `sunxi_wlan_get_bus_index`, `sunxi_wlan_chipid_mac_address`, `sunxi_wlan_custom_mac_address` |
| `sunxi_bt_probe` (`sunxi_bt` rfkill) | - | registered; board.dts has no `bt`/`btlpm` node (empty `bt_para`); no bind seen |
| `soc_info` misc (`soc_info_ioctl`) | - | `/dev/sunxi_soc_info`, class `sunxi_info` (section 7) |
| `sunxi_dump` / `misc_dump` | - | `/sys/class/sunxi_dump/*` (section 7) |
| `logger` | - | `/dev/log_main` |
| USB gadget `iap` function | configfs gadget | section 8 |

Present only as modules: rtl8733bs, da380, ltr303als, gc4653_mipi, tp9950,
vin_io/vin_v4l2, videobuf2-*, snd-aloop (section 10).

Absent (no symbols): transform/rotation char driver, `googlevp9` driver, GPU
(no mali), HDMI (`dont support hdmi`), kernel Bluetooth, netfilter. — static
(absence across kallsyms)

## 4. Display stack ioctl surface

Command numbers are static (constants the handler compares `cmd` against);
names are inferred from public Allwinner disp2/g2d headers. The kernel holds no
name strings for them. Handlers: `disp_ioctl` `0xc012e174` (3,856 B),
`sunxi_fb_ioctl` `0xc01307c0`, `g2d_ioctl` `0xc016ba78`, `disp_register_ioctl_func`
`0xc012f7f0`.

### `/dev/disp`

Commands are **plain integers, not `_IOC`-encoded**. The handler copies 16 bytes
(`unsigned long arg[4]`) from the user pointer and dispatches through a compare
tree.

| cmd | inferred name | cmd | inferred name |
|---|---|---|---|
| 0x03 | SET_BKCOLOR | 0x102 / 0x103 | LCD_SET / GET_BRIGHTNESS |
| 0x07 / 0x08 | GET_SCN_WIDTH / HEIGHT | 0x104 / 0x105 | LCD_BACKLIGHT_ENABLE / DISABLE |
| 0x09 | GET_OUTPUT_TYPE | 0x10b | LCD_SET_GAMMA_TABLE |
| 0x0b | VSYNC_EVENT_EN | 0x10c / 0x10d | LCD_GAMMA_CORRECTION_EN / DIS |
| 0x0c | BLANK | 0x10f / 0x110 / 0x111 | LCD_CHECK_OPEN / CLOSE_FINISH, (0x111 unnamed) |
| 0x0d | SHADOW_PROTECT | 0x140-0x143 | CAPTURE_START / STOP / COMMIT / COMMIT2 |
| 0x0f | DEVICE_SWITCH | 0x180 / 0x181 | ENHANCE_ENABLE / DISABLE |
| 0x10 | GET_OUTPUT | 0x185-0x188 | ENHANCE_SET/GET_MODE, DEMO_EN/DIS |
| 0x11 / 0x12 | SET / GET_COLOR_RANGE | 0x200 / 0x201 / 0x203 | SMBL_ENABLE / DISABLE / SET_WINDOW |
| 0x14 / 0x15 | DEVICE_SET / GET_CONFIG | 0x280 | FB_REQUEST |
| **0x47 / 0x48** | LAYER_SET / GET_CONFIG | **0x2c0 / 0x2c1 / 0x2c2** | MEM_REQUEST / RELEASE / GETADR (returns a physical address) |
| **0x49 / 0x4a** | LAYER_SET / GET_CONFIG2 | **0x300 / 0x301** | ROTATION_SW_SET / GET_ROT |
| 0xc4 / 0xc5 | HDMI_SUPPORT_MODE / SET_TV_HPD | 0x502 | (unnamed) |

- Other modules can add commands via `disp_register_ioctl_func` and the compat
  variant. No shipped `.ko` imports these (no such undefined symbol). — static
- **Software rotation lives in the display driver**: boot log
  `disp_rot_sw_init: rot-degree=1, frame[1600,600]`; commands 0x300/0x301
  get/set it. — static (log) / inferred (command meaning)
- Idea: a read-only layer inspector or screen grabber can call
  `LAYER_GET_CONFIG(2)` (0x48/0x4a) with `arg = {screen, &layer_cfg, n}` or use
  the capture block (0x140-0x143). The struct layout (`disp_layer_config2` for
  this BSP) is **needs-runtime**.

### `/dev/fb0..7` (`sunxi_fb_ioctl`, vendor extensions over `fb_ioctl`)

| cmd | handler calls | inferred meaning |
|---|---|---|
| 0x4613 / 0x4614 | `fb_map_video_memory` / `disp_ion_free` | allocate / free fb memory (match FBIO_ALLOC/FREE) |
| 0x4630 (+0x4631 range) | `disp_ion_flush_cache` | cache sync |
| 0x4632 | `disp_get_ion_fd` | export fb memory as an ION/dma-buf fd |
| 0x4633 | `disp_get_phy_addr` | return fb physical address |

fb memory sits in the disp carve-out `disp_reserve=0x40000@0x42020000` (cmdline)
plus ION. — static

### `/dev/g2d`

`cmd - 0x50` dispatched by `tbh` over 0..14. Accepted: 0x50 BITBLT, 0x51
FILLRECT, 0x52 STRETCHBLT, 0x55 BITBLT_H, 0x56 FILLRECT_H, 0x57 BLD_H, 0x58
MASK_H, 0x59 MEM_REQUEST, 0x5a MEM_RELEASE, 0x5b MEM_GETADR, 0x5c MEM_SELIDX,
0x5e INVERTED_ORDER. 0x53, 0x54 and 0x5d return default/-EINVAL. It is a 2D
blitter userspace could use for the page-slide compositing that doc 12 measured
at 84 % CPU. Whether `sdvcam` uses it per frame is needs-runtime. — static
(numbers), inferred (names)

### No `/dev/transform` or `/dev/googlevp9_dev` driver — inferred (both nodes absent live, doc 29 §5)

No kernel code creates either node: no symbols, no `.ko`, and the only
"transform" string in the Image is a G2D error message (`irq_of_parse_and_map
irq fail for transform`, Image offset `0x3c55d6`). `sdvcam` strings reference
`/dev/transform` (line 8245 of the strings dump) and `/dev/googlevp9_dev` (lines
9077-9079, with "open ... fail."). The opens should fail at run time and
`sdvcam` presumably falls back to the display driver's software rotation or
G2D. Corrects doc 18 section 2 (C4).

### Safety

`MEM_REQUEST`/`MEM_GETADR` (disp 0x2c0-0x2c2, g2d 0x59-0x5b) hand out physical
addresses. With unrestricted `/dev/mem` (section 7) any root process can read or
overwrite scan-out buffers. Harmless to flash. — static

## 5. Watchdog

- Built-in `sunxi_wdt`, binds `30090a0.watchdog` (DT `allwinner,sun50i-wdt`,
  irq 14). Started at probe: **timeout 16 s, nowayout=0** (dmesg 0.6976 s). —
  static
- Parameters `sunxi_wdt.timeout=` and `sunxi_wdt.nowayout=` are built-in module
  parameters, so they are set on the kernel command line, which U-Boot builds
  from the `env` partition. The watchdog can therefore be tuned without a
  kernel rebuild (the env edit itself belongs to boot-chain work). — static
  (param names at Image offset about `0x3354e6`)
- Ops `sunxi_wdt_start/stop/ping/set_timeout/restart` at `0xc0207f5c`-`0xc0208118`;
  `restart` is the reboot handler, so `reboot` goes through the WDT. — static
- `/dev/watchdog` uses the standard upstream 4.9 `watchdog_dev` ioctls
  (`watchdog_ioctl` `0xc0207a24`); nothing vendor-specific. — inferred
- sysfs `/sys/class/watchdog/watchdog0/`: `state`, `status`, `timeout`,
  `timeleft`, `bootstatus`, `identity`, `nowayout`, `pretimeout*`, plus a
  **non-upstream write-only `switch`**. — static
  **Corrected (doc 29 §2):** the live `watchdog0` has no `timeleft` attribute (it reads `timeout` 10, `bootstatus` 0).

**`switch_store` (`0xc020736c`, 46 bytes, Thumb-2).** Writing `1`: if the core
says the HW watchdog is running and the ops have `ping`, it pings, otherwise it
calls `start`. Writing anything else calls `ops->stop` directly, with **no
`nowayout` check and without updating the core's state**. This is the mechanism
behind `echo 0 > /sys/class/watchdog/watchdog0/switch` in docs 12/16/18. — static

- `echo 1 > switch` restarts it. While `/dev/watchdog` is open the core's
  keep-alive worker does not run, so a feeder (`sdvcam`) is still needed. —
  inferred
- After `switch=0` the core still believes the device is ACTIVE and keeps
  "pinging" a stopped device, which is harmless. — inferred
- Killing `sdvcam` reboots the unit within 16 s unless `switch` is written
  first. The setting does not touch flash and is lost on reboot. — static

## 6. Board peripherals: touch, FM transmitter, accelerometer

### Touch: Goodix GT9xx

- Built-in "GTP Driver Version V2.2 <2014/01/14>"; input `gt9xxnew_ts` ->
  `/dev/input/event2`. DTS `ctp{}`: `ctp_twi_id=1`, screen max 1600 x 600, no
  revert/exchange flags. In the live log the driver scans twi0/1/2 at
  `0x14`/`0x28`/`0x5d` and finds the IC on **i2c-1 @ `0x5d`**: IC 911, firmware
  1060, sensor_id 0, interrupt mode (dmesg 0.846-1.087 s). — static
- INT/RESET pins: the source gives INT as "PL11?" in one place and "port bank
  `0x0b` pin 6" in another, with RESET at bank `0x0b` pin 7. These do not
  clearly agree (see Conflicts for review, X2).

| Interface | Purpose | Conf. |
|---|---|---|
| `/dev/input/event2` | evdev multitouch stream (what `sdvcam` reads, doc 12) | static |
| `/dev/ts` (misc `ts`) | vendor control node. Sends uevents `CALIBRATE=1` / `TOUCHDOWN=0`; udev rule (`etc/udev/rules.d/10-local.rules`, line 22) routes them to `/usr/bin/udev_handler change ts`. `sdvcam` opens `/dev/ts` (strings line 3827). | static; misc fops binding inferred (live: char 10:53, the misc major, doc 29 §5) |
| `/proc/gt9xx_config` | read/write the GT9xx config block | static |
| Goodix tool node (`goodix_tool_read/write` `0xc01dde50`/`0xc01dda90`) | vendor debug and **firmware-update** channel ("update_proc", burn strings; logs named `gmnode%04d%02d%02d`). The node name was not found as a string. | static |
| `gtp_gesture_enable` | gesture wake; DTS has no `ctp_gesture_wakeup` so it is off | static |

`gt91xx_config_ioctl_proc` (`0xc01df588`, 336 B) computes `cmd - 0xC0046700` and
dispatches `tbb` over 0..8, so commands are `_IOWR('g', n, int)`:

| cmd | action | Conf. |
|---|---|---|
| 0xC0046700 / 01 | set global flag (`+0x20`) to 1 / 0 | static |
| 0xC0046702 | `GTP_CMD_COORDINATE_CONFIG`: copies a 16-byte `ts_calibrate_config[4]` from user, then `ctp_reset_ts_calibrate_param` | static |
| 0xC0046703 | separate branch, not decoded | static (undecoded) |
| 0xC0046704 / 05 | no-op, return 0 | static |
| 0xC0046706 / 07 | set / clear driver flag at `+0x74` | static |
| 0xC0046708 | store `arg` into two driver globals (`+0x1c`, `+0x20`) | static |

Names for 0x00/0x01/0x06-0x08 are open; correlating with `sdvcam`'s
`ioctl(fd_ts, 0xC00467xx, ...)` call sites is needs-runtime / `sdvcam` work.

Safety: the Goodix tool firmware-update path can rewrite the touch controller's
own flash and no GT9xx `.bin` ships in the rootfs. Never write to that node; a
failed burn kills touch, and the unit has no other input except ADC keys.
Writes to `/proc/gt9xx_config` can change resolution or orientation; reads are
safe.

### QN8027 FM transmitter

Built-in I2C driver on **twi1 @ `0x2c`**, misc `/dev/qn8027`. `open()` initialises
the chip ("qn8027 init success"); `sdvcam` opens it at about 5.8 s (dmesg
5.8137-5.8599 s; strings line 4154). `qn8027_ioctl` (`0xc016e6e4`, 260 B) logs
`cmd`/`arg`, then accepts exactly two commands (anything else -> -EINVAL). —
static

| cmd | encoding | action |
|---|---|---|
| 0xC0046D00 | `_IOWR('m', 0, int)` | set TX frequency; `arg` in 10 kHz units (`10600` = 106.00 MHz); channel = `(arg - 7600) / 5` (76.00 MHz base, 50 kHz step); bits [9:8] to reg 0x00 [1:0], low byte to reg 0x01 |
| 0xC0046D01 | `_IOWR('m', 1, int)` | `arg != 0` sets bit 5 of reg 0x00 (TXREQ), `arg == 0` clears it: TX on/off |

The log shows `cmd:-1073451776` (= `0xC0046D00`) with `arg:10600`. The handler
passes `arg` through as the value and does not call `copy_from_user`, so `arg`
is the value itself; the `_IOWR` encoding is cosmetic. The FM path can be driven
without `sdvcam` (audio itself goes through the ALSA codec; the QN8027 takes
analog input). No flash writes; it is a regulated RF emitter, so stay inside
local legal frequencies. — static

### DA380 accelerometer ("ParkMonitor")

`da380.ko` is the **MiraMEMS DA380 3-axis accelerometer** driver (mir3da v1.4.2,
2014), not an audio amp (C3). It feeds the dash cam's impact/parking logic. —
static (modinfo: "MIR3DA 3-Axis Accelerometer driver", alias `i2c:da380`; source
path string `drivers/input/sensor/da380/mir3da_cust.c`)

| Item | Value |
|---|---|
| Bus | DTS: twi0 @ `0x27`; the driver also tries other adapters (dmesg shows `0x27` attempts on i2c-1/i2c-2) and the chip answers ("find Mir3da gsensor!!") |
| Input | polled input `da380` -> `/dev/input/event4` |
| Misc node | `/dev/da380`, opened by `sdvcam` (strings line 3215) |
| Parking IRQ | DT key `gsensor_para/int_gpio1` is **invalid** on this board (`mir3da_probe: int_gpio is invalid`), so the INT2 wake-from-park path is not wired; parking detection only works while the system runs |
| sysfs | `enable, delay, axis_data, axis_x/y/z_value, reg_data, power_mode, odr_axis_staus, slope_th, impact_happen_level, impact_status, int2_enable, int2_clear, int2_start_status, primary_offset, average_enhance, log_level, vendor, version` |

`sdvcam` writes `impact_happen_level=2` at about 7.7 s (log: `g_target=1620`);
this is the UI's collision-sensitivity setting. `mir3da_misc_ioctl`
(`.text+0x1469` in the module, 596 B) accepts magic `'X'`: `0x40045800`
(`_IOW 0`), `0x80045801` (`_IOR 1`), `0x40045802` (`_IOW 2`), `0x80045803`
(`_IOR 3`), `0x40045816` (`_IOW 0x16`). The branches use `mir3da_get_enable` +
`copy_to_user`, `mir3da_set_enable`, a delay setter (bounded at 1000 ms) and
`mir3da_read_data` + `copy_to_user` (XYZ). The exact command-to-operation
pairing is inferred, not fully traced. — static / inferred

Safety: `reg_data` (store) writes raw accelerometer registers; leave it alone.
Do not `rmmod da380` at run time (`sdvcam` holds `/dev/da380`).

## 7. SoC identity, raw register access, and `/dev/mem`

### Chip-ID interfaces (mechanism and location only; no values recorded)

The SoC chip ID / SID is a per-unit identifier.

| Interface | How | Kernel permission check |
|---|---|---|
| `/dev/sunxi_soc_info` (misc, `soc_info_ioctl` `0xc01698d8`, 272 B) | plain integer cmds 0-6 via `tbb` | **none** (no `capable()`); only the node mode limits access |
| `/sys/class/sunxi_info/sys_info` | text dump from `sunxi_sys_info_init` (platform, chip ID, serial) | sysfs mode |
| `/sys/class/sunxi_info/key_info` | efuse key info | sysfs mode |

| cmd | returns |
|---|---|
| 0 | `sunxi_soc_is_secure()` |
| 1 | `sunxi_get_soc_ver()` |
| 2 | -EINVAL |
| 3 | chip-ID string, first 8 bytes |
| 4 | chip-ID string, 16 bytes |
| 5 | FT-zone string (16 bytes) |
| 6 | ROTPK status string (16 bytes): whether a root-of-trust public key hash is burned |

— static (decoded from Thumb-2). `sdvcam` opens `/dev/sunxi_soc_info` (strings
lines 9029/9054/9728). It most likely binds a licence, lylink identity or device
serial to the chip ID; which command it issues and what consumes the result is
open.

- Anything derived from the chip ID (for example a CarPlay/lylink licence check)
  is tied to this physical SoC. Restoring a backup onto the **same** unit keeps
  it valid; copying to another unit would not. — inferred
- Re-flashing never changes the chip ID: it is in SoC eFuse/SID, not SPI flash.
  — static
- **Secure-boot state is readable here.** cmd 0 and cmd 6 can answer, on a live
  unit and without risk, the open question in doc 03 about whether secure boot is
  enforced. The log line "The key thermal_sensor write protect bit not burned!"
  (dmesg 0.8355 s) hints that the eFuse is largely unprogrammed. — needs-runtime
  for the actual answer. Do not log or publish cmd 3/4 output.

### `sunxi_dump` and `/dev/mem`

| Interface | Attributes / ops | Notes |
|---|---|---|
| `/sys/class/sunxi_dump/` (`dump_class_init`; `dump_show`/`dump_store` `0xc0169f3c`/`0xc016a5a0`, `write_store` `0xc016a350`, `compare_store` `0xc016a608`, `rw_byte_store` `0xc0169d78`) | `dump` (store `start[,end]`, then read), `write` (store `"addr val"`, kernel writes the physical register), `compare` (`addr exp mask`), `rw_byte` (byte/half/word mode) | `S12app` uses `write` to set MBUS registers `0x04002398`/`0x040023b8` (doc 12) |
| misc "dump reg" (`misc_dump_reg_init` `0xc0470344`) | same set on a misc device's sysfs | second copy of the same tool |
| `/dev/mem` | `mmap_mem` present, no STRICT_DEVMEM | any root process can map any physical address (DRAM, MMIO, carve-outs) |
| sysctl `kernel.sunxi_dump` | vendor sysctl next to `panic_on_rcu_stall` | panic/dump behaviour switch, not decoded |

— static (boot log: `dump_class_init,862, success` at 0.1995 s, `misc dump reg
init` at 0.4627 s)

These are write primitives into SoC MMIO with no kernel module needed. A bad
address can hang the bus or upset a peripheral until reboot, but register writes
are not persistent, and none of these paths can reach SPI-NOR contents except by
deliberately programming the SPI controller. — inferred. Prefer `dump` (read);
write only registers already documented.

With the disp/g2d `MEM_GETADR` ioctls, `/dev/mem` could read the UI layer
framebuffer straight from DRAM, an alternative to the "fb0 is static" problem of
doc 12 section 4. — inferred; needs-runtime to validate.

## 8. USB device side and the iAP gadget function

Built-in gadget functions (configfs `/sys/kernel/config/usb_gadget/`) — static
(symbol presence/absence):

| Function | Present | Notes |
|---|---|---|
| `ffs` | yes (`ffs_func_bind`) | adb via `ffs.adb` -> `/dev/usb-ffs/adb` (doc 11) |
| `mass_storage` | yes (`fsg_bind`) | |
| `ncm` | yes (`ncm_bind`) | CDC-NCM; a wired IP link without RNDIS |
| `iap` (vendor) | yes (`iap_function_bind`, `iap_alloc_inst`) | Apple iAP over USB, below |
| `rndis`, `mtp`, `uvc`, `acm`/`gser` | **no** | `M50usb` (`uvc.usb0`) and `setusbconfig` (`mtp.gs0`, `rndis.usb0`) reference them, but the kernel lacks the code, so those `mkdir`s fail |
| Android composite (`android_work`, `android0`) | yes | uevents `USB_STATE=CONNECTED/CONFIGURED`; udev rule on `android0 ... CONFIGURED` runs `udev_handler add usb2host` |

**`iap` function.** Custom configfs function (author tag "liaoyuan"), interface
string `iAP Interface`, bulk IN/OUT endpoints, char-device `iap_read`/`iap_write`;
`iap_ioctl` at `0xc01d23c8`. Misc name is probably `ly_iap` (inferred, string
adjacent to the iap functions). It emits `IAP_STATE=CONNECTED` /
`IAP_STATE=DISCONNECTED` uevents. One ioctl, `0x40044C01` (`_IOW('L', 1, int)`),
copies a 4-byte online flag back to user: a "get connected state" call despite
the `_IOW` encoding. — static
**Corrected (doc 29 §5):** `/dev/ly_iap` does not exist on the running unit, so the node name is unconfirmed.

- No rootfs string references `functions/iap.*` or `/dev/ly_iap`. The user is
  probably `libtxzEngineUSB.so`/`tclink`, building the path at run time (open).
- This is the kernel half of wired CarPlay with the unit as USB device. Doc 05
  says the port is host-only in normal boot; the OTG manager (`otg_role` sysfs,
  `set_usb_role_ex`, `get_usb_role`) can switch roles at run time as the adb
  hook does. Whether stock firmware ever enables device-mode iAP is
  needs-runtime.
- USB serial: the kernel reads `androidboot.serialno` / `usb_serial_number` from
  the cmdline; if absent it falls back to a **hard-coded fixed default string**
  (in the Image; also written by `M50usb`; dmesg `usb_serial_number:`). It is not
  per unit, so every unit probably reports the same adb serial. (Value omitted
  here.) — static

## 9. I2C bus map and the MFi coprocessor

`i2c-dev` is built in, so `/dev/i2c-N` exists. — static

| Bus | Controller / speed | Device @ 7-bit addr | Driver | Evidence |
|---|---|---|---|---|
| i2c-0 | twi0 `0x05002000`, 400 kHz | LTR-303ALS `0x29` | `ltr303als.ko` -> input3 | DTS + dmesg |
| i2c-0 | | DA380 G-sensor `0x27` | `da380.ko` -> input4, `/dev/da380` | DTS |
| i2c-1 | twi1 `0x05002400`, 200 kHz | GT9xx touch `0x5d` | built-in -> input2, `/dev/ts` | dmesg "adapter number is 1, addr = 5d" |
| i2c-1 | | QN8027 FM TX `0x2c` | built-in, `/dev/qn8027` | DTS |
| i2c-2 | twi2 `0x05002800`, 100 kHz | PCF8563 RTC `0x51` -> rtc0 | built-in | DTS + dmesg |
| i2c-2 | | device `0x10` (probably the Apple MFi auth coprocessor) | none (userspace) | below |
| - | twi3 | disabled | | DTS |
| s_twi/RSB | | AXP2101 PMIC (chip id `0x4a`) -> powerkey input1, regulators, charger | built-in | dmesg |
| VIN CCI0 | camera control | GC4653 (doc 18: `0x52`), **2560x1440 @ 25 fps** | `gc4653_mipi.ko` | dmesg 7.188 s |
| VIN CCI1 | | TP9950-family AHD decoder at 8-bit `0x88` (7-bit `0x44`), detected **TP9951** (`ident 0x6028`), 1280x720 | `tp9950.ko` | dmesg 2.226 / 7.59 s |

Other inputs: `sunxi-gpadc0` (input0, ADC-ladder keys), `axp2101-powerkey`
(input1), touch (input2), ALS (input3), G-sensor (input4); matches docs 12/16.

**MFi location — inferred.** From 19.5 s to 22.9 s of boot, while CarPlay comes
up, some process makes about 90 rapid write attempts to i2c-2 address `0x10`
that end in NACK (`incomplete xfer (status: 0x20, dev addr: 0x10)`). No kernel
driver owns `0x10`. Apple MFi coprocessors use `0x10`/`0x11` and NACK while
asleep, so the retry pattern fits; doc 18 already says `libtclink` talks to the
MFi chip over `/dev/i2c-%d` (`tclink_setMfiInfo(int bus, int addr)`). (**Corrected (doc 29 §15.1):** `libtclink`
only forwards bus/address over TcRPC; the I2C I/O is `libCoreUtils` `_DoI2C` inside `tclink`, and `sdvcam`'s CIT
test `IsMfiFound` hard-codes `/dev/i2c-2`.) So the MFi
chip is probably on i2c-2 (twi2) at `0x10`, sharing the bus with the RTC.
Confirm with `/proc/<tclink>/fd` (needs-runtime; partly answered in doc 29 §10: no process holds `/dev/i2c-*` without a phone session). Plain reads/probes of `0x10`
are harmless; **never write** to it: it is the per-unit Apple authentication
identity.

Noise: the touch, G-sensor and FM drivers probe every adapter at boot, which
produces harmless `incomplete xfer` errors on `0x14`/`0x28`/`0x5d`/`0x27`/`0x2c`.

## 10. Loadable modules and custom-module feasibility

Twelve `.ko` files, all `vermagic=4.9.118 SMP preempt mod_unload ARMv7 thumb2
p2v8`. — static

| Module | Size (B) | What | Depends | Loaded by |
|---|---|---|---|---|
| rtl8733bs | 2,837,156 | Realtek Wi-Fi + BT-coex (SDIO), v5.14.1, unstripped | - | `ap_ctrl.sh load` (spawned by `sdvcam`) |
| vin_v4l2 | 143,548 | Allwinner Video Input (CSI/ISP/V4L2) | videobuf2-v4l2, vin_io, videobuf2-core, -dma-contig | `S00mpp` |
| vin_io | 36,888 | VIN subdev + OSAL + CCI | - | `S00mpp` |
| gc4653_mipi | 12,556 | GC4653 4 MP MIPI sensor (dash cam); script also tries absent `gc2083_mipi.ko` | vin_io | `S00mpp` |
| tp9950 | 15,360 | TP9950/9951 AHD decoder (reverse cam) | vin_io | `S00mpp` |
| videobuf2-core/-memops/-dma-contig/-v4l2 | 3-23 KB | upstream vb2 | | `S00mpp` |
| snd-aloop | 16,936 | ALSA loopback | - | `S00mpp` (no params) |
| ltr303als | 7,820 | LTR-303 ALS -> event3 | - | `S00mpp` |
| da380 | 26,776 | MiraMEMS G-sensor (section 6) | - | `S00mpp` (if present) |

- `/etc/modules.d/*` is **dead config**: no `kmodloader`/`modprobe` in `/sbin`
  (only `insmod`, `rmmod`, `lsmod`); `cfg80211`, `evdev` and `sunxi-rf-wlan`
  are built in anyway. `S00mpp stop` unloads camera/sensor modules in reverse.
  — static
- **Can a self-built module load? Yes if vermagic matches.** No signing, no
  MODVERSIONS: the loader compares only the vermagic string and resolves symbols
  by name against about 7,100 exports. A module from a 4.9.118 tree with
  `SMP preempt mod_unload ARMv7 thumb2 p2v8` will be accepted. — static
- Accepted is not correct: with no IKCONFIG, struct layouts must match the
  vendor config or memory is corrupted. Use the reconstructed config (section 2)
  plus the Tina `sun8iw16p1` BSP defconfig as a baseline. Self-contained
  subsystems with few vendor hooks (Bluetooth + hci_uart) are realistic targets.
  — inferred
- **Netfilter cannot be added as a module**: with `CONFIG_NETFILTER=n` the
  `nf_hook` call sites are compiled out of the IP stack, so it needs a kernel
  rebuild. Needed exports must already exist in this kernel. — inferred
- Safety: a bad module breaks RAM state only; a reboot recovers unless something
  autoloads it at boot. An overlay init script autoloading a crashing module
  before an adb hook exists gives a watchdog bootloop recoverable only via
  FEL/SD (doc 12 lessons). Test with manual `insmod` first. `rmmod` of vin,
  da380 or rtl8733bs while `sdvcam` holds their devices breaks the app and the
  watchdog follows.

## 11. Wi-Fi: Realtek rtl8733bs

- Realtek out-of-tree driver **v5.14.1-46-gc99202c57 (2022-01-13)**, BT-coex
  `COEX20211210-2706`, HALMAC 1.6.6; matches SDIO `024C:B73A` and `024C:B733`;
  built on 16 Mar 2026 with the same kernel. **Not stripped** (16,533 symbols).
  — static
- Loaded by `sdvcam` via `/etc/firmware/ap_ctrl.sh <dev> load` (plain `insmod`,
  no parameters), which is why it appears at 8.7 s in dmesg; `unload` is
  `rmmod`. — static
- Power/bus: imports `sunxi_wlan_set_power`, `sunxi_wlan_get_bus_index`,
  `sunxi_mmc_rescan_card` (SDIO sdc1); DTS `wlan_regon`/`wlan_hostwake` on bank
  `0x0b` pins 9/10, `wlan_busnum=1`. It does not import the chipid/custom MAC
  helpers. Creates **wlan0 and wlan1** (concurrent mode), 1T1R, channel plan
  `0x76`. — static
- Control plane: hostapd uses **nl80211** (`etc/hostapd.conf`, `driver=nl80211`);
  no WEXT, so `iwconfig`/`iwpriv`-style wireless-extension handlers do not
  exist. — static

`rtw_ioctl` (`ndo_do_ioctl`, `.text+0x65e93` in the module, 10,866 B) accepts
exactly (static):

| cmd | path |
|---|---|
| `0x89F0` SIOCDEVPRIVATE | Realtek private (8-byte `{ptr,len}` iwreq-style descriptor) |
| `0x89F1` | `rtw_android_priv_cmd`: text commands (START, STOP, SCAN-ACTIVE/PASSIVE, RSSI, LINKSPEED, RXFILTER-*, BTCOEXSCAN-*, BTCOEXMODE, SETSUSPENDMODE, SETBAND/GETBAND, COUNTRY, P2P_*, MIRACAST, MACADDR, BLOCK_SCAN, WFD-*, SET_DTIM, HOSTAPD ACL ops, DRIVER_VERSION, ...) |
| `0x89F2` | gated on an adapter flag, then a malloc/copy path (MP/test mode, not decoded) |
| `0x8BFE` SIOCIWFIRSTPRIV+30 | legacy `wpa_supplicant_ioctl`, sub-cmd 1..4 |
| other | -EOPNOTSUPP |

procfs `proc_get_*`/`proc_set_*` handlers sit under the driver's
`/proc/net/rtl8733bs/<if>/` tree (linked_info_dump, sta_tp_dump, halmac_info,
tx power, scan deny, ...). Useful for RSSI/PHY rate since there is no `iw`
(doc 12). Exact paths are needs-runtime (live directory listing: doc 29 §8).

Where the Wi-Fi MAC comes from (location only): chip eFuse, logical offset
`0x11A` (6 bytes). The captured diag dmesg dumps the whole eFuse map and prints
the MAC again in `rtw_ndev_init ... mac_addr=` for both wlan0 and wlan1 (same
MAC), so that dmesg file contains the full MAC and must be masked before
quoting. — static. Override hooks compiled into the driver: `/data/wifimac.txt`
and `/system/etc/wifi/wifi_efuse_rtl8733bs.map` (`efuse_file`/`bt_efuse_file`).
**Neither exists in the stock rootfs.** Creating `/data/wifimac.txt` in the
overlay would likely change the MAC (effect inferred); avoid doing so by
accident, since hostapd/CarPlay pairing may key on it. PHY parameter file
support (`rtw_load_phy_file`, `PHY_REG_PG.txt`) exists but no such files ship;
`etc/firmware/rtl8733bs/` holds only an `Empty` placeholder. — static

Safety: `rmmod rtl8733bs` drops the AP and the CarPlay link but is otherwise
safe (`ap_ctrl.sh` does it). Never load with eFuse-write or MP options; the
`rtw_mp_*` paths can write chip eFuse (calibration, MAC) permanently.

## 12. Bluetooth: no kernel stack, raw HCI over `/dev/ttyS1`

1. The kernel has **no Bluetooth subsystem** (no `hci_register_dev`,
   AF_BLUETOOTH, hci_uart, L2CAP, RFCOMM, BNEP). Only the `sunxi_bt` rfkill
   helper (`sunxi_bt_probe`, `sunxi_bt_set_block`) exists, with no DT node to
   bind. — static
2. The BT half of the RTL8733BS is reached as raw H4/H5 HCI on **UART1 ->
   `/dev/ttyS1`** (MMIO `0x05000400`, irq 298; PG6/PG7/PG8/PG9 = TX/RX/RTS/CTS,
   so hardware flow control is available; dmesg 0.4613 s). `bts_daemon`
   (`is_sink=1 rtl8733bs /dev/ttyS1`, doc 16) is the whole host stack (HCI,
   L2CAP, A2DP/HFP/AVRCP). This explains doc 01's lack of SPP/BLE data services.
   — static (kernel side)
3. BT power is gpio-led `bt_en` (`/sys/class/leds/bt_en/brightness`, PD9, default
   on); `wlan_en` is separate. — static
4. **`bt_sink_en` and `bt_source_en` do not exist on this hardware**: neither
   name occurs in either DTB or anywhere in the 16 MiB flash (0 hits), so
   `sdvcam`'s writes to them fail harmlessly. The strings are probably left over
   from a board variant with separate sink/source modules. A2DP-source (unit to
   car) is therefore not gated by a GPIO here. — inferred; needs-runtime
   (`ls /sys/class/leds`) (settled live: neither LED exists, doc 29 §5)
5. Firmware is loaded by userspace (`bts_daemon`) from
   `/lib/firmware/bt/rtl8723fs_fw` (50,940 B, "Realtech" header) and
   `rtl8723fs_config` (33 B, signature `0x8723ab55`, entries at `0x000c` (16 B,
   UART/baud), `0x008d`, `0x008f`). There is **no BD_ADDR override entry**, so
   the BD_ADDR is probably read from the chip eFuse. — static (layout); inferred
   (BD_ADDR source) (**Corrected (doc 29 §9):** live, the BD_ADDR is serial-derived (`GetSerialBtAddr`, doc 24 §3.4), not eFuse)

Pairing keys live in userspace files (`bts_sink.tlv`, see doc 14); the kernel
holds none. Adding a BlueZ stack needs modules (`bluetooth.ko`, `hci_uart.ko`)
or a kernel rebuild (`CONFIG_BT=n`); the no-kernel-change route is to keep
speaking raw HCI on `/dev/ttyS1` from userspace. — static

## 13. Where per-unit identities live (no values recorded)

| Identity | Stored in | Exposed by | Survives reflash? |
|---|---|---|---|
| Wi-Fi MAC (wlan0 = wlan1) | RTL8733BS eFuse, logical `0x11A` | driver at init; printed in clear in boot dmesg | yes (not in SPI flash) |
| BT BD_ADDR | SoC serial, bytes 2-5 (`GetSerialBtAddr`; live, doc 29 §9); was "BT eFuse (inferred)" | `bts_daemon` via HCI Read_BD_ADDR | yes |
| Phone (client) MACs | RAM only | boot dmesg `STA [..]` and `set pairwise key ... addr:` lines | n/a; mask when quoting |
| SoC chip ID / SID | SoC eFuse | `/dev/sunxi_soc_info` cmds 3/4; `/sys/class/sunxi_info/sys_info` | yes |
| USB serial | fixed fallback in kernel and `M50usb` | adb/gadget descriptors | not per unit |
| CarPlay identity, AP passphrase | userspace files (`/etc/lylink/*`, hostapd conf) | - | in rootfs/overlay; no kernel driver involved |
| MFi auth chip | external chip on i2c-2 (inferred) | `/dev/i2c-*` from userspace | yes |

- Writing the stock flash back does not change MAC or chip ID; restoring your
  own backup onto your own unit is identity-neutral. — static
- Kernel-layer ways to alter identities: creating `/data/wifimac.txt` or the
  eFuse map file, and the Realtek MP/eFuse write paths (`rtw_efuse_map_write`,
  `rtw_BT_efuse_map_write`, `write_hw_efuse_87xx`), which are permanent. Avoid
  both. — static (code present); effect inferred
- `/dev/i2c-*` gives raw access to the MFi chip's bus. Scanning is fine; writing
  to the MFi chip is not. — inferred

## Corrections to docs 01-18

Nothing in docs 01-18 was edited. For the maintainer:

| # | Doc | Doc says | Evidence shows | Conf. |
|---|---|---|---|---|
| C1 | 01, 12, 16, 18 | SoC family `sun8iw19p1` | The **kernel's** family is `sun8iw16p1` (pinctrl drivers, DT model `sun8iw16`). `sun8iw19p1` appears only in a secure-firmware version string at flash `0x345e6` (`sun8iw19p1_v0.6.0...`) and in a generic compatible list. Kernel sources, defconfigs and pinmaps come from the sun8iw16 BSP. Doc 01 line 44 (OP-TEE `sun8iw19p1_v0.6.0`) is consistent with that string. | static |
| C2 | 18 section 1 and 3 | "SPI-NAND, 7 MTD partitions (`spi0.0`)" | **SPI-NOR**, Puya P25Q128HA, JEDEC `0x852018`, 16 MiB (m25p80/spi-nor driver). Doc 01 and 03 already say NOR. | static |
| C3 | 10, 18 section 3 | `da380` = audio codec / amp / class-D | MiraMEMS DA380 **accelerometer**; doc 12 and 16 have it right. Speaker amp is gpio-led `spk_en`. | static |
| C4 | 18 section 2 | `/dev/transform` string means every frame goes through the rotation engine | No kernel driver for `/dev/transform` or `/dev/googlevp9_dev`; rotation is `disp_rot_sw` in the display driver. | inferred |
| C5 | 18 section 4 | `leds/bt_source_en` "arms BT-source mode" | No `bt_sink_en`/`bt_source_en` node exists in either DTB or flash; only `bt_en`. | inferred |
| C6 | 12, 16, 18 | `watchdog0/switch` used without explanation | It is a vendor attribute calling `ops->stop()` directly, bypassing `nowayout` and core state (section 5). | static |
| C7 | 01 | No SPP/BLE data channel | Consistent; root cause is that the kernel has no Bluetooth stack at all. | static |
| C8 | 12, 16 | rtl8733bs module list | `/etc/modules.d` is dead config; modules load via `S00mpp` and `ap_ctrl.sh` (called from `sdvcam`). | static |
| C9 | 12 section 1 | Wi-Fi MAC printed unmasked | The privacy rule (keep last byte only) is not applied there; the same value is also in the captured diag dmesg. Flagged only; value not repeated here. | static |
| C10 | 14 | Hardware watchdog timeout "10 s" | Docs 12/16/18 and the boot log (`timeout=16 sec, nowayout=0`) say **16 s**. Doc 14 appears to be the outlier (see also X3). | static |
| C11 | 03 | Secure boot "present in format but not enforced" (inference from absent verity/AVB) | Compatible, and gives a direct live check: `/dev/sunxi_soc_info` cmds 0 and 6 (section 7). | needs-runtime |
| C12 | 05 | USB-C is host-only in normal boot | True for the DTB defaults; the kernel also has an OTG manager and a vendor iAP gadget function that can switch role at run time (section 8). | static |

## Conflicts for review

**Resolved 2026-12-03** (from the device tree, init scripts, the stock flash dump and existing captures):

| # | Verdict | Evidence |
|---|---|---|
| X1 | **twi0 = 400 kHz.** "100 kHz" was a slip (twi2 is the 100 kHz bus). twi1 = 200 kHz. | DTS `twi@0x05002000` `clock-frequency = <0x61a80>` (400000); twi1 `0x30d40`, twi2 `0x186a0`. [static] |
| X2 | **Touch INT = PL6 (gpio 358), RESET = PL7**, on the R-PIO controller; the touch controller is on twi1. "PL11" read the bank number (0x0b = L) as the pin. | DTS `ctp_int_port = <… 0x0b 0x06 …>`, `ctp_reset_port = <… 0x0b 0x07 …>`; dmesg `irq_gpio_number:358` (= 11×32+6), `twi_id:1`. [static, confirmed by capture] |
| X3 | **Both right: 16 s at kernel probe, 10 s once `sdvcam` runs** (fed every 3 s). | dmesg `Watchdog enabled (timeout=16 sec…)`; logcat `recheck timeout: 10`; doc 23, conflict 1. [static, confirmed by capture] |
| X4 | **Claim A.** `rtl8733bs` is loaded by `ap_ctrl.sh <chip> load` (`insmod`), started from `sdvcam`, at about 8.7 s, not by `S00mpp`. `/etc/modules.d/net-rtl8733bs` is unused: nothing in `inittab` or the init scripts runs `kmodloader`. | `S00mpp` insmod list has no Wi-Fi driver; `ap_ctrl.sh` `load)` case runs `insmod`; sdvcam holds the `ap_ctrl.sh %s load` / `unload` strings (call site not traced). [static; sdvcam caller inferred] |
| X5 | **Both compatible: a stale copy.** The `hsqs` at `0x370000` is an older rootfs head left in the unused tail of the `boot` partition; the live rootfs starts at `0x380000` and nothing reads `0x370000`. | The two 64 KiB blocks at `0x370000` and `0x380000` in the stock dump both start with `hsqs` and differ in only 26 bytes (superblock fields); the partition table ends `boot` at `0x380000`. [static; "older layout" inferred] |

Original claims, for the record:

| # | Topic | Claim A | Claim B |
|---|---|---|---|
| X1 | twi0 bus speed | Driver inventory finding: twi0 is written as "100 kHz... `0x61a80` = 400 kHz" (ambiguous; both numbers appear). | I2C map finding: twi0 400 kHz. Likely the same (`0x61a80` = 400000), but the wording is not clean. |
| X2 | Touch INT pin | "INT = PL11?" (with question mark). | Same finding: INT/RESET at port bank `0x0b` pin 6 / pin 7. Bank `0x0b` is L, so INT would be PL6 not PL11. Not resolved; check the DTS `ctp{}` node. |
| X3 | Watchdog timeout | Boot log, kernel finding and docs 12/16/18: 16 s. | Doc 14 section "Hardware watchdog": 10 s. |
| X4 | Where Wi-Fi is loaded | `ap_ctrl.sh load`, spawned by `sdvcam` (rtl8733bs loads at 8.7 s). | Docs 12/16 module lists mention it alongside the `S00mpp` set. No direct contradiction, but the loader differs from the other modules. |
| X5 | Second `hsqs` at flash `0x370000` | Kernel finding: it lies inside the `boot` partition after the uImage data (data ends `0x35f6c8`, partition to `0x380000`). | Doc 03 puts the rootfs at `0x380000`. The meaning of the `0x370000` magic is unresolved (flash-map question). |

## Needs-runtime checklist

- [x] `ls -l /dev/transform /dev/googlevp9_dev` (expected absent) and check `/proc/<sdvcam>/fd` for either (section 4) — **settled live 2026-12-03, doc 29 §5:** both absent, so `sdvcam` cannot hold either.
- [ ] `ls -l /dev/ly_iap /dev/ts /sys/class/leds` to confirm the iAP node name, the touch misc node, and that `bt_sink_en`/`bt_source_en` are absent (sections 6, 8, 12) — partly answered, doc 29 §5: `/dev/ts` is char 10:53, no `bt_sink_en`/`bt_source_en`; `/dev/ly_iap` absent, so the iAP node name is unconfirmed.
- [ ] `/dev/sunxi_soc_info` ioctl 0, 1 and 6 (read-only) to learn secure-boot / ROTPK state; never publish cmd 3/4 output (section 7)
- [x] `cat /sys/class/watchdog/watchdog0/{bootstatus,timeout,timeleft}` and compare `bootstatus` / `poweron_reason` after a watchdog reboot versus power loss (section 5) — partly answered, doc 29 §2: `timeout` 10, `bootstatus` 0, no `timeleft` attribute; the reboot comparison not done. **Watchdog reboot done, doc 29 §18.3:** `bootstatus` stays 0 after a real watchdog reset, so it cannot tell the cause. **Power loss done, doc 29 §20.3:** `pmu0/poweron_reason` (AXP2101 register 0x20) reads 0x04 after a cold start and 0x00 after warm or watchdog reboots, so it is the cold-start marker; `ParkMonitor` and `bootstatus` stay 0.
- [ ] disp `LAYER_GET_CONFIG2` (0x4a) struct layout, for a read-only UI-layer grabber (section 4)
- [ ] Validate reading the UI layer framebuffer from DRAM via `/dev/mem` plus `MEM_GETADR` (section 7)
- [ ] Whether `sdvcam` uses G2D per frame (section 4)
- [x] `/proc/net/rtl8733bs/wlan0/*` exact paths for RSSI / PHY rate (section 11) — partly answered, doc 29 §8: entries include `rx_signal`, `linked_info_dump`, `sta_tp_info`, `trx_info`, `rate_ctl`; contents not read. **Settled live 2026-12-03, doc 29 §17.3:** `sta_tp_info` gives per-station TX/RX rate, RSSI %, and throughput; `rx_signal` gives a single dBm reading.
- [ ] Confirm the MFi chip on i2c-2 `0x10` via `ls -l /proc/<tclink>/fd` or the `tclink_setMfiInfo` arguments (section 9) — partly answered, doc 29 §10 and §15.1: no process holds `/dev/i2c-*` without a phone session; statically the I/O is in `tclink` (`libCoreUtils`), the CIT test uses i2c-2, and the address is 0x10/0x11; live during a wireless CarPlay session (doc 29 §16.1) i2c-2 address 0x10 gets a 143-line NACK/retry burst at session setup, alongside the `tclink` restart. The bus is on i2c-2 at 0x10; only the exact pid is uncaught.
- [ ] Correlate `sdvcam` call sites with GT9xx ioctls 0xC0046700/01/03/06-08 and DA380 ioctl pairing (section 6)
- [ ] Which `soc_info` command `sdvcam` issues and what consumes the chip ID (section 7)
- [ ] Userspace consumer of the `iap` gadget function, and whether stock firmware ever enables device-mode iAP (section 8) — partly answered, doc 29 §5: `/dev/ly_iap` does not exist on the running unit.
- [ ] Whether U-Boot verifies the uImage CRCs before `bootm` (section 1)
- [ ] The Goodix tool node name (not found as a string); read-only discovery only (section 6)
- [ ] The second `hsqs` magic at flash `0x370000` (section 1)
