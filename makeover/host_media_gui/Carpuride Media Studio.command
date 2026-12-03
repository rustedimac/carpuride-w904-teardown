#!/bin/bash
# Double-click this file in Finder to launch Carpuride Media Studio.
# It finds Python 3, then runs the app, which asks you to pick your SD card.
cd "$(dirname "$0")" || exit 1
PY=""
for cand in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
    if command -v "$cand" >/dev/null 2>&1; then PY="$(command -v "$cand")"; break; fi
done
if [ -z "$PY" ]; then
    osascript -e 'display alert "Python 3 not found" message "Install Python 3 from python.org, then double-click this again."' >/dev/null 2>&1
    echo "Python 3 not found. Install from https://www.python.org/downloads/ and retry."
    exit 1
fi
exec "$PY" -I "$PWD/carpuride_media_gui.py"
