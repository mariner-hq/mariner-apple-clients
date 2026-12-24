#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

log="$LOGS/ui-test-xcodebuild.log"
status=0
child_pid=""
forward_signal() {
  if [ -n "${child_pid:-}" ]; then
    kill -TERM "$child_pid" 2>/dev/null || true
    wait "$child_pid" 2>/dev/null || true
  fi
}
trap forward_signal INT TERM HUP
if [ -t 1 ]; then
  python3 scripts/verify/ui_fixture.py 2>&1 | tee "$log" || status=$?
else
  python3 scripts/verify/ui_fixture.py >"$log" 2>&1 &
  child_pid=$!
  wait "$child_pid" || status=$?
  child_pid=""
fi
if [ "$status" -ne 0 ]; then
  if [ ! -t 1 ]; then
    tail -80 "$log" >&2
  fi
  echo "ERROR: ui-test failed (log: $log)" >&2
  exit 1
fi
warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  if [ -n "${MARINER_UI_PARTITION_REPORT:-}" ] && [ -f "$MARINER_UI_PARTITION_REPORT" ]; then
    rm -f -- "$MARINER_UI_PARTITION_REPORT"
  fi
  echo "$warnings" >&2
  exit 1
fi
if [ -n "${MARINER_UI_PARTITION:-}" ]; then
  echo "OK - UI partition ${MARINER_UI_PARTITION} passed (CI aggregate verification required)"
else
  echo "OK - UI journeys passed"
fi
