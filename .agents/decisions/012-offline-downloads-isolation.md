---
id: 012
title: "Offline copies are account-scoped, protected and retained across sign-out"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-012.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/DownloadsTests.swift
  - Packages/MarinerKit/Tests/MarinerKitTests/SessionOfflineRetentionTests.swift
---

# ADR-012: Offline copies are account-scoped, protected and retained across sign-out

## Rule

1. **Account isolation.** Downloaded copies live under a directory keyed by
   the normalized server URL and user ID with collision-resistant digests;
   one account or server never reads another account's local copy.
2. **Safe paths.** Every path component derived from a server identifier is
   sanitized to a safe character set and rejected if it is `.`, `..`, or
   empty. Destinations must stay inside the downloads root.
3. **Protected at rest and excluded from backup.** The downloads root and its
   files exclude iCloud backup and use locked-device file protection where the
   platform supports it.
4. **App-owned lifecycle.** One `DownloadsStore` environment object owns
   polling and materialization for the signed-in session; screens observe it
   rather than creating competing stores. Explicit sign-out clears credentials
   immediately, preserves completed original and prepared files, metadata and
   local resume, and never records a purge intent or removes saved media.
   Revoke the store and cancel all operations synchronously before playback
   teardown and scheduling best-effort remote logout. A late response cannot
   publish a file, write metadata or change the signed-out shell. `SessionStore`
   owns this store across all windows. A window disappearing does not stop
   monitoring. Expiry and replacement invalidate without deleting the account's
   files. Only explicit local deletion removes a copy and its resume metadata.
   Only a session identity change rebuilds the shell; asynchronous expiry and
   sign-out callbacks must identify their originating client.
5. **Playback lookup is account aware.** The player resolves local files via
   the session's `DownloadsStore`, never a global unscoped path.
6. **Local-first catalogue and legacy cleanup.** Restore validated copies and
   legacy titles without a server response. Reads from view bodies use only
   the published in-memory snapshot. An account repository actor serializes
   disk work, validates staged downloads and publishes media with an atomic
   rename. Failed explicit removal must be reported. A pending deletion intent
   recorded by older sign-out builds is honored only for the exact account
   directory that recorded it: keep cleanup isolated and fail closed until
   verification, clear the marker inside the successful purge barrier before
   any later save can publish, and retry unfinished removal before reopening
   the account. New sign-outs never create such an intent.
7. **Transport isolation.** Do not reuse the HTTP response cache for API,
   artwork, downloads or party events. Long-lived transfers use the same
   server-mount redirect policy as ordinary authenticated requests.

## Enforcement

- `scripts/adr/guards/adr-012.sh` -- checks the isolation, sanitization,
  backup exclusion, file protection, environment ownership, sign-out
  invalidation without purge or intent, legacy intent barrier and explicit
  deletion hooks exist.
- `Packages/MarinerKit/Tests/MarinerKitTests/DownloadsTests.swift` -- proves
  path safety, account key collision resistance, backup exclusion, legacy
  recovery, local-only launch, explicit removal and stale-writer fencing.
- `Packages/MarinerKit/Tests/MarinerKitTests/SessionOfflineRetentionTests.swift`
  -- proves prepared and original preservation across sign-out, empty-server
  relogin without downloading, export, explicit delete, legacy pending-intent
  upgrade paths, failed retry, rapid re-login, account switches and late
  completions.
- `SessionIsolationTests` covers replacement, expiry, sign-out preservation, stale writers and cache isolation.

## Amendments

- 2026-12-21 -- iOS solo playback moved from the pushed `PlayerView` to the
  shell-owned `PlayerSession` so the mini-player keeps one session alive;
  offline copy lookup now lives in `PlayerSession` and the guard accepts
  either player owner while still requiring the session `DownloadsStore`.
- 2026-12-22 -- Saved copies require off-main playability validation for the
  current copy generation before offline playback is offered; original export
  stages a temporary copy and never deletes the published file.
- 2026-12-23 -- MAR-467 P1 policy change supersedes the sign-out purge rule
  and MAR-403: explicit sign-out preserves completed original and prepared
  files, metadata and local resume on iPhone, iPad and Mac. Only recorded
  legacy deletion intents are completed on account open, and explicit local
  deletion remains the removal path.

## Consequences

- Offline media survives sign-out without leaking between profiles on a shared device or growing iCloud backups unexpectedly.
- Downloads survive screen navigation and session changes because the app-owned store, not a view, drives materialization.
