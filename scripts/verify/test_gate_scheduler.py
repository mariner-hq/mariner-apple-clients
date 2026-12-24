"""Deterministic dry-mock regression tests for the gate scheduler."""

import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify"
sys.path.insert(0, str(VERIFY))

import gate_scheduler  # noqa: E402


EVENT_HELPER = """import sys
import time
from pathlib import Path

path = Path(".build/test-events.log")
path.parent.mkdir(parents=True, exist_ok=True)
with path.open("a", encoding="utf-8") as handle:
    handle.write(f"{time.time():.6f} {sys.argv[1]} {sys.argv[2]}\\n")
"""


def clean_environment(**values):
    env = dict(os.environ)
    for key in list(env):
        if key.startswith("MARINER_") or key in (
            "CI",
            "GITHUB_ACTIONS",
            "STUB_SLEEP",
        ):
            env.pop(key, None)
    env.update(values)
    return env


def write_executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def write_event_helper(root):
    path = root / "event.py"
    path.write_text(EVENT_HELPER, encoding="utf-8")


def stub_gate_source(
    name,
    *,
    sleep=0.0,
    exit_code=0,
    events=False,
    echo=True,
    extra="",
):
    lines = ["#!/usr/bin/env bash", "set -euo pipefail", 'mkdir -p .build']
    if events:
        lines.append(f'python3 -B event.py "{name}" start')
    if echo:
        lines.append(f'echo "log:{name}:start"')
    if sleep:
        lines.append(f"sleep {sleep}")
    if extra:
        lines.append(extra)
    if echo:
        lines.append(f'echo "log:{name}:end"')
    if events:
        lines.append(f'python3 -B event.py "{name}" end')
    lines.append(f"exit {exit_code}")
    return "\n".join(lines) + "\n"


def write_gate(root, name, **kwargs):
    path = root / "scripts/verify" / f"{name}.sh"
    write_executable(path, stub_gate_source(name, **kwargs))
    return path


def write_all_gates(root, **kwargs):
    for name in gate_scheduler.GATE_NAMES:
        write_gate(root, name, **kwargs)


def parse_events(root):
    path = root / ".build/test-events.log"
    if not path.exists():
        return []
    entries = []
    for line in path.read_text(encoding="utf-8").splitlines():
        stamp, gate, phase = line.split()
        entries.append((float(stamp), gate, phase))
    return entries


def intervals_from_events(events):
    starts = {}
    intervals = []
    for stamp, gate, phase in sorted(events):
        if phase == "start":
            starts[gate] = stamp
        elif phase == "end" and gate in starts:
            intervals.append((gate, starts[gate], stamp))
    return intervals


def max_overlap(events):
    points = []
    for _stamp, gate, phase in events:
        points.append((_stamp, 1 if phase == "start" else -1, gate))
    points.sort(key=lambda item: (item[0], item[1]))
    current = 0
    maximum = 0
    for _stamp, delta, _gate in points:
        current += delta
        maximum = max(maximum, current)
    return maximum


def wait_until(predicate, timeout=5.0, interval=0.02):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(interval)
    return predicate()


def process_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    state = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(pid)],
        capture_output=True,
        text=True,
    )
    status = state.stdout.strip()
    return bool(status) and not status.startswith("Z")


def read_manifest(root):
    return json.loads(
        (root / ".build/verify-logs/manifest.json").read_text(encoding="utf-8")
    )


def manifest_gate(root, name):
    for gate in read_manifest(root)["gates"]:
        if gate["name"] == name:
            return gate
    raise AssertionError(f"gate {name} missing from manifest")


def run_scheduler(root, gates, arguments=(), environment=None):
    env = clean_environment()
    if environment:
        env.update(environment)
    command = [
        "python3",
        "-B",
        "scripts/verify/gate_scheduler.py",
        "--root",
        str(root),
        "--logs",
        str(root / ".build/verify-logs"),
        "--base",
        "HEAD",
        *arguments,
        "--",
        *gates,
    ]
    return subprocess.run(
        command,
        cwd=root,
        env=env,
        capture_output=True,
        text=True,
    )


class PolicyUnitTests(unittest.TestCase):
    def test_default_gate_specs_cover_every_gate_and_safety_rules(self):
        specs = gate_scheduler.spec_map(
            gate_scheduler.Policy(
                cpu_capacity=10,
                memory_capacity_mb=18432,
                specs=gate_scheduler.DEFAULT_GATE_SPECS,
            )
        )
        self.assertEqual(set(specs), set(gate_scheduler.GATE_NAMES))
        self.assertTrue(specs["project-drift"].exclusive)
        self.assertEqual(specs["kit-test"].locks, ("kit_swiftpm",))
        self.assertEqual(specs["coverage"].locks, ("kit_swiftpm",))
        for name in set(gate_scheduler.GATE_NAMES) - {
            "project-drift",
            "kit-test",
            "coverage",
        }:
            self.assertFalse(specs[name].exclusive, name)
            self.assertEqual(specs[name].locks, (), name)
        self.assertLess(specs["project-drift"].priority, specs["ui-test"].priority)
        for name in (
            "guards",
            "kit-test",
            "coverage",
            "ios-build",
            "ios-test",
            "release-build",
            "macos-build",
            "macos-test",
        ):
            self.assertLess(specs["ui-test"].priority, specs[name].priority)

    def test_build_default_policy_uses_host_capacities(self):
        policy = gate_scheduler.build_default_policy(
            {
                "logical_cpus": 10,
                "performance_cores": 4,
                "memory_bytes": 24 * 1024**3,
            }
        )
        self.assertEqual(policy.cpu_capacity, 10)
        self.assertEqual(policy.memory_capacity_mb, 18432)
        self.assertEqual(policy.hardware["performance_cores"], 4)

    def make_task(self, name, spec):
        return gate_scheduler.Task(
            spec=spec,
            index=0,
            script=f"scripts/verify/{name}.sh",
            log_path=Path("/tmp") / f"{name}.log",
        )

    def test_can_start_enforces_locks_exclusive_duplicates_and_resources(self):
        a = gate_scheduler.GateSpec("a", 1, cpu=2, memory_mb=100)
        b = gate_scheduler.GateSpec(
            "b", 2, cpu=2, memory_mb=200, locks=("shared",)
        )
        c = gate_scheduler.GateSpec(
            "c", 3, cpu=3, memory_mb=200, locks=("shared",)
        )
        d = gate_scheduler.GateSpec("d", 4, cpu=1, memory_mb=50)
        exclusive = gate_scheduler.GateSpec("drift", 0, cpu=1, memory_mb=50, exclusive=True)
        policy = gate_scheduler.Policy(
            cpu_capacity=4,
            memory_capacity_mb=300,
            specs=(a, b, c, d, exclusive),
        )
        ta = self.make_task("a", a)
        tb = self.make_task("b", b)
        tc = self.make_task("c", c)
        td = self.make_task("d", d)
        tdrift = self.make_task("drift", exclusive)

        self.assertTrue(gate_scheduler.can_start(ta, [], policy, None))
        self.assertFalse(gate_scheduler.can_start(tc, [ta], policy, None))
        # CPU 2 + 2 = 4 fits; memory 100 + 200 = 300 fits.
        self.assertTrue(gate_scheduler.can_start(tb, [ta], policy, None))
        self.assertFalse(
            gate_scheduler.can_start(td, [ta, tb], policy, None)
        )
        # Same-name duplicates never overlap even in different tasks.
        duplicate = self.make_task("a", a)
        self.assertFalse(gate_scheduler.can_start(duplicate, [ta], policy, None))
        # Exclusive gate blocks and is blocked by everything.
        self.assertFalse(
            gate_scheduler.can_start(tdrift, [td], policy, None)
        )
        self.assertFalse(
            gate_scheduler.can_start(td, [tdrift], policy, None)
        )
        self.assertTrue(
            gate_scheduler.can_start(tdrift, [], policy, None)
        )
        # Locks serialize even when CPU/memory fit.
        self.assertFalse(gate_scheduler.can_start(tb, [tc], policy, None))
        # Job cap blocks once the running count reaches the cap.
        self.assertTrue(gate_scheduler.can_start(td, [], policy, 1))
        self.assertFalse(gate_scheduler.can_start(td, [ta], policy, 1))
        # Oversized single gate still starts on an idle scheduler.
        small = gate_scheduler.Policy(
            cpu_capacity=1,
            memory_capacity_mb=50,
            specs=(c,),
        )
        self.assertTrue(gate_scheduler.can_start(tc, [], small, None))
        self.assertFalse(gate_scheduler.can_start(tc, [td], small, None))


class DependencySchedulerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "root"
        (self.root / "scripts/verify").mkdir(parents=True)
        write_event_helper(self.root)
        self.logs = self.root / ".build/verify-logs"
        self.specs = (
            gate_scheduler.GateSpec("a", 1, cpu=1, memory_mb=10),
            gate_scheduler.GateSpec(
                "b", 2, cpu=1, memory_mb=10, depends_on=("a",)
            ),
            gate_scheduler.GateSpec("c", 3, cpu=1, memory_mb=10),
            gate_scheduler.GateSpec(
                "d", 4, cpu=1, memory_mb=10, depends_on=("a",)
            ),
        )
        self.policy = gate_scheduler.Policy(
            cpu_capacity=4,
            memory_capacity_mb=100,
            specs=self.specs,
        )

    def run_custom(self, gates):
        out = io.StringIO()
        err = io.StringIO()
        options = gate_scheduler.RunOptions(
            root=self.root,
            logs=self.logs,
            gates=tuple(gates),
            progress_interval=0,
            cancel_grace=0.5,
        )
        code = gate_scheduler.run_schedule(
            options,
            self.policy,
            out=out,
            err=err,
            environment=clean_environment(),
        )
        return code, out.getvalue(), err.getvalue()

    def test_dependency_passes_after_prerequisite(self):
        write_gate(self.root, "a", sleep=0.1, events=True)
        write_gate(self.root, "b", events=True)
        code, out, err = self.run_custom(["b", "a"])
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["a"]["status"], "passed")
        self.assertEqual(by_name["b"]["status"], "passed")
        intervals = {
            gate: (start, end)
            for gate, start, end in intervals_from_events(parse_events(self.root))
        }
        self.assertGreaterEqual(intervals["b"][0], intervals["a"][1] - 0.02)
        self.assertIn("OK -- all selected gates passed.", out)

    def test_failed_dependency_blocks_only_dependents(self):
        write_gate(self.root, "a", exit_code=4, events=True)
        write_gate(self.root, "b", events=True)
        write_gate(self.root, "c", events=True)
        write_gate(self.root, "d", events=True)
        code, out, err = self.run_custom(["d", "c", "b", "a"])
        self.assertEqual(code, 1)
        manifest = read_manifest(self.root)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["a"]["status"], "failed")
        self.assertEqual(by_name["c"]["status"], "passed")
        self.assertEqual(by_name["b"]["status"], "blocked")
        self.assertEqual(by_name["d"]["status"], "blocked")
        self.assertEqual(by_name["d"]["blocked_by"], ["a"])
        self.assertEqual(by_name["d"]["failure_reason"], "dependency failed: a")
        ran_gates = {gate for _stamp, gate, _phase in parse_events(self.root)}
        self.assertEqual(ran_gates, {"a", "c"})
        self.assertIn("blocked by a", err)
        self.assertNotIn("OK -- all selected gates passed.", out)


class SchedulerIntegrationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "root"
        (self.root / "scripts/verify").mkdir(parents=True)
        shutil.copy2(
            VERIFY / "gate_scheduler.py",
            self.root / "scripts/verify/gate_scheduler.py",
        )
        self.logs = self.root / ".build/verify-logs"
        write_event_helper(self.root)

    def write_all_stub_gates(self, **kwargs):
        for name in gate_scheduler.GATE_NAMES:
            write_gate(self.root, name, **kwargs)

    def test_overlaps_locks_priority_and_non_interleaved_logs(self):
        self.write_all_stub_gates(sleep=0.2, events=True)
        result = run_scheduler(
            self.root,
            gate_scheduler.GATE_NAMES,
            ["--scope", "auto", "--only", "", "--skip", ""],
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("OK -- all selected gates passed.", result.stdout)
        for name in gate_scheduler.GATE_NAMES:
            self.assertIn(f"PASS  {name}", result.stdout)
            log_path = self.logs / f"{name}.log"
            lines = log_path.read_text(encoding="utf-8").splitlines()
            self.assertEqual(lines, [f"log:{name}:start", f"log:{name}:end"])
        events = parse_events(self.root)
        intervals = {
            gate: (start, end)
            for gate, start, end in intervals_from_events(events)
        }
        self.assertEqual(set(intervals), set(gate_scheduler.GATE_NAMES))
        # project-drift mutates the project in place: exclusive and first.
        drift_start, drift_end = intervals["project-drift"]
        self.assertLessEqual(drift_start, min(
            value[0] for key, value in intervals.items() if key != "project-drift"
        ))
        for name, (start, end) in intervals.items():
            if name == "project-drift":
                continue
            self.assertGreaterEqual(start, drift_end - 0.005, name)
        # UI critical path starts before the other heavy gates (spawn order is
        # deterministic even when child startup timestamps vary slightly).
        manifest = read_manifest(self.root)
        offsets = {
            gate["name"]: gate["started_offset_seconds"]
            for gate in manifest["gates"]
        }
        for name in (
            "ios-build",
            "ios-test",
            "release-build",
            "macos-build",
            "macos-test",
            "kit-test",
            "coverage",
        ):
            self.assertLess(offsets["ui-test"], offsets[name], name)
        # Guards can overlap the UI critical path on the local profile.
        self.assertLess(
            max(intervals["ui-test"][0], intervals["guards"][0]),
            min(intervals["ui-test"][1], intervals["guards"][1]),
        )
        # SwiftPM share is serialized: kit-test starts before coverage and
        # their intervals never overlap.
        kit_start, kit_end = intervals["kit-test"]
        cov_start, cov_end = intervals["coverage"]
        self.assertLess(kit_start, cov_start)
        self.assertTrue(kit_end <= cov_start + 0.005 or cov_end <= kit_start)
        self.assertEqual(manifest["status"], "passed")
        self.assertGreaterEqual(manifest["concurrency"]["peak_running_gates"], 2)
        self.assertGreater(
            manifest["timing"]["sum_gate_seconds"],
            manifest["timing"]["wall_clock_seconds"],
        )
        self.assertGreaterEqual(
            manifest["timing"]["sum_minus_wall_seconds"], 0.0
        )
        for gate in manifest["gates"]:
            self.assertEqual(gate["status"], "passed")
            self.assertGreaterEqual(gate["duration_seconds"], 0.2)
            self.assertEqual(gate["exit_code"], 0)
            self.assertIsNone(gate["signal"])
            self.assertTrue(gate["log_exists"])
            self.assertIsNotNone(gate["rusage"])
            self.assertGreater(gate["rusage"]["max_rss_bytes"], 0)
            self.assertLessEqual(gate["queue_wait_seconds"], gate["started_offset_seconds"])
        self.assertIn("Timings: wall=", result.stdout)
        self.assertIn("sum=", result.stdout)
        self.assertIn("cache=", result.stdout)

    def test_jobs_bounds_concurrent_gates(self):
        gates = (
            "guards",
            "ios-build",
            "ios-test",
            "release-build",
            "macos-build",
            "macos-test",
        )
        for name in gates:
            write_gate(self.root, name, sleep=0.12, events=True)
        result = run_scheduler(self.root, gates, ["--jobs", "2"])
        self.assertEqual(result.returncode, 0, result.stderr)
        events = parse_events(self.root)
        self.assertEqual(max_overlap(events), 2)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["mode"], "parallel")
        self.assertEqual(manifest["concurrency"]["max_jobs"], 2)
        self.assertEqual(manifest["concurrency"]["peak_running_gates"], 2)
        self.assertTrue(all(gate["status"] == "passed" for gate in manifest["gates"]))

    def test_sequential_fallback_preserves_selection_order_without_overlap(self):
        selection = ("ios-build", "guards", "kit-test", "coverage")
        for name in selection:
            write_gate(self.root, name, sleep=0.06, events=True)
        for arguments in (["--serial"], ["--jobs", "1"]):
            with self.subTest(arguments=arguments):
                event_path = self.root / ".build/test-events.log"
                if event_path.exists():
                    event_path.unlink()
                result = run_scheduler(self.root, selection, arguments)
                self.assertEqual(result.returncode, 0, result.stderr)
                events = parse_events(self.root)
                intervals = intervals_from_events(events)
                self.assertEqual([gate for gate, _s, _e in intervals], list(selection))
                for index in range(len(intervals) - 1):
                    self.assertLessEqual(
                        intervals[index][2], intervals[index + 1][1] + 0.005
                    )
                self.assertEqual(max_overlap(events), 1)
                manifest = read_manifest(self.root)
                self.assertEqual(manifest["concurrency"]["mode"], "serial")
                self.assertEqual(manifest["concurrency"]["max_jobs"], 1)
                self.assertEqual(manifest["concurrency"]["peak_running_gates"], 1)
                self.assertEqual(
                    manifest["selection"]["order"], list(selection)
                )
                self.assertGreaterEqual(
                    manifest["timing"]["wall_clock_seconds"] + 0.01,
                    manifest["timing"]["sum_gate_seconds"],
                )

    def test_failures_are_collected_independently_and_manifest_is_atomic(self):
        write_gate(self.root, "guards", sleep=0.02)
        write_gate(
            self.root,
            "kit-test",
            exit_code=7,
            extra='echo "boom line one"; echo "boom line two" >&2',
        )
        # ios-build intentionally has no script, so it must fail closed too.
        result = run_scheduler(
            self.root, ("guards", "kit-test", "ios-build")
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("PASS  guards", result.stdout)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        self.assertIn("FAIL  kit-test (log: ", result.stderr)
        self.assertIn("log:kit-test:start", result.stderr)
        self.assertIn("boom line one", result.stderr)
        self.assertIn("boom line two", result.stderr)
        self.assertIn("FAIL  ios-build (log: ", result.stderr)
        self.assertIn("missing gate script: scripts/verify/ios-build.sh", result.stderr)
        self.assertIn("Verification failed.", result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "failed")
        self.assertEqual(manifest["exit_code"], 1)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["guards"]["status"], "passed")
        self.assertEqual(by_name["kit-test"]["status"], "failed")
        self.assertEqual(by_name["kit-test"]["exit_code"], 7)
        self.assertIn("exited with status 7", by_name["kit-test"]["failure_reason"])
        self.assertEqual(by_name["ios-build"]["status"], "failed")
        self.assertIn(
            "missing gate script", by_name["ios-build"]["failure_reason"]
        )
        self.assertEqual(
            manifest["selection"]["order"], ["guards", "kit-test", "ios-build"]
        )
        self.assertTrue((self.logs / "guards.log").is_file())
        self.assertTrue((self.logs / "ios-build.log").is_file())
        leftovers = list(self.logs.glob(".manifest.json.*.tmp"))
        self.assertEqual(leftovers, [])

    def test_signal_exit_and_missing_log_fail_closed(self):
        write_gate(
            self.root,
            "guards",
            extra="kill -TERM $$",
        )
        write_gate(
            self.root,
            "kit-test",
            extra="rm -f .build/verify-logs/kit-test.log",
        )
        write_gate(self.root, "ios-build", sleep=0.02)
        result = run_scheduler(
            self.root, ("guards", "kit-test", "ios-build")
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("PASS  ios-build", result.stdout)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        manifest = read_manifest(self.root)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["guards"]["status"], "failed")
        self.assertEqual(by_name["guards"]["signal"], "SIGTERM")
        self.assertIsNone(by_name["guards"]["exit_code"])
        self.assertEqual(by_name["kit-test"]["status"], "failed")
        self.assertIn(
            "gate log missing after gate finished",
            by_name["kit-test"]["failure_reason"],
        )
        self.assertEqual(by_name["ios-build"]["status"], "passed")
        self.assertIn("Verification failed.", result.stderr)

    def test_final_evidence_deleted_by_another_gate_is_not_green(self):
        write_gate(self.root, "guards", sleep=0.02)
        write_gate(
            self.root,
            "kit-test",
            sleep=0.02,
            extra="rm -f .build/verify-logs/guards.log",
        )
        result = run_scheduler(
            self.root, ("guards", "kit-test"), ["--serial"]
        )
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        manifest = read_manifest(self.root)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["guards"]["status"], "failed")
        self.assertTrue(by_name["guards"]["log_missing"])
        self.assertIn(
            "gate log missing at final evidence check",
            by_name["guards"]["failure_reason"],
        )
        self.assertEqual(by_name["kit-test"]["status"], "passed")
        self.assertEqual(manifest["status"], "failed")

    def test_leftover_process_group_is_cleaned_and_never_green(self):
        pid_file = self.root / ".build/leftover.pid"
        write_gate(
            self.root,
            "guards",
            extra=(
                f'sleep 30 & echo $! > "{pid_file}"; '
                "echo leftover-started"
            ),
        )
        result = run_scheduler(self.root, ("guards",))
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        manifest = read_manifest(self.root)
        gate = manifest["gates"][0]
        self.assertEqual(gate["status"], "failed")
        self.assertTrue(gate["leftover_processes_cleaned"])
        self.assertIn("left processes in its process group", gate["failure_reason"])
        child_pid = int(pid_file.read_text(encoding="utf-8").strip())
        self.assertTrue(
            wait_until(lambda: not process_alive(child_pid), timeout=2.0),
            f"leftover child {child_pid} still alive",
        )

    def test_manifest_running_snapshot_and_cache_classification(self):
        write_gate(
            self.root,
            "guards",
            sleep=0.1,
            extra=(
                "cp .build/verify-logs/manifest.json .build/running-manifest.json"
            ),
        )
        result = run_scheduler(self.root, ("guards",))
        self.assertEqual(result.returncode, 0, result.stderr)
        running = json.loads(
            (self.root / ".build/running-manifest.json").read_text(encoding="utf-8")
        )
        self.assertEqual(running["status"], "running")
        self.assertIsNone(running["finished_at"])
        self.assertTrue(running["run_id"])
        self.assertEqual(running["gates"][0]["status"], "running")
        final = read_manifest(self.root)
        self.assertEqual(final["run_id"], running["run_id"])
        self.assertEqual(final["status"], "passed")
        self.assertIsNotNone(final["finished_at"])
        self.assertIn("wall_clock_seconds", final["timing"])
        self.assertIn("sum_gate_seconds", final["timing"])
        self.assertIn("Cold/warm", final["cold_warm"]["note"])
        self.assertIn("project-drift regenerates Mariner.xcodeproj", " ".join(final["notes"]))

    def test_cache_snapshot_is_taken_before_any_gate_runs(self):
        # kit-test creates the shared SwiftPM cache during the run; coverage
        # must still report the pre-run cold snapshot.
        write_gate(
            self.root,
            "kit-test",
            sleep=0.05,
            extra="mkdir -p Packages/MarinerKit/.build",
        )
        write_gate(self.root, "coverage", sleep=0.05)
        result = run_scheduler(self.root, ("kit-test", "coverage"))
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["cold_warm"]["run_class"], "cold")
        self.assertFalse(manifest["cold_warm"]["gates"]["kit-test"]["warm"])
        self.assertFalse(manifest["cold_warm"]["gates"]["coverage"]["warm"])

        (self.root / ".build/DerivedData").mkdir(parents=True)
        write_gate(self.root, "ios-build", sleep=0.05)
        write_gate(self.root, "ios-test", sleep=0.05)
        result = run_scheduler(self.root, ("ios-build", "ios-test"))
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["cold_warm"]["run_class"], "mixed")
        self.assertTrue(manifest["cold_warm"]["gates"]["ios-build"]["warm"])
        self.assertFalse(manifest["cold_warm"]["gates"]["ios-test"]["warm"])

    def test_progress_summaries_and_manifest_transitions(self):
        for name in ("guards", "ios-build", "ios-test"):
            write_gate(self.root, name, sleep=0.15, events=True)
        result = run_scheduler(
            self.root,
            ("guards", "ios-build", "ios-test"),
            ["--jobs", "2", "--progress-interval", "0.08"],
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        progress = [
            line for line in result.stdout.splitlines() if "progress:" in line
        ]
        self.assertTrue(progress, result.stdout)
        self.assertTrue(any("running:" in line for line in progress))
        self.assertTrue(any("waiting:" in line for line in progress))
        self.assertIn("Timings: wall=", result.stdout)

    def test_unwritable_log_directory_and_manifest_fail_closed(self):
        write_gate(self.root, "guards")
        logs_file = self.root / ".build/verify-logs"
        logs_file.parent.mkdir(parents=True, exist_ok=True)
        logs_file.write_text("not a directory\n", encoding="utf-8")
        result = run_scheduler(self.root, ("guards",))
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        self.assertIn("ERROR:", result.stderr)
        self.assertFalse((self.root / ".build/test-events.log").exists())

    def test_final_manifest_write_failure_is_not_green(self):
        logs = self.logs
        write_gate(
            self.root,
            "guards",
            extra=f'chmod 555 "{logs}"',
        )
        try:
            result = run_scheduler(self.root, ("guards",))
        finally:
            if logs.exists():
                os.chmod(logs, 0o755)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        self.assertIn("manifest", result.stderr)
        stale = read_manifest(self.root)
        self.assertNotEqual(stale["status"], "passed")

    def test_interruption_cancels_children_with_cleanup_and_nonzero_exit(self):
        pid_file = self.root / ".build/gate.pid"
        child_file = self.root / ".build/child.pid"
        cleanup_file = self.root / ".build/cleanup.txt"
        started_file = self.root / ".build/started.txt"
        write_gate(
            self.root,
            "guards",
            extra=(
                f'echo $$ > "{pid_file}"; '
                f'sleep 60 & echo $! > "{child_file}"; '
                f'trap \'echo cleanup >> "{cleanup_file}"; '
                f'kill "$(cat "{child_file}")" 2>/dev/null || true\' EXIT; '
                f'echo started > "{started_file}"; '
                "while true; do sleep 1; done"
            ),
        )
        write_gate(self.root, "kit-test", sleep=0.05)
        env = clean_environment()
        process = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.logs),
                "--cancel-grace",
                "1.0",
                "--jobs",
                "1",
                "--progress-interval",
                "1.0",
                "--",
                "guards",
                "kit-test",
            ],
            cwd=self.root,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            self.assertTrue(
                wait_until(lambda: started_file.exists(), timeout=5.0),
                "gate did not start",
            )
            process.send_signal(signal.SIGINT)
            stdout, stderr = process.communicate(timeout=8.0)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
        self.assertEqual(process.returncode, 130, stderr)
        self.assertNotIn("OK -- all selected gates passed.", stdout)
        self.assertIn("Verification interrupted by SIGINT.", stderr)
        self.assertTrue(cleanup_file.exists(), stderr)
        child_pid = int(child_file.read_text(encoding="utf-8").strip())
        self.assertTrue(wait_until(lambda: not process_alive(child_pid), timeout=2.0))
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "interrupted")
        self.assertTrue(manifest["interrupted"])
        self.assertEqual(manifest["interrupt_signal"], "SIGINT")
        self.assertEqual(manifest["exit_code"], 130)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["guards"]["status"], "cancelled")
        self.assertEqual(by_name["kit-test"]["status"], "cancelled")
        self.assertIn("before gate started", by_name["kit-test"]["failure_reason"])
        self.assertIsNotNone(manifest["finished_at"])

    def test_stubborn_process_group_is_killed_after_grace(self):
        child_file = self.root / ".build/stubborn-child.pid"
        started_file = self.root / ".build/stubborn-started.txt"
        write_gate(
            self.root,
            "guards",
            extra=(
                "trap '' TERM; "
                f'sleep 60 & echo $! > "{child_file}"; '
                f'echo started > "{started_file}"; '
                "while true; do sleep 1; done"
            ),
        )
        env = clean_environment()
        process = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.logs),
                "--cancel-grace",
                "0.2",
                "--",
                "guards",
            ],
            cwd=self.root,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        started_at = time.monotonic()
        try:
            self.assertTrue(
                wait_until(lambda: started_file.exists(), timeout=5.0),
                "stubborn gate did not start",
            )
            process.send_signal(signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=8.0)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
        elapsed = time.monotonic() - started_at
        self.assertEqual(process.returncode, 143, stderr)
        self.assertGreaterEqual(elapsed, 0.2)
        self.assertLess(elapsed, 5.0)
        self.assertNotIn("OK -- all selected gates passed.", stdout)
        child_pid = int(child_file.read_text(encoding="utf-8").strip())
        self.assertTrue(
            wait_until(lambda: not process_alive(child_pid), timeout=2.0),
            f"stubborn child {child_pid} survived SIGKILL",
        )
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "interrupted")
        self.assertEqual(manifest["interrupt_signal"], "SIGTERM")
        self.assertEqual(manifest["gates"][0]["status"], "cancelled")


class VerifyScriptIntegrationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "root"
        verify = self.root / "scripts/verify"
        verify.mkdir(parents=True)
        shutil.copy2(ROOT / "scripts/verify.sh", self.root / "scripts/verify.sh")
        shutil.copy2(VERIFY / "lib.sh", verify / "lib.sh")
        shutil.copy2(
            VERIFY / "gate_scheduler.py", verify / "gate_scheduler.py"
        )
        (self.root / ".build").mkdir()
        write_event_helper(self.root)
        for name in gate_scheduler.GATE_NAMES:
            write_gate(self.root, name, sleep=0.05, events=True)
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        subprocess.run(
            [
                "git",
                "-c",
                "user.name=Harness Test",
                "-c",
                "user.email=harness@example.com",
                "-c",
                "commit.gpgsign=false",
                "add",
                ".",
            ],
            cwd=self.root,
            check=True,
        )
        subprocess.run(
            [
                "git",
                "-c",
                "user.name=Harness Test",
                "-c",
                "user.email=harness@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-qm",
                "fixture",
            ],
            cwd=self.root,
            check=True,
        )

    def run_verify(self, arguments, **environment):
        env = clean_environment(**environment)
        return subprocess.run(
            ["bash", "scripts/verify.sh", *arguments],
            cwd=self.root,
            env=env,
            capture_output=True,
            text=True,
        )

    def test_list_preserves_cli_and_never_invokes_scheduler(self):
        result = self.run_verify(["--all", "--list"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "Gates: guards kit-test coverage ios-build ios-test ui-test "
            "release-build macos-build macos-test project-drift",
            result.stdout,
        )
        self.assertFalse((self.root / ".build/test-events.log").exists())
        self.assertFalse((self.root / ".build/verify-logs/manifest.json").exists())
        for name in gate_scheduler.GATE_NAMES:
            self.assertFalse((self.root / f".build/verify-logs/{name}.log").exists())

    def test_list_works_when_only_verify_and_lib_are_copied(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name) / "root"
        (root / "scripts/verify").mkdir(parents=True)
        shutil.copy2(ROOT / "scripts/verify.sh", root / "scripts/verify.sh")
        shutil.copy2(VERIFY / "lib.sh", root / "scripts/verify/lib.sh")
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        subprocess.run(["git", "add", "scripts"], cwd=root, check=True)
        subprocess.run(
            [
                "git",
                "-c",
                "user.name=Harness Test",
                "-c",
                "user.email=harness@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-qm",
                "fixture",
            ],
            cwd=root,
            check=True,
        )
        result = subprocess.run(
            ["bash", "scripts/verify.sh", "--scope=app", "--list"],
            cwd=root,
            env=clean_environment(),
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "Gates: guards ios-build ios-test ui-test release-build",
            result.stdout,
        )

    def test_full_and_ci_calls_reject_ui_partition_selectors(self):
        cases = [
            (["--all", "--list"], {"MARINER_UI_PARTITION": "1"}),
            (
                ["--scope=all", "--list"],
                {"MARINER_UI_PARTITION_REPORT": "/tmp/partition.json"},
            ),
            (
                ["--list", "--only=ui-test"],
                {"CI": "true", "MARINER_UI_PARTITION": "2"},
            ),
            (
                ["--all", "--list"],
                {"GITHUB_ACTIONS": "true", "MARINER_UI_PARTITION_REPORT": "x"},
            ),
            (
                ["--all", "--list"],
                {"MARINER_UI_REQUIRE_ALL": "1", "MARINER_UI_PARTITION": ""},
            ),
        ]
        for arguments, environment in cases:
            with self.subTest(arguments=arguments, environment=environment):
                result = self.run_verify(arguments, **environment)
                self.assertEqual(result.returncode, 2)
                self.assertIn("cannot be narrowed", result.stderr)
                self.assertNotIn("Gates:", result.stdout)
                self.assertFalse(
                    (self.root / ".build/test-events.log").exists()
                )
                self.assertFalse(
                    (self.root / ".build/verify-logs/manifest.json").exists()
                )

    def test_verify_sh_runs_selected_gates_with_scheduler_and_collects_failure(self):
        (self.root / "docs").mkdir()
        (self.root / "docs/note.md").write_text("changed\n", encoding="utf-8")
        try:
            result = self.run_verify(["--only=guards,kit-test", "--jobs=2"])
        finally:
            (self.root / "docs/note.md").unlink()
            (self.root / "docs").rmdir()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS  guards", result.stdout)
        self.assertIn("PASS  kit-test", result.stdout)
        self.assertIn("OK -- all selected gates passed.", result.stdout)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["selection"]["order"], ["guards", "kit-test"])
        self.assertEqual(manifest["invocation"]["only"], "guards,kit-test")
        self.assertEqual(manifest["invocation"]["jobs"], 2)
        self.assertEqual(
            manifest["invocation"]["changed_paths"], ["docs/note.md"]
        )

        write_gate(self.root, "kit-test", exit_code=9, extra='echo "kit exploded"')
        result = self.run_verify(["--only=guards,kit-test"])
        self.assertEqual(result.returncode, 1)
        self.assertIn("PASS  guards", result.stdout)
        self.assertIn("FAIL  kit-test", result.stderr)
        self.assertIn("kit exploded", result.stderr)
        self.assertIn("Verification failed.", result.stderr)
        self.assertNotIn("OK -- all selected gates passed.", result.stdout)
        manifest = read_manifest(self.root)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["guards"]["status"], "passed")
        self.assertEqual(by_name["kit-test"]["status"], "failed")
        self.assertEqual(by_name["kit-test"]["exit_code"], 9)

    def test_verify_sh_serial_flag_reaches_scheduler_in_selection_order(self):
        result = self.run_verify(["--only=ios-build,guards", "--serial"])
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["mode"], "serial")
        self.assertEqual(manifest["invocation"]["serial"], True)
        intervals = intervals_from_events(parse_events(self.root))
        self.assertEqual([gate for gate, _s, _e in intervals], ["ios-build", "guards"])

    def test_verify_sh_all_runs_every_gate_through_scheduler(self):
        result = self.run_verify(["--all"])
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = list(gate_scheduler.GATE_NAMES)
        self.assertIn("Gates: " + " ".join(expected), result.stdout)
        for name in expected:
            self.assertIn(f"PASS  {name}", result.stdout)
        self.assertIn("OK -- all selected gates passed.", result.stdout)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["selection"]["order"], expected)
        self.assertEqual(manifest["invocation"]["full"], True)
        self.assertEqual(manifest["status"], "passed")
        self.assertEqual(
            [gate["name"] for gate in manifest["gates"]], expected
        )
        self.assertTrue(
            all(gate["status"] == "passed" for gate in manifest["gates"])
        )


if __name__ == "__main__":
    unittest.main()
