#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export TMPDIR="${TMPDIR:?}"
d=$(mktemp -d "$TMPDIR/live-socket-test.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
xcrun swiftc -warnings-as-errors \
  src/LiveTelemetry.swift shared/TelemetryWire.swift src/LiveSocket.swift tests/LiveSocketTest.swift \
  -o "$d/live-socket-tests"
"$d/live-socket-tests" "$@"
