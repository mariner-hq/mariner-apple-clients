#!/usr/bin/env python3
"""Generate typed AppStrings Swift catalogues from Localization/catalog.json.

Usage:
  python3 scripts/localization/generate.py          # write generated files
  python3 scripts/localization/generate.py --check  # fail if files are stale

The JSON source is the single source of truth. The generator writes the six
locale catalogues plus the AppStrings type declaration and its nested section
types, so stored-property and memberwise-initializer order can never drift from
the catalogues. Placeholder parity is tested in LocaleTests.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "Packages/MarinerKit/Localization/catalog.json"
LOCALIZATION_DIR = ROOT / "Packages/MarinerKit/Sources/MarinerKit/Localization"

TOKEN_RE = re.compile(r'"(?:\\.|[^"\\])*"|[A-Za-z_][A-Za-z0-9_]*|[():,]')


class Parser:
    def __init__(self, text: str) -> None:
        self.tokens = TOKEN_RE.findall(text)
        self.pos = 0

    def peek(self) -> str | None:
        return self.tokens[self.pos] if self.pos < len(self.tokens) else None

    def take(self, expected: str | None = None) -> str:
        token = self.peek()
        if token is None or (expected is not None and token != expected):
            raise ValueError(f"expected {expected!r}, got {token!r}")
        self.pos += 1
        return token

    def value(self):
        token = self.peek()
        if token is None:
            raise ValueError("unexpected end of input")
        if token.startswith('"'):
            self.take()
            return json.loads(token)
        type_name = self.take()
        self.take("(")
        fields: list[list[object]] = []
        if self.peek() != ")":
            while True:
                key = self.take()
                self.take(":")
                fields.append([key, self.value()])
                if self.peek() == ",":
                    self.take(",")
                    if self.peek() == ")":
                        break
                    continue
                break
        self.take(")")
        return {"type": type_name, "fields": fields}


def swift_string(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def render_call(type_name: str, fields: list, depth: int) -> list[str]:
    pad = "    " * depth
    inner = "    " * (depth + 1)
    lines = [f"{type_name}("]
    for index, (key, value) in enumerate(fields):
        comma = "," if index < len(fields) - 1 else ""
        if isinstance(value, str):
            lines.append(f"{inner}{key}: {swift_string(value)}{comma}")
        else:
            nested = render_call(value["type"], value["fields"], depth + 1)
            lines.append(f"{inner}{key}: {nested[0]}")
            lines.extend(nested[1:])
            if comma:
                lines[-1] += comma
    lines.append(f"{pad})")
    return lines


def render_section_constant(symbol: str, section: str, value: dict) -> list[str]:
    lines = [f"    static let {symbol}{value['type']} = {value['type']}("]
    fields = value["fields"]
    for index, (key, field_value) in enumerate(fields):
        comma = "," if index < len(fields) - 1 else ""
        if not isinstance(field_value, str):
            raise ValueError(f"nested field {section}.{key} is not a string")
        lines.append(f"        {key}: {swift_string(field_value)}{comma}")
    lines.append("    )")
    return lines


def split_locale_sections(values: list) -> tuple[list, list]:
    total = sum(len(value["fields"]) for _, value in values)
    first: list = []
    second: list = []
    running = 0
    for entry in values:
        weight = len(entry[1]["fields"])
        if not first or running < total / 2:
            first.append(entry)
            running += weight
        else:
            second.append(entry)
    if not second and len(values) > 1:
        second.append(first.pop())
    return first, second


def render_locales(locale: dict) -> dict[str, str]:
    symbol = locale["symbol"]
    values = locale["values"]
    first, second = split_locale_sections(values)
    root_lines = [
        "import Foundation",
        "",
        "extension AppStrings {",
        f"    public static let {symbol} = AppStrings(",
    ]
    for index, (name, value) in enumerate(values):
        comma = "," if index < len(values) - 1 else ""
        root_lines.append(f"        {name}: {symbol}{value['type']}{comma}")
    root_lines.extend(["    )", "}"])
    main = "\n".join(root_lines) + "\n"

    def render_parts(entries: list) -> str:
        lines = [
            GENERATED_HEADER.rstrip("\n"),
            "",
            "import Foundation",
            "",
            "extension AppStrings {",
        ]
        for index, (name, value) in enumerate(entries):
            if index > 0:
                lines.append("")
            lines.extend(render_section_constant(symbol, name, value))
        lines.append("}")
        return "\n".join(lines) + "\n"

    first_file = locale["file"].replace(".swift", "Sections.swift")
    second_file = locale["file"].replace(".swift", "SectionsMore.swift")
    outputs = {locale["file"]: main}
    if first:
        outputs[first_file] = render_parts(first)
    if second:
        outputs[second_file] = render_parts(second)
    return outputs


def load_catalog() -> dict:
    return json.loads(CATALOG.read_text(encoding="utf-8"))



# Nested section types are split by responsibility so every generated file
# stays well under the ADR-006 module-size budget.
TYPE_FILES: tuple[tuple[str, tuple[str, ...]], ...] = (
    (
        "AppStringsSectionsCore.swift",
        (
            "common", "tabs", "libraryTypes", "login", "home", "libraries",
            "browse", "detail",
        ),
    ),
    (
        "AppStringsSectionsDiscovery.swift",
        (
            "more", "search", "genres", "people", "person", "favorites",
            "collections", "activity", "tour", "smartPlaylists", "party",
            "itemActions",
        ),
    ),
    (
        "AppStringsSectionsPlayback.swift",
        (
            "downloads", "preferences", "meta", "account", "player", "errors",
            "activityEvents", "subtitles",
        ),
    ),
)

GENERATED_HEADER = "// Generated by scripts/localization/generate.py from catalog.json. Do not edit.\n"


def section_map(locale: dict) -> dict:
    return {name: value for name, value in locale["values"] if isinstance(value, dict)}


def render_sections(sections: list[tuple[str, dict]], names: tuple[str, ...]) -> str:
    lines = [
        GENERATED_HEADER.rstrip("\n"),
        "",
        "import Foundation",
        "",
        "// Nested catalogue types; titles and helpers live in their feature files.",
        "extension AppStrings {",
    ]
    for name in names:
        section = sections[name]
        lines.append(f"    public struct {section['type']}: Sendable {{")
        for field, _ in section["fields"]:
            lines.append(f"        public let {field}: String")
        lines.append("    }")
        lines.append("")
    lines.pop()
    lines.append("}")
    return "\n".join(lines) + "\n"


def render_root_types(locale: dict) -> str:
    lines = [
        GENERATED_HEADER.rstrip("\n"),
        "",
        "import Foundation",
        "",
        "/// Complete interface string catalogue. Every shipped locale is typed by this",
        "/// shape so a missing string fails to compile instead of falling back silently.",
        "public struct AppStrings: Sendable {",
    ]
    for name, value in locale["values"]:
        lines.append(f"    public let {name}: {value['type']}")
    lines.append("}")
    return "\n".join(lines) + "\n"


def generated_type_files(catalog: dict) -> dict[str, str]:
    locale = catalog["locales"][0]
    sections = section_map(locale)
    assigned = [name for _, names in TYPE_FILES for name in names]
    missing = sorted(set(sections) - set(assigned))
    unknown = sorted(set(assigned) - set(sections))
    duplicated = sorted({name for name in assigned if assigned.count(name) > 1})
    if missing or unknown or duplicated:
        raise ValueError(
            f"TYPE_FILES must cover each catalog section exactly once: "
            f"missing={missing} unknown={unknown} duplicated={duplicated}"
        )
    outputs = {"Packages/MarinerKit/Sources/MarinerKit/Localization/AppStrings.swift": render_root_types(locale)}
    for filename, names in TYPE_FILES:
        outputs[f"Packages/MarinerKit/Sources/MarinerKit/Localization/{filename}"] = render_sections(sections, names)
    return outputs

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    catalog = load_catalog()
    stale: list[str] = []
    outputs: dict[Path, str] = {}
    for locale in catalog["locales"]:
        for filename, content in render_locales(locale).items():
            outputs[LOCALIZATION_DIR / filename] = content
    for relative, content in generated_type_files(catalog).items():
        outputs[ROOT / relative] = content
    for target, expected in outputs.items():
        if args.check:
            if not target.exists() or target.read_text(encoding="utf-8") != expected:
                stale.append(str(target.relative_to(ROOT)))
        else:
            target.write_text(expected, encoding="utf-8")
            print(f"wrote {target.relative_to(ROOT)}")
    if args.check:
        if stale:
            print("Stale generated localization files; run scripts/localization/generate.py:", file=sys.stderr)
            for path in stale:
                print(f"  {path}", file=sys.stderr)
            return 1
        print("OK - localization catalogues and AppStrings types match catalog.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
