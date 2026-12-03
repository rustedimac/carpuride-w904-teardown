#!/bin/sh
# install-on-device.sh — one-time install of the Carpuride media managers onto a unit.
#
# Copies the four manager scripts + the S11media init hook into the unit's OVERLAY
# (persistent, survives reboot). After this, all customization is driven by the SD card
# + the host GUI — no reflash, ever. The firmware is otherwise untouched.
#
#   ./install-on-device.sh [adb-serial]
#
# PREREQUISITE: a working `adb` connection to the unit — over USB (if ADB has been
# permanently enabled on the unit) or over Wi-Fi (`adb connect 192.168.43.1:5555`,
# see docs/11-adb-over-wifi.md). `adb` behaves identically over either transport.
# A 100%-stock retail unit does not expose adb by itself and needs a one-time
# enablement first; see docs/15 for the options.
set -eu
HERE="$(CDPATH= cd "$(dirname "$0")" && pwd)"
# scripts live in device/ (release bundle) or media_manager/ (repo)
SRC="$HERE/device"; [ -d "$SRC" ] || SRC="$HERE/media_manager"
[ -f "$SRC/S11media" ] || { echo "ERROR: can't find manager scripts in $SRC"; exit 1; }

ADB="adb"; [ "$#" -ge 1 ] && ADB="adb -s $1"
echo "This will install into the unit's overlay (persistent):"
echo "    /usr/bin/{sound,wallpaper,icon,layout}_manager.sh"
echo "    /etc/init.d/S11media   (runs them at boot, before the UI)"
echo "Target device: $($ADB get-serialno 2>/dev/null || echo '??? (is adb connected?)')"
printf "Proceed? [y/N] "; read ans; [ "$ans" = y ] || [ "$ans" = Y ] || { echo "aborted."; exit 1; }

$ADB shell 'true' >/dev/null 2>&1 || { echo "ERROR: adb not connected. See docs/11."; exit 1; }

for s in sound_manager wallpaper_manager icon_manager layout_manager; do
    $ADB push "$SRC/$s.sh" "/usr/bin/$s.sh" >/dev/null
    $ADB shell "chmod 0755 /usr/bin/$s.sh"
    echo "  installed /usr/bin/$s.sh"
done
$ADB push "$SRC/S11media" "/etc/init.d/S11media" >/dev/null
$ADB shell "chmod 0755 /etc/init.d/S11media"
echo "  installed /etc/init.d/S11media"
# The stock build ships the Settings -> Wallpaper menu DISABLED (enable = 0 in
# setting_view.lua), and with it off the launcher never paints bg0-2. Flip only that
# entry on. (In setting_view.lua `enable` really gates the menu item — unlike
# launcher_view.lua tiles, where enable is ignored.) Reverted by uninstall-on-device.sh.
$ADB shell 'sed -i "/name = \"wallpaper\"/{n;s/enable = 0/enable = 1/}" /usr/share/minigui/res/data/setting_view.lua'
echo "  enabled Settings -> Wallpaper menu"
$ADB shell sync

echo "Verifying:"
$ADB shell 'ls -l /usr/bin/sound_manager.sh /usr/bin/wallpaper_manager.sh /usr/bin/icon_manager.sh /usr/bin/layout_manager.sh /etc/init.d/S11media'
echo
echo "Done. Put your authored SD card in the unit and reboot (adb reboot) to apply."
echo "To remove: ./uninstall-on-device.sh ${1:-}"
