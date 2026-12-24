#!/usr/bin/env python3
"""Resource-limited dependency scheduler for scripts/verify.sh (ADR-008).

scripts/verify.sh owns flag parsing, change scoping and the release-gate UI
selector guards. This module runs the selected standalone gate scripts under
a crash-safe run lock, bounded resource/lock/dependency rules, checksummed
per-gate logs, UI cleanup-lease verification and an atomically maintained
ignored manifest.

Fail-closed guarantees:
- duplicate gate names, derived-data collisions and invalid configuration are
  rejected before the run lock or any log/manifest mutation;
- a run lock held for the scheduler lifetime (and inherited by gate children)
  prevents overlapping runs and survives scheduler crashes;
- passing gates require fresh regular readable nonempty logs whose SHA-256 and
  size are rechecked at the final verdict;
- a failed manifest write is sticky in the final manifest and exit status;
- signal cancellation (HUP/INT/TERM) waits a bounded grace for gate process
  groups and nested cleanup before SIGKILL and reports unconfirmed cleanup.

Uncatchable SIGKILL limits: neither shell/Python gate traps nor this scheduler
can run cleanup when the scheduler itself is killed with SIGKILL (only the
kernel lock release remains), and a gate killed by SIGKILL after the bounded
grace cannot run its EXIT traps. Resources owned by such a gate (for example
disposable simulators) may require separate operator cleanup; the scheduler
never signals or deletes external resources from lease/receipt files on disk.
"""

from __future__ import annotations

import argparse
import datetime
import errno
import fcntl
import hashlib
import json
import math
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Dict, List, Optional, Sequence, TextIO, Tuple

SCHEMA = "mariner.verify.gate-manifest"
SCHEMA_VERSION = 1
MANIFEST_NAME = "manifest.json"
UI_LEASE_DIR = Path(".build/verify-logs/ui-leases")
DEFAULT_PROGRESS_INTERVAL = 30.0
DEFAULT_CANCEL_GRACE = 40.0
KILL_REAP_GRACE_SECONDS = 5.0
LEFTOVER_TERM_GRACE_SECONDS = 2.0
DEFAULT_UI_LANES = 2
MAX_UI_LANES = 25
UI_CPU_PER_LANE = 2
UI_MEMORY_MB_PER_LANE = 4096
CPU_CAPACITY_ENV = "MARINER_VERIFY_CPU_CAPACITY"
MEMORY_CAPACITY_ENV = "MARINER_VERIFY_MEMORY_CAPACITY_MB"
UI_CPU_PER_LANE_ENV = "MARINER_VERIFY_UI_CPU_PER_LANE"
UI_MEMORY_MB_PER_LANE_ENV = "MARINER_VERIFY_UI_MEMORY_MB_PER_LANE"
GATE_BUDGETS_ENV = "MARINER_VERIFY_GATE_BUDGETS"
FULL_GATE_SELECTOR_ENVS = (
    "MARINER_UI_ONLY_TEST",
    "MARINER_UI_TESTS",
    "MARINER_UI_PARTITION",
    "MARINER_UI_PARTITION_REPORT",
    "MARINER_UI_PARTITIONS_FILE",
)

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

# plan, producer, consumer, pair lock
SHARED_PLAN_PAIRS = (
    ("ios-debug-sim", "ios-build", "ios-test", "ios-simulator-debug"),
    ("mac-debug", "macos-build", "macos-test", "macos-debug"),
)

TERMINAL_STATUSES = ("passed", "failed", "cancelled")


@dataclass(frozen=True)
class GateSpec:
    name: str
    priority: int
    cpu: int
    memory_mb: int
    locks: Tuple[str, ...] = ()
    depends_on: Tuple[str, ...] = ()
    conflicts_with: Tuple[str, ...] = ()
    cache_paths: Tuple[str, ...] = ()


# Per-build-gate locks and shared-plan pairing follow the build lane contract.
# Kit scratch roots are separate, but the historical Kit lock stays until
# runtime qualification proves concurrent SwiftPM runs safe.
DEFAULT_GATE_SPECS: Tuple[GateSpec, ...] = (
    GateSpec(
        name="ui-test",
        priority=0,
        cpu=UI_CPU_PER_LANE * DEFAULT_UI_LANES,
        memory_mb=UI_MEMORY_MB_PER_LANE * DEFAULT_UI_LANES,
        conflicts_with=("macos-test",),
        cache_paths=(".build/DerivedDataUI",),
    ),
    GateSpec(
        name="project-drift",
        priority=5,
        cpu=1,
        memory_mb=256,
    ),
    GateSpec(
        name="guards",
        priority=20,
        cpu=1,
        memory_mb=256,
    ),
    GateSpec(
        name="kit-test",
        priority=30,
        cpu=2,
        memory_mb=2048,
        locks=("kit_swiftpm",),
        cache_paths=(".build/swiftpm/kit-test",),
    ),
    GateSpec(
        name="coverage",
        priority=31,
        cpu=2,
        memory_mb=2560,
        locks=("kit_swiftpm",),
        cache_paths=(".build/swiftpm/coverage",),
    ),
    GateSpec(
        name="ios-build",
        priority=40,
        cpu=3,
        memory_mb=4096,
        locks=("ios-simulator-debug",),
        cache_paths=(".build/DerivedData",),
    ),
    GateSpec(
        name="ios-test",
        priority=41,
        cpu=3,
        memory_mb=5120,
        locks=("ios-simulator-debug",),
        conflicts_with=("macos-test",),
        cache_paths=(".build/DerivedDataTests",),
    ),
    GateSpec(
        name="release-build",
        priority=42,
        cpu=3,
        memory_mb=4096,
        locks=("ios-release-build",),
        cache_paths=(".build/DerivedDataRelease",),
    ),
    GateSpec(
        name="macos-build",
        priority=43,
        cpu=3,
        memory_mb=3072,
        locks=("macos-debug",),
        cache_paths=(".build/DerivedDataMac",),
    ),
    GateSpec(
        name="macos-test",
        priority=44,
        cpu=3,
        memory_mb=4096,
        locks=("macos-debug",),
        conflicts_with=("ios-test", "ui-test"),
    ),
)


@dataclass(frozen=True)
class Policy:
    cpu_capacity: int
    memory_capacity_mb: int
    specs: Tuple[GateSpec, ...] = DEFAULT_GATE_SPECS
    max_jobs: Optional[int] = None
    hardware: Dict[str, object] = field(default_factory=dict)
    calibration: Dict[str, object] = field(default_factory=dict)


@dataclass(frozen=True)
class PlanContext:
    enabled_plans: Tuple[str, ...] = ()
    paired_gates: Tuple[str, ...] = ()
    ui_lanes: Optional[int] = None
    ui_model_identifier: Optional[str] = None
    full_required: bool = False

    @property
    def plan_env_text(self) -> str:
        return ",".join(self.enabled_plans)

    def plan_for_gate(self, gate: str) -> Optional[str]:
        if not self.enabled_plans or gate not in self.paired_gates:
            return None
        return self.plan_env_text


@dataclass(frozen=True)
class RunOptions:
    root: Path
    logs: Path
    gates: Tuple[str, ...]
    base: str = "HEAD"
    scope: str = "auto"
    only: str = ""
    skip: str = ""
    full: bool = False
    serial: bool = False
    jobs: Optional[int] = None
    benchmark_shared_build: bool = False
    progress_interval: float = DEFAULT_PROGRESS_INTERVAL
    cancel_grace: float = DEFAULT_CANCEL_GRACE
    changed_paths: Tuple[str, ...] = ()
    manifest_path: Optional[Path] = None


@dataclass
class CancelState:
    signal_number: Optional[int] = None
    requests: int = 0

    def request(self, signum: int, _frame: object) -> None:
        self.requests += 1
        if self.signal_number is None:
            self.signal_number = signum


@dataclass
class LogEvidence:
    ok: bool = False
    error: Optional[str] = None
    regular: bool = False
    readable: bool = False
    empty: Optional[bool] = None
    bytes: Optional[int] = None
    sha256: Optional[str] = None

    def as_dict(self) -> Dict[str, object]:
        return {
            "ok": self.ok,
            "error": self.error,
            "regular": self.regular,
            "readable": self.readable,
            "empty": self.empty,
            "bytes": self.bytes,
            "sha256": self.sha256,
        }


@dataclass
class Task:
    spec: GateSpec
    index: int
    script: str
    log_path: Path
    plan_env: Optional[str] = None
    status: str = "pending"
    process: Optional[subprocess.Popen] = None
    log_handle: Optional[object] = None
    pid: Optional[int] = None
    pgid: Optional[int] = None
    launched: bool = False
    started_offset: Optional[float] = None
    finished_offset: Optional[float] = None
    duration_seconds: Optional[float] = None
    queue_wait_seconds: Optional[float] = None
    started_at: Optional[str] = None
    finished_at: Optional[str] = None
    leader_reaped: bool = False
    exit_code: Optional[int] = None
    signal_number: Optional[int] = None
    return_code: Optional[int] = None
    rusage: Optional[Dict[str, object]] = None
    failure_reason: Optional[str] = None
    preflight_failed: bool = False
    log: LogEvidence = field(default_factory=LogEvidence)
    log_final_verified: Optional[bool] = None
    leftover_detected: bool = False
    leftover_cleaned: bool = False
    cleanup_phase: str = "none"
    cleanup_deadline: Optional[float] = None
    cleanup_unconfirmed: bool = False
    cleanup_errors: List[str] = field(default_factory=list)
    ui_lease: Optional[Dict[str, object]] = None


def utc_now() -> str:
    return (
        datetime.datetime.now(datetime.timezone.utc)
        .isoformat(timespec="milliseconds")
        .replace("+00:00", "Z")
    )


def signal_name(number: Optional[int]) -> Optional[str]:
    if number is None:
        return None
    try:
        return signal.Signals(number).name
    except ValueError:
        return f"SIG{number}"


def detect_hardware() -> Dict[str, object]:
    logical = os.cpu_count() or 1
    memory_bytes: Optional[int] = None
    try:
        memory_bytes = int(os.sysconf("SC_PAGE_SIZE")) * int(
            os.sysconf("SC_PHYS_PAGES")
        )
    except (AttributeError, OSError, ValueError):
        memory_bytes = None
    performance_cores: Optional[int] = None
    if sys.platform == "darwin":
        try:
            output = subprocess.check_output(
                ["sysctl", "-n", "hw.perflevel0.physicalcpu"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2,
            ).strip()
            if output.isdigit():
                performance_cores = int(output)
        except (OSError, subprocess.SubprocessError, ValueError):
            performance_cores = None
    return {
        "logical_cpus": logical,
        "performance_cores": performance_cores,
        "memory_bytes": memory_bytes,
    }


def build_default_policy(
    hardware: Optional[Dict[str, object]] = None,
) -> Policy:
    detected = hardware if hardware is not None else detect_hardware()
    logical = detected.get("logical_cpus")
    logical_cpus = int(logical) if isinstance(logical, int) and logical > 0 else 1
    memory_bytes = detected.get("memory_bytes")
    if isinstance(memory_bytes, int) and memory_bytes > 0:
        total_mb = memory_bytes // (1024 * 1024)
    else:
        total_mb = 8192
    return Policy(
        cpu_capacity=max(1, logical_cpus),
        memory_capacity_mb=max(1024, int(total_mb * 0.75)),
        specs=DEFAULT_GATE_SPECS,
        hardware=dict(detected),
    )


def spec_map(policy: Policy) -> Dict[str, GateSpec]:
    return {spec.name: spec for spec in policy.specs}


def parse_ui_lanes(environment: Dict[str, str]) -> int:
    raw = environment.get("MARINER_UI_LANES")
    if raw is None:
        return DEFAULT_UI_LANES
    text = str(raw).strip()
    if not text or not all("0" <= char <= "9" for char in text):
        raise ValueError(
            f"Invalid MARINER_UI_LANES: expected a positive integer, got {raw!r}"
        )
    requested = int(text)
    if requested < 1:
        raise ValueError(
            f"Invalid MARINER_UI_LANES: expected a positive integer, got {raw!r}"
        )
    return min(requested, MAX_UI_LANES)


def env_truthy(environment: Dict[str, str], name: str) -> bool:
    raw = environment.get(name)
    if raw is None:
        return False
    return str(raw).strip().lower() in ("1", "true", "yes")


def full_run_required_env(environment: Dict[str, str]) -> bool:
    return any(
        env_truthy(environment, name)
        for name in ("MARINER_UI_REQUIRE_ALL", "CI", "GITHUB_ACTIONS")
    )


def parse_positive_int_env(
    environment: Dict[str, str], name: str
) -> Optional[int]:
    raw = environment.get(name)
    if raw is None:
        return None
    text = str(raw).strip()
    if not text or not all("0" <= char <= "9" for char in text):
        raise ValueError(f"{name} must be a positive integer, got {raw!r}")
    value = int(text)
    if value < 1:
        raise ValueError(f"{name} must be a positive integer, got {raw!r}")
    return value


def resolve_ui_model_identifier(environment: Dict[str, str]) -> Optional[str]:
    model = environment.get("MARINER_UI_MODEL")
    if not isinstance(model, str) or not model:
        return None
    xcrun = shutil.which("xcrun", path=environment.get("PATH")) or shutil.which("xcrun")
    if not xcrun:
        return None
    try:
        output = subprocess.check_output(
            [xcrun, "simctl", "list", "devicetypes", "-j"],
            env=environment,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=3,
        )
        payload = json.loads(output)
    except (OSError, subprocess.SubprocessError, ValueError, TypeError):
        return None
    entries = payload.get("devicetypes", []) if isinstance(payload, dict) else []
    if not isinstance(entries, list):
        return None
    for entry in entries:
        if not isinstance(entry, dict) or entry.get("name") != model:
            continue
        identifier = entry.get("identifier")
        if (
            isinstance(identifier, str)
            and identifier
            and "/" not in identifier
            and "\\" not in identifier
            and "\n" not in identifier
            and identifier not in (".", "..")
        ):
            return identifier
    return None


def _reject_json_constant(value: str) -> None:
    raise ValueError(f"non-finite JSON constant {value!r}")


def parse_gate_budgets(
    environment: Dict[str, str], allowed_gates: Sequence[str]
) -> Dict[str, Dict[str, int]]:
    raw = environment.get(GATE_BUDGETS_ENV)
    if raw is None:
        return {}
    text = str(raw).strip()
    if not text:
        raise ValueError(f"{GATE_BUDGETS_ENV} must be a non-empty JSON object")
    try:
        payload = json.loads(text, parse_constant=_reject_json_constant)
    except ValueError as error:
        raise ValueError(f"Invalid {GATE_BUDGETS_ENV}: {error}") from error
    if not isinstance(payload, dict):
        raise ValueError(f"{GATE_BUDGETS_ENV} must be a JSON object")
    allowed_fields = {"cpu", "memory_mb", "priority"}
    allowed = set(allowed_gates)
    overrides: Dict[str, Dict[str, int]] = {}
    for gate, values in payload.items():
        if gate not in allowed:
            raise ValueError(
                f"{GATE_BUDGETS_ENV} references unknown gate {gate!r}"
            )
        if not isinstance(values, dict) or not values:
            raise ValueError(
                f"{GATE_BUDGETS_ENV}.{gate} must be a non-empty object"
            )
        unknown = sorted(set(values) - allowed_fields)
        if unknown:
            raise ValueError(
                f"{GATE_BUDGETS_ENV}.{gate} has unknown fields: {unknown}"
            )
        entry: Dict[str, int] = {}
        for field, value in values.items():
            if not isinstance(value, int) or isinstance(value, bool):
                raise ValueError(
                    f"{GATE_BUDGETS_ENV}.{gate}.{field} must be an integer"
                )
            if field in ("cpu", "memory_mb") and value < 1:
                raise ValueError(
                    f"{GATE_BUDGETS_ENV}.{gate}.{field} must be positive"
                )
            entry[field] = value
        overrides[gate] = entry
    return overrides


def effective_policy(
    policy: Policy, options: RunOptions, environment: Dict[str, str]
) -> Tuple[Policy, PlanContext]:
    base_specs = spec_map(policy)
    selected = set(options.gates)
    active_pairs = []
    if options.benchmark_shared_build:
        for plan, producer, consumer, _lock in SHARED_PLAN_PAIRS:
            if (
                producer in base_specs
                and consumer in base_specs
                and producer in selected
                and consumer in selected
            ):
                active_pairs.append((plan, producer, consumer))
    enabled_plans = tuple(item[0] for item in active_pairs)
    paired_gates = tuple(
        gate for _plan, producer, consumer in active_pairs for gate in (producer, consumer)
    )
    ui_lanes: Optional[int] = None
    ui_model_identifier: Optional[str] = None
    if "ui-test" in selected:
        ui_lanes = parse_ui_lanes(environment)
        if not environment.get("MARINER_UI_DERIVED_DATA") and environment.get(
            "MARINER_UI_MODEL"
        ):
            ui_model_identifier = resolve_ui_model_identifier(environment)

    defaults = {
        "cpu_capacity": policy.cpu_capacity,
        "memory_capacity_mb": policy.memory_capacity_mb,
        "ui_cpu_per_lane": UI_CPU_PER_LANE,
        "ui_memory_mb_per_lane": UI_MEMORY_MB_PER_LANE,
    }
    overrides: Dict[str, int] = {}
    cpu_value = parse_positive_int_env(environment, CPU_CAPACITY_ENV)
    if cpu_value is not None:
        overrides[CPU_CAPACITY_ENV] = cpu_value
    memory_value = parse_positive_int_env(environment, MEMORY_CAPACITY_ENV)
    if memory_value is not None:
        overrides[MEMORY_CAPACITY_ENV] = memory_value
    ui_cpu_value = parse_positive_int_env(environment, UI_CPU_PER_LANE_ENV)
    if ui_cpu_value is not None:
        overrides[UI_CPU_PER_LANE_ENV] = ui_cpu_value
    ui_memory_value = parse_positive_int_env(environment, UI_MEMORY_MB_PER_LANE_ENV)
    if ui_memory_value is not None:
        overrides[UI_MEMORY_MB_PER_LANE_ENV] = ui_memory_value
    gate_budgets = parse_gate_budgets(environment, list(base_specs))
    effective_values = {
        "cpu_capacity": cpu_value if cpu_value is not None else policy.cpu_capacity,
        "memory_capacity_mb": (
            memory_value if memory_value is not None else policy.memory_capacity_mb
        ),
        "ui_cpu_per_lane": (
            ui_cpu_value if ui_cpu_value is not None else UI_CPU_PER_LANE
        ),
        "ui_memory_mb_per_lane": (
            ui_memory_value
            if ui_memory_value is not None
            else UI_MEMORY_MB_PER_LANE
        ),
    }
    calibration = {
        "defaults": defaults,
        "effective": effective_values,
        "overrides": overrides,
        "gate_budgets": gate_budgets,
        "note": (
            "Conservative defaults remain unchanged until measured calibration; "
            "environment knobs override capacity, UI per-lane budgets and optional "
            "per-gate cpu/memory_mb/priority budgets for benchmark runs."
        ),
    }

    lock_by_plan = {plan: lock for plan, _p, _c, lock in SHARED_PLAN_PAIRS}
    dependency_by_consumer = {
        consumer: producer for _plan, producer, consumer in active_pairs
    }
    specs: List[GateSpec] = []
    for spec in policy.specs:
        updated = spec
        if spec.name == "ui-test" and ui_lanes is not None:
            updated = replace(
                updated,
                cpu=effective_values["ui_cpu_per_lane"] * ui_lanes,
                memory_mb=effective_values["ui_memory_mb_per_lane"] * ui_lanes,
            )
        if (
            spec.name == "ios-build"
            and any(plan == "ios-debug-sim" for plan, _p, _c in active_pairs)
        ):
            updated = replace(updated, cache_paths=(".build/DerivedDataTests",))
        if spec.name in dependency_by_consumer:
            updated = replace(
                updated,
                depends_on=tuple(
                    dict.fromkeys(
                        updated.depends_on + (dependency_by_consumer[spec.name],)
                    )
                ),
            )
        for plan, _producer, _consumer in active_pairs:
            if spec.name in ("ios-build", "ios-test") and plan == "ios-debug-sim":
                lock = lock_by_plan[plan]
                updated = replace(
                    updated, locks=tuple(dict.fromkeys(updated.locks + (lock,)))
                )
            if spec.name in ("macos-build", "macos-test") and plan == "mac-debug":
                lock = lock_by_plan[plan]
                updated = replace(
                    updated, locks=tuple(dict.fromkeys(updated.locks + (lock,)))
                )
        if spec.name in gate_budgets:
            updated = replace(updated, **gate_budgets[spec.name])
        specs.append(updated)
    effective = Policy(
        cpu_capacity=effective_values["cpu_capacity"],
        memory_capacity_mb=effective_values["memory_capacity_mb"],
        specs=tuple(specs),
        max_jobs=policy.max_jobs,
        hardware=policy.hardware,
        calibration=calibration,
    )
    return effective, PlanContext(
        enabled_plans=enabled_plans,
        paired_gates=paired_gates,
        ui_lanes=ui_lanes,
        ui_model_identifier=ui_model_identifier,
    )


def hosted_macos_derived(root: Path, environment: Dict[str, str]) -> Path:
    # Mirror scripts/verify/macos-{build,test}.sh path selection.
    if environment.get("GITHUB_ACTIONS") == "true":
        return root / ".build/DerivedDataMacTests"
    home_raw = environment.get("HOME")
    home = Path(home_raw) if home_raw else Path.home()
    digest = hashlib.sha256(str(root).encode("utf-8")).hexdigest()[:16]
    return home / "Library/Developer/Xcode/DerivedData" / f"MarinerMacTests-{digest}"


def gate_build_paths(
    spec: GateSpec,
    root: Path,
    environment: Dict[str, str],
    plan: PlanContext,
) -> List[Path]:
    name = spec.name
    if name in ("guards", "project-drift"):
        return []
    if name == "kit-test":
        return [root / ".build/swiftpm/kit-test"]
    if name == "coverage":
        return [root / ".build/swiftpm/coverage"]
    if name == "ui-test":
        raw = environment.get("MARINER_UI_DERIVED_DATA")
        if raw:
            return [Path(raw)]
        suffix = (
            f"-{plan.ui_model_identifier}" if plan.ui_model_identifier else ""
        )
        return [root / f".build/DerivedDataUI{suffix}"]
    if name == "ios-build":
        if "ios-debug-sim" in plan.enabled_plans:
            return [root / ".build/DerivedDataTests"]
        return [root / ".build/DerivedData"]
    if name == "ios-test":
        return [root / ".build/DerivedDataTests"]
    if name == "release-build":
        return [root / ".build/DerivedDataRelease"]
    if name == "macos-build":
        if "mac-debug" in plan.enabled_plans:
            return [hosted_macos_derived(root, environment)]
        return [root / ".build/DerivedDataMac"]
    if name == "macos-test":
        return [hosted_macos_derived(root, environment)]
    return [Path(raw) for raw in spec.cache_paths]


def resolved_build_paths(
    spec: GateSpec,
    root: Path,
    environment: Dict[str, str],
    plan: PlanContext,
) -> List[Path]:
    resolved = []
    for raw in gate_build_paths(spec, root, environment, plan):
        candidate = raw.expanduser()
        if not candidate.is_absolute():
            candidate = root / candidate
        try:
            resolved.append(candidate.resolve(strict=False))
        except OSError:
            resolved.append(Path(os.path.abspath(str(candidate))))
    return resolved


_CASE_SENSITIVITY_CACHE: Dict[str, bool] = {}


def path_case_insensitive(path: Path) -> bool:
    cached = _CASE_SENSITIVITY_CACHE.get(str(path))
    if cached is not None:
        return cached
    for ancestor in (path, *path.parents):
        try:
            exists = ancestor.exists()
        except OSError:
            continue
        if not exists:
            continue
        text = str(ancestor)
        swapped = text.swapcase()
        if swapped == text:
            continue
        try:
            if os.path.exists(swapped):
                result = os.path.samefile(text, swapped)
            else:
                result = False
        except OSError:
            result = sys.platform == "darwin"
        _CASE_SENSITIVITY_CACHE[str(path)] = result
        return result
    result = sys.platform == "darwin"
    _CASE_SENSITIVITY_CACHE[str(path)] = result
    return result


def paths_overlap(left: Path, right: Path) -> bool:
    if left == right:
        return True
    try:
        if left.exists() and right.exists() and os.path.samefile(left, right):
            return True
    except OSError:
        pass
    if path_case_insensitive(left) or path_case_insensitive(right):
        left_text = str(left).casefold()
        right_text = str(right).casefold()
        if left_text == right_text:
            return True
        separator = os.sep
        if left_text.startswith(right_text.rstrip(separator) + separator):
            return True
        if right_text.startswith(left_text.rstrip(separator) + separator):
            return True
        return False
    try:
        left.relative_to(right)
        return True
    except ValueError:
        pass
    try:
        right.relative_to(left)
        return True
    except ValueError:
        return False


def share_lock(left: GateSpec, right: GateSpec) -> bool:
    return bool(set(left.locks) & set(right.locks))


def derived_collisions(
    policy: Policy,
    options: RunOptions,
    root: Path,
    environment: Dict[str, str],
    plan: PlanContext,
) -> List[str]:
    specs = spec_map(policy)
    selected = [specs[name] for name in options.gates]
    resolved = {
        spec.name: resolved_build_paths(spec, root, environment, plan)
        for spec in selected
    }
    errors: List[str] = []
    for left_index, left in enumerate(selected):
        for right in selected[left_index + 1 :]:
            if share_lock(left, right):
                continue
            for left_path in resolved[left.name]:
                for right_path in resolved[right.name]:
                    if paths_overlap(left_path, right_path):
                        errors.append(
                            f"{left.name} ({left_path}) collides with "
                            f"{right.name} ({right_path})"
                        )
    return errors


def cache_snapshot(
    policy: Policy,
    selected_gates: Sequence[str],
    root: Path,
    environment: Dict[str, str],
    plan: PlanContext,
) -> Dict[str, object]:
    specs = spec_map(policy)
    gates: Dict[str, object] = {}
    classifications: List[str] = []
    for gate in selected_gates:
        spec = specs[gate]
        paths = resolved_build_paths(spec, root, environment, plan)
        entries = []
        present_flags = []
        for path in paths:
            present = path.exists()
            present_flags.append(present)
            entries.append({"path": str(path), "present": present})
        if not paths:
            warm: Optional[bool] = None
            gate_class = "not_applicable"
        else:
            warm = all(present_flags)
            gate_class = "warm" if warm else "cold"
            classifications.append(gate_class)
        gates[spec.name] = {
            "warm": warm,
            "classification": gate_class,
            "paths": entries,
        }
    if not classifications:
        run_class = "not_applicable"
    elif all(item == "warm" for item in classifications):
        run_class = "warm"
    elif all(item == "cold" for item in classifications):
        run_class = "cold"
    else:
        run_class = "mixed"
    return {
        "run_class": run_class,
        "snapshot": "before any gate starts",
        "gates": gates,
        "note": (
            "Cold/warm is inferred from pre-run presence of each gate's build "
            "or scratch paths; kit-test and coverage use separate SwiftPM "
            "scratch roots and cache presence does not prove incremental reuse. "
            "Record controlled cold benchmarks separately from warm runs."
        ),
    }


def usage_error(stream: TextIO, message: str) -> int:
    stream.write(f"ERROR: {message}\n")
    stream.flush()
    return 2


def _lstat_regular(path: Path) -> Tuple[Optional[os.stat_result], Optional[str]]:
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None, "missing"
    except OSError as error:
        return None, str(error)
    if not stat.S_ISREG(st.st_mode):
        return None, "not a regular file"
    return st, None


def prepare_log_file(path: Path) -> Optional[str]:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        return f"cannot create log directory: {error}"
    st, error = _lstat_regular(path)
    if error is not None and error != "missing":
        return f"gate log {error}"
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(str(path), flags, 0o644)
    except OSError as error:
        return f"cannot open gate log: {error}"
    try:
        fst = os.fstat(fd)
        if not stat.S_ISREG(fst.st_mode):
            return "gate log is not a regular file"
    except OSError as error:
        return f"cannot stat gate log: {error}"
    finally:
        os.close(fd)
    return None


def open_log_file(path: Path) -> Tuple[Optional[object], Optional[str]]:
    flags = os.O_WRONLY | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(str(path), flags)
    except OSError as error:
        return None, f"cannot open gate log: {error}"
    try:
        fst = os.fstat(fd)
        if not stat.S_ISREG(fst.st_mode):
            os.close(fd)
            return None, "gate log is not a regular file"
        return os.fdopen(fd, "wb"), None
    except OSError as error:
        try:
            os.close(fd)
        except OSError:
            pass
        return None, f"cannot prepare gate log: {error}"


def inspect_log(path: Path) -> LogEvidence:
    evidence = LogEvidence()
    st, error = _lstat_regular(path)
    if error is not None:
        evidence.error = "gate log missing" if error == "missing" else f"gate log {error}"
        return evidence
    evidence.regular = True
    if st is not None and st.st_size == 0:
        evidence.empty = True
        # Still open once so unreadable empty files are classified accurately.
        try:
            fd = os.open(str(path), os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
            os.close(fd)
            evidence.readable = True
        except OSError as open_error:
            evidence.error = f"gate log is not readable: {open_error}"
            return evidence
        evidence.error = "gate log is empty"
        return evidence
    digest = hashlib.sha256()
    total = 0
    try:
        fd = os.open(str(path), os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        with os.fdopen(fd, "rb") as handle:
            while True:
                chunk = handle.read(65536)
                if not chunk:
                    break
                total += len(chunk)
                digest.update(chunk)
    except OSError as read_error:
        evidence.error = f"gate log is not readable: {read_error}"
        return evidence
    evidence.readable = True
    evidence.bytes = total
    evidence.sha256 = digest.hexdigest()
    if total == 0:
        evidence.empty = True
        evidence.error = "gate log is empty"
        return evidence
    evidence.empty = False
    evidence.ok = True
    return evidence


def read_log_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def atomic_write_json(path: Path, payload: Dict[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2, ensure_ascii=False)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def acquire_run_lock(lock_path: Path) -> Tuple[Optional[int], Optional[str]]:
    flags = (
        os.O_RDWR
        | os.O_CREAT
        | getattr(os, "O_NOFOLLOW", 0)
        | getattr(os, "O_CLOEXEC", 0)
    )
    try:
        fd = os.open(str(lock_path), flags, 0o600)
    except OSError as error:
        return None, f"cannot open run lock {lock_path}: {error}"
    try:
        fst = os.fstat(fd)
        if not stat.S_ISREG(fst.st_mode):
            os.close(fd)
            return None, f"run lock is not a regular file: {lock_path}"
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.ftruncate(fd, 0)
        os.write(fd, f"pid={os.getpid()}\n".encode("utf-8"))
        os.fsync(fd)
        return fd, None
    except OSError as error:
        try:
            os.close(fd)
        except OSError:
            pass
        if error.errno in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EACCES):
            return None, f"another verification run holds {lock_path}"
        return None, f"cannot acquire run lock {lock_path}: {error}"


def release_run_lock(fd: Optional[int]) -> None:
    if fd is None:
        return
    # Close only this descriptor. Explicit LOCK_UN would unlock the shared
    # open file description still held by inherited gate children, allowing an
    # overlapping run while an orphan gate is alive. Closing leaves the flock
    # in force until every inherited descriptor is closed.
    try:
        os.close(fd)
    except OSError:
        pass


def process_group_members(pgid: int) -> List[int]:
    try:
        completed = subprocess.run(
            ["ps", "-axo", "pid=,pgid=,stat="],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(f"cannot inspect process group {pgid}: {error}") from error
    if completed.returncode != 0:
        raise RuntimeError(
            f"cannot inspect process group {pgid}: ps exited {completed.returncode}"
        )
    members = []
    for line in completed.stdout.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        try:
            pid = int(parts[0])
            group = int(parts[1])
        except ValueError:
            continue
        if group == pgid and not parts[2].startswith("Z"):
            members.append(pid)
    return sorted(set(members))


def group_gone(pgid: int) -> Tuple[bool, Optional[str]]:
    try:
        os.killpg(pgid, 0)
        return False, None
    except ProcessLookupError:
        return True, None
    except PermissionError:
        try:
            return not process_group_members(pgid), None
        except RuntimeError as error:
            return False, str(error)
    except OSError as error:
        return False, str(error)


def signal_group(pgid: int, signum: int) -> Tuple[bool, Optional[str]]:
    try:
        os.killpg(pgid, signum)
        return True, None
    except ProcessLookupError:
        return True, None
    except PermissionError:
        try:
            members = process_group_members(pgid)
        except RuntimeError as error:
            return False, str(error)
        if not members:
            return True, None
        failures = []
        for pid in members:
            try:
                os.kill(pid, signum)
            except ProcessLookupError:
                pass
            except PermissionError as error:
                failures.append(f"pid {pid}: {error}")
            except OSError as error:
                failures.append(f"pid {pid}: {error}")
        if failures:
            return False, "unable to signal owned group members: " + ", ".join(failures)
        return True, None
    except OSError as error:
        return False, str(error)


def rusage_to_dict(rusage: object) -> Dict[str, object]:
    max_rss = int(getattr(rusage, "ru_maxrss", 0))
    max_rss_bytes = max_rss if sys.platform == "darwin" else max_rss * 1024
    return {
        "max_rss_bytes": max_rss_bytes,
        "user_cpu_seconds": round(float(getattr(rusage, "ru_utime", 0.0)), 6),
        "system_cpu_seconds": round(float(getattr(rusage, "ru_stime", 0.0)), 6),
    }


def decode_wait_status(status: int) -> Tuple[Optional[int], Optional[int], int]:
    if os.WIFEXITED(status):
        code = os.WEXITSTATUS(status)
        return code, None, code
    if os.WIFSIGNALED(status):
        signum = os.WTERMSIG(status)
        return None, signum, -signum
    return None, None, -1


def gate_env(
    environment: Dict[str, str],
    gate: str,
    run_id: str,
    plan_env: Optional[str],
    full_required: bool = False,
) -> Dict[str, str]:
    result = dict(environment)
    result.pop("MARINER_SHARED_BUILD_PLAN", None)
    result.pop("MARINER_VERIFY_RUN_ID", None)
    result.pop("MARINER_UI_REQUIRE_ALL", None)
    result["MARINER_VERIFY_GATE"] = gate
    result["MARINER_VERIFY_RUN_ID"] = run_id
    if plan_env is not None:
        result["MARINER_SHARED_BUILD_PLAN"] = plan_env
    if full_required:
        result["MARINER_UI_REQUIRE_ALL"] = "1"
    return result


def ui_lease_path(root: Path, run_id: str) -> Path:
    return root / UI_LEASE_DIR / f"{run_id}.json"


def inspect_ui_lease(path: Path, run_id: str) -> Dict[str, object]:
    info: Dict[str, object] = {
        "path": str(path),
        "present": False,
        "regular": False,
        "readable": False,
        "sha256": None,
        "bytes": None,
        "run_id": None,
        "cleanup_confirmed": False,
        "unresolved_children": None,
        "unresolved_simulators": None,
        "valid": False,
        "error": None,
    }
    st, error = _lstat_regular(path)
    if error is not None:
        info["error"] = "lease missing" if error == "missing" else f"lease {error}"
        return info
    info["present"] = True
    info["regular"] = True
    try:
        fd = os.open(str(path), os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        with os.fdopen(fd, "rb") as handle:
            raw = handle.read()
    except OSError as read_error:
        info["error"] = f"lease not readable: {read_error}"
        return info
    info["readable"] = True
    info["bytes"] = len(raw)
    info["sha256"] = hashlib.sha256(raw).hexdigest()
    try:
        payload = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as parse_error:
        info["error"] = f"lease invalid JSON: {parse_error}"
        return info
    if not isinstance(payload, dict):
        info["error"] = "lease JSON must be an object"
        return info
    lease_run_id = payload.get("run_id")
    confirmed = payload.get("cleanup_confirmed")
    children_present = "unresolved_children" in payload
    simulators_present = "unresolved_simulators" in payload
    unresolved_children = payload.get("unresolved_children")
    unresolved_simulators = payload.get("unresolved_simulators")
    info["run_id"] = lease_run_id if isinstance(lease_run_id, str) else None
    info["cleanup_confirmed"] = confirmed is True
    if isinstance(unresolved_children, list):
        info["unresolved_children"] = unresolved_children
    if isinstance(unresolved_simulators, list):
        info["unresolved_simulators"] = unresolved_simulators
    if lease_run_id != run_id:
        info["error"] = "lease run_id does not match this scheduler run"
        return info
    if confirmed is not True:
        detail = "lease cleanup_confirmed is not true"
        if unresolved_children or unresolved_simulators:
            detail += (
                f" (unresolved children={unresolved_children!r}, "
                f"unresolved simulators={unresolved_simulators!r})"
            )
        info["error"] = detail
        return info
    if not children_present or not simulators_present:
        info["error"] = (
            "lease must include unresolved_children and unresolved_simulators arrays"
        )
        return info
    if not isinstance(unresolved_children, list) or not isinstance(
        unresolved_simulators, list
    ):
        info["error"] = "lease unresolved resource fields must be lists"
        return info
    if unresolved_children or unresolved_simulators:
        info["error"] = "lease reports unresolved resources despite cleanup_confirmed"
        return info
    info["valid"] = True
    return info


def can_start(
    task: Task,
    running: Sequence[Task],
    policy: Policy,
    effective_jobs: Optional[int],
) -> bool:
    if effective_jobs is not None and len(running) >= effective_jobs:
        return False
    spec = task.spec
    running_specs = [item.spec for item in running]
    if any(other.name == spec.name for other in running_specs):
        return False
    if any(
        other.name in spec.conflicts_with or spec.name in other.conflicts_with
        for other in running_specs
    ):
        return False
    for lock in spec.locks:
        if any(lock in other.locks for other in running_specs):
            return False
    if running_specs:
        used_cpu = sum(other.cpu for other in running_specs)
        used_memory = sum(other.memory_mb for other in running_specs)
        if used_cpu + spec.cpu > policy.cpu_capacity:
            return False
        if used_memory + spec.memory_mb > policy.memory_capacity_mb:
            return False
    return True


def write_text(stream: TextIO, text: str) -> None:
    stream.write(text)
    stream.flush()


def format_seconds(value: Optional[float]) -> str:
    if value is None:
        return "-"
    return f"{value:.3f}s"


def format_progress(tasks: Sequence[Task], now: float, run_started: float) -> str:
    counts: Dict[str, int] = {}
    running_parts = []
    for task in tasks:
        counts[task.status] = counts.get(task.status, 0) + 1
        if task.status == "running" and task.started_offset is not None:
            elapsed = max(0.0, now - (run_started + task.started_offset))
            running_parts.append(f"{task.spec.name} {elapsed:.1f}s")
    done = sum(
        count for status, count in counts.items() if status in TERMINAL_STATUSES
    )
    return (
        f"[{now - run_started:6.1f}s] progress: {done}/{len(tasks)} done "
        f"({counts.get('passed', 0)} pass, {counts.get('failed', 0)} fail, "
        f"{counts.get('cancelled', 0)} cancelled); "
        f"running: {', '.join(running_parts) if running_parts else 'none'}; "
        f"waiting: {counts.get('pending', 0)}"
    )


def build_manifest_payload(
    *,
    options: RunOptions,
    policy: Policy,
    plan: PlanContext,
    tasks: Sequence[Task],
    run_id: str,
    run_started_mono: float,
    run_started_at: str,
    cache: Dict[str, object],
    environment: Dict[str, str],
    status: str,
    exit_code: Optional[int],
    interrupted_signal: Optional[int],
    effective_jobs: Optional[int],
    mode: str,
    peak_running: int,
    manifest_write_failures: Sequence[Dict[str, object]],
    cleanup_failures: Sequence[Dict[str, object]],
    evidence_failures: Sequence[Dict[str, object]],
    notes: Sequence[str],
    final: bool,
) -> Dict[str, object]:
    now_mono = time.monotonic()
    now_wall = utc_now()
    gate_entries = []
    sum_gate_seconds = 0.0
    for task in tasks:
        duration = task.duration_seconds or 0.0
        sum_gate_seconds += duration
        try:
            log_relative = str(task.log_path.relative_to(options.root.resolve()))
        except ValueError:
            log_relative = str(task.log_path)
        gate_entries.append(
            {
                "name": task.spec.name,
                "order": task.index,
                "script": task.script,
                "status": task.status,
                "exit_code": task.exit_code,
                "signal": signal_name(task.signal_number),
                "return_code": task.return_code,
                "started_offset_seconds": (
                    round(task.started_offset, 6)
                    if task.started_offset is not None
                    else None
                ),
                "finished_offset_seconds": (
                    round(task.finished_offset, 6)
                    if task.finished_offset is not None
                    else None
                ),
                "queue_wait_seconds": (
                    round(task.queue_wait_seconds, 6)
                    if task.queue_wait_seconds is not None
                    else None
                ),
                "duration_seconds": (
                    round(task.duration_seconds, 6)
                    if task.duration_seconds is not None
                    else None
                ),
                "started_at": task.started_at,
                "finished_at": task.finished_at,
                "log_path": log_relative,
                "log_exists": task.log_path.is_file(),
                "log_bytes": task.log.bytes,
                "log_sha256": task.log.sha256,
                "log_evidence": task.log.as_dict(),
                "log_final_verified": task.log_final_verified,
                "resources": {
                    "cpu": task.spec.cpu,
                    "memory_mb": task.spec.memory_mb,
                },
                "locks": list(task.spec.locks),
                "depends_on": list(task.spec.depends_on),
                "conflicts_with": list(task.spec.conflicts_with),
                "priority": task.spec.priority,
                "shared_build_plan": task.plan_env,
                "ui_lease": task.ui_lease,
                "rusage": task.rusage,
                "failure_reason": task.failure_reason,
                "leftover_detected": task.leftover_detected,
                "leftover_cleaned": task.leftover_cleaned,
                "cleanup_unconfirmed": task.cleanup_unconfirmed,
                "cleanup_errors": list(task.cleanup_errors),
                "cache": cache["gates"].get(task.spec.name),
            }
        )
    wall = max(0.0, now_mono - run_started_mono)
    manifest_write_failed = bool(manifest_write_failures)
    effective_status = "failed" if (final and manifest_write_failed and status != "interrupted") else status
    effective_exit = (
        2 if (final and manifest_write_failed) else exit_code
    )
    notes_full = list(notes) + [
        "wall_clock_seconds is monotonic elapsed time for the whole scheduler run; "
        "sum_gate_seconds is the sum of measured monotonic gate durations "
        "(overlapping gates make the sum exceed wall time).",
        "Resource caps are host-derived with conservative per-gate estimates; "
        "ui-test budget scales with MARINER_UI_LANES lanes. Per-gate wait4 rusage "
        "is recorded so weights can be calibrated from measured runs. Calibration "
        "knobs are recorded under resource_policy.calibration and default values "
        "are not auto-tuned before measurement.",
        "project-drift is isolated in a temporary mirror and no longer holds an "
        "exclusive scheduler lock; build gates may overlap it.",
        "kit-test and coverage use separate SwiftPM scratch roots under "
        ".build/swiftpm/ but retain the kit_swiftpm lock until runtime qualification.",
        "macos-test (hosted Mac GUI) conflicts with simulator gates ios-test and "
        "ui-test pending benchmarks; per-pair build locks serialize build/test pairs.",
        "Opt-in benchmark sharing sets MARINER_SHARED_BUILD_PLAN only for selected "
        "complete build/test pairs and always orders the producer before the consumer; "
        "consumer tests still run after producer failures. MARINER_VERIFY_RUN_ID is "
        "fresh for every scheduler invocation and shared by all gates in the run.",
        "UI cleanup lease confirmation at .build/verify-logs/ui-leases/<run_id>.json "
        "is required to pass, and a missing/invalid lease after cancellation is "
        "reported as unconfirmed cleanup. It is read only as verification evidence; "
        "the scheduler never signals or deletes simulator/process resources based on "
        "disk receipts or lease files.",
        "Gate process groups receive SIGTERM with bounded grace (default 40s, UI "
        "targets 35s) then SIGKILL; nested UI sessions clean their own owned groups. "
        "SIGKILL cannot be caught: a scheduler or gate killed with SIGKILL cannot run "
        "cleanup traps and its external resources may need operator cleanup. Leftover "
        "process groups are failed closed and never reported cleaned without confirmation.",
        "A crash-safe flock at .build/verify-scheduler.lock is acquired before any "
        "log or manifest mutation and inherited by gate children so a crashed "
        "scheduler cannot overlap an orphan gate; the kernel releases it when all "
        "holders exit.",
    ]
    return {
        "schema": SCHEMA,
        "schema_version": SCHEMA_VERSION,
        "run_id": run_id,
        "status": effective_status,
        "exit_code": effective_exit,
        "interrupted": interrupted_signal is not None,
        "interrupt_signal": signal_name(interrupted_signal),
        "started_at": run_started_at,
        "updated_at": now_wall,
        "finished_at": now_wall if final else None,
        "invocation": {
            "root": str(options.root.resolve()),
            "logs": str(options.logs),
            "base": options.base,
            "scope": options.scope,
            "only": options.only,
            "skip": options.skip,
            "full": options.full,
            "serial": options.serial,
            "jobs": options.jobs,
            "full_enforced": plan.full_required,
            "benchmark_shared_build": options.benchmark_shared_build,
            "shared_build_plans": list(plan.enabled_plans),
            "shared_build_plan_env": plan.plan_env_text or None,
            "ui_lanes": plan.ui_lanes,
            "ui_model_identifier": plan.ui_model_identifier,
            "changed_paths": list(options.changed_paths),
        },
        "selection": {"order": [task.spec.name for task in tasks], "count": len(tasks)},
        "concurrency": {
            "mode": mode,
            "max_jobs": effective_jobs,
            "cpu_capacity": policy.cpu_capacity,
            "memory_capacity_mb": policy.memory_capacity_mb,
            "peak_running_gates": peak_running,
            "cancel_grace_seconds": options.cancel_grace,
        },
        "resource_policy": {
            "cpu_unit": "vCPU share",
            "memory_unit": "MiB",
            "ui_lanes": plan.ui_lanes,
            "ui_model_identifier": plan.ui_model_identifier,
            "ui_cpu_per_lane": policy.calibration.get("effective", {}).get(
                "ui_cpu_per_lane", UI_CPU_PER_LANE
            )
            if isinstance(policy.calibration.get("effective"), dict)
            else UI_CPU_PER_LANE,
            "ui_memory_mb_per_lane": policy.calibration.get("effective", {}).get(
                "ui_memory_mb_per_lane", UI_MEMORY_MB_PER_LANE
            )
            if isinstance(policy.calibration.get("effective"), dict)
            else UI_MEMORY_MB_PER_LANE,
            "calibration": policy.calibration,
            "gates": {
                spec.name: {
                    "priority": spec.priority,
                    "cpu": spec.cpu,
                    "memory_mb": spec.memory_mb,
                    "locks": list(spec.locks),
                    "depends_on": list(spec.depends_on),
                    "conflicts_with": list(spec.conflicts_with),
                    "cache_paths": [
                        str(path)
                        for path in resolved_build_paths(
                            spec,
                            options.root.resolve(),
                            environment,
                            plan,
                        )
                    ],
                }
                for spec in policy.specs
            },
        },
        "hardware": policy.hardware,
        "timing": {
            "wall_clock_seconds": round(wall, 6),
            "sum_gate_seconds": round(sum_gate_seconds, 6),
            "sum_minus_wall_seconds": round(sum_gate_seconds - wall, 6),
        },
        "cold_warm": cache,
        "gates": gate_entries,
        "manifest_write_failed": manifest_write_failed,
        "manifest_write_failures": list(manifest_write_failures),
        "cleanup_failures": list(cleanup_failures),
        "cleanup_unconfirmed": bool(cleanup_failures),
        "evidence_failures": list(evidence_failures),
        "evidence_verified": bool(
            final
            and effective_status == "passed"
            and not evidence_failures
            and not manifest_write_failures
            and not cleanup_failures
        ),
        "notes": notes_full,
    }


def print_timings(
    tasks: Sequence[Task], started_mono: float, cache_class: str, out: TextIO
) -> None:
    wall = time.monotonic() - started_mono
    total = sum(task.duration_seconds or 0.0 for task in tasks)
    parts = [
        f"{task.spec.name}={format_seconds(task.duration_seconds)}"
        for task in tasks
    ]
    write_text(
        out,
        f"Timings: wall={format_seconds(wall)} sum={format_seconds(total)} "
        f"cache={cache_class} gates: {' '.join(parts)}\n",
    )


def _positive_float_env(
    environment: Dict[str, str], name: str, default: float
) -> float:
    raw = environment.get(name)
    if raw is None:
        return default
    text = raw.strip()
    if not text:
        raise ValueError(f"{name} must be a positive number")
    try:
        value = float(text)
    except ValueError as error:
        raise ValueError(f"{name} must be a positive number") from error
    if not math.isfinite(value) or value <= 0:
        raise ValueError(f"{name} must be a positive number")
    return value


def _parse_jobs(text: str) -> int:
    stripped = text.strip()
    if not stripped or not all("0" <= char <= "9" for char in stripped):
        raise argparse.ArgumentTypeError("must be a positive integer")
    value = int(stripped)
    if value < 1:
        raise argparse.ArgumentTypeError("must be a positive integer")
    return value


def parse_cli(
    argv: Optional[Sequence[str]] = None,
    environment: Optional[Dict[str, str]] = None,
) -> Tuple[RunOptions, CancelState]:
    env = os.environ if environment is None else environment
    parser = argparse.ArgumentParser(
        description="Resource-limited dependency scheduler for scripts/verify.sh"
    )
    parser.add_argument("--root", required=True)
    parser.add_argument("--logs", required=True)
    parser.add_argument("--base", default="HEAD")
    parser.add_argument("--scope", default="auto")
    parser.add_argument("--only", default="")
    parser.add_argument("--skip", default="")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--serial", action="store_true")
    parser.add_argument("--jobs", type=_parse_jobs, default=None)
    parser.add_argument("--benchmark-shared-build", action="store_true")
    parser.add_argument(
        "--progress-interval",
        type=float,
        default=_positive_float_env(
            env, "MARINER_VERIFY_PROGRESS_INTERVAL", DEFAULT_PROGRESS_INTERVAL
        ),
    )
    parser.add_argument(
        "--cancel-grace",
        type=float,
        default=_positive_float_env(
            env, "MARINER_VERIFY_CANCEL_GRACE", DEFAULT_CANCEL_GRACE
        ),
    )
    parser.add_argument("gates", nargs="+")
    args = parser.parse_args(argv)
    if not math.isfinite(args.progress_interval) or args.progress_interval <= 0:
        parser.error("--progress-interval must be a positive number")
    if not math.isfinite(args.cancel_grace) or args.cancel_grace <= 0:
        parser.error("--cancel-grace must be a positive number")
    changed_raw = env.get("MARINER_VERIFY_CHANGED", "")
    changed_paths = tuple(
        line.rstrip("\r") for line in changed_raw.splitlines() if line.rstrip("\r")
    )
    options = RunOptions(
        root=Path(args.root),
        logs=Path(args.logs),
        gates=tuple(args.gates),
        base=args.base,
        scope=args.scope,
        only=args.only,
        skip=args.skip,
        full=args.full,
        serial=args.serial,
        jobs=args.jobs,
        benchmark_shared_build=args.benchmark_shared_build,
        progress_interval=args.progress_interval,
        cancel_grace=args.cancel_grace,
        changed_paths=changed_paths,
    )
    cancel_state = CancelState()
    for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, cancel_state.request)
    return options, cancel_state


def run_schedule(
    options: RunOptions,
    policy: Policy,
    cancel_state: Optional[CancelState] = None,
    out: Optional[TextIO] = None,
    err: Optional[TextIO] = None,
    environment: Optional[Dict[str, str]] = None,
) -> int:
    out = out if out is not None else sys.stdout
    err = err if err is not None else sys.stderr
    cancel_state = cancel_state if cancel_state is not None else CancelState()
    env = dict(os.environ if environment is None else environment)
    started_mono = time.monotonic()
    started_at = utc_now()

    # Validation before any lock, log or manifest mutation.
    if not options.gates:
        return usage_error(err, "no gates selected for scheduling")
    if len(set(options.gates)) != len(options.gates):
        seen = set()
        duplicates = []
        for gate in options.gates:
            if gate in seen and gate not in duplicates:
                duplicates.append(gate)
            seen.add(gate)
        return usage_error(
            err,
            "duplicate gate name(s) not allowed: " + ", ".join(sorted(duplicates)),
        )
    specs = spec_map(policy)
    for gate in options.gates:
        if gate not in specs:
            return usage_error(
                err,
                "unknown gate "
                f"'{gate}'; valid gates: {' '.join(spec.name for spec in policy.specs)}",
            )
    if options.jobs is not None and (
        not isinstance(options.jobs, int)
        or isinstance(options.jobs, bool)
        or options.jobs < 1
    ):
        return usage_error(err, "--jobs must be a positive integer")
    if not (options.progress_interval > 0 and math.isfinite(options.progress_interval)):
        return usage_error(err, "--progress-interval must be a positive number")
    if not (options.cancel_grace > 0 and math.isfinite(options.cancel_grace)):
        return usage_error(err, "--cancel-grace must be a positive number")
    full_required = options.full or full_run_required_env(env)
    if full_required:
        if tuple(options.gates) != GATE_NAMES:
            return usage_error(
                err,
                "full verification requires the exact gate list: "
                + " ".join(GATE_NAMES),
            )
        selectors = [name for name in FULL_GATE_SELECTOR_ENVS if name in env]
        if options.only:
            selectors.append("--only")
        if options.skip:
            selectors.append("--skip")
        if selectors:
            return usage_error(
                err,
                "full verification cannot be narrowed by "
                + ", ".join(selectors),
            )
    root = options.root.resolve()
    try:
        effective, plan = effective_policy(policy, options, env)
    except ValueError as error:
        return usage_error(err, str(error))
    plan = replace(plan, full_required=full_required)
    effective_jobs: Optional[int]
    if options.serial:
        effective_jobs = 1
    else:
        effective_jobs = options.jobs if options.jobs is not None else effective.max_jobs
    mode = "serial" if effective_jobs == 1 else "parallel"
    if mode == "serial" and plan.enabled_plans:
        positions = {gate: index for index, gate in enumerate(options.gates)}
        for plan_name, producer, consumer, _lock in SHARED_PLAN_PAIRS:
            if (
                plan_name in plan.enabled_plans
                and positions[producer] > positions[consumer]
            ):
                return usage_error(
                    err,
                    "serial benchmark mode requires "
                    f"{producer} before {consumer} in selection order",
                )
    collisions = derived_collisions(effective, options, root, env, plan)
    if collisions:
        return usage_error(
            err,
            "canonical DerivedData/build path collision between selected gates: "
            + "; ".join(collisions),
        )

    logs = options.logs if options.logs.is_absolute() else root / options.logs
    manifest_path = (
        options.manifest_path if options.manifest_path is not None else logs / MANIFEST_NAME
    )
    if not manifest_path.is_absolute():
        manifest_path = root / manifest_path
    # The crash-safe checkout lock is acquired before any log/manifest mutation
    # (and before creating the logs directory), so overlapping runs fail without
    # touching another run's evidence.
    try:
        (root / ".build").mkdir(parents=True, exist_ok=True)
    except OSError as error:
        return usage_error(err, f"cannot initialize .build directory: {error}")
    lock_fd, lock_error = acquire_run_lock(root / ".build" / "verify-scheduler.lock")
    if lock_fd is None:
        return usage_error(err, lock_error or "unable to acquire run lock")
    try:
        try:
            logs.mkdir(parents=True, exist_ok=True)
        except OSError as error:
            return usage_error(err, f"cannot initialize log directory {logs}: {error}")
        return _execute_run(
            options=options,
            policy=effective,
            plan=plan,
            root=root,
            logs=logs,
            manifest_path=manifest_path,
            lock_fd=lock_fd,
            mode=mode,
            effective_jobs=effective_jobs,
            cancel_state=cancel_state,
            out=out,
            err=err,
            environment=env,
            started_mono=started_mono,
            started_at=started_at,
        )
    finally:
        release_run_lock(lock_fd)


def _execute_run(
    *,
    options: RunOptions,
    policy: Policy,
    plan: PlanContext,
    root: Path,
    logs: Path,
    manifest_path: Path,
    lock_fd: int,
    mode: str,
    effective_jobs: Optional[int],
    cancel_state: CancelState,
    out: TextIO,
    err: TextIO,
    environment: Dict[str, str],
    started_mono: float,
    started_at: str,
) -> int:
    try:
        if manifest_path.exists():
            manifest_path.unlink()
    except OSError as error:
        return usage_error(err, f"cannot clear old manifest {manifest_path}: {error}")

    specs = spec_map(policy)
    run_id = "run-" + uuid.uuid4().hex
    tasks: List[Task] = []
    for index, gate in enumerate(options.gates):
        spec = specs[gate]
        tasks.append(
            Task(
                spec=spec,
                index=index,
                script=f"scripts/verify/{gate}.sh",
                log_path=logs / f"{gate}.log",
                plan_env=plan.plan_for_gate(gate),
            )
        )
    cache = cache_snapshot(policy, options.gates, root, environment, plan)
    notes: List[str] = []
    if mode == "serial":
        notes.append(
            "Sequential mode preserves the selected gate order and never overlaps gates."
        )
    else:
        notes.append(
            "Parallel mode starts ui-test first on the critical path and fills "
            "bounded resource slots respecting locks, conflicts and dependencies; "
            "the isolated project-drift gate may overlap builds."
        )

    # UI lease for this exact run must never be stale evidence.
    ui_selected = any(task.spec.name == "ui-test" for task in tasks)
    ui_lease_file = ui_lease_path(root, run_id)
    if ui_selected:
        try:
            if ui_lease_file.exists() or ui_lease_file.is_symlink():
                os.unlink(ui_lease_file)
        except OSError as error:
            return usage_error(
                err, f"cannot clear stale UI cleanup lease {ui_lease_file}: {error}"
            )

    for task in tasks:
        error = prepare_log_file(task.log_path)
        if error is not None:
            task.status = "failed"
            task.preflight_failed = True
            task.failure_reason = error
            task.duration_seconds = 0.0
            task.finished_offset = 0.0
            task.finished_at = utc_now()

    running: List[Task] = []
    peak_running = 0
    manifest_write_failures: List[Dict[str, object]] = []
    cleanup_failures: List[Dict[str, object]] = []
    evidence_failures: List[Dict[str, object]] = []
    manifest_failed = False
    progress_interval = options.progress_interval
    next_progress = started_mono + progress_interval
    cancel_mode = False
    cancel_signal: Optional[int] = None
    cancel_started: Optional[float] = None
    cancel_term_deadline: Optional[float] = None
    cancel_kill_started: Optional[float] = None
    cancel_kill_deadline: Optional[float] = None
    kill_wait_seconds = min(
        KILL_REAP_GRACE_SECONDS, max(0.2, options.cancel_grace)
    )

    def snapshot(
        status: str,
        exit_code: Optional[int],
        interrupted_signal: Optional[int],
        final: bool,
    ) -> None:
        payload = build_manifest_payload(
            options=options,
            policy=policy,
            plan=plan,
            tasks=tasks,
            run_id=run_id,
            run_started_mono=started_mono,
            run_started_at=started_at,
            cache=cache,
            environment=environment,
            status=status,
            exit_code=exit_code,
            interrupted_signal=interrupted_signal,
            effective_jobs=effective_jobs,
            mode=mode,
            peak_running=peak_running,
            manifest_write_failures=manifest_write_failures,
            cleanup_failures=cleanup_failures,
            evidence_failures=evidence_failures,
            notes=notes,
            final=final,
        )
        atomic_write_json(manifest_path, payload)

    def update_manifest(
        status: str,
        exit_code: Optional[int],
        interrupted_signal: Optional[int],
        final: bool,
    ) -> None:
        nonlocal manifest_failed
        try:
            snapshot(status, exit_code, interrupted_signal, final)
            return
        except (OSError, ValueError, TypeError) as error:
            manifest_failed = True
            manifest_write_failures.append(
                {
                    "at": utc_now(),
                    "error": str(error),
                    "attempted_status": status,
                }
            )
            write_text(
                err, f"ERROR: cannot write manifest {manifest_path}: {error}\n"
            )
        # One immediate retry lets a transient failure become sticky in the
        # manifest itself; persistent failure still exits nonzero below.
        try:
            snapshot(status, exit_code, interrupted_signal, final)
        except (OSError, ValueError, TypeError) as error:
            manifest_write_failures.append(
                {
                    "at": utc_now(),
                    "error": str(error),
                    "attempted_status": status,
                }
            )
            write_text(
                err, f"ERROR: cannot write manifest {manifest_path}: {error}\n"
            )

    try:
        snapshot("running", None, None, False)
    except (OSError, ValueError, TypeError) as error:
        manifest_failed = True
        manifest_write_failures.append(
            {"at": utc_now(), "error": str(error), "attempted_status": "running"}
        )
        write_text(err, f"ERROR: cannot write manifest {manifest_path}: {error}\n")
        try:
            snapshot("failed", 2, None, True)
        except (OSError, ValueError, TypeError) as retry_error:
            manifest_write_failures.append(
                {"at": utc_now(), "error": str(retry_error), "attempted_status": "failed"}
            )
            write_text(
                err,
                f"ERROR: cannot write manifest {manifest_path}: {retry_error}\n",
            )
        return 2

    def add_reason(task: Task, reason: str) -> None:
        if not reason:
            return
        if task.failure_reason:
            if reason not in task.failure_reason:
                task.failure_reason = f"{task.failure_reason}; {reason}"
        else:
            task.failure_reason = reason

    def record_cleanup_failure(task: Task, phase: str, reason: str) -> None:
        task.cleanup_unconfirmed = True
        if reason not in task.cleanup_errors:
            task.cleanup_errors.append(reason)
        cleanup_failures.append(
            {
                "gate": task.spec.name,
                "pgid": task.pgid,
                "phase": phase,
                "reason": reason,
            }
        )
        write_text(
            err,
            f"ERROR: cleanup unconfirmed for {task.spec.name} "
            f"(pgid {task.pgid}, {phase}): {reason}\n",
        )

    def finalize_task(task: Task, status: str, reason: Optional[str] = None) -> None:
        if task.log_handle is not None:
            try:
                task.log_handle.close()
            except OSError:
                pass
            task.log_handle = None
        if task.finished_offset is None:
            now = time.monotonic()
            task.finished_offset = now - started_mono
            if task.started_offset is not None:
                task.duration_seconds = task.finished_offset - task.started_offset
            else:
                task.duration_seconds = 0.0
            task.finished_at = utc_now()
        task.status = status
        if reason:
            add_reason(task, reason)
        if not task.preflight_failed and task.started_offset is not None:
            task.log = inspect_log(task.log_path)
            if not task.log.ok:
                add_reason(task, task.log.error or "gate log evidence invalid")
                if task.status == "passed":
                    task.status = "failed"
        if task.spec.name == "ui-test" and task.launched:
            lease = inspect_ui_lease(ui_lease_file, run_id)
            task.ui_lease = lease
            if not lease["valid"]:
                lease_error = str(lease.get("error") or "invalid UI cleanup lease")
                add_reason(task, f"UI cleanup unconfirmed: {lease_error}")
                if task.status == "passed":
                    task.status = "failed"
                if task.status == "cancelled":
                    record_cleanup_failure(task, "ui-lease", lease_error)
                else:
                    task.cleanup_unconfirmed = True
                    record_cleanup_failure(task, "ui-lease", lease_error)
        if task.status == "passed":
            write_text(out, f"PASS  {task.spec.name}\n")
        elif task.status == "failed":
            report_failure(task)
        else:
            write_text(
                err, f"CANCELLED {task.spec.name} (log: {task.log_path})\n"
            )

    def report_failure(task: Task) -> None:
        if task.preflight_failed:
            write_text(
                err,
                f"FAIL  {task.spec.name} (log unavailable: {task.failure_reason})\n",
            )
        else:
            write_text(err, f"FAIL  {task.spec.name} (log: {task.log_path})\n")
        if task.log_path.is_file():
            text = read_log_text(task.log_path)
            if text:
                write_text(err, text if text.endswith("\n") else text + "\n")

    def spawn_failure(
        task: Task, reason: str, write_to_log: bool = False
    ) -> bool:
        task.started_offset = time.monotonic() - started_mono
        task.queue_wait_seconds = task.started_offset
        task.started_at = utc_now()
        if write_to_log:
            try:
                task.log_path.write_text(reason + "\n", encoding="utf-8")
            except OSError:
                pass
        finalize_task(task, "failed", reason)
        return False

    def spawn_task(task: Task) -> bool:
        script_path = root / task.script
        if not script_path.is_file():
            return spawn_failure(
                task,
                f"missing gate script: {task.script}",
                write_to_log=True,
            )
        log_handle, error = open_log_file(task.log_path)
        if log_handle is None:
            return spawn_failure(task, error or "cannot open gate log")
        bash = (
            shutil.which("bash", path=environment.get("PATH"))
            or shutil.which("bash")
            or ("/bin/bash" if os.access("/bin/bash", os.X_OK) else None)
        )
        if bash is None:
            log_handle.close()
            return spawn_failure(task, "bash interpreter not found")
        try:
            process = subprocess.Popen(
                [bash, task.script],
                cwd=str(root),
                env=gate_env(
                    environment,
                    task.spec.name,
                    run_id,
                    task.plan_env,
                    full_required=plan.full_required,
                ),
                stdin=subprocess.DEVNULL,
                stdout=log_handle,
                stderr=subprocess.STDOUT,
                start_new_session=True,
                close_fds=True,
                pass_fds=(lock_fd,),
            )
        except OSError as error:
            log_handle.close()
            return spawn_failure(task, f"could not start gate: {error}")
        task.process = process
        task.log_handle = log_handle
        task.started_offset = time.monotonic() - started_mono
        task.queue_wait_seconds = task.started_offset
        task.started_at = utc_now()
        task.status = "running"
        task.pid = process.pid
        task.pgid = process.pid
        task.launched = True
        running.append(task)
        return True

    def reap_leaders() -> int:
        reaped = 0
        for task in list(running):
            if task.leader_reaped or task.process is None or task.pid is None:
                continue
            try:
                pid, raw_status, usage = os.wait4(task.pid, os.WNOHANG)
            except InterruptedError:
                continue
            except ChildProcessError as error:
                task.leader_reaped = True
                task.return_code = None
                if task.process is not None:
                    task.process.returncode = 1
                add_reason(task, f"could not collect child exit status: {error}")
                running.remove(task)
                finalize_task(task, "cancelled" if cancel_mode else "failed")
                reaped += 1
                continue
            if pid == 0:
                continue
            exit_code, signum, return_code = decode_wait_status(raw_status)
            task.leader_reaped = True
            task.exit_code = exit_code
            task.signal_number = signum
            task.return_code = return_code
            task.rusage = rusage_to_dict(usage) if usage is not None else None
            if task.process is not None:
                task.process.returncode = return_code
            reaped += 1
        return reaped

    def finish_confirmed(task: Task, cancelling: bool) -> None:
        if cancelling:
            finalize_task(task, "cancelled", "verification interrupted")
            return
        if task.return_code == 0 and not task.leftover_detected:
            finalize_task(task, "passed")
            return
        reasons = []
        if task.return_code != 0:
            if task.signal_number is not None:
                reasons.append(
                    f"gate terminated by {signal_name(task.signal_number)}"
                )
            elif task.return_code is not None:
                reasons.append(f"gate exited with status {task.return_code}")
            else:
                reasons.append("gate exit status unavailable")
        if task.leftover_detected:
            if task.leftover_cleaned:
                reasons.append(
                    "gate left processes in its process group after exit; cleaned up"
                )
            else:
                reasons.append(
                    "gate left processes in its process group after exit; cleanup unconfirmed"
                )
        finalize_task(task, "failed", "; ".join(reasons) or "gate failed")

    def check_running(now: float) -> None:
        for task in list(running):
            if not task.leader_reaped:
                if cancel_mode and cancel_kill_started is not None:
                    if now >= (cancel_kill_deadline or now):
                        record_cleanup_failure(
                            task,
                            "cancel-sigkill",
                            "child leader did not exit after SIGKILL",
                        )
                        running.remove(task)
                        finalize_task(task, "cancelled", "verification interrupted")
                continue
            if task.pgid is None:
                running.remove(task)
                finish_confirmed(task, cancel_mode)
                continue
            gone, gone_error = group_gone(task.pgid)
            if gone:
                if task.leftover_detected:
                    task.leftover_cleaned = (
                        not task.cleanup_errors and not task.cleanup_unconfirmed
                    )
                    if not task.leftover_cleaned and not task.cleanup_unconfirmed:
                        record_cleanup_failure(
                            task,
                            "leftover",
                            "leftover cleanup could not be confirmed cleanly: "
                            + "; ".join(task.cleanup_errors or ["signal error"]),
                        )
                running.remove(task)
                finish_confirmed(task, cancel_mode)
                continue
            if gone_error and gone_error not in task.cleanup_errors:
                task.cleanup_errors.append(gone_error)
            if cancel_mode:
                if cancel_kill_started is not None and now >= (
                    cancel_kill_deadline or now
                ):
                    record_cleanup_failure(
                        task,
                        "cancel-sigkill",
                        "process group did not disappear after SIGKILL"
                        + (f" ({'; '.join(task.cleanup_errors)})" if task.cleanup_errors else ""),
                    )
                    running.remove(task)
                    finalize_task(task, "cancelled", "verification interrupted")
                continue
            # Normal completion left processes in the gate's own group.
            if not task.leftover_detected:
                task.leftover_detected = True
                task.cleanup_phase = "leftover-term"
                task.cleanup_deadline = now + min(
                    LEFTOVER_TERM_GRACE_SECONDS, options.cancel_grace
                )
                ok, signal_error = signal_group(task.pgid, signal.SIGTERM)
                if not ok and signal_error:
                    task.cleanup_errors.append(signal_error)
            elif task.cleanup_phase == "leftover-term":
                if now >= (task.cleanup_deadline or now):
                    ok, signal_error = signal_group(task.pgid, signal.SIGKILL)
                    if not ok and signal_error:
                        task.cleanup_errors.append(signal_error)
                    task.cleanup_phase = "leftover-kill"
                    task.cleanup_deadline = now + kill_wait_seconds
            elif task.cleanup_phase == "leftover-kill":
                if now >= (task.cleanup_deadline or now):
                    reason = "gate leftover process group cleanup unconfirmed"
                    if task.cleanup_errors:
                        reason += ": " + "; ".join(task.cleanup_errors)
                    record_cleanup_failure(task, "leftover-sigkill", reason)
                    task.leftover_cleaned = False
                    running.remove(task)
                    finish_confirmed(task, False)

    def send_cancel_signal(signum: int, phase: str) -> None:
        for task in list(running):
            if task.pgid is None:
                continue
            ok, signal_error = signal_group(task.pgid, signum)
            if not ok and signal_error:
                if signal_error not in task.cleanup_errors:
                    task.cleanup_errors.append(signal_error)
                record_cleanup_failure(task, phase, signal_error)

    try:
        for task in tasks:
            if task.preflight_failed:
                report_failure(task)
        update_manifest("running", None, None, False)

        while True:
            now = time.monotonic()
            if cancel_state.signal_number is not None and not cancel_mode:
                cancel_mode = True
                cancel_signal = cancel_state.signal_number
                cancel_started = now
                cancel_term_deadline = now + options.cancel_grace
                for task in tasks:
                    if task.status == "pending":
                        task.status = "cancelled"
                        task.duration_seconds = 0.0
                        task.finished_offset = now - started_mono
                        task.finished_at = utc_now()
                        task.failure_reason = (
                            "verification interrupted before gate started"
                        )
                        write_text(
                            err, f"CANCELLED {task.spec.name} (not started)\n"
                        )
                send_cancel_signal(signal.SIGTERM, "cancel-term")
                update_manifest("running", None, None, False)

            if cancel_mode:
                if cancel_state.requests >= 2 and cancel_kill_started is None:
                    cancel_kill_started = now
                    cancel_kill_deadline = now + kill_wait_seconds
                    send_cancel_signal(signal.SIGKILL, "cancel-sigkill")
                    update_manifest("running", None, None, False)
                elif (
                    cancel_kill_started is None
                    and cancel_term_deadline is not None
                    and now >= cancel_term_deadline
                ):
                    cancel_kill_started = now
                    cancel_kill_deadline = now + kill_wait_seconds
                    send_cancel_signal(signal.SIGKILL, "cancel-sigkill")
                    update_manifest("running", None, None, False)

            reaped = reap_leaders()
            check_running(now)
            if reaped:
                update_manifest("running", None, None, False)

            if cancel_mode:
                if next_progress is not None and time.monotonic() >= next_progress:
                    write_text(
                        out,
                        format_progress(tasks, time.monotonic(), started_mono) + "\n",
                    )
                    next_progress = time.monotonic() + progress_interval
                if not running:
                    exit_code = 128 + (cancel_signal or signal.SIGTERM)
                    update_manifest(
                        "interrupted", exit_code, cancel_signal, True
                    )
                    write_text(
                        err,
                        "Verification interrupted by "
                        f"{signal_name(cancel_signal)}.\n",
                    )
                    print_timings(
                        tasks, started_mono, str(cache["run_class"]), out
                    )
                    if manifest_failed:
                        return 2
                    return exit_code
                time.sleep(0.02)
                continue

            if next_progress is not None and time.monotonic() >= next_progress:
                write_text(
                    out,
                    format_progress(tasks, time.monotonic(), started_mono) + "\n",
                )
                next_progress = time.monotonic() + progress_interval

            pending = [task for task in tasks if task.status == "pending"]

            def ready(task: Task) -> bool:
                for dependency in task.spec.depends_on:
                    dep_tasks = [
                        item for item in tasks if item.spec.name == dependency
                    ]
                    if not dep_tasks or any(
                        item.status not in TERMINAL_STATUSES for item in dep_tasks
                    ):
                        return False
                return True

            ready_pending = [task for task in pending if ready(task)]
            if mode == "serial":
                ready_pending.sort(key=lambda item: item.index)
            else:
                ready_pending.sort(
                    key=lambda item: (item.spec.priority, item.index)
                )
            started_any = False
            for candidate in ready_pending:
                if can_start(candidate, running, policy, effective_jobs):
                    if spawn_task(candidate):
                        started_any = True
                        peak_running = max(peak_running, len(running))
                        if (
                            effective_jobs is not None
                            and len(running) >= effective_jobs
                        ):
                            break
                    else:
                        update_manifest("running", None, None, False)
            if started_any:
                update_manifest("running", None, None, False)
                if any(task.status == "pending" for task in tasks):
                    continue
            if not running and all(
                task.status in TERMINAL_STATUSES for task in tasks
            ):
                break
            if not running and not started_any:
                for task in tasks:
                    if task.status == "pending":
                        reason = "no runnable dependency path"
                        if task.spec.depends_on:
                            reason += ": " + ", ".join(task.spec.depends_on)
                        task.status = "failed"
                        task.failure_reason = reason
                        task.duration_seconds = 0.0
                        task.finished_offset = time.monotonic() - started_mono
                        task.finished_at = utc_now()
                        report_failure(task)
                update_manifest("running", None, None, False)
                break
            time.sleep(0.02)

        # Final evidence: re-read every passing gate log (and UI cleanup lease)
        # and require the exact same SHA-256/size recorded at completion.
        changed = False
        for task in tasks:
            if task.status not in TERMINAL_STATUSES:
                task.status = "failed"
                add_reason(task, "gate did not reach a terminal state")
                evidence_failures.append(
                    {"gate": task.spec.name, "reason": "non-terminal gate state"}
                )
                changed = True
                report_failure(task)
                continue
            if task.log.sha256 is not None:
                final_log = inspect_log(task.log_path)
                task.log_final_verified = bool(
                    final_log.ok
                    and final_log.bytes == task.log.bytes
                    and final_log.sha256 == task.log.sha256
                )
                if not task.log_final_verified:
                    reason = (
                        "gate log missing or changed after completion: "
                        f"{final_log.error or 'SHA-256/size changed'}"
                    )
                    evidence_failures.append(
                        {"gate": task.spec.name, "reason": reason}
                    )
                    add_reason(task, reason)
                    if task.status == "passed":
                        task.status = "failed"
                        changed = True
                        report_failure(task)
            elif task.status == "passed":
                reason = "passing gate has no recorded log evidence"
                evidence_failures.append({"gate": task.spec.name, "reason": reason})
                add_reason(task, reason)
                task.status = "failed"
                changed = True
                report_failure(task)
            if task.spec.name == "ui-test" and task.launched:
                final_lease = inspect_ui_lease(ui_lease_file, run_id)
                stored = task.ui_lease or {}
                consistent = bool(
                    final_lease["valid"]
                    and final_lease.get("sha256") == stored.get("sha256")
                    and final_lease.get("bytes") == stored.get("bytes")
                )
                if not consistent:
                    reason = "UI cleanup lease changed or became invalid at final verdict"
                    evidence_failures.append(
                        {"gate": task.spec.name, "reason": reason}
                    )
                    add_reason(task, reason)
                    if task.status == "passed":
                        task.status = "failed"
                        changed = True
                        report_failure(task)
        if changed:
            update_manifest("running", None, None, False)
        all_passed = all(task.status == "passed" for task in tasks)
        final_exit = 0 if all_passed else 1
        final_status = "passed" if all_passed else "failed"
        update_manifest(final_status, final_exit, None, True)
        print_timings(tasks, started_mono, str(cache["run_class"]), out)
        if manifest_failed:
            write_text(
                err,
                f"ERROR: verification manifest write failed; failing closed "
                f"({manifest_path})\n",
            )
            return 2
        write_text(out, "\n")
        if final_exit == 0:
            write_text(out, "OK -- all selected gates passed.\n")
            return 0
        write_text(err, "Verification failed.\n")
        return 1
    except BaseException as error:
        now = time.monotonic()
        for task in list(running):
            if task.pgid is not None:
                ok, signal_error = signal_group(task.pgid, signal.SIGTERM)
                if not ok and signal_error:
                    task.cleanup_errors.append(signal_error)
        deadline = now + min(options.cancel_grace, 5.0)
        while running and time.monotonic() < deadline:
            reap_leaders()
            check_running(time.monotonic())
            time.sleep(0.02)
        for task in list(running):
            if task.pgid is not None:
                ok, signal_error = signal_group(task.pgid, signal.SIGKILL)
                if not ok and signal_error:
                    task.cleanup_errors.append(signal_error)
        kill_deadline = time.monotonic() + kill_wait_seconds
        while running and time.monotonic() < kill_deadline:
            reap_leaders()
            check_running(time.monotonic())
            time.sleep(0.02)
        for task in list(running):
            reason = f"scheduler error cleanup unconfirmed: {error}"
            record_cleanup_failure(task, "scheduler-error", reason)
            running.remove(task)
            finalize_task(task, "failed", f"scheduler error: {error}")
        now = time.monotonic()
        for task in tasks:
            if task.status == "pending":
                task.status = "cancelled"
                task.duration_seconds = 0.0
                task.finished_offset = now - started_mono
                task.finished_at = utc_now()
                task.failure_reason = f"scheduler error: {error}"
        try:
            update_manifest("failed", 2, None, True)
        except Exception:
            pass
        if isinstance(error, KeyboardInterrupt):
            write_text(err, "Verification interrupted.\n")
            return 130
        write_text(err, f"ERROR: verification scheduler failed: {error}\n")
        return 2


def main(argv: Optional[Sequence[str]] = None) -> int:
    try:
        options, cancel_state = parse_cli(argv)
    except SystemExit as error:
        code = error.code
        return int(code) if isinstance(code, int) else 2
    except (ValueError, argparse.ArgumentTypeError) as error:
        write_text(sys.stderr, f"ERROR: {error}\n")
        return 2
    policy = build_default_policy()
    return run_schedule(options, policy, cancel_state=cancel_state)


if __name__ == "__main__":
    raise SystemExit(main())
