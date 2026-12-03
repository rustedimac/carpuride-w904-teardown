# ui — boot splash

Custom boot splash for the `bootlogo` partition, and a reproducible generator.

| File | What it is |
| --- | --- |
| `make_bootsplash.py` | generator: SVG → 1600×600 splash JPEG + flash-ready 128 KiB blob |

**Bring your own logo.** No logo artwork is distributed here: supply a
single-path SVG you have the rights to use (third-party marks such as Apple's are
trademarked/copyrighted — keep them local). The generator writes two files next to
it, both git-ignored so they can't be committed by accident:

| Output | What it is |
| --- | --- |
| `bootsplash_apple.jpg` | the rendered splash (viewable preview). The name is historical — it's whatever logo you passed in |
| `bootlogo_new.bin` | flash-ready partition image: the JPEG zero-padded to `0x20000` (128 KiB) |

## Format

The `bootlogo` partition is **flash `0xFB0000`, size `0x20000` (128 KiB)** and holds
a single **JPEG** padded with `0x00` to the partition size. Panel is **1600×600**.
The splash is *not* in the boot/verify chain, so a bad image won't stop boot — it's
the safest partition to change. See
[../docs/09-deep-dissection.md](../docs/09-deep-dissection.md) §1.

## Regenerate

Requires macOS `qlmanage` (QuickLook, to rasterize the SVG) + Python `Pillow`.

```sh
python3 make_bootsplash.py /path/to/your_logo.svg \
    --height 150 --nudge-up 40 --color ffffff --out .
```

Knobs: `--height` (logo px tall, panel is 600 tall), `--nudge-up` (px above center),
`--color` (hex, no `#`). Prints the resulting `sha256` of `bootlogo_new.bin` to use
as the post-write verify hash.

## Flash

> Keep the verified `stock_backup_*.bin` present first — rollback is a write of the
> same `0xFB0000`/`0x20000` region from it.

**Over FEL** (unit in FEL mode):

```sh
sunxi-fel spiflash-write 0xFB0000 bootlogo_new.bin
sunxi-fel spiflash-read  0xFB0000 0x20000 rb.bin
shasum -a 256 rb.bin        # must equal the hash make_bootsplash.py printed
```

**From a root shell** (e.g. once ADB is enabled — see
[../docs/05-rootfs-credentials-usb.md](../docs/05-rootfs-credentials-usb.md)):

```sh
# push bootlogo_new.bin to the device first, then:
dd if=bootlogo_new.bin of=/dev/by-name/bootlogo
```

Reboot to see it.
