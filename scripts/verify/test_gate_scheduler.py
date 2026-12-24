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
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify"
sys.path.insert(0, str(VERIFY))

import gate_scheduler  # noqa: E402


FAKE_HARDWARE = {
    "logical_cpus": 10,
    "performance_cores": 4,
    "memory_bytes": 24 * 1024**3,
}
REMOVED_TUNING_ENV = {
    "MARINER_VERIFY_CPU_CAPACITY": "6",
    "MARINER_VERIFY_MEMORY_CAPACITY_MB": "9000",
    "MARINER_VERIFY_UI_CPU_PER_LANE": "3",
    "MARINER_VERIFY_UI_MEMORY_MB_PER_LANE": "2500",
    "MARINER_VERIFY_GATE_BUDGETS": '{"ios-build":{"cpu":1,"memory_mb":1200}}',
}

EVENT_HELPER = """import sys
import time
from pathlib import Path

name = sys.argv[1]
seconds = float(sys.argv[2]) if len(sys.argv) > 2 else 0.0
path = Path(".build/test-events.log")
path.parent.mkdir(parents=True, exist_ok=True)
with path.open("a", encoding="utf-8") as handle:
    handle.write(f"{time.time():.6f} {name} start\\n")
    handle.flush()
    if seconds > 0:
        time.sleep(seconds)
    handle.write(f"{time.time():.6f} {name} end\\n")
"""


def clean_environment(**values):
    env = dict(os.environ)
    for key in list(env):
        if key.startswith("MARINER_") or key in ("CI", "GITHUB_ACTIONS", "STUB_SLEEP"):
            env.pop(key, None)
    env.update(values)
    return env


def write_executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def write_event_helper(root):
    (root / "event.py").write_text(EVENT_HELPER, encoding="utf-8")


def deterministic_policy(specs=gate_scheduler.DEFAULT_GATE_SPECS):
    return gate_scheduler.Policy(
        cpu_capacity=min(
            FAKE_HARDWARE["logical_cpus"], gate_scheduler.CPU_SHARE_CAP
        ),
        memory_capacity_mb=FAKE_HARDWARE["memory_bytes"] // (1024 * 1024) * 3 // 4,
        specs=specs,
        hardware=dict(FAKE_HARDWARE),
    )


def stub_gate_source(
    name,
    *,
    sleep=0.0,
    exit_code=0,
    events=False,
    echo=True,
    extra="",
    pre_extra="",
    env_dump=False,
    ui_lease=True,
    ui_lease_body=None,
):
    lines = [
        "#!/usr/bin/env bash",
        "set -euo pipefail",
    ]
    if env_dump:
        lines.append(
            f'printf "plan=%s\\nrun_id=%s\\ngate=%s\\nrequire_all=%s\\n" '
            f'"${{MARINER_SHARED_BUILD_PLAN-__UNSET__}}" '
            f'"${{MARINER_VERIFY_RUN_ID-__UNSET__}}" '
            f'"${{MARINER_VERIFY_GATE-__UNSET__}}" '
            f'"${{MARINER_UI_REQUIRE_ALL-__UNSET__}}" > ".build/env-{name}"'
        )
    if pre_extra:
        lines.append(pre_extra)
    if echo:
        lines.append(f'echo "log:{name}:start"')
    if events:
        lines.append(f'python3 -B event.py "{name}" {sleep}')
    elif sleep:
        lines.append(f"sleep {sleep}")
    if extra:
        lines.append(extra)
    if name == "ui-test" and ui_lease:
        if ui_lease_body is None:
            lines.append(
                "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":true,"
                "\"unresolved_children\":[],\"unresolved_simulators\":[]}\\n' "
                '"$MARINER_VERIFY_RUN_ID" > '
                '".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"'
            )
        else:
            lines.append(ui_lease_body)
    if echo:
        lines.append(f'echo "log:{name}:end"')
    lines.append(f"exit {exit_code}")
    return "\n".join(lines) + "\n"


def write_gate(root, name, **kwargs):
    path = root / "scripts/verify" / f"{name}.sh"
    write_executable(path, stub_gate_source(name, **kwargs))
    return path


def make_schedule_root(parent, *, with_scheduler=False):
    root = Path(parent) / "root"
    (root / "scripts/verify").mkdir(parents=True)
    (root / "home").mkdir()
    (root / ".build/verify-logs/ui-leases").mkdir(parents=True)
    write_event_helper(root)
    if with_scheduler:
        shutil.copy2(
            VERIFY / "gate_scheduler.py",
            root / "scripts/verify/gate_scheduler.py",
        )
    return root


def schedule_environment(root, **values):
    env = clean_environment(HOME=str(root / "home"))
    env.update(values)
    return env


def run_inproc(
    root,
    gates,
    *,
    policy=None,
    environment=None,
    cancel_state=None,
    **options_values,
):
    env = schedule_environment(root)
    if environment:
        env.update(environment)
    options_defaults = {
        "root": root,
        "logs": root / ".build/verify-logs",
        "gates": tuple(gates),
        "cancel_grace": 0.5,
    }
    options_defaults.update(options_values)
    options = gate_scheduler.RunOptions(**options_defaults)
    out = io.StringIO()
    err = io.StringIO()
    code = gate_scheduler.run_schedule(
        options,
        policy if policy is not None else deterministic_policy(),
        cancel_state=cancel_state,
        out=out,
        err=err,
        environment=env,
    )
    return code, out.getvalue(), err.getvalue()


def run_scheduler_cli(root, gates, arguments=(), environment=None):
    env = schedule_environment(root)
    if environment:
        env.update(environment)
    return subprocess.run(
        [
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
        ],
        cwd=root,
        env=env,
        capture_output=True,
        text=True,
    )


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
    for stamp, gate, phase in events:
        points.append((stamp, 1 if phase == "start" else -1, gate))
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
        ["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True
    )
    status = state.stdout.strip()
    return bool(status) and not status.startswith("Z")


def read_manifest(root):
    return json.loads(
        (root / ".build/verify-logs/manifest.json").read_text(encoding="utf-8")
    )


def gate_entry(manifest, name):
    for gate in manifest["gates"]:
        if gate["name"] == name:
            return gate
    raise AssertionError(f"gate {name} missing from manifest")


def read_env_dump(root, name):
    data = {}
    for line in (root / f".build/env-{name}").read_text(encoding="utf-8").splitlines():
        key, value = line.split("=", 1)
        data[key] = value
    return data


class PolicyAndEnvironmentTests(unittest.TestCase):
    def test_default_gate_specs_cover_gates_with_report_locks_and_constraints(self):
        specs = gate_scheduler.spec_map(
            gate_scheduler.Policy(
                cpu_capacity=10,
                memory_capacity_mb=18432,
                specs=gate_scheduler.DEFAULT_GATE_SPECS,
            )
        )
        self.assertEqual(set(specs), set(gate_scheduler.GATE_NAMES))
        self.assertFalse(hasattr(specs["project-drift"], "exclusive"))
        self.assertEqual(specs["project-drift"].locks, ())
        self.assertEqual(specs["kit-test"].locks, ("kit_swiftpm",))
        self.assertEqual(specs["coverage"].locks, ("kit_swiftpm",))
        self.assertIn(".build/swiftpm/kit-test", specs["kit-test"].cache_paths)
        self.assertIn(".build/swiftpm/coverage", specs["coverage"].cache_paths)
        for name in ("ios-build", "ios-test"):
            self.assertIn("ios-simulator-debug", specs[name].locks)
        for name in ("macos-build", "macos-test"):
            self.assertIn("macos-debug", specs[name].locks)
        self.assertIn("ios-release-build", specs["release-build"].locks)
        self.assertEqual(specs["ios-test"].depends_on, ())
        self.assertEqual(specs["macos-test"].depends_on, ())
        for name in ("ios-test", "ui-test"):
            self.assertIn("macos-test", specs[name].conflicts_with)
        self.assertIn("ui-test", specs["macos-test"].conflicts_with)
        for kit_gate in ("kit-test", "coverage"):
            for simulator_gate in ("ui-test", "ios-test"):
                self.assertIn(
                    simulator_gate, specs[kit_gate].conflicts_with, kit_gate
                )
                self.assertIn(
                    kit_gate, specs[simulator_gate].conflicts_with, simulator_gate
                )
        self.assertLess(specs["kit-test"].priority, specs["coverage"].priority)
        self.assertLess(specs["coverage"].priority, specs["ui-test"].priority)
        for name in gate_scheduler.GATE_NAMES:
            if name in ("ui-test", "kit-test", "coverage"):
                continue
            self.assertLessEqual(
                specs["ui-test"].priority, specs[name].priority, name
            )
        self.assertEqual(specs["ui-test"].priority, 2)

    def test_build_default_policy_uses_injected_hardware(self):
        policy = gate_scheduler.build_default_policy(FAKE_HARDWARE)
        self.assertEqual(policy.cpu_capacity, 8)
        self.assertEqual(policy.memory_capacity_mb, 18432)
        self.assertEqual(policy.hardware["performance_cores"], 4)
        large = gate_scheduler.build_default_policy(
            {
                "logical_cpus": 16,
                "performance_cores": 8,
                "memory_bytes": 32 * 1024**3,
            }
        )
        self.assertEqual(large.cpu_capacity, 8)
        small = gate_scheduler.build_default_policy(
            {
                "logical_cpus": 4,
                "performance_cores": 2,
                "memory_bytes": 8 * 1024**3,
            }
        )
        self.assertEqual(small.cpu_capacity, 4)
        self.assertEqual(small.memory_capacity_mb, 6144)

    def test_effective_ui_budget_scales_with_lanes(self):
        policy = gate_scheduler.build_default_policy(FAKE_HARDWARE)
        base = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=("ui-test",),
        )
        effective, plan = gate_scheduler.effective_policy(
            policy, base, {"HOME": "/tmp/home"}
        )
        ui = gate_scheduler.spec_map(effective)["ui-test"]
        self.assertEqual(plan.ui_lanes, 2)
        self.assertEqual(ui.cpu, 4)
        self.assertEqual(ui.memory_mb, 8192)
        cases = {" 1 ": (1, 2, 4096), "4": (4, 8, 16384), "100": (25, 50, 102400)}
        for raw, (lanes, cpu, memory) in cases.items():
            with self.subTest(raw=raw):
                effective, plan = gate_scheduler.effective_policy(
                    policy, base, {"MARINER_UI_LANES": raw}
                )
                ui = gate_scheduler.spec_map(effective)["ui-test"]
                self.assertEqual(plan.ui_lanes, lanes)
                self.assertEqual(ui.cpu, cpu)
                self.assertEqual(ui.memory_mb, memory)
        for raw in ("", " ", "0", "-1", "1.5", "two", "+2"):
            with self.subTest(raw=raw), self.assertRaisesRegex(
                ValueError, "Invalid MARINER_UI_LANES"
            ):
                gate_scheduler.effective_policy(
                    policy, base, {"MARINER_UI_LANES": raw}
                )
        no_ui = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=("guards",),
        )
        effective, plan = gate_scheduler.effective_policy(
            policy, no_ui, {"MARINER_UI_LANES": "bogus"}
        )
        self.assertIsNone(plan.ui_lanes)
        self.assertEqual(
            gate_scheduler.spec_map(effective)["ui-test"].cpu, 4
        )

    def test_mac_ui_overlap_requires_measured_capacity_and_free_guard_slot(self):
        for change in ({}, {"logical_cpus": 8}, {"performance_cores": None},
                       {"performance_cores": 3}, {"memory_bytes": 16 * 1024**3}):
            with self.subTest(change=change):
                policy = gate_scheduler.build_default_policy(dict(FAKE_HARDWARE, **change))
                specs = gate_scheduler.spec_map(policy)

                def task(name):
                    return gate_scheduler.Task(specs[name], 0, name, Path(name))

                mac, ui = task("macos-test"), task("ui-test")
                for a, b in ((mac, ui), (ui, mac)):
                    self.assertEqual(gate_scheduler.can_start(a, [b], policy, None), not change)
                    self.assertFalse(gate_scheduler.can_start(a, [b], policy, 1))
                    self.assertFalse(gate_scheduler.can_start(a, [task("ios-test")], policy, None))
                self.assertFalse(gate_scheduler.can_start(mac, [ui, task("guards")], policy, None))

    def test_fixed_eight_share_policy_limits_heavy_gates_and_ignores_removed_knobs(self):
        policy = gate_scheduler.build_default_policy(FAKE_HARDWARE)
        options = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=("ui-test", "ios-build", "guards"),
        )
        env = dict(REMOVED_TUNING_ENV, HOME="/tmp/home")
        effective, plan = gate_scheduler.effective_policy(policy, options, env)
        specs = gate_scheduler.spec_map(effective)
        self.assertEqual(effective.cpu_capacity, 8)
        self.assertEqual(effective.memory_capacity_mb, 18432)
        self.assertEqual(plan.ui_lanes, 2)
        self.assertEqual(
            (specs["ui-test"].cpu, specs["ui-test"].memory_mb), (4, 8192)
        )
        self.assertEqual(
            (specs["ios-build"].cpu, specs["ios-build"].memory_mb), (3, 4096)
        )
        self.assertEqual(specs["ios-build"].priority, 40)
        self.assertFalse(hasattr(effective, "calibration"))

        def task(name):
            return gate_scheduler.Task(
                spec=specs[name],
                index=0,
                script=f"scripts/verify/{name}.sh",
                log_path=Path("/tmp") / f"{name}.log",
            )

        for kit_gate in ("kit-test", "coverage"):
            for simulator_gate in ("ui-test", "ios-test"):
                self.assertFalse(
                    gate_scheduler.can_start(
                        task(kit_gate), [task(simulator_gate)], effective, None
                    )
                )
                self.assertFalse(
                    gate_scheduler.can_start(
                        task(simulator_gate), [task(kit_gate)], effective, None
                    )
                )
        ui_guards = [task("ui-test"), task("guards")]
        self.assertTrue(
            gate_scheduler.can_start(task("ios-build"), ui_guards, effective, None)
        )
        ui_heavy = [task("ui-test"), task("guards"), task("ios-build")]
        self.assertFalse(
            gate_scheduler.can_start(task("macos-build"), ui_heavy, effective, None)
        )
        self.assertFalse(
            gate_scheduler.can_start(task("release-build"), ui_heavy, effective, None)
        )
        self.assertFalse(
            gate_scheduler.can_start(task("kit-test"), ui_heavy, effective, None)
        )
        two_heavy = [task("ios-build"), task("macos-build")]
        self.assertTrue(
            gate_scheduler.can_start(task("kit-test"), two_heavy, effective, None)
        )
        self.assertFalse(
            gate_scheduler.can_start(task("release-build"), two_heavy, effective, None)
        )
        self.assertEqual(gate_scheduler.CPU_SHARE_CAP, 8)
        self.assertFalse(hasattr(gate_scheduler, "parse_positive_int_env"))
        self.assertFalse(hasattr(gate_scheduler, "parse_gate_budgets"))

    def test_default_ui_model_suffix_resolved_when_xcrun_available(self):
        policy = gate_scheduler.build_default_policy(FAKE_HARDWARE)
        options = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=("ui-test",),
        )
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve() / "root"
            root.mkdir()
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            xcrun = bin_dir / "xcrun"
            xcrun.write_text(
                "#!/bin/sh\n"
                "printf '%s\\n' '{\"devicetypes\":["
                "{\"identifier\":\"com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro\","
                "\"name\":\"iPhone 18 Pro\"}]}'\n",
                encoding="utf-8",
            )
            xcrun.chmod(0o755)
            base_env = schedule_environment(root)
            base_env["PATH"] = f"{bin_dir}:{base_env.get('PATH', '')}"
            env = dict(base_env, MARINER_UI_MODEL="iPhone 18 Pro")
            effective, plan = gate_scheduler.effective_policy(policy, options, env)
            self.assertEqual(
                plan.ui_model_identifier,
                "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
            )
            ui = gate_scheduler.spec_map(effective)["ui-test"]
            paths = gate_scheduler.resolved_build_paths(ui, root, env, plan)
            self.assertEqual(
                paths,
                [
                    (root / ".build/DerivedDataUI-"
                     "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro").resolve(
                        strict=False
                    )
                ],
            )
            explicit = dict(env, MARINER_UI_DERIVED_DATA="custom-ui-derived")
            effective, plan = gate_scheduler.effective_policy(
                policy, options, explicit
            )
            self.assertIsNone(plan.ui_model_identifier)
            ui = gate_scheduler.spec_map(effective)["ui-test"]
            self.assertEqual(
                gate_scheduler.resolved_build_paths(ui, root, explicit, plan),
                [(root / "custom-ui-derived").resolve(strict=False)],
            )
            unknown = dict(env, MARINER_UI_MODEL="Unknown Device")
            effective, plan = gate_scheduler.effective_policy(
                policy, options, unknown
            )
            self.assertIsNone(plan.ui_model_identifier)
            ui = gate_scheduler.spec_map(effective)["ui-test"]
            self.assertEqual(
                gate_scheduler.resolved_build_paths(ui, root, unknown, plan),
                [(root / ".build/DerivedDataUI").resolve(strict=False)],
            )

    def test_case_insensitive_path_collision_handling(self):
        with patch.object(
            gate_scheduler, "path_case_insensitive", return_value=True
        ):
            self.assertTrue(
                gate_scheduler.paths_overlap(
                    Path("/tmp/root/.build/DerivedData"),
                    Path("/tmp/root/.build/deriveddata"),
                )
            )
            self.assertTrue(
                gate_scheduler.paths_overlap(
                    Path("/tmp/root/.build"),
                    Path("/tmp/root/.BUILD/DerivedData"),
                )
            )
            self.assertFalse(
                gate_scheduler.paths_overlap(
                    Path("/tmp/root/.build/DerivedData"),
                    Path("/tmp/root/.build/DerivedDataTests"),
                )
            )

    def test_effective_policy_opt_in_shared_build_pairs(self):
        policy = gate_scheduler.build_default_policy(FAKE_HARDWARE)
        environment = {"HOME": "/tmp/home"}
        all_gates = ("ios-build", "ios-test", "macos-build", "macos-test", "guards")
        off = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=all_gates,
        )
        effective, plan = gate_scheduler.effective_policy(policy, off, environment)
        specs = gate_scheduler.spec_map(effective)
        self.assertEqual(plan.enabled_plans, ())
        self.assertEqual(specs["ios-test"].depends_on, ())
        self.assertEqual(specs["macos-test"].depends_on, ())
        self.assertIsNone(plan.plan_for_gate("ios-build"))
        self.assertEqual(specs["ios-build"].cache_paths, (".build/DerivedData",))

        on = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=all_gates,
            benchmark_shared_build=True,
        )
        effective, plan = gate_scheduler.effective_policy(policy, on, environment)
        specs = gate_scheduler.spec_map(effective)
        self.assertEqual(plan.enabled_plans, ("ios-debug-sim", "mac-debug"))
        self.assertEqual(plan.plan_env_text, "ios-debug-sim,mac-debug")
        self.assertEqual(specs["ios-test"].depends_on, ("ios-build",))
        self.assertEqual(specs["macos-test"].depends_on, ("macos-build",))
        for gate in ("ios-build", "ios-test", "macos-build", "macos-test"):
            self.assertEqual(plan.plan_for_gate(gate), "ios-debug-sim,mac-debug")
        self.assertIsNone(plan.plan_for_gate("guards"))
        self.assertEqual(
            specs["ios-build"].cache_paths, (".build/DerivedDataTests",)
        )

        ios_only = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=("ios-build", "ios-test", "macos-build"),
            benchmark_shared_build=True,
        )
        effective, plan = gate_scheduler.effective_policy(policy, ios_only, environment)
        specs = gate_scheduler.spec_map(effective)
        self.assertEqual(plan.enabled_plans, ("ios-debug-sim",))
        self.assertEqual(plan.plan_for_gate("ios-build"), "ios-debug-sim")
        self.assertIsNone(plan.plan_for_gate("macos-build"))
        self.assertEqual(specs["macos-test"].depends_on, ())

        unpaired = gate_scheduler.RunOptions(
            root=Path("/tmp/root"),
            logs=Path("/tmp/root/.build/verify-logs"),
            gates=("ios-build",),
            benchmark_shared_build=True,
        )
        effective, plan = gate_scheduler.effective_policy(policy, unpaired, environment)
        specs = gate_scheduler.spec_map(effective)
        self.assertEqual(plan.enabled_plans, ())
        self.assertIsNone(plan.plan_for_gate("ios-build"))
        self.assertEqual(specs["ios-build"].cache_paths, (".build/DerivedData",))
        self.assertEqual(specs["ios-test"].depends_on, ())

    def test_gate_env_generates_fresh_run_id_and_scrubs_parent_plan(self):
        env = {
            "PATH": "/usr/bin",
            "MARINER_SHARED_BUILD_PLAN": "ios-debug-sim,mac-debug",
            "MARINER_VERIFY_RUN_ID": "stale-parent",
        }
        plain = gate_scheduler.gate_env(env, "guards", "run-fresh", None)
        self.assertEqual(plain["MARINER_VERIFY_RUN_ID"], "run-fresh")
        self.assertNotIn("MARINER_SHARED_BUILD_PLAN", plain)
        paired = gate_scheduler.gate_env(
            env, "ios-build", "run-fresh", "ios-debug-sim"
        )
        self.assertEqual(paired["MARINER_SHARED_BUILD_PLAN"], "ios-debug-sim")
        self.assertEqual(paired["MARINER_VERIFY_RUN_ID"], "run-fresh")
        self.assertEqual(paired["MARINER_VERIFY_GATE"], "ios-build")

    def test_canonical_derived_data_collisions_rejected_including_ui_override(self):
        policy = gate_scheduler.build_default_policy(FAKE_HARDWARE)
        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            (root / ".build").mkdir(exist_ok=True)
            (root / ".build/DerivedDataRelease").mkdir()
            symlink = root / "ui-link"
            symlink.symlink_to(root / ".build/DerivedDataRelease")

            def collisions(gates, derived=None, benchmark=False, extra=None):
                env = schedule_environment(root)
                if derived is not None:
                    env["MARINER_UI_DERIVED_DATA"] = derived
                if extra:
                    env.update(extra)
                options = gate_scheduler.RunOptions(
                    root=root,
                    logs=root / ".build/verify-logs",
                    gates=tuple(gates),
                    benchmark_shared_build=benchmark,
                )
                effective, plan = gate_scheduler.effective_policy(policy, options, env)
                return gate_scheduler.derived_collisions(
                    effective, options, root, env, plan
                )

            cases = [
                (".build/DerivedData", ("ui-test", "ios-build"), False),
                (".build/deriveddata", ("ui-test", "ios-build"), False),
                (".build/DERIVEDDATATests", ("ui-test", "ios-test"), False),
                (str(root / ".build/foo/../DerivedDataTests"), ("ui-test", "ios-test"), False),
                (str(symlink), ("ui-test", "release-build"), False),
                (".build", ("ui-test", "ios-build"), False),
                (".build/swiftpm/kit-test", ("ui-test", "kit-test"), False),
                (
                    ".build/DerivedDataMacTests",
                    ("ui-test", "macos-test"),
                    False,
                    {"GITHUB_ACTIONS": "true"},
                ),
            ]
            for case in cases:
                derived, gates, benchmark = case[:3]
                extra = case[3] if len(case) > 3 else None
                with self.subTest(derived=derived, gates=gates):
                    self.assertTrue(
                        collisions(gates, derived, benchmark, extra),
                        (derived, gates),
                    )
            self.assertEqual(
                collisions(("ui-test", "ios-build"), ".build/DerivedDataUI", False),
                [],
            )
            self.assertEqual(
                collisions(("ios-build", "ios-test"), benchmark=True), []
            )
            self.assertEqual(
                collisions(("macos-build", "macos-test"), benchmark=True), []
            )

    def make_task(self, name, spec):
        return gate_scheduler.Task(
            spec=spec,
            index=0,
            script=f"scripts/verify/{name}.sh",
            log_path=Path("/tmp") / f"{name}.log",
        )

    def test_can_start_enforces_locks_conflicts_jobs_and_resources(self):
        a = gate_scheduler.GateSpec("a", 1, cpu=2, memory_mb=100)
        b = gate_scheduler.GateSpec(
            "b", 2, cpu=2, memory_mb=200, locks=("shared",)
        )
        c = gate_scheduler.GateSpec(
            "c", 3, cpu=3, memory_mb=200, locks=("shared",)
        )
        d = gate_scheduler.GateSpec("d", 4, cpu=1, memory_mb=50)
        gui = gate_scheduler.GateSpec(
            "gui", 5, cpu=1, memory_mb=50, conflicts_with=("d",)
        )
        policy = gate_scheduler.Policy(
            cpu_capacity=4,
            memory_capacity_mb=300,
            specs=(a, b, c, d, gui),
        )
        ta = self.make_task("a", a)
        tb = self.make_task("b", b)
        tc = self.make_task("c", c)
        td = self.make_task("d", d)
        tgui = self.make_task("gui", gui)
        self.assertTrue(gate_scheduler.can_start(ta, [], policy, None))
        self.assertFalse(gate_scheduler.can_start(tc, [ta], policy, None))
        self.assertTrue(gate_scheduler.can_start(tb, [ta], policy, None))
        self.assertFalse(gate_scheduler.can_start(td, [ta, tb], policy, None))
        duplicate = self.make_task("a", a)
        self.assertFalse(gate_scheduler.can_start(duplicate, [ta], policy, None))
        self.assertFalse(gate_scheduler.can_start(tb, [tc], policy, None))
        self.assertFalse(gate_scheduler.can_start(tgui, [td], policy, None))
        self.assertFalse(gate_scheduler.can_start(td, [tgui], policy, None))
        self.assertTrue(gate_scheduler.can_start(td, [], policy, 1))
        self.assertFalse(gate_scheduler.can_start(td, [ta], policy, 1))
        small = gate_scheduler.Policy(cpu_capacity=1, memory_capacity_mb=50, specs=(c,))
        self.assertTrue(gate_scheduler.can_start(tc, [], small, None))

    def test_signal_group_eperm_fallback_never_assumes_success(self):
        with patch.object(gate_scheduler.os, "killpg", side_effect=PermissionError("denied")), patch.object(
            gate_scheduler, "process_group_members", return_value=[123]
        ), patch.object(gate_scheduler.os, "kill") as kill:
            self.assertEqual(gate_scheduler.signal_group(99, signal.SIGTERM), (True, None))
            kill.assert_called_once_with(123, signal.SIGTERM)
        with patch.object(gate_scheduler.os, "killpg", side_effect=PermissionError("denied")), patch.object(
            gate_scheduler, "process_group_members", return_value=[123, 456]
        ), patch.object(gate_scheduler.os, "kill", side_effect=PermissionError("denied")):
            ok, error = gate_scheduler.signal_group(99, signal.SIGKILL)
            self.assertFalse(ok)
            self.assertIn("pid 123", str(error))
        with patch.object(gate_scheduler.os, "killpg", side_effect=PermissionError("denied")), patch.object(
            gate_scheduler, "process_group_members", side_effect=RuntimeError("ps failed")
        ):
            ok, error = gate_scheduler.signal_group(99, signal.SIGKILL)
            self.assertFalse(ok)
            self.assertIn("ps failed", str(error))
        with patch.object(gate_scheduler.os, "killpg", side_effect=PermissionError("denied")), patch.object(
            gate_scheduler, "process_group_members", return_value=[123]
        ):
            gone, error = gate_scheduler.group_gone(99)
            self.assertFalse(gone)
            self.assertIsNone(error)
        with patch.object(gate_scheduler.os, "killpg", side_effect=PermissionError("denied")), patch.object(
            gate_scheduler, "process_group_members", side_effect=RuntimeError("ps failed")
        ):
            gone, error = gate_scheduler.group_gone(99)
            self.assertFalse(gone)
            self.assertIn("ps failed", str(error))


class DependencyAndBuildPlanTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = make_schedule_root(self.temp.name)
        self.specs = (
            gate_scheduler.GateSpec("a", 1, cpu=1, memory_mb=10),
            gate_scheduler.GateSpec(
                "b", 2, cpu=1, memory_mb=10, depends_on=("a",)
            ),
            gate_scheduler.GateSpec("c", 3, cpu=1, memory_mb=10),
        )
        self.policy = gate_scheduler.Policy(
            cpu_capacity=4,
            memory_capacity_mb=100,
            specs=self.specs,
            hardware=FAKE_HARDWARE,
        )

    def test_dependency_orders_before_start_and_consumer_runs_after_producer_failure(self):
        write_gate(self.root, "a", exit_code=4, events=True)
        write_gate(self.root, "b", events=True)
        write_gate(self.root, "c")
        code, out, err = run_inproc(
            self.root, ("b", "c", "a"), policy=self.policy
        )
        self.assertEqual(code, 1)
        manifest = read_manifest(self.root)
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(by_name["a"]["status"], "failed")
        self.assertEqual(by_name["b"]["status"], "passed")
        self.assertEqual(by_name["c"]["status"], "passed")
        intervals = {
            gate: (start, end)
            for gate, start, end in intervals_from_events(parse_events(self.root))
        }
        self.assertGreaterEqual(intervals["b"][0], intervals["a"][1] - 0.02)
        self.assertIn("FAIL  a", err)
        self.assertIn("PASS  b", out)
        self.assertNotIn("OK -- all selected gates passed.", out)

    def test_benchmark_pair_failure_still_runs_consumer_and_fails_on_stale_receipt(self):
        shared = self.root / ".build/DerivedDataTests"
        receipt = shared / ".mariner-gate-receipt-ios-build"
        shared.mkdir(parents=True, exist_ok=True)
        receipt.write_text("gate=ios-build\nrun=stale-run\n", encoding="utf-8")
        write_gate(
            self.root,
            "ios-build",
            exit_code=1,
            events=True,
            env_dump=True,
        )
        write_gate(
            self.root,
            "ios-test",
            exit_code=1,
            events=True,
            env_dump=True,
            extra=(
                f"if [ -f '{receipt}' ] && grep -qx \"run=$MARINER_VERIFY_RUN_ID\" '{receipt}'; then "
                f"echo fresh > '{self.root / '.build/receipt-check'}'; "
                "else "
                f"echo stale > '{self.root / '.build/receipt-check'}'; "
                "echo 'ERROR: stale receipt for ios-build' >&2; "
                "fi"
            ),
        )
        code, out, err = run_inproc(
            self.root,
            ("ios-test", "ios-build"),
            benchmark_shared_build=True,
        )
        self.assertEqual(code, 1)
        manifest = read_manifest(self.root)
        build = gate_entry(manifest, "ios-build")
        test = gate_entry(manifest, "ios-test")
        self.assertEqual(build["status"], "failed")
        # The consumer is never skipped after a producer failure, but it fails
        # explicitly on the stale synthetic receipt.
        self.assertEqual(test["status"], "failed")
        self.assertIn("FAIL  ios-test", err)
        self.assertIn("stale receipt for ios-build", err)
        self.assertEqual(
            (self.root / ".build/receipt-check").read_text().strip(), "stale"
        )
        intervals = {
            gate: (start, end)
            for gate, start, end in intervals_from_events(parse_events(self.root))
        }
        self.assertGreaterEqual(intervals["ios-test"][0], intervals["ios-build"][1] - 0.02)
        build_env = read_env_dump(self.root, "ios-build")
        test_env = read_env_dump(self.root, "ios-test")
        self.assertEqual(build_env["plan"], "ios-debug-sim")
        self.assertEqual(test_env["plan"], "ios-debug-sim")
        self.assertEqual(build_env["run_id"], test_env["run_id"])
        self.assertRegex(build_env["run_id"], r"^[A-Za-z0-9._-]+$")
        self.assertEqual(build_env["run_id"], manifest["run_id"])
        self.assertEqual(
            gate_entry(manifest, "ios-test")["depends_on"], ["ios-build"]
        )
        self.assertEqual(
            gate_entry(manifest, "ios-test")["shared_build_plan"], "ios-debug-sim"
        )

    def test_benchmark_pair_success_writes_and_consumes_matching_receipt(self):
        shared = self.root / ".build/DerivedDataTests"
        receipt = shared / ".mariner-gate-receipt-ios-build"
        shared.mkdir(parents=True, exist_ok=True)
        write_gate(
            self.root,
            "ios-build",
            exit_code=0,
            env_dump=True,
            extra=(
                "printf 'gate=ios-build\\nrun=%s\\n' \"$MARINER_VERIFY_RUN_ID\" > "
                f"'{receipt}'"
            ),
        )
        write_gate(
            self.root,
            "ios-test",
            env_dump=True,
            extra=(
                f"if [ -f '{receipt}' ] && grep -qx \"run=$MARINER_VERIFY_RUN_ID\" '{receipt}'; then "
                f"echo fresh > '{self.root / '.build/receipt-check'}'; "
                "else "
                f"echo stale > '{self.root / '.build/receipt-check'}'; "
                "fi"
            ),
        )
        code, out, err = run_inproc(
            self.root,
            ("ios-test", "ios-build"),
            benchmark_shared_build=True,
        )
        self.assertEqual(code, 0, err)
        self.assertEqual(
            (self.root / ".build/receipt-check").read_text().strip(), "fresh"
        )
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "passed")
        self.assertEqual(
            manifest["invocation"]["shared_build_plans"], ["ios-debug-sim"]
        )
        self.assertIn("OK -- all selected gates passed.", out)

    def test_benchmark_mac_pair_uses_hosted_shared_path_and_receipt(self):
        hosted_hash = __import__("hashlib").sha256(
            str(self.root.resolve()).encode("utf-8")
        ).hexdigest()[:16]
        hosted = self.root / "home/Library/Developer/Xcode/DerivedData" / f"MarinerMacTests-{hosted_hash}"
        receipt = hosted / ".mariner-gate-receipt-macos-build"
        hosted.mkdir(parents=True, exist_ok=True)
        write_gate(
            self.root,
            "macos-build",
            events=True,
            env_dump=True,
            extra=(
                "printf 'gate=macos-build\\nrun=%s\\n' \"$MARINER_VERIFY_RUN_ID\" > "
                f"'{receipt}'"
            ),
        )
        write_gate(
            self.root,
            "macos-test",
            events=True,
            env_dump=True,
            extra=(
                "if [ -f "
                f"'{receipt}' ] && grep -qx \"run=$MARINER_VERIFY_RUN_ID\" '{receipt}'; then "
                f"echo fresh > '{self.root / '.build/mac-receipt-check'}'; "
                "else "
                f"echo stale > '{self.root / '.build/mac-receipt-check'}'; "
                "fi"
            ),
        )
        code, _out, err = run_inproc(
            self.root,
            ("macos-test", "macos-build"),
            benchmark_shared_build=True,
        )
        self.assertEqual(code, 0, err)
        self.assertEqual(
            (self.root / ".build/mac-receipt-check").read_text().strip(), "fresh"
        )
        macos_build_env = read_env_dump(self.root, "macos-build")
        macos_test_env = read_env_dump(self.root, "macos-test")
        self.assertEqual(macos_build_env["plan"], "mac-debug")
        self.assertEqual(macos_test_env["plan"], "mac-debug")
        self.assertEqual(macos_build_env["run_id"], macos_test_env["run_id"])
        intervals = {
            gate: (start, end)
            for gate, start, end in intervals_from_events(parse_events(self.root))
        }
        self.assertGreaterEqual(
            intervals["macos-test"][0], intervals["macos-build"][1] - 0.02
        )


    def test_serial_benchmark_order_rejects_reversed_pair_and_accepts_forward(self):
        for name in ("ios-build", "ios-test"):
            write_gate(self.root, name, events=True, env_dump=True)
        for name in ("macos-build", "macos-test"):
            write_gate(self.root, name, env_dump=True)
        for gates, producer, consumer, options in (
            (("ios-test", "ios-build"), "ios-build", "ios-test", {"serial": True}),
            (("ios-test", "ios-build"), "ios-build", "ios-test", {"jobs": 1}),
            (("macos-test", "macos-build"), "macos-build", "macos-test", {"serial": True}),
        ):
            with self.subTest(gates=gates, options=options):
                code, _out, err = run_inproc(
                    self.root,
                    gates,
                    benchmark_shared_build=True,
                    **options,
                )
                self.assertEqual(code, 2)
                self.assertIn(
                    f"serial benchmark mode requires {producer} before {consumer}",
                    err,
                )
                self.assertFalse((self.root / ".build/verify-logs/manifest.json").exists())
                self.assertFalse((self.root / ".build/test-events.log").exists())
        code, out, err = run_inproc(
            self.root,
            ("ios-build", "ios-test"),
            benchmark_shared_build=True,
            serial=True,
        )
        self.assertEqual(code, 0, err)
        self.assertIn("OK -- all selected gates passed.", out)
        intervals = intervals_from_events(parse_events(self.root))
        self.assertEqual(
            [gate for gate, _start, _end in intervals],
            ["ios-build", "ios-test"],
        )
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["mode"], "serial")
        self.assertEqual(manifest["invocation"]["shared_build_plans"], ["ios-debug-sim"])


class LogEvidenceAndManifestTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = make_schedule_root(self.temp.name)

    def test_empty_unreadable_irregular_and_stale_logs_fail_closed(self):
        write_gate(self.root, "guards", echo=False, extra=":", ui_lease=False)
        code, out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 1)
        gate = gate_entry(read_manifest(self.root), "guards")
        self.assertEqual(gate["status"], "failed")
        self.assertEqual(gate["log_evidence"]["error"], "gate log is empty")
        self.assertNotIn("OK -- all selected gates passed.", out)

        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            write_gate(
                root,
                "guards",
                extra="chmod 000 .build/verify-logs/guards.log",
            )
            try:
                code, _out, err = run_inproc(root, ("guards",))
            finally:
                log_path = root / ".build/verify-logs/guards.log"
                if log_path.exists():
                    os.chmod(log_path, 0o644)
            self.assertEqual(code, 1)
            gate = gate_entry(read_manifest(root), "guards")
            self.assertEqual(gate["status"], "failed")
            self.assertIn("not readable", gate["failure_reason"])

        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            logs = root / ".build/verify-logs"
            logs.mkdir(parents=True, exist_ok=True)
            target = root / "stale-target"
            target.write_text("STALE\n", encoding="utf-8")
            (logs / "guards.log").symlink_to(target)
            write_gate(root, "guards", env_dump=True)
            code, _out, err = run_inproc(root, ("guards",))
            self.assertEqual(code, 1)
            self.assertEqual(target.read_text(encoding="utf-8"), "STALE\n")
            self.assertFalse((root / ".build/env-guards").exists())
            gate = gate_entry(read_manifest(root), "guards")
            self.assertEqual(gate["status"], "failed")
            self.assertIn("not a regular file", gate["failure_reason"])

        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            logs = root / ".build/verify-logs"
            logs.mkdir(parents=True, exist_ok=True)
            (logs / "guards.log").write_text("STALE PASS\n", encoding="utf-8")
            write_gate(root, "guards", echo=False, extra=":", ui_lease=False)
            code, _out, _err = run_inproc(root, ("guards",))
            self.assertEqual(code, 1)
            self.assertEqual((logs / "guards.log").read_text(encoding="utf-8"), "")
            self.assertNotIn(
                "STALE",
                (root / ".build/verify-logs/manifest.json").read_text(encoding="utf-8"),
            )

    def test_final_verdict_checks_same_sha_and_size_after_completion(self):
        mutations = {
            "same size changed bytes": "printf 'BBBB' > .build/verify-logs/guards.log",
            "size changed": "printf 'BBBBBBBBBB' > .build/verify-logs/guards.log",
            "deleted": "rm -f .build/verify-logs/guards.log",
        }
        for label, mutation in mutations.items():
            with self.subTest(label=label), tempfile.TemporaryDirectory() as temp:
                root = make_schedule_root(temp)
                write_gate(
                    root,
                    "guards",
                    echo=False,
                    extra="printf 'AAAA'",
                    ui_lease=False,
                )
                write_gate(
                    root,
                    "kit-test",
                    echo=False,
                    extra=f"{mutation}; printf 'test-log'",
                    ui_lease=False,
                )
                code, _out, _err = run_inproc(
                    root, ("guards", "kit-test"), serial=True
                )
                self.assertEqual(code, 1)
                manifest = read_manifest(root)
                guards = gate_entry(manifest, "guards")
                self.assertEqual(guards["status"], "failed")
                self.assertFalse(guards["log_final_verified"])
                self.assertTrue(manifest["evidence_failures"])
                self.assertFalse(manifest["evidence_verified"])
                self.assertEqual(gate_entry(manifest, "kit-test")["status"], "passed")

    def test_running_manifest_snapshot_cache_roots_and_atomic_files(self):
        write_gate(
            self.root,
            "guards",
            sleep=0.08,
            extra="cp .build/verify-logs/manifest.json .build/running-manifest.json",
        )
        code, _out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 0, err)
        running = json.loads(
            (self.root / ".build/running-manifest.json").read_text(encoding="utf-8")
        )
        self.assertEqual(running["status"], "running")
        self.assertIsNone(running["finished_at"])
        self.assertEqual(running["gates"][0]["status"], "running")
        final = read_manifest(self.root)
        self.assertEqual(final["run_id"], running["run_id"])
        self.assertEqual(final["status"], "passed")
        self.assertIn("Cold/warm", final["cold_warm"]["note"])
        notes = " ".join(final["notes"])
        self.assertIn("SIGKILL cannot be caught", notes)
        self.assertIn("never signals or deletes", notes)
        self.assertEqual(list((self.root / ".build/verify-logs").glob(".manifest.json.*.tmp")), [])

        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            write_gate(
                root,
                "kit-test",
                extra="mkdir -p .build/swiftpm/kit-test",
            )
            write_gate(root, "coverage")
            code, _out, err = run_inproc(root, ("kit-test", "coverage"))
            self.assertEqual(code, 0, err)
            manifest = read_manifest(root)
            self.assertEqual(manifest["cold_warm"]["run_class"], "cold")
            self.assertFalse(manifest["cold_warm"]["gates"]["kit-test"]["warm"])
            self.assertFalse(manifest["cold_warm"]["gates"]["coverage"]["warm"])
            shutil.rmtree(root / ".build/swiftpm/kit-test")
            (root / ".build/swiftpm/coverage").mkdir(parents=True)
            code, _out, err = run_inproc(root, ("kit-test", "coverage"))
            self.assertEqual(code, 0, err)
            manifest = read_manifest(root)
            self.assertEqual(manifest["cold_warm"]["run_class"], "mixed")
            self.assertFalse(manifest["cold_warm"]["gates"]["kit-test"]["warm"])
            self.assertTrue(manifest["cold_warm"]["gates"]["coverage"]["warm"])

    def test_manifest_records_fixed_resources_without_redundant_policy_table(self):
        write_gate(self.root, "guards")
        write_gate(self.root, "ios-build")
        env = dict(REMOVED_TUNING_ENV, HOME=str(self.root / "home"))
        code, _out, err = run_inproc(
            self.root, ("guards", "ios-build"), environment=env
        )
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["cpu_capacity"], 8)
        self.assertEqual(manifest["concurrency"]["memory_capacity_mb"], 18432)
        self.assertEqual(
            manifest["resource_policy"],
            {"cpu_unit": "vCPU share", "memory_unit": "MiB"},
        )
        self.assertNotIn("calibration", manifest["resource_policy"])
        by_name = {gate["name"]: gate for gate in manifest["gates"]}
        self.assertEqual(manifest["selection"]["order"], ["guards", "ios-build"])
        self.assertEqual(
            by_name["guards"]["resources"], {"cpu": 1, "memory_mb": 256}
        )
        self.assertEqual(
            by_name["ios-build"]["resources"], {"cpu": 3, "memory_mb": 4096}
        )
        self.assertEqual(by_name["ios-build"]["priority"], 40)
        self.assertIn("ios-simulator-debug", by_name["ios-build"]["locks"])

    def test_cache_snapshot_includes_only_selected_gates(self):
        write_gate(self.root, "kit-test")
        write_gate(self.root, "ios-build")
        write_gate(self.root, "guards")
        (self.root / ".build/DerivedData").mkdir(parents=True, exist_ok=True)
        (self.root / ".build/DerivedDataUI").mkdir(parents=True, exist_ok=True)
        code, _out, err = run_inproc(self.root, ("kit-test",))
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        self.assertEqual(list(manifest["cold_warm"]["gates"]), ["kit-test"])
        self.assertEqual(manifest["cold_warm"]["run_class"], "cold")
        code, _out, err = run_inproc(self.root, ("ios-build",))
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        self.assertEqual(list(manifest["cold_warm"]["gates"]), ["ios-build"])
        self.assertEqual(manifest["cold_warm"]["run_class"], "warm")
        code, _out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        self.assertEqual(list(manifest["cold_warm"]["gates"]), ["guards"])
        self.assertEqual(manifest["cold_warm"]["run_class"], "not_applicable")

    def test_transient_manifest_write_failure_is_sticky_and_fails_closed(self):
        write_gate(self.root, "guards")
        real_write = gate_scheduler.atomic_write_json
        calls = {"count": 0}

        def flaky_write(path, payload):
            calls["count"] += 1
            if calls["count"] == 2:
                raise OSError("transient manifest write failure")
            return real_write(path, payload)

        with patch.object(gate_scheduler, "atomic_write_json", side_effect=flaky_write):
            code, out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 2, err)
        self.assertNotIn("OK -- all selected gates passed.", out)
        self.assertIn("cannot write manifest", err)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "failed")
        self.assertEqual(manifest["exit_code"], 2)
        self.assertTrue(manifest["manifest_write_failed"])
        self.assertTrue(manifest["manifest_write_failures"])
        self.assertEqual(gate_entry(manifest, "guards")["status"], "passed")

        # A single transient failure on the final manifest write is retried
        # immediately with the sticky failure state recorded.
        write_gate(self.root, "guards")
        calls["count"] = 0
        failed_final = {"done": False}

        def flaky_final(path, payload):
            if payload.get("status") == "passed" and not failed_final["done"]:
                failed_final["done"] = True
                raise OSError("transient final manifest write failure")
            return real_write(path, payload)

        with patch.object(
            gate_scheduler, "atomic_write_json", side_effect=flaky_final
        ):
            code, out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 2, err)
        self.assertNotIn("OK -- all selected gates passed.", out)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "failed")
        self.assertEqual(manifest["exit_code"], 2)
        self.assertTrue(manifest["manifest_write_failed"])
        self.assertTrue(manifest["manifest_write_failures"])
        self.assertTrue(failed_final["done"])

    def test_final_manifest_write_failure_is_not_green(self):
        write_gate(self.root, "guards")
        real_write = gate_scheduler.atomic_write_json
        calls = {"count": 0}

        def fail_after_initial(path, payload):
            calls["count"] += 1
            if calls["count"] >= 2:
                raise OSError("final manifest write failure")
            return real_write(path, payload)

        with patch.object(
            gate_scheduler, "atomic_write_json", side_effect=fail_after_initial
        ):
            code, out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 2, err)
        self.assertNotIn("OK -- all selected gates passed.", out)
        manifest = read_manifest(self.root)
        self.assertNotEqual(manifest["status"], "passed")
        self.assertEqual(manifest["status"], "running")


class UiLeaseAndInterruptionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = make_schedule_root(self.temp.name, with_scheduler=True)

    def test_valid_ui_cleanup_lease_required_to_pass(self):
        write_gate(self.root, "ui-test", ui_lease=True)
        code, out, err = run_inproc(self.root, ("ui-test",))
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        ui = gate_entry(manifest, "ui-test")
        self.assertEqual(ui["status"], "passed")
        self.assertTrue(ui["ui_lease"]["valid"])
        self.assertTrue(ui["ui_lease"]["cleanup_confirmed"])
        self.assertFalse(manifest["cleanup_unconfirmed"])

        cases = {
            "missing": None,
            "wrong_run": "printf '{\"run_id\":\"other-run\",\"cleanup_confirmed\":true}\\n' > "
            '".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "not_confirmed": "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":false}\\n' "
            '"$MARINER_VERIFY_RUN_ID" > ".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "string_true": "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":\"true\"}\\n' "
            '"$MARINER_VERIFY_RUN_ID" > ".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "unresolved": (
                "printf '%s\\n' \"{\\\"run_id\\\":\\\"$MARINER_VERIFY_RUN_ID\\\","
                "\\\"cleanup_confirmed\\\":true,\\\"unresolved_children\\\":[\\\"pid=1\\\"],"
                "\\\"unresolved_simulators\\\":[]}\" > "
                '".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"'
            ),
            "missing_arrays": "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":true}\\n' "
            '"$MARINER_VERIFY_RUN_ID" > ".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "missing_children": "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":true,"
            '"unresolved_simulators":[]}\\n\' '
            '"$MARINER_VERIFY_RUN_ID" > ".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "missing_simulators": "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":true,"
            '"unresolved_children\":[]}\\n\' '
            '"$MARINER_VERIFY_RUN_ID" > ".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "nonempty_children": (
                "printf '%s\\n' \"{\\\"run_id\\\":\\\"$MARINER_VERIFY_RUN_ID\\\","
                "\\\"cleanup_confirmed\\\":true,\\\"unresolved_children\\\":[\\\"pid=1\\\"],"
                "\\\"unresolved_simulators\\\":[]}\" > "
                '".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"'
            ),
            "nonempty_simulators": (
                "printf '%s\\n' \"{\\\"run_id\\\":\\\"$MARINER_VERIFY_RUN_ID\\\","
                "\\\"cleanup_confirmed\\\":true,\\\"unresolved_children\\\":[],"
                "\\\"unresolved_simulators\\\":[\\\"SIM-1\\\"]}\" > "
                '".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"'
            ),
            "wrong_type": "printf '{\"run_id\":\"%s\",\"cleanup_confirmed\":true,"
            '"unresolved_children":[],"unresolved_simulators":"none"}\\n\' '
            '"$MARINER_VERIFY_RUN_ID" > ".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
            "malformed": "printf 'not-json' > "
            '".build/verify-logs/ui-leases/$MARINER_VERIFY_RUN_ID.json"',
        }
        for label, body in cases.items():
            with self.subTest(label=label), tempfile.TemporaryDirectory() as temp:
                root = make_schedule_root(temp)
                write_gate(
                    root,
                    "ui-test",
                    ui_lease=False,
                    extra=body or "",
                )
                code, out, err = run_inproc(root, ("ui-test",))
                self.assertEqual(code, 1)
                self.assertNotIn("OK -- all selected gates passed.", out)
                manifest = read_manifest(root)
                ui = gate_entry(manifest, "ui-test")
                self.assertEqual(ui["status"], "failed")
                self.assertFalse(ui["ui_lease"]["valid"])
                self.assertIn("UI cleanup lease", ui["failure_reason"])
                if label in ("missing_arrays", "missing_children", "missing_simulators"):
                    self.assertIn(
                        "must include unresolved_children and unresolved_simulators arrays",
                        ui["failure_reason"],
                    )
                elif label in ("unresolved", "nonempty_children", "nonempty_simulators"):
                    self.assertIn("unresolved resources", ui["failure_reason"])
                elif label == "wrong_type":
                    self.assertIn("must be lists", ui["failure_reason"])
                self.assertTrue(manifest["cleanup_unconfirmed"])
                self.assertTrue(manifest["cleanup_failures"])
                self.assertIn("cleanup unconfirmed", err)

    def test_ui_lease_changed_after_completion_fails_final_verdict(self):
        write_gate(self.root, "ui-test")
        write_gate(
            self.root,
            "guards",
            echo=False,
            extra=(
                "lease=$(ls .build/verify-logs/ui-leases/*.json); "
                "printf '%s\\n' \"{\\\"run_id\\\":\\\"$MARINER_VERIFY_RUN_ID\\\","
                '\\"cleanup_confirmed\\":true,\\"unresolved_children\\":[],'
                '\\"unresolved_simulators\\":[],\\"extra\\":\\"x\\"}" > "$lease"; '
                "printf 'guards-log'"
            ),
        )
        code, out, err = run_inproc(
            self.root, ("ui-test", "guards"), serial=True
        )
        self.assertEqual(code, 1)
        self.assertNotIn("OK -- all selected gates passed.", out)
        manifest = read_manifest(self.root)
        ui = gate_entry(manifest, "ui-test")
        self.assertEqual(ui["status"], "failed")
        self.assertTrue(
            any("lease" in item["reason"] for item in manifest["evidence_failures"])
        )
        self.assertFalse(manifest["evidence_verified"])

    def test_nested_session_cancellation_waits_for_cleanup_and_valid_lease(self):
        nested_source = """import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

root = Path.cwd()
run_id = os.environ["MARINER_VERIFY_RUN_ID"]
nested = subprocess.Popen(["sleep", "60"], start_new_session=True)
Path(".build/nested-child.pid").write_text(f"{nested.pid}\\n", encoding="utf-8")
stop = {"requested": False}

def handler(signum, frame):
    stop["requested"] = True

signal.signal(signal.SIGTERM, handler)
signal.signal(signal.SIGINT, handler)
Path(".build/nested-started").write_text("started\\n", encoding="utf-8")
while not stop["requested"]:
    time.sleep(0.02)
Path(".build/nested-cleanup-start").write_text("start\\n", encoding="utf-8")
time.sleep(0.35)
os.killpg(nested.pid, signal.SIGTERM)
nested.wait(timeout=2)
Path(".build/nested-cleanup-done").write_text("done\\n", encoding="utf-8")
lease = Path(".build/verify-logs/ui-leases") / f"{run_id}.json"
lease.parent.mkdir(parents=True, exist_ok=True)
lease.write_text(json.dumps({"run_id": run_id, "cleanup_confirmed": True, "unresolved_children": [], "unresolved_simulators": []}) + "\\n", encoding="utf-8")
sys.exit(1)
"""
        write_executable(self.root / "nested_ui.py", nested_source)
        write_gate(
            self.root,
            "ui-test",
            ui_lease=False,
            extra="python3 -B nested_ui.py",
        )
        process = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.root / ".build/verify-logs"),
                "--cancel-grace",
                "3.0",
                "--",
                "ui-test",
            ],
            cwd=self.root,
            env=schedule_environment(self.root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            self.assertTrue(
                wait_until(lambda: (self.root / ".build/nested-started").exists(), timeout=5)
            )
            process.send_signal(signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=8)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
        self.assertEqual(process.returncode, 143, stderr)
        self.assertNotIn("OK -- all selected gates passed.", stdout)
        self.assertIn("Verification interrupted by SIGTERM.", stderr)
        self.assertTrue((self.root / ".build/nested-cleanup-done").exists())
        nested_pid = int((self.root / ".build/nested-child.pid").read_text().strip())
        self.assertTrue(wait_until(lambda: not process_alive(nested_pid), timeout=2))
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "interrupted")
        ui = gate_entry(manifest, "ui-test")
        self.assertEqual(ui["status"], "cancelled")
        self.assertTrue(ui["ui_lease"]["valid"])
        self.assertFalse(ui["cleanup_unconfirmed"])
        self.assertFalse(manifest["cleanup_unconfirmed"])
        self.assertEqual(manifest["cleanup_failures"], [])

    def test_missing_lease_after_cancellation_reports_unconfirmed_cleanup(self):
        write_gate(
            self.root,
            "ui-test",
            ui_lease=False,
            extra=(
                "trap 'exit 0' TERM; "
                "echo started > .build/ui-started; "
                "sleep 30 & wait $!"
            ),
        )
        process = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.root / ".build/verify-logs"),
                "--cancel-grace",
                "1.0",
                "--",
                "ui-test",
            ],
            cwd=self.root,
            env=schedule_environment(self.root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            self.assertTrue(
                wait_until(lambda: (self.root / ".build/ui-started").exists(), timeout=5)
            )
            process.send_signal(signal.SIGINT)
            stdout, stderr = process.communicate(timeout=8)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
        self.assertEqual(process.returncode, 130, stderr)
        self.assertNotIn("OK -- all selected gates passed.", stdout)
        self.assertIn("cleanup unconfirmed", stderr)
        self.assertIn("ui-lease", stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["status"], "interrupted")
        self.assertTrue(manifest["cleanup_unconfirmed"])
        self.assertTrue(
            any(item["phase"] == "ui-lease" for item in manifest["cleanup_failures"])
        )
        self.assertEqual(gate_entry(manifest, "ui-test")["status"], "cancelled")

    def test_hup_int_term_cancel_groups_with_trap_cleanup(self):
        for signum, expected in (
            (signal.SIGHUP, 129),
            (signal.SIGINT, 130),
            (signal.SIGTERM, 143),
        ):
            with self.subTest(signal=signum.name), tempfile.TemporaryDirectory() as temp:
                root = make_schedule_root(temp, with_scheduler=True)
                cleanup = root / ".build/cleanup-marker"
                started = root / ".build/started-marker"
                write_gate(
                    root,
                    "guards",
                    extra=(
                        f'trap \'echo cleaned >> "{cleanup}"\' EXIT; '
                        f'echo started > "{started}"; '
                        "sleep 30 & wait $!"
                    ),
                )
                process = subprocess.Popen(
                    [
                        "python3",
                        "-B",
                        "scripts/verify/gate_scheduler.py",
                        "--root",
                        str(root),
                        "--logs",
                        str(root / ".build/verify-logs"),
                        "--cancel-grace",
                        "1.0",
                        "--",
                        "guards",
                    ],
                    cwd=root,
                    env=schedule_environment(root),
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                try:
                    self.assertTrue(wait_until(lambda: started.exists(), timeout=5))
                    process.send_signal(signum)
                    stdout, stderr = process.communicate(timeout=8)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.communicate()
                self.assertEqual(process.returncode, expected, stderr)
                self.assertNotIn("OK -- all selected gates passed.", stdout)
                self.assertTrue(cleanup.exists(), stderr)
                manifest = read_manifest(root)
                self.assertEqual(manifest["status"], "interrupted")
                self.assertEqual(manifest["interrupt_signal"], signum.name)
                self.assertEqual(gate_entry(manifest, "guards")["status"], "cancelled")

    def test_default_cancel_grace_is_bounded_ui_cleanup_window(self):
        self.assertEqual(gate_scheduler.DEFAULT_CANCEL_GRACE, 40.0)
        write_gate(self.root, "guards")
        code, _out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["cancel_grace_seconds"], 0.5)
        notes = " ".join(manifest["notes"])
        self.assertIn("default 40s", notes)
        self.assertIn("UI targets 35s", notes)

    def test_stubborn_group_is_sigkilled_after_bounded_grace(self):
        child_file = self.root / ".build/stubborn-child.pid"
        started = self.root / ".build/stubborn-started"
        write_gate(
            self.root,
            "guards",
            extra=(
                "trap '' TERM; "
                f'sleep 60 & echo $! > "{child_file}"; '
                f'echo started > "{started}"; '
                "sleep 60"
            ),
        )
        process = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.root / ".build/verify-logs"),
                "--cancel-grace",
                "0.2",
                "--",
                "guards",
            ],
            cwd=self.root,
            env=schedule_environment(self.root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        started_at = time.monotonic()
        try:
            self.assertTrue(wait_until(lambda: started.exists(), timeout=5))
            process.send_signal(signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=8)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
        elapsed = time.monotonic() - started_at
        self.assertEqual(process.returncode, 143, stderr)
        self.assertGreaterEqual(elapsed, 0.2)
        self.assertLess(elapsed, 5.0)
        self.assertNotIn("OK -- all selected gates passed.", stdout)
        child_pid = int(child_file.read_text().strip())
        self.assertTrue(wait_until(lambda: not process_alive(child_pid), timeout=2))
        self.assertEqual(read_manifest(self.root)["status"], "interrupted")


class SchedulerIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = make_schedule_root(self.temp.name, with_scheduler=True)

    def write_all_stubs(self, **kwargs):
        for name in gate_scheduler.GATE_NAMES:
            write_gate(self.root, name, **kwargs)

    def test_overlaps_locks_conflicts_priority_and_non_interleaved_logs(self):
        self.write_all_stubs(sleep=0.2, events=True, env_dump=True)
        code, out, err = run_inproc(self.root, gate_scheduler.GATE_NAMES)
        self.assertEqual(code, 0, err)
        self.assertIn("OK -- all selected gates passed.", out)
        for name in gate_scheduler.GATE_NAMES:
            self.assertIn(f"PASS  {name}", out)
            lines = (self.root / f".build/verify-logs/{name}.log").read_text().splitlines()
            self.assertEqual(lines, [f"log:{name}:start", f"log:{name}:end"])
        events = parse_events(self.root)
        intervals = {
            gate: (start, end)
            for gate, start, end in intervals_from_events(events)
        }
        self.assertEqual(set(intervals), set(gate_scheduler.GATE_NAMES))
        # project-drift is isolated and no longer exclusive: it may overlap.
        drift = intervals["project-drift"]
        self.assertTrue(
            any(
                name != "project-drift"
                and max(drift[0], other[0]) < min(drift[1], other[1])
                for name, other in intervals.items()
            )
        )
        manifest = read_manifest(self.root)

        def disjoint(left, right):
            a_start, a_end = intervals[left]
            b_start, b_end = intervals[right]
            self.assertTrue(
                a_end <= b_start + 0.005 or b_end <= a_start + 0.005,
                f"{left} overlapped {right}",
            )

        disjoint("kit-test", "coverage")
        for kit_gate in ("kit-test", "coverage"):
            for simulator_gate in ("ui-test", "ios-test"):
                disjoint(kit_gate, simulator_gate)
        disjoint("ios-build", "ios-test")
        disjoint("ios-test", "ui-test")
        disjoint("macos-build", "macos-test")
        disjoint("macos-test", "ios-test")
        disjoint("macos-test", "ui-test")
        self.assertLessEqual(
            intervals["kit-test"][1], intervals["coverage"][0] + 0.005
        )
        self.assertLessEqual(
            intervals["coverage"][1], intervals["ui-test"][0] + 0.005
        )
        self.assertGreaterEqual(manifest["concurrency"]["peak_running_gates"], 2)
        self.assertGreater(
            manifest["timing"]["sum_gate_seconds"],
            manifest["timing"]["wall_clock_seconds"],
        )
        run_ids = {read_env_dump(self.root, name)["run_id"] for name in gate_scheduler.GATE_NAMES}
        self.assertEqual(run_ids, {manifest["run_id"]})
        for name in gate_scheduler.GATE_NAMES:
            env = read_env_dump(self.root, name)
            self.assertEqual(env["plan"], "__UNSET__")
            gate = gate_entry(manifest, name)
            self.assertEqual(gate["status"], "passed")
            self.assertGreaterEqual(gate["duration_seconds"], 0.2)
            self.assertIsNotNone(gate["rusage"])
            self.assertGreater(gate["rusage"]["max_rss_bytes"], 0)
            self.assertTrue(gate["log_evidence"]["ok"])
            self.assertTrue(gate["log_final_verified"])
            self.assertRegex(gate["log_sha256"], r"^[0-9a-f]{64}$")
        self.assertIn("Timings: wall=", out)

    def test_jobs_bounds_concurrent_gates(self):
        gates = ("guards", "ios-build", "release-build", "macos-build", "kit-test")
        for name in gates:
            write_gate(self.root, name, sleep=0.12, events=True)
        code, out, err = run_inproc(self.root, gates, jobs=2)
        self.assertEqual(code, 0, err)
        self.assertEqual(max_overlap(parse_events(self.root)), 2)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["mode"], "parallel")
        self.assertEqual(manifest["concurrency"]["max_jobs"], 2)
        self.assertEqual(manifest["concurrency"]["peak_running_gates"], 2)

    def test_serial_fallback_preserves_selection_order_without_overlap(self):
        selection = ("ui-test", "ios-build", "guards", "kit-test", "coverage")
        for name in selection:
            write_gate(self.root, name, sleep=0.06, events=True)
        for options in ({"serial": True}, {"jobs": 1}):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as temp:
                root = make_schedule_root(temp)
                for name in selection:
                    write_gate(root, name, sleep=0.06, events=True)
                code, _out, err = run_inproc(root, selection, **options)
                self.assertEqual(code, 0, err)
                intervals = intervals_from_events(parse_events(root))
                self.assertEqual([gate for gate, _s, _e in intervals], list(selection))
                for index in range(len(intervals) - 1):
                    self.assertLessEqual(
                        intervals[index][2], intervals[index + 1][1] + 0.005
                    )
                self.assertEqual(max_overlap(parse_events(root)), 1)
                manifest = read_manifest(root)
                self.assertEqual(manifest["concurrency"]["mode"], "serial")
                self.assertEqual(manifest["concurrency"]["peak_running_gates"], 1)

    def test_failures_collected_signal_exit_and_leftover_cleanup(self):
        write_gate(self.root, "guards", extra='echo "guards ok"')
        write_gate(
            self.root,
            "kit-test",
            exit_code=7,
            extra='echo "boom one"; echo "boom two" >&2',
        )
        code, out, err = run_inproc(
            self.root, ("guards", "kit-test", "ios-build")
        )
        self.assertEqual(code, 1)
        self.assertIn("PASS  guards", out)
        self.assertIn("FAIL  kit-test (log: ", err)
        self.assertIn("boom one", err)
        self.assertIn("missing gate script", err)
        manifest = read_manifest(self.root)
        self.assertEqual(gate_entry(manifest, "kit-test")["exit_code"], 7)
        self.assertEqual(gate_entry(manifest, "ios-build")["status"], "failed")

        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            write_gate(root, "guards", extra="kill -TERM $$")
            code, _out, _err = run_inproc(root, ("guards",))
            self.assertEqual(code, 1)
            gate = gate_entry(read_manifest(root), "guards")
            self.assertEqual(gate["status"], "failed")
            self.assertEqual(gate["signal"], "SIGTERM")

        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp)
            pid_file = root / ".build/leftover.pid"
            write_gate(
                root,
                "guards",
                extra=f'sleep 30 & echo $! > "{pid_file}"; echo leftover-started',
            )
            code, _out, _err = run_inproc(root, ("guards",))
            self.assertEqual(code, 1)
            gate = gate_entry(read_manifest(root), "guards")
            self.assertEqual(gate["status"], "failed")
            self.assertTrue(gate["leftover_detected"])
            self.assertTrue(gate["leftover_cleaned"])
            self.assertFalse(gate["cleanup_unconfirmed"])
            self.assertIn("cleaned up", gate["failure_reason"])
            child_pid = int(pid_file.read_text().strip())
            self.assertTrue(wait_until(lambda: not process_alive(child_pid), timeout=2))

    def test_eperm_or_uninspectable_leftover_never_claims_cleaned(self):
        pid_file = self.root / ".build/leftover-eperm.pid"
        write_gate(
            self.root,
            "guards",
            extra=f'sleep 30 & echo $! > "{pid_file}"; echo leftover-started',
        )
        with patch.object(
            gate_scheduler.os, "killpg", side_effect=PermissionError("denied")
        ), patch.object(
            gate_scheduler, "process_group_members", side_effect=RuntimeError("ps failed")
        ):
            code, _out, err = run_inproc(
                self.root, ("guards",), cancel_grace=0.2
            )
        child_pid = int(pid_file.read_text().strip())
        try:
            self.assertEqual(code, 1)
            self.assertIn("cleanup unconfirmed", err)
            manifest = read_manifest(self.root)
            gate = gate_entry(manifest, "guards")
            self.assertEqual(gate["status"], "failed")
            self.assertTrue(gate["leftover_detected"])
            self.assertFalse(gate["leftover_cleaned"])
            self.assertTrue(gate["cleanup_unconfirmed"])
            self.assertTrue(gate["cleanup_errors"])
            self.assertTrue(manifest["cleanup_unconfirmed"])
            self.assertTrue(
                any(item["gate"] == "guards" for item in manifest["cleanup_failures"])
            )
        finally:
            try:
                os.kill(child_pid, signal.SIGKILL)
            except ProcessLookupError:
                pass

    def test_benchmark_full_run_plan_env_only_for_paired_gates_and_fresh_run_ids(self):
        representative = (
            "guards",
            "ios-build",
            "ios-test",
            "macos-build",
            "macos-test",
        )
        self.write_all_stubs(env_dump=True)
        # Every gate must discard inherited plan and run identifiers.
        code, _out, err = run_inproc(
            self.root,
            gate_scheduler.GATE_NAMES,
            environment={
                "MARINER_SHARED_BUILD_PLAN": "ios-debug-sim,mac-debug",
                "MARINER_VERIFY_RUN_ID": "stale-parent",
            },
            cancel_grace=1.0,
        )
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        first_run_id = manifest["run_id"]
        self.assertRegex(first_run_id, r"^[A-Za-z0-9._-]+$")
        for name in gate_scheduler.GATE_NAMES:
            env = read_env_dump(self.root, name)
            self.assertEqual(env["plan"], "__UNSET__")
            self.assertEqual(env["run_id"], first_run_id)
        code, _out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 0, err)
        self.assertNotEqual(read_manifest(self.root)["run_id"], first_run_id)

        code, _out, err = run_inproc(
            self.root,
            representative,
            benchmark_shared_build=True,
            cancel_grace=1.0,
        )
        self.assertEqual(code, 0, err)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["invocation"]["shared_build_plans"], ["ios-debug-sim", "mac-debug"])
        for name in ("ios-build", "ios-test", "macos-build", "macos-test"):
            self.assertEqual(
                read_env_dump(self.root, name)["plan"],
                "ios-debug-sim,mac-debug",
            )
        self.assertEqual(read_env_dump(self.root, "guards")["plan"], "__UNSET__")
        self.assertEqual(
            gate_entry(manifest, "ios-test")["depends_on"], ["ios-build"]
        )
        self.assertEqual(
            gate_entry(manifest, "macos-test")["depends_on"], ["macos-build"]
        )

        code, _out, err = run_inproc(
            self.root,
            ("ios-build", "macos-test"),
            benchmark_shared_build=True,
        )
        self.assertEqual(code, 0, err)
        for name in ("ios-build", "macos-test"):
            self.assertEqual(read_env_dump(self.root, name)["plan"], "__UNSET__")
            self.assertEqual(
                read_env_dump(self.root, name)["run_id"],
                read_manifest(self.root)["run_id"],
            )

    def test_cli_environment_float_parsing_trims_and_fails_closed(self):
        write_gate(self.root, "guards")
        ok = run_scheduler_cli(
            self.root,
            ("guards",),
            environment={
                "MARINER_VERIFY_PROGRESS_INTERVAL": " 0.05 ",
                "MARINER_VERIFY_CANCEL_GRACE": " 2.0 ",
            },
        )
        self.assertEqual(ok.returncode, 0, ok.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["cancel_grace_seconds"], 2.0)
        with tempfile.TemporaryDirectory() as temp:
            root = make_schedule_root(temp, with_scheduler=True)
            write_gate(root, "guards")
            for variable in (
                "MARINER_VERIFY_PROGRESS_INTERVAL",
                "MARINER_VERIFY_CANCEL_GRACE",
            ):
                with self.subTest(variable=variable):
                    bad = run_scheduler_cli(
                        root, ("guards",), environment={variable: " 0 "}
                    )
                    self.assertEqual(bad.returncode, 2)
                    self.assertIn(variable, bad.stderr)
                    self.assertFalse(
                        (root / ".build/verify-logs/manifest.json").exists()
                    )

    def test_direct_full_enforces_exact_gates_selectors_and_require_all(self):
        self.write_all_stubs(env_dump=True)
        logs = self.root / ".build/verify-logs"
        logs.mkdir(parents=True, exist_ok=True)
        old_log = logs / "guards.log"
        old_log.write_text("OLD\n", encoding="utf-8")
        subset = run_scheduler_cli(self.root, ("guards",), ["--full"])
        self.assertEqual(subset.returncode, 2)
        self.assertIn("full verification requires the exact gate list", subset.stderr)
        self.assertEqual(old_log.read_text(encoding="utf-8"), "OLD\n")
        self.assertNotIn("Gates:", subset.stdout)
        reordered = run_inproc(
            self.root, tuple(reversed(gate_scheduler.GATE_NAMES)), full=True
        )
        self.assertEqual(reordered[0], 2)
        self.assertIn("exact gate list", reordered[2])
        self.assertEqual(old_log.read_text(encoding="utf-8"), "OLD\n")
        for environment, expected in (
            ({"MARINER_UI_ONLY_TEST": "x"}, "MARINER_UI_ONLY_TEST"),
            ({"MARINER_UI_PARTITION": ""}, "MARINER_UI_PARTITION"),
            ({"MARINER_UI_PARTITIONS_FILE": "x"}, "MARINER_UI_PARTITIONS_FILE"),
        ):
            code, _out, err = run_inproc(
                self.root, gate_scheduler.GATE_NAMES, full=True, environment=environment
            )
            self.assertEqual(code, 2)
            self.assertIn("cannot be narrowed", err)
            self.assertIn(expected, err)
        code, _out, err = run_inproc(
            self.root,
            gate_scheduler.GATE_NAMES,
            full=True,
            only="guards",
        )
        self.assertEqual(code, 2)
        self.assertIn("--only", err)
        for environment in (
            {"MARINER_UI_REQUIRE_ALL": " 1 "},
            {"CI": " true "},
            {"GITHUB_ACTIONS": "YES"},
        ):
            code, _out, err = run_inproc(
                self.root, ("guards",), environment=environment
            )
            self.assertEqual(code, 2)
            self.assertIn("full verification requires the exact gate list", err)
        code, _out, err = run_inproc(self.root, ("guards",))
        self.assertEqual(code, 0, err)
        self.assertEqual(
            read_env_dump(self.root, "guards")["require_all"], "__UNSET__"
        )
        code, out, err = run_inproc(
            self.root, gate_scheduler.GATE_NAMES, full=True
        )
        self.assertEqual(code, 0, err)
        self.assertIn("OK -- all selected gates passed.", out)
        manifest = read_manifest(self.root)
        self.assertTrue(manifest["invocation"]["full_enforced"])
        self.assertTrue(manifest["invocation"]["full"])
        for name in gate_scheduler.GATE_NAMES:
            env = read_env_dump(self.root, name)
            self.assertEqual(env["require_all"], "1")

    def test_progress_summaries_and_timings(self):
        for name in ("guards", "ios-build", "ios-test"):
            write_gate(self.root, name, sleep=0.15)
        code, out, err = run_inproc(
            self.root,
            ("guards", "ios-build", "ios-test"),
            jobs=2,
            progress_interval=0.08,
            cancel_grace=1.0,
        )
        self.assertEqual(code, 0, err)
        progress = [line for line in out.splitlines() if "progress:" in line]
        self.assertTrue(progress, out)
        self.assertTrue(any("running:" in line for line in progress))
        self.assertTrue(any("waiting:" in line for line in progress))
        self.assertIn("Timings: wall=", out)

    def test_duplicate_gate_rejected_before_log_or_manifest_mutation(self):
        logs = self.root / ".build/verify-logs"
        logs.mkdir(parents=True, exist_ok=True)
        old_log = logs / "guards.log"
        old_log.write_text("OLD LOG CONTENT\n", encoding="utf-8")
        old_manifest = logs / "manifest.json"
        old_manifest.write_text('{"old": true}\n', encoding="utf-8")
        write_gate(self.root, "guards", env_dump=True)
        code, out, err = run_inproc(self.root, ("guards", "guards"))
        self.assertEqual(code, 2)
        self.assertIn("duplicate gate", err)
        self.assertNotIn("OK -- all selected gates passed.", out)
        self.assertEqual(old_log.read_text(encoding="utf-8"), "OLD LOG CONTENT\n")
        self.assertEqual(old_manifest.read_text(encoding="utf-8"), '{"old": true}\n')
        self.assertFalse((self.root / ".build/env-guards").exists())

    def test_derived_collision_and_invalid_lane_env_rejected_before_mutation(self):
        logs = self.root / ".build/verify-logs"
        logs.mkdir(parents=True, exist_ok=True)
        old_log = logs / "guards.log"
        old_log.write_text("OLD\n", encoding="utf-8")
        write_gate(self.root, "guards", env_dump=True)
        write_gate(self.root, "ios-build")
        write_gate(self.root, "ui-test")
        code, _out, err = run_inproc(
            self.root,
            ("guards", "ios-build", "ui-test"),
            environment={"MARINER_UI_DERIVED_DATA": ".build/DerivedData"},
        )
        self.assertEqual(code, 2)
        self.assertIn("collision", err.lower())
        self.assertEqual(old_log.read_text(encoding="utf-8"), "OLD\n")
        self.assertFalse((logs / "manifest.json").exists())
        self.assertFalse((self.root / ".build/env-guards").exists())
        code, _out, err = run_inproc(
            self.root,
            ("guards", "ui-test"),
            environment={"MARINER_UI_LANES": "0"},
        )
        self.assertEqual(code, 2)
        self.assertIn("MARINER_UI_LANES", err)
        self.assertEqual(old_log.read_text(encoding="utf-8"), "OLD\n")


class LockTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = make_schedule_root(self.temp.name, with_scheduler=True)

    def test_overlapping_run_rejected_before_log_mutation_and_released(self):
        started = self.root / ".build/first-started"
        release = self.root / ".build/release-first"
        write_gate(
            self.root,
            "guards",
            pre_extra=f'echo first > "{started}"',
            extra=(
                f'while [ ! -f "{release}" ]; do sleep 0.1; done'
            ),
        )
        env = schedule_environment(self.root)
        first = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.root / ".build/verify-logs"),
                "--",
                "guards",
            ],
            cwd=self.root,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            self.assertTrue(wait_until(lambda: started.exists(), timeout=5))
            log_path = self.root / ".build/verify-logs/guards.log"
            log_before = log_path.read_text(encoding="utf-8")
            manifest_before = (self.root / ".build/verify-logs/manifest.json").read_text(encoding="utf-8")
            second = run_scheduler_cli(self.root, ("guards",))
            self.assertEqual(second.returncode, 2)
            self.assertIn("holds", second.stderr)
            self.assertEqual(log_path.read_text(encoding="utf-8"), log_before)
            self.assertEqual(
                (self.root / ".build/verify-logs/manifest.json").read_text(encoding="utf-8"),
                manifest_before,
            )
            other_logs = self.root / ".build/other-logs"
            third_logs = subprocess.run(
                [
                    "python3",
                    "-B",
                    "scripts/verify/gate_scheduler.py",
                    "--root",
                    str(self.root),
                    "--logs",
                    str(other_logs),
                    "--",
                    "guards",
                ],
                cwd=self.root,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(third_logs.returncode, 2)
            self.assertIn("holds", third_logs.stderr)
            self.assertFalse(other_logs.exists())
            release.write_text("release\n", encoding="utf-8")
            stdout, stderr = first.communicate(timeout=8)
        finally:
            release.write_text("release\n", encoding="utf-8")
            if first.poll() is None:
                first.kill()
                first.communicate()
        self.assertEqual(first.returncode, 0, stderr)
        self.assertIn("OK -- all selected gates passed.", stdout)
        third = run_scheduler_cli(self.root, ("guards",))
        self.assertEqual(third.returncode, 0, third.stderr)

    def test_inherited_lock_fd_bars_second_run_until_detached_child_closes(self):
        write_executable(
            self.root / "hold_lock.py",
            """import os
import time
from pathlib import Path

pid = os.fork()
if pid == 0:
    os.setsid()
    Path(".build/detached-ready").write_text(str(os.getpid()), encoding="utf-8")
    while not Path(".build/detached-release").exists():
        time.sleep(0.02)
    os._exit(0)
os._exit(0)
""",
        )
        write_executable(
            self.root / "scripts/verify/guards.sh",
            "#!/usr/bin/env bash\n"
            "set -euo pipefail\n"
            "echo guard-log\n"
            "python3 -B hold_lock.py\n",
        )
        first = run_scheduler_cli(self.root, ("guards",))
        self.assertEqual(first.returncode, 0, first.stderr)
        ready = self.root / ".build/detached-ready"
        self.assertTrue(wait_until(lambda: ready.exists(), timeout=5))
        detached_pid = int(ready.read_text(encoding="utf-8").strip())
        log_path = self.root / ".build/verify-logs/guards.log"
        manifest_path = self.root / ".build/verify-logs/manifest.json"
        log_before = log_path.read_text(encoding="utf-8")
        manifest_before = manifest_path.read_text(encoding="utf-8")
        try:
            second = run_scheduler_cli(self.root, ("guards",))
            self.assertEqual(second.returncode, 2, second.stderr)
            self.assertIn("holds", second.stderr)
            self.assertEqual(log_path.read_text(encoding="utf-8"), log_before)
            self.assertEqual(manifest_path.read_text(encoding="utf-8"), manifest_before)
            self.assertTrue(process_alive(detached_pid))
            (self.root / ".build/detached-release").write_text(
                "release\n", encoding="utf-8"
            )
            self.assertTrue(
                wait_until(lambda: not process_alive(detached_pid), timeout=4)
            )
            ready.unlink()
            third = run_scheduler_cli(self.root, ("guards",))
            self.assertEqual(third.returncode, 0, third.stderr)
            self.assertTrue(wait_until(lambda: ready.exists(), timeout=5))
            new_pid = int(ready.read_text(encoding="utf-8").strip())
            self.assertTrue(
                wait_until(lambda: not process_alive(new_pid), timeout=4)
            )
        finally:
            (self.root / ".build/detached-release").write_text(
                "release\n", encoding="utf-8"
            )
            if process_alive(detached_pid):
                try:
                    os.kill(detached_pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def test_crash_safe_lock_survives_scheduler_sigkill_until_gate_exits(self):
        started = self.root / ".build/crash-started"
        child_pid_file = self.root / ".build/crash-child.pid"
        release = self.root / ".build/release-crash"
        write_gate(
            self.root,
            "guards",
            pre_extra=(
                f'echo $$ > "{child_pid_file}" && '
                f'echo started > "{started}"'
            ),
            extra=(
                f'while [ ! -f "{release}" ]; do sleep 0.1; done'
            ),
        )
        env = schedule_environment(self.root)
        first = subprocess.Popen(
            [
                "python3",
                "-B",
                "scripts/verify/gate_scheduler.py",
                "--root",
                str(self.root),
                "--logs",
                str(self.root / ".build/verify-logs"),
                "--",
                "guards",
            ],
            cwd=self.root,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        gate_pid = None
        try:
            self.assertTrue(wait_until(lambda: started.exists(), timeout=5))
            gate_pid = int(child_pid_file.read_text().strip())
            first.kill()
            first.communicate(timeout=5)
            second = run_scheduler_cli(self.root, ("guards",))
            self.assertEqual(second.returncode, 2)
            self.assertIn("holds", second.stderr)
            release.write_text("release\n", encoding="utf-8")
            self.assertTrue(wait_until(lambda: not process_alive(gate_pid), timeout=4))
            third = run_scheduler_cli(self.root, ("guards",))
            self.assertEqual(third.returncode, 0, third.stderr)
        finally:
            release.write_text("release\n", encoding="utf-8")
            if first.poll() is None:
                first.kill()
                first.communicate()
            if gate_pid is not None and process_alive(gate_pid):
                try:
                    os.kill(gate_pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


class VerifyScriptIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "root"
        verify = self.root / "scripts/verify"
        verify.mkdir(parents=True)
        shutil.copy2(ROOT / "scripts/verify.sh", self.root / "scripts/verify.sh")
        shutil.copy2(VERIFY / "lib.sh", verify / "lib.sh")
        shutil.copy2(VERIFY / "gate_scheduler.py", verify / "gate_scheduler.py")
        (self.root / ".build/verify-logs/ui-leases").mkdir(parents=True)
        (self.root / "home").mkdir()
        (self.root / ".gitignore").write_text(".build/\n", encoding="utf-8")
        write_event_helper(self.root)
        for name in gate_scheduler.GATE_NAMES:
            write_gate(self.root, name, env_dump=True)
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        subprocess.run(["git", "add", "."], cwd=self.root, check=True)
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
        env = schedule_environment(self.root)
        env.update(environment)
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

    def test_list_works_with_only_verify_and_lib_copied(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "root"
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

    def test_full_and_ci_calls_reject_selectors_with_normalized_env(self):
        cases = [
            (["--all", "--list"], {"MARINER_UI_PARTITION": "1"}),
            (["--scope=all", "--list"], {"MARINER_UI_PARTITION_REPORT": "/tmp/x"}),
            (
                ["--list", "--only=ui-test"],
                {"CI": " true ", "MARINER_UI_PARTITION": "2"},
            ),
            (
                ["--all", "--list"],
                {"GITHUB_ACTIONS": " YES ", "MARINER_UI_PARTITIONS_FILE": "x"},
            ),
            (
                ["--all", "--list"],
                {"MARINER_UI_REQUIRE_ALL": " 1 ", "MARINER_UI_PARTITION": ""},
            ),
            (
                ["--list", "--only=ui-test"],
                {"MARINER_UI_REQUIRE_ALL": " TRUE ", "MARINER_UI_PARTITION": "1"},
            ),
            (
                ["--all", "--list"],
                {"MARINER_UI_ONLY_TEST": "", "MARINER_UI_REQUIRE_ALL": " 1 "},
            ),
            (["--all", "--only=guards", "--list"], {}),
            (["--scope=all", "--skip=ui-test", "--list"], {}),
            (["--list", "--only=ui-test"], {"CI": "true"}),
        ]
        for arguments, environment in cases:
            with self.subTest(arguments=arguments, environment=environment):
                result = self.run_verify(arguments, **environment)
                self.assertEqual(result.returncode, 2)
                self.assertIn("cannot be narrowed", result.stderr)
                self.assertNotIn("Gates:", result.stdout)
                self.assertFalse((self.root / ".build/test-events.log").exists())
                self.assertFalse(
                    (self.root / ".build/verify-logs/manifest.json").exists()
                )

    def test_empty_and_invalid_jobs_rejected_before_scheduler_or_logs(self):
        logs = self.root / ".build/verify-logs"
        logs.mkdir(parents=True, exist_ok=True)
        old_log = logs / "guards.log"
        old_log.write_text("OLD\n", encoding="utf-8")
        for value in ("", " ", " 2", "0", "-1", "abc", "1.5", "+2"):
            with self.subTest(value=value):
                result = self.run_verify([f"--jobs={value}", "--list"])
                self.assertEqual(result.returncode, 2)
                self.assertIn("--jobs", result.stderr)
                self.assertNotIn("Gates:", result.stdout)
                self.assertEqual(old_log.read_text(encoding="utf-8"), "OLD\n")
                self.assertFalse((self.root / ".build/test-events.log").exists())
        result = self.run_verify(["--jobs=02", "--list"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Gates: guards", result.stdout)

    def test_exec_scheduler_preserves_pid_and_all_gates_use_fresh_run_id(self):
        write_gate(
            self.root,
            "guards",
            extra='printf "%s\\n" "$PPID" > .build/verify-parent.pid',
        )
        process = subprocess.Popen(
            ["bash", "scripts/verify.sh", "--only=guards"],
            cwd=self.root,
            env=schedule_environment(self.root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        stdout, stderr = process.communicate(timeout=8)
        self.assertEqual(process.returncode, 0, stderr)
        self.assertIn("PASS  guards", stdout)
        parent_pid = int((self.root / ".build/verify-parent.pid").read_text().strip())
        self.assertEqual(parent_pid, process.pid)
        write_gate(self.root, "guards", env_dump=True)

        result = self.run_verify(
            ["--only=guards"],
            MARINER_SHARED_BUILD_PLAN="ios-debug-sim,mac-debug",
            MARINER_VERIFY_RUN_ID="stale-parent",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        first_manifest = read_manifest(self.root)
        self.assertRegex(first_manifest["run_id"], r"^[A-Za-z0-9._-]+$")
        self.assertNotEqual(first_manifest["run_id"], "stale-parent")
        self.assertEqual(read_env_dump(self.root, "guards")["plan"], "__UNSET__")
        result = self.run_verify(["--only=guards"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotEqual(read_manifest(self.root)["run_id"], first_manifest["run_id"])

    def test_all_runs_every_gate_through_scheduler(self):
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
        run_ids = {read_env_dump(self.root, name)["run_id"] for name in expected}
        self.assertEqual(run_ids, {manifest["run_id"]})
        self.assertTrue(gate_entry(manifest, "ui-test")["ui_lease"]["valid"])

    def test_verify_sh_serial_and_benchmark_flag_options(self):
        for name in ("ios-build", "guards"):
            write_gate(self.root, name, events=True, env_dump=True)
        result = self.run_verify(["--only=ios-build,guards", "--serial"])
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["concurrency"]["mode"], "serial")
        intervals = intervals_from_events(parse_events(self.root))
        self.assertEqual([gate for gate, _s, _e in intervals], ["ios-build", "guards"])

        for name in ("ios-build", "guards"):
            write_gate(self.root, name, env_dump=True)
        result = self.run_verify(
            [
                "--only=ios-build,ios-test,macos-build,macos-test,guards",
                "--benchmark-shared-build",
            ],
            MARINER_SHARED_BUILD_PLAN="stale",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(
            manifest["invocation"]["shared_build_plans"],
            ["ios-debug-sim", "mac-debug"],
        )
        for name in ("ios-build", "ios-test", "macos-build", "macos-test"):
            self.assertEqual(
                read_env_dump(self.root, name)["plan"],
                "ios-debug-sim,mac-debug",
            )
        self.assertEqual(read_env_dump(self.root, "guards")["plan"], "__UNSET__")

    def test_verify_sh_collects_failures_and_duplicate_rejection_preserves_logs(self):
        (self.root / "docs").mkdir()
        (self.root / "docs/note.md").write_text("changed\n", encoding="utf-8")
        try:
            result = self.run_verify(["--only=guards,kit-test", "--jobs=2"])
        finally:
            (self.root / "docs/note.md").unlink()
            (self.root / "docs").rmdir()
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = read_manifest(self.root)
        self.assertEqual(manifest["invocation"]["jobs"], 2)
        self.assertEqual(manifest["selection"]["order"], ["guards", "kit-test"])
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
        logs = self.root / ".build/verify-logs"
        old = logs / "guards.log"
        old.write_text("OLD\n", encoding="utf-8")
        old_manifest = (logs / "manifest.json").read_text(encoding="utf-8")
        result = self.run_verify(["--only=guards,guards"])
        self.assertEqual(result.returncode, 2)
        self.assertIn("duplicate gate", result.stderr)
        self.assertEqual(old.read_text(encoding="utf-8"), "OLD\n")
        self.assertEqual((logs / "manifest.json").read_text(encoding="utf-8"), old_manifest)


if __name__ == "__main__":
    unittest.main()
