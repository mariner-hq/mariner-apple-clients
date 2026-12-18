---
id: 003
title: "Session and credentials live in one store, secrets only in Keychain"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-003.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/NetworkClientTests.swift
---

# ADR-003: Session and credentials live in one store, secrets only in Keychain

## Rule

1. **One session authority.** `SessionStore` (in `MarinerKit/Session`) owns the
   signed-in/signed-out state, user profile, server URL, token and device token.
   Views observe it; no view or store keeps a second credential copy.
2. **Secrets stay in the device-only Keychain.** Session tokens and device
   tokens are persisted through `SessionPersistence` (`KeychainSessionPersistence`,
   `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). Passwords are never
   persisted anywhere. `UserDefaults`/`@AppStorage` may hold only non-secret UI
   state such as the last server address; never tokens, passwords or secrets.
3. **Restore is optimistic and validated once.** A persisted session restores
   immediately with its cached user, then one `GET /api/v1/auth/me` validates
   it. Success refreshes the cached user; 401 clears persistence and shows the
   expiry notice; network failure keeps the cached session usable offline.
4. **Sign-out is local-first.** Clear persistence and leave the signed-in state
   immediately; the server `logout` call is best-effort so offline sign-out
   works.
5. **401 handling is contextual.** Confirmed session rejections call
   `handleUnauthorized()` (clear session + expiry notice); login 401s stay on
   the login screen with invalid-credentials text. Password-change 401s
   require separate validation (ADR-002); inconclusive checks retain the session.

## Enforcement

- `scripts/adr/guards/adr-003.sh` -- forbids secret names in `UserDefaults`/
  `@AppStorage`, requires Keychain persistence with device-only accessibility,
  and checks the single `SessionStore` boundary.
- `Packages/MarinerKit/Tests/MarinerKitTests/NetworkClientTests.swift` -- session
  sign-in/persist/sign-out, restore, validation refresh/expiry/offline tests.

## Consequences

- Account switching is a clean state swap; playback/API clients are recreated
  from the new session's credentials.
- Losing network access never signs a viewer out; a revoked/expired session
  does at the next validation or API call.
