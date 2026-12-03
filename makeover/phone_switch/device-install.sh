#!/bin/sh
# device-install.sh TAIL_A TAIL_B   (runs ON the unit; pushed by install.sh)
# TAIL_* = last two octets of each phone's Bluetooth address, e.g. AA:AA BB:BB.
# Full addresses are looked up in the unit's own paired-phone list, so they never
# need to leave the unit. Expects the other files in /tmp/btswitch-src/.
set -e
SRC=/tmp/btswitch-src
D=/data/btswitch
L=/data/bluetooth_sink_device_list.lua
RES=/usr/share/minigui/res
LAUNCH=$RES/data/launcher_view.lua
LANG=$RES/lang/zh-EN.xml

[ $# -eq 2 ] || { echo "usage: $0 TAIL_A TAIL_B"; exit 1; }

full() {
  grep -E "device[0-9]+_mac" $L | grep -i "$1\"" | sed -E 's/.*"([0-9A-Fa-f:]{17})".*/\1/'
}
A=$(full "$1"); B=$(full "$2")
for x in "$A" "$B"; do
  case "$x" in ??:??:??:??:??:??) ;; *) echo "a tail did not match exactly one paired phone; nothing changed"; exit 1 ;; esac
done
[ "$A" != "$B" ] || { echo "both tails resolve to the same phone"; exit 1; }

mkdir -p $D
# one-time backup of the home layout (never overwritten on re-install). The lang
# file is NOT copied: it is 28 KB and the 512 KB overlay is tight; uninstall just
# deletes the one line we add.
[ -f $D/launcher_view.lua.pre-btswitch ] || cp $LAUNCH $D/launcher_view.lua.pre-btswitch

KEEP=$(grep -E '^(NAME_[AB]|AUTO_FALLBACK)=' $D/btswitch.conf 2>/dev/null)   # keep names/settings on re-install
{ printf 'PHONE_A="%s"\nPHONE_B="%s"\n' "$A" "$B"
  if [ -n "$KEEP" ]; then echo "$KEEP"; else echo "AUTO_FALLBACK=1"; fi
} > $D/btswitch.conf
chmod 600 $D/btswitch.conf

cp $SRC/btswitch-watch.sh $D/btswitch-watch.sh && chmod 755 $D/btswitch-watch.sh
cp $SRC/btswitch-fast.sh  $D/btswitch-fast.sh  && chmod 755 $D/btswitch-fast.sh
cp $SRC/btswitch-gate.sh  $D/btswitch-gate.sh  && chmod 755 $D/btswitch-gate.sh
cp $SRC/btswitch-touch.sh $D/btswitch-touch.sh && chmod 755 $D/btswitch-touch.sh
rm -f $D/home_down.ev $D/home_up.ev
[ -f $SRC/tile.conf ] && cp $SRC/tile.conf $D/tile.conf
cp $SRC/S11btswitch /etc/init.d/S11btswitch    && chmod 755 /etc/init.d/S11btswitch

# tile + caption
cp $SRC/launcher_view.lua $LAUNCH
grep -q 'name="ml_switch_phone"' $LANG || \
  sed -i '/<\/resources>/i\  <string name="ml_switch_phone">Switch phone</string>' $LANG

# verify
grep -q ml_switch_phone $LAUNCH && grep -q launcher_carplay $LAUNCH || { echo "launcher verify FAILED"; exit 1; }
grep -q 'name="ml_switch_phone"' $LANG || { echo "lang verify FAILED"; exit 1; }
sync
echo "installed: A=...${A#??:??:??:??:} B=...${B#??:??:??:??:}"
ls -l /etc/init.d/S11btswitch $D
df /overlay | tail -n 1 2>/dev/null || df /overlay
