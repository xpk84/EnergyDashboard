#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=$1
shift
bash dashboard/check.sh "$app"
agent="$app/Contents/MacOS/EnergyAgent"
plist="$app/Contents/Library/LaunchAgents/ru.devxops.energy-dashboard.agent.plist"
plutil -lint "$plist"
[[ $(plutil -extract BundleProgram raw "$plist") == Contents/MacOS/EnergyAgent ]]
[[ $(plutil -extract Label raw "$plist") == ru.devxops.energy-dashboard.agent ]]
for bin in "$agent" "$app/Contents/MacOS/EnergyDashboard"; do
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
