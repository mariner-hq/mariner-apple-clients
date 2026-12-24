"""Fail-closed fan-in aggregation for isolated CI verification evidence."""

import argparse
import datetime
import fnmatch
import hashlib
import json
import math
import os
from pathlib import Path
import sys

import verify_manifest


REQUIRED_EVIDENCE_KEYS = {
    "schema",
    "lane_id",
    "kind",
    "gate",
    "partition",
    "journeys",
    "revision",
    "checked_out_revision",
    "run_id",
    "run_attempt",
    "repository",
    "ref",
    "event_name",
    "workflow",
    "manifest_sha256",
    "ui_manifest_sha256",
    "command",
    "started_at",
    "completed_at",
    "duration_seconds",
    "exit_code",
    "status",
    "log",
    "result_bundles",
    "ui_report",
    "runner_os",
}
ALLOWED_EVIDENCE_KEYS = REQUIRED_EVIDENCE_KEYS | {"error"}
EVIDENCE_ARTIFACT_PREFIX = "verify-evidence-"
TIMESTAMP_FORMAT = "%Y-%m-%dT%H:%M:%S.%fZ"
RERUN_ALL_GUIDANCE = (
    'missing lane evidence: use "Re-run all jobs" for this workflow run to '
    "regenerate complete same-attempt evidence; do not use Re-run failed jobs "
    "or evidence from another attempt"
)


def parse_timestamp(value, label):
    if not isinstance(value, str) or not value:
        verify_manifest._fail(f"{label} is missing")
    try:
        return datetime.datetime.strptime(value, TIMESTAMP_FORMAT)
    except ValueError:
        verify_manifest._fail(f"{label} is not an ISO UTC timestamp: {value!r}")


def _sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def _validate_needs(needs, manifest, context):
    errors = []
    if not isinstance(needs, dict):
        return ["fan-in needs context is not an object"]
    if set(needs) != {"plan", "lane"}:
        errors.append(
            "fan-in needs context must contain exactly plan and lane "
            f"(found {sorted(needs)})"
        )
    plan = needs.get("plan")
    if not isinstance(plan, dict):
        errors.append("missing plan job in needs context")
    else:
        if plan.get("result") != "success":
            errors.append(
                f"plan job did not succeed (result={plan.get('result')!r})"
            )
        outputs = plan.get("outputs")
        if not isinstance(outputs, dict):
            errors.append("plan job outputs are missing")
        else:
            expected_plan = verify_manifest.plan_outputs(manifest)
            expected_outputs = {
                "matrix": expected_plan["matrix"],
                "max_parallel": expected_plan["max_parallel"],
                "manifest_sha256": manifest["sha256"],
                "ui_manifest_sha256": manifest["ui"]["sha256"],
                "revision": context["revision"],
                "run_id": context["run_id"],
                "run_attempt": context["run_attempt"],
            }
            for key, expected in expected_outputs.items():
                if outputs.get(key) != expected:
                    errors.append(
                        f"plan output {key} does not match this checkout or run attempt"
                    )
    lane = needs.get("lane")
    if not isinstance(lane, dict):
        errors.append("missing lane job in needs context")
    elif lane.get("result") != "success":
        errors.append(
            f"lane matrix job did not succeed (result={lane.get('result')!r})"
        )
    return errors


def _validate_log(evidence, artifact, lane, errors):
    log = evidence.get("log")
    if not isinstance(log, dict) or set(log) != {"path", "sha256", "bytes"}:
        errors.append(f"lane {lane['id']}: malformed log evidence")
        return
    expected_path = f".build/verify-logs/lane-{lane['id']}.log"
    if log.get("path") != expected_path:
        errors.append(f"lane {lane['id']}: unexpected log path")
    artifact_log = artifact / "verify-logs" / f"lane-{lane['id']}.log"
    if artifact_log.is_symlink():
        errors.append(
            f"lane {lane['id']}: partial evidence, log file must not be a symlink"
        )
        return
    if not artifact_log.is_file():
        errors.append(
            f"lane {lane['id']}: partial evidence, missing log file"
        )
        return
    size = artifact_log.stat().st_size
    if log.get("bytes") != size:
        errors.append(f"lane {lane['id']}: log size does not match evidence")
    if not isinstance(log.get("sha256"), str) or log[
        "sha256"
    ] != _sha256(artifact_log):
        errors.append(f"lane {lane['id']}: log digest does not match evidence")


def _validate_evidence(evidence, artifact, lane, manifest, context, live_journeys):
    errors = []
    if not isinstance(evidence, dict):
        return [f"lane {lane['id']}: evidence is not an object"]
    keys = set(evidence)
    if not REQUIRED_EVIDENCE_KEYS <= keys <= ALLOWED_EVIDENCE_KEYS:
        missing = sorted(REQUIRED_EVIDENCE_KEYS - keys)
        extra = sorted(keys - ALLOWED_EVIDENCE_KEYS)
        return [
            f"lane {lane['id']}: malformed evidence keys "
            f"(missing={missing}, extra={extra})"
        ]
    if "error" in evidence:
        errors.append(f"lane {lane['id']}: evidence contains an error")
    if evidence.get("status") != "passed":
        errors.append(
            f"lane {lane['id']}: partial or non-passing evidence "
            f"(status={evidence.get('status')!r})"
        )
    if evidence.get("schema") != 1 or isinstance(evidence.get("schema"), bool):
        errors.append(f"lane {lane['id']}: evidence schema must be 1")
    if evidence.get("lane_id") != lane["id"]:
        errors.append(f"lane {lane['id']}: evidence lane_id mismatch")
    if evidence.get("kind") != lane["kind"]:
        errors.append(f"lane {lane['id']}: evidence kind mismatch")
    if evidence.get("gate") != lane["gate"]:
        errors.append(f"lane {lane['id']}: evidence gate mismatch")
    if evidence.get("partition") != lane["partition"]:
        errors.append(f"lane {lane['id']}: evidence partition mismatch")
    expected_journeys = (
        list(lane["journeys"]) if lane["journeys"] is not None else None
    )
    if evidence.get("journeys") != expected_journeys:
        errors.append(f"lane {lane['id']}: evidence journeys mismatch")
    if evidence.get("revision") != context["revision"]:
        errors.append(f"lane {lane['id']}: evidence revision mismatch")
    if evidence.get("checked_out_revision") != context["revision"]:
        errors.append(
            f"lane {lane['id']}: evidence checked-out revision mismatch"
        )
    for key in ("run_id", "run_attempt", "repository", "ref", "event_name", "workflow"):
        if evidence.get(key) != context[key]:
            errors.append(f"lane {lane['id']}: evidence {key} mismatch")
    if evidence.get("manifest_sha256") != manifest["sha256"]:
        errors.append(f"lane {lane['id']}: evidence manifest digest mismatch")
    if evidence.get("ui_manifest_sha256") != manifest["ui"]["sha256"]:
        errors.append(
            f"lane {lane['id']}: evidence UI manifest digest mismatch"
        )
    if evidence.get("command") != list(lane["command"]):
        errors.append(f"lane {lane['id']}: evidence command mismatch")
    expected_os = (
        "macOS" if lane["runner"] == verify_manifest.RUNNER_XCODE else "Linux"
    )
    if evidence.get("runner_os") != expected_os:
        errors.append(f"lane {lane['id']}: evidence runner OS mismatch")
    try:
        started_at = parse_timestamp(
            evidence.get("started_at"), f"lane {lane['id']} started_at"
        )
        completed_at = parse_timestamp(
            evidence.get("completed_at"), f"lane {lane['id']} completed_at"
        )
        if completed_at < started_at:
            errors.append(
                f"lane {lane['id']}: completed_at precedes started_at"
            )
    except verify_manifest.ManifestError as error:
        errors.append(f"lane {lane['id']}: partial evidence, {error}")
    duration = evidence.get("duration_seconds")
    if (
        isinstance(duration, bool)
        or not isinstance(duration, (int, float))
        or not math.isfinite(duration)
        or duration < 0
    ):
        errors.append(f"lane {lane['id']}: invalid duration_seconds")
    exit_code = evidence.get("exit_code")
    if isinstance(exit_code, bool) or exit_code != 0:
        errors.append(f"lane {lane['id']}: non-zero or missing exit code")
    _validate_log(evidence, artifact, lane, errors)

    bundles = evidence.get("result_bundles")
    if not isinstance(bundles, list) or any(
        not isinstance(item, str) or not item for item in bundles
    ):
        errors.append(f"lane {lane['id']}: malformed result bundle evidence")
    elif lane["result_bundle_patterns"]:
        if not bundles:
            errors.append(
                f"lane {lane['id']}: partial evidence, missing required result bundle"
            )
        else:
            for bundle in bundles:
                if not any(
                    fnmatch.fnmatchcase(bundle, pattern)
                    for pattern in lane["result_bundle_patterns"]
                ):
                    errors.append(
                        f"lane {lane['id']}: unexpected result bundle path {bundle!r}"
                    )
    elif bundles:
        errors.append(
            f"lane {lane['id']}: unexpected result bundle evidence"
        )

    ui_report = evidence.get("ui_report")
    if lane["kind"] == "ui-partition":
        if not isinstance(ui_report, dict) or set(ui_report) != {
            "path",
            "sha256",
            "bytes",
        }:
            errors.append(
                f"lane {lane['id']}: partial evidence, missing UI report"
            )
        else:
            expected_report = lane["report_path"]
            if ui_report.get("path") != expected_report:
                errors.append(f"lane {lane['id']}: unexpected UI report path")
            artifact_report = (
                artifact / "ci-evidence" / lane["id"] / "ui_partition_report.json"
            )
            if artifact_report.is_symlink() or not artifact_report.is_file():
                errors.append(
                    f"lane {lane['id']}: partial evidence, missing UI report file"
                )
            else:
                if ui_report.get("bytes") != artifact_report.stat().st_size:
                    errors.append(f"lane {lane['id']}: UI report size mismatch")
                if ui_report.get("sha256") != _sha256(artifact_report):
                    errors.append(f"lane {lane['id']}: UI report digest mismatch")
                try:
                    report = verify_manifest.load_json_strict(
                        artifact_report, f"UI report for {lane['id']}"
                    )
                    verify_manifest.validate_ui_report(
                        report, lane, live_journeys
                    )
                except verify_manifest.ManifestError as error:
                    errors.append(f"lane {lane['id']}: {error}")
    elif ui_report is not None:
        errors.append(f"lane {lane['id']}: unexpected UI report evidence")
    return errors


def validate_evidence_tree(download_dir, manifest, context, needs):
    errors = []
    live_journeys = verify_manifest.validate_ui_coverage(manifest)
    resolved, ordered_ids = verify_manifest.validate_executable_commands(
        manifest
    )
    errors.extend(_validate_needs(needs, manifest, context))

    download_dir = Path(download_dir)
    if download_dir.is_symlink() or not download_dir.is_dir():
        return errors + [
            "missing evidence download directory; all lanes are missing",
            RERUN_ALL_GUIDANCE,
        ]
    top_entries = sorted(download_dir.iterdir())
    if not top_entries:
        errors.append("no evidence artifacts were downloaded; all lanes are missing")

    artifact_prefix = (
        EVIDENCE_ARTIFACT_PREFIX
        + context["run_id"]
        + "-"
        + context["run_attempt"]
        + "-"
    )
    expected_artifacts = {
        artifact_prefix + lane_id: lane_id for lane_id in ordered_ids
    }
    present_lanes = set()
    reported_lanes = {}
    for artifact in top_entries:
        if artifact.is_symlink() or not artifact.is_dir():
            errors.append(f"unexpected entry in evidence download: {artifact.name}")
            continue
        if artifact.name not in expected_artifacts:
            errors.append(f"unexpected evidence artifact: {artifact.name}")
            continue
        lane_id = expected_artifacts[artifact.name]
        ci_dir = artifact / "ci-evidence"
        expected_evidence = ci_dir / lane_id / "evidence.json"
        if ci_dir.is_symlink():
            errors.append(f"lane {lane_id}: ci-evidence must not be a symlink")
            continue
        if not ci_dir.is_dir():
            errors.append(f"lane {lane_id}: missing ci-evidence directory")
            continue
        if expected_evidence.is_symlink():
            errors.append(f"lane {lane_id}: evidence file must not be a symlink")
            continue
        all_evidence = []
        for path in sorted(ci_dir.rglob("evidence.json")):
            if path.is_symlink():
                errors.append(
                    f"lane {lane_id}: evidence file must not be a symlink"
                )
                continue
            all_evidence.append(path)
        unexpected_evidence = [
            path
            for path in all_evidence
            if path.relative_to(ci_dir) != Path(lane_id, "evidence.json")
        ]
        for path in unexpected_evidence:
            errors.append(
                f"lane {lane_id}: duplicate or unexpected CI evidence path "
                f"{path.relative_to(artifact)}"
            )
        if len(all_evidence) > 1:
            errors.append(
                f"lane {lane_id}: duplicate CI evidence files in artifact"
            )
        if not expected_evidence.is_file():
            errors.append(f"lane {lane_id}: missing CI evidence.json")
            continue
        present_lanes.add(lane_id)
        try:
            evidence = verify_manifest.load_json_strict(
                expected_evidence, f"evidence for {lane_id}"
            )
        except verify_manifest.ManifestError as error:
            errors.append(f"lane {lane_id}: {error}")
            continue
        reported_lane = (
            evidence.get("lane_id") if isinstance(evidence, dict) else None
        )
        if isinstance(reported_lane, str):
            if reported_lane in reported_lanes:
                errors.append(
                    f"lane {lane_id}: duplicate reported lane_id "
                    f"{reported_lane} (already reported by "
                    f"{reported_lanes[reported_lane]})"
                )
            else:
                reported_lanes[reported_lane] = lane_id
        errors.extend(
            _validate_evidence(
                evidence,
                artifact,
                resolved[lane_id],
                manifest,
                context,
                live_journeys,
            )
        )
    missing_lanes = [
        lane_id for lane_id in ordered_ids if lane_id not in present_lanes
    ]
    for lane_id in missing_lanes:
        errors.append(f"lane {lane_id}: missing evidence")
    if missing_lanes:
        errors.append(RERUN_ALL_GUIDANCE)
    return errors


def run_aggregate(manifest_path, download_dir):
    root = Path.cwd().resolve()
    manifest = verify_manifest.load_manifest(manifest_path, root)
    verify_manifest.validate_repository(
        manifest, workflow_path=".github/workflows/verify.yml"
    )
    context = verify_manifest.github_context(os.environ, root)
    needs_raw = os.environ.get("NEEDS_JSON", "")
    if not needs_raw.strip():
        raise verify_manifest.ManifestError("NEEDS_JSON must be set")
    needs = verify_manifest.parse_json_strict(needs_raw, "NEEDS_JSON")
    errors = validate_evidence_tree(download_dir, manifest, context, needs)
    if errors:
        for message in errors:
            print("ERROR: " + message, file=sys.stderr)
        print(
            f"Verification evidence failed with {len(errors)} issue(s).",
            file=sys.stderr,
        )
        return 1
    resolved, ordered_ids = verify_manifest.validate_executable_commands(
        manifest
    )
    print(
        f"OK - {len(ordered_ids)} isolated CI lanes passed at revision "
        f"{context['revision']} run {context['run_id']}/{context['run_attempt']}"
    )
    for lane_id in ordered_ids:
        lane = resolved[lane_id]
        print(
            f"PASS  {lane_id} ({lane['kind']}, runner {lane['runner']})"
        )
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--download-dir", required=True)
    args = parser.parse_args(argv)
    try:
        return run_aggregate(args.manifest, args.download_dir)
    except verify_manifest.ManifestError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
