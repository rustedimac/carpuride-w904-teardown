#!/bin/sh
# icon_manager — apply user home-screen tile icons from the SD card at boot.
#
# Each home tile is a single 120x120 PNG in res/images named launcher_<x>.png (no
# normal/pressed variants). This swaps them from files you drop on the SD card, using
# friendly names so you don't have to know the vendor's filenames (one of which has a
# typo, "outout").
#
# Put 120x120 PNGs (transparent background recommended) in <card>/carpuride_icons/:
#   carplay.png  airplay.png  audio_output.png  playback.png  settings.png
#   android_auto.png  mirror.png  wifi_video.png
# Or map in icons.conf:
#   carplay = my_carplay.png
#   settings = default        # "default" restores the stock icon
#
# Run by /etc/init.d/S11media before sdvcam (SD_ROOT = where it mounted the card);
# changes persist in the overlay.
#
# "default" restores from the read-only original under /squashfs, so no stock backups are
# kept in the tiny (512 KB) overlay. Paths overridable by env (for offline testing).
SD_ROOT="${SD_ROOT:-/mnt/extsd}"
SDDIR="${IM_SDDIR:-$SD_ROOT/carpuride_icons}"
DEST="${IM_DEST:-/usr/share/minigui/res/images}"
STOCK="${IM_STOCK:-/squashfs/usr/share/minigui/res/images}"
LOG="${IM_LOG:-/tmp/sound_manager.log}"
# friendly name : actual res/images base name (preserves the vendor "outout" typo)
ICONS="carplay:launcher_carplay airplay:launcher_airplay audio_output:launcher_audio_outout \
playback:launcher_playback settings:launcher_settings android_auto:launcher_auto \
mirror:launcher_mirrorlink wifi_video:launcher_wifi_video"

log() { echo "$*" >> "$LOG" 2>/dev/null || true; }
is_png() { case "$1" in *.png|*.PNG) return 0;; *) return 1;; esac; }
# --- shared helpers (same in sound/wallpaper/icon managers) ---
same() { [ -f "$2" ] && [ "$(md5sum < "$1")" = "$(md5sum < "$2")" ]; }
put() {
    same "$1" "$2" && return 1
    if cp "$1" "$2.new" 2>/dev/null && mv "$2.new" "$2" 2>/dev/null; then return 0; fi
    rm -f "$2.new" 2>/dev/null
    log "FAILED writing $2 (overlay full?) - left unchanged"; return 2
}
restore() {
    if [ -f "$STOCK/$1" ]; then put "$STOCK/$1" "$DEST/$1"
    elif [ -f "$DEST/$1" ]; then rm -f "$DEST/$1"
    else return 1; fi
}

[ -d "$SDDIR" ] || exit 0          # no SD icon folder -> leave current state
CONF="$SDDIR/icons.conf"

for pair in $ICONS; do
    fr="${pair%%:*}"; act="${pair#*:}"
    sel=""
    if [ -f "$CONF" ]; then
        m=$(sed -n "/^[[:space:]]*$fr[[:space:]]*=/{s/^[[:space:]]*$fr[[:space:]]*=[[:space:]]*//p;q}" "$CONF" 2>/dev/null | tr -d '\r ')
        if [ "$m" = "default" ]; then sel="DEFAULT"
        elif [ -n "$m" ] && [ -f "$SDDIR/$m" ]; then sel="$SDDIR/$m"; fi
    fi
    [ -z "$sel" ] && [ -f "$SDDIR/$fr.png" ] && sel="$SDDIR/$fr.png"
    [ -z "$sel" ] && continue

    if [ "$sel" = "DEFAULT" ]; then
        restore "$act.png" && log "$fr <- stock default"
    elif is_png "$sel"; then
        put "$sel" "$DEST/$act.png" && log "$fr ($act) <- $sel"
    else
        log "$fr skipped (not a .png): $sel"
    fi
done
exit 0
