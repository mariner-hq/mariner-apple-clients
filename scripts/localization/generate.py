#!/usr/bin/env python3
"""Generate typed AppStrings Swift catalogues from Localization/catalog.json.

Usage:
  python3 scripts/localization/generate.py          # write generated files
  python3 scripts/localization/generate.py --check  # fail if files are stale

The JSON source is the single source of truth; every generated file is
compile-checked by the AppStrings type and placeholder parity is tested in
LocaleTests.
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


def render_locale(locale: dict) -> str:
    root = render_call("AppStrings", locale["values"], 1)
    lines = [
        "import Foundation",
        "",
        "extension AppStrings {",
        f"    public static let {locale['symbol']} = {root[0]}",
        *root[1:],
        "}",
    ]
    return "\n".join(lines) + "\n"


def load_catalog() -> dict:
    return json.loads(CATALOG.read_text(encoding="utf-8"))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    catalog = load_catalog()
    stale: list[str] = []
    for locale in catalog["locales"]:
        expected = render_locale(locale)
        target = LOCALIZATION_DIR / locale["file"]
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
        print("OK - localization catalogues match catalog.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
