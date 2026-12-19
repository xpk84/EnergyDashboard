#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
out=${1:-AppIcon.icns}
work=$(mktemp -d "${TMPDIR:?}/energy-icon.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
set="$work/AppIcon.iconset"
mkdir "$set"
base="$work/AppIcon-1024.png"
qlmanage -t -s 1024 -o "$work" AppIcon.svg >/dev/null 2>&1
mv "$work/AppIcon.svg.png" "$base"
for spec in '16 icon_16x16.png' '32 icon_16x16@2x.png' '32 icon_32x32.png' '64 icon_32x32@2x.png' '128 icon_128x128.png' '256 icon_128x128@2x.png' '256 icon_256x256.png' '512 icon_256x256@2x.png' '512 icon_512x512.png' '1024 icon_512x512@2x.png'; do
  set -- $spec
  sips -z "$1" "$1" "$base" --out "$set/$2" >/dev/null
 done
iconutil -c icns "$set" -o "$out"
