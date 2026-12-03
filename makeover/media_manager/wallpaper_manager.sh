#!/bin/sh
# wallpaper_manager — apply user wallpapers from the SD card at boot.
#
# The firmware has an on-screen Wallpaper picker with 3 slots (bg0/bg1/bg2). This
# replaces those slot images with yours, so you pick among YOUR images on-screen.
# (Stock firmware ships that picker disabled; install-on-device.sh enables it.)
#
# Put JPEGs in <card>/carpuride_wallpapers/ — 1600x600, BASELINE, 4:4:4 (1x1 sampling).
# Other JPEG flavours (progressive, 4:2:0, ffmpeg's 1x2) silently render BLACK; the host
# GUI checks this for you.
#   1. Filename convention:  bg0.jpg  bg1.jpg  bg2.jpg   (the three picker slots)
#   2. Mapping file wallpapers.conf (overrides convention):
#        bg0 = sunset.jpg
#        bg1 = default        # "default" restores the stock wallpaper for that slot
#
# Run by /etc/init.d/S11media before sdvcam (SD_ROOT = where it mounted the card);
# changes persist in the overlay. After boot, Settings -> Wallpaper picks the slot.
#
# "default" restores from the read-only original under /squashfs, so no stock backups are
# kept in the tiny (512 KB) overlay. Paths overridable by env (for offline testing).
SD_ROOT="${SD_ROOT:-/mnt/extsd}"
SDDIR="${WM_SDDIR:-$SD_ROOT/carpuride_wallpapers}"
DEST="${WM_DEST:-/usr/share/minigui/res/images}"
STOCK="${WM_STOCK:-/squashfs/usr/share/minigui/res/images}"
SLOTS="bg0 bg1 bg2"
LOG="${WM_LOG:-/tmp/sound_manager.log}"

log() { echo "$*" >> "$LOG" 2>/dev/null || true; }
is_jpg() { case "$1" in *.jpg|*.jpeg|*.JPG|*.JPEG) return 0;; *) return 1;; esac; }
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

[ -d "$SDDIR" ] || exit 0          # no SD wallpaper folder -> leave current state
CONF="$SDDIR/wallpapers.conf"

for slot in $SLOTS; do
    sel=""
    if [ -f "$CONF" ]; then
        m=$(sed -n "/^[[:space:]]*$slot[[:space:]]*=/{s/^[[:space:]]*$slot[[:space:]]*=[[:space:]]*//p;q}" "$CONF" 2>/dev/null | tr -d '\r ')
        if [ "$m" = "default" ]; then sel="DEFAULT"
        elif [ -n "$m" ] && [ -f "$SDDIR/$m" ]; then sel="$SDDIR/$m"; fi
    fi
    [ -z "$sel" ] && [ -f "$SDDIR/$slot.jpg" ] && sel="$SDDIR/$slot.jpg"
    [ -z "$sel" ] && continue

    if [ "$sel" = "DEFAULT" ]; then
        restore "$slot.jpg" && log "$slot <- stock default"
    elif is_jpg "$sel"; then
        put "$sel" "$DEST/$slot.jpg" && log "$slot <- $sel"
    else
        log "$slot skipped (not a .jpg): $sel"
    fi
done
exit 0
