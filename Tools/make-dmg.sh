#!/bin/bash
# Build a standalone installer. Pass --no-build to package an existing release build.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
case "${1:-}" in
  "") (cd swift && ./build.sh) ;;
  --no-build) ;;
  *) echo "Usage: $0 [--no-build]" >&2; exit 2 ;;
esac
codesign --verify --deep --strict "swift/build/Encore.app"
TOOLS=.build/dmgtools
[ -x "$TOOLS/bin/dmgbuild" ] || { python3 -m venv "$TOOLS" && "$TOOLS/bin/pip" install -q dmgbuild; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swift Tools/makedmgbackground.swift "$WORK/bg.png" 1
swift Tools/makedmgbackground.swift "$WORK/bg@2x.png" 2
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/bg.tiff" >/dev/null
cat > "$WORK/settings.py" <<PY
files = ["swift/build/Encore.app", "Tools/Opening Help.txt"]
symlinks = {"Applications": "/Applications"}
background = "$WORK/bg.tiff"
window_rect = ((200, 200), (640, 472))
icon_size = 112
text_size = 13
icon_locations = {"Encore.app": (170, 146), "Applications": (470, 146), "Opening Help.txt": (518, 341)}
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
format = "UDZO"
PY
"$TOOLS/bin/dmgbuild" -s "$WORK/settings.py" "Encore" "$WORK/Encore.dmg"
hdiutil verify "$WORK/Encore.dmg" >/dev/null
mv -f "$WORK/Encore.dmg" dist/Encore.dmg
echo "==> done: dist/Encore.dmg"
