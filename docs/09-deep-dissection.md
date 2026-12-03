# 09 — Deep dissection (offline): boot splash, OTA/SD-update, DRM, repack

This doc consolidates findings from static analysis of the backup — things learned
without a live shell. Each claim is tagged **[confirmed]** (proven from the dump /
a round-trip test) or **[needs runtime]** (strongly indicated but not yet verified
on the device). Nothing here required a device write except the boot-splash swap,
which was done over FEL and verified by read-back.

---

## 1. Boot splash — format and replacement **[confirmed]**

The `bootlogo` partition (flash `0xFB0000`, size `0x20000` = 128 KiB) holds a
single **JPEG**, zero-padded to the partition size. The stock image is 1600×600
(the panel's native resolution).

- The firmware reads it via the `/dev/by-name/bootlogo` node (string present in
  `sdvcam`), so the splash can be rewritten either over FEL (`spiflash-write
  0xFB0000`) or, from a root shell, `dd … of=/dev/by-name/bootlogo`.
- It is **not** in the boot/verify chain — a malformed splash does not stop boot,
  which makes it the lowest-risk partition to experiment on.

A replacement (white Apple logo on black, 150 px, centered, nudged 40 px above
center) was generated and **flashed to `0xFB0000` over FEL** (performed in a
separate session). Generator + assets live in [`../ui/`](../ui/)
(`make_bootsplash.py`, `bootlogo_new.bin`, reproducible from any SVG). To
re-verify the live splash at any time: `spiflash-read 0xFB0000 0x20000` (FEL) or
`dd if=/dev/by-name/bootlogo` (from a shell) and compare to `bootlogo_new.bin`.
Rollback is a write of the same region from the verified `stock_backup_*.bin`.

> Shutdown logo is a separate JPEG (`shutdown_logo.jpg`, relocated to `/etc/` by
> `S12app`) — same approach, different file.

---

## 2. OTA / SD-card update mechanism **[confirmed static; trigger needs runtime]**

This is the most consequential finding for the rebuild: **how the vendor itself
reflashes the unit**, because reusing that path means custom firmware can be
deployed with **zero FEL writes** — the vendor's own sprite engine does the
erase/write/verify per partition.

### What drives it
- The **init-time OTA hook is dormant**: `pseudo_init` only `source`s
  `/etc/init.d/ota-upgrade` *if* `/etc/init.d/rc.ota-upgrade` exists — and **neither
  file is present** in the rootfs. So there is no auto-update at boot as shipped.
- `lib/upgrade/` (the OpenWrt sysupgrade dir) is **stripped** to a single
  `keep.d/tslib` entry — the OpenWrt sysupgrade machinery is not used.
- The real updater is **inside `sdvcam`** — the `EyeseeLinux::UpgradeManager`
  singleton, with tasks `CheckFirmwareTask_`, `ClearUpgradeResult`, and result
  state `upgrade_finished=%d` / `ml_prompt_upgrade_success` / `error: upgrade
  failed!!!`.

### What it reads and how it flashes
`UpgradeManager` parses a standard **Allwinner IMAGEWTY** firmware image (the `.img`
produced by `awimage` / PhoenixSuite) using the **sprite** update engine, and
writes partitions through the MTD nodes:

- Image magic string: **`IMAGEWTY`**
- Sprite parser strings: `ota get image config item_original_size: %u`,
  `sprite update error: fail to get/open image config item`, `unkown image
  config:%s`, `update error: fail to read data from for image config`
- Flash targets: `/dev/mtd%d`, `/dev/mtdblock%d`, `/dev/by-name/bootlogo`
- Source: `.img` on `/mnt/extsd` (the SD card — same mount as the `DCIM`
  dash-cam tree), with a JSON manifest carrying `"board":"`, `"model":"`,
  `"version":"`, `"ota":"` (also `app_info.board`, `app_info.version`,
  `data_version`).

### Is the image cryptographically verified? **No.** **[confirmed]**
A targeted search for image-level signature machinery (`RSA`, `X509`, `pubkey`,
`sha256`, `.sig`, `pkcs`, `cert`) found **nothing** that validates the firmware
image. The SSL/`ssl_verify_*` strings belong to the AirPlay/HTTPS projection stack,
not the updater. The only integrity checks on the image are **non-cryptographic**:

- the IMAGEWTY container's own item checks (`checksum error! checksum:0x%x,
  generate_checksum:0x%x`), and
- the eGON/boot-block **magic** check (`Invalid signature in boot block` — a magic
  string match, not a signature), i.e. the same recomputable sunxi additive
  checksum family documented for the TOC1 `boot_package` in
  [03-flash-layout.md](03-flash-layout.md).

The `0x5F0A6C39` TOC1 seed is **not** in `sdvcam` (count 0) — that check lives in
the BootROM/sprite loader, not the app. The app relies on the IMAGEWTY container
checks + a `board`/`model`/`version` manifest gate.

### Implication
A custom firmware packaged as a **matching IMAGEWTY** (same `board` = `T86PRO1`,
matching `model`, and a `version` that passes the gate) should be **accepted and
flashed from the SD card** with no FEL writes — strictly safer than FEL reflashing,
and the vendor-supported path.

### Still open **[needs runtime]**
1. **Trigger** — does `CheckFirmwareTask_` auto-scan `/mnt/extsd` on insert/boot,
   or require a UI "local update" action? (The filename isn't a literal; it's built
   from the manifest or a glob.) Observe once a shell is available, or disassemble
   `CheckFirmwareTask_`.
2. **Downgrade policy** — the `version`/`data_version` compare may reject an equal
   or older version; a custom image may need a `version` ≥ current.
3. **Template** — building a valid IMAGEWTY needs the vendor `.img` as a template
   for the exact partition/config-item list (we have raw partition images but not
   the packaged `.img`; the file-host link from the Reddit recovery thread is a
   candidate source).

> Until the above are nailed down, **FEL remains the proven deployment method**
> (as used for the splash). SD/IMAGEWTY is the safer target to develop next.

---

## 3. Licensing / DRM is entirely local **[confirmed]**

Three independent license mechanisms, **none of which touch the network** (verified
by import/string analysis — no socket/DNS/TLS in their code paths):

| Mechanism | Where | Nature |
| --- | --- | --- |
| `tca` anti-tamper | `S00tca` → `tca` binary, `lylink.lic` | links libc only; serial-locked check |
| CarPlay engine token | `txz` blob embedded in `sdvcam` (300 bytes, magic `txz`) | opaque local key for `libtxzEngineUSB`; no hostnames inside |
| `lylink.lic` | relocated to `/etc/lylink/` by `S12app` | serial-bound license file |

**Consequence for the makeover:** these must be **preserved byte-for-byte** for
CarPlay to keep working, but they are *not* phone-home — blocking telemetry will
not disturb licensing.

---

## 4. Phone-home surface — consolidated **[confirmed static]**

Full endpoint table is in [06-network-audit.md](06-network-audit.md). Key
cross-cutting facts established here:

- **All outbound targets are DNS names, not IP literals.** The only IP literals in
  the binaries are local (`10.0.20.1` AP gateway, multicast). So a **DNS/hosts
  blackhole is sufficient** to neutralize call-home — there is no hard-coded IP to
  bypass it.
- **Actor map:** `v.triplecam.cn/tclink` lives in the **projection** stack
  (`libtccast.so`/`tclink`) and may sit on the CarPlay handshake — block *and
  re-test CarPlay*. `www.6zhentan.com` is referenced from `sdvcam` near the OTA
  code — an **OTA/landing** endpoint. `ntp5.aliyun.com` is NTP. `httpbin.org` /
  `apple.com` are connectivity probes.
- In normal CarPlay use the unit is a **Wi-Fi AP with no WAN uplink**, so it cannot
  reach any of these anyway; call-home only matters if/when it's joined to an
  upstream network.

### Correction to docs 06/07: no `iptables` **[confirmed]**
Docs 06 and 07 list `iptables` egress filtering as an option. The kernel on this
unit has **no netfilter** — the 12 loadable modules contain none, and there is no
`iptables`/`tcpdump`/`netstat` binary in the rootfs. So egress control must be done
with **`/etc/hosts` blackhole + static routes / a local resolver**, not a firewall.
Treat the `iptables` lines in 06/07 as superseded by this note.

---

## 5. Rebuild toolchain validated (repack round-trip) **[confirmed]**

The full extract → repack → device-format cycle was proven on the real rootfs:

1. `unsquashfs` the vendor image (after un-permuting the 32-byte superblock — see
   [04-squashfs-unpack.md](04-squashfs-unpack.md)).
2. `mksquashfs` back to XZ (block size 262144) → **11,276,288 bytes** (`0xAC1000`),
   which fits the `rootfs` slot `0x380000`–`0xF30000` = **`0xBB0000`** (12,255,232 B)
   with **978,944 B** headroom **before any debloat**.
3. Re-apply the vendor superblock permutation (`scripts/repack_rootfs.py`).
4. Decode confirms a valid vendor-reordered superblock; re-extract yields the
   files back with **diff 0** vs the original.

So a modified rootfs can be rebuilt into a device-acceptable image today; debloat
only increases the headroom.

---

## 6. Status / next threads

- [x] Boot splash format characterized + custom splash generated (`ui/`) and
      flashed to `0xFB0000` via FEL (separate session; re-verify by read-back)
- [x] OTA/SD-update mechanism characterized (IMAGEWTY sprite, no signature)
- [x] DRM confirmed local-only; CarPlay engine token classified
- [x] Phone-home = all DNS-name; iptables ruled out (no netfilter)
- [x] Repack round-trip validated
- [ ] **[needs runtime]** OTA trigger + downgrade policy (disasm `CheckFirmwareTask_`
      or observe with a shell)
- [ ] **[needs runtime]** obtain/reconstruct a vendor IMAGEWTY `.img` template to
      test FEL-free SD deployment
- [ ] **[needs runtime]** live traffic capture to confirm which endpoints actually
      fire (see [06](06-network-audit.md))
