"""Local UI journey evidence writer and fail-closed structural validator.

Evidence is plain JSON plus referenced per-journey logs and unique XCTest result
bundles. Validation is pure standard library and never starts a simulator,
xcodebuild or Swift build. Cross-host CI aggregation is owned by CI; the
partition manifest and report live in ui_partition.py.
"""

import hashlib
import json
import math
import os
import re
import signal
import stat
import subprocess
import tempfile
import threading
import time
from pathlib import Path

import ui_scheduler

EVIDENCE_SCHEMA = 1
EVIDENCE_KIND = "mariner-ui-evidence"
XCRESULT_TOOL_TIMEOUT_ENV = "MARINER_UI_XCRESULT_TIMEOUT"
DEFAULT_XCRESULT_TIMEOUT = 15.0


class XcresultCancelled(RuntimeError):
    """Raised when UI cancellation interrupts xcresult validation."""


class EvidenceError(RuntimeError):
    """Raised when UI evidence is missing, malformed, incomplete or duplicated."""


def canonical_json(payload):
    return json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def sha256_text(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def payload_digest(payload):
    return sha256_text(canonical_json(payload))


def build_manifest(journeys, accounts_by_journey, accounts, source_sha256):
    journey_list = sorted(journeys)
    return {
        "journeys": journey_list,
        "journey_count": len(journey_list),
        "accounts_by_journey": {
            journey: sorted(accounts_by_journey[journey])
            for journey in journey_list
        },
        "accounts": sorted(accounts),
        "session_ui_tests_sha256": source_sha256,
    }


def manifest_digest(manifest):
    return payload_digest(manifest)


def journey_duration(journey, output):
    """Measure one finished case independently of whether it passed."""
    records = re.findall(
        r"Test Case '-\[MarinerUITests\.SessionUITests (test\w+)\]' "
        r"(?:passed|failed) \((\d+(?:\.\d+)?) seconds\)\.",
        output,
    )
    if len(records) != 1 or records[0][0] != journey:
        return None
    return float(records[0][1])


def validate_journey_output(journey, returncode, output):
    """Accept exactly one passed test record and no extra or skipped output."""
    if returncode != 0:
        return f"xcodebuild exited with status {returncode}"
    escaped = re.escape(f"MarinerUITests.SessionUITests {journey}")
    test_case = rf"Test Case '-\[{escaped}\]'"
    records = re.findall(
        r"Test Case '-\[MarinerUITests\.SessionUITests (test\w+)\]' "
        r"(?:passed|failed|skipped) \(",
        output,
    )
    if records != [journey]:
        return "journey output did not report exactly the requested test"
    if re.search(test_case + r" (?:failed|skipped) \(", output):
        return "journey reported failed or skipped"
    if not re.search(test_case + r" passed \(\d+(?:\.\d+)? seconds\)\.", output):
        return "missing passed test record for requested journey"
    if not re.search(r"Executed 1 test, with 0 failures \(0 unexpected\) in ", output):
        return "missing one-test zero-failure execution summary"
    if re.search(r"Executed 0 tests|Executed \d+ tests?, with .*skipped", output):
        return "unexpected zero-test or skipped execution summary"
    if not re.search(r"\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*", output):
        return "missing TEST SUCCEEDED marker"
    return None


def _fail(message):
    raise EvidenceError(message)


def _require(condition, message):
    if not condition:
        _fail(message)


def _is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _number(value, label, *, minimum=0.0, positive=False):
    _require(
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value),
        f"{label} must be a finite number",
    )
    number = float(value)
    if positive:
        _require(number > minimum, f"{label} must be greater than {minimum}")
    else:
        _require(number >= minimum, f"{label} must be at least {minimum}")
    return number


def _nonempty_text(value, label):
    _require(
        isinstance(value, str) and bool(value.strip()),
        f"{label} must be non-empty text",
    )
    return value


def _expected_accounts(manifest, journeys):
    accounts = set()
    for journey in journeys:
        accounts.update(manifest["accounts_by_journey"].get(journey, []))
    return sorted(accounts)


def _validate_manifest(evidence, expected_manifest):
    _require(isinstance(evidence, dict), "evidence must be a JSON object")
    _require(
        evidence.get("schema") == EVIDENCE_SCHEMA,
        f"unsupported evidence schema: {evidence.get('schema')!r}",
    )
    _require(
        evidence.get("kind") == EVIDENCE_KIND,
        f"unexpected evidence kind: {evidence.get('kind')!r}",
    )
    _nonempty_text(evidence.get("run_id"), "evidence run_id")
    _nonempty_text(evidence.get("generated_at"), "evidence generated_at")
    manifest = evidence.get("manifest")
    _require(isinstance(manifest, dict), "evidence manifest must be an object")
    _require(
        manifest == expected_manifest,
        "evidence manifest does not match the current UI journey source manifest",
    )
    expected_digest = manifest_digest(expected_manifest)
    _require(
        evidence.get("manifest_digest") == expected_digest,
        "evidence manifest digest mismatch",
    )
    timing_model = evidence.get("timing_model_seconds")
    _require(
        isinstance(timing_model, dict),
        "evidence timing_model_seconds must be an object",
    )
    _require(
        set(timing_model) == set(expected_manifest["journeys"]),
        "evidence timing model must cover every manifest journey exactly",
    )
    for journey in expected_manifest["journeys"]:
        value = timing_model[journey]
        _require(
            isinstance(value, (int, float))
            and not isinstance(value, bool)
            and math.isfinite(value)
            and 0 < float(value) <= ui_scheduler.MAX_TIMING_SECONDS,
            f"invalid timing model seconds for {journey}",
        )
    return manifest, timing_model


def _validate_partition_block(evidence, manifest):
    partition = evidence.get("partition")
    if partition is None:
        return None
    _require(isinstance(partition, dict), "partition must be an object or null")
    partition_id = _nonempty_text(partition.get("id"), "partition id")
    _require(
        isinstance(partition.get("full_union_verified"), bool),
        "partition full_union_verified must be a boolean",
    )
    _require(
        partition_id,
        "partition id must be non-empty",
    )
    return partition


def _validate_selection(evidence, manifest, partition):
    selection = evidence.get("selection")
    _require(isinstance(selection, dict), "selection must be an object")
    _require(
        isinstance(selection.get("full"), bool),
        "selection.full must be a boolean",
    )
    requested = selection.get("requested_journeys")
    selected = selection.get("selected_journeys")
    for label, value in (
        ("requested_journeys", requested),
        ("selected_journeys", selected),
    ):
        _require(
            isinstance(value, list)
            and all(isinstance(item, str) for item in value),
            f"selection.{label} must be a list of journey names",
        )
        _require(
            len(set(value)) == len(value),
            f"selection.{label} contains duplicates",
        )
        _require(bool(value), f"selection.{label} must not be empty")
        _require(
            set(value).issubset(set(manifest["journeys"])),
            f"selection.{label} contains unknown journeys",
        )
    if selection["full"]:
        _require(
            requested == manifest["journeys"],
            "full selection must request every manifest journey in order",
        )
    if partition is not None:
        _require(
            selection["full"],
            "partition evidence must come from the complete journey set",
        )
        _require(
            set(selected).issubset(set(requested)),
            "partition selected journeys must be requested journeys",
        )
    else:
        _require(
            selected == requested,
            "non-partition selected journeys must equal requested journeys",
        )
    complete = evidence.get("complete")
    _require(isinstance(complete, bool), "evidence complete must be a boolean")
    if partition is not None:
        _require(
            complete is False,
            "partition evidence must be marked incomplete pending CI aggregation",
        )
    return selection, requested, selected, complete


def _validate_plan(evidence, manifest, selected, timing_model):
    plan = evidence.get("plan")
    _require(isinstance(plan, dict), "plan must be an object")
    requested_width = plan.get("requested_width")
    width = plan.get("width")
    _require(
        _is_int(requested_width) and requested_width >= 1,
        "plan requested_width must be a positive integer",
    )
    _require(_is_int(width) and width >= 1, "plan width must be a positive integer")
    lanes = plan.get("lanes")
    _require(isinstance(lanes, list) and lanes, "plan lanes must be a non-empty list")
    _require(width == len(lanes), "plan width must equal lane count")
    seen = []
    lane_sets = []
    for position, lane in enumerate(lanes):
        _require(isinstance(lane, dict), "plan lane entry must be an object")
        _require(
            lane.get("lane") == position,
            f"plan lane index mismatch at position {position}",
        )
        journeys = lane.get("journeys")
        _require(
            isinstance(journeys, list)
            and all(isinstance(item, str) for item in journeys),
            f"plan lane {position} journeys must be a list of names",
        )
        _require(bool(journeys), f"plan lane {position} must not be empty")
        _require(
            len(set(journeys)) == len(journeys),
            f"plan lane {position} contains duplicate journeys",
        )
        _require(
            set(journeys).issubset(set(manifest["journeys"])),
            f"plan lane {position} contains unknown journeys",
        )
        _number(
            lane.get("estimated_seconds"),
            f"plan lane {position} estimated_seconds",
        )
        lane_sets.append(list(journeys))
        seen.extend(journeys)
    _require(len(set(seen)) == len(seen), "plan contains duplicate journey assignments")
    assigned = sorted(seen)
    expected_journeys = evidence.get("expected_journeys")
    _require(
        isinstance(expected_journeys, list)
        and all(isinstance(item, str) for item in expected_journeys),
        "expected_journeys must be a list of journey names",
    )
    _require(
        len(set(expected_journeys)) == len(expected_journeys),
        "expected_journeys contains duplicates",
    )
    _require(
        sorted(expected_journeys) == assigned,
        "expected_journeys must match the planned journey assignment",
    )
    _require(
        assigned == sorted(selected),
        "plan journeys do not match the selected journey set: "
        f"missing={sorted(set(selected) - set(assigned))} "
        f"extra={sorted(set(assigned) - set(selected))}",
    )
    expected_plan = ui_scheduler.plan_lanes(selected, requested_width, timing_model)
    _require(
        plan.get("width") == expected_plan["width"],
        "plan width does not match the deterministic lane plan",
    )
    _require(
        [lane["journeys"] for lane in lanes]
        == [lane["journeys"] for lane in expected_plan["lanes"]],
        "lane journey assignments do not match the deterministic lane plan",
    )
    for position, lane in enumerate(lanes):
        expected_load = expected_plan["lanes"][position]["estimated_seconds"]
        _require(
            abs(float(lane["estimated_seconds"]) - float(expected_load)) <= 0.01,
            f"plan lane {position} estimated_seconds mismatch",
        )
    for field in ("estimated_total_seconds", "estimated_critical_path_seconds"):
        _require(field in plan, f"plan missing {field}")
        _number(plan.get(field), f"plan {field}")
    _require(
        abs(
            float(plan["estimated_total_seconds"])
            - float(expected_plan["estimated_total_seconds"])
        )
        <= 0.01,
        "plan estimated_total_seconds mismatch",
    )
    _require(
        abs(
            float(plan["estimated_critical_path_seconds"])
            - float(expected_plan["estimated_critical_path_seconds"])
        )
        <= 0.01,
        "plan estimated_critical_path_seconds mismatch",
    )
    return {
        "assigned": assigned,
        "lane_sets": lane_sets,
        "width": width,
    }


def _validate_record(record, manifest, partition_label, lane_count):
    _require(isinstance(record, dict), "journey record must be an object")
    journey = _nonempty_text(record.get("journey"), "record journey")
    _require(
        journey in manifest["journeys"],
        f"evidence contains unknown journey {journey!r}",
    )
    _require(
        record.get("test_identifier")
        == f"MarinerUITests/SessionUITests/{journey}",
        f"record test_identifier mismatch for {journey}",
    )
    lane = record.get("lane")
    _require(
        _is_int(lane) and 0 <= lane < lane_count,
        f"record lane out of range for {journey}",
    )
    order = record.get("order")
    _require(_is_int(order) and order >= 0, f"record order invalid for {journey}")
    _require(
        record.get("partition") == partition_label,
        f"record partition mismatch for {journey}",
    )
    status = record.get("status")
    _require(
        status in ("passed", "failed", "timed_out", "cancelled"),
        f"record status invalid for {journey}: {status!r}",
    )
    _require(
        _is_int(record.get("returncode")),
        f"record returncode must be an integer for {journey}",
    )
    _require(
        isinstance(record.get("timed_out"), bool),
        f"record timed_out must be a boolean for {journey}",
    )
    _require(
        isinstance(record.get("cancelled"), bool),
        f"record cancelled must be a boolean for {journey}",
    )
    _number(record.get("elapsed_seconds"), f"{journey} elapsed_seconds", positive=True)
    xctest_seconds = record.get("xctest_seconds")
    if xctest_seconds is not None:
        _number(xctest_seconds, f"{journey} xctest_seconds", positive=True)
    expected_accounts = _expected_accounts(manifest, [journey])
    _require(
        record.get("expected_accounts") == expected_accounts,
        f"record expected_accounts mismatch for {journey}",
    )
    output = record.get("output")
    _require(isinstance(output, dict), f"record output must be an object for {journey}")
    _nonempty_text(output.get("path"), f"{journey} output path")
    digest = output.get("sha256")
    _require(
        isinstance(digest, str) and re.fullmatch(r"[0-9a-f]{64}", digest),
        f"record output sha256 invalid for {journey}",
    )
    bytes_value = output.get("bytes")
    _require(
        _is_int(bytes_value) and bytes_value >= 0,
        f"record output bytes invalid for {journey}",
    )
    bundle = record.get("result_bundle")
    _require(
        isinstance(bundle, dict),
        f"record result_bundle must be an object for {journey}",
    )
    _nonempty_text(bundle.get("path"), f"{journey} result bundle path")
    _require(
        isinstance(bundle.get("present"), bool),
        f"record result bundle present must be a boolean for {journey}",
    )
    problem = record.get("problem")
    if status == "passed":
        _require(
            record.get("returncode") == 0,
            f"passed journey {journey} has nonzero returncode",
        )
        _require(not record.get("timed_out"), f"passed journey {journey} timed out")
        _require(not record.get("cancelled"), f"passed journey {journey} was cancelled")
        _require(
            problem is None or problem == "",
            f"passed journey {journey} has a problem message",
        )
        _require(
            xctest_seconds is not None,
            f"passed journey {journey} missing xctest duration",
        )
        _require(
            bundle.get("present") is True,
            f"passed journey {journey} is missing its result bundle",
        )
    else:
        _require(
            isinstance(problem, str) and bool(problem.strip()),
            f"non-passing journey {journey} must include a problem",
        )
    return {
        "journey": journey,
        "lane": lane,
        "order": order,
        "status": status,
        "returncode": record.get("returncode"),
        "result_bundle": bundle,
        "output": output,
    }


def _tool_group_gone(process, pgid):
    if process.poll() is None:
        return False
    try:
        os.killpg(pgid, 0)
        return False
    except ProcessLookupError:
        return True
    except PermissionError as error:
        raise EvidenceError(
            f"unable to confirm cleanup of owned xcresulttool process "
            f"group {pgid}: {error}"
        ) from error


def _terminate_owned_tool_group(process, grace=1.0):
    pgid = process.pid
    if not isinstance(pgid, int) or pgid <= 0:
        raise EvidenceError(f"invalid owned xcresulttool process group: {pgid!r}")
    if _tool_group_gone(process, pgid):
        return
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(pgid, sig)
        except ProcessLookupError:
            return
        except PermissionError as error:
            raise EvidenceError(
                f"unable to terminate owned xcresulttool process group {pgid}: {error}"
            ) from error
        deadline = time.monotonic() + grace
        while time.monotonic() < deadline:
            if _tool_group_gone(process, pgid):
                return
            time.sleep(0.05)
    if process.poll() is None:
        try:
            process.kill()
        except (ProcessLookupError, PermissionError):
            pass
        try:
            process.wait(timeout=grace)
        except subprocess.TimeoutExpired:
            pass
    if not _tool_group_gone(process, pgid):
        raise EvidenceError(
            f"unable to confirm cleanup of owned xcresulttool process group {pgid}"
        )


def _run_cancellable_tool(command, timeout, label, cancel_event):
    if cancel_event.is_set():
        raise XcresultCancelled(f"{label} was cancelled before starting")
    try:
        process = subprocess.Popen(
            command,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            start_new_session=True,
        )
    except OSError as error:
        _fail(f"{label} failed to start: {error}")
    stdout_chunks = []
    stderr_chunks = []

    def drain(stream, sink):
        try:
            while True:
                chunk = stream.read(4096)
                if not chunk:
                    return
                sink.append(chunk)
        except (OSError, ValueError):
            return

    readers = [
        threading.Thread(
            target=drain, args=(process.stdout, stdout_chunks), daemon=True
        ),
        threading.Thread(
            target=drain, args=(process.stderr, stderr_chunks), daemon=True
        ),
    ]
    for reader in readers:
        reader.start()
    deadline = time.monotonic() + float(timeout)
    try:
        while process.poll() is None:
            if cancel_event.is_set():
                _terminate_owned_tool_group(process, grace=1.0)
                raise XcresultCancelled(f"{label} was cancelled")
            if time.monotonic() >= deadline:
                _terminate_owned_tool_group(process, grace=1.0)
                _fail(f"{label} timed out after {timeout:g}s")
            time.sleep(0.05)
        if not _tool_group_gone(process, process.pid):
            _terminate_owned_tool_group(process, grace=1.0)
        for reader in readers:
            reader.join(timeout=1.0)
    except (XcresultCancelled, EvidenceError):
        raise
    finally:
        if process.poll() is None or not _tool_group_gone(process, process.pid):
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError, OSError):
                pass
            try:
                process.wait(timeout=1.0)
            except subprocess.TimeoutExpired:
                pass
        for reader, stream in zip(readers, (process.stdout, process.stderr)):
            if reader.is_alive():
                try:
                    stream.close()
                except (OSError, ValueError):
                    pass
            try:
                reader.join(timeout=1.0)
            except RuntimeError:
                pass
            try:
                stream.close()
            except (OSError, ValueError):
                pass
    if cancel_event.is_set():
        raise XcresultCancelled(f"{label} was cancelled")
    return subprocess.CompletedProcess(
        command,
        process.returncode,
        stdout="".join(stdout_chunks),
        stderr="".join(stderr_chunks),
    )


def _tool_diagnostics(completed):
    stdout = (completed.stdout or "").strip()
    stderr = (completed.stderr or "").strip()
    parts = []
    if stderr:
        parts.append(stderr)
    if stdout and stdout != stderr:
        parts.append(stdout)
    return "; ".join(parts)


def _xcresult_tool(args, bundle_path, timeout, label, *,
                   cancel_event=None, command_runner=None):
    if (
        isinstance(timeout, bool)
        or not isinstance(timeout, (int, float))
        or not math.isfinite(timeout)
        or timeout <= 0
    ):
        _fail(f"{label} xcresulttool timeout must be a positive finite number")
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled(
            f"{label} xcresulttool {args} was cancelled before starting"
        )
    command = [
        "xcrun",
        "xcresulttool",
        "get",
        "test-results",
        args,
        "--path",
        str(bundle_path),
        "--compact",
    ]
    tool_label = f"{label} xcresulttool {args}"
    try:
        if command_runner is not None:
            completed = command_runner(command, float(timeout), tool_label)
        elif cancel_event is not None:
            completed = _run_cancellable_tool(
                command, float(timeout), tool_label, cancel_event
            )
        else:
            completed = subprocess.run(
                command,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=float(timeout),
                check=False,
            )
    except subprocess.TimeoutExpired as error:
        _fail(f"{tool_label} timed out after {timeout:g}s")
    except XcresultCancelled:
        raise
    except EvidenceError:
        raise
    except OSError as error:
        _fail(f"{tool_label} failed to start: {error}")
    if getattr(completed, "cancelled", False):
        raise XcresultCancelled(f"{tool_label} was cancelled")
    if getattr(completed, "timed_out", False):
        detail = _tool_diagnostics(completed)
        message = f"{tool_label} timed out after {timeout:g}s"
        if detail:
            message += f": {detail}"
        _fail(message)
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled(f"{tool_label} was cancelled")
    if completed.returncode != 0:
        detail = _tool_diagnostics(completed)
        message = (
            f"{tool_label} exited with status {completed.returncode}"
        )
        if detail:
            message += f": {detail}"
        _fail(message)
    try:
        payload = json.loads(completed.stdout)
    except (TypeError, ValueError) as error:
        _fail(f"{tool_label} returned invalid JSON: {error}")
    _require(
        isinstance(payload, dict),
        f"{tool_label} output must be a JSON object",
    )
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled(f"{tool_label} was cancelled")
    return payload


def _xcresult_summary_counts(summary, expected_count, label):
    _require(
        summary.get("result") == "Passed",
        f"{label} xcresult summary result is not Passed: {summary.get('result')!r}",
    )
    for field in ("totalTestCount", "passedTests", "failedTests", "skippedTests"):
        value = summary.get(field)
        _require(
            _is_int(value) and value >= 0,
            f"{label} xcresult summary missing or invalid {field}",
        )
    if "expectedFailures" in summary:
        value = summary["expectedFailures"]
        _require(
            _is_int(value) and value == 0,
            f"{label} xcresult summary reports unexpected failures: {value}",
        )
    if "testFailures" in summary:
        value = summary["testFailures"]
        _require(
            isinstance(value, list) and not value,
            f"{label} xcresult summary reports testFailures",
        )
    _require(
        summary["totalTestCount"] == expected_count,
        f"{label} xcresult summary totalTestCount {summary['totalTestCount']} "
        f"does not match expected {expected_count}",
    )
    _require(
        summary["passedTests"] == expected_count,
        f"{label} xcresult summary passedTests {summary['passedTests']} "
        f"does not match expected {expected_count}",
    )
    _require(
        summary["failedTests"] == 0,
        f"{label} xcresult summary reports {summary['failedTests']} failed tests",
    )
    _require(
        summary["skippedTests"] == 0,
        f"{label} xcresult summary reports {summary['skippedTests']} skipped tests",
    )


def _xcresult_test_cases(payload, label):
    nodes = payload.get("testNodes")
    _require(
        isinstance(nodes, list) and bool(nodes),
        f"{label} xcresult test report has no test nodes",
    )
    cases = []

    def walk(value):
        if isinstance(value, list):
            for child in value:
                walk(child)
            return
        if not isinstance(value, dict):
            return
        if value.get("nodeType") == "Test Case":
            candidates = []
            for field in ("name", "nodeIdentifier", "nodeIdentifierURL"):
                text = value.get(field)
                if not isinstance(text, str):
                    continue
                match = re.search(r"(test[A-Za-z0-9_]+)(?:\(\))?$", text)
                if match:
                    candidates.append(match.group(1))
            _require(
                len(set(candidates)) == 1,
                f"{label} xcresult test case has ambiguous or invalid identity",
            )
            result = value.get("result")
            _require(
                isinstance(result, str) and bool(result),
                f"{label} xcresult test case {candidates[0]} has no result",
            )
            cases.append((candidates[0], result))
        children = value.get("children")
        if isinstance(children, list):
            for child in children:
                walk(child)

    walk(nodes)
    return cases


def validate_xcresult_bundle(bundle_path, expected_journeys, *,
                             timeout=DEFAULT_XCRESULT_TIMEOUT,
                             cancel_event=None, command_runner=None):
    """Verify bundle test identity and passing counts with bounded xcresulttool."""
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled("xcresult bundle validation was cancelled")
    expected = list(expected_journeys)
    _require(
        expected
        and all(isinstance(item, str) and bool(item) for item in expected),
        "xcresult validation requires expected journey names",
    )
    _require(
        len(set(expected)) == len(expected),
        "xcresult validation expected journeys contain duplicates",
    )
    bundle = Path(bundle_path)
    try:
        metadata = bundle.lstat()
    except OSError as error:
        _fail(f"missing result bundle {bundle}: {error}")
    _require(
        not stat.S_ISLNK(metadata.st_mode) and stat.S_ISDIR(metadata.st_mode),
        f"result bundle is not a real directory: {bundle}",
    )
    _require(
        any(bundle.iterdir()),
        f"empty result bundle: {bundle}",
    )
    started = time.monotonic()
    summary_payload = _xcresult_tool(
        "summary", bundle, timeout, f"Result bundle {bundle.name}",
        cancel_event=cancel_event, command_runner=command_runner,
    )
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled("xcresult bundle validation was cancelled")
    _xcresult_summary_counts(
        summary_payload, len(expected), f"Result bundle {bundle.name}"
    )
    tests_payload = _xcresult_tool(
        "tests", bundle, timeout, f"Result bundle {bundle.name}",
        cancel_event=cancel_event, command_runner=command_runner,
    )
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled("xcresult bundle validation was cancelled")
    cases = _xcresult_test_cases(tests_payload, f"Result bundle {bundle.name}")
    identities = [name for name, _ in cases]
    _require(
        len(identities) == len(expected),
        f"result bundle {bundle.name} reported {len(identities)} tests, "
        f"expected {len(expected)}",
    )
    duplicates = sorted({name for name in identities if identities.count(name) > 1})
    _require(
        not duplicates,
        f"result bundle {bundle.name} contains duplicate tests: {duplicates}",
    )
    missing = sorted(set(expected) - set(identities))
    extra = sorted(set(identities) - set(expected))
    _require(
        not missing and not extra,
        f"result bundle {bundle.name} test identity mismatch: "
        f"missing={missing} extra={extra}",
    )
    for name, result in cases:
        _require(
            result == "Passed",
            f"result bundle {bundle.name} test {name} result is {result!r}, not Passed",
        )
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled("xcresult bundle validation was cancelled")
    return {
        "journey_count": len(expected),
        "elapsed_seconds": time.monotonic() - started,
        "summary": summary_payload,
    }


def validate_run_evidence(evidence, expected_manifest, *, require_passed=True,
                          require_complete=None, root=None, require_files=False,
                          xcresult_timeout=DEFAULT_XCRESULT_TIMEOUT,
                          cancel_event=None, command_runner=None):
    """Validate one invocation's evidence; return normalized summary data."""
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled("UI evidence validation was cancelled")
    manifest, timing_model = _validate_manifest(evidence, expected_manifest)
    partition = _validate_partition_block(evidence, manifest)
    selection, requested, selected, complete = _validate_selection(
        evidence, manifest, partition
    )
    if require_complete is not None:
        _require(
            complete is require_complete,
            f"evidence complete flag must be {require_complete}",
        )
    status = evidence.get("status")
    _require(
        status in ("passed", "failed", "cancelled"),
        f"invalid evidence status: {status!r}",
    )
    plan = _validate_plan(evidence, manifest, selected, timing_model)
    lane_count = len(plan["lane_sets"])
    if require_passed and partition is not None:
        _require(
            partition["full_union_verified"] is True,
            "passing partition evidence requires full_union_verified=true",
        )
    journeys = evidence.get("journeys")
    _require(isinstance(journeys, list), "evidence journeys must be a list")
    failures = evidence.get("failures")
    _require(
        isinstance(failures, list)
        and all(isinstance(item, str) and item.strip() for item in failures),
        "evidence failures must be a list of non-empty strings",
    )
    partition_label = partition["id"] if partition is not None else None
    records = {}
    bundle_paths = []
    output_paths = []
    for raw_record in journeys:
        record = _validate_record(
            raw_record,
            manifest,
            partition_label,
            lane_count,
        )
        journey = record["journey"]
        _require(journey not in records, f"duplicate evidence record for {journey}")
        records[journey] = record
        bundle_paths.append(record["result_bundle"]["path"])
        output_paths.append(record["output"]["path"])
    _require(
        len(set(bundle_paths)) == len(bundle_paths),
        "duplicate result bundle path in evidence",
    )
    _require(
        len(set(output_paths)) == len(output_paths),
        "duplicate per-journey output path in evidence",
    )
    _require(
        set(records) == set(plan["assigned"]),
        "evidence journey records do not exactly match the planned journeys: "
        f"missing={sorted(set(plan['assigned']) - set(records))} "
        f"extra={sorted(set(records) - set(plan['assigned']))}",
    )
    for position, lane_journeys in enumerate(plan["lane_sets"]):
        lane_records = {
            journey
            for journey, record in records.items()
            if record["lane"] == position
        }
        _require(
            lane_records == set(lane_journeys),
            f"lane {position} evidence records do not match its planned journeys",
        )
        orders = sorted(records[journey]["order"] for journey in lane_journeys)
        _require(
            orders == list(range(len(lane_journeys))),
            f"lane {position} evidence orders must be contiguous from zero",
        )
    fixture = evidence.get("fixture")
    _require(isinstance(fixture, dict), "evidence fixture block must be an object")
    fixture_lanes = fixture.get("lanes")
    _require(
        isinstance(fixture_lanes, list) and len(fixture_lanes) == lane_count,
        "evidence fixture lane records must match the plan lane count",
    )
    verified_lanes = 0
    for position, lane in enumerate(fixture_lanes):
        _require(isinstance(lane, dict), "fixture lane record must be an object")
        _require(lane.get("lane") == position, "fixture lane index mismatch")
        lane_journeys = plan["lane_sets"][position]
        _require(
            lane.get("journeys") == lane_journeys,
            f"fixture lane {position} journeys mismatch",
        )
        expected_accounts = _expected_accounts(manifest, lane_journeys)
        _require(
            lane.get("expected_accounts") == expected_accounts,
            f"fixture lane {position} expected_accounts mismatch",
        )
        _require(
            isinstance(lane.get("verified"), bool),
            f"fixture lane {position} verified must be a boolean",
        )
        error = lane.get("error")
        _require(
            error is None or isinstance(error, str),
            f"fixture lane {position} error must be text or null",
        )
        if lane["verified"]:
            _require(
                error is None,
                f"verified fixture lane {position} must not have an error",
            )
            verified_lanes += 1
        if require_passed:
            _require(
                lane["verified"] is True,
                f"fixture lane {position} was not verified: {error}",
            )
    _require(
        isinstance(fixture.get("verified"), bool),
        "fixture.verified must be a boolean",
    )
    if require_passed:
        _require(
            fixture["verified"] is True and verified_lanes == lane_count,
            "all fixture lanes must be verified for a passing run",
        )
    timing = evidence.get("timing")
    _require(isinstance(timing, dict), "evidence timing must be an object")
    for field in (
        "build_seconds",
        "enumeration_seconds",
        "resets_seconds",
        "invocations_seconds",
        "xctest_seconds",
        "total_seconds",
        "critical_path_seconds",
    ):
        _require(field in timing, f"evidence timing missing {field}")
        _number(timing[field], f"evidence timing {field}")
    full_manifest = selection["full"] and partition is None
    if require_passed:
        _require(status == "passed", f"UI run status is {status!r}, not passed")
        _require(not failures, "passing UI run has failure messages")
        for journey, record in records.items():
            _require(
                record["status"] == "passed",
                f"passing UI run has non-passing record for {journey}: "
                f"{record['status']}",
            )
        if complete and full_manifest:
            _require(
                set(records) == set(manifest["journeys"]),
                "complete full verification evidence must cover every manifest journey",
            )
    xcresult_validation_seconds = 0.0
    if require_files:
        root_path = Path(root) if root is not None else Path(".")
        for journey, record in records.items():
            if cancel_event is not None and cancel_event.is_set():
                raise XcresultCancelled("UI evidence validation was cancelled")
            if record["status"] != "passed":
                continue
            output_path = Path(record["output"]["path"])
            if not output_path.is_absolute():
                output_path = root_path / output_path
            _require(
                output_path.is_file(),
                f"missing per-journey log for {journey}: {record['output']['path']}",
            )
            raw = output_path.read_bytes()
            _require(
                len(raw) == record["output"]["bytes"],
                f"byte size mismatch for per-journey log {journey}",
            )
            _require(
                sha256_bytes(raw) == record["output"]["sha256"],
                f"sha256 mismatch for per-journey log {journey}",
            )
            try:
                text = raw.decode("utf-8")
            except UnicodeDecodeError:
                _fail(f"per-journey log for {journey} is not UTF-8")
            problem = validate_journey_output(
                journey, record["returncode"], text
            )
            _require(
                problem is None,
                f"per-journey log for {journey} failed validation: {problem}",
            )
            bundle_path = Path(record["result_bundle"]["path"])
            if not bundle_path.is_absolute():
                bundle_path = root_path / bundle_path
            try:
                bundle_validation = validate_xcresult_bundle(
                    bundle_path, [journey], timeout=xcresult_timeout,
                    cancel_event=cancel_event, command_runner=command_runner,
                )
            except XcresultCancelled:
                raise
            except EvidenceError as error:
                _fail(
                    f"result bundle validation failed for {journey}: {error}"
                )
            if cancel_event is not None and cancel_event.is_set():
                raise XcresultCancelled("UI evidence validation was cancelled")
            xcresult_validation_seconds += bundle_validation["elapsed_seconds"]
    if cancel_event is not None and cancel_event.is_set():
        raise XcresultCancelled("UI evidence validation was cancelled")
    return {
        "run_id": evidence["run_id"],
        "schema": EVIDENCE_SCHEMA,
        "partition_id": None if partition is None else partition["id"],
        "assigned": plan["assigned"],
        "selection_full": selection["full"],
        "requested": requested,
        "selected": selected,
        "complete": complete,
        "plan": plan,
        "records": records,
        "timing_model": timing_model,
        "bundle_paths": bundle_paths,
        "output_paths": output_paths,
        "latency": timing,
        "xcresult_validation_seconds": round(xcresult_validation_seconds, 3),
    }


def write_evidence(path, evidence):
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
            json.dump(evidence, handle, indent=2, sort_keys=True)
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
    return target


def load_evidence(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as error:
        _fail(f"cannot read UI evidence {path}: {error}")
    try:
        payload = json.loads(text)
    except (TypeError, ValueError) as error:
        _fail(f"malformed UI evidence JSON {path}: {error}")
    _require(isinstance(payload, dict), f"UI evidence {path} must be a JSON object")
    return payload
