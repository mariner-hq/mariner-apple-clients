#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedDataTests"
log="$LOGS/ios-test-xcodebuild.log"
mkdir -p "$LOGS"

if shared_plan_enabled ios-debug-sim; then
  require_shared_run_id
  run_id="${MARINER_VERIFY_RUN_ID:-}"
  receipt="$(gate_receipt_path "$derived" ios-build)"
  if ! require_gate_receipt "$receipt" ios-build "$run_id" ios-test "$derived"; then
    exit 1
  fi
fi

target="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
runtimes = sorted(
    (r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS ")),
    key=lambda r: tuple(map(int, r["version"].split("."))), reverse=True
)
for runtime in runtimes:
    for device in runtime["supportedDeviceTypes"]:
        if device["productFamily"] == "iPhone":
            print(device["identifier"], runtime["identifier"])
            sys.exit(0)
sys.exit(1)
')" || {
  echo "ERROR: no available iPhone simulator found" >&2
  exit 1
}
read -r device_type runtime_id <<< "$target"
simulator_id="$(xcrun simctl create 'Mariner Unit Tests' "$device_type" "$runtime_id")"
boot_pid=""
cleanup_resources() {
  local cleanup_status=0
  if [ -n "${boot_pid:-}" ]; then
    # wait is safe after the boot helper exits; never signal a possibly
    # recycled PID.
    wait "$boot_pid" 2>/dev/null || true
  fi
  if ! xcrun simctl delete "$simulator_id"; then
    echo "ERROR: could not delete disposable simulator $simulator_id" >&2
    cleanup_status=1
  fi
  return "$cleanup_status"
}
cleanup_on_exit() {
  local status=$?
  trap - EXIT
  if ! cleanup_resources; then
    status=1
  fi
  exit "$status"
}
trap cleanup_on_exit EXIT

# Start booting the disposable simulator while xcodebuild compiles. If the
# pre-boot fails, xcodebuild still boots the destination itself.
xcrun simctl boot "$simulator_id" >"$LOGS/ios-test-simctl-boot.log" 2>&1 &
boot_pid=$!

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
trap - EXIT
if ! cleanup_resources; then
  exit 1
fi
echo "OK - iOS app tests passed with no warnings"
