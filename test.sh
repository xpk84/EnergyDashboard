#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
export TMPDIR="${TMPDIR:?}"
d=$(mktemp -d "$TMPDIR/battery-test.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
mkdir "$d/session"
xcrun swiftc -warnings-as-errors packaging/Startup.swift tests/StartupTest.swift -o "$d/startup"
mkdir "$d/consent"
"$d/startup" "$d/consent"
xcrun swiftc -warnings-as-errors -D TESTING \
  src/BatteryMonitor.swift src/HistoryRetention.swift src/LiveTelemetry.swift shared/TelemetryWire.swift src/LiveRuntime.swift \
  tests/main.swift -o "$d/tests"
"$d/tests" "$d/session"
xcrun swiftc -warnings-as-errors -D TESTING src/LiveTelemetry.swift tests/LiveTelemetryTest.swift -o "$d/live-tests"
"$d/live-tests"
bash tests/process-sampler-test.sh
bash tests/live-socket-test.sh
bash tests/live-runtime-test.sh
bash tests/handoff-test.sh
bash tests/tray-test.sh
