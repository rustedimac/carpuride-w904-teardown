#!/bin/sh
# btswitch-gate.sh -- Wi-Fi gate: only the selected phone may start CarPlay.
#
# Wireless CarPlay = Bluetooth "introduction" + a session over the unit's Wi-Fi.
# An iPhone that remembers the hotspot rejoins it on its own and can win the
# CarPlay session over Wi-Fi before the selected phone finishes its Bluetooth
# step (seen live after a fast switch: both phones on Wi-Fi, CarPlay on the wrong one).
#
# Each second: map Wi-Fi MACs on wlan0 (/proc/net/arp) to paired phones via
# $D/wifimap ("BT_ADDR WIFI_MAC", learned by btswitch-watch.sh), and install a
# reject route for the IP of every *known* phone that is not the current target.
# The unit then cannot answer that phone, so it cannot start CarPlay. Unknown
# devices are never blocked. The target is re-read every pass, so a switch flips
# the gate without restarting anything.
#
# Usage: btswitch-gate.sh         loop (single instance; started by S11btswitch)
#        btswitch-gate.sh once    one pass (btswitch-fast.sh stops the loop first so
#                                 passes never overlap, then restarts it)
#        btswitch-gate.sh clear   remove all reject routes it installed
# No iptables/ip/hostapd_cli on this firmware; busybox `route ... reject` works.

D=/data/btswitch
MAP=$D/wifimap
S=/data/setting.lua
PIDF=/tmp/btswitch-gate.pid
LOG=/tmp/btswitch.log
log() { echo "$(date '+%m-%d %H:%M:%S') gate: $*" >> $LOG; }
target() { grep '"bluetooth_sink_remote_address"' $S | sed -E 's/.*= "([^"]*)".*/\1/'; }

# IP -> Wi-Fi MAC memory (RAM). The hotspot restart in a fast switch flushes the
# kernel ARP table, so a phone would look "gone" -- and get unblocked -- for the
# seconds it takes to rejoin; in that window it could grab CarPlay (seen live).
# udhcpd hands each phone the same IP again, so remember complete ARP entries and
# keep blocking by the remembered owner. A complete ARP entry for a new owner
# overwrites the memory, so a reassigned IP is unblocked on the next pass.
IPMAC=/tmp/btswitch.ipmac
remember() {
  [ -f $IPMAC ] || : > $IPMAC
  # FILENAME, not FNR==NR: the memory file starts empty, and then FNR==NR would
  # also be true for /proc/net/arp.
  awk 'FILENAME == ARGV[1] { if (NF == 2) m[$1] = $2; next }
       FNR > 1 && $6 == "wlan0" && $3 != "0x0" { m[$1] = tolower($4) }
       END { for (i in m) print i, m[i] }' $IPMAC /proc/net/arp > $IPMAC.new &&
    mv $IPMAC.new $IPMAC
}

# IPs whose (remembered) owner is a known phone other than the target.
blocked_ips() {
  [ -f $MAP ] || return
  remember
  awk -v t="$(target)" '
    FILENAME == ARGV[1] { if ($2 != "" && toupper($1) != toupper(t)) bad[tolower($2)] = 1; next }
    ($2 in bad) { print $1 }
  ' $MAP $IPMAC
}

# Reject routes on the hotspot subnet are all ours (stock firmware adds none).
# Read from the kernel every pass -- no state file, so passes can't disagree.
current_blocks() { route -n | awk '$4 ~ /^!/ && $1 ~ /^192\.168\.43\./ { print $1 }'; }

gate() {
  want=" $(blocked_ips | tr '\n' ' ') "
  have=" $(current_blocks | tr '\n' ' ') "
  for ip in $have; do
    case "$want" in *" $ip "*) ;; *)
      route del -host "$ip" reject 2>/dev/null && log "unblocked $ip" ;;
    esac
  done
  for ip in $want; do
    case "$have" in *" $ip "*) ;; *)
      route add -host "$ip" reject 2>/dev/null && log "blocked $ip (not the selected phone)" ;;
    esac
  done
}

case "$1" in
  once)  gate; exit 0 ;;
  clear) for ip in $(current_blocks); do route del -host "$ip" reject 2>/dev/null; done; exit 0 ;;
esac

if [ -f $PIDF ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then exit 0; fi
echo $$ > $PIDF
while :; do gate; sleep 1; done
