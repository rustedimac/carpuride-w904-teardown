# 08 — Root shell without UART: enabling ADB via a checksummed DTB patch

Goal: get a root shell for live recon (doc 07, stage 1) **without soldering /
UART**, using the stock unauthenticated `adbd` (doc 05) over the same
USB-A → USB-C cable used for FEL (doc 02).

## Findings that shape this (verified against the stock dump)

### The DTB is inside a checksummed `sunxi-package` (TOC1)
The kernel's board DTB is not a loose blob. It is one item of the TOC1
container at flash **0x10000** (`valid_len` 0xD0000):

| Item | Flash offset | Length |
| --- | --- | --- |
| scp | 0x10800 | 0x1E56C |
| optee | 0x2F000 | 0x6190 |
| u-boot | 0x35400 | 0x88000 |
| soc-cfg | 0xBD400 | 0xA000 |
| **dtb** | **0xC7400** | 0x1592A |

boot0 validates the package with an additive checksum:

```
add_sum = Σ (little-endian u32 words of the package, with the add_sum field
            at header +20 replaced by 0x5F0A6C39)   mod 2^32
```

Recomputing this over the stock dump reproduces the stored value
(`0x6C74070F`), so the algorithm is confirmed. **A DTB edit without fixing
`add_sum` would be rejected by boot0** — the earlier "one-field patch" note in
doc 05 is incomplete.

(The other DTB in the dump at ~0x88960 is U-Boot's own control DTB inside the
u-boot item; the kernel gets the `dtb` item. Only the `dtb` item is patched.)

### `usbc0@0` property locations (stock)
| Property | Flash offset (u32 BE value) | Stock |
| --- | --- | --- |
| `usb_port_type` | 0xD1638 | 1 (host) |
| `usb_detect_type` | 0xD1648 | 0 (no auto role switch) |
| `usb_host_init_state` | 0xD1688 | 1 |

### ADB over Wi-Fi is effectively off
`/etc/init.d/adbd` has `#ADB_TRANSPORT_PORT=5555` commented out; the unquoted
`[ -n $ADB_TRANSPORT_PORT ]` is still true, so adbd gets an *empty*
`ADB_TRANSPORT_PORT` → no TCP listener expected. (A port scan from a Mac
joined to the unit's AP is a free zero-write check, but don't count on it.)

### No netfilter on this kernel
The kernel (`4.9.118`, built 2026-03-16) contains no `ip_tables`,
`nf_conntrack` or `nf_tables`, and the rootfs ships no netfilter modules or
`iptables`. **iptables-based egress control is impossible without a kernel
rebuild.** Phone-home blocking must use DNS/hosts, blackhole routes
(`ip route add blackhole …` / busybox `route … reject` — plain routing, no
netfilter), and binary string repoints.

### No capture tools on the device
No `tcpdump`, `netstat`, `ss`, `logread`, `strace`. Use `/proc/net/{tcp,udp,
route,arp}` directly, stage static armv7 tools from the SD card into `/tmp`
(no flash write), and/or capture from the Mac side by making the Mac the
unit's upstream (macOS Internet Sharing → Wireshark on `bridge100`).

### No `/etc/hosts` / `/etc/resolv.conf` in the rootfs image
Presumably created at runtime — check live before designing the hosts
blackhole.

## The tool: `scripts/patch_usb_mode.py`

```
python3 -I scripts/patch_usb_mode.py <stock_dump.bin> {device|otg|host} <out_dir>
```

It (1) verifies the stock TOC1 magic + checksum, (2) walks the FDT structure
block to locate `usbc0@0` and its properties (no hard-coded offsets),
(3) patches, recomputes `add_sum`, (4) **aborts if any byte other than the
patched values and the checksum field changed**, (5) writes the 0xD0000-byte
package region + a full image and prints sha256s. It never touches the device.

Test results against the stock dump:

| Mode | Bytes changed | add_sum |
| --- | --- | --- |
| `device` (`usb_port_type=0`) | 0xD163B `01→00`, 0x10017 `6C→6B` | 0x6B74070F |
| `otg` (`port_type=2`, `host_init_state=0`) | 0xD163B `01→02`, 0xD168B `01→00` | 0x6C74070F (the two edits cancel in the sum) |
| `host` (stock values) | none — output sha256 == stock backup | 0x6C74070F |

Both patched DTBs were cross-checked with `dtc` (parses) and `fdtget`
(reads back the new values).

**Mode choice:** `device` is the predictable option (USB host — flash drives —
is unavailable until reverted; the rear camera is analog via `tp9950` and is
unaffected). `otg` keeps the door open for host use but `usb_detect_type=0`
means role switching may never trigger, so it is less certain to enumerate.

## Procedure (one flash write, reversible)

All commands run on the **Mac** unless marked.

1. Build the patch and record hashes:
   ```
   python3 -I scripts/patch_usb_mode.py stock_backup.bin device out/
   ```
2. Enter FEL with the SD stub (doc 02); confirm `sunxi-fel version` shows
   `0x00181600`.
3. **(Write — needs explicit approval)**
   ```
   sunxi-fel spiflash-write 0x10000 out/boot_package_device_0x10000.bin
   sunxi-fel spiflash-read 0x10000 0xD0000 readback.bin
   shasum -a 256 readback.bin    # must equal the patched region sha256
   ```
4. Remove the FEL SD card, power-cycle normally, connect the USB-A → USB-C
   cable, then:
   ```
   system_profiler SPUSBDataType | grep -A3 -i 'tina\|18d1'
   adb devices && adb shell        # brew install android-platform-tools
   ```
5. **[Device]** read-only recon:
   ```
   id; cat /proc/cmdline; ps w; mount; df
   ls -la /etc/hosts /etc/resolv.conf /tmp
   cat /proc/net/route /proc/net/tcp /proc/net/udp /proc/net/arp
   ```

### Rollback
Same FEL path, writing the stock package region back (sha256
`f164ab7d…0da4` for the 0xD0000 bytes at 0x10000), or the full backup:
```
python3 -I scripts/patch_usb_mode.py stock_backup.bin host out/   # == stock
sunxi-fel spiflash-write 0x10000 out/boot_package_host_0x10000.bin
```
If boot0 were to reject the package (black screen, no boot), recovery does
not depend on anything in SPI flash: the BootROM checks the SD card **before**
SPI, so the FEL SD stub (doc 02) still enters FEL and the same command
restores the stock region. (boot0 may also drop to FEL on its own when the
package fails validation — unverified on this unit, so rely on the SD stub.)

## Run log — performed on this unit (2026-12-02)

Mode chosen: **`device`** (the port is only ever used for USB-C power; there is
no other USB-C port and no use for host mode, so OTG is unnecessary).

| Step | Result |
| --- | --- |
| Backup sha256 re-verified before write | matches the recorded full-dump hash |
| `patch_usb_mode.py … device` | 2 bytes changed (0x10017 `6C→6B`, 0xD163B `01→00`); region sha256 `057eff96…59d6` |
| FEL entry via SD stub | `sunxi-fel version` → `soc=00001816(V536)` |
| `spiflash-info` | 16 MiB, manufacturer 0x85, model 0x20 |
| Pre-write readback of 0x10000/0xD0000 | `f164ab7d…0da4` == stock (clean starting point) |
| `spiflash-write 0x10000 boot_package_device_0x10000.bin` | completed |
| Post-write readback | `057eff96…59d6` == expected; `cmp -l` vs pre-write shows exactly the 2 intended bytes |

Tip: read the target region back **before** writing too. It proves the flash
still matches the backup you would roll back to, and makes the post-write
`cmp -l` a precise two-line diff.

## Outcome: device-mode patch boots, but no USB gadget enumerates

After the verified `device` write, the unit boots normally (UI up, not FEL —
so the DTB/checksum patch is safe) but **presents no USB device to the host**:
no `18d1:d002` ADB gadget, nothing on any controller, before or after a cable
re-plug. The data path is proven good — all FEL flash I/O (incl. this write +
readback) went through the same Targus-dock USB-A port.

So the fault is device-side gadget bring-up, which can't be diagnosed from the
host. The kernel uses `allwinner,sunxi-otg-manager` + `sunxi_usb_udc`; the
gadget is configured at runtime by `/bin/setusbconfig adb` in `S80adbd`. Two
candidates, indistinguishable without an on-device log:

1. **OTG role**: patch set `usb_port_type=0` but left `usb_host_init_state=1`;
   the manager may not have switched the controller to peripheral. Candidate
   fix: also set `usb_host_init_state=0` (one more DTB byte + checksum; the
   patcher's `otg` mode already does host_init_state=0, or add a device+ variant).
2. **Userspace**: controller is in device mode but `setusbconfig`/`adbd` didn't
   bring the gadget up (e.g. gadget/config conflict, procd service not running).

Next-step options (unresolved; pick before any further write):
- **(A)** one more DTB write: `usb_port_type=0` **and** `usb_host_init_state=0`.
  Cheap, proven FEL path, verified rollback; fixes it only if cause #1.
- **(B)** UART console (PH7/PH8) — zero flash writes, shows kernel dmesg +
  the otg-manager role decision and `setusbconfig` output directly: ground
  truth for which cause it is. Deterministic.
- **(C)** rootfs edit (heavier reflash): set `ADB_TRANSPORT_PORT=5555` for
  adb-over-Wi-Fi (bypasses USB role entirely), or log bring-up to the SD card.
