---
id: 007
title: "Dependencies require justification"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-007.sh
---

# ADR-007: Dependencies require justification

## Rule

1. **Apple frameworks first.** Use Swift standard library, Foundation,
   SwiftUI, Observation, Security, AVFoundation and other system frameworks.
   The app currently has zero third-party dependencies by design.
2. **No new dependency without an ADR.** Adding a third-party Swift package or
   binary requires a new ADR explaining the capability gap, license, security
   and maintenance cost, plus updating this guard's allowlist.
3. **Local package is not third-party.** `Packages/MarinerKit` is a local path
   package; `project.yml` must not declare remote package URLs.
4. **SDK hygiene.** No vendored binaries, no unchecked `unsafeFlags`, no
   `-suppress-warnings` in build settings. Package resolution artifacts stay
   reviewable (`Package.resolved` is committed when external dependencies
   exist).

## Enforcement

- `scripts/adr/guards/adr-007.sh` -- fails on remote `.package(url:...)`
  entries in `Package.swift` or `project.yml` and on suppressed warnings.

## Consequences

- Binary size and supply chain stay small; upgrades track Xcode releases.
- Introducing a dependency is a deliberate, documented decision rather than a
  one-line pull request.
