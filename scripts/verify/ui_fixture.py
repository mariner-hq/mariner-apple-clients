"""Run MarinerUITests with a disposable iPhone and a loopback-only Mariner fixture."""
import json
import os
import secrets
import subprocess
import threading
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlsplit


def viewer(name):
    profile = dict(id="p1", display_name=name, kind="standard", created_at=1, updated_at=2)
    return dict(id="u1", username="viewer", display_name=name, is_admin=False,
                profile=profile, created_at=1, updated_at=2)


class Fixture(HTTPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.token = secrets.token_hex()
        self.device = secrets.token_hex()
        self.events = []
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
        self.show = dict(id="orbit", library_id="series", title="Far Orbit", year=2025,
                         backdrop_url="/api/v1/images/3", poster_url="/api/v1/images/1", average_runtime=48,
                         overview="An orbital survey crew receives a message from a station that went dark ten years ago.")
        self.season = dict(id="orbit1", show_id="orbit", season_number=1, year=2025,
                           poster_url="/api/v1/images/1", backdrop_url="/api/v1/images/3",
                           overview="The crew leaves Earth for the outer relay.")


class Handler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass  # Never record credentials or request bodies.

    def reply(self, body, status=200, cookie=False):
        script = isinstance(body, str)
        data = (body if script else json.dumps(body)).encode()
        self.send_response(status)
        if data:
            self.send_header("Content-Type", "application/javascript" if script else "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if cookie:
            self.send_header("Set-Cookie", f"mariner_device={self.server.device}; Path=/; HttpOnly")
        self.end_headers()
        self.wfile.write(data)

    def authenticated(self, *, requires_device=True):
        return (self.headers.get("Authorization") == f"Bearer {self.server.token}"
                and (not requires_device or self.headers.get("X-Mariner-Device") == self.server.device)
                and "login" in self.server.events and "logout" not in self.server.events)

    def do_POST(self):
        if self.path == "/api/v1/auth/login":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if body.get("username") != "viewer" or body.get("password") != "demo123":
                self.server.events.append("rejected")
                return self.reply(dict(code="unauthorized", message="invalid username or password"), 401)
            self.server.events.append("login")
            return self.reply(dict(token=self.server.token, user=viewer("Fixture Viewer")), cookie=True)
        if self.path == "/api/v1/auth/logout" and self.authenticated():
            self.server.events.append("logout")
            return self.reply("")
        self.send_error(404)

    def do_GET(self):
        # Image and boot script requests carry the bearer token alone.
        resource = self.path in self.server.art or self.path == "/api/v1/locale/boot.js"
        if not self.authenticated(requires_device=not resource):
            return self.reply(dict(code="unauthorized", message="authentication required"), 401)
        if self.path == "/api/v1/auth/me":
            self.server.events.append("restore")
            return self.reply(viewer("Restored Viewer"))
        if self.path == "/api/v1/home":
            if "restore" in self.server.events:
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
            if self.path == "/api/v1/items/" + movie["id"]:
                return self.reply(movie)
        url = urlsplit(self.path)
        if url.path == "/api/v1/search":
            query = parse_qs(url.query).get("q", [""])[0].lower()
            results = [dict(kind="tv", show=self.server.show, seasons=[])] if query == "orbit" else []
            return self.reply(dict(items=results, total=len(results), offset=0, limit=20, people=[]))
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
        if self.path in ("/api/v1/downloads", "/api/v1/me/devices", "/api/v1/themes"):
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
        # Exercise the embedded theme fallback.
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
                subprocess.run([
                    "xcodebuild", "-project", "Mariner.xcodeproj", "-scheme", "MarinerUITests",
                    "-destination", f"platform=iOS Simulator,id={udid}", "-parallel-testing-enabled", "NO",
                    "-derivedDataPath", ".build/DerivedDataUI" + ("-" + phone["identifier"] if model else ""),
                    "CODE_SIGN_IDENTITY=-", "test",
                ], check=True, env=dict(os.environ, TEST_RUNNER_MARINER_FIXTURE_DEVICE=udid,
                                        TEST_RUNNER_MARINER_FIXTURE_PORT=str(server.server_port)))
            finally:
                server.shutdown()
                thread.join()
                print("Fixture events:", server.events)
            if server.events != ["rejected", "login", "restore", "restore", "logout"]:
                raise RuntimeError("Unexpected session lifecycle")
    finally:
        simctl("delete", udid)


if __name__ == "__main__":
    run()
