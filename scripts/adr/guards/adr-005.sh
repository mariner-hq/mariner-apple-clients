#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

PALETTE="Packages/MarinerKit/Sources/MarinerKit/Design/MarinerPalette.swift"
PALETTE_TEST="Packages/MarinerKit/Tests/MarinerKitTests/PaletteTests.swift"
require_file "$PALETTE"
require_file "$PALETTE_TEST"
require_file Mariner/Resources/Assets.xcassets/PortLight.imageset/port-light.svg

forbidden='((^|[^A-Za-z0-9_])Color\((hex|red|white|hue|saturation|brightness):|#colorLiteral|UIColor\(|\.white\b|\.black\b)'
literal_hits="$(swift_grep "$forbidden" Mariner MarinerMac Packages/MarinerKit/Sources \
  | grep -v "^${PALETTE}:" || true)"
[ -z "$literal_hits" ] || fail "raw colour literals belong only in MarinerPalette: $literal_hits"

grep -q '@Test' "$PALETTE_TEST" || fail "PaletteTests must contain Swift Testing tests"
grep -q 'MarinerPalette\.accent' "$PALETTE_TEST" || fail "PaletteTests must lock the sea-glass accent"
if ! grep -rq 'Image("PortLight")' Mariner --include='*.swift'; then
  fail "Port Light mark must be used by the app"
fi

MAC_PORTLIGHT="MarinerMac/Resources/Assets.xcassets/PortLight.imageset/port-light.svg"
require_file "$MAC_PORTLIGHT"
cmp -s Mariner/Resources/Assets.xcassets/PortLight.imageset/port-light.svg "$MAC_PORTLIGHT" \
  || fail "macOS Port Light asset must reuse the shipped PortLight image"
if find MarinerMac -name '*.swift' -not -path '*/Tests/*' | grep -q .; then
  if ! grep -rq 'Image("PortLight")' MarinerMac --include='*.swift'; then
    fail "the macOS app must use the shared Port Light mark"
  fi
fi

for token in background surfaceContainer surfaceContainerHigh primaryContainer accent onPrimary textFoam textMuted error warning outlineVariant; do
  grep -Eq "static (let|var) $token" "$PALETTE" || fail "MarinerPalette is missing token: $token"
done

ok "design tokens and palette parity guard intact"
