#!/bin/bash
# Packs Kite.app into a disk image whose window shows the app, an arrow and the Applications
# folder on Kite's own background.
#
#   scripts/make-dmg.sh path/to/Kite.app [output.dmg]
#
# Sign the app first: the image carries it as it is. The layout is written with dmgbuild
# (installed into a private folder on first use), so Finder is never scripted and this runs
# the same on a Mac and on a build machine. Change the look in scripts/dmg/.
set -euo pipefail

APP="${1:?usage: scripts/make-dmg.sh path/to/Kite.app [output.dmg]}"
[ -d "$APP" ] || { echo "No app at $APP" >&2; exit 1; }
NAME="$(basename "$APP" .app)"
OUT="${2:-$NAME.dmg}"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# One file holding the 1x and 2x pictures, so the window is sharp on every display.
tiffutil -cathidpicheck "$HERE/dmg/background.png" "$HERE/dmg/background@2x.png" \
  -out "$WORK/background.tiff" >/dev/null

TOOLS="${DMG_TOOLS:-$HOME/Library/Caches/kite-dmg-tools.noindex}"
if [ ! -x "$TOOLS/bin/dmgbuild" ]; then
  python3 -m venv "$TOOLS"
  "$TOOLS/bin/pip" install --quiet --disable-pip-version-check 'dmgbuild>=1.6,<2'
fi

ICON="$APP/Contents/Resources/AppIcon.icns"
DEFINES=(-D "app=$APP" -D "background=$WORK/background.tiff")
[ -f "$ICON" ] && DEFINES+=(-D "icon=$ICON")

rm -f "$OUT"
"$TOOLS/bin/dmgbuild" -s "$HERE/dmg/settings.py" "${DEFINES[@]}" "$NAME" "$OUT"
echo "$OUT"
