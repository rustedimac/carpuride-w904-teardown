#!/usr/bin/env python3
"""
make_bootsplash.py — generate a boot splash for the Carpuride W904 `bootlogo`
partition from an SVG logo.

The stock splash is a 1600x600 JPEG stored in the `bootlogo` flash partition
(offset 0xFB0000, size 0x20000 = 128 KiB), zero-padded. This script renders an
SVG logo (white by default) centered on a black 1600x600 canvas, saves a viewable
JPEG, and produces a flash-ready 128 KiB blob.

Requires: macOS `qlmanage` (QuickLook, to rasterize the SVG) and Pillow.
(qlmanage only renders into a *square* thumbnail, so we render a 1600x1600 SVG
and crop the middle 1600x600 — that keeps the logo centered.)

Usage:
    python3 make_bootsplash.py LOGO.svg [--height 150] [--nudge-up 40]
                                        [--color ffffff] [--out .]

Flash the resulting bootlogo_new.bin to the bootlogo partition (0xFB0000, 0x20000):
    sunxi-fel spiflash-write 0xFB0000 bootlogo_new.bin
    sunxi-fel spiflash-read  0xFB0000 0x20000 rb.bin   # verify hash
or from a root shell on the device:
    dd if=bootlogo_new.bin of=/dev/by-name/bootlogo
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys
import tempfile

CANVAS_W, CANVAS_H = 1600, 600
PART_SIZE = 0x20000  # 128 KiB bootlogo partition

try:
    from PIL import Image
    import PIL.ImageChops as ImageChops
except ImportError:
    sys.exit("Pillow is required: pip install pillow")


def build_square_svg(svg_path, logo_h, nudge_up, color):
    src = open(svg_path).read()
    W = float(re.search(r'width="([\d.]+)"', src).group(1))
    H = float(re.search(r'height="([\d.]+)"', src).group(1))
    path = re.search(r'<path[^>]*/>', src, re.S).group(0)
    path = re.sub(r'fill="#[0-9A-Fa-f]{3,6}"', f'fill="#{color}"', path)
    if 'fill=' not in path:
        path = path.replace('<path', f'<path fill="#{color}"', 1)
    sq = CANVAS_W  # render in a 1600x1600 square (qlmanage forces square output)
    s = logo_h / H
    scaled_w = W * s
    tx = (sq - scaled_w) / 2.0
    ty = (sq - logo_h) / 2.0 - nudge_up
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n'
            f'<svg xmlns="http://www.w3.org/2000/svg" width="{sq}" height="{sq}" '
            f'viewBox="0 0 {sq} {sq}">\n'
            f'  <rect x="0" y="0" width="{sq}" height="{sq}" fill="#000000"/>\n'
            f'  <g transform="translate({tx:.3f},{ty:.3f}) scale({s:.6f})">{path}</g>\n'
            f'</svg>\n')


def rasterize(svg_text, tmp):
    svg_file = os.path.join(tmp, "splash_sq.svg")
    open(svg_file, "w").write(svg_text)
    subprocess.run(["qlmanage", "-t", "-s", str(CANVAS_W), "-o", tmp, svg_file],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    png = svg_file + ".png"
    if not os.path.exists(png):
        sys.exit("qlmanage did not produce a PNG (is this macOS?)")
    im = Image.open(png).convert("RGB")
    if im.size != (CANVAS_W, CANVAS_W):
        im = im.resize((CANVAS_W, CANVAS_W), Image.LANCZOS)
    # crop the middle CANVAS_H rows -> centered 1600x600
    top = (CANVAS_W - CANVAS_H) // 2
    return im.crop((0, top, CANVAS_W, top + CANVAS_H))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("svg")
    ap.add_argument("--height", type=float, default=150.0, help="logo height in px")
    ap.add_argument("--nudge-up", type=float, default=40.0, help="px above center")
    ap.add_argument("--color", default="ffffff", help="logo hex color, no '#'")
    ap.add_argument("--out", default=".")
    ap.add_argument("--quality", type=int, default=92)
    a = ap.parse_args()

    with tempfile.TemporaryDirectory() as tmp:
        crop = rasterize(build_square_svg(a.svg, a.height, a.nudge_up, a.color), tmp)

    bbox = ImageChops.difference(crop, Image.new("RGB", crop.size, (0, 0, 0))).getbbox()
    jpg_path = os.path.join(a.out, "bootsplash_apple.jpg")
    bin_path = os.path.join(a.out, "bootlogo_new.bin")
    crop.save(jpg_path, "JPEG", quality=a.quality)
    jpg = open(jpg_path, "rb").read()
    if len(jpg) > PART_SIZE:
        sys.exit(f"JPEG {len(jpg)} bytes exceeds partition {PART_SIZE}")
    blob = jpg + b"\x00" * (PART_SIZE - len(jpg))
    open(bin_path, "wb").write(blob)

    print(f"logo bbox {bbox}  (vertical center {(bbox[1]+bbox[3])//2}/{CANVAS_H})")
    print(f"preview : {jpg_path}  ({len(jpg)} bytes)")
    print(f"flash   : {bin_path}  ({len(blob)} bytes)")
    print(f"sha256  : {hashlib.sha256(blob).hexdigest()}")


if __name__ == "__main__":
    main()
