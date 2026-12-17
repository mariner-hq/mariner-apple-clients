#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file Packages/MarinerKit/Package.swift
require_file project.yml

grep -q 'name: "MarinerKit"' Packages/MarinerKit/Package.swift || fail "MarinerKit package missing"
grep -q '\.library(name: "MarinerKit", targets: \["MarinerKit"\])' Packages/MarinerKit/Package.swift || fail "MarinerKit library product missing"
grep -qE '^  MarinerKit:' project.yml || fail "project.yml must declare the local MarinerKit package"
grep -q 'path: Packages/MarinerKit' project.yml || fail "MarinerKit package must be a local path package"
grep -q 'product: MarinerKit' project.yml || fail "the app target must depend on MarinerKit"

hits="$(swift_grep '^(import|@_exported import) (UIKit|AppKit)' Packages/MarinerKit/Sources || true)"
[ -z "$hits" ] || fail "MarinerKit must stay platform-neutral (UIKit/AppKit import): $hits"

if ! grep -rq 'import MarinerKit' Mariner --include='*.swift'; then
  fail "the iOS app must consume MarinerKit"
fi

ok "shared core and per-platform app boundary intact"
