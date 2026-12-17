---
id: 013
title: "Feature views coordinate; stores and feature models own async work"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-013.sh
---

# ADR-013: Feature views coordinate; stores and feature models own async work

## Rule

1. **No mutations from views.** SwiftUI views under `Mariner/Features` never
   call mutating `MarinerClient` methods directly. Mutations live in
   `@Observable @MainActor` stores in `MarinerKit/Stores` or in feature models
   such as `PlayerModel` and `PartyLivePlayerModel`.
2. **Views render state.** Views may construct stores/models, call their
   methods and bind inputs; they own only transient presentation state
   (drafts, sheet toggles, focused controls), not server caches or mutation
   flags.
3. **Shared core, thin app.** Cross-platform state and rules live in
   `MarinerKit` so macOS and tvOS reuse them. App-level feature models own
   platform-specific orchestration such as AVPlayer sessions.
4. **Errors are owned.** Stores capture typed errors and auth expiry; views
   render error text and route `authExpired` to `SessionStore.handleUnauthorized`.
5. **Loaders are narrow.** View-local resource loaders (artwork, trickplay
   sprites, playlist readiness) may call read-only client byte methods, but
   never mutate server state.

## Enforcement

- `scripts/adr/guards/adr-013.sh` -- forbids direct mutating client methods in
  app feature views and requires the shared stores that back those flows.

## Consequences

- Network mutations are testable in the package test suite and behave the same
  across platforms.
- Views shrink and stay declarative; regressions route through one state and
  error path.
