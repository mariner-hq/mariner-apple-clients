"""Run MarinerUITests with a disposable iPhone and a loopback-only Mariner fixture."""
import copy
import hashlib
import io
import json
import math
import os
import plistlib
import queue
import re
import secrets
import select
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from contextlib import ExitStack
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

import ui_evidence
import ui_partition
import ui_scheduler

validate_journey_output = ui_evidence.validate_journey_output

SINGLE_JOURNEY_ENV = "MARINER_UI_ONLY_TEST"
GROUP_JOURNEYS_ENV = "MARINER_UI_TESTS"
FULL_RUN_ENV = "MARINER_UI_REQUIRE_ALL"
JOURNEY_TIMEOUT_ENV = "MARINER_UI_JOURNEY_TIMEOUT"
DEFAULT_JOURNEY_TIMEOUT = 240.0
BUILD_TIMEOUT_ENV = "MARINER_UI_BUILD_TIMEOUT"
DEFAULT_BUILD_TIMEOUT = 600.0
ENUMERATION_TIMEOUT_ENV = "MARINER_UI_ENUMERATION_TIMEOUT"
DEFAULT_ENUMERATION_TIMEOUT = 300.0
SIMCTL_TIMEOUT_ENV = "MARINER_UI_SIMCTL_TIMEOUT"
DEFAULT_SIMCTL_TIMEOUT = 60.0
CLEANUP_GRACE_ENV = "MARINER_UI_CLEANUP_GRACE"
CLEANUP_GRACE_SECONDS = 35.0
DEFAULT_CLEANUP_GRACE = CLEANUP_GRACE_SECONDS
RECEIPT_RUN_ID_ENV = "MARINER_VERIFY_RUN_ID"
RECEIPT_DIRECTORY = Path(".build/verify-logs/ui-leases")
SAFE_RUN_ID_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
JOURNEY_PROGRESS_INTERVAL = 30.0
TERMINATE_GRACE_SECONDS = 5.0


class RunCancelled(RuntimeError):
    """Raised when a cancellation signal or cancel event stops the run."""



LIBRARY_ITEM_COUNT = 1250
LIBRARY_PAGE_LIMIT = 40
LIBRARY_CURSOR_PREFIX = "library:"

DOWNLOADER_PHASE_ORDER = (
    "home_hidden",
    "offline_playback",
    "offline_navigation",
    "offline_resume",
    "home_identity",
    "library_details",
    "local_resume",
    "post_local_resume",
)

PARTY_HLS_SESSIONS = {
    "matinee": "matinee-party-session",
    "rehearsal": "rehearsal-party-session",
}

DIRECT_PLAYBACK_JOURNEYS = frozenset({
    "testDirectPlaybackAndRotation",
    "testDownloadsManagerMetadataAndActions",
})
HLS_PLAYBACK_JOURNEYS = frozenset({
    "testAdaptivePlaybackAndRotation",
    "testPlaybackSettingsChaptersSpeedAndQuality",
    "testPartyLobbyJoinLivePresenceAndEndedStates",
})

# This map is intentionally explicit: a focused selection must exercise the
# exact fixture accounts owned by the selected journeys and no others.
JOURNEY_ACCOUNTS = {
    "testActivityPaginationFailureAndRetry": ("activity",),
    "testAccountPinRejectionAndUnlock": ("guardian",),
    "testAccountProfileAvatarAndStats": ("accounting",),
    "testAccessibilityLightRTLCapturesAndAudits": ("a11y",),
    "testAdaptivePlaybackAndRotation": ("adaptive",),
    "testCollectionsOverviewCRUDAndPicker": ("curator",),
    "testDevicesRenameMergeAndRevoke": ("devices",),
    "testDirectPlaybackAndRotation": ("cinema",),
    "testDownloadOptionsRecommendationAndErrors": ("options",),
    "testDownloadsManagerMetadataAndActions": ("downloader",),
    "testErrorRecovery": ("recovery",),
    "testFavoritesGenresAndPeopleDirectory": ("discovery",),
    "testLibraryCoverOpensImmediatelyUnderSlowResponse": ("library",),
    "testPartyLobbyJoinLivePresenceAndEndedStates": ("partier",),
    "testPasswordChangeRejectionRetainsSession": ("password",),
    "testPersonDetailCreditsToolbarAndFilteredEmpty": ("credits",),
    "testPlaybackSettingsChaptersSpeedAndQuality": ("settings",),
    "testPopulatedRotationPreservesNavigation": ("navigator",),
    "testPreferencesRegistryRollbackAndReset": ("prefs",),
    "testRestoreExpiryAllowsAnotherAccount": ("expiring", "successor"),
    "testSearchFailureAndRetry": ("searcher",),
    "testSignInRotationPreservesInputAndKeyboard": ("rotator",),
    "testSmartPlaylistEditorAndDetail": ("playlist",),
    "testThemeEngineDisabledAndLightOverride": ("unthemed", "themer"),
    "testViewerSession": ("viewer",),
}


def party_transport(party_id):
    return dict(
        playing=True,
        position_seconds=0.0,
        paused_by=None,
        session=dict(
            session_id=PARTY_HLS_SESSIONS[party_id],
            session_start_seconds=0.0,
            tier_names=["720p"],
            subtitle_track_id=None,
        ),
    )


def viewer(name, username, theme_id=None, *, is_admin=False, avatar_key=None,
           max_content_rating=None, kind="standard"):
    profile = dict(id=f"p-{username}", display_name=name, kind=kind, created_at=1, updated_at=2)
    if theme_id is not None:
        profile["theme_id"] = theme_id
    if avatar_key is not None:
        profile["avatar_key"] = avatar_key
    if max_content_rating is not None:
        profile["max_content_rating"] = max_content_rating
    return dict(id=f"u-{username}", username=username, display_name=name, is_admin=is_admin,
                profile=profile, created_at=1, updated_at=2)


GENRES = [
    dict(id="sf", key="science_fiction", name="Science Fiction", item_count=2, image_url="/api/v1/images/3"),
    dict(id="drama", name="Drama", item_count=1),
]

PEOPLE = [
    (dict(id="person1", name="Zoe Director", headshot_url="/api/v1/images/12", credit_count=5),
     {"director", "writer"}),
    (dict(id="person2", name="Ben Actor", credit_count=3), {"actor"}),
    (dict(id="person3", name="Cara Actor", credit_count=4), {"actor"}),
]
PEOPLE_BY_ID = {person["id"]: person for person, _ in PEOPLE}

PREFERENCE_DEFINITIONS = [
    dict(key="interface.language", value="", source="default", kind="language",
         section="interface", options=[]),
    dict(key="playback.autoplay_next", value=True, source="default", kind="bool",
         section="playback", options=[]),
    dict(key="playback.next_up_wait", value=8, source="default", kind="int",
         section="playback", options=[], min=0, max=30),
    dict(key="playback.default_volume", value=70, source="default", kind="percent",
         section="playback", options=[]),
    dict(key="playback.on_finish", value="stay", source="default", kind="oneof",
         section="playback", options=["stay", "home", "details"]),
    dict(key="subtitles.default_mode", value="foreign_audio", source="profile", kind="oneof",
         section="subtitles", options=["off", "always", "foreign_audio"]),
    dict(key="subtitles.preferred_language", value="", source="default", kind="language",
         section="subtitles", options=[]),
    dict(key="subtitles.prefer_forced", value=False, source="default", kind="bool",
         section="subtitles", options=[]),
    dict(key="experiments.flag", value=False, source="default", kind="bool",
         section="experiments", options=[]),
]


def preference_state():
    return {item["key"]: {"value": item["value"], "source": item["source"]}
            for item in PREFERENCE_DEFINITIONS}


def preference_response(state):
    entries = [dict(key="onboarding.tour_completed", value=True, source="profile",
                    kind="bool", section="onboarding", options=[], hidden=True)]
    for item in PREFERENCE_DEFINITIONS:
        stored = state["preferences"][item["key"]]
        entry = dict(key=item["key"], value=stored["value"], source=stored["source"],
                     kind=item["kind"], section=item["section"],
                     options=item["options"], hidden=False)
        if "min" in item:
            entry["min"] = item["min"]
        if "max" in item:
            entry["max"] = item["max"]
        entries.append(entry)
    return dict(preferences=entries)


DOWNLOAD_ORIGINAL_MKV = "not-a-real-matroska-stream"


def library_movies():
    return [
        dict(id=f"library-{index:04d}", library_id="films",
             title=f"Library Title {index:04d}", year=2000 + index % 25,
             favorited=False)
        for index in range(1, LIBRARY_ITEM_COUNT + 1)
    ]


def library_home_feed(movies):
    library = dict(id="films", name="Cinema", type="movie", path="/films",
                   scan_status="idle", item_count=len(movies))
    entries = [dict(kind="movie", item=movie) for movie in movies[:5]]
    return dict(
        libraries=[library],
        featured=entries[1:],
        continue_watching=movies[:1],
        up_next=[],
        favorites=[],
        recently_added=[dict(library=library, recently_added=entries)],
    )


def library_browse_page(movies, *, cursor=None, limit=LIBRARY_PAGE_LIMIT):
    if limit <= 0:
        raise ValueError("Invalid library page limit")
    start = 0
    if cursor is not None:
        if not isinstance(cursor, str) or not cursor.startswith(LIBRARY_CURSOR_PREFIX):
            raise ValueError("Invalid library cursor")
        raw_offset = cursor[len(LIBRARY_CURSOR_PREFIX):]
        if not raw_offset.isdigit():
            raise ValueError("Invalid library cursor")
        start = int(raw_offset)
        if start <= 0 or start >= len(movies):
            raise ValueError("Invalid library cursor")
    page = movies[start:start + limit]
    next_offset = start + len(page)
    next_cursor = (
        f"{LIBRARY_CURSOR_PREFIX}{next_offset}"
        if page and next_offset < len(movies)
        else None
    )
    return dict(
        items=[dict(kind="movie", item=movie) for movie in page],
        total=len(movies),
        offset=start,
        limit=limit,
        next_cursor=next_cursor,
    )


def download_records(user_id):
    now = int(time.time())
    return [
        dict(id="d1", user_id=user_id, media_item_id="6", title="Arrival", status="preparing",
             tier_name="720p", container="mp4", video_codec="h264", audio_codec="aac",
             estimated_bytes=157286400, created_at=1700000100, device_label="Pixel 9",
             progress=dict(done=40, unit="percent", percent=40.0, rate=2.5, total=100)),
        dict(id="d2", user_id=user_id, media_item_id="7", title="Solaris", status="waiting",
             tier_name="480p", container="mp4", video_codec="h264", audio_codec="aac",
             estimated_bytes=78643200, created_at=1700000200, device_label="Living Room TV",
             waiting_reason="playback"),
        dict(id="d3", user_id=user_id, media_item_id="6", title="Interstellar", status="ready",
             tier_name="1080p", container="mp4", video_codec="h264", audio_codec="aac",
             estimated_bytes=314572800, file_size=300000000, created_at=1700000300,
             device_label="iPhone", expires_at=now + 7 * 86400, ready_at=now - 100),
        dict(id="d4", user_id=user_id, media_item_id="10", title="Oppenheimer", status="failed",
             tier_name="720p", container="mp4", video_codec="h264", audio_codec="aac",
             estimated_bytes=209715200, created_at=1700000400, device_label="Tablet",
             error="Transcode failed"),
    ]


def device_records():
    return [
        dict(id="dev1", kind="phone", label="Pixel 9", platform="Android", browser="Chrome",
             active_session_count=2, session_count=3, _ago=0),
        dict(id="dev2", kind="browser", name="Living Room Browser", platform="Web",
             browser="Safari", active_session_count=0, session_count=1, _ago=3600),
        dict(id="dev3", kind="tv", label="Apple TV", platform="tvOS", browser="Safari",
             active_session_count=1, session_count=1, _ago=0),
    ]


def party_matinee():
    return dict(
        id="matinee", item_id="6", item_title="Interstellar", poster_url="/api/v1/images/6",
        state="live",
        created_by=dict(user_id="u-host", display_name="Nora", avatar_key=None),
        seats=[
            dict(user_id="u-host", display_name="Nora", ready=True, connected=True, avatar_key=None),
            dict(user_id="u-guest", display_name="Theo", ready=False, connected=False, avatar_key=None),
        ],
        duration_seconds=3600, recent_chat=[],
        transport=party_transport("matinee"),
    )


def party_rehearsal(username="partier"):
    return dict(
        id="rehearsal", item_id="7", item_title="Dune: Part Two", poster_url="/api/v1/images/7",
        state="lobby",
        created_by=dict(user_id="u-host", display_name="Nora", avatar_key=None),
        seats=[
            dict(user_id="u-host", display_name="Nora", ready=True, connected=True, avatar_key=None),
            dict(user_id=f"u-{username}", display_name="Party Viewer", ready=False,
                 connected=False, avatar_key=None),
        ],
        duration_seconds=6960, recent_chat=[], transport=None,
    )


def party_summary(detail):
    return dict(
        id=detail["id"], item_id=detail["item_id"], item_title=detail["item_title"],
        poster_url=detail["poster_url"], state=detail["state"],
        seat_count=len(detail["seats"]),
        created_by_name=detail["created_by"]["display_name"],
        created_by_avatar_key=detail["created_by"].get("avatar_key"),
    )


def value_text(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(int(value)) if float(value).is_integer() else str(value)
    if isinstance(value, list):
        return ",".join(str(item) for item in value)
    return str(value)


def filter_signature(node):
    if not node:
        return "none"
    kind = node.get("kind")
    if kind == "clause":
        value = node.get("value") or {}
        return f"{node.get('field')} {node.get('operator')} {value.get('type')}:{value_text(value.get('value'))}"
    if kind == "group":
        children = ",".join(filter_signature(child) for child in node.get("children", []))
        return f"{node.get('conjunction')}({children})"
    return "unsupported"


def browse_filter_signature(node):
    if not node:
        return "none"
    if node.get("kind") == "clause":
        field = node.get("field")
        operator = node.get("operator")
        value = (node.get("value") or {}).get("value")
        symbol = ">=" if operator == "gte" else f" {operator} "
        return f"{field}{symbol}{value}"
    return "complex"


def preview_signature_total(signature):
    return {
        "none": 5,
        "and(mariner_score gte float:90)": 2,
        "and(mariner_score gte float:90,title contains text:Orbit)": 1,
        "or(mariner_score gte float:90,title contains text:Orbit)": 3,
        "or(mariner_score gte float:90,title contains text:Orbit,and(genre in text_list:sf))": 4,
        "or(mariner_score gte float:90,and(genre in text_list:sf))": 3,
    }.get(signature, 5)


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
                 expected_auth_requests=None, expected_theme_requests=None,
                 state=None, is_admin=False, avatar_key=None,
                 max_content_rating=None, profile_kind="standard",
                 profile_theme_id=None):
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
        self.profile_theme_id = profile_theme_id
        self.auth_requests = []
        self.expected_auth_requests = expected_auth_requests
        self.theme_requests = []
        self.expected_theme_requests = expected_theme_requests
        self.state = state if state is not None else {}
        self.request_log = []
        self.unauthorized_requests = []
        self.touched = False
        self.is_admin = is_admin
        self.avatar_key = avatar_key
        self.max_content_rating = max_content_rating
        self.profile_kind = profile_kind


def account_viewer(account, name):
    return viewer(
        name, account.username, account.profile_theme_id,
        is_admin=account.is_admin, avatar_key=account.avatar_key,
        max_content_rating=account.max_content_rating,
        kind=account.profile_kind,
    )


def accounts():
    preference_defs = preference_state()
    return {
        "cinema": Account(
            "cinema", "cinema123", "Cinema Viewer", "Restored Cinema Viewer",
            ["login", "restore", "expired", "login", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            fail_item_requests={"6": 1},
            state=dict(item_6_reads=0, stats_statuses=[],
                       stats_expiry_pending=True),
        ),
        "adaptive": Account(
            "adaptive", "adaptive123", "Adaptive Viewer", "Restored Adaptive Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(item_6_reads=0, hls_registrations=[],
                       hls_rejections=[]),
        ),
        "viewer": Account(
            "viewer", "demo123", "Fixture Viewer", "Restored Viewer",
            [
                "rejected", "login",
                "restore", "restore", "restore",
                "logout",
            ],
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
        "library": Account(
            "library", "library123", "Library Viewer", "Restored Library Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(library_browse_requests=[]),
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
        "discovery": Account(
            "discovery", "discovery123", "Discovery Viewer", "Restored Discovery Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(favorite_requests=[], genre_requests=[],
                       genre_browse_requests=[], people_requests=[]),
        ),
        "credits": Account(
            "credits", "credits123", "Credits Viewer", "Restored Credits Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(people_requests=[], person_get_requests=[],
                       person_browse_requests=[]),
        ),
        "curator": Account(
            "curator", "curator123", "Curator Viewer", "Restored Curator Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(
                collections=[dict(id="col-1", name="Weekend")],
                collection_items={"col-1": ["6"]},
                add_item_failures={"col-1": 1},
                smart_playlists=[dict(
                    id="sp-1", name="Sci-fi picks",
                    rules=dict(kind="group", conjunction="and", children=[dict(
                        kind="clause", field="genre", operator="in",
                        value=dict(type="text_list", value=["sf"]),
                    )]),
                    sorts="title_asc",
                )],
                collection_mutations=[], collection_detail_browses=[],
                collection_get_count=0, smart_playlist_get_count=0,
            ),
        ),
        "playlist": Account(
            "playlist", "playlist123", "Playlist Viewer", "Restored Playlist Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(smart_playlists=[], smart_playlist_creates=[],
                       smart_playlist_items_requests=[], smart_playlist_deletes=[],
                       preview_requests=[], genre_requests=[], smart_playlist_get_count=0),
        ),
        "settings": Account(
            "settings", "settings123", "Playback Settings Viewer", "Restored Playback Settings Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(),
        ),
        "downloader": Account(
            "downloader", "downloader123", "Downloads Viewer", "Restored Downloads Viewer",
            ["login", "restore", "restore", "restore", "logout"],
            expected_auth_requests=[
                ("GET", "/api/v1/auth/me", 200),
                ("GET", "/api/v1/auth/me", 200),
                ("GET", "/api/v1/auth/me", 200),
            ],
            state=dict(download_get_statuses=[], download_actions=[],
                       download_file_requests=[], item_6_reads=0,
                       hidden_home_requests=0, request_phases=[],
                       downloads=download_records("u-downloader")),
        ),
        "options": Account(
            "options", "options123", "Options Viewer", "Restored Options Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(options_requests=[], subtitles_requests=[],
                       original_requests=[], download_requests=[]),
        ),
        "prefs": Account(
            "prefs", "prefs123", "Preferences Viewer", "Restored Preferences Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(preferences=preference_defs, preference_writes=[],
                       preference_deletes=[], preference_get_count=0,
                       fail_prefer_forced_once=True),
        ),
        "accounting": Account(
            "accounting", "accounting123", "Account Admin", "Restored Account Admin",
            ["login", "restore", "logout"],
            is_admin=True,
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(stats_statuses=[], profile_updates=[]),
        ),
        "guardian": Account(
            "guardian", "guardian123", "Guardian Viewer", "Restored Guardian Viewer",
            ["login", "restore", "logout"],
            max_content_rating="PG-13",
            expected_auth_requests=[
                ("POST", "/api/v1/auth/pin-override", 401),
                ("GET", "/api/v1/auth/me", 200),
                ("POST", "/api/v1/auth/pin-override", 200),
            ],
            state=dict(pin_requests=[]),
        ),
        "devices": Account(
            "devices", "devices123", "Devices Viewer", "Restored Devices Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(devices=device_records(), device_requests=[]),
        ),
        "a11y": Account(
            "a11y", "a11y123", "Accessibility Viewer", "Restored Accessibility Viewer",
            ["login", "restore", "restore", "restore", "logout"],
            theme_engine=True, profile_theme_id="mariner-light",
            expected_auth_requests=[
                ("GET", "/api/v1/auth/me", 200),
                ("GET", "/api/v1/auth/me", 200),
                ("GET", "/api/v1/auth/me", 200),
            ],
            state=dict(preferences=preference_state()),
        ),
        "searcher": Account(
            "searcher", "search123", "Search Viewer", "Restored Search Viewer",
            ["login", "restore", "logout"],
            expected_auth_requests=[("GET", "/api/v1/auth/me", 200)],
            state=dict(search_failures=1, search_requests=[]),
        ),
        "partier": Account(
            "partier", "partier123", "Party Viewer", "Restored Party Viewer",
            ["login", "restore", "restore", "logout"],
            expected_auth_requests=[
                ("GET", "/api/v1/auth/me", 200),
                ("GET", "/api/v1/auth/me", 200),
            ],
            state=dict(
                rooms={"matinee": party_matinee(), "rehearsal": party_rehearsal()},
                matinee_stage="open", join_attempts=0, party_actions=[],
                party_controls=[],
                matinee_transitions=[],
                party_detail_statuses={"matinee": [], "rehearsal": []},
                party_events_requests=0, party_list_requests=0,
            ),
        ),
    }


def playback_asset_requirements(selected_journeys=None):
    if selected_journeys is None:
        return True, True
    selected = set(selected_journeys)
    return (
        bool(selected & DIRECT_PLAYBACK_JOURNEYS),
        bool(selected & HLS_PLAYBACK_JOURNEYS),
    )


def playback_assets(selected_journeys=None, *, cancel_event=None,
                    process_registry=None,
                    terminate_grace=TERMINATE_GRACE_SECONDS):
    needs_direct, needs_hls = playback_asset_requirements(selected_journeys)

    def generate(args):
        if cancel_event is not None and cancel_event.is_set():
            raise RunCancelled("UI run cancelled during playback fixture generation")
        result = run_bounded_command(
            args,
            env=os.environ,
            label="Playback fixture generation",
            timeout=90.0,
            progress_interval=3600.0,
            terminate_grace=terminate_grace,
            output_stream=io.StringIO(),
            cancel_event=cancel_event,
            process_registry=process_registry,
        )
        if result.cancelled or (
            cancel_event is not None and cancel_event.is_set()
        ):
            raise RunCancelled("UI run cancelled during playback fixture generation")
        if result.timed_out:
            raise RuntimeError("Playback fixture generation timed out after 90s")
        if result.returncode != 0:
            detail = (result.output or "").strip()
            message = (
                "Playback fixture generation failed with status "
                f"{result.returncode}"
            )
            if detail:
                message += f": {detail}"
            raise RuntimeError(message)

    assets = {}
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        command = ["xcrun", "swift", "-swift-version", "6", "-warnings-as-errors",
                   "scripts/verify/PlaybackFixture.swift"]
        if needs_direct:
            path = root / "pattern.mp4"
            generate([*command, str(path)])
            assets["pattern.mp4"] = ("video/mp4", path.read_bytes())
        if needs_hls:
            generate([*command, folder, "--hls"])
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


class ViewerOnboardingControl:
    """Thread-safe viewer journey state controlled by the focused XCUITest.

    Network loss, explicit first-run preferences, deterministic write failures
    and a releasable delayed write are separate from the normal fixture account
    behavior so the other 23 journeys stay unchanged.
    """

    WRITE_TIMEOUT_SECONDS = 20.0

    def __init__(self):
        self._lock = threading.Lock()
        self._offline = False
        self._tour_completed = True
        self._write_mode = "ok"
        self._write_result = "ok"
        self._write_requests = 0
        self._write_results = []
        self._write_in_flight = False
        self._preference_gets = 0
        self._offline_drops = 0
        self._write_started = threading.Event()
        self._write_release = threading.Event()

    @property
    def offline(self):
        with self._lock:
            return self._offline

    def configure(
        self,
        *,
        offline=None,
        tour_completed=None,
        write_mode=None,
        write_result=None,
        reset_writes=False,
    ):
        with self._lock:
            if offline is not None:
                self._offline = bool(offline)
            if tour_completed is not None:
                self._tour_completed = bool(tour_completed)
            if write_mode is not None:
                if write_mode not in ("ok", "fail", "delay"):
                    raise ValueError("Unsupported onboarding write mode")
                self._write_mode = write_mode
                if write_mode == "delay":
                    self._write_started = threading.Event()
                    self._write_release = threading.Event()
                    self._write_in_flight = False
            if write_result is not None:
                if write_result not in ("ok", "fail"):
                    raise ValueError("Unsupported delayed onboarding write result")
                self._write_result = write_result
            if reset_writes:
                self._write_requests = 0
                self._write_results = []
                self._write_in_flight = False

    def record_preference_get(self):
        with self._lock:
            self._preference_gets += 1
            return self._tour_completed

    def record_offline_drop(self):
        with self._lock:
            self._offline_drops += 1

    def begin_write(self):
        with self._lock:
            self._write_requests += 1
            mode = self._write_mode
            result = self._write_result
            started = self._write_started
            release = self._write_release
            if mode == "delay":
                self._write_in_flight = True
        if mode == "delay":
            started.set()
            released = release.wait(timeout=self.WRITE_TIMEOUT_SECONDS)
            with self._lock:
                self._write_in_flight = False
                if not released:
                    self._write_results.append(503)
                    return 503
                if result == "fail":
                    self._write_results.append(500)
                    return 500
                self._tour_completed = True
                self._write_results.append(200)
                return 200
        if mode == "fail":
            with self._lock:
                self._write_results.append(500)
                return 500
        with self._lock:
            self._tour_completed = True
            self._write_results.append(200)
            return 200

    def release_write(self):
        with self._lock:
            release = self._write_release
        release.set()

    def snapshot(self):
        with self._lock:
            return dict(
                offline=self._offline,
                tour_completed=self._tour_completed,
                write_mode=self._write_mode,
                write_result=self._write_result,
                write_requests=self._write_requests,
                write_results=list(self._write_results),
                write_in_flight=self._write_in_flight,
                preference_gets=self._preference_gets,
                offline_drops=self._offline_drops,
            )


class HomeFeedControl:
    """Downloader-scoped Home feed switches reset between fixture journeys."""

    ACCOUNT = "downloader"

    def __init__(self):
        self._lock = threading.Lock()
        self._hidden_item_ids = []

    def configure(self, *, hidden_item_ids=None):
        if hidden_item_ids is not None:
            if not isinstance(hidden_item_ids, list) or not all(
                isinstance(item, str) and item for item in hidden_item_ids
            ):
                raise ValueError("hidden_item_ids must be a list of non-empty strings")
            with self._lock:
                self._hidden_item_ids = list(dict.fromkeys(hidden_item_ids))

    def hidden_item_ids(self, username):
        if username != self.ACCOUNT:
            return frozenset()
        with self._lock:
            return frozenset(self._hidden_item_ids)

    def reset(self):
        with self._lock:
            self._hidden_item_ids = []

    def snapshot(self):
        with self._lock:
            return dict(
                account=self.ACCOUNT,
                hidden_item_ids=list(self._hidden_item_ids),
            )


class ControlServer(HTTPServer):
    allow_reuse_address = True

    def __init__(self, server_address, handler, fixture):
        super().__init__(server_address, handler)
        self.fixture = fixture


class Fixture(HTTPServer):
    def __init__(self, selected_journeys=None, assets=None):
        super().__init__(("127.0.0.1", 0), Handler)
        self.accounts = accounts()
        self.state_lock = threading.Lock()
        self.viewer_control = ViewerOnboardingControl()
        self.home_control = HomeFeedControl()
        self.assets = (
            dict(assets)
            if assets is not None
            else playback_assets(selected_journeys)
        )
        self.party_media = {}
        if pattern := self.assets.get("pattern.mp4"):
            for record in self.accounts["downloader"].state["downloads"]:
                if record["id"] == "d3":
                    record["file_size"] = len(pattern[1])
        self.media_requests = set()
        self.saved_positions = {}
        self.hls_id = str(uuid.uuid4())
        self.hls_path = f"/api/v1/hls/{self.hls_id}"
        self.hls_reader = None
        self.hls_released = False
        self.hls_delete_attempts = []
        self.settings_hls_id = str(uuid.uuid4())
        self.settings_hls_path = f"/api/v1/hls/{self.settings_hls_id}"
        self.settings_hls_reader = None
        self.settings_hls_released = False
        self.account_media = {}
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
        self.library_movies = library_movies()
        self.movies[0].update(backdrop_url="/api/v1/images/0", runtime=169, content_rating="PG-13",
                              duration_seconds=10140, position_seconds=4080,
                              genres=[dict(id="sf", key="science_fiction", name="Science Fiction"),
                                      dict(id="drama", key="drama", name="Drama")],
                              cast=[dict(id="cast1", person_id="actor1", name="Matthew McConaughey",
                                         character_name="Cooper", billing_order=0, headshot_url="/api/v1/images/12")],
                              overview="A pilot leaves his family behind to cross a wormhole in search of a new home for humanity.")
        self.movies[1].update(
            crew=[dict(id="crew7", person_id="person1", name="Zoe Director", job="Director",
                       headshot_url="/api/v1/images/12")],
        )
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

    def reset_journey_controls(self):
        """Drop transient journey controls so failures cannot leak across journeys."""
        self.home_control.reset()

    def record_request_phase(self, name):
        if not isinstance(name, str) or not name.strip():
            raise ValueError("phase name must be a non-empty string")
        if name not in DOWNLOADER_PHASE_ORDER:
            raise ValueError(f"Unsupported downloader request phase: {name}")
        account = self.accounts["downloader"]
        with self.state_lock:
            phases = account.state.setdefault("request_phases", [])
            expected = (
                DOWNLOADER_PHASE_ORDER[len(phases)]
                if len(phases) < len(DOWNLOADER_PHASE_ORDER)
                else None
            )
            if name != expected:
                raise ValueError(
                    f"Unexpected downloader request phase {name!r}; expected {expected!r}"
                )
            phases.append((name, len(account.request_log)))
            return dict(phases=[[phase, index] for phase, index in phases])

    def verify(self, selected_journeys):
        selected = set(selected_journeys)
        if not selected:
            raise RuntimeError("No UI journeys selected for fixture verification")
        unknown = sorted(selected - set(JOURNEY_ACCOUNTS))
        if unknown:
            raise RuntimeError(f"Unknown UI journeys in fixture verification: {unknown}")
        expected_usernames = {
            username
            for journey in selected
            for username in JOURNEY_ACCOUNTS[journey]
        }
        missing_accounts = sorted(expected_usernames - set(self.accounts))
        if missing_accounts:
            raise RuntimeError(f"Missing fixture accounts for selected journeys: {missing_accounts}")
        unselected_touched = sorted(
            account.username for account in self.accounts.values()
            if account.touched and account.username not in expected_usernames
        )
        if unselected_touched:
            raise RuntimeError(
                f"Unselected fixture accounts were touched: {unselected_touched}"
            )
        exercised = [account for account in self.accounts.values()
                     if account.events or account.activity_requests
                     or account.auth_requests or account.theme_requests]
        exercised_usernames = {account.username for account in exercised}
        if exercised_usernames != expected_usernames:
            missing = sorted(expected_usernames - exercised_usernames)
            extra = sorted(exercised_usernames - expected_usernames)
            raise RuntimeError(
                "Selected journeys did not exercise the expected fixture accounts: "
                f"missing={missing} extra={extra}"
            )
        if "cinema" in expected_usernames:
            if self.saved_positions.get("cinema", 0) < 9:
                raise RuntimeError("Expected a saved forward seek for cinema")
            if "pattern.mp4" not in self.media_requests:
                raise RuntimeError("Expected authenticated direct playback")
        if "adaptive" in expected_usernames:
            if self.saved_positions.get("adaptive", 0) < 9:
                raise RuntimeError("Expected a saved forward seek for adaptive")
            expected = {"master.m3u8", "video.m3u8", "init.mp4", "segment_0.m4s"}
            if not self.hls_released or not expected.issubset(self.media_requests):
                raise RuntimeError(
                    "Missing authenticated HLS resources or reader release: "
                    f"released={self.hls_released} "
                    f"missing={sorted(expected - self.media_requests)} "
                    f"delete_attempts={self.hls_delete_attempts} "
                    f"events={self.accounts['adaptive'].events}"
                )
            adaptive = self.accounts["adaptive"]
            if adaptive.state.get("item_6_reads") != 1:
                raise RuntimeError(
                    "Expected one direct item load across adaptive minimize and expand: "
                    f"{adaptive.state.get('item_6_reads')}"
                )
            registrations = adaptive.state.get("hls_registrations", [])
            if len(registrations) != 1 or adaptive.state.get("hls_rejections"):
                raise RuntimeError(
                    "Expected one HLS reader registration without a second reader: "
                    f"{registrations} rejections={adaptive.state.get('hls_rejections')}"
                )
        if "settings" in expected_usernames:
            if self.saved_positions.get("settings", 0) < 9:
                raise RuntimeError("Expected a saved forward seek for settings")
            expected = {"master.m3u8", "video.m3u8", "init.mp4", "segment_0.m4s"}
            if (not self.settings_hls_released
                    or not expected.issubset(self.account_media.get("settings", set()))):
                raise RuntimeError("Missing authenticated HLS resources or reader release for settings")
        if self.credential_mismatches:
            raise RuntimeError(
                f"Credential isolation violations: {self.credential_mismatches}"
            )
        for username in sorted(expected_usernames):
            account = self.accounts[username]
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
            self.verify_feature(account)

    def verify_feature(self, account):
        state = account.state

        def equal(actual, expected, label):
            if actual != expected:
                raise RuntimeError(
                    f"Unexpected {label} for {account.username}: {actual}"
                )

        def at_least(actual, expected, label):
            if actual < expected:
                raise RuntimeError(
                    f"Expected at least {expected} {label} for {account.username}: {actual}"
                )

        if account.username == "viewer":
            control = self.viewer_control.snapshot()
            equal(control["offline"], False, "offline state")
            equal(control["tour_completed"], True, "tour completion")
            equal(control["write_requests"], 2, "onboarding write requests")
            equal(control["write_results"], [500, 200], "onboarding write results")
            if control["preference_gets"] < 4:
                raise RuntimeError(
                    f"Expected viewer onboarding preference reads: {control}"
                )
            if control["offline_drops"] < 1:
                raise RuntimeError(
                    f"Expected dropped offline viewer requests: {control}"
                )
        elif account.username == "discovery":
            equal(state["favorite_requests"],
                  [("added_desc", 40, 200), ("title_asc", 40, 200)], "favorite requests")
            at_least(len(state["genre_requests"]), 1, "genre reads")
            equal(state["genre_browse_requests"],
                  [("sf", "title_asc", 40, 200)], "genre browse requests")
            equal(state["people_requests"], [
                (0, 40, "credits", "desc", None, 200),
                (0, 40, "credits", "desc", "actor", 200),
                (0, 40, "credits", "desc", "actor,director", 200),
                (0, 40, "credits", "desc", "director", 200),
                (0, 40, "credits", "desc", None, 200),
                (0, 40, "name", "asc", None, 200),
            ], "people requests")
        elif account.username == "credits":
            equal(state["people_requests"],
                  [(0, 40, "credits", "desc", None, 200)], "people requests")
            equal(state["person_get_requests"], [("person1", 200)], "person requests")
            equal(state["person_browse_requests"], [
                ("person1", "title_asc", "none", 40, 200, 2),
                ("person1", "title_desc", "none", 40, 200, 2),
                ("person1", "title_desc", "rating>=8", 40, 200, 0),
                ("person1", "title_desc", "none", 40, 200, 2),
            ], "person browse requests")
        elif account.username == "curator":
            equal(state["collection_mutations"], [
                ("create", "Road Trip", 200),
                ("rename", "col-2", "Road Trip Plus", 200),
                ("add", "col-1", "7", 422),
                ("add", "col-1", "7", 204),
                ("remove", "col-1", "7", 204),
                ("delete", "col-1", 204),
            ], "collection mutations")
            equal(state["collection_detail_browses"], [
                ("col-1", "title_asc", "none", 40, 200, 2),
                ("col-1", "title_asc", "rating>=8", 40, 200, 0),
                ("col-1", "title_asc", "none", 40, 200, 2),
                ("col-1", "title_asc", "none", 40, 200, 1),
            ], "collection browse requests")
            at_least(state["collection_get_count"], 3, "collection reads")
            at_least(state["smart_playlist_get_count"], 1, "smart playlist reads")
            equal(sorted(item["name"] for item in state["collections"]),
                  ["Road Trip Plus"], "remaining collections")
            equal(state["collection_items"], {"col-2": []}, "remaining collection items")
        elif account.username == "playlist":
            expected_rules = {
                "kind": "group", "conjunction": "or", "children": [
                    {"kind": "clause", "field": "mariner_score", "operator": "gte",
                     "value": {"type": "float", "value": 90}},
                    {"kind": "group", "conjunction": "and", "children": [
                        {"kind": "clause", "field": "genre", "operator": "in",
                         "value": {"type": "text_list", "value": ["sf"]}},
                    ]},
                ],
            }
            equal(state["smart_playlist_creates"],
                  [("Late Night", ["added_desc"], expected_rules)], "smart playlist creates")
            equal(state["smart_playlist_items_requests"],
                  [("sp-new", 0, 40, 200)], "smart playlist item requests")
            equal(state["smart_playlist_deletes"], ["sp-new"], "smart playlist deletes")
            equal(state["smart_playlists"], [], "remaining smart playlists")
            expected_previews = [
                ("none", 5),
                ("and(mariner_score gte float:90)", 2),
                ("and(mariner_score gte float:90,title contains text:Orbit)", 1),
                ("or(mariner_score gte float:90,title contains text:Orbit)", 3),
                ("or(mariner_score gte float:90,title contains text:Orbit,and(genre in text_list:sf))", 4),
                ("or(mariner_score gte float:90,and(genre in text_list:sf))", 3),
            ]
            previews = state["preview_requests"]
            for signature, total in previews:
                match = re.search(r"mariner_score gte float:([-0-9.]+)", signature or "")
                if match:
                    value = float(match.group(1))
                    if not 0 <= value <= 100:
                        raise RuntimeError(
                            f"Invalid numeric smart playlist preview value: {signature}"
                        )
            remaining = iter(previews)
            if not all(any(actual == wanted for actual in remaining)
                       for wanted in expected_previews):
                raise RuntimeError(
                    f"Missing smart playlist preview phases for playlist: {previews}"
                )
        elif account.username == "cinema":
            equal(state.get("item_6_reads"), 2, "direct item reads across replacement")
            statuses = state.get("stats_statuses", [])
            if len(statuses) < 2 or statuses[0] != 401 or any(s != 200 for s in statuses[1:]):
                raise RuntimeError(
                    "Unexpected stats expiry sequence for cinema: "
                    f"{statuses}"
                )
            if ("PUT", "/api/v1/items/6/playback-state") not in account.unauthorized_requests:
                raise RuntimeError(
                    "Expected a final progress save after session expiry: "
                    f"{account.unauthorized_requests}"
                )
        elif account.username == "downloader":
            statuses = state["download_get_statuses"]
            equal(statuses[:4], [200, 422, 422, 200], "download refresh statuses")
            if any(status != 200 for status in statuses[4:]):
                raise RuntimeError(
                    f"Unexpected download refresh failures for downloader: {statuses}"
                )
            equal(state["download_actions"], [
                ("cancel", "d1", 200),
                ("retry", "d4", 200),
                ("delete", "d3", 204),
            ], "download actions")
            equal(set(state["download_file_requests"]), {"d3"}, "download file requests")
            at_least(state.get("hidden_home_requests", 0), 1,
                     "hidden Home feed requests")
            phases = state.get("request_phases")
            expected_phases = list(DOWNLOADER_PHASE_ORDER)
            if not phases or not isinstance(phases, list) or any(
                not isinstance(entry, (list, tuple)) or len(entry) != 2
                for entry in phases
            ):
                raise RuntimeError(
                    f"Missing downloader request phase boundaries: {phases}"
                )
            phase_names = [entry[0] for entry in phases]
            if phase_names != expected_phases:
                raise RuntimeError(
                    f"Unexpected downloader request phases: {phase_names}"
                )
            phase_indices = [entry[1] for entry in phases]
            if any(
                not isinstance(index, int) or isinstance(index, bool)
                for index in phase_indices
            ):
                raise RuntimeError(
                    f"Invalid downloader request phase indices: {phases}"
                )
            if (phase_indices != sorted(phase_indices)
                    or any(index < 0 or index > len(account.request_log)
                           for index in phase_indices)):
                raise RuntimeError(
                    f"Out-of-range downloader request phase indices: {phases}"
                )
            phase_requests = {"preamble": account.request_log[:phase_indices[0]]}
            for position, name in enumerate(expected_phases):
                start = phase_indices[position]
                end = (
                    phase_indices[position + 1]
                    if position + 1 < len(phase_indices)
                    else len(account.request_log)
                )
                phase_requests[name] = account.request_log[start:end]

            playback_pattern = re.compile(
                r"/api/v1/items/\d+/(?:stream|hls|playback-state|subtitles"
                r"|markers|next-up|trickplay)(?:/.*)?"
            )
            playback_network = [
                (method, path) for method, path in account.request_log
                if path.startswith("/api/v1/hls/")
                or path.endswith("/playback-state")
                or playback_pattern.fullmatch(path)
            ]
            equal(playback_network, [], "offline playback network requests")
            unexpected_item_requests = [
                (method, path) for method, path in account.request_log
                if path.startswith("/api/v1/items/")
                and not (
                    method == "GET"
                    and (
                        re.fullmatch(r"/api/v1/items/\d+", path)
                        or path == "/api/v1/items/6/technical-info"
                    )
                )
            ]
            equal(unexpected_item_requests, [], "unexpected item requests")
            # Exact metadata for visible download rows (6, 7, 10) may refresh
            # during earlier Downloads surfaces or a Home feed refresh. Strict
            # playback and resume phases allow no item or technical reads, and
            # library Details owns the one item plus technical-info load.
            allowed_metadata_ids = {
                "preamble": {"6", "7", "10"},
                "home_hidden": {"6", "7", "10"},
                "offline_playback": set(),
                "offline_navigation": {"6", "7", "10"},
                "offline_resume": set(),
                "home_identity": {"6", "7", "10"},
                "library_details": {"6"},
                "local_resume": set(),
                "post_local_resume": {"6", "7", "10"},
            }
            for name in ("preamble", *expected_phases):
                entries = phase_requests[name]
                metadata_reads = [
                    path for method, path in entries
                    if method == "GET" and re.fullmatch(r"/api/v1/items/\d+", path)
                ]
                technical_reads = [
                    (method, path) for method, path in entries
                    if method == "GET"
                    and path == "/api/v1/items/6/technical-info"
                ]
                if name == "library_details":
                    equal(metadata_reads, ["/api/v1/items/6"],
                          "library Details item reads")
                    equal(technical_reads,
                          [("GET", "/api/v1/items/6/technical-info")],
                          "library Details technical-info reads")
                    continue
                equal(technical_reads, [], f"{name} technical-info reads")
                if name in ("offline_playback", "offline_resume", "local_resume"):
                    equal(metadata_reads, [], f"{name} item reads")
                    continue
                unexpected_ids = sorted({
                    path.rsplit("/", 1)[1] for path in metadata_reads
                } - allowed_metadata_ids[name])
                if unexpected_ids:
                    raise RuntimeError(
                        f"Unexpected item metadata reads for downloader in {name}: "
                        f"{metadata_reads}"
                    )
            if "/api/v1/items/6" not in [
                path for method, path in phase_requests["home_hidden"]
                if method == "GET" and path == "/api/v1/items/6"
            ]:
                raise RuntimeError(
                    "Missing hidden-feed exact-ID metadata read for downloader"
                )
            equal(self.account_media.get("downloader", set()), set(),
                  "offline media requests")
        elif account.username == "options":
            equal(state["options_requests"],
                  [("6", 200), ("7", 200)], "download option requests")
            equal(state["subtitles_requests"],
                  [("6", 200), ("7", 200)], "download subtitle requests")
            # One temporary share, one offline save, no refetch for saved export.
            equal(state["original_requests"], [("6", 200), ("6", 200), ("7", 422)],
                  "original download requests")
            equal(state["download_requests"],
                  [("7", "720p", "h264", None)], "download requests")
        elif account.username == "prefs":
            writes = list(state["preference_writes"])
            non_slider = [entry for entry in writes if entry[0] != "playback.next_up_wait"]
            equal(non_slider, [
                ("playback.autoplay_next", False, 200),
                ("playback.autoplay_next", True, 200),
                ("subtitles.prefer_forced", True, 422),
                ("subtitles.prefer_forced", True, 200),
            ], "preference writes")
            slider_writes = [entry for entry in writes if entry[0] == "playback.next_up_wait"]
            if not slider_writes:
                raise RuntimeError("Expected a committed next-up wait slider write")
            for _, value, status in slider_writes:
                if status != 200 or isinstance(value, bool) or not isinstance(value, (int, float)):
                    raise RuntimeError(f"Unexpected next-up wait write: {slider_writes}")
                if not 0 <= value <= 30 or value == 8:
                    raise RuntimeError(f"Unexpected next-up wait value: {value}")
            equal(state["preference_deletes"], [
                ("playback.next_up_wait", 204),
            ], "preference resets")
            equal(state["preference_get_count"], 4, "preference reads")
            equal(state["preferences"]["playback.autoplay_next"],
                  {"value": True, "source": "profile"}, "autoplay preference")
            equal(state["preferences"]["playback.next_up_wait"],
                  {"value": 8, "source": "default"}, "next-up wait preference")
            equal(state["preferences"]["subtitles.prefer_forced"],
                  {"value": True, "source": "profile"}, "forced subtitle preference")
            equal(state["preferences"]["playback.default_volume"],
                  {"value": 70, "source": "default"}, "volume preference")
        elif account.username == "accounting":
            statuses = state["stats_statuses"]
            if len(statuses) < 2:
                raise RuntimeError(f"Expected stats retry for accounting: {statuses}")
            equal(statuses[:2], [422, 200], "stats retry statuses")
            if any(status != 200 for status in statuses[2:]):
                raise RuntimeError(f"Unexpected stats failure for accounting: {statuses}")
            equal(state["profile_updates"],
                  [("Restored Account Admin", "38", 200)], "profile updates")
        elif account.username == "guardian":
            equal(state["pin_requests"], ["0000", "4321"], "PIN attempts")
        elif account.username == "devices":
            requests = state["device_requests"]
            actions = [entry for entry in requests if entry[0] != "GET"]
            equal(actions, [
                ("PATCH", "dev1", "My Phone", 204),
                ("POST", "merge", "dev1", "dev2", 204),
                ("POST", "revoke", "dev3", 204),
            ], "device mutations")
            index = 0
            while index < len(requests) and requests[index] == ("GET", 200):
                index += 1
            if index == 0:
                raise RuntimeError(f"Expected an initial device read: {requests}")
            expected_tail = [
                ("PATCH", "dev1", "My Phone", 204),
                ("GET", 200),
                ("POST", "merge", "dev1", "dev2", 204),
                ("GET", 200),
                ("POST", "revoke", "dev3", 204),
                ("GET", 200),
            ]
            equal(requests[index:index + len(expected_tail)], expected_tail,
                  "device refresh sequence")
            if any(entry != ("GET", 200) for entry in requests[index + len(expected_tail):]):
                raise RuntimeError(f"Unexpected extra device requests: {requests[index + len(expected_tail):]}")
            equal(sorted(device["display_name"] for device in state["devices_visible"]),
                  ["Living Room Browser"], "remaining devices")
        elif account.username == "a11y":
            boots = [entry for entry in account.theme_requests
                     if entry[1] == "/api/v1/theme/boot.js"]
            catalogs = [entry for entry in account.theme_requests
                        if entry[1] == "/api/v1/themes"]
            equal(len(boots), 4, "theme boots")
            at_least(len(catalogs), 3, "theme catalog reads")
            if any(entry[2] != 200 for entry in boots + catalogs):
                raise RuntimeError(
                    f"Unexpected theme requests for a11y: {account.theme_requests}"
                )
        elif account.username == "searcher":
            equal(state["search_requests"], [
                ("orbit", None, 0, 20, 422),
                ("orbit", None, 0, 20, 200),
            ], "search requests")
        elif account.username == "library":
            equal(state["library_browse_requests"],
                  [("films", "added_desc", 40)], "library browse requests")
            equal(
                [entry for entry in account.request_log
                 if entry[1].startswith("/api/v1/items/")],
                [],
                "library item requests",
            )
        elif account.username == "partier":
            equal(state["party_actions"], [
                ("join", "matinee", 422),
                ("join", "matinee", 200),
                ("leave", "matinee", 204),
                ("ready", "rehearsal", True, 200),
                ("start", "rehearsal", 200),
                ("leave", "rehearsal", 204),
                ("join", "rehearsal", 200),
                ("leave", "rehearsal", 204),
            ], "party actions")
            equal(state.get("party_controls", []), [
                ("matinee", "pause", 204),
            ], "party controls")
            statuses = state["party_detail_statuses"]["matinee"]
            if not statuses or statuses[-1] != 404 or any(s != 200 for s in statuses[:-1]):
                raise RuntimeError(f"Unexpected matinee detail statuses: {statuses}")
            equal(state["matinee_transitions"],
                  ["member", "lost", "gone"], "matinee transitions")
            rehearsal = state["party_detail_statuses"]["rehearsal"]
            if not rehearsal or any(status != 200 for status in rehearsal):
                raise RuntimeError(f"Unexpected rehearsal detail statuses: {rehearsal}")
            expected_party_hls = {"master.m3u8", "video.m3u8", "init.mp4", "segment_0.m4s"}
            for party_id in ("matinee", "rehearsal"):
                observed = self.party_media.get(party_id, set())
                if not expected_party_hls.issubset(observed):
                    raise RuntimeError(
                        f"Missing authenticated party HLS playback for {party_id}: {sorted(observed)}"
                    )
            at_least(state["party_events_requests"], 1, "party event streams")
            at_least(state["party_list_requests"], 2, "party list reads")
            equal(list(state["rooms"].keys()), ["rehearsal"], "remaining party rooms")


class Handler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass  # Never record credentials or request bodies.

    def drop_if_viewer_offline(self):
        control = getattr(self.server, "viewer_control", None)
        if control is None or not control.offline:
            return False
        authorization = self.headers.get("Authorization", "")
        if not authorization.startswith("Bearer "):
            return False
        token = authorization.removeprefix("Bearer ")
        account = next(
            (item for item in self.server.accounts.values()
             if secrets.compare_digest(item.token, token)),
            None,
        )
        if account is None or account.username != "viewer":
            return False
        control.record_offline_drop()
        self.close_connection = True
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        try:
            self.connection.close()
        except OSError:
            pass
        return True

    def reply(self, body, status=200, cookie=None, content_type=None):
        script = isinstance(body, str)
        data = (body if script else json.dumps(body)).encode()
        self.send_response(status)
        if data:
            if content_type is None:
                content_type = "application/javascript" if script else "application/json"
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if cookie:
            self.send_header("Set-Cookie", f"mariner_device={cookie}; Path=/; HttpOnly")
        self.end_headers()
        self.wfile.write(data)

    def hold_slow_library_browse(self, timeout=6.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            readable, _, _ = select.select([self.connection], [], [], 0.05)
            if not readable:
                continue
            try:
                peek = self.connection.recv(1, socket.MSG_PEEK)
            except OSError:
                return False
            return bool(peek)
        return True

    def reply_sse(self, events):
        payload = "".join(
            "data: " + json.dumps(event, separators=(",", ":")) + "\n\n"
            for event in events
        ).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)

    def json_body(self):
        length = int(self.headers.get("Content-Length", "0"))
        if length <= 0:
            return {}
        return json.loads(self.rfile.read(length))

    def require_account(self):
        account = self.account()
        if account is None:
            self.reply(dict(code="unauthorized", message="authentication required"), 401)
        return account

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
        account.touched = True
        device = self.headers.get("X-Mariner-Device")
        if (requires_device or device is not None) and device != account.device:
            self.server.credential_mismatches.append((account.username, self.command, urlsplit(self.path).path))
            return None
        if "login" not in account.events or "logout" in account.events or account.token_expired:
            if account.token_expired and "logout" not in account.events:
                account.unauthorized_requests.append(
                    (self.command, urlsplit(self.path).path)
                )
            return None
        with self.server.state_lock:
            account.request_log.append((self.command, urlsplit(self.path).path))
        return account

    def movie_entries(self, movies):
        detail_fields = {"cast", "crew", "genres", "companies", "trailers"}
        return [
            dict(kind="movie", item={
                key: value for key, value in movie.items()
                if key not in detail_fields
            })
            for movie in movies
        ]

    def movie_by_id(self, item_id):
        return next((movie for movie in self.server.movies if movie["id"] == item_id), None)

    def device_display_name(self, device):
        for key in ("name", "label", "platform"):
            value = device.get(key)
            if isinstance(value, str) and value.strip():
                return value
        return str(device.get("kind", "Device")).capitalize()

    def do_POST(self):
        if self.drop_if_viewer_offline():
            return
        url = urlsplit(self.path)
        path = url.path
        if path == "/api/v1/browse":
            account = self.require_account()
            if account is None:
                return
            body = self.json_body()
            scope = body.get("scope") or {}
            limit = body.get("limit")
            if account.username == "library":
                if (scope != {"kind": "library", "id": "films"}
                        or limit != LIBRARY_PAGE_LIMIT
                        or body.get("sorts") != ["added_desc"]
                        or body.get("offset") is not None
                        or body.get("filter") is not None):
                    return self.send_error(400, "Unexpected library browse request")
                try:
                    page = library_browse_page(
                        self.server.library_movies,
                        cursor=body.get("cursor"),
                        limit=limit,
                    )
                except ValueError:
                    return self.send_error(400, "Unexpected library browse request")
                account.state["library_browse_requests"].append(("films", "added_desc", 40))
                if not self.hold_slow_library_browse():
                    self.close_connection = True
                    return
                try:
                    return self.reply(page)
                except (BrokenPipeError, ConnectionResetError):
                    self.close_connection = True
                    return
            if scope == {"kind": "genre", "id": "sf"} and limit == 24:
                entries = self.movie_entries(self.server.movies)
                return self.reply(dict(items=entries, total=len(entries), offset=0, limit=24))
            if scope == {"kind": "all"} and limit == 1 and body.get("offset") == 0:
                sorts = body.get("sorts")
                if not isinstance(sorts, list):
                    return self.send_error(400, "Unexpected smart preview sorts")
                signature = filter_signature(body.get("filter"))
                total = preview_signature_total(signature)
                state = account.state
                if "preview_requests" in state:
                    state["preview_requests"].append((signature, total))
                return self.reply(dict(items=[], total=total, offset=0, limit=1))
            if scope.get("kind") == "genre" and limit == 40:
                genre_id = scope.get("id")
                sorts = body.get("sorts") or []
                token = sorts[0] if sorts else "title_asc"
                movies = list(self.server.movies[:2]) if genre_id == "sf" else []
                if token == "title_desc":
                    movies = sorted(movies, key=lambda item: item.get("title", ""), reverse=True)
                elif token == "title_asc":
                    movies = sorted(movies, key=lambda item: item.get("title", ""))
                state = account.state
                if "genre_browse_requests" in state:
                    state["genre_browse_requests"].append((genre_id, token, limit, 200))
                entries = self.movie_entries(movies)
                return self.reply(dict(items=entries, total=len(entries), offset=0, limit=limit))
            if scope.get("kind") == "person":
                person_id = scope.get("id")
                sorts = body.get("sorts") or []
                token = sorts[0] if sorts else "title_asc"
                filter_sig = browse_filter_signature(body.get("filter"))
                movies = (list(self.server.movies[:2])
                          if person_id == "person1" and filter_sig == "none" else [])
                if token == "title_desc":
                    movies = sorted(movies, key=lambda item: item.get("title", ""), reverse=True)
                else:
                    movies = sorted(movies, key=lambda item: item.get("title", ""))
                entries = self.movie_entries(movies)
                state = account.state
                if "person_browse_requests" in state:
                    state["person_browse_requests"].append((
                        person_id, token, filter_sig, limit, 200, len(entries)
                    ))
                return self.reply(dict(items=entries, total=len(entries), offset=0, limit=limit))
            if scope.get("kind") == "collection":
                collection_id = scope.get("id")
                sorts = body.get("sorts") or []
                token = sorts[0] if sorts else "title_asc"
                state = account.state
                ids = state.get("collection_items", {}).get(collection_id, [])
                movies = [self.movie_by_id(item_id) for item_id in ids]
                movies = [movie for movie in movies if movie is not None]
                filter_sig = browse_filter_signature(body.get("filter"))
                if filter_sig == "rating>=8":
                    movies = [movie for movie in movies if (movie.get("rating") or 0) >= 8]
                if token == "title_desc":
                    movies = sorted(movies, key=lambda item: item.get("title", ""), reverse=True)
                else:
                    movies = sorted(movies, key=lambda item: item.get("title", ""))
                entries = self.movie_entries(movies)
                if "collection_detail_browses" in state:
                    state["collection_detail_browses"].append((
                        collection_id, token, filter_sig, limit, 200, len(entries)
                    ))
                return self.reply(dict(items=entries, total=len(entries), offset=0, limit=limit))
            return self.send_error(400, "Unexpected browse scope")
        if path == "/api/v1/browse/favorites":
            account = self.require_account()
            if account is None:
                return
            body = self.json_body()
            if body.get("scope") != {"kind": "favorites"}:
                return self.send_error(400, "Unexpected favorites scope")
            sorts = body.get("sorts") or []
            token = sorts[0] if sorts else ""
            movies = []
            for item_id in ("6", "7"):
                movie = self.movie_by_id(item_id)
                if movie is not None:
                    copy_movie = dict(movie)
                    copy_movie["favorited"] = True
                    movies.append(copy_movie)
            if token == "title_asc":
                movies = sorted(movies, key=lambda item: item.get("title", ""))
            state = account.state
            if "favorite_requests" in state:
                state["favorite_requests"].append((token, body.get("limit"), 200))
            return self.reply(dict(items=movies, total=len(movies), offset=0,
                                   limit=body.get("limit", 40)))
        if path == "/api/v1/auth/login":
            body = self.json_body()
            username = body.get("username")
            account = self.server.accounts.get(username)
            if account is not None:
                account.touched = True
            if account is None or body.get("password") != account.password:
                if account is not None:
                    account.events.append("rejected")
                return self.reply(dict(code="unauthorized", message="invalid username or password"), 401)
            account.token_expired = False
            account.events.append("login")
            return self.reply(
                dict(token=account.token, user=account_viewer(account, account.login_name)),
                cookie=account.device,
            )
        if path == "/api/v1/auth/logout":
            account = self.account()
            if account is not None:
                account.events.append("logout")
                return self.reply("")
        if path == "/api/v1/auth/pin-override":
            account = self.require_account()
            if account is None:
                return
            body = self.json_body()
            pin = body.get("pin")
            state = account.state
            if "pin_requests" in state:
                state["pin_requests"].append(pin)
            if account.username == "guardian" and pin == "0000":
                account.auth_requests.append(("POST", path, 401))
                return self.reply(
                    dict(code="unauthorized", message="invalid username or password"), 401
                )
            if account.username == "guardian" and pin == "4321":
                account.auth_requests.append(("POST", path, 200))
                return self.reply("", 204)
            return self.reply(dict(code="invalid", message="Unexpected PIN override"), 422)
        if path == "/api/v1/collections":
            account = self.require_account()
            if account is None:
                return
            body = self.json_body()
            name = body.get("name")
            if not isinstance(name, str) or not name.strip():
                return self.send_error(400, "Unexpected collection name")
            state = account.state
            collections = state.setdefault("collections", [])
            items = state.setdefault("collection_items", {})
            existing = {item["id"] for item in collections}
            index = len(collections) + 1
            collection_id = f"col-{index}"
            while collection_id in existing:
                index += 1
                collection_id = f"col-{index}"
            collections.append(dict(id=collection_id, name=name))
            items[collection_id] = []
            if "collection_mutations" in state:
                state["collection_mutations"].append(("create", name, 200))
            return self.reply(dict(id=collection_id, name=name, item_count=0))
        add_collection = re.fullmatch(r"/api/v1/collections/([^/]+)/items", path)
        if add_collection:
            account = self.require_account()
            if account is None:
                return
            collection_id = add_collection[1]
            body = self.json_body()
            item_id = body.get("media_item_id")
            show_id = body.get("show_id")
            if not item_id and not show_id:
                return self.send_error(400, "Unexpected collection item")
            state = account.state
            failures = state.setdefault("add_item_failures", {})
            if failures.get(collection_id, 0) > 0:
                failures[collection_id] -= 1
                if "collection_mutations" in state:
                    state["collection_mutations"].append((
                        "add", collection_id, item_id or show_id, 422
                    ))
                return self.reply(
                    dict(code="invalid", message="Could not add this item"), 422
                )
            if item_id:
                state.setdefault("collection_items", {}).setdefault(collection_id, [])
                if item_id not in state["collection_items"][collection_id]:
                    state["collection_items"][collection_id].append(item_id)
            else:
                state.setdefault("collection_shows", {}).setdefault(collection_id, [])
                if show_id not in state["collection_shows"][collection_id]:
                    state["collection_shows"][collection_id].append(show_id)
            if "collection_mutations" in state:
                state["collection_mutations"].append((
                    "add", collection_id, item_id or show_id, 204
                ))
            return self.reply("", 204)
        if path == "/api/v1/smart-playlists":
            account = self.require_account()
            if account is None:
                return
            body = self.json_body()
            name = body.get("name")
            rules = body.get("rules")
            sorts = body.get("sorts") or []
            if not isinstance(name, str) or not name.strip():
                return self.send_error(400, "Unexpected smart playlist name")
            state = account.state
            playlists = state.setdefault("smart_playlists", [])
            existing = {item["id"] for item in playlists}
            playlist_id = "sp-new"
            index = 2
            while playlist_id in existing:
                playlist_id = f"sp-{index}"
                index += 1
            response = dict(id=playlist_id, name=name, rules=rules, sorts=",".join(sorts))
            playlists.append(response)
            if "smart_playlist_creates" in state:
                state["smart_playlist_creates"].append((name, sorts, rules))
            return self.reply(response)
        merge_device = re.fullmatch(r"/api/v1/me/devices/([^/]+)/merge", path)
        if merge_device:
            account = self.require_account()
            if account is None:
                return
            body = self.json_body()
            source_id = merge_device[1]
            target_id = body.get("target_id")
            state = account.state
            devices = state.setdefault("devices", [])
            if not any(item["id"] == target_id for item in devices) or not any(
                    item["id"] == source_id for item in devices):
                return self.send_error(404)
            state["devices"] = [item for item in devices if item["id"] != source_id]
            state.setdefault("device_requests", []).append((
                "POST", "merge", source_id, target_id, 204
            ))
            return self.reply("", 204)
        revoke_device = re.fullmatch(r"/api/v1/me/devices/([^/]+)/revoke", path)
        if revoke_device:
            account = self.require_account()
            if account is None:
                return
            device_id = revoke_device[1]
            state = account.state
            devices = state.setdefault("devices", [])
            if not any(item["id"] == device_id for item in devices):
                return self.send_error(404)
            state["devices"] = [item for item in devices if item["id"] != device_id]
            state.setdefault("device_requests", []).append(("POST", "revoke", device_id, 204))
            return self.reply("", 204)
        download_action = re.fullmatch(r"/api/v1/downloads/([^/]+)/(cancel|retry)", path)
        if download_action:
            account = self.require_account()
            if account is None:
                return
            download_id, action = download_action[1], download_action[2]
            state = account.state
            item = next((entry for entry in state.get("downloads", [])
                         if entry["id"] == download_id), None)
            if item is None:
                return self.send_error(404)
            if action == "cancel":
                item["status"] = "cancelled"
                item["progress"] = None
                item["error"] = "Cancelled by viewer"
            else:
                item["status"] = "preparing"
                item["error"] = None
                item["progress"] = dict(done=1, unit="percent", percent=1.0, rate=1.5, total=100)
            state.setdefault("download_actions", []).append((action, download_id, 200))
            return self.reply(item)
        request_download = re.fullmatch(r"/api/v1/items/([^/]+)/download", path)
        if request_download:
            account = self.require_account()
            if account is None:
                return
            item_id = request_download[1]
            body = self.json_body()
            state = account.state
            if "download_requests" in state:
                state["download_requests"].append((
                    item_id, body.get("tier"), body.get("video_codec"),
                    body.get("subtitle_track_id"),
                ))
            movie = self.movie_by_id(item_id)
            title = movie.get("title", "Title") if movie else "Title"
            tier = body.get("tier") or "720p"
            codec = body.get("video_codec") or "h264"
            return self.reply(dict(
                id="d-new", user_id=f"u-{account.username}", media_item_id=item_id,
                title=title, status="queued", tier_name=tier, container="mp4",
                video_codec=codec, audio_codec="aac", estimated_bytes=1048576,
                created_at=1700000000, subtitle_track_id=body.get("subtitle_track_id"),
            ))
        party_action = re.fullmatch(r"/api/v1/parties/([^/]+)/(join|ready|start|leave)", path)
        if party_action:
            account = self.require_account()
            if account is None:
                return
            party_id, action = party_action[1], party_action[2]
            state = account.state
            rooms = state.get("rooms", {})
            room = rooms.get(party_id)
            if room is None:
                return self.reply(dict(code="not_found", message="party not found"), 404)
            if action == "join":
                if party_id == "matinee":
                    if state.get("join_attempts", 0) == 0:
                        state["join_attempts"] = 1
                        state["party_actions"].append(("join", party_id, 422))
                        return self.reply(
                            dict(code="invalid", message="Room is full"), 422
                        )
                    state["join_attempts"] = state.get("join_attempts", 0) + 1
                    viewer_id = f"u-{account.username}"
                    if not any(seat["user_id"] == viewer_id for seat in room["seats"]):
                        room["seats"].append(dict(
                            user_id=viewer_id, display_name="Party Viewer", ready=True,
                            connected=True, avatar_key=None,
                        ))
                    state["matinee_stage"] = "joined"
                    state["party_actions"].append(("join", party_id, 200))
                    return self.reply(room)
                viewer_id = f"u-{account.username}"
                if not any(seat["user_id"] == viewer_id for seat in room["seats"]):
                    room["seats"].append(dict(
                        user_id=viewer_id, display_name="Party Viewer", ready=True,
                        connected=True, avatar_key=None,
                    ))
                state["party_actions"].append(("join", party_id, 200))
                return self.reply(room)
            if action == "ready":
                body = self.json_body()
                ready = body.get("ready")
                if not isinstance(ready, bool):
                    return self.send_error(400, "Unexpected ready state")
                viewer_id = f"u-{account.username}"
                for seat in room["seats"]:
                    if seat["user_id"] == viewer_id:
                        seat["ready"] = ready
                        seat["connected"] = True
                state["party_actions"].append(("ready", party_id, ready, 200))
                return self.reply(room)
            if action == "start":
                room["state"] = "live"
                if party_id in PARTY_HLS_SESSIONS:
                    room["transport"] = party_transport(party_id)
                state["party_actions"].append(("start", party_id, 200))
                return self.reply(room)
            if action == "leave":
                state["party_actions"].append(("leave", party_id, 204))
                viewer_id = f"u-{account.username}"
                room["seats"] = [seat for seat in room["seats"]
                                 if seat["user_id"] != viewer_id]
                if party_id == "matinee" and state.get("matinee_stage") == "lost":
                    state["matinee_stage"] = "left"
                return self.reply("", 204)
            return self.send_error(404)
        party_control = re.fullmatch(r"/api/v1/parties/([^/]+)/control", path)
        if party_control:
            account = self.require_account()
            if account is None:
                return
            party_id = party_control[1]
            state = account.state
            room = state.get("rooms", {}).get(party_id)
            if room is None:
                return self.reply(dict(code="not_found", message="party not found"), 404)
            body = self.json_body()
            action = body.get("action")
            if action not in ("play", "pause", "seek", "set_subtitle"):
                return self.send_error(400, "Unexpected party control")
            state.setdefault("party_controls", []).append((party_id, action, 204))
            if (party_id == "matinee" and action == "pause"
                    and state.get("matinee_stage") in ("joined", "member")):
                state["matinee_stage"] = "lost"
                state.setdefault("matinee_transitions", []).append("lost")
                viewer_id = f"u-{account.username}"
                room["seats"] = [seat for seat in room["seats"]
                                 if seat["user_id"] != viewer_id]
            return self.reply("", 204)
        self.send_error(404)

    def do_PATCH(self):
        if self.drop_if_viewer_offline():
            return
        url = urlsplit(self.path)
        match = re.fullmatch(r"/api/v1/me/devices/([^/]+)", url.path)
        if not match:
            return self.send_error(404)
        account = self.require_account()
        if account is None:
            return
        body = self.json_body()
        if "name" not in body:
            return self.send_error(400, "Unexpected device rename")
        device_id = match[1]
        state = account.state
        device = next((item for item in state.get("devices", [])
                       if item["id"] == device_id), None)
        if device is None:
            return self.send_error(404)
        name = body.get("name")
        if isinstance(name, str) and name.strip():
            device["name"] = name
        else:
            device.pop("name", None)
        state.setdefault("device_requests", []).append((
            "PATCH", device_id, name, 204
        ))
        return self.reply("", 204)

    def do_PUT(self):
        if self.drop_if_viewer_offline():
            return
        body = self.json_body()
        url = urlsplit(self.path)
        path = url.path
        if path == "/api/v1/items/6/playback-state":
            account = self.account()
            if account is None or account.username not in ("cinema", "adaptive", "settings"):
                return self.reply(dict(code="unauthorized", message="authentication required"), 401)
            position = body.get("position_seconds")
            if not isinstance(position, (float, int)) or not 0 <= position <= 60 or body.get("duration_seconds") != 60:
                return self.send_error(422, "Unexpected playback position or duration")
            if position < 3:
                return self.reply("", 204)
            self.server.saved_positions[account.username] = position
            return self.reply(dict(media_item_id="6", position_seconds=position, duration_seconds=60,
                                   completed=position >= 57, updated_at=1_700_000_001))
        if path == "/api/v1/me/password":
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
        if path == "/api/v1/me/theme":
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
            return self.reply(account_viewer(account, name)["profile"])
        if path == "/api/v1/me/profile":
            account = self.require_account()
            if account is None:
                return
            display = body.get("display_name")
            if not isinstance(display, str) or not display.strip():
                return self.send_error(400, "Unexpected profile name")
            avatar_key = body.get("avatar_key")
            account.avatar_key = avatar_key
            state = account.state
            if "profile_updates" in state:
                state["profile_updates"].append((display.strip(), avatar_key, 200))
            profile = account_viewer(account, display.strip())["profile"]
            return self.reply(profile)
        rename_collection = re.fullmatch(r"/api/v1/collections/([^/]+)", path)
        if rename_collection and self.command == "PUT":
            account = self.require_account()
            if account is None:
                return
            collection_id = rename_collection[1]
            name = body.get("name")
            if not isinstance(name, str) or not name.strip():
                return self.send_error(400, "Unexpected collection name")
            state = account.state
            collection = next((item for item in state.get("collections", [])
                               if item["id"] == collection_id), None)
            if collection is None:
                return self.send_error(404)
            collection["name"] = name
            items = state.get("collection_items", {}).get(collection_id, [])
            if "collection_mutations" in state:
                state["collection_mutations"].append(("rename", collection_id, name, 200))
            return self.reply(dict(id=collection_id, name=name, item_count=len(items)))
        if path.startswith("/api/v1/me/preferences/"):
            account = self.require_account()
            if account is None:
                return
            key = unquote(path.removeprefix("/api/v1/me/preferences/"))
            if account.username == "viewer" and key == "onboarding.tour_completed":
                status = self.server.viewer_control.begin_write()
                if status == 200:
                    return self.reply(dict(
                        key=key, value=True, source="profile", applied=True
                    ))
                if status == 503:
                    return self.reply(
                        dict(code="unavailable", message="Onboarding write timed out"),
                        503,
                    )
                return self.reply(
                    dict(code="internal", message="Onboarding write failed"),
                    500,
                )
            state = account.state
            if "preferences" not in state:
                return self.send_error(404)
            value = body.get("value")
            if key == "subtitles.prefer_forced" and state.get("fail_prefer_forced_once"):
                state["fail_prefer_forced_once"] = False
                state["preference_writes"].append((key, value, 422))
                return self.reply(
                    dict(code="invalid", message="Preferences are temporarily unavailable"), 422
                )
            if key not in state["preferences"]:
                return self.reply(dict(code="invalid", message="Unknown preference"), 422)
            state["preferences"][key] = dict(value=value, source="profile")
            state["preference_writes"].append((key, value, 200))
            return self.reply(dict(key=key, value=value, source="profile", applied=True))
        self.send_error(404)

    def do_DELETE(self):
        if self.drop_if_viewer_offline():
            return
        url = urlsplit(self.path)
        path = url.path
        if path == self.server.settings_hls_path:
            account = self.account()
            if (not self.server.settings_hls_reader
                    or self.server.settings_hls_released
                    or account is not self.server.accounts["settings"]
                    or parse_qs(url.query) != {"client_session_id": [self.server.settings_hls_reader]}):
                return self.send_error(400, "Unexpected reader release")
            self.server.settings_hls_released = True
            return self.reply("", 204)
        if path == self.server.hls_path:
            query = parse_qs(url.query)
            deleted_by = self.account()
            self.server.hls_delete_attempts.append(dict(
                query=query,
                authenticated=deleted_by is not None,
                released=self.server.hls_released,
                has_reader=bool(self.server.hls_reader),
            ))
            if (not self.server.hls_reader or self.server.hls_released
                    or deleted_by is not self.server.accounts["adaptive"]
                    or query != {"client_session_id": [self.server.hls_reader]}):
                return self.send_error(400, "Unexpected reader release")
            self.server.hls_released = True
            return self.reply("", 204)
        remove_collection_item = re.fullmatch(r"/api/v1/collections/([^/]+)/items/([^/]+)", path)
        if remove_collection_item:
            account = self.require_account()
            if account is None:
                return
            collection_id, item_id = remove_collection_item[1], remove_collection_item[2]
            state = account.state
            items = state.setdefault("collection_items", {}).setdefault(collection_id, [])
            if item_id in items:
                items.remove(item_id)
            if "collection_mutations" in state:
                state["collection_mutations"].append(("remove", collection_id, item_id, 204))
            return self.reply("", 204)
        delete_collection = re.fullmatch(r"/api/v1/collections/([^/]+)", path)
        if delete_collection:
            account = self.require_account()
            if account is None:
                return
            collection_id = delete_collection[1]
            state = account.state
            state["collections"] = [item for item in state.get("collections", [])
                                    if item["id"] != collection_id]
            state.get("collection_items", {}).pop(collection_id, None)
            state.get("collection_shows", {}).pop(collection_id, None)
            if "collection_mutations" in state:
                state["collection_mutations"].append(("delete", collection_id, 204))
            return self.reply("", 204)
        delete_playlist = re.fullmatch(r"/api/v1/smart-playlists/([^/]+)", path)
        if delete_playlist:
            account = self.require_account()
            if account is None:
                return
            playlist_id = delete_playlist[1]
            state = account.state
            state["smart_playlists"] = [item for item in state.get("smart_playlists", [])
                                        if item["id"] != playlist_id]
            if "smart_playlist_deletes" in state:
                state["smart_playlist_deletes"].append(playlist_id)
            return self.reply("", 204)
        delete_preference = re.fullmatch(r"/api/v1/me/preferences/(.+)", path)
        if delete_preference:
            account = self.require_account()
            if account is None:
                return
            key = unquote(delete_preference[1])
            state = account.state
            if "preferences" not in state:
                return self.send_error(404)
            definition = next((item for item in PREFERENCE_DEFINITIONS if item["key"] == key), None)
            if definition is None:
                return self.send_error(404)
            state["preferences"][key] = dict(value=definition["value"], source=definition["source"])
            state.setdefault("preference_deletes", []).append((key, 204))
            return self.reply("", 204)
        delete_download = re.fullmatch(r"/api/v1/downloads/([^/]+)", path)
        if delete_download:
            account = self.require_account()
            if account is None:
                return
            download_id = delete_download[1]
            state = account.state
            state["downloads"] = [item for item in state.get("downloads", [])
                                  if item["id"] != download_id]
            if "download_actions" in state:
                state["download_actions"].append(("delete", download_id, 204))
            return self.reply("", 204)
        return self.send_error(400, "Unexpected reader release")

    def serve_movie(self, name, username, party_id=None):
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
        self.server.account_media.setdefault(username, set()).add(name)
        if party_id is not None:
            self.server.party_media.setdefault(party_id, set()).add(name)
        self.wfile.write(data[start:end + 1])

    def do_GET(self):
        if self.drop_if_viewer_offline():
            return
        if self.path == "/api/v1/items/6/stream":
            return self.serve_movie("pattern.mp4", "cinema")
        url = urlsplit(self.path)
        for party_id, session_id in PARTY_HLS_SESSIONS.items():
            prefix = f"/api/v1/hls/{session_id}/"
            if url.path.startswith(prefix):
                return self.serve_movie(
                    url.path.removeprefix(prefix), "partier", party_id=party_id
                )
        if url.path.startswith(self.server.hls_path + "/") and self.server.hls_reader:
            return self.serve_movie(url.path.removeprefix(self.server.hls_path + "/"), "adaptive")
        if (url.path.startswith(self.server.settings_hls_path + "/")
                and self.server.settings_hls_reader):
            return self.serve_movie(
                url.path.removeprefix(self.server.settings_hls_path + "/"), "settings"
            )
        # Image, avatar, boot script and subtitle text requests carry the bearer token alone.
        resource = (self.path.startswith("/api/v1/images/")
                    or self.path.startswith("/avatars/")
                    or self.path in ("/api/v1/locale/boot.js", "/api/v1/theme/boot.js")
                    or re.fullmatch(r"/api/v1/items/\d+/subtitles/[^/?]+", url.path))
        account = self.account(requires_device=not resource)
        if account is None:
            return self.reply(dict(code="unauthorized", message="authentication required"), 401)
        if account.username == "adaptive" and url.path == "/api/v1/items/6/hls":
            query = parse_qs(url.query)
            reader = query.get("client_session_id", [])
            if self.server.hls_reader or len(reader) != 1 or query.get("start_seconds") != ["0.000"]:
                account.state.setdefault("hls_rejections", []).append(
                    dict(reader=reader, query=query)
                )
                return self.send_error(400, "Unexpected reader registration")
            self.server.hls_reader = reader[0]
            account.state.setdefault("hls_registrations", []).append(
                (url.path, reader[0], query.get("start_seconds"))
            )
            return self.reply(dict(session_id=self.server.hls_id, active_tiers=["source"],
                                   master_playlist_url=self.server.hls_path + "/master.m3u8",
                                   duration_seconds=60, start_seconds=0))
        if account.username == "settings" and url.path == "/api/v1/items/6/hls":
            query = parse_qs(url.query)
            reader = query.get("client_session_id", [])
            if (self.server.settings_hls_reader or len(reader) != 1
                    or query.get("start_seconds") != ["0.000"]):
                return self.send_error(400, "Unexpected reader registration")
            self.server.settings_hls_reader = reader[0]
            return self.reply(dict(
                session_id=self.server.settings_hls_id,
                active_tiers=["1080p", "720p", "480p"],
                master_playlist_url=self.server.settings_hls_path + "/master.m3u8",
                duration_seconds=60, start_seconds=0,
            ))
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
        if account.username == "settings":
            if url.path == "/api/v1/items/6/technical-info":
                return self.reply(dict(probe_state="ok", summary=dict(
                    container="matroska", video_codec="h264", audio_codec="aac",
                    duration_seconds=60, created_at=1, updated_at=2)))
            if url.path == "/api/v1/items/6/playback-state":
                return self.reply(dict(code="not_found", message="No playback state"), 404)
            if url.path == "/api/v1/items/6/next-up":
                return self.reply("", 204)
            if url.path == "/api/v1/items/6/subtitles":
                return self.reply([
                    dict(id="sub-en", media_item_id="6", format="vtt", source="embedded",
                         servable=True, burnable=False, forced=False, is_default=False,
                         hearing_impaired=False, language="en", title="English"),
                    dict(id="sub-pgs", media_item_id="6", format="hdmv_pgs_subtitle",
                         source="embedded", servable=False, burnable=False, forced=False,
                         is_default=False, hearing_impaired=False, language="en",
                         title="Image track"),
                ])
            if url.path == "/api/v1/items/6/subtitles/sub-en":
                return self.reply(
                    "WEBVTT\n\n00:00:00.000 --> 00:00:55.000\nOrbital approach confirmed.\n",
                    content_type="text/vtt",
                )
            if url.path == "/api/v1/items/6/markers":
                return self.reply(dict(markers=[
                    dict(id="ch1", kind="chapter", start_seconds=0, end_seconds=20,
                         title="Opening", source="embedded"),
                    dict(id="ch2", kind="chapter", start_seconds=20, end_seconds=40,
                         title="Relay", source="embedded"),
                    dict(id="ch3", kind="chapter", start_seconds=40, end_seconds=60,
                         title="Docking", source="embedded"),
                ], analysis_status="completed"))
        if account.username == "options":
            state = account.state
            option_match = re.fullmatch(r"/api/v1/items/([67])/download/options", url.path)
            if option_match:
                item_id = option_match[1]
                state.setdefault("options_requests", []).append((item_id, 200))
                filename = "interstellar.mkv" if item_id == "6" else "dune.mkv"
                size_bytes = len(DOWNLOAD_ORIGINAL_MKV) if item_id == "6" else 4000000000
                return self.reply(dict(
                    tiers=[
                        dict(name="720p", width=1280, height=720, video_bitrate_kbps=2500),
                        dict(name="480p", width=854, height=480, video_bitrate_kbps=1200),
                    ],
                    codecs=[
                        dict(video_codec="h264", container="mp4", label="H.264", hardware=True),
                        dict(video_codec="hevc", container="mp4", label="HEVC", hardware=False),
                    ],
                    original=dict(filename=filename, size_bytes=size_bytes,
                                  content_type="video/x-matroska", audio_codec="dts",
                                  container="mkv", duration_seconds=6960, video_codec="hevc"),
                ))
            subtitle_match = re.fullmatch(r"/api/v1/items/([67])/subtitles", url.path)
            if subtitle_match:
                item_id = subtitle_match[1]
                state.setdefault("subtitles_requests", []).append((item_id, 200))
                return self.reply([dict(
                    id="sub-en", media_item_id=item_id, format="vtt", source="embedded",
                    servable=True, burnable=False, forced=False, is_default=False,
                    hearing_impaired=False, language="en", title="English",
                )])
            if url.path == "/api/v1/items/7/technical-info":
                return self.reply(dict(probe_state="ok", summary=dict(
                    container="matroska", video_codec="h264", audio_codec="aac",
                    duration_seconds=6960, created_at=1, updated_at=2)))
            if url.path == "/api/v1/items/6/download/original":
                state.setdefault("original_requests", []).append(("6", 200))
                return self.reply(DOWNLOAD_ORIGINAL_MKV, content_type="video/x-matroska")
            if url.path == "/api/v1/items/7/download/original":
                state.setdefault("original_requests", []).append(("7", 422))
                return self.reply(
                    dict(code="invalid", message="Original file is unavailable"), 422
                )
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
            return self.reply(account_viewer(account, account.restored_name))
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
            if account.username == "library":
                return self.reply(library_home_feed(self.server.library_movies))
            if account.username != "viewer" or account.home_requests > 1:
                hidden = self.server.home_control.hidden_item_ids(account.username)
                if hidden:
                    with self.server.state_lock:
                        account.state["hidden_home_requests"] = (
                            account.state.get("hidden_home_requests", 0) + 1
                        )
                movies = [movie for movie in self.server.movies if movie["id"] not in hidden]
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
                if movie["id"] == "6":
                    account.state["item_6_reads"] = account.state.get("item_6_reads", 0) + 1
                if account.username in ("cinema", "adaptive", "settings") and movie["id"] == "6":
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
            query_values = parse_qs(url.query)
            raw_query = query_values.get("q", [""])[0]
            query = raw_query.lower()
            item_type = query_values.get("type", [None])[0]
            offset = int(query_values.get("offset", ["0"])[0])
            limit = int(query_values.get("limit", ["20"])[0])
            state = account.state
            if "search_requests" in state:
                if state.get("search_failures", 0) > 0:
                    state["search_failures"] -= 1
                    state["search_requests"].append((raw_query, item_type, offset, limit, 422))
                    return self.reply(
                        dict(code="invalid", message="Search is temporarily unavailable"), 422
                    )
                state["search_requests"].append((raw_query, item_type, offset, limit, 200))
            results = [dict(kind="tv", show=self.server.show, episode_count=1)] if query == "orbit" else []
            return self.reply(dict(items=results, total=len(results), offset=0, limit=20, people=[]))
        if url.path == "/api/v1/genres":
            state = account.state
            if "genre_requests" in state:
                state["genre_requests"].append(200)
            return self.reply(GENRES)
        if url.path == "/api/v1/people":
            query = parse_qs(url.query)
            offset = int(query.get("offset", ["0"])[0])
            limit = int(query.get("limit", ["40"])[0])
            sort = query.get("sort", ["credits"])[0]
            direction = query.get("direction", [None])[0]
            role_raw = query.get("role", [None])[0]
            roles = set(role_raw.split(",")) if role_raw else set()
            expected_direction = {"credits": "desc", "name": "asc", "recent": None}.get(sort)
            if sort not in ("credits", "name", "recent") or direction != expected_direction:
                return self.send_error(400, "Unexpected people sort")
            filtered = [person for person, person_roles in PEOPLE
                        if not roles or person_roles & roles]
            if sort == "name":
                filtered.sort(key=lambda person: person["name"])
            elif sort == "credits":
                filtered.sort(key=lambda person: person["credit_count"], reverse=True)
            state = account.state
            if "people_requests" in state:
                state["people_requests"].append((
                    offset, limit, sort, direction, role_raw, 200
                ))
            page = filtered[offset:offset + limit]
            return self.reply(dict(people=page, total=len(filtered), offset=offset, limit=limit))
        person_match = re.fullmatch(r"/api/v1/people/([^/]+)", url.path)
        if person_match:
            person_id = person_match[1]
            person = PEOPLE_BY_ID.get(person_id)
            if person is None:
                return self.send_error(404)
            state = account.state
            if "person_get_requests" in state:
                state["person_get_requests"].append((person_id, 200))
            return self.reply(person)
        if url.path == "/api/v1/collections":
            state = account.state
            if "collections" not in state:
                return self.reply([])
            state["collection_get_count"] = state.get("collection_get_count", 0) + 1
            query = parse_qs(url.query)
            contains_item = query.get("contains_item_id", [None])[0]
            contains_show = query.get("contains_show_id", [None])[0]
            result = []
            for collection in state["collections"]:
                collection_id = collection["id"]
                items = state.setdefault("collection_items", {}).setdefault(collection_id, [])
                entry = dict(id=collection_id, name=collection["name"], item_count=len(items))
                if contains_item is not None:
                    entry["contains_target"] = contains_item in items
                if contains_show is not None:
                    shows = state.get("collection_shows", {}).get(collection_id, [])
                    entry["contains_target"] = contains_show in shows
                result.append(entry)
            return self.reply(result)
        if url.path == "/api/v1/smart-playlists":
            state = account.state
            if "smart_playlists" not in state:
                return self.reply([])
            state["smart_playlist_get_count"] = state.get("smart_playlist_get_count", 0) + 1
            return self.reply(state["smart_playlists"])
        playlist_items = re.fullmatch(r"/api/v1/smart-playlists/([^/]+)/items", url.path)
        if playlist_items:
            playlist_id = playlist_items[1]
            query = parse_qs(url.query)
            offset = int(query.get("offset", ["0"])[0])
            limit = int(query.get("limit", ["40"])[0])
            state = account.state
            if not any(item["id"] == playlist_id for item in state.get("smart_playlists", [])):
                return self.send_error(404)
            if "smart_playlist_items_requests" in state:
                state["smart_playlist_items_requests"].append((
                    playlist_id, offset, limit, 200
                ))
            movies = [movie for movie in self.server.movies if movie["id"] in ("6", "7")]
            entries = self.movie_entries(movies)
            return self.reply(dict(items=entries, total=len(entries), offset=offset, limit=limit))
        if url.path == "/api/v1/me/preferences":
            if account.username == "downloader":
                # Both the initial server card and a later saved copy can resume.
                return self.reply(dict(preferences=[
                    dict(key="onboarding.tour_completed", value=True, source="profile",
                         kind="bool", section="onboarding", options=[], hidden=True),
                    dict(key="playback.resume_behaviour", value="ask", source="profile",
                         kind="oneof", section="playback", options=["ask", "resume", "restart"], hidden=False),
                ]))
            if account.username == "viewer" and hasattr(self.server, "viewer_control"):
                completed = self.server.viewer_control.record_preference_get()
                return self.reply(dict(preferences=[dict(
                    key="onboarding.tour_completed", value=completed,
                    source="profile" if completed else "default",
                    kind="bool", section="onboarding", options=[], hidden=True,
                )]))
            state = account.state
            if "preferences" in state:
                state["preference_get_count"] = state.get("preference_get_count", 0) + 1
                return self.reply(preference_response(state))
            return self.reply(dict(preferences=[dict(key="onboarding.tour_completed", value=True,
                source="profile", kind="bool", section="onboarding", options=[], hidden=True)]))
        if url.path == "/api/v1/downloads":
            state = account.state
            if "download_get_statuses" not in state:
                return self.reply([])
            statuses = state["download_get_statuses"]
            failure = len(statuses) in (1, 2)
            status = 422 if failure else 200
            statuses.append(status)
            if failure:
                return self.reply(
                    dict(code="invalid", message="Downloads refresh unavailable"), 422
                )
            return self.reply(copy.deepcopy(state.get("downloads", [])))
        download_file = re.fullmatch(r"/api/v1/downloads/([^/]+)/file", url.path)
        if download_file:
            state = account.state
            if "download_file_requests" not in state:
                return self.send_error(404)
            download_id = download_file[1]
            state["download_file_requests"].append(download_id)
            payload = b"fixture-mp4"
            if account.username == "downloader" and download_id == "d3":
                asset = self.server.assets.get("pattern.mp4")
                if asset:
                    payload = asset[1]
            first_request = state["download_file_requests"].count(download_id) == 1
            slow = account.username == "downloader" and download_id == "d3" and first_request
            chunks = 8 if slow else 1
            delay = 0.55 if slow else 0
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            chunk_size = max(1, (len(payload) + chunks - 1) // chunks)
            for start in range(0, len(payload), chunk_size):
                try:
                    self.wfile.write(payload[start:start + chunk_size])
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    return
                if delay and start + chunk_size < len(payload):
                    time.sleep(delay)
            return
        if url.path == "/api/v1/me/devices":
            state = account.state
            if "devices" not in state:
                return self.reply([])
            if "device_requests" in state:
                state["device_requests"].append(("GET", 200))
            now = int(time.time())
            visible = []
            for device in state["devices"]:
                payload = {key: value for key, value in device.items() if not key.startswith("_")}
                payload["last_seen_at"] = now - int(device.get("_ago", 0))
                visible.append(payload)
            state["devices_visible"] = [
                {"display_name": self.device_display_name(device)}
                for device in state["devices"]
            ]
            return self.reply(visible)
        if url.path == "/api/v1/me/stats":
            state = account.state
            if account.username == "accounting" and "stats_statuses" in state and "restore" in account.events:
                status = 422 if not state.get("stats_failed") else 200
                state["stats_failed"] = True
                state["stats_statuses"].append(status)
                if status == 422:
                    return self.reply(
                        dict(code="invalid", message="Watch stats are temporarily unavailable"), 422
                    )
            if account.username == "cinema" and "stats_statuses" in state:
                if state.get("stats_expiry_pending"):
                    state["stats_expiry_pending"] = False
                    state["stats_statuses"].append(401)
                    account.events.append("expired")
                    account.token_expired = True
                    return self.reply(
                        dict(code="unauthorized", message="authentication required"), 401
                    )
                state["stats_statuses"].append(200)
            months = [dict(month=f"2026-{n:02d}", watched_seconds=hours * 3600)
                      for n, hours in enumerate([8, 14, 11, 23, 16, 20], 1)]
            return self.reply(dict(total_watched_seconds=92 * 3600, total_completed_items=43,
                                   total_plays=65, monthly=months))
        if url.path == "/api/v1/parties":
            state = account.state
            if "rooms" in state:
                state["party_list_requests"] = state.get("party_list_requests", 0) + 1
                return self.reply([party_summary(detail) for detail in state["rooms"].values()])
            return self.reply([])
        party_events = re.fullmatch(r"/api/v1/parties/([^/]+)/events", url.path)
        if party_events:
            party_id = party_events[1]
            state = account.state
            if "rooms" not in state or party_id not in state["rooms"]:
                return self.reply(dict(code="not_found", message="party not found"), 404)
            state["party_events_requests"] = state.get("party_events_requests", 0) + 1
            # Room events are finite; the live player reconnects and resyncs
            # through the detail endpoint, which drives membership loss from
            # the deterministic matinee pause-control state.
            return self.reply_sse([])
        party_detail = re.fullmatch(r"/api/v1/parties/([^/]+)", url.path)
        if party_detail:
            party_id = party_detail[1]
            state = account.state
            if "rooms" not in state:
                return self.reply(dict(code="not_found", message="party not found"), 404)
            statuses = state.setdefault("party_detail_statuses", {})
            if party_id == "matinee":
                statuses.setdefault("matinee", [])
                stage = state.get("matinee_stage", "open")
                if party_id not in state["rooms"] or stage == "gone":
                    statuses["matinee"].append(404)
                    return self.reply(dict(code="not_found", message="party not found"), 404)
                if stage == "joined":
                    state["matinee_stage"] = "member"
                    state.setdefault("matinee_transitions", []).append("member")
                    statuses["matinee"].append(200)
                    return self.reply(state["rooms"][party_id])
                if stage in ("member", "lost"):
                    statuses["matinee"].append(200)
                    return self.reply(state["rooms"][party_id])
                if stage == "left":
                    state["matinee_stage"] = "left_hold"
                    statuses["matinee"].append(200)
                    return self.reply(state["rooms"][party_id])
                if stage == "left_hold":
                    state["matinee_stage"] = "left_seen"
                    statuses["matinee"].append(200)
                    return self.reply(state["rooms"][party_id])
                if stage == "left_seen":
                    state["matinee_stage"] = "gone"
                    state.setdefault("matinee_transitions", []).append("gone")
                    state["rooms"].pop(party_id, None)
                    statuses["matinee"].append(404)
                    return self.reply(dict(code="not_found", message="party not found"), 404)
                statuses["matinee"].append(200)
                return self.reply(state["rooms"][party_id])
            statuses.setdefault(party_id, [])
            room = state["rooms"].get(party_id)
            if room is None:
                statuses[party_id].append(404)
                return self.reply(dict(code="not_found", message="party not found"), 404)
            statuses[party_id].append(200)
            return self.reply(room)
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
        if self.path == "/api/v1/locale/boot.js":
            payload = dict(serverDefault="en", acceptLanguage=self.headers.get("Accept-Language", ""),
                           profileLanguage="")
            return self.reply("window.__MARINER_LOCALE__=" + json.dumps(payload) + ";")
        # Legacy fixture accounts exercise the embedded theme fallback.
        self.send_error(404)


class ControlHandler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass

    def reply_json(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def json_body(self):
        length = int(self.headers.get("Content-Length", "0"))
        if length <= 0:
            return {}
        return json.loads(self.rfile.read(length))

    def do_GET(self):
        if self.path == "/control/state":
            control = self.server.fixture.viewer_control
            return self.reply_json(control.snapshot())
        self.send_error(404)

    def do_POST(self):
        control = self.server.fixture.viewer_control
        try:
            body = self.json_body()
        except json.JSONDecodeError:
            return self.send_error(400, "Malformed control JSON")
        if self.path == "/control/offline":
            if not isinstance(body.get("offline"), bool):
                return self.send_error(400, "offline must be a boolean")
            control.configure(offline=body["offline"])
            return self.reply_json(control.snapshot())
        if self.path == "/control/home":
            home_control = self.server.fixture.home_control
            try:
                home_control.configure(hidden_item_ids=body.get("hidden_item_ids", []))
            except ValueError as error:
                return self.send_error(400, str(error))
            return self.reply_json(home_control.snapshot())
        if self.path == "/control/phase":
            try:
                snapshot = self.server.fixture.record_request_phase(body.get("name"))
            except ValueError as error:
                return self.send_error(400, str(error))
            return self.reply_json(snapshot)
        if self.path == "/control/onboarding":
            if "tour_completed" in body and not isinstance(body["tour_completed"], bool):
                return self.send_error(400, "tour_completed must be a boolean")
            if "reset_writes" in body and not isinstance(body["reset_writes"], bool):
                return self.send_error(400, "reset_writes must be a boolean")
            try:
                control.configure(
                    tour_completed=body.get("tour_completed"),
                    write_mode=body.get("write_mode"),
                    write_result=body.get("write_result"),
                    reset_writes=body.get("reset_writes", False),
                )
            except ValueError as error:
                return self.send_error(400, str(error))
            return self.reply_json(control.snapshot())
        if self.path == "/control/release_write":
            control.release_write()
            return self.reply_json(control.snapshot())
        self.send_error(404)


def simctl(*args, timeout=None, cancel_event=None, process_registry=None,
           terminate_grace=TERMINATE_GRACE_SECONDS, force_owned=False):
    command = ["xcrun", "simctl", *args]
    command_timeout = DEFAULT_SIMCTL_TIMEOUT if timeout is None else timeout
    label = " ".join(str(part) for part in args[:2]) or "command"
    if cancel_event is not None or force_owned:
        if cancel_event is not None and cancel_event.is_set():
            raise RunCancelled("UI run cancelled during simctl " + label)
        result = run_bounded_command(
            command,
            env=os.environ,
            label=f"simctl {label}",
            timeout=command_timeout,
            progress_interval=max(command_timeout * 2.0, 3600.0),
            terminate_grace=terminate_grace,
            output_stream=io.StringIO(),
            cancel_event=cancel_event,
            process_registry=process_registry,
            separate_stderr=True,
        )
        if result.cancelled or (
            cancel_event is not None and cancel_event.is_set()
        ):
            raise RunCancelled("UI run cancelled during simctl " + label)
        if result.timed_out:
            detail = _command_diagnostics(result)
            message = f"simctl {label} timed out after {command_timeout:g}s"
            if detail:
                message += f": {detail}"
            raise RuntimeError(message)
        if result.returncode != 0:
            detail = _command_diagnostics(result)
            message = f"simctl {label} exited with status {result.returncode}"
            if detail:
                message += f": {detail}"
            raise RuntimeError(message)
        return (result.output or "").strip()
    try:
        completed = subprocess.run(
            command,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=command_timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(
            f"simctl {label} timed out after {command_timeout:g}s"
        ) from error
    except OSError as error:
        raise RuntimeError(f"simctl {label} failed to start: {error}") from error
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout or "").strip()
        message = f"simctl {label} exited with status {completed.returncode}"
        if detail:
            message += f": {detail}"
        raise RuntimeError(message)
    return completed.stdout.strip()


def journey_test_names():
    source = Path(__file__).resolve().parents[2] / "MarinerUITests/SessionUITests.swift"
    names = re.findall(r"^\s*func (test\w+)\(", source.read_text(encoding="utf-8"), re.M)
    if not names:
        raise RuntimeError("No UI journey test methods found")
    return sorted(names)


EXPECTED_JOURNEY_COUNT = 25


def extract_enumerated_tests(payload):
    names = set()

    def collect(value):
        if isinstance(value, str):
            for match in re.finditer(r"SessionUITests/(test\w+)", value):
                names.add(match.group(1))
            match = re.fullmatch(r"(test\w+)(?:\(\))?", value)
            if match:
                names.add(match.group(1))
        elif isinstance(value, dict):
            for nested in value.values():
                collect(nested)
        elif isinstance(value, list):
            for nested in value:
                collect(nested)

    collect(payload)
    return names


class Selection:
    def __init__(self, journeys, full):
        self.journeys = list(journeys)
        self.full = full


class CommandResult:
    def __init__(self, returncode, output, timed_out, elapsed, problem=None,
                 cancelled=False, stderr=""):
        self.returncode = returncode
        self.output = output
        self.stderr = stderr
        self.timed_out = timed_out
        self.elapsed = elapsed
        self.problem = problem
        self.cancelled = cancelled


def _command_diagnostics(result):
    stdout = (getattr(result, "output", "") or "").strip()
    stderr = (getattr(result, "stderr", "") or "").strip()
    parts = []
    if stderr:
        parts.append(stderr)
    if stdout and stdout != stderr:
        parts.append(stdout)
    return "; ".join(parts)


class ActiveChildren:
    """In-memory registry of child processes owned by this run."""

    def __init__(self):
        self._lock = threading.Lock()
        self._entries = {}

    def register(self, process, label):
        with self._lock:
            self._entries[id(process)] = (process, label)

    def unregister(self, process):
        with self._lock:
            self._entries.pop(id(process), None)

    def snapshot(self):
        with self._lock:
            return list(self._entries.values())


def full_run_required(environment):
    if environment.get(FULL_RUN_ENV, "").strip() == "1":
        return True
    ci = environment.get("CI", "").strip().lower()
    github_actions = environment.get("GITHUB_ACTIONS", "").strip().lower()
    return ci in ("1", "true", "yes") or github_actions in ("1", "true")


def resolve_selection(known_journeys, environment):
    known = set(known_journeys)
    if not known:
        raise RuntimeError("No UI journeys are available for selection")
    only_present = SINGLE_JOURNEY_ENV in environment
    group_present = GROUP_JOURNEYS_ENV in environment
    if only_present and group_present:
        raise RuntimeError(
            "Conflicting UI journey selectors: set only one of "
            f"{SINGLE_JOURNEY_ENV} or {GROUP_JOURNEYS_ENV}"
        )
    if not only_present and not group_present:
        return Selection(sorted(known), True)
    if full_run_required(environment):
        raise RuntimeError(
            "Full verification must run every UI journey; unset "
            f"{SINGLE_JOURNEY_ENV} and {GROUP_JOURNEYS_ENV}"
        )
    if only_present:
        journey = environment.get(SINGLE_JOURNEY_ENV, "").strip()
        if not journey:
            raise RuntimeError(f"Empty UI journey selector: {SINGLE_JOURNEY_ENV}")
        if journey not in known:
            raise RuntimeError(
                f"Unknown UI journey selector: {journey}; available: {sorted(known)}"
            )
        return Selection([journey], False)
    raw = environment.get(GROUP_JOURNEYS_ENV, "")
    if not raw or not raw.strip():
        raise RuntimeError(
            f"Empty UI journey group selector: {GROUP_JOURNEYS_ENV} must list "
            "comma-separated journey names"
        )
    parts = [part.strip() for part in raw.split(",")]
    if any(not part for part in parts):
        raise RuntimeError(
            f"Empty UI journey selector entry in {GROUP_JOURNEYS_ENV}: {raw!r}"
        )
    duplicates = sorted({part for part in parts if parts.count(part) > 1})
    if duplicates:
        raise RuntimeError(f"Duplicate UI journey selectors: {duplicates}")
    unknown = [part for part in parts if part not in known]
    if unknown:
        raise RuntimeError(
            f"Unknown UI journey selectors: {unknown}; available: {sorted(known)}"
        )
    return Selection(parts, False)


def _parse_positive_timeout_environment(environment, name, default):
    raw = environment.get(name)
    if raw is None:
        return default
    try:
        timeout = float(str(raw).strip())
    except (TypeError, ValueError):
        raise RuntimeError(
            f"Invalid {name}: expected positive seconds, got {raw!r}"
        )
    if not math.isfinite(timeout) or timeout <= 0:
        raise RuntimeError(
            f"Invalid {name}: expected positive seconds, got {raw!r}"
        )
    return timeout


def parse_journey_timeout(environment):
    return _parse_positive_timeout_environment(
        environment, JOURNEY_TIMEOUT_ENV, DEFAULT_JOURNEY_TIMEOUT
    )


def parse_run_receipt_path(environment):
    if RECEIPT_RUN_ID_ENV not in environment:
        return None
    raw = environment.get(RECEIPT_RUN_ID_ENV)
    if (
        not isinstance(raw, str)
        or ".." in raw
        or not SAFE_RUN_ID_PATTERN.fullmatch(raw)
    ):
        raise RuntimeError(
            f"Invalid {RECEIPT_RUN_ID_ENV}: expected a safe basename, got {raw!r}"
        )
    return RECEIPT_DIRECTORY / f"{raw}.json"


def write_run_receipt_atomic(path, run_id, cleanup_confirmed,
                             unresolved_children, unresolved_simulators):
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "run_id": run_id,
        "cleanup_confirmed": bool(cleanup_confirmed),
        "unresolved_children": list(unresolved_children),
        "unresolved_simulators": list(unresolved_simulators),
    }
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
            json.dump(payload, handle, indent=2, sort_keys=True)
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
    return payload


def _ps_owned_group_members(pgid):
    """List live non-zombie members of an owned process group via ps."""
    try:
        completed = subprocess.run(
            ["ps", "-axo", "pid=,pgid=,stat="],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(
            f"Unable to inspect owned UI process group {pgid}: {error}"
        ) from error
    if completed.returncode != 0:
        raise RuntimeError(
            f"Unable to inspect owned UI process group {pgid}: "
            f"ps exited with status {completed.returncode}"
        )
    members = []
    for line in completed.stdout.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        try:
            pid = int(parts[0])
            process_group = int(parts[1])
        except ValueError:
            continue
        if process_group != pgid or parts[2].startswith("Z"):
            continue
        members.append(pid)
    return sorted(set(members))


def _fallback_signal_owned_group(process, pgid, sig):
    """Signal proven owned group members directly after a killpg PermissionError."""
    leader_alive = process.poll() is None
    if leader_alive:
        try:
            actual_group = os.getpgid(process.pid)
        except ProcessLookupError:
            actual_group = None
            leader_alive = False
        except PermissionError as error:
            raise RuntimeError(
                f"Unable to confirm ownership of owned UI process group {pgid}"
            ) from error
        if actual_group is not None and actual_group != pgid:
            raise RuntimeError(
                f"Owned UI process {process.pid} moved to process group "
                f"{actual_group} (expected {pgid})"
            )
    if leader_alive:
        try:
            if sig == signal.SIGKILL:
                process.kill()
            else:
                process.terminate()
        except ProcessLookupError:
            pass
        except OSError as error:
            raise RuntimeError(
                f"Unable to terminate owned UI process {process.pid} in group "
                f"{pgid}: {error}"
            ) from error
    members = _ps_owned_group_members(pgid)
    if process.poll() is None and process.pid not in members:
        members.append(process.pid)
        members.sort()
    if not members:
        return
    for pid in members:
        if pid == process.pid and leader_alive:
            continue
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            continue
        except PermissionError as error:
            raise RuntimeError(
                f"Unable to terminate owned UI process group {pgid}: "
                f"permission denied signaling pid {pid}"
            ) from error


def _signal_owned_group(process, pgid, sig):
    try:
        os.killpg(pgid, sig)
        return
    except ProcessLookupError:
        return
    except PermissionError:
        # Hosted runners can report EPERM after group leadership changes.
        # Never assume the signal succeeded; prove ownership and fall back to
        # bounded direct process or member termination.
        _fallback_signal_owned_group(process, pgid, sig)


def _owned_group_gone(process, pgid):
    if process.poll() is None:
        return False
    try:
        os.killpg(pgid, 0)
        return False
    except ProcessLookupError:
        return True
    except PermissionError:
        return not _ps_owned_group_members(pgid)


def terminate_owned_process_group(process, grace):
    pgid = process.pid
    if not isinstance(pgid, int) or pgid <= 0:
        raise RuntimeError(f"Invalid owned UI process group: {pgid!r}")
    if process.poll() is not None and _owned_group_gone(process, pgid):
        return
    _signal_owned_group(process, pgid, signal.SIGTERM)
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline:
        if _owned_group_gone(process, pgid):
            return
        time.sleep(0.05)
    _signal_owned_group(process, pgid, signal.SIGKILL)
    try:
        process.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        pass
    kill_deadline = time.monotonic() + grace
    while time.monotonic() < kill_deadline:
        if _owned_group_gone(process, pgid):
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
    if not _owned_group_gone(process, pgid):
        raise RuntimeError(
            f"Unable to confirm cleanup of owned UI process group {pgid}"
        )


def run_bounded_command(command, *, env, label, timeout, progress_interval,
                        terminate_grace=TERMINATE_GRACE_SECONDS, output_stream=None,
                        cancel_event=None, process_registry=None,
                        separate_stderr=False):
    if output_stream is None:
        output_stream = sys.stdout

    def emit(text):
        print(text, end="", file=output_stream, flush=True)

    process = subprocess.Popen(
        command,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE if separate_stderr else subprocess.STDOUT,
        text=True,
        bufsize=1,
        start_new_session=True,
    )
    if process_registry is not None:
        process_registry.register(process, label)
    lines = queue.Queue()

    def read_output():
        try:
            for line in process.stdout:
                lines.put(line)
        except (OSError, ValueError):
            pass
        finally:
            lines.put(None)

    reader = threading.Thread(target=read_output, daemon=True)
    reader.start()
    stderr_parts = []
    stderr_reader = None
    if separate_stderr:
        def read_stderr():
            try:
                while True:
                    chunk = process.stderr.read(4096)
                    if not chunk:
                        return
                    stderr_parts.append(chunk)
            except (OSError, ValueError):
                return

        stderr_reader = threading.Thread(target=read_stderr, daemon=True)
        stderr_reader.start()

    def join_stderr(timeout=1.0):
        if stderr_reader is not None:
            stderr_reader.join(timeout=timeout)

    def close_streams():
        for stream in (process.stdout, process.stderr):
            if stream is None:
                continue
            try:
                stream.close()
            except (OSError, ValueError):
                pass

    try:
        started = time.monotonic()
        deadline = started + timeout
        next_progress = started + progress_interval
        parts = []
        timed_out = False
        cancelled = False
        while True:
            now = time.monotonic()
            if process.poll() is not None:
                drain_deadline = time.monotonic() + 1.0
                while time.monotonic() < drain_deadline:
                    try:
                        item = lines.get(timeout=0.05)
                    except queue.Empty:
                        if not reader.is_alive():
                            break
                        continue
                    if item is None:
                        break
                    parts.append(item)
                    emit(item)
                break
            if cancel_event is not None and cancel_event.is_set():
                cancelled = True
                break
            if now >= deadline:
                timed_out = True
                break
            if now >= next_progress:
                emit(
                    f"--- {label} still running: {now - started:.1f}s elapsed "
                    f"(timeout {timeout:g}s) ---\n"
                )
                next_progress = now + progress_interval
            wait = min(0.05, max(0.0, deadline - now),
                       max(0.0, next_progress - now))
            try:
                item = lines.get(timeout=wait)
            except queue.Empty:
                continue
            if item is None:
                continue
            parts.append(item)
            emit(item)
        if not timed_out and not cancelled:
            try:
                process.wait(timeout=1.0)
            except subprocess.TimeoutExpired:
                pass
            join_stderr()
        if timed_out or cancelled:
            try:
                terminate_owned_process_group(process, terminate_grace)
            except BaseException:
                try:
                    emit(f"ERROR: {label} cleanup failed\n")
                except Exception:
                    pass
                raise
            reader.join(timeout=1.0)
            while True:
                try:
                    item = lines.get_nowait()
                except queue.Empty:
                    break
                if item is None:
                    break
                parts.append(item)
                emit(item)
            join_stderr()
            close_streams()
            elapsed = time.monotonic() - started
            stderr_text = "".join(stderr_parts)
            if cancelled:
                problem = f"{label} was cancelled"
                emit(f"ERROR: {problem}; terminated owned process group\n")
                return CommandResult(
                    process.returncode, "".join(parts), False, elapsed, problem,
                    cancelled=True, stderr=stderr_text,
                )
            problem = f"{label} timed out after {timeout:g}s"
            emit(f"ERROR: {problem}; terminated owned process group\n")
            return CommandResult(
                process.returncode, "".join(parts), True, elapsed, problem,
                cancelled=False, stderr=stderr_text,
            )
        close_streams()
        elapsed = time.monotonic() - started
        return CommandResult(
            process.returncode, "".join(parts), False, elapsed, None,
            stderr="".join(stderr_parts),
        )
    finally:
        cleanup_error = None
        try:
            if process.poll() is None or not _owned_group_gone(process, process.pid):
                terminate_owned_process_group(process, terminate_grace)
        except BaseException as error:
            cleanup_error = error
        join_stderr()
        close_streams()
        if reader.is_alive():
            reader.join(timeout=1.0)
        if stderr_reader is not None and stderr_reader.is_alive():
            stderr_reader.join(timeout=1.0)
        group_gone = False
        if cleanup_error is None:
            try:
                group_gone = _owned_group_gone(process, process.pid)
            except BaseException as error:
                cleanup_error = error
        confirmed = (
            cleanup_error is None
            and process.poll() is not None
            and group_gone
        )
        if process_registry is not None and confirmed:
            process_registry.unregister(process)
        if cleanup_error is not None:
            try:
                emit(f"ERROR: {label} cleanup failed: {cleanup_error}\n")
            except Exception:
                pass
            raise RuntimeError(
                f"{label} cleanup failed: {cleanup_error}"
            ) from cleanup_error


def require_owned_simulator(udid, owned_udid):
    if not udid or udid != owned_udid:
        raise RuntimeError("Refusing to touch a simulator not owned by this run")
    return udid


SIMCTL_UDID_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")


def parse_simctl_devices(output):
    """Strictly parse simctl list devices JSON and return every device entry."""
    if not isinstance(output, str):
        raise RuntimeError("simctl list devices output must be text")
    try:
        payload = json.loads(output)
    except (TypeError, ValueError) as error:
        raise RuntimeError(f"simctl list devices returned invalid JSON: {error}") from error
    if not isinstance(payload, dict):
        raise RuntimeError("simctl list devices output must be an object")
    devices_by_runtime = payload.get("devices")
    if not isinstance(devices_by_runtime, dict):
        raise RuntimeError("simctl list devices output is missing a devices object")
    entries = []
    seen = set()
    for runtime_id, runtime_devices in devices_by_runtime.items():
        if not isinstance(runtime_id, str) or not runtime_id.strip():
            raise RuntimeError("simctl list devices contains an invalid runtime key")
        if not isinstance(runtime_devices, list):
            raise RuntimeError(
                f"simctl list devices runtime {runtime_id!r} is not an array"
            )
        for entry in runtime_devices:
            if not isinstance(entry, dict):
                raise RuntimeError(
                    f"simctl list devices runtime {runtime_id!r} contains a non-object"
                )
            udid = entry.get("udid")
            if not isinstance(udid, str) or not SIMCTL_UDID_PATTERN.fullmatch(udid):
                raise RuntimeError(
                    f"simctl list devices runtime {runtime_id!r} has an invalid UDID"
                )
            if udid in seen:
                raise RuntimeError(f"simctl list devices contains duplicate UDID {udid}")
            seen.add(udid)
            entries.append(entry)
    return entries


def parse_simctl_listapps(output, *, timeout=DEFAULT_SIMCTL_TIMEOUT,
                          cancel_event=None, process_registry=None,
                          terminate_grace=TERMINATE_GRACE_SECONDS):
    """Parse simctl listapps structured output and return installed app map."""
    if not isinstance(output, str):
        raise RuntimeError("simctl listapps output must be text")
    if cancel_event is not None and cancel_event.is_set():
        raise RunCancelled("UI run cancelled during simctl listapps parsing")
    text_value = output.strip()
    if not text_value:
        raise RuntimeError("simctl listapps produced no output")
    payload = None
    try:
        payload = json.loads(text_value)
    except (TypeError, ValueError):
        try:
            payload = plistlib.loads(text_value.encode("utf-8"))
        except Exception:
            payload = None
    if payload is None and text_value.startswith("{") and "=" in text_value:
        if cancel_event is not None and cancel_event.is_set():
            raise RunCancelled(
                "UI run cancelled during simctl listapps parsing"
            )
        handle = tempfile.NamedTemporaryFile(
            "w", encoding="utf-8", suffix=".plist", delete=False
        )
        temporary = handle.name
        try:
            with handle:
                handle.write(text_value)
            result = run_bounded_command(
                ["plutil", "-convert", "json", "-o", "-", "--", temporary],
                env=os.environ,
                label="Simctl listapps plutil",
                timeout=timeout,
                progress_interval=max(timeout * 2.0, 3600.0),
                terminate_grace=terminate_grace,
                output_stream=io.StringIO(),
                cancel_event=cancel_event,
                process_registry=process_registry,
                separate_stderr=True,
            )
        finally:
            try:
                os.unlink(temporary)
            except OSError:
                pass
        if result.cancelled or (
            cancel_event is not None and cancel_event.is_set()
        ):
            raise RunCancelled(
                "UI run cancelled during simctl listapps parsing"
            )
        if result.timed_out:
            detail = _command_diagnostics(result)
            message = f"simctl listapps plutil timed out after {timeout:g}s"
            if detail:
                message += f": {detail}"
            raise RuntimeError(message)
        if result.returncode != 0:
            detail = _command_diagnostics(result)
            raise RuntimeError(
                "could not parse simctl listapps output"
                + (f": {detail}" if detail else "")
            )
        try:
            payload = json.loads(result.output or "")
        except (TypeError, ValueError) as error:
            detail = _command_diagnostics(result)
            message = (
                f"simctl listapps conversion returned invalid JSON: {error}"
            )
            if detail:
                message += f": {detail}"
            raise RuntimeError(message) from error
    if not isinstance(payload, dict):
        raise RuntimeError("simctl listapps output must be a structured object")
    for bundle_id, info in payload.items():
        if not isinstance(bundle_id, str) or not bundle_id.strip():
            raise RuntimeError("simctl listapps contains an invalid bundle identifier")
        if not isinstance(info, dict):
            raise RuntimeError(
                f"simctl listapps entry {bundle_id} is not a structured object"
            )
    return payload


def delete_owned_simulator_report(udid, owned_udid, *, timeout=None,
                                  cancel_event=None, process_registry=None,
                                  terminate_grace=TERMINATE_GRACE_SECONDS):
    require_owned_simulator(udid, owned_udid)
    limit = DEFAULT_SIMCTL_TIMEOUT if timeout is None else float(timeout)
    if not math.isfinite(limit) or limit <= 0:
        return {
            "udid": udid,
            "deleted": False,
            "error": "cleanup deadline exceeded before simulator delete",
        }
    if cancel_event is not None and cancel_event.is_set():
        raise RunCancelled("UI run cancelled during simulator retirement")
    operation_deadline = time.monotonic() + limit

    def bounded_timeout_budget(available, grace_default):
        if available <= 0:
            return 0.0, 0.0
        grace_budget = min(
            float(grace_default), max(0.05, available * 0.1)
        )
        reserve = min(available * 0.5, grace_budget * 4.0)
        command_budget = max(0.05, available - reserve)
        return command_budget, grace_budget

    def reconcile_owned_presence(stage):
        remaining = operation_deadline - time.monotonic()
        if remaining <= 0:
            return False, None, "cleanup deadline exceeded before " + stage
        verify_timeout, verify_grace = bounded_timeout_budget(
            remaining, terminate_grace
        )
        try:
            output_text = simctl(
                "list", "devices", "-j",
                timeout=max(0.05, verify_timeout),
                cancel_event=cancel_event,
                process_registry=process_registry,
                terminate_grace=verify_grace,
                force_owned=True,
            )
            devices = parse_simctl_devices(output_text)
        except RunCancelled:
            raise
        except Exception as error:
            return False, None, str(error)
        present = any(device.get("udid") == udid for device in devices)
        return True, present, None

    delete_timeout, delete_grace = bounded_timeout_budget(
        limit, terminate_grace
    )
    try:
        result = run_bounded_command(
            ["xcrun", "simctl", "delete", udid],
            env=os.environ,
            label="Simulator delete",
            timeout=delete_timeout,
            progress_interval=max(limit * 2.0, 3600.0),
            terminate_grace=delete_grace,
            output_stream=io.StringIO(),
            cancel_event=cancel_event,
            process_registry=process_registry,
            separate_stderr=True,
        )
    except RunCancelled:
        raise
    except OSError as error:
        return {
            "udid": udid,
            "deleted": False,
            "error": f"simctl delete failed to start: {error}",
        }
    except Exception as error:
        return {
            "udid": udid,
            "deleted": False,
            "error": f"simctl delete cleanup failed: {error}",
        }
    if result.cancelled or (
        cancel_event is not None and cancel_event.is_set()
    ):
        raise RunCancelled("UI run cancelled during simulator retirement")
    if result.timed_out:
        detail = _command_diagnostics(result)
        message = f"simctl delete timed out after {limit:g}s"
        if detail:
            message += f": {detail}"
        return {"udid": udid, "deleted": False, "error": message}
    if result.returncode != 0:
        detail = _command_diagnostics(result)
        message = f"simctl delete exited with status {result.returncode}"
        if detail:
            message += f": {detail}"
        reconciled, present, reconcile_error = reconcile_owned_presence(
            "reconciling owned simulator absence after failed delete"
        )
        if not reconciled:
            return {
                "udid": udid,
                "deleted": False,
                "error": (
                    f"{message}; could not reconcile absent simulator: "
                    f"{reconcile_error}"
                ),
            }
        if not present:
            return {"udid": udid, "deleted": True, "error": None}
        return {
            "udid": udid,
            "deleted": False,
            "error": f"{message}; simulator still listed after failed delete",
        }
    reconciled, present, reconcile_error = reconcile_owned_presence(
        "verifying simulator deletion"
    )
    if not reconciled:
        return {
            "udid": udid,
            "deleted": False,
            "error": f"could not verify simulator deletion: {reconcile_error}",
        }
    if present:
        return {
            "udid": udid,
            "deleted": False,
            "error": "simulator still listed after delete",
        }
    return {"udid": udid, "deleted": True, "error": None}


def delete_owned_simulator(udid, owned_udid, *, timeout=None,
                           cancel_event=None, process_registry=None,
                           terminate_grace=TERMINATE_GRACE_SECONDS):
    return delete_owned_simulator_report(
        udid, owned_udid, timeout=timeout, cancel_event=cancel_event,
        process_registry=process_registry, terminate_grace=terminate_grace,
    )["deleted"]


def _run_cleanup_tasks(tasks, deadline):
    results = [None] * len(tasks)
    threads = []

    def runner(index, task):
        try:
            results[index] = ("ok", task())
        except BaseException as error:  # pragma: no cover - collected as text
            results[index] = ("error", str(error))

    for index, task in enumerate(tasks):
        thread = threading.Thread(
            target=runner,
            args=(index, task),
            name=f"ui-cleanup-{index}",
            daemon=True,
        )
        thread.start()
        threads.append(thread)
    for thread in threads:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        thread.join(timeout=remaining)
    alive = [thread.is_alive() for thread in threads]
    return results, alive


def cleanup_active_children_parallel(active_children, deadline, terminate_grace):
    snapshot = active_children.snapshot()
    if not snapshot:
        return []

    def task_for(process, label):
        def task():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError("cleanup deadline exceeded")
            grace = min(terminate_grace, max(0.05, remaining / 2.0))
            terminate_owned_process_group(process, grace)
            if process.poll() is None:
                raise RuntimeError("owned child process still alive")
            active_children.unregister(process)
            return None
        return task

    results, alive = _run_cleanup_tasks(
        [task_for(process, label) for process, label in snapshot],
        deadline,
    )
    unresolved = []
    for index, (process, label) in enumerate(snapshot):
        result = results[index]
        if alive[index]:
            reason = "cleanup deadline exceeded"
        elif result is None:
            reason = "cleanup did not run"
        elif result[0] == "ok" and process.poll() is not None:
            continue
        else:
            reason = str(result[1]) if result[0] == "error" else "process still alive"
        unresolved.append(
            f"pid={getattr(process, 'pid', '?')} "
            f"pgid={getattr(process, 'pid', '?')} label={label} reason={reason}"
        )
    return unresolved


def cleanup_simulators_parallel(owned_simulators, deadline, simctl_timeout):
    if not owned_simulators:
        return []

    def task_for(udid):
        def task():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError("cleanup deadline exceeded")
            limit = max(0.05, min(simctl_timeout, remaining - 0.05))
            return delete_owned_simulator_report(
                udid, owned_udid=udid, timeout=limit
            )
        return task

    results, alive = _run_cleanup_tasks(
        [task_for(udid) for _, udid in owned_simulators],
        deadline,
    )
    reports = []
    for index, (lane, udid) in enumerate(owned_simulators):
        if alive[index]:
            report = {
                "lane": lane,
                "udid": udid,
                "deleted": False,
                "error": "cleanup deadline exceeded",
            }
        elif results[index] is None:
            report = {
                "lane": lane,
                "udid": udid,
                "deleted": False,
                "error": "cleanup did not run",
            }
        elif results[index][0] == "error":
            report = {
                "lane": lane,
                "udid": udid,
                "deleted": False,
                "error": str(results[index][1]),
            }
        else:
            report = dict(results[index][1])
            report["lane"] = lane
        reports.append(report)
    return reports


def verify_harness_helpers():
    passed = (
        "Test Case '-[MarinerUITests.SessionUITests testExample]' passed (1.234 seconds).\n"
        "Executed 1 test, with 0 failures (0 unexpected) in 1.234 (1.240) seconds\n"
        "** TEST SUCCEEDED **\n"
    )
    checks = [
        validate_journey_output("testExample", 0, passed) is None,
        validate_journey_output("testExample", 65, passed) is not None,
        validate_journey_output("testExample", 0, "") is not None,
        validate_journey_output(
            "testExample", 0, passed.replace("passed (", "skipped (")
        ) is not None,
        validate_journey_output(
            "testExample", 0, passed.replace("passed (", "failed (")
        ) is not None,
        validate_journey_output(
            "testExample", 0, passed.replace("Executed 1 test", "Executed 0 tests")
        ) is not None,
        validate_journey_output(
            "testExample", 0, passed.replace("with 0 failures", "with 1 failures")
        ) is not None,
        validate_journey_output(
            "testExample", 0, passed.replace("** TEST SUCCEEDED **", "** TEST FAILED **")
        ) is not None,
        validate_journey_output(
            "testExample", 0, passed.replace("** TEST SUCCEEDED **", "** TEST EXECUTE SUCCEEDED **")
        ) is None,
        validate_journey_output("testOther", 0, passed) is not None,
        extract_enumerated_tests(
            {"values": [{"identifier": "MarinerUITests/SessionUITests/testExample"}]}
        ) == {"testExample"},
        extract_enumerated_tests({"values": []}) == set(),
    ]
    if not all(checks):
        raise RuntimeError("UI harness behavioral self-checks failed")


def enumerate_journeys(base_command, environment, *, cancel_event=None,
                       timeout=DEFAULT_ENUMERATION_TIMEOUT,
                       terminate_grace=TERMINATE_GRACE_SECONDS,
                       process_registry=None):
    with tempfile.TemporaryDirectory() as directory:
        output_path = Path(directory) / "enumeration.json"
        result = run_bounded_command(
            [
                *base_command,
                "-enumerate-tests",
                "-test-enumeration-style",
                "flat",
                "-test-enumeration-format",
                "json",
                "-test-enumeration-output-path",
                str(output_path),
                "test-without-building",
            ],
            env=environment,
            label="UI test enumeration",
            timeout=timeout,
            progress_interval=JOURNEY_PROGRESS_INTERVAL,
            terminate_grace=terminate_grace,
            output_stream=sys.stdout,
            cancel_event=cancel_event,
            process_registry=process_registry,
        )
        if result.cancelled or (
            cancel_event is not None and cancel_event.is_set()
        ):
            raise RunCancelled("UI run cancelled during test enumeration")
        if result.timed_out:
            raise RuntimeError(
                f"UI test enumeration timed out after {timeout:g}s"
            )
        if result.returncode != 0:
            raise RuntimeError(
                f"Xcode test enumeration failed with status {result.returncode}"
            )
        if not output_path.exists():
            raise RuntimeError("Xcode test enumeration produced no output file")
        payload = json.loads(output_path.read_text(encoding="utf-8"))
        journeys = extract_enumerated_tests(payload)
        if not journeys:
            raise RuntimeError("Xcode test enumeration discovered zero journeys")
        return journeys


APP_BUNDLE_ID = "com.marinerhq.mariner"


def reset_disposable_app_state(udid, owned_udid, *, cancel_event=None,
                               simctl_timeout=DEFAULT_SIMCTL_TIMEOUT,
                               terminate_grace=TERMINATE_GRACE_SECONDS,
                               process_registry=None):
    # Each independent journey starts with an empty app container and a
    # private, cleared Keychain on this run's disposable simulator. This
    # preserves exact fixture logout counts and never runs an extra sign-out.
    require_owned_simulator(udid, owned_udid)

    def check_cancel():
        if cancel_event is not None and cancel_event.is_set():
            raise RunCancelled("UI run cancelled during simulator reset")

    check_cancel()
    devices = parse_simctl_devices(
        simctl(
            "list",
            "devices",
            "-j",
            timeout=simctl_timeout,
            cancel_event=cancel_event,
            process_registry=process_registry,
            terminate_grace=terminate_grace,
        )
    )
    if not any(device.get("udid") == udid for device in devices):
        raise RuntimeError("Owned disposable simulator no longer exists")

    def run_reset_command(args, *, label, require_success):
        check_cancel()
        result = run_bounded_command(
            ["xcrun", "simctl", *args],
            env=os.environ,
            label=label,
            timeout=simctl_timeout,
            progress_interval=max(simctl_timeout * 2.0, 3600.0),
            terminate_grace=terminate_grace,
            output_stream=io.StringIO(),
            cancel_event=cancel_event,
            process_registry=process_registry,
        )
        if result.cancelled or (
            cancel_event is not None and cancel_event.is_set()
        ):
            raise RunCancelled("UI run cancelled during simulator reset")
        if result.timed_out:
            raise RuntimeError(f"{label} timed out after {simctl_timeout:g}s")
        check_cancel()
        if require_success and result.returncode != 0:
            detail = (result.output or "").strip()
            message = f"{label} exited with status {result.returncode}"
            if detail:
                message += f": {detail}"
            raise RuntimeError(message)
        return result

    def installed_applications(label):
        result = run_reset_command(
            ["listapps", udid],
            label=label,
            require_success=True,
        )
        try:
            return parse_simctl_listapps(
                result.output,
                timeout=simctl_timeout,
                cancel_event=cancel_event,
                process_registry=process_registry,
                terminate_grace=terminate_grace,
            )
        except RunCancelled:
            raise
        except RuntimeError as error:
            raise RuntimeError(f"{label} failed: {error}") from error

    # Xcode can shut down a destination it booted for test-without-building.
    # Both listapps and Keychain reset require a running device.
    run_reset_command(
        ["bootstatus", udid, "-b"],
        label="Simulator bootstatus",
        require_success=True,
    )
    run_reset_command(
        ["terminate", udid, APP_BUNDLE_ID],
        label="Simulator app terminate",
        require_success=False,
    )
    installed = installed_applications(
        "Simulator app listapps before reset"
    )
    if APP_BUNDLE_ID in installed:
        run_reset_command(
            ["uninstall", udid, APP_BUNDLE_ID],
            label="Simulator app uninstall",
            require_success=True,
        )
        installed = installed_applications(
            "Simulator app listapps after uninstall"
        )
    if APP_BUNDLE_ID in installed:
        raise RuntimeError(
            "Simulator reset could not remove the installed app"
        )
    run_reset_command(
        ["keychain", udid, "reset"],
        label="Simulator keychain reset",
        require_success=True,
    )


def _join_thread_bounded(thread, deadline, max_wait=5.0):
    if thread is None:
        return True
    if deadline is None:
        thread.join(timeout=max_wait)
    else:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return not thread.is_alive()
        thread.join(timeout=min(max_wait, remaining))
    return not thread.is_alive()


class PrefixedStream:
    """Thread-safe line prefixing stream for multi-lane output."""

    def __init__(self, sink, prefix, lock):
        self.sink = sink
        self.prefix = prefix
        self.lock = lock

    def write(self, text):
        if not text:
            return 0
        rendered = "".join(
            self.prefix + line for line in text.splitlines(keepends=True) if line
        )
        if rendered:
            with self.lock:
                self.sink.write(rendered)
                self.sink.flush()
        return len(text)

    def flush(self):
        with self.lock:
            self.sink.flush()


def _install_cancel_handlers(stop_event, signal_received):
    previous = {}
    if threading.current_thread() is not threading.main_thread():
        return previous

    def handler(signum, frame):
        signal_received.append(signum)
        stop_event.set()

    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        try:
            previous[signum] = signal.getsignal(signum)
            signal.signal(signum, handler)
        except (ValueError, OSError):
            previous.pop(signum, None)
    return previous


def _restore_cancel_handlers(previous):
    for signum, handler in previous.items():
        try:
            signal.signal(signum, handler)
        except (ValueError, OSError):
            pass


def session_ui_tests_sha256():
    source = Path(__file__).resolve().parents[2] / "MarinerUITests/SessionUITests.swift"
    return hashlib.sha256(source.read_bytes()).hexdigest()


def current_manifest(expected_journeys):
    return ui_evidence.build_manifest(
        expected_journeys,
        JOURNEY_ACCOUNTS,
        sorted(accounts().keys()),
        session_ui_tests_sha256(),
    )


def _display_path(path):
    path = Path(path)
    try:
        relative = os.path.relpath(str(path), os.getcwd())
    except ValueError:
        return str(path)
    if relative == ".." or relative.startswith(".." + os.sep):
        return str(path)
    return relative


def _append_missing_journey_records(lanes, partition_id, run_evidence_dir,
                                    derived_data, run_id, message, cancelled):
    """Backfill failed or early-exit journey records before evidence is written."""
    text = (message or "").strip()
    for lane in lanes:
        existing = {record["journey"] for record in lane["records"]}
        for order, journey in enumerate(lane["journeys"]):
            if journey in existing:
                continue
            status = "cancelled" if cancelled else "failed"
            problem = text or (
                "UI journey was cancelled before execution"
                if cancelled
                else "UI journey did not execute after an earlier failure"
            )
            log_path = (
                run_evidence_dir
                / "journeys"
                / f"lane-{lane['lane']}-{journey}.log"
            )
            output_text = f"{journey}: {problem}\n"
            try:
                data = output_text.encode("utf-8")
                log_path.parent.mkdir(parents=True, exist_ok=True)
                log_path.write_bytes(data)
                output_record = {
                    "path": _display_path(log_path),
                    "sha256": hashlib.sha256(data).hexdigest(),
                    "bytes": len(data),
                }
            except OSError:
                data = b""
                output_record = {
                    "path": _display_path(log_path),
                    "sha256": hashlib.sha256(data).hexdigest(),
                    "bytes": 0,
                }
            bundle_path = (
                Path(derived_data)
                / "Logs"
                / "Test"
                / f"ui-{run_id}-lane{lane['lane']}-{journey}.xcresult"
            )
            lane["records"].append({
                "journey": journey,
                "test_identifier": f"MarinerUITests/SessionUITests/{journey}",
                "lane": lane["lane"],
                "order": order,
                "partition": partition_id,
                "status": status,
                "returncode": -1,
                "timed_out": False,
                "cancelled": status == "cancelled",
                "elapsed_seconds": 0.001,
                "xctest_seconds": None,
                "problem": problem,
                "expected_accounts": sorted(set(JOURNEY_ACCOUNTS[journey])),
                "result_bundle": {
                    "path": _display_path(bundle_path),
                    "present": bundle_path.is_dir(),
                },
                "output": output_record,
            })


PREBOOT_ENV = "MARINER_UI_PREBOOT"
PREBOOT_LANE_INDEX = 1
PREBOOT_OUTPUT_TAIL_CHARS = 512


def preboot_requested(environment=None):
    """Return whether the opt-in secondary-lane preboot is enabled."""
    environment = os.environ if environment is None else environment
    return str(environment.get(PREBOOT_ENV, "")).strip() == "1"


class SecondaryLanePreboot:
    """Opt-in bounded preboot for the owned lane 1 simulator.

    One background worker boots lane 1 while build and enumeration run on
    lane 0. Lane 1 joins it before its first reset; teardown cancels and joins
    it before touching any owned resource.
    """

    def __init__(self, enabled, process_registry, timeout, terminate_grace,
                 run_started):
        self.enabled = bool(enabled)
        self.process_registry = process_registry
        self.timeout = float(timeout)
        self.terminate_grace = float(terminate_grace)
        self.run_started = run_started
        self.cancel = threading.Event()
        self.thread = self.lane = self.udid = None
        self.started = self.finished = None
        self.windows = {}
        self.diag = {
            "eligible": False,
            "lane": None,
            "udid": None,
            "status": "pending" if self.enabled else "disabled",
            "skip_reason": None if self.enabled else "disabled",
            "returncode": None,
            "timed_out": False,
            "cancelled": False,
            "error": None,
            "output_tail": "",
        }

    def start(self, lanes):
        if not self.enabled:
            return
        lane = next((
            lane for lane in lanes
            if lane.get("lane") == PREBOOT_LANE_INDEX and lane.get("udid")
        ), None)
        if lane is None:
            self.diag.update(
                status="skipped", skip_reason="no owned secondary lane"
            )
            return
        self.lane, self.udid = lane["lane"], lane["udid"]
        self.started = max(0.0, time.monotonic() - self.run_started)
        self.diag.update(
            eligible=True, lane=self.lane, udid=self.udid, status="running"
        )
        worker = threading.Thread(
            target=self._worker, name="ui-secondary-preboot", daemon=True
        )
        try:
            worker.start()
        except BaseException as error:
            self._finish(
                "failed", str(error).strip() or error.__class__.__name__
            )
            return
        self.thread = worker
        print(
            f"Prebooting owned secondary simulator "
            f"(lane {self.lane}): {self.udid}",
            flush=True,
        )

    def _finish(self, status, error=None, result=None, output_tail=""):
        self.finished = max(0.0, time.monotonic() - self.run_started)
        self.diag.update(
            status=status,
            error=error,
            returncode=None if result is None else result.returncode,
            timed_out=status == "timed_out",
            cancelled=status == "cancelled",
            output_tail=output_tail[-PREBOOT_OUTPUT_TAIL_CHARS:],
        )

    def _worker(self):
        output = io.StringIO()
        try:
            result = run_bounded_command(
                ["xcrun", "simctl", "bootstatus", self.udid, "-b"],
                env=os.environ,
                label=f"Simulator preboot (lane {self.lane})",
                timeout=self.timeout,
                progress_interval=max(self.timeout * 2.0, 3600.0),
                terminate_grace=self.terminate_grace,
                output_stream=output,
                cancel_event=self.cancel,
                process_registry=self.process_registry,
            )
            tail = (result.output or output.getvalue() or "").strip()
            if result.cancelled or self.cancel.is_set():
                status = "cancelled"
                error = result.problem or "Simulator preboot was cancelled"
            elif result.timed_out:
                status = "timed_out"
                error = result.problem or (
                    f"Simulator preboot timed out after {self.timeout:g}s"
                )
            elif result.returncode:
                status = "failed"
                error = f"Simulator preboot exited with status {result.returncode}"
                if tail:
                    error += f": {tail}"
            else:
                status, error = "completed", None
            self._finish(status, error, result, tail)
        except BaseException as error:
            self._finish(
                "failed",
                str(error).strip() or error.__class__.__name__,
                output_tail=output.getvalue(),
            )

    def record_window(self, name, started, finished):
        if self.enabled:
            self.windows[name] = (
                started - self.run_started,
                finished - self.run_started,
            )

    def join_for_lane(self, lane):
        if self.thread is None or lane.get("lane") != self.lane:
            return True
        self.thread.join(
            timeout=max(0.05, self.timeout + self.terminate_grace + 5.0)
        )
        return not self.thread.is_alive()

    def join_before_teardown(self, deadline):
        if self.thread is None:
            return True
        self.cancel.set()
        self.thread.join(timeout=max(0.0, deadline - time.monotonic()))
        return not self.thread.is_alive()

    def _overlap(self, name):
        window = self.windows.get(name)
        if window is None or self.started is None or self.finished is None:
            return 0.0
        seconds = min(self.finished, window[1]) - max(self.started, window[0])
        return round(max(0.0, seconds), 3)

    def timing_evidence(self):
        diag = dict(self.diag)
        if self.enabled and self.thread is None and diag["status"] == "pending":
            diag.update(
                status="skipped", skip_reason="not started before exit"
            )
        duration = 0.0
        if self.started is not None and self.finished is not None:
            duration = round(max(0.0, self.finished - self.started), 3)
        diag.update(
            duration_seconds=duration,
            started_offset_seconds=(
                None if self.started is None else round(self.started, 3)
            ),
            finished_offset_seconds=(
                None if self.finished is None else round(self.finished, 3)
            ),
            build_overlap_seconds=self._overlap("build"),
            enumeration_overlap_seconds=self._overlap("enumeration"),
        )
        return {
            "preboot_enabled": self.enabled,
            "preboot_seconds": duration,
            "preboot": diag,
        }


XCTESTRUN_ENV = "MARINER_UI_XCTESTRUN"
XCTESTRUN_SCHEME = "MarinerUITests"
XCTESTRUN_PROJECT = "Mariner.xcodeproj"


def xctestrun_requested(environment=None):
    """Return whether opt-in per-journey xctestrun invocation is enabled."""
    environment = os.environ if environment is None else environment
    return str(environment.get(XCTESTRUN_ENV, "")).strip() == "1"


class JourneyXctestrun:
    """Opt-in per-journey test-without-building from a fresh .xctestrun.

    Accepts generated format version 1 top-level test targets and version 2
    TestConfigurations, requiring one fresh MarinerUITests UI target whose
    runner, bundle and target app paths resolve inside the build products.
    """

    def __init__(self, enabled, derived_data):
        self.enabled = bool(enabled)
        self.products_dir = (
            Path(derived_data) / "Build" / "Products"
        ).resolve()
        self.path = None
        self.before = {}

    def snapshot_before_build(self):
        if self.enabled:
            self.before = self._snapshot()

    def _snapshot(self):
        if not self.products_dir.exists():
            return {}
        if not self.products_dir.is_dir():
            raise RuntimeError(
                "xctestrun products path is not a directory: "
                f"{self.products_dir}"
            )
        snapshot = {}
        try:
            for path in sorted(self.products_dir.glob("*.xctestrun")):
                if path.is_symlink() or not path.is_file():
                    continue
                stat = path.stat()
                snapshot[path] = (
                    stat.st_mtime_ns,
                    stat.st_ctime_ns,
                    stat.st_size,
                    stat.st_ino,
                    hashlib.sha256(path.read_bytes()).hexdigest(),
                )
        except OSError as error:
            raise RuntimeError(
                "Unable to snapshot .xctestrun artifacts in "
                f"{self.products_dir}: {error}"
            ) from error
        return snapshot

    def select_after_build(self):
        if not self.enabled:
            return None
        after = self._snapshot()
        fresh = sorted(
            path
            for path, state in after.items()
            if self.before.get(path) != state
        )
        if not fresh:
            raise RuntimeError(
                "MARINER_UI_XCTESTRUN=1 requires build-for-testing to "
                "generate a fresh .xctestrun under "
                f"{self.products_dir}"
            )
        if len(fresh) != 1:
            names = ", ".join(path.name for path in fresh)
            raise RuntimeError(
                "MARINER_UI_XCTESTRUN=1 requires one fresh .xctestrun, "
                f"found {len(fresh)}: {names}"
            )
        candidate = fresh[0]
        try:
            self._validate(candidate)
        except Exception as error:
            raise RuntimeError(
                f"MARINER_UI_XCTESTRUN=1 rejected {candidate.name}: {error}"
            ) from error
        self.path = candidate
        return candidate

    def command_for_journey(self, udid, bundle_path, journey):
        if not self.enabled or self.path is None:
            raise RuntimeError(
                "xctestrun invocation requested before fresh artifact selection"
            )
        return [
            "xcodebuild",
            "-xctestrun",
            str(self.path),
            "-destination",
            f"platform=iOS Simulator,id={udid}",
            "-parallel-testing-enabled",
            "NO",
            "-resultBundlePath",
            str(bundle_path),
            f"-only-testing:MarinerUITests/SessionUITests/{journey}",
            "test-without-building",
        ]

    def _validate(self, candidate):
        try:
            plist = plistlib.loads(candidate.read_bytes())
        except Exception as error:
            raise RuntimeError(
                f"unable to read property list: {error}"
            ) from error
        if not isinstance(plist, dict):
            raise RuntimeError("property list root must be a dictionary")
        target = self._target(plist)
        if target.get("IsUITestBundle") not in (None, True):
            raise RuntimeError("target is not a UI test bundle")
        provider = target.get("BlueprintProviderRelativePath")
        if provider is not None and Path(provider).name != XCTESTRUN_PROJECT:
            raise RuntimeError(
                f"target project is {provider!r}, "
                f"expected {XCTESTRUN_PROJECT!r}"
            )
        module = target.get("ProductModuleName")
        if module is not None and module != XCTESTRUN_SCHEME:
            raise RuntimeError(
                f"target module is {module!r}, expected {XCTESTRUN_SCHEME!r}"
            )
        host = self._product_path(
            target.get("TestHostPath"), "TestHostPath"
        )
        self._product_path(
            target.get("TestBundlePath"), "TestBundlePath", host_path=host
        )
        self._product_path(
            target.get("UITargetAppPath"), "UITargetAppPath"
        )

    @staticmethod
    def _target(plist):
        metadata = plist.get("__xctestrun_metadata__")
        if metadata is not None:
            if not isinstance(metadata, dict):
                raise RuntimeError("metadata must be a dictionary")
            version = metadata.get("FormatVersion")
            if isinstance(version, bool) or version not in (1, 2):
                raise RuntimeError(f"unsupported format version: {version!r}")
            container = metadata.get("ContainerInfo")
            if container is not None:
                if not isinstance(container, dict):
                    raise RuntimeError(
                        "ContainerInfo must be a dictionary"
                    )
                scheme = container.get("SchemeName")
                if scheme is not None and scheme != XCTESTRUN_SCHEME:
                    raise RuntimeError(
                        f"scheme is {scheme!r}, "
                        f"expected {XCTESTRUN_SCHEME!r}"
                    )
        candidates = []
        if "TestConfigurations" in plist:
            configs = plist.get("TestConfigurations")
            if not isinstance(configs, list):
                raise RuntimeError("TestConfigurations must be an array")
            for config in configs:
                if not isinstance(config, dict):
                    raise RuntimeError(
                        "TestConfigurations entries must be dictionaries"
                    )
                if config.get("IsEnabled", True) is False:
                    continue
                entries = config.get("TestTargets")
                if not isinstance(entries, list):
                    raise RuntimeError(
                        "enabled configuration is missing TestTargets"
                    )
                for entry in entries:
                    if not isinstance(entry, dict):
                        raise RuntimeError(
                            "TestTargets entries must be dictionaries"
                        )
                    if entry.get("BlueprintName") == XCTESTRUN_SCHEME:
                        candidates.append(entry)
        else:
            for key, value in plist.items():
                if key == "__xctestrun_metadata__" or not isinstance(
                    value, dict
                ):
                    continue
                if (
                    key == XCTESTRUN_SCHEME
                    or value.get("BlueprintName") == XCTESTRUN_SCHEME
                ):
                    candidates.append(value)
        if len(candidates) != 1:
            raise RuntimeError(
                f"expected one {XCTESTRUN_SCHEME} target, "
                f"found {len(candidates)}"
            )
        return candidates[0]

    def _product_path(self, value, label, *, host_path=None):
        if not isinstance(value, str) or not value.strip():
            raise RuntimeError(f"{label} must be non-empty text")
        text = value
        if host_path is not None:
            text = text.replace("__TESTHOST__", str(host_path))
        text = text.replace("__TESTROOT__", str(self.products_dir))
        path = Path(text)
        if not path.is_absolute():
            path = self.products_dir / path
        try:
            resolved = path.resolve(strict=True)
        except OSError as error:
            raise RuntimeError(f"{label} does not exist: {value}") from error
        try:
            resolved.relative_to(self.products_dir)
        except ValueError as error:
            raise RuntimeError(
                f"{label} is outside build products: {value}"
            ) from error
        if not resolved.is_dir():
            raise RuntimeError(f"{label} is not a directory: {value}")
        return resolved


def run(cancel_event=None):
    stop_event = cancel_event if cancel_event is not None else threading.Event()
    signal_received = []
    previous_handlers = _install_cancel_handlers(stop_event, signal_received)
    try:
        return _run_body(cancel_event, stop_event, signal_received)
    finally:
        _restore_cancel_handlers(previous_handlers)


def _run_body(cancel_event, stop_event, signal_received):
    repository_root = Path.cwd().resolve()
    receipt_path = parse_run_receipt_path(os.environ)
    receipt_run_id = (
        os.environ.get(RECEIPT_RUN_ID_ENV)
        if receipt_path is not None
        else None
    )
    if receipt_path is not None:
        try:
            write_run_receipt_atomic(
                receipt_path, receipt_run_id, False, [], []
            )
        except OSError as error:
            raise RuntimeError(
                f"Unable to invalidate stale UI run receipt {receipt_path}: "
                f"{error}"
            ) from error
    ui_partition.clear_stale_canonical_partition_report(
        os.environ, root=repository_root
    )
    verify_harness_helpers()
    expected_journeys = journey_test_names()
    if len(expected_journeys) != EXPECTED_JOURNEY_COUNT:
        raise RuntimeError(
            f"Expected {EXPECTED_JOURNEY_COUNT} UI journeys in source, found {len(expected_journeys)}"
        )
    if set(JOURNEY_ACCOUNTS) != set(expected_journeys):
        raise RuntimeError(
            "UI journey account map does not match SessionUITests: "
            f"missing={sorted(set(expected_journeys) - set(JOURNEY_ACCOUNTS))} "
            f"extra={sorted(set(JOURNEY_ACCOUNTS) - set(expected_journeys))}"
        )
    selection = resolve_selection(expected_journeys, os.environ)
    timeout = parse_journey_timeout(os.environ)
    build_timeout = _parse_positive_timeout_environment(
        os.environ, BUILD_TIMEOUT_ENV, DEFAULT_BUILD_TIMEOUT
    )
    enumeration_timeout = _parse_positive_timeout_environment(
        os.environ, ENUMERATION_TIMEOUT_ENV, DEFAULT_ENUMERATION_TIMEOUT
    )
    simctl_timeout = _parse_positive_timeout_environment(
        os.environ, SIMCTL_TIMEOUT_ENV, DEFAULT_SIMCTL_TIMEOUT
    )
    xcresult_timeout = _parse_positive_timeout_environment(
        os.environ,
        ui_evidence.XCRESULT_TOOL_TIMEOUT_ENV,
        ui_evidence.DEFAULT_XCRESULT_TIMEOUT,
    )
    cleanup_grace = _parse_positive_timeout_environment(
        os.environ, CLEANUP_GRACE_ENV, DEFAULT_CLEANUP_GRACE
    )
    command_terminate_grace = min(
        TERMINATE_GRACE_SECONDS, max(0.05, cleanup_grace / 6.0)
    )
    registry_journeys = sorted(JOURNEY_ACCOUNTS)
    partition_config = ui_partition.parse_partition_config(
        os.environ, registry_journeys, root=repository_root
    )
    known_journeys = sorted(expected_journeys)
    if partition_config is not None:
        selected_journeys = list(partition_config["journeys"])
    else:
        selected_journeys = list(selection.journeys)
    timings, timings_info = ui_scheduler.load_timings(os.environ, known_journeys)
    timing_model = ui_scheduler.timing_model_snapshot(timings, known_journeys)
    requested_width = ui_scheduler.parse_lane_width(os.environ, len(selected_journeys))
    plan = ui_scheduler.plan_lanes(selected_journeys, requested_width, timing_model)
    manifest = current_manifest(expected_journeys)
    manifest_digest = ui_evidence.manifest_digest(manifest)
    run_id = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) + "-" + uuid.uuid4().hex[:8]
    evidence_root = Path(
        os.getenv("MARINER_UI_EVIDENCE_ROOT") or ".build/verify-logs/ui-evidence"
    )
    run_evidence_dir = evidence_root / run_id
    evidence_path = run_evidence_dir / "evidence.json"
    run_started = time.monotonic()
    lanes = []
    for lane_plan in plan["lanes"]:
        lanes.append({
            "lane": lane_plan["lane"],
            "journeys": list(lane_plan["journeys"]),
            "estimated_seconds": lane_plan["estimated_seconds"],
            "fixture": None,
            "control": None,
            "fixture_thread": None,
            "control_thread": None,
            "udid": None,
            "simulator_generation": 0,
            "retired_simulators": [],
            "environment": None,
            "output_stream": None,
            "records": [],
            "failures": [],
            "executed": [],
            "passed": [],
            "resets_seconds": 0.0,
            "invocation_seconds": 0.0,
            "xctest_seconds": 0.0,
            "started_offset": 0.0,
            "finished_offset": 0.0,
            "elapsed_seconds": 0.0,
            "fixture_verified": False,
            "fixture_error": None,
            "fixture_events": {},
            "fixture_stopped": False,
            "control_stopped": False,
            "cancelled": False,
            "thread": None,
        })
    owned_simulators = []
    owned_simulators_lock = threading.Lock()
    reconciliation_unresolved = []
    active_children = ActiveChildren()
    stack = ExitStack()
    build_seconds = 0.0
    enumeration_seconds = 0.0
    enumerated = set()
    full_union_verified = False
    preboot = SecondaryLanePreboot(
        preboot_requested(os.environ),
        active_children,
        simctl_timeout,
        command_terminate_grace,
        run_started,
    )

    def register_owned_simulator(lane, udid):
        with owned_simulators_lock:
            if any(existing == udid for _, existing in owned_simulators):
                raise RuntimeError(
                    f"simctl produced duplicate simulator UDID: {udid}"
                )
            owned_simulators.append((lane, udid))

    def unregister_owned_simulator(udid):
        with owned_simulators_lock:
            owned_simulators[:] = [
                (lane, existing)
                for lane, existing in owned_simulators
                if existing != udid
            ]

    def owned_simulators_snapshot():
        with owned_simulators_lock:
            return list(owned_simulators)

    def lane_environment_for(lane):
        environment = dict(
            os.environ,
            TEST_RUNNER_MARINER_FIXTURE_DEVICE=lane["udid"],
            TEST_RUNNER_MARINER_FIXTURE_PORT=str(lane["fixture"].server_port),
        )
        environment.pop("TEST_RUNNER_MARINER_FIXTURE_CONTROL_PORT", None)
        if lane.get("control") is not None:
            environment["TEST_RUNNER_MARINER_FIXTURE_CONTROL_PORT"] = str(
                lane["control"].server_port
            )
        return environment

    def reconcile_created_simulator(lane, lane_name):
        already_cancelled = stop_event.is_set()
        reconcile_timeout = min(
            simctl_timeout,
            max(0.05, min(5.0, cleanup_grace * 0.1)),
        )
        reconcile_grace = min(
            command_terminate_grace,
            max(0.05, reconcile_timeout * 0.5),
        )
        try:
            devices = parse_simctl_devices(
                simctl(
                    "list",
                    "devices",
                    "-j",
                    timeout=reconcile_timeout,
                    cancel_event=None if already_cancelled else stop_event,
                    process_registry=active_children,
                    terminate_grace=reconcile_grace,
                    force_owned=True,
                )
            )
        except Exception as error:
            with owned_simulators_lock:
                reconciliation_unresolved.append(
                    f"unreconciled simulator create {lane_name}: {error}"
                )
            return None
        matches = [device for device in devices if device.get("name") == lane_name]
        if not matches:
            return None
        if len(matches) > 1:
            with owned_simulators_lock:
                reconciliation_unresolved.append(
                    f"ambiguous simulator reconciliation for {lane_name}: "
                    f"{len(matches)} matches"
                )
            return None
        udid = matches[0]["udid"]
        try:
            register_owned_simulator(lane, udid)
        except Exception as error:
            with owned_simulators_lock:
                reconciliation_unresolved.append(
                    f"cannot adopt reconciled simulator {udid} for {lane_name}: {error}"
                )
            return None
        lane["udid"] = udid
        print(
            f"Reconciled committed disposable simulator: {udid} "
            f"(lane {lane['lane']})",
            flush=True,
        )
        return udid

    def create_simulator_for_lane(lane, phone, runtime):
        generation = lane.get("simulator_generation", 0) + 1
        lane["simulator_generation"] = generation
        lane_name = (
            f"Mariner UI {run_id} lane {lane['lane'] + 1} g{generation}"
        )
        try:
            owned_udid = simctl(
                "create",
                lane_name,
                phone["identifier"],
                runtime["identifier"],
                timeout=simctl_timeout,
                cancel_event=stop_event,
                process_registry=active_children,
                terminate_grace=command_terminate_grace,
            )
        except BaseException:
            reconcile_created_simulator(lane, lane_name)
            raise
        if not isinstance(owned_udid, str) or not owned_udid.strip():
            reconcile_created_simulator(lane, lane_name)
            raise RuntimeError("simctl create returned no simulator UDID")
        owned_udid = owned_udid.strip()
        if not SIMCTL_UDID_PATTERN.fullmatch(owned_udid):
            reconcile_created_simulator(lane, lane_name)
            raise RuntimeError(
                f"simctl create returned an invalid simulator UDID: {owned_udid!r}"
            )
        register_owned_simulator(lane, owned_udid)
        lane["udid"] = owned_udid
        device_label = phone.get("name", phone["identifier"])
        if len(lanes) == 1:
            print(
                f"Owned disposable simulator: {owned_udid} "
                f"({device_label}, {runtime['name']})",
                flush=True,
            )
        else:
            print(
                f"Owned disposable simulator (lane {lane['lane']}): "
                f"{owned_udid} ({device_label}, {runtime['name']})",
                flush=True,
            )
        if lane.get("fixture") is not None:
            lane["environment"] = lane_environment_for(lane)
        return owned_udid

    def stop_lane_servers(deadline=None):
        def stop_one(lane):
            unresolved = []
            control = lane.get("control")
            if control is not None:
                if not lane["control_stopped"]:
                    control.shutdown()
                    control.server_close()
                    lane["control_stopped"] = True
                control_thread = lane.get("control_thread")
                if control_thread is not None and not _join_thread_bounded(
                    control_thread, deadline
                ):
                    unresolved.append(
                        f"lane {lane['lane']} control server thread"
                    )
            fixture = lane.get("fixture")
            if fixture is not None:
                if not lane["fixture_stopped"]:
                    fixture.shutdown()
                    lane["fixture_stopped"] = True
                fixture_thread = lane.get("fixture_thread")
                if fixture_thread is not None and not _join_thread_bounded(
                    fixture_thread, deadline
                ):
                    unresolved.append(
                        f"lane {lane['lane']} fixture server thread"
                    )
            return unresolved

        if deadline is None:
            unresolved = []
            for lane in lanes:
                unresolved.extend(stop_one(lane))
            return unresolved
        results, alive = _run_cleanup_tasks(
            [lambda lane=lane: stop_one(lane) for lane in lanes],
            deadline,
        )
        unresolved = []
        for index, lane in enumerate(lanes):
            if alive[index]:
                unresolved.append(f"lane {lane['lane']} server shutdown")
            elif results[index] is None:
                unresolved.append(f"lane {lane['lane']} server shutdown")
            elif results[index][0] == "error":
                unresolved.append(
                    f"lane {lane['lane']} server shutdown: {results[index][1]}"
                )
            else:
                unresolved.extend(results[index][1])
        return unresolved

    derived_data = ".build/DerivedDataUI"
    evidence = None
    xcresult_validation_seconds = 0.0

    def build_evidence_document(*, status, failures, complete, total_seconds,
                                resets_seconds, invocations_seconds,
                                xctest_seconds, critical_path_seconds,
                                process_overhead_seconds,
                                xcresult_validation=0.0):
        records_all = [
            record for lane in lanes for record in lane["records"]
        ]
        fixture_lanes_evidence = []
        for lane in lanes:
            expected_accounts = sorted({
                username
                for journey in lane["journeys"]
                for username in JOURNEY_ACCOUNTS[journey]
            })
            fixture_lanes_evidence.append({
                "lane": lane["lane"],
                "journeys": list(lane["journeys"]),
                "expected_accounts": expected_accounts,
                "verified": bool(lane["fixture_verified"]),
                "error": lane["fixture_error"],
                "events": lane["fixture_events"],
            })
        all_fixture_verified = bool(fixture_lanes_evidence) and all(
            entry["verified"] for entry in fixture_lanes_evidence
        )
        return {
            "schema": ui_evidence.EVIDENCE_SCHEMA,
            "kind": ui_evidence.EVIDENCE_KIND,
            "run_id": run_id,
            "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "manifest": manifest,
            "manifest_digest": manifest_digest,
            "selection": {
                "full": bool(selection.full),
                "requested_journeys": list(selection.journeys),
                "selected_journeys": list(selected_journeys),
            },
            "partition": (
                None
                if partition_config is None
                else {
                    "id": partition_config["id"],
                    "full_union_verified": bool(full_union_verified),
                }
            ),
            "complete": complete,
            "timing_model_seconds": timing_model,
            "timings": {
                "path": timings_info.get("path"),
                "disabled": bool(timings_info.get("disabled")),
                "notes": list(timings_info.get("notes", [])),
                "loaded": int(timings_info.get("loaded", 0)),
            },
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
            "expected_journeys": sorted(selected_journeys),
            "status": status,
            "failures": list(failures),
            "journeys": records_all,
            "fixture": {
                "lanes": fixture_lanes_evidence,
                "verified": all_fixture_verified,
            },
            "timing": {
                "build_seconds": round(build_seconds, 3),
                "enumeration_seconds": round(enumeration_seconds, 3),
                "resets_seconds": round(resets_seconds, 3),
                "invocations_seconds": round(invocations_seconds, 3),
                "xctest_seconds": round(xctest_seconds, 3),
                "total_seconds": round(total_seconds, 3),
                "critical_path_seconds": round(critical_path_seconds, 3),
                "process_overhead_seconds": round(process_overhead_seconds, 3),
                "xcresult_validation_seconds": round(xcresult_validation, 3),
                "width": len(lanes),
                "lane_elapsed_seconds": [
                    round(lane["elapsed_seconds"], 3) for lane in lanes
                ],
                "lane_reset_seconds": [
                    round(lane["resets_seconds"], 3) for lane in lanes
                ],
                "lane_invocation_seconds": [
                    round(lane["invocation_seconds"], 3) for lane in lanes
                ],
                "lane_xctest_seconds": [
                    round(lane["xctest_seconds"], 3) for lane in lanes
                ],
                **preboot.timing_evidence(),
            },
        }

    core_error = None
    cleanup_failure = None
    shared_cleanup_deadline = None
    pending_publication = None
    unresolved_children = []
    unresolved_simulators = []
    cleanup_errors = []
    pre_verify_stop_errors = []
    resources_clean = False
    try:
        if stop_event.is_set():
            raise RunCancelled("UI run cancelled before start")
        runtimes = json.loads(
            simctl(
                "list",
                "runtimes",
                "-j",
                timeout=simctl_timeout,
                cancel_event=stop_event,
                process_registry=active_children,
                terminate_grace=command_terminate_grace,
            )
        )["runtimes"]
        runtime = max(
            (r for r in runtimes if r["isAvailable"] and r["name"].startswith("iOS ")),
            key=lambda r: tuple(map(int, r["version"].split("."))),
        )
        model = os.getenv("MARINER_UI_MODEL")
        phone = next(
            d for d in runtime["supportedDeviceTypes"]
            if (d["name"] == model if model else d["productFamily"] == "iPhone")
        )
        for lane in lanes:
            create_simulator_for_lane(lane, phone, runtime)
            if stop_event.is_set():
                raise RunCancelled("UI run cancelled during simulator create")
        preboot.start(lanes)
        derived_data = os.getenv("MARINER_UI_DERIVED_DATA") or (
            ".build/DerivedDataUI" + ("-" + phone["identifier"] if model else "")
        )
        journey_xctestrun = JourneyXctestrun(
            xctestrun_requested(os.environ), derived_data
        )
        shared_assets = playback_assets(
            [journey for lane in lanes for journey in lane["journeys"]],
            cancel_event=stop_event,
            process_registry=active_children,
            terminate_grace=command_terminate_grace,
        )
        if stop_event.is_set():
            raise RunCancelled("UI run cancelled during playback fixture generation")

        for lane in lanes:
            if len(lanes) > 1 or shared_assets:
                fixture = Fixture(lane["journeys"], assets=shared_assets)
            else:
                fixture = Fixture(lane["journeys"])
            fixture = stack.enter_context(fixture)
            lane["fixture"] = fixture
            fixture_thread = threading.Thread(
                target=fixture.serve_forever,
                name=f"ui-fixture-{lane['lane']}",
                daemon=True,
            )
            fixture_thread.start()
            lane["fixture_thread"] = fixture_thread
            selected_usernames = {
                username
                for journey in lane["journeys"]
                for username in JOURNEY_ACCOUNTS[journey]
            }
            if selected_usernames & {"viewer", "downloader"}:
                control = ControlServer(("127.0.0.1", 0), ControlHandler, fixture)
                control_thread = threading.Thread(
                    target=control.serve_forever,
                    name=f"ui-control-{lane['lane']}",
                    daemon=True,
                )
                control_thread.start()
                lane["control"] = control
                lane["control_thread"] = control_thread
            lane["environment"] = lane_environment_for(lane)

        def base_command_for(udid):
            return [
                "xcodebuild",
                "-project",
                "Mariner.xcodeproj",
                "-scheme",
                "MarinerUITests",
                "-destination",
                f"platform=iOS Simulator,id={udid}",
                "-parallel-testing-enabled",
                "NO",
                "-derivedDataPath",
                derived_data,
                "CODE_SIGN_IDENTITY=-",
            ]

        def result_bundle_for(lane, journey):
            base = Path(derived_data) / "Logs" / "Test"
            base.mkdir(parents=True, exist_ok=True)
            path = base / f"ui-{run_id}-lane{lane['lane']}-{journey}.xcresult"
            if path.exists():
                raise RuntimeError(f"Result bundle path already exists: {path}")
            return path

        def journey_log_for(lane, journey):
            return (
                run_evidence_dir
                / "journeys"
                / f"lane-{lane['lane']}-{journey}.log"
            )

        base_command = base_command_for(lanes[0]["udid"])
        build_environment = lanes[0]["environment"]
        journey_xctestrun.snapshot_before_build()
        build_started = time.monotonic()
        build_result = run_bounded_command(
            [*base_command, "build-for-testing"],
            env=build_environment,
            label="UI test build",
            timeout=build_timeout,
            progress_interval=JOURNEY_PROGRESS_INTERVAL,
            terminate_grace=command_terminate_grace,
            output_stream=sys.stdout,
            cancel_event=stop_event,
            process_registry=active_children,
        )
        build_seconds = time.monotonic() - build_started
        preboot.record_window("build", build_started, build_started + build_seconds)
        if build_result.cancelled or stop_event.is_set():
            raise RunCancelled("UI run cancelled during build")
        if build_result.timed_out:
            raise RuntimeError(
                f"UI test build timed out after {build_timeout:g}s"
            )
        if build_result.returncode != 0:
            raise RuntimeError(
                f"UI test build failed with status {build_result.returncode}"
            )
        journey_xctestrun.select_after_build()
        enum_started = time.monotonic()
        enumerated = enumerate_journeys(
            base_command,
            build_environment,
            cancel_event=stop_event,
            timeout=enumeration_timeout,
            terminate_grace=command_terminate_grace,
            process_registry=active_children,
        )
        enumeration_seconds = time.monotonic() - enum_started
        preboot.record_window(
            "enumeration", enum_started, enum_started + enumeration_seconds
        )
        if stop_event.is_set():
            raise RunCancelled("UI run cancelled during enumeration")
        expected_set = set(expected_journeys)
        if enumerated != expected_set:
            missing = sorted(expected_set - enumerated)
            extra = sorted(enumerated - expected_set)
            raise RuntimeError(
                f"Xcode test enumeration mismatch: missing={missing} extra={extra}"
            )
        if partition_config is not None:
            full_union_verified = ui_partition.verify_partition_enumeration(
                partition_config, enumerated, expected_journeys
            )
        missing_selected = [
            journey for journey in selected_journeys if journey not in enumerated
        ]
        if missing_selected:
            raise RuntimeError(
                "Selected UI journeys were not enumerated: "
                f"{missing_selected}; available: {sorted(enumerated)}"
            )
        output_lock = threading.Lock()
        for lane in lanes:
            if len(lanes) == 1:
                lane["output_stream"] = sys.stdout
            else:
                lane["output_stream"] = PrefixedStream(
                    sys.stdout, f"[lane {lane['lane']}] ", output_lock
                )

        def lane_worker(lane):
            # Each journey keeps its own xcodebuild invocation and result
            # bundle. Batching multiple SessionUITests methods into one
            # invocation would share app and Keychain state because the
            # harness cannot reset between methods inside XCTest.
            lane["started_offset"] = time.monotonic() - run_started
            server = lane["fixture"]
            try:
                if not preboot.join_for_lane(lane):
                    raise RuntimeError(
                        "simulator preboot did not join before "
                        f"lane {lane['lane']} reset"
                    )
                for order, journey in enumerate(lane["journeys"]):
                    if stop_event.is_set():
                        lane["cancelled"] = True
                        break
                    reset_started = time.monotonic()
                    try:
                        reset_disposable_app_state(
                            lane["udid"],
                            owned_udid=lane["udid"],
                            cancel_event=stop_event,
                            simctl_timeout=simctl_timeout,
                            terminate_grace=command_terminate_grace,
                            process_registry=active_children,
                        )
                    except RunCancelled:
                        lane["cancelled"] = True
                        break
                    except Exception as error:
                        lane["failures"].append(
                            f"simulator reset failed before {journey}: {error}"
                        )
                        break
                    lane["resets_seconds"] += time.monotonic() - reset_started
                    if stop_event.is_set():
                        lane["cancelled"] = True
                        break
                    if len(lanes) == 1:
                        print(
                            f"=== UI journey {journey} "
                            f"({order + 1}/{len(lane['journeys'])}) ===",
                            flush=True,
                        )
                    else:
                        print(
                            f"=== UI journey {journey} "
                            f"(lane {lane['lane']}, "
                            f"{order + 1}/{len(lane['journeys'])}) ===",
                            flush=True,
                        )
                    try:
                        bundle_path = result_bundle_for(lane, journey)
                    except Exception as error:
                        lane["failures"].append(f"{journey}: {error}")
                        break
                    if journey_xctestrun.enabled:
                        command = journey_xctestrun.command_for_journey(
                            lane["udid"], bundle_path, journey
                        )
                    else:
                        command = [
                            *base_command_for(lane["udid"]),
                            "-resultBundlePath",
                            str(bundle_path),
                            f"-only-testing:MarinerUITests/SessionUITests/{journey}",
                            "test-without-building",
                        ]
                    try:
                        result = run_bounded_command(
                            command,
                            env=lane["environment"],
                            label=f"UI journey {journey}",
                            timeout=timeout,
                            progress_interval=JOURNEY_PROGRESS_INTERVAL,
                            terminate_grace=command_terminate_grace,
                            output_stream=lane["output_stream"],
                            cancel_event=stop_event,
                            process_registry=active_children,
                        )
                    except Exception as error:
                        lane["failures"].append(f"{journey}: {error}")
                        lane["cancelled"] = stop_event.is_set()
                        break
                    finally:
                        try:
                            server.reset_journey_controls()
                        except Exception as error:
                            lane["failures"].append(
                                f"controls reset failed after {journey}: {error}"
                            )
                    lane["invocation_seconds"] += result.elapsed
                    output = result.output or ""
                    timed_out = bool(result.timed_out)
                    cancelled = bool(getattr(result, "cancelled", False))
                    xctest_seconds = None
                    if cancelled:
                        status = "cancelled"
                        problem = (
                            result.problem or f"UI journey {journey} was cancelled"
                        )
                        lane["failures"].append(f"{journey}: {problem}")
                    elif timed_out:
                        status = "timed_out"
                        problem = (
                            result.problem or f"UI journey {journey} timed out"
                        )
                        lane["failures"].append(f"{journey}: {problem}")
                    else:
                        problem = validate_journey_output(
                            journey, result.returncode, output
                        )
                        if problem:
                            status = "failed"
                            lane["failures"].append(f"{journey}: {problem}")
                        else:
                            status = "passed"
                            duration = re.search(
                                rf"Test Case '-\[MarinerUITests\.SessionUITests "
                                rf"{re.escape(journey)}\]' passed "
                                r"\((\d+(?:\.\d+)?) seconds\)\.",
                                output,
                            )
                            if duration:
                                xctest_seconds = float(duration.group(1))
                                lane["xctest_seconds"] += xctest_seconds
                    bundle_present = bundle_path.is_dir()
                    if status == "passed" and not bundle_present:
                        status = "failed"
                        problem = "missing result bundle"
                        lane["failures"].append(f"{journey}: {problem}")
                    log_path = journey_log_for(lane, journey)
                    try:
                        data = output.encode("utf-8")
                        log_path.parent.mkdir(parents=True, exist_ok=True)
                        log_path.write_bytes(data)
                        output_record = {
                            "path": _display_path(log_path),
                            "sha256": hashlib.sha256(data).hexdigest(),
                            "bytes": len(data),
                        }
                    except OSError as error:
                        lane["failures"].append(
                            f"{journey}: could not write journey log: {error}"
                        )
                        output_record = {
                            "path": _display_path(log_path),
                            "sha256": hashlib.sha256(b"").hexdigest(),
                            "bytes": 0,
                        }
                        if status == "passed":
                            status = "failed"
                            problem = f"could not write journey log: {error}"
                    record = {
                        "journey": journey,
                        "test_identifier": (
                            f"MarinerUITests/SessionUITests/{journey}"
                        ),
                        "lane": lane["lane"],
                        "order": order,
                        "partition": (
                            partition_config["id"]
                            if partition_config is not None
                            else None
                        ),
                        "status": status,
                        "returncode": (
                            int(result.returncode)
                            if result.returncode is not None
                            else -1
                        ),
                        "timed_out": timed_out,
                        "cancelled": cancelled,
                        "elapsed_seconds": round(float(result.elapsed), 3),
                        "xctest_seconds": (
                            round(xctest_seconds, 3)
                            if xctest_seconds is not None
                            else None
                        ),
                        "problem": problem,
                        "expected_accounts": sorted(
                            set(JOURNEY_ACCOUNTS[journey])
                        ),
                        "result_bundle": {
                            "path": _display_path(bundle_path),
                            "present": bundle_present,
                        },
                        "output": output_record,
                    }
                    lane["records"].append(record)
                    if status == "passed":
                        lane["executed"].append(journey)
                        lane["passed"].append(journey)
                    if cancelled:
                        lane["cancelled"] = True
                        break
                    if status == "timed_out":
                        if stop_event.is_set():
                            lane["cancelled"] = True
                            lane["failures"].append(
                                f"{journey}: UI run cancelled before "
                                "timed-out simulator retirement"
                            )
                            break
                        old_udid = lane["udid"]
                        retirement_timeout = min(
                            simctl_timeout,
                            max(0.05, min(15.0, cleanup_grace * 0.25)),
                        )
                        try:
                            retirement = delete_owned_simulator_report(
                                old_udid,
                                owned_udid=old_udid,
                                timeout=retirement_timeout,
                                cancel_event=stop_event,
                                process_registry=active_children,
                                terminate_grace=command_terminate_grace,
                            )
                        except RunCancelled:
                            lane["cancelled"] = True
                            lane["failures"].append(
                                f"{journey}: timed-out simulator "
                                "retirement was cancelled"
                            )
                            break
                        if not retirement["deleted"]:
                            lane["failures"].append(
                                "timed-out simulator retirement failed after "
                                f"{journey}: {retirement['error']}"
                            )
                            break
                        unregister_owned_simulator(old_udid)
                        lane["retired_simulators"].append(old_udid)
                        print(
                            f"Deleted timed-out disposable simulator: {old_udid}",
                            flush=True,
                        )
                        if order + 1 < len(lane["journeys"]):
                            try:
                                create_simulator_for_lane(lane, phone, runtime)
                                lane["environment"] = lane_environment_for(lane)
                            except RunCancelled:
                                lane["cancelled"] = True
                                break
                            except Exception as error:
                                lane["failures"].append(
                                    "fresh simulator create failed after "
                                    f"{journey} timeout: {error}"
                                )
                                break
            except Exception as error:
                lane["failures"].append(
                    f"lane {lane['lane']} unexpected error: {error}"
                )
            finally:
                lane["finished_offset"] = time.monotonic() - run_started
                lane["elapsed_seconds"] = max(
                    0.0, lane["finished_offset"] - lane["started_offset"]
                )
                try:
                    lane["fixture_events"] = {
                        account.username: list(account.events)
                        for account in server.accounts.values()
                        if account.events
                    }
                except Exception:
                    lane["fixture_events"] = {}

        threads = []
        for lane in lanes:
            lane["thread"] = threading.Thread(
                target=lane_worker,
                args=(lane,),
                name=f"ui-lane-{lane['lane']}",
                daemon=True,
            )
            threads.append(lane["thread"])
        for thread in threads:
            thread.start()
        lane_join_deadline = None
        for thread in threads:
            while thread.is_alive():
                if stop_event.is_set():
                    if shared_cleanup_deadline is None:
                        shared_cleanup_deadline = time.monotonic() + cleanup_grace
                        lane_join_deadline = time.monotonic() + max(
                            0.05, cleanup_grace * 0.5
                        )
                    remaining = lane_join_deadline - time.monotonic()
                    if remaining <= 0:
                        break
                    thread.join(timeout=min(0.1, remaining))
                else:
                    thread.join(timeout=0.1)
            if thread.is_alive():
                break
        if any(
            lane.get("thread") is not None and lane["thread"].is_alive()
            for lane in lanes
        ):
            raise RunCancelled("UI run cancelled with lanes still active")

        # Core execution ends after lanes join. Teardown, fixture verification,
        # validation, and publication happen in deterministic bounded phases
        # below so the normal cleanup grace starts at cleanup and never before
        # expensive result validation.
    except BaseException as error:
        core_error = error
    finally:
        if shared_cleanup_deadline is None:
            shared_cleanup_deadline = time.monotonic() + cleanup_grace
        cleanup_deadline = shared_cleanup_deadline
        remaining_cleanup = max(0.0, cleanup_deadline - time.monotonic())
        phase1_deadline = min(
            cleanup_deadline,
            time.monotonic() + max(0.05, remaining_cleanup * 0.5),
        )
        unresolved_children = []
        unresolved_simulators = []
        cleanup_errors = []
        pre_verify_stop_errors = []
        if not preboot.join_before_teardown(phase1_deadline):
            unresolved_children.append("simulator preboot worker")
        if core_error is not None and (
            isinstance(core_error, RunCancelled)
            or stop_event.is_set()
            or any(
                lane.get("thread") is not None and lane["thread"].is_alive()
                for lane in lanes
            )
        ):
            stop_event.set()
        for lane in lanes:
            thread = lane.get("thread")
            if thread is not None and not _join_thread_bounded(
                thread, phase1_deadline
            ):
                unresolved_children.append(f"lane {lane['lane']} thread")
        unresolved_children.extend(
            cleanup_active_children_parallel(
                active_children,
                phase1_deadline,
                command_terminate_grace,
            )
        )
        try:
            pre_verify_stop_errors = stop_lane_servers(phase1_deadline)
        except Exception as error:
            pre_verify_stop_errors = [f"fixture server shutdown failed: {error}"]
        unresolved_children.extend(pre_verify_stop_errors)

        with owned_simulators_lock:
            reconciliation_issues = list(reconciliation_unresolved)
            owned_snapshot = list(owned_simulators)
        for issue in reconciliation_issues:
            cleanup_errors.append(issue)
            unresolved_simulators.append(issue)
        simulator_reports = cleanup_simulators_parallel(
            owned_snapshot, cleanup_deadline, simctl_timeout
        )
        for report in simulator_reports:
            lane = report["lane"]
            owned_udid = report["udid"]
            if report["deleted"]:
                if len(lanes) == 1:
                    print(
                        f"Deleted owned disposable simulator: {owned_udid}",
                        flush=True,
                    )
                else:
                    print(
                        "Deleted owned disposable simulator "
                        f"(lane {lane['lane']}): {owned_udid}",
                        flush=True,
                    )
            else:
                unresolved_simulators.append(owned_udid)
                cleanup_errors.append(
                    f"owned simulator {owned_udid} not deleted: "
                    f"{report['error']}"
                )
                print(
                    f"ERROR: unresolved disposable simulator {owned_udid}: "
                    f"{report['error']}",
                    file=sys.stderr,
                    flush=True,
                )
        if (
            core_error is None
            and not stop_event.is_set()
            and not pre_verify_stop_errors
        ):
            for lane in lanes:
                planned = lane["journeys"]
                complete_lane = (
                    not lane["failures"]
                    and not lane["cancelled"]
                    and len(lane["records"]) == len(planned)
                    and all(
                        record["status"] == "passed"
                        for record in lane["records"]
                    )
                    and set(lane["passed"]) == set(planned)
                )
                fixture = lane.get("fixture")
                if complete_lane and fixture is not None:
                    try:
                        fixture.verify(planned)
                        lane["fixture_verified"] = True
                        lane["fixture_error"] = None
                    except Exception as error:
                        lane["fixture_verified"] = False
                        lane["fixture_error"] = str(error)
                        lane["failures"].append(
                            f"fixture verification failed "
                            f"(lane {lane['lane']}): {error}"
                        )
                else:
                    lane["fixture_verified"] = False
                    if lane["failures"] or lane["cancelled"]:
                        lane["fixture_error"] = "skipped due to journey failures"
                    else:
                        lane["fixture_error"] = (
                            "lane did not complete all journeys"
                        )
        else:
            for lane in lanes:
                lane["fixture_verified"] = False
                if core_error is not None or stop_event.is_set():
                    lane["fixture_error"] = (
                        "fixture not verified due to cancellation or early exit"
                    )
                elif pre_verify_stop_errors:
                    lane["fixture_error"] = (
                        "fixture server shutdown did not complete before verification"
                    )
                elif lane["fixture_error"] is None:
                    lane["fixture_error"] = "lane did not complete all journeys"

        for lane in lanes:
            fixture = lane.get("fixture")
            if not lane["fixture_events"] and fixture is not None:
                try:
                    lane["fixture_events"] = {
                        account.username: list(account.events)
                        for account in fixture.accounts.values()
                        if account.events
                    }
                except Exception:
                    lane["fixture_events"] = {}
            if len(lanes) == 1:
                print("Fixture events:", lane["fixture_events"])
            else:
                print(
                    f"Fixture events (lane {lane['lane']}):",
                    lane["fixture_events"],
                )
        try:
            stack.close()
        except Exception as error:
            cleanup_errors.append(f"fixture close failed: {error}")
        for process, label in active_children.snapshot():
            entry = (
                f"pid={getattr(process, 'pid', '?')} "
                f"pgid={getattr(process, 'pid', '?')} label={label} "
                "reason=still owned"
            )
            if entry not in unresolved_children:
                unresolved_children.append(entry)
        resources_clean = (
            not unresolved_children
            and not unresolved_simulators
            and not cleanup_errors
        )
        if receipt_path is not None:
            try:
                write_run_receipt_atomic(
                    receipt_path,
                    receipt_run_id,
                    resources_clean,
                    unresolved_children,
                    unresolved_simulators,
                )
            except OSError as error:
                cleanup_errors.append(f"run receipt write failed: {error}")
                resources_clean = False

    # Post-teardown evidence build, validation, publication and honest failure.
    failures = []
    for lane in lanes:
        failures.extend(lane["failures"])
    failures.extend(pre_verify_stop_errors)
    if stop_event.is_set() and not any(
        lane["cancelled"] or lane["records"] for lane in lanes
    ):
        failures.append("UI run cancelled before journeys started")
    if signal_received:
        failures.append(
            "UI run interrupted by signal "
            + ", ".join(sorted({str(signum) for signum in signal_received}))
        )
    if stop_event.is_set() and not failures:
        failures.append("UI run cancelled")
    all_record_journeys = [
        record["journey"] for lane in lanes for record in lane["records"]
    ]
    if len(set(all_record_journeys)) != len(all_record_journeys):
        failures.append("duplicate journey evidence records detected")
    executed_flat = [
        journey for lane in lanes for journey in lane["executed"]
    ]
    planned_flat = [journey for lane in lanes for journey in lane["journeys"]]
    if not failures and sorted(executed_flat) != sorted(planned_flat):
        failures.append(
            "executed journeys mismatch: "
            f"expected {sorted(planned_flat)}, observed {sorted(executed_flat)}"
        )
    if not failures:
        for lane in lanes:
            if not lane["fixture_verified"]:
                failures.append(
                    f"fixture verification missing (lane {lane['lane']})"
                )
    cancelled_run = bool(
        signal_received
        or stop_event.is_set()
        or isinstance(core_error, RunCancelled)
        or any(lane["cancelled"] for lane in lanes)
    )
    failure_messages = list(failures)
    if core_error is not None:
        core_message = str(core_error).strip() or core_error.__class__.__name__
        if not any(core_message in item for item in failure_messages):
            failure_messages.insert(0, core_message)
    if core_error is not None or failures:
        _append_missing_journey_records(
            lanes,
            partition_config["id"] if partition_config is not None else None,
            run_evidence_dir,
            derived_data,
            run_id,
            "; ".join(failure_messages),
            cancelled_run,
        )
    for lane in lanes:
        if not lane["fixture_verified"] and lane["fixture_error"] is None:
            lane["fixture_error"] = "fixture not verified due to early exit"

    total_seconds = time.monotonic() - run_started
    resets_seconds = sum(lane["resets_seconds"] for lane in lanes)
    invocations_seconds = sum(
        lane["invocation_seconds"] for lane in lanes
    )
    xctest_seconds = sum(lane["xctest_seconds"] for lane in lanes)
    critical_path_seconds = max(
        (lane["elapsed_seconds"] for lane in lanes), default=0.0
    )
    records_all = [
        record for lane in lanes for record in lane["records"]
    ]
    process_overhead_seconds = sum(
        float(record["elapsed_seconds"])
        - (
            float(record["xctest_seconds"])
            if record["xctest_seconds"] is not None
            else 0.0
        )
        for record in records_all
    )
    if len(lanes) == 1:
        print(
            "UI harness timing: "
            f"build={build_seconds:.1f}s "
            f"enumeration={enumeration_seconds:.1f}s "
            f"resets={resets_seconds:.1f}s "
            f"invocations={invocations_seconds:.1f}s "
            f"xctest={xctest_seconds:.1f}s total={total_seconds:.1f}s",
            flush=True,
        )
    else:
        print(
            "UI harness timing: "
            f"build={build_seconds:.1f}s "
            f"enumeration={enumeration_seconds:.1f}s "
            f"resets={resets_seconds:.1f}s "
            f"invocations={invocations_seconds:.1f}s "
            f"xctest={xctest_seconds:.1f}s total={total_seconds:.1f}s "
            f"lanes={len(lanes)} "
            f"critical_path={critical_path_seconds:.1f}s "
            f"overhead={process_overhead_seconds:.1f}s",
            flush=True,
        )

    initial_failures = list(failure_messages)
    for error_text in cleanup_errors:
        if not any(error_text in item for item in initial_failures):
            initial_failures.append(f"cleanup: {error_text}")
    initial_status = "passed"
    if (
        core_error is not None
        or failures
        or not resources_clean
        or cleanup_errors
    ):
        initial_status = "cancelled" if cancelled_run else "failed"
    evidence = build_evidence_document(
        status=initial_status,
        failures=initial_failures,
        complete=initial_status == "passed"
        and partition_config is None,
        total_seconds=total_seconds,
        resets_seconds=resets_seconds,
        invocations_seconds=invocations_seconds,
        xctest_seconds=xctest_seconds,
        critical_path_seconds=critical_path_seconds,
        process_overhead_seconds=process_overhead_seconds,
        xcresult_validation=0.0,
    )

    def xcresult_command_runner(command, timeout, label):
        try:
            result = run_bounded_command(
                command,
                env=os.environ,
                label=label,
                timeout=timeout,
                progress_interval=max(timeout * 2.0, 3600.0),
                terminate_grace=command_terminate_grace,
                output_stream=io.StringIO(),
                cancel_event=stop_event,
                process_registry=active_children,
                separate_stderr=True,
            )
        except Exception as error:
            if stop_event.is_set() or signal_received:
                raise ui_evidence.XcresultCancelled(
                    f"{label} was cancelled"
                ) from error
            completed = subprocess.CompletedProcess(
                command, 1, "", f"{label} failed: {error}"
            )
            return completed
        if result.cancelled or stop_event.is_set() or signal_received:
            raise ui_evidence.XcresultCancelled(f"{label} was cancelled")
        stderr_text = getattr(result, "stderr", "") or ""
        if result.timed_out:
            detail = _command_diagnostics(result)
            completed = subprocess.CompletedProcess(
                command, 124, "", detail
            )
            completed.timed_out = True
            return completed
        return subprocess.CompletedProcess(
            command, result.returncode, result.output or "", stderr_text
        )

    def active_child_entries():
        return [
            (
                f"pid={getattr(process, 'pid', '?')} "
                f"pgid={getattr(process, 'pid', '?')} label={label} "
                "reason=still owned"
            )
            for process, label in active_children.snapshot()
        ]

    def record_post_cleanup_children(stage):
        nonlocal resources_clean
        entries = active_child_entries()
        if not entries:
            return False
        added = []
        for entry in entries:
            if entry not in unresolved_children:
                unresolved_children.append(entry)
                added.append(entry)
            cleanup_errors.append(
                f"owned child process still active after {stage}: {entry}"
            )
        resources_clean = False
        if receipt_path is not None:
            try:
                write_run_receipt_atomic(
                    receipt_path,
                    receipt_run_id,
                    False,
                    unresolved_children,
                    unresolved_simulators,
                )
            except OSError as error:
                cleanup_errors.append(
                    f"run receipt update failed after {stage}: {error}"
                )
        return bool(added)

    runtime_failures = list(failures)
    cancellation_detected = cancelled_run
    published_successfully = False
    post_publication_errors = []

    def revoke_successful_publication(status, reason):
        nonlocal published_successfully
        if not published_successfully:
            return
        published_successfully = False
        try:
            Path(evidence_path).unlink()
        except FileNotFoundError:
            pass
        except OSError as error:
            post_publication_errors.append(
                f"could not remove evidence after {reason}: {error}"
            )
        if report_pending is not None:
            try:
                ui_partition.remove_stale_report(
                    report_pending["report_path"],
                    root=repository_root,
                    lane_id=partition_config["id"],
                )
            except Exception as error:
                post_publication_errors.append(
                    "could not remove partition report after "
                    f"{reason}: {error}"
                )
        evidence["status"] = status
        evidence["complete"] = False
        evidence["failures"] = list(evidence.get("failures", [])) + [reason]

    def write_non_passing_evidence():
        if evidence.get("status") == "passed":
            cancelling = bool(
                cancellation_detected
                or stop_event.is_set()
                or signal_received
            )
            evidence["status"] = "cancelled" if cancelling else "failed"
            evidence["complete"] = False
        try:
            ui_evidence.write_evidence(evidence_path, evidence)
            print(
                f"UI evidence: {_display_path(evidence_path)}",
                flush=True,
            )
        except Exception as error:
            post_publication_errors.append(
                f"Unable to write UI evidence {evidence_path}: {error}"
            )
        if partition_config is not None:
            try:
                ui_partition.remove_stale_report(
                    partition_config["report_path"],
                    root=repository_root,
                    lane_id=partition_config["id"],
                )
            except Exception as error:
                post_publication_errors.append(
                    "could not remove partition report after failure: "
                    f"{error}"
                )

    if evidence.get("status") == "passed":
        if stop_event.is_set() or signal_received:
            cancellation_detected = True
            evidence["status"] = "cancelled"
            evidence["complete"] = False
            evidence["failures"] = list(evidence.get("failures", [])) + [
                "UI run cancelled before evidence validation"
            ]
        else:
            validation_started = time.monotonic()
            try:
                validation_summary = ui_evidence.validate_run_evidence(
                    evidence,
                    manifest,
                    require_passed=True,
                    require_complete=(partition_config is None),
                    root=os.getcwd(),
                    require_files=True,
                    xcresult_timeout=xcresult_timeout,
                    cancel_event=stop_event,
                    command_runner=xcresult_command_runner,
                )
                validation_elapsed = time.monotonic() - validation_started
                xcresult_validation_seconds = float(
                    validation_summary.get(
                        "xcresult_validation_seconds", validation_elapsed
                    )
                )
                evidence["timing"]["xcresult_validation_seconds"] = round(
                    xcresult_validation_seconds, 3
                )
                evidence["timing"]["evidence_validation_seconds"] = round(
                    validation_elapsed, 3
                )
                if stop_event.is_set() or signal_received:
                    cancellation_detected = True
                    evidence["status"] = "cancelled"
                    evidence["complete"] = False
                    evidence["failures"] = list(
                        evidence.get("failures", [])
                    ) + ["UI run cancelled during evidence validation"]
                else:
                    print(
                        "UI evidence validation: "
                        f"total={validation_elapsed:.1f}s "
                        f"xcresulttool={xcresult_validation_seconds:.1f}s",
                        flush=True,
                    )
            except ui_evidence.XcresultCancelled as error:
                cancellation_detected = True
                evidence["status"] = "cancelled"
                evidence["complete"] = False
                evidence["failures"] = list(evidence.get("failures", [])) + [
                    f"UI evidence validation cancelled: {error}"
                ]
            except Exception as error:
                cancelling = bool(stop_event.is_set() or signal_received)
                if cancelling:
                    cancellation_detected = True
                evidence["status"] = "cancelled" if cancelling else "failed"
                evidence["complete"] = False
                detail = (
                    f"UI evidence validation failed: {error}"
                    if isinstance(error, ui_evidence.EvidenceError)
                    else f"UI evidence validation error: {error}"
                )
                runtime_failures.append(detail)
                evidence["failures"] = list(runtime_failures)
        if record_post_cleanup_children("evidence validation"):
            if evidence.get("status") == "passed":
                evidence["status"] = "cancelled" if (
                    stop_event.is_set() or signal_received
                ) else "failed"
                evidence["complete"] = False
                evidence["failures"] = list(evidence.get("failures", [])) + [
                    "owned tool process remained after evidence validation"
                ]

    report_pending = None
    if partition_config is not None:
        selected_for_report = list(partition_config["journeys"])
        executed_set = {
            journey for lane in lanes for journey in lane["executed"]
        }
        passed_set = {
            journey for lane in lanes for journey in lane["passed"]
        }
        report_pending = {
            "report_path": partition_config["report_path"],
            "selected": selected_for_report,
            "executed": [
                journey
                for journey in selected_for_report
                if journey in executed_set
            ],
            "passed": [
                journey
                for journey in selected_for_report
                if journey in passed_set
            ],
            "enumerated": sorted(enumerated),
            "full_union_verified": full_union_verified,
        }
    history_pending = None
    if not timings_info.get("disabled"):
        durations = {
            record["journey"]: record["elapsed_seconds"]
            for lane in lanes
            for record in lane["records"]
            if record["status"] == "passed"
        }
        if durations:
            history_pending = durations
    pending_publication = {
        "report": report_pending,
        "history": history_pending,
    }
    if evidence.get("status") == "passed":
        if stop_event.is_set() or signal_received:
            cancellation_detected = True
            evidence["status"] = "cancelled"
            evidence["complete"] = False
            evidence["failures"] = list(evidence.get("failures", [])) + [
                "UI run cancelled before publication"
            ]
        else:
            publication_failure = None
            evidence_file_written = False
            report_written = False
            try:
                ui_evidence.write_evidence(evidence_path, evidence)
                evidence_file_written = True
            except Exception as error:
                publication_failure = (
                    f"Unable to write UI evidence {evidence_path}: {error}"
                )
            if stop_event.is_set() or signal_received:
                cancellation_detected = True
            if publication_failure is None and cancellation_detected:
                publication_failure = "UI run cancelled during evidence publication"
            if publication_failure is None and report_pending is not None:
                try:
                    ui_partition.write_partition_report(
                        report_pending["report_path"],
                        partition_config,
                        report_pending["selected"],
                        report_pending["executed"],
                        report_pending["passed"],
                        report_pending["enumerated"],
                        report_pending["full_union_verified"],
                        root=repository_root,
                    )
                    report_written = True
                except Exception as error:
                    publication_failure = (
                        f"Unable to write UI partition report: {error}"
                    )
            if stop_event.is_set() or signal_received:
                cancellation_detected = True
            if publication_failure is None and cancellation_detected:
                publication_failure = (
                    "UI run cancelled during partition report publication"
                )
            if publication_failure is None:
                history_pending = (
                    pending_publication.get("history")
                    if pending_publication is not None
                    else None
                )
                if history_pending:
                    try:
                        ui_scheduler.write_history(
                            timings_info.get("path"),
                            history_pending,
                            known_journeys=expected_journeys,
                        )
                    except Exception as error:
                        print(
                            "Note: could not update UI timing history: "
                            f"{error}",
                            flush=True,
                        )
            if stop_event.is_set() or signal_received:
                cancellation_detected = True
            if publication_failure is None and cancellation_detected:
                publication_failure = "UI run cancelled during publication"
            if publication_failure is None:
                published_successfully = True
                print(
                    f"UI evidence: {_display_path(evidence_path)}",
                    flush=True,
                )
                if report_written:
                    print(
                        "UI partition report: "
                        f"{_display_path(report_pending['report_path'])}",
                        flush=True,
                    )
            if publication_failure is not None:
                if evidence_file_written:
                    try:
                        Path(evidence_path).unlink()
                    except FileNotFoundError:
                        pass
                    except OSError as error:
                        post_publication_errors.append(
                            "could not remove evidence after publication "
                            f"failure: {error}"
                        )
                if report_written:
                    try:
                        ui_partition.remove_stale_report(
                            report_pending["report_path"],
                            root=repository_root,
                            lane_id=partition_config["id"],
                        )
                    except Exception as error:
                        post_publication_errors.append(
                            "could not remove partition report after "
                            f"publication failure: {error}"
                        )
                evidence["status"] = (
                    "cancelled" if cancellation_detected else "failed"
                )
                evidence["complete"] = False
                evidence["failures"] = list(evidence.get("failures", [])) + [
                    publication_failure
                ]
                runtime_failures.append(publication_failure)

    if published_successfully and (
        stop_event.is_set() or signal_received
    ):
        cancellation_detected = True
        revoke_successful_publication(
            "cancelled", "UI run cancelled after publication"
        )

    if not published_successfully:
        write_non_passing_evidence()

    if published_successfully:
        if stop_event.is_set() or signal_received:
            cancellation_detected = True
            revoke_successful_publication(
                "cancelled", "UI run cancelled before return"
            )
        else:
            post_children_found = record_post_cleanup_children(
                "publication"
            )
            if stop_event.is_set() or signal_received:
                cancellation_detected = True
                revoke_successful_publication(
                    "cancelled",
                    "UI run cancelled during final publication check",
                )
            elif post_children_found:
                runtime_failures.append(
                    "UI cleanup failed after evidence publication"
                )
                revoke_successful_publication(
                    "failed",
                    "owned tool process remained after evidence publication",
                )
        if published_successfully and (
            stop_event.is_set() or signal_received
        ):
            cancellation_detected = True
            revoke_successful_publication(
                "cancelled", "UI run cancelled during final publication check"
            )
        if published_successfully:
            if post_publication_errors:
                raise RuntimeError(
                    "UI evidence publication cleanup failed: "
                    + "; ".join(post_publication_errors)
                )
            return
        write_non_passing_evidence()

    if cleanup_errors or unresolved_children or unresolved_simulators:
        details = list(cleanup_errors)
        for child in unresolved_children:
            details.append(f"unresolved child {child}")
        for udid in unresolved_simulators:
            details.append(f"unresolved simulator {udid}")
        cleanup_failure = "UI cleanup failed: " + "; ".join(details)
    if post_publication_errors:
        runtime_failures.extend(post_publication_errors)

    if cleanup_failure is not None:
        if core_error is not None:
            raise RuntimeError(
                f"{core_error}; {cleanup_failure}"
            ) from core_error
        raise RuntimeError(cleanup_failure)
    if core_error is not None:
        raise core_error
    if runtime_failures:
        raise RuntimeError(
            "UI journeys failed: " + "; ".join(runtime_failures)
        )
    if cancellation_detected or stop_event.is_set() or signal_received:
        raise RunCancelled("UI run cancelled")
    if post_publication_errors:
        raise RuntimeError(
            "UI evidence publication failed: "
            + "; ".join(post_publication_errors)
        )
    raise RuntimeError("UI run failed without a recorded cause")


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    if args == ["--clear-canonical-partition-report"]:
        try:
            ui_partition.clear_stale_canonical_partition_report(os.environ)
        except Exception as error:
            print(f"ERROR: {error}", file=sys.stderr, flush=True)
            return 1
        return 0
    if args:
        print(
            f"ERROR: unknown UI harness arguments: {args}",
            file=sys.stderr,
            flush=True,
        )
        return 2
    run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
