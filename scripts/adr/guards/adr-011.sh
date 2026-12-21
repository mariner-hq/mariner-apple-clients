#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

TYPOGRAPHY="Packages/MarinerKit/Sources/MarinerKit/Design/MarinerTypography.swift"
require_file "$TYPOGRAPHY"
grep -q 'public static let screenTitle' "$TYPOGRAPHY" || fail "MarinerTypography is missing semantic tokens"

fixed_hits="$(swift_grep '\.system\(size:' Mariner MarinerMac Packages/MarinerKit/Sources || true)"
[ -z "$fixed_hits" ] || fail "fixed font sizes break Dynamic Type; use MarinerTypography: $fixed_hits"

grep -q 'EasyReadingModifier' Mariner/App/MarinerApp.swift || fail "MarinerApp must use EasyReadingModifier"
grep -q 'struct EasyReadingModifier' Mariner/Design/EasyReadingModifier.swift || fail "EasyReadingModifier is missing"
clamp_hits="$(swift_grep '\.dynamicTypeSize\(easyReading' Mariner Packages/MarinerKit/Sources || true)"
[ -z "$clamp_hits" ] || fail "Easy Reading must not clamp Dynamic Type on the root view: $clamp_hits"

grep -q 'accessibilityReduceMotion' Mariner/Design/MarinerComponents.swift \
  || fail "shared button styles must honor accessibilityReduceMotion"

ok "accessible typography, targets and motion guard intact"
