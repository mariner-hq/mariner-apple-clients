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

grep -qE '^  MarinerMac:' project.yml || fail "project.yml must declare the MarinerMac target"
mac_target="$(awk '/^  MarinerMac:/{flag=1; next} flag && /^  [A-Za-z]/{exit} flag' project.yml)"
grep -q 'product: MarinerKit' <<< "$mac_target" || fail "MarinerMac target must depend on MarinerKit"
if find MarinerMac -name '*.swift' -not -path '*/Tests/*' | grep -q .; then
  if ! grep -rq 'import MarinerKit' MarinerMac --include='*.swift'; then
    fail "the macOS app must consume MarinerKit"
  fi
fi

ok "shared core and per-platform app boundary intact"
