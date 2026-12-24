#!/usr/bin/env python3
"""Resource-limited dependency scheduler for scripts/verify.sh (ADR-008).

scripts/verify.sh owns flag parsing, change scoping and the release-gate UI
selector guards. This module executes the selected standalone gate scripts,
captures each gate's output in its own log, enforces resource and lock
constraints, records monotonic timings and atomically maintains an ignored
machine-readable manifest.

The scheduler is deliberately fail-closed: a missing script, missing log,
unclean child process group, signal exit or unwritable manifest can never be
reported as a passing gate.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Sequence, TextIO, Tuple

SCHEMA = "mariner.verify.gate-manifest"
SCHEMA_VERSION = 1
MANIFEST_NAME = "manifest.json"
DEFAULT_PROGRESS_INTERVAL = 30.0
DEFAULT_CANCEL_GRACE = 15.0
SINGLE_SIGTERM_REAP_SECONDS = 5.0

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

TERMINAL_STATUSES = ("passed", "failed", "blocked", "cancelled")


@dataclass(frozen=True)
class GateSpec:
    """Static scheduling contract for one standalone gate script."""

    name: str
    # Lower priority starts earlier in parallel mode; selection order breaks ties.
    priority: int
    cpu: int
    memory_mb: int
    locks: Tuple[str, ...] = ()
    exclusive: bool = False
    depends_on: Tuple[str, ...] = ()
    cache_paths: Tuple[str, ...] = ()


# Conservative initial weights, recorded in the manifest alongside measured
# wait4 rusage so they can be recalibrated from real runs. Correctness
# constraints (locks and the exclusive project-drift gate) do not depend on
# these estimates.
DEFAULT_GATE_SPECS: Tuple[GateSpec, ...] = (
    GateSpec(
        name="project-drift",
        priority=0,
        cpu=1,
        memory_mb=256,
        exclusive=True,
    ),
    GateSpec(
        name="ui-test",
        priority=10,
        cpu=3,
        memory_mb=6144,
        cache_paths=(".build/DerivedDataUI",),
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
        cache_paths=("Packages/MarinerKit/.build",),
    ),
    GateSpec(
        name="coverage",
        priority=31,
        cpu=2,
        memory_mb=2560,
        locks=("kit_swiftpm",),
        cache_paths=("Packages/MarinerKit/.build",),
    ),
    GateSpec(
        name="ios-build",
        priority=40,
        cpu=3,
        memory_mb=4096,
        cache_paths=(".build/DerivedData",),
    ),
    GateSpec(
        name="ios-test",
        priority=41,
        cpu=3,
        memory_mb=5120,
        cache_paths=(".build/DerivedDataTests",),
    ),
    GateSpec(
        name="release-build",
        priority=42,
        cpu=3,
        memory_mb=4096,
        cache_paths=(".build/DerivedDataRelease",),
    ),
    GateSpec(
        name="macos-build",
        priority=43,
        cpu=3,
        memory_mb=3072,
        cache_paths=(".build/DerivedDataMac",),
    ),
    GateSpec(
        name="macos-test",
        priority=44,
        cpu=3,
        memory_mb=4096,
    ),
)


@dataclass(frozen=True)
class Policy:
    cpu_capacity: int
    memory_capacity_mb: int
    specs: Tuple[GateSpec, ...] = DEFAULT_GATE_SPECS
    max_jobs: Optional[int] = None
    hardware: Dict[str, object] = field(default_factory=dict)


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
class Task:
    spec: GateSpec
    index: int
    script: str
    log_path: Path
    status: str = "pending"
    process: Optional[subprocess.Popen] = None
    log_handle: Optional[object] = None
    pid: Optional[int] = None
    pgid: Optional[int] = None
    started_offset: Optional[float] = None
    finished_offset: Optional[float] = None
    duration_seconds: Optional[float] = None
    queue_wait_seconds: Optional[float] = None
    started_at: Optional[str] = None
    finished_at: Optional[str] = None
    exit_code: Optional[int] = None
    signal_number: Optional[int] = None
    return_code: Optional[int] = None
    rusage: Optional[Dict[str, object]] = None
    failure_reason: Optional[str] = None
    blocked_by: List[str] = field(default_factory=list)
    leftover_cleaned: bool = False
    log_missing: bool = False
    log_bytes: Optional[int] = None
    preflight_failed: bool = False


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


def resolve_cache_paths(
    spec: GateSpec, root: Path, environment: Dict[str, str]
) -> List[Path]:
    if spec.name == "ui-test" and environment.get("MARINER_UI_DERIVED_DATA"):
        candidate = Path(environment["MARINER_UI_DERIVED_DATA"]).expanduser()
        if not candidate.is_absolute():
            candidate = root / candidate
        return [candidate]
    if spec.name == "macos-test":
        if environment.get("GITHUB_ACTIONS", "").strip().lower() in (
            "1",
            "true",
            "yes",
        ):
            return [root / ".build/DerivedDataMacTests"]
        digest = hashlib.sha256(str(root).encode("utf-8")).hexdigest()[:16]
        return [
            Path.home()
            / "Library/Developer/Xcode/DerivedData"
            / f"MarinerMacTests-{digest}"
        ]
    paths: List[Path] = []
    for raw in spec.cache_paths:
        candidate = Path(raw).expanduser()
        if not candidate.is_absolute():
            candidate = root / candidate
        paths.append(candidate)
    return paths


def cache_snapshot(
    tasks: Sequence[Task], root: Path, environment: Dict[str, str]
) -> Dict[str, object]:
    gates: Dict[str, object] = {}
    classifications: List[str] = []
    for task in tasks:
        spec = task.spec
        paths = resolve_cache_paths(spec, root, environment)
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
            "or cache paths; kit-test and coverage share the SwiftPM build "
            "directory and cache presence does not prove incremental reuse. "
            "Record controlled cold benchmarks separately from warm runs."
        ),
    }


def usage_error(stream: TextIO, message: str) -> int:
    stream.write(f"ERROR: {message}\n")
    stream.flush()
    return 2


def truncate_file(path: Path) -> Optional[str]:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "wb"):
            pass
        return None
    except OSError as error:
        return str(error)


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


def process_group_alive(pgid: int) -> bool:
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def signal_process_group(pgid: int, signum: int) -> None:
    try:
        os.killpg(pgid, signum)
    except (ProcessLookupError, PermissionError):
        pass


def rusage_to_dict(rusage: object) -> Dict[str, object]:
    max_rss = int(getattr(rusage, "ru_maxrss", 0))
    # Darwin reports ru_maxrss in bytes; Linux reports kilobytes.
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
    if spec.exclusive and running_specs:
        return False
    if any(other.exclusive for other in running_specs):
        return False
    # Duplicate selections of one gate must never race the same log or state.
    if any(other.name == spec.name for other in running_specs):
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
    # An otherwise idle scheduler may always run one ready gate even on a host
    # whose resource capacity is smaller than that gate's estimate. This
    # prevents a host-profile mismatch from deadlocking verification.
    return True


def read_log_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def write_text(stream: TextIO, text: str) -> None:
    stream.write(text)
    stream.flush()


def format_seconds(value: Optional[float]) -> str:
    if value is None:
        return "-"
    return f"{value:.3f}s"


def format_progress(
    tasks: Sequence[Task], now: float, run_started: float
) -> str:
    counts: Dict[str, int] = {}
    for task in tasks:
        counts[task.status] = counts.get(task.status, 0) + 1
    running_parts = []
    for task in tasks:
        if task.status == "running" and task.started_offset is not None:
            elapsed = max(0.0, now - (run_started + task.started_offset))
            running_parts.append(f"{task.spec.name} {elapsed:.1f}s")
    done = sum(
        count for status, count in counts.items() if status in TERMINAL_STATUSES
    )
    waiting = counts.get("pending", 0)
    running_text = ", ".join(running_parts) if running_parts else "none"
    return (
        f"[{now - run_started:6.1f}s] progress: {done}/{len(tasks)} done "
        f"({counts.get('passed', 0)} pass, {counts.get('failed', 0)} fail, "
        f"{counts.get('blocked', 0)} blocked, "
        f"{counts.get('cancelled', 0)} cancelled); "
        f"running: {running_text}; waiting: {waiting}"
    )


def write_manifest(
    *,
    path: Path,
    options: RunOptions,
    policy: Policy,
    tasks: Sequence[Task],
    run_id: str,
    run_started_mono: float,
    run_started_at: str,
    cache: Dict[str, object],
    status: str,
    exit_code: Optional[int],
    interrupted_signal: Optional[int],
    effective_jobs: Optional[int],
    mode: str,
    peak_running: int,
    notes: Sequence[str],
    final: bool,
) -> None:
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
                "log_missing": task.log_missing,
                "log_bytes": task.log_bytes,
                "resources": {
                    "cpu": task.spec.cpu,
                    "memory_mb": task.spec.memory_mb,
                },
                "locks": list(task.spec.locks),
                "exclusive": task.spec.exclusive,
                "depends_on": list(task.spec.depends_on),
                "priority": task.spec.priority,
                "rusage": task.rusage,
                "failure_reason": task.failure_reason,
                "blocked_by": task.blocked_by,
                "leftover_processes_cleaned": task.leftover_cleaned,
                "cache": cache["gates"].get(task.spec.name),
            }
        )
    wall = max(0.0, now_mono - run_started_mono)
    manifest: Dict[str, object] = {
        "schema": SCHEMA,
        "schema_version": SCHEMA_VERSION,
        "run_id": run_id,
        "status": status,
        "exit_code": exit_code,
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
            "changed_paths": list(options.changed_paths),
        },
        "selection": {
            "order": [task.spec.name for task in tasks],
            "count": len(tasks),
        },
        "concurrency": {
            "mode": mode,
            "max_jobs": effective_jobs,
            "cpu_capacity": policy.cpu_capacity,
            "memory_capacity_mb": policy.memory_capacity_mb,
            "peak_running_gates": peak_running,
        },
        "resource_policy": {
            "cpu_unit": "vCPU share",
            "memory_unit": "MiB",
            "gates": {
                spec.name: {
                    "priority": spec.priority,
                    "cpu": spec.cpu,
                    "memory_mb": spec.memory_mb,
                    "locks": list(spec.locks),
                    "exclusive": spec.exclusive,
                    "depends_on": list(spec.depends_on),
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
        "notes": list(notes)
        + [
            "wall_clock_seconds is monotonic elapsed time for the whole scheduler run; "
            "sum_gate_seconds is the sum of measured monotonic gate durations "
            "(overlapping gates make the sum exceed wall time).",
            "Resource caps are host-derived with initial per-gate estimates; "
            "per-gate wait4 rusage is recorded so weights can be calibrated from "
            "measured runs.",
            "project-drift regenerates Mariner.xcodeproj in place and is scheduled "
            "exclusively against every other gate.",
            "kit-test and coverage share Packages/MarinerKit/.build and serialize "
            "on the kit_swiftpm lock.",
            "xcodebuild gates assume distinct DerivedData paths and each gate owns "
            "and deletes only its disposable simulator; shared DerivedData or build "
            "artifacts require an explicit scheduler lock or depends_on edge.",
            "Gate process groups are owned by the scheduler and terminated with "
            "SIGTERM then SIGKILL after the cancellation grace; shell EXIT traps "
            "can delete owned simulators and temporary artifacts, and leftover "
            "processes after a normal exit fail the gate closed.",
        ],
    }
    atomic_write_json(path, manifest)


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
    environment = dict(os.environ if environment is None else environment)
    started_mono = time.monotonic()
    started_at = utc_now()

    if not options.gates:
        return usage_error(err, "no gates selected for scheduling")
    specs = spec_map(policy)
    for gate in options.gates:
        if gate not in specs:
            return usage_error(
                err,
                "unknown gate "
                f"'{gate}'; valid gates: {' '.join(spec.name for spec in policy.specs)}",
            )

    effective_jobs: Optional[int]
    if options.serial:
        effective_jobs = 1
    else:
        effective_jobs = options.jobs if options.jobs is not None else policy.max_jobs
    if effective_jobs is not None and effective_jobs < 1:
        return usage_error(err, "--jobs must be a positive integer")
    mode = "serial" if effective_jobs == 1 else "parallel"

    root = options.root.resolve()
    logs = options.logs if options.logs.is_absolute() else root / options.logs
    manifest_path = (
        options.manifest_path
        if options.manifest_path is not None
        else logs / MANIFEST_NAME
    )
    if not manifest_path.is_absolute():
        manifest_path = root / manifest_path

    try:
        logs.mkdir(parents=True, exist_ok=True)
        if manifest_path.exists():
            manifest_path.unlink()
    except OSError as error:
        return usage_error(
            err, f"cannot initialize log/manifest directory {logs}: {error}"
        )

    tasks: List[Task] = []
    for index, gate in enumerate(options.gates):
        spec = specs[gate]
        tasks.append(
            Task(
                spec=spec,
                index=index,
                script=f"scripts/verify/{gate}.sh",
                log_path=logs / f"{gate}.log",
            )
        )
    cache = cache_snapshot(tasks, root, environment)
    run_id = uuid.uuid4().hex
    notes: List[str] = []
    if mode == "serial":
        notes.append(
            "Sequential mode preserves the selected gate order and never overlaps gates."
        )
    else:
        notes.append(
            "Parallel mode prioritizes ui-test on the critical path after the "
            "short exclusive project-drift gate, then fills bounded resource slots."
        )

    # Truncate every selected log before anything runs so stale evidence from a
    # previous run can never survive a cancelled or not-started gate.
    for task in tasks:
        error = truncate_file(task.log_path)
        if error is not None:
            task.status = "failed"
            task.preflight_failed = True
            task.failure_reason = f"cannot prepare gate log: {error}"
            task.duration_seconds = 0.0
            task.finished_offset = 0.0
            task.finished_at = utc_now()

    running: List[Task] = []
    peak_running = 0
    manifest_failed = False
    progress_interval = options.progress_interval
    next_progress = started_mono + progress_interval if progress_interval > 0 else None
    cancel_started: Optional[float] = None
    cancel_phase = "none"
    cancelled_by_signal: Optional[int] = None

    def snapshot(
        status: str,
        exit_code: Optional[int],
        interrupted_signal: Optional[int],
        final: bool,
        extra_notes: Sequence[str] = (),
    ) -> None:
        write_manifest(
            path=manifest_path,
            options=options,
            policy=policy,
            tasks=tasks,
            run_id=run_id,
            run_started_mono=started_mono,
            run_started_at=started_at,
            cache=cache,
            status=status,
            exit_code=exit_code,
            interrupted_signal=interrupted_signal,
            effective_jobs=effective_jobs,
            mode=mode,
            peak_running=peak_running,
            notes=notes + list(extra_notes),
            final=final,
        )

    def update_manifest(
        status: str,
        exit_code: Optional[int],
        interrupted_signal: Optional[int],
        final: bool,
        extra_notes: Sequence[str] = (),
    ) -> None:
        nonlocal manifest_failed
        try:
            snapshot(status, exit_code, interrupted_signal, final, extra_notes)
        except (OSError, ValueError, TypeError) as error:
            manifest_failed = True
            write_text(
                err, f"ERROR: cannot write manifest {manifest_path}: {error}\n"
            )

    try:
        snapshot("running", None, None, False)
    except (OSError, ValueError, TypeError) as error:
        return usage_error(err, f"cannot write manifest {manifest_path}: {error}")

    def finish_task(task: Task, status: str, reason: Optional[str] = None) -> None:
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
        if reason is not None:
            if task.failure_reason and reason not in task.failure_reason:
                task.failure_reason = f"{task.failure_reason}; {reason}"
            elif not task.failure_reason:
                task.failure_reason = reason
        task.log_missing = not task.log_path.is_file()
        if task.log_missing:
            missing_reason = "gate log missing after gate finished"
            if task.failure_reason and missing_reason not in task.failure_reason:
                task.failure_reason = f"{task.failure_reason}; {missing_reason}"
            elif not task.failure_reason:
                task.failure_reason = missing_reason
            if task.status == "passed":
                task.status = "failed"
        else:
            try:
                task.log_bytes = task.log_path.stat().st_size
            except OSError:
                task.log_bytes = None

    def report_failure(task: Task) -> None:
        if task.blocked_by:
            write_text(
                err,
                f"FAIL  {task.spec.name} "
                f"(blocked by {', '.join(task.blocked_by)}; log: {task.log_path})\n",
            )
        elif task.preflight_failed:
            write_text(
                err,
                f"FAIL  {task.spec.name} "
                f"(log unavailable: {task.failure_reason})\n",
            )
        else:
            write_text(err, f"FAIL  {task.spec.name} (log: {task.log_path})\n")
        if task.log_path.is_file():
            text = read_log_text(task.log_path)
            if text:
                write_text(err, text if text.endswith("\n") else text + "\n")

    def terminate_gate_group(pgid: int, grace: float) -> None:
        signal_process_group(pgid, signal.SIGTERM)
        deadline = time.monotonic() + max(0.0, grace)
        while process_group_alive(pgid) and time.monotonic() < deadline:
            time.sleep(0.02)
        if process_group_alive(pgid):
            signal_process_group(pgid, signal.SIGKILL)
            kill_deadline = time.monotonic() + SINGLE_SIGTERM_REAP_SECONDS
            while process_group_alive(pgid) and time.monotonic() < kill_deadline:
                time.sleep(0.02)

    def spawn_failure(task: Task, reason: str, write_to_log: bool = False) -> bool:
        task.started_offset = time.monotonic() - started_mono
        task.queue_wait_seconds = task.started_offset
        task.started_at = utc_now()
        if write_to_log:
            try:
                task.log_path.write_text(reason + "\n", encoding="utf-8")
            except OSError:
                pass
        finish_task(task, "failed", reason)
        report_failure(task)
        return False

    def spawn_task(task: Task) -> bool:
        script_path = root / task.script
        if not script_path.is_file():
            return spawn_failure(
                task,
                f"missing gate script: {task.script}",
                write_to_log=True,
            )
        try:
            log_handle = open(task.log_path, "wb")
        except OSError as error:
            return spawn_failure(task, f"cannot open gate log: {error}")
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
                env=gate_env(environment, task.spec.name),
                stdin=subprocess.DEVNULL,
                stdout=log_handle,
                stderr=subprocess.STDOUT,
                start_new_session=True,
                close_fds=True,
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
        running.append(task)
        return True

    def reap_running(cancelling: bool) -> int:
        completed_count = 0
        for task in list(running):
            if task.process is None or task.pid is None:
                running.remove(task)
                continue
            try:
                pid, raw_status, usage = os.wait4(task.pid, os.WNOHANG)
            except InterruptedError:
                continue
            except ChildProcessError:
                running.remove(task)
                completed_count += 1
                if task.process is not None:
                    task.process.returncode = 1
                finish_task(task, "failed", "could not collect child exit status")
                report_failure(task)
                continue
            if pid == 0:
                continue
            exit_code, signum, return_code = decode_wait_status(raw_status)
            task.exit_code = exit_code
            task.signal_number = signum
            task.return_code = return_code
            task.rusage = rusage_to_dict(usage) if usage is not None else None
            if task.process is not None:
                task.process.returncode = return_code
            running.remove(task)
            completed_count += 1
            leftover = False
            if task.pgid is not None and process_group_alive(task.pgid):
                leftover = True
                deadline = time.monotonic() + 0.05
                while (
                    process_group_alive(task.pgid)
                    and time.monotonic() < deadline
                ):
                    time.sleep(0.01)
            if leftover and task.pgid is not None:
                terminate_gate_group(task.pgid, min(2.0, options.cancel_grace))
                task.leftover_cleaned = True
            if cancelling:
                reason = "verification interrupted"
                if task.failure_reason:
                    reason = f"{task.failure_reason}; {reason}"
                finish_task(task, "cancelled", reason)
                write_text(
                    err, f"CANCELLED {task.spec.name} (log: {task.log_path})\n"
                )
            elif return_code == 0 and not leftover:
                finish_task(task, "passed")
                if task.status == "passed":
                    write_text(out, f"PASS  {task.spec.name}\n")
                else:
                    report_failure(task)
            else:
                reasons = []
                if return_code != 0:
                    if task.signal_number is not None:
                        reasons.append(
                            f"gate terminated by {signal_name(task.signal_number)}"
                        )
                    else:
                        reasons.append(
                            f"gate exited with status {task.return_code}"
                        )
                if leftover and task.leftover_cleaned:
                    reasons.append(
                        "gate left processes in its process group after exit; cleaned up"
                    )
                finish_task(task, "failed", "; ".join(reasons) or "gate failed")
                report_failure(task)
        return completed_count

    def poll_cancel(cancel_signal: int) -> None:
        nonlocal cancel_started, cancel_phase, cancelled_by_signal
        cancelled_by_signal = cancel_signal
        cancel_started = time.monotonic()
        cancel_phase = "terminating"
        for task in running:
            if task.pgid is not None:
                signal_process_group(task.pgid, signal.SIGTERM)

    try:
        for task in tasks:
            if task.preflight_failed:
                report_failure(task)
        update_manifest("running", None, None, False)

        while True:
            cancelling = cancel_phase in ("terminating", "escalated")
            completed = reap_running(cancelling=cancelling)
            if completed:
                update_manifest("running", None, None, False)

            if cancel_state.signal_number is not None and cancel_phase == "none":
                poll_cancel(cancel_state.signal_number)
                if not running:
                    cancel_phase = "drained"
            elif (
                cancel_phase == "terminating"
                and cancel_state.requests >= 2
            ):
                for task in running:
                    if task.pgid is not None:
                        signal_process_group(task.pgid, signal.SIGKILL)
                cancel_phase = "escalated"

            if cancel_phase == "terminating":
                if not running:
                    cancel_phase = "drained"
                else:
                    elapsed = time.monotonic() - (cancel_started or 0.0)
                    if elapsed >= max(0.0, options.cancel_grace):
                        for task in running:
                            if task.pgid is not None:
                                signal_process_group(task.pgid, signal.SIGKILL)
                        cancel_phase = "escalated"
                    else:
                        if (
                            next_progress is not None
                            and time.monotonic() >= next_progress
                        ):
                            write_text(
                                out,
                                format_progress(tasks, time.monotonic(), started_mono)
                                + "\n",
                            )
                            next_progress = time.monotonic() + progress_interval
                        time.sleep(
                            min(
                                0.05,
                                max(0.0, options.cancel_grace - elapsed),
                            )
                        )
                        continue

            if cancel_phase == "escalated":
                reap_running(cancelling=True)
                if not running:
                    cancel_phase = "drained"
                else:
                    elapsed = time.monotonic() - (cancel_started or 0.0)
                    if elapsed > options.cancel_grace + SINGLE_SIGTERM_REAP_SECONDS:
                        for task in list(running):
                            task.failure_reason = (
                                "child did not exit after SIGKILL; status not collected"
                            )
                            task.exit_code = None
                            task.return_code = None
                            if task.process is not None:
                                task.process.returncode = -9
                            running.remove(task)
                            finish_task(task, "cancelled", task.failure_reason)
                        cancel_phase = "drained"
                    else:
                        time.sleep(0.02)
                        continue

            if cancel_phase == "drained":
                now = time.monotonic()
                for task in tasks:
                    if task.status == "pending":
                        task.status = "cancelled"
                        task.started_offset = None
                        task.queue_wait_seconds = None
                        task.duration_seconds = 0.0
                        task.finished_offset = now - started_mono
                        task.finished_at = utc_now()
                        task.failure_reason = (
                            "verification interrupted before gate started"
                        )
                        write_text(
                            err, f"CANCELLED {task.spec.name} (not started)\n"
                        )
                for task in list(running):
                    task.status = "cancelled"
                    running.remove(task)
                exit_code = 128 + (cancelled_by_signal or signal.SIGTERM)
                update_manifest(
                    "interrupted", exit_code, cancelled_by_signal, True
                )
                write_text(
                    err,
                    f"Verification interrupted by {signal_name(cancelled_by_signal)}.\n",
                )
                print_timings(tasks, started_mono, str(cache["run_class"]), out)
                if manifest_failed:
                    return 2
                return exit_code

            if cancel_phase == "none":
                now = time.monotonic()
                if next_progress is not None and now >= next_progress:
                    write_text(
                        out, format_progress(tasks, now, started_mono) + "\n"
                    )
                    next_progress = now + progress_interval

                # Mark blocked tasks once a dependency terminated without passing.
                status_by_name: Dict[str, List[str]] = {}
                for item in tasks:
                    status_by_name.setdefault(item.spec.name, []).append(item.status)
                changed = False
                for task in tasks:
                    if task.status != "pending":
                        continue
                    for dependency in task.spec.depends_on:
                        dep_statuses = status_by_name.get(dependency, [])
                        if dep_statuses and all(
                            status in ("failed", "blocked", "cancelled")
                            for status in dep_statuses
                        ):
                            task.status = "blocked"
                            task.blocked_by = [dependency]
                            task.failure_reason = f"dependency failed: {dependency}"
                            task.duration_seconds = 0.0
                            task.finished_offset = time.monotonic() - started_mono
                            task.finished_at = utc_now()
                            changed = True
                            report_failure(task)
                            break
                if changed:
                    update_manifest("running", None, None, False)

                pending = [task for task in tasks if task.status == "pending"]

                def ready(task: Task) -> bool:
                    for dep in task.spec.depends_on:
                        dep_tasks = [
                            item for item in tasks if item.spec.name == dep
                        ]
                        if not dep_tasks or any(
                            item.status != "passed" for item in dep_tasks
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
                if ready_pending:
                    exclusive_pending = [
                        task for task in ready_pending if task.spec.exclusive
                    ]
                    if exclusive_pending:
                        candidate = exclusive_pending[0]
                        if can_start(
                            candidate, running, policy, effective_jobs
                        ):
                            if spawn_task(candidate):
                                started_any = True
                            else:
                                update_manifest("running", None, None, False)
                        # While an exclusive gate waits for running gates to
                        # drain, start nothing new so the tree drains safely.
                    else:
                        for candidate in ready_pending:
                            if can_start(
                                candidate, running, policy, effective_jobs
                            ):
                                if spawn_task(candidate):
                                    started_any = True
                                    peak_running = max(
                                        peak_running, len(running)
                                    )
                                    if (
                                        effective_jobs is not None
                                        and len(running) >= effective_jobs
                                    ):
                                        break
                                else:
                                    update_manifest("running", None, None, False)
                if started_any:
                    peak_running = max(peak_running, len(running))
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
                            task.status = "blocked"
                            task.failure_reason = "no runnable dependency path"
                            task.blocked_by = list(task.spec.depends_on)
                            task.duration_seconds = 0.0
                            task.finished_offset = time.monotonic() - started_mono
                            task.finished_at = utc_now()
                            report_failure(task)
                    update_manifest("running", None, None, False)
                    break

            time.sleep(0.02)

        # Re-check final evidence: another gate must not be able to delete a
        # passing gate's log after that gate finished and still leave a green run.
        final_evidence_changed = False
        for task in tasks:
            if task.status not in TERMINAL_STATUSES:
                task.status = "failed"
                task.failure_reason = "gate did not reach a terminal state"
                task.log_missing = not task.log_path.is_file()
                final_evidence_changed = True
                report_failure(task)
            elif task.status == "passed" and not task.log_path.is_file():
                task.status = "failed"
                task.log_missing = True
                missing_reason = "gate log missing at final evidence check"
                if task.failure_reason:
                    task.failure_reason = f"{task.failure_reason}; {missing_reason}"
                else:
                    task.failure_reason = missing_reason
                final_evidence_changed = True
                report_failure(task)
        if final_evidence_changed:
            update_manifest("running", None, None, False)
        all_passed = all(task.status == "passed" for task in tasks)
        final_status = "passed" if all_passed else "failed"
        final_exit = 0 if all_passed else 1
        update_manifest(final_status, final_exit, None, True)
        print_timings(tasks, started_mono, str(cache["run_class"]), out)
        if manifest_failed:
            write_text(
                err,
                f"ERROR: verification manifest could not be written: {manifest_path}\n",
            )
            return 2
        write_text(out, "\n")
        if final_exit == 0:
            write_text(out, "OK -- all selected gates passed.\n")
            return 0
        write_text(err, "Verification failed.\n")
        return 1
    except BaseException as error:
        for task in list(running):
            if task.pgid is not None:
                signal_process_group(task.pgid, signal.SIGTERM)
        deadline = time.monotonic() + max(0.5, options.cancel_grace)
        while running and time.monotonic() < deadline:
            reap_running(cancelling=True)
            time.sleep(0.02)
        for task in list(running):
            if task.pgid is not None:
                signal_process_group(task.pgid, signal.SIGKILL)
        for task in list(running):
            try:
                if task.process is not None:
                    task.process.wait(timeout=2)
            except Exception:
                pass
            finish_task(task, "failed", f"scheduler error: {error}")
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


def gate_env(environment: Dict[str, str], gate: str) -> Dict[str, str]:
    result = dict(environment)
    result["MARINER_VERIFY_GATE"] = gate
    return result


def math_isfinite_positive(value: float) -> bool:
    try:
        return value > 0 and value != float("inf") and value == value
    except (TypeError, ValueError):
        return False


def parse_cli(argv: Optional[Sequence[str]] = None) -> Tuple[RunOptions, CancelState]:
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
    parser.add_argument("--jobs", type=int, default=None)
    parser.add_argument(
        "--progress-interval",
        type=float,
        default=float(
            os.environ.get(
                "MARINER_VERIFY_PROGRESS_INTERVAL",
                str(DEFAULT_PROGRESS_INTERVAL),
            )
        ),
    )
    parser.add_argument(
        "--cancel-grace",
        type=float,
        default=float(
            os.environ.get(
                "MARINER_VERIFY_CANCEL_GRACE", str(DEFAULT_CANCEL_GRACE)
            )
        ),
    )
    parser.add_argument("gates", nargs="+")
    args = parser.parse_args(argv)
    if args.jobs is not None and args.jobs < 1:
        parser.error("--jobs must be a positive integer")
    if not math_isfinite_positive(args.progress_interval):
        parser.error("--progress-interval must be a positive number")
    if not math_isfinite_positive(args.cancel_grace):
        parser.error("--cancel-grace must be a positive number")
    changed_raw = os.environ.get("MARINER_VERIFY_CHANGED", "")
    changed_paths = tuple(line for line in changed_raw.splitlines() if line)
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
        progress_interval=args.progress_interval,
        cancel_grace=args.cancel_grace,
        changed_paths=changed_paths,
    )
    cancel_state = CancelState()
    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, cancel_state.request)
    return options, cancel_state


def main(argv: Optional[Sequence[str]] = None) -> int:
    try:
        options, cancel_state = parse_cli(argv)
    except SystemExit as error:
        code = error.code
        return int(code) if isinstance(code, int) else 2
    except ValueError as error:
        write_text(sys.stderr, f"ERROR: {error}\n")
        return 2
    policy = build_default_policy()
    return run_schedule(options, policy, cancel_state=cancel_state)


if __name__ == "__main__":
    raise SystemExit(main())
