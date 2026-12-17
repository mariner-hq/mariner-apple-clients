---
id: 000
title: "Toolchain and project generation"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-000.sh
---

# ADR-000: Toolchain and project generation

## Rule

1. **Swift 6, strict concurrency.** All targets compile in Swift 6 language
   mode with complete strict concurrency. Concurrency isolation is part of the
   design, not a warning to silence.
2. **Xcode 27+, iOS 18+ minimum.** The shared package supports iOS 18, macOS 15
   and tvOS 18 so later platform targets reuse it without lowering the bar.
   No nightly or experimental compiler features without an ADR.
3. **`project.yml` is the source of truth.** `Mariner.xcodeproj` is generated
   by XcodeGen and committed for convenience; never hand-edit `project.pbxproj`.
   After changing `project.yml`, run `xcodegen generate` and commit the result.
   `scripts/verify/project-drift.sh` fails when the two disagree.
4. **No user-specific state in the project.** Signing teams, provisioning
   profiles and `xcuserdata/` stay out of git; simulator builds use
   `CODE_SIGNING_ALLOWED=NO` in verification except `ui-test`. That gate
   uses simulator-only ad hoc signing (`CODE_SIGN_IDENTITY=-`) for the
   application identifier needed by real Keychain persistence across launches.
5. **Toolchain discovery.** Commands run with the active Xcode developer
   directory. Scripts fall back to `/Applications/Xcode.app/Contents/Developer`
   when `xcode-select` still points at CommandLineTools, because Swift Testing
   and `xcodebuild` require Xcode's toolchain.

## Enforcement

- `scripts/adr/guards/adr-000.sh` -- checks Swift 6 settings in `project.yml`
  and `Package.swift`, platform floor, and that the project is generated.
- `scripts/verify/project-drift.sh` -- regenerates the project and fails on drift.

## Consequences

- Every clone builds with the same project settings; resolving merge conflicts
  in `project.pbxproj` means regenerating from `project.yml`.
- Contributors need `xcodegen` (`brew install xcodegen`) when touching project
  structure; app-only source edits still regenerate project files automatically
  because targets point at folders.
