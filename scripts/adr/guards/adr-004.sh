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

APP_TESTS="MarinerTests"
[ -d "$APP_TESTS" ] || fail "missing app test target directory $APP_TESTS"
grep -q 'MarinerTests:' project.yml || fail "project.yml must declare MarinerTests target"
app_count=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  app_count=$((app_count + 1))
  grep -q '@Test' "$file" || fail "$file must contain Swift Testing @Test"
  grep -q '^import Testing' "$file" || fail "$file must use Swift Testing (import Testing)"
  if grep -q '^import XCTest' "$file"; then
    fail "$file must not use XCTest unless an ADR allows it"
  fi
done < <(find "$APP_TESTS" -name '*.swift' | sort)
[ "$app_count" -gt 0 ] || fail "no app test files found"
app_skipped="$(grep -rnE '\.disabled\(|\.skip\b|XCTSkip|\.only\b' "$APP_TESTS" --include='*.swift' || true)"
[ -z "$app_skipped" ] || fail "disabled/skipped/focused app tests are not allowed: $app_skipped"

grep -q '^  MarinerUITests:' project.yml || fail "missing MarinerUITests"
grep -q 'type: bundle.ui-testing' project.yml || fail "missing XCUITest target"
require_file scripts/verify/ui_fixture.py
grep -rq 'performAccessibilityAudit' MarinerUITests --include='*.swift' || fail "missing accessibility audit"
while IFS= read -r file; do
  if grep -q 'import XCTest' "$file"; then
    grep -q 'XCUIApplication' "$file" || fail "$file: XCTest is only for application UI automation"
  fi
done < <(find MarinerUITests -name '*.swift')
ui_skipped="$(grep -rnE '\.disabled\(|\.skip\b|XCTSkip|\.only\b' MarinerUITests --include='*.swift' || true)"
[ -z "$ui_skipped" ] || fail "disabled/skipped/focused UI tests are not allowed: $ui_skipped"

require_file_script() {
  [ -e "$1" ] || fail "missing $1"
  [ -x "$1" ] || fail "$1 must be executable"
}
require_file_script scripts/verify/coverage.sh
grep -q 'coverage' scripts/verify.sh || fail "verify.sh must wire the coverage gate"
grep -q 'MARINER_MIN_LINE_COVERAGE:-70' scripts/verify/coverage.sh || fail "coverage gate must enforce the 70% minimum"

ok "test suite structure and coverage intact ($count kit test files, $app_count app test files)"
