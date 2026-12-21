#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedDataMacTests"
log="$LOGS/macos-test-xcodebuild.log"
mkdir -p "$LOGS"

if ! xcodebuild \
  -project Mariner.xcodeproj \
  -scheme MarinerMac \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived" \
  test >"$log" 2>&1; then
  tail -100 "$log" >&2
  echo "ERROR: macos-test failed (log: $log)" >&2
  exit 1
fi

warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  echo "$warnings" >&2
  echo "ERROR: compiler warnings are treated as failures in macos-test" >&2
  exit 1
fi

grep -q '\*\* TEST SUCCEEDED \*\*' "$log" || {
  tail -100 "$log" >&2
  echo "ERROR: macos-test did not report TEST SUCCEEDED" >&2
  exit 1
}

if ! grep -Eq 'Test run with [1-9][0-9]* tests? .* passed' "$log"; then
  tail -100 "$log" >&2
  echo "ERROR: macos-test did not run any hosted Swift Testing tests" >&2
  exit 1
fi
echo "OK - macOS hosted Swift Testing suite passed with no warnings"
