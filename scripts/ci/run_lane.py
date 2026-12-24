"""Run one isolated CI verification lane and write fail-closed evidence."""

import argparse
import datetime
import fnmatch
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import sys

import verify_manifest


SELECTOR_ENV_KEYS = (
    "MARINER_UI_ONLY_TEST",
    "MARINER_UI_TESTS",
    "MARINER_UI_REQUIRE_ALL",
)
LANE_ENV = "LANE_ID"


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc)


def format_timestamp(value):
    return value.strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def atomic_write_json(path, payload):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    text = json.dumps(
        payload, indent=2, sort_keys=True, allow_nan=False
    ) + "\n"
    with open(temporary, "w", encoding="utf-8") as handle:
        handle.write(text)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(temporary, path)


def elapsed_seconds(started_at, completed_at):
    try:
        duration = (completed_at - started_at).total_seconds()
    except (AttributeError, TypeError, OverflowError) as error:
        raise RuntimeError(f"cannot compute lane duration: {error}") from error
    if (
        isinstance(duration, bool)
        or not isinstance(duration, (int, float))
        or not math.isfinite(duration)
        or duration < 0
    ):
        raise RuntimeError(
            "lane duration must be a finite non-negative number of seconds"
        )
    return duration


def _hash_file(path):
    data = Path(path).read_bytes()
    return {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}


def find_result_bundles(root, patterns):
    found = []
    seen = set()
    for pattern in patterns:
        for path in sorted(Path(root).glob(pattern)):
            if not path.is_dir():
                continue
            relative = path.relative_to(root).as_posix()
            if relative in seen:
                continue
            seen.add(relative)
            try:
                entries = list(path.iterdir())
            except OSError as error:
                raise RuntimeError(
                    f"cannot inspect result bundle {relative}: {error}"
                )
            if not entries:
                raise RuntimeError(f"empty result bundle: {relative}")
            found.append(relative)
    return sorted(found)


def clear_result_bundles(root, patterns):
    for pattern in patterns:
        for path in sorted(Path(root).glob(pattern)):
            if path.is_symlink() or path.is_file():
                path.unlink()
            elif path.is_dir():
                shutil.rmtree(path)


def validate_result_bundles(lane, bundles):
    patterns = lane["result_bundle_patterns"]
    if not patterns:
        return
    if not bundles:
        raise RuntimeError(
            f"lane {lane['id']} did not produce a required result bundle"
        )
    for bundle in bundles:
        if not isinstance(bundle, str) or not bundle:
            raise RuntimeError("malformed result bundle evidence")
        if not any(fnmatch.fnmatchcase(bundle, pattern) for pattern in patterns):
            raise RuntimeError(
                f"unexpected result bundle path for {lane['id']}: {bundle}"
            )


def build_evidence(manifest, lane, context, started_at):
    return {
        "schema": 1,
        "lane_id": lane["id"],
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
        "started_at": format_timestamp(started_at),
        "completed_at": None,
        "duration_seconds": None,
        "exit_code": None,
        "status": "started",
        "log": None,
        "result_bundles": [],
        "ui_report": None,
        "runner_os": os.environ.get("RUNNER_OS"),
    }


def _check_environment(lane):
    root = Path.cwd().resolve()
    for key in SELECTOR_ENV_KEYS + (verify_manifest.UI_PARTITIONS_FILE_ENV,):
        if key in os.environ:
            raise verify_manifest.ManifestError(
                f"CI cannot run with {key} set"
            )
    if lane["kind"] == "ui-partition":
        for key in (
            lane["partition_env"],
            lane["partitions_file_env"],
            lane["report_env"],
        ):
            if key in os.environ:
                raise verify_manifest.ManifestError(
                    f"CI runner must own {key}; it must not be preset"
                )
    else:
        for key in (
            verify_manifest.UI_PARTITION_ENV,
            verify_manifest.UI_PARTITIONS_FILE_ENV,
            verify_manifest.UI_REPORT_ENV,
        ):
            if key in os.environ:
                raise verify_manifest.ManifestError(
                    f"non-UI lane cannot run with {key} set"
                )
    if not root.is_dir():
        raise verify_manifest.ManifestError("working directory is not a repository")
    return root


def _child_environment(root, lane):
    env = dict(os.environ)
    for key in SELECTOR_ENV_KEYS + (verify_manifest.UI_PARTITIONS_FILE_ENV,):
        env.pop(key, None)
    if lane["kind"] == "ui-partition":
        env[lane["partition_env"]] = lane["id"]
        env[lane["partitions_file_env"]] = lane["partitions_file"]
        env[lane["report_env"]] = str(root / lane["report_path"])
    return env


def run_lane(manifest_path):
    root = Path.cwd().resolve()
    manifest = verify_manifest.load_manifest(manifest_path, root)
    verify_manifest.validate_repository(manifest)
    lane_id = os.environ.get(LANE_ENV, "")
    if not lane_id:
        raise verify_manifest.ManifestError(f"{LANE_ENV} must be set")
    resolved, _ordered = verify_manifest.resolve_lanes(manifest)
    if lane_id not in resolved:
        raise verify_manifest.ManifestError(f"unknown CI lane: {lane_id}")
    lane = resolved[lane_id]
    _check_environment(lane)
    context = verify_manifest.github_context(os.environ, root)
    live_journeys = (
        verify_manifest.discover_ui_journeys(root)
        if lane["kind"] == "ui-partition"
        else None
    )

    evidence_dir = root / ".build/ci-evidence" / lane_id
    evidence_path = evidence_dir / "evidence.json"
    log_rel = PurePosixPath(".build/verify-logs/lane-" + lane_id + ".log")
    log_path = root / log_rel
    log_path.parent.mkdir(parents=True, exist_ok=True)
    evidence_dir.mkdir(parents=True, exist_ok=True)
    if evidence_path.exists():
        evidence_path.unlink()
    if log_path.exists():
        log_path.unlink()
    report_path = root / lane["report_path"] if lane["report_path"] else None
    if report_path is not None and report_path.exists():
        report_path.unlink()
    clear_result_bundles(root, lane["result_bundle_patterns"])

    started_at = utc_now()
    evidence = build_evidence(manifest, lane, context, started_at)
    atomic_write_json(evidence_path, evidence)

    env = _child_environment(root, lane)
    command = list(lane["command"])
    exit_code = None
    error_message = None
    with open(log_path, "w", encoding="utf-8") as log_handle:
        try:
            process = subprocess.Popen(
                command,
                cwd=root,
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
        except OSError as error:
            error_message = f"cannot start lane command: {error}"
            log_handle.write(error_message + "\n")
            log_handle.flush()
            sys.stdout.write(error_message + "\n")
            sys.stdout.flush()
            exit_code = 1
        else:
            if process.stdout is None:
                exit_code = 1
                error_message = "lane command did not provide an output stream"
            else:
                for line in process.stdout:
                    sys.stdout.write(line)
                    sys.stdout.flush()
                    log_handle.write(line)
                    log_handle.flush()
                process.stdout.close()
                exit_code = process.wait()

    completed_at = utc_now()
    duration = elapsed_seconds(started_at, completed_at)
    status = "passed" if exit_code == 0 else "failed"
    if exit_code == 0 and error_message is None:
        try:
            bundles = find_result_bundles(root, lane["result_bundle_patterns"])
            validate_result_bundles(lane, bundles)
            evidence["result_bundles"] = bundles
            if lane["kind"] == "ui-partition":
                report = verify_manifest.load_json_strict(
                    report_path, f"UI report for {lane_id}"
                )
                verify_manifest.validate_ui_report(
                    report, lane, live_journeys
                )
                evidence["ui_report"] = {
                    "path": lane["report_path"],
                    **_hash_file(report_path),
                }
        except (OSError, RuntimeError, verify_manifest.ManifestError) as error:
            status = "error"
            exit_code = 1
            error_message = str(error)
            sys.stdout.write("ERROR: " + error_message + "\n")
            sys.stdout.flush()
    elif exit_code != 0 and error_message is None:
        error_message = f"lane command exited with status {exit_code}"

    evidence.update(
        {
            "completed_at": format_timestamp(completed_at),
            "duration_seconds": round(duration, 3),
            "exit_code": exit_code,
            "status": status,
            "log": {"path": log_rel.as_posix(), **_hash_file(log_path)},
        }
    )
    if error_message is not None:
        evidence["error"] = error_message
    atomic_write_json(evidence_path, evidence)
    print(
        f"Lane {lane_id}: {status} (exit {exit_code}) in {duration:.2f}s"
    )
    return 0 if status == "passed" else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    args = parser.parse_args(argv)
    try:
        return run_lane(args.manifest)
    except verify_manifest.ManifestError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
