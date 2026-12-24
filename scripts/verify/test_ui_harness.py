"""Cheap deterministic regression tests for the UI verification harness."""

import contextlib
import copy
import io
import json
import os
import plistlib
import pty
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.request
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify"
sys.path.insert(0, str(VERIFY))

import ui_fixture
import ui_evidence
import ui_partition
import ui_scheduler


JOURNEYS = ui_fixture.journey_test_names()


def passed_output(journey):
    return (
        f"Test Case '-[MarinerUITests.SessionUITests {journey}]' passed (1.234 seconds).\n"
        "Executed 1 test, with 0 failures (0 unexpected) in 1.234 (1.240) seconds\n"
        "** TEST SUCCEEDED **\n"
    )


def clean_environment(**values):
    env = dict(os.environ)
    for key in (
        "CI",
        "GITHUB_ACTIONS",
        "MARINER_UI_ONLY_TEST",
        "MARINER_UI_TESTS",
        "MARINER_UI_REQUIRE_ALL",
        "MARINER_UI_JOURNEY_TIMEOUT",
        "MARINER_UI_DERIVED_DATA",
        "MARINER_UI_LANES",
        "MARINER_UI_PARTITION",
        "MARINER_UI_PARTITION_REPORT",
        "MARINER_UI_PARTITIONS_FILE",
        "MARINER_UI_TIMINGS_FILE",
        "MARINER_UI_EVIDENCE_ROOT",
        "MARINER_UI_PREBOOT",
        "MARINER_UI_XCTESTRUN",
    ):
        env.pop(key, None)
    env.update(values)
    return env


class SelectionTests(unittest.TestCase):
    def test_default_single_and_group_selection(self):
        default = ui_fixture.resolve_selection(JOURNEYS, {})
        self.assertEqual(default.journeys, JOURNEYS)
        self.assertTrue(default.full)

        first = JOURNEYS[0]
        single = ui_fixture.resolve_selection(
            JOURNEYS, {"MARINER_UI_ONLY_TEST": first}
        )
        self.assertEqual(single.journeys, [first])
        self.assertFalse(single.full)

        group = [JOURNEYS[1], JOURNEYS[2]]
        selected = ui_fixture.resolve_selection(
            JOURNEYS,
            {"MARINER_UI_TESTS": f" {group[0]} , {group[1]} "},
        )
        self.assertEqual(selected.journeys, group)
        self.assertFalse(selected.full)
        self.assertEqual(
            ui_fixture.resolve_selection(
                JOURNEYS, {"MARINER_UI_TESTS": first}
            ).journeys,
            [first],
        )

    def test_rejects_empty_unknown_duplicate_and_conflicting_selectors(self):
        first, second = JOURNEYS[0], JOURNEYS[1]
        invalid = [
            {"MARINER_UI_ONLY_TEST": ""},
            {"MARINER_UI_ONLY_TEST": "   "},
            {"MARINER_UI_TESTS": ""},
            {"MARINER_UI_TESTS": " , "},
            {"MARINER_UI_TESTS": f"{first},"},
            {"MARINER_UI_TESTS": f",{first}"},
            {"MARINER_UI_TESTS": f"{first},,{second}"},
            {"MARINER_UI_ONLY_TEST": "testNotAJourney"},
            {"MARINER_UI_TESTS": f"{first},testNotAJourney"},
            {"MARINER_UI_TESTS": f"{first},{first}"},
            {"MARINER_UI_ONLY_TEST": first, "MARINER_UI_TESTS": second},
            {"MARINER_UI_ONLY_TEST": "", "MARINER_UI_TESTS": ""},
        ]
        for env in invalid:
            with self.subTest(env=env), self.assertRaises(RuntimeError):
                ui_fixture.resolve_selection(JOURNEYS, env)

    def test_full_run_guard_rejects_selectors(self):
        first, second = JOURNEYS[0], JOURNEYS[1]
        guarded = [
            {"MARINER_UI_REQUIRE_ALL": "1", "MARINER_UI_ONLY_TEST": first},
            {
                "MARINER_UI_REQUIRE_ALL": "1",
                "MARINER_UI_TESTS": f"{first},{second}",
            },
            {"CI": "true", "MARINER_UI_ONLY_TEST": first},
            {"GITHUB_ACTIONS": "true", "MARINER_UI_TESTS": first},
        ]
        for env in guarded:
            with self.subTest(env=env), self.assertRaisesRegex(RuntimeError, "Full"):
                ui_fixture.resolve_selection(JOURNEYS, env)
        for env in ({"MARINER_UI_REQUIRE_ALL": "1"}, {"CI": "true"}):
            with self.subTest(env=env):
                selection = ui_fixture.resolve_selection(JOURNEYS, env)
                self.assertTrue(selection.full)
                self.assertEqual(selection.journeys, JOURNEYS)

    def test_timeout_setting_validation(self):
        self.assertEqual(ui_fixture.parse_journey_timeout({}), 240.0)
        self.assertEqual(
            ui_fixture.parse_journey_timeout({"MARINER_UI_JOURNEY_TIMEOUT": "12.5"}),
            12.5,
        )
        for raw in ("", "0", "-1", "nan", "inf", "not-a-number"):
            with self.subTest(raw=raw), self.assertRaises(RuntimeError):
                ui_fixture.parse_journey_timeout(
                    {"MARINER_UI_JOURNEY_TIMEOUT": raw}
                )

    def test_invalid_input_never_touches_simulator_or_subprocess(self):
        first, second = JOURNEYS[0], JOURNEYS[1]
        cases = [
            {"MARINER_UI_ONLY_TEST": "testMissing"},
            {"MARINER_UI_ONLY_TEST": ""},
            {"MARINER_UI_TESTS": ""},
            {"MARINER_UI_TESTS": f"{first},{first}"},
            {"MARINER_UI_ONLY_TEST": first, "MARINER_UI_TESTS": second},
            {"MARINER_UI_REQUIRE_ALL": "1", "MARINER_UI_ONLY_TEST": first},
            {"CI": "true", "MARINER_UI_ONLY_TEST": first},
            {"MARINER_UI_TESTS": first, "MARINER_UI_JOURNEY_TIMEOUT": "0"},
            {"MARINER_UI_TESTS": first, "MARINER_UI_XCRESULT_TIMEOUT": "0"},
            {"MARINER_UI_TESTS": first, "MARINER_UI_BUILD_TIMEOUT": "-1"},
            {"MARINER_UI_TESTS": first, "MARINER_UI_ENUMERATION_TIMEOUT": "nan"},
            {"MARINER_UI_TESTS": first, "MARINER_UI_CLEANUP_GRACE": "0"},
        ]
        for env in cases:
            with self.subTest(env=env), patch.dict(
                os.environ, env, clear=True
            ), patch.object(
                ui_fixture,
                "simctl",
                side_effect=AssertionError("simctl must not run"),
            ) as simctl, patch.object(
                ui_fixture.subprocess,
                "run",
                side_effect=AssertionError("subprocess must not run"),
            ) as run, patch.object(
                ui_fixture.subprocess,
                "Popen",
                side_effect=AssertionError("process must not start"),
            ) as popen, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(RuntimeError):
                    ui_fixture.run()
                simctl.assert_not_called()
                run.assert_not_called()
                popen.assert_not_called()


class JourneyOutputTests(unittest.TestCase):
    def test_accepts_only_exact_single_passed_journey(self):
        output = passed_output("testExample")
        self.assertIsNone(
            ui_fixture.validate_journey_output("testExample", 0, output)
        )
        self.assertIsNone(
            ui_fixture.validate_journey_output(
                "testExample",
                0,
                output.replace(
                    "** TEST SUCCEEDED **", "** TEST EXECUTE SUCCEEDED **"
                ),
            )
        )
        self.assertEqual(
            ui_fixture.extract_enumerated_tests(
                {"values": [{"identifier": "MarinerUITests/SessionUITests/testExample"}]}
            ),
            {"testExample"},
        )
        self.assertEqual(ui_fixture.extract_enumerated_tests({"values": []}), set())

    def test_rejects_no_execution_wrong_journey_extra_records_and_failures(self):
        output = passed_output("testExample")
        rejected = [
            (0, ""),
            (65, output),
            (0, output.replace("passed (", "skipped (")),
            (0, output.replace("passed (", "failed (")),
            (0, output.replace("Executed 1 test", "Executed 0 tests")),
            (0, output.replace("with 0 failures", "with 1 failures")),
            (0, output.replace("** TEST SUCCEEDED **", "** TEST FAILED **")),
            (0, output + passed_output("testOther")),
            (0, output + output),
        ]
        for returncode, text in rejected:
            with self.subTest(returncode=returncode, text=text):
                self.assertIsNotNone(
                    ui_fixture.validate_journey_output(
                        "testExample", returncode, text
                    )
                )
        self.assertIsNotNone(
            ui_fixture.validate_journey_output("testOther", 0, output)
        )


class ScopeDetectionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name) / "root"
        verify = self.repo / "scripts/verify"
        verify.mkdir(parents=True)
        shutil.copy2(ROOT / "scripts/verify.sh", self.repo / "scripts/verify.sh")
        shutil.copy2(VERIFY / "lib.sh", verify / "lib.sh")
        subprocess.run(["git", "init", "-q"], cwd=self.repo, check=True)
        subprocess.run(
            ["git", "add", "scripts"], cwd=self.repo, check=True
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
            cwd=self.repo,
            check=True,
        )

    def gates_for(self, relative_path):
        target = self.repo / relative_path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("fixture\n", encoding="utf-8")
        try:
            result = subprocess.run(
                ["bash", "scripts/verify.sh", "--base=HEAD", "--list"],
                cwd=self.repo,
                env=clean_environment(),
                capture_output=True,
                text=True,
            )
        finally:
            target.unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        line = next(
            entry
            for entry in result.stdout.splitlines()
            if entry.startswith("Gates:")
        )
        return line.split(":", 1)[1].split()

    def test_mariner_tests_alone_triggers_ios_gates(self):
        gates = self.gates_for("MarinerTests/ViewRenderingTests.swift")
        self.assertEqual(
            gates,
            ["guards", "ios-build", "ios-test", "ui-test", "release-build"],
        )

    def test_other_scopes_keep_their_existing_gate_sets(self):
        self.assertEqual(
            self.gates_for("MarinerMacTests/MacResourceTests.swift"),
            ["guards", "macos-build", "macos-test"],
        )
        self.assertEqual(self.gates_for("README.md"), ["guards"])
        self.assertEqual(
            self.gates_for("Packages/MarinerKit/Sources/Example.swift"),
            ["guards", "kit-test", "coverage"],
        )


def wait_until_not_alive(pid, timeout=2.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        except PermissionError:
            return False
        state = subprocess.run(
            ["ps", "-o", "stat=", "-p", str(pid)],
            capture_output=True,
            text=True,
        )
        status = state.stdout.strip()
        if not status or status.startswith("Z"):
            return True
        time.sleep(0.05)
    return False


class TimeoutCleanupTests(unittest.TestCase):
    def test_hung_journey_reports_progress_and_kills_only_owned_process_group(self):
        with tempfile.TemporaryDirectory() as temp:
            pidfile = Path(temp) / "pids"
            script = (
                'echo $$ > "$PIDFILE"; '
                'sleep 30 & echo $! >> "$PIDFILE"; '
                "sleep 30"
            )
            stream = io.StringIO()
            unrelated = subprocess.Popen(
                ["sleep", "30"], start_new_session=True
            )
            self.addCleanup(
                lambda: (
                    unrelated.poll() is None
                    and unrelated.kill(),
                    unrelated.wait(timeout=5),
                )
            )
            result = ui_fixture.run_bounded_command(
                ["bash", "-c", script],
                env=dict(os.environ, PIDFILE=str(pidfile)),
                label="test journey",
                timeout=0.5,
                progress_interval=0.1,
                terminate_grace=0.2,
                output_stream=stream,
            )
            self.assertTrue(result.timed_out)
            self.assertIn("timed out after", result.problem)
            rendered = stream.getvalue()
            self.assertIn("test journey still running", rendered)
            self.assertIn("ERROR: test journey timed out after", rendered)
            self.assertLess(result.elapsed, 3.0)
            pids = [
                int(line)
                for line in pidfile.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
            self.assertEqual(len(pids), 2)
            for pid in pids:
                self.assertTrue(
                    wait_until_not_alive(pid), f"owned process {pid} survived timeout"
                )
            self.assertIsNone(unrelated.poll())

    def test_ignored_term_is_escalated_for_owned_process_group(self):
        with tempfile.TemporaryDirectory() as temp:
            pidfile = Path(temp) / "pid"
            stream = io.StringIO()
            result = ui_fixture.run_bounded_command(
                [
                    "bash",
                    "-c",
                    'echo $$ > "$PIDFILE"; trap "" TERM; sleep 30',
                ],
                env=dict(os.environ, PIDFILE=str(pidfile)),
                label="stubborn journey",
                timeout=0.3,
                progress_interval=0.1,
                terminate_grace=0.15,
                output_stream=stream,
            )
            self.assertTrue(result.timed_out)
            self.assertLess(result.elapsed, 3.0)
            pid = int(pidfile.read_text(encoding="utf-8").strip())
            self.assertTrue(wait_until_not_alive(pid))

    def test_owned_simulator_guard_and_delete_only_owned(self):
        with patch.object(ui_fixture, "run_bounded_command") as bounded, patch.object(
            ui_fixture, "simctl"
        ) as simctl:
            with self.assertRaisesRegex(RuntimeError, "owned"):
                ui_fixture.reset_disposable_app_state(
                    "foreign", owned_udid="owned"
                )
            with self.assertRaisesRegex(RuntimeError, "owned"):
                ui_fixture.delete_owned_simulator(
                    "foreign", owned_udid="owned"
                )
            bounded.assert_not_called()
            simctl.assert_not_called()
        with patch.object(
            ui_fixture,
            "run_bounded_command",
            return_value=ui_fixture.CommandResult(0, "", False, 0.01, None),
        ) as bounded, patch.object(
            ui_fixture,
            "simctl",
            return_value=json.dumps({"devices": {"rt": []}}),
        ):
            ui_fixture.delete_owned_simulator("OWNED-SIM", owned_udid="OWNED-SIM")
        self.assertEqual(
            bounded.call_args.args[0], ["xcrun", "simctl", "delete", "OWNED-SIM"]
        )

    def test_timeout_failure_cleans_owned_simulator_without_retry(self):
        selected = [
            "testSignInRotationPreservesInputAndKeyboard",
            "testPopulatedRotationPreservesNavigation",
        ]
        created = []

        class FakeFixture:
            def __init__(self, selected_journeys):
                self.selected = list(selected_journeys)
                self.server_port = 43210
                self.accounts = ui_fixture.accounts()
                self.verified = None
                self.reset_calls = 0
                created.append(self)

            def reset_journey_controls(self):
                self.reset_calls += 1

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

            def serve_forever(self):
                return None

            def shutdown(self):
                return None

            def verify(self, journeys):
                self.verified = list(journeys)

        simctl_calls = []
        subprocess_calls = []
        bounded_delete_calls = []
        invocations = []

        def fake_simctl(*args, **kwargs):
            simctl_calls.append(args)
            if args[:2] == ("list", "devices"):
                return json.dumps({"devices": {}})
            if args[:2] == ("list", "runtimes"):
                return json.dumps(
                    {
                        "runtimes": [
                            {
                                "name": "iOS 27.3",
                                "version": "27.3",
                                "identifier": "runtime-id",
                                "isAvailable": True,
                                "supportedDeviceTypes": [
                                    {
                                        "productFamily": "iPhone",
                                        "identifier": "phone-id",
                                    }
                                ],
                            }
                        ]
                    }
                )
            if args[:1] == ("create",):
                return "OWNED-SIM"
            raise AssertionError(f"unexpected simctl call: {args}")

        def fake_run(command, **kwargs):
            subprocess_calls.append(list(command))
            return subprocess.CompletedProcess(command, 0)

        def fake_bounded(command, **kwargs):
            if "build-for-testing" in command:
                return ui_fixture.CommandResult(0, "", False, 0.01, None)
            if command[:3] == ["xcrun", "simctl", "delete"]:
                bounded_delete_calls.append(list(command))
                return ui_fixture.CommandResult(0, "", False, 0.01, None)
            invocations.append((list(command), kwargs["label"]))
            label = kwargs["label"]
            return ui_fixture.CommandResult(
                1,
                "",
                True,
                0.01,
                f"{label} timed out after {kwargs['timeout']:g}s",
            )

        temp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, temp, ignore_errors=True)
        with patch.dict(
            os.environ,
            {
                "MARINER_UI_TESTS": ",".join(selected),
                "MARINER_UI_LANES": "1",
                "MARINER_UI_EVIDENCE_ROOT": os.path.join(temp, "evidence"),
                "MARINER_UI_TIMINGS_FILE": os.path.join(temp, "timings.json"),
                "MARINER_UI_DERIVED_DATA": os.path.join(temp, "DerivedDataUI"),
            },
            clear=True,
        ), patch.object(ui_fixture, "Fixture", FakeFixture), patch.object(
            ui_fixture, "simctl", side_effect=fake_simctl
        ), patch.object(
            ui_fixture,
            "enumerate_journeys",
            return_value=set(JOURNEYS),
        ), patch.object(
            ui_fixture, "reset_disposable_app_state"
        ) as reset, patch.object(
            ui_fixture.subprocess, "run", side_effect=fake_run
        ), patch.object(
            ui_fixture, "run_bounded_command", side_effect=fake_bounded
        ), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                ui_fixture.run()
            self.assertEqual(reset.call_count, len(selected))
            for call in reset.call_args_list:
                self.assertEqual(call.args[0], "OWNED-SIM")
                self.assertEqual(call.kwargs["owned_udid"], "OWNED-SIM")

        self.assertEqual(len(created), 1)
        self.assertEqual(created[0].selected, selected)
        self.assertIsNone(created[0].verified)
        self.assertEqual(created[0].reset_calls, len(selected))
        self.assertEqual(
            [label for _, label in invocations],
            [f"UI journey {journey}" for journey in selected],
        )
        for journey, (command, _) in zip(selected, invocations):
            self.assertEqual(
                command.count(
                    f"-only-testing:MarinerUITests/SessionUITests/{journey}"
                ),
                1,
            )
        self.assertIn(
            ["xcrun", "simctl", "delete", "OWNED-SIM"], bounded_delete_calls
        )
        self.assertNotIn(
            ["xcrun", "simctl", "delete", "foreign"], bounded_delete_calls
        )
        self.assertNotIn(
            ["xcrun", "simctl", "delete", "foreign"], subprocess_calls
        )
        self.assertFalse(
            any("delete" in call for call in simctl_calls if len(call) > 1)
        )


class GroupedPostconditionsTests(unittest.TestCase):
    def make_fixture(self):
        fixture = object.__new__(ui_fixture.Fixture)
        fixture.accounts = ui_fixture.accounts()
        fixture.saved_positions = {}
        fixture.media_requests = set()
        fixture.hls_released = False
        fixture.hls_delete_attempts = []
        fixture.account_media = {}
        fixture.settings_hls_released = False
        fixture.credential_mismatches = []
        fixture.party_media = {}
        return fixture

    def complete(self, fixture, usernames):
        for username in usernames:
            account = fixture.accounts[username]
            account.events = list(account.expected_events)
            if account.expected_auth_requests is not None:
                account.auth_requests = list(account.expected_auth_requests)
            account.touched = True

    def downloader_segments(self):
        return {
            "preamble": [
                ("POST", "/api/v1/auth/login"),
                ("GET", "/api/v1/home"),
                ("GET", "/api/v1/downloads"),
                ("GET", "/api/v1/items/6"),
                ("GET", "/api/v1/items/7"),
                ("GET", "/api/v1/downloads/d3/file"),
                ("POST", "/api/v1/downloads/d1/cancel"),
                ("POST", "/api/v1/downloads/d4/retry"),
            ],
            "home_hidden": [
                ("GET", "/api/v1/home"),
                ("GET", "/api/v1/downloads"),
                ("GET", "/api/v1/items/6"),
                ("GET", "/api/v1/items/7"),
                ("GET", "/api/v1/items/10"),
            ],
            "offline_playback": [],
            "offline_navigation": [
                ("GET", "/api/v1/home"),
                ("GET", "/api/v1/items/6"),
                ("GET", "/api/v1/items/10"),
            ],
            "offline_resume": [],
            "home_identity": [],
            "library_details": [
                ("GET", "/api/v1/items/6"),
                ("GET", "/api/v1/items/6/technical-info"),
            ],
            "local_resume": [],
            "post_local_resume": [
                ("DELETE", "/api/v1/downloads/d3"),
                ("POST", "/api/v1/auth/logout"),
            ],
        }

    def complete_downloader(
        self, fixture, *, segments=None, hidden_home_requests=1
    ):
        account = fixture.accounts["downloader"]
        evidence = self.downloader_segments()
        if segments is not None:
            for name, entries in segments.items():
                if name not in evidence:
                    raise AssertionError(f"Unknown downloader phase: {name}")
                evidence[name] = list(entries)
        log = []
        phases = []
        for name in ("preamble", *ui_fixture.DOWNLOADER_PHASE_ORDER):
            if name != "preamble":
                phases.append((name, len(log)))
            log.extend(evidence[name])
        account.request_log = log
        account.state.update(
            download_get_statuses=[200, 422, 422, 200],
            download_actions=[
                ("cancel", "d1", 200),
                ("retry", "d4", 200),
                ("delete", "d3", 204),
            ],
            download_file_requests=["d3"],
            hidden_home_requests=hidden_home_requests,
            request_phases=phases,
        )
        return account

    def complete_options(self, fixture):
        fixture.accounts["options"].state.update(
            options_requests=[("6", 200), ("7", 200)],
            subtitles_requests=[("6", 200), ("7", 200)],
            original_requests=[("6", 200), ("6", 200), ("7", 422)],
            download_requests=[("7", "720p", "h264", None)],
        )

    def download_fixture(self, *, segments=None, hidden_home_requests=1):
        fixture = self.make_fixture()
        self.complete(fixture, ("downloader", "options"))
        self.complete_downloader(
            fixture,
            segments=segments,
            hidden_home_requests=hidden_home_requests,
        )
        self.complete_options(fixture)
        return fixture

    def test_journey_account_map_is_complete(self):
        self.assertEqual(set(ui_fixture.JOURNEY_ACCOUNTS), set(JOURNEYS))
        self.assertEqual(
            {
                username
                for usernames in ui_fixture.JOURNEY_ACCOUNTS.values()
                for username in usernames
            },
            set(ui_fixture.accounts()),
        )

    def test_journey_and_account_counts_match_the_harness(self):
        self.assertEqual(len(JOURNEYS), 25)
        self.assertEqual(ui_fixture.EXPECTED_JOURNEY_COUNT, len(JOURNEYS))
        self.assertEqual(len(ui_fixture.JOURNEY_ACCOUNTS), len(JOURNEYS))
        self.assertEqual(len(ui_fixture.accounts()), 27)
        self.assertEqual(
            ui_fixture.JOURNEY_ACCOUNTS["testLibraryCoverOpensImmediatelyUnderSlowResponse"],
            ("library",),
        )

    def test_library_account_fixture_has_1250_titles_and_paginated_first_page(self):
        movies = ui_fixture.library_movies()
        self.assertEqual(len(movies), 1250)
        ids = [movie["id"] for movie in movies]
        self.assertEqual(len(set(ids)), 1250)

        home = ui_fixture.library_home_feed(movies)
        library = home["libraries"][0]
        self.assertEqual(library["id"], "films")
        self.assertEqual(library["name"], "Cinema")
        self.assertEqual(library["item_count"], 1250)
        recent = home["recently_added"][0]["recently_added"]
        self.assertEqual(
            [entry["item"]["id"] for entry in recent],
            ids[:5],
        )

        page = ui_fixture.library_browse_page(movies)
        self.assertEqual(
            set(page),
            {"items", "total", "offset", "limit", "next_cursor"},
        )
        self.assertEqual(page["total"], 1250)
        self.assertEqual(page["offset"], 0)
        self.assertEqual(page["limit"], 40)
        self.assertEqual(len(page["items"]), 40)
        first_ids = [entry["item"]["id"] for entry in page["items"]]
        self.assertEqual(len(set(first_ids)), 40)
        self.assertTrue(all(entry["kind"] == "movie" for entry in page["items"]))
        self.assertEqual(page["next_cursor"], "library:40")

        second = ui_fixture.library_browse_page(movies, cursor=page["next_cursor"])
        second_ids = [entry["item"]["id"] for entry in second["items"]]
        self.assertEqual(second["total"], 1250)
        self.assertEqual(second["offset"], 40)
        self.assertEqual(len(second_ids), 40)
        self.assertEqual(len(set(second_ids)), 40)
        self.assertTrue(set(first_ids).isdisjoint(second_ids))
        self.assertEqual(second["next_cursor"], "library:80")

        last = ui_fixture.library_browse_page(movies, cursor="library:1240")
        self.assertEqual(last["total"], 1250)
        self.assertEqual(last["offset"], 1240)
        self.assertEqual(len(last["items"]), 10)
        self.assertIsNone(last["next_cursor"])

        for cursor in ("", "bad", "library:", "library:x", "library:0", "library:1250"):
            with self.subTest(cursor=cursor), self.assertRaises(ValueError):
                ui_fixture.library_browse_page(movies, cursor=cursor)

    def test_grouped_assets_are_unioned_for_selected_journeys(self):
        self.assertEqual(
            ui_fixture.playback_asset_requirements(
                ["testSignInRotationPreservesInputAndKeyboard"]
            ),
            (False, False),
        )
        self.assertEqual(
            ui_fixture.playback_asset_requirements(
                ["testDownloadsManagerMetadataAndActions"]
            ),
            (True, False),
        )
        self.assertEqual(
            ui_fixture.playback_asset_requirements(
                ["testAdaptivePlaybackAndRotation"]
            ),
            (False, True),
        )
        self.assertEqual(
            ui_fixture.playback_asset_requirements(
                [
                    "testDownloadsManagerMetadataAndActions",
                    "testAdaptivePlaybackAndRotation",
                ]
            ),
            (True, True),
        )
        self.assertEqual(ui_fixture.playback_asset_requirements(JOURNEYS), (True, True))

    def test_group_requires_exact_accounts_and_rejects_unselected_accounts(self):
        selected = [
            "testSignInRotationPreservesInputAndKeyboard",
            "testPopulatedRotationPreservesNavigation",
        ]
        fixture = self.make_fixture()
        self.complete(fixture, ("rotator", "navigator"))
        fixture.verify(selected)

        missing = self.make_fixture()
        self.complete(missing, ("rotator",))
        with self.assertRaisesRegex(RuntimeError, "expected fixture accounts"):
            missing.verify(selected)

        wrong = self.make_fixture()
        self.complete(wrong, ("rotator", "navigator"))
        wrong.accounts["rotator"].events = ["login"]
        with self.assertRaisesRegex(RuntimeError, "Unexpected session lifecycle"):
            wrong.verify(selected)

        unselected = self.make_fixture()
        self.complete(unselected, ("rotator", "navigator"))
        unselected.accounts["viewer"].touched = True
        with self.assertRaisesRegex(RuntimeError, "Unselected fixture accounts"):
            unselected.verify(selected)

    def test_grouped_playback_and_feature_postconditions_cover_every_selected(self):
        def complete_playback(fixture):
            self.complete(fixture, ("cinema", "adaptive"))
            fixture.accounts["cinema"].failed_item_requests = 1
            fixture.accounts["cinema"].state.update(
                item_6_reads=2, stats_statuses=[401, 200],
            )
            fixture.accounts["cinema"].unauthorized_requests = [
                ("PUT", "/api/v1/items/6/playback-state"),
            ]
            fixture.accounts["adaptive"].state.update(
                item_6_reads=1,
                hls_registrations=[
                    ("/api/v1/items/6/hls", "reader", ["0.000"]),
                ],
                hls_rejections=[],
            )
            fixture.saved_positions = {"cinema": 9.0, "adaptive": 9.0}
            fixture.media_requests = {
                "pattern.mp4",
                "master.m3u8",
                "video.m3u8",
                "init.mp4",
                "segment_0.m4s",
            }
            fixture.hls_released = True

        playback = [
            "testDirectPlaybackAndRotation",
            "testAdaptivePlaybackAndRotation",
        ]
        fixture = self.make_fixture()
        complete_playback(fixture)
        fixture.verify(playback)

        extra_reader = self.make_fixture()
        complete_playback(extra_reader)
        extra_reader.accounts["adaptive"].state["hls_registrations"].append(
            ("/api/v1/items/6/hls", "second", ["0.000"])
        )
        with self.assertRaisesRegex(RuntimeError, "HLS reader registration"):
            extra_reader.verify(playback)

        reloaded_direct = self.make_fixture()
        complete_playback(reloaded_direct)
        reloaded_direct.accounts["cinema"].state["item_6_reads"] = 3
        with self.assertRaisesRegex(RuntimeError, "direct item reads"):
            reloaded_direct.verify(playback)

        no_expiry_cleanup = self.make_fixture()
        complete_playback(no_expiry_cleanup)
        no_expiry_cleanup.accounts["cinema"].unauthorized_requests = []
        with self.assertRaisesRegex(RuntimeError, "final progress save"):
            no_expiry_cleanup.verify(playback)

        no_direct = self.make_fixture()
        complete_playback(no_direct)
        no_direct.media_requests = {
            "master.m3u8",
            "video.m3u8",
            "init.mp4",
            "segment_0.m4s",
        }
        with self.assertRaisesRegex(RuntimeError, "direct playback"):
            no_direct.verify(playback)

        no_release = self.make_fixture()
        complete_playback(no_release)
        no_release.hls_released = False
        with self.assertRaisesRegex(RuntimeError, "HLS resources"):
            no_release.verify(playback)

        downloads = [
            "testDownloadsManagerMetadataAndActions",
            "testDownloadOptionsRecommendationAndErrors",
        ]
        download_fixture = self.download_fixture()
        download_fixture.verify(downloads)

        offline_network = self.download_fixture()
        offline_network.accounts["downloader"].request_log.append(
            ("GET", "/api/v1/items/6/stream")
        )
        with self.assertRaisesRegex(RuntimeError, "offline playback network"):
            offline_network.verify(downloads)

        broken_options = self.download_fixture()
        broken_options.accounts["options"].state["original_requests"] = [
            ("6", 200),
            ("6", 200),
            ("6", 200),
            ("7", 422),
        ]
        with self.assertRaisesRegex(RuntimeError, "original download requests"):
            broken_options.verify(downloads)

    def test_downloader_verifier_requires_complete_ordered_phase_evidence(self):
        downloads = [
            "testDownloadsManagerMetadataAndActions",
            "testDownloadOptionsRecommendationAndErrors",
        ]
        cases = [
            (
                lambda fixture: fixture.accounts["downloader"].state.update(
                    request_phases=[]
                ),
                "Missing downloader request phase boundaries",
            ),
            (
                lambda fixture: fixture.accounts["downloader"].state.update(
                    request_phases=fixture.accounts["downloader"].state[
                        "request_phases"
                    ][:-1]
                ),
                "Unexpected downloader request phases",
            ),
            (
                lambda fixture: fixture.accounts["downloader"].state.update(
                    request_phases=[
                        fixture.accounts["downloader"].state["request_phases"][1],
                        fixture.accounts["downloader"].state["request_phases"][0],
                        *fixture.accounts["downloader"].state["request_phases"][2:],
                    ]
                ),
                "Unexpected downloader request phases",
            ),
            (
                lambda fixture: fixture.accounts["downloader"].state.update(
                    request_phases=[
                        (name, len(fixture.accounts["downloader"].request_log) + 1
                         if index == 0 else index)
                        for index, (name, _) in enumerate(
                            fixture.accounts["downloader"].state["request_phases"]
                        )
                    ]
                ),
                "phase indices",
            ),
        ]
        for mutate, pattern in cases:
            fixture = self.download_fixture()
            mutate(fixture)
            with self.subTest(pattern=pattern), self.assertRaisesRegex(
                RuntimeError, pattern
            ):
                fixture.verify(downloads)

        missing_hidden_read = self.download_fixture(
            segments={
                "home_hidden": [
                    ("GET", "/api/v1/home"),
                    ("GET", "/api/v1/downloads"),
                    ("GET", "/api/v1/items/7"),
                ]
            }
        )
        with self.assertRaisesRegex(RuntimeError, "hidden-feed exact-ID metadata"):
            missing_hidden_read.verify(downloads)

        not_hidden = self.download_fixture(hidden_home_requests=0)
        with self.assertRaisesRegex(RuntimeError, "hidden Home feed requests"):
            not_hidden.verify(downloads)

    def test_downloader_verifier_phase_boundaries_reject_offline_and_details_traffic(
        self,
    ):
        downloads = [
            "testDownloadsManagerMetadataAndActions",
            "testDownloadOptionsRecommendationAndErrors",
        ]
        self.download_fixture().verify(downloads)
        base = self.downloader_segments()
        cases = [
            ("offline_playback", ("GET", "/api/v1/items/6"),
             "offline_playback item reads"),
            ("offline_playback", ("GET", "/api/v1/items/6/technical-info"),
             "offline_playback technical-info reads"),
            ("offline_playback", ("GET", "/api/v1/items/6/stream"),
             "offline playback network"),
            ("offline_playback", ("GET", "/api/v1/items/6/download/options"),
             "unexpected item requests"),
            ("offline_resume", ("GET", "/api/v1/items/6"),
             "offline_resume item reads"),
            ("offline_resume", ("GET", "/api/v1/items/6/technical-info"),
             "offline_resume technical-info reads"),
            ("local_resume", ("GET", "/api/v1/items/6"),
             "local_resume item reads"),
            ("local_resume", ("GET", "/api/v1/items/6/technical-info"),
             "local_resume technical-info reads"),
            ("local_resume", ("GET", "/api/v1/items/6/playback-state"),
             "offline playback network"),
            ("preamble", ("GET", "/api/v1/items/6/technical-info"),
             "preamble technical-info reads"),
            ("home_hidden", ("GET", "/api/v1/items/6/technical-info"),
             "home_hidden technical-info reads"),
            ("offline_navigation", ("GET", "/api/v1/items/6/technical-info"),
             "offline_navigation technical-info reads"),
            ("offline_navigation", ("GET", "/api/v1/items/8"),
             "Unexpected item metadata reads"),
            ("home_identity", ("GET", "/api/v1/items/6/technical-info"),
             "home_identity technical-info reads"),
            ("post_local_resume", ("GET", "/api/v1/items/6/technical-info"),
             "post_local_resume technical-info reads"),
            ("library_details", ("GET", "/api/v1/items/6/stream"),
             "offline playback network"),
        ]
        for phase, request, pattern in cases:
            fixture = self.download_fixture(
                segments={phase: [*base[phase], request]}
            )
            with self.subTest(phase=phase, request=request), self.assertRaisesRegex(
                RuntimeError, pattern
            ):
                fixture.verify(downloads)

    def test_downloader_verifier_proves_details_and_tolerates_metadata_refresh(self):
        downloads = [
            "testDownloadsManagerMetadataAndActions",
            "testDownloadOptionsRecommendationAndErrors",
        ]
        base = self.downloader_segments()
        tolerant = self.download_fixture(
            segments={
                "preamble": [
                    *base["preamble"],
                    ("GET", "/api/v1/items/6"),
                    ("GET", "/api/v1/items/10"),
                ],
                "home_hidden": [
                    *base["home_hidden"],
                    ("GET", "/api/v1/items/6"),
                    ("GET", "/api/v1/items/6"),
                ],
                "offline_navigation": [
                    *base["offline_navigation"],
                    ("GET", "/api/v1/items/6"),
                    ("GET", "/api/v1/items/7"),
                    ("GET", "/api/v1/items/10"),
                ],
                "home_identity": [
                    *base["home_identity"],
                    ("GET", "/api/v1/items/6"),
                ],
            }
        )
        tolerant.verify(downloads)

        cases = [
            (
                {"library_details": [("GET", "/api/v1/items/6/technical-info")]},
                "library Details item reads",
            ),
            (
                {"library_details": [("GET", "/api/v1/items/6")]},
                "library Details technical-info reads",
            ),
            (
                {
                    "library_details": [
                        ("GET", "/api/v1/items/6"),
                        ("GET", "/api/v1/items/6"),
                        ("GET", "/api/v1/items/6/technical-info"),
                    ]
                },
                "library Details item reads",
            ),
            (
                {
                    "library_details": [
                        ("GET", "/api/v1/items/6"),
                        ("GET", "/api/v1/items/7/technical-info"),
                    ]
                },
                "unexpected item requests",
            ),
        ]
        for segments, pattern in cases:
            fixture = self.download_fixture(segments=segments)
            with self.subTest(segments=segments), self.assertRaisesRegex(
                RuntimeError, pattern
            ):
                fixture.verify(downloads)


class HomeFeedControlTests(unittest.TestCase):
    def test_hidden_items_are_downloader_scoped_and_reset(self):
        control = ui_fixture.HomeFeedControl()
        control.configure(hidden_item_ids=["6", "7", "6"])
        self.assertEqual(control.hidden_item_ids("downloader"), frozenset({"6", "7"}))
        for username in ("viewer", "cinema", "library", "options"):
            self.assertEqual(control.hidden_item_ids(username), frozenset())
        self.assertEqual(
            control.snapshot(),
            {"account": "downloader", "hidden_item_ids": ["6", "7"]},
        )
        control.reset()
        self.assertEqual(control.hidden_item_ids("downloader"), frozenset())
        self.assertEqual(
            control.snapshot(),
            {"account": "downloader", "hidden_item_ids": []},
        )
        for invalid in ("6", [6], [""], ["6", None]):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                control.configure(hidden_item_ids=invalid)

    def test_home_endpoint_hides_items_only_for_downloader_and_resets(self):
        fixture = ui_fixture.Fixture([])
        thread = threading.Thread(target=fixture.serve_forever, daemon=True)
        thread.start()
        try:
            for username in ("downloader", "cinema"):
                fixture.accounts[username].events.append("login")
            fixture.home_control.configure(
                hidden_item_ids=["6", "7", "8", "10", "11"]
            )

            def home_ids(username):
                account = fixture.accounts[username]
                request = urllib.request.Request(
                    f"http://127.0.0.1:{fixture.server_port}/api/v1/home",
                    headers={
                        "Authorization": f"Bearer {account.token}",
                        "X-Mariner-Device": account.device,
                    },
                )
                with urllib.request.urlopen(request, timeout=5) as response:
                    payload = json.load(response)
                return {
                    entry["item"]["id"]
                    for row in payload["recently_added"]
                    for entry in row["recently_added"]
                }

            self.assertEqual(home_ids("downloader"), set())
            self.assertEqual(home_ids("cinema"), {"6", "7", "8", "10", "11"})
            self.assertEqual(
                fixture.accounts["downloader"].state["hidden_home_requests"], 1
            )
            self.assertEqual(
                fixture.accounts["cinema"].state.get("hidden_home_requests", 0), 0
            )
            fixture.reset_journey_controls()
            self.assertEqual(
                home_ids("downloader"), {"6", "7", "8", "10", "11"}
            )
            self.assertEqual(
                fixture.accounts["downloader"].state["hidden_home_requests"], 1
            )
        finally:
            fixture.shutdown()
            fixture.server_close()
            thread.join(timeout=5)

    def test_request_phases_record_monotonic_indices_and_enforce_order(self):
        fixture = object.__new__(ui_fixture.Fixture)
        fixture.accounts = ui_fixture.accounts()
        fixture.state_lock = threading.Lock()
        account = fixture.accounts["downloader"]
        account.request_log.extend([
            ("GET", "/api/v1/home"),
            ("GET", "/api/v1/items/6"),
        ])
        self.assertEqual(
            fixture.record_request_phase("home_hidden"),
            {"phases": [["home_hidden", 2]]},
        )
        with self.assertRaisesRegex(ValueError, "Unsupported"):
            fixture.record_request_phase("not-a-phase")
        with self.assertRaisesRegex(ValueError, "expected"):
            fixture.record_request_phase("offline_navigation")
        account.request_log.append(("GET", "/api/v1/home"))
        self.assertEqual(
            fixture.record_request_phase("offline_playback"),
            {
                "phases": [
                    ["home_hidden", 2],
                    ["offline_playback", 3],
                ]
            },
        )
        self.assertEqual(
            account.state["request_phases"],
            [("home_hidden", 2), ("offline_playback", 3)],
        )
        with self.assertRaisesRegex(ValueError, "non-empty"):
            fixture.record_request_phase("")


class FullRunGuardTests(unittest.TestCase):
    def run_verify(self, arguments, **environment):
        return subprocess.run(
            ["bash", "scripts/verify.sh", *arguments],
            cwd=ROOT,
            env=clean_environment(**environment),
            capture_output=True,
            text=True,
        )

    def test_full_verification_lists_every_gate(self):
        result = self.run_verify(["--all", "--list"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "Gates: guards kit-test coverage ios-build ios-test ui-test "
            "release-build macos-build macos-test project-drift",
            result.stdout,
        )

    def test_full_verification_rejects_journey_narrowing(self):
        first, second = JOURNEYS[0], JOURNEYS[1]
        cases = [
            {"MARINER_UI_ONLY_TEST": first},
            {"MARINER_UI_ONLY_TEST": ""},
            {"MARINER_UI_TESTS": f"{first},{second}"},
            {"MARINER_UI_TESTS": ""},
        ]
        for flags in (["--all", "--list"], ["--scope=all", "--list"]):
            for env in cases:
                with self.subTest(flags=flags, env=env):
                    result = self.run_verify(flags, **env)
                    self.assertEqual(result.returncode, 2)
                    self.assertIn("cannot be narrowed", result.stderr)
                    self.assertNotIn("Gates:", result.stdout)

    def test_scoped_ui_gate_still_allows_local_selection(self):
        result = self.run_verify(
            ["--only=ui-test", "--list"],
            MARINER_UI_TESTS=f"{JOURNEYS[0]},{JOURNEYS[1]}",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Gates: ui-test", result.stdout)

    def test_release_workflow_uses_full_gate_without_narrowing(self):
        workflow = (ROOT / ".github/workflows/verify.yml").read_text(
            encoding="utf-8"
        )
        plan = json.loads((ROOT / "scripts/ci/ui_partitions.json").read_text(encoding="utf-8"))
        selected = [name for lane in plan["partitions"] for name in lane["journeys"]]
        self.assertCountEqual(selected, JOURNEYS)
        self.assertIn("scripts/ci/run_lane.py", workflow)
        self.assertIn("scripts/ci/aggregate_evidence.py", workflow)
        self.assertNotIn("MARINER_UI_ONLY_TEST", workflow)
        self.assertNotIn("MARINER_UI_TESTS", workflow)


class SchedulerTests(unittest.TestCase):
    def test_lane_width_parsing_and_serial_fallback(self):
        self.assertEqual(
            ui_scheduler.parse_lane_width({}, 25),
            ui_scheduler.DEFAULT_LOCAL_WIDTH,
        )
        self.assertEqual(ui_scheduler.parse_lane_width({"MARINER_UI_LANES": "1"}, 25), 1)
        self.assertEqual(ui_scheduler.parse_lane_width({"MARINER_UI_LANES": " 4 "}, 25), 4)
        self.assertEqual(ui_scheduler.parse_lane_width({}, 1), 1)
        self.assertEqual(ui_scheduler.parse_lane_width({"MARINER_UI_LANES": "4"}, 2), 2)
        for raw in ("", " ", "0", "-1", "1.5", "two", "+2"):
            with self.subTest(raw=raw), self.assertRaises(RuntimeError):
                ui_scheduler.parse_lane_width({"MARINER_UI_LANES": raw}, 25)

    def test_history_timings_are_robust_and_merge_bounded_samples(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "timings.json"
            known = ["testA", "testB", "testC"]
            timings, info = ui_scheduler.load_timings(
                {"MARINER_UI_TIMINGS_FILE": str(path)}, known
            )
            self.assertEqual(timings, {j: ui_scheduler.DEFAULT_JOURNEY_SECONDS for j in known})
            self.assertIn("not found", info["notes"][0])

            path.write_text("{not json", encoding="utf-8")
            timings, info = ui_scheduler.load_timings(
                {"MARINER_UI_TIMINGS_FILE": str(path)}, known
            )
            self.assertEqual(timings["testA"], ui_scheduler.DEFAULT_JOURNEY_SECONDS)
            self.assertIn("invalid JSON", info["notes"][0])

            path.write_text(json.dumps({"schema": 2, "journeys": {}}), encoding="utf-8")
            timings, info = ui_scheduler.load_timings(
                {"MARINER_UI_TIMINGS_FILE": str(path)}, known
            )
            self.assertEqual(timings["testA"], ui_scheduler.DEFAULT_JOURNEY_SECONDS)
            self.assertIn("schema mismatch", info["notes"][0])

            path.write_text(json.dumps({
                "schema": 1,
                "journeys": {
                    "testA": {"samples_seconds": [40, 60, 50], "seconds": 50},
                    "testB": {"seconds": True},
                    "testC": -5,
                    "testUnknown": 12,
                },
            }), encoding="utf-8")
            timings, info = ui_scheduler.load_timings(
                {"MARINER_UI_TIMINGS_FILE": str(path)}, known
            )
            self.assertEqual(timings["testA"], 50.0)
            self.assertEqual(timings["testB"], ui_scheduler.DEFAULT_JOURNEY_SECONDS)
            self.assertEqual(timings["testC"], ui_scheduler.DEFAULT_JOURNEY_SECONDS)
            self.assertEqual(info["loaded"], 1)
            self.assertTrue(any("testB" in note for note in info["notes"]))
            self.assertTrue(any("unknown" in note for note in info["notes"]))

            disabled, info = ui_scheduler.load_timings(
                {"MARINER_UI_TIMINGS_FILE": "off"}, known
            )
            self.assertTrue(info["disabled"])
            self.assertEqual(disabled["testA"], ui_scheduler.DEFAULT_JOURNEY_SECONDS)

            for index in range(7):
                ui_scheduler.write_history(path, {"testA": 10.0 + index, "testB": 20.0})
            payload = json.loads(path.read_text(encoding="utf-8"))
            samples = payload["journeys"]["testA"]["samples_seconds"]
            self.assertEqual(len(samples), ui_scheduler.MAX_HISTORY_SAMPLES)
            self.assertEqual(samples, [12.0, 13.0, 14.0, 15.0, 16.0])
            self.assertEqual(payload["journeys"]["testA"]["seconds"], 14.0)
            self.assertIn("testUnknown", payload["journeys"])
            ui_scheduler.write_history(
                path, {"testC": 30.0}, known_journeys=known
            )
            payload = json.loads(path.read_text(encoding="utf-8"))
            self.assertNotIn("testUnknown", payload["journeys"])
            self.assertEqual(payload["journeys"]["testC"]["seconds"], 30.0)
            self.assertEqual(payload["journeys"]["testA"]["seconds"], 14.0)
            self.assertEqual(
                [entry.name for entry in Path(temp).iterdir() if entry.name.endswith(".tmp")],
                [],
            )

    def test_deterministic_lpt_plan_balances_widths_one_to_four(self):
        journeys = [f"testJ{index:02d}" for index in range(25)]
        timings = {
            journey: float(10 + (index * 17) % 55)
            for index, journey in enumerate(journeys)
        }
        explicit = ui_scheduler.plan_lanes(
            journeys, 1, timings
        )
        self.assertEqual(explicit["width"], 1)
        self.assertEqual(explicit["lanes"][0]["journeys"], journeys)
        self.assertEqual(explicit["estimated_critical_path_seconds"], round(sum(timings.values()), 3))

        previous = explicit["estimated_critical_path_seconds"]
        for width in (2, 3, 4):
            plan = ui_scheduler.plan_lanes(journeys, width, timings)
            again = ui_scheduler.plan_lanes(journeys, width, timings)
            self.assertEqual(plan, again)
            self.assertEqual(plan["width"], width)
            self.assertEqual(len(plan["lanes"]), width)
            flattened = [j for lane in plan["lanes"] for j in lane["journeys"]]
            self.assertEqual(sorted(flattened), sorted(journeys))
            self.assertEqual(len(set(flattened)), len(journeys))
            self.assertLessEqual(plan["estimated_critical_path_seconds"], previous)
            self.assertGreaterEqual(plan["estimated_critical_path_seconds"], max(timings.values()))
            loads = [lane["estimated_seconds"] for lane in plan["lanes"]]
            self.assertLessEqual(max(loads) - min(loads), max(timings.values()))
            previous = plan["estimated_critical_path_seconds"]

        clamped = ui_scheduler.plan_lanes(["testA"], 4, {"testA": 900})
        self.assertEqual(clamped["width"], 1)
        self.assertEqual(clamped["lanes"][0]["journeys"], ["testA"])


class PartitionContractTests(unittest.TestCase):
    def make_manifest(self, temp, partitions=None):
        journey_list = list(JOURNEYS)
        if partitions is None:
            partitions = [
                {"id": "ui-01", "journeys": journey_list[:13]},
                {"id": "ui-02", "journeys": journey_list[13:]},
            ]
        path = Path(temp) / "ui_partitions.json"
        path.write_text(
            json.dumps({"schema": 1, "partitions": partitions}),
            encoding="utf-8",
        )
        return path

    def canonical_report(self, root, partition="ui-01"):
        return (
            Path(root).resolve()
            / ".build"
            / "ci-evidence"
            / partition
            / "ui_partition_report.json"
        )

    def environment(self, manifest, partition="ui-01", report=None, **extra):
        temp_dir = Path(manifest).parent.resolve()
        env = {
            "GITHUB_ACTIONS": "true",
            "MARINER_UI_PARTITION": partition,
            "MARINER_UI_PARTITION_REPORT": str(
                report or self.canonical_report(temp_dir, partition)
            ),
            "MARINER_UI_PARTITIONS_FILE": str(manifest),
        }
        env.update(extra)
        return env

    def test_partition_manifest_requires_safe_disjoint_complete_union(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            manifest_path = self.make_manifest(temp)
            config = ui_partition.parse_partition_config(
                self.environment(manifest_path),
                sorted(ui_fixture.JOURNEY_ACCOUNTS),
                root=root,
            )
            self.assertEqual(config["id"], "ui-01")
            self.assertEqual(config["journeys"], list(JOURNEYS[:13]))
            self.assertEqual(
                config["report_path"], str(self.canonical_report(root))
            )
            self.assertIsNone(ui_partition.parse_partition_config({}, sorted(JOURNEYS)))

            invalid_payloads = [
                {"schema": 2, "partitions": [{"id": "ui-01", "journeys": list(JOURNEYS)}]},
                {"schema": 1, "partitions": []},
                {"schema": 1, "partitions": [{"id": "ui-01", "journeys": []}]},
                {"schema": 1, "partitions": [
                    {"id": "ui-01", "journeys": list(JOURNEYS)},
                    {"id": "ui-02", "journeys": list(JOURNEYS)},
                ]},
                {"schema": 1, "partitions": [
                    {"id": "ui-01", "journeys": list(JOURNEYS)[:-1]},
                ]},
                {"schema": 1, "partitions": [
                    {"id": "ui-01", "journeys": [*JOURNEYS[:-1], "testMissing"]},
                ]},
                {"schema": 1, "partitions": [
                    {"id": "ui-01", "journeys": list(JOURNEYS[:2])},
                    {"id": "ui-01", "journeys": list(JOURNEYS[2:])},
                ]},
            ]
            for payload in invalid_payloads:
                path = Path(temp) / "bad.json"
                path.write_text(json.dumps(payload), encoding="utf-8")
                env = self.environment(manifest_path)
                env["MARINER_UI_PARTITIONS_FILE"] = str(path)
                with self.subTest(payload=payload), self.assertRaises(RuntimeError):
                    ui_partition.parse_partition_config(
                        env, sorted(ui_fixture.JOURNEY_ACCOUNTS), root=root
                    )
            for bad_id in ("../ui-01", "UI-01", "a/b", "x" * 33):
                path = Path(temp) / "bad-id.json"
                path.write_text(json.dumps({
                    "schema": 1,
                    "partitions": [{"id": bad_id, "journeys": list(JOURNEYS)}],
                }), encoding="utf-8")
                env = self.environment(manifest_path)
                env["MARINER_UI_PARTITIONS_FILE"] = str(path)
                with self.subTest(bad_id=bad_id), self.assertRaises(RuntimeError):
                    ui_partition.parse_partition_config(
                        env, sorted(ui_fixture.JOURNEY_ACCOUNTS), root=root
                    )

    def test_partition_config_rejects_local_ci_selectors_and_partial_all(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            manifest_path = self.make_manifest(temp)
            good = self.environment(manifest_path)
            cases = [
                {**good, "GITHUB_ACTIONS": ""},
                {**good, "MARINER_UI_ONLY_TEST": JOURNEYS[0]},
                {**good, "MARINER_UI_TESTS": f"{JOURNEYS[0]},{JOURNEYS[1]}"},
                {**good, "MARINER_UI_REQUIRE_ALL": "1"},
                {k: v for k, v in good.items() if k != "MARINER_UI_PARTITION_REPORT"},
                {**good, "MARINER_UI_PARTITION": "ui-99"},
                {**good, "MARINER_UI_PARTITION": ""},
                {**good, "MARINER_UI_PARTITION": "../ui-01"},
                {**good, "MARINER_UI_PARTITION_REPORT": str(Path(temp) / "report.json")},
                {**good, "MARINER_UI_PARTITION_REPORT": str(
                    root / ".build" / "ci-evidence" / "ui-02" / "ui_partition_report.json"
                )},
            ]
            for env in cases:
                with self.subTest(env=env), self.assertRaises(RuntimeError):
                    ui_partition.parse_partition_config(
                        env, sorted(ui_fixture.JOURNEY_ACCOUNTS), root=root
                    )
            with self.assertRaises(RuntimeError):
                ui_partition.parse_partition_config(
                    {"MARINER_UI_PARTITION_REPORT": str(Path(temp) / "report.json")},
                    sorted(ui_fixture.JOURNEY_ACCOUNTS),
                    root=root,
                )

    def test_enumeration_union_and_atomic_canonical_report_contract(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            manifest_path = self.make_manifest(temp)
            env = self.environment(manifest_path)
            config = ui_partition.parse_partition_config(
                env, sorted(ui_fixture.JOURNEY_ACCOUNTS), root=root
            )
            self.assertTrue(
                ui_partition.verify_partition_enumeration(
                    config, set(JOURNEYS), JOURNEYS
                )
            )
            with self.assertRaises(RuntimeError):
                ui_partition.verify_partition_enumeration(
                    config, set(JOURNEYS[:-1]), JOURNEYS
                )
            report_path = Path(config["report_path"])
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text('{"stale": true}\n', encoding="utf-8")
            self.assertTrue(
                ui_partition.remove_stale_report(
                    report_path, root=root, lane_id="ui-01"
                )
            )
            self.assertFalse(report_path.exists())
            self.assertFalse(
                ui_partition.remove_stale_report(
                    report_path, root=root, lane_id="ui-01"
                )
            )
            selected = config["journeys"]
            payload = ui_partition.write_partition_report(
                report_path,
                config,
                selected,
                list(selected),
                list(selected),
                sorted(JOURNEYS),
                True,
                root=root,
            )
            self.assertEqual(
                set(payload),
                {
                    "schema", "partition", "selected", "executed",
                    "passed", "enumerated", "full_union_verified",
                },
            )
            self.assertEqual(payload["schema"], 1)
            self.assertEqual(payload["partition"], "ui-01")
            self.assertEqual(payload["selected"], selected)
            self.assertEqual(payload["executed"], selected)
            self.assertEqual(payload["passed"], selected)
            self.assertEqual(payload["enumerated"], sorted(JOURNEYS))
            self.assertIs(payload["full_union_verified"], True)
            self.assertEqual(json.loads(report_path.read_text(encoding="utf-8")), payload)
            self.assertEqual(list(root.rglob("*.tmp")), [])
            with self.assertRaises(RuntimeError):
                ui_partition.write_partition_report(
                    report_path, config, selected, selected, selected[:-1],
                    sorted(JOURNEYS), True, root=root,
                )
            with self.assertRaises(RuntimeError):
                ui_partition.write_partition_report(
                    report_path, config, selected, selected, selected,
                    sorted(JOURNEYS), False, root=root,
                )
            self.assertEqual(json.loads(report_path.read_text(encoding="utf-8")), payload)

    def test_report_writes_and_deletions_are_limited_to_safe_canonical_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            manifest_path = self.make_manifest(temp)
            config = ui_partition.parse_partition_config(
                self.environment(manifest_path),
                sorted(ui_fixture.JOURNEY_ACCOUNTS),
                root=root,
            )
            selected = config["journeys"]
            victim = root / "victim.json"
            victim.write_text("keep", encoding="utf-8")
            env = self.environment(manifest_path, report=victim)
            with self.assertRaisesRegex(RuntimeError, "canonical"):
                ui_partition.parse_partition_config(
                    env, sorted(ui_fixture.JOURNEY_ACCOUNTS), root=root
                )
            with self.assertRaisesRegex(RuntimeError, "canonical"):
                ui_partition.write_partition_report(
                    victim, config, selected, selected, selected,
                    sorted(JOURNEYS), True, root=root,
                )
            with self.assertRaisesRegex(RuntimeError, "canonical"):
                ui_partition.remove_stale_report(victim, root=root)
            self.assertEqual(victim.read_text(encoding="utf-8"), "keep")
            self.assertEqual(
                ui_partition.clear_stale_canonical_partition_report(
                    env, root=root
                ),
                None,
            )
            self.assertEqual(victim.read_text(encoding="utf-8"), "keep")

            # A symlinked evidence directory must never escape the checkout.
            outside = root / "outside"
            outside.mkdir()
            escaped = outside / "ui-01" / "ui_partition_report.json"
            escaped.parent.mkdir()
            escaped.write_text("outside", encoding="utf-8")
            (root / ".build").mkdir()
            (root / ".build" / "ci-evidence").symlink_to(outside)
            canonical_escaped = (
                root / ".build" / "ci-evidence" / "ui-01" / "ui_partition_report.json"
            )
            canonical_env = self.environment(manifest_path)
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.parse_partition_config(
                    canonical_env,
                    sorted(ui_fixture.JOURNEY_ACCOUNTS),
                    root=root,
                )
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.write_partition_report(
                    canonical_escaped, config, selected, selected, selected,
                    sorted(JOURNEYS), True, root=root,
                )
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.remove_stale_report(
                    canonical_escaped, root=root, lane_id="ui-01"
                )
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.clear_stale_canonical_partition_report(
                    self.environment(manifest_path), root=root
                )
            self.assertEqual(escaped.read_text(encoding="utf-8"), "outside")
            (root / ".build" / "ci-evidence").unlink()

            # A symlinked report file itself must not be followed or unlinked.
            safe_dir = root / ".build" / "ci-evidence" / "ui-01"
            safe_dir.mkdir(parents=True)
            target = outside / "report-target.json"
            target.write_text("target", encoding="utf-8")
            report_link = safe_dir / "ui_partition_report.json"
            report_link.symlink_to(target)
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.parse_partition_config(
                    self.environment(manifest_path),
                    sorted(ui_fixture.JOURNEY_ACCOUNTS),
                    root=root,
                )
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.remove_stale_report(
                    report_link, root=root, lane_id="ui-01"
                )
            with self.assertRaisesRegex(RuntimeError, "unsafe"):
                ui_partition.write_partition_report(
                    report_link, config, selected, selected, selected,
                    sorted(JOURNEYS), True, root=root,
                )
            self.assertEqual(target.read_text(encoding="utf-8"), "target")
            self.assertTrue(report_link.is_symlink())

            # Non-CI runs never delete the canonical stale report.
            report_link.unlink()
            canonical = safe_dir / "ui_partition_report.json"
            canonical.write_text("stale", encoding="utf-8")
            local_env = {"MARINER_UI_PARTITION": "ui-01",
                         "MARINER_UI_PARTITION_REPORT": str(canonical)}
            self.assertIsNone(
                ui_partition.clear_stale_canonical_partition_report(
                    local_env, root=root
                )
            )
            self.assertTrue(canonical.exists())
            self.assertTrue(
                ui_partition.clear_stale_canonical_partition_report(
                    self.environment(manifest_path), root=root
                )
            )
            self.assertFalse(canonical.exists())
            self.assertIs(
                ui_partition.clear_stale_canonical_partition_report(
                    self.environment(manifest_path), root=root
                ),
                False,
            )

    def test_stale_canonical_report_removed_before_early_timeout_or_selector_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            canonical = self.canonical_report(root, "ui-01")
            manifest_path = self.make_manifest(temp)
            for label, extra in (
                ("timeout", {"MARINER_UI_JOURNEY_TIMEOUT": "0"}),
                ("selector", {"MARINER_UI_ONLY_TEST": "testMissingJourney"}),
            ):
                canonical.parent.mkdir(parents=True, exist_ok=True)
                canonical.write_text('{"stale": true}\n', encoding="utf-8")
                env = self.environment(manifest_path, **extra)
                with self.subTest(label=label), working_directory(temp), patch.dict(
                    os.environ, env, clear=True
                ), patch.object(
                    ui_fixture, "simctl",
                    side_effect=AssertionError("simctl must not run"),
                ) as simctl, patch.object(
                    ui_fixture.subprocess, "run",
                    side_effect=AssertionError("subprocess must not run"),
                ) as run, patch.object(
                    ui_fixture.subprocess, "Popen",
                    side_effect=AssertionError("process must not start"),
                ) as popen, contextlib.redirect_stdout(io.StringIO()):
                    with self.assertRaises(RuntimeError):
                        ui_fixture.run()
                    simctl.assert_not_called()
                    run.assert_not_called()
                    popen.assert_not_called()
                self.assertFalse(canonical.exists())
            # The shell helper mode performs the same validated canonical cleanup.
            canonical.parent.mkdir(parents=True, exist_ok=True)
            canonical.write_text('{"stale": true}\n', encoding="utf-8")
            victim = root / "victim.json"
            victim.write_text("keep", encoding="utf-8")
            arbitrary_env = {
                "GITHUB_ACTIONS": "true",
                "MARINER_UI_PARTITION": "ui-01",
                "MARINER_UI_PARTITION_REPORT": str(victim),
            }
            completed = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    str(ROOT / "scripts/verify/ui_fixture.py"),
                    "--clear-canonical-partition-report",
                ],
                cwd=temp,
                env=clean_environment(**arbitrary_env),
                capture_output=True,
                text=True,
            )
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self.assertEqual(victim.read_text(encoding="utf-8"), "keep")
            self.assertTrue(canonical.exists())
            completed = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    str(ROOT / "scripts/verify/ui_fixture.py"),
                    "--clear-canonical-partition-report",
                ],
                cwd=temp,
                env=clean_environment(**self.environment(manifest_path)),
                capture_output=True,
                text=True,
            )
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self.assertFalse(canonical.exists())


class PermissionErrorCleanupTests(unittest.TestCase):
    def start_group_with_child(self, temp):
        pidfile = Path(temp) / "pids"
        script = (
            'echo $$ > "$PIDFILE"; '
            'sleep 30 & echo $! >> "$PIDFILE"; '
            'trap "" TERM; sleep 30'
        )
        process = subprocess.Popen(
            ["bash", "-c", script],
            env=dict(os.environ, PIDFILE=str(pidfile)),
            start_new_session=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            if pidfile.exists():
                lines = [
                    line for line in pidfile.read_text(encoding="utf-8").splitlines()
                    if line.strip()
                ]
                if len(lines) >= 2:
                    break
            time.sleep(0.02)
        pids = [
            int(line)
            for line in pidfile.read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]
        self.assertEqual(len(pids), 2)
        self.addCleanup(
            lambda: (
                process.poll() is None and process.kill(),
                process.wait(timeout=5),
            )
        )
        return process, pids

    def test_killpg_permission_error_proves_ownership_and_terminates_group(self):
        with tempfile.TemporaryDirectory() as temp:
            process, pids = self.start_group_with_child(temp)
            with patch.object(
                ui_fixture.os,
                "killpg",
                side_effect=PermissionError("denied"),
            ):
                started = time.monotonic()
                ui_fixture.terminate_owned_process_group(process, grace=0.2)
                elapsed = time.monotonic() - started
            self.assertLess(elapsed, 3.0)
            self.assertIsNotNone(process.poll())
            for pid in pids:
                self.assertTrue(wait_until_not_alive(pid), f"owned process {pid} survived")

    def test_timeout_with_killpg_permission_error_fails_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            pidfile = Path(temp) / "pids"
            script = (
                'echo $$ > "$PIDFILE"; '
                'sleep 30 & echo $! >> "$PIDFILE"; '
                'trap "" TERM; sleep 30'
            )
            stream = io.StringIO()
            with patch.object(
                ui_fixture.os,
                "killpg",
                side_effect=PermissionError("denied"),
            ):
                result = ui_fixture.run_bounded_command(
                    ["bash", "-c", script],
                    env=dict(os.environ, PIDFILE=str(pidfile)),
                    label="permission journey",
                    timeout=0.3,
                    progress_interval=0.1,
                    terminate_grace=0.2,
                    output_stream=stream,
                )
            self.assertTrue(result.timed_out)
            self.assertIn("timed out after", result.problem)
            pids = [
                int(line)
                for line in pidfile.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
            self.assertEqual(len(pids), 2)
            for pid in pids:
                self.assertTrue(wait_until_not_alive(pid), f"owned process {pid} survived")

    def test_unconfirmed_cleanup_fails_visibly(self):
        process = subprocess.Popen(
            ["sleep", "30"],
            start_new_session=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self.addCleanup(
            lambda: (
                process.poll() is None and process.kill(),
                process.wait(timeout=5),
            )
        )
        with patch.object(
            ui_fixture.os,
            "killpg",
            side_effect=PermissionError("denied"),
        ), patch.object(
            ui_fixture,
            "_ps_owned_group_members",
            side_effect=RuntimeError("ps unavailable"),
        ):
            with self.assertRaisesRegex(RuntimeError, "ps unavailable|Unable"):
                ui_fixture.terminate_owned_process_group(process, grace=0.1)
        self.assertTrue(
            wait_until_not_alive(process.pid),
            "owned process fallback termination was not attempted",
        )

    def test_cancel_event_bounds_command_and_keeps_unrelated_process(self):
        with tempfile.TemporaryDirectory() as temp:
            pidfile = Path(temp) / "pids"
            script = (
                'echo $$ > "$PIDFILE"; '
                'sleep 30 & echo $! >> "$PIDFILE"; '
                "sleep 30"
            )
            cancel = threading.Event()
            unrelated = subprocess.Popen(["sleep", "30"], start_new_session=True)
            self.addCleanup(
                lambda: (
                    unrelated.poll() is None and unrelated.kill(),
                    unrelated.wait(timeout=5),
                )
            )

            def trigger():
                time.sleep(0.15)
                cancel.set()

            thread = threading.Thread(target=trigger, daemon=True)
            thread.start()
            stream = io.StringIO()
            result = ui_fixture.run_bounded_command(
                ["bash", "-c", script],
                env=dict(os.environ, PIDFILE=str(pidfile)),
                label="cancel journey",
                timeout=30,
                progress_interval=5,
                terminate_grace=0.2,
                output_stream=stream,
                cancel_event=cancel,
            )
            thread.join(timeout=2)
            self.assertTrue(result.cancelled)
            self.assertFalse(result.timed_out)
            self.assertIn("was cancelled", result.problem)
            self.assertIn("ERROR: cancel journey was cancelled", stream.getvalue())
            pids = [
                int(line)
                for line in pidfile.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
            for pid in pids:
                self.assertTrue(wait_until_not_alive(pid))
            self.assertIsNone(unrelated.poll())


def make_synthetic_evidence(journeys=None, *, width=1, partition_id=None,
                            root=None, complete=None):
    all_journeys = list(JOURNEYS)
    selected = list(journeys) if journeys is not None else all_journeys
    manifest = ui_fixture.current_manifest(all_journeys)
    timing_model = {journey: 90.0 for journey in all_journeys}
    plan = ui_scheduler.plan_lanes(selected, width, timing_model)
    if partition_id is not None:
        selection = {
            "full": True,
            "requested_journeys": all_journeys,
            "selected_journeys": selected,
        }
        partition = {"id": partition_id, "full_union_verified": True}
        complete_value = False if complete is None else complete
    else:
        is_full = selected == all_journeys
        selection = {
            "full": is_full,
            "requested_journeys": list(selected),
            "selected_journeys": list(selected),
        }
        partition = None
        complete_value = True if complete is None else complete
    records = []
    for lane in plan["lanes"]:
        for order, journey in enumerate(lane["journeys"]):
            output_text = passed_output(journey)
            data = output_text.encode("utf-8")
            if root is not None:
                log_path = Path(root) / "logs" / f"lane-{lane['lane']}-{journey}.log"
                log_path.parent.mkdir(parents=True, exist_ok=True)
                log_path.write_bytes(data)
                bundle_path = (
                    Path(root)
                    / "bundles"
                    / f"lane-{lane['lane']}-{journey}.xcresult"
                )
                bundle_path.mkdir(parents=True, exist_ok=True)
                (bundle_path / "Info.plist").write_text("bundle", encoding="utf-8")
                log_display = str(log_path)
                bundle_display = str(bundle_path)
            else:
                log_display = f"logs/lane-{lane['lane']}-{journey}.log"
                bundle_display = (
                    f"bundles/lane-{lane['lane']}-{journey}.xcresult"
                )
            records.append({
                "journey": journey,
                "test_identifier": f"MarinerUITests/SessionUITests/{journey}",
                "lane": lane["lane"],
                "order": order,
                "partition": partition_id,
                "status": "passed",
                "returncode": 0,
                "timed_out": False,
                "cancelled": False,
                "elapsed_seconds": 1.5,
                "xctest_seconds": 1.234,
                "problem": None,
                "expected_accounts": sorted(ui_fixture.JOURNEY_ACCOUNTS[journey]),
                "result_bundle": {"path": bundle_display, "present": True},
                "output": {
                    "path": log_display,
                    "sha256": ui_evidence.sha256_bytes(data),
                    "bytes": len(data),
                },
            })
    fixture_lanes = []
    for lane in plan["lanes"]:
        fixture_lanes.append({
            "lane": lane["lane"],
            "journeys": list(lane["journeys"]),
            "expected_accounts": sorted({
                username
                for journey in lane["journeys"]
                for username in ui_fixture.JOURNEY_ACCOUNTS[journey]
            }),
            "verified": True,
            "error": None,
            "events": {},
        })
    return {
        "schema": ui_evidence.EVIDENCE_SCHEMA,
        "kind": ui_evidence.EVIDENCE_KIND,
        "run_id": f"run-{partition_id or 'local'}",
        "generated_at": "2026-12-24T00:00:00Z",
        "manifest": manifest,
        "manifest_digest": ui_evidence.manifest_digest(manifest),
        "selection": selection,
        "partition": partition,
        "complete": complete_value,
        "timing_model_seconds": timing_model,
        "plan": {
            "requested_width": plan["requested_width"],
            "width": plan["width"],
            "lanes": plan["lanes"],
            "estimated_total_seconds": plan["estimated_total_seconds"],
            "estimated_critical_path_seconds": plan[
                "estimated_critical_path_seconds"
            ],
            "timings_seconds": plan["timings_seconds"],
        },
        "expected_journeys": sorted(selected),
        "status": "passed",
        "failures": [],
        "journeys": records,
        "fixture": {"lanes": fixture_lanes, "verified": True},
        "timing": {
            "build_seconds": 0.0,
            "enumeration_seconds": 0.0,
            "resets_seconds": 0.0,
            "invocations_seconds": 0.0,
            "xctest_seconds": 0.0,
            "total_seconds": 0.0,
            "critical_path_seconds": 0.0,
        },
    }


class EvidenceValidationTests(unittest.TestCase):
    def setUp(self):
        self.manifest = ui_fixture.current_manifest(list(JOURNEYS))

    def test_complete_evidence_requires_exact_once_and_unique_artifacts(self):
        evidence = make_synthetic_evidence(width=2)
        ui_evidence.validate_run_evidence(
            evidence,
            self.manifest,
            require_passed=True,
            require_complete=True,
        )

        missing = copy.deepcopy(evidence)
        missing["journeys"].pop()
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "exactly match"):
            ui_evidence.validate_run_evidence(
                missing, self.manifest, require_passed=True, require_complete=True
            )

        duplicate = copy.deepcopy(evidence)
        duplicate["journeys"].append(copy.deepcopy(duplicate["journeys"][0]))
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "duplicate evidence record"):
            ui_evidence.validate_run_evidence(
                duplicate, self.manifest, require_passed=True, require_complete=True
            )

        extra = copy.deepcopy(evidence)
        extra_record = copy.deepcopy(extra["journeys"][0])
        extra_record["journey"] = "testExtra"
        extra["journeys"].append(extra_record)
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "unknown journey"):
            ui_evidence.validate_run_evidence(
                extra, self.manifest, require_passed=True, require_complete=True
            )

        duplicate_bundle = copy.deepcopy(evidence)
        duplicate_bundle["journeys"][1]["result_bundle"]["path"] = (
            duplicate_bundle["journeys"][0]["result_bundle"]["path"]
        )
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "duplicate result bundle"):
            ui_evidence.validate_run_evidence(
                duplicate_bundle,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

        duplicate_output = copy.deepcopy(evidence)
        duplicate_output["journeys"][1]["output"]["path"] = (
            duplicate_output["journeys"][0]["output"]["path"]
        )
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "duplicate per-journey output"):
            ui_evidence.validate_run_evidence(
                duplicate_output,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

        missing_bundle = copy.deepcopy(evidence)
        missing_bundle["journeys"][0]["result_bundle"]["present"] = False
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "missing its result bundle"):
            ui_evidence.validate_run_evidence(
                missing_bundle,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

        unverified = copy.deepcopy(evidence)
        unverified["fixture"]["lanes"][0]["verified"] = False
        unverified["fixture"]["lanes"][0]["error"] = "postcondition failed"
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "was not verified"):
            ui_evidence.validate_run_evidence(
                unverified, self.manifest, require_passed=True, require_complete=True
            )

        wrong_accounts = copy.deepcopy(evidence)
        wrong_accounts["journeys"][0]["expected_accounts"] = ["wrong"]
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "expected_accounts mismatch"):
            ui_evidence.validate_run_evidence(
                wrong_accounts,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

        wrong_manifest = copy.deepcopy(evidence)
        wrong_manifest["manifest"]["session_ui_tests_sha256"] = "0" * 64
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "source manifest"):
            ui_evidence.validate_run_evidence(
                wrong_manifest,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

        wrong_digest = copy.deepcopy(evidence)
        wrong_digest["manifest_digest"] = "0" * 64
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "digest mismatch"):
            ui_evidence.validate_run_evidence(
                wrong_digest,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

        failed = copy.deepcopy(evidence)
        failed["status"] = "failed"
        failed["failures"] = ["testViewerSession: xcodebuild exited with status 65"]
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "not passed"):
            ui_evidence.validate_run_evidence(
                failed, self.manifest, require_passed=True, require_complete=True
            )

        bad_plan = copy.deepcopy(evidence)
        bad_plan["plan"]["lanes"][0]["journeys"] = list(
            reversed(bad_plan["plan"]["lanes"][0]["journeys"])
        )
        with self.assertRaises(ui_evidence.EvidenceError):
            ui_evidence.validate_run_evidence(
                bad_plan, self.manifest, require_passed=True, require_complete=True
            )

        bad_selection = copy.deepcopy(evidence)
        bad_selection["selection"]["selected_journeys"] = bad_selection[
            "selection"
        ]["selected_journeys"][:-1]
        with self.assertRaises(ui_evidence.EvidenceError):
            ui_evidence.validate_run_evidence(
                bad_selection,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

    def test_partition_evidence_is_incomplete_and_requires_full_union(self):
        selected = list(JOURNEYS[:4])
        evidence = make_synthetic_evidence(
            selected, width=2, partition_id="ui-01"
        )
        ui_evidence.validate_run_evidence(
            evidence,
            self.manifest,
            require_passed=True,
            require_complete=False,
        )
        false_union = copy.deepcopy(evidence)
        false_union["partition"]["full_union_verified"] = False
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "full_union_verified"):
            ui_evidence.validate_run_evidence(
                false_union,
                self.manifest,
                require_passed=True,
                require_complete=False,
            )
        claimed_complete = copy.deepcopy(evidence)
        claimed_complete["complete"] = True
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "incomplete"):
            ui_evidence.validate_run_evidence(
                claimed_complete,
                self.manifest,
                require_passed=True,
                require_complete=False,
            )
        narrowed = copy.deepcopy(evidence)
        narrowed["selection"]["full"] = False
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "complete journey set"):
            ui_evidence.validate_run_evidence(
                narrowed,
                self.manifest,
                require_passed=True,
                require_complete=False,
            )
        wrong_complete = copy.deepcopy(evidence)
        wrong_complete["complete"] = False
        with self.assertRaisesRegex(ui_evidence.EvidenceError, "complete flag"):
            ui_evidence.validate_run_evidence(
                wrong_complete,
                self.manifest,
                require_passed=True,
                require_complete=True,
            )

    def test_require_files_checks_logs_hashes_and_result_bundles(self):
        with tempfile.TemporaryDirectory() as temp:
            selected = list(JOURNEYS[:2])
            evidence = make_synthetic_evidence(selected, width=1, root=temp)
            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=fake_xcresult_validation,
            ):
                ui_evidence.validate_run_evidence(
                    evidence,
                    self.manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )

            bad_hash = copy.deepcopy(evidence)
            bad_hash["journeys"][0]["output"]["sha256"] = "0" * 64
            with self.assertRaisesRegex(ui_evidence.EvidenceError, "sha256 mismatch"):
                ui_evidence.validate_run_evidence(
                    bad_hash,
                    self.manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )

            tampered = copy.deepcopy(evidence)
            log_path = Path(tampered["journeys"][0]["output"]["path"])
            bad_text = passed_output("testOther")
            log_path.write_text(bad_text, encoding="utf-8")
            tampered["journeys"][0]["output"]["sha256"] = (
                ui_evidence.sha256_text(bad_text)
            )
            tampered["journeys"][0]["output"]["bytes"] = len(bad_text.encode())
            with self.assertRaisesRegex(ui_evidence.EvidenceError, "failed validation"):
                ui_evidence.validate_run_evidence(
                    tampered,
                    self.manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )

        with tempfile.TemporaryDirectory() as temp:
            selected = list(JOURNEYS[:2])
            evidence = make_synthetic_evidence(selected, width=1, root=temp)
            shutil.rmtree(evidence["journeys"][0]["result_bundle"]["path"])
            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=fake_xcresult_validation,
            ), self.assertRaisesRegex(ui_evidence.EvidenceError, "missing result bundle"):
                ui_evidence.validate_run_evidence(
                    evidence,
                    self.manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )


class FakeUiRuntime:
    """Pure in-process stub of simulator, fixture, build and xcodebuild."""

    def __init__(self, bounded_factory=None):
        self.bounded_factory = bounded_factory or self.default_result
        self.fixtures = []
        self.simulators = []
        self.build_calls = []
        self.delete_calls = []
        self.successful_delete_calls = []
        self.enumerate_calls = []
        self.reset_calls = []
        self.invocations = []
        self.verify_error = None
        self.shutdown_error = None
        self.build_factory = None
        self.enumerate_hook = None
        self.preboot_factory = None
        self.preboot_calls = []
        self.reset_hook = None
        self.delete_hook = None
        self.fail_deletes = False
        self.simctl_calls = []
        self.events = []
        self.xcresult_validation_calls = []
        self._patches = []
        self.runtime = self

    @staticmethod
    def default_result(context):
        return ui_fixture.CommandResult(
            0, passed_output(context["journey"]), False, 1.5, None
        )

    def fake_simctl(self, *args, **kwargs):
        self.simctl_calls.append((list(args), dict(kwargs)))
        if args[:2] == ("list", "runtimes"):
            return json.dumps({
                "runtimes": [{
                    "name": "iOS 27.3",
                    "version": "27.3",
                    "identifier": "runtime-id",
                    "isAvailable": True,
                    "supportedDeviceTypes": [{
                        "name": "iPhone 18 Pro",
                        "productFamily": "iPhone",
                        "identifier": "phone-id",
                    }],
                }]
            })
        if args[:2] == ("list", "devices"):
            deleted = {call[-1] for call in self.successful_delete_calls}
            active = [
                {"udid": udid, "name": f"Mariner UI {index}", "state": "Shutdown"}
                for index, udid in enumerate(self.simulators)
                if udid not in deleted
            ]
            return json.dumps({"devices": {"runtime-id": active}})
        if args[:1] == ("create",):
            if kwargs.get("cancel_event") is not None and kwargs["cancel_event"].is_set():
                raise ui_fixture.RunCancelled("simctl create cancelled")
            udid = f"OWNED-SIM-{len(self.simulators) + 1}"
            self.simulators.append(udid)
            return udid
        raise AssertionError(f"unexpected simctl call: {args}")

    def fake_run(self, command, **kwargs):
        command = list(command)
        if "build-for-testing" in command:
            self.build_calls.append(command)
        if command[:3] == ["xcrun", "simctl", "delete"]:
            self.delete_calls.append(command)
            if self.delete_hook is not None:
                self.delete_hook(command)
            if self.fail_deletes:
                return subprocess.CompletedProcess(
                    command, 7, stderr="delete failed"
                )
            self.successful_delete_calls.append(command)
        return subprocess.CompletedProcess(command, 0)

    def fake_enumerate(self, base_command, environment, **kwargs):
        self.enumerate_calls.append((list(base_command), dict(environment)))
        self.events.append("enumerate")
        if self.enumerate_hook is not None:
            self.enumerate_hook()
        return set(JOURNEYS)

    def fake_reset(self, udid, owned_udid=None, **kwargs):
        self.reset_calls.append((udid, owned_udid))
        self.events.append("reset")
        if self.reset_hook is not None:
            self.reset_hook(udid, owned_udid)

    def fake_xcresult_validation(self, bundle_path, expected_journeys, *,
                                 timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                                 cancel_event=None, command_runner=None):
        result = fake_xcresult_validation(
            bundle_path, expected_journeys, timeout=timeout,
            cancel_event=cancel_event, command_runner=command_runner,
        )
        self.xcresult_validation_calls.append(
            (str(bundle_path), list(expected_journeys), timeout)
        )
        return result

    def fake_bounded(self, command, **kwargs):
        command = list(command)
        if command[:3] == ["xcrun", "simctl", "bootstatus"]:
            context = {
                "command": command,
                "udid": command[3],
                "env": dict(kwargs.get("env") or {}),
                "label": kwargs["label"],
                "timeout": kwargs["timeout"],
                "cancel_event": kwargs.get("cancel_event"),
                "process_registry": kwargs.get("process_registry"),
            }
            self.preboot_calls.append(context)
            self.events.append("preboot:" + command[3])
            if self.preboot_factory is not None:
                return self.preboot_factory(context)
            return ui_fixture.CommandResult(0, "Prebooted\n", False, 0.01, None)
        if "build-for-testing" in command:
            self.build_calls.append(command)
            self.events.append("build")
            if self.build_factory is not None:
                return self.build_factory(command, kwargs)
            return ui_fixture.CommandResult(0, "Build succeeded\n", False, 0.05, None)
        if command[:3] == ["xcrun", "simctl", "delete"]:
            self.delete_calls.append(command)
            if self.delete_hook is not None:
                self.delete_hook(command)
            if self.fail_deletes:
                return ui_fixture.CommandResult(
                    7, "delete failed\n", False, 0.01, None
                )
            self.successful_delete_calls.append(command)
            return ui_fixture.CommandResult(0, "", False, 0.01, None)
        journey = next(
            argument.rsplit("/", 1)[1]
            for argument in command
            if argument.startswith("-only-testing:MarinerUITests/SessionUITests/")
        )
        bundle_path = Path(command[command.index("-resultBundlePath") + 1])
        destination = command[command.index("-destination") + 1]
        udid = destination.rsplit("id=", 1)[1]
        context = {
            "command": command,
            "journey": journey,
            "bundle_path": bundle_path,
            "udid": udid,
            "env": dict(kwargs["env"]),
            "label": kwargs["label"],
            "timeout": kwargs["timeout"],
            "cancel_event": kwargs.get("cancel_event"),
        }
        self.invocations.append(context)
        self.events.append("journey:" + journey)
        result = self.bounded_factory(context)
        if not result.timed_out and not result.cancelled and result.returncode == 0:
            bundle_path.mkdir(parents=True, exist_ok=True)
            (bundle_path / "Info.plist").write_text("bundle", encoding="utf-8")
        return result

    def __enter__(self):
        runtime = self

        class FakeFixture:
            def __init__(self, selected_journeys, assets=None):
                self.selected = list(selected_journeys)
                self.assets = assets
                self.server_port = 44000 + len(runtime.fixtures)
                self.accounts = ui_fixture.accounts()
                self.viewer_control = ui_fixture.ViewerOnboardingControl()
                self.verified = None
                self.verify_saw_shutdown = None
                self.reset_calls = 0
                self.closed = False
                self.shutdown_called = False
                runtime.fixtures.append(self)

            def reset_journey_controls(self):
                self.reset_calls += 1

            def __enter__(self):
                return self

            def __exit__(self, *args):
                self.closed = True
                return False

            def serve_forever(self):
                return None

            def shutdown(self):
                self.shutdown_called = True
                if runtime.shutdown_error is not None:
                    raise RuntimeError(runtime.shutdown_error)

            def verify(self, journeys):
                self.verify_saw_shutdown = self.shutdown_called
                self.verified = list(journeys)
                if runtime.verify_error is not None:
                    raise RuntimeError(runtime.verify_error)

        self._patches = [
            patch.object(ui_fixture, "Fixture", FakeFixture),
            patch.object(ui_fixture, "simctl", side_effect=self.fake_simctl),
            patch.object(
                ui_fixture, "enumerate_journeys", side_effect=self.fake_enumerate
            ),
            patch.object(ui_fixture.subprocess, "run", side_effect=self.fake_run),
            patch.object(
                ui_fixture, "run_bounded_command", side_effect=self.fake_bounded
            ),
            patch.object(
                ui_fixture,
                "reset_disposable_app_state",
                side_effect=self.fake_reset,
            ),
            patch.object(ui_fixture, "playback_assets", return_value={}),
            patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=self.fake_xcresult_validation,
            ),
        ]
        for item in self._patches:
            item.start()
        return self

    def __exit__(self, *args):
        for item in reversed(self._patches):
            item.stop()
        return False


@contextlib.contextmanager
def working_directory(path):
    previous = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(previous)


def fake_xcresult_validation(bundle_path, expected_journeys, *,
                             timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                             cancel_event=None, command_runner=None):
    path = Path(bundle_path)
    if not path.is_dir() or not any(path.iterdir()):
        raise ui_evidence.EvidenceError(f"missing result bundle {path}")
    return {
        "journey_count": len(list(expected_journeys)),
        "elapsed_seconds": 0.01,
        "summary": {},
    }


def temp_ui_environment(temp, **extra):
    env = {
        "MARINER_UI_EVIDENCE_ROOT": os.path.join(temp, "evidence"),
        "MARINER_UI_TIMINGS_FILE": os.path.join(temp, "timings.json"),
        "MARINER_UI_DERIVED_DATA": os.path.join(temp, "DerivedDataUI"),
    }
    env.update(extra)
    return env


def find_evidence_files(root):
    return sorted(Path(root).glob("**/evidence.json"))


XCTESTRUN_FIXTURE_NAME = "MarinerUITests_iphonesimulator27.3-arm64.xctestrun"


def fake_xctestrun_payload(
    *,
    format_version=1,
    scheme="MarinerUITests",
    target_name="MarinerUITests",
    target_overrides=None,
    omit_target_keys=(),
    metadata_overrides=None,
):
    target = {
        "BlueprintName": target_name,
        "BlueprintProviderName": "Mariner",
        "BlueprintProviderRelativePath": "Mariner.xcodeproj",
        "IsUITestBundle": True,
        "ProductModuleName": "MarinerUITests",
        "TestBundlePath": "__TESTHOST__/PlugIns/MarinerUITests.xctest",
        "TestHostPath": (
            "__TESTROOT__/Debug-iphonesimulator/MarinerUITests-Runner.app"
        ),
        "UITargetAppPath": "__TESTROOT__/Debug-iphonesimulator/Mariner.app",
    }
    for key in omit_target_keys:
        target.pop(key, None)
    if target_overrides is not None:
        target.update(target_overrides)
    metadata = {"FormatVersion": format_version}
    if format_version == 1 and scheme is not None:
        metadata["ContainerInfo"] = {
            "ContainerName": "Mariner",
            "SchemeName": scheme,
        }
    if metadata_overrides is not None:
        metadata.update(metadata_overrides)
    if format_version == 2:
        return {
            "TestConfigurations": [{
                "Name": "Test Scheme Action",
                "IsEnabled": True,
                "TestTargets": [target],
            }],
            "__xctestrun_metadata__": metadata,
        }
    return {
        target_name: target,
        "__xctestrun_metadata__": metadata,
    }


def create_fake_xctestrun_products(derived_data):
    products = Path(derived_data) / "Build" / "Products"
    debug = products / "Debug-iphonesimulator"
    (
        debug / "MarinerUITests-Runner.app" / "PlugIns" / "MarinerUITests.xctest"
    ).mkdir(parents=True, exist_ok=True)
    (debug / "Mariner.app").mkdir(parents=True, exist_ok=True)
    return products


def write_fake_xctestrun(
    derived_data,
    *,
    name=XCTESTRUN_FIXTURE_NAME,
    payload=None,
    raw_bytes=None,
):
    products = create_fake_xctestrun_products(derived_data)
    path = products / name
    if raw_bytes is not None:
        path.write_bytes(raw_bytes)
    else:
        data = fake_xctestrun_payload() if payload is None else payload
        path.write_bytes(plistlib.dumps(data))
    return path


class LaneIsolationTests(unittest.TestCase):
    def test_multi_lane_run_isolates_state_owns_processes_and_writes_evidence(self):
        selected = [
            "testViewerSession",
            "testDownloadsManagerMetadataAndActions",
            "testErrorRecovery",
            "testSignInRotationPreservesInputAndKeyboard",
        ]
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
            )
            stream = io.StringIO()
            runtime = FakeUiRuntime()
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(stream):
                ui_fixture.run()

            self.assertEqual(len(runtime.build_calls), 1)
            self.assertEqual(len(runtime.enumerate_calls), 1)
            self.assertEqual(len(runtime.simulators), 2)
            self.assertEqual(len(runtime.fixtures), 2)
            self.assertEqual(runtime.simulators, ["OWNED-SIM-1", "OWNED-SIM-2"])

            self.assertEqual(len(runtime.invocations), len(selected))
            self.assertEqual(
                sorted(item["journey"] for item in runtime.invocations),
                sorted(selected),
            )
            bundles = set()
            fixture_ports = set()
            control_ports = set()
            for lane_index, fixture in enumerate(runtime.fixtures):
                self.assertTrue(fixture.closed)
                self.assertEqual(fixture.verify_saw_shutdown, True)
                self.assertEqual(fixture.verified, fixture.selected)
                self.assertEqual(fixture.reset_calls, len(fixture.selected))
                fixture_ports.add(fixture.server_port)
                self.assertTrue(fixture.selected)
            fixture_by_port = {
                fixture.server_port: fixture for fixture in runtime.fixtures
            }
            self.assertEqual(
                sorted(j for fixture in runtime.fixtures for j in fixture.selected),
                sorted(selected),
            )
            self.assertIsNot(
                runtime.fixtures[0].accounts,
                runtime.fixtures[1].accounts,
            )
            self.assertNotEqual(
                runtime.fixtures[0].accounts["viewer"].token,
                runtime.fixtures[1].accounts["viewer"].token,
            )
            for invocation in runtime.invocations:
                journey = invocation["journey"]
                self.assertEqual(invocation["label"], f"UI journey {journey}")
                self.assertEqual(
                    invocation["command"].count(
                        f"-only-testing:MarinerUITests/SessionUITests/{journey}"
                    ),
                    1,
                )
                self.assertEqual(
                    sum(
                        1
                        for argument in invocation["command"]
                        if argument.startswith("-only-testing:")
                    ),
                    1,
                )
                destination = invocation["command"][
                    invocation["command"].index("-destination") + 1
                ]
                self.assertEqual(destination, f"platform=iOS Simulator,id={invocation['udid']}")
                environment = invocation["env"]
                self.assertEqual(environment["TEST_RUNNER_MARINER_FIXTURE_DEVICE"], invocation["udid"])
                port = int(environment["TEST_RUNNER_MARINER_FIXTURE_PORT"])
                self.assertIn(port, fixture_by_port)
                fixture = fixture_by_port[port]
                self.assertIn(journey, fixture.selected)
                self.assertIn("TEST_RUNNER_MARINER_FIXTURE_CONTROL_PORT", environment)
                control_ports.add(
                    int(environment["TEST_RUNNER_MARINER_FIXTURE_CONTROL_PORT"])
                )
                bundle = Path(invocation["bundle_path"])
                self.assertTrue(bundle.is_dir())
                self.assertNotIn(str(bundle), bundles)
                bundles.add(str(bundle))
            self.assertEqual(len(fixture_ports), 2)
            self.assertEqual(len(control_ports), 2)
            self.assertEqual(len(bundles), len(selected))

            self.assertEqual(len(runtime.reset_calls), len(selected))
            self.assertTrue(
                all(udid == owned for udid, owned in runtime.reset_calls)
            )
            self.assertEqual(
                {udid for udid, _ in runtime.reset_calls},
                set(runtime.simulators),
            )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )
            self.assertTrue(all(fixture.closed for fixture in runtime.fixtures))

            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            manifest = ui_fixture.current_manifest(list(JOURNEYS))
            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=fake_xcresult_validation,
            ):
                summary = ui_evidence.validate_run_evidence(
                    evidence,
                    manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )
            self.assertEqual(summary["assigned"], sorted(selected))
            self.assertEqual(evidence["plan"]["width"], 2)
            self.assertTrue(evidence["fixture"]["verified"])
            self.assertEqual(len(evidence["journeys"]), len(selected))
            self.assertEqual(
                sorted(evidence["timing"]["lane_elapsed_seconds"]),
                sorted(evidence["timing"]["lane_elapsed_seconds"]),
            )
            self.assertGreaterEqual(evidence["timing"]["process_overhead_seconds"], 0.0)
            self.assertGreater(evidence["timing"]["xcresult_validation_seconds"], 0.0)
            self.assertIn("evidence_validation_seconds", evidence["timing"])
            self.assertIn("UI evidence validation:", stream.getvalue())

            timings_path = Path(temp) / "timings.json"
            timings, info = ui_scheduler.load_timings(
                {"MARINER_UI_TIMINGS_FILE": str(timings_path)},
                list(JOURNEYS),
            )
            self.assertEqual(info["loaded"], len(selected))
            for journey in selected:
                self.assertEqual(timings[journey], 1.5)
            rendered = stream.getvalue()
            self.assertIn("lanes=2", rendered)
            self.assertIn("UI evidence:", rendered)
            self.assertIn("Deleted owned disposable simulator", rendered)

    def test_lane_failure_cannot_be_masked_by_another_lane(self):
        selected = [
            "testErrorRecovery",
            "testSignInRotationPreservesInputAndKeyboard",
        ]

        def factory(context):
            if context["journey"] == "testErrorRecovery":
                return ui_fixture.CommandResult(
                    1,
                    "",
                    True,
                    0.1,
                    "UI journey testErrorRecovery timed out after 0.1s",
                )
            return FakeUiRuntime.default_result(context)

        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            statuses = {
                record["journey"]: record["status"]
                for record in evidence["journeys"]
            }
            self.assertEqual(
                statuses,
                {
                    "testErrorRecovery": "timed_out",
                    "testSignInRotationPreservesInputAndKeyboard": "passed",
                },
            )
            self.assertTrue(any("testErrorRecovery" in item for item in evidence["failures"]))
            verified = {
                lane["journeys"][0]: lane["verified"]
                for lane in evidence["fixture"]["lanes"]
            }
            self.assertEqual(
                verified,
                {
                    "testErrorRecovery": False,
                    "testSignInRotationPreservesInputAndKeyboard": True,
                },
            )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )

    def test_cancellation_cleans_simulators_and_records_incomplete_evidence(self):
        selected = [
            "testErrorRecovery",
            "testSignInRotationPreservesInputAndKeyboard",
        ]
        cancel = threading.Event()

        def factory(context):
            cancel.set()
            return ui_fixture.CommandResult(
                1,
                "",
                False,
                0.1,
                f"UI journey {context['journey']} was cancelled",
                cancelled=True,
            )

        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run(cancel_event=cancel)
            self.assertEqual(len(runtime.invocations), 1)
            self.assertEqual(len(runtime.simulators), 1)
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )
            self.assertTrue(all(fixture.closed for fixture in runtime.fixtures))
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")
            self.assertFalse(evidence["complete"])
            self.assertTrue(any("cancelled" in item for item in evidence["failures"]))
            self.assertEqual(len(evidence["journeys"]), len(selected))
            self.assertTrue(all(record["status"] == "cancelled" for record in evidence["journeys"]))
            self.assertTrue(all(record["problem"] for record in evidence["journeys"]))


class SecondaryPrebootTests(unittest.TestCase):
    def test_preboot_disabled_by_default_and_skipped_without_lane_one(self):
        selected = list(JOURNEYS[:2])
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
            )
            runtime = FakeUiRuntime()
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            self.assertEqual(runtime.preboot_calls, [])
            evidence = ui_evidence.load_evidence(
                find_evidence_files(os.path.join(temp, "evidence"))[0]
            )
            timing = evidence["timing"]
            self.assertIs(timing["preboot_enabled"], False)
            self.assertEqual(timing["preboot_seconds"], 0.0)
            preboot = timing["preboot"]
            self.assertEqual(preboot["status"], "disabled")
            self.assertIs(preboot["eligible"], False)
            self.assertEqual(preboot["skip_reason"], "disabled")
            self.assertEqual(preboot["duration_seconds"], 0.0)
            self.assertIsNone(preboot["started_offset_seconds"])
            self.assertIsNone(preboot["finished_offset_seconds"])
            self.assertEqual(len(runtime.reset_calls), len(selected))
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                sorted(runtime.simulators),
            )

        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_UI_PREBOOT="1",
            )
            runtime = FakeUiRuntime()
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            self.assertEqual(runtime.preboot_calls, [])
            evidence = ui_evidence.load_evidence(
                find_evidence_files(os.path.join(temp, "evidence"))[0]
            )
            self.assertIs(evidence["timing"]["preboot_enabled"], True)
            preboot = evidence["timing"]["preboot"]
            self.assertIs(preboot["eligible"], False)
            self.assertEqual(preboot["status"], "skipped")
            self.assertIn("no owned secondary lane", preboot["skip_reason"])
            self.assertEqual(
                runtime.reset_calls, [("OWNED-SIM-1", "OWNED-SIM-1")]
            )

    def test_preboot_runs_one_bounded_lane_one_worker_during_build_and_enumeration(self):
        selected = list(JOURNEYS[:2])
        started = threading.Event()
        release = threading.Event()
        finished = threading.Event()
        order = []

        def preboot_factory(context):
            order.append("preboot-start")
            started.set()
            if not release.wait(timeout=2):
                raise AssertionError("enumeration did not release preboot")
            time.sleep(0.02)
            order.append("preboot-end")
            finished.set()
            return ui_fixture.CommandResult(0, "booted\n", False, 0.02, None)

        def build_factory(command, kwargs):
            order.append("build-start")
            if not started.wait(timeout=2):
                raise AssertionError("preboot did not start during build")
            time.sleep(0.03)
            order.append("build-end")
            return ui_fixture.CommandResult(
                0, "Build succeeded\n", False, 0.03, None
            )

        def enumerate_hook():
            order.append("enumeration-start")
            release.set()
            if not finished.wait(timeout=2):
                raise AssertionError("preboot did not finish during enumeration")
            order.append("enumeration-end")

        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_UI_PREBOOT="1",
                MARINER_UI_SIMCTL_TIMEOUT="7.5",
            )
            runtime = FakeUiRuntime()
            runtime.preboot_factory = preboot_factory
            runtime.build_factory = build_factory
            runtime.enumerate_hook = enumerate_hook
            runtime.reset_hook = lambda udid, owned: order.append(
                f"reset:{udid}"
            )
            runtime.delete_hook = lambda command: order.append(
                f"delete:{command[-1]}"
            )
            stream = io.StringIO()
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(stream):
                ui_fixture.run()

            self.assertEqual(len(runtime.preboot_calls), 1)
            call = runtime.preboot_calls[0]
            self.assertEqual(
                call["command"],
                ["xcrun", "simctl", "bootstatus", "OWNED-SIM-2", "-b"],
            )
            self.assertEqual(call["udid"], "OWNED-SIM-2")
            self.assertEqual(call["timeout"], 7.5)
            self.assertEqual(call["label"], "Simulator preboot (lane 1)")
            self.assertIsNotNone(call["cancel_event"])
            self.assertIsNotNone(call["process_registry"])
            self.assertEqual(call["env"].get("MARINER_UI_PREBOOT"), "1")
            self.assertLess(
                order.index("preboot-start"), order.index("build-end")
            )
            self.assertLess(
                order.index("build-end"), order.index("enumeration-start")
            )
            self.assertLess(
                order.index("preboot-end"), order.index("enumeration-end")
            )
            self.assertLess(
                order.index("preboot-end"), order.index("reset:OWNED-SIM-2")
            )
            self.assertEqual(len(runtime.reset_calls), len(selected))
            self.assertEqual(
                sorted(udid for udid, _ in runtime.reset_calls),
                sorted(runtime.simulators),
            )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                sorted(runtime.simulators),
            )
            self.assertTrue(all(fixture.closed for fixture in runtime.fixtures))

            evidence = ui_evidence.load_evidence(
                find_evidence_files(os.path.join(temp, "evidence"))[0]
            )
            manifest = ui_fixture.current_manifest(list(JOURNEYS))
            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=fake_xcresult_validation,
            ):
                ui_evidence.validate_run_evidence(
                    evidence,
                    manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )
            timing = evidence["timing"]
            self.assertIs(timing["preboot_enabled"], True)
            self.assertEqual(timing["preboot_seconds"], timing["preboot"]["duration_seconds"])
            preboot = timing["preboot"]
            self.assertEqual(preboot["status"], "completed")
            self.assertIs(preboot["eligible"], True)
            self.assertEqual(preboot["lane"], 1)
            self.assertEqual(preboot["udid"], "OWNED-SIM-2")
            self.assertEqual(preboot["returncode"], 0)
            self.assertIs(preboot["timed_out"], False)
            self.assertIs(preboot["cancelled"], False)
            self.assertIsNone(preboot["error"])
            self.assertEqual(preboot["output_tail"], "booted")
            self.assertGreater(preboot["duration_seconds"], 0.0)
            self.assertGreater(preboot["build_overlap_seconds"], 0.0)
            self.assertGreater(preboot["enumeration_overlap_seconds"], 0.0)
            self.assertGreaterEqual(
                preboot["finished_offset_seconds"],
                preboot["started_offset_seconds"],
            )
            self.assertIn(
                "Prebooting owned secondary simulator (lane 1): OWNED-SIM-2",
                stream.getvalue(),
            )

    def test_preboot_targets_only_lane_one_with_third_lane(self):
        selected = list(JOURNEYS[:3])
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="3",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_UI_PREBOOT="1",
            )
            runtime = FakeUiRuntime()
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            self.assertEqual(len(runtime.simulators), 3)
            self.assertEqual(len(runtime.preboot_calls), 1)
            self.assertEqual(runtime.preboot_calls[0]["udid"], "OWNED-SIM-2")
            self.assertEqual(
                sorted(udid for udid, _ in runtime.reset_calls),
                sorted(runtime.simulators),
            )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                sorted(runtime.simulators),
            )
            evidence = ui_evidence.load_evidence(
                find_evidence_files(os.path.join(temp, "evidence"))[0]
            )
            preboot = evidence["timing"]["preboot"]
            self.assertEqual(preboot["lane"], 1)
            self.assertEqual(preboot["udid"], "OWNED-SIM-2")
            self.assertEqual(preboot["status"], "completed")

    def test_preboot_failure_and_timeout_are_diagnostic_with_reset_fallback(self):
        selected = list(JOURNEYS[:2])
        cases = [
            (
                "timeout",
                ui_fixture.CommandResult(
                    1,
                    "bootstatus stalled\n",
                    True,
                    0.02,
                    "Simulator preboot (lane 1) timed out after 60s",
                ),
                "timed_out",
                True,
                False,
                "timed out",
                "stalled",
            ),
            (
                "nonzero",
                ui_fixture.CommandResult(
                    2, "bootstatus refused\n", False, 0.01, None
                ),
                "failed",
                False,
                False,
                "exited with status 2",
                "refused",
            ),
        ]
        for label, result, status, timed_out, cancelled, error_text, tail in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as temp:
                env = temp_ui_environment(
                    temp,
                    MARINER_UI_LANES="2",
                    MARINER_UI_TESTS=",".join(selected),
                    MARINER_UI_PREBOOT="1",
                )
                runtime = FakeUiRuntime()
                runtime.preboot_factory = lambda context, result=result: result
                with patch.dict(
                    os.environ, env, clear=True
                ), runtime, contextlib.redirect_stdout(io.StringIO()):
                    ui_fixture.run()
                self.assertEqual(len(runtime.preboot_calls), 1)
                self.assertEqual(len(runtime.reset_calls), len(selected))
                self.assertEqual(
                    sorted(udid for udid, _ in runtime.reset_calls),
                    sorted(runtime.simulators),
                )
                self.assertEqual(
                    sorted(call[-1] for call in runtime.delete_calls),
                    sorted(runtime.simulators),
                )
                evidence = ui_evidence.load_evidence(
                    find_evidence_files(os.path.join(temp, "evidence"))[0]
                )
                self.assertEqual(evidence["status"], "passed")
                preboot = evidence["timing"]["preboot"]
                self.assertEqual(preboot["status"], status)
                self.assertIs(preboot["timed_out"], timed_out)
                self.assertIs(preboot["cancelled"], cancelled)
                self.assertEqual(preboot["returncode"], result.returncode)
                self.assertIn(error_text, preboot["error"])
                self.assertIn(tail, preboot["output_tail"])

    def test_preboot_joins_on_build_cancellation_before_teardown(self):
        selected = list(JOURNEYS[:2])
        cancel = threading.Event()
        order = []
        runtime = FakeUiRuntime()

        def preboot_factory(context):
            order.append("preboot-start")
            if not context["cancel_event"].wait(timeout=2):
                raise AssertionError("cancel was not delivered to preboot")
            time.sleep(0.03)
            order.append("preboot-end")
            return ui_fixture.CommandResult(
                1,
                "",
                False,
                0.03,
                "Simulator preboot (lane 1) was cancelled",
                cancelled=True,
            )

        def build_factory(command, kwargs):
            order.append("build-cancel")
            cancel.set()
            return ui_fixture.CommandResult(
                1,
                "",
                False,
                0.01,
                "UI test build was cancelled",
                cancelled=True,
            )

        runtime.preboot_factory = preboot_factory
        runtime.build_factory = build_factory
        runtime.reset_hook = lambda udid, owned: order.append(f"reset:{udid}")
        runtime.delete_hook = lambda command: order.append(
            f"delete:{command[-1]}"
        )
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_UI_PREBOOT="1",
            )
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cancelled during build"):
                    ui_fixture.run(cancel_event=cancel)
            self.assertEqual(len(runtime.preboot_calls), 1)
            self.assertIn("preboot-end", order)
            self.assertNotIn("reset:OWNED-SIM-1", order)
            self.assertNotIn("reset:OWNED-SIM-2", order)
            self.assertLess(
                order.index("preboot-end"), order.index("delete:OWNED-SIM-1")
            )
            self.assertLess(
                order.index("preboot-end"), order.index("delete:OWNED-SIM-2")
            )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                sorted(runtime.simulators),
            )
            evidence = ui_evidence.load_evidence(
                find_evidence_files(os.path.join(temp, "evidence"))[0]
            )
            self.assertEqual(evidence["status"], "cancelled")
            self.assertFalse(evidence["complete"])
            preboot = evidence["timing"]["preboot"]
            self.assertEqual(preboot["status"], "cancelled")
            self.assertIs(preboot["cancelled"], True)
            self.assertIs(preboot["timed_out"], False)
            self.assertIn("cancelled", preboot["error"])
            self.assertTrue(
                any("cancelled" in item for item in evidence["failures"])
            )

    def test_preboot_teardown_join_is_bounded_when_worker_ignores_cancel(self):
        selected = list(JOURNEYS[:2])
        cancel = threading.Event()
        started = threading.Event()
        release = threading.Event()
        finished = threading.Event()
        runtime = FakeUiRuntime()

        def preboot_factory(context):
            started.set()
            release.wait(timeout=5)
            finished.set()
            return ui_fixture.CommandResult(0, "", False, 0.01, None)

        def build_factory(command, kwargs):
            if not started.wait(timeout=2):
                raise AssertionError("preboot did not start before build cancel")
            cancel.set()
            return ui_fixture.CommandResult(
                1,
                "",
                False,
                0.01,
                "UI test build was cancelled",
                cancelled=True,
            )

        runtime.preboot_factory = preboot_factory
        runtime.build_factory = build_factory
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_UI_PREBOOT="1",
                MARINER_UI_CLEANUP_GRACE="0.8",
            )
            before = time.monotonic()
            try:
                with patch.dict(
                    os.environ, env, clear=True
                ), runtime, contextlib.redirect_stdout(io.StringIO()):
                    with self.assertRaisesRegex(
                        RuntimeError, "simulator preboot worker"
                    ):
                        ui_fixture.run(cancel_event=cancel)
                elapsed = time.monotonic() - before
                self.assertLess(elapsed, 3.0)
                self.assertEqual(
                    sorted(call[-1] for call in runtime.delete_calls),
                    sorted(runtime.simulators),
                )
                evidence = ui_evidence.load_evidence(
                    find_evidence_files(os.path.join(temp, "evidence"))[0]
                )
                self.assertEqual(evidence["status"], "cancelled")
                preboot = evidence["timing"]["preboot"]
                self.assertEqual(preboot["status"], "running")
                self.assertIsNone(preboot["finished_offset_seconds"])
            finally:
                release.set()
                self.assertTrue(finished.wait(timeout=2))


class JourneyXctestrunTests(unittest.TestCase):
    def test_opt_in_parsing_and_disabled_selection_are_noops(self):
        self.assertIs(ui_fixture.xctestrun_requested({}), False)
        self.assertIs(
            ui_fixture.xctestrun_requested({"MARINER_UI_XCTESTRUN": "true"}),
            False,
        )
        self.assertIs(
            ui_fixture.xctestrun_requested({"MARINER_UI_XCTESTRUN": " 1 "}),
            True,
        )
        with tempfile.TemporaryDirectory() as temp:
            helper = ui_fixture.JourneyXctestrun(
                False, os.path.join(temp, "DerivedDataUI")
            )
            helper.snapshot_before_build()
            self.assertIsNone(helper.select_after_build())
            self.assertIsNone(helper.path)
            with self.assertRaisesRegex(
                RuntimeError, "before fresh artifact selection"
            ):
                helper.command_for_journey(
                    "OWNED-SIM-1", Path(temp) / "bundle.xcresult", "testFoo"
                )

    def test_selects_unique_fresh_v1_and_v2_plans_and_builds_journey_command(self):
        for format_version in (1, 2):
            with self.subTest(
                format_version=format_version
            ), tempfile.TemporaryDirectory() as temp:
                derived = Path(temp) / "DerivedDataUI"
                stale = write_fake_xctestrun(
                    derived,
                    name="stale.xctestrun",
                    payload=fake_xctestrun_payload(),
                )
                helper = ui_fixture.JourneyXctestrun(True, str(derived))
                helper.snapshot_before_build()
                fresh = write_fake_xctestrun(
                    derived,
                    payload=fake_xctestrun_payload(
                        format_version=format_version,
                        target_overrides={"RunOrder": format_version},
                    ),
                )
                selected = helper.select_after_build()
                self.assertEqual(selected, fresh.resolve())
                self.assertEqual(helper.path, fresh.resolve())
                self.assertNotEqual(helper.path, stale.resolve())
                bundle = derived / "Logs" / "Test" / "journey.xcresult"
                self.assertEqual(
                    helper.command_for_journey(
                        "OWNED-SIM-2", bundle, "testJourney"
                    ),
                    [
                        "xcodebuild",
                        "-xctestrun",
                        str(fresh.resolve()),
                        "-destination",
                        "platform=iOS Simulator,id=OWNED-SIM-2",
                        "-parallel-testing-enabled",
                        "NO",
                        "-resultBundlePath",
                        str(bundle),
                        "-only-testing:MarinerUITests/SessionUITests/testJourney",
                        "test-without-building",
                    ],
                )

    def test_in_place_rewrite_counts_fresh_but_unchanged_stale_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            derived = Path(temp) / "DerivedDataUI"
            path = write_fake_xctestrun(
                derived,
                payload=fake_xctestrun_payload(
                    target_overrides={"RunOrder": 0}
                ),
            )
            helper = ui_fixture.JourneyXctestrun(True, str(derived))
            helper.snapshot_before_build()
            write_fake_xctestrun(
                derived,
                payload=fake_xctestrun_payload(
                    target_overrides={"RunOrder": 1}
                ),
            )
            self.assertEqual(helper.select_after_build(), path.resolve())

        with tempfile.TemporaryDirectory() as temp:
            derived = Path(temp) / "DerivedDataUI"
            write_fake_xctestrun(derived)
            helper = ui_fixture.JourneyXctestrun(True, str(derived))
            helper.snapshot_before_build()
            with self.assertRaisesRegex(
                RuntimeError,
                "requires build-for-testing to generate a fresh .xctestrun",
            ):
                helper.select_after_build()
            self.assertIsNone(helper.path)

    def test_rejects_multiple_fresh_candidates(self):
        with tempfile.TemporaryDirectory() as temp:
            derived = Path(temp) / "DerivedDataUI"
            helper = ui_fixture.JourneyXctestrun(True, str(derived))
            helper.snapshot_before_build()
            write_fake_xctestrun(derived, name="a.xctestrun")
            write_fake_xctestrun(derived, name="b.xctestrun")
            with self.assertRaisesRegex(
                RuntimeError,
                "requires one fresh .xctestrun, found 2: a.xctestrun, b.xctestrun",
            ):
                helper.select_after_build()
            self.assertIsNone(helper.path)

    def test_rejects_incompatible_or_malformed_candidates(self):
        cases = [
            (
                "malformed",
                {"raw_bytes": b"not a plist"},
                "unable to read property list",
            ),
            (
                "non-dictionary",
                {"raw_bytes": plistlib.dumps(["bad"])},
                "property list root must be a dictionary",
            ),
            (
                "unsupported-version",
                {"payload": fake_xctestrun_payload(format_version=3)},
                "unsupported format version",
            ),
            (
                "wrong-scheme",
                {"payload": fake_xctestrun_payload(scheme="OtherUITests")},
                "scheme is",
            ),
            (
                "wrong-target",
                {
                    "payload": fake_xctestrun_payload(
                        target_name="OtherTests",
                        target_overrides={"ProductModuleName": "OtherTests"},
                    )
                },
                "expected one MarinerUITests target",
            ),
            (
                "non-ui-bundle",
                {
                    "payload": fake_xctestrun_payload(
                        target_overrides={"IsUITestBundle": False}
                    )
                },
                "target is not a UI test bundle",
            ),
            (
                "wrong-project",
                {
                    "payload": fake_xctestrun_payload(
                        target_overrides={
                            "BlueprintProviderRelativePath": "Other.xcodeproj"
                        }
                    )
                },
                "target project is",
            ),
            (
                "wrong-module",
                {
                    "payload": fake_xctestrun_payload(
                        target_overrides={"ProductModuleName": "Other"}
                    )
                },
                "target module is",
            ),
            (
                "missing-host",
                {
                    "payload": fake_xctestrun_payload(
                        target_overrides={
                            "TestHostPath": (
                                "__TESTROOT__/Debug-iphonesimulator/Missing.app"
                            )
                        }
                    )
                },
                "TestHostPath does not exist",
            ),
            (
                "missing-bundle",
                {
                    "payload": fake_xctestrun_payload(
                        target_overrides={
                            "TestBundlePath": (
                                "__TESTHOST__/PlugIns/Missing.xctest"
                            )
                        }
                    )
                },
                "TestBundlePath does not exist",
            ),
            (
                "missing-app",
                {
                    "payload": fake_xctestrun_payload(
                        omit_target_keys=("UITargetAppPath",)
                    )
                },
                "UITargetAppPath must be non-empty text",
            ),
            (
                "outside-products",
                {
                    "payload": fake_xctestrun_payload(
                        target_overrides={
                            "UITargetAppPath": "__TESTROOT__/../Outside.app"
                        }
                    )
                },
                "UITargetAppPath is outside build products",
            ),
        ]
        for label, write_args, pattern in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as temp:
                derived = Path(temp) / "DerivedDataUI"
                helper = ui_fixture.JourneyXctestrun(True, str(derived))
                helper.snapshot_before_build()
                (derived / "Build" / "Outside.app").mkdir(
                    parents=True, exist_ok=True
                )
                write_fake_xctestrun(derived, **write_args)
                with self.assertRaisesRegex(RuntimeError, pattern):
                    helper.select_after_build()
                self.assertIsNone(helper.path)


class XctestrunRunTests(unittest.TestCase):
    def test_xctestrun_opt_in_uses_fresh_plan_only_for_journey_invocations(self):
        selected = [
            "testViewerSession",
            "testDownloadsManagerMetadataAndActions",
        ]
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_UI_XCTESTRUN="1",
            )
            derived = Path(env["MARINER_UI_DERIVED_DATA"])
            stale = write_fake_xctestrun(
                derived,
                name="Stale_iphonesimulator.xctestrun",
                payload=fake_xctestrun_payload(),
            )
            runtime = FakeUiRuntime()
            written = {}

            def build_factory(command, kwargs):
                written["path"] = write_fake_xctestrun(
                    derived,
                    payload=fake_xctestrun_payload(
                        target_overrides={"RunOrder": 1}
                    ),
                )
                return ui_fixture.CommandResult(
                    0, "Build succeeded\n", False, 0.05, None
                )

            runtime.build_factory = build_factory
            stream = io.StringIO()
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(stream):
                ui_fixture.run()

            fresh = written["path"].resolve()
            self.assertNotEqual(fresh, stale.resolve())
            self.assertEqual(len(runtime.build_calls), 1)
            build_command = runtime.build_calls[0]
            self.assertEqual(
                build_command[build_command.index("-project") + 1],
                "Mariner.xcodeproj",
            )
            self.assertEqual(
                build_command[build_command.index("-scheme") + 1],
                "MarinerUITests",
            )
            self.assertEqual(
                build_command[build_command.index("-derivedDataPath") + 1],
                env["MARINER_UI_DERIVED_DATA"],
            )
            self.assertEqual(
                build_command[build_command.index("-destination") + 1],
                "platform=iOS Simulator,id=OWNED-SIM-1",
            )
            self.assertEqual(build_command[-1], "build-for-testing")
            self.assertNotIn("-xctestrun", build_command)

            self.assertEqual(len(runtime.enumerate_calls), 1)
            enum_command = runtime.enumerate_calls[0][0]
            self.assertEqual(
                enum_command[enum_command.index("-project") + 1],
                "Mariner.xcodeproj",
            )
            self.assertEqual(
                enum_command[enum_command.index("-scheme") + 1],
                "MarinerUITests",
            )
            self.assertEqual(
                enum_command[enum_command.index("-derivedDataPath") + 1],
                env["MARINER_UI_DERIVED_DATA"],
            )
            self.assertNotIn("-xctestrun", enum_command)

            self.assertEqual(len(runtime.invocations), len(selected))
            self.assertEqual(
                sorted(item["journey"] for item in runtime.invocations),
                sorted(selected),
            )
            fixture_ports = {
                fixture.server_port: fixture for fixture in runtime.fixtures
            }
            control_ports = set()
            bundles = set()
            for invocation in runtime.invocations:
                journey = invocation["journey"]
                command = invocation["command"]
                self.assertEqual(
                    command[:3],
                    ["xcodebuild", "-xctestrun", str(fresh)],
                )
                for forbidden in (
                    "-project",
                    "-scheme",
                    "-workspace",
                    "-derivedDataPath",
                ):
                    self.assertNotIn(forbidden, command)
                self.assertEqual(command[-1], "test-without-building")
                self.assertEqual(
                    command[command.index("-destination") + 1],
                    f"platform=iOS Simulator,id={invocation['udid']}",
                )
                self.assertEqual(
                    command[command.index("-parallel-testing-enabled") + 1],
                    "NO",
                )
                self.assertEqual(
                    command[command.index("-resultBundlePath") + 1],
                    str(invocation["bundle_path"]),
                )
                self.assertEqual(
                    command.count(
                        "-only-testing:MarinerUITests/SessionUITests/"
                        f"{journey}"
                    ),
                    1,
                )
                self.assertEqual(
                    sum(
                        1
                        for argument in command
                        if argument.startswith("-only-testing:")
                    ),
                    1,
                )
                self.assertTrue(Path(invocation["bundle_path"]).is_dir())
                bundles.add(str(invocation["bundle_path"]))
                self.assertEqual(
                    invocation["label"], f"UI journey {journey}"
                )
                environment = invocation["env"]
                self.assertEqual(
                    environment["TEST_RUNNER_MARINER_FIXTURE_DEVICE"],
                    invocation["udid"],
                )
                port = int(environment["TEST_RUNNER_MARINER_FIXTURE_PORT"])
                control_port = int(
                    environment["TEST_RUNNER_MARINER_FIXTURE_CONTROL_PORT"]
                )
                self.assertIn(port, fixture_ports)
                self.assertIn(journey, fixture_ports[port].selected)
                control_ports.add(control_port)
            self.assertEqual(len(bundles), len(selected))
            self.assertEqual(len(control_ports), 2)
            self.assertEqual(len(runtime.reset_calls), len(selected))
            self.assertEqual(
                sorted(udid for udid, _ in runtime.reset_calls),
                sorted(runtime.simulators),
            )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                sorted(runtime.simulators),
            )
            self.assertTrue(
                all(fixture.closed for fixture in runtime.fixtures)
            )

            evidence = ui_evidence.load_evidence(
                find_evidence_files(os.path.join(temp, "evidence"))[0]
            )
            manifest = ui_fixture.current_manifest(list(JOURNEYS))
            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=fake_xcresult_validation,
            ):
                ui_evidence.validate_run_evidence(
                    evidence,
                    manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                )
            self.assertIn("=== UI journey", stream.getvalue())
            self.assertIn("UI evidence:", stream.getvalue())

    def test_xctestrun_opt_in_fails_closed_without_fallback(self):
        selected = [
            "testViewerSession",
            "testDownloadsManagerMetadataAndActions",
        ]
        cases = [
            (
                "no-fresh",
                "requires build-for-testing to generate a fresh .xctestrun",
            ),
            (
                "multiple-fresh",
                "requires one fresh .xctestrun, found 2",
            ),
            (
                "incompatible",
                "scheme is",
            ),
        ]
        for label, pattern in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as temp:
                env = temp_ui_environment(
                    temp,
                    MARINER_UI_LANES="2",
                    MARINER_UI_TESTS=",".join(selected),
                    MARINER_UI_XCTESTRUN="1",
                )
                derived = Path(env["MARINER_UI_DERIVED_DATA"])
                if label == "no-fresh":
                    write_fake_xctestrun(
                        derived, name="Stale_iphonesimulator.xctestrun"
                    )
                runtime = FakeUiRuntime()
                if label == "multiple-fresh":
                    def build_factory(command, kwargs, derived=derived):
                        write_fake_xctestrun(derived, name="a.xctestrun")
                        write_fake_xctestrun(derived, name="b.xctestrun")
                        return ui_fixture.CommandResult(
                            0, "Build succeeded\n", False, 0.05, None
                        )

                    runtime.build_factory = build_factory
                elif label == "incompatible":
                    def build_factory(command, kwargs, derived=derived):
                        write_fake_xctestrun(
                            derived,
                            payload=fake_xctestrun_payload(
                                scheme="OtherUITests"
                            ),
                        )
                        return ui_fixture.CommandResult(
                            0, "Build succeeded\n", False, 0.05, None
                        )

                    runtime.build_factory = build_factory
                with patch.dict(
                    os.environ, env, clear=True
                ), runtime, contextlib.redirect_stdout(io.StringIO()):
                    with self.assertRaisesRegex(RuntimeError, pattern):
                        ui_fixture.run()
                self.assertEqual(runtime.invocations, [])
                self.assertEqual(runtime.enumerate_calls, [])
                self.assertEqual(runtime.reset_calls, [])
                self.assertEqual(
                    sorted(call[-1] for call in runtime.delete_calls),
                    sorted(runtime.simulators),
                )
                self.assertTrue(
                    all(fixture.closed for fixture in runtime.fixtures)
                )
                evidence = ui_evidence.load_evidence(
                    find_evidence_files(os.path.join(temp, "evidence"))[0]
                )
                self.assertEqual(evidence["status"], "failed")
                self.assertFalse(evidence["complete"])
                self.assertTrue(
                    any(pattern in item for item in evidence["failures"])
                )

    def test_xctestrun_opt_in_disabled_keeps_project_scheme_commands(self):
        selected = [
            "testViewerSession",
            "testDownloadsManagerMetadataAndActions",
        ]
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(selected),
            )
            runtime = FakeUiRuntime()
            with patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            self.assertEqual(len(runtime.invocations), len(selected))
            for invocation in runtime.invocations:
                command = invocation["command"]
                self.assertNotIn("-xctestrun", command)
                self.assertEqual(
                    command[command.index("-project") + 1],
                    "Mariner.xcodeproj",
                )
                self.assertEqual(
                    command[command.index("-scheme") + 1],
                    "MarinerUITests",
                )
                self.assertEqual(
                    command[command.index("-derivedDataPath") + 1],
                    env["MARINER_UI_DERIVED_DATA"],
                )
                self.assertEqual(command[-1], "test-without-building")


class PartitionRunTests(unittest.TestCase):
    def make_manifest(self, temp, partitions=None):
        if partitions is None:
            partitions = [
                {"id": "ui-01", "journeys": list(JOURNEYS[:4])},
                {"id": "ui-02", "journeys": list(JOURNEYS[4:])},
            ]
        path = Path(temp) / "ui_partitions.json"
        path.write_text(
            json.dumps({"schema": 1, "partitions": partitions}),
            encoding="utf-8",
        )
        return path

    def canonical_report(self, temp, partition="ui-01"):
        return (
            Path(temp).resolve()
            / ".build"
            / "ci-evidence"
            / partition
            / "ui_partition_report.json"
        )

    def partition_environment(self, temp, manifest, partition="ui-01", report=None):
        return temp_ui_environment(
            temp,
            GITHUB_ACTIONS="true",
            MARINER_UI_PARTITION=partition,
            MARINER_UI_PARTITION_REPORT=str(
                report or self.canonical_report(temp, partition)
            ),
            MARINER_UI_PARTITIONS_FILE=str(manifest),
            MARINER_UI_LANES="2",
            MARINER_UI_TIMINGS_FILE="off",
        )

    def test_partition_run_verifies_union_and_writes_exact_report(self):
        with tempfile.TemporaryDirectory() as temp:
            manifest_path = self.make_manifest(temp)
            env = self.partition_environment(temp, manifest_path, "ui-01")
            report_path = Path(env["MARINER_UI_PARTITION_REPORT"])
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text('{"stale": true}\n', encoding="utf-8")
            runtime = FakeUiRuntime()
            stream = io.StringIO()
            with working_directory(temp), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(stream):
                ui_fixture.run()
            self.assertEqual(len(runtime.build_calls), 1)
            self.assertEqual(len(runtime.enumerate_calls), 1)
            selected = list(JOURNEYS[:4])
            self.assertEqual(
                sorted(item["journey"] for item in runtime.invocations),
                sorted(selected),
            )
            report = json.loads(report_path.read_text(encoding="utf-8"))
            self.assertEqual(
                set(report),
                {
                    "schema", "partition", "selected", "executed",
                    "passed", "enumerated", "full_union_verified",
                },
            )
            self.assertEqual(report["schema"], 1)
            self.assertEqual(report["partition"], "ui-01")
            self.assertEqual(report["selected"], selected)
            self.assertEqual(report["executed"], selected)
            self.assertEqual(report["passed"], selected)
            self.assertEqual(report["enumerated"], sorted(JOURNEYS))
            self.assertIs(report["full_union_verified"], True)
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["partition"], {
                "id": "ui-01",
                "full_union_verified": True,
            })
            self.assertFalse(evidence["complete"])
            manifest = ui_fixture.current_manifest(list(JOURNEYS))
            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=fake_xcresult_validation,
            ):
                ui_evidence.validate_run_evidence(
                    evidence,
                    manifest,
                    require_passed=True,
                    require_complete=False,
                    root=temp,
                    require_files=True,
                )
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )
            self.assertEqual(
                [entry.name for entry in Path(temp).iterdir() if entry.name.endswith(".tmp")],
                [],
            )

    def test_partition_failure_leaves_no_report_and_keeps_stale_report_absent(self):
        def factory(context):
            if context["journey"] == JOURNEYS[0]:
                return ui_fixture.CommandResult(
                    65, passed_output(context["journey"]), False, 0.5, None
                )
            return FakeUiRuntime.default_result(context)

        with tempfile.TemporaryDirectory() as temp:
            manifest_path = self.make_manifest(temp)
            env = self.partition_environment(temp, manifest_path, "ui-01")
            report_path = Path(env["MARINER_UI_PARTITION_REPORT"])
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text('{"stale": true}\n', encoding="utf-8")
            runtime = FakeUiRuntime(bounded_factory=factory)
            with working_directory(temp), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            self.assertFalse(report_path.exists())
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            self.assertEqual(evidence["partition"]["id"], "ui-01")
            self.assertTrue(any(JOURNEYS[0] in item for item in evidence["failures"]))
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )

    def test_partition_fixture_failure_is_atomic_and_removes_stale_report(self):
        with tempfile.TemporaryDirectory() as temp:
            manifest_path = self.make_manifest(temp)
            env = self.partition_environment(temp, manifest_path, "ui-01")
            report_path = Path(env["MARINER_UI_PARTITION_REPORT"])
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text('{"stale": true}\n', encoding="utf-8")
            runtime = FakeUiRuntime()
            runtime.verify_error = "postcondition failed"
            with working_directory(temp), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            self.assertFalse(report_path.exists())
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["fixture"]["verified"])
            self.assertTrue(any("postcondition failed" in item for item in evidence["failures"]))
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )

    def test_partition_enumeration_mismatch_cleans_up_without_report(self):
        with tempfile.TemporaryDirectory() as temp:
            manifest_path = self.make_manifest(temp)
            env = self.partition_environment(temp, manifest_path, "ui-01")
            report_path = Path(env["MARINER_UI_PARTITION_REPORT"])
            report_path.parent.mkdir(parents=True, exist_ok=True)
            report_path.write_text('{"stale": true}\n', encoding="utf-8")
            runtime = FakeUiRuntime()
            runtime.fake_enumerate = lambda base_command, environment, **kwargs: set(
                JOURNEYS[1:]
            )
            with working_directory(temp), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "enumeration mismatch"):
                    ui_fixture.run()
            self.assertFalse(report_path.exists())
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )
            self.assertTrue(all(fixture.closed for fixture in runtime.fixtures))

    def test_invalid_partition_config_never_touches_simulator_or_subprocess(self):
        with tempfile.TemporaryDirectory() as temp:
            good_manifest = self.make_manifest(temp)
            bad_manifest = Path(temp) / "overlap.json"
            bad_manifest.write_text(json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": list(JOURNEYS)},
                    {"id": "ui-02", "journeys": list(JOURNEYS)},
                ],
            }), encoding="utf-8")
            report = os.path.join(temp, "report.json")
            base = {
                "GITHUB_ACTIONS": "true",
                "MARINER_UI_PARTITION": "ui-01",
                "MARINER_UI_PARTITION_REPORT": report,
                "MARINER_UI_PARTITIONS_FILE": str(good_manifest),
            }
            cases = [
                {k: v for k, v in base.items() if k != "GITHUB_ACTIONS"},
                {**base, "MARINER_UI_ONLY_TEST": JOURNEYS[0]},
                {**base, "MARINER_UI_TESTS": f"{JOURNEYS[0]},{JOURNEYS[1]}"},
                {**base, "MARINER_UI_REQUIRE_ALL": "1"},
                {k: v for k, v in base.items() if k != "MARINER_UI_PARTITION_REPORT"},
                {**base, "MARINER_UI_PARTITION": "ui-99"},
                {**base, "MARINER_UI_PARTITIONS_FILE": str(bad_manifest)},
                {**base, "MARINER_UI_PARTITIONS_FILE": str(Path(temp) / "missing.json")},
                {"MARINER_UI_PARTITION_REPORT": report},
            ]
            for env in cases:
                with self.subTest(env=env), patch.dict(
                    os.environ, env, clear=True
                ), patch.object(
                    ui_fixture,
                    "simctl",
                    side_effect=AssertionError("simctl must not run"),
                ) as simctl, patch.object(
                    ui_fixture.subprocess,
                    "run",
                    side_effect=AssertionError("subprocess must not run"),
                ) as run, patch.object(
                    ui_fixture.subprocess,
                    "Popen",
                    side_effect=AssertionError("process must not start"),
                ) as popen, contextlib.redirect_stdout(io.StringIO()):
                    with self.assertRaises(RuntimeError):
                        ui_fixture.run()
                    simctl.assert_not_called()
                    run.assert_not_called()
                    popen.assert_not_called()
                    self.assertFalse(Path(report).exists())


class CancellationRemediationTests(unittest.TestCase):
    def test_partition_report_and_evidence_wait_for_cleanup_confirmation(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            manifest_path = Path(temp) / "ui_partitions.json"
            manifest_path.write_text(json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": list(JOURNEYS[:4])},
                    {"id": "ui-02", "journeys": list(JOURNEYS[4:])},
                ],
            }), encoding="utf-8")
            canonical = (
                root / ".build" / "ci-evidence" / "ui-01"
                / "ui_partition_report.json"
            )
            env = temp_ui_environment(
                temp,
                GITHUB_ACTIONS="true",
                MARINER_UI_PARTITION="ui-01",
                MARINER_UI_PARTITION_REPORT=str(canonical),
                MARINER_UI_PARTITIONS_FILE=str(manifest_path),
                MARINER_UI_LANES="2",
                MARINER_UI_TIMINGS_FILE="off",
            )
            runtime = FakeUiRuntime()
            observed = []

            def observing_delete(udid, owned_udid, timeout=None):
                observed.append((
                    canonical.exists(),
                    list(Path(temp, "evidence").glob("**/evidence.json")),
                ))
                return {
                    "udid": udid,
                    "deleted": False,
                    "error": "simulated delete failure",
                }

            with working_directory(temp), patch.object(
                ui_fixture, "delete_owned_simulator_report",
                side_effect=observing_delete,
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cleanup failed"):
                    ui_fixture.run()
            self.assertTrue(observed)
            self.assertTrue(all(not report_exists and not evidence for report_exists, evidence in observed), observed)
            self.assertFalse(canonical.exists())
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            self.assertEqual(evidence["partition"]["id"], "ui-01")

    def test_receipt_path_default_and_safe_basename_validation(self):
        self.assertIsNone(ui_fixture.parse_run_receipt_path({}))
        self.assertEqual(
            ui_fixture.parse_run_receipt_path({"MARINER_VERIFY_RUN_ID": "run-1"}),
            Path(".build/verify-logs/ui-leases/run-1.json"),
        )
        for raw in (
            "", ".", "..", "...", "../x", "a/b", "a\\b", "with space",
            "x\ny", ".hidden", "a..b", "a" * 129,
        ):
            with self.subTest(raw=raw), self.assertRaises(RuntimeError):
                ui_fixture.parse_run_receipt_path({"MARINER_VERIFY_RUN_ID": raw})

    def test_invalid_scheduler_id_never_touches_simulator_or_subprocess(self):
        for raw in ("", ".", "..", "../x", "a/b", "a\\b", "with space", ".hidden"):
            env = {
                "MARINER_UI_TESTS": JOURNEYS[0],
                "MARINER_VERIFY_RUN_ID": raw,
            }
            with self.subTest(raw=raw), patch.dict(os.environ, env, clear=True), patch.object(
                ui_fixture, "simctl", side_effect=AssertionError("simctl must not run")
            ) as simctl, patch.object(
                ui_fixture.subprocess, "run", side_effect=AssertionError("subprocess must not run")
            ) as run, patch.object(
                ui_fixture.subprocess, "Popen", side_effect=AssertionError("process must not start")
            ) as popen, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(RuntimeError):
                    ui_fixture.run()
                simctl.assert_not_called()
                run.assert_not_called()
                popen.assert_not_called()

    def test_signal_handlers_cover_int_term_and_hup(self):
        stop = threading.Event()
        received = []
        captured = {}

        def fake_signal(signum, handler):
            captured[signum] = handler

        with patch.object(ui_fixture.signal, "signal", side_effect=fake_signal), patch.object(
            ui_fixture.signal, "getsignal", return_value=signal.SIG_DFL
        ):
            previous = ui_fixture._install_cancel_handlers(stop, received)
            self.assertEqual(
                set(captured), {signal.SIGINT, signal.SIGTERM, signal.SIGHUP}
            )
            self.assertEqual(set(previous), set(captured))
            captured[signal.SIGHUP](signal.SIGHUP, None)
            self.assertTrue(stop.is_set())
            self.assertEqual(received, [signal.SIGHUP])
            ui_fixture._restore_cancel_handlers(previous)

    def test_interrupt_during_build_or_enumeration_cleans_and_receipts(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            for stage in ("build", "enumeration"):
                run_id = f"run-prep-{stage}"
                env = temp_ui_environment(
                    temp,
                    MARINER_UI_LANES="1",
                    MARINER_UI_TESTS=JOURNEYS[0],
                    MARINER_VERIFY_RUN_ID=run_id,
                )
                runtime = FakeUiRuntime()
                if stage == "build":
                    def build_factory(command, kwargs):
                        kwargs["cancel_event"].set()
                        return ui_fixture.CommandResult(
                            1, "", False, 0.05,
                            "UI test build was cancelled", cancelled=True,
                        )
                    runtime.build_factory = build_factory
                else:
                    def cancelled_enumerate(base_command, environment, **kwargs):
                        kwargs["cancel_event"].set()
                        raise ui_fixture.RunCancelled(
                            "UI run cancelled during test enumeration"
                        )
                    runtime.fake_enumerate = cancelled_enumerate
                stream = io.StringIO()
                with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                    os.environ, env, clear=True
                ), runtime, contextlib.redirect_stdout(stream):
                    with self.assertRaisesRegex(RuntimeError, "cancelled during"):
                        ui_fixture.run()
                receipt = json.loads(
                    (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
                )
                self.assertEqual(
                    set(receipt),
                    {
                        "run_id",
                        "cleanup_confirmed",
                        "unresolved_children",
                        "unresolved_simulators",
                    },
                )
                self.assertEqual(receipt["run_id"], run_id)
                self.assertTrue(receipt["cleanup_confirmed"])
                self.assertEqual(receipt["unresolved_children"], [])
                self.assertEqual(receipt["unresolved_simulators"], [])
                self.assertEqual(
                    sorted(call[-1] for call in runtime.delete_calls),
                    runtime.simulators,
                )
                self.assertTrue(all(fixture.closed for fixture in runtime.fixtures))
                self.assertIn("Deleted owned disposable simulator", stream.getvalue())
                new_evidence = [
                    path
                    for path in find_evidence_files(os.path.join(temp, "evidence"))
                    if json.loads(path.read_text(encoding="utf-8")).get("status") == "cancelled"
                    and json.loads(path.read_text(encoding="utf-8")).get("failures")
                ]
                self.assertTrue(new_evidence)
                matching = [
                    path for path in new_evidence
                    if any(stage in item for item in json.loads(
                        path.read_text(encoding="utf-8")
                    )["failures"])
                ]
                self.assertTrue(matching)
                failure_evidence = json.loads(matching[-1].read_text(encoding="utf-8"))
                self.assertEqual(failure_evidence["status"], "cancelled")
                self.assertFalse(failure_evidence["complete"])
                self.assertEqual(
                    [record["journey"] for record in failure_evidence["journeys"]],
                    [JOURNEYS[0]],
                )
                self.assertEqual(
                    failure_evidence["journeys"][0]["status"], "cancelled"
                )
                self.assertTrue(failure_evidence["journeys"][0]["problem"])
                self.assertFalse(failure_evidence["fixture"]["verified"])
                self.assertIn("xcresult_validation_seconds", failure_evidence["timing"])
                self.assertEqual(
                    [entry.name for entry in receipt_dir.iterdir() if entry.name.endswith(".tmp")],
                    [],
                )

    def test_interrupt_during_create_or_reset_cleans_owned_resources(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            # Cancel on second simulator create; first owned simulator must be deleted.
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="2",
                MARINER_UI_TESTS=",".join(JOURNEYS[:2]),
                MARINER_VERIFY_RUN_ID="run-create-cancel",
            )
            runtime = FakeUiRuntime()
            original_simctl = runtime.fake_simctl
            create_calls = {"count": 0}

            def cancel_second_create(*args, **kwargs):
                if args[:1] == ("create",):
                    create_calls["count"] += 1
                    if create_calls["count"] == 2:
                        if kwargs.get("cancel_event") is not None:
                            kwargs["cancel_event"].set()
                        raise ui_fixture.RunCancelled(
                            "UI run cancelled during simctl create"
                        )
                return original_simctl(*args, **kwargs)

            runtime.fake_simctl = cancel_second_create
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cancelled during simctl create"):
                    ui_fixture.run()
            receipt = json.loads(
                (receipt_dir / "run-create-cancel.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], [])
            self.assertEqual(
                [call[-1] for call in runtime.delete_calls], ["OWNED-SIM-1"]
            )

            # Cancel during reset before the first journey.
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID="run-reset-cancel",
            )
            runtime = FakeUiRuntime()

            def cancelled_reset(udid, owned_udid=None, **kwargs):
                runtime.reset_calls.append((udid, owned_udid))
                if kwargs.get("cancel_event") is not None:
                    kwargs["cancel_event"].set()
                raise ui_fixture.RunCancelled("cancelled during reset")

            runtime.fake_reset = cancelled_reset
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(RuntimeError):
                    ui_fixture.run()
            receipt = json.loads(
                (receipt_dir / "run-reset-cancel.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(runtime.invocations, [])
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )

    def test_playback_assets_cancellation_raises_before_spawning(self):
        cancel = threading.Event()
        cancel.set()
        with self.assertRaises(ui_fixture.RunCancelled):
            ui_fixture.playback_assets(
                ["testDirectPlaybackAndRotation"], cancel_event=cancel
            )

    def test_reset_proves_app_absence_and_distinguishes_errors(self):
        fake_devices = json.dumps({
            "devices": {"runtime-id": [{"udid": "OWNED"}]}
        })

        def run_case(listapps_results, *, cancel_during_boot=False):
            calls = []
            listapps_queue = list(listapps_results)

            def fake_bounded(command, **kwargs):
                subcommand = command[2]
                calls.append(subcommand)
                if subcommand == "bootstatus":
                    if cancel_during_boot:
                        return ui_fixture.CommandResult(
                            1, "", False, 0.01,
                            "Simulator bootstatus was cancelled", cancelled=True,
                        )
                    return ui_fixture.CommandResult(0, "", False, 0.01, None)
                if subcommand in ("terminate", "uninstall", "keychain"):
                    return ui_fixture.CommandResult(0, "", False, 0.01, None)
                if subcommand == "listapps":
                    status, output = listapps_queue.pop(0)
                    return ui_fixture.CommandResult(status, output, False, 0.01, None)
                raise AssertionError(f"unexpected reset command: {command}")

            with patch.object(ui_fixture, "simctl", return_value=fake_devices), patch.object(
                ui_fixture, "run_bounded_command", side_effect=fake_bounded
            ):
                ui_fixture.reset_disposable_app_state("OWNED", owned_udid="OWNED")
            return calls

        calls = run_case([(0, '{"com.apple.Preferences": {}}')])
        self.assertEqual(
            calls, ["bootstatus", "terminate", "listapps", "keychain"]
        )
        calls = run_case([
            (0, '{"com.marinerhq.mariner": {}, "com.apple.Preferences": {}}'),
            (0, '{"com.apple.Preferences": {}}'),
        ])
        self.assertEqual(
            calls,
            [
                "bootstatus", "terminate", "listapps", "uninstall",
                "listapps", "keychain",
            ],
        )
        # Structured property-list output is accepted without guessing stderr.
        import plistlib
        plist_output = plistlib.dumps(
            {"com.apple.Preferences": {"CFBundleIdentifier": "com.apple.Preferences"}},
            fmt=plistlib.FMT_XML,
        ).decode("utf-8")
        calls = run_case([(0, plist_output)])
        self.assertEqual(
            calls, ["bootstatus", "terminate", "listapps", "keychain"]
        )

        def expect_reset_error(listapps_results, pattern, *, boot_cancel=False):
            calls = []
            listapps_queue = list(listapps_results)

            def fake_bounded(command, **kwargs):
                subcommand = command[2]
                calls.append(subcommand)
                if subcommand == "bootstatus":
                    if boot_cancel:
                        return ui_fixture.CommandResult(
                            1, "", False, 0.01,
                            "Simulator bootstatus was cancelled", cancelled=True,
                        )
                    return ui_fixture.CommandResult(0, "", False, 0.01, None)
                if subcommand in ("terminate", "uninstall", "keychain"):
                    return ui_fixture.CommandResult(0, "", False, 0.01, None)
                if subcommand == "listapps":
                    status, output = listapps_queue.pop(0)
                    return ui_fixture.CommandResult(status, output, False, 0.01, None)
                raise AssertionError(command)

            with patch.object(ui_fixture, "simctl", return_value=fake_devices), patch.object(
                ui_fixture, "run_bounded_command", side_effect=fake_bounded
            ):
                with self.assertRaisesRegex(RuntimeError, pattern):
                    ui_fixture.reset_disposable_app_state("OWNED", owned_udid="OWNED")
            return calls

        calls = expect_reset_error(
            [(1, "An error was encountered processing the command")],
            "listapps",
            # command failure must not be treated as proven absence
        ) if False else None
        # Command failure on listapps fails closed rather than claiming absence.
        with patch.object(ui_fixture, "simctl", return_value=fake_devices):
            calls = []
            def failing_listapps(command, **kwargs):
                calls.append(command[2])
                if command[2] == "bootstatus":
                    return ui_fixture.CommandResult(0, "", False, 0.01, None)
                if command[2] == "terminate":
                    return ui_fixture.CommandResult(0, "", False, 0.01, None)
                if command[2] == "listapps":
                    return ui_fixture.CommandResult(
                        1, "Unable to lookup apps: service unavailable\n",
                        False, 0.01, None,
                    )
                raise AssertionError(command)
            with patch.object(ui_fixture, "run_bounded_command", side_effect=failing_listapps):
                with self.assertRaisesRegex(RuntimeError, "listapps"):
                    ui_fixture.reset_disposable_app_state("OWNED", owned_udid="OWNED")
            self.assertNotIn("uninstall", calls)
            self.assertNotIn("keychain", calls)

        calls = expect_reset_error(
            [(0, "{not structured")],
            "listapps",
        )
        self.assertNotIn("uninstall", calls)
        self.assertNotIn("keychain", calls)

        calls = expect_reset_error(
            [(0, '{"com.marinerhq.mariner": {}}'),
             (0, '{"com.marinerhq.mariner": {}}')],
            "could not remove the installed app",
        )
        self.assertNotIn("keychain", calls)

        calls = expect_reset_error(
            [(0, '{"com.apple.Preferences": []}')],
            "not a structured object",
        )
        self.assertNotIn("uninstall", calls)

        cancel = threading.Event()
        cancel.set()
        with patch.object(ui_fixture, "simctl", return_value=fake_devices), patch.object(
            ui_fixture, "run_bounded_command",
            side_effect=AssertionError("pre-cancelled reset must not spawn"),
        ):
            with self.assertRaises(ui_fixture.RunCancelled):
                ui_fixture.reset_disposable_app_state(
                    "OWNED", owned_udid="OWNED", cancel_event=cancel
                )

        with patch.object(ui_fixture, "simctl", return_value=fake_devices):
            with self.assertRaises(ui_fixture.RunCancelled):
                run_case([], cancel_during_boot=True)

    def test_reset_runs_before_first_and_after_timed_out_journey(self):
        selected = list(JOURNEYS[:2])
        calls = {"count": 0}

        def factory(context):
            calls["count"] += 1
            if calls["count"] == 1:
                return ui_fixture.CommandResult(
                    1, "", True, 0.1, "UI journey timed out after 0.1s"
                )
            return FakeUiRuntime.default_result(context)

        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            self.assertEqual(
                runtime.events[2:],
                [
                    "reset",
                    f"journey:{selected[0]}",
                    "reset",
                    f"journey:{selected[1]}",
                ],
            )
            self.assertEqual(len(runtime.reset_calls), 2)
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            statuses = {
                record["journey"]: record["status"]
                for record in evidence["journeys"]
            }
            self.assertEqual(
                statuses,
                {selected[0]: "timed_out", selected[1]: "passed"},
            )

    def test_failed_delete_is_honest_and_records_unresolved_receipt(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID="run-delete-fail",
            )
            runtime = FakeUiRuntime()
            runtime.fail_deletes = True
            stdout = io.StringIO()
            stderr = io.StringIO()
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                with self.assertRaisesRegex(RuntimeError, "UI cleanup failed"):
                    ui_fixture.run()
            receipt = json.loads(
                (receipt_dir / "run-delete-fail.json").read_text(encoding="utf-8")
            )
            self.assertEqual(receipt["run_id"], "run-delete-fail")
            self.assertFalse(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], ["OWNED-SIM-1"])
            self.assertEqual(receipt["unresolved_children"], [])
            self.assertNotIn("Deleted owned disposable simulator", stdout.getvalue())
            self.assertIn("unresolved disposable simulator", stderr.getvalue())
            self.assertEqual(len(runtime.delete_calls), 1)

    def test_cleanup_parallel_and_shared_deadline(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            selected = list(JOURNEYS[:4])
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="4",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_VERIFY_RUN_ID="run-parallel-cleanup",
                MARINER_UI_CLEANUP_GRACE="3.0",
            )
            lock = threading.Lock()
            state = {"active": 0, "peak": 0, "deleted": []}

            def slow_delete(udid, owned_udid, timeout=None):
                self.assertEqual(udid, owned_udid)
                with lock:
                    state["active"] += 1
                    state["peak"] = max(state["peak"], state["active"])
                time.sleep(0.4)
                with lock:
                    state["active"] -= 1
                    state["deleted"].append(udid)
                return {"udid": udid, "deleted": True, "error": None}

            runtime = FakeUiRuntime()
            started = time.monotonic()
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.object(
                ui_fixture, "delete_owned_simulator_report", side_effect=slow_delete
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            elapsed = time.monotonic() - started
            self.assertGreaterEqual(state["peak"], 2)
            self.assertEqual(sorted(state["deleted"]), sorted(runtime.simulators))
            self.assertLess(elapsed, 1.5)
            receipt = json.loads(
                (receipt_dir / "run-parallel-cleanup.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])

            env["MARINER_UI_LANES"] = "1"
            env["MARINER_UI_TESTS"] = JOURNEYS[0]
            env["MARINER_VERIFY_RUN_ID"] = "run-deadline"
            env["MARINER_UI_CLEANUP_GRACE"] = "0.4"

            def hung_delete(udid, owned_udid, timeout=None):
                time.sleep(2.0)
                return {"udid": udid, "deleted": True, "error": None}

            runtime = FakeUiRuntime()
            stdout = io.StringIO()
            started = time.monotonic()
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.object(
                ui_fixture, "delete_owned_simulator_report", side_effect=hung_delete
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI cleanup failed"):
                    ui_fixture.run()
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 1.5)
            receipt = json.loads(
                (receipt_dir / "run-deadline.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], ["OWNED-SIM-1"])
            self.assertNotIn("Deleted owned disposable simulator", stdout.getvalue())

    def test_broken_output_and_leader_exit_clean_owned_groups(self):
        with tempfile.TemporaryDirectory() as temp:
            pidfile = Path(temp) / "child.pid"
            script = (
                'sleep 30 >/dev/null 2>&1 & '
                'echo $! > "$PIDFILE"'
            )
            result = ui_fixture.run_bounded_command(
                ["bash", "-c", script],
                env=dict(os.environ, PIDFILE=str(pidfile)),
                label="leader exit",
                timeout=5,
                progress_interval=1,
                terminate_grace=0.2,
                output_stream=io.StringIO(),
            )
            self.assertFalse(result.timed_out)
            child_pid = int(pidfile.read_text(encoding="utf-8").strip())
            self.assertTrue(
                wait_until_not_alive(child_pid),
                "surviving child of exited leader was not terminated",
            )

            class BrokenStream:
                def write(self, text):
                    raise BrokenPipeError("output closed")

                def flush(self):
                    return None

            pidfile2 = Path(temp) / "pids"
            script2 = (
                'echo $$ > "$PIDFILE"; '
                'sleep 30 & echo $! >> "$PIDFILE"; '
                'echo ready; sleep 30'
            )
            with self.assertRaises(BrokenPipeError):
                ui_fixture.run_bounded_command(
                    ["bash", "-c", script2],
                    env=dict(os.environ, PIDFILE=str(pidfile2)),
                    label="broken output",
                    timeout=30,
                    progress_interval=5,
                    terminate_grace=0.2,
                    output_stream=BrokenStream(),
                )
            deadline = time.monotonic() + 1.0
            lines = []
            while time.monotonic() < deadline:
                if pidfile2.exists():
                    lines = [
                        line for line in pidfile2.read_text(encoding="utf-8").splitlines()
                        if line.strip()
                    ]
                    if len(lines) == 2:
                        break
                time.sleep(0.02)
            self.assertEqual(len(lines), 2)
            for line in lines:
                self.assertTrue(wait_until_not_alive(int(line)))

            # Nested groups are terminated together within a shared cleanup deadline.
            registry = ui_fixture.ActiveChildren()
            processes = []
            pids = []
            for index in range(2):
                path = Path(temp) / f"nested-{index}.pids"
                script_nested = (
                    'echo $$ > "$PIDFILE"; '
                    'sleep 30 & echo $! >> "$PIDFILE"; '
                    'trap "" TERM; sleep 30'
                )
                process = subprocess.Popen(
                    ["bash", "-c", script_nested],
                    env=dict(os.environ, PIDFILE=str(path)),
                    start_new_session=True,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                processes.append(process)
                registry.register(process, f"nested-{index}")
                deadline = time.monotonic() + 2.0
                items = []
                while time.monotonic() < deadline:
                    if path.exists():
                        items = [
                            int(line) for line in path.read_text(encoding="utf-8").splitlines()
                            if line.strip()
                        ]
                        if len(items) == 2:
                            break
                    time.sleep(0.02)
                self.assertEqual(len(items), 2)
                pids.extend(items)
            unresolved = ui_fixture.cleanup_active_children_parallel(
                registry, time.monotonic() + 3.0, 0.2
            )
            self.assertEqual(unresolved, [])
            for pid in pids:
                self.assertTrue(wait_until_not_alive(pid))
            self.assertEqual(registry.snapshot(), [])

    def test_no_receipt_without_scheduler_id_and_stale_receipt_not_trusted(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
            )
            runtime = FakeUiRuntime()
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            self.assertFalse(receipt_dir.exists())

            receipt_dir.mkdir(parents=True)
            receipt_path = receipt_dir / "run-stale.json"
            receipt_path.write_text(
                json.dumps({
                    "run_id": "old-run",
                    "cleanup_confirmed": False,
                    "unresolved_children": ["pid=999999 pgid=999999 label=stale"],
                    "unresolved_simulators": ["FOREIGN-SIM"],
                }),
                encoding="utf-8",
            )
            env["MARINER_VERIFY_RUN_ID"] = "run-stale"
            runtime = FakeUiRuntime()
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
            self.assertEqual(receipt["run_id"], "run-stale")
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_children"], [])
            self.assertEqual(receipt["unresolved_simulators"], [])
            self.assertEqual(
                sorted(call[-1] for call in runtime.delete_calls),
                runtime.simulators,
            )
            self.assertTrue(
                all("FOREIGN-SIM" not in str(call) for call in runtime.delete_calls)
            )
            self.assertEqual(
                [entry.name for entry in receipt_dir.iterdir() if entry.name.endswith(".tmp")],
                [],
            )


class EarlyExitEvidenceTests(unittest.TestCase):
    def test_reset_failure_after_passed_journey_retains_failed_record(self):
        selected = list(JOURNEYS[:2])
        runtime = FakeUiRuntime()
        reset_calls = {"count": 0}

        def fail_second_reset(udid, owned_udid=None, **kwargs):
            reset_calls["count"] += 1
            runtime.reset_calls.append((udid, owned_udid))
            if reset_calls["count"] == 2:
                raise RuntimeError("simulator reset failed proof")

        runtime.fake_reset = fail_second_reset
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
            )
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            records = {record["journey"]: record for record in evidence["journeys"]}
            self.assertEqual(set(records), set(selected))
            self.assertEqual(records[selected[0]]["status"], "passed")
            self.assertEqual(records[selected[1]]["status"], "failed")
            self.assertIn("simulator reset failed proof", records[selected[1]]["problem"])
            self.assertFalse(records[selected[1]]["result_bundle"]["present"])
            self.assertTrue(any("simulator reset failed" in item for item in evidence["failures"]))
            self.assertFalse(evidence["fixture"]["verified"])

    def test_build_failure_writes_failed_early_exit_records(self):
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(JOURNEYS[:2]),
            )
            runtime = FakeUiRuntime()

            def build_failure(command, kwargs):
                return ui_fixture.CommandResult(
                    2, "build failed\n", False, 0.05, None
                )

            runtime.build_factory = build_failure
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "build failed with status 2"):
                    ui_fixture.run()
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            self.assertEqual(
                sorted(record["journey"] for record in evidence["journeys"]),
                sorted(JOURNEYS[:2]),
            )
            for record in evidence["journeys"]:
                self.assertEqual(record["status"], "failed")
                self.assertIn("build failed", record["problem"])
                self.assertTrue(Path(record["output"]["path"]).is_file())
                self.assertFalse(record["result_bundle"]["present"])
            self.assertTrue(any("build failed" in item for item in evidence["failures"]))

    def test_arbitrary_report_path_not_deleted_on_early_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            victim = root / "victim.json"
            victim.write_text("keep", encoding="utf-8")
            env = {
                "GITHUB_ACTIONS": "true",
                "MARINER_UI_PARTITION": "ui-01",
                "MARINER_UI_PARTITION_REPORT": str(victim),
                "MARINER_UI_JOURNEY_TIMEOUT": "0",
            }
            with working_directory(temp), patch.dict(
                os.environ, env, clear=True
            ), patch.object(
                ui_fixture, "simctl",
                side_effect=AssertionError("simctl must not run"),
            ) as simctl, patch.object(
                ui_fixture.subprocess, "run",
                side_effect=AssertionError("subprocess must not run"),
            ) as run, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(RuntimeError):
                    ui_fixture.run()
                simctl.assert_not_called()
                run.assert_not_called()
            self.assertEqual(victim.read_text(encoding="utf-8"), "keep")


class XcresultValidationTests(unittest.TestCase):
    def make_bundle(self, temp, name="bundle.xcresult"):
        path = Path(temp) / name
        path.mkdir(parents=True)
        (path / "Info.plist").write_text("bundle", encoding="utf-8")
        return path

    def summary(self, **overrides):
        payload = {
            "result": "Passed",
            "totalTestCount": 1,
            "passedTests": 1,
            "failedTests": 0,
            "skippedTests": 0,
            "expectedFailures": 0,
            "testFailures": [],
        }
        payload.update(overrides)
        return payload

    def tests_payload(self, cases=None):
        if cases is None:
            cases = [("testExample", "Passed")]
        children = [
            {
                "nodeType": "Test Case",
                "name": name + "()",
                "nodeIdentifier": "SessionUITests/" + name + "()",
                "nodeIdentifierURL": "test://com.apple.xcode/Mariner/MarinerUITests/SessionUITests/" + name,
                "result": result,
            }
            for name, result in cases
        ]
        return {
            "testNodes": [{
                "nodeType": "Test Plan",
                "name": "MarinerUITests",
                "children": [{
                    "nodeType": "Test Suite",
                    "name": "SessionUITests",
                    "children": children,
                }],
            }]
        }

    def invoke(self, bundle, summary, tests, *, timeout=5.0, calls=None,
               returncodes=None, timeout_mode=None):
        calls = calls if calls is not None else []
        returncodes = returncodes or {}

        def fake_run(command, **kwargs):
            calls.append((list(command), dict(kwargs)))
            mode = "summary" if "summary" in command else "tests"
            if timeout_mode == mode:
                raise subprocess.TimeoutExpired(command, kwargs.get("timeout"))
            if mode in returncodes:
                status = returncodes[mode]
                stdout = ""
                stderr = "failure"
            else:
                status = 0
                payload = summary if mode == "summary" else tests
                stdout = payload if isinstance(payload, str) else json.dumps(payload)
                stderr = ""
            return subprocess.CompletedProcess(
                command, status, stdout=stdout, stderr=stderr
            )

        return patch.object(ui_evidence.subprocess, "run", side_effect=fake_run), calls

    def test_valid_bundle_runs_bounded_summary_and_tests_checks(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = self.make_bundle(temp)
            context, calls = self.invoke(
                bundle, self.summary(), self.tests_payload(), timeout=7.5
            )
            with context:
                result = ui_evidence.validate_xcresult_bundle(
                    bundle, ["testExample"], timeout=7.5
                )
            self.assertEqual(result["journey_count"], 1)
            self.assertGreaterEqual(result["elapsed_seconds"], 0.0)
            self.assertEqual(result["summary"]["totalTestCount"], 1)
            self.assertEqual(len(calls), 2)
            self.assertEqual(
                calls[0][0],
                [
                    "xcrun", "xcresulttool", "get", "test-results", "summary",
                    "--path", str(bundle), "--compact",
                ],
            )
            self.assertEqual(
                calls[1][0],
                [
                    "xcrun", "xcresulttool", "get", "test-results", "tests",
                    "--path", str(bundle), "--compact",
                ],
            )
            for _, kwargs in calls:
                self.assertEqual(kwargs["timeout"], 7.5)

            two = self.tests_payload([("testA", "Passed"), ("testB", "Passed")])
            summary = self.summary(totalTestCount=2, passedTests=2)
            context, calls = self.invoke(bundle, summary, two, timeout=3.0)
            with context:
                result = ui_evidence.validate_xcresult_bundle(
                    bundle, ["testB", "testA"], timeout=3.0
                )
            self.assertEqual(result["journey_count"], 2)

    def test_rejects_skipped_failed_empty_and_count_mismatch_evidence(self):
        cases = [
            ("skipped summary", self.summary(skippedTests=1), self.tests_payload(), "skipped tests"),
            ("failed summary", self.summary(failedTests=1), self.tests_payload(), "failed tests"),
            ("failed result", self.summary(result="Failed"), self.tests_payload(), "not Passed"),
            ("expected failures", self.summary(expectedFailures=1), self.tests_payload(), "unexpected failures"),
            ("listed failures", self.summary(testFailures=[{"test": "x"}]), self.tests_payload(), "testFailures"),
            ("empty summary", self.summary(totalTestCount=0, passedTests=0), self.tests_payload(), "totalTestCount"),
            ("mismatched total", self.summary(totalTestCount=2), self.tests_payload(), "totalTestCount"),
            ("mismatched passed", self.summary(passedTests=0), self.tests_payload(), "passedTests"),
            ("missing passed", {"result": "Passed", "totalTestCount": 1, "failedTests": 0, "skippedTests": 0}, self.tests_payload(), "passedTests"),
            ("skipped case", self.summary(), self.tests_payload([("testExample", "Skipped")]), "not Passed"),
            ("failed case", self.summary(), self.tests_payload([("testExample", "Failed")]), "not Passed"),
            ("wrong identity", self.summary(), self.tests_payload([("testOther", "Passed")]), "identity mismatch"),
            ("extra case", self.summary(), self.tests_payload([("testExample", "Passed"), ("testOther", "Passed")]), "reported 2 tests"),
            ("no nodes", self.summary(), {"testNodes": []}, "no test nodes"),
            ("missing nodes", self.summary(), {}, "no test nodes"),
            ("bad identity", self.summary(), {"testNodes": [{"nodeType": "Test Case", "name": "other", "result": "Passed"}]}, "ambiguous or invalid"),
            ("invalid JSON", self.summary(), "{not-json", "invalid JSON"),
        ]
        for label, summary, tests, pattern in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as temp:
                bundle = self.make_bundle(temp)
                context, _ = self.invoke(bundle, summary, tests)
                with context, self.assertRaisesRegex(ui_evidence.EvidenceError, pattern):
                    ui_evidence.validate_xcresult_bundle(bundle, ["testExample"], timeout=2.0)

        with tempfile.TemporaryDirectory() as temp:
            bundle = self.make_bundle(temp)
            duplicate = self.tests_payload([
                ("testA", "Passed"), ("testA", "Passed"),
            ])
            summary = self.summary(totalTestCount=2, passedTests=2)
            context, _ = self.invoke(bundle, summary, duplicate)
            with context, self.assertRaisesRegex(ui_evidence.EvidenceError, "duplicate tests"):
                ui_evidence.validate_xcresult_bundle(
                    bundle, ["testA", "testB"], timeout=2.0
                )

            context, _ = self.invoke(bundle, "{bad", self.tests_payload())
            with context, self.assertRaisesRegex(ui_evidence.EvidenceError, "invalid JSON"):
                ui_evidence.validate_xcresult_bundle(bundle, ["testExample"], timeout=2.0)

    def test_rejects_missing_empty_symlink_and_invalid_bundle(self):
        with tempfile.TemporaryDirectory() as temp:
            missing = Path(temp) / "missing.xcresult"
            with self.assertRaisesRegex(ui_evidence.EvidenceError, "missing result bundle"):
                ui_evidence.validate_xcresult_bundle(missing, ["testExample"])

            empty = Path(temp) / "empty.xcresult"
            empty.mkdir()
            with patch.object(
                ui_evidence.subprocess,
                "run",
                side_effect=AssertionError("xcresulttool must not run for empty bundle"),
            ):
                with self.assertRaisesRegex(ui_evidence.EvidenceError, "empty result bundle"):
                    ui_evidence.validate_xcresult_bundle(empty, ["testExample"])

            plain_file = Path(temp) / "file.xcresult"
            plain_file.write_text("not a bundle", encoding="utf-8")
            with self.assertRaisesRegex(ui_evidence.EvidenceError, "not a real directory"):
                ui_evidence.validate_xcresult_bundle(plain_file, ["testExample"])

            real = self.make_bundle(temp, "real.xcresult")
            link = Path(temp) / "link.xcresult"
            link.symlink_to(real)
            with self.assertRaisesRegex(ui_evidence.EvidenceError, "not a real directory"):
                ui_evidence.validate_xcresult_bundle(link, ["testExample"])

            for bad_timeout in (0, -1, True, float("nan")):
                bundle = self.make_bundle(temp, f"timeout-{bad_timeout}.xcresult")
                context, _ = self.invoke(
                    bundle, self.summary(), self.tests_payload()
                )
                with context, self.assertRaisesRegex(ui_evidence.EvidenceError, "timeout"):
                    ui_evidence.validate_xcresult_bundle(
                        bundle, ["testExample"], timeout=bad_timeout
                    )

            bundle = self.make_bundle(temp, "errors.xcresult")
            context, calls = self.invoke(
                bundle, self.summary(), self.tests_payload(),
                timeout_mode="summary"
            )
            with context, self.assertRaisesRegex(ui_evidence.EvidenceError, "timed out"):
                ui_evidence.validate_xcresult_bundle(
                    bundle, ["testExample"], timeout=2.5
                )
            self.assertEqual(calls[0][1]["timeout"], 2.5)

            context, _ = self.invoke(
                bundle, self.summary(), self.tests_payload(),
                returncodes={"tests": 64}
            )
            with context, self.assertRaisesRegex(ui_evidence.EvidenceError, "exited with status 64"):
                ui_evidence.validate_xcresult_bundle(bundle, ["testExample"], timeout=2.0)

    def test_run_evidence_propagates_xcresult_failures_and_measures_overhead(self):
        self.manifest = ui_fixture.current_manifest(list(JOURNEYS))
        with tempfile.TemporaryDirectory() as temp:
            selected = list(JOURNEYS[:2])
            evidence = make_synthetic_evidence(selected, width=1, root=temp)
            observed = []

            def validator(bundle_path, expected, *,
                          timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                          cancel_event=None, command_runner=None):
                observed.append((str(bundle_path), list(expected), timeout))
                self.assertEqual(len(list(expected)), 1)
                return {"journey_count": 1, "elapsed_seconds": 0.25, "summary": {}}

            with patch.object(
                ui_evidence, "validate_xcresult_bundle", side_effect=validator
            ):
                summary = ui_evidence.validate_run_evidence(
                    evidence,
                    self.manifest,
                    require_passed=True,
                    require_complete=True,
                    root=temp,
                    require_files=True,
                    xcresult_timeout=4.0,
                )
            self.assertEqual(summary["xcresult_validation_seconds"], 0.5)
            self.assertEqual(len(observed), 2)
            self.assertTrue(all(item[2] == 4.0 for item in observed))

            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=ui_evidence.EvidenceError("reports 1 skipped tests"),
            ):
                with self.assertRaisesRegex(
                    ui_evidence.EvidenceError, "result bundle validation failed"
                ):
                    ui_evidence.validate_run_evidence(
                        evidence,
                        self.manifest,
                        require_passed=True,
                        require_complete=True,
                        root=temp,
                        require_files=True,
                    )


class CancellationRecheckTests(unittest.TestCase):
    def test_simctl_devices_strict_structure_and_listapps_confirmation(self):
        self.assertEqual(
            ui_fixture.parse_simctl_devices(json.dumps({
                "devices": {
                    "rt-1": [],
                    "rt-2": [{"udid": "DEVICE-1", "name": "A", "state": "Shutdown"}],
                }
            })),
            [{"udid": "DEVICE-1", "name": "A", "state": "Shutdown"}],
        )
        invalid = [
            "",
            "[]",
            "{}",
            json.dumps({"devices": []}),
            json.dumps({"devices": {"": []}}),
            json.dumps({"devices": {"rt-1": "not-an-array"}}),
            json.dumps({"devices": {"rt-1": [{"name": "no-udid"}]}}),
            json.dumps({"devices": {"rt-1": [{"udid": ""}]}}),
            json.dumps({"devices": {"rt-1": [{"udid": 42}]}}),
            json.dumps({"devices": {"rt-1": [{"udid": "bad/id"}]}}),
            json.dumps({"devices": {"rt-1": [{"udid": "DUP"}, {"udid": "DUP"}]}}),
            json.dumps({"devices": {"rt-1": ["not-an-object"]}}),
        ]
        for payload in invalid:
            with self.subTest(payload=payload), self.assertRaises(RuntimeError):
                ui_fixture.parse_simctl_devices(payload)

        self.assertEqual(
            ui_fixture.parse_simctl_listapps('{"com.apple.Preferences": {}}'),
            {"com.apple.Preferences": {}},
        )
        self.assertEqual(ui_fixture.parse_simctl_listapps("{}"), {})
        for payload in ("", "[]", "{bad", '{"com.apple": []}', "{'com.apple'=1;}"):
            with self.subTest(payload=payload), self.assertRaises(RuntimeError):
                ui_fixture.parse_simctl_listapps(payload)

        with tempfile.TemporaryDirectory() as temp:
            fake_devices = json.dumps({
                "devices": {"runtime-id": [{"udid": "OWNED"}]}
            })
            # Malformed device list must fail reset before claiming absence.
            with patch.object(
                ui_fixture, "simctl",
                return_value=json.dumps({"devices": {"rt": "broken"}}),
            ), patch.object(
                ui_fixture, "run_bounded_command",
                side_effect=AssertionError("reset commands must not run"),
            ):
                with self.assertRaisesRegex(RuntimeError, "not an array"):
                    ui_fixture.reset_disposable_app_state("OWNED", owned_udid="OWNED")

            # listapps timeout must honor simctl timeout; reset list devices too.
            captured = []

            def fake_bounded(command, **kwargs):
                captured.append((command[2], kwargs.get("timeout")))
                return ui_fixture.CommandResult(
                    0, "{}", False, 0.01, None
                )

            def fake_simctl(*args, **kwargs):
                captured.append((args[:2], kwargs.get("timeout")))
                return fake_devices

            with patch.object(ui_fixture, "simctl", side_effect=fake_simctl), patch.object(
                ui_fixture, "run_bounded_command", side_effect=fake_bounded
            ):
                ui_fixture.reset_disposable_app_state(
                    "OWNED", owned_udid="OWNED", simctl_timeout=2.5
                )
            self.assertIn((("list", "devices"), 2.5), captured)
            self.assertIn(("listapps", 2.5), captured)
            self.assertIn(("bootstatus", 2.5), captured)

    def test_delete_report_rejects_malformed_device_structures(self):
        with patch.object(
            ui_fixture,
            "run_bounded_command",
            return_value=ui_fixture.CommandResult(0, "", False, 0.01, None),
        ):
            for payload in (
                json.dumps({"devices": {"rt": "bad"}}),
                json.dumps({"devices": {"rt": [{"name": "x"}]}}),
                "not-json",
            ):
                with self.subTest(payload=payload), patch.object(
                    ui_fixture, "simctl", return_value=payload
                ):
                    report = ui_fixture.delete_owned_simulator_report(
                        "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
                    )
                    self.assertFalse(report["deleted"])
                    self.assertIn("could not verify simulator deletion", report["error"])

    def test_create_commit_before_cancel_reconciles_unique_name_without_foreign_delete(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            runtime = FakeUiRuntime()
            original_simctl = runtime.fake_simctl
            backing = [{"udid": "FOREIGN-SIM", "name": "Foreign Device", "state": "Booted"}]
            created_names = []

            def committing_simctl(*args, **kwargs):
                runtime.simctl_calls.append((list(args), dict(kwargs)))
                if args[:2] == ("list", "runtimes"):
                    return original_simctl(*args, **kwargs)
                if args[:1] == ("create",):
                    created_names.append(args[1])
                    udid = "COMMITTED-SIM-1"
                    backing.append({"udid": udid, "name": args[1], "state": "Shutdown"})
                    runtime.simulators.append(udid)
                    if kwargs.get("cancel_event") is not None:
                        kwargs["cancel_event"].set()
                    raise ui_fixture.RunCancelled(
                        "simctl create cancelled before stdout"
                    )
                if args[:2] == ("list", "devices"):
                    deleted = {call[-1] for call in runtime.delete_calls}
                    active = [
                        device for device in backing
                        if device["udid"] not in deleted
                    ]
                    return json.dumps({"devices": {"runtime-id": active}})
                raise AssertionError(f"unexpected simctl call: {args}")

            runtime.fake_simctl = committing_simctl
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID="run-create-commit",
            )
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cancelled"):
                    ui_fixture.run()
            self.assertEqual(len(created_names), 1)
            self.assertIn("lane 1 g1", created_names[0])
            self.assertTrue(created_names[0].startswith("Mariner UI "))
            self.assertEqual(
                runtime.delete_calls,
                [["xcrun", "simctl", "delete", "COMMITTED-SIM-1"]],
            )
            self.assertNotIn("FOREIGN-SIM", json.dumps(runtime.delete_calls))
            receipt = json.loads(
                (receipt_dir / "run-create-commit.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], [])
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")

            # Ambiguous reconciliation must fail closed and delete nothing.
            runtime = FakeUiRuntime()
            original_simctl = runtime.fake_simctl

            def ambiguous_simctl(*args, **kwargs):
                runtime.simctl_calls.append((list(args), dict(kwargs)))
                if args[:2] == ("list", "runtimes"):
                    return original_simctl(*args, **kwargs)
                if args[:1] == ("create",):
                    name = args[1]
                    return_name = name
                    runtime.simulators.extend(["AMBIGUOUS-1", "AMBIGUOUS-2"])
                    backing_ambiguous = [
                        {"udid": "AMBIGUOUS-1", "name": return_name},
                        {"udid": "AMBIGUOUS-2", "name": return_name},
                    ]
                    ambiguous_simctl.devices = backing_ambiguous
                    if kwargs.get("cancel_event") is not None:
                        kwargs["cancel_event"].set()
                    raise ui_fixture.RunCancelled("cancelled before stdout")
                if args[:2] == ("list", "devices"):
                    return json.dumps({
                        "devices": {"runtime-id": getattr(ambiguous_simctl, "devices", [])}
                    })
                raise AssertionError(args)

            runtime.fake_simctl = ambiguous_simctl
            env["MARINER_VERIFY_RUN_ID"] = "run-create-ambiguous"
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cleanup failed"):
                    ui_fixture.run()
            self.assertEqual(runtime.delete_calls, [])
            receipt = json.loads(
                (receipt_dir / "run-create-ambiguous.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])
            self.assertTrue(
                any("ambiguous simulator reconciliation" in item for item in receipt["unresolved_simulators"])
            )

    def test_timeout_retires_owned_device_and_uses_fresh_device_for_remaining_journeys(self):
        selected = list(JOURNEYS[:2])
        calls = {"count": 0}

        def factory(context):
            calls["count"] += 1
            if calls["count"] == 1:
                return ui_fixture.CommandResult(
                    1, "", True, 0.1, "UI journey timed out after 0.1s"
                )
            return FakeUiRuntime.default_result(context)

        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_VERIFY_RUN_ID="run-timeout-retire",
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            self.assertEqual(len(runtime.simulators), 2)
            first_udid, second_udid = runtime.simulators
            self.assertNotEqual(first_udid, second_udid)
            self.assertEqual(len(runtime.invocations), 2)
            self.assertEqual(runtime.invocations[0]["journey"], selected[0])
            self.assertEqual(runtime.invocations[0]["udid"], first_udid)
            self.assertEqual(runtime.invocations[1]["journey"], selected[1])
            self.assertEqual(runtime.invocations[1]["udid"], second_udid)
            self.assertEqual(
                runtime.invocations[1]["env"]["TEST_RUNNER_MARINER_FIXTURE_DEVICE"],
                second_udid,
            )
            self.assertEqual(
                runtime.reset_calls,
                [(first_udid, first_udid), (second_udid, second_udid)],
            )
            self.assertEqual(
                runtime.delete_calls,
                [
                    ["xcrun", "simctl", "delete", first_udid],
                    ["xcrun", "simctl", "delete", second_udid],
                ],
            )
            create_names = [
                call[0][1]
                for call in runtime.simctl_calls
                if call[0][:1] == ["create"]
            ]
            self.assertEqual(len(create_names), 2)
            self.assertIn("lane 1 g1", create_names[0])
            self.assertIn("lane 1 g2", create_names[1])
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            statuses = {
                record["journey"]: record["status"]
                for record in evidence["journeys"]
            }
            self.assertEqual(
                statuses,
                {selected[0]: "timed_out", selected[1]: "passed"},
            )
            receipt = json.loads(
                (receipt_dir / "run-timeout-retire.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], [])

    def test_timeout_retirement_failure_does_not_reuse_or_retry(self):
        selected = list(JOURNEYS[:2])

        def factory(context):
            return ui_fixture.CommandResult(
                1, "", True, 0.1, "UI journey timed out after 0.1s"
            )

        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_VERIFY_RUN_ID="run-retire-fail",
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            runtime.fail_deletes = True
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cleanup failed|UI journeys failed"):
                    ui_fixture.run()
            self.assertEqual(len(runtime.invocations), 1)
            self.assertEqual(len(runtime.simulators), 1)
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            records = {record["journey"]: record for record in evidence["journeys"]}
            self.assertEqual(set(records), set(selected))
            self.assertEqual(records[selected[0]]["status"], "timed_out")
            self.assertEqual(records[selected[1]]["status"], "failed")
            self.assertIn("timed-out simulator retirement failed", records[selected[1]]["problem"])
            receipt = json.loads(
                (receipt_dir / "run-retire-fail.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])
            self.assertIn("OWNED-SIM-1", receipt["unresolved_simulators"])

    def test_fixture_servers_stop_and_drain_before_verify_and_evidence(self):
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
            )
            runtime = FakeUiRuntime()
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            fixture = runtime.fixtures[0]
            self.assertTrue(fixture.shutdown_called)
            self.assertTrue(fixture.verify_saw_shutdown)
            self.assertEqual(fixture.verified, fixture.selected)

            # A shutdown failure prevents verify/evidence from being published as passing.
            runtime = FakeUiRuntime()
            runtime.shutdown_error = "handlers still draining"
            env["MARINER_VERIFY_RUN_ID"] = "run-shutdown-fail"
            receipt_dir = Path(temp) / "leases"
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "handlers still draining|cleanup failed"):
                    ui_fixture.run()
            self.assertTrue(runtime.fixtures[0].shutdown_called)
            self.assertIsNone(runtime.fixtures[0].verified)
            self.assertIsNone(runtime.fixtures[0].verify_saw_shutdown)
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertTrue(evidence_files)
            failed = [
                ui_evidence.load_evidence(path)
                for path in evidence_files
                if ui_evidence.load_evidence(path).get("status") != "passed"
            ]
            self.assertTrue(failed)
            receipt = json.loads(
                (receipt_dir / "run-shutdown-fail.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])

    def test_receipt_invalidated_before_validation_and_publish_only_after_cleanup(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            receipt_path = receipt_dir / "run-stale-valid.json"
            receipt_dir.mkdir(parents=True)
            receipt_path.write_text(json.dumps({
                "run_id": "run-stale-valid",
                "cleanup_confirmed": True,
                "unresolved_children": [],
                "unresolved_simulators": [],
            }), encoding="utf-8")
            env = {
                "MARINER_UI_TESTS": JOURNEYS[0],
                "MARINER_UI_JOURNEY_TIMEOUT": "0",
                "MARINER_VERIFY_RUN_ID": "run-stale-valid",
            }
            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.dict(
                os.environ, env, clear=True
            ), patch.object(
                ui_fixture, "simctl", side_effect=AssertionError("must not run")
            ), patch.object(
                ui_fixture.subprocess, "run", side_effect=AssertionError("must not run")
            ), patch.object(
                ui_fixture.subprocess, "Popen", side_effect=AssertionError("must not run")
            ), contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(RuntimeError):
                    ui_fixture.run()
            receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
            self.assertEqual(receipt["run_id"], "run-stale-valid")
            self.assertFalse(receipt["cleanup_confirmed"])

            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.object(
                ui_fixture, "write_run_receipt_atomic",
                side_effect=OSError("receipt disk full"),
            ), patch.dict(os.environ, env, clear=True), patch.object(
                ui_fixture, "simctl", side_effect=AssertionError("must not run")
            ), patch.object(
                ui_fixture.subprocess, "run", side_effect=AssertionError("must not run")
            ), patch.object(
                ui_fixture.subprocess, "Popen", side_effect=AssertionError("must not run")
            ), contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "receipt"):
                    ui_fixture.run()

            # Passing evidence/report are written only after cleanup confirmation,
            # and are not published if cleanup fails.
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID="run-cleanup-order",
            )
            runtime = FakeUiRuntime()
            observed = {}
            original_delete = ui_fixture.delete_owned_simulator_report

            def observing_delete(udid, owned_udid, timeout=None):
                observed["evidence_during_cleanup"] = list(
                    Path(temp, "evidence").glob("**/evidence.json")
                )
                return {
                    "udid": udid,
                    "deleted": False,
                    "error": "simulated delete failure",
                }

            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.object(
                ui_fixture, "delete_owned_simulator_report", side_effect=observing_delete
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cleanup failed"):
                    ui_fixture.run()
            self.assertEqual(observed["evidence_during_cleanup"], [])
            evidence_files = find_evidence_files(os.path.join(temp, "evidence"))
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            receipt = json.loads(
                (receipt_dir / "run-cleanup-order.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])

            # Final receipt write failure fails closed without publishing passing evidence.
            env["MARINER_VERIFY_RUN_ID"] = "run-receipt-final-fail"
            runtime = FakeUiRuntime()
            real_receipt_write = ui_fixture.write_run_receipt_atomic
            receipt_calls = {"count": 0}

            def failing_second_receipt(*args, **kwargs):
                receipt_calls["count"] += 1
                if receipt_calls["count"] == 1:
                    return real_receipt_write(*args, **kwargs)
                raise OSError("final receipt disk full")

            with patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir), patch.object(
                ui_fixture, "write_run_receipt_atomic",
                side_effect=failing_second_receipt,
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "receipt|cleanup failed"):
                    ui_fixture.run()
            latest_evidence = max(
                find_evidence_files(os.path.join(temp, "evidence")),
                key=lambda path: path.stat().st_mtime,
            )
            evidence = ui_evidence.load_evidence(latest_evidence)
            self.assertEqual(evidence["status"], "failed")
            self.assertFalse(evidence["complete"])
            receipt = json.loads(
                (receipt_dir / "run-receipt-final-fail.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])

    def test_simctl_timeout_used_for_list_runtimes_create_and_cleanup(self):
        with tempfile.TemporaryDirectory() as temp:
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_UI_SIMCTL_TIMEOUT="2.5",
            )
            runtime = FakeUiRuntime()
            with patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()
            by_mode = {}
            for args, kwargs in runtime.simctl_calls:
                key = ("create",) if args[:1] == ["create"] else tuple(args[:2])
                by_mode.setdefault(key, []).append(kwargs.get("timeout"))
            self.assertEqual(by_mode[("list", "runtimes")], [2.5])
            self.assertEqual(by_mode[("create",)][0], 2.5)
            self.assertTrue(
                all(
                    value is not None and value <= 2.5
                    for value in by_mode.get(("list", "devices"), [])
                )
            )

    def test_shell_tty_shell_only_signal_reaches_python_and_waits_bounded(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            verify_dir = root / "scripts" / "verify"
            verify_dir.mkdir(parents=True)
            shutil.copy2(ROOT / "scripts/verify/ui-test.sh", verify_dir / "ui-test.sh")
            shutil.copy2(ROOT / "scripts/verify/lib.sh", verify_dir / "lib.sh")
            fake_bin = root / "bin"
            fake_bin.mkdir()
            harness = root / "fake_harness.py"
            harness.write_text(
                "import os, signal, time\n"
                "open(os.environ['FAKE_PY_PIDFILE'], 'w').write(str(os.getpid()))\n"
                "def handler(signum, frame):\n"
                "    open(os.environ['FAKE_PY_MARKER'], 'w').write('got:%d' % signum)\n"
                "    while True:\n"
                "        time.sleep(0.2)\n"
                "signal.signal(signal.SIGTERM, handler)\n"
                "open(os.environ['FAKE_PY_STARTED'], 'w').write('started')\n"
                "time.sleep(30)\n",
                encoding="utf-8",
            )
            python_wrapper = fake_bin / "python3"
            python_wrapper.write_text(
                "#!/bin/sh\n"
                "for arg in \"$@\"; do\n"
                "  [ \"$arg\" = \"--clear-canonical-partition-report\" ] && exit 0\n"
                "done\n"
                f"exec {sys.executable!r} {str(harness)!r}\n",
                encoding="utf-8",
            )
            python_wrapper.chmod(0o755)
            xcodebuild = fake_bin / "xcodebuild"
            xcodebuild.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            xcodebuild.chmod(0o755)
            pidfile = root / "python.pid"
            marker = root / "python.marker"
            started = root / "python.started"
            env = clean_environment(
                PATH=f"{fake_bin}:{os.environ.get('PATH', '/usr/bin:/bin')}",
                FAKE_PY_PIDFILE=str(pidfile),
                FAKE_PY_MARKER=str(marker),
                FAKE_PY_STARTED=str(started),
                MARINER_UI_SHELL_CLEANUP_GRACE="1",
            )
            master_fd, slave_fd = pty.openpty()
            drained = []

            def drain():
                while True:
                    try:
                        data = os.read(master_fd, 4096)
                    except OSError:
                        break
                    if not data:
                        break
                    drained.append(data)

            reader = threading.Thread(target=drain, daemon=True)
            reader.start()
            process = subprocess.Popen(
                ["bash", str(verify_dir / "ui-test.sh")],
                cwd=root,
                env=env,
                stdin=slave_fd,
                stdout=slave_fd,
                stderr=slave_fd,
                start_new_session=True,
            )
            os.close(slave_fd)
            try:
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline:
                    if started.exists() and pidfile.exists():
                        break
                    time.sleep(0.02)
                self.assertTrue(started.exists(), "fake python did not start")
                python_pid = int(pidfile.read_text(encoding="utf-8"))
                # Send the signal only to the shell process, not its process group.
                signaled = time.monotonic()
                os.kill(process.pid, signal.SIGTERM)
                deadline = time.monotonic() + 1.0
                while time.monotonic() < deadline and not marker.exists():
                    time.sleep(0.02)
                self.assertTrue(marker.exists(), "shell did not forward signal to python")
                self.assertIn("got:15", marker.read_text(encoding="utf-8"))
                process.wait(timeout=5.0)
                elapsed = time.monotonic() - signaled
                self.assertNotEqual(process.returncode, 0)
                self.assertGreaterEqual(elapsed, 0.4)
                self.assertLess(elapsed, 3.5)
                self.assertTrue(wait_until_not_alive(python_pid))
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=5)
                try:
                    os.close(master_fd)
                except OSError:
                    pass
                reader.join(timeout=1.0)



    def test_shell_tty_hup_and_int_shell_only_signals_reach_python(self):
        for sig in (signal.SIGHUP, signal.SIGINT):
            with self.subTest(sig=sig), tempfile.TemporaryDirectory() as temp:
                root = Path(temp).resolve()
                verify_dir = root / "scripts" / "verify"
                verify_dir.mkdir(parents=True)
                shutil.copy2(ROOT / "scripts/verify/ui-test.sh", verify_dir / "ui-test.sh")
                shutil.copy2(ROOT / "scripts/verify/lib.sh", verify_dir / "lib.sh")
                fake_bin = root / "bin"
                fake_bin.mkdir()
                harness = root / "fake_harness.py"
                harness.write_text(
                    "import os, signal, sys, time\n"
                    "open(os.environ['FAKE_PY_PIDFILE'], 'w').write(str(os.getpid()))\n"
                    "def handler(signum, frame):\n"
                    "    open(os.environ['FAKE_PY_MARKER'], 'w').write('got:%d' % signum)\n"
                    "    sys.exit(143)\n"
                    "for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):\n"
                    "    signal.signal(sig, handler)\n"
                    "open(os.environ['FAKE_PY_STARTED'], 'w').write('started')\n"
                    "time.sleep(30)\n",
                    encoding="utf-8",
                )
                python_wrapper = fake_bin / "python3"
                python_wrapper.write_text(
                    "#!/bin/sh\n"
                    "for arg in \"$@\"; do\n"
                    "  [ \"$arg\" = \"--clear-canonical-partition-report\" ] && exit 0\n"
                    "done\n"
                    f"exec {sys.executable!r} {str(harness)!r}\n",
                    encoding="utf-8",
                )
                python_wrapper.chmod(0o755)
                xcodebuild = fake_bin / "xcodebuild"
                xcodebuild.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                xcodebuild.chmod(0o755)
                pidfile = root / "python.pid"
                marker = root / "python.marker"
                started = root / "python.started"
                env = clean_environment(
                    PATH=f"{fake_bin}:{os.environ.get('PATH', '/usr/bin:/bin')}",
                    FAKE_PY_PIDFILE=str(pidfile),
                    FAKE_PY_MARKER=str(marker),
                    FAKE_PY_STARTED=str(started),
                    MARINER_UI_SHELL_CLEANUP_GRACE="2",
                )
                master_fd, slave_fd = pty.openpty()
                drained = []

                def drain():
                    while True:
                        try:
                            data = os.read(master_fd, 4096)
                        except OSError:
                            break
                        if not data:
                            break
                        drained.append(data)

                reader = threading.Thread(target=drain, daemon=True)
                reader.start()
                process = subprocess.Popen(
                    ["bash", str(verify_dir / "ui-test.sh")],
                    cwd=root,
                    env=env,
                    stdin=slave_fd,
                    stdout=slave_fd,
                    stderr=slave_fd,
                    start_new_session=True,
                )
                os.close(slave_fd)
                try:
                    deadline = time.monotonic() + 5.0
                    while time.monotonic() < deadline:
                        if started.exists() and pidfile.exists():
                            break
                        time.sleep(0.02)
                    self.assertTrue(started.exists())
                    python_pid = int(pidfile.read_text(encoding="utf-8"))
                    os.kill(process.pid, sig)
                    process.wait(timeout=5.0)
                    self.assertNotEqual(process.returncode, 0)
                    self.assertTrue(marker.exists())
                    expected_number = 1 if sig == signal.SIGHUP else 2
                    self.assertIn(
                        f"got:{expected_number}",
                        marker.read_text(encoding="utf-8"),
                    )
                    self.assertTrue(wait_until_not_alive(python_pid))
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait(timeout=5)
                    try:
                        os.close(master_fd)
                    except OSError:
                        pass
                    reader.join(timeout=1.0)


class DeadlineCancellationRegressionTests(unittest.TestCase):
    def _write_manifest(self, temp):
        path = Path(temp) / "ui_partitions.json"
        path.write_text(
            json.dumps({
                "schema": 1,
                "partitions": [
                    {"id": "ui-01", "journeys": list(JOURNEYS[:4])},
                    {"id": "ui-02", "journeys": list(JOURNEYS[4:])},
                ],
            }),
            encoding="utf-8",
        )
        return path

    def _partition_env(self, temp, run_id, manifest_path):
        canonical = (
            Path(temp).resolve()
            / ".build"
            / "ci-evidence"
            / "ui-01"
            / "ui_partition_report.json"
        )
        env = temp_ui_environment(
            temp,
            GITHUB_ACTIONS="true",
            MARINER_UI_PARTITION="ui-01",
            MARINER_UI_PARTITION_REPORT=str(canonical),
            MARINER_UI_PARTITIONS_FILE=str(manifest_path),
            MARINER_UI_LANES="2",
            MARINER_VERIFY_RUN_ID=run_id,
            MARINER_UI_CLEANUP_GRACE="1.0",
        )
        return env, canonical

    def _kill_if_alive(self, pid):
        try:
            os.kill(pid, 0)
        except (ProcessLookupError, PermissionError):
            return
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass

    def _cancel_after_pidfile(
        self, pidfile, cancel, *, delay=0.05, min_lines=1
    ):
        seen = threading.Event()
        stop = threading.Event()

        def watch():
            deadline = time.monotonic() + 5.0
            while not stop.is_set() and time.monotonic() < deadline:
                try:
                    text = Path(pidfile).read_text(encoding="utf-8")
                except OSError:
                    text = ""
                if len(text.strip().splitlines()) >= min_lines:
                    seen.set()
                    time.sleep(delay)
                    cancel.set()
                    return
                time.sleep(0.01)

        thread = threading.Thread(target=watch, daemon=True)
        thread.start()

        def cleanup():
            stop.set()
            thread.join(timeout=1.0)
            try:
                pid = int(Path(pidfile).read_text(encoding="utf-8").strip())
            except (OSError, ValueError):
                return
            self._kill_if_alive(pid)

        return seen, cleanup

    def test_long_validation_does_not_consume_cleanup_grace(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            receipt_name = "run-long-validation"
            receipt_path = receipt_dir / f"{receipt_name}.json"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID=receipt_name,
                MARINER_UI_CLEANUP_GRACE="0.25",
            )
            runtime = FakeUiRuntime()
            observed = {}

            def slow_validator(
                bundle_path,
                expected_journeys,
                *,
                timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                cancel_event=None,
                command_runner=None,
            ):
                observed["deleted_before_validation"] = list(
                    runtime.delete_calls
                )
                observed["receipt_during_validation"] = json.loads(
                    receipt_path.read_text(encoding="utf-8")
                )
                time.sleep(0.5)
                return fake_xcresult_validation(
                    bundle_path,
                    expected_journeys,
                    timeout=timeout,
                    cancel_event=cancel_event,
                    command_runner=command_runner,
                )

            with patch.object(
                ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
            ), patch.dict(os.environ, env, clear=True), runtime, patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=slow_validator,
            ), contextlib.redirect_stdout(io.StringIO()):
                ui_fixture.run()

            self.assertEqual(
                observed["deleted_before_validation"],
                [["xcrun", "simctl", "delete", "OWNED-SIM-1"]],
            )
            self.assertTrue(
                observed["receipt_during_validation"]["cleanup_confirmed"]
            )
            receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
            self.assertTrue(receipt["cleanup_confirmed"])
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "passed")
            self.assertTrue(evidence["complete"])
            self.assertGreaterEqual(
                evidence["timing"]["evidence_validation_seconds"], 0.45
            )

    def test_cancellation_during_validation_no_pass_and_clean_receipt(self):
        for mode in ("returned", "raised"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as temp:
                receipt_dir = Path(temp) / "leases"
                run_id = f"run-validation-cancel-{mode}"
                env = temp_ui_environment(
                    temp,
                    MARINER_UI_LANES="1",
                    MARINER_UI_TESTS=JOURNEYS[0],
                    MARINER_VERIFY_RUN_ID=run_id,
                )
                runtime = FakeUiRuntime()
                cancel = threading.Event()

                def cancelling_validator(
                    bundle_path,
                    expected_journeys,
                    *,
                    timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                    cancel_event=None,
                    command_runner=None,
                ):
                    if cancel_event is not None:
                        cancel_event.set()
                    else:
                        cancel.set()
                    if mode == "raised":
                        raise ui_evidence.XcresultCancelled(
                            "stalled xcresulttool cancelled"
                        )
                    return fake_xcresult_validation(
                        bundle_path,
                        expected_journeys,
                        timeout=timeout,
                        cancel_event=cancel_event,
                        command_runner=command_runner,
                    )

                with patch.object(
                    ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
                ), patch.dict(os.environ, env, clear=True), runtime, patch.object(
                    ui_evidence,
                    "validate_xcresult_bundle",
                    side_effect=cancelling_validator,
                ), contextlib.redirect_stdout(io.StringIO()):
                    with self.assertRaisesRegex(RuntimeError, "cancelled"):
                        ui_fixture.run(cancel_event=cancel)
                receipt = json.loads(
                    (receipt_dir / f"{run_id}.json").read_text(
                        encoding="utf-8"
                    )
                )
                self.assertTrue(receipt["cleanup_confirmed"])
                self.assertEqual(receipt["unresolved_children"], [])
                self.assertEqual(receipt["unresolved_simulators"], [])
                evidence_files = find_evidence_files(
                    os.path.join(temp, "evidence")
                )
                self.assertEqual(len(evidence_files), 1)
                evidence = ui_evidence.load_evidence(evidence_files[0])
                self.assertEqual(evidence["status"], "cancelled")
                self.assertFalse(evidence["complete"])
                self.assertTrue(
                    any("cancelled" in item for item in evidence["failures"])
                )

    def test_cancellation_during_publication_revokes_evidence_and_report(self):
        for trigger in (
            "evidence_write",
            "partition_report",
            "timing_history",
            "after_publication_print",
        ):
            with self.subTest(trigger=trigger), tempfile.TemporaryDirectory() as temp:
                manifest_path = self._write_manifest(temp)
                run_id = f"run-publish-cancel-{trigger}"
                env, report_path = self._partition_env(
                    temp, run_id, manifest_path
                )
                receipt_dir = Path(temp) / "leases"
                runtime = FakeUiRuntime()
                cancel = threading.Event()
                observed = {"report_attempted": False}

                contexts = [
                    patch.object(ui_fixture, "RECEIPT_DIRECTORY", receipt_dir),
                    patch.dict(os.environ, env, clear=True),
                    runtime,
                    contextlib.redirect_stdout(io.StringIO()),
                    contextlib.redirect_stderr(io.StringIO()),
                    working_directory(temp),
                ]
                if trigger == "evidence_write":
                    real_write = ui_evidence.write_evidence

                    def write_and_cancel(path, evidence):
                        real_write(path, evidence)
                        if evidence.get("status") == "passed":
                            cancel.set()

                    contexts.append(
                        patch.object(
                            ui_evidence,
                            "write_evidence",
                            side_effect=write_and_cancel,
                        )
                    )
                elif trigger == "partition_report":
                    real_report = ui_partition.write_partition_report

                    def report_and_cancel(*args, **kwargs):
                        observed["report_attempted"] = True
                        real_report(*args, **kwargs)
                        observed["report_existed"] = report_path.exists()
                        cancel.set()

                    contexts.append(
                        patch.object(
                            ui_partition,
                            "write_partition_report",
                            side_effect=report_and_cancel,
                        )
                    )
                elif trigger == "timing_history":
                    canary = Path(temp) / "history-called"
                    real_history = ui_scheduler.write_history

                    def history_and_cancel(path, *args, **kwargs):
                        observed["report_attempted"] = True
                        observed["report_existed"] = report_path.exists()
                        canary.write_text("called", encoding="utf-8")
                        cancel.set()
                        return real_history(path, *args, **kwargs)

                    contexts.append(
                        patch.object(
                            ui_scheduler,
                            "write_history",
                            side_effect=history_and_cancel,
                        )
                    )
                else:
                    real_display = ui_fixture._display_path

                    def display_and_cancel(path):
                        if (
                            Path(path).name == "evidence.json"
                            and not cancel.is_set()
                        ):
                            observed["report_attempted"] = True
                            observed["report_existed"] = report_path.exists()
                            cancel.set()
                        return real_display(path)

                    contexts.append(
                        patch.object(
                            ui_fixture,
                            "_display_path",
                            side_effect=display_and_cancel,
                        )
                    )

                with contextlib.ExitStack() as stack:
                    for context in contexts:
                        stack.enter_context(context)
                    with self.assertRaisesRegex(RuntimeError, "cancelled"):
                        ui_fixture.run(cancel_event=cancel)

                self.assertTrue(runtime.delete_calls)
                self.assertFalse(report_path.exists())
                receipt = json.loads(
                    (receipt_dir / f"{run_id}.json").read_text(
                        encoding="utf-8"
                    )
                )
                self.assertTrue(receipt["cleanup_confirmed"])
                evidence_files = find_evidence_files(
                    os.path.join(temp, "evidence")
                )
                self.assertEqual(len(evidence_files), 1)
                evidence = ui_evidence.load_evidence(evidence_files[0])
                self.assertEqual(evidence["status"], "cancelled")
                self.assertFalse(evidence["complete"])
                self.assertTrue(
                    any("cancelled" in item for item in evidence["failures"])
                )
                if trigger == "evidence_write":
                    self.assertFalse(observed["report_attempted"])
                else:
                    self.assertTrue(observed["report_attempted"])
                    self.assertTrue(
                        observed.get("report_existed", False),
                        f"{trigger}: publication was not reached before cancellation",
                    )

    def test_cancellation_during_teardown_still_cleans_with_true_receipt(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            run_id = "run-teardown-cancel"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID=run_id,
            )
            runtime = FakeUiRuntime()
            cancel = threading.Event()
            real_delete = ui_fixture.delete_owned_simulator_report

            def cancelling_delete(udid, owned_udid, timeout=None):
                cancel.set()
                time.sleep(0.05)
                return real_delete(
                    udid, owned_udid, timeout=timeout
                )

            stdout = io.StringIO()
            with patch.object(
                ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
            ), patch.object(
                ui_fixture,
                "delete_owned_simulator_report",
                side_effect=cancelling_delete,
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(stdout):
                with self.assertRaisesRegex(RuntimeError, "cancelled"):
                    ui_fixture.run(cancel_event=cancel)
            self.assertEqual(
                runtime.delete_calls,
                [["xcrun", "simctl", "delete", "OWNED-SIM-1"]],
            )
            self.assertIn("Deleted owned disposable simulator", stdout.getvalue())
            receipt = json.loads(
                (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")
            self.assertFalse(evidence["complete"])

    def test_stalled_xcresulttool_cancels_and_cleans_owned_process(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            run_id = "run-stalled-xcresult"
            pidfile = Path(temp) / "xcresult.pid"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID=run_id,
                MARINER_UI_CLEANUP_GRACE="1.5",
            )
            env["PIDFILE"] = str(pidfile)
            runtime = FakeUiRuntime()
            cancel = threading.Event()
            real_bounded = ui_fixture.run_bounded_command

            seen = threading.Event()
            cleanup_watch = {"cleanup": None}

            def stalled_validator(
                bundle_path,
                expected_journeys,
                *,
                timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                cancel_event=None,
                command_runner=None,
            ):
                target_cancel = cancel_event or cancel
                observed, cleanup = self._cancel_after_pidfile(
                    pidfile, target_cancel
                )
                cleanup_watch["cleanup"] = cleanup
                cleanup_watch["seen"] = observed
                try:
                    with patch.object(
                        ui_fixture, "run_bounded_command", real_bounded
                    ):
                        command_runner(
                            [
                                "bash",
                                "-c",
                                'echo $$ > "$PIDFILE"; sleep 30',
                            ],
                            5.0,
                            "stalled xcresulttool",
                        )
                finally:
                    cleanup()
                return fake_xcresult_validation(
                    bundle_path,
                    expected_journeys,
                    timeout=timeout,
                    cancel_event=cancel_event,
                    command_runner=command_runner,
                )

            started = time.monotonic()
            with patch.object(
                ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
            ), patch.dict(os.environ, env, clear=True), runtime, patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=stalled_validator,
            ), contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "cancelled"):
                    ui_fixture.run(cancel_event=cancel)
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 3.0)
            self.assertTrue(cleanup_watch["seen"].is_set())
            pid = int(pidfile.read_text(encoding="utf-8").strip())
            self.addCleanup(self._kill_if_alive, pid)
            self.assertTrue(wait_until_not_alive(pid))
            receipt = json.loads(
                (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertTrue(runtime.delete_calls)
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")

    def test_stalled_plutil_cancels_without_waiting_for_timeout(self):
        with tempfile.TemporaryDirectory() as temp:
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            pidfile = Path(temp) / "plutil.pid"
            plutil = bin_dir / "plutil"
            plutil.write_text(
                '#!/bin/bash\n'
                'echo $$ > "$PIDFILE"\n'
                'sleep 30\n',
                encoding="utf-8",
            )
            plutil.chmod(0o755)
            cancel = threading.Event()
            env = os.environ.copy()
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            env["PIDFILE"] = str(pidfile)
            seen, cleanup_watch = self._cancel_after_pidfile(
                pidfile, cancel
            )
            self.addCleanup(cleanup_watch)
            started = time.monotonic()
            try:
                with patch.dict(os.environ, env, clear=True):
                    with self.assertRaises(ui_fixture.RunCancelled):
                        ui_fixture.parse_simctl_listapps(
                            "{'com.apple'=1;}",
                            timeout=5,
                            cancel_event=cancel,
                            terminate_grace=0.2,
                        )
            finally:
                cleanup_watch()
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 3.0)
            self.assertTrue(seen.is_set())
            pid = int(pidfile.read_text(encoding="utf-8").strip())
            self.addCleanup(self._kill_if_alive, pid)
            self.assertTrue(wait_until_not_alive(pid))

    def test_stalled_simulator_retirement_is_owned_and_cancellable(self):
        with tempfile.TemporaryDirectory() as temp:
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            pidfile = Path(temp) / "xcrun.pid"
            argsfile = Path(temp) / "xcrun.args"
            xcrun = bin_dir / "xcrun"
            xcrun.write_text(
                '#!/bin/bash\n'
                'echo $$ > "$PIDFILE"\n'
                'printf "%s\\n" "$*" >> "$ARGSFILE"\n'
                'if [ "$1" = "simctl" ] && [ "$2" = "delete" ]; then\n'
                '  sleep 30\n'
                'fi\n'
                'exit 0\n',
                encoding="utf-8",
            )
            xcrun.chmod(0o755)
            cancel = threading.Event()
            registry = ui_fixture.ActiveChildren()
            env = os.environ.copy()
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            env["PIDFILE"] = str(pidfile)
            env["ARGSFILE"] = str(argsfile)
            seen, cleanup_watch = self._cancel_after_pidfile(
                pidfile, cancel
            )
            self.addCleanup(cleanup_watch)
            started = time.monotonic()
            try:
                with patch.dict(os.environ, env, clear=True):
                    with self.assertRaises(ui_fixture.RunCancelled):
                        ui_fixture.delete_owned_simulator_report(
                            "OWNED-SIM",
                            owned_udid="OWNED-SIM",
                            timeout=5,
                            cancel_event=cancel,
                            process_registry=registry,
                            terminate_grace=0.2,
                        )
            finally:
                cleanup_watch()
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 3.0)
            self.assertTrue(seen.is_set())
            pid = int(pidfile.read_text(encoding="utf-8").strip())
            self.addCleanup(self._kill_if_alive, pid)
            self.assertTrue(wait_until_not_alive(pid))
            self.assertIn(
                "simctl delete OWNED-SIM",
                argsfile.read_text(encoding="utf-8"),
            )
            self.assertEqual(registry.snapshot(), [])

    def test_timeout_retirement_cancellation_still_cleans_owned_simulator(self):
        selected = list(JOURNEYS[:2])
        calls = {"count": 0}

        def factory(context):
            calls["count"] += 1
            return ui_fixture.CommandResult(
                1, "", True, 0.05, "UI journey timed out after 0.05s"
            )

        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            run_id = "run-retirement-cancel"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_VERIFY_RUN_ID=run_id,
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            retirement_calls = []
            fake_bounded = runtime.fake_bounded

            def bounded(command, **kwargs):
                command = list(command)
                if (
                    command[:3] == ["xcrun", "simctl", "delete"]
                    and kwargs.get("cancel_event") is not None
                ):
                    retirement_calls.append(command)
                    kwargs["cancel_event"].set()
                    return ui_fixture.CommandResult(
                        1,
                        "",
                        False,
                        0.01,
                        "Simulator delete was cancelled",
                        cancelled=True,
                    )
                return fake_bounded(command, **kwargs)

            with patch.object(
                ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
            ), patch.dict(os.environ, env, clear=True), runtime, patch.object(
                ui_fixture, "run_bounded_command", side_effect=bounded
            ), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            self.assertEqual(calls["count"], 1)
            self.assertEqual(len(runtime.invocations), 1)
            self.assertEqual(len(retirement_calls), 1)
            self.assertIn(
                ["xcrun", "simctl", "delete", "OWNED-SIM-1"],
                runtime.delete_calls,
            )
            receipt = json.loads(
                (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], [])
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")
            statuses = {
                record["journey"]: record["status"]
                for record in evidence["journeys"]
            }
            self.assertEqual(statuses[selected[0]], "timed_out")
            self.assertEqual(statuses[selected[1]], "cancelled")

    def test_stalled_create_reconciliation_is_bounded_and_cancelled(self):
        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            run_id = "run-reconcile-stall"
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            pidfile = Path(temp) / "reconcile.pid"
            argsfile = Path(temp) / "xcrun.args"
            xcrun = bin_dir / "xcrun"
            xcrun.write_text(
                '#!/bin/bash\n'
                'printf "%s\\n" "$*" >> "$ARGSFILE"\n'
                'if [ "$1" = "simctl" ] && [ "$2" = "list" ] && [ "$3" = "runtimes" ]; then\n'
                '  printf \'%s\\n\' \'{"runtimes":[{"name":"iOS 27.3","version":"27.3","identifier":"runtime-id","isAvailable":true,"supportedDeviceTypes":[{"name":"iPhone 18 Pro","productFamily":"iPhone","identifier":"phone-id"}]}]}\'\n'
                '  exit 0\n'
                'fi\n'
                'if [ "$1" = "simctl" ] && [ "$2" = "create" ]; then\n'
                '  echo "create failed" >&2\n'
                '  exit 1\n'
                'fi\n'
                'if [ "$1" = "simctl" ] && [ "$2" = "list" ] && [ "$3" = "devices" ]; then\n'
                '  echo $$ > "$PIDFILE"\n'
                '  sleep 30\n'
                '  exit 0\n'
                'fi\n'
                'echo "unexpected xcrun args: $*" >&2\n'
                'exit 64\n',
                encoding="utf-8",
            )
            xcrun.chmod(0o755)
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=JOURNEYS[0],
                MARINER_VERIFY_RUN_ID=run_id,
                MARINER_UI_CLEANUP_GRACE="3.0",
                MARINER_UI_SIMCTL_TIMEOUT="5",
            )
            env["PATH"] = f"{bin_dir}:{os.environ.get('PATH', '')}"
            env["PIDFILE"] = str(pidfile)
            env["ARGSFILE"] = str(argsfile)
            cancel = threading.Event()
            stop_watch = threading.Event()

            def watch_for_reconciliation():
                deadline = time.monotonic() + 5.0
                while (
                    not stop_watch.is_set() and time.monotonic() < deadline
                ):
                    try:
                        contents = argsfile.read_text(encoding="utf-8")
                    except OSError:
                        contents = ""
                    try:
                        pid_contents = pidfile.read_text(encoding="utf-8")
                    except OSError:
                        pid_contents = ""
                    if (
                        "simctl list devices -j" in contents
                        and pid_contents.strip()
                    ):
                        time.sleep(0.05)
                        cancel.set()
                        return
                    time.sleep(0.02)

            watcher = threading.Thread(
                target=watch_for_reconciliation, daemon=True
            )
            watcher.start()
            started = time.monotonic()
            try:
                with patch.object(
                    ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
                ), patch.dict(os.environ, env, clear=True), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaisesRegex(RuntimeError, "cleanup failed|create"):
                        ui_fixture.run(cancel_event=cancel)
            finally:
                stop_watch.set()
                watcher.join(timeout=1.0)
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 3.0)
            pid = int(pidfile.read_text(encoding="utf-8").strip())
            self.addCleanup(self._kill_if_alive, pid)
            self.assertTrue(wait_until_not_alive(pid))
            args = argsfile.read_text(encoding="utf-8")
            self.assertIn("simctl create", args)
            self.assertIn("simctl list devices -j", args)
            receipt = json.loads(
                (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
            )
            self.assertFalse(receipt["cleanup_confirmed"])
            self.assertTrue(
                any(
                    "unreconciled simulator create" in item
                    for item in receipt["unresolved_simulators"]
                )
            )
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertTrue(evidence_files)
            evidence = ui_evidence.load_evidence(evidence_files[-1])
            self.assertEqual(evidence["status"], "cancelled")
            self.assertFalse(evidence["complete"])


    def test_stalled_xcresult_helper_kills_owned_process_group(self):
        with tempfile.TemporaryDirectory() as temp:
            pidfile = Path(temp) / "xcresult.pid"
            cancel = threading.Event()
            seen, cleanup_watch = self._cancel_after_pidfile(
                pidfile, cancel, min_lines=2
            )
            self.addCleanup(cleanup_watch)
            env = os.environ.copy()
            env["PIDFILE"] = str(pidfile)
            started = time.monotonic()
            try:
                with patch.dict(os.environ, env, clear=True):
                    with self.assertRaisesRegex(
                        ui_evidence.XcresultCancelled, "cancelled"
                    ):
                        ui_evidence._run_cancellable_tool(
                            [
                                "bash",
                                "-c",
                                'echo $$ > "$PIDFILE"; '
                                'sleep 30 & echo $! >> "$PIDFILE"; sleep 30',
                            ],
                            5.0,
                            "stalled xcresulttool",
                            cancel,
                        )
            finally:
                cleanup_watch()
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 3.0)
            self.assertTrue(seen.is_set())
            pids = [
                int(line)
                for line in pidfile.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
            self.assertEqual(len(pids), 2)
            for pid in pids:
                self.addCleanup(self._kill_if_alive, pid)
                self.assertTrue(wait_until_not_alive(pid))

    def test_xcresult_validation_propagates_pre_and_mid_cancellation(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp) / "bundle.xcresult"
            bundle.mkdir()
            (bundle / "Info.plist").write_text("bundle", encoding="utf-8")
            cancel = threading.Event()
            cancel.set()
            with patch.object(
                ui_evidence.subprocess,
                "Popen",
                side_effect=AssertionError("Popen must not run when cancelled"),
            ), patch.object(
                ui_evidence.subprocess,
                "run",
                side_effect=AssertionError("run must not run when cancelled"),
            ):
                with self.assertRaises(ui_evidence.XcresultCancelled):
                    ui_evidence.validate_xcresult_bundle(
                        bundle,
                        ["testExample"],
                        timeout=5.0,
                        cancel_event=cancel,
                    )

            completed = subprocess.CompletedProcess(
                ["xcrun", "xcresulttool"], 0, stdout="{}", stderr=""
            )
            completed.cancelled = True
            with self.assertRaises(ui_evidence.XcresultCancelled):
                ui_evidence.validate_xcresult_bundle(
                    bundle,
                    ["testExample"],
                    timeout=5.0,
                    command_runner=lambda command, timeout, label: completed,
                )

            manifest = ui_fixture.current_manifest(list(JOURNEYS))
            selected = list(JOURNEYS[:2])
            evidence = make_synthetic_evidence(
                selected, width=1, root=temp
            )
            cancel_mid = threading.Event()
            seen = []

            def validator(
                bundle_path,
                expected_journeys,
                *,
                timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                cancel_event=None,
                command_runner=None,
            ):
                seen.append((str(bundle_path), list(expected_journeys)))
                cancel_mid.set()
                return {
                    "journey_count": len(list(expected_journeys)),
                    "elapsed_seconds": 0.01,
                    "summary": {},
                }

            with patch.object(
                ui_evidence,
                "validate_xcresult_bundle",
                side_effect=validator,
            ):
                with self.assertRaises(ui_evidence.XcresultCancelled):
                    ui_evidence.validate_run_evidence(
                        evidence,
                        manifest,
                        require_passed=True,
                        require_complete=True,
                        root=temp,
                        require_files=True,
                        cancel_event=cancel_mid,
                    )
            self.assertEqual(len(seen), 1)

    def test_stalled_cleanup_delete_timeout_is_bounded(self):
        with tempfile.TemporaryDirectory() as temp:
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            pidfile = Path(temp) / "xcrun.pid"
            xcrun = bin_dir / "xcrun"
            xcrun.write_text(
                '#!/bin/bash\n'
                'echo $$ > "$PIDFILE"\n'
                'sleep 30\n',
                encoding="utf-8",
            )
            xcrun.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            env["PIDFILE"] = str(pidfile)
            started = time.monotonic()
            with patch.dict(os.environ, env, clear=True):
                report = ui_fixture.delete_owned_simulator_report(
                    "OWNED-SIM",
                    owned_udid="OWNED-SIM",
                    timeout=0.5,
                    terminate_grace=0.1,
                )
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 2.0)
            self.assertFalse(report["deleted"])
            self.assertIn("timed out", report["error"])
            if pidfile.exists():
                pid = int(pidfile.read_text(encoding="utf-8").strip())
                self.addCleanup(self._kill_if_alive, pid)
                self.assertTrue(wait_until_not_alive(pid))


    def test_cancellation_during_final_publication_check_revokes_pass_artifacts(self):
        with tempfile.TemporaryDirectory() as temp:
            manifest_path = self._write_manifest(temp)
            run_id = "run-final-check-cancel"
            env, report_path = self._partition_env(
                temp, run_id, manifest_path
            )
            receipt_dir = Path(temp) / "leases"
            evidence_root = Path(env["MARINER_UI_EVIDENCE_ROOT"])
            runtime = FakeUiRuntime()
            cancel = threading.Event()
            observed = {}
            original_snapshot = ui_fixture.ActiveChildren.snapshot

            def snapshot_then_cancel(self):
                result = original_snapshot(self)
                if not cancel.is_set():
                    try:
                        files = list(
                            evidence_root.glob("**/evidence.json")
                        )
                    except OSError:
                        files = []
                    for path in files:
                        try:
                            payload = json.loads(
                                path.read_text(encoding="utf-8")
                            )
                        except (OSError, ValueError):
                            continue
                        if payload.get("status") == "passed":
                            observed["triggered"] = True
                            observed["report_existed"] = report_path.exists()
                            cancel.set()
                            break
                return result

            with patch.object(
                ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
            ), patch.object(
                ui_fixture.ActiveChildren,
                "snapshot",
                snapshot_then_cancel,
            ), patch.dict(os.environ, env, clear=True), runtime, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()), working_directory(temp):
                with self.assertRaisesRegex(RuntimeError, "cancelled"):
                    ui_fixture.run(cancel_event=cancel)
            self.assertTrue(observed.get("triggered"))
            self.assertTrue(observed.get("report_existed"))
            self.assertFalse(report_path.exists())
            receipt = json.loads(
                (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")
            self.assertFalse(evidence["complete"])
            self.assertTrue(
                any(
                    "final publication check" in item
                    for item in evidence["failures"]
                )
            )

    def test_timeout_retirement_cancel_after_delete_reconciles_absent_device(self):
        selected = list(JOURNEYS[:2])
        calls = {"count": 0}

        def factory(context):
            calls["count"] += 1
            return ui_fixture.CommandResult(
                1, "", True, 0.05, "UI journey timed out after 0.05s"
            )

        with tempfile.TemporaryDirectory() as temp:
            receipt_dir = Path(temp) / "leases"
            run_id = "run-retirement-reconcile"
            env = temp_ui_environment(
                temp,
                MARINER_UI_LANES="1",
                MARINER_UI_TESTS=",".join(selected),
                MARINER_VERIFY_RUN_ID=run_id,
            )
            runtime = FakeUiRuntime(bounded_factory=factory)
            original_simctl = runtime.fake_simctl
            fake_bounded = runtime.fake_bounded
            state = {
                "present": set(),
                "retirement_deletes": [],
                "cleanup_deletes": [],
                "list_devices_calls": 0,
            }

            def selected_simctl(*args, **kwargs):
                runtime.simctl_calls.append((list(args), dict(kwargs)))
                if args[:1] == ("create",):
                    udid = original_simctl(*args, **kwargs)
                    state["present"].add(udid)
                    return udid
                if args[:2] == ("list", "devices"):
                    state["list_devices_calls"] += 1
                    devices = [
                        {
                            "udid": udid,
                            "name": "Mariner UI owned",
                            "state": "Shutdown",
                        }
                        for udid in sorted(state["present"])
                    ]
                    return json.dumps(
                        {"devices": {"runtime-id": devices}}
                    )
                return original_simctl(*args, **kwargs)

            runtime.fake_simctl = selected_simctl

            def selected_bounded(command, **kwargs):
                command = list(command)
                if command[:3] == ["xcrun", "simctl", "delete"]:
                    udid = command[-1]
                    if kwargs.get("cancel_event") is not None:
                        state["retirement_deletes"].append(udid)
                        state["present"].discard(udid)
                        kwargs["cancel_event"].set()
                        return ui_fixture.CommandResult(
                            0, "", False, 0.01, None
                        )
                    state["cleanup_deletes"].append(udid)
                    return ui_fixture.CommandResult(
                        7,
                        "",
                        False,
                        0.01,
                        "simctl delete exited with status 7",
                    )
                return fake_bounded(command, **kwargs)

            stdout = io.StringIO()
            with patch.object(
                ui_fixture, "RECEIPT_DIRECTORY", receipt_dir
            ), patch.dict(os.environ, env, clear=True), runtime, patch.object(
                ui_fixture,
                "run_bounded_command",
                side_effect=selected_bounded,
            ), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "UI journeys failed"):
                    ui_fixture.run()
            self.assertEqual(calls["count"], 1)
            self.assertEqual(
                state["retirement_deletes"], ["OWNED-SIM-1"]
            )
            self.assertEqual(
                state["cleanup_deletes"], ["OWNED-SIM-1"]
            )
            self.assertGreaterEqual(state["list_devices_calls"], 1)
            self.assertIn(
                "Deleted owned disposable simulator", stdout.getvalue()
            )
            receipt = json.loads(
                (receipt_dir / f"{run_id}.json").read_text(encoding="utf-8")
            )
            self.assertTrue(receipt["cleanup_confirmed"])
            self.assertEqual(receipt["unresolved_simulators"], [])
            self.assertEqual(receipt["unresolved_children"], [])
            evidence_files = find_evidence_files(
                os.path.join(temp, "evidence")
            )
            self.assertEqual(len(evidence_files), 1)
            evidence = ui_evidence.load_evidence(evidence_files[0])
            self.assertEqual(evidence["status"], "cancelled")
            self.assertFalse(evidence["complete"])
            statuses = {
                record["journey"]: record["status"]
                for record in evidence["journeys"]
            }
            self.assertEqual(statuses[selected[0]], "timed_out")
            self.assertEqual(statuses[selected[1]], "cancelled")

    def test_delete_failure_reconciles_loaded_owned_udid_and_fails_closed(self):
        failure = ui_fixture.CommandResult(
            7, "", False, 0.01, "simctl delete exited with status 7"
        )
        with patch.object(
            ui_fixture, "run_bounded_command", return_value=failure
        ):
            with patch.object(
                ui_fixture,
                "simctl",
                return_value=json.dumps({
                    "devices": {
                        "runtime-id": [
                            {
                                "udid": "FOREIGN-SIM",
                                "name": "Foreign",
                                "state": "Shutdown",
                            }
                        ]
                    }
                }),
            ) as simctl:
                report = ui_fixture.delete_owned_simulator_report(
                    "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
                )
            self.assertTrue(report["deleted"])
            self.assertIsNone(report["error"])
            self.assertEqual(
                simctl.call_args.args, ("list", "devices", "-j")
            )
            self.assertTrue(simctl.call_args.kwargs["force_owned"])

            with patch.object(
                ui_fixture,
                "simctl",
                return_value=json.dumps({
                    "devices": {
                        "runtime-id": [
                            {
                                "udid": "OWNED-SIM",
                                "name": "Owned",
                                "state": "Shutdown",
                            }
                        ]
                    }
                }),
            ):
                report = ui_fixture.delete_owned_simulator_report(
                    "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
                )
            self.assertFalse(report["deleted"])
            self.assertIn("still listed after failed delete", report["error"])

            for malformed in (
                json.dumps({"devices": {"rt": "bad"}}),
                "not-json",
                json.dumps({"devices": {"rt": [{"name": "missing-udid"}]}}),
            ):
                with self.subTest(malformed=malformed), patch.object(
                    ui_fixture, "simctl", return_value=malformed
                ):
                    report = ui_fixture.delete_owned_simulator_report(
                        "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
                    )
                    self.assertFalse(report["deleted"])
                    self.assertIn(
                        "could not reconcile absent simulator",
                        report["error"],
                    )

            with patch.object(
                ui_fixture,
                "simctl",
                side_effect=RuntimeError("simctl list devices timed out"),
            ):
                report = ui_fixture.delete_owned_simulator_report(
                    "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
                )
            self.assertFalse(report["deleted"])
            self.assertIn(
                "could not reconcile absent simulator", report["error"]
            )
            self.assertIn(
                "simctl list devices timed out", report["error"]
            )

    def test_run_bounded_captures_stderr_separately_and_drains_noise(self):
        with tempfile.TemporaryDirectory() as temp:
            marker = Path(temp) / "noise.out"
            script = (
                "import json, sys\n"
                "sys.stderr.write('warning noise\\n' * 5000)\n"
                "sys.stderr.write('X' * 200000)\n"
                "sys.stderr.flush()\n"
                "sys.stdout.write(json.dumps({'ok': True}) + '\\n')\n"
                "sys.stdout.flush()\n"
                "open(sys.argv[1], 'w').write('done')\n"
            )
            stream = io.StringIO()
            result = ui_fixture.run_bounded_command(
                [sys.executable, "-c", script, str(marker)],
                env=dict(os.environ),
                label="structured stderr test",
                timeout=5.0,
                progress_interval=60.0,
                output_stream=stream,
                separate_stderr=True,
            )
            self.assertEqual(result.returncode, 0)
            self.assertEqual(json.loads(result.output), {"ok": True})
            self.assertIn("warning noise", result.stderr)
            self.assertIn("X" * 200000, result.stderr)
            self.assertGreaterEqual(len(result.stderr), 5000 * 14)
            self.assertNotIn("warning noise", result.output)
            self.assertTrue(marker.exists())
            self.assertNotIn("warning noise", stream.getvalue())

            failing = ui_fixture.run_bounded_command(
                [
                    "bash",
                    "-c",
                    "echo \"tool diagnostic\" >&2; "
                    "echo '{\"partial\": true}'; exit 9",
                ],
                env=dict(os.environ),
                label="failing structured tool",
                timeout=5.0,
                progress_interval=60.0,
                output_stream=io.StringIO(),
                separate_stderr=True,
            )
            self.assertEqual(failing.returncode, 9)
            self.assertIn("tool diagnostic", failing.stderr)
            self.assertEqual(json.loads(failing.output), {"partial": True})

    def test_plutil_and_simctl_structured_json_survive_stderr_noise(self):
        with tempfile.TemporaryDirectory() as temp:
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            plutil = bin_dir / "plutil"
            plutil.write_text(
                "#!/bin/bash\n"
                "echo 'plutil warning noise' >&2\n"
                "if [ \"${FAKE_PLUTIL_FAIL:-0}\" = \"1\" ]; then\n"
                "  echo 'plutil diagnostic boom' >&2\n"
                "  exit 3\n"
                "fi\n"
                "printf '%s\\n' '{\"com.apple\":{}}'\n",
                encoding="utf-8",
            )
            plutil.chmod(0o755)
            xcrun = bin_dir / "xcrun"
            xcrun.write_text(
                "#!/bin/bash\n"
                "echo 'xcrun warning noise' >&2\n"
                "if [ \"${FAKE_SIMCTL_FAIL:-0}\" = \"1\" ]; then\n"
                "  echo 'simctl diagnostic boom' >&2\n"
                "  exit 4\n"
                "fi\n"
                "if [ \"$1\" = \"simctl\" ] && [ \"$2\" = \"list\" ] && [ \"$3\" = \"devices\" ]; then\n"
                "  printf '%s\\n' '{\"devices\":{\"rt\":[{\"udid\":\"OWNED-SIM-1\",\"name\":\"Owned\",\"state\":\"Shutdown\"}]}}'\n"
                "  exit 0\n"
                "fi\n"
                "exit 0\n",
                encoding="utf-8",
            )
            xcrun.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            with patch.dict(os.environ, env, clear=True):
                parsed = ui_fixture.parse_simctl_listapps(
                    "{'com.apple'=1;}", timeout=5
                )
                self.assertEqual(parsed, {"com.apple": {}})
                output = ui_fixture.simctl(
                    "list", "devices", "-j",
                    timeout=5,
                    force_owned=True,
                )
                self.assertNotIn("warning noise", output)
                self.assertEqual(
                    ui_fixture.parse_simctl_devices(output)[0]["udid"],
                    "OWNED-SIM-1",
                )
                with patch.dict(
                    os.environ, {"FAKE_SIMCTL_FAIL": "1"}, clear=False
                ):
                    with self.assertRaisesRegex(
                        RuntimeError,
                        "simctl list devices exited with status 4: "
                        "xcrun warning noise\\s+simctl diagnostic boom",
                    ):
                        ui_fixture.simctl(
                            "list", "devices", "-j",
                            timeout=5,
                            force_owned=True,
                        )
            env_fail = env.copy()
            env_fail["FAKE_PLUTIL_FAIL"] = "1"
            with patch.dict(os.environ, env_fail, clear=True):
                with self.assertRaisesRegex(
                    RuntimeError,
                    "could not parse simctl listapps output: "
                    "plutil warning noise\\s+plutil diagnostic boom",
                ):
                    ui_fixture.parse_simctl_listapps(
                        "{'com.apple'=1;}", timeout=5
                    )

    def test_xcresult_validation_ignores_stderr_noise_and_fails_on_tool_error(self):
        journey = JOURNEYS[0]
        with tempfile.TemporaryDirectory() as temp:
            bin_dir = Path(temp) / "bin"
            bin_dir.mkdir()
            xcrun = bin_dir / "xcrun"
            xcrun.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "args = sys.argv[1:]\n"
                "if not args or args[0] != 'xcresulttool':\n"
                "    print('unexpected xcrun args: ' + ' '.join(args), file=sys.stderr)\n"
                "    sys.exit(64)\n"
                "print('xcresulttool warning noise', file=sys.stderr)\n"
                "if os.environ.get('FAKE_XCRESULT_FAIL') == '1':\n"
                "    print('xcresulttool diagnostic boom', file=sys.stderr)\n"
                "    sys.exit(7)\n"
                "operation = args[3] if len(args) > 3 else ''\n"
                "if operation == 'summary':\n"
                "    payload = {'result': 'Passed', 'totalTestCount': 1, "
                "'passedTests': 1, 'failedTests': 0, 'skippedTests': 0, "
                "'expectedFailures': 0, 'testFailures': []}\n"
                "elif operation == 'tests':\n"
                "    payload = {'testNodes': [{'nodeType': 'Test Plan', "
                "'name': 'MarinerUITests', 'children': [{'nodeType': 'Test Suite', "
                "'name': 'SessionUITests', 'children': [{'nodeType': 'Test Case', "
                f"'name': '{journey}()', 'nodeIdentifier': 'SessionUITests/{journey}()', "
                f"'nodeIdentifierURL': 'test://com.apple.xcode/Mariner/MarinerUITests/SessionUITests/{journey}', "
                "'result': 'Passed'}]}]}]}\n"
                "else:\n"
                "    print('unknown xcresulttool operation: ' + operation, file=sys.stderr)\n"
                "    sys.exit(65)\n"
                "print(json.dumps(payload))\n",
                encoding="utf-8",
            )
            xcrun.chmod(0o755)
            real_validate = ui_evidence.validate_xcresult_bundle
            real_bounded = ui_fixture.run_bounded_command

            def validate_with_real_runner(
                bundle_path,
                expected_journeys,
                *,
                timeout=ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
                cancel_event=None,
                command_runner=None,
            ):
                with patch.object(
                    ui_fixture, "run_bounded_command", real_bounded
                ):
                    return real_validate(
                        bundle_path,
                        expected_journeys,
                        timeout=timeout,
                        cancel_event=cancel_event,
                        command_runner=command_runner,
                    )

            for mode in ("noise", "fail"):
                with self.subTest(mode=mode):
                    run_id = f"run-xcresult-stderr-{mode}"
                    env = temp_ui_environment(
                        temp,
                        MARINER_UI_LANES="1",
                        MARINER_UI_TESTS=journey,
                        MARINER_VERIFY_RUN_ID=run_id,
                        MARINER_UI_CLEANUP_GRACE="1.0",
                    )
                    env["MARINER_UI_EVIDENCE_ROOT"] = os.path.join(
                        temp, f"evidence-{mode}"
                    )
                    env["PATH"] = (
                        f"{bin_dir}:{os.environ.get('PATH', '')}"
                    )
                    if mode == "fail":
                        env["FAKE_XCRESULT_FAIL"] = "1"
                    receipt_dir = Path(temp) / "leases"
                    runtime = FakeUiRuntime()
                    with patch.object(
                        ui_fixture,
                        "RECEIPT_DIRECTORY",
                        receipt_dir,
                    ), patch.dict(
                        os.environ, env, clear=True
                    ), runtime, patch.object(
                        ui_evidence,
                        "validate_xcresult_bundle",
                        side_effect=validate_with_real_runner,
                    ), contextlib.redirect_stdout(
                        io.StringIO()
                    ), contextlib.redirect_stderr(io.StringIO()):
                        if mode == "fail":
                            with self.assertRaisesRegex(
                                RuntimeError,
                                "xcresulttool diagnostic boom",
                            ):
                                ui_fixture.run()
                        else:
                            ui_fixture.run()
                    receipt = json.loads(
                        (receipt_dir / f"{run_id}.json").read_text(
                            encoding="utf-8"
                        )
                    )
                    self.assertTrue(receipt["cleanup_confirmed"])
                    evidence_files = find_evidence_files(
                        os.path.join(temp, f"evidence-{mode}")
                    )
                    self.assertEqual(len(evidence_files), 1)
                    evidence = ui_evidence.load_evidence(evidence_files[0])
                    if mode == "noise":
                        self.assertEqual(evidence["status"], "passed")
                        self.assertTrue(evidence["complete"])
                    else:
                        self.assertEqual(evidence["status"], "failed")
                        self.assertFalse(evidence["complete"])
                        self.assertTrue(
                            any(
                                "xcresulttool diagnostic boom" in item
                                for item in evidence["failures"]
                            )
                        )


class PlaybackDeleteRegressionTests(unittest.TestCase):
    def test_playback_assets_cancelled_process_raises_and_delete_verification(self):
        cancel = threading.Event()
        calls = []

        def cancelled_asset(command, **kwargs):
            calls.append((list(command), kwargs.get("cancel_event")))
            cancel.set()
            return ui_fixture.CommandResult(
                1, "", False, 0.01,
                "Playback fixture generation was cancelled", cancelled=True,
            )

        with patch.object(ui_fixture, "run_bounded_command", side_effect=cancelled_asset):
            with self.assertRaises(ui_fixture.RunCancelled):
                ui_fixture.playback_assets(
                    ["testDirectPlaybackAndRotation"], cancel_event=cancel
                )
        self.assertEqual(len(calls), 1)
        self.assertIs(calls[0][1], cancel)

        success = ui_fixture.CommandResult(0, "", False, 0.01, None)
        with patch.object(
            ui_fixture, "run_bounded_command", return_value=success
        ), patch.object(
            ui_fixture,
            "simctl",
            return_value=json.dumps({"devices": {"rt": [{"udid": "OWNED-SIM"}]}}),
        ):
            report = ui_fixture.delete_owned_simulator_report(
                "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
            )
            self.assertFalse(report["deleted"])
            self.assertIn("still listed", report["error"])

        with patch.object(
            ui_fixture, "run_bounded_command", return_value=success
        ), patch.object(
            ui_fixture, "simctl", return_value=json.dumps({"devices": {"rt": []}})
        ):
            report = ui_fixture.delete_owned_simulator_report(
                "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
            )
            self.assertTrue(report["deleted"])
            self.assertIsNone(report["error"])

        timed_out = ui_fixture.CommandResult(
            1, "", True, 5.0, "Simulator delete timed out after 5s"
        )
        with patch.object(
            ui_fixture, "run_bounded_command", return_value=timed_out
        ) as bounded:
            report = ui_fixture.delete_owned_simulator_report(
                "OWNED-SIM", owned_udid="OWNED-SIM", timeout=5
            )
            self.assertFalse(report["deleted"])
            self.assertIn("timed out", report["error"])
            bounded.assert_called_once()

        with patch.object(ui_fixture, "run_bounded_command") as bounded:
            with self.assertRaisesRegex(RuntimeError, "owned"):
                ui_fixture.delete_owned_simulator_report(
                    "foreign", owned_udid="owned", timeout=5
                )
            bounded.assert_not_called()


if __name__ == "__main__":
    unittest.main()
