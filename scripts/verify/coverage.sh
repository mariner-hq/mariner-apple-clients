#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

log="$LOGS/coverage-xctest.log"
report="$LOGS/coverage-report.txt"
mkdir -p "$LOGS"
minimum="${MARINER_MIN_LINE_COVERAGE:-85}"
if ! python3 -c 'import sys; sys.exit(not 85 <= float(sys.argv[1]) <= 100)' "$minimum"; then
  echo "ERROR: MARINER_MIN_LINE_COVERAGE must be between 85 and 100" >&2
  exit 1
fi

if ! swift test --package-path Packages/MarinerKit --enable-code-coverage >"$log" 2>&1; then
  tail -100 "$log" >&2
  echo "ERROR: coverage test run failed (log: $log)" >&2
  exit 1
fi

binary="Packages/MarinerKit/.build/out/Products/Debug/MarinerKitTests.xctest/Contents/MacOS/MarinerKitTests"
profile="Packages/MarinerKit/.build/out/Products/Debug/codecov/default.profdata"
require_file "$binary"
require_file "$profile"

xcrun llvm-cov report "$binary" \
  -instr-profile="$profile" \
  -ignore-filename-regex='Tests/|\.build/' >"$report"

coverage="$(awk '/^TOTAL/{gsub(/%/,"",$10); print $10}' "$report")"
[ -n "$coverage" ] || {
  echo "ERROR: could not parse coverage total from $report" >&2
  exit 1
}
if ! python3 -c 'import sys; sys.exit(float(sys.argv[1]) < float(sys.argv[2]))' "$coverage" "$minimum"; then
  echo "ERROR: MarinerKit line coverage ${coverage}% is below required ${minimum}%" >&2
  tail -5 "$report" >&2
  exit 1
fi
echo "OK - MarinerKit line coverage ${coverage}% (minimum ${minimum}%)"
