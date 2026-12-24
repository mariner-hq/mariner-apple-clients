"""Deterministic regression tests for build, test and drift gates.

These tests use shell and Python stubs only: no simulator, Xcode, Swift
toolchain or real build is started.
"""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify"
GATE_SCRIPTS = (
    "lib.sh",
    "ios-build.sh",
    "ios-test.sh",
    "macos-build.sh",
    "macos-test.sh",
    "release-build.sh",
    "project-drift.sh",
)
PASSED_TEST_LOG = (
    "Test run with 1 test in 1 suite passed after 0.010 seconds.\n"
    "** TEST SUCCEEDED **\n"
)
BUILD_SUCCESS_LOG = "** BUILD SUCCEEDED **\n"


class BuildGateTestCase(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.root = self.temp / "root"
        self.verify = self.root / "scripts/verify"
        self.verify.mkdir(parents=True)
        for name in GATE_SCRIPTS:
            shutil.copy2(VERIFY / name, self.verify / name)
        self.bin = self.temp / "bin"
        self.bin.mkdir()
        self.home = self.temp / "home"
        self.home.mkdir()
        self.tmpdir = self.temp / "tmp"
        self.tmpdir.mkdir()
        self.fixture_log = self.temp / "fixture.log"
        self.xcodebuild_args = self.temp / "xcodebuild.args"
        self.boot_log = self.temp / "boot.log"
        self.codesign_args = self.temp / "codesign.args"
        self.write_stub("xcodebuild", """#!/bin/sh
if [ "${1:-}" = "-version" ]; then
  printf 'Xcode 27.3\\nBuild version 27C47\\n'
  exit 0
fi
printf '%s\\n' "$*" >> "$FIXTURE_XCODEBUILD_ARGS"
scheme=""
derived=""
previous=""
for argument in "$@"; do
  if [ "$previous" = "-scheme" ]; then
    scheme="$argument"
  elif [ "$previous" = "-derivedDataPath" ]; then
    derived="$argument"
  fi
  previous="$argument"
done
if [ "$scheme" = "MarinerMac" ] && [ -n "$derived" ] && [ ! -x "$derived/Build/Products/Debug/MarinerMac.app/Contents/MacOS/MarinerMac" ]; then
  mkdir -p "$derived/Build/Products/Debug/MarinerMac.app/Contents/MacOS"
  printf '#!/bin/sh\\nexit 0\\n' > "$derived/Build/Products/Debug/MarinerMac.app/Contents/MacOS/MarinerMac"
  chmod +x "$derived/Build/Products/Debug/MarinerMac.app/Contents/MacOS/MarinerMac"
fi
while IFS= read -r line || [ -n "$line" ]; do
  printf '%s\\n' "$line"
done < "$FIXTURE_LOG"
exit "${FIXTURE_XCODEBUILD_STATUS:-0}"
""")
        self.write_stub("xcrun", """#!/bin/sh
if [ "$1" = "swift" ]; then
  printf '%s\\n' "${FIXTURE_SESSION_STATE:-unlocked}"
  exit 0
fi
if [ "$1" = "simctl" ] && [ "$2" = "list" ]; then
  printf '%s\\n' '{"runtimes":[{"name":"iOS 27.3","version":"27.3","identifier":"runtime","isAvailable":true,"supportedDeviceTypes":[{"productFamily":"iPhone","identifier":"phone"}]}]}'
  exit 0
fi
if [ "$1" = "simctl" ] && [ "$2" = "create" ] && [ "$4" = "phone" ] && [ "$5" = "runtime" ]; then
  echo FIXTURE-SIM
  exit 0
fi
if [ "$1" = "simctl" ] && [ "$2" = "boot" ] && [ "$3" = "FIXTURE-SIM" ]; then
  printf 'boot %s\\n' "$3" >> "$FIXTURE_BOOT_LOG"
  if [ -n "${FIXTURE_BOOT_TRAP_LOG:-}" ]; then
    trap 'printf "signalled\\n" >> "$FIXTURE_BOOT_TRAP_LOG"; exit 143' TERM INT
    printf 'started\\n' >> "$FIXTURE_BOOT_TRAP_LOG"
    sleep "${FIXTURE_BOOT_SLEEP:-0}"
    printf 'finished\\n' >> "$FIXTURE_BOOT_TRAP_LOG"
  fi
  exit 0
fi
if [ "$1" = "simctl" ] && [ "$2" = "delete" ] && [ "$3" = "FIXTURE-SIM" ]; then
  echo deleted >> "$FIXTURE_LOG.cleanup"
  exit "${FIXTURE_DELETE_STATUS:-0}"
fi
exit 1
""")
        self.write_stub("codesign", """#!/bin/sh
printf '%s\\n' "$*" >> "$FIXTURE_CODESIGN_ARGS"
case " $* " in
  *" --verify "*) exit 0 ;;
  *" -dv "*)
    printf 'Signature=%s\\n' "${FIXTURE_SIGNATURE:-adhoc}"
    printf 'TeamIdentifier=%s\\n' "${FIXTURE_TEAM_IDENTIFIER:-not set}"
    exit 0
    ;;
  *" --entitlements "*)
    printf '%s\\n' '<?xml version="1.0" encoding="UTF-8"?>'
    printf '%s\\n' '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    printf '%s\\n' '<plist version="1.0"><dict>'
    printf '%s\\n' '<key>com.apple.security.app-sandbox</key><true/>'
    if [ "${FIXTURE_BAD_ENTITLEMENTS:-0}" != 1 ]; then
      printf '%s\\n' '<key>com.apple.security.network.client</key><true/>'
    fi
    printf '%s\\n' '</dict></plist>'
    exit 0
    ;;
esac
exit 1
""")
        self.write_stub("xcodegen", """#!/bin/sh
if [ "${FIXTURE_XCODEGEN_FAIL:-0}" = 1 ]; then
  exit 7
fi
printf '%s\\n' "$PWD" > "$FIXTURE_XCODEGEN_CWD"
if [ -e "$PWD/Mariner.xcodeproj" ]; then
  echo present > "$FIXTURE_XCODEGEN_PREEXISTING"
else
  echo absent > "$FIXTURE_XCODEGEN_PREEXISTING"
fi
{
  for entry in * .[!.]*; do
    if [ -e "$entry" ] || [ -L "$entry" ]; then
      printf '%s\\n' "$entry"
    fi
  done
} > "$FIXTURE_XCODEGEN_LISTING"
mkdir -p Mariner.xcodeproj
while IFS= read -r line || [ -n "$line" ]; do
  printf '%s\\n' "$line"
done < "$FIXTURE_GENERATED_PBXPROJ" > Mariner.xcodeproj/project.pbxproj
""")

    def write_stub(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def environment(self):
        env = dict(os.environ)
        for key in (
            "MARINER_SHARED_BUILD_PLAN",
            "MARINER_VERIFY_RUN_ID",
            "GITHUB_ACTIONS",
            "CI",
        ):
            env.pop(key, None)
        env["PATH"] = f"{self.bin}:{env.get('PATH', '')}"
        env["HOME"] = str(self.home)
        env["TMPDIR"] = str(self.tmpdir)
        env["FIXTURE_LOG"] = str(self.fixture_log)
        env["FIXTURE_XCODEBUILD_ARGS"] = str(self.xcodebuild_args)
        env["FIXTURE_BOOT_LOG"] = str(self.boot_log)
        env["FIXTURE_CODESIGN_ARGS"] = str(self.codesign_args)
        return env

    def set_fixture(self, text):
        self.fixture_log.write_text(text)

    def run_gate(self, gate, env=None):
        return subprocess.run(
            ["bash", str(self.verify / gate)],
            cwd=self.root,
            env=env or self.environment(),
            capture_output=True,
            text=True,
        )

    def xcodebuild_invocations(self):
        if not self.xcodebuild_args.exists():
            return []
        return self.xcodebuild_args.read_text().splitlines()

    def derived_argument(self, invocation):
        parts = invocation.split()
        return parts[parts.index("-derivedDataPath") + 1]

    def cleanup_lines(self):
        cleanup = Path(f"{self.fixture_log}.cleanup")
        if not cleanup.exists():
            return []
        return cleanup.read_text().splitlines()

    def populate_evidence(self, derived):
        files = {
            derived / "Logs/Test/Diagnostic.xcresult/Info.plist": "diagnostic-bundle\n",
            derived / "Build/Products/Debug/unrelated-earlier-evidence.txt": "earlier-evidence\n",
        }
        for path, text in files.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        return files

    def assert_evidence_preserved(self, files):
        for path, text in files.items():
            self.assertTrue(path.exists(), f"missing evidence: {path}")
            self.assertEqual(path.read_text(), text)

    def macos_test_derived(self, env):
        if env.get("GITHUB_ACTIONS") == "true":
            return self.root / ".build/DerivedDataMacTests"
        digest = hashlib.sha256(str(self.root).encode("utf-8")).hexdigest()[:16]
        return self.home / "Library/Developer/Xcode/DerivedData" / f"MarinerMacTests-{digest}"


class ProjectDriftTests(BuildGateTestCase):
    def prepare_project(self, tracked_text):
        (self.root / "project.yml").write_text("name: Mariner\n")
        project = self.root / "Mariner.xcodeproj/project.pbxproj"
        project.parent.mkdir(parents=True)
        project.write_text(tracked_text)
        source = self.root / "Mariner/Fixture.swift"
        source.parent.mkdir()
        source.write_text("struct Fixture {}\n")
        return project

    def drift_environment(self, generated_text):
        generated = self.temp / "generated.pbxproj"
        generated.write_text(generated_text)
        env = self.environment()
        env["FIXTURE_GENERATED_PBXPROJ"] = str(generated)
        env["FIXTURE_XCODEGEN_CWD"] = str(self.temp / "xcodegen-cwd")
        env["FIXTURE_XCODEGEN_PREEXISTING"] = str(self.temp / "xcodegen-preexisting")
        env["FIXTURE_XCODEGEN_LISTING"] = str(self.temp / "xcodegen-listing")
        return env

    def test_success_generates_in_isolated_mirror_without_touching_project(self):
        project = self.prepare_project("TRACKED\n")
        before = project.read_bytes()
        before_mtime = project.stat().st_mtime_ns
        env = self.drift_environment("TRACKED\n")
        result = self.run_gate("project-drift.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("OK - Mariner.xcodeproj matches project.yml", result.stdout)
        self.assertEqual(project.read_bytes(), before)
        self.assertEqual(project.stat().st_mtime_ns, before_mtime)
        mirror = Path(Path(env["FIXTURE_XCODEGEN_CWD"]).read_text().strip())
        self.assertNotEqual(mirror, self.root)
        self.assertTrue(str(mirror).startswith(str(self.tmpdir)))
        self.assertFalse(mirror.exists(), "temporary mirror was not cleaned up")
        self.assertEqual(Path(env["FIXTURE_XCODEGEN_PREEXISTING"]).read_text().strip(), "absent")
        listing = Path(env["FIXTURE_XCODEGEN_LISTING"]).read_text().splitlines()
        self.assertIn("Mariner", listing)
        self.assertIn("project.yml", listing)
        self.assertFalse((self.root / ".build/verify-logs/project-drift.diff").exists())

    def test_drift_fails_without_replacing_or_mutating_tracked_project(self):
        project = self.prepare_project("TRACKED\n")
        env = self.drift_environment("GENERATED\n")
        result = self.run_gate("project-drift.sh", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Mariner.xcodeproj is stale; run: xcodegen generate", result.stderr)
        self.assertEqual(project.read_bytes(), b"TRACKED\n")
        diff = self.root / ".build/verify-logs/project-drift.diff"
        self.assertTrue(diff.exists())
        self.assertIn("GENERATED", diff.read_text())
        mirror = Path(Path(env["FIXTURE_XCODEGEN_CWD"]).read_text().strip())
        self.assertFalse(mirror.exists())

    def test_xcodegen_failure_leaves_tracked_project_untouched(self):
        project = self.prepare_project("TRACKED\n")
        env = self.drift_environment("GENERATED\n")
        env["FIXTURE_XCODEGEN_FAIL"] = "1"
        before_mtime = project.stat().st_mtime_ns
        result = self.run_gate("project-drift.sh", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("xcodegen generate failed for project-drift", result.stderr)
        self.assertEqual(project.read_bytes(), b"TRACKED\n")
        self.assertEqual(project.stat().st_mtime_ns, before_mtime)


class IOSBuildTests(BuildGateTestCase):
    def test_standalone_build_ignores_unset_shared_plan(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        result = self.run_gate("ios-build.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        invocations = self.xcodebuild_invocations()
        self.assertEqual(len(invocations), 1)
        self.assertIn("generic/platform=iOS Simulator", invocations[0])
        self.assertIn("CODE_SIGNING_ALLOWED=NO", invocations[0])
        self.assertTrue(invocations[0].endswith(" build"))
        self.assertEqual(
            self.derived_argument(invocations[0]),
            str(self.root / ".build/DerivedData"),
        )
        self.assertFalse((self.root / ".build/DerivedDataTests").exists())

    def test_standalone_warning_fails_gate(self):
        self.set_fixture("Fixture.swift:1:1: warning: fixture warning\n" + BUILD_SUCCESS_LOG)
        result = self.run_gate("ios-build.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("compiler warnings are treated as failures in ios-build", result.stderr)

    def test_shared_plan_builds_test_derived_and_writes_receipt(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        env = self.environment()
        env["MARINER_SHARED_BUILD_PLAN"] = "ios-debug-sim"
        env["MARINER_VERIFY_RUN_ID"] = "run-123"
        result = self.run_gate("ios-build.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        invocations = self.xcodebuild_invocations()
        self.assertEqual(len(invocations), 1)
        self.assertEqual(
            self.derived_argument(invocations[0]),
            str(self.root / ".build/DerivedDataTests"),
        )
        receipt = self.root / ".build/DerivedDataTests/.mariner-gate-receipt-ios-build"
        self.assertEqual(receipt.read_text(), "gate=ios-build\nrun=run-123\n")
        self.assertFalse((self.root / ".build/DerivedData").exists())

        self.set_fixture("Fixture.swift:1:1: warning: fixture warning\n" + BUILD_SUCCESS_LOG)
        failed = self.run_gate("ios-build.sh", env)
        self.assertNotEqual(failed.returncode, 0)
        self.assertFalse(receipt.exists(), "failed producer left a reusable receipt")

    def test_shared_plan_requires_run_id_before_building(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        env = self.environment()
        env["MARINER_SHARED_BUILD_PLAN"] = "ios-debug-sim"
        result = self.run_gate("ios-build.sh", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requires a non-empty MARINER_VERIFY_RUN_ID", result.stderr)
        self.assertEqual(self.xcodebuild_invocations(), [])


class IOSTestTests(BuildGateTestCase):
    def test_standalone_preboots_and_deletes_disposable_simulator(self):
        derived = self.root / ".build/DerivedDataTests"
        derived.mkdir(parents=True)
        sentinel = derived / "existing-cache"
        sentinel.write_text("keep")
        self.set_fixture(PASSED_TEST_LOG)
        result = self.run_gate("ios-test.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        invocations = self.xcodebuild_invocations()
        self.assertEqual(len(invocations), 1)
        self.assertIn("platform=iOS Simulator,id=FIXTURE-SIM", invocations[0])
        self.assertIn("CODE_SIGNING_ALLOWED=NO", invocations[0])
        self.assertTrue(invocations[0].endswith(" test"))
        self.assertEqual(self.derived_argument(invocations[0]), str(derived))
        self.assertEqual(self.boot_log.read_text().splitlines(), ["boot FIXTURE-SIM"])
        self.assertEqual(self.cleanup_lines(), ["deleted"])
        self.assertTrue(sentinel.exists(), "standalone test must keep its build cache")

    def test_failed_test_still_deletes_disposable_simulator(self):
        self.set_fixture("Test run with 1 test in 1 suite failed after 0.010 seconds.\n")
        result = self.run_gate("ios-test.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.cleanup_lines(), ["deleted"])

    def test_cleanup_failure_fails_passing_gate(self):
        self.set_fixture(PASSED_TEST_LOG)
        env = self.environment()
        env["FIXTURE_DELETE_STATUS"] = "1"
        result = self.run_gate("ios-test.sh", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not delete disposable simulator FIXTURE-SIM", result.stderr)
        self.assertEqual(self.cleanup_lines(), ["deleted"])
        self.assertNotIn("OK - iOS app tests passed", result.stdout)

    def test_cleanup_failure_after_test_failure_still_reports_error(self):
        self.set_fixture("** TEST SUCCEEDED **\n")
        env = self.environment()
        env["FIXTURE_DELETE_STATUS"] = "1"
        result = self.run_gate("ios-test.sh", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("did not run any passing Swift Testing tests", result.stderr)
        self.assertIn("could not delete disposable simulator FIXTURE-SIM", result.stderr)
        self.assertEqual(self.cleanup_lines(), ["deleted"])

    def test_cleanup_waits_for_boot_helper_without_signalling(self):
        self.set_fixture(PASSED_TEST_LOG)
        env = self.environment()
        boot_trap_log = self.temp / "boot-trap.log"
        env["FIXTURE_BOOT_TRAP_LOG"] = str(boot_trap_log)
        env["FIXTURE_BOOT_SLEEP"] = "0.2"
        result = self.run_gate("ios-test.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(boot_trap_log.read_text().splitlines(), ["started", "finished"])
        self.assertEqual(self.cleanup_lines(), ["deleted"])

    def test_shared_plan_reuses_matching_producer_receipt(self):
        derived = self.root / ".build/DerivedDataTests"
        derived.mkdir(parents=True)
        sentinel = derived / "producer-product"
        sentinel.write_text("keep")
        (derived / ".mariner-gate-receipt-ios-build").write_text(
            "gate=ios-build\nrun=run-1\n"
        )
        env = self.environment()
        env["MARINER_SHARED_BUILD_PLAN"] = "ios-debug-sim"
        env["MARINER_VERIFY_RUN_ID"] = "run-1"
        self.set_fixture(PASSED_TEST_LOG)
        result = self.run_gate("ios-test.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(sentinel.exists(), "valid shared build was cleaned")
        self.assertEqual(self.cleanup_lines(), ["deleted"])
        self.assertEqual(
            self.derived_argument(self.xcodebuild_invocations()[0]),
            str(derived),
        )

    def test_shared_plan_retains_evidence_and_fails_closed_without_receipt(self):
        derived = self.root / ".build/DerivedDataTests"
        cases = (
            ("missing", None),
            ("stale-run", "gate=ios-build\nrun=older-run\n"),
            ("wrong-gate", "gate=macos-build\nrun=run-1\n"),
            ("malformed", "not a receipt\n"),
        )
        for label, receipt_text in cases:
            with self.subTest(label=label):
                if derived.exists():
                    shutil.rmtree(derived)
                derived.mkdir(parents=True)
                evidence = self.populate_evidence(derived)
                receipt = derived / ".mariner-gate-receipt-ios-build"
                if receipt_text is not None:
                    receipt.write_text(receipt_text)
                env = self.environment()
                env["MARINER_SHARED_BUILD_PLAN"] = "ios-debug-sim"
                env["MARINER_VERIFY_RUN_ID"] = "run-1"
                self.set_fixture(PASSED_TEST_LOG)
                result = self.run_gate("ios-test.sh", env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("ios-test requires a valid ios-build receipt", result.stderr)
                self.assertIn("producer did not pass this run", result.stderr)
                self.assertIn("derived data retained", result.stderr)
                self.assertEqual(self.xcodebuild_invocations(), [])
                self.assertEqual(self.cleanup_lines(), [])
                self.assert_evidence_preserved(evidence)
                if receipt_text is not None:
                    self.assertEqual(receipt.read_text(), receipt_text)
                else:
                    self.assertFalse(receipt.exists())
        self.assertFalse(self.boot_log.exists())

    def test_shared_plan_requires_run_id_before_creating_simulator(self):
        env = self.environment()
        env["MARINER_SHARED_BUILD_PLAN"] = "ios-debug-sim"
        self.set_fixture(PASSED_TEST_LOG)
        result = self.run_gate("ios-test.sh", env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requires a non-empty MARINER_VERIFY_RUN_ID", result.stderr)
        self.assertEqual(self.cleanup_lines(), [])


class MacOSBuildTests(BuildGateTestCase):
    def test_standalone_verifies_signature_and_entitlements(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        result = self.run_gate("macos-build.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        invocation = self.xcodebuild_invocations()[0]
        self.assertIn("platform=macOS", invocation)
        self.assertTrue(invocation.endswith(" build"))
        self.assertEqual(
            self.derived_argument(invocation),
            str(self.root / ".build/DerivedDataMac"),
        )
        checks = self.codesign_args.read_text()
        self.assertIn("--verify --strict", checks)
        self.assertIn("-dv --verbose=4", checks)
        self.assertIn("-d --entitlements - --xml", checks)

    def test_signature_and_sandbox_failures_still_fail(self):
        cases = (
            ("entitlements", {"FIXTURE_BAD_ENTITLEMENTS": "1"}, "missing entitlement"),
            ("adhoc", {"FIXTURE_SIGNATURE": "Developer ID"}, "must be ad hoc signed"),
            ("team", {"FIXTURE_TEAM_IDENTIFIER": "ABCDE12345"}, "must not embed a development team"),
        )
        for label, overrides, message in cases:
            with self.subTest(label=label):
                self.set_fixture(BUILD_SUCCESS_LOG)
                env = self.environment()
                env.update(overrides)
                result = self.run_gate("macos-build.sh", env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_shared_plan_uses_hosted_derived_path_and_receipt(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        env = self.environment()
        env["MARINER_SHARED_BUILD_PLAN"] = "mac-debug"
        env["MARINER_VERIFY_RUN_ID"] = "run-mac"
        result = self.run_gate("macos-build.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        derived = self.macos_test_derived(env)
        invocation = self.xcodebuild_invocations()[0]
        self.assertEqual(self.derived_argument(invocation), str(derived))
        self.assertFalse((self.root / ".build/DerivedDataMac").exists())
        receipt = derived / ".mariner-gate-receipt-macos-build"
        self.assertEqual(receipt.read_text(), "gate=macos-build\nrun=run-mac\n")

    def test_shared_plan_uses_ci_artifact_path(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        env = self.environment()
        env["GITHUB_ACTIONS"] = "true"
        env["MARINER_SHARED_BUILD_PLAN"] = "mac-debug"
        env["MARINER_VERIFY_RUN_ID"] = "run-ci"
        result = self.run_gate("macos-build.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        derived = self.root / ".build/DerivedDataMacTests"
        self.assertEqual(
            self.derived_argument(self.xcodebuild_invocations()[0]),
            str(derived),
        )
        self.assertEqual(
            (derived / ".mariner-gate-receipt-macos-build").read_text(),
            "gate=macos-build\nrun=run-ci\n",
        )


class MacOSTestTests(BuildGateTestCase):
    def test_unlocked_gui_session_guard_is_preserved(self):
        self.set_fixture(PASSED_TEST_LOG)
        locked_env = self.environment()
        locked_env["FIXTURE_SESSION_STATE"] = "locked"
        locked = self.run_gate("macos-test.sh", locked_env)
        self.assertNotEqual(locked.returncode, 0)
        self.assertIn("requires an unlocked macOS GUI session", locked.stderr)
        self.assertEqual(self.xcodebuild_invocations(), [])

        unknown_env = self.environment()
        unknown_env["FIXTURE_SESSION_STATE"] = "unknown"
        unknown = self.run_gate("macos-test.sh", unknown_env)
        self.assertEqual(unknown.returncode, 0, unknown.stderr)
        self.assertIn("unable to read macOS GUI session lock state", unknown.stderr)

    def test_shared_plan_reuses_matching_producer_receipt(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        build_env = self.environment()
        build_env["MARINER_SHARED_BUILD_PLAN"] = "mac-debug"
        build_env["MARINER_VERIFY_RUN_ID"] = "run-shared"
        built = self.run_gate("macos-build.sh", build_env)
        self.assertEqual(built.returncode, 0, built.stderr)
        derived = self.macos_test_derived(build_env)
        sentinel = derived / "producer-product"
        sentinel.write_text("keep")

        self.set_fixture(PASSED_TEST_LOG)
        result = self.run_gate("macos-test.sh", build_env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(sentinel.exists(), "valid shared build was cleaned")
        self.assertIn(f"Hosted test DerivedData: {derived}", result.stdout)
        invocations = self.xcodebuild_invocations()
        self.assertTrue(invocations[-1].endswith(" test"))
        self.assertEqual(self.derived_argument(invocations[-1]), str(derived))

    def test_shared_plan_retains_evidence_and_fails_closed_without_receipt(self):
        derived = self.macos_test_derived(self.environment())
        cases = (
            ("missing", None),
            ("stale-run", "gate=macos-build\nrun=older-run\n"),
            ("wrong-gate", "gate=ios-build\nrun=run-1\n"),
        )
        for label, receipt_text in cases:
            with self.subTest(label=label):
                if derived.exists():
                    shutil.rmtree(derived)
                derived.mkdir(parents=True)
                evidence = self.populate_evidence(derived)
                receipt = derived / ".mariner-gate-receipt-macos-build"
                if receipt_text is not None:
                    receipt.write_text(receipt_text)
                env = self.environment()
                env["MARINER_SHARED_BUILD_PLAN"] = "mac-debug"
                env["MARINER_VERIFY_RUN_ID"] = "run-1"
                self.set_fixture(PASSED_TEST_LOG)
                result = self.run_gate("macos-test.sh", env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("macos-test requires a valid macos-build receipt", result.stderr)
                self.assertIn("producer did not pass this run", result.stderr)
                self.assertIn("derived data retained", result.stderr)
                self.assertEqual(self.xcodebuild_invocations(), [])
                self.assert_evidence_preserved(evidence)
                if receipt_text is not None:
                    self.assertEqual(receipt.read_text(), receipt_text)
                else:
                    self.assertFalse(receipt.exists())

    def test_shared_plan_ci_path_reuses_matching_receipt(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        env = self.environment()
        env["GITHUB_ACTIONS"] = "true"
        env["MARINER_SHARED_BUILD_PLAN"] = "mac-debug"
        env["MARINER_VERIFY_RUN_ID"] = "run-ci"
        built = self.run_gate("macos-build.sh", env)
        self.assertEqual(built.returncode, 0, built.stderr)
        derived = self.root / ".build/DerivedDataMacTests"
        sentinel = derived / "producer-product"
        sentinel.write_text("keep")
        self.set_fixture(PASSED_TEST_LOG)
        result = self.run_gate("macos-test.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(sentinel.exists())
        self.assertEqual(
            self.derived_argument(self.xcodebuild_invocations()[-1]),
            str(derived),
        )


class ScopeListRegressionTests(unittest.TestCase):
    APP_GATES = ["guards", "ios-build", "ios-test", "ui-test", "release-build"]
    KIT_GATES = ["guards", "kit-test", "coverage"]
    MAC_GATES = ["guards", "macos-build", "macos-test"]

    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.repo = Path(cls.temp.name) / "root"
        verify = cls.repo / "scripts/verify"
        verify.mkdir(parents=True)
        shutil.copy2(ROOT / "scripts/verify.sh", cls.repo / "scripts/verify.sh")
        shutil.copy2(ROOT / "scripts/verify/lib.sh", verify / "lib.sh")
        subprocess.run(["git", "init", "-q"], cwd=cls.repo, check=True)
        subprocess.run(["git", "add", "scripts"], cwd=cls.repo, check=True)
        subprocess.run(
            [
                "git",
                "-c", "user.name=Harness Test",
                "-c", "user.email=harness@example.com",
                "-c", "commit.gpgsign=false",
                "commit", "-qm", "fixture",
            ],
            cwd=cls.repo,
            check=True,
        )

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def environment(self):
        env = dict(os.environ)
        for key in (
            "MARINER_UI_ONLY_TEST",
            "MARINER_UI_TESTS",
            "MARINER_UI_REQUIRE_ALL",
            "MARINER_SHARED_BUILD_PLAN",
            "MARINER_VERIFY_RUN_ID",
            "CI",
            "GITHUB_ACTIONS",
        ):
            env.pop(key, None)
        return env

    def gates_for(self, relative_path):
        target = self.repo / relative_path
        target.parent.mkdir(parents=True, exist_ok=True)
        created = not target.exists()
        if created:
            target.write_text("fixture\n", encoding="utf-8")
        try:
            result = subprocess.run(
                ["bash", "scripts/verify.sh", "--base=HEAD", "--list"],
                cwd=self.repo,
                env=self.environment(),
                capture_output=True,
                text=True,
            )
        finally:
            if created:
                target.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        line = next(
            entry
            for entry in result.stdout.splitlines()
            if entry.startswith("Gates:")
        )
        return line.split(":", 1)[1].split()

    def test_ui_harness_and_partition_files_select_all_ios_gates(self):
        for path in (
            "scripts/verify/ui_evidence.py",
            "scripts/verify/ui_partition.py",
            "scripts/verify/ui_scheduler.py",
            "scripts/verify/ui_future_helper.py",
            "scripts/verify/ui_fixture.py",
            "scripts/verify/ui-test.sh",
            "scripts/verify/test_ui_harness.py",
            "scripts/verify/PlaybackFixture.swift",
            "scripts/ci/ui_partitions.json",
            "MarinerTests/ViewRenderingTests.swift",
            "Mariner/Features/Home/HomeView.swift",
        ):
            with self.subTest(path=path):
                self.assertEqual(self.gates_for(path), self.APP_GATES)

    def test_new_harness_tests_select_their_scopes(self):
        self.assertEqual(
            self.gates_for("scripts/verify/test_build_gates.py"),
            [
                "guards",
                "ios-build",
                "ios-test",
                "ui-test",
                "release-build",
                "macos-build",
                "macos-test",
                "project-drift",
            ],
        )
        self.assertEqual(
            self.gates_for("scripts/verify/test_coverage_harness.py"),
            self.KIT_GATES,
        )

    def test_existing_scopes_are_retained(self):
        self.assertEqual(self.gates_for("README.md"), ["guards"])
        self.assertEqual(
            self.gates_for("Packages/MarinerKit/Sources/Example.swift"),
            self.KIT_GATES,
        )
        self.assertEqual(
            self.gates_for("MarinerMacTests/MacResourceTests.swift"),
            self.MAC_GATES,
        )
        self.assertEqual(
            self.gates_for("scripts/verify/macos-build.sh"),
            self.MAC_GATES,
        )
        self.assertEqual(
            self.gates_for("project.yml"),
            [
                "guards",
                "ios-build",
                "ios-test",
                "ui-test",
                "release-build",
                "macos-build",
                "macos-test",
                "project-drift",
            ],
        )


class ReleaseBuildTests(BuildGateTestCase):
    def test_release_build_stays_standalone_and_release_device(self):
        self.set_fixture(BUILD_SUCCESS_LOG)
        env = self.environment()
        env["MARINER_SHARED_BUILD_PLAN"] = "ios-debug-sim,mac-debug"
        env["MARINER_VERIFY_RUN_ID"] = "run-release"
        result = self.run_gate("release-build.sh", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        invocation = self.xcodebuild_invocations()[0]
        self.assertIn("-configuration Release", invocation)
        self.assertIn("generic/platform=iOS", invocation)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", invocation)
        self.assertIn("CODE_SIGNING_REQUIRED=NO", invocation)
        self.assertTrue(invocation.endswith(" build"))
        self.assertEqual(
            self.derived_argument(invocation),
            str(self.root / ".build/DerivedDataRelease"),
        )

    def test_release_warning_fails_gate(self):
        self.set_fixture("Fixture.swift:1:1: warning: release fixture\n" + BUILD_SUCCESS_LOG)
        result = self.run_gate("release-build.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("compiler warnings are treated as failures in release-build", result.stderr)


if __name__ == "__main__":
    unittest.main()
