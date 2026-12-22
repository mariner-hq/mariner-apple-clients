#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

TESTS="Packages/MarinerKit/Tests/MarinerKitTests"
require_file Packages/MarinerKit/Package.swift
[ -d "$TESTS" ] || fail "missing test target directory $TESTS"
unallowed_skip_markers() {
  grep -rnE '\.disabled\(|\.skip\b|XCTSkip|\.only\b' "$1" --include='*.swift' \
    | grep -vE '\.skip\(by:' || true
}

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

skipped="$(unallowed_skip_markers "$TESTS")"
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
app_skipped="$(unallowed_skip_markers "$APP_TESTS")"
[ -z "$app_skipped" ] || fail "disabled/skipped/focused app tests are not allowed: $app_skipped"

MAC_TESTS="MarinerMacTests"
[ -d "$MAC_TESTS" ] || fail "missing macOS app test target directory $MAC_TESTS"
grep -q '^  MarinerMacTests:' project.yml || fail "project.yml must declare MarinerMacTests target"
grep -Fq 'TEST_HOST: "$(BUILT_PRODUCTS_DIR)/MarinerMac.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/MarinerMac"' project.yml \
  || fail "MarinerMacTests must be hosted by MarinerMac.app"
mac_count=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  mac_count=$((mac_count + 1))
  grep -q '@Test' "$file" || fail "$file must contain Swift Testing @Test"
  grep -q '^import Testing' "$file" || fail "$file must use Swift Testing (import Testing)"
  if grep -q '^import XCTest' "$file"; then
    fail "$file must not use XCTest unless an ADR allows it"
  fi
done < <(find "$MAC_TESTS" -name '*.swift' | sort)
[ "$mac_count" -gt 0 ] || fail "no macOS app test files found"
mac_skipped="$(unallowed_skip_markers "$MAC_TESTS")"
[ -z "$mac_skipped" ] || fail "disabled/skipped/focused macOS app tests are not allowed: $mac_skipped"

grep -q '^  MarinerUITests:' project.yml || fail "missing MarinerUITests"
grep -q 'type: bundle.ui-testing' project.yml || fail "missing XCUITest target"
require_file scripts/verify/ui_fixture.py
grep -rq 'performAccessibilityAudit' MarinerUITests --include='*.swift' || fail "missing accessibility audit"
while IFS= read -r file; do
  if grep -q 'import XCTest' "$file"; then
    grep -q 'XCUIApplication' "$file" || fail "$file: XCTest is only for application UI automation"
  fi
done < <(find MarinerUITests -name '*.swift')
ui_skipped="$(unallowed_skip_markers MarinerUITests)"
[ -z "$ui_skipped" ] || fail "disabled/skipped/focused UI tests are not allowed: $ui_skipped"

require_file_script() {
  [ -e "$1" ] || fail "missing $1"
  [ -x "$1" ] || fail "$1 must be executable"
}
require_file_script scripts/verify/coverage.sh
require_file scripts/verify/test_coverage_harness.py
grep -q 'coverage' scripts/verify.sh || fail "verify.sh must wire the coverage gate"
grep -q 'MARINER_MIN_LINE_COVERAGE:-90' scripts/verify/coverage.sh || fail "coverage gate must enforce the 90% minimum"
grep -Fq '90 <= Decimal(sys.argv[1]) <= 100' scripts/verify/coverage.sh || fail "coverage floor cannot be lowered below 90%"
grep -Fq 'covered_lines * Decimal(100) < minimum * total_lines' scripts/verify/coverage.sh || fail "coverage gate must compare raw line counts against the threshold"
grep -Fq -- "-ignore-filename-regex='Tests/|\.build/'" scripts/verify/coverage.sh || fail "coverage denominator must stay unchanged"
grep -Fq 'test_coverage_harness.py' scripts/verify/guards.sh || fail "guards must run coverage gate regression tests"
require_file_script scripts/verify/macos-build.sh
require_file_script scripts/verify/macos-test.sh
grep -q 'macos-build' scripts/verify.sh || fail "verify.sh must wire the macos-build gate"
grep -q 'macos-test' scripts/verify.sh || fail "verify.sh must wire the macos-test gate"

ok "test suite structure and coverage intact ($count kit test files, $app_count app test files, $mac_count macOS test files)"
