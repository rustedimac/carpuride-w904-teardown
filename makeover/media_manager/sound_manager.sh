#!/bin/sh
# sound_manager — apply user-selected sound effects from the SD card at boot.
#
# Put WAVs (16000 Hz / mono / 16-bit PCM, to match stock) in:
#     <card>/carpuride_sounds/
# Two ways to select:
#   1. Filename convention — name the file after the event:
#        startup.wav  key.wav  double_beep.wav  voice_respond.wav  cit.wav  shutdown.wav
#      (shutdown.wav is not a stock sound; adding one gives the unit a shutdown sound.)
#   2. Mapping file <card>/carpuride_sounds/sounds.conf (overrides convention):
#        startup = my_chime.wav
#        key     = click.wav
#        shutdown = default      # "default" restores stock (or removes a non-stock sound)
#
# Run by /etc/init.d/S11media before sdvcam, which sets SD_ROOT to wherever it mounted
# the card. Changes persist in the overlay, so the card needn't stay inserted.
#
# "default" restores from the read-only original under /squashfs, so no stock backups are
# kept in the tiny (512 KB) overlay. Paths overridable by env (for offline testing).
SD_ROOT="${SD_ROOT:-/mnt/extsd}"
SDDIR="${SM_SDDIR:-$SD_ROOT/carpuride_sounds}"
DEST="${SM_DEST:-/usr/share/minigui/res/audio}"
STOCK="${SM_STOCK:-/squashfs/usr/share/minigui/res/audio}"
EVENTS="startup key double_beep voice_respond cit shutdown"
LOG="${SM_LOG:-/tmp/sound_manager.log}"

log() { echo "$*" >> "$LOG" 2>/dev/null || true; }
# NOTE: this firmware's busybox has NO `head`/`od` applet, so read the RIFF magic with
# shell builtins only. `read` grabs bytes up to the first 0x0A; a WAV always starts
# "RIFF", so a RIFF* glob is a dependency-free format check (extension as a fallback).
is_wav() {
    IFS= read -r _m < "$1" 2>/dev/null || true
    case "$_m" in RIFF*) return 0;; esac
    case "$1" in *.wav|*.WAV) return 0;; esac
    return 1
}
# --- shared helpers (same in sound/wallpaper/icon managers) ---
same() { [ -f "$2" ] && [ "$(md5sum < "$1")" = "$(md5sum < "$2")" ]; }
# put SRC DST: 0 = written, 1 = already identical (no flash write), 2 = failed.
# Writes a temp file then renames, so a full overlay can never leave DST truncated.
put() {
    same "$1" "$2" && return 1
    if cp "$1" "$2.new" 2>/dev/null && mv "$2.new" "$2" 2>/dev/null; then return 0; fi
    rm -f "$2.new" 2>/dev/null
    log "FAILED writing $2 (overlay full?) - left unchanged"; return 2
}
# restore NAME: back to the stock original; a file with no stock original is removed.
restore() {
    if [ -f "$STOCK/$1" ]; then put "$STOCK/$1" "$DEST/$1"
    elif [ -f "$DEST/$1" ]; then rm -f "$DEST/$1"
    else return 1; fi
}

[ -d "$SDDIR" ] || exit 0          # no SD sound folder -> leave current state untouched
CONF="$SDDIR/sounds.conf"

for ev in $EVENTS; do
    sel=""
    if [ -f "$CONF" ]; then
        m=$(sed -n "/^[[:space:]]*$ev[[:space:]]*=/{s/^[[:space:]]*$ev[[:space:]]*=[[:space:]]*//p;q}" "$CONF" 2>/dev/null | tr -d '\r ')
        if [ "$m" = "default" ]; then sel="DEFAULT"
        elif [ -n "$m" ] && [ -f "$SDDIR/$m" ]; then sel="$SDDIR/$m"; fi
    fi
    [ -z "$sel" ] && [ -f "$SDDIR/$ev.wav" ] && sel="$SDDIR/$ev.wav"
    [ -z "$sel" ] && continue       # nothing selected for this event -> leave as is

    if [ "$sel" = "DEFAULT" ]; then
        restore "$ev.wav" && log "$ev <- stock default"
    elif is_wav "$sel"; then
        put "$sel" "$DEST/$ev.wav" && log "$ev <- $sel"
    else
        log "$ev skipped (not a WAV): $sel"
    fi
done
exit 0
