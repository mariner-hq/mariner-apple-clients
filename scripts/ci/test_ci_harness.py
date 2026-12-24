"""Offline failure-path tests for the isolated CI verification harness."""

import contextlib
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_CI = ROOT / "scripts/ci"
SCRIPTS_VERIFY = ROOT / "scripts/verify"
for script_path in (SCRIPTS_CI, SCRIPTS_VERIFY):
    if str(script_path) not in sys.path:
        sys.path.insert(0, str(script_path))

import aggregate_evidence
import run_lane
import ui_partition
import verify_manifest


WORKFLOW = ROOT / ".github/workflows/verify.yml"
ACTION = ROOT / ".github/actions/setup-apple-ci/action.yml"
MANIFEST = ROOT / "scripts/ci/verify_manifest.json"
UI_MANIFEST = ROOT / "scripts/ci/ui_partitions.json"


def clean_env(extra=None):
    env = dict(os.environ)
    for key in (
        "CI",
        "GITHUB_ACTIONS",
        "GITHUB_SHA",
        "GITHUB_RUN_ID",
        "GITHUB_RUN_ATTEMPT",
        "GITHUB_REPOSITORY",
        "GITHUB_REF",
        "GITHUB_EVENT_NAME",
        "GITHUB_WORKFLOW",
        "GITHUB_OUTPUT",
        "NEEDS_JSON",
        "RUNNER_OS",
        "MARINER_UI_ONLY_TEST",
        "MARINER_UI_TESTS",
        "MARINER_UI_REQUIRE_ALL",
        "MARINER_UI_PARTITION",
        "MARINER_UI_PARTITION_REPORT",
        "LANE_ID",
    ):
        env.pop(key, None)
    if extra:
        env.update(extra)
    return env


@contextlib.contextmanager
def chdir(path):
    previous = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(previous)


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def write_executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def git_fixture(repo, *args):
    env = dict(os.environ)
    env.update(
        {
            "GIT_AUTHOR_NAME": "CI Test",
            "GIT_AUTHOR_EMAIL": "ci@example.com",
            "GIT_COMMITTER_NAME": "CI Test",
            "GIT_COMMITTER_EMAIL": "ci@example.com",
            "GIT_CONFIG_NOSYSTEM": "1",
        }
    )
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )


def ui_script(partitions, enumerated):
    cases = []
    for partition in partitions:
        cases.append(
            f"  {partition['id']}) selected='{json.dumps(partition['journeys'])}' ;;"
        )
    return (
        "#!/usr/bin/env bash\n"
        "set -euo pipefail\n"
        "case \"${MARINER_UI_PARTITION:-}\" in\n"
        + "\n".join(cases)
        + "\n  *) echo 'unknown partition' >&2; exit 2 ;;\n"
        "esac\n"
        "partitions_file=\"${MARINER_UI_PARTITIONS_FILE:?}\"\n"
        "test -f \"$partitions_file\"\n"
        "mkdir -p .build/verify-logs/ui-evidence/run/results/Fake.xcresult\n"
        "printf '%s\\n' \"$partitions_file\" > .build/ui-partitions-file-env\n"
        "printf 'bundle\\n' > .build/verify-logs/ui-evidence/run/results/Fake.xcresult/Info.plist\n"
        "report=\"${MARINER_UI_PARTITION_REPORT:?}\"\n"
        "tmp=\"${report}.tmp\"\n"
        f"printf '{{\"schema\":1,\"partition\":\"%s\",\"selected\":%s,\"executed\":%s,\"passed\":%s,\"enumerated\":{json.dumps(enumerated)},\"full_union_verified\":true}}\\n' \"$MARINER_UI_PARTITION\" \"$selected\" \"$selected\" \"$selected\" > \"$tmp\"\n"
        "mv \"$tmp\" \"$report\"\n"
    )


def make_fixture(
    base,
    partitions=None,
    omitted_journeys=None,
):
    if partitions is None:
        partitions = [
            {"id": "ui-01", "journeys": ["testAlpha"]},
            {"id": "ui-02", "journeys": ["testBeta", "testGamma"]},
        ]
    root = Path(base) / "root"
    root.mkdir(parents=True)
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    manifest["ui"]["manifest"] = "scripts/ci/ui_partitions.json"
    (root / "scripts/ci").mkdir(parents=True)
    (root / "scripts/ci/verify_manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    (root / "scripts/ci/ui_partitions.json").write_text(
        json.dumps({"schema": 1, "partitions": partitions}, indent=2) + "\n",
        encoding="utf-8",
    )
    journeys = [
        journey for partition in partitions for journey in partition["journeys"]
    ]
    swift = "\n".join(
        f"    func {journey}() throws {{}}" for journey in journeys
    )
    (root / "MarinerUITests").mkdir(parents=True)
    (root / "MarinerUITests/SessionUITests.swift").write_text(
        "final class SessionUITests: XCTestCase {\n" + swift + "\n}\n",
        encoding="utf-8",
    )
    verify_lines = ["#!/usr/bin/env bash", "set -euo pipefail"]
    for gate in verify_manifest.GATE_NAMES:
        verify_lines.append(f"  add_gate {gate}")
    write_executable(root / "scripts/verify.sh", "\n".join(verify_lines) + "\n")
    for gate in verify_manifest.FIXED_GATE_IDS:
        write_executable(
            root / "scripts/verify" / f"{gate}.sh",
            "#!/usr/bin/env bash\nset -euo pipefail\necho '" + gate + " ok'\n",
        )
    enumerated = sorted(
        [j for p in partitions for j in p["journeys"]]
        + list(omitted_journeys or [])
    )
    write_executable(
        root / "scripts/verify/ui-test.sh", ui_script(partitions, enumerated)
    )
    release_dir = root / "scripts/release"
    release_dir.mkdir(parents=True)
    (release_dir / "test_release.py").write_text(
        "print('release tests ok')\n", encoding="utf-8"
    )
    (release_dir / "release.py").write_text(
        "import pathlib, sys\n"
        "print('release ok')\n"
        "if len(sys.argv) > 1 and sys.argv[1] == 'unsigned':\n"
        "    path = pathlib.Path('.build/release/unsigned-fixture/archive.xcresult')\n"
        "    path.mkdir(parents=True, exist_ok=True)\n"
        "    (path / 'Info.plist').write_text('fixture\\n', encoding='utf-8')\n",
        encoding="utf-8",
    )
    (root / ".github/workflows").mkdir(parents=True)
    (root / ".github/workflows/verify.yml").write_text(
        WORKFLOW.read_text(encoding="utf-8"), encoding="utf-8"
    )
    (root / ".github/actions/setup-apple-ci").mkdir(parents=True)
    (root / ".github/actions/setup-apple-ci/action.yml").write_text(
        ACTION.read_text(encoding="utf-8"), encoding="utf-8"
    )
    git_fixture(root, "init", "-q")
    git_fixture(root, "add", ".")
    git_fixture(root, "commit", "-q", "-m", "fixture")
    head = git_fixture(root, "rev-parse", "HEAD").stdout.strip()
    return root, head


def fixture_context(head):
    return {
        "revision": head,
        "checked_out_revision": head,
        "run_id": "4242",
        "run_attempt": "3",
        "repository": "mariner-hq/mariner-apple-clients",
        "ref": "refs/heads/main",
        "event_name": "push",
        "workflow": "Verify",
    }


def fixture_env(root, head, runner_os="macOS", extra=None):
    env = clean_env(
        {
            "GITHUB_ACTIONS": "true",
            "GITHUB_SHA": head,
            "GITHUB_RUN_ID": "4242",
            "GITHUB_RUN_ATTEMPT": "3",
            "GITHUB_REPOSITORY": "mariner-hq/mariner-apple-clients",
            "GITHUB_REF": "refs/heads/main",
            "GITHUB_EVENT_NAME": "push",
            "GITHUB_WORKFLOW": "Verify",
            "GITHUB_OUTPUT": str(root / "github-output.txt"),
            "RUNNER_OS": runner_os,
        }
    )
    if extra:
        env.update(extra)
    return env


def concrete_bundle(pattern):
    return pattern.replace("*", "fixture")


class FixtureMixin:
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.root, self.head = make_fixture(self.temp)

    def load(self):
        return verify_manifest.load_manifest(
            "scripts/ci/verify_manifest.json", self.root
        )


class ManifestTests(FixtureMixin, unittest.TestCase):
    def test_repository_plan_covers_every_required_gate_and_release_check(self):
        manifest = verify_manifest.load_manifest(
            "scripts/ci/verify_manifest.json", ROOT
        )
        verify_manifest.validate_repository(
            manifest, workflow_path=".github/workflows/verify.yml"
        )
        resolved, ordered = verify_manifest.resolve_lanes(manifest)
        self.assertEqual(sorted(resolved), sorted(ordered))
        self.assertEqual(len(ordered), len(set(ordered)))
        self.assertEqual(
            manifest["ui"]["partitions_file_env"],
            verify_manifest.UI_PARTITIONS_FILE_ENV,
        )
        self.assertEqual(
            manifest["ui"]["manifest"], "scripts/ci/ui_partitions.json"
        )
        gates = sorted(
            {lane["gate"] for lane in resolved.values() if lane["gate"]}
        )
        self.assertEqual(gates, sorted(verify_manifest.GATE_NAMES))
        self.assertEqual(
            resolved["release-tooling"]["command"],
            ["python3", "-B", "scripts/release/test_release.py"],
        )
        self.assertEqual(
            resolved["unsigned-archive"]["command"],
            ["python3", "scripts/release/release.py", "unsigned"],
        )
        partitions = manifest["ui"]["partitions"]
        self.assertEqual(len(partitions), 4)
        self.assertEqual(manifest["max_parallel"], 5)
        self.assertEqual(manifest["max_parallel"], verify_manifest.MAX_PARALLEL_LIMIT)
        counts = [len(partition["journeys"]) for partition in partitions]
        self.assertLessEqual(max(counts) - min(counts), 1)
        self.assertLessEqual(max(counts), 7)
        self.assertEqual(sum(counts), len(verify_manifest.discover_ui_journeys(ROOT)))
        for lane in resolved.values():
            expected_runner = (
                verify_manifest.RUNNER_UBUNTU
                if lane["id"] == "release-tooling"
                else verify_manifest.RUNNER_XCODE
            )
            self.assertEqual(lane["runner"], expected_runner)
        outputs = verify_manifest.plan_outputs(manifest)
        matrix = json.loads(outputs["matrix"])
        include = matrix["include"]
        self.assertEqual(len(include), len(ordered))
        self.assertEqual(len({entry["id"] for entry in include}), len(ordered))
        self.assertEqual(outputs["max_parallel"], "5")
        diagnostics = [
            entry["id"] for entry in include if entry["diagnostics"] == "true"
        ]
        self.assertEqual(
            sorted(diagnostics),
            sorted(
                ["ios-test", "macos-test", "unsigned-archive"]
                + [partition["id"] for partition in partitions]
            ),
        )

    def test_plan_validation_rejects_missing_duplicate_and_unsafe_entries(self):
        base = json.loads(MANIFEST.read_text(encoding="utf-8"))
        partitions = json.loads(UI_MANIFEST.read_text(encoding="utf-8"))

        def write_case(name, manifest_value, partitions_value=None):
            root = self.temp / name / "root"
            root.mkdir(parents=True)
            (root / "scripts/ci").mkdir(parents=True)
            (root / "scripts/ci/verify_manifest.json").write_text(
                json.dumps(manifest_value), encoding="utf-8"
            )
            (root / "scripts/ci/ui_partitions.json").write_text(
                json.dumps(partitions_value or partitions), encoding="utf-8"
            )
            return root

        def expect_load_error(name, manifest_value):
            root = write_case(name, manifest_value)
            with self.assertRaises(verify_manifest.ManifestError):
                verify_manifest.load_manifest(
                    "scripts/ci/verify_manifest.json", root
                )

        too_many = copy.deepcopy(base)
        too_many["max_parallel"] = 6
        expect_load_error("cap", too_many)

        missing_lane = copy.deepcopy(base)
        missing_lane["lanes"] = [
            lane for lane in missing_lane["lanes"] if lane["id"] != "coverage"
        ]
        expect_load_error("missing", missing_lane)

        duplicate_lane = copy.deepcopy(base)
        duplicate_lane["lanes"][1]["id"] = duplicate_lane["lanes"][0]["id"]
        expect_load_error("duplicate", duplicate_lane)

        wrong_runner = copy.deepcopy(base)
        for lane in wrong_runner["lanes"]:
            if lane["id"] == "release-tooling":
                lane["runner"] = "xcode-27"
        expect_load_error("runner", wrong_runner)

        wrong_xcodegen = copy.deepcopy(base)
        for lane in wrong_xcodegen["lanes"]:
            if lane["id"] == "project-drift":
                lane["xcodegen"] = False
        expect_load_error("xcodegen", wrong_xcodegen)

        bad_env = copy.deepcopy(base)
        bad_env["ui"]["partition_env"] = "MARINER_UI_TESTS"
        expect_load_error("env", bad_env)

        bad_partitions_env = copy.deepcopy(base)
        bad_partitions_env["ui"]["partitions_file_env"] = "MARINER_UI_TESTS"
        expect_load_error("partitions-env", bad_partitions_env)

        bad_order = copy.deepcopy(base)
        bad_order["lane_order"] = bad_order["lane_order"][:-1]
        expect_load_error("order", bad_order)

        duplicate_ui_partition = copy.deepcopy(partitions)
        duplicate_ui_partition["partitions"][1]["id"] = "ui-01"
        root = write_case("dupui2", base, duplicate_ui_partition)
        with self.assertRaises(verify_manifest.ManifestError):
            verify_manifest.load_manifest(
                "scripts/ci/verify_manifest.json", root
            )

        overlapping_ui = copy.deepcopy(partitions)
        overlapping_ui["partitions"][1]["journeys"].append(
            overlapping_ui["partitions"][0]["journeys"][0]
        )
        root = write_case("overlap", base, overlapping_ui)
        with self.assertRaises(verify_manifest.ManifestError):
            verify_manifest.load_manifest(
                "scripts/ci/verify_manifest.json", root
            )

        empty_ui = copy.deepcopy(partitions)
        empty_ui["partitions"][0]["journeys"] = []
        root = write_case("emptyui", base, empty_ui)
        with self.assertRaises(verify_manifest.ManifestError):
            verify_manifest.load_manifest(
                "scripts/ci/verify_manifest.json", root
            )

        unsafe_path = copy.deepcopy(base)
        unsafe_path["ui"]["manifest"] = "../outside.json"
        expect_load_error("unsafe", unsafe_path)

        root = self.temp / "dup-json" / "root"
        (root / "scripts/ci").mkdir(parents=True)
        (root / "scripts/ci/verify_manifest.json").write_text(
            '{"schema": 1, "schema": 1}', encoding="utf-8"
        )
        with self.assertRaises(verify_manifest.ManifestError):
            verify_manifest.load_manifest(
                "scripts/ci/verify_manifest.json", root
            )

    def test_ui_coverage_rejects_missing_extra_and_duplicate_journeys(self):
        manifest = self.load()
        (self.root / "MarinerUITests/SessionUITests.swift").write_text(
            "final class SessionUITests: XCTestCase {\n"
            "    func testAlpha() {}\n"
            "    func testBeta() {}\n"
            "}\n",
            encoding="utf-8",
        )
        with self.assertRaisesRegex(verify_manifest.ManifestError, "missing"):
            verify_manifest.validate_ui_coverage(manifest)
        (self.root / "MarinerUITests/SessionUITests.swift").write_text(
            "final class SessionUITests: XCTestCase {\n"
            "    func testAlpha() {}\n"
            "    func testBeta() {}\n"
            "    func testGamma() {}\n"
            "    func testExtra() {}\n"
            "}\n",
            encoding="utf-8",
        )
        with self.assertRaisesRegex(verify_manifest.ManifestError, "extra"):
            verify_manifest.validate_ui_coverage(manifest)
        duplicate = json.loads(
            (self.root / "scripts/ci/ui_partitions.json").read_text()
        )
        duplicate["partitions"][1]["journeys"].append("testAlpha")
        (self.root / "scripts/ci/ui_partitions.json").write_text(
            json.dumps(duplicate), encoding="utf-8"
        )
        with self.assertRaisesRegex(verify_manifest.ManifestError, "duplicate"):
            self.load()

    def test_validate_command_reports_plan_and_commands(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            result = verify_manifest.command_validate(
                ROOT,
                "scripts/ci/verify_manifest.json",
                ".github/workflows/verify.yml",
            )
        self.assertEqual(result, 0)
        text = output.getvalue()
        self.assertIn("ten local gates and both release checks", text)
        self.assertIn(
            "unsigned-archive: python3 scripts/release/release.py unsigned",
            text,
        )
        self.assertIn(
            "release-tooling: python3 -B scripts/release/test_release.py",
            text,
        )
        workflow = WORKFLOW.read_text(encoding="utf-8")
        for broken in (
            workflow.replace("if: always()", "if: false"),
            workflow + "\n# MARINER_UI_TESTS=testAlpha\n",
            workflow
            + "\n# MARINER_UI_PARTITIONS_FILE=scripts/ci/ui_partitions.json\n",
            workflow.replace(
                "  lane:\n    name: ${{ matrix.id }}\n", "  lane:\n"
            ),
            workflow.replace("contents: read", "contents: write"),
        ):
            path = self.temp / ("workflow-" + sha256_bytes(broken.encode()) + ".yml")
            path.write_text(broken, encoding="utf-8")
            with patch.dict(os.environ, clean_env(), clear=True), self.assertRaises(
                verify_manifest.ManifestError
            ):
                verify_manifest.command_validate(
                    self.root,
                    "scripts/ci/verify_manifest.json",
                    str(path),
                )

    def test_json_parser_rejects_nonfinite_numbers(self):
        for text in (
            '{"x": NaN}',
            '{"x": Infinity}',
            '{"x": -Infinity}',
            '{"x": 1e999}',
        ):
            with self.subTest(text=text), self.assertRaises(
                verify_manifest.ManifestError
            ):
                verify_manifest.parse_json_strict(text, "fixture")
        self.assertEqual(
            verify_manifest.parse_json_strict('{"x": 1.5}', "fixture"),
            {"x": 1.5},
        )

    def test_plan_requires_matching_revision_run_and_attempt(self):
        env = fixture_env(self.root, self.head)
        with patch.dict(os.environ, env, clear=True):
            result = verify_manifest.command_plan(
                self.root, "scripts/ci/verify_manifest.json"
            )
        self.assertEqual(result, 0)
        lines = (self.root / "github-output.txt").read_text().splitlines()
        outputs = dict(line.split("=", 1) for line in lines)
        self.assertEqual(outputs["revision"], self.head)
        self.assertEqual(outputs["run_id"], "4242")
        self.assertEqual(outputs["run_attempt"], "3")
        matrix = json.loads(outputs["matrix"])
        self.assertEqual(len(matrix["include"]), 13)
        self.assertEqual(outputs["max_parallel"], "5")
        manifest = self.load()
        self.assertEqual(outputs["manifest_sha256"], manifest["sha256"])
        self.assertEqual(outputs["ui_manifest_sha256"], manifest["ui"]["sha256"])

        for mutation in (
            {"GITHUB_SHA": "0" * 40},
            {"GITHUB_RUN_ID": "not-a-run"},
            {"GITHUB_RUN_ATTEMPT": "0x1"},
            {"GITHUB_EVENT_NAME": "workflow_dispatch"},
            {"GITHUB_WORKFLOW": "Other"},
            {"GITHUB_REPOSITORY": "not-a-repository"},
        ):
            bad = dict(env)
            bad.update(mutation)
            with self.subTest(mutation=mutation), patch.dict(
                os.environ, bad, clear=True
            ), self.assertRaises(verify_manifest.ManifestError):
                verify_manifest.command_plan(
                    self.root, "scripts/ci/verify_manifest.json"
                )


class RunLaneTests(FixtureMixin, unittest.TestCase):
    def run_fixture_lane(self, lane_id, runner_os="macOS", extra=None):
        env = fixture_env(self.root, self.head, runner_os, extra)
        env["LANE_ID"] = lane_id
        output = io.StringIO()
        with patch.dict(os.environ, env, clear=True), chdir(self.root), contextlib.redirect_stdout(output):
            result = run_lane.run_lane("scripts/ci/verify_manifest.json")
        return result, output.getvalue(), env

    def read_evidence(self, lane_id):
        path = self.root / ".build/ci-evidence" / lane_id / "evidence.json"
        return json.loads(path.read_text(encoding="utf-8"))

    def test_gate_success_and_failure_write_evidence_and_logs(self):
        result, output, _env = self.run_fixture_lane("guards")
        self.assertEqual(result, 0, output)
        evidence = self.read_evidence("guards")
        self.assertEqual(evidence["status"], "passed")
        self.assertEqual(evidence["exit_code"], 0)
        self.assertEqual(evidence["revision"], self.head)
        self.assertEqual(evidence["run_id"], "4242")
        self.assertEqual(evidence["run_attempt"], "3")
        self.assertEqual(evidence["command"], ["bash", "scripts/verify/guards.sh"])
        log_path = self.root / evidence["log"]["path"]
        self.assertIn("guards ok", log_path.read_text(encoding="utf-8"))
        self.assertEqual(
            evidence["log"]["sha256"], sha256_bytes(log_path.read_bytes())
        )

        write_executable(
            self.root / "scripts/verify/kit-test.sh",
            "#!/usr/bin/env bash\nset -euo pipefail\necho 'kit broke' >&2\nexit 7\n",
        )
        result, output, _env = self.run_fixture_lane("kit-test")
        self.assertNotEqual(result, 0)
        evidence = self.read_evidence("kit-test")
        self.assertEqual(evidence["status"], "failed")
        self.assertEqual(evidence["exit_code"], 7)
        self.assertIn("kit broke", output)
        log_path = self.root / evidence["log"]["path"]
        self.assertIn("kit broke", log_path.read_text(encoding="utf-8"))

    def test_ui_partition_success_and_report_validation(self):
        result, output, _env = self.run_fixture_lane("ui-02")
        self.assertEqual(result, 0, output)
        evidence = self.read_evidence("ui-02")
        self.assertEqual(evidence["kind"], "ui-partition")
        self.assertEqual(evidence["gate"], "ui-test")
        self.assertEqual(evidence["journeys"], ["testBeta", "testGamma"])
        self.assertEqual(
            evidence["result_bundles"],
            [".build/verify-logs/ui-evidence/run/results/Fake.xcresult"],
        )
        report_path = self.root / evidence["ui_report"]["path"]
        self.assertTrue(report_path.is_file())
        report = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertEqual(report["partition"], "ui-02")
        self.assertTrue(report["full_union_verified"])
        pinned_file = self.root / ".build/ui-partitions-file-env"
        self.assertEqual(
            pinned_file.read_text(encoding="utf-8").strip(),
            str(self.root.resolve() / "scripts/ci/ui_partitions.json"),
        )

        write_executable(
            self.root / "scripts/verify/ui-test.sh",
            "#!/usr/bin/env bash\nset -euo pipefail\n"
            "mkdir -p .build/verify-logs/ui-evidence/run/results/Fake.xcresult\n"
            "printf x > .build/verify-logs/ui-evidence/run/results/Fake.xcresult/Info.plist\n"
            "printf '%s\\n' '{\"schema\":1,\"partition\":\"ui-01\",\"selected\":[\"testAlpha\"],\"executed\":[\"testAlpha\"],\"passed\":[\"testAlpha\"],\"enumerated\":[\"testAlpha\",\"testBeta\",\"testGamma\"],\"full_union_verified\":false}' > \"$MARINER_UI_PARTITION_REPORT\"\n",
        )
        result, output, _env = self.run_fixture_lane("ui-01")
        self.assertNotEqual(result, 0)
        evidence = self.read_evidence("ui-01")
        self.assertEqual(evidence["status"], "error")
        self.assertIn("full union", evidence["error"])

    def test_ui_partition_requires_result_bundle(self):
        write_executable(
            self.root / "scripts/verify/ui-test.sh",
            "#!/usr/bin/env bash\nset -euo pipefail\n"
            "printf '%s\\n' '{\"schema\":1,\"partition\":\"ui-01\",\"selected\":[\"testAlpha\"],\"executed\":[\"testAlpha\"],\"passed\":[\"testAlpha\"],\"enumerated\":[\"testAlpha\",\"testBeta\",\"testGamma\"],\"full_union_verified\":true}' > \"$MARINER_UI_PARTITION_REPORT\"\n",
        )
        result, output, _env = self.run_fixture_lane("ui-01")
        self.assertNotEqual(result, 0)
        evidence = self.read_evidence("ui-01")
        self.assertEqual(evidence["status"], "error")
        self.assertIn("result bundle", evidence["error"])

    def test_release_lanes_and_unsigned_archive_bundle(self):
        result, output, _env = self.run_fixture_lane(
            "release-tooling", runner_os="Linux"
        )
        self.assertEqual(result, 0, output)
        evidence = self.read_evidence("release-tooling")
        self.assertEqual(
            evidence["command"],
            ["python3", "-B", "scripts/release/test_release.py"],
        )
        result, output, _env = self.run_fixture_lane("unsigned-archive")
        self.assertEqual(result, 0, output)
        evidence = self.read_evidence("unsigned-archive")
        self.assertEqual(
            evidence["result_bundles"],
            [".build/release/unsigned-fixture/archive.xcresult"],
        )

        (self.root / "scripts/release/release.py").write_text(
            "print('release ok without bundle')\n", encoding="utf-8"
        )
        result, output, _env = self.run_fixture_lane("unsigned-archive")
        self.assertNotEqual(result, 0)
        self.assertEqual(self.read_evidence("unsigned-archive")["status"], "error")

    def test_lane_rejects_selectors_wrong_revision_and_unknown_lane(self):
        marker = self.root / "marker"
        write_executable(
            self.root / "scripts/verify/guards.sh",
            f"#!/usr/bin/env bash\nset -euo pipefail\nprintf ran > '{marker}'\n",
        )
        for extra in (
            {"MARINER_UI_ONLY_TEST": "testAlpha"},
            {"MARINER_UI_TESTS": "testAlpha"},
            {"MARINER_UI_REQUIRE_ALL": "1"},
            {"MARINER_UI_PARTITION": "ui-01"},
            {"MARINER_UI_PARTITION_REPORT": "/tmp/x"},
            {"MARINER_UI_PARTITIONS_FILE": "scripts/ci/ui_partitions.json"},
        ):
            env = fixture_env(self.root, self.head, extra=extra)
            env["LANE_ID"] = "guards"
            with self.subTest(extra=extra), patch.dict(
                os.environ, env, clear=True
            ), chdir(self.root), self.assertRaises(
                verify_manifest.ManifestError
            ):
                run_lane.run_lane("scripts/ci/verify_manifest.json")
            self.assertFalse(marker.exists())
        env = fixture_env(self.root, "1" * 40)
        env["LANE_ID"] = "guards"
        with patch.dict(os.environ, env, clear=True), chdir(
            self.root
        ), self.assertRaises(verify_manifest.ManifestError):
            run_lane.run_lane("scripts/ci/verify_manifest.json")
        self.assertFalse(marker.exists())
        env = fixture_env(self.root, self.head)
        env["LANE_ID"] = "not-a-lane"
        with patch.dict(os.environ, env, clear=True), chdir(
            self.root
        ), self.assertRaises(verify_manifest.ManifestError):
            run_lane.run_lane("scripts/ci/verify_manifest.json")
        self.assertFalse(marker.exists())

        for key in (
            "MARINER_UI_PARTITION",
            "MARINER_UI_PARTITION_REPORT",
            "MARINER_UI_PARTITIONS_FILE",
        ):
            env = fixture_env(self.root, self.head, extra={key: "preset"})
            env["LANE_ID"] = "ui-01"
            with patch.dict(os.environ, env, clear=True), chdir(
                self.root
            ), self.assertRaises(verify_manifest.ManifestError):
                run_lane.run_lane("scripts/ci/verify_manifest.json")

    def test_nonfinite_duration_and_json_writing_rejected(self):
        class FakeElapsed:
            def __init__(self, value):
                self.value = value

            def __sub__(self, other):
                return self

            def total_seconds(self):
                return self.value

        for value in (float("nan"), float("inf"), float("-inf")):
            target = self.root / "nonfinite.json"
            with self.assertRaises(ValueError):
                run_lane.atomic_write_json(
                    target, {"duration_seconds": value}
                )
            self.assertFalse(target.exists())
            with self.assertRaises(RuntimeError):
                run_lane.elapsed_seconds(0, FakeElapsed(value))
        for value in (-1.0, -0.001):
            with self.assertRaises(RuntimeError):
                run_lane.elapsed_seconds(0, FakeElapsed(value))
        self.assertEqual(
            run_lane.elapsed_seconds(0, FakeElapsed(1.25)), 1.25
        )


class AggregateMixin(FixtureMixin):
    def build_evidence_tree(self):
        manifest = self.load()
        context = fixture_context(self.head)
        resolved, ordered = verify_manifest.resolve_lanes(manifest)
        download = self.root / ".build/ci-download"
        shutil.rmtree(download, ignore_errors=True)
        plan = verify_manifest.plan_outputs(manifest)
        plan.update(
            {
                "revision": context["revision"],
                "run_id": context["run_id"],
                "run_attempt": context["run_attempt"],
            }
        )
        needs = {
            "plan": {"result": "success", "outputs": plan},
            "lane": {"result": "success"},
        }
        enumerated = verify_manifest.discover_ui_journeys(self.root)
        for lane_id in ordered:
            lane = resolved[lane_id]
            artifact = (
                download
                / f"verify-evidence-{context['run_id']}-{context['run_attempt']}-{lane_id}"
            )
            evidence_dir = artifact / "ci-evidence" / lane_id
            logs_dir = artifact / "verify-logs"
            evidence_dir.mkdir(parents=True, exist_ok=True)
            logs_dir.mkdir(parents=True, exist_ok=True)
            log_path = logs_dir / f"lane-{lane_id}.log"
            log_path.write_text(f"log for {lane_id}\n", encoding="utf-8")
            ui_report = None
            if lane["kind"] == "ui-partition":
                report = {
                    "schema": 1,
                    "partition": lane_id,
                    "selected": list(lane["journeys"]),
                    "executed": list(lane["journeys"]),
                    "passed": list(lane["journeys"]),
                    "enumerated": enumerated,
                    "full_union_verified": True,
                }
                report_path = evidence_dir / "ui_partition_report.json"
                report_path.write_text(
                    json.dumps(report, sort_keys=True) + "\n", encoding="utf-8"
                )
                data = report_path.read_bytes()
                ui_report = {
                    "path": lane["report_path"],
                    "sha256": sha256_bytes(data),
                    "bytes": len(data),
                }
            bundles = [
                concrete_bundle(pattern)
                for pattern in lane["result_bundle_patterns"]
            ]
            evidence = {
                "schema": 1,
                "lane_id": lane_id,
                "kind": lane["kind"],
                "gate": lane["gate"],
                "partition": lane["partition"],
                "journeys": list(lane["journeys"])
                if lane["journeys"] is not None
                else None,
                "revision": context["revision"],
                "checked_out_revision": context["checked_out_revision"],
                "run_id": context["run_id"],
                "run_attempt": context["run_attempt"],
                "repository": context["repository"],
                "ref": context["ref"],
                "event_name": context["event_name"],
                "workflow": context["workflow"],
                "manifest_sha256": manifest["sha256"],
                "ui_manifest_sha256": manifest["ui"]["sha256"],
                "command": list(lane["command"]),
                "started_at": "2026-12-24T10:00:00.000000Z",
                "completed_at": "2026-12-24T10:00:05.000000Z",
                "duration_seconds": 5.0,
                "exit_code": 0,
                "status": "passed",
                "log": {
                    "path": f".build/verify-logs/lane-{lane_id}.log",
                    "sha256": sha256_bytes(log_path.read_bytes()),
                    "bytes": log_path.stat().st_size,
                },
                "result_bundles": bundles,
                "ui_report": ui_report,
                "runner_os": "Linux"
                if lane["runner"] == verify_manifest.RUNNER_UBUNTU
                else "macOS",
            }
            (evidence_dir / "evidence.json").write_text(
                json.dumps(evidence, indent=2, sort_keys=True) + "\n",
                encoding="utf-8",
            )
        return manifest, context, needs, download, resolved, ordered

    def evidence_path(self, download, lane_id):
        return (
            download
            / f"verify-evidence-4242-3-{lane_id}"
            / "ci-evidence"
            / lane_id
            / "evidence.json"
        )

    def mutate_evidence(self, download, lane_id, callback):
        path = self.evidence_path(download, lane_id)
        evidence = json.loads(path.read_text(encoding="utf-8"))
        callback(evidence)
        path.write_text(
            json.dumps(evidence, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )

    def errors_for(self, manifest, context, needs, download):
        return aggregate_evidence.validate_evidence_tree(
            download, manifest, context, needs
        )


class AggregateTests(AggregateMixin, unittest.TestCase):
    def test_valid_evidence_tree_passes_end_to_end(self):
        manifest, context, needs, download, _resolved, ordered = (
            self.build_evidence_tree()
        )
        self.assertEqual(
            self.errors_for(manifest, context, needs, download), []
        )
        env = fixture_env(self.root, self.head)
        env["NEEDS_JSON"] = json.dumps(needs)
        output = io.StringIO()
        with patch.dict(os.environ, env, clear=True), chdir(self.root), contextlib.redirect_stdout(output):
            result = aggregate_evidence.run_aggregate(
                "scripts/ci/verify_manifest.json", ".build/ci-download"
            )
        self.assertEqual(result, 0)
        self.assertIn(
            f"OK - {len(ordered)} isolated CI lanes passed", output.getvalue()
        )
        self.assertEqual(output.getvalue().count("PASS  "), len(ordered))

    def test_nested_verify_logs_evidence_is_retained_and_ignored(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        nested = (
            download
            / "verify-evidence-4242-3-ui-01"
            / "verify-logs"
            / "ui-evidence"
            / "4242"
            / "evidence.json"
        )
        nested.parent.mkdir(parents=True)
        nested_payload = {
            "schema": 1,
            "kind": "mariner-ui-evidence",
            "run_id": "4242",
            "status": "passed",
            "note": "nested UI harness log evidence",
        }
        nested.write_text(
            json.dumps(nested_payload, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        guard_nested = (
            download
            / "verify-evidence-4242-3-guards"
            / "verify-logs"
            / "ui-evidence"
            / "4242"
            / "evidence.json"
        )
        guard_nested.parent.mkdir(parents=True)
        guard_nested.write_bytes(nested.read_bytes())
        self.assertEqual(
            self.errors_for(manifest, context, needs, download), []
        )
        env = fixture_env(self.root, self.head)
        env["NEEDS_JSON"] = json.dumps(needs)
        output = io.StringIO()
        with patch.dict(os.environ, env, clear=True), chdir(self.root), contextlib.redirect_stdout(output):
            result = aggregate_evidence.run_aggregate(
                "scripts/ci/verify_manifest.json", ".build/ci-download"
            )
        self.assertEqual(result, 0)
        self.assertTrue(nested.is_file())
        self.assertEqual(
            json.loads(nested.read_text(encoding="utf-8")), nested_payload
        )
        self.assertTrue(guard_nested.is_file())

    def test_duplicate_ci_evidence_rejected(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        duplicate = (
            download
            / "verify-evidence-4242-3-guards"
            / "ci-evidence"
            / "guards"
            / "nested"
            / "evidence.json"
        )
        duplicate.parent.mkdir(parents=True)
        duplicate.write_text(
            self.evidence_path(download, "guards").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("duplicate CI evidence files" in e for e in errors), errors
        )
        self.assertTrue(
            any("duplicate or unexpected CI evidence path" in e for e in errors),
            errors,
        )

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        sibling = (
            download
            / "verify-evidence-4242-3-guards"
            / "ci-evidence"
            / "other"
            / "evidence.json"
        )
        sibling.parent.mkdir(parents=True)
        sibling.write_text(
            self.evidence_path(download, "guards").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("duplicate or unexpected CI evidence path" in e for e in errors),
            errors,
        )

    def test_reported_lane_ids_are_verified_and_duplicates_rejected(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "kit-test", lambda e: e.update(lane_id="guards")
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("kit-test: evidence lane_id mismatch" in e for e in errors),
            errors,
        )
        self.assertTrue(
            any("duplicate reported lane_id guards" in e for e in errors),
            errors,
        )

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "guards", lambda e: e.update(lane_id=None)
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("guards: evidence lane_id mismatch" in e for e in errors),
            errors,
        )

    def test_nonfinite_json_and_duration_rejected(self):
        manifest, context, needs, download, resolved, _ordered = (
            self.build_evidence_tree()
        )
        path = self.evidence_path(download, "guards")
        text = path.read_text(encoding="utf-8").replace(
            '"duration_seconds": 5.0',
            '"duration_seconds": NaN',
            1,
        )
        path.write_text(text, encoding="utf-8")
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("invalid JSON constant" in e for e in errors), errors)
        self.assertTrue(any("NaN" in e for e in errors), errors)

        for token in ("Infinity", "-Infinity", "1e999"):
            manifest, context, needs, download, _resolved, _ordered = (
                self.build_evidence_tree()
            )
            path = self.evidence_path(download, "guards")
            text = path.read_text(encoding="utf-8").replace(
                '"duration_seconds": 5.0',
                f'"duration_seconds": {token}',
                1,
            )
            path.write_text(text, encoding="utf-8")
            errors = self.errors_for(manifest, context, needs, download)
            self.assertTrue(errors, token)

        manifest, context, needs, download, resolved, _ordered = (
            self.build_evidence_tree()
        )
        path = self.evidence_path(download, "guards")
        evidence = verify_manifest.load_json_strict(path, "fixture")
        artifact = download / "verify-evidence-4242-3-guards"
        lane = resolved["guards"]
        live = verify_manifest.discover_ui_journeys(self.root)
        for value in (float("nan"), float("inf"), float("-inf")):
            mutated = dict(evidence)
            mutated["duration_seconds"] = value
            lane_errors = aggregate_evidence._validate_evidence(
                mutated, artifact, lane, manifest, context, live
            )
            self.assertTrue(
                any("invalid duration_seconds" in e for e in lane_errors),
                lane_errors,
            )

    def test_missing_evidence_rerun_all_jobs_guidance_and_same_attempt(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        shutil.rmtree(download / "verify-evidence-4242-3-guards")
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("Re-run all jobs" in e and "same-attempt" in e for e in errors),
            errors,
        )
        env = fixture_env(self.root, self.head)
        env["NEEDS_JSON"] = json.dumps(needs)
        stderr = io.StringIO()
        with patch.dict(os.environ, env, clear=True), chdir(self.root), contextlib.redirect_stderr(stderr):
            result = aggregate_evidence.run_aggregate(
                "scripts/ci/verify_manifest.json", ".build/ci-download"
            )
        self.assertEqual(result, 1)
        self.assertIn("Re-run all jobs", stderr.getvalue())

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        (download / "verify-evidence-4242-3-kit-test/ci-evidence/kit-test/evidence.json").unlink()
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("kit-test: missing CI evidence.json" in e for e in errors),
            errors,
        )
        self.assertTrue(
            any("Re-run all jobs" in e for e in errors), errors
        )

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        old_artifact = download / "verify-evidence-4242-3-kit-test"
        new_artifact = download / "verify-evidence-4242-4-kit-test"
        old_artifact.rename(new_artifact)
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("unexpected evidence artifact" in e for e in errors), errors
        )
        self.assertTrue(
            any("kit-test: missing evidence" in e for e in errors), errors
        )
        self.assertTrue(
            any("Re-run all jobs" in e for e in errors), errors
        )

    def test_missing_duplicate_skipped_and_partial_evidence_fail(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        shutil.rmtree(download / "verify-evidence-4242-3-guards")
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("guards: missing evidence" in e for e in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        duplicate = (
            download
            / "verify-evidence-4242-3-guards"
            / "ci-evidence/guards/extra/evidence.json"
        )
        duplicate.parent.mkdir(parents=True)
        duplicate.write_text(
            (self.evidence_path(download, "guards")).read_text(),
            encoding="utf-8",
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("duplicate" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "kit-test", lambda e: e.update(status="skipped")
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("skipped" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download,
            "guards",
            lambda e: e.update(status="started", completed_at=None),
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("partial" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        (download / "verify-evidence-4242-3-guards/verify-logs/lane-guards.log").unlink()
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("missing log" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        log = download / "verify-evidence-4242-3-guards/verify-logs/lane-guards.log"
        log.write_text("tampered\n", encoding="utf-8")
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("digest" in error or "size" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download,
            "ui-01",
            lambda e: e.update(result_bundles=[]),
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("result bundle" in error for error in errors))

    def test_wrong_revision_run_attempt_and_plan_outputs_fail(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "guards", lambda e: e.update(revision="f" * 40)
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("revision mismatch" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "guards", lambda e: e.update(checked_out_revision="f" * 40)
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("checked-out revision mismatch" in error for error in errors)
        )

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "guards", lambda e: e.update(run_attempt="4")
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("run_attempt mismatch" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        bad_needs = copy.deepcopy(needs)
        bad_needs["plan"]["outputs"]["revision"] = "f" * 40
        errors = self.errors_for(manifest, context, bad_needs, download)
        self.assertTrue(
            any("plan output revision" in error for error in errors)
        )

    def test_needs_results_skipped_and_failed_fail_closed(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        for job, result in (
            ("plan", "skipped"),
            ("plan", "failure"),
            ("lane", "skipped"),
            ("lane", "cancelled"),
            ("lane", "failure"),
        ):
            mutated = copy.deepcopy(needs)
            mutated[job]["result"] = result
            errors = self.errors_for(manifest, context, mutated, download)
            self.assertTrue(
                any(job in error and result in error for error in errors),
                errors,
            )
        missing_plan = copy.deepcopy(needs)
        missing_plan.pop("plan")
        errors = self.errors_for(manifest, context, missing_plan, download)
        self.assertTrue(any("exactly plan and lane" in error for error in errors))

    def test_ui_partition_union_and_report_fail_closed(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        self.mutate_evidence(
            download, "ui-01", lambda e: e.update(journeys=["testAlpha", "testBeta"])
        )
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("journeys mismatch" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        report_path = (
            download
            / "verify-evidence-4242-3-ui-02/ci-evidence/ui-02/ui_partition_report.json"
        )
        report = json.loads(report_path.read_text(encoding="utf-8"))
        report["passed"] = ["testBeta"]
        report_path.write_text(
            json.dumps(report, sort_keys=True) + "\n", encoding="utf-8"
        )

        def update_report_hash(evidence):
            data = report_path.read_bytes()
            evidence["ui_report"]["sha256"] = sha256_bytes(data)
            evidence["ui_report"]["bytes"] = len(data)

        self.mutate_evidence(download, "ui-02", update_report_hash)
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("passed journeys" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        report_path = (
            download
            / "verify-evidence-4242-3-ui-01/ci-evidence/ui-01/ui_partition_report.json"
        )
        report = json.loads(report_path.read_text(encoding="utf-8"))
        report["enumerated"] = ["testAlpha", "testBeta"]
        report_path.write_text(
            json.dumps(report, sort_keys=True) + "\n", encoding="utf-8"
        )

        def update_hash(evidence):
            data = report_path.read_bytes()
            evidence["ui_report"]["sha256"] = sha256_bytes(data)
            evidence["ui_report"]["bytes"] = len(data)

        self.mutate_evidence(download, "ui-01", update_hash)
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("enumerated journeys" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        (
            download
            / "verify-evidence-4242-3-ui-01/ci-evidence/ui-01/ui_partition_report.json"
        ).unlink()
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("missing UI report" in error for error in errors))

    def test_ui_report_structural_drift_rejected_independently(self):
        cases = (
            (
                "full_union",
                lambda report: report.update(full_union_verified=False),
                "full union",
            ),
            (
                "schema_bool",
                lambda report: report.update(schema=True),
                "schema must be 1",
            ),
            (
                "extra_key",
                lambda report: report.update(extra=1),
                "wrong keys",
            ),
            (
                "partition",
                lambda report: report.update(partition="ui-02"),
                "does not match lane ui-01",
            ),
            (
                "duplicate_enumerated",
                lambda report: report.update(
                    enumerated=["testAlpha", "testAlpha", "testBeta"]
                ),
                "duplicates",
            ),
        )
        for label, mutate, expected in cases:
            manifest, context, needs, download, _resolved, _ordered = (
                self.build_evidence_tree()
            )
            report_path = (
                download
                / "verify-evidence-4242-3-ui-01/ci-evidence/ui-01/ui_partition_report.json"
            )
            report = json.loads(report_path.read_text(encoding="utf-8"))
            mutate(report)
            report_path.write_text(
                json.dumps(report, sort_keys=True) + "\n", encoding="utf-8"
            )

            def update_report_hash(evidence):
                data = report_path.read_bytes()
                evidence["ui_report"]["sha256"] = sha256_bytes(data)
                evidence["ui_report"]["bytes"] = len(data)

            self.mutate_evidence(download, "ui-01", update_report_hash)
            errors = self.errors_for(manifest, context, needs, download)
            joined = " ".join(errors).lower()
            self.assertTrue(errors, label)
            self.assertIn(expected.lower(), joined, label)

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        report_path = (
            download
            / "verify-evidence-4242-3-ui-01/ci-evidence/ui-01/ui_partition_report.json"
        )
        report_path.write_text(
            report_path.read_text(encoding="utf-8").replace(
                '"schema": 1', '"schema": NaN', 1
            ),
            encoding="utf-8",
        )

        def update_nan_report_hash(evidence):
            data = report_path.read_bytes()
            evidence["ui_report"]["sha256"] = sha256_bytes(data)
            evidence["ui_report"]["bytes"] = len(data)

        self.mutate_evidence(download, "ui-01", update_nan_report_hash)
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(
            any("invalid JSON constant" in error for error in errors), errors
        )

    def test_malformed_unexpected_symlink_and_missing_needs_fail(self):
        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        extra = download / "verify-evidence-4242-3-rogue"
        extra.mkdir()
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("unexpected evidence artifact" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        path = self.evidence_path(download, "guards")
        path.write_text("{not-json\n", encoding="utf-8")
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("invalid JSON" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        log = download / "verify-evidence-4242-3-guards/verify-logs/lane-guards.log"
        target = self.root / "outside.log"
        target.write_text("outside\n", encoding="utf-8")
        log.unlink()
        log.symlink_to(target)
        errors = self.errors_for(manifest, context, needs, download)
        self.assertTrue(any("symlink" in error for error in errors))

        manifest, context, needs, download, _resolved, _ordered = (
            self.build_evidence_tree()
        )
        marker = self.root / "artifact-executed"
        malicious = (
            download
            / "verify-evidence-4242-3-guards/scripts/evil.sh"
        )
        write_executable(
            malicious,
            f"#!/usr/bin/env bash\nprintf ran > '{marker}'\n",
        )
        self.assertEqual(
            self.errors_for(manifest, context, needs, download), []
        )
        self.assertFalse(marker.exists())

        env = fixture_env(self.root, self.head)
        with patch.dict(os.environ, env, clear=True), chdir(self.root):
            with self.assertRaises(verify_manifest.ManifestError):
                aggregate_evidence.run_aggregate(
                    "scripts/ci/verify_manifest.json", ".build/ci-download"
                )

    def test_aggregate_rejects_missing_download_directory(self):
        manifest = self.load()
        context = fixture_context(self.head)
        plan = verify_manifest.plan_outputs(manifest)
        plan.update(
            {
                "revision": context["revision"],
                "run_id": context["run_id"],
                "run_attempt": context["run_attempt"],
            }
        )
        needs = {
            "plan": {"result": "success", "outputs": plan},
            "lane": {"result": "success"},
        }
        errors = self.errors_for(
            manifest, context, needs, self.root / "missing-download"
        )
        self.assertTrue(any("missing evidence download" in e for e in errors))
        self.assertTrue(any("Re-run all jobs" in e for e in errors))


class PartitionContractDriftTests(FixtureMixin, unittest.TestCase):
    def test_real_manifest_is_equivalent_for_ci_and_ui_structural_loaders(self):
        manifest = verify_manifest.load_manifest(
            "scripts/ci/verify_manifest.json", ROOT
        )
        ui_manifest = ui_partition.load_partition_manifest(UI_MANIFEST)
        live = verify_manifest.discover_ui_journeys(ROOT)
        self.assertEqual(ui_manifest["schema"], 1)
        self.assertEqual(
            ui_manifest["partitions"],
            [
                {"id": partition["id"], "journeys": list(partition["journeys"])}
                for partition in manifest["ui"]["partitions"]
            ],
        )
        self.assertTrue(
            ui_partition.validate_partition_manifest(ui_manifest, live)
        )

    def test_malformed_ui_partition_payloads_rejected_by_ci_loader(self):
        ui_path = self.root / "scripts/ci/ui_partitions.json"
        base_partitions = [
            {"id": "ui-01", "journeys": ["testAlpha"]},
            {"id": "ui-02", "journeys": ["testBeta", "testGamma"]},
        ]
        cases = {
            "schema_bool": json.dumps(
                {"schema": True, "partitions": base_partitions}
            ),
            "extra_top_key": json.dumps(
                {"schema": 1, "partitions": base_partitions, "extra": 1}
            ),
            "extra_entry_key": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": ["testAlpha"], "note": "x"},
                    {"id": "ui-02", "journeys": ["testBeta", "testGamma"]},
                ],
            }),
            "whitespace_id": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": " ui-01 ", "journeys": ["testAlpha"]},
                    {"id": "ui-02", "journeys": ["testBeta", "testGamma"]},
                ],
            }),
            "whitespace_journey": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": [" testAlpha "]},
                    {"id": "ui-02", "journeys": ["testBeta", "testGamma"]},
                ],
            }),
            "non_test_journey": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": ["notATest"]},
                    {"id": "ui-02", "journeys": ["testBeta", "testGamma"]},
                ],
            }),
            "duplicate_across_partitions": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": ["testAlpha"]},
                    {"id": "ui-02", "journeys": ["testAlpha"]},
                ],
            }),
            "reserved_lane_id": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "guards", "journeys": ["testAlpha"]},
                ],
            }),
            "too_many_partitions": json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": f"ui-{index:02d}", "journeys": ["testAlpha"]}
                    for index in range(1, 22)
                ],
            }),
            "nan_constant": (
                '{"schema": 1, "partitions": '
                '[{"id": "ui-01", "journeys": ["testAlpha"]}], "extra": NaN}\n'
            ),
            "duplicate_json_key": (
                '{"schema": 1, "schema": 1, "partitions": '
                '[{"id": "ui-01", "journeys": ["testAlpha"]}, '
                '{"id": "ui-02", "journeys": ["testBeta", "testGamma"]}]}\n'
            ),
        }
        for label, raw in cases.items():
            with self.subTest(label=label):
                ui_path.write_text(raw, encoding="utf-8")
                with self.assertRaises(verify_manifest.ManifestError):
                    self.load()

    def test_ui_writer_report_accepted_by_ci_reader_when_contract_matches(
        self,
    ):
        manifest = self.load()
        resolved, _ordered = verify_manifest.resolve_lanes(manifest)
        live = verify_manifest.discover_ui_journeys(self.root)
        root = self.root.resolve()
        report_path = (
            root / ".build/ci-evidence/ui-01/ui_partition_report.json"
        )
        payload = ui_partition.write_partition_report(
            report_path,
            {"id": "ui-01"},
            ["testAlpha"],
            ["testAlpha"],
            ["testAlpha"],
            live,
            True,
            root=root,
        )
        report = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertEqual(report, payload)
        self.assertIs(
            verify_manifest.validate_ui_report(
                report, resolved["ui-01"], live
            ),
            report,
        )

    def test_ci_report_validator_rejects_malformed_payloads_directly(self):
        manifest = self.load()
        resolved, _ordered = verify_manifest.resolve_lanes(manifest)
        live = verify_manifest.discover_ui_journeys(self.root)
        cases = (
            (
                "malformed_journey",
                "ui-01",
                {
                    "schema": 1,
                    "partition": "ui-01",
                    "selected": ["notATest"],
                    "executed": ["notATest"],
                    "passed": ["notATest"],
                    "enumerated": ["notATest"],
                    "full_union_verified": True,
                },
            ),
            (
                "wrong_lane_subset",
                "ui-02",
                {
                    "schema": 1,
                    "partition": "ui-02",
                    "selected": ["testBeta"],
                    "executed": ["testBeta"],
                    "passed": ["testBeta"],
                    "enumerated": ["testBeta"],
                    "full_union_verified": True,
                },
            ),
            (
                "enumerated_subset",
                "ui-01",
                {
                    "schema": 1,
                    "partition": "ui-01",
                    "selected": ["testAlpha"],
                    "executed": ["testAlpha"],
                    "passed": ["testAlpha"],
                    "enumerated": ["testAlpha"],
                    "full_union_verified": True,
                },
            ),
            (
                "enumerated_extra",
                "ui-01",
                {
                    "schema": 1,
                    "partition": "ui-01",
                    "selected": ["testAlpha"],
                    "executed": ["testAlpha"],
                    "passed": ["testAlpha"],
                    "enumerated": live + ["testExtra"],
                    "full_union_verified": True,
                },
            ),
        )
        for label, partition, payload in cases:
            with self.subTest(label=label), self.assertRaises(
                verify_manifest.ManifestError
            ):
                verify_manifest.validate_ui_report(
                    payload, resolved[partition], live
                )


class WorkflowInvariantTests(unittest.TestCase):
    def setUp(self):
        self.workflow = WORKFLOW.read_text(encoding="utf-8")
        self.action = ACTION.read_text(encoding="utf-8")
        self.manifest_text = MANIFEST.read_text(encoding="utf-8")
        self.ui_text = UI_MANIFEST.read_text(encoding="utf-8")

    def test_triggers_permissions_concurrency_and_fan_in_unchanged(self):
        self.assertIn("name: Verify", self.workflow)
        self.assertIn(
            "on:\n  push:\n    branches: [main]\n  pull_request:\n",
            self.workflow,
        )
        self.assertNotIn("workflow_dispatch", self.workflow)
        self.assertNotIn("schedule:", self.workflow)
        self.assertNotIn("paths:", self.workflow)
        self.assertIn("permissions:\n  contents: read\n", self.workflow)
        self.assertNotIn("contents: write", self.workflow)
        self.assertNotIn("secrets.", self.workflow)
        self.assertNotIn("pull_request_target", self.workflow)
        self.assertNotIn("self-hosted", self.workflow)
        self.assertNotIn("continue-on-error", self.workflow)
        self.assertIn(
            "concurrency:\n  group: verify-${{ github.ref }}\n"
            "  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n",
            self.workflow,
        )
        self.assertIn("  verify:\n    name: verify\n    if: always()\n    needs: [plan, lane]\n", self.workflow)
        self.assertIn("    timeout-minutes: 15\n", self.workflow)

    def test_matrix_is_capped_isolated_and_prioritizes_long_lanes(self):
        manifest = verify_manifest.load_manifest(
            "scripts/ci/verify_manifest.json", ROOT
        )
        self.assertEqual(manifest["max_parallel"], 5)
        self.assertEqual(
            manifest["lane_order"][:3], ("ui", "ios-test", "macos-test")
        )
        resolved, ordered = verify_manifest.resolve_lanes(manifest)
        self.assertEqual(len(ordered), 15)
        for lane_id in ordered:
            lane = resolved[lane_id]
            self.assertRegex(lane_id, verify_manifest.LANE_ID_RE)
            if lane_id == "release-tooling":
                self.assertEqual(lane["runner"], "ubuntu-latest")
            else:
                self.assertEqual(lane["runner"], "xcode-27")
        self.assertIn("runs-on: ${{ matrix.runner }}", self.workflow)
        self.assertIn("timeout-minutes: ${{ matrix.timeout_minutes }}", self.workflow)
        self.assertIn("fail-fast: false", self.workflow)
        self.assertIn(
            "max-parallel: ${{ fromJSON(needs.plan.outputs.max_parallel) }}",
            self.workflow,
        )
        self.assertIn(
            "matrix: ${{ fromJSON(needs.plan.outputs.matrix) }}",
            self.workflow,
        )
        self.assertIn(
            "  lane:\n    name: ${{ matrix.id }}\n", self.workflow
        )
        self.assertIn("      LANE_ID: ${{ matrix.id }}\n", self.workflow)
        self.assertIn(
            "        if: matrix.setup == 'apple'\n"
            "        uses: ./.github/actions/setup-apple-ci\n"
            "        with:\n"
            "          xcodegen: ${{ matrix.xcodegen }}\n",
            self.workflow,
        )

    def test_artifacts_are_split_retained_and_fail_closed(self):
        self.assertIn(
            "name: verify-evidence-${{ github.run_id }}-${{ github.run_attempt }}-${{ matrix.id }}",
            self.workflow,
        )
        self.assertIn(
            "name: verify-diagnostics-${{ github.run_id }}-${{ github.run_attempt }}-${{ matrix.id }}",
            self.workflow,
        )
        self.assertEqual(self.workflow.count("retention-days: 14"), 2)
        self.assertEqual(self.workflow.count("include-hidden-files: true"), 2)
        self.assertEqual(self.workflow.count("if-no-files-found: error"), 2)
        self.assertEqual(self.workflow.count("if: always()"), 3)
        self.assertIn(
            "        if: always() && matrix.diagnostics == 'true'\n",
            self.workflow,
        )
        self.assertIn("path: ${{ matrix.diagnostics_path }}", self.workflow)
        self.assertIn("            .build/verify-logs/\n", self.workflow)
        self.assertIn("            !.build/verify-logs/ui-evidence/*/results/**\n", self.workflow)
        verify_job = self.workflow.split("\n  verify:\n", 1)[1]
        self.assertIn(
            "pattern: verify-evidence-${{ github.run_id }}-${{ github.run_attempt }}-*",
            verify_job,
        )
        self.assertIn("merge-multiple: false", verify_job)
        self.assertIn("NEEDS_JSON: ${{ toJSON(needs) }}", verify_job)
        self.assertNotIn("verify-diagnostics", verify_job)
        self.assertNotIn("download-artifact", self.workflow.split("\n  lane:\n", 1)[1].split("\n  verify:\n", 1)[0])
        for step in self.workflow.splitlines():
            if step.startswith("        run:"):
                self.assertNotIn("${{", step)

    def test_setup_action_is_pinned_and_only_installs_expected_tools(self):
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
        self.assertIn("if: inputs.xcodegen == 'true'", self.action)
        self.assertNotIn("uses:", self.action)
        self.assertIn(
            "DEVELOPER_DIR: /Applications/Xcode_27.3.app/Contents/Developer",
            self.workflow,
        )
        expected_pins = {
            "actions/checkout": "d23441a48e516b6c34aea4fa41551a30e30af803",
            "actions/upload-artifact": "cf430e030ddbb5b0abf93d22962f4752f3646cd9",
            "actions/download-artifact": "9000827ccba6bdab643e8b6fd33ac0654aef8333",
        }
        for action_name, pin in expected_pins.items():
            pins = re.findall(
                r"uses: " + re.escape(action_name) + r"@([0-9a-f]{40})\b",
                self.workflow,
            )
            self.assertTrue(pins, action_name)
            self.assertEqual(set(pins), {pin})
        for line in self.workflow.splitlines():
            match = re.search(r"\buses:\s*(\S+)", line)
            if match is None or match.group(1).startswith("./"):
                continue
            self.assertRegex(
                match.group(1),
                r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}$",
            )

    def test_no_selectors_and_validate_command_covers_release_and_ui(self):
        for text in (self.workflow, self.action):
            self.assertNotIn("MARINER_UI_ONLY_TEST", text)
            self.assertNotIn("MARINER_UI_TESTS", text)
            self.assertNotIn("MARINER_UI_REQUIRE_ALL", text)
            self.assertNotIn("MARINER_UI_PARTITIONS_FILE", text)
            self.assertNotIn("scripts/verify.sh --all", text)
            self.assertNotIn("--only=", text)
            self.assertNotIn("--skip=", text)
        for forbidden in (
            "release.py signed",
            "release.py export",
            "release.py testflight",
            "--exportArchive",
            "upload-symbols",
        ):
            self.assertNotIn(forbidden, self.workflow)
        result = subprocess.run(
            [
                sys.executable,
                "-B",
                "scripts/ci/verify_manifest.py",
                "validate",
                "--manifest",
                "scripts/ci/verify_manifest.json",
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ten local gates and both release checks", result.stdout)
        self.assertIn(
            "unsigned-archive: python3 scripts/release/release.py unsigned",
            result.stdout,
        )
        self.assertIn("ui-test", verify_manifest.GATE_NAMES)

    def test_ui_partitions_cover_live_journeys_and_avoid_excess_starts(self):
        manifest = verify_manifest.load_manifest(
            "scripts/ci/verify_manifest.json", ROOT
        )
        live = verify_manifest.discover_ui_journeys(ROOT)
        partitions = manifest["ui"]["partitions"]
        self.assertTrue(1 <= len(partitions) <= 5)
        self.assertEqual(len(partitions), 4)
        self.assertEqual(
            manifest["ui"]["manifest_path"].resolve(),
            (ROOT / "scripts/ci/ui_partitions.json").resolve(),
        )
        self.assertEqual(
            manifest["ui"]["partitions_file_env"],
            verify_manifest.UI_PARTITIONS_FILE_ENV,
        )
        journeys = [
            journey
            for partition in partitions
            for journey in partition["journeys"]
        ]
        self.assertEqual(sorted(journeys), live)
        self.assertEqual(len(journeys), len(set(journeys)))
        self.assertEqual(len(live), 25)
        for partition in partitions:
            self.assertRegex(partition["id"], r"^ui-[0-9]{2}$")
            self.assertTrue(partition["journeys"])


if __name__ == "__main__":
    unittest.main()
