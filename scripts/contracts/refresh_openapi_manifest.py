#!/usr/bin/env python3
"""Refresh or check the checked-in MarinerKit OpenAPI contract manifest.

The manifest pins the server endpoints and DTO fields the Apple client uses so
MarinerKit contract tests stay self-contained without depending on a sibling
server checkout at build time. Run with --check in CI or locally after server
spec changes; pass --spec when the server spec is not in a default location.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MANIFEST_PATH = (
    ROOT
    / "Packages/MarinerKit/Tests/MarinerKitTests/Fixtures/openapi-used.json"
)
MODELS_ROOT = ROOT / "Packages/MarinerKit/Sources/MarinerKit"

# Every endpoint/method pair the Apple client calls, keyed by the server
# OpenAPI path template and method.
USED_ENDPOINTS = [
    ("POST", "/api/v1/auth/login", "login"),
    ("GET", "/api/v1/auth/me", "me"),
    ("GET", "/api/v1/home", "home"),
    ("POST", "/api/v1/auth/logout", "logout"),
    ("POST", "/api/v1/browse", "browse"),
    ("GET", "/api/v1/items/{id}", "item"),
    ("GET", "/api/v1/shows/{id}", "show"),
    ("GET", "/api/v1/seasons/{id}", "season"),
    ("GET", "/api/v1/seasons/{id}/items", "seasonItems"),
    ("PUT", "/api/v1/favorites/{itemId}", "setFavorite"),
    ("DELETE", "/api/v1/favorites/{itemId}", "setFavorite"),
    ("GET", "/api/v1/items/{id}/technical-info", "technicalInfo"),
    ("GET", "/api/v1/items/{id}/playback-state", "playbackState"),
    ("PUT", "/api/v1/items/{id}/playback-state", "updatePlaybackState"),
    ("GET", "/api/v1/items/{id}/hls", "startHlsSession"),
    ("DELETE", "/api/v1/hls/{session_id}", "endHlsSession"),
    ("GET", "/api/v1/items/{id}/stream", "streamURL"),
    ("GET", "/api/v1/theme/boot.js", "themeBoot"),
    ("GET", "/api/v1/themes", "themes"),
    ("PUT", "/api/v1/me/theme", "setTheme"),
    ("GET", "/api/v1/downloads/{id}/file", "downloadFile"),
    ("GET", "/api/v1/items/{id}/subtitles", "subtitles"),
    ("GET", "/api/v1/items/{id}/subtitles/{track_id}", "subtitleVTT"),
    ("GET", "/api/v1/items/{item_id}/markers", "markers"),
    ("GET", "/api/v1/items/{item_id}/trickplay", "trickplayManifest"),
    ("GET", "/api/v1/items/{item_id}/trickplay/sprite.jpg", "trickplaySpriteData"),
    ("GET", "/api/v1/items/{id}/next-up", "nextUp"),
    ("GET", "/api/v1/locale/boot.js", "localeBoot"),
    ("GET", "/api/v1/me/preferences", "preferences"),
    ("PUT", "/api/v1/me/preferences/{key}", "setPreference"),
    ("DELETE", "/api/v1/me/preferences/{key}", "deletePreference"),
    ("GET", "/api/v1/search", "search"),
    ("GET", "/api/v1/genres", "genres"),
    ("GET", "/api/v1/people", "people"),
    ("GET", "/api/v1/people/{id}", "person"),
    ("POST", "/api/v1/browse/favorites", "browseFavorites"),
    ("GET", "/api/v1/me/stats", "userStats"),
    ("GET", "/api/v1/activity-feed", "activityFeed"),
    ("GET", "/api/v1/collections", "collections"),
    ("POST", "/api/v1/collections", "createCollection"),
    ("PUT", "/api/v1/collections/{id}", "renameCollection"),
    ("DELETE", "/api/v1/collections/{id}", "deleteCollection"),
    ("POST", "/api/v1/collections/{id}/items", "addCollectionItem"),
    ("POST", "/api/v1/collections/{id}/items", "addCollectionShow"),
    ("DELETE", "/api/v1/collections/{id}/items/{itemId}", "removeCollectionItem"),
    ("POST", "/api/v1/auth/pin-override", "overridePin"),
    ("PUT", "/api/v1/me/profile", "updateProfile"),
    ("PUT", "/api/v1/me/password", "changePassword"),
    ("GET", "/api/v1/me/devices", "devices"),
    ("PATCH", "/api/v1/me/devices/{id}", "renameDevice"),
    ("POST", "/api/v1/me/devices/{id}/merge", "mergeDevice"),
    ("POST", "/api/v1/me/devices/{id}/revoke", "revokeDevice"),
    ("GET", "/api/v1/smart-playlists", "smartPlaylists"),
    ("POST", "/api/v1/smart-playlists", "createSmartPlaylist"),
    ("PUT", "/api/v1/smart-playlists/{id}", "updateSmartPlaylist"),
    ("DELETE", "/api/v1/smart-playlists/{id}", "deleteSmartPlaylist"),
    ("GET", "/api/v1/smart-playlists/{id}/items", "smartPlaylistItems"),
    ("GET", "/api/v1/downloads", "downloads"),
    ("GET", "/api/v1/items/{id}/download/options", "downloadOptions"),
    ("POST", "/api/v1/items/{id}/download", "requestDownload"),
    ("POST", "/api/v1/downloads/{id}/cancel", "cancelDownload"),
    ("POST", "/api/v1/downloads/{id}/retry", "retryDownload"),
    ("DELETE", "/api/v1/downloads/{id}", "deleteDownload"),
    ("GET", "/api/v1/parties", "parties"),
    ("POST", "/api/v1/parties", "createParty"),
    ("GET", "/api/v1/parties/{id}", "party"),
    ("POST", "/api/v1/parties/{id}/join", "joinParty"),
    ("POST", "/api/v1/parties/{id}/leave", "leaveParty"),
    ("POST", "/api/v1/parties/{id}/ready", "setPartyReady"),
    ("POST", "/api/v1/parties/{id}/start", "startParty"),
    ("POST", "/api/v1/parties/{id}/chat", "sendPartyChat"),
    ("POST", "/api/v1/parties/{id}/control", "controlParty"),
    ("GET", "/api/v1/parties/{id}/events", "partyEvents"),
]

# Swift DTO name -> server schema name. DTOs whose payloads are embedded in
# boot scripts or have no standalone schema use None plus a source label.
DTO_SCHEMAS = {
    "APIErrorBody": "ErrorBody",
    "AuthResponse": "AuthResponse",
    "MediaLibrary": "LibraryResponse",
    "GenreSummary": "GenreSummary",
    "CompanySummary": "CompanySummary",
    "CastSummary": "CastSummary",
    "CrewSummary": "CrewSummary",
    "TrailerSummary": "TrailerSummary",
    "MediaItem": "ItemResponse",
    "Show": "ShowResponse",
    "LibraryEntry": "LibraryItemResponse",
    "HomeLibraryRow": "HomeLibraryRowResponse",
    "HomeResponse": "HomeResponse",
    "Season": "SeasonResponse",
    "SeasonEntry": "TvSeasonEntryResponse",
    "ShowSummary": "ShowSummary",
    "ShowDetail": "ShowDetailResponse",
    "SeasonDetail": "SeasonDetailResponse",
    "TechnicalSummary": "TechnicalSummaryResponse",
    "TechnicalInfo": "TechnicalInfoResponse",
    "PlaybackState": "PlaybackStateResponse",
    "HlsSession": "HlsSessionResponse",
    "SubtitleTrack": "SubtitleResponse",
    "MediaMarker": "MarkerDto",
    "MarkersResponse": "MarkersResponse",
    "TrickplayManifest": "TrickplayManifestResponse",
    "Person": "PersonResponse",
    "Genre": "GenreResponse",
    "SearchResponse": "SearchResponse",
    "PaginatedPeopleResponse": "PaginatedPeopleResponse",
    "CollectionSummary": "CollectionResponse",
    "ActivityEntry": "ActivityFeedEntryDto",
    "ActivityFeedResponse": "ActivityFeedResponse",
    "UserDevice": "DeviceResponse",
    "UserStats": "UserStatsResponse",
    "MonthlyStat": "MonthlyStatResponse",
    "PreferenceValue": "PreferenceValueResponse",
    "PreferencesResponse": "PreferencesResponse",
    "PreferenceAppliedResponse": "PreferenceAppliedResponse",
    "SmartPlaylist": "SmartPlaylistResponse",
    "DownloadProgress": "DownloadProgressResponse",
    "DownloadItem": "DownloadResponse",
    "DownloadTier": "DownloadTierResponse",
    "DownloadCodec": "DownloadCodecResponse",
    "DownloadOriginal": "DownloadOriginalResponse",
    "DownloadOptions": "DownloadOptionsResponse",
    "PartySummary": "PartySummaryResponse",
    "PartyMember": "PartyMemberDto",
    "PartySeat": "PartySeatDto",
    "PartyChatMessage": "PartyChatMessageDto",
    "PartySessionInfo": "PartySessionDto",
    "PartyTransport": "PartyTransportDto",
    "PartyDetail": "PartyDetailResponse",
    "UserProfile": "ProfileResponse",
    "User": "UserResponse",
    "ThemeSummary": "ThemeSummaryResponse",
    "ResolvedTheme": None,
    "ThemeLayout": None,
    "ThemeCapabilities": None,
    "LocaleBootPayload": None,
    "TrickplayFrame": None,
}

DTO_SOURCES = {
    "ResolvedTheme": "theme_boot_script",
    "ThemeLayout": "theme_boot_script",
    "ThemeCapabilities": "theme_boot_script",
    "LocaleBootPayload": "locale_boot_script",
    "TrickplayFrame": "trickplay_manifest_frames",
}

# Concrete aliases/special DTOs that are not plain Decodable structs in source.
EXPLICIT_DTO_FIELDS = {
    "PaginatedLibraryEntries": ("PaginatedLibraryItemsResponse", "snake_case", [
        "items", "total", "offset", "limit", "next_cursor",
    ]),
    "PaginatedMediaItems": ("PaginatedItemsResponse", "snake_case", [
        "items", "total", "offset", "limit", "next_cursor",
    ]),
    "LibraryEntry": ("LibraryItemResponse", "snake_case", [
        "kind", "item", "show", "seasons",
    ]),
}

# Public generic/helper structs that are not standalone wire DTOs.
SKIP_DTOS = {"PaginatedResponse", "PersistedSession"}


def to_snake(name: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def find_struct_end(source_text: str, start_index: int) -> int:
    """Returns the index just after the closing brace of a struct body.

    Skips line/block comments and string literals so braces inside doc comments
    or embedded JSON snippets do not unbalance the scan.
    """
    depth = 1
    index = start_index
    length = len(source_text)
    while index < length and depth > 0:
        char = source_text[index]
        next_char = source_text[index + 1] if index + 1 < length else ""
        if char == "/" and next_char == "/":
            newline = source_text.find("\n", index + 2)
            index = length if newline == -1 else newline + 1
            continue
        if char == "/" and next_char == "*":
            end = source_text.find("*/", index + 2)
            index = length if end == -1 else end + 2
            continue
        if char == '"':
            index += 1
            while index < length:
                if source_text[index] == "\\":
                    index += 2
                    continue
                if source_text[index] == '"':
                    index += 1
                    break
                index += 1
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
        index += 1
    return index


def extract_struct_fields(source_text: str) -> dict[str, list[str]]:
    """Extracts `public let` stored properties of public Decodable structs."""
    fields: dict[str, list[str]] = {}
    header = re.compile(
        r"public\s+struct\s+([A-Za-z0-9_]+)(?:<[^>]+>)?\s*:\s*([^{]+)\{"
    )
    for match in header.finditer(source_text):
        name, conformances = match.group(1), match.group(2)
        if "Decodable" not in conformances and "Codable" not in conformances:
            continue
        if name in SKIP_DTOS:
            continue
        end = find_struct_end(source_text, match.end())
        body = source_text[match.end():end - 1]
        property_names = re.findall(
            r"^    public let ([A-Za-z0-9_]+):", body, flags=re.MULTILINE
        )
        if property_names:
            fields[name] = property_names
    return fields


def collect_swift_dtos() -> dict[str, list[str]]:
    collected: dict[str, list[str]] = {}
    for path in sorted(MODELS_ROOT.rglob("*.swift")):
        text = path.read_text(encoding="utf-8")
        for name, properties in extract_struct_fields(text).items():
            collected.setdefault(name, properties)
    for name, (_, _, fields) in EXPLICIT_DTO_FIELDS.items():
        collected[name] = fields
    return collected


def schema_ref_name(schema: dict | None) -> str | None:
    if not isinstance(schema, dict):
        return None
    ref = schema.get("$ref")
    if isinstance(ref, str):
        return ref.rsplit("/", 1)[-1]
    return None


def request_schema(operation: dict) -> str | None:
    body = operation.get("requestBody", {})
    content = body.get("content", {}) if isinstance(body, dict) else {}
    for media_type in ("application/json",):
        schema = content.get(media_type, {}).get("schema")
        return schema_ref_name(schema)
    return None


def success_response_schema(operation: dict, statuses: list[str]) -> str | None:
    responses = operation.get("responses", {})
    for status in statuses:
        content = responses.get(status, {}).get("content", {})
        schema = content.get("application/json", {}).get("schema")
        if schema is not None:
            return schema_ref_name(schema)
    return None


def schema_fields_and_required(spec: dict, schema_name: str) -> tuple[set[str], set[str]]:
    schemas = spec.get("components", {}).get("schemas", {})
    schema = schemas.get(schema_name)
    if not isinstance(schema, dict):
        raise KeyError(f"server schema not found: {schema_name}")
    if "properties" in schema:
        props = set(schema["properties"].keys())
        required = set(schema.get("required", []))
        return props, required
    if "oneOf" in schema:
        props: set[str] = set()
        required_sets = []
        for variant in schema["oneOf"]:
            variant_props = set(variant.get("properties", {}).keys())
            props.update(variant_props)
            required_sets.append(set(variant.get("required", [])))
        required = set.intersection(*required_sets) if required_sets else set()
        return props, required
    return set(), set()


def build_manifest(spec: dict) -> dict:
    paths = spec.get("paths", {})
    grouped: dict[tuple[str, str], list[str]] = {}
    for method, path, used_by in USED_ENDPOINTS:
        grouped.setdefault((method, path), []).append(used_by)
    endpoints = []
    for (method, path), used_by_list in grouped.items():
        operations = paths.get(path)
        if not isinstance(operations, dict) or method.lower() not in operations:
            raise ValueError(f"server spec missing endpoint {method} {path}")
        operation = operations[method.lower()]
        statuses = sorted(
            (
                status
                for status in operation.get("responses", {})
                if status.startswith("2")
            )
        )
        endpoints.append({
            "method": method,
            "path": path,
            "operation_id": operation.get("operationId"),
            "used_by": used_by_list,
            "request_schema": request_schema(operation),
            "response_schema": success_response_schema(operation, statuses),
            "success_statuses": statuses,
        })

    swift_fields = collect_swift_dtos()
    missing_mappings = sorted(
        set(swift_fields) - set(DTO_SCHEMAS) - set(EXPLICIT_DTO_FIELDS)
    )
    if missing_mappings:
        raise ValueError(
            "DTO_SCHEMAS needs entries for Swift DTOs: "
            + ", ".join(missing_mappings)
        )

    dtos = {}
    for name in sorted(swift_fields):
        raw_fields = swift_fields[name]
        schema_name = DTO_SCHEMAS.get(name)
        if name in EXPLICIT_DTO_FIELDS:
            schema_name, encoding, raw_fields = EXPLICIT_DTO_FIELDS[name]
        elif name in ("ResolvedTheme", "ThemeLayout", "ThemeCapabilities", "LocaleBootPayload"):
            encoding = "camelCase"
        else:
            encoding = "snake_case"
        if encoding == "snake_case":
            field_names = [to_snake(field) for field in raw_fields]
        else:
            field_names = list(raw_fields)
        if schema_name is None:
            dtos[name] = {
                "schema": None,
                "source": DTO_SOURCES.get(name, "unspecified"),
                "encoding": encoding,
                "fields": sorted(field_names),
                "server_required": [],
            }
            continue
        props, required = schema_fields_and_required(spec, schema_name)
        unknown = sorted(set(field_names) - props)
        if unknown:
            raise ValueError(
                f"{name} fields not found in server schema {schema_name}: "
                + ", ".join(unknown)
            )
        dtos[name] = {
            "schema": schema_name,
            "encoding": encoding,
            "fields": sorted(field_names),
            "server_required": sorted(set(field_names) & required),
        }

    return {
        "manifest_version": 1,
        "openapi": spec.get("openapi"),
        "spec_version": spec.get("info", {}).get("version"),
        "source": "mariner/openapi/spec.json",
        "endpoints": endpoints,
        "dtos": dtos,
    }


def default_spec_path() -> Path | None:
    env = os.environ.get("MARINER_OPENAPI_SPEC")
    if env:
        return Path(env)
    candidates = [
        ROOT.parent / "mariner/openapi/spec.json",
        ROOT.parent.parent / "mariner/openapi/spec.json",
        Path("/Users/nouralhadi/Desktop/Mariner/mariner/openapi/spec.json"),
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--spec",
        type=Path,
        default=default_spec_path(),
        help="path to the server openapi/spec.json",
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=MANIFEST_PATH,
        help="path to the checked-in contract manifest",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify the checked-in manifest matches the spec without writing",
    )
    args = parser.parse_args()
    if args.spec is None or not args.spec.is_file():
        print(
            "ERROR: server openapi/spec.json not found; pass --spec PATH or set "
            "MARINER_OPENAPI_SPEC",
            file=sys.stderr,
        )
        return 2
    spec = json.loads(args.spec.read_text(encoding="utf-8"))
    manifest = build_manifest(spec)
    rendered = json.dumps(manifest, indent=2, ensure_ascii=False) + "\n"
    if args.check:
        if not args.manifest.is_file():
            print(f"ERROR: manifest missing: {args.manifest}", file=sys.stderr)
            return 1
        existing = args.manifest.read_text(encoding="utf-8")
        if existing != rendered:
            print(
                "ERROR: contract manifest is stale; run "
                "python3 scripts/contracts/refresh_openapi_manifest.py",
                file=sys.stderr,
            )
            return 1
        print(
            f"OK - contract manifest matches server spec "
            f"{manifest['spec_version']} ({len(manifest['endpoints'])} endpoints, "
            f"{len(manifest['dtos'])} DTOs)"
        )
        return 0
    args.manifest.parent.mkdir(parents=True, exist_ok=True)
    args.manifest.write_text(rendered, encoding="utf-8")
    print(
        f"Wrote {args.manifest.relative_to(ROOT) if args.manifest.is_relative_to(ROOT) else args.manifest} "
        f"({len(manifest['endpoints'])} endpoints, {len(manifest['dtos'])} DTOs)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
