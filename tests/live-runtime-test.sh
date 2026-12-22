#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export TMPDIR="${TMPDIR:?}"
d=$(mktemp -d "$TMPDIR/live-runtime-test.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT

sources=(
  src/BatteryMonitor.swift
  src/HistoryRetention.swift
  src/LiveTelemetry.swift
  shared/TelemetryWire.swift
)
flags=()
if [[ -f src/LiveRuntime.swift ]]; then
  sources+=(src/LiveRuntime.swift)
  flags+=(-D LIVE_RUNTIME_IMPLEMENTED)
fi
xcrun swiftc -warnings-as-errors "${flags[@]}" \
  "${sources[@]}" tests/LiveRuntimeTest.swift -o "$d/live-runtime-tests"
"$d/live-runtime-tests"

for pattern in \
  'LiveRuntime(buffer:' \
  'ProcessSampler.live()' \
  '.energy-live.sock' \
  'pageProvider: liveRuntime.page' \
  'LiveRuntime.cadenceNanoseconds' \
  'liveRuntime.sleep' \
  'liveRuntime.wake' \
  'liveRuntime.tick'
do
  if ! grep -Fq "$pattern" src/main.swift; then
    echo "FAIL: main runtime wiring is missing: $pattern"
    exit 1
  fi
done
echo "PASS: main wires the live runtime, cadence, sleep/wake, and caller-directory socket"

for source in \
  src/ProcessSensors.c \
  src/LiveTelemetry.swift \
  src/ProcessSampler.swift \
  src/LiveRuntime.swift \
  shared/Localization.swift \
  shared/TelemetryWire.swift \
  src/LiveSocket.swift
do
  if ! grep -Fq "$source" packaging/build.sh; then
    echo "FAIL: production build omits $source"
    exit 1
  fi
done
echo "PASS: production build lists every live C and Swift source"

xcrun clang -O2 -Wall -Werror -target arm64-apple-macosx14.0 \
  -c src/Sensors.c -o "$d/Sensors.o"
xcrun clang -O2 -Wall -Wextra -Werror -target arm64-apple-macosx14.0 \
  -c src/ProcessSensors.c -o "$d/ProcessSensors.o"
printf '#include "%s/src/Sensors.h"\n#include "%s/src/ProcessSensors.h"\n' "$PWD" "$PWD" \
  > "$d/AgentBridge.h"
xcrun swiftc -warnings-as-errors -target arm64-apple-macosx14.0 \
  -import-objc-header "$d/AgentBridge.h" \
  src/BatteryMonitor.swift src/HistoryRetention.swift src/LiveTelemetry.swift src/ProcessSampler.swift src/LiveRuntime.swift \
  shared/Localization.swift shared/TelemetryWire.swift src/LiveSocket.swift src/main.swift \
  "$d/Sensors.o" "$d/ProcessSensors.o" -licucore -o "$d/battery-monitor"
"$d/battery-monitor" --probe >/dev/null
echo "PASS: production candidate builds and its probe runs from scratch"
