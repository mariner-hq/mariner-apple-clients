#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

log="$LOGS/ui-test-xcodebuild.log"
if ! python3 scripts/verify/ui_fixture.py >"$log" 2>&1; then
  tail -80 "$log" >&2
  echo "ERROR: ui-test failed (log: $log)" >&2
  exit 1
fi
warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  echo "$warnings" >&2
  exit 1
fi
echo "OK - viewer session, RTL navigation and accessibility audits passed"
