#!/bin/sh
# uninstall.sh [adb-serial] -- remove the phone switch and restore the pre-install
# home layout and language file. The current reconnect target is left as-is.
set -e
ADB=${ADB:-adb}
SER=${1:+-s $1}
$ADB $SER shell '
  D=/data/btswitch; RES=/usr/share/minigui/res
  [ -f /tmp/btswitch-watch.pid ] && kill "$(cat /tmp/btswitch-watch.pid)" 2>/dev/null
  [ -f /tmp/btswitch-gate.pid ] && kill "$(cat /tmp/btswitch-gate.pid)" 2>/dev/null
  [ -f $D/btswitch-gate.sh ] && sh $D/btswitch-gate.sh clear
  rm -f /etc/init.d/S11btswitch
  [ -f $D/launcher_view.lua.pre-btswitch ] && cp $D/launcher_view.lua.pre-btswitch $RES/data/launcher_view.lua
  sed -i "/name=\"ml_switch_phone\"/d" $RES/lang/zh-EN.xml
  rm -rf $D
  sync
  echo "removed; reboot to reload the home screen"
'
