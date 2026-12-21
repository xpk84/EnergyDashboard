#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=$1
shift
viewer="$app/Contents/Helpers/Dashboard.app"
bash dashboard/check.sh "$viewer"
agent="$app/Contents/MacOS/EnergyDashboardAgent"
plist="$app/Contents/Info.plist"
plutil -lint "$plist"
[[ $(plutil -extract CFBundleExecutable raw "$plist") == EnergyDashboardAgent ]]
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == ru.devxops.energy-dashboard ]]
[[ $(plutil -extract LSUIElement raw "$plist") == true && -x "$agent" ]]
[[ ! -e "$app/Contents/Library" && ! -e "$app/Contents/MacOS/EnergyDashboard" ]]
for key in CFBundleVersion CFBundleShortVersionString; do
  [[ $(plutil -extract "$key" raw "$plist") == "$(plutil -extract "$key" raw "$viewer/Contents/Info.plist")" ]]
done
cmp "$app/Contents/Resources/AppIcon.icns" "$viewer/Contents/Resources/AppIcon.icns"
for bin in "$agent" "$viewer/Contents/MacOS/EnergyDashboard"; do
  for target in "$@"; do lipo "$bin" -verify_arch "$target"; done
  slices=($(lipo -archs "$bin")); [[ ${#slices[@]} == $# ]]
  codesign --verify --strict --all-architectures "$bin"
done
codesign --verify --deep --strict --all-architectures "$app"
volume=$(dirname "$app")
[[ $(readlink "$volume/Applications") == /Applications ]]
python3 - "$volume" <<'PY'
from pathlib import Path
from ds_store import DSStore
import sys
volume = Path(sys.argv[1])
with DSStore.open(str(volume / '.DS_Store'), 'r') as store:
    assert tuple(store['Applications']['Iloc']) == (492, 174)
    assert tuple(store['Energy Dashboard.app']['Iloc']) == (168, 174)
    assert store['.']['icvp']['backgroundImageAlias']
assert any(p.is_file() for p in volume.glob('.background*'))
print('PASS: Finder background, icon positions and Applications link')
PY
