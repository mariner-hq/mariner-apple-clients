#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

TESTS="Packages/MarinerKit/Tests/MarinerKitTests"
require_file Packages/MarinerKit/Package.swift
[ -d "$TESTS" ] || fail "missing test target directory $TESTS"
unallowed_skip_markers() {
  grep_filter -rnE '\.disabled\(|\.skip\b|XCTSkip|\.only\b' "$1" --include='*.swift' \
    | grep_filter -vE '\.skip\(by:'
}

scan_test_batch() {
  local mode="$1"
  shift
  local result=""
  result="$(awk -v mode="$mode" '
    BEGIN {
      count = ARGC - 1
      for (i = 1; i <= count; i++) paths[i] = ARGV[i]
      for (i = 0; i < ARGC; i++) ARGV[i] = ""
      ARGC = 1
      message = ""
      for (i = 1; i <= count; i++) {
        path = paths[i]
        has_suite_or_test = 0
        has_test = 0
        has_import_testing = 0
        has_xctest = 0
        has_xcui = 0
        rc = 0
        while ((rc = (getline line < path)) > 0) {
          if (line ~ /@Suite|@Test/) has_suite_or_test = 1
          if (line ~ /@Test/) has_test = 1
          if (line ~ /^import Testing/) has_import_testing = 1
          if (line ~ /^import XCTest/) has_xctest = 1
          if (line ~ /XCUIApplication/) has_xcui = 1
        }
        close(path)
        if (rc < 0) {
          message = "could not read test file: " path
          break
        }
        if (mode == "kit") {
          if (has_suite_or_test && !has_import_testing) {
            message = path " must use Swift Testing (import Testing)"
            break
          }
          if (has_xctest) {
            message = path " must not use XCTest unless an ADR allows it"
            break
          }
        } else if (mode == "app" || mode == "mac") {
          if (!has_test) {
            message = path " must contain Swift Testing @Test"
            break
          }
          if (!has_import_testing) {
            message = path " must use Swift Testing (import Testing)"
            break
          }
          if (has_xctest) {
            message = path " must not use XCTest unless an ADR allows it"
            break
          }
        } else if (mode == "ui") {
          if (has_xctest && !has_xcui) {
            message = path ": XCTest is only for application UI automation"
            break
          }
        }
      }
      if (message != "") print message
    }
  ' "$@")" || fail "could not scan test files"
  if [ -n "$result" ]; then
    fail "$result"
  fi
}

scan_test_files() {
  local mode="$1"
  shift
  local -a batch=()
  local chars=0
  local file
  for file in "$@"; do
    batch+=("$file")
    chars=$((chars + ${#file} + 1))
    if [ "${#batch[@]}" -ge "$GUARD_BATCH_FILES" ] || [ "$chars" -ge "$GUARD_BATCH_BYTES" ]; then
      scan_test_batch "$mode" "${batch[@]}"
      batch=()
      chars=0
    fi
  done
  if [ "${#batch[@]}" -gt 0 ]; then
    scan_test_batch "$mode" "${batch[@]}"
  fi
}

grep -q '\.testTarget(' Packages/MarinerKit/Package.swift || fail "Package.swift must declare the test target"
grep -q 'name: "MarinerKitTests"' Packages/MarinerKit/Package.swift || fail "MarinerKitTests target missing"

kit_files=()
while IFS= read -r file; do
  [ -n "$file" ] || continue
  kit_files+=("$file")
done < <(find "$TESTS" -name '*.swift' | sort)
count="${#kit_files[@]}"
[ "$count" -gt 0 ] || fail "no test files found"
scan_test_files kit "${kit_files[@]}"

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
app_files=()
while IFS= read -r file; do
  [ -n "$file" ] || continue
  app_files+=("$file")
done < <(find "$APP_TESTS" -name '*.swift' | sort)
app_count="${#app_files[@]}"
[ "$app_count" -gt 0 ] || fail "no app test files found"
scan_test_files app "${app_files[@]}"
app_skipped="$(unallowed_skip_markers "$APP_TESTS")"
[ -z "$app_skipped" ] || fail "disabled/skipped/focused app tests are not allowed: $app_skipped"

MAC_TESTS="MarinerMacTests"
[ -d "$MAC_TESTS" ] || fail "missing macOS app test target directory $MAC_TESTS"
grep -q '^  MarinerMacTests:' project.yml || fail "project.yml must declare MarinerMacTests target"
grep -Fq 'TEST_HOST: "$(BUILT_PRODUCTS_DIR)/MarinerMac.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/MarinerMac"' project.yml \
  || fail "MarinerMacTests must be hosted by MarinerMac.app"
mac_files=()
while IFS= read -r file; do
  [ -n "$file" ] || continue
  mac_files+=("$file")
done < <(find "$MAC_TESTS" -name '*.swift' | sort)
mac_count="${#mac_files[@]}"
[ "$mac_count" -gt 0 ] || fail "no macOS app test files found"
scan_test_files mac "${mac_files[@]}"
mac_skipped="$(unallowed_skip_markers "$MAC_TESTS")"
[ -z "$mac_skipped" ] || fail "disabled/skipped/focused macOS app tests are not allowed: $mac_skipped"

grep -q '^  MarinerUITests:' project.yml || fail "missing MarinerUITests"
grep -q 'type: bundle.ui-testing' project.yml || fail "missing XCUITest target"
require_file scripts/verify/ui_fixture.py
grep -rq 'performAccessibilityAudit' MarinerUITests --include='*.swift' || fail "missing accessibility audit"
ui_files=()
while IFS= read -r file; do
  [ -n "$file" ] || continue
  ui_files+=("$file")
done < <(find MarinerUITests -name '*.swift')
if [ "${#ui_files[@]}" -gt 0 ]; then
  scan_test_files ui "${ui_files[@]}"
fi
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
