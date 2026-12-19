"""Run MarinerUITests with a disposable iPhone and a loopback-only Mariner fixture."""
import json
import os
import re
import secrets
import subprocess
import tempfile
import threading
import uuid
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlsplit


def viewer(name, username, theme_id=None):
    profile = dict(id=f"p-{username}", display_name=name, kind="standard", created_at=1, updated_at=2)
    if theme_id is not None:
        profile["theme_id"] = theme_id
    return dict(id=f"u-{username}", username=username, display_name=name, is_admin=False,
                profile=profile, created_at=1, updated_at=2)


def activity_entries():
    names = ["playback.first_light"]
    names.extend(f"library.scan_{n:02d}" for n in range(2, 51))
    names.append("playback.last_beacon")
    return [
        dict(id=f"activity-{index + 1:02d}", event_name=name,
             event_data=dict(event=name), created_at=1_700_000_000 - index * 60)
        for index, name in enumerate(names)
    ]


THEME_LAYOUT = dict(
    nav="top", navSet="full", targets="standard", density="comfortable", content="wide",
    hero="cinema", cards="poster", motion="full", chrome="glass", focus="subtle",
    typeScale="standard",
)
DARK_TOKENS = {
    "accent-sea-glass": "#14b8a6",
    "background": "#131314",
    "color-scheme": "dark",
    "error": "#ffb4ab",
    "maritime-inner": "#1a2235",
    "maritime-outer": "#0b1220",
    "on-media": "#f8fafc",
    "on-primary": "#2a3040",
    "on-surface": "#e5e2e3",
    "on-surface-variant": "#c6c6cc",
    "outline": "#909096",
    "outline-variant": "#45474c",
    "overlay-scrim": "rgba(0, 0, 0, 0.7)",
    "primary-container": "#0b1220",
    "surface-container": "#201f21",
    "surface-container-high": "#2a2a2b",
    "surface-container-highest": "#353436",
    "surface-container-low": "#1b1b1d",
    "surface-container-lowest": "#0e0e0f",
    "surface-variant": "#353436",
    "text-foam": "#f8fafc",
    "text-muted": "#94a3b8",
    "warning": "#fbbf24",
}
LIGHT_TOKENS = {
    "accent-sea-glass": "#115e59",
    "background": "#f8fafc",
    "color-scheme": "light",
    "error": "#b91c1c",
    "maritime-inner": "#e2e8f0",
    "maritime-outer": "#f8fafc",
    "on-media": "#f8fafc",
    "on-primary": "#ffffff",
    "on-surface": "#0f172a",
    "on-surface-variant": "#475569",
    "outline": "#64748b",
    "outline-variant": "#cbd5e1",
    "overlay-scrim": "rgba(15, 23, 42, 0.65)",
    "primary-container": "#ccfbf1",
    "surface-container": "#f1f5f9",
    "surface-container-high": "#e2e8f0",
    "surface-container-highest": "#cbd5e1",
    "surface-container-low": "#f8fafc",
    "surface-container-lowest": "#ffffff",
    "surface-variant": "#e2e8f0",
    "text-foam": "#0f172a",
    "text-muted": "#475569",
    "warning": "#b45309",
}
THEME_CATALOG = [
    dict(id="mariner-dark", name="Mariner Dark",
         description="The default dark-first Mariner appearance.",
         source="builtin", active=True),
    dict(id="mariner-light", name="Mariner Light",
         description="The Mariner palette on a calm light canvas.",
         source="builtin", active=False),
]


def resolved_theme(theme_id):
    if theme_id == "mariner-light":
        return dict(
            schema=1, id="mariner-light", name="Mariner Light",
            description="The Mariner palette on a calm light canvas.",
            tokens=LIGHT_TOKENS, layout=THEME_LAYOUT,
            capabilities=dict(showRatingText=True),
        )
    return dict(
        schema=1, id="mariner-dark", name="Mariner Dark",
        description="The default dark-first Mariner appearance.",
        tokens=DARK_TOKENS, layout=THEME_LAYOUT,
        capabilities=dict(showRatingText=True),
    )


def boot_script(theme, engine_enabled):
    payload = json.dumps(theme, separators=(",", ":"))
    flag = "true" if engine_enabled else "false"
    return (
        f"(function(){{var t={payload};var r=document.documentElement;"
        f"window.__MARINER_THEME_ENGINE__={flag};window.__MARINER_THEME__=t;}})();"
    )


class Account:
    def __init__(self, username, password, login_name, restored_name, expected_events,
                 *, activity=None, expected_activity_requests=None,
                 fail_item_requests=None, fail_activity_pages=None,
                 restore_unauthorized=False, theme_engine=None,
                 expected_auth_requests=None, expected_theme_requests=None):
        self.username = username
        self.home_requests = 0
        self.password = password
        self.login_name = login_name
        self.restored_name = restored_name
        self.token = secrets.token_hex()
        self.device = secrets.token_hex()
        self.events = []
        self.expected_events = expected_events
        self.activity = activity or []
        self.activity_requests = []
        self.expected_activity_requests = expected_activity_requests or []
        self.fail_item_requests = dict(fail_item_requests or {})
        self.failed_item_requests = 0
        self.fail_activity_pages = dict(fail_activity_pages or {})
        self.restore_unauthorized = restore_unauthorized
        self.token_expired = False
        self.theme_engine = theme_engine
        self.profile_theme_id = None
        self.auth_requests = []
        self.expected_auth_requests = expected_auth_requests
        self.theme_requests = []
        self.expected_theme_requests = expected_theme_requests


def accounts():
    return {
        "cinema": Account(
            "cinema", "cinema123", "Cinema Viewer", "Restored Cinema Viewer",
            ["login", "restore", "logout"],
            fail_item_requests={"6": 1},
        ),
        "adaptive": Account(
            "adaptive", "adaptive123", "Adaptive Viewer", "Restored Adaptive Viewer",
            ["login", "restore", "logout"],
        ),
        "viewer": Account(
            "viewer", "demo123", "Fixture Viewer", "Restored Viewer",
            ["rejected", "login", "restore", "restore", "logout"],
        ),
        "recovery": Account(
            "recovery", "recover123", "Recovery Viewer", "Restored Recovery Viewer",
            ["rejected", "login", "restore", "logout"],
            fail_item_requests={"7": 1},
        ),
        "rotator": Account(
            "rotator", "rotate123", "Rotation Viewer", "Restored Rotation Viewer",
            ["login", "restore", "logout"],
        ),
        "navigator": Account(
            "navigator", "navigate123", "Navigation Viewer", "Restored Navigation Viewer",
            ["login", "restore", "logout"],
        ),
        "activity": Account(
            "activity", "activity123", "Activity Viewer", "Restored Activity Viewer",
            ["login", "restore", "logout"],
            activity=activity_entries(),
            expected_activity_requests=[(0, 50), (1, 50), (1, 50)],
            fail_activity_pages={1: 1},
        ),
        "password": Account(
            "password", "original123", "Password Viewer", "Restored Password Viewer",
            ["login", "restore", "restore", "restore", "logout"],
            expected_auth_requests=[
                ("GET", "/api/v1/auth/me", 200),
                ("PUT", "/api/v1/me/password", 401),
                ("GET", "/api/v1/auth/me", 200),
                ("GET", "/api/v1/auth/me", 200),
            ],
        ),
        "expiring": Account(
            "expiring", "expire123", "Expiring Viewer", "Restored Expiring Viewer",
            ["login", "expired"],
            restore_unauthorized=True,
            expected_auth_requests=[("GET", "/api/v1/auth/me", 401)],
        ),
        "successor": Account(
            "successor", "success123", "Second Viewer", "Restored Second Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
        ),
        "unthemed": Account(
            "unthemed", "unthemed123", "Disabled Theme Viewer", "Restored Disabled Theme Viewer",
            ["login", "restore", "logout"],
            theme_engine=False,
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            expected_theme_requests=[
                ("GET", "/api/v1/theme/boot.js", 200, None),
                ("GET", "/api/v1/theme/boot.js", 200, None),
            ],
        ),
        "themer": Account(
            "themer", "themer123", "Theme Viewer", "Restored Theme Viewer",
            ["login", "restore", "logout"],
            theme_engine=True,
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            expected_theme_requests=[
                ("GET", "/api/v1/theme/boot.js", 200, None),
                ("GET", "/api/v1/themes", 200, None),
                ("PUT", "/api/v1/me/theme", 200, "mariner-light"),
                ("GET", "/api/v1/theme/boot.js", 200, None),
                ("GET", "/api/v1/theme/boot.js", 200, None),
                ("GET", "/api/v1/themes", 200, None),
            ],
        ),
    }


def playback_assets(only):
    assets = {}
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        command = ["xcrun", "swift", "-swift-version", "6", "-warnings-as-errors",
                   "scripts/verify/PlaybackFixture.swift"]
        if not only or only == "testDirectPlaybackAndRotation":
            path = root / "pattern.mp4"
            subprocess.run([*command, str(path)], check=True, timeout=90)
            assets["pattern.mp4"] = ("video/mp4", path.read_bytes())
        if not only or only == "testAdaptivePlaybackAndRotation":
            subprocess.run([*command, folder, "--hls"], check=True, timeout=90)
            playlist = "application/vnd.apple.mpegurl"
            assets["master.m3u8"] = (playlist, (
                "#EXTM3U\n#EXT-X-VERSION:7\n"
                "#EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=320x180\nvideo.m3u8\n"
            ).encode())
            lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:4",
                     "#EXT-X-PLAYLIST-TYPE:VOD", '#EXT-X-MAP:URI="init.mp4"']
            assets["init.mp4"] = ("video/mp4", (root / "init.mp4").read_bytes())
            for index in range(15):
                name = f"segment_{index}.m4s"
                lines.extend(["#EXTINF:4.000,", name])
                assets[name] = ("video/iso.segment", (root / name).read_bytes())
            lines.append("#EXT-X-ENDLIST")
            assets["video.m3u8"] = (playlist, ("\n".join(lines) + "\n").encode())
    return assets


class Fixture(HTTPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.accounts = accounts()
        self.assets = playback_assets(os.getenv("MARINER_UI_ONLY_TEST"))
        self.media_requests = set()
        self.saved_positions = {}
        self.hls_id = str(uuid.uuid4())
        self.hls_path = f"/api/v1/hls/{self.hls_id}"
        self.hls_reader = None
        self.hls_released = False
        self.credential_mismatches = []
        self.art = {}
        if folder := os.getenv("MARINER_UI_ART"):
            self.art = {f"/api/v1/images/{n}": (Path(folder) / f"{n}.jpg").read_bytes()
                        for n in (0, 1, 3, 6, 7, 8, 10, 11, 12) if (Path(folder) / f"{n}.jpg").is_file()}
        self.movies = [
            dict(id=str(n), library_id="films", title=title, year=year, favorited=False,
                 poster_url=f"/api/v1/images/{n}")
            for n, title, year in [(6, "Interstellar", 2014), (7, "Dune: Part Two", 2024),
                                   (8, "Blade Runner 2049", 2017), (10, "Oppenheimer", 2023),
                                   (11, "Inception", 2010)]
        ]
        self.movies[0].update(backdrop_url="/api/v1/images/0", runtime=169, content_rating="PG-13",
                              duration_seconds=10140, position_seconds=4080,
                              genres=[dict(id="sf", name="Science fiction"), dict(id="drama", name="Drama")],
                              cast=[dict(id="cast1", person_id="actor1", name="Matthew McConaughey",
                                         character_name="Cooper", billing_order=0, headshot_url="/api/v1/images/12")],
                              overview="A pilot leaves his family behind to cross a wormhole in search of a new home for humanity.")
        self.technical_info = dict(
            probe_state="ok",
            summary=dict(container="mp4", video_codec="h264", audio_codec="aac",
                         duration_seconds=3600, created_at=1, updated_at=2),
        )
        self.show = dict(id="orbit", library_id="series", title="Far Orbit", year=2025,
                         backdrop_url="/api/v1/images/3", poster_url="/api/v1/images/1", average_runtime=48,
                         overview="An orbital survey crew receives a message from a station that went dark ten years ago.")
        self.season = dict(id="orbit1", show_id="orbit", season_number=1, year=2025,
                           poster_url="/api/v1/images/1", backdrop_url="/api/v1/images/3",
                           overview="The crew leaves Earth for the outer relay.")

    def verify(self, only):
        exercised = [account for account in self.accounts.values()
                     if account.events or account.activity_requests
                     or account.auth_requests or account.theme_requests]
        if not exercised:
            raise RuntimeError("No fixture account was exercised")
        if not only and len(exercised) != len(self.accounts):
            raise RuntimeError("Not every fixture account completed its journey")
        for username in ("cinema", "adaptive"):
            if self.accounts[username] in exercised and self.saved_positions.get(username, 0) < 9:
                raise RuntimeError(f"Expected a saved forward seek for {username}")
        if self.accounts["cinema"] in exercised and "pattern.mp4" not in self.media_requests:
            raise RuntimeError("Expected authenticated direct playback")
        if self.accounts["adaptive"] in exercised:
            expected = {"master.m3u8", "video.m3u8", "init.mp4", "segment_0.m4s"}
            if not self.hls_released or not expected.issubset(self.media_requests):
                raise RuntimeError("Missing authenticated HLS resources or reader release")
        if self.credential_mismatches:
            raise RuntimeError(
                f"Credential isolation violations: {self.credential_mismatches}"
            )
        for account in exercised:
            if account.events != account.expected_events:
                raise RuntimeError(
                    f"Unexpected session lifecycle for {account.username}: {account.events}"
                )
            if account.activity_requests != account.expected_activity_requests:
                raise RuntimeError(
                    f"Unexpected activity requests for {account.username}: {account.activity_requests}"
                )
            if account.fail_item_requests and account.failed_item_requests != 1:
                raise RuntimeError(
                    f"Unexpected item failures for {account.username}: {account.failed_item_requests}"
                )
            if (account.expected_auth_requests is not None
                    and account.auth_requests != account.expected_auth_requests):
                raise RuntimeError(
                    f"Unexpected auth requests for {account.username}: {account.auth_requests}"
                )
            if (account.expected_theme_requests is not None
                    and account.theme_requests != account.expected_theme_requests):
                raise RuntimeError(
                    f"Unexpected theme requests for {account.username}: {account.theme_requests}"
                )


class Handler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass  # Never record credentials or request bodies.

    def reply(self, body, status=200, cookie=None):
        script = isinstance(body, str)
        data = (body if script else json.dumps(body)).encode()
        self.send_response(status)
        if data:
            self.send_header("Content-Type", "application/javascript" if script else "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if cookie:
            self.send_header("Set-Cookie", f"mariner_device={cookie}; Path=/; HttpOnly")
        self.end_headers()
        self.wfile.write(data)

    def account(self, *, requires_device=True):
        authorization = self.headers.get("Authorization", "")
        if not authorization.startswith("Bearer "):
            return None
        token = authorization.removeprefix("Bearer ")
        account = next(
            (item for item in self.server.accounts.values()
             if secrets.compare_digest(item.token, token)),
            None,
        )
        if account is None:
            return None
        device = self.headers.get("X-Mariner-Device")
        if (requires_device or device is not None) and device != account.device:
            self.server.credential_mismatches.append((account.username, self.command, urlsplit(self.path).path))
            return None
        if "login" not in account.events or "logout" in account.events or account.token_expired:
            return None
        return account

    def do_POST(self):
        if self.path == "/api/v1/browse":
            if self.account() is None:
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body.get("scope") != {"kind": "genre", "id": "sf"} or body.get("limit") != 24:
                return self.send_error(400, "Unexpected related movie scope")
            entries = [dict(kind="movie", item=movie) for movie in self.server.movies]
            return self.reply(dict(items=entries, total=len(entries), offset=0, limit=24))
        if self.path == "/api/v1/auth/login":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            username = body.get("username")
            account = self.server.accounts.get(username)
            if account is None or body.get("password") != account.password:
                if account is not None:
                    account.events.append("rejected")
                return self.reply(dict(code="unauthorized", message="invalid username or password"), 401)
            account.events.append("login")
            return self.reply(
                dict(token=account.token, user=viewer(
                    account.login_name, account.username, account.profile_theme_id
                )),
                cookie=account.device,
            )
        if self.path == "/api/v1/auth/logout":
            account = self.account()
            if account is not None:
                account.events.append("logout")
                return self.reply("")
        self.send_error(404)

    def do_PUT(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length else b"{}"
        body = json.loads(raw)
        if self.path == "/api/v1/items/6/playback-state":
            account = self.account()
            if account is None or account.username not in ("cinema", "adaptive"):
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            position = body.get("position_seconds")
            if not isinstance(position, (float, int)) or not 0 <= position <= 60 or body.get("duration_seconds") != 60:
                return self.send_error(422, "Unexpected playback position or duration")
            if position < 3:
                return self.reply("", 204)
            self.server.saved_positions[account.username] = position
            return self.reply(dict(media_item_id="6", position_seconds=position, duration_seconds=60,
                                   completed=position >= 57, updated_at=1_700_000_001))
        if self.path == "/api/v1/me/password":
            account = self.account()
            if account is None:
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            if account.username == "password" and body == {
                "current_password": "wrongcurrent123", "new_password": "replacement123"
            }:
                account.auth_requests.append(("PUT", self.path, 401))
                return self.reply(
                    dict(code="unauthorized", message="invalid username or password"), 401
                )
            account.auth_requests.append(("PUT", self.path, 400))
            return self.send_error(400, "Unexpected password change request")
        if self.path == "/api/v1/me/theme":
            account = self.account()
            if account is None:
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            if not account.theme_engine or body != {"theme_id": "mariner-light"}:
                account.theme_requests.append(("PUT", self.path, 400, None))
                return self.send_error(400, "Unexpected theme selection request")
            theme_id = body["theme_id"]
            account.profile_theme_id = theme_id
            account.theme_requests.append(("PUT", self.path, 200, theme_id))
            name = (account.restored_name if "restore" in account.events
                    else account.login_name)
            return self.reply(viewer(name, account.username, account.profile_theme_id)["profile"])
        self.send_error(404)

    def do_DELETE(self):
        url = urlsplit(self.path)
        if (url.path != self.server.hls_path or not self.server.hls_reader
                or self.server.hls_released or self.account() is not self.server.accounts["adaptive"]
                or parse_qs(url.query) != {"client_session_id": [self.server.hls_reader]}):
            return self.send_error(400, "Unexpected reader release")
        self.server.hls_released = True
        return self.reply("", 204)

    def serve_movie(self, name, username):
        if self.account(requires_device=False) is not self.server.accounts[username]:
            self.server.credential_mismatches.append((username, self.command, urlsplit(self.path).path))
            return self.reply(dict(code="unauthorized", message="authentication required"), 401)
        if name not in self.server.assets:
            return self.send_error(404)
        mime, data = self.server.assets[name]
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
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(end - start + 1))
        if requested:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.end_headers()
        self.server.media_requests.add(name)
        self.wfile.write(data[start:end + 1])

    def do_GET(self):
        if self.path == "/api/v1/items/6/stream":
            return self.serve_movie("pattern.mp4", "cinema")
        url = urlsplit(self.path)
        if url.path.startswith(self.server.hls_path + "/") and self.server.hls_reader:
            return self.serve_movie(url.path.removeprefix(self.server.hls_path + "/"), "adaptive")
        # Image and boot script requests carry the bearer token alone.
        resource = (self.path.startswith("/api/v1/images/")
                    or self.path in ("/api/v1/locale/boot.js", "/api/v1/theme/boot.js"))
        account = self.account(requires_device=not resource)
        if account is None:
            return self.reply(dict(code="unauthorized", message="authentication required"), 401)
        if account.username == "adaptive" and url.path == "/api/v1/items/6/hls":
            query = parse_qs(url.query)
            reader = query.get("client_session_id", [])
            if self.server.hls_reader or len(reader) != 1 or query.get("start_seconds") != ["0.000"]:
                return self.send_error(400, "Unexpected reader registration")
            self.server.hls_reader = reader[0]
            return self.reply(dict(session_id=self.server.hls_id, active_tiers=["source"],
                                   master_playlist_url=self.server.hls_path + "/master.m3u8",
                                   duration_seconds=60, start_seconds=0))
        if account.username in ("cinema", "adaptive"):
            if self.path == "/api/v1/items/6/technical-info":
                return self.reply(dict(probe_state="ok", summary=dict(
                    container="mp4" if account.username == "cinema" else "matroska",
                    video_codec="h264", duration_seconds=60, created_at=1, updated_at=2)))
            if self.path == "/api/v1/items/6/playback-state":
                return self.reply(dict(code="not_found", message="No playback state"), 404)
            if self.path == "/api/v1/items/6/next-up":
                return self.reply("", 204)
            if self.path == "/api/v1/items/6/subtitles":
                return self.reply([])
            if self.path == "/api/v1/items/6/markers":
                return self.reply(dict(markers=[], analysis_status="completed"))
        if self.path == "/api/v1/auth/me":
            if account.restore_unauthorized:
                account.token_expired = True
                account.events.append("expired")
                account.auth_requests.append(("GET", self.path, 401))
                return self.reply(
                    dict(code="unauthorized", message="authentication required"), 401
                )
            account.events.append("restore")
            account.auth_requests.append(("GET", self.path, 200))
            return self.reply(
                viewer(account.restored_name, account.username, account.profile_theme_id)
            )
        if self.path == "/api/v1/theme/boot.js":
            if account.theme_engine is None:
                self.send_error(404)
                return
            account.theme_requests.append(("GET", self.path, 200, None))
            theme_id = account.profile_theme_id if account.theme_engine else None
            return self.reply(boot_script(resolved_theme(theme_id), account.theme_engine))
        if self.path == "/api/v1/themes":
            if account.theme_engine is None:
                return self.reply([])
            account.theme_requests.append(("GET", self.path, 200, None))
            return self.reply(THEME_CATALOG)
        if self.path == "/api/v1/home":
            # Optimistic session restoration loads Home concurrently with
            # /auth/me. Only the viewer journey needs an initial empty feed.
            account.home_requests += 1
            if account.username != "viewer" or account.home_requests > 1:
                movies = self.server.movies
                library = dict(id="films", name="Cinema", type="movie", path="/films",
                               scan_status="idle", item_count=len(movies))
                entries = [dict(kind="movie", item=item) for item in movies]
                return self.reply(dict(libraries=[library], featured=entries[1:], continue_watching=movies[:1],
                                       up_next=[], favorites=[], recently_added=[
                                           dict(library=library, recently_added=entries)]))
            return self.reply(dict(libraries=[], featured=[], continue_watching=[], up_next=[],
                                   favorites=[], recently_added=[]))
        if self.path in self.server.art:
            data = self.server.art[self.path]
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            return self.wfile.write(data)
        for movie in self.server.movies:
            if self.path == "/api/v1/items/" + movie["id"] + "/technical-info":
                return self.reply(self.server.technical_info)
            if self.path == "/api/v1/items/" + movie["id"]:
                if account.fail_item_requests.get(movie["id"], 0) > 0:
                    account.fail_item_requests[movie["id"]] -= 1
                    account.failed_item_requests += 1
                    return self.reply(
                        dict(code="invalid", message="Title details are temporarily unavailable"), 422
                    )
                if account.username in ("cinema", "adaptive") and movie["id"] == "6":
                    return self.reply(dict(movie, duration_seconds=60, runtime=1, position_seconds=0))
                return self.reply(movie)
        if url.path == "/api/v1/activity-feed":
            query = parse_qs(url.query)
            page = int(query.get("page", ["0"])[0])
            per_page = min(int(query.get("per_page", ["50"])[0]), 100)
            account.activity_requests.append((page, per_page))
            if account.fail_activity_pages.get(page, 0) > 0:
                account.fail_activity_pages[page] -= 1
                return self.reply(
                    dict(code="invalid", message="Activity page unavailable"), 422
                )
            start = page * per_page
            items = account.activity[start:start + per_page]
            return self.reply(dict(items=items, total=len(account.activity)))
        if url.path == "/api/v1/search":
            query = parse_qs(url.query).get("q", [""])[0].lower()
            results = [dict(kind="tv", show=self.server.show, seasons=[])] if query == "orbit" else []
            return self.reply(dict(items=results, total=len(results), offset=0, limit=20, people=[]))
        if url.path == "/api/v1/shows":
            if parse_qs(url.query) != {"library_id": ["series"], "limit": ["21"]}:
                return self.send_error(400, "Unexpected related show scope")
            return self.reply([self.server.show])
        if url.path == "/api/v1/shows/orbit":
            return self.reply(dict(show=self.server.show, seasons=[self.server.season], cast=[], crew=[],
                                   companies=[], trailers=[], genres=[]))
        if url.path == "/api/v1/seasons/orbit1":
            return self.reply(dict(show=self.server.show, season=self.server.season,
                                   cast=[], crew=[], trailers=[], genres=[]))
        if url.path == "/api/v1/seasons/orbit1/items":
            episodes = [dict(id=f"episode{n}", title=title, episode_number=n, season_number=1, runtime=48,
                             show_title="Far Orbit", season_id="orbit1", library_id="series", favorited=False,
                             backdrop_url=f"/api/v1/images/{art}", duration_seconds=2880,
                             position_seconds=920 if n == 1 else 0)
                        for n, (title, art) in enumerate([("First Light", 1), ("The Relay", 3), ("Tides", 0)], 1)]
            return self.reply(dict(items=episodes, total=len(episodes), offset=0, limit=20))
        if self.path == "/api/v1/me/preferences":
            return self.reply(dict(preferences=[dict(key="onboarding.tour_completed", value=True,
                source="profile", kind="bool", section="onboarding", options=[], hidden=True)]))
        if self.path in ("/api/v1/downloads", "/api/v1/me/devices", "/api/v1/parties"):
            return self.reply([])
        if self.path == "/api/v1/me/stats":
            months = [dict(month=f"2026-{n:02d}", watched_seconds=hours * 3600)
                      for n, hours in enumerate([8, 14, 11, 23, 16, 20], 1)]
            return self.reply(dict(total_watched_seconds=92 * 3600, total_completed_items=43,
                                   total_plays=65, monthly=months))
        if self.path == "/api/v1/locale/boot.js":
            payload = dict(serverDefault="en", acceptLanguage=self.headers.get("Accept-Language", ""),
                           profileLanguage="")
            return self.reply("window.__MARINER_LOCALE__=" + json.dumps(payload) + ";")
        # Legacy fixture accounts exercise the embedded theme fallback.
        self.send_error(404)


def simctl(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()


def run():
    runtimes = json.loads(simctl("list", "runtimes", "-j"))["runtimes"]
    runtime = max((r for r in runtimes if r["isAvailable"] and r["name"].startswith("iOS ")),
                  key=lambda r: tuple(map(int, r["version"].split("."))))
    model = os.getenv("MARINER_UI_MODEL")
    phone = next(d for d in runtime["supportedDeviceTypes"]
                 if (d["name"] == model if model else d["productFamily"] == "iPhone"))
    udid = simctl("create", "Mariner UI", phone["identifier"], runtime["identifier"])
    try:
        with Fixture() as server:
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                command = [
                    "xcodebuild", "-project", "Mariner.xcodeproj", "-scheme", "MarinerUITests",
                    "-destination", f"platform=iOS Simulator,id={udid}", "-parallel-testing-enabled", "NO",
                    "-derivedDataPath", ".build/DerivedDataUI" + ("-" + phone["identifier"] if model else ""),
                    "CODE_SIGN_IDENTITY=-", "test",
                ]
                only = os.getenv("MARINER_UI_ONLY_TEST")
                if only:
                    command.insert(command.index("test"),
                                   f"-only-testing:MarinerUITests/SessionUITests/{only}")
                subprocess.run(command, check=True, env=dict(
                    os.environ, TEST_RUNNER_MARINER_FIXTURE_DEVICE=udid,
                    TEST_RUNNER_MARINER_FIXTURE_PORT=str(server.server_port)))
            finally:
                server.shutdown()
                thread.join()
                print("Fixture events:", {
                    account.username: account.events
                    for account in server.accounts.values() if account.events
                })
            server.verify(only)
    finally:
        simctl("delete", udid)


if __name__ == "__main__":
    run()
