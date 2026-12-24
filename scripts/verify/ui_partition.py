"""Internal CI partition contract for the UI journey harness.

The CI workflow owns scripts/ci/ui_partitions.json and the cross-host
aggregate. This module validates the partition manifest against the fixture
registry and live Xcode enumeration, and writes the partition report
atomically only after every fixture check passes. All harness report writes
and deletions are restricted to the canonical CI-only path
.build/ci-evidence/<lane_id>/ui_partition_report.json without following
symlinks or trusting arbitrary environment paths.
"""

import json
import os
import re
import stat
import tempfile
from pathlib import Path

PARTITION_ENV = "MARINER_UI_PARTITION"
REPORT_ENV = "MARINER_UI_PARTITION_REPORT"
PARTITIONS_FILE_ENV = "MARINER_UI_PARTITIONS_FILE"
DEFAULT_PARTITIONS_PATH = "scripts/ci/ui_partitions.json"
PARTITIONS_SCHEMA = 1
REPORT_SCHEMA = 1
LOCAL_SELECTOR_ENVS = ("MARINER_UI_ONLY_TEST", "MARINER_UI_TESTS")
LANE_ID_PATTERN = re.compile(r"^[a-z0-9][a-z0-9-]{0,31}$")
CANONICAL_EVIDENCE_PARTS = (".build", "ci-evidence")
CANONICAL_REPORT_NAME = "ui_partition_report.json"


def _fail(message):
    raise RuntimeError(message)


def _require(condition, message):
    if not condition:
        _fail(message)


def _github_actions_environment(environment):
    value = str(environment.get("GITHUB_ACTIONS", "")).strip().lower()
    return value in ("1", "true")


def _nonempty_id(value, label):
    _require(
        isinstance(value, str) and bool(value.strip()),
        f"{label} must be a non-empty string",
    )
    return value.strip()


def _valid_lane_id(value):
    return isinstance(value, str) and bool(LANE_ID_PATTERN.fullmatch(value))


def _repository_root(root=None):
    return Path(root).resolve() if root is not None else Path.cwd().resolve()


def canonical_partition_report_path(lane_id, *, root=None):
    _require(
        _valid_lane_id(lane_id),
        f"UI partition lane id is not a safe CI lane id: {lane_id!r}",
    )
    root_path = _repository_root(root)
    return (
        root_path
        / CANONICAL_EVIDENCE_PARTS[0]
        / CANONICAL_EVIDENCE_PARTS[1]
        / lane_id
        / CANONICAL_REPORT_NAME
    )


def _assert_safe_target_components(root_path, lane_id):
    current = root_path
    for part in (*CANONICAL_EVIDENCE_PARTS, lane_id):
        current = current / part
        try:
            metadata = current.lstat()
        except FileNotFoundError:
            return
        except OSError as error:
            _fail(f"cannot inspect UI evidence path {current}: {error}")
        _require(
            not stat.S_ISLNK(metadata.st_mode)
            and stat.S_ISDIR(metadata.st_mode),
            f"unsafe UI evidence path component: {current}",
        )
    target = current / CANONICAL_REPORT_NAME
    try:
        metadata = target.lstat()
    except FileNotFoundError:
        return
    except OSError as error:
        _fail(f"cannot inspect UI partition report path {target}: {error}")
    _require(
        not stat.S_ISLNK(metadata.st_mode)
        and stat.S_ISREG(metadata.st_mode),
        f"unsafe UI partition report path: {target}",
    )


def validate_canonical_report_path(path, *, root=None, lane_id=None):
    root_path = _repository_root(root)
    candidate = Path(path)
    if not candidate.is_absolute():
        candidate = root_path / candidate
    _require(
        ".." not in candidate.parts,
        f"UI partition report path must not contain '..': {path}",
    )
    candidate = Path(os.path.normpath(str(candidate)))
    if lane_id is not None:
        expected = canonical_partition_report_path(lane_id, root=root_path)
        _require(
            candidate == expected,
            f"UI partition report path is not canonical for lane {lane_id}: {path}",
        )
        resolved_lane = lane_id
    else:
        try:
            relative = candidate.relative_to(root_path)
        except ValueError:
            _fail(
                f"UI partition report path is outside the checkout: {path}"
            )
        parts = relative.parts
        _require(
            len(parts) == 4
            and parts[0] == CANONICAL_EVIDENCE_PARTS[0]
            and parts[1] == CANONICAL_EVIDENCE_PARTS[1]
            and parts[3] == CANONICAL_REPORT_NAME
            and _valid_lane_id(parts[2]),
            f"UI partition report path is not canonical: {path}",
        )
        resolved_lane = parts[2]
    _assert_safe_target_components(root_path, resolved_lane)
    return candidate


def _ensure_safe_canonical_directory(root_path, lane_id):
    current = root_path
    for part in (*CANONICAL_EVIDENCE_PARTS, lane_id):
        current = current / part
        try:
            metadata = current.lstat()
        except FileNotFoundError:
            try:
                current.mkdir(mode=0o755)
            except FileExistsError:
                pass
            except OSError as error:
                _fail(f"cannot create UI evidence directory {current}: {error}")
            try:
                metadata = current.lstat()
            except OSError as error:
                _fail(f"cannot inspect UI evidence directory {current}: {error}")
        except OSError as error:
            _fail(f"cannot inspect UI evidence directory {current}: {error}")
        _require(
            not stat.S_ISLNK(metadata.st_mode)
            and stat.S_ISDIR(metadata.st_mode),
            f"unsafe UI evidence path component: {current}",
        )
    target = current / CANONICAL_REPORT_NAME
    try:
        metadata = target.lstat()
    except FileNotFoundError:
        return target
    except OSError as error:
        _fail(f"cannot inspect UI partition report path {target}: {error}")
    _require(
        not stat.S_ISLNK(metadata.st_mode)
        and stat.S_ISREG(metadata.st_mode),
        f"unsafe UI partition report path: {target}",
    )
    return target


def remove_stale_report(path=None, *, root=None, lane_id=None):
    _require(
        path is not None,
        "UI partition report path is required for safe removal",
    )
    target = validate_canonical_report_path(
        path, root=root, lane_id=lane_id
    )
    try:
        target.unlink()
    except FileNotFoundError:
        return False
    except IsADirectoryError:
        _fail(f"UI partition report path is a directory: {target}")
    except OSError as error:
        _fail(f"cannot remove stale UI partition report {target}: {error}")
    return True


def clear_stale_canonical_partition_report(environment, *, root=None):
    """Remove only the validated CI canonical stale report when safe."""
    if not _github_actions_environment(environment):
        return None
    raw_id = environment.get(PARTITION_ENV)
    raw_report = environment.get(REPORT_ENV)
    if not _valid_lane_id(raw_id):
        return None
    if not isinstance(raw_report, str) or not raw_report.strip():
        return None
    root_path = _repository_root(root)
    expected = canonical_partition_report_path(raw_id, root=root_path)
    candidate = Path(raw_report.strip())
    if not candidate.is_absolute():
        candidate = root_path / candidate
    if ".." in candidate.parts:
        return None
    candidate = Path(os.path.normpath(str(candidate)))
    if candidate != expected:
        return None
    return remove_stale_report(expected, root=root_path, lane_id=raw_id)


def load_partition_manifest(path):
    """Load and structurally validate the CI-owned partition manifest."""
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as error:
        _fail(f"cannot read UI partition manifest {path}: {error}")
    try:
        payload = json.loads(text)
    except (TypeError, ValueError) as error:
        _fail(f"malformed UI partition manifest JSON {path}: {error}")
    _require(isinstance(payload, dict), "UI partition manifest must be an object")
    _require(
        payload.get("schema") == PARTITIONS_SCHEMA,
        f"unsupported UI partition manifest schema: {payload.get('schema')!r}",
    )
    entries = payload.get("partitions")
    _require(
        isinstance(entries, list) and bool(entries),
        "UI partition manifest partitions must be a non-empty list",
    )
    partitions = []
    seen_ids = set()
    for position, entry in enumerate(entries):
        _require(
            isinstance(entry, dict),
            f"UI partition manifest entry {position} must be an object",
        )
        partition_id = _nonempty_id(
            entry.get("id"), f"UI partition manifest entry {position} id"
        )
        _require(
            _valid_lane_id(partition_id),
            f"UI partition manifest entry {position} id is not a safe CI lane id: "
            f"{partition_id!r}",
        )
        _require(
            partition_id not in seen_ids,
            f"duplicate UI partition id in manifest: {partition_id}",
        )
        seen_ids.add(partition_id)
        journeys = entry.get("journeys")
        _require(
            isinstance(journeys, list) and bool(journeys),
            f"UI partition {partition_id} journeys must be a non-empty list",
        )
        _require(
            all(isinstance(item, str) and bool(item.strip()) for item in journeys),
            f"UI partition {partition_id} journeys must be non-empty strings",
        )
        _require(
            len(set(journeys)) == len(journeys),
            f"UI partition {partition_id} contains duplicate journeys",
        )
        partitions.append({"id": partition_id, "journeys": list(journeys)})
    return {"schema": PARTITIONS_SCHEMA, "partitions": partitions}


def validate_partition_manifest(manifest, registry_journeys):
    """Require non-empty, disjoint, complete partition union against registry."""
    registry = set(registry_journeys)
    _require(registry, "UI fixture registry must not be empty")
    partitions = manifest.get("partitions")
    _require(isinstance(partitions, list) and partitions, "partition manifest is empty")
    seen = []
    for entry in partitions:
        journeys = entry.get("journeys")
        _require(
            isinstance(journeys, list) and journeys,
            f"UI partition {entry.get('id')!r} must not be empty",
        )
        seen.extend(journeys)
    duplicates = sorted({journey for journey in seen if seen.count(journey) > 1})
    _require(
        not duplicates,
        f"UI partition manifest is not disjoint; duplicate journeys: {duplicates}",
    )
    unknown = sorted(set(seen) - registry)
    _require(
        not unknown,
        f"UI partition manifest references unknown fixture journeys: {unknown}",
    )
    missing = sorted(registry - set(seen))
    _require(
        not missing,
        f"UI partition manifest is incomplete; missing journeys: {missing}",
    )
    return True


def parse_partition_config(environment, registry_journeys, *, root=None):
    """Validate the dedicated internal CI partition mode and select one id."""
    raw_id = environment.get(PARTITION_ENV)
    raw_report = environment.get(REPORT_ENV)
    if raw_id is None:
        _require(
            raw_report is None,
            f"{REPORT_ENV} requires {PARTITION_ENV}",
        )
        return None
    selector_present = any(name in environment for name in LOCAL_SELECTOR_ENVS)
    _require(
        not selector_present,
        "UI partition mode cannot be combined with MARINER_UI_ONLY_TEST or "
        "MARINER_UI_TESTS",
    )
    require_all = str(environment.get("MARINER_UI_REQUIRE_ALL", "")).strip()
    _require(
        require_all != "1",
        "Full verification cannot be narrowed by MARINER_UI_PARTITION",
    )
    _require(
        _github_actions_environment(environment),
        f"{PARTITION_ENV} is only valid in GitHub CI and invoked via ui-test.sh",
    )
    partition_id = _nonempty_id(raw_id, PARTITION_ENV)
    _require(
        _valid_lane_id(partition_id),
        f"{PARTITION_ENV} must be a safe CI lane id: {partition_id!r}",
    )
    _require(
        isinstance(raw_report, str) and bool(raw_report.strip()),
        f"{PARTITION_ENV} requires a non-empty {REPORT_ENV} path",
    )
    root_path = _repository_root(root)
    expected_report = canonical_partition_report_path(
        partition_id, root=root_path
    )
    candidate = Path(raw_report.strip())
    if not candidate.is_absolute():
        candidate = root_path / candidate
    _require(
        ".." not in candidate.parts,
        f"{REPORT_ENV} must not escape the canonical CI evidence path",
    )
    candidate = Path(os.path.normpath(str(candidate)))
    _require(
        candidate == expected_report,
        f"{REPORT_ENV} must be the canonical CI report path "
        f".build/ci-evidence/{partition_id}/ui_partition_report.json",
    )
    _assert_safe_target_components(root_path, partition_id)
    manifest_path = str(
        environment.get(PARTITIONS_FILE_ENV) or DEFAULT_PARTITIONS_PATH
    ).strip()
    _require(bool(manifest_path), "UI partitions manifest path must not be empty")
    manifest = load_partition_manifest(manifest_path)
    validate_partition_manifest(manifest, registry_journeys)
    selected = next(
        (entry for entry in manifest["partitions"] if entry["id"] == partition_id),
        None,
    )
    _require(
        selected is not None,
        f"Unknown UI partition id {partition_id!r}; available: "
        f"{[entry['id'] for entry in manifest['partitions']]}",
    )
    return {
        "id": partition_id,
        "journeys": list(selected["journeys"]),
        "partitions": manifest["partitions"],
        "manifest_path": manifest_path,
        "report_path": str(expected_report),
    }


def verify_partition_enumeration(config, enumerated_journeys, expected_journeys):
    """Require the live Xcode enumeration and partition union to match fully."""
    expected_set = set(expected_journeys)
    enumerated = set(enumerated_journeys)
    _require(
        enumerated == expected_set,
        "Xcode test enumeration mismatch: "
        f"missing={sorted(expected_set - enumerated)} "
        f"extra={sorted(enumerated - expected_set)}",
    )
    union = []
    for entry in config["partitions"]:
        union.extend(entry["journeys"])
    _require(
        len(set(union)) == len(union),
        "UI partition manifest lost disjointness",
    )
    _require(
        set(union) == enumerated,
        "UI partition manifest union does not match Xcode enumeration: "
        f"missing={sorted(enumerated - set(union))} "
        f"extra={sorted(set(union) - enumerated)}",
    )
    _require(
        set(config["journeys"]).issubset(enumerated),
        "Selected UI partition is not present in Xcode enumeration",
    )
    return True


def write_partition_report(path, config, selected, executed, passed, enumerated,
                           full_union_verified, *, root=None):
    """Write the exact CI partition report schema atomically after fixture checks."""
    _require(
        full_union_verified is True,
        "UI partition report requires verified full manifest and enumeration union",
    )
    root_path = _repository_root(root)
    partition_id = config.get("id") if isinstance(config, dict) else None
    target = validate_canonical_report_path(
        path, root=root_path, lane_id=partition_id
    )
    selected = list(selected)
    executed = list(executed)
    passed = list(passed)
    enumerated = list(enumerated)
    _require(selected, "UI partition report selected journeys must not be empty")
    _require(
        len(set(selected)) == len(selected),
        "UI partition report selected journeys contain duplicates",
    )
    _require(
        set(passed) == set(selected),
        "UI partition report passed journeys must cover every selected journey",
    )
    _require(
        set(executed) == set(selected) and len(executed) == len(selected),
        "UI partition report executed journeys must cover every selected journey",
    )
    _require(
        len(passed) == len(selected),
        "UI partition report passed journeys must cover every selected journey",
    )
    _require(
        len(set(enumerated)) == len(enumerated),
        "UI partition report enumerated journeys contain duplicates",
    )
    _require(
        set(selected).issubset(set(enumerated)),
        "UI partition report selected journeys are not enumerated",
    )
    payload = {
        "schema": REPORT_SCHEMA,
        "partition": partition_id,
        "selected": selected,
        "executed": executed,
        "passed": passed,
        "enumerated": sorted(enumerated),
        "full_union_verified": True,
    }
    target = _ensure_safe_canonical_directory(root_path, partition_id)
    handle = tempfile.NamedTemporaryFile(
        "w",
        encoding="utf-8",
        dir=str(target.parent),
        prefix=target.name + ".",
        suffix=".tmp",
        delete=False,
    )
    temporary = handle.name
    try:
        with handle:
            json.dump(payload, handle, indent=2, sort_keys=True)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, target)
    except Exception:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise
    return payload
