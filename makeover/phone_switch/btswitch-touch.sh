#!/bin/sh
# btswitch-touch.sh -- detect taps on the "Switch phone" home tile straight from
# the touchscreen, so the tile can be a do-nothing tile (panel = "NullPanel")
# and no menu ever opens.
#
# Run by btswitch-watch.sh ONLY while the home screen is showing (it starts this
# on "LauncherPanel.cpp Show" and kills it on any other panel), so it never
# reads touches during CarPlay. Both this and sdvcam get every event (evdev
# delivers to all readers); nothing is grabbed or consumed.
#
# On a tap released inside the tile ($D/tile.conf: X1 X2 Y1 Y2, screen coords
# 1600x600) it writes "TILE_TAP" into the log the watcher reads. Without
# tile.conf it only logs tap coordinates (to measure the tile).
#
# Busybox only: no od/xxd, so each 16-byte input_event is read with dd and
# printed by `busybox hexdump` as 4 ints: sec usec (type|code<<16) value.

D=/data/btswitch
DEV=/dev/input/event2          # gt9xxnew_ts (Goodix), protocol-A multitouch
PIDF=/tmp/btswitch-touch.pid
LOG=/tmp/btswitch.log
log() { echo "$(date '+%m-%d %H:%M:%S') touch: $*" >> $LOG; }

if [ -f $PIDF ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then exit 0; fi
echo $$ > $PIDF

X1=""; [ -f $D/tile.conf ] && . $D/tile.conf
BTN=21626881    # EV_KEY(1)  | BTN_TOUCH(0x14a)      << 16
MTX=3473411     # EV_ABS(3)  | ABS_MT_POSITION_X(0x35) << 16
MTY=3538947     # EV_ABS(3)  | ABS_MT_POSITION_Y(0x36) << 16

exec 3< $DEV
down=0; x=""; y=""
while ev=$(dd bs=16 count=1 <&3 2>/dev/null | busybox hexdump -v -e '4/4 "%d " "\n"'); [ -n "$ev" ]; do
  set -- $ev
  case "$3" in
    $BTN)
      if [ "$4" = 1 ]; then down=1; x=""; y=""
      elif [ $down = 1 ]; then
        down=0
        [ -n "$x" ] && [ -n "$y" ] || continue
        if [ -z "$X1" ]; then
          log "tap at $x,$y (no tile.conf yet: measuring only)"
        elif [ "$x" -ge "$X1" ] && [ "$x" -le "$X2" ] && [ "$y" -ge "$Y1" ] && [ "$y" -le "$Y2" ]; then
          printf '\004btswitch\000TILE_TAP\000' > /dev/log_main
        fi
      fi ;;
    $MTX) [ -z "$x" ] && x=$4 ;;    # first position of the touch
    $MTY) [ -z "$y" ] && y=$4 ;;
  esac
done
rm -f $PIDF
