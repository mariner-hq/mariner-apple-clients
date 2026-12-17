#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

if grep -qE '\.package\s*\(\s*(url:|name:[^)]*url:)' Packages/MarinerKit/Package.swift; then
  fail "third-party Swift packages require a new ADR and an allowlist update"
fi
if grep -qE "url:[[:space:]]*[\"']?https?://" project.yml; then
  fail "project.yml must not declare remote packages"
fi
if grep -q 'suppress-warnings' project.yml; then
  fail "build warnings must be fixed, never suppressed"
fi
if [ -f Packages/MarinerKit/Package.resolved ] && grep -q '"location"' Packages/MarinerKit/Package.resolved; then
  fail "Package.resolved contains external dependencies; update ADR-007 first"
fi

ok "dependency policy intact"
