#!/bin/sh
# apply.sh — stage the CarPlay-appliance makeover edits into an extracted rootfs,
# before a SquashFS repack. Idempotent and reversible.
#
#   ./apply.sh  <rootfs_dir>          apply edits
#   ./apply.sh  <rootfs_dir> revert   restore originals / remove added files
#
# Config + asset only (Lua / WAV); does NOT touch sdvcam or any binary, and is
# independent of the adbd-over-TCP change. Apply onto the rootfs you intend to repack
# (ideally the one that already has ADB_TRANSPORT_PORT=5555).
#
# Backups live OUTSIDE the rootfs (in <rootfs>.makeover-backup) so the tree stays
# clean for repacking — no *.orig/*.added files get packed into the image.
set -eu
ROOT="${1:?usage: apply.sh <rootfs_dir> [revert]}"; ROOT="${ROOT%/}"
MODE="${2:-apply}"
SELFDIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
BK="$ROOT.makeover-backup"
D="$ROOT/usr/share/minigui/res/data"
AUDIO="$ROOT/usr/share/minigui/res/audio"
[ -d "$D" ] || { echo "ERROR: $D not found (is $ROOT an extracted rootfs?)"; exit 1; }

if [ "$MODE" = "revert" ]; then
    [ -d "$BK" ] || { echo "nothing to revert (no $BK)"; exit 0; }
    find "$BK" -type f ! -name '*.ADDED' | while IFS= read -r b; do
        r="${b#"$BK"/}"; cp "$b" "$ROOT/$r"; echo "reverted $r"; done
    find "$BK" -type f -name '*.ADDED' | while IFS= read -r m; do
        r="${m#"$BK"/}"; r="${r%.ADDED}"; rm -f "$ROOT/$r"; echo "removed added $r"; done
    rm -rf "$BK"; echo "reverted; removed $BK"; exit 0
fi

save_orig() {   # back up an existing file (once) before first edit
    r="${1#"$ROOT"/}"; b="$BK/$r"
    [ -e "$b" ] || [ -e "$b.ADDED" ] || { mkdir -p "$(dirname "$b")"; cp "$1" "$b"; }
}
mark_added() {  # record that a file is newly added (revert will delete it)
    r="${1#"$ROOT"/}"; mkdir -p "$(dirname "$BK/$r")"; : > "$BK/$r.ADDED"
}

# --- Edit 1: home screen = CarPlay appliance (hide Android Auto / Mirror / RTSP) ---
# sdvcam IGNORES `enable` (disproven on hw 2026-12-02): a tile shows iff its { ... }
# block is present, and tiles fill the grid in block order. So hidden tiles' blocks are
# REMOVED. In the repacked image this file becomes the /squashfs original that the
# on-device layout_manager rebuilds from, so these build-time hides persist and an SD
# carpuride_layout.conf can hide more on top (it can't bring these back).
save_orig "$D/launcher_view.lua"
python3 -I - "$D/launcher_view.lua" <<'PY'
import sys, re
p=sys.argv[1]; s=open(p).read()
hide={"ml_cast_mode_wireless_android_auto",
      "ml_cast_mode_wireless_mirror_super_link",
      "ml_cast_mode_wireless_rtspapp"}
gone=[]
def fix(m):
    nm=re.search(r'name\s*=\s*"([^"]*)"', m.group(0))
    if nm and nm.group(1) in hide:
        gone.append(nm.group(1)); return "\n"
    return m.group(0)
# a tile block: its own "{" line through its "}," line (blocks never nest)
out=re.sub(r'\n[ \t]*\{[ \t]*\n[^{}]*?\n[ \t]*\},?[ \t]*(?=\n)', fix, s)
if '"launcher_setting"' not in out:
    sys.exit("launcher_view.lua: result lost the Settings tile - refusing to write")
open(p,'w').write(out)
print("launcher_view.lua: removed %d tile(s): %s" % (len(gone), ", ".join(gone) or "none (already applied)"))
PY

# --- Edit 1b: enable Settings -> Wallpaper (ships disabled: enable = 0) ---
# Unlike launcher_view.lua, `enable` in setting_view.lua really gates the menu item; with
# it off there is no picker and the launcher background is black (verified on hw).
save_orig "$D/setting_view.lua"
sed -i.bak '/name = "wallpaper"/{n;s/enable = 0/enable = 1/;}' "$D/setting_view.lua"
rm -f "$D/setting_view.lua.bak"
echo "setting_view.lua: enabled Settings -> Wallpaper"

# --- Edit 2: mic tuning (stronger NS + a little gain) for mic + BT-mic profiles ---
save_orig "$D/voice3a_config.lua"
sed -i.bak -E 's/ns_level = 2,/ns_level = 3,/; s/agc_db = 3,/agc_db = 6,/' "$D/voice3a_config.lua"
rm -f "$D/voice3a_config.lua.bak"
echo "voice3a_config.lua: mic ns_level 2->3, agc_db 3->6 (mic + BT-mic)"

# --- Edit 3: raise record bitrate (stream_bitrate untouched) ---
save_orig "$D/dataflow_config.lua"
sed -i.bak -E 's/(^[[:space:]]*)bitrate = 4 \*/\1bitrate = 6 */; s/(^[[:space:]]*)bitrate = 8 \*/\1bitrate = 12 */' "$D/dataflow_config.lua"
rm -f "$D/dataflow_config.lua.bak"
echo "dataflow_config.lua: record bitrate 4M->6M (720P), 8M->12M (1080P / sub-chn)"

# --- Edit 4 (optional): custom sound effects from makeover/sounds/*.wav ---
# Match stock format: 16000 Hz / mono / 16-bit. Known names: startup/key/double_beep/
# voice_respond/cit.wav ; shutdown.wav is not shipped -> adding one gives a shutdown sound.
if [ -d "$SELFDIR/sounds" ]; then
    [ -d "$AUDIO" ] || mkdir -p "$AUDIO"
    for w in "$SELFDIR"/sounds/*.wav; do
        [ -e "$w" ] || continue
        base=$(basename "$w"); dst="$AUDIO/$base"
        python3 -I - "$w" <<'PY'
import sys,struct
d=open(sys.argv[1],'rb').read(64)
if d[:4]!=b'RIFF': print("  WARN: %s is not RIFF/WAV"%sys.argv[1]); raise SystemExit
ch=struct.unpack_from('<H',d,22)[0]; sr=struct.unpack_from('<I',d,24)[0]; bits=struct.unpack_from('<H',d,34)[0]
if (sr,ch,bits)!=(16000,1,16):
    print("  WARN: %s is %dHz/%dch/%dbit (stock is 16000/1/16)"%(sys.argv[1],sr,ch,bits))
PY
        if [ -f "$dst" ]; then save_orig "$dst"; else mark_added "$dst"; fi
        cp "$w" "$dst"; echo "sound: installed $base"
    done
fi

# --- Edit 5 (optional): on-device media managers (pick media from SD at boot) ---
# Installs the four manager scripts + an S11media init hook that rc.final runs BEFORE
# S12app launches the UI, copying user media from the SD card into the overlay:
# (S11media mounts the card read-only itself; paths below are relative to the card root)
#   /usr/bin/sound_manager.sh     <- carpuride_sounds/*.wav
#   /usr/bin/wallpaper_manager.sh <- carpuride_wallpapers/bg{0,1,2}.jpg
#   /usr/bin/icon_manager.sh      <- carpuride_icons/<tile>.png
#   /usr/bin/layout_manager.sh    <- carpuride_layout.conf (hide tiles)
# NOT /etc/tc_hook: that would make S12app skip its own sdvcam launch (see docs/15).
if [ -d "$SELFDIR/media_manager" ]; then
    mkdir -p "$ROOT/usr/bin" "$ROOT/etc/init.d"
    for s in sound_manager wallpaper_manager icon_manager layout_manager; do
        [ -f "$SELFDIR/media_manager/$s.sh" ] || continue
        mark_added "$ROOT/usr/bin/$s.sh"
        cp "$SELFDIR/media_manager/$s.sh" "$ROOT/usr/bin/$s.sh"
        chmod 0755 "$ROOT/usr/bin/$s.sh"
        echo "media_manager: installed /usr/bin/$s.sh"
    done
    mark_added "$ROOT/etc/init.d/S11media"
    cp "$SELFDIR/media_manager/S11media" "$ROOT/etc/init.d/S11media"
    chmod 0755 "$ROOT/etc/init.d/S11media"
    echo "media_manager: installed /etc/init.d/S11media boot hook"
fi

echo "done. backups in $BK ; run './apply.sh $ROOT revert' to undo."
