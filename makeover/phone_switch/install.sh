#!/bin/sh
# install.sh TAIL_A TAIL_B [adb-serial]   (runs on your computer)
# Pushes the phone switch to the unit over adb and installs it. Reboot afterwards.
#   ./install.sh AA:AA BB:BB
# Uninstall: ./uninstall.sh
set -e
cd "$(dirname "$0")"
ADB=${ADB:-adb}
SER=${3:+-s $3}
[ $# -ge 2 ] || { echo "usage: $0 TAIL_A TAIL_B [adb-serial]"; exit 1; }

$ADB $SER shell 'rm -rf /tmp/btswitch-src; mkdir -p /tmp/btswitch-src'
for f in btswitch-watch.sh btswitch-fast.sh btswitch-gate.sh btswitch-touch.sh tile.conf S11btswitch launcher_view.lua device-install.sh; do
  $ADB $SER push "$f" /tmp/btswitch-src/ >/dev/null
done
$ADB $SER shell "sh /tmp/btswitch-src/device-install.sh $1 $2"
echo "Done. Reboot the unit to load the tile: $ADB $SER reboot"
