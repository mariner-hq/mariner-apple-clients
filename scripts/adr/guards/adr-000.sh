#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file project.yml
require_file Mariner.xcodeproj/project.pbxproj
require_file Packages/MarinerKit/Package.swift

grep -qE 'SWIFT_VERSION: "?6\.0"?' project.yml || fail "project.yml must set SWIFT_VERSION 6.0"
grep -qE 'SWIFT_STRICT_CONCURRENCY: complete' project.yml || fail "project.yml must enable SWIFT_STRICT_CONCURRENCY complete"
grep -qE 'iOS: "18\.0"' project.yml || fail "project.yml must declare the iOS 18 deployment target"
grep -qE 'macOS: "15\.0"' project.yml || fail "project.yml must declare the macOS 15 deployment target"
grep -q 'MACOSX_DEPLOYMENT_TARGET = 15.0;' Mariner.xcodeproj/project.pbxproj || fail "MarinerMac must build for macOS 15"

grep -q '^// swift-tools-version: 6.0' Packages/MarinerKit/Package.swift || fail "Package.swift must use swift-tools-version 6.0"
grep -q '\.swiftLanguageMode(\.v6)' Packages/MarinerKit/Package.swift || fail "mariner-kit targets must use Swift 6 language mode"
grep -q '\.iOS(\.v18)' Packages/MarinerKit/Package.swift || fail "MarinerKit must support iOS 18"
grep -q '\.macOS(\.v15)' Packages/MarinerKit/Package.swift || fail "MarinerKit must support macOS 15"
grep -q '\.tvOS(\.v18)' Packages/MarinerKit/Package.swift || fail "MarinerKit must support tvOS 18"

if git ls-files | grep -q 'xcuserdata'; then
  fail "xcuserdata must not be committed"
fi
grep -q 'xcuserdata' .gitignore || fail ".gitignore must ignore xcuserdata"
grep -q 'DerivedData' .gitignore || fail ".gitignore must ignore DerivedData"
grep -q 'CODE_SIGN_IDENTITY=-' scripts/verify/ui_fixture.py || fail "UI fixture requires ad hoc simulator signing"

ok "toolchain and project generation settings intact"
