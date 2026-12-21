#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

for resources in Mariner/Resources MarinerMac/Resources; do
  privacy="$resources/PrivacyInfo.xcprivacy"
  require_file "$privacy"
  grep -q 'NSPrivacyTracking' "$privacy" || fail "$privacy must declare tracking status"
  grep -q 'CA92.1' "$privacy" || fail "$privacy must declare UserDefaults reason CA92.1"
  grep -q 'NSPrivacyAccessedAPICategoryUserDefaults' "$privacy" || fail "$privacy must declare UserDefaults API category"

  for locale in en fr de ar es pt; do
    file="$resources/${locale}.lproj/InfoPlist.strings"
    require_file "$file"
    grep -q 'NSLocalNetworkUsageDescription' "$file" || fail "$file must localize NSLocalNetworkUsageDescription"
  done
done

require_file scripts/verify/release-build.sh
[ -x scripts/verify/release-build.sh ] || fail "release-build gate must be executable"
grep -q 'release-build' scripts/verify.sh || fail "verify.sh must wire the release-build gate"
grep -q 'release-build' scripts/adr/guards/adr-008.sh || fail "ADR-008 guard must register release-build"
grep -q 'ios-test' scripts/verify.sh || fail "verify.sh must wire the ios-test gate"
require_file .github/workflows/verify.yml
grep -q 'scripts/verify.sh --all' .github/workflows/verify.yml || fail "CI must run verify.sh --all"
require_file scripts/release/release.py
require_file scripts/release/test_release.py
require_file docs/release.md
grep -Fq 'python3 scripts/release/release.py unsigned' .github/workflows/verify.yml || fail "CI must validate an unsigned archive"
grep -Fq 'contents: read' .github/workflows/verify.yml || fail "CI must request read-only contents access"

ok "release privacy, localization and build gate contract intact"
