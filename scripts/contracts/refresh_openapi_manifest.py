#!/usr/bin/env python3
"""Refresh or check the checked-in MarinerKit OpenAPI contract manifest.

The manifest pins the server endpoints and DTO fields the Apple client uses so
MarinerKit contract tests stay self-contained without depending on a sibling
server checkout at build time. Use --pinned for offline checks, or --spec
PATH to compare (--check) or explicitly refresh the pin.
"""

from __future__ import annotations

import argparse
import difflib
import hashlib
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
    ("GET", "/api/v1/shows", "shows"),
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
    ("GET", "/api/v1/items/{id}/subtitles/search", "searchSubtitles"),
    ("POST", "/api/v1/items/{id}/subtitles/download", "downloadSubtitle"),
    ("POST", "/api/v1/items/{id}/subtitles/preview", "previewSubtitle"),
    ("GET", "/api/v1/items/{id}/subtitles/{track_id}", "subtitleVTT"),
    ("DELETE", "/api/v1/items/{id}/subtitles/{track_id}", "deleteSubtitle"),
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
    ("GET", "/api/v1/items/{id}/download/original", "originalDownload"),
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
    ("GET", "/api/v1/events", "viewerEvents"),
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
    "SeasonEntry": None,
    "ShowSummary": "ShowSummary",
    "ShowDetail": "ShowDetailResponse",
    "SeasonDetail": "SeasonDetailResponse",
    "TechnicalSummary": "TechnicalSummaryResponse",
    "AudioTrack": "AudioTrackResponse",
    "TechnicalInfo": "TechnicalInfoResponse",
    "PlaybackState": "PlaybackStateResponse",
    "HlsSession": "HlsSessionResponse",
    "SubtitleTrack": "SubtitleResponse",
    "SubtitleCandidate": "SubtitleCandidateResponse",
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
    "SeasonEntry": "legacy_tv_listing_before_0.4.3",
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
        "kind", "item", "show", "episode_count",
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


def extract_struct_fields(source_text: str) -> dict[str, dict[str, str]]:
    """Extracts `public let` stored properties of public Decodable structs."""
    fields = {}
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
        property_names = dict(re.findall(
            r"^    public let (\w+):\s*(\[[^\]\n]+\]\??|\w+\??)", body, flags=re.MULTILINE
        ))
        if property_names:
            fields[name] = property_names
    return fields


def collect_swift_dtos():
    collected = {}
    for path in sorted(MODELS_ROOT.rglob("*.swift")):
        text = path.read_text(encoding="utf-8")
        for name, properties in extract_struct_fields(text).items():
            collected.setdefault(name, properties)
    for name, (_, _, fields) in EXPLICIT_DTO_FIELDS.items():
        collected[name] = dict.fromkeys(fields)
    return collected


def wire_shape(value, *, named=False):
    """Drop prose, never properties that happen to be named like annotations."""
    if isinstance(value, list):
        return [wire_shape(item) for item in value]
    if not isinstance(value, dict):
        return value
    annotations = {"description", "summary", "title", "example", "examples", "externalDocs"}
    return {
        key: wire_shape(item, named=not named and key in {"properties", "headers"})
        for key, item in sorted(value.items()) if named or key not in annotations
    }


def referenced_schemas(value):
    if isinstance(value, list):
        for item in value:
            yield from referenced_schemas(item)
    if isinstance(value, dict):
        for key, item in value.items():
            if key == "$ref":
                if not item.startswith("#/components/schemas/"):
                    raise ValueError(f"unsupported contract reference: {item}")
                yield item.rsplit("/", 1)[1]
            else:
                yield from referenced_schemas(item)


def schema_closure(spec, endpoints, dtos):
    """Keep transitive components once, including recursive and inline unions."""
    pending = {dto["schema"] for dto in dtos.values() if dto["schema"]}
    pending.update(referenced_schemas(endpoints))
    result = {}
    while pending:
        name = pending.pop()
        shape = wire_shape(spec["components"]["schemas"][name])
        result[name] = shape
        pending.update(set(referenced_schemas(shape)) - result.keys())
    return dict(sorted(result.items()))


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


def check_swift_type(schemas, path, swift, schema, required):
    """Reject incompatible synthesized decoders, including array elements."""
    optional = swift.endswith("?")
    base = swift.rstrip("?")
    if "oneOf" in schema:
        for variant in schema["oneOf"]:
            check_swift_type(schemas, path, swift, variant, required)
        return
    if "$ref" in schema:
        target = schema["$ref"].split("/")[-1]
        if target == DTO_SCHEMAS.get(base):
            if required or optional:
                return
            raise ValueError(f"{path}: optional server property needs an optional Swift decoder")
        schema = schemas[target]
    types = schema.get("type", [])
    types = {types} if isinstance(types, str) else set(types)
    if not optional and (not required or "null" in types or schema.get("nullable")):
        raise ValueError(f"{path}: {swift} cannot decode missing/null values")
    if not types or types == {"null"}:
        return  # Untyped serde_json::Value, or the null branch of a union.
    expected = {"String": "string", "Bool": "boolean", "Double": "number", "Int": "integer"}.get(base)
    if base.startswith("["):
        expected = "array"
        if "items" in schema:
            check_swift_type(schemas, path + "[]", base[1:-1], schema["items"], True)
    if expected and types - {"null"} != {expected}:
        raise ValueError(f"{path}: Swift {swift} incompatible with {schema}")


def check_fixture(value, schema, schemas, used, path, projection=None):
    """Validate the DTO projection, including populated nested array elements."""
    if "$ref" in schema:
        name = schema["$ref"].split("/")[-1]
        check_fixture(value, schemas[name], schemas, used, path + ":" + name, used.get(name))
        return
    if "oneOf" in schema:
        errors = []
        for variant in schema["oneOf"]:
            try:
                check_fixture(value, variant, schemas, used, path, projection)
            except ValueError as error:
                errors.append(str(error))
        if len(errors) != len(schema["oneOf"]) - 1:
            raise ValueError(f"{path}: expected exactly one matching variant: {errors}")
        return
    types = schema.get("type", [])
    types = [types] if isinstance(types, str) else types
    actual = {type(None): "null", str: "string", bool: "boolean", int: "integer",
              float: "number", dict: "object", list: "array"}[type(value)]
    if types and actual not in types and not (actual == "integer" and "number" in types):
        raise ValueError(f"{path}: expected {types}, got {actual}")
    if "enum" in schema and value not in schema["enum"]:
        raise ValueError(f"{path}: {value!r} outside {schema['enum']}")
    if isinstance(value, list) and "items" in schema:
        for index, item in enumerate(value):
            check_fixture(item, schema["items"], schemas, used, f"{path}[{index}]")
    if isinstance(value, dict) and "properties" in schema:
        fields = projection or schema["properties"]
        missing = set(schema.get("required", [])).intersection(fields) - value.keys()
        if missing:
            raise ValueError(f"{path}: missing required fields {sorted(missing)}")
        for key in value.keys() & schema["properties"].keys():
            check_fixture(value[key], schema["properties"][key], schemas, used, f"{path}.{key}")


def check_fixtures(manifest):
    fixtures = json.loads(MANIFEST_PATH.with_name("openapi-dto-fixtures.json").read_text())
    dtos = manifest["dtos"]
    if dtos.keys() != fixtures.keys():
        raise ValueError("fixture and manifest DTO names differ")
    used = {dto["schema"]: dto["fields"] for dto in dtos.values()}
    # Summary payloads share the existing Swift decoders. Only detail routes
    # include relationship arrays, and the app omits unread filesystem fields.
    used["ItemSummaryResponse"] = set(used["ItemResponse"]) - {
        "cast", "crew", "companies", "genres", "trailers",
    }
    used["ShowSummaryResponse"] = used["ShowResponse"]
    for name, dto in dtos.items():
        samples = [fixtures[name]]
        if name == "LibraryEntry":
            samples.append({"kind": "tv", "show": fixtures["Show"], "episode_count": 12})
        missing = set(dto["fields"]).difference(*samples)
        if missing:
            raise ValueError(f"{name}: fixture missing {sorted(missing)}")
        if dto["schema"]:
            schema = {"$ref": "#/components/schemas/" + dto["schema"]}
            for sample in samples:
                check_fixture(sample, schema, manifest["schemas"], used, name)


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
            "parameters": wire_shape(operations.get("parameters", []) + operation.get("parameters", [])),
            "request": wire_shape(operation.get("requestBody")),
            "responses": wire_shape(operation["responses"]),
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
        schemas = spec["components"]["schemas"]
        if name not in EXPLICIT_DTO_FIELDS:
            for field, swift in zip(field_names, raw_fields.values()):
                # The custom response decoder exposes the CSV string as tokens.
                if (name, field) == ("SmartPlaylist", "sorts"):
                    swift = "String?"
                check_swift_type(schemas, f"{schema_name}.{field}", swift,
                                 schemas[schema_name]["properties"][field], field in required)
        dtos[name] = {
            "schema": schema_name,
            "encoding": encoding,
            "fields": sorted(field_names),
            "server_required": sorted(set(field_names) & required),
        }

    return {
        "manifest_version": 2,
        "openapi": spec.get("openapi"),
        "spec_version": spec.get("info", {}).get("version"),
        "source": "mariner/openapi/spec.json",
        "endpoints": endpoints,
        "dtos": dtos,
        "schemas": schema_closure(spec, endpoints, dtos),
    }


def pinned_spec(manifest):
    paths = {}
    for entry in manifest["endpoints"]:
        paths.setdefault(entry["path"], {})[entry["method"].lower()] = {
            "operationId": entry["operation_id"],
            "parameters": entry["parameters"],
            "requestBody": entry["request"],
            "responses": entry["responses"],
        }
    return {
        "openapi": manifest["openapi"],
        "info": {"version": manifest["spec_version"]},
        "paths": paths,
        "components": {"schemas": manifest["schemas"]},
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    source_group = parser.add_mutually_exclusive_group()
    source_group.add_argument(
        "--spec",
        type=Path,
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
    source_group.add_argument("--pinned", action="store_true", help="check the offline pin and fixtures")
    args = parser.parse_args()
    if args.pinned:
        spec = pinned_spec(json.loads(args.manifest.read_text()))
        args.check = True
        source = "offline pin"
    else:
        if args.spec is None and "MARINER_OPENAPI_SPEC" in os.environ:
            args.spec = Path(os.environ["MARINER_OPENAPI_SPEC"])
        if args.spec is None or not args.spec.is_file():
            parser.error(f"server spec not found: {args.spec}; pass --spec PATH or set MARINER_OPENAPI_SPEC")
        raw = args.spec.read_bytes()
        source = f"{args.spec} sha256={hashlib.sha256(raw).hexdigest()}"
        print(f"Checking {source}", flush=True)
        spec = json.loads(raw)
    manifest = build_manifest(spec)
    check_fixtures(manifest)
    rendered = json.dumps(manifest, indent=2, ensure_ascii=False) + "\n"
    if args.check:
        if not args.manifest.is_file():
            print(f"ERROR: manifest missing: {args.manifest}", file=sys.stderr)
            return 1
        existing = args.manifest.read_text(encoding="utf-8")
        if existing != rendered:
            diff = difflib.unified_diff(existing.splitlines(), rendered.splitlines(),
                                        fromfile="pin", tofile=source, n=6)
            for line in diff:
                print(line, file=sys.stderr)
            print(
                "ERROR: contract drift; review before refreshing with "
                "python3 scripts/contracts/refresh_openapi_manifest.py --spec PATH",
                file=sys.stderr,
            )
            return 1
        print(
            f"OK - contract manifest matches {source} "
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
    try:
        raise SystemExit(main())
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        sys.exit(f"ERROR: invalid OpenAPI contract: {error}")
