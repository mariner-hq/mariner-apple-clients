#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

derived="$ROOT/.build/DerivedDataMac"
log="$LOGS/macos-build-xcodebuild.log"
mkdir -p "$LOGS"

if ! xcodebuild \
  -project Mariner.xcodeproj \
  -scheme MarinerMac \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived" \
  build >"$log" 2>&1; then
  tail -80 "$log" >&2
  echo "ERROR: macos-build failed (log: $log)" >&2
  exit 1
fi

warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  echo "$warnings" >&2
  echo "ERROR: compiler warnings are treated as failures in macos-build" >&2
  exit 1
fi

grep -q '\*\* BUILD SUCCEEDED \*\*' "$log" || {
  tail -80 "$log" >&2
  echo "ERROR: macos-build did not report BUILD SUCCEEDED" >&2
  exit 1
}

app="$derived/Build/Products/Debug/MarinerMac.app"
executable="$app/Contents/MacOS/MarinerMac"
if [ ! -x "$executable" ]; then
  echo "ERROR: macos-build did not produce a runnable MarinerMac.app executable: $executable" >&2
  exit 1
fi

signature_log="$LOGS/macos-build-codesign.log"
if ! codesign --verify --strict --verbose=2 "$app" >"$signature_log" 2>&1; then
  cat "$signature_log" >&2
  echo "ERROR: MarinerMac.app code signature is not valid" >&2
  exit 1
fi
codesign -dv --verbose=4 "$app" >"$signature_log" 2>&1 || {
  cat "$signature_log" >&2
  echo "ERROR: could not inspect MarinerMac.app code signature" >&2
  exit 1
}
if ! grep -q '^Signature=adhoc$' "$signature_log"; then
  cat "$signature_log" >&2
  echo "ERROR: MarinerMac.app must be ad hoc signed for local development" >&2
  exit 1
fi
if ! grep -q '^TeamIdentifier=not set$' "$signature_log"; then
  cat "$signature_log" >&2
  echo "ERROR: MarinerMac.app must not embed a development team" >&2
  exit 1
fi

entitlements="$LOGS/macos-build-entitlements.plist"
codesign -d --entitlements - --xml "$app" >"$entitlements" 2>/dev/null || {
  echo "ERROR: could not read MarinerMac.app entitlements" >&2
  exit 1
}
python3 - "$entitlements" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as handle:
    entitlements = plistlib.load(handle)
for key in ("com.apple.security.app-sandbox", "com.apple.security.network.client"):
    if entitlements.get(key) is not True:
        print(f"ERROR: MarinerMac.app is missing entitlement {key}", file=sys.stderr)
        raise SystemExit(1)
PY

echo "OK - macOS Debug app built ad hoc signed with sandbox and network client entitlement, no warnings"
