---
id: 005
title: "Design system tokens are the only source of colour"
status: accepted
area: ui
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-005.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/PaletteTests.swift
---

# ADR-005: Design system tokens are the only source of colour

## Rule

1. **Semantic palette in one place.** `MarinerPalette` in
   `Packages/MarinerKit/Sources/MarinerKit/Design/MarinerPalette.swift` mirrors
   the palette subset of the server's `themes/mariner-dark.json`
   (`designs/design-system.md`): background `#131314`, card `#201F21`, raised
   `#2A2A2B`, sea-glass accent `#14B8A6` with dark `onPrimary` `#2A3040`, text
   foam `#F8FAFC`, muted `#94A3B8`, error `#FFB4AB`, warning `#FBBF24`.
2. **Components consume semantic names, never literals.** Views and components
   use `MarinerPalette.*` (and future semantic typography/spacing tokens), not
   `Color(hex:)`, `Color(red:)`, `UIColor(`, `.white`/`.black` literals. The
   dark-first baseline swaps all tokens when server-driven palette boot lands;
   no view branches on a theme id.
3. **The art is the interface; calm by default.** Artwork fills cards edge to
   edge; overlays on photography get a scrim (dark gradient) so text and
   controls stay readable. Missing or failed art shows the Port Light mark on
   a maritime gradient -- never a broken icon or bare box.
4. **Port Light is the identity.** Use the shipped `PortLight` asset (the
   server's `logo.svg`) for the app mark, auth, empty states and placeholder
   art. One accent (sea-glass) per screen; errors/warnings use semantic tokens.
5. **Palette parity is tested.** A Swift Testing palette test locks each
   baseline token to its hex value so an accidental colour change fails before
   review.

## Enforcement

- `scripts/adr/guards/adr-005.sh` -- forbids raw colour literals outside
  `MarinerPalette.swift` and requires the palette parity test.
- `Packages/MarinerKit/Tests/MarinerKitTests/PaletteTests.swift` -- verifies
  the baseline tokens match the server's `mariner-dark` values.

## Consequences

- Server palette boot from `/api/v1/theme/boot.js` paints every feature view
  through `ThemeSnapshot`/`ThemeRuntime` without per-view theme branches.
- New tokens (for example player chrome or scrims) are added to the theme token
  map and `MarinerPalette` with a parity test entry, not sprinkled through views.

## Amendments

- 2026-12-17 -- palette values resolve at runtime from the server-resolved
  `ThemeSnapshot`; the embedded mariner-dark baseline remains in
  `ThemeSnapshot.defaultTokens` and `MarinerPalette` exposes computed tokens.
