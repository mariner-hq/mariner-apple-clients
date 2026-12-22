#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedDataMacTests"
log="$LOGS/macos-test-xcodebuild.log"
mkdir -p "$LOGS"

# Hosted accessibility assertions and interactions require an unlocked macOS
# GUI session. Fail fast instead of silently omitting accessibility evidence.
session_state="$(
  xcrun swift -e 'import CoreGraphics
import Foundation
let session = CGSessionCopyCurrentDictionary() as? [String: Any]
if session == nil {
    print("unknown")
} else if (session?["CGSSessionScreenIsLocked"] as? Bool) == true {
    print("locked")
} else {
    print("unlocked")
}' 2>/dev/null || true
)"
case "$session_state" in
  locked)
    echo "ERROR: macos-test requires an unlocked macOS GUI session for hosted accessibility evidence." >&2
    echo "ERROR: The screen is locked; unlock it and rerun. Bitmap captures alone do not prove controls or interactions." >&2
    exit 1
    ;;
  unlocked)
    ;;
  *)
    echo "WARNING: unable to read macOS GUI session lock state; hosted tests still require accessibility evidence." >&2
    ;;
esac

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
