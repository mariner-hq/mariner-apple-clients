"""Validate, plan and describe the isolated CI verification lanes."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys


GATE_NAMES = (
    "guards",
    "kit-test",
    "coverage",
    "ios-build",
    "ios-test",
    "ui-test",
    "release-build",
    "macos-build",
    "macos-test",
    "project-drift",
)
FIXED_GATE_IDS = tuple(gate for gate in GATE_NAMES if gate != "ui-test")
RELEASE_TOOLING_ID = "release-tooling"
UNSIGNED_ARCHIVE_ID = "unsigned-archive"
FIXED_LANE_IDS = frozenset(FIXED_GATE_IDS) | frozenset(
    (RELEASE_TOOLING_ID, UNSIGNED_ARCHIVE_ID)
)
RUNNER_XCODE = "xcode-27"
RUNNER_UBUNTU = "ubuntu-latest"
MAX_PARALLEL_LIMIT = 5
UI_PARTITION_ENV = "MARINER_UI_PARTITION"
UI_REPORT_ENV = "MARINER_UI_PARTITION_REPORT"
UI_PARTITIONS_FILE_ENV = "MARINER_UI_PARTITIONS_FILE"
UI_MANIFEST_KEY = "ui"
WORKFLOW_NAME = "Verify"

RESULT_BUNDLE_PATTERNS = {
    "ios-test": (".build/DerivedDataTests/Logs/Test/*.xcresult",),
    "macos-test": (".build/DerivedDataMacTests/Logs/Test/*.xcresult",),
    "unsigned-archive": (".build/release/unsigned-*/archive.xcresult",),
    "ui-test": (".build/verify-logs/ui-evidence/*/results/*.xcresult",),
}

LANE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,31}$")
JOURNEY_RE = re.compile(r"^test[A-Za-z0-9_]+$")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
DIGITS_RE = re.compile(r"^[0-9]+$")
REPOSITORY_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
EVENTS = frozenset(("push", "pull_request"))


class ManifestError(ValueError):
    pass


def _fail(message):
    raise ManifestError(message)


def _object_no_duplicates(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ManifestError(f"duplicate JSON key: {key!r}")
        result[key] = value
    return result


def _reject_json_constant(value):
    _fail(f"invalid JSON constant: {value}")


def _parse_json_float(value):
    number = float(value)
    if not math.isfinite(number):
        _fail(f"non-finite JSON number: {value}")
    return number


def parse_json_strict(text, label):
    try:
        return json.loads(
            text,
            object_pairs_hook=_object_no_duplicates,
            parse_constant=_reject_json_constant,
            parse_float=_parse_json_float,
        )
    except ManifestError:
        raise
    except (UnicodeDecodeError, ValueError) as error:
        _fail(f"invalid JSON in {label}: {error}")


def load_json_strict(path, label):
    path = Path(path)
    if not path.is_file():
        _fail(f"missing {label}: {path}")
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        _fail(f"cannot read {label} {path}: {error}")
    return parse_json_strict(text, f"{label} {path}")


def _sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def _sha256_file(path):
    return _sha256_bytes(Path(path).read_bytes())


def _require_int(value, label, minimum, maximum):
    if isinstance(value, bool) or not isinstance(value, int):
        _fail(f"{label} must be an integer")
    if not minimum <= value <= maximum:
        _fail(f"{label} must be between {minimum} and {maximum}")
    return value


def _require_bool(value, label):
    if not isinstance(value, bool):
        _fail(f"{label} must be a boolean")
    return value


def _require_exact_keys(value, label, expected):
    if not isinstance(value, dict):
        _fail(f"{label} must be an object")
    keys = set(value)
    if keys != set(expected):
        missing = sorted(set(expected) - keys)
        extra = sorted(keys - set(expected))
        _fail(f"{label} has wrong keys (missing={missing}, extra={extra})")


def safe_relative_path(root, value, label):
    if not isinstance(value, str) or not value:
        _fail(f"{label} must be a nonempty relative path")
    posix = PurePosixPath(value)
    if posix.is_absolute() or any(part in ("", ".", "..") for part in posix.parts):
        _fail(f"{label} must be a safe relative path: {value!r}")
    root = Path(root).resolve()
    candidate = root.joinpath(*posix.parts)
    try:
        resolved = candidate.resolve()
        resolved.relative_to(root)
    except (OSError, ValueError):
        _fail(f"{label} escapes the checkout: {value!r}")
    if not candidate.exists():
        _fail(f"missing {label}: {value}")
    return candidate


def _resolve_manifest_argument(root, value):
    path = Path(value)
    if path.is_absolute():
        return path
    return Path(root) / path


def load_manifest(manifest_path, root):
    root = Path(root).resolve()
    manifest_path = _resolve_manifest_argument(root, manifest_path)
    if not manifest_path.is_file():
        _fail(f"missing CI manifest: {manifest_path}")
    try:
        manifest_bytes = manifest_path.read_bytes()
    except OSError as error:
        _fail(f"cannot read CI manifest {manifest_path}: {error}")
    manifest = load_json_strict(manifest_path, "CI manifest")
    _require_exact_keys(
        manifest,
        "CI manifest",
        ("schema", "max_parallel", "ui", "lanes", "lane_order"),
    )
    if isinstance(manifest["schema"], bool) or manifest["schema"] != 1:
        _fail("CI manifest schema must be 1")
    max_parallel = _require_int(
        manifest["max_parallel"], "max_parallel", 1, MAX_PARALLEL_LIMIT
    )

    ui = manifest["ui"]
    _require_exact_keys(
        ui,
        "CI manifest ui",
        (
            "manifest",
            "runner",
            "timeout_minutes",
            "partition_env",
            "partitions_file_env",
            "report_env",
        ),
    )
    if ui["runner"] != RUNNER_XCODE:
        _fail(f"UI partitions must use verified runner {RUNNER_XCODE}")
    ui_timeout = _require_int(
        ui["timeout_minutes"], "ui.timeout_minutes", 1, 90
    )
    if ui["partition_env"] != UI_PARTITION_ENV:
        _fail(f"ui.partition_env must be {UI_PARTITION_ENV}")
    if ui["partitions_file_env"] != UI_PARTITIONS_FILE_ENV:
        _fail(
            f"ui.partitions_file_env must be {UI_PARTITIONS_FILE_ENV}"
        )
    if ui["report_env"] != UI_REPORT_ENV:
        _fail(f"ui.report_env must be {UI_REPORT_ENV}")
    ui_manifest_path = safe_relative_path(root, ui["manifest"], "ui.manifest")
    try:
        ui_manifest_bytes = ui_manifest_path.read_bytes()
    except OSError as error:
        _fail(f"cannot read UI partition manifest: {error}")
    ui_manifest = load_json_strict(ui_manifest_path, "UI partition manifest")
    _require_exact_keys(
        ui_manifest, "UI partition manifest", ("schema", "partitions")
    )
    if isinstance(ui_manifest["schema"], bool) or ui_manifest["schema"] != 1:
        _fail("UI partition manifest schema must be 1")
    raw_partitions = ui_manifest["partitions"]
    if not isinstance(raw_partitions, list) or not 1 <= len(raw_partitions) <= 20:
        _fail("UI partition manifest must list between 1 and 20 partitions")
    partition_ids = set()
    seen_journeys = set()
    partitions = []
    for index, raw_partition in enumerate(raw_partitions):
        label = f"UI partition {index}"
        _require_exact_keys(raw_partition, label, ("id", "journeys"))
        partition_id = raw_partition["id"]
        if not isinstance(partition_id, str) or not LANE_ID_RE.fullmatch(
            partition_id
        ):
            _fail(f"{label} has invalid id: {partition_id!r}")
        if partition_id in FIXED_LANE_IDS or partition_id in ("plan", "verify", "ui"):
            _fail(f"{label} id conflicts with a reserved lane: {partition_id}")
        if partition_id in partition_ids:
            _fail(f"duplicate UI partition id: {partition_id}")
        partition_ids.add(partition_id)
        journeys = raw_partition["journeys"]
        if not isinstance(journeys, list) or not journeys:
            _fail(f"{label} must list at least one journey")
        cleaned = []
        for journey in journeys:
            if not isinstance(journey, str) or not JOURNEY_RE.fullmatch(journey):
                _fail(f"{label} has invalid journey name: {journey!r}")
            if journey in seen_journeys:
                _fail(f"duplicate UI journey across partitions: {journey}")
            seen_journeys.add(journey)
            cleaned.append(journey)
        partitions.append({"id": partition_id, "journeys": tuple(cleaned)})

    raw_lanes = manifest["lanes"]
    if not isinstance(raw_lanes, list) or len(raw_lanes) != len(FIXED_LANE_IDS):
        _fail("CI manifest must list every fixed lane exactly once")
    lanes = {}
    for index, raw_lane in enumerate(raw_lanes):
        label = f"lane {index}"
        _require_exact_keys(
            raw_lane,
            label,
            ("id", "runner", "xcodegen", "timeout_minutes"),
        )
        lane_id = raw_lane["id"]
        if not isinstance(lane_id, str) or lane_id not in FIXED_LANE_IDS:
            _fail(f"{label} has unexpected id: {lane_id!r}")
        if lane_id in lanes:
            _fail(f"duplicate lane id: {lane_id}")
        runner = raw_lane["runner"]
        expected_runner = (
            RUNNER_UBUNTU if lane_id == RELEASE_TOOLING_ID else RUNNER_XCODE
        )
        if runner != expected_runner:
            _fail(
                f"lane {lane_id} must use verified runner {expected_runner}"
            )
        xcodegen = _require_bool(raw_lane["xcodegen"], f"{lane_id}.xcodegen")
        if xcodegen != (lane_id == "project-drift"):
            _fail(
                f"lane {lane_id} must set xcodegen only for project-drift"
            )
        timeout = _require_int(
            raw_lane["timeout_minutes"],
            f"{lane_id}.timeout_minutes",
            1,
            90,
        )
        lanes[lane_id] = {
            "id": lane_id,
            "runner": runner,
            "xcodegen": xcodegen,
            "timeout_minutes": timeout,
        }
    if set(lanes) != set(FIXED_LANE_IDS):
        _fail("CI manifest fixed lanes do not match the required lane set")

    lane_order = manifest["lane_order"]
    expected_order = set(FIXED_LANE_IDS) | {UI_MANIFEST_KEY}
    if (
        not isinstance(lane_order, list)
        or len(lane_order) != len(expected_order)
        or any(not isinstance(item, str) for item in lane_order)
        or len(set(lane_order)) != len(lane_order)
        or set(lane_order) != expected_order
    ):
        _fail(
            "lane_order must list every fixed lane and the ui placeholder exactly once"
        )

    return {
        "root": root,
        "path": manifest_path,
        "sha256": _sha256_bytes(manifest_bytes),
        "schema": 1,
        "max_parallel": max_parallel,
        "ui": {
            "manifest": ui["manifest"],
            "manifest_path": ui_manifest_path,
            "sha256": _sha256_bytes(ui_manifest_bytes),
            "runner": ui["runner"],
            "timeout_minutes": ui_timeout,
            "partition_env": ui["partition_env"],
            "partitions_file_env": ui["partitions_file_env"],
            "report_env": ui["report_env"],
            "partitions": tuple(partitions),
        },
        "lanes": lanes,
        "lane_order": tuple(lane_order),
    }


def discover_ui_journeys(root):
    root = Path(root).resolve()
    source = safe_relative_path(
        root, "MarinerUITests/SessionUITests.swift", "UI test source"
    )
    names = re.findall(
        r"^\s*func (test\w+)\(", source.read_text(encoding="utf-8"), re.M
    )
    if not names:
        _fail("no UI journey test methods found in SessionUITests.swift")
    if len(names) != len(set(names)):
        _fail("duplicate UI journey test methods found in SessionUITests.swift")
    return sorted(names)


def validate_ui_coverage(manifest):
    root = manifest["root"]
    live = discover_ui_journeys(root)
    manifest_names = [
        journey
        for partition in manifest["ui"]["partitions"]
        for journey in partition["journeys"]
    ]
    missing = sorted(set(live) - set(manifest_names))
    extra = sorted(set(manifest_names) - set(live))
    if missing or extra or sorted(manifest_names) != live:
        _fail(
            "UI partitions must cover the exact live journeys "
            f"(missing={missing}, extra={extra})"
        )
    return live


def _result_patterns(lane_id, kind):
    if kind == "ui-partition":
        return RESULT_BUNDLE_PATTERNS["ui-test"]
    return RESULT_BUNDLE_PATTERNS.get(lane_id, ())


def resolve_lanes(manifest):
    resolved = {}
    ordered_ids = []
    for item in manifest["lane_order"]:
        if item == UI_MANIFEST_KEY:
            for partition in manifest["ui"]["partitions"]:
                lane_id = partition["id"]
                lane = {
                    "id": lane_id,
                    "kind": "ui-partition",
                    "gate": "ui-test",
                    "partition": lane_id,
                    "journeys": partition["journeys"],
                    "runner": manifest["ui"]["runner"],
                    "xcodegen": False,
                    "timeout_minutes": manifest["ui"]["timeout_minutes"],
                    "command": ["bash", "scripts/verify/ui-test.sh"],
                    "partition_env": manifest["ui"]["partition_env"],
                    "partitions_file_env": manifest["ui"][
                        "partitions_file_env"
                    ],
                    "partitions_file": str(manifest["ui"]["manifest_path"]),
                    "report_env": manifest["ui"]["report_env"],
                    "report_path": f".build/ci-evidence/{lane_id}/ui_partition_report.json",
                    "result_bundle_patterns": _result_patterns(
                        lane_id, "ui-partition"
                    ),
                }
                resolved[lane_id] = lane
                ordered_ids.append(lane_id)
            continue
        fixed = manifest["lanes"][item]
        if item == RELEASE_TOOLING_ID:
            kind, gate = "release-tooling", None
            command = ["python3", "-B", "scripts/release/test_release.py"]
        elif item == UNSIGNED_ARCHIVE_ID:
            kind, gate = "unsigned-archive", None
            command = ["python3", "scripts/release/release.py", "unsigned"]
        else:
            kind, gate = "gate", item
            command = ["bash", f"scripts/verify/{item}.sh"]
        lane = {
            "id": item,
            "kind": kind,
            "gate": gate,
            "partition": None,
            "journeys": None,
            "runner": fixed["runner"],
            "xcodegen": fixed["xcodegen"],
            "timeout_minutes": fixed["timeout_minutes"],
            "command": command,
            "partition_env": None,
            "partitions_file_env": None,
            "partitions_file": None,
            "report_env": None,
            "report_path": None,
            "result_bundle_patterns": _result_patterns(item, kind),
        }
        resolved[item] = lane
        ordered_ids.append(item)
    return resolved, ordered_ids


def _require_executable(root, relative, label):
    path = safe_relative_path(root, relative, label)
    if not path.is_file() or not os.access(path, os.X_OK):
        _fail(f"{label} must be an executable file: {relative}")


def validate_executable_commands(manifest):
    root = manifest["root"]
    resolved, ordered_ids = resolve_lanes(manifest)
    fixed_gate_names = sorted(
        lane["gate"]
        for lane in resolved.values()
        if lane["kind"] == "gate"
    )
    if fixed_gate_names != sorted(FIXED_GATE_IDS):
        _fail(
            "CI plan must cover each fixed local gate exactly once "
            f"(found={fixed_gate_names})"
        )
    ui_lanes = [
        lane for lane in resolved.values() if lane["kind"] == "ui-partition"
    ]
    if not ui_lanes or any(lane["gate"] != "ui-test" for lane in ui_lanes):
        _fail("CI plan must cover ui-test with at least one UI partition")
    covered_gates = sorted(set(fixed_gate_names) | {"ui-test"})
    if covered_gates != sorted(GATE_NAMES):
        _fail(
            "CI plan must cover exactly the ten local gates "
            f"(found={covered_gates})"
        )
    release_ids = sorted(
        lane["id"]
        for lane in resolved.values()
        if lane["kind"] in ("release-tooling", "unsigned-archive")
    )
    expected_release = sorted((RELEASE_TOOLING_ID, UNSIGNED_ARCHIVE_ID))
    if release_ids != expected_release:
        _fail(
            "CI plan must cover both release checks "
            f"(found={release_ids})"
        )
    if sorted(resolved) != sorted(ordered_ids) or len(set(ordered_ids)) != len(
        ordered_ids
    ):
        _fail("CI plan lanes must be unique and ordered once")

    verify_sh = safe_relative_path(root, "scripts/verify.sh", "verify entrypoint")
    if not verify_sh.is_file() or not os.access(verify_sh, os.X_OK):
        _fail("scripts/verify.sh must be executable")
    verify_text = verify_sh.read_text(encoding="utf-8")
    for gate in GATE_NAMES:
        if not re.search(
            rf"^\s*add_gate\s+{re.escape(gate)}\s*$", verify_text, re.MULTILINE
        ):
            _fail(f"scripts/verify.sh does not wire local gate: {gate}")

    for lane_id in ordered_ids:
        lane = resolved[lane_id]
        command = lane["command"]
        if command[0] == "bash":
            if len(command) != 2 or not command[1].startswith("scripts/verify/"):
                _fail(f"lane {lane_id} has unsafe bash command: {command}")
            _require_executable(root, command[1], f"lane {lane_id} command")
        elif command[0] == "python3":
            if lane["kind"] == "release-tooling":
                if command != [
                    "python3",
                    "-B",
                    "scripts/release/test_release.py",
                ]:
                    _fail(f"unexpected release tooling command: {command}")
                safe_relative_path(
                    root, "scripts/release/test_release.py", "release tooling test"
                )
            elif lane["kind"] == "unsigned-archive":
                if command != [
                    "python3",
                    "scripts/release/release.py",
                    "unsigned",
                ]:
                    _fail(f"unexpected unsigned archive command: {command}")
                release_path = safe_relative_path(
                    root, "scripts/release/release.py", "release script"
                )
                if not release_path.is_file():
                    _fail("scripts/release/release.py must be a file")
            else:
                _fail(f"lane {lane_id} has unexpected python3 command")
        else:
            _fail(f"lane {lane_id} has unsupported command: {command}")
    return resolved, ordered_ids


def validate_ui_report(report, lane, live_journeys):
    if not isinstance(report, dict):
        _fail(f"UI report for {lane['id']} must be an object")
    expected_keys = {
        "schema",
        "partition",
        "selected",
        "executed",
        "passed",
        "enumerated",
        "full_union_verified",
    }
    if set(report) != expected_keys:
        missing = sorted(expected_keys - set(report))
        extra = sorted(set(report) - expected_keys)
        _fail(
            f"UI report for {lane['id']} has wrong keys "
            f"(missing={missing}, extra={extra})"
        )
    if isinstance(report["schema"], bool) or report["schema"] != 1:
        _fail(f"UI report for {lane['id']} schema must be 1")
    if report["partition"] != lane["id"]:
        _fail(
            f"UI report partition {report['partition']!r} does not match "
            f"lane {lane['id']}"
        )
    if report["full_union_verified"] is not True:
        _fail(f"UI report for {lane['id']} must verify the full union")

    def string_list(value, label):
        if not isinstance(value, list) or any(
            not isinstance(item, str) or not JOURNEY_RE.fullmatch(item)
            for item in value
        ):
            _fail(f"UI report {label} for {lane['id']} is malformed")
        if len(value) != len(set(value)):
            _fail(f"UI report {label} for {lane['id']} has duplicates")
        return value

    expected = list(lane["journeys"])
    selected = string_list(report["selected"], "selected")
    executed = string_list(report["executed"], "executed")
    passed = string_list(report["passed"], "passed")
    enumerated = string_list(report["enumerated"], "enumerated")
    if sorted(selected) != sorted(expected):
        _fail(f"UI report selected journeys do not match lane {lane['id']}")
    if sorted(executed) != sorted(expected):
        _fail(f"UI report executed journeys do not match lane {lane['id']}")
    if sorted(passed) != sorted(expected):
        _fail(f"UI report passed journeys do not match lane {lane['id']}")
    if sorted(enumerated) != sorted(live_journeys):
        _fail(
            f"UI report enumerated journeys do not match live enumeration "
            f"for lane {lane['id']}"
        )
    return report


def validate_workflow_wiring(root, workflow_path):
    root = Path(root).resolve()
    path = Path(workflow_path)
    if not path.is_absolute():
        path = root / path
    if not path.is_file():
        _fail(f"missing verification workflow: {path}")
    text = path.read_text(encoding="utf-8")
    required = (
        "name: Verify",
        "on:\n  push:\n    branches: [main]\n  pull_request:\n",
        "permissions:\n  contents: read\n",
        "concurrency:\n  group: verify-${{ github.ref }}\n  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n",
        "persist-credentials: false",
        "python3 -B scripts/ci/verify_manifest.py plan --manifest scripts/ci/verify_manifest.json",
        "python3 -B scripts/ci/run_lane.py --manifest scripts/ci/verify_manifest.json",
        "python3 -B scripts/ci/aggregate_evidence.py --manifest scripts/ci/verify_manifest.json --download-dir .build/ci-download",
        "  lane:\n    name: ${{ matrix.id }}\n",
        "verify-evidence-",
        "verify-diagnostics-",
        "retention-days: 14",
        "include-hidden-files: true",
        "if-no-files-found: error",
        "if: always()\n        uses: actions/upload-artifact@",
        "if: always() && matrix.diagnostics == 'true'\n        uses: actions/upload-artifact@",
        "merge-multiple: false",
        "NEEDS_JSON: ${{ toJSON(needs) }}",
        "./.github/actions/setup-apple-ci",
    )
    for needle in required:
        if needle not in text:
            _fail(f"verification workflow is missing required wiring: {needle!r}")
    forbidden = (
        "pull_request_target",
        "self-hosted",
        "contents: write",
        "actions: write",
        "packages: write",
        "secrets.",
        "workflow_dispatch",
        "schedule:",
        "continue-on-error",
        "MARINER_UI_ONLY_TEST",
        "MARINER_UI_TESTS",
        "MARINER_UI_REQUIRE_ALL",
        "MARINER_UI_PARTITIONS_FILE",
        "scripts/release/release.py signed",
        "scripts/release/release.py export",
        "scripts/release/release.py testflight",
    )
    for needle in forbidden:
        if needle in text:
            _fail(f"verification workflow contains forbidden content: {needle!r}")
    if not re.search(
        r"(?ms)^  verify:\n(?:(?!^  [A-Za-z0-9_-]+:\n).)*?^    name: verify\n"
        r"(?:(?!^  [A-Za-z0-9_-]+:\n).)*?^    if: always\(\)\n"
        r"(?:(?!^  [A-Za-z0-9_-]+:\n).)*?^    needs: \[plan, lane\]\n",
        text,
    ):
        _fail("verify job must be a named always-run fail-closed fan-in")
    action = root / ".github/actions/setup-apple-ci/action.yml"
    if not action.is_file():
        _fail("missing reusable setup action: .github/actions/setup-apple-ci/action.yml")
    return text


def validate_repository(manifest, workflow_path=None):
    validate_ui_coverage(manifest)
    validate_executable_commands(manifest)
    if workflow_path is not None:
        validate_workflow_wiring(manifest["root"], workflow_path)
    return manifest


def github_context(environ, root):
    if environ.get("GITHUB_ACTIONS") != "true":
        _fail("CI context requires GITHUB_ACTIONS=true")
    sha = environ.get("GITHUB_SHA", "")
    if not SHA_RE.fullmatch(sha):
        _fail("GITHUB_SHA must be a 40-character lowercase commit SHA")
    run_id = environ.get("GITHUB_RUN_ID", "")
    if not DIGITS_RE.fullmatch(run_id):
        _fail("GITHUB_RUN_ID must be numeric")
    run_attempt = environ.get("GITHUB_RUN_ATTEMPT", "")
    if not DIGITS_RE.fullmatch(run_attempt):
        _fail("GITHUB_RUN_ATTEMPT must be numeric")
    repository = environ.get("GITHUB_REPOSITORY", "")
    if not REPOSITORY_RE.fullmatch(repository):
        _fail("GITHUB_REPOSITORY must be owner/repo")
    ref = environ.get("GITHUB_REF", "")
    if not ref.strip():
        _fail("GITHUB_REF must be set")
    event = environ.get("GITHUB_EVENT_NAME", "")
    if event not in EVENTS:
        _fail(f"unsupported GitHub event: {event!r}")
    workflow = environ.get("GITHUB_WORKFLOW", "")
    if workflow != WORKFLOW_NAME:
        _fail(f"GITHUB_WORKFLOW must be {WORKFLOW_NAME}")
    try:
        head = subprocess.check_output(
            ["git", "-C", str(root), "rev-parse", "HEAD"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        _fail(f"cannot read checked-out revision: {error}")
    if head != sha:
        _fail(
            f"checked-out revision {head} does not match GITHUB_SHA {sha}"
        )
    return {
        "revision": sha,
        "checked_out_revision": head,
        "run_id": run_id,
        "run_attempt": run_attempt,
        "repository": repository,
        "ref": ref,
        "event_name": event,
        "workflow": workflow,
    }


def plan_outputs(manifest):
    resolved, ordered_ids = resolve_lanes(manifest)
    include = []
    for lane_id in ordered_ids:
        lane = resolved[lane_id]
        include.append(
            {
                "id": lane_id,
                "runner": lane["runner"],
                "setup": "apple" if lane["runner"] == RUNNER_XCODE else "none",
                "xcodegen": "true" if lane["xcodegen"] else "false",
                "timeout_minutes": lane["timeout_minutes"],
                "kind": lane["kind"],
                "diagnostics": "true"
                if lane["result_bundle_patterns"]
                else "false",
                "diagnostics_path": lane["result_bundle_patterns"][0]
                if lane["result_bundle_patterns"]
                else "",
            }
        )
    matrix = {"include": include}
    return {
        "matrix": json.dumps(matrix, separators=(",", ":"), sort_keys=True),
        "max_parallel": str(manifest["max_parallel"]),
        "manifest_sha256": manifest["sha256"],
        "ui_manifest_sha256": manifest["ui"]["sha256"],
    }


def write_github_output(values, output_path):
    if not output_path:
        _fail("GITHUB_OUTPUT is not set")
    lines = []
    for key in sorted(values):
        value = str(values[key])
        if "\n" in value or "\r" in value:
            _fail(f"GitHub output {key} must be a single line")
        lines.append(f"{key}={value}\n")
    with open(output_path, "a", encoding="utf-8") as handle:
        handle.writelines(lines)


def command_validate(root, manifest_argument, workflow_argument):
    root = Path(root).resolve()
    manifest = load_manifest(manifest_argument, root)
    validate_repository(manifest, workflow_path=workflow_argument)
    resolved, ordered_ids = resolve_lanes(manifest)
    live = discover_ui_journeys(root)
    partitions = ",".join(p["id"] for p in manifest["ui"]["partitions"])
    print(
        "OK - CI plan covers ten local gates and both release checks: "
        + " ".join(GATE_NAMES)
        + "; release lanes "
        + RELEASE_TOOLING_ID
        + " "
        + UNSIGNED_ARCHIVE_ID
        + f"; UI partitions {partitions} ({len(live)} journeys); "
        + f"max_parallel {manifest['max_parallel']}; "
        + f"{len(ordered_ids)} isolated lanes"
    )
    for lane_id in (RELEASE_TOOLING_ID, UNSIGNED_ARCHIVE_ID):
        print(f"{lane_id}: {' '.join(resolved[lane_id]['command'])}")
    return 0


def command_plan(root, manifest_argument):
    root = Path(root).resolve()
    manifest = load_manifest(manifest_argument, root)
    validate_repository(
        manifest, workflow_path=".github/workflows/verify.yml"
    )
    context = github_context(os.environ, root)
    outputs = plan_outputs(manifest)
    outputs.update(
        {
            "revision": context["revision"],
            "run_id": context["run_id"],
            "run_attempt": context["run_attempt"],
        }
    )
    write_github_output(outputs, os.environ.get("GITHUB_OUTPUT", ""))
    _resolved, ordered_ids = resolve_lanes(manifest)
    print(
        "Planned "
        + str(len(ordered_ids))
        + f" isolated lanes at revision {context['revision']} "
        + f"run {context['run_id']}/{context['run_attempt']} "
        + f"with max_parallel {manifest['max_parallel']}"
    )
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    validate = commands.add_parser("validate")
    validate.add_argument("--manifest", required=True)
    validate.add_argument(
        "--workflow", default=".github/workflows/verify.yml"
    )
    plan = commands.add_parser("plan")
    plan.add_argument("--manifest", required=True)
    args = parser.parse_args(argv)
    root = Path.cwd()
    try:
        if args.action == "validate":
            return command_validate(root, args.manifest, args.workflow)
        return command_plan(root, args.manifest)
    except ManifestError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
