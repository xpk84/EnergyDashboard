#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
out=${1:?absolute path to new output folder}
[[ $out == /* ]] || exit 64
mkdir "$out"
work=$(mktemp -d "${TMPDIR:?}/ed.XXXXXXXX")
mount="$work/mounted"
mounted=false
cleanup() {
  if $mounted; then hdiutil detach "$mount" || return 1; fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir "$mount"
bash dashboard/make-icon.sh "$work/AppIcon.icns"
version=$(plutil -extract CFBundleShortVersionString raw dashboard/Info.plist)
python3 -c 'import dmgbuild, ds_store'
install_instruction=$(swift - localization/en.lproj/Localizable.strings <<'SWIFT'
import Foundation
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
print(plist["dmg.installInstruction"]!)
SWIFT
)
swift - "$work/background.png" "$version" "$install_instruction" <<'SWIFT'
import AppKit
let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 660, pixelsHigh: 352,
  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
  bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
let rect = NSRect(x: 0, y: 0, width: 660, height: 352)
NSGradient(colors: [NSColor(srgbRed: 0.09, green: 0.21, blue: 0.29, alpha: 1),
  NSColor(srgbRed: 0.06, green: 0.10, blue: 0.15, alpha: 1),
  NSColor(srgbRed: 0.07, green: 0.17, blue: 0.18, alpha: 1)])!.draw(in: rect, angle: -12)
func label(_ str: String, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight) {
  let text = NSAttributedString(string: str, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
    .foregroundColor: NSColor(white: weight == .bold ? 1 : 0.84, alpha: 1)])
  text.draw(at: NSPoint(x: (660 - text.size().width)/2, y: y))
}
label("Energy Dashboard", 290, 26, .bold)
label(CommandLine.arguments[3], 264, 15, .regular)
label("\(CommandLine.arguments[2])   ·   macOS 14+", 23, 13, .medium)
func line(_ points: [(CGFloat,CGFloat)], _ width: CGFloat, _ alpha: CGFloat) {
  let path = NSBezierPath()
  path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round
  for (i,p) in points.enumerated() {
    let point = NSPoint(x: p.0, y: p.1)
    if i == 0 { path.move(to: point) } else { path.line(to: point) }
  }
  NSColor(srgbRed: 0.33, green: 0.87, blue: 0.70, alpha: alpha).setStroke(); path.stroke()
}
line([(290,178),(370,178)],4,1); line([(354,194),(370,178),(354,162)],4,1)
line([(0,24),(70,24),(93,52),(112,10),(130,32),(200,32)],2,0.38)
line([(460,32),(525,32),(550,54),(570,11),(587,30),(660,30)],2,0.38)
try canvas.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT
for arch in arm64 x86_64; do
  stage="$work/$arch"
  mkdir "$stage"
xcrun clang -O2 -Wall -Werror -target ${arch}-apple-macosx14.0 -c src/Sensors.c -o "$stage/Sensors.o"
xcrun clang -O2 -Wall -Wextra -Werror -target ${arch}-apple-macosx14.0 \
  -c src/ProcessSensors.c -o "$stage/ProcessSensors.o"
printf '#include "%s/src/Sensors.h"\n#include "%s/src/ProcessSensors.h"\n' "$PWD" "$PWD" \
  > "$stage/AgentBridge.h"
xcrun swiftc -O -warnings-as-errors -target ${arch}-apple-macosx14.0 \
  -import-objc-header "$stage/AgentBridge.h" \
  src/BatteryMonitor.swift src/HistoryRetention.swift src/LiveTelemetry.swift src/ProcessSampler.swift src/LiveRuntime.swift \
  shared/Localization.swift shared/TelemetryWire.swift src/LiveSocket.swift -D DISTRIBUTION packaging/{Storage,Startup}.swift src/main.swift \
  "$stage/Sensors.o" "$stage/ProcessSensors.o" -licucore -o "$stage/battery-monitor"
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx14.0" -warnings-as-errors shared/Localization.swift shared/TelemetryWire.swift src/HistoryRetention.swift packaging/{Storage,Startup}.swift dashboard/{Feed,LiveFeed,ApplicationMemory,Preferences,Dashboard,main}.swift dashboard/Native/*.swift -licucore -o "$stage/EnergyDashboard"
done
for flavor in arm64 x86_64 universal; do
  folder="$work/image-$flavor"
  app="$folder/Energy Dashboard.app"
  c="$app/Contents"
  viewer="$c/Helpers/Dashboard.app"
  for contents in "$c" "$viewer/Contents"; do
    mkdir -p "$contents/"{MacOS,Resources}
    cp dashboard/Info.plist "$contents/"
    cp "$work/AppIcon.icns" "$contents/Resources/"
    python3 packaging/copy-localizations.py localization "$contents/Resources" "$contents/Info.plist"
  done
  plutil -replace CFBundleExecutable -string EnergyDashboard "$viewer/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string ru.devxops.energy-dashboard.viewer "$viewer/Contents/Info.plist"
  suffix=-$flavor
  targets=("$flavor")
  if [[ $flavor == universal ]]; then targets=(arm64 x86_64); suffix=''; fi
  for exe in EnergyDashboard battery-monitor; do
    binary="$viewer/Contents/MacOS/EnergyDashboard"
    if [[ $exe == battery-monitor ]]; then binary="$c/MacOS/EnergyDashboardAgent"; fi
    inputs=()
    for arch in "${targets[@]}"; do inputs+=("$work/$arch/$exe"); done
    lipo -create "${inputs[@]}" -output "$binary"
    chmod 755 "$binary"
  done
  chmod -R go+rX "$app"
  codesign --force -s - --timestamp=none "$viewer"
  codesign --force -s - --timestamp=none "$app"
  dmg="$out/EnergyDashboard-$version$suffix.dmg"
  python3 - "$app" "$work/background.png" "$dmg" <<'PY'
import sys, dmgbuild
app, background, output = sys.argv[1:]
dmgbuild.build_dmg(output, 'Energy Dashboard', settings={
    'files': [app], 'symlinks': {'Applications': '/Applications'},
    'format': 'UDZO', 'filesystem': 'HFS+', 'background': background,
    'window_rect': ((160, 160), (660, 352)), 'icon_size': 112, 'text_size': 13,
    'icon_locations': {'Energy Dashboard.app': (168, 174), 'Applications': (492, 174)},
    'show_toolbar': False, 'show_status_bar': False, 'show_pathbar': False,
    'show_sidebar': False, 'default_view': 'icon-view', 'arrange_by': None,
})
PY
  hdiutil verify -quiet "$dmg"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
  mounted=true
  [[ $(readlink "$mount/Applications") == /Applications ]]
  bash packaging/check.sh "$mount/Energy Dashboard.app" "${targets[@]}"
  hdiutil detach -quiet "$mount"
  mounted=false
done
(cd "$out" && shasum -a 256 ./*.dmg > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
