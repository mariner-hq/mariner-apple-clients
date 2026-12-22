#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

log="$LOGS/coverage-xctest.log"
report="$LOGS/coverage-report.txt"
mkdir -p "$LOGS"
minimum="${MARINER_MIN_LINE_COVERAGE:-90}"
if ! python3 -c 'import sys; from decimal import Decimal; sys.exit(not 90 <= Decimal(sys.argv[1]) <= 100)' "$minimum" 2>/dev/null; then
  echo "ERROR: MARINER_MIN_LINE_COVERAGE must be between 90 and 100" >&2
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

python3 - "$report" "$minimum" <<'PY'
import re
import sys
from decimal import Decimal, InvalidOperation

report_path, minimum_text = sys.argv[1], sys.argv[2]
try:
    minimum = Decimal(minimum_text)
except InvalidOperation:
    print("ERROR: MARINER_MIN_LINE_COVERAGE must be between 90 and 100", file=sys.stderr)
    sys.exit(1)

def fail(reason):
    print(
        f"ERROR: could not parse coverage total from {report_path}: {reason}",
        file=sys.stderr,
    )
    sys.exit(1)

try:
    with open(report_path, encoding="utf-8") as handle:
        report_lines = handle.read().splitlines()
except OSError as error:
    fail(str(error))

totals = [
    line for line in report_lines
    if re.match(r"^\s*TOTAL(?:\s|$)", line)
]
if not totals:
    fail("missing TOTAL line")
if len(totals) != 1:
    fail(f"expected one TOTAL line, found {len(totals)}")

parts = totals[0].split()
if len(parts) not in (10, 13):
    fail(f"unexpected TOTAL column count {len(parts)}")

def parse_count(value, label):
    if not re.fullmatch(r"[0-9]+", value):
        fail(f"invalid line counts ({label}={value!r})")
    return int(value)

total_lines = parse_count(parts[7], "lines")
missed_lines = parse_count(parts[8], "missed")
if total_lines <= 0 or missed_lines > total_lines:
    fail(
        f"invalid line counts (lines={total_lines}, missed={missed_lines})"
    )

percent_text = parts[9]
percent_match = re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)%", percent_text)
if percent_match is None:
    fail(f"line cover is not a percentage with % sign: {percent_text!r}")
reported_percent = Decimal(percent_match.group(1))
if not (Decimal(0) <= reported_percent <= Decimal(100)):
    fail(f"line cover percentage is out of range: {percent_text!r}")

covered_lines = total_lines - missed_lines
exact_percent = Decimal(covered_lines) * Decimal(100) / Decimal(total_lines)
if abs(reported_percent - exact_percent) > Decimal("0.0051"):
    fail(
        f"line cover percentage does not match line counts "
        f"({percent_text} for {covered_lines}/{total_lines} lines)"
    )

display_percent = f"{exact_percent:.2f}%"
if covered_lines * Decimal(100) < minimum * total_lines:
    print(
        f"ERROR: MarinerKit line coverage {display_percent} "
        f"({covered_lines}/{total_lines} lines) is below required {minimum_text}%",
        file=sys.stderr,
    )
    for line in report_lines[-5:]:
        print(line, file=sys.stderr)
    sys.exit(1)

print(
    f"OK - MarinerKit line coverage {display_percent} "
    f"({covered_lines}/{total_lines} lines, minimum {minimum_text}%)"
)
PY
