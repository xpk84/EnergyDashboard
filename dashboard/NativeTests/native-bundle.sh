#!/bin/bash
set -eu
app=${1:?bundle}
exe="$app/Contents/MacOS/EnergyDashboard"
linked=$(otool -L "$exe")
if [[ "$linked" == *WebKit* || "$linked" == *JavaScriptCore* || -e "$app/Contents/Resources/index.html" ]]; then
  echo 'FAIL: browser runtime in native dashboard'; exit 1
fi
[[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") = 0.7.2 ]]
[[ $(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist") = 72 ]]
echo 'PASS: native 0.7.2 bundle'