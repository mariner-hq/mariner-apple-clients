"""Cheap deterministic regression tests for the UI verification harness."""

import contextlib
import io
import json
import os
import shutil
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
        with patch.object(ui_fixture.subprocess, "run") as run, patch.object(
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
            run.assert_not_called()
            simctl.assert_not_called()
        with patch.object(ui_fixture.subprocess, "run") as run:
            ui_fixture.delete_owned_simulator("OWNED-SIM", owned_udid="OWNED-SIM")
        run.assert_called_once()
        self.assertEqual(
            run.call_args.args[0], ["xcrun", "simctl", "delete", "OWNED-SIM"]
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
        invocations = []

        def fake_simctl(*args):
            simctl_calls.append(args)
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
            invocations.append((list(command), kwargs["label"]))
            label = kwargs["label"]
            return ui_fixture.CommandResult(
                1,
                "",
                True,
                0.01,
                f"{label} timed out after {kwargs['timeout']:g}s",
            )

        with patch.dict(
            os.environ,
            {"MARINER_UI_TESTS": ",".join(selected)},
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
            reset.assert_called_once_with("OWNED-SIM", owned_udid="OWNED-SIM")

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
            ["xcrun", "simctl", "delete", "OWNED-SIM"], subprocess_calls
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
        self.assertIn("bash scripts/verify.sh --all", workflow)
        self.assertNotIn("MARINER_UI_ONLY_TEST", workflow)
        self.assertNotIn("MARINER_UI_TESTS", workflow)


if __name__ == "__main__":
    unittest.main()
