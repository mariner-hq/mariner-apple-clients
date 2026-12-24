#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

shared=0
run_id=""
if shared_plan_enabled ios-debug-sim; then
  require_shared_run_id
  run_id="${MARINER_VERIFY_RUN_ID:-}"
  shared=1
fi

if [ "$shared" = 1 ]; then
  # Shared with ios-test in the same scheduler run. The test derived data path
  # keeps the CI xcresult location unchanged.
  derived="$ROOT/.build/DerivedDataTests"
  receipt="$(gate_receipt_path "$derived" ios-build)"
  mkdir -p "$derived"
  rm -f "$receipt" "$receipt.tmp"
else
  derived="$ROOT/.build/DerivedData"
  receipt=""
fi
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

if [ "$shared" = 1 ]; then
  write_gate_receipt "$receipt" ios-build "$run_id"
fi
echo "OK - iOS simulator build succeeded with no warnings"
