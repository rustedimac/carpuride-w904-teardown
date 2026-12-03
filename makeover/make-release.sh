#!/bin/sh
# make-release.sh — assemble a downloadable bundle of the media-customization toolkit.
#
#   ./make-release.sh [output_dir]        (default: ./dist)
#
# Produces  <out>/carpuride-media-pack/  and  <out>/carpuride-media-pack.zip
# containing the host GUI, the device scripts, the installers, and a top-level README.
# Everything in the bundle is config/scripts only — no firmware, no device identifiers.
set -eu
HERE="$(CDPATH= cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/dist}"
PKG="$OUT/carpuride-media-pack"
rm -rf "$PKG"; mkdir -p "$PKG/host-gui" "$PKG/device"

cp "$HERE"/media_manager/*.sh "$HERE"/media_manager/S11media "$PKG/device/"
cp "$HERE"/media_manager/README.md                           "$PKG/device/"
cp "$HERE"/host_media_gui/carpuride_media_gui.py             "$PKG/host-gui/"
cp "$HERE"/host_media_gui/"Carpuride Media Studio.command"   "$PKG/host-gui/"
cp "$HERE"/host_media_gui/"Carpuride Media Studio.bat"       "$PKG/host-gui/"
cp "$HERE"/host_media_gui/README.md                          "$PKG/host-gui/"
cp "$HERE"/host_media_gui/GUIDE.md                           "$PKG/host-gui/"
cp "$HERE"/install-on-device.sh "$HERE"/uninstall-on-device.sh "$PKG/"
chmod +x "$PKG"/device/S11media "$PKG"/*.sh "$PKG/host-gui/Carpuride Media Studio.command" 2>/dev/null || true

cat > "$PKG/README.md" <<'EOF'
# Carpuride W904 — Media Customization Pack

Swap the unit's **sounds, wallpapers, and tile icons**, and **show/hide home-screen
tiles**, using an SD card — authored with a point-and-click app on your computer.
Config/assets only; no firmware repack, no soldering.

## 1. Author your SD card (on your computer)
- **macOS:** double-click `host-gui/Carpuride Media Studio.command`
- **Windows:** double-click `host-gui/Carpuride Media Studio.bat`

Pick your SD card in the dialog, then add/preview/assign media in the browser tab that
opens. It writes `carpuride_sounds/`, `carpuride_wallpapers/`, `carpuride_icons/` and the
`.conf` files onto the card.

## 2. Install the on-device helpers (ONE TIME)
The unit needs four small scripts + one init hook so it reads the SD at boot. With `adb`
connected to the unit (USB if ADB is enabled, or Wi-Fi):

    ./install-on-device.sh

This writes to the unit's persistent overlay only — the firmware is otherwise untouched,
and it never needs a reflash. Remove anytime with `./uninstall-on-device.sh`.

## 3. Use it
Put the card in the unit and reboot. Change the card contents + reboot to switch.
See `device/README.md` for the SD layout and `host-gui/README.md` for the app.

> Does this run on stock firmware? Yes — the helpers are additive overlay files, not a
> modified image. The only prerequisite is a one-time `adb` foothold to install them.
EOF

( cd "$OUT" && command -v zip >/dev/null 2>&1 \
    && zip -rq carpuride-media-pack.zip carpuride-media-pack \
    && echo "built $OUT/carpuride-media-pack.zip" \
    || echo "built $PKG (zip not available; folder only)" )
echo "bundle contents:"; find "$PKG" -type f | sed "s#$OUT/##" | sort
