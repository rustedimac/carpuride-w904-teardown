#!/bin/sh
# layout_manager — show/hide home-screen tiles from the SD card at boot.
#
# HOW TILES ACTUALLY WORK (verified on hw, 2026-12-02): sdvcam IGNORES the `enable` field
# in launcher_view.lua. A tile is shown iff its { ... } block is PRESENT, and tiles fill
# the grid in block ORDER. (Grid geometry is hard-coded in sdvcam.) So to hide a tile we
# drop its whole block.
#
# Directives come from <card>/carpuride_layout.conf, friendly names, one per line:
#     android_auto = hide      # drop the tile
#     airplay      = show      # keep it (same as omitting the line)
#
# Each run regenerates launcher_view.lua from the PRISTINE stock file under /squashfs
# (never from the current file), so removing a "hide" line brings the tile back, and no
# baseline copy needs to live in the overlay.
#
# IMPORTANT: if there is NO carpuride_layout.conf on the card, this does nothing — a
# hand-made launcher_view.lua (e.g. a custom spacer layout) is left alone. Putting a conf
# on the card means "this card owns the layout" and replaces any hand-made one.
#
# Settings is PROTECTED and can never be hidden (it's the only way back into the menus).
#
# Does nothing while the phone switch (makeover/phone_switch) is installed: it owns the
# home layout, and its touch reader taps a fixed screen area (/data/btswitch/tile.conf).
# Rebuilding from stock would drop its "Switch to ..." tile and put a different tile
# under that area, so tapping that tile would switch phones. Uninstall phone_switch first.
# Run by /etc/init.d/S11media before sdvcam (SD_ROOT = where it mounted the card).
# Paths overridable by env (for offline testing).
SD_ROOT="${SD_ROOT:-/mnt/extsd}"
CONF="${LM_CONF:-$SD_ROOT/carpuride_layout.conf}"
DEST="${LM_DEST:-/usr/share/minigui/res/data/launcher_view.lua}"
BASE="${LM_BASE:-/squashfs/usr/share/minigui/res/data/launcher_view.lua}"
MARK="${LM_MARK:-/usr/share/minigui/res/data/.layout_managed}"   # tells uninstall we own it
BTSWITCH_TILE="${LM_BTSWITCH_TILE:-/data/btswitch/tile.conf}"     # phone_switch's tap area
LOG="${LM_LOG:-/tmp/sound_manager.log}"
PROTECT="launcher_setting"     # never hide this tile's name
# friendly name : the launcher_view.lua "name" value
MAP="carplay:ml_cast_mode_wireless_carplay airplay:ml_cast_mode_wireless_airplay \
android_auto:ml_cast_mode_wireless_android_auto mirror:ml_cast_mode_wireless_mirror_super_link \
wifi_video:ml_cast_mode_wireless_rtspapp audio_output:launcher_audio_output \
playback:launcher_playback settings:launcher_setting"

log() { echo "$*" >> "$LOG" 2>/dev/null || true; }

[ -f "$CONF" ] || exit 0           # no layout config on the card -> leave layout alone
if [ -f "$BTSWITCH_TILE" ]; then   # phone_switch owns the layout (see header)
    log "layout: skipped - phone_switch is installed ($BTSWITCH_TILE); uninstall phone_switch first to use carpuride_layout.conf"
    exit 0
fi
[ -f "$BASE" ] || { log "layout: no stock launcher_view.lua at $BASE"; exit 0; }

# friendly directives -> space-padded list of raw names to drop
HIDE=" "
for pair in $MAP; do
    fr="${pair%%:*}"; raw="${pair#*:}"
    v=$(sed -n "/^[[:space:]]*$fr[[:space:]]*=/{s/^[[:space:]]*$fr[[:space:]]*=[[:space:]]*//p;q}" "$CONF" 2>/dev/null | tr -d '\r ')
    [ "$v" = hide ] || continue
    [ "$raw" = "$PROTECT" ] && { log "layout: refused to hide settings"; continue; }
    HIDE="$HIDE$raw "
done

# Copy BASE, buffering each tile block (a line that is just "{" through its closing "},")
# and printing it only if its name isn't in HIDE. Everything else passes through as is.
tmp="$DEST.lmtmp"
awk -v hide="$HIDE" '
    !inb && /^[ \t]*\{[ \t]*$/ { inb = 1; buf = $0 "\n"; nm = ""; next }
    inb {
        buf = buf $0 "\n"
        if (match($0, /name[ \t]*=[ \t]*"[^"]*"/)) {
            nm = substr($0, RSTART, RLENGTH); sub(/^[^"]*"/, "", nm); sub(/"$/, "", nm)
        }
        if ($0 ~ /^[ \t]*\},?[ \t]*$/) {
            inb = 0
            if (index(hide, " " nm " ") == 0) printf "%s", buf
        }
        next
    }
    { print }
' "$BASE" > "$tmp" 2>/dev/null || { rm -f "$tmp"; log "layout: awk failed"; exit 0; }

# sanity: the PROTECTED tile must survive, or we refuse to install the result
grep -q "\"$PROTECT\"" "$tmp" || { rm -f "$tmp"; log "layout: result lost settings tile - aborted"; exit 0; }

if [ -f "$DEST" ] && [ "$(md5sum < "$tmp")" = "$(md5sum < "$DEST")" ]; then
    rm -f "$tmp"                    # already applied -> no flash write
else
    mv "$tmp" "$DEST" 2>/dev/null && log "layout applied (hidden:$HIDE)" || { rm -f "$tmp"; log "layout: write failed"; }
fi
[ -f "$MARK" ] || : > "$MARK" 2>/dev/null
exit 0
