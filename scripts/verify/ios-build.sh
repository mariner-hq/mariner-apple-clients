#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedData"
log="$LOGS/ios-build-xcodebuild.log"
mkdir -p "$LOGS"

if ! xcodebuild \
  -project Mariner.xcodeproj \
  -scheme Mariner \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO \
  build >"$log" 2>&1; then
  tail -80 "$log" >&2
  echo "ERROR: ios-build failed (log: $log)" >&2
  exit 1
fi

warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  echo "$warnings" >&2
  echo "ERROR: compiler warnings are treated as failures in ios-build" >&2
  exit 1
fi

grep -q '\*\* BUILD SUCCEEDED \*\*' "$log" || {
  tail -80 "$log" >&2
  echo "ERROR: ios-build did not report BUILD SUCCEEDED" >&2
  exit 1
}
echo "OK - iOS simulator build succeeded with no warnings"
