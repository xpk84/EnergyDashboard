#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export TMPDIR="${TMPDIR:?}"

source_check() {
  python3 - src/main.swift <<'PY'
from pathlib import Path
import re, sys
s = Path(sys.argv[1]).read_text()
checks = [
    ('final class AgentTray', 'native agent tray implementation'),
    ('NSStatusBar.system.statusItem', 'native NSStatusItem'),
    ('setActivationPolicy(.accessory)', 'accessory activation policy'),
    ('systemSymbolName: "bolt.circle"', 'energy icon'),
    ('L10n.text("tray.openDashboard")', 'localized dashboard menu action'),
    ('L10n.text("common.settings")', 'localized settings menu action'),
    ('ru.devxops.energy-dashboard.openSettings', 'settings distributed notification'),
    ('["--settings"]', 'new settings launch argument'),
    ('if serviceMode', 'service-only tray gate'),
    ('RunLoop.main.perform(inModes: [.common])', 'menu-tracking-safe UI refresh'),
]
for needle, label in checks:
    if needle not in s:
        print(f'FAIL: missing {label}')
        raise SystemExit(1)

sample = re.search(r'@Sendable func sampleLiveTelemetry\(\) \{(.*?)\n\}', s, re.S)
if not sample:
    print('FAIL: missing live telemetry sampler')
    raise SystemExit(1)
body = sample.group(1)
if body.count('Reading(properties())') != 1 or body.count('temperatures()') != 1:
    print('FAIL: tray must reuse one existing reading and temperature sample')
    raise SystemExit(1)
if 'tray?.update(reading:' not in body:
    print('FAIL: existing ten-second sample does not refresh tray')
    raise SystemExit(1)
if 'DispatchSource.makeTimerSource(queue: liveSamplingQueue)' not in s:
    print('FAIL: telemetry sampling can still be blocked by menu tracking')
    raise SystemExit(1)
if re.search(r'serviceMode\s*=.*--watch', s):
    print('FAIL: --watch must not enable the tray')
    raise SystemExit(1)
print('PASS: tray source contract')
PY
}

[[ ${1:-all} != source ]] || { source_check; exit 0; }
source_check

d=$(mktemp -d "$TMPDIR/tray-test.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
arch=$(uname -m)
xcrun clang -O2 -Wall -Werror -target "$arch-apple-macos14.0" -c src/Sensors.c -o "$d/Sensors.o"
xcrun clang -O2 -Wall -Wextra -Werror -target "$arch-apple-macos14.0" \
  -c src/ProcessSensors.c -o "$d/ProcessSensors.o"
printf '#include "%s/src/Sensors.h"\n#include "%s/src/ProcessSensors.h"\n' "$PWD" "$PWD" > "$d/AgentBridge.h"
xcrun swiftc -swift-version 5 -warnings-as-errors -target "$arch-apple-macosx14.0" \
  -D DISTRIBUTION -D TRAY_TESTING -import-objc-header "$d/AgentBridge.h" \
  shared/Localization.swift \
  src/BatteryMonitor.swift src/HistoryRetention.swift src/LiveTelemetry.swift src/ProcessSampler.swift \
  src/LiveRuntime.swift shared/TelemetryWire.swift src/LiveSocket.swift src/main.swift \
  packaging/Startup.swift tests/tray-harness.swift "$d/Sensors.o" "$d/ProcessSensors.o" -licucore -o "$d/tray-tests"
"$d/tray-tests" --tray-test

echo 'PASS: tray fixture tests'
