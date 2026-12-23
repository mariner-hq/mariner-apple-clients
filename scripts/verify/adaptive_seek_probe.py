#!/usr/bin/env python3
"""Isolated real-AVPlayer HLS timeline tap/drag probe.

This is intentionally separate from ui_fixture.py and the 24 journey gate. It
uses its own fixture account (seekprobe), a bounded HLS playlist window, and a
dedicated XCUITest class so the existing adaptive journey and its strict
one-reader sign-out postcondition stay unchanged.

The bounded EVENT playlist serves the same contiguous fMP4 media timeline at
media time zero for every anchor, matching the server contract that an anchored
transcode exposes player time zero while the app maps content time as
session.start_seconds + player time. It therefore verifies seekability,
content-clock ticks and reader cleanup, not visual frame identity at the
anchor.
"""
import json
import math
import os
import re
import sys
import threading
import time
import uuid
from urllib.parse import parse_qs, urlsplit

import ui_fixture

PROBE_TEST_CLASS = "AdaptiveSeekProbeTests"
PROBE_TEST_METHOD = "testAdaptiveSeekTimelineTapAndDragProbe"
PROBE_DRAG_TEST_METHOD = "testAdaptiveSeekTimelineDragProbe"
PROBE_USERNAME = "seekprobe"
PROBE_PASSWORD = "seekprobe123"
PROBE_DURATION = 60.0
PROBE_SEGMENT_SECONDS = 4.0
PROBE_WINDOW_SEGMENTS = 3
PROBE_WINDOW_SECONDS = PROBE_SEGMENT_SECONDS * PROBE_WINDOW_SEGMENTS
PROBE_ITEM_ENDPOINTS = {
    "/api/v1/items/6",
    "/api/v1/items/6/hls",
    "/api/v1/items/6/technical-info",
    "/api/v1/items/6/playback-state",
    "/api/v1/items/6/next-up",
    "/api/v1/items/6/subtitles",
    "/api/v1/items/6/markers",
    "/api/v1/items/6/trickplay",
}


class ProbeFixture(ui_fixture.Fixture):
    def __init__(self):
        super().__init__(["testAdaptivePlaybackAndRotation"])
        self.RequestHandlerClass = ProbeHandler
        self.accounts[PROBE_USERNAME] = ui_fixture.Account(
            PROBE_USERNAME,
            PROBE_PASSWORD,
            "Seek Probe Viewer",
            "Restored Seek Probe Viewer",
            ["login", "restore"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(
                hls_starts=[],
                hls_rejections=[],
                media_rejections=[],
                playback_saves=[],
                item_6_reads=0,
            ),
        )
        self.probe_account = self.accounts[PROBE_USERNAME]
        self.probe_sessions = {}
        self.probe_starts = []
        self.probe_deletes = []
        self.probe_events = []
        self.probe_media_rejections = []
        self.probe_delete_rejections = []
        self.probe_playback_saves = []

    def window_playlist(self):
        lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:4",
            "#EXT-X-PLAYLIST-TYPE:EVENT",
            "#EXT-X-MEDIA-SEQUENCE:0",
            '#EXT-X-MAP:URI="init.mp4"',
        ]
        for index in range(PROBE_WINDOW_SEGMENTS):
            lines.extend(["#EXTINF:4.000,", f"segment_{index}.m4s"])
        # This fixture never appends another segment. Close the EVENT so
        # AVPlayer can seek across all 12 seconds instead of withholding the
        # live edge (three target durations, the entire fixture window).
        lines.append("#EXT-X-ENDLIST")
        return "\n".join(lines) + "\n"

    def verify_probe(self):
        account = self.probe_account
        if self.credential_mismatches:
            raise RuntimeError(
                f"Credential isolation violations: {self.credential_mismatches}"
            )
        if account.events != ["login", "restore"]:
            raise RuntimeError(f"Unexpected probe session lifecycle: {account.events}")
        if account.auth_requests != [("GET", "/api/v1/auth/me", 200)]:
            raise RuntimeError(f"Unexpected probe auth requests: {account.auth_requests}")
        if account.failed_item_requests or account.unauthorized_requests:
            raise RuntimeError(
                f"Unexpected probe item/auth failures: "
                f"{account.failed_item_requests} {account.unauthorized_requests}"
            )
        for other in self.accounts.values():
            if other.username != PROBE_USERNAME and other.touched:
                raise RuntimeError(f"Probe touched unrelated account: {other.username}")
        state = account.state
        if state.get("hls_rejections") or state.get("media_rejections"):
            raise RuntimeError(
                f"Rejected probe HLS requests: {state.get('hls_rejections')} "
                f"{state.get('media_rejections')}"
            )
        if self.probe_media_rejections or self.probe_delete_rejections:
            raise RuntimeError(
                f"Unauthenticated probe requests: {self.probe_media_rejections} "
                f"{self.probe_delete_rejections}"
            )
        if len(self.probe_starts) != 3:
            raise RuntimeError(
                "Expected initial plus two out-of-window HLS readers, got "
                f"{self.probe_starts}"
            )
        starts = self.probe_starts
        initial, forward, backward = starts
        if abs(initial["start_seconds"]) > 0.75:
            raise RuntimeError(f"Initial HLS anchor was not zero: {initial}")
        if forward["start_seconds"] <= PROBE_WINDOW_SECONDS + 1.0:
            raise RuntimeError(
                f"Forward tap did not land outside the bounded window "
                f"({PROBE_WINDOW_SECONDS}s): {forward}"
            )
        if not 0.0 <= backward["start_seconds"] < forward["start_seconds"] - 1.0:
            raise RuntimeError(
                f"Backward drag did not re-anchor below the forward window: {backward}"
            )
        session_ids = [entry["session_id"] for entry in starts]
        reader_ids = [entry["reader"] for entry in starts]
        if len(set(session_ids)) != len(session_ids):
            raise RuntimeError(f"Duplicate HLS session ids: {session_ids}")
        if len(set(reader_ids)) != len(reader_ids):
            raise RuntimeError(f"Reader ids were not fresh: {reader_ids}")
        if set(self.probe_sessions) != set(session_ids):
            raise RuntimeError("HLS session registry mismatch")
        expected_events = [
            ("start", session_ids[0], reader_ids[0]),
            ("delete", session_ids[0], reader_ids[0]),
            ("start", session_ids[1], reader_ids[1]),
            ("delete", session_ids[1], reader_ids[1]),
            ("start", session_ids[2], reader_ids[2]),
            ("delete", session_ids[2], reader_ids[2]),
        ]
        if self.probe_events != expected_events:
            raise RuntimeError(
                f"Expected delete-before-replacement reader lifecycle: "
                f"{self.probe_events} != {expected_events}"
            )
        if len(self.probe_deletes) != 3:
            raise RuntimeError(f"Expected three authenticated releases: {self.probe_deletes}")
        for delete in self.probe_deletes:
            if not delete["authenticated"]:
                raise RuntimeError(f"Unauthenticated HLS release: {delete}")
            session = self.probe_sessions.get(delete["session_id"])
            if session is None or delete["reader"] != session["reader"]:
                raise RuntimeError(f"Release did not match its reader: {delete}")
            if not session["released"]:
                raise RuntimeError(f"Session was not marked released: {delete}")
        if any(not session["released"] for session in self.probe_sessions.values()):
            raise RuntimeError(
                "Probe left an orphan HLS reader: "
                f"{[s for s in self.probe_sessions.values() if not s['released']]}"
            )
        required_media = {"master.m3u8", "video.m3u8", "init.mp4", "segment_0.m4s"}
        for session in self.probe_sessions.values():
            missing = sorted(required_media - session["media"])
            if missing:
                raise RuntimeError(
                    f"Probe session {session['id']} missed authenticated media {missing}"
                )
            if session["unauthorized_media"]:
                raise RuntimeError(
                    f"Probe session {session['id']} saw unauthenticated media requests"
                )
        saves = self.probe_playback_saves
        if len(saves) < 3:
            raise RuntimeError(f"Expected saved playback ticks after seeks: {saves}")
        for save in saves:
            if not math.isfinite(save["position"]) or not 0.0 <= save["position"] <= PROBE_DURATION:
                raise RuntimeError(f"Invalid saved probe playback position: {save}")
            if save["duration"] != PROBE_DURATION:
                raise RuntimeError(f"Unexpected saved probe duration: {save}")
        for start in starts[1:]:
            anchor = start["start_seconds"]
            if not any(anchor - 0.25 <= save["position"] <= anchor + 8.0 for save in saves):
                raise RuntimeError(
                    f"No saved played position after ticks for anchored session {start}: {saves}"
                )
        if "pattern.mp4" in self.media_requests:
            raise RuntimeError("Probe unexpectedly used direct playback")
        if state.get("item_6_reads", 0) != 1:
            raise RuntimeError(
                f"Expected one item load across the probe: {state.get('item_6_reads')}"
            )


class ProbeHandler(ui_fixture.Handler):
    def probe_account(self):
        account = self.account()
        if account is None:
            return None
        return account if account.username == PROBE_USERNAME else None

    def send_probe_media(self, name, content_type, data, session):
        start, end = 0, len(data) - 1
        requested = self.headers.get("Range")
        if requested:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", requested)
            if not match:
                return self.send_error(416)
            start = int(match[1])
            end = min(end, int(match[2] or end))
            if start > end:
                return self.send_error(416)
        self.send_response(206 if requested else 200)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(end - start + 1))
        if requested:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data[start:end + 1])

    def handle_probe_hls_media(self, path):
        parts = [part for part in path.split("/") if part]
        # api v1 hls <session_id> <file...>
        if len(parts) < 5 or parts[:3] != ["api", "v1", "hls"]:
            return self.send_error(404)
        session_id = parts[3]
        name = "/".join(parts[4:])
        session = self.server.probe_sessions.get(session_id)
        if session is None or session["released"]:
            return self.send_error(404)
        account = self.account(requires_device=False)
        authenticated = account is self.server.probe_account
        if not authenticated:
            session["unauthorized_media"].append(name)
            self.server.probe_media_rejections.append(
                dict(session_id=session_id, name=name, authenticated=False)
            )
            return self.reply(dict(code="unauthorized", message="authentication required"), 401)
        session["media"].add(name)
        if name == "master.m3u8":
            body = (
                "#EXTM3U\n#EXT-X-VERSION:7\n"
                "#EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=320x180\nvideo.m3u8\n"
            ).encode()
            return self.send_probe_media(name, "application/vnd.apple.mpegurl", body, session)
        if name == "video.m3u8":
            body = self.server.window_playlist().encode()
            return self.send_probe_media(name, "application/vnd.apple.mpegurl", body, session)
        allowed = {"init.mp4"} | {f"segment_{index}.m4s" for index in range(PROBE_WINDOW_SEGMENTS)}
        if name not in allowed or name not in self.server.assets:
            return self.send_error(404)
        mime, data = self.server.assets[name]
        return self.send_probe_media(name, mime, data, session)

    def handle_probe_api_get(self, path, query, account):
        state = account.state
        if path == "/api/v1/items/6/hls":
            parsed = parse_qs(query, keep_blank_values=True)
            readers = parsed.get("client_session_id", [])
            starts = parsed.get("start_seconds", [])
            if len(readers) != 1 or len(starts) != 1 or not readers[0]:
                state["hls_rejections"].append(dict(query=query))
                return self.send_error(400, "Unexpected probe HLS start query")
            try:
                start_seconds = float(starts[0])
            except ValueError:
                state["hls_rejections"].append(dict(query=query))
                return self.send_error(422, "Invalid start_seconds")
            if (
                not math.isfinite(start_seconds)
                or not 0.0 <= start_seconds <= PROBE_DURATION
            ):
                state["hls_rejections"].append(dict(query=query))
                return self.send_error(422, "Out-of-range start_seconds")
            reader = readers[0]
            if any(session["reader"] == reader for session in self.server.probe_sessions.values()):
                state["hls_rejections"].append(dict(query=query, reason="duplicate reader"))
                return self.send_error(400, "Reader id must be fresh")
            session_id = str(uuid.uuid4())
            entry = dict(
                id=session_id,
                start_seconds=start_seconds,
                reader=reader,
                released=False,
                media=set(),
                unauthorized_media=[],
            )
            self.server.probe_sessions[session_id] = entry
            start_record = dict(
                session_id=session_id,
                start_seconds=start_seconds,
                reader=reader,
                raw_start=starts[0],
            )
            self.server.probe_starts.append(start_record)
            self.server.probe_events.append(("start", session_id, reader))
            state["hls_starts"].append(start_record)
            return self.reply(dict(
                session_id=session_id,
                master_playlist_url=f"/api/v1/hls/{session_id}/master.m3u8",
                active_tiers=["source"],
                duration_seconds=PROBE_DURATION,
                start_seconds=start_seconds,
            ))
        if path == "/api/v1/items/6":
            movie = next(item for item in self.server.movies if item["id"] == "6")
            state["item_6_reads"] = state.get("item_6_reads", 0) + 1
            return self.reply(dict(movie, duration_seconds=60, runtime=1, position_seconds=0))
        if path == "/api/v1/items/6/technical-info":
            return self.reply(dict(probe_state="ok", summary=dict(
                container="matroska",
                video_codec="h264",
                audio_codec="aac",
                duration_seconds=PROBE_DURATION,
                created_at=1,
                updated_at=2,
            )))
        if path == "/api/v1/items/6/playback-state":
            return self.reply(dict(code="not_found", message="No playback state"), 404)
        if path == "/api/v1/items/6/next-up":
            return self.reply("", 204)
        if path == "/api/v1/items/6/subtitles":
            return self.reply([])
        if path == "/api/v1/items/6/markers":
            return self.reply(dict(markers=[], analysis_status="completed"))
        if path == "/api/v1/items/6/trickplay":
            return self.send_error(404)
        return self.send_error(404)

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        if path.startswith("/api/v1/hls/"):
            return self.handle_probe_hls_media(path)
        if path in PROBE_ITEM_ENDPOINTS:
            account = self.account()
            if account is None:
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            if account.username == PROBE_USERNAME:
                return self.handle_probe_api_get(path, url.query, account)
        return super().do_GET()

    def do_PUT(self):
        url = urlsplit(self.path)
        if url.path == "/api/v1/items/6/playback-state":
            account = self.account()
            if account is None:
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            if account.username == PROBE_USERNAME:
                body = self.json_body()
                position = body.get("position_seconds")
                duration = body.get("duration_seconds")
                if (
                    not isinstance(position, (int, float))
                    or not math.isfinite(position)
                    or not 0.0 <= position <= PROBE_DURATION
                    or duration != PROBE_DURATION
                ):
                    return self.send_error(422, "Unexpected probe playback state")
                save = dict(position=float(position), duration=float(duration))
                self.server.probe_playback_saves.append(save)
                account.state["playback_saves"].append(save)
                return self.reply("", 204)
        return super().do_PUT()

    def do_DELETE(self):
        url = urlsplit(self.path)
        path = url.path
        if path.startswith("/api/v1/hls/"):
            session_id = path.rsplit("/", 1)[-1]
            session = self.server.probe_sessions.get(session_id)
            if session is not None:
                account = self.account()
                authenticated = account is self.server.probe_account
                query = parse_qs(url.query)
                readers = query.get("client_session_id", [])
                record = dict(
                    session_id=session_id,
                    authenticated=authenticated,
                    reader=readers[0] if len(readers) == 1 else None,
                    query=query,
                    released_before=session["released"],
                )
                self.server.probe_deletes.append(record)
                if not authenticated:
                    self.server.probe_delete_rejections.append(record)
                    return self.reply(dict(code="unauthorized", message="authentication required"), 401)
                if session["released"] or readers != [session["reader"]]:
                    self.server.probe_delete_rejections.append(record)
                    return self.send_error(400, "Unexpected reader release")
                session["released"] = True
                record["authenticated"] = True
                self.server.probe_events.append(("delete", session_id, session["reader"]))
                return self.reply("", 204)
        return super().do_DELETE()


def run():
    drag_only = "--drag-only" in sys.argv[1:]
    test_method = PROBE_DRAG_TEST_METHOD if drag_only else PROBE_TEST_METHOD
    test_label = "drag-only adaptive seek probe" if drag_only else "adaptive seek probe"
    runtimes = json.loads(ui_fixture.simctl("list", "runtimes", "-j"))["runtimes"]
    runtime = max(
        (item for item in runtimes if item["isAvailable"] and item["name"].startswith("iOS ")),
        key=lambda item: tuple(map(int, item["version"].split("."))),
    )
    model = os.getenv("MARINER_UI_MODEL")
    phone = next(
        device for device in runtime["supportedDeviceTypes"]
        if (device["name"] == model if model else device["productFamily"] == "iPhone")
    )
    udid = ui_fixture.simctl("create", "Mariner Adaptive Seek Probe", phone["identifier"], runtime["identifier"])
    derived_data = os.getenv("MARINER_UI_DERIVED_DATA") or ".build/DerivedDataAdaptiveSeekProbe"
    print(f"Owned disposable simulator: {udid} ({phone.get('name', phone['identifier'])}, {runtime['name']})", flush=True)
    try:
        with ProbeFixture() as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                base_command = [
                    "xcodebuild",
                    "-project", "Mariner.xcodeproj",
                    "-scheme", "MarinerUITests",
                    "-destination", f"platform=iOS Simulator,id={udid}",
                    "-parallel-testing-enabled", "NO",
                    "-derivedDataPath", derived_data,
                    "CODE_SIGN_IDENTITY=-",
                ]
                environment = dict(
                    os.environ,
                    TEST_RUNNER_MARINER_FIXTURE_DEVICE=udid,
                    TEST_RUNNER_MARINER_FIXTURE_PORT=str(server.server_port),
                )
                print(f"Building MarinerUITests for the isolated {test_label}...", flush=True)
                build = ui_fixture.subprocess.run([*base_command, "build-for-testing"], env=environment)
                if build.returncode != 0:
                    raise RuntimeError(f"Probe build failed with status {build.returncode}")
                timeout = ui_fixture.parse_journey_timeout(os.environ)
                result = ui_fixture.run_bounded_command(
                    [
                        *base_command,
                        f"-only-testing:MarinerUITests/{PROBE_TEST_CLASS}/{test_method}",
                        "test-without-building",
                    ],
                    env=environment,
                    label=test_label,
                    timeout=timeout,
                    progress_interval=ui_fixture.JOURNEY_PROGRESS_INTERVAL,
                )
                if result.timed_out:
                    raise RuntimeError(result.problem or "Probe timed out")
                output = result.output or ""
                if result.returncode != 0:
                    raise RuntimeError(f"Probe failed with status {result.returncode}")
                records = re.findall(
                    rf"Test Case '-\[MarinerUITests\.{PROBE_TEST_CLASS} (test\w+)\]' "
                    r"(?:passed|failed|skipped) \(",
                    output,
                )
                if (
                    records != [test_method]
                    or "Executed 1 test, with 0 failures (0 unexpected) in " not in output
                    or not re.search(r"\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*", output)
                ):
                    raise RuntimeError(
                        "Probe output did not report exactly one passing probe test: "
                        f"records={records}"
                    )
                deadline = time.monotonic() + 3.0
                while time.monotonic() < deadline and not all(
                    session["released"] for session in server.probe_sessions.values()
                ):
                    time.sleep(0.1)
                server.verify_probe()
                print(
                    f"Probe verified: starts={server.probe_starts} deletes={server.probe_deletes} "
                    f"saves={server.probe_playback_saves}",
                    flush=True,
                )
            finally:
                server.shutdown()
                thread.join()
    finally:
        ui_fixture.delete_owned_simulator(udid, owned_udid=udid)
        print(f"Deleted owned disposable simulator: {udid}", flush=True)


if __name__ == "__main__":
    try:
        run()
    except Exception as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise
