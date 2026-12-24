#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

log="$LOGS/coverage-xctest.log"
report="$LOGS/coverage-report.txt"
# Keep the instrumented suite on its own reusable scratch root so alternating
# kit-test and coverage runs do not invalidate each other's build cache.
scratch="$ROOT/.build/swiftpm/coverage"
mkdir -p "$LOGS"
# Clear stale report evidence before discovery so a discovery failure cannot
# leave an older report behind.
rm -f "$report"
minimum="${MARINER_MIN_LINE_COVERAGE:-90}"
if ! python3 -c 'import sys; from decimal import Decimal; sys.exit(not 90 <= Decimal(sys.argv[1]) <= 100)' "$minimum" 2>/dev/null; then
  echo "ERROR: MARINER_MIN_LINE_COVERAGE must be between 90 and 100" >&2
  exit 1
fi

# Resolve the binary directory with the same toolchain, debug build mode and
# scratch root as the test run so codecov evidence comes from this scratch.
if ! bin_path="$(swift build --package-path Packages/MarinerKit --scratch-path "$scratch" --configuration debug --show-bin-path)"; then
  echo "ERROR: could not resolve the coverage build path" >&2
  exit 1
fi

# Validate the canonical output and codecov paths before removing anything,
# then remove only generated profile files inside the scratch root.
if ! bin_path="$(python3 - "$scratch" "$bin_path" <<'PY'
import os
import stat
import sys

scratch_arg, bin_arg = sys.argv[1], sys.argv[2]

def fail(reason):
    print(
        f"ERROR: invalid coverage build path {bin_arg!r}: {reason}",
        file=sys.stderr,
    )
    raise SystemExit(1)

if not bin_arg or "\n" in bin_arg or "\r" in bin_arg:
    fail("must be a single nonempty path")
if not os.path.isabs(bin_arg):
    fail("must be absolute")
parts = bin_arg.split("/")
if parts[0] != "" or any(part in ("", ".", "..") for part in parts[1:]):
    fail("must not contain traversal or empty components")

scratch_real = os.path.realpath(scratch_arg)
bin_real = os.path.realpath(bin_arg)

def inside_scratch(path):
    try:
        return os.path.commonpath([scratch_real, path]) == scratch_real
    except ValueError:
        return False

if not inside_scratch(bin_real) or bin_real == scratch_real:
    fail("resolves outside the coverage scratch root")
if os.path.islink(bin_arg):
    fail("output path must not be a symlink")

codecov_arg = os.path.join(bin_real, "codecov")
if os.path.islink(codecov_arg):
    fail("codecov directory must not be a symlink")
codecov_real = os.path.realpath(codecov_arg)
if not inside_scratch(codecov_real) or codecov_real == scratch_real:
    fail("codecov directory resolves outside the coverage scratch root")
if os.path.dirname(codecov_real) != bin_real:
    fail("codecov directory must be a direct child of the output path")

if os.path.lexists(codecov_real):
    mode = os.lstat(codecov_real).st_mode
    if not stat.S_ISDIR(mode):
        fail("codecov path is not a directory")
    for name in sorted(os.listdir(codecov_real)):
        if not (
            name in ("default.profdata", "default.profraw")
            or name.endswith(".profdata")
            or name.endswith(".profraw")
        ):
            continue
        candidate = os.path.join(codecov_real, name)
        candidate_mode = os.lstat(candidate).st_mode
        if stat.S_ISLNK(candidate_mode):
            if not inside_scratch(os.path.realpath(candidate)):
                fail(f"profile file {name!r} escapes the coverage scratch root")
            fail(f"profile file {name!r} must not be a symlink")
        if not stat.S_ISREG(candidate_mode):
            fail(f"profile path {name!r} is not a regular file")
        try:
            os.unlink(candidate)
        except OSError as error:
            fail(f"could not remove stale profile {name!r}: {error}")

print(bin_real)
PY
)"; then
  exit 1
fi
case "$bin_path" in
  ""|/|*$'\n'*)
    echo "ERROR: invalid coverage build path: '$bin_path'" >&2
    exit 1
    ;;
esac
binary="$bin_path/MarinerKitTests.xctest/Contents/MacOS/MarinerKitTests"
profile="$bin_path/codecov/default.profdata"

if ! swift test --package-path Packages/MarinerKit --enable-code-coverage --scratch-path "$scratch" --configuration debug >"$log" 2>&1; then
  tail -100 "$log" >&2
  echo "ERROR: coverage test run failed (log: $log)" >&2
  exit 1
fi
require_swift_testing_summary "$log" "coverage"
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
