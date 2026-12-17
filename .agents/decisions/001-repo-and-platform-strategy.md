---
id: 001
title: "One repository, shared MarinerKit core, per-platform app targets"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-001.sh
---

# ADR-001: One repository, shared MarinerKit core, per-platform app targets

## Rule

1. **One repository and one Xcode project.** iOS, macOS and tvOS apps live in
   this repository and project; there are no per-platform repositories or
   unrelated codebases.
2. **Platform-independent code lives in `Packages/MarinerKit`.** API access,
   DTO models, session/Keychain persistence, design tokens and future
   playback/queue/event logic are shared and compile for iOS, macOS and tvOS.
   `MarinerKit` must not depend on UIKit/AppKit/UIKit-only APIs; platform
   capabilities are injected from app targets.
3. **Per-platform app shells.** Each platform gets its own app target in
   `project.yml` with its own bundle id, Info.plist, entitlements and
   navigation shell (iOS tab bar/touch, tvOS focus engine, macOS menus/windows).
   Shared SwiftUI components may move into a shared package later; navigation
   idioms stay native.
4. **iOS ships first.** New features are built for iOS first; shared logic goes
   into `MarinerKit` so macOS/tvOS are additive targets, not rewrites.
5. **The app depends on `MarinerKit` and never re-implements it.** App views
   and stores consume `MarinerClient`/`SessionStore`/`MarinerPalette`; no
   duplicate networking, auth or token registries in `Mariner/`.

## Enforcement

- `scripts/adr/guards/adr-001.sh` -- checks package platforms/product, app
  target dependency on `MarinerKit`, and MarinerKit's platform-neutral imports.

## Consequences

- Adding macOS or tvOS means adding a target plus a platform shell; auth, API
  calls, models and tokens are reused and tested once.
- Shared logic is testable with `swift test --package-path Packages/MarinerKit`
  without launching a simulator.
