---
id: 014
title: "Release privacy manifest, localized system strings and release build gate"
status: accepted
area: release
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-014.sh
  - scripts/verify/release-build.sh
---

# ADR-014: Release privacy manifest, localized system strings and release build gate

## Rule

1. **Privacy manifest.** The iOS `Mariner` app and macOS `MarinerMac`
   development app each ship `PrivacyInfo.xcprivacy` declaring no tracking,
   no collected data, and the UserDefaults required-reason API (`CA92.1`) used
   by `@AppStorage`.
2. **Localized system strings.** Every supported locale (`en`, `fr`, `de`,
   `ar`, `es`, `pt`) in both `Mariner/Resources` and
   `MarinerMac/Resources` carries an `InfoPlist.strings` with localized
   `NSLocalNetworkUsageDescription`; system permission prompts must not be
   English-only.
3. **Release build gate.** `scripts/verify/release-build.sh` compiles the
   Release configuration for a generic iOS device with warnings treated as
   failures. It is wired into `verify.sh` as the `release-build` gate and runs
   whenever app or project files change and under `--all`.
4. **CI.** `.github/workflows/verify.yml` runs all ten gates in isolated jobs
   for every push to `main` and every pull request. The final `verify` job
   requires complete evidence for the same revision and attempt, including
   every UI journey exactly once. CI also validates release tooling and an
   unsigned device archive with pinned tools and read-only repository access.
   Signing, export and TestFlight upload require separate local commands.
5. **ATS exception is documented, not accidental.** `NSAllowsArbitraryLoads`
   remains allowed for self-hosted HTTP servers (ADR-002 rule 6) and the login
   screen shows the normalized address and warns before credentials are sent
   over HTTP, including inferred HTTP, loopback and `.local` hosts.

## Enforcement

- `scripts/adr/guards/adr-014.sh` -- checks the privacy manifest, all six
  localized InfoPlist strings, release gate wiring and unsigned CI invocation.
- `scripts/verify/release-build.sh` -- proves the Release device build compiles
  without warnings.

## Consequences

- Archive checks cover packaged resources and symbols. App Store acceptance
  and device behavior still require the checks in `docs/release.md`.
- Release/device configuration failures are caught locally and in CI rather
  than only at archive time.

## Amendments

- 2026-12-21 -- extend the privacy manifest and six localized system prompts
  to the macOS development target resources; see ADR-017 for its ad hoc
   development signing and hosted resource tests.
- 2026-12-24 -- validate the full CI job plan and combined evidence instead
  of requiring a single serial invocation.
