---
id: 012
title: "Offline copies are account-scoped, protected and disposable"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-012.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/DownloadsTests.swift
---

# ADR-012: Offline copies are account-scoped, protected and disposable

## Rule

1. **Account isolation.** Downloaded copies live under a directory keyed by
   normalized server URL and user ID; one account or server never reads
   another account's local copy.
2. **Safe paths.** Every path component derived from a server identifier is
   sanitized to a safe character set and rejected if it is `.`, `..`, or
   empty. Destinations must stay inside the downloads root.
3. **Protected at rest and excluded from backup.** The downloads root and its
   files exclude iCloud backup and use locked-device file protection where the
   platform supports it.
4. **App-owned lifecycle.** One `DownloadsStore` environment object owns
   polling and materialization for the signed-in session; screens observe it
   rather than creating competing stores. Explicit sign-out purges the local
   account copies. Revoke the store and cancel all operations synchronously
   before scheduling verified removal. A late response cannot publish a file,
   write metadata or change the signed-out shell.
5. **Playback lookup is account aware.** The player resolves local files via
   the session's `DownloadsStore`, never a global unscoped path.
6. **Local-first catalogue.** Restore validated copies and legacy titles
   without a server response. Reads from view bodies use only the published
   in-memory snapshot. An account repository actor serializes disk work,
   validates staged downloads and publishes media with an atomic rename.
   Failed purges must be reported; quarantined remnants are removed on reopen.

## Enforcement

- `scripts/adr/guards/adr-012.sh` -- checks the isolation, sanitization,
  backup exclusion, file protection, environment ownership and sign-out purge
  hooks exist.
- `Packages/MarinerKit/Tests/MarinerKitTests/DownloadsTests.swift` -- proves
  path safety, account isolation, backup exclusion, legacy recovery, local-only
  launch and rejection of a delayed transfer after logout.

## Consequences

- Offline media cannot leak between profiles on a shared device or grow
  iCloud backups unexpectedly.
- Downloads survive screen navigation because the app-owned store, not a
  view, drives materialization.
