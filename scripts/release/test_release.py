"""Exercise command boundaries without using a signing identity or contacting Apple."""

import contextlib
import io
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

import release


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/verify.yml"
ACTION = ROOT / ".github/actions/setup-apple-ci/action.yml"
MANIFEST_SYS_PATH = str(ROOT / "scripts/ci")
if MANIFEST_SYS_PATH not in sys.path:
    sys.path.insert(0, MANIFEST_SYS_PATH)
import verify_manifest


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for target, value in (("OUTPUT", self.root), ("subprocess", Mock())):
            override = patch.object(release, target, value)
            override.start()
            self.addCleanup(override.stop)
        self.run_tool = release.subprocess.run

    def test_unsigned_disables_signing_and_validates_result(self):
        with patch.object(release, "validate") as validate:
            release.main(["unsigned"])
        command = self.run_tool.call_args.args[0]
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertIn("CODE_SIGNING_REQUIRED=NO", command)
        validate.assert_called_once_with(command[command.index("-archivePath") + 1], None)

    def test_signed_build_stops_before_distribution(self):
        with patch.object(release, "validate") as validate:
            release.main(["signed", "--team", "0123456789"])
        self.run_tool.assert_called_once()
        command = self.run_tool.call_args.args[0]
        self.assertIn("DEVELOPMENT_TEAM=0123456789", command)
        self.assertIn("CODE_SIGNING_ALLOWED=YES", command)
        self.assertNotIn("-exportArchive", command)
        validate.assert_called_once_with(command[command.index("-archivePath") + 1], "0123456789")

    def test_rejects_missing_authorization(self):
        for args in ([], ["signed"], ["signed", "--team", ""],
                     ["testflight", "--team", "0123456789", "app.xcarchive"]):
            with self.subTest(args=args), self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                release.main(args)
        self.run_tool.assert_not_called()

    def test_export_never_uploads_and_upload_is_internal_only(self):
        for action in ("export", "testflight"):
            archive = self.root / "app.xcarchive"
            args = [action, "--team", "0123456789", str(archive)]
            upload = action == "testflight"
            if upload:
                args.append("--confirm-upload")
            with patch.object(release, "validate") as validate:
                release.main(args)
            validate.assert_called_once_with(archive.resolve(), "0123456789")
            command = self.run_tool.call_args.args[0]
            options = plistlib.loads(command[command.index("-exportOptionsPlist") + 1].read_bytes())
            self.assertEqual(options["destination"], "upload" if upload else "export")
            self.assertEqual(options["testFlightInternalTestingOnly"], upload)
            self.assertFalse(options["manageAppVersionAndBuildNumber"])

    def test_rejects_wrong_bundle_before_export(self):
        app = self.root / "Products/Applications/Mariner.app"
        app.mkdir(parents=True)
        (self.root / "Info.plist").write_bytes(plistlib.dumps({
            "ApplicationProperties": {"ApplicationPath": "Applications/Mariner.app"},
        }))
        (app / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "CFBundleExecutable": "Mariner",
            "CFBundleIdentifier": "example.other",
        }))
        with self.assertRaisesRegex(ValueError, "Wrong bundle ID"):
            release.main(["export", "--team", "0123456789", str(self.root)])
        self.run_tool.assert_not_called()


def copy_verify_scripts(root, names):
    verify = root / "scripts/verify"
    verify.mkdir(parents=True)
    for name in names:
        shutil.copy2(ROOT / "scripts/verify" / name, verify / name)
    return verify


def run_summary_helper(contents):
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp) / "root"
        lib = copy_verify_scripts(root, ("lib.sh",)) / "lib.sh"
        log = Path(temp) / "gate.log"
        log.write_text(contents)
        return subprocess.run(
            [
                "bash", "-c",
                '. "$1"; require_swift_testing_summary "$2" "fixture"',
                "_", str(lib), str(log),
            ],
            cwd=root,
            capture_output=True,
            text=True,
        )


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.workflow = WORKFLOW.read_text()
        self.action = ACTION.read_text()
        self.manifest = verify_manifest.load_manifest(
            "scripts/ci/verify_manifest.json", ROOT
        )

    def test_hosted_full_gates_with_read_only_permissions(self):
        self.assertIn("runs-on: ${{ matrix.runner }}", self.workflow)
        self.assertNotIn("self-hosted", self.workflow)
        self.assertNotIn("pull_request_target", self.workflow)
        self.assertNotIn("secrets.", self.workflow)
        self.assertIn("permissions:\n  contents: read\n", self.workflow)
        self.assertNotIn("contents: write", self.workflow)
        self.assertIn("persist-credentials: false", self.workflow)
        verify_manifest.validate_repository(
            self.manifest, workflow_path=".github/workflows/verify.yml"
        )
        resolved, ordered = verify_manifest.resolve_lanes(self.manifest)
        self.assertEqual(
            sorted(
                {
                    lane["gate"]
                    for lane in resolved.values()
                    if lane["gate"] is not None
                }
            ),
            sorted(verify_manifest.GATE_NAMES),
        )
        self.assertEqual(
            resolved["release-tooling"]["command"],
            ["python3", "-B", "scripts/release/test_release.py"],
        )
        self.assertEqual(
            resolved["unsigned-archive"]["command"],
            ["python3", "scripts/release/release.py", "unsigned"],
        )
        for lane_id in ordered:
            self.assertEqual(
                resolved[lane_id]["runner"],
                verify_manifest.RUNNER_UBUNTU
                if lane_id == "release-tooling"
                else verify_manifest.RUNNER_XCODE,
                lane_id,
            )
        for needle in (
            "python3 -B scripts/ci/verify_manifest.py plan --manifest scripts/ci/verify_manifest.json",
            "python3 -B scripts/ci/run_lane.py --manifest scripts/ci/verify_manifest.json",
            "python3 -B scripts/ci/aggregate_evidence.py --manifest scripts/ci/verify_manifest.json --download-dir .build/ci-download",
            "pattern: verify-evidence-${{ github.run_id }}-${{ github.run_attempt }}-*",
        ):
            self.assertIn(needle, self.workflow)
        verify_job = self.workflow.split("\n  verify:\n", 1)[1]
        self.assertNotIn("verify-diagnostics", verify_job)
        self.assertIn("merge-multiple: false", verify_job)
        self.assertNotIn("continue-on-error", self.workflow)
        self.assertEqual(self.workflow.count("if: always()"), 3)

    def test_pinned_toolchain_and_actions(self):
        self.assertIn(
            "DEVELOPER_DIR: /Applications/Xcode_27.3.app/Contents/Developer",
            self.workflow,
        )
        self.assertIn(
            "test \"$(xcodebuild -version)\" = $'Xcode 27.3\\nBuild version 27C47'",
            self.action,
        )
        self.assertIn(
            "https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip",
            self.action,
        )
        self.assertIn(
            "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  xcodegen.zip",
            self.action,
        )
        self.assertIn(
            "test \"$(xcodegen/bin/xcodegen --version)\" = 'Version: 2.49.1'",
            self.action,
        )
        self.assertIn("uses: ./.github/actions/setup-apple-ci", self.workflow)
        expected_pins = {
            "actions/checkout": "d23441a48e516b6c34aea4fa41551a30e30af803",
            "actions/upload-artifact": "cf430e030ddbb5b0abf93d22962f4752f3646cd9",
            "actions/download-artifact": "9000827ccba6bdab643e8b6fd33ac0654aef8333",
        }
        for action, pin in expected_pins.items():
            match = re.search(
                r"uses: " + re.escape(action) + r"@([0-9a-f]{40})(?:\s|$)",
                self.workflow,
            )
            self.assertIsNotNone(match, action)
            self.assertEqual(match.group(1), pin)
        for line in self.workflow.splitlines():
            match = re.search(r"\buses:\s*(\S+)", line)
            if match is None:
                continue
            reference = match.group(1)
            if reference.startswith("./"):
                continue
            self.assertRegex(reference, r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}$")

    def test_job_timeout_keeps_full_gates_reachable(self):
        self.assertIn("timeout-minutes: ${{ matrix.timeout_minutes }}", self.workflow)
        self.assertLessEqual(self.manifest["max_parallel"], 5)
        self.assertEqual(self.manifest["max_parallel"], 5)
        resolved, ordered = verify_manifest.resolve_lanes(self.manifest)
        for lane_id in ordered:
            self.assertGreaterEqual(
                resolved[lane_id]["timeout_minutes"], 10, lane_id
            )
        for lane_id in ("ios-test", "macos-test", "unsigned-archive"):
            self.assertGreaterEqual(
                resolved[lane_id]["timeout_minutes"], 45, lane_id
            )
        for lane_id in ordered:
            if resolved[lane_id]["kind"] == "ui-partition":
                self.assertGreaterEqual(
                    resolved[lane_id]["timeout_minutes"], 45, lane_id
                )
        self.assertRegex(
            self.workflow,
            r"(?ms)^  plan:\n(?:(?!^  [A-Za-z0-9_-]+:\n).)*?    timeout-minutes: 10\n",
        )
        self.assertRegex(
            self.workflow,
            r"(?ms)^  verify:\n(?:(?!^  [A-Za-z0-9_-]+:\n).)*?    timeout-minutes: 15\n",
        )


class SwiftTestingSummaryTests(unittest.TestCase):
    def test_accepts_singular_and_plural_summaries(self):
        for line in (
            "Test run with 1 test in 1 suite passed after 0.001 seconds.",
            "Test run with 80 tests in 14 suites passed after 66.969 seconds.",
        ):
            with self.subTest(line=line):
                result = run_summary_helper("diagnostic output\n" + line + "\n")
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_zero_failed_and_missing_summaries(self):
        for contents in (
            "Test run with 0 tests in 0 suites passed after 0.001 seconds.\n",
            "Test run with 0 tests in 0 suites failed after 0.001 seconds.\n",
            "Test run with 3 tests in 1 suite failed after 0.014 seconds.\n",
            "** TEST SUCCEEDED **\n",
        ):
            with self.subTest(contents=contents):
                result = run_summary_helper(contents)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(result.stderr.strip())

    def test_rejects_missing_log(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "root"
            lib = copy_verify_scripts(root, ("lib.sh",)) / "lib.sh"
            path = Path(temp) / "missing.log"
            result = subprocess.run(
                [
                    "bash", "-c",
                    '. "$1"; require_swift_testing_summary "$2" "fixture"',
                    "_", str(lib), str(path),
                ],
                cwd=root,
                capture_output=True,
                text=True,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(result.stderr.strip())


class GateBehaviorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "root"
        self.verify = copy_verify_scripts(
            self.root, ("lib.sh", "kit-test.sh", "ios-test.sh")
        )
        self.bin = Path(self.temp.name) / "bin"
        self.bin.mkdir()
        self.write_tool("xcodebuild", """#!/bin/sh
if [ "${1:-}" = "-version" ]; then
  printf 'Xcode 27.3\\nBuild version 27C47\\n'
  exit 0
fi
cat "$FIXTURE_LOG"
exit "${FIXTURE_STATUS:-0}"
""")
        self.write_tool("swift", """#!/bin/sh
cat "$FIXTURE_LOG"
exit "${FIXTURE_STATUS:-0}"
""")
        self.write_tool("xcrun", """#!/bin/sh
if [ "$1" = "simctl" ] && [ "$2" = "list" ]; then
  printf '%s\\n' '{"runtimes":[{"name":"iOS 27.3","version":"27.3","identifier":"runtime","isAvailable":true,"supportedDeviceTypes":[{"productFamily":"iPhone","identifier":"phone"}]}]}'
  exit 0
fi
if [ "$2" = "create" ] && [ "$4" = "phone" ] && [ "$5" = "runtime" ]; then
  echo FIXTURE-SIM
  exit 0
fi
if [ "$2" = "delete" ] && [ "$3" = "FIXTURE-SIM" ]; then
  echo deleted >> "$FIXTURE_LOG.cleanup"
  exit 0
fi
exit 1
""")

    def write_tool(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def run_gate(self, script, fixture, status=0):
        fixture_log = Path(self.temp.name) / "fixture.log"
        fixture_log.write_text(fixture)
        env = dict(os.environ)
        env["PATH"] = f"{self.bin}:{env.get('PATH', '')}"
        env["FIXTURE_LOG"] = str(fixture_log)
        env["FIXTURE_STATUS"] = str(status)
        return subprocess.run(
            ["bash", str(self.verify / script)],
            cwd=self.root,
            env=env,
            capture_output=True,
            text=True,
        )

    def test_required_shell_tools_available(self):
        for tool in ("bash", "grep", "tee", "mktemp", "python3"):
            self.assertIsNotNone(shutil.which(tool), tool)

    def test_kit_test_preserves_output_and_rejects_empty_runs(self):
        passed = "Test run with 3 tests in 1 suite passed after 0.010 seconds."
        result = self.run_gate("kit-test.sh", passed + "\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(passed, result.stdout)

        zero = "Test run with 0 tests in 0 suites passed after 0.010 seconds."
        result = self.run_gate("kit-test.sh", zero + "\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(zero, result.stdout)

        failed = "Test run with 1 test in 1 suite failed after 0.010 seconds."
        result = self.run_gate("kit-test.sh", failed + "\n", status=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(failed, result.stdout)

    def test_ios_test_requires_test_succeeded_and_nonzero_summary(self):
        passed = "\n".join((
            "Test run with 1 test in 1 suite passed after 0.010 seconds.",
            "** TEST SUCCEEDED **",
        )) + "\n"
        result = self.run_gate("ios-test.sh", passed)
        self.assertEqual(result.returncode, 0, result.stderr)

        missing_marker = "Test run with 1 test in 1 suite passed after 0.010 seconds.\n"
        result = self.run_gate("ios-test.sh", missing_marker)
        self.assertNotEqual(result.returncode, 0)

        zero = "\n".join((
            "Test run with 0 tests in 0 suites passed after 0.010 seconds.",
            "** TEST SUCCEEDED **",
        )) + "\n"
        result = self.run_gate("ios-test.sh", zero)
        self.assertNotEqual(result.returncode, 0)

        failed = "\n".join((
            "Test run with 1 test in 1 suite failed after 0.010 seconds.",
            "** TEST SUCCEEDED **",
        )) + "\n"
        result = self.run_gate("ios-test.sh", failed)
        self.assertNotEqual(result.returncode, 0)
        cleanup = Path(self.temp.name) / "fixture.log.cleanup"
        self.assertEqual(cleanup.read_text().splitlines(), ["deleted"] * 4)


if __name__ == "__main__":
    unittest.main()
