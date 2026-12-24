#!/usr/bin/env bash
# Shared helpers for scripts/verify/*. Source, don't execute.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

LOGS="$ROOT/.build/verify-logs"
mkdir -p "$LOGS"

# Use Xcode's toolchain even when xcode-select still points at CommandLineTools:
# Swift Testing and xcodebuild both require the full Xcode developer directory.
ensure_xcode() {
  if xcodebuild -version >/dev/null 2>&1; then
    return 0
  fi
  if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
  if ! xcodebuild -version >/dev/null 2>&1; then
    echo "ERROR: full Xcode is required; run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
    return 1
  fi
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "ERROR: '$1' is required (install it with: $2)" >&2
    return 1
  }
}

require_file() {
  [ -e "$1" ] || {
    echo "ERROR: missing required file: $1" >&2
    return 1
  }
}

# Require a captured Swift Testing log to contain a completed nonzero run
# summary, for example "Test run with 1 test in 1 suite passed after ..." or
# "Test run with 80 tests in 14 suites passed after ...". Zero-test summaries
# and failed runs are rejected. Callers keep their tool-specific success checks
# (for example xcodebuild's ** TEST SUCCEEDED ** marker) as well.
require_swift_testing_summary() {
  local log="$1" gate="${2:-test gate}"
  if [ ! -f "$log" ]; then
    echo "ERROR: $gate log not found: $log" >&2
    return 1
  fi
  if ! grep -Eq 'Test run with [1-9][0-9]* tests? in [1-9][0-9]* suites? passed' "$log"; then
    tail -100 "$log" >&2
    echo "ERROR: $gate did not run any passing Swift Testing tests" >&2
    return 1
  fi
}

# Shared build-gate helpers. The scheduler sets MARINER_VERIFY_RUN_ID and
# MARINER_SHARED_BUILD_PLAN only for planned producer/consumer pairs that it
# runs under the declared dependency and lock.
shared_plan_enabled() {
  case ",${MARINER_SHARED_BUILD_PLAN:-}," in
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

require_shared_run_id() {
  local run_id="${MARINER_VERIFY_RUN_ID:-}"
  case "$run_id" in
    ""|*$'\n'*)
      echo "ERROR: MARINER_SHARED_BUILD_PLAN requires a non-empty MARINER_VERIFY_RUN_ID" >&2
      return 1
      ;;
  esac
}

gate_receipt_path() {
  local derived="$1" gate="$2"
  printf '%s\n' "$derived/.mariner-gate-receipt-$gate"
}

gate_receipt_matches() {
  local file="$1" gate="$2" run="$3"
  [ -f "$file" ] || return 1
  [ "$(sed -n '1p' "$file")" = "gate=$gate" ] || return 1
  [ "$(sed -n '2p' "$file")" = "run=$run" ] || return 1
}

write_gate_receipt() {
  local file="$1" gate="$2" run="$3"
  printf 'gate=%s\nrun=%s\n' "$gate" "$run" >"$file.tmp"
  mv -f "$file.tmp" "$file"
}

require_gate_receipt() {
  local file="$1" gate="$2" run="$3" consumer="$4" derived="$5"
  if gate_receipt_matches "$file" "$gate" "$run"; then
    return 0
  fi
  echo "ERROR: $consumer requires a valid $gate receipt for run $run; producer did not pass this run or receipt is stale; derived data retained at $derived" >&2
  return 1
}

changed_paths() {
  local base="${1:-HEAD}"
  {
    git diff --name-only "$base" || true
    git diff --cached --name-only "$base" || true
    git ls-files --others --exclude-standard || true
  } | sort -u
}

detect_scopes() {
  local base="$1"
  HAS_KIT=0
  HAS_APP=0
  HAS_MAC=0
  HAS_PROJECT=0
  local changed
  changed="$(changed_paths "$base")"
  CHANGED="$changed"
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      Packages/MarinerKit/*)
        HAS_KIT=1
        ;;
      project.yml|Mariner.xcodeproj/*)
        HAS_PROJECT=1
        HAS_APP=1
        HAS_MAC=1
        ;;
      scripts/verify/test_build_gates.py)
        HAS_APP=1
        HAS_MAC=1
        HAS_PROJECT=1
        ;;
      scripts/verify/test_coverage_harness.py)
        HAS_KIT=1
        ;;
      Mariner/*|MarinerTests/*|MarinerUITests/*|scripts/verify/ui-test.sh|scripts/verify/ui_*.py|scripts/verify/PlaybackFixture.swift|scripts/verify/test_ui_harness.py|scripts/ci/ui_partitions.json)
        HAS_APP=1
        ;;
      MarinerMac/*|MarinerMacTests/*|scripts/verify/macos-build.sh|scripts/verify/macos-test.sh)
        HAS_MAC=1
        ;;
      *)
        ;;
    esac
  done <<< "$changed"
}
