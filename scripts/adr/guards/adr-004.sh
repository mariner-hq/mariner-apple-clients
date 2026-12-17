#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

TESTS="Packages/MarinerKit/Tests/MarinerKitTests"
require_file Packages/MarinerKit/Package.swift
[ -d "$TESTS" ] || fail "missing test target directory $TESTS"
grep -q '\.testTarget(' Packages/MarinerKit/Package.swift || fail "Package.swift must declare the test target"
grep -q 'name: "MarinerKitTests"' Packages/MarinerKit/Package.swift || fail "MarinerKitTests target missing"

count=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  count=$((count + 1))
  if grep -qE '@Suite|@Test' "$file"; then
    grep -q '^import Testing' "$file" || fail "$file must use Swift Testing (import Testing)"
  fi
  if grep -q '^import XCTest' "$file"; then
    fail "$file must not use XCTest unless an ADR allows it"
  fi
done < <(find "$TESTS" -name '*.swift' | sort)
[ "$count" -gt 0 ] || fail "no test files found"

skipped="$(grep -rnE '\.disabled\(|\.skip\b|XCTSkip|\.only\b' "$TESTS" --include='*.swift' || true)"
[ -z "$skipped" ] || fail "disabled/skipped/focused tests are not allowed: $skipped"

for symbol in MarinerClient HomeResponse MediaItem SessionStore MarinerPalette; do
  if ! grep -rq "$symbol" "$TESTS" --include='*.swift'; then
    fail "no test exercises $symbol"
  fi
done

ok "test suite structure and coverage intact ($count test files)"
