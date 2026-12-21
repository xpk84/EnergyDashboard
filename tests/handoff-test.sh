#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export TMPDIR="${TMPDIR:?}"
d=$(mktemp -d "$TMPDIR/handoff-test.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
xcrun swiftc -warnings-as-errors -D TESTING \
  src/LiveTelemetry.swift shared/TelemetryWire.swift tests/handoffRestoreTest.swift \
  -o "$d/handoff-tests"
"$d/handoff-tests" absent
"$d/handoff-tests" happy
"$d/handoff-tests" invalid
"$d/handoff-tests" matrix
"$d/handoff-tests" timeout
