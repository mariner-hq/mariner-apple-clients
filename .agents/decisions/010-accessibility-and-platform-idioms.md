---
id: 010
title: "Accessibility and native platform idioms"
status: policy
area: ui
date: 2026-12-17
enforced_by: []
---

# ADR-010: Accessibility and native platform idioms

## Rule

1. **Navigate natively per platform.** iOS uses the tab/stack shell and touch
   gestures; macOS uses menus, windows and keyboard; tvOS uses the focus engine
   and remote navigation. Never force a touch layout onto tvOS or a TV grid
   onto a phone.
2. **Accessible by default.** Every interactive control has an accessible label
   that names its item when ambiguous; touch targets are at least 44×44 pt;
   text uses Dynamic Type styles and wraps instead of truncating essential
   information; colour is never the only status cue (progress, active, error
   carry text/icon/shape too).
3. **Motion is calm and optional.** Honor `accessibilityReduceMotion` and
   `prefers-reduced-motion`; animations are short ease-out transitions, no
   springs or autoplaying carousels. Hover/pointer affordances never gate
   essential actions.
4. **Honest states.** Loading uses stable skeletons/progress; errors are plain
   sentences with one next step; empty states explain what to do next; never
   show a control that only pretends to work. No fabricated content or
   placeholder identities.
5. **Dark-first, art-forward.** The default palette is dark; artwork fills
   cards; text over imagery sits on a scrim. Light theme and server-driven
   palettes are additive later, not a fork of components.
6. **Privacy by default.** Never log tokens, passwords or full private URLs;
   never request a permission without an in-context explanation.

## Enforcement

Policy -- reviewed in code review and manual smoke checks; the parts that can
be enforced statically (palette tokens, banned calls, networking boundary) are
covered by ADRs 002, 005 and 006.

## Consequences

- Every screen is usable with VoiceOver, large text, reduced motion and
  keyboard/remote focus without a separate accessibility mode.
- Platform-native idioms mean more than one shell, but shared components keep
  the product feeling like one Mariner.
