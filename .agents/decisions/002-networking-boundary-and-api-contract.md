---
id: 002
title: "Networking boundary and API contract"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-002.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/NetworkClientTests.swift
  - Packages/MarinerKit/Tests/MarinerKitTests/LegacyResponseTransportTests.swift
  - Packages/MarinerKit/Tests/MarinerKitTests/APIErrorPresentationTests.swift
---

# ADR-002: Networking boundary and API contract

## Rule

1. **One networking boundary.** `MarinerClient` and its extensions in
   `MarinerKit/API` own request construction, credentials, response mapping,
   execution and session configuration. Views, stores and image wrappers call typed client methods;
   they never construct API URLs or raw `fetch`/`URLSession` calls.
2. **Typed endpoints and mirrored DTOs.** Each endpoint is an async method
   returning a `Decodable`, `Sendable` model that mirrors the server's
   generated `openapi/spec.json` shape (snake_case decoded with
   `convertFromSnakeCase`). Omit unread fields deliberately; unknown fields
   stay additive. The server contract is owned by the server repo -- never
   invent a field or behavior; verify against the spec/source or ask.
3. **Credentials are bearer-only and host-scoped.** Native requests send
   `Authorization: Bearer <token>`; the server-issued device token rides in
   `X-Mariner-Device`. Neither header is attached to absolute URLs on any
   host other than the configured server.
4. **Errors are typed and honest.** Transport, decoding and HTTP failures map
   to `MarinerError`; message text is plain language. Untrusted HTTP error
   bodies map through `MarinerServerErrorPresentation` to localized status and
   safe-code guidance, never raw paths, URLs, long or bidi text. A 429 maps to
   `.rateLimited` and a 503 to `.unavailable`, preserving `Retry-After` and
   retry policy. Only explicit login, password and PIN endpoints with a
   confirmed 401 may keep a validated short plain localized server message
   (`MarinerError.server`), while a session rejection is `.unauthorized`
   (session expiry). For ambiguous password-change 401s,
   validate the bearer with `me()` before attributing the error to the
   password. Never replay the password request. No raw status codes, server
   job diagnostics or debug strings reach the UI.
5. **Server addresses are validated.** User input flows through
   `ServerAddress.normalize` (missing scheme defaults to `http://`, trailing
   slashes and query/fragment trimmed, reverse-proxy path prefix preserved).
6. **Self-hosted HTTP is supported.** ATS allows arbitrary loads because LAN
   servers commonly run plain HTTP; the local network usage string explains
   why. TLS failures must give localized connection and trust guidance without
   suggesting plaintext or retrying over HTTP.

## Enforcement

- `scripts/adr/guards/adr-002.sh` -- forbids networking primitives outside
  `MarinerKit/API` and checks the header/credential-scope invariants.
- `Packages/MarinerKit/Tests/MarinerKitTests/NetworkClientTests.swift` -- request
  shape, headers, credential isolation, status mapping and login 401 behavior.

## Consequences

- Server API changes are adapted in one package and covered by tests; app
  screens stay free of transport concerns.
- Third-party artwork (for example external headshots) still renders, without
  ever receiving the session token.

## Amendments

- 2026-12-17 -- credential scoping includes scheme, effective port and base
  path; cross-origin redirects strip credentials; GET-only retry policy;
  transport helpers stay confined to `MarinerKit/API` (guard enforced).
- 2026-12-17 -- requests, responses, execution, downloads and sessions are
  separate client extensions. Retry only bodyless GETs, at most eight attempts
  with a 30-second backoff ceiling. Propagate cancellation as `CancellationError`.
- 2026-12-18 -- artwork transfers stream under bounded byte ceilings (10 MiB
  images, 32 MiB trickplay sheets) and cancel oversized responses instead of
  buffering them.
- 2026-12-22 -- ordinary non-streaming responses stay capped at 16 MiB in
  memory and errors at 64 KiB. Four legacy listing endpoints backing five
  client operations keep common bodies up to 16 MiB, spill larger successful
  bodies to exact UUID temp files in a private directory with a directory lock
  and exclusive nonblocking file locks across write, map and unlink, enforce a
  provisional 128 MiB delivered-byte ceiling before writes without timestamp
  or PID probes, map `.alwaysMapped` off the main actor, and serialize spilled
  decode work only (not model memory retained by callers). Success requires
  unlink; failure cleanup is best effort with locked orphan recovery.
- 2026-12-22 -- localized HTTP and download errors, distinct 429/503 guidance
  and bounded credential rejection messages (rule 4).
