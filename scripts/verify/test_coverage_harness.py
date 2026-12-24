"""Deterministic regression tests for the MarinerKit coverage gate."""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify"

KIT_SCRATCH = ".build/swiftpm/kit-test"
COVERAGE_SCRATCH = ".build/swiftpm/coverage"
BIN_DIR = f"{COVERAGE_SCRATCH}/out/Products/Debug"
BINARY = f"{BIN_DIR}/MarinerKitTests.xctest/Contents/MacOS/MarinerKitTests"
PROFILE = f"{BIN_DIR}/codecov/default.profdata"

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
        "FAKE_SWIFT_BUILD_FAIL",
        "FAKE_SWIFT_BUILD_PATH",
        "FAKE_SWIFT_SKIP_PROFILE",
        "FAKE_SWIFT_SUMMARY",
        "FAKE_XCRUN_FAIL",
        "FAKE_REPORT_FILE",
        "FAKE_SWIFT_LOG",
        "FAKE_XCRUN_LOG",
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
        shutil.copy2(VERIFY / "kit-test.sh", verify / "kit-test.sh")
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
        resolved = str(self.repo.resolve())
        bin_dir = f"{resolved}/{BIN_DIR}"
        profile_dir = f"{resolved}/{PROFILE.rsplit('/', 1)[0]}"
        self.write_command("xcodebuild", "#!/bin/sh\nexit 0\n")
        self.write_command(
            "swift",
            f"""#!/bin/sh
case "${{1:-}}" in
  build)
    if [ -n "$FAKE_SWIFT_LOG" ]; then
      printf '%s\\n' "$*" >> "$FAKE_SWIFT_LOG"
    fi
    if [ "${{FAKE_SWIFT_BUILD_FAIL:-0}}" = "1" ]; then
      echo "fake build discovery failure" >&2
      exit 1
    fi
    if [ -n "${{FAKE_SWIFT_BUILD_PATH:-}}" ]; then
      printf '%s\\n' "$FAKE_SWIFT_BUILD_PATH"
    else
      printf '%s\\n' "{bin_dir}"
    fi
    exit 0
    ;;
  test)
    if [ -n "$FAKE_SWIFT_LOG" ]; then
      printf '%s\\n' "$*" >> "$FAKE_SWIFT_LOG"
    fi
    if [ "${{FAKE_SWIFT_FAIL:-0}}" = "1" ]; then
      echo "fake swift test failure"
      exit 1
    fi
    case " $* " in
      *" --enable-code-coverage "*)
        if [ "${{FAKE_SWIFT_SKIP_PROFILE:-0}}" != "1" ]; then
          [ -d "{profile_dir}" ] || mkdir -p "{profile_dir}"
          printf 'profile\\n' > "{profile_dir}/default.profdata"
        fi
        ;;
    esac
    if [ -n "${{FAKE_SWIFT_SUMMARY:-}}" ]; then
      printf '%s\\n' "$FAKE_SWIFT_SUMMARY"
    else
      printf '%s\\n' "Test run with 1 test in 1 suite passed after 0.001 seconds."
    fi
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
""",
        )
        self.write_command(
            "xcrun",
            """#!/bin/sh
if [ -n "$FAKE_XCRUN_LOG" ]; then
  printf '%s\\n' "$*" >> "$FAKE_XCRUN_LOG"
fi
if [ "${FAKE_XCRUN_FAIL:-0}" = "1" ]; then
  echo "fake llvm-cov failure" >&2
  exit 1
fi
if [ -n "$FAKE_REPORT_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\\n' "$line"
  done < "$FAKE_REPORT_FILE"
fi
exit 0
""",
        )

    def write_command(self, name, source):
        path = self.bin / name
        path.write_text(source, encoding="utf-8")
        path.chmod(0o755)

    def environment(self, **values):
        env = clean_environment(**values)
        env["PATH"] = f"{self.bin}:{env['PATH']}"
        return env

    def run_report(self, content, **environment):
        self.report.write_text(content, encoding="utf-8")
        environment.setdefault("FAKE_REPORT_FILE", str(self.report))
        return subprocess.run(
            ["bash", "scripts/verify/coverage.sh"],
            cwd=self.repo,
            env=self.environment(**environment),
            capture_output=True,
            text=True,
        )

    def run_gate(self, covered=9200, total=10000, **environment):
        return self.run_report(report_for(covered, total), **environment)

    def run_kit(self, **environment):
        return subprocess.run(
            ["bash", "scripts/verify/kit-test.sh"],
            cwd=self.repo,
            env=self.environment(**environment),
            capture_output=True,
            text=True,
        )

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

        result = self.run_gate(FAKE_SWIFT_SKIP_PROFILE="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing required file", result.stderr)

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
        lines = log.read_text(encoding="utf-8").splitlines()
        test_commands = [line for line in lines if line.startswith("test ")]
        self.assertEqual(len(test_commands), 1, lines)
        self.assertIn(
            "test --package-path Packages/MarinerKit --enable-code-coverage",
            test_commands[0],
        )
        root = self.repo.resolve()
        self.assertIn(f"--scratch-path {root}/.build/swiftpm/coverage", test_commands[0])
        self.assertIn("--configuration debug", test_commands[0])
        self.assertNotIn("--skip-build", test_commands[0])
        build_commands = [line for line in lines if line.startswith("build ")]
        self.assertEqual(len(build_commands), 1, lines)
        self.assertIn("--show-bin-path", build_commands[0])
        self.assertIn(f"--scratch-path {root}/.build/swiftpm/coverage", build_commands[0])
        self.assertIn("--configuration debug", build_commands[0])

    def test_coverage_resolves_binary_and_profile_from_coverage_scratch(self):
        log = self.repo / "xcrun.log"
        result = self.run_gate(FAKE_XCRUN_LOG=str(log))
        self.assertEqual(result.returncode, 0, result.stderr)
        command = log.read_text(encoding="utf-8")
        self.assertIn("llvm-cov report", command)
        self.assertIn(
            ".build/swiftpm/coverage/out/Products/Debug/"
            "MarinerKitTests.xctest/Contents/MacOS/MarinerKitTests",
            command,
        )
        self.assertIn(
            ".build/swiftpm/coverage/out/Products/Debug/"
            "codecov/default.profdata",
            command,
        )
        self.assertIn("-ignore-filename-regex=Tests/|\\.build/", command)

    def test_coverage_removes_stale_report_and_profile_before_running(self):
        stale_report = self.repo / ".build/verify-logs/coverage-report.txt"
        stale_report.parent.mkdir(parents=True)
        stale_report.write_text(report_for(9200, 10000), encoding="utf-8")

        result = self.run_gate(FAKE_SWIFT_SKIP_PROFILE="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing required file", result.stderr)
        self.assertFalse(stale_report.exists())

        stale_report.write_text(report_for(9200, 10000), encoding="utf-8")
        result = self.run_gate(FAKE_SWIFT_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("coverage test run failed", result.stderr)
        self.assertFalse(stale_report.exists())

    def test_invalid_discovery_path_preserves_outside_sentinel_and_clears_report(self):
        stale_report = self.repo / ".build/verify-logs/coverage-report.txt"
        stale_report.parent.mkdir(parents=True)
        stale_report.write_text(report_for(9200, 10000), encoding="utf-8")

        outside = Path(self.temp.name) / "outside"
        outside_bin = outside / "out/Products/Debug"
        outside_codecov = outside_bin / "codecov"
        outside_codecov.mkdir(parents=True)
        outside_profile = outside_codecov / "default.profdata"
        outside_profile.write_text("outside profile\n", encoding="utf-8")
        sentinel = outside / "sentinel.txt"
        sentinel.write_text("keep\n", encoding="utf-8")

        log = self.repo / "swift.log"
        result = self.run_gate(
            FAKE_SWIFT_BUILD_PATH=str(outside_bin.resolve()),
            FAKE_SWIFT_LOG=str(log),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ERROR: invalid coverage build path", result.stderr)
        self.assertIn("resolves outside the coverage scratch root", result.stderr)
        self.assertFalse(stale_report.exists())
        self.assertEqual(outside_profile.read_text(encoding="utf-8"), "outside profile\n")
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep\n")
        commands = log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(commands), 1, commands)
        self.assertTrue(commands[0].startswith("build "))
        self.assertNotIn("OK - MarinerKit line coverage", result.stdout)

    def test_discovery_command_failure_clears_stale_report(self):
        stale_report = self.repo / ".build/verify-logs/coverage-report.txt"
        stale_report.parent.mkdir(parents=True)
        stale_report.write_text(report_for(9200, 10000), encoding="utf-8")
        log = self.repo / "swift.log"
        result = self.run_gate(
            FAKE_SWIFT_BUILD_FAIL="1",
            FAKE_SWIFT_LOG=str(log),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not resolve the coverage build path", result.stderr)
        self.assertIn("fake build discovery failure", result.stderr)
        self.assertFalse(stale_report.exists())
        commands = log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(commands), 1, commands)
        self.assertTrue(commands[0].startswith("build "))

    def test_discovery_rejects_traversal_and_escaping_symlinks(self):
        scratch = self.repo.resolve() / ".build/swiftpm/coverage"
        outside = (Path(self.temp.name) / "outside-symlink").resolve()
        outside.mkdir()
        sentinel = outside / "sentinel.txt"
        sentinel.write_text("keep\n", encoding="utf-8")
        outside_profile = outside / "default.profdata"
        outside_profile.write_text("outside profile\n", encoding="utf-8")

        traversal = str(scratch / "out" / ".." / ".." / "outside-symlink")
        traversal_result = self.run_gate(FAKE_SWIFT_BUILD_PATH=traversal)
        self.assertNotEqual(traversal_result.returncode, 0)
        self.assertIn("must not contain traversal or empty components", traversal_result.stderr)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep\n")
        self.assertEqual(outside_profile.read_text(encoding="utf-8"), "outside profile\n")

        output_bin = scratch / "out/Products/Debug"
        shutil.rmtree(output_bin)
        output_bin.symlink_to(outside, target_is_directory=True)
        output_result = self.run_gate(FAKE_SWIFT_BUILD_PATH=str(output_bin))
        self.assertNotEqual(output_result.returncode, 0)
        self.assertIn("resolves outside the coverage scratch root", output_result.stderr)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep\n")
        self.assertEqual(outside_profile.read_text(encoding="utf-8"), "outside profile\n")
        output_bin.unlink()
        output_bin.mkdir(parents=True)

        outside_codecov = outside / "outside-codecov"
        outside_codecov.mkdir()
        outside_codecov_sentinel = outside_codecov / "sentinel.txt"
        outside_codecov_sentinel.write_text("keep\n", encoding="utf-8")
        outside_codecov_profile = outside_codecov / "default.profdata"
        outside_codecov_profile.write_text("outside codecov profile\n", encoding="utf-8")
        (output_bin / "codecov").symlink_to(outside_codecov, target_is_directory=True)
        codecov_result = self.run_gate(FAKE_SWIFT_BUILD_PATH=str(output_bin))
        self.assertNotEqual(codecov_result.returncode, 0)
        self.assertIn("codecov directory must not be a symlink", codecov_result.stderr)
        self.assertEqual(outside_codecov_sentinel.read_text(encoding="utf-8"), "keep\n")
        self.assertEqual(
            outside_codecov_profile.read_text(encoding="utf-8"),
            "outside codecov profile\n",
        )
        (output_bin / "codecov").unlink()
        (output_bin / "codecov").mkdir()
        profile_link = outside / "linked-profile.profdata"
        profile_link.write_text("outside linked profile\n", encoding="utf-8")
        (output_bin / "codecov" / "linked.profdata").symlink_to(profile_link)
        profile_result = self.run_gate(FAKE_SWIFT_BUILD_PATH=str(output_bin))
        self.assertNotEqual(profile_result.returncode, 0)
        self.assertIn("escapes the coverage scratch root", profile_result.stderr)
        self.assertEqual(profile_link.read_text(encoding="utf-8"), "outside linked profile\n")
        self.assertEqual(outside_codecov_sentinel.read_text(encoding="utf-8"), "keep\n")
        self.assertEqual(outside_codecov_profile.read_text(encoding="utf-8"), "outside codecov profile\n")

    def test_coverage_cleanup_removes_only_generated_profile_files(self):
        codecov = self.profile.parent
        sentinel = codecov / "sentinel.txt"
        sentinel.write_text("keep\n", encoding="utf-8")
        stale_raw = codecov / "stale.profraw"
        stale_raw.write_text("stale raw\n", encoding="utf-8")
        stale_data = codecov / "stale.profdata"
        stale_data.write_text("stale data\n", encoding="utf-8")
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep\n")
        self.assertFalse(stale_raw.exists())
        self.assertFalse(stale_data.exists())
        self.assertTrue(self.profile.exists())

    def test_coverage_requires_a_completed_nonzero_test_summary(self):
        result = self.run_gate(
            FAKE_SWIFT_SUMMARY=(
                "Test run with 0 tests in 0 suites passed after 0.001 seconds."
            )
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "coverage did not run any passing Swift Testing tests",
            result.stderr,
        )
        self.assertNotIn("OK - MarinerKit line coverage", result.stdout)

    def test_kit_test_uses_isolated_reusable_scratch_root(self):
        log = self.repo / "swift.log"
        result = self.run_kit(FAKE_SWIFT_LOG=str(log))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "Test run with 1 test in 1 suite passed after 0.001 seconds.",
            result.stdout,
        )
        commands = log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(commands), 1, commands)
        self.assertIn(
            "test --package-path Packages/MarinerKit",
            commands[0],
        )
        self.assertIn(
            f"--scratch-path {self.repo.resolve()}/.build/swiftpm/kit-test",
            commands[0],
        )
        self.assertIn("--configuration debug", commands[0])
        self.assertNotIn("--enable-code-coverage", commands[0])
        self.assertNotIn("--skip-build", commands[0])

        second = self.run_kit(FAKE_SWIFT_LOG=str(log))
        self.assertEqual(second.returncode, 0, second.stderr)
        repeated = log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(repeated[0], repeated[1])

    def test_kit_test_requires_a_completed_nonzero_test_summary(self):
        result = self.run_kit(
            FAKE_SWIFT_SUMMARY=(
                "Test run with 0 tests in 0 suites passed after 0.001 seconds."
            )
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "kit-test did not run any passing Swift Testing tests",
            result.stderr,
        )
        self.assertNotIn("OK - MarinerKit Swift Testing suite passed", result.stdout)

        failed = self.run_kit(FAKE_SWIFT_FAIL="1")
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn(
            "kit-test failed; Swift test output is above",
            failed.stderr,
        )

    def test_kit_and_coverage_scratch_roots_are_distinct(self):
        log = self.repo / "swift.log"
        kit = self.run_kit(FAKE_SWIFT_LOG=str(log))
        self.assertEqual(kit.returncode, 0, kit.stderr)
        coverage = self.run_gate(FAKE_SWIFT_LOG=str(log))
        self.assertEqual(coverage.returncode, 0, coverage.stderr)

        kit_commands = [
            line
            for line in log.read_text(encoding="utf-8").splitlines()
            if line.startswith("test ")
        ]
        self.assertEqual(len(kit_commands), 2, kit_commands)
        kit_scratch = kit_commands[0].split("--scratch-path ", 1)[1].split()[0]
        coverage_scratch = kit_commands[1].split("--scratch-path ", 1)[1].split()[0]
        self.assertTrue(kit_scratch.endswith(f"/{KIT_SCRATCH}"))
        self.assertTrue(coverage_scratch.endswith(f"/{COVERAGE_SCRATCH}"))
        self.assertNotEqual(kit_scratch, coverage_scratch)
        self.assertNotIn("/Packages/MarinerKit/.build", kit_scratch)
        self.assertNotIn("/Packages/MarinerKit/.build", coverage_scratch)
        self.assertIn("--enable-code-coverage", kit_commands[1])
        self.assertNotIn("--enable-code-coverage", kit_commands[0])

    def test_ci_uses_full_gate_without_lowering_the_floor(self):
        workflow = (ROOT / ".github/workflows/verify.yml").read_text(
            encoding="utf-8"
        )
        manifest = (ROOT / "scripts/ci/verify_manifest.json").read_text(encoding="utf-8")
        self.assertEqual([lane["id"] for lane in json.loads(manifest)["lanes"]].count("coverage"), 1)
        self.assertIn("scripts/ci/run_lane.py", workflow)
        self.assertNotIn("MARINER_MIN_LINE_COVERAGE", manifest)
        self.assertNotIn("MARINER_MIN_LINE_COVERAGE", workflow)


if __name__ == "__main__":
    unittest.main()
