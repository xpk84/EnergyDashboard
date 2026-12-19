#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export TMPDIR="${TMPDIR:?}"
d=$(mktemp -d "$TMPDIR/process-sampler-test.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT

xcrun clang -target arm64-apple-macos14.0 -std=c11 -Wall -Wextra -Werror \
  -c src/ProcessSensors.c -o "$d/ProcessSensors.o"
xcrun swiftc -warnings-as-errors -target arm64-apple-macosx14.0 \
  -import-objc-header src/ProcessSensors.h \
  src/LiveTelemetry.swift src/ProcessSampler.swift tests/ProcessSamplerTest.swift \
  "$d/ProcessSensors.o" -o "$d/process-sampler-tests"
"$d/process-sampler-tests" "$@"

if grep -En \
  'proc_pidpath|proc_regionfilename|KERN_PROCARGS|sysctl|posix_spawn|popen|getenv|environ' \
  src/ProcessSensors.c src/ProcessSampler.swift; then
  echo "FAIL: process sampler contains a forbidden command-line, environment, or path API"
  exit 1
fi
echo "PASS: process sampler contains no command-line, environment, or full-path API"
