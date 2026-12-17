---
id: 011
title: "Accessible typography, touch targets and motion"
status: accepted
area: ui
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-011.sh
---

# ADR-011: Accessible typography, touch targets and motion

## Rule

1. **Dynamic Type everywhere.** Production Swift uses semantic text styles,
   preferably through `MarinerTypography`, so every label scales with the
   viewer's Dynamic Type setting. Fixed `.font(.system(size: ...))` calls are
   forbidden in production code.
2. **Never clamp system text.** Easy Reading may raise the minimum Dynamic
   Type size through `EasyReadingModifier`; the app must not force a smaller
   size when Easy Reading is off.
3. **44pt targets.** Every interactive control has a hit area of at least
   44x44 pt through layout or a shared button style.
4. **Calm by default.** Animations and transitions respect
   `accessibilityReduceMotion`; press effects, scrolls and overlays skip
   motion when the setting is enabled.
5. **Labels on icon controls.** Icon-only buttons and menus carry a localized
   `accessibilityLabel` naming the action or item.

## Enforcement

- `scripts/adr/guards/adr-011.sh` -- forbids fixed font sizes, requires the
  shared typography tokens and Easy Reading modifier, and requires reduce
  motion handling in shared button styles.

## Consequences

- Easy Reading and system accessibility text sizes both work across every
  screen; new views inherit the shared typographic scale.
- Accessibility regressions at the typography level fail the gates.
