# ADR 0001 — Repository and Apple platform strategy

**Status:** accepted
**Date:** 2026-12-17

## Context

Mariner's first native client is the iOS app. macOS and tvOS clients are expected later. The server exposes one REST API with bearer-token authentication, a generated OpenAPI contract, a declarative palette theme boot script, and shared domain rules (home ordering, parental controls, playback planning, party protocols).

## Decision

1. **One repository, shared Swift package, per-platform app targets.**
   `Packages/MarinerKit` contains platform-independent code (API client, DTO models, session/Keychain storage, design tokens, and future playback/queue/event logic) and compiles for iOS, macOS and tvOS. `Mariner.xcodeproj` begins with a single iOS app target; macOS and tvOS targets are added to the same project later and depend on the same package. Per-platform shells own navigation idioms (touch tabs vs. tvOS focus engine vs. macOS menus/windows).
2. **iOS first.** The scaffold ships a working login → Home → Libraries → Account flow against a real server before playback is attempted.
3. **API contract mirror.** Swift DTOs mirror `openapi/spec.json` shapes and decode with `convertFromSnakeCase`. When the server contract changes, `MarinerKit` models and tests are updated together; a drift check/codegen is a follow-up milestone.
4. **Auth model.** Native clients use `Authorization: Bearer <token>` exclusively (never cookie storage), persist the session and server-issued `mariner_device` token in the device-only Keychain, and resend the device token via `X-Mariner-Device`. No password is stored.
5. **Design tokens mirror the server's default palette** (`themes/mariner-dark.json`). Components consume semantic token names in `MarinerPalette`, not raw literals, so palette boot (`/api/v1/theme/boot.js`) can drive dynamic themes later.
6. **ATS.** Self-hosted servers commonly run on plain HTTP on a LAN; the app allows arbitrary loads and provides a local-network usage string. Credentials are never sent to absolute third-party artwork URLs.

## Consequences

- Adding macOS/tvOS is additive: a new target in `project.yml` plus a platform shell; auth, models, API calls and tokens are reused.
- Shared logic is testable with `swift test --package-path Packages/MarinerKit` without a simulator.
- XcodeGen (`project.yml`) is the source of truth for the Xcode project; regenerate with `xcodegen generate`.
