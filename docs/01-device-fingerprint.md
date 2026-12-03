# 01 — Device fingerprint

## Retail / model identity

| Field | Value |
| --- | --- |
| Retail names | Carpuride **W904**, **904-L** |
| Internal firmware type | `T86PRO1_1026` |
| Board silkscreen | `T86PRO_V101` |
| Config string | `M95_CAPAARC-V0-T` (boot log shows `v536_tccdr1600x600m95_cpapaarc01`) |
| Display | 1600 × 600 IPS touchscreen, 10.26" |
| Build (example unit) | firmware version `20260319` |

### Camera variant — this matters for flashing
The W904 4K ships in two camera variants that are **not** interchangeable:

| Variant tag | Camera sensor | Internal type |
| --- | --- | --- |
| `CPAPAARC` | **GC4653** | `T86PRO1` |
| `CPAPAAMC` | GC2093 | `T86B1` |

This unit is **`CPAPAARC` / GC4653 / T86PRO1**. Flashing a `CPAPAAMC` image onto a
`CPAPAARC` unit is a known way to break the camera / screen. Check
`Settings → Firmware version` before flashing anything.

## SoC / hardware

| Component | Detail |
| --- | --- |
| SoC | **Allwinner V536**, ARM Cortex-A7, family `sun8iw19p1` |
| FEL / BootROM id | `AWUSBFEX ... soc=0x00001816 (V536)`; `xfel` reports `0x00181600` |
| USB FEL id | `1f3a:efe8` ("Allwinner sunxi SoC OTG in FEL/flashing mode") |
| DRAM | 256 MiB DDR3 |
| Storage | **16 MiB SPI-NOR** (JEDEC manufacturer `0x85`, type `0x20`, capacity `0x18`); boot log `spinor id:0x182085` |
| Wi-Fi | module marked `TB6-2` (2.4 / 5.8 GHz) |
| Clock | 24.000 MHz crystal |

## Firmware / OS

| Field | Value |
| --- | --- |
| OS | Tina Linux (OpenWrt-based Allwinner BSP) |
| Kernel | `ARM OpenWrt Linux-4.9.118` |
| Secure monitor | OP-TEE `sun8iw19p1_v0.6.0` |
| Bootloader | U-Boot 2014.07, `bootdelay=0` (autoboot not interruptible over serial) |
| Distro build (example) | `tina.jenkins.20260316.172616` "Neptune", target `v536-tccdr/generic v2.1` |

## Debug UART
3.3 V TTL serial console on board pads: **PH7 = TX, PH8 = RX**, `115200 8N1`.
A getty runs on `ttyS0` (`tina login:`). TX is easy to tap for boot logs; the
login itself is covered in [05-rootfs-credentials-usb.md](05-rootfs-credentials-usb.md).

## Channels that are **not** useful for access
- **USB-C port**: power + (in normal boot) USB **host**; not a device/gadget port — see doc 05.
- **Bluetooth**: HFP/A2DP/AVRCP audio only; no SPP/BLE data channel.
- **Wi-Fi**: the unit's own AP + AirPlay (TCP 7000) + mDNS; no login service by default.
