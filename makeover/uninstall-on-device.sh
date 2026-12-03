#!/bin/sh
# uninstall-on-device.sh — remove the Carpuride media managers from a unit.
#
#   ./uninstall-on-device.sh [adb-serial]
#
# Removes the manager scripts + the S11media hook and puts every asset the managers can
# change back to stock, copied from the read-only original under /squashfs. For a
# guaranteed clean slate, a full FEL re-flash of the verified backup is the fallback
# (see docs/02).
set -eu
ADB="adb"; [ "$#" -ge 1 ] && ADB="adb -s $1"
$ADB shell 'true' >/dev/null 2>&1 || { echo "ERROR: adb not connected."; exit 1; }

echo "Removing manager scripts + S11media hook..."
$ADB shell 'rm -f /usr/bin/sound_manager.sh /usr/bin/wallpaper_manager.sh \
    /usr/bin/icon_manager.sh /usr/bin/layout_manager.sh /etc/init.d/S11media'

echo "Restoring stock assets from the read-only original (/squashfs)..."
# Only files the managers can change are touched: res/audio/*.wav, the wallpaper slots,
# and the launcher_*.png tile icons. Each changed one is copied back from /squashfs; a
# file with no stock original (e.g. an added shutdown.wav) is removed.
$ADB shell '
R=/usr/share/minigui/res; L=/squashfs$R
for f in $R/audio/*.wav $R/images/bg0.jpg $R/images/bg1.jpg $R/images/bg2.jpg $R/images/launcher_*.png; do
    [ -f "$f" ] || continue
    s="/squashfs$f"
    if [ -f "$s" ]; then
        [ "$(md5sum < "$f")" = "$(md5sum < "$s")" ] || cp "$s" "$f"
    else
        rm -f "$f"
    fi
done
sed -i "/name = \"wallpaper\"/{n;s/enable = 1/enable = 0/}" $R/data/setting_view.lua 2>/dev/null
# launcher_view.lua: only if layout_manager wrote it (a hand-made layout is left alone)
[ -f $R/data/.layout_managed ] && cp $L/data/launcher_view.lua $R/data/launcher_view.lua && rm -f $R/data/.layout_managed
# legacy backup dirs from older versions of the managers (busybox has no rmdir)
rm -rf /usr/share/sound_defaults /usr/share/wallpaper_defaults /usr/share/icon_defaults /usr/share/layout_defaults
true'
$ADB shell sync
echo "Done. Reboot the unit (adb reboot) to load the stock assets."
