#!/bin/bash
set -eu
app=${1:?app path}
fail(){ printf 'FAIL: %s\n' "$1"; exit 1; }
[[ -x "$app/Contents/MacOS/EnergyDashboard" ]] || fail 'missing application'
plutil -lint "$app/Contents/Info.plist"
[[ $(plutil -extract LSUIElement raw "$app/Contents/Info.plist") = true ]] || fail 'not a menu bar app'
[[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") = ru.devxops.energy-dashboard.viewer ]] || fail 'wrong identifier'
[[ $(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist") = EnergyDashboard ]] || fail 'wrong viewer executable'
[[ $(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist") = AppIcon ]] || fail 'wrong icon declaration'
[[ -s "$app/Contents/Resources/AppIcon.icns" ]] || fail 'missing application icon'
iconset=$(mktemp -d "${TMPDIR:?}/energy-icon-check.XXXXXXXX")/AppIcon.iconset
trap 'rm -rf "${iconset%/*}"' EXIT
iconutil -c iconset "$app/Contents/Resources/AppIcon.icns" -o "$iconset"
[[ $(find "$iconset" -type f | wc -l | tr -d ' ') = 10 ]] || fail 'incomplete application icon'
codesign --verify --strict "$app"
bash "$(dirname "$0")/NativeTests/native-bundle.sh" "$app"
file "$app/Contents/MacOS/EnergyDashboard"
