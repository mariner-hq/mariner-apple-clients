---
id: 006
title: "Code organisation and Swift safety"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-006.sh
---

# ADR-006: Code organisation and Swift safety

## Rule

1. **Feature folders.** App code lives under `Mariner/Features/<Feature>/`
   (Auth, Home, Account, Shared), with app-wide chrome in `Mariner/Design/`.
   Shared logic belongs in `Packages/MarinerKit/Sources/MarinerKit/<Area>/`
   (API, Models, Session, Design, and future areas). A feature growing more
   than a handful of files splits into `components/`, `hooks/` (or stores),
   `lib/` and `__Tests__`-equivalent test files.
2. **Views coordinate; stores own state.** SwiftUI views render props/state;
   `@Observable @MainActor` stores (`HomeStore`, `SessionStore`) own async state.
   Pure derivations live on models/helpers and are computed, not synchronized
   with effects. No singleton data stores.
3. **Naming.** Swift type/file names are PascalCase matching their primary
   type (`HomeView.swift`, `MarinerClient.swift`); extension/helper files are
   same-prefix. Never name a module or file `Utils`, `Helpers`, or `Common`.
4. **Swift safety.** No `try!`, `as!`, force unwraps (`!`), `fatalError(`,
   `unsafeBitCast`, or `print(` in production code (tests are exempt for test
   assertions). Use typed throws/catching, `#require` in tests, and structured
   errors. No `AnyView` erasure unless an API forces it; prefer concrete
   generics.
5. **Small modules.** Production Swift files stay under ~800 lines; files
   approaching that budget split along responsibility boundaries before
   growing. Preview code stays minimal and never becomes production data.
6. **Design without duplication.** Share primitives through
   `Mariner/Design/MarinerComponents.swift` or `Features/Shared`; don't fork a
   button/field per screen. New shared abstractions must earn their existence
   (two real consumers).

## Enforcement

- `scripts/adr/guards/adr-006.sh` -- checks PascalCase source filenames,
  forbids banned helper names, unsafe calls and force unwraps, and enforces
  the 800-line file budget with an allowlist for intentional exceptions.

## Consequences

- Navigation between features stays obvious; moving code into `MarinerKit`
  later is a file move, not a rewrite.
- Force-unwrap and `print` regressions fail CI before review.
