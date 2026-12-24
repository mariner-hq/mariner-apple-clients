#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

# Keep the ad hoc host outside protected checkout folders. A Desktop access
# prompt can block XCTest before it connects. CI collects the in-tree bundle.
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  derived="$ROOT/.build/DerivedDataMacTests"
else
  derived="$HOME/Library/Developer/Xcode/DerivedData/MarinerMacTests-$(printf '%s' "$ROOT" | shasum -a 256 | cut -c1-16)"
fi
log="$LOGS/macos-test-xcodebuild.log"
mkdir -p "$LOGS"

joint_shared=0
if shared_plan_enabled mac-debug; then
  require_shared_run_id
  run_id="${MARINER_VERIFY_RUN_ID:-}"
  joint_shared=1
fi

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

if [ "$joint_shared" = 1 ]; then
  receipt="$(gate_receipt_path "$derived" macos-build)"
  if ! require_gate_receipt "$receipt" macos-build "$run_id" macos-test "$derived"; then
    exit 1
  fi
fi

echo "Hosted test DerivedData: $derived"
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

require_swift_testing_summary "$log" "macos-test"
echo "OK - macOS hosted Swift Testing suite passed with no warnings"
