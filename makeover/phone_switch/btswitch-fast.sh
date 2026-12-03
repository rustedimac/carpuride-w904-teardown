#!/bin/sh
# btswitch-fast.sh -- switch phones by restarting sdvcam only (~11 s), not the unit (~40 s).
# Started detached (setsid) by btswitch-watch.sh after it has written $D/next.
#
# Measured on the unit: kill sdvcam -> BT connected +10 s -> CarPlay up +11 s.
# Constraints learned the hard way:
#  - sunxi-wdt (10 s) is fed by sdvcam and cannot be disarmed from userspace;
#    the kill->start gap here is ~2 s. If anything goes wrong, the watchdog
#    reboots the unit and S11btswitch applies the queued switch anyway.
#  - sdvcam starts its own hostapd/udhcpd; stale copies keep wlan0 and the
#    hostapd ctrl socket, and CarPlay then never comes up. Kill them first.
#  - sdvcam's environment (LD_LIBRARY_PATH, TSLIB_*, ...) is copied from the
#    running instance rather than hard-coded.
# Any failure falls back to the old behaviour: a full reboot.

D=/data/btswitch
LOG=/tmp/btswitch.log
ENVF=/tmp/btswitch.sdvcam.env
log() { echo "$(date '+%m-%d %H:%M:%S') fast: $*" >> $LOG; }
fallback() { log "$1; rebooting instead"; sync; reboot; exit 0; }

P=$(pidof sdvcam)
[ -n "$P" ] || fallback "sdvcam not running"
tr '\0' '\n' < /proc/$P/environ > $ENVF 2>/dev/null
grep -q '^LD_LIBRARY_PATH=' $ENVF || fallback "could not read sdvcam environment"

# The tile is a do-nothing tile read by btswitch-touch.sh, so no menu is open
# here; the frame that stays frozen while sdvcam restarts is the home screen
# (tile tap) or CarPlay (fallback). Never inject taps: during a fallback the
# screen is CarPlay. (fb0 can't blank it: the visible UI layer is a rotated DE buffer.)
T=$(cat /tmp/btswitch-touch.pid 2>/dev/null)
[ -n "$T" ] && kill -TERM -"$T" 2>/dev/null; rm -f /tmp/btswitch-touch.pid
kill -9 "$P"

# stop the old watcher and its logcat stream (the new one is started below)
W=$(cat /tmp/btswitch-watch.pid 2>/dev/null)
[ -n "$W" ] && kill "$W" 2>/dev/null
for l in $(pidof logcat); do
  [ "$(tr '\0' ' ' < /proc/$l/cmdline 2>/dev/null)" = "logcat -v time " ] && kill "$l" 2>/dev/null
done
rm -f /tmp/btswitch-watch.pid

# write the queued target into setting.lua (same code path as at boot)
sh /etc/init.d/S11btswitch apply
# flip the Wi-Fi gate now, before the hotspot comes back and the other phone rejoins
if [ -f $D/btswitch-gate.sh ]; then
  G=$(cat /tmp/btswitch-gate.pid 2>/dev/null)
  [ -n "$G" ] && kill "$G" 2>/dev/null; rm -f /tmp/btswitch-gate.pid
  sh $D/btswitch-gate.sh once
  setsid sh $D/btswitch-gate.sh </dev/null >/dev/null 2>&1 &
fi

killall hostapd 2>/dev/null; killall udhcpd 2>/dev/null
sleep 1
# New watcher BEFORE sdvcam (same order as at boot): a phone can connect within
# ~1 s of sdvcam starting, and a watcher started later would miss that event.
setsid sh $D/btswitch-watch.sh </dev/null >/dev/null 2>&1 &
cd /
# shellcheck disable=SC2046  # values contain no spaces; word splitting is intended
env -i $(cat $ENVF) /usr/bin/sdvcam </dev/null >/dev/null 2>&1 &
sleep 3
pidof sdvcam >/dev/null || fallback "sdvcam did not restart"
log "sdvcam restarted (pid $(pidof sdvcam))"
exit 0
