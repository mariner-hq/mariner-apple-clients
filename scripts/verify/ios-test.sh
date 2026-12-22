#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedDataTests"
log="$LOGS/ios-test-xcodebuild.log"
mkdir -p "$LOGS"

simulator_id="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
for runtime, devices in data.get("devices", {}).items():
    for device in devices:
        if device.get("isAvailable") and "iPhone" in device.get("name", ""):
            print(device["udid"])
            raise SystemExit(0)
raise SystemExit(1)
')" || {
  echo "ERROR: no available iPhone simulator found" >&2
  exit 1
}

if ! xcodebuild \
  -project Mariner.xcodeproj \
  -scheme Mariner \
  -destination "platform=iOS Simulator,id=${simulator_id}" \
  -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO \
  test >"$log" 2>&1; then
  tail -100 "$log" >&2
  echo "ERROR: ios-test failed (log: $log)" >&2
  exit 1
fi

warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  echo "$warnings" >&2
  echo "ERROR: compiler warnings are treated as failures in ios-test" >&2
  exit 1
fi

grep -q '\*\* TEST SUCCEEDED \*\*' "$log" || {
  tail -100 "$log" >&2
  echo "ERROR: ios-test did not report TEST SUCCEEDED" >&2
  exit 1
}

require_swift_testing_summary "$log" "ios-test"
echo "OK - iOS app tests passed with no warnings"
