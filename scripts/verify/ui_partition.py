"""Internal CI partition contract for the UI journey harness.

The CI workflow owns scripts/ci/ui_partitions.json and the cross-host
aggregate. This module validates the partition manifest against the fixture
registry and live Xcode enumeration, and writes the partition report
atomically only after every fixture check passes.
"""

import json
import os
import tempfile
from pathlib import Path

PARTITION_ENV = "MARINER_UI_PARTITION"
REPORT_ENV = "MARINER_UI_PARTITION_REPORT"
PARTITIONS_FILE_ENV = "MARINER_UI_PARTITIONS_FILE"
DEFAULT_PARTITIONS_PATH = "scripts/ci/ui_partitions.json"
PARTITIONS_SCHEMA = 1
REPORT_SCHEMA = 1
LOCAL_SELECTOR_ENVS = ("MARINER_UI_ONLY_TEST", "MARINER_UI_TESTS")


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


def parse_partition_config(environment, registry_journeys):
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
        isinstance(raw_report, str) and bool(raw_report.strip()),
        f"{PARTITION_ENV} requires a non-empty {REPORT_ENV} path",
    )
    report_path = raw_report.strip()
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
        "report_path": report_path,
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


def remove_stale_report(path):
    target = Path(path)
    try:
        target.unlink()
    except FileNotFoundError:
        return False
    except IsADirectoryError:
        _fail(f"UI partition report path is a directory: {path}")
    except OSError as error:
        _fail(f"cannot remove stale UI partition report {path}: {error}")
    return True


def write_partition_report(path, config, selected, executed, passed, enumerated,
                           full_union_verified):
    """Write the exact CI partition report schema atomically after fixture checks."""
    _require(
        full_union_verified is True,
        "UI partition report requires verified full manifest and enumeration union",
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
        "partition": config["id"],
        "selected": selected,
        "executed": executed,
        "passed": passed,
        "enumerated": sorted(enumerated),
        "full_union_verified": True,
    }
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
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
