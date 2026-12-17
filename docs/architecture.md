# Mariner iOS architecture

## Layers

```
Mariner (iOS app, SwiftUI)
  App/          MarinerApp, RootView, MainTabView
  Features/     Auth, Home, Libraries, Account, Shared UI
  Design/       App-level chrome built from MarinerKit tokens
        │
        ▼
MarinerKit (shared Swift package — iOS / macOS / tvOS)
  API/          MarinerClient (URLSession, async/await), MarinerError, ServerAddress
  Models/       Account + Home DTOs mirroring the server OpenAPI shapes
  Session/      SessionStore (@Observable @MainActor), KeychainSessionPersistence
  Design/       MarinerPalette (semantic tokens)
```

- **Pages/views coordinate.** `HomeView`, `LibrariesView` and `AccountView` render from `HomeStore` / `SessionStore` state; cards (`PosterCardView`, `WideCardView`, `SpotlightCardView`) are pure prop views.
- **Server state lives in a store.** `HomeStore` owns the single `GET /api/v1/home` request; Home and Libraries read from it, avoiding per-card network fan-out. Server ordering is never re-ranked client-side.
- **Session state lives at the session boundary.** `SessionStore` owns token/device/user, validates once per launch, and exposes `handleUnauthorized()` for 401s.
- **Networking is shared and typed.** `MarinerClient` builds authenticated requests, attaches `Authorization: Bearer` and `X-Mariner-Device` only to the configured server host, maps errors to `MarinerError` with plain-language messages, and decodes with `convertFromSnakeCase`.

## Server contract used by the scaffold

| Call | Purpose |
|---|---|
| `POST /api/v1/auth/login` | username + password → `AuthResponse { token, user }` plus `Set-Cookie: mariner_device=…` |
| `GET /api/v1/auth/me` | validate a restored session, refresh cached user |
| `GET /api/v1/home` | `HomeResponse { libraries, featured, continue_watching, up_next, favorites, recently_added }` |
| `POST /api/v1/auth/logout` | destroy the session (best-effort on sign-out) |
| `GET /api/v1/.../images/{kind}` | authenticated artwork bytes; relative paths resolved against the server base URL |

`MediaItem` exposes `progressFraction` / `remainingSeconds` only for finite, positive durations (invalid positions never render a misleading resume bar). Featured entries are decoded as a tagged `LibraryEntry` enum (`movie`, `music`, `tv`), matching the server's structured browse shape.

## Artwork

The server rewrites artwork URLs to local `/api/v1/...` routes, so `<img>`-style unauthenticated loading is not sufficient. `RemoteImage` calls `MarinerClient.fetchImageData(path:)`, which carries the bearer token for same-host URLs and omits credentials for absolute third-party URLs, then caches decoded images in an actor-isolated view-model cache (`ImageMemoryCache` on the main actor) on top of URLSession's URLCache. Missing or failed art shows the Port Light placeholder.

## Design system

`MarinerPalette` mirrors the palette subset of `themes/mariner-dark.json`: background `#131314`, card `#201F21`, elevated `#2A2A2B`, sea-glass accent `#14B8A6` with dark `onPrimary` `#2A3040`, text foam `#F8FAFC`, muted `#94A3B8`, error `#FFB4AB`, warning `#FBBF24`. Auth uses the maritime gradient (`#1A2235 → #0B1220 → #131314`). The Port Light mark is the server's `logo.svg` in the asset catalog. Dynamic palette boot from the server is a later milestone; components already consume semantic names.

## Testing

`Packages/MarinerKit/Tests/MarinerKitTests` uses Swift Testing:

- `ServerAddressTests` — URL normalisation (scheme default, path prefix, query/fragment stripping, rejection).
- `ModelDecodingTests` — real-shaped home/auth fixtures, progress edge cases, `LibraryEntry` discrimination.
- `NetworkTests` — serialized `MockURLProtocol` suite covering login request/response + device cookie, bearer/device headers, base-path resolution, 401/429/422 mapping, and credential isolation for external images; `SessionStore` sign-in/persist/sign-out, restore, validation refresh, expiry and offline retention.
