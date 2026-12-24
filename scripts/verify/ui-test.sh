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

log="$LOGS/ui-test-xcodebuild.log"
status=0
child_pid=""
tee_pid=""
fifo=""
signal_status=""
shell_cleanup_grace="${MARINER_UI_SHELL_CLEANUP_GRACE:-40}"
case "$shell_cleanup_grace" in
  ''|*[!0-9]*) shell_cleanup_grace=40 ;;
esac
if [ "$shell_cleanup_grace" -lt 1 ]; then
  shell_cleanup_grace=1
fi

forward_signal() {
  sig="$1"
  trap - INT TERM HUP
  if [ -z "$signal_status" ]; then
    signal_status=$((128 + sig))
  fi
  if [ -n "${child_pid:-}" ]; then
    case "$sig" in
      1) forward_signal_name=HUP ;;
      2) forward_signal_name=INT ;;
      15) forward_signal_name=TERM ;;
      *) forward_signal_name=TERM ;;
    esac
    kill -"$forward_signal_name" "$child_pid" 2>/dev/null || true
    steps=$((shell_cleanup_grace * 10))
    while kill -0 "$child_pid" 2>/dev/null; do
      state="$(ps -o stat= -p "$child_pid" 2>/dev/null | tr -d '[:space:]' || true)"
      case "$state" in
        Z*) break ;;
      esac
      if [ "$steps" -le 0 ]; then
        kill -KILL "$child_pid" 2>/dev/null || true
        break
      fi
      sleep 0.1
      steps=$((steps - 1))
    done
    wait "$child_pid" 2>/dev/null || true
    child_pid=""
  fi
}
trap 'forward_signal 2' INT
trap 'forward_signal 15' TERM
trap 'forward_signal 1' HUP

ensure_xcode

if [ -z "$signal_status" ]; then
  if [ -t 1 ]; then
    fifo="$(mktemp "${TMPDIR:-/tmp}/mariner-ui-log.XXXXXX")"
    rm -f "$fifo"
    mkfifo "$fifo"
    tee "$log" <"$fifo" &
    tee_pid=$!
    python3 scripts/verify/ui_fixture.py >"$fifo" 2>&1 &
    child_pid=$!
  else
    python3 scripts/verify/ui_fixture.py >"$log" 2>&1 &
    child_pid=$!
  fi
  if [ -n "${child_pid:-}" ]; then
    wait "$child_pid" || status=$?
  fi
  child_pid=""
  if [ -n "$tee_pid" ]; then
    steps=$((shell_cleanup_grace * 20))
    while kill -0 "$tee_pid" 2>/dev/null; do
      state="$(ps -o stat= -p "$tee_pid" 2>/dev/null | tr -d '[:space:]' || true)"
      case "$state" in
        Z*) break ;;
      esac
      if [ "$steps" -le 0 ]; then
        kill -KILL "$tee_pid" 2>/dev/null || true
        break
      fi
      sleep 0.05
      steps=$((steps - 1))
    done
    wait "$tee_pid" 2>/dev/null || true
    tee_pid=""
  fi
  if [ -n "$fifo" ]; then
    rm -f "$fifo"
    fifo=""
  fi
fi
if [ -n "$signal_status" ]; then
  status="$signal_status"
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
