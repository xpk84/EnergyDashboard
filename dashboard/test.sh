#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work=$(mktemp -d "${TMPDIR:?}/battery-check.XXXXXXXX")
mkdir "$work/data" "$work/fixtures"
swift dashboard/NativeTests/Fixtures.swift "$work/fixtures"
compile(){ xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0 -warnings-as-errors "$@"; }
compile -D TESTING dashboard/{Feed,FeedTest}.swift -o "$work/ft"
(cd "$work" && ./ft "$work/data")
compile shared/TelemetryWire.swift src/{LiveTelemetry,LiveSocket}.swift dashboard/{LiveFeed,LiveFeedTest}.swift -o "$work/lft"
(cd "$work" && ./lft)
native=(shared/TelemetryWire.swift src/HistoryRetention.swift packaging/Startup.swift dashboard/{Feed,LiveFeed,ApplicationMemory,Preferences,Dashboard}.swift dashboard/Native/*.swift)
compile -D DASHBOARD_TEST "${native[@]}" dashboard/MenuTest.swift -o "$work/mt"
(cd "$work" && ./mt -ApplePersistenceIgnoreState YES)
printf 'Scratch: %s\n' "$work"
for suite in Charts Live Archive; do
  compile -O -D DASHBOARD_TEST "${native[@]}" dashboard/NativeTests/{LiveFixture,"${suite}Test"}.swift -o "$work/$suite"
  (cd "$work" && "./$suite" "$work/$suite.png" -ApplePersistenceIgnoreState YES)
done
compile -O -D DASHBOARD_TEST "${native[@]}" dashboard/NativeTests/{LiveFixture,Acceptance}.swift -o "$work/acceptance"
(cd "$work" && ./acceptance --visual -ApplePersistenceIgnoreState YES && ./acceptance --full -ApplePersistenceIgnoreState YES)