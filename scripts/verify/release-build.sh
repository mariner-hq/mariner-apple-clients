#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedDataRelease"
log="$LOGS/release-build-xcodebuild.log"
mkdir -p "$LOGS"

if ! xcodebuild \
  -project Mariner.xcodeproj \
  -scheme Mariner \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build >"$log" 2>&1; then
  tail -80 "$log" >&2
  echo "ERROR: release-build failed (log: $log)" >&2
  exit 1
fi

warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  echo "$warnings" >&2
  echo "ERROR: compiler warnings are treated as failures in release-build" >&2
  exit 1
fi

grep -q '\*\* BUILD SUCCEEDED \*\*' "$log" || {
  tail -80 "$log" >&2
  echo "ERROR: release-build did not report BUILD SUCCEEDED" >&2
  exit 1
}
echo "OK - Release device build succeeded with no warnings"
