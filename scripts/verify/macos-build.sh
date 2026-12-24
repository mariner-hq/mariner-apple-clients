#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

macos_test_derived() {
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    printf '%s\n' "$ROOT/.build/DerivedDataMacTests"
  else
    printf '%s\n' "$HOME/Library/Developer/Xcode/DerivedData/MarinerMacTests-$(printf '%s' "$ROOT" | shasum -a 256 | cut -c1-16)"
  fi
}

shared=0
run_id=""
if shared_plan_enabled mac-debug; then
  require_shared_run_id
  run_id="${MARINER_VERIFY_RUN_ID:-}"
  shared=1
fi

if [ "$shared" = 1 ]; then
  # Shared with macos-test in the same scheduler run. This is the existing
  # hosted-test path: outside protected checkout folders locally and in-tree
  # under GitHub Actions for artifact collection.
  derived="$(macos_test_derived)"
  receipt="$(gate_receipt_path "$derived" macos-build)"
  mkdir -p "$derived"
  rm -f "$receipt" "$receipt.tmp"
else
  derived="$ROOT/.build/DerivedDataMac"
  receipt=""
fi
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

if [ "$shared" = 1 ]; then
  write_gate_receipt "$receipt" macos-build "$run_id"
fi
echo "OK - macOS Debug app built ad hoc signed with sandbox and network client entitlement, no warnings"
