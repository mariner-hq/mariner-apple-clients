#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

clear_canonical_partition_report() {
  python3 -B scripts/verify/ui_fixture.py --clear-canonical-partition-report >/dev/null 2>&1
}
if ! clear_canonical_partition_report; then
  echo "ERROR: refused unsafe canonical partition report path" >&2
  exit 1
fi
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
  clear_canonical_partition_report || true
  if [ ! -t 1 ]; then
    tail -80 "$log" >&2
  fi
  echo "ERROR: ui-test failed (log: $log)" >&2
  exit 1
fi
warnings="$(grep -E ' warning: ' "$log" | grep -v 'AppIntents.framework' || true)"
if [ -n "$warnings" ]; then
  clear_canonical_partition_report || true
  echo "$warnings" >&2
  exit 1
fi
if [ -n "${MARINER_UI_PARTITION:-}" ]; then
  echo "OK - UI partition ${MARINER_UI_PARTITION} passed (CI aggregate verification required)"
else
  echo "OK - UI journeys passed"
fi
