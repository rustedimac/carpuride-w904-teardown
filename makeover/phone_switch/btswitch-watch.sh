#!/bin/sh
# btswitch-watch.sh -- on-device watcher for the W904 two-phone switch.
#
# Follows sdvcam's log (logcat) and reacts to three events:
#   TAP        the "Switch phone" home tile was opened  -> switch to the other phone
#   FAILED     the reconnect target failed twice        -> fall back to the other phone
#   CONNECTED  a phone connected over Bluetooth         -> disarm fallback for this boot
# A switch = write the new target to $D/next, sync, reboot. S11btswitch applies it to
# /data/setting.lua before sdvcam starts (sdvcam reads the target once, ~0.8 s in).
#
# Busybox 1.27 constraints: no head/sort/uniq/which/command; awk/sed/date are fine.

D=/data/btswitch
CONF=$D/btswitch.conf
S=/data/setting.lua
LOG=/tmp/btswitch.log
PIDF=/tmp/btswitch-watch.pid

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> $LOG; }

SDCONF=/mnt/extsd/carpuride_phones.conf   # optional, user-editable on the card
LIST=/data/bluetooth_sink_device_list.lua

[ -f "$CONF" ] || { log "no $CONF, exiting"; exit 0; }
. "$CONF"   # our own file in /data: PHONE_A, PHONE_B, AUTO_FALLBACK
: "${AUTO_FALLBACK:=1}"
# Why this boot happened (written by S11btswitch, RAM only): tile|fallback|"".
# Never fall back twice in a row -> at most one extra reboot in an empty car.
BOOT_REASON=$(cat /tmp/btswitch.bootreason 2>/dev/null)

is_addr() { case "$1" in ??:??:??:??:??:??) case "$1" in *[!0-9A-Fa-f:]*) return 1 ;; esac; return 0 ;; esac; return 1; }

# "AA:BB:CC:DD:EE:FF" or a tail like "EE:FF". Both are checked against the paired
# list and must match exactly one paired phone; prints that phone's address as
# saved there. Anything else prints nothing: a target missing from the paired
# list can get its pairing removed on the next switch (doc 23 §3).
resolve() {
  case "$1" in ??:??|??:??:??:??:??:??) ;; *) return ;; esac
  case "$1" in *[!0-9A-Fa-f:]*) return ;; esac
  # awk, not sort/grep -c: the unit's busybox has no sort. A phone listed twice
  # (any case) counts once; the match is on the end, so a tail or the full address.
  sed -n -E 's/.*device[0-9]+_mac.*"([0-9A-Fa-f:]{17})".*/\1/p' $LIST 2>/dev/null |
    awk -v k="$1" 'BEGIN { k = toupper(k) }
      { u = toupper($0) }
      substr(u, length(u) - length(k) + 1) == k && !seen[u]++ { n++; r = $0 }
      END { if (n == 1) print r }'
}

# SD-card config is PARSED, never sourced: this runs as root and anyone can
# insert a card. Valid values are persisted to $CONF so they survive card removal.
sd_value() { sed -n -E "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"?([0-9A-Fa-f:]+)\"?.*/\1/p" "$SDCONF" | sed -n 1p; }
# Display names: quoted, reduced to [A-Za-z0-9 '._-], max 18 chars -- safe both
# to source from $CONF and to put into the tile caption (XML) with sed.
sd_name()  { sed -n -E "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"([^\"]*)\".*/\1/p" "$SDCONF" | sed -n 1p | tr -cd "A-Za-z0-9 '._-" | cut -c1-18; }
load_sd_conf() {
  [ -f "$SDCONF" ] || return
  a=$(resolve "$(sd_value PHONE_A)"); b=$(resolve "$(sd_value PHONE_B)")
  fb=$(sed -n -E 's/^[[:space:]]*AUTO_FALLBACK[[:space:]]*=[[:space:]]*"?([01])"?.*/\1/p' "$SDCONF" | sed -n 1p)
  if ! is_addr "$a" || ! is_addr "$b" || [ "$a" = "$b" ]; then
    log "ignoring $SDCONF: PHONE_A/PHONE_B missing, malformed, not paired, or equal"; return
  fi
  [ -n "$fb" ] || fb=$AUTO_FALLBACK
  na=$(sd_name NAME_A); nb=$(sd_name NAME_B)
  [ -n "$na" ] || na=$NAME_A; [ -n "$nb" ] || nb=$NAME_B   # card names only override
  if [ "$a" != "$PHONE_A" ] || [ "$b" != "$PHONE_B" ] || [ "$fb" != "$AUTO_FALLBACK" ] ||
     [ "$na" != "$NAME_A" ] || [ "$nb" != "$NAME_B" ]; then
    PHONE_A=$a; PHONE_B=$b; AUTO_FALLBACK=$fb; NAME_A=$na; NAME_B=$nb
    printf 'PHONE_A="%s"\nPHONE_B="%s"\nAUTO_FALLBACK=%s\nNAME_A="%s"\nNAME_B="%s"\n' \
      "$a" "$b" "$fb" "$na" "$nb" > "$CONF.new" &&
      mv "$CONF.new" "$CONF" && sync
    log "config updated from SD card (A=...$(tail2 "$a") B=...$(tail2 "$b") fallback=$fb)"
  fi
}

if ! is_addr "$PHONE_A" || ! is_addr "$PHONE_B"; then
  log "bad PHONE_A/PHONE_B in $CONF, exiting"; exit 0
fi

# single instance
if [ -f $PIDF ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then exit 0; fi
echo $$ > $PIDF

current() { grep '"bluetooth_sink_remote_address"' $S | sed -E 's/.*= "([^"]*)".*/\1/'; }
tail2()   { echo "${1#??:??:??:??:}"; }   # last two octets, for logs

other() {
  if [ "$(current)" = "$PHONE_A" ]; then echo "$PHONE_B"; else echo "$PHONE_A"; fi
}

switch_to() {   # $1 = address, $2 = reason (tile|fallback)
  echo "$1 $2" > $D/next
  sync
  if [ -f $D/btswitch-fast.sh ]; then   # restart sdvcam only (~11 s)
    log "switch ($2): ...$(tail2 "$(current)") -> ...$(tail2 "$1"); fast restart"
    setsid sh $D/btswitch-fast.sh </dev/null >/dev/null 2>&1 &
  else                                  # full reboot (~40 s); S11btswitch applies $D/next
    log "switch ($2): ...$(tail2 "$(current)") -> ...$(tail2 "$1"); rebooting"
    reboot
  fi
  exit 0
}

# Learn which Wi-Fi MAC belongs to which phone (iPhones use a private Wi-Fi MAC,
# unrelated to the Bluetooth address): the first station that joins the hotspot
# within 20 s of the target's Bluetooth connect is the target. A MAC already
# linked to a *different* phone is never re-assigned, so a phone that rejoins the
# hotspot by itself cannot get mislearned. Used by btswitch-gate.sh.
MAP=$D/wifimap
learn() {   # $1 = BT address, $2 = Wi-Fi MAC
  case "$2" in ??:??:??:??:??:??) ;; *) return ;; esac
  grep -qix "$1 $2" $MAP 2>/dev/null && return
  if grep -qi " $2\$" $MAP 2>/dev/null; then
    log "Wi-Fi address already belongs to another phone; not re-learning"; return
  fi
  { grep -vi "^$1 " $MAP 2>/dev/null; echo "$1 $2"; } > $MAP.new && mv $MAP.new $MAP && sync
  log "learned Wi-Fi address of ...$(tail2 "$1")"
}
learn_until=0

connected=0
# logcat replays its whole ring buffer on start: skip the lines already there.
# (A line count rather than a timestamp: no dependence on the RTC being right.)
SKIP=$(logcat -v time -d 2>/dev/null | wc -l)
log "watcher up (target ...$(tail2 "$(current)"), fallback=$AUTO_FALLBACK, boot=${BOOT_REASON:-normal}, skip=$SKIP)"

logcat -v time 2>/dev/null | awk -v skip="$SKIP" '
  NR <= skip                                        { next }
  /AudioOutputPanel\.cpp Show/                      { print "TAP";       fflush(); next }
  /btswitch.*TILE_TAP/                              { print "TAP";       fflush(); next }
  /LauncherPanel\.cpp Show/                         { print "HOME";      fflush(); next }
  /StatusBarPanel\.cpp Show/                        { next }
  /Panel\.cpp Show/                                 { print "AWAY";      fflush(); next }
  /IPCBTSLINK_CMD_MANAGER_CONNECTED name:/          { print "CONNECTED"; fflush(); next }
  /MSG_BLUETOOTH_SETTING_CONNECT_FAILED count=[1-9]/ { print "FAILED";    fflush(); next }
  /LYLINK_LINK_ESTABLISH/                           { print "CARPLAY";   fflush(); next }
  /AP-STA-CONNECTED / { s = $0; sub(/.*AP-STA-CONNECTED /, "", s); split(s, a, " ")
                        print "STA " a[1]; fflush(); next }
' | while read -r ev; do
  case "$ev" in
    HOME)   # home screen up: listen for taps on the tile (never during CarPlay)
      [ -f $D/btswitch-touch.sh ] && setsid sh $D/btswitch-touch.sh </dev/null >/dev/null 2>&1 & ;;
    AWAY)   # any other panel (CarPlay, Settings, ...): stop listening
      T=$(cat /tmp/btswitch-touch.pid 2>/dev/null)
      # whole process group (reader + its blocked dd); busybox kill rejects "--"
      [ -n "$T" ] && kill -TERM -"$T" 2>/dev/null; rm -f /tmp/btswitch-touch.pid ;;
    STA\ *)
      if [ "$(date +%s)" -le "$learn_until" ]; then
        learn "$(current)" "${ev#STA }"; learn_until=0
      fi ;;
    TAP)
      load_sd_conf
      switch_to "$(other)" "tile" ;;
    CONNECTED)
      if [ $connected -eq 0 ]; then
        log "phone connected; fallback disarmed for this boot"
        learn_until=$(( $(date +%s) + 20 ))
      fi
      connected=1 ;;
    CARPLAY)
      # An iPhone that remembers the hotspot can start CarPlay over Wi-Fi with no
      # Bluetooth connect at all (seen after a reboot). A running session must
      # never be torn down by the fallback, so this disarms it too.
      [ $connected -eq 0 ] && log "CarPlay up; fallback disarmed for this boot"
      connected=1 ;;
    FAILED)
      [ $connected -eq 0 ] || continue
      load_sd_conf
      [ "$AUTO_FALLBACK" = 1 ] || continue
      if [ "$BOOT_REASON" = fallback ]; then
        log "target failed twice, but this boot already was a fallback; staying put"
        continue
      fi
      switch_to "$(other)" "fallback" ;;
  esac
done

log "logcat stream ended"
rm -f $PIDF
