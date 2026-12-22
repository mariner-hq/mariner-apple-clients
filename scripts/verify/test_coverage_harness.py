"""Deterministic regression tests for the MarinerKit coverage gate."""

import os
import shutil
import subprocess
import tempfile
import unittest
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify"

BINARY = (
    "Packages/MarinerKit/.build/out/Products/Debug/"
    "MarinerKitTests.xctest/Contents/MacOS/MarinerKitTests"
)
PROFILE = "Packages/MarinerKit/.build/out/Products/Debug/codecov/default.profdata"

HEADER = (
    "Filename Regions Missed Regions Cover Functions Missed Functions Executed "
    "Lines Missed Lines Cover Branches Missed Branches Cover\n"
    "---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------\n"
)


def format_percent(covered, total):
    if total <= 0:
        return "0.00%"
    value = (
        Decimal(covered) * Decimal(100) / Decimal(total)
    ).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    return f"{value}%"


def report_counts(total, missed, percent):
    return (
        HEADER
        + f"TOTAL 100 10 90.00% 20 2 90.00% {total} {missed} {percent} 0 0 -\n"
    )


def report_for(covered, total, *, shown_percent=None):
    if shown_percent is None:
        shown_percent = format_percent(covered, total)
    return report_counts(str(total), str(total - covered), shown_percent)


def clean_environment(**values):
    env = dict(os.environ)
    for key in (
        "MARINER_MIN_LINE_COVERAGE",
        "FAKE_SWIFT_FAIL",
        "FAKE_XCRUN_FAIL",
        "FAKE_REPORT_FILE",
        "FAKE_SWIFT_LOG",
    ):
        env.pop(key, None)
    env.update(values)
    return env


class CoverageGateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name) / "root"
        verify = self.repo / "scripts/verify"
        verify.mkdir(parents=True)
        shutil.copy2(VERIFY / "coverage.sh", verify / "coverage.sh")
        shutil.copy2(VERIFY / "lib.sh", verify / "lib.sh")
        self.binary = self.repo / BINARY
        self.binary.parent.mkdir(parents=True)
        self.binary.write_text("binary\n", encoding="utf-8")
        self.profile = self.repo / PROFILE
        self.profile.parent.mkdir(parents=True)
        self.profile.write_text("profile\n", encoding="utf-8")
        self.report = self.repo / "report.txt"
        self.bin = self.repo / "bin"
        self.bin.mkdir()
        self.write_command("xcodebuild", "#!/bin/sh\nexit 0\n")
        self.write_command(
            "swift",
            """#!/bin/sh
if [ -n "$FAKE_SWIFT_LOG" ]; then
  printf '%s\\n' "$*" >> "$FAKE_SWIFT_LOG"
fi
if [ "${FAKE_SWIFT_FAIL:-0}" = "1" ]; then
  echo "fake swift test failure"
  exit 1
fi
exit 0
""",
        )
        self.write_command(
            "xcrun",
            """#!/bin/sh
if [ "${FAKE_XCRUN_FAIL:-0}" = "1" ]; then
  echo "fake llvm-cov failure" >&2
  exit 1
fi
if [ -n "$FAKE_REPORT_FILE" ]; then
  cat "$FAKE_REPORT_FILE"
fi
exit 0
""",
        )

    def write_command(self, name, source):
        path = self.bin / name
        path.write_text(source, encoding="utf-8")
        path.chmod(0o755)

    def run_report(self, content, **environment):
        self.report.write_text(content, encoding="utf-8")
        environment.setdefault("FAKE_REPORT_FILE", str(self.report))
        env = clean_environment(**environment)
        env["PATH"] = f"{self.bin}:{env['PATH']}"
        return subprocess.run(
            ["bash", "scripts/verify/coverage.sh"],
            cwd=self.repo,
            env=env,
            capture_output=True,
            text=True,
        )

    def run_gate(self, covered=9200, total=10000, **environment):
        return self.run_report(report_for(covered, total), **environment)

    def test_default_floor_accepts_at_or_above_90_exact_raw_counts(self):
        cases = [
            (90000, 100000),
            (90001, 100000),
            (19651, 21081),
            (1000, 1000),
        ]
        for covered, total in cases:
            expected = format_percent(covered, total)
            with self.subTest(covered=covered, total=total):
                result = self.run_gate(covered, total)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(
                    f"OK - MarinerKit line coverage {expected} "
                    f"({covered}/{total} lines, minimum 90%)",
                    result.stdout,
                )

    def test_default_floor_rejects_below_90_and_rounded_boundary(self):
        cases = [
            (89999, 100000),
            (899999, 1000000),
            (8999, 10000),
            (8500, 10000),
            (0, 1000),
        ]
        for covered, total in cases:
            with self.subTest(covered=covered, total=total):
                result = self.run_gate(covered, total)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("below required 90%", result.stderr)
                self.assertIn(
                    f"({covered}/{total} lines)", result.stderr
                )
                self.assertNotIn("OK - MarinerKit line coverage", result.stdout)

    def test_rounded_90_percent_boundary_uses_raw_counts(self):
        rejected = self.run_gate(89999, 100000)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn(
            "ERROR: MarinerKit line coverage 90.00% "
            "(89999/100000 lines) is below required 90%",
            rejected.stderr,
        )
        self.assertNotIn("OK - MarinerKit line coverage", rejected.stdout)

        accepted = self.run_gate(90001, 100000)
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertIn(
            "OK - MarinerKit line coverage 90.00% "
            "(90001/100000 lines, minimum 90%)",
            accepted.stdout,
        )

    def test_missing_duplicate_and_malformed_evidence_fails(self):
        cases = {
            "empty": "",
            "header only": HEADER,
            "missing percentage column": (
                "TOTAL 100 10 90.00% 20 2 90.00% 10000 800 0 0 -\n"
            ),
            "truncated total": "TOTAL 10000 800 92.00%\n",
            "missing percent sign": report_counts("10000", "800", "92.00"),
            "non-numeric percent": report_counts("10000", "800", "unknown%"),
            "percent out of range": report_counts("10000", "800", "150.00%"),
            "inconsistent percent": report_counts("10000", "800", "50.00%"),
            "duplicate total": (
                report_for(9200, 10000)
                + "TOTAL 100 10 90.00% 20 2 90.00% 10000 800 92.00% 0 0 -\n"
            ),
            "extra total columns": report_counts(
                "10000", "800", "92.00%"
            ).replace(" 0 0 -\n", " 0 0 - extra\n"),
            "non-numeric line count": report_counts("abc", "100", "92.00%"),
            "negative line count": report_counts("-10000", "800", "92.00%"),
            "negative missed count": report_counts("10000", "-800", "92.00%"),
            "fractional line count": report_counts(
                "10000.5", "800", "92.00%"
            ),
        }
        for name, content in cases.items():
            with self.subTest(case=name):
                result = self.run_report(content)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("could not parse coverage total", result.stderr)
                self.assertNotIn("OK - MarinerKit line coverage", result.stdout)

    def test_invalid_zero_or_out_of_range_line_counts_fail(self):
        cases = {
            "zero denominator": report_counts("0", "0", "100.00%"),
            "zero denominator with missed": report_counts("0", "5", "90.00%"),
            "missed greater than total": report_counts("1000", "1001", "0.00%"),
            "missed above plausible percent": report_counts(
                "1000", "1100", "90.00%"
            ),
        }
        for name, content in cases.items():
            with self.subTest(case=name):
                result = self.run_report(content)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("could not parse coverage total", result.stderr)
                self.assertIn("invalid line counts", result.stderr)
                self.assertNotIn("OK - MarinerKit line coverage", result.stdout)

    def test_missing_binary_profile_or_failed_tools_fail_closed(self):
        self.binary.unlink()
        result = self.run_gate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing required file", result.stderr)
        self.binary.write_text("binary\n", encoding="utf-8")

        self.profile.unlink()
        result = self.run_gate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing required file", result.stderr)
        self.profile.write_text("profile\n", encoding="utf-8")

        result = self.run_gate(FAKE_SWIFT_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("coverage test run failed", result.stderr)

        result = self.run_gate(FAKE_XCRUN_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("fake llvm-cov failure", result.stderr)

    def test_override_cannot_lower_the_floor_below_90(self):
        for value in ("85", "89.99", "89.999999999999999", "0", "-1", "100.01", "100.000000000000001", "not-a-number"):
            with self.subTest(value=value):
                log = self.repo / "swift.log"
                if log.exists():
                    log.unlink()
                result = self.run_gate(
                    MARINER_MIN_LINE_COVERAGE=value, FAKE_SWIFT_LOG=str(log)
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(
                    "MARINER_MIN_LINE_COVERAGE must be between 90 and 100",
                    result.stderr,
                )
                self.assertFalse(log.exists(), "invalid threshold must fail before tests")

    def test_override_can_raise_the_floor_and_is_enforced_exactly(self):
        result = self.run_gate(9499, 10000, MARINER_MIN_LINE_COVERAGE="95")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("below required 95%", result.stderr)
        self.assertIn("(9499/10000 lines)", result.stderr)

        rounded_override = self.run_gate(
            94999, 100000, MARINER_MIN_LINE_COVERAGE="95"
        )
        self.assertNotEqual(rounded_override.returncode, 0)
        self.assertIn("below required 95%", rounded_override.stderr)
        self.assertIn("(94999/100000 lines)", rounded_override.stderr)

        result = self.run_gate(95000, 100000, MARINER_MIN_LINE_COVERAGE="95")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "OK - MarinerKit line coverage 95.00% "
            "(95000/100000 lines, minimum 95%)",
            result.stdout,
        )

    def test_gate_runs_the_full_kit_coverage_command(self):
        log = self.repo / "swift.log"
        result = self.run_gate(FAKE_SWIFT_LOG=str(log))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "test --package-path Packages/MarinerKit --enable-code-coverage",
            log.read_text(encoding="utf-8").splitlines()[0],
        )

    def test_ci_uses_full_gate_without_lowering_the_floor(self):
        workflow = (ROOT / ".github/workflows/verify.yml").read_text(
            encoding="utf-8"
        )
        self.assertIn("bash scripts/verify.sh --all", workflow)
        self.assertNotIn("MARINER_MIN_LINE_COVERAGE", workflow)


if __name__ == "__main__":
    unittest.main()
