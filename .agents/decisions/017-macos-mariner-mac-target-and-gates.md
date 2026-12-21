---
id: 017
title: "macOS MarinerMac development target, resources and verification gates"
status: accepted
area: process
date: 2026-12-21
enforced_by:
  - scripts/adr/guards/adr-017.sh
  - MarinerMacTests/MacResourceTests.swift
---

# ADR-017: macOS MarinerMac development target, resources and verification gates

## Rule

1. **Native macOS 15 target in the same project.** `project.yml` declares the
   `MarinerMac` application target, module and scheme (deployment target
   macOS 15), bundle id `com.marinerhq.marinermac`, depending on the local
   `MarinerKit` package. The iOS `Mariner` target and resources stay intact.
2. **v1-RC native development scope.** The macOS `MarinerMac` v1-RC candidate
   covers the full native development scope: sign-in; native sidebar/toolbar
   shell; Hearth Home and authenticated artwork; library browse, search,
   recursive filters and sorting; item, show, season and episode details,
   favorites, collections and smart playlists; integrated solo playback with
   resume, direct play, anchored HLS fallback, subtitles, chapters, trickplay,
   native full screen, Picture in Picture and AirPlay integration, playback
   settings and Next Up; downloads with account-scoped local copies, offline
   playback and recovery; watch parties with lobby, synchronized playback, chat
   and reactions; genres, people and Activity; onboarding, Help tour replay and
   native menu commands; account and native Settings/Preferences; server themes,
   six locales with RTL and Easy Reading. This is a locally ad hoc signed
   development release candidate for Nour's testing, not a distribution-signed
   or notarized build. Automation covers build, packaged resources, stores,
   models, rendering and hosted journeys; real full-screen Space, Picture in
   Picture, AirPlay, real-server/media smoke, VoiceOver/visual review and
   distribution signing/notarization remain manual or future work.
3. **Ad hoc local signing, no teams.** `MarinerMac` signs ad hoc
   (`CODE_SIGN_IDENTITY = "-"`, manual style) so the built `.app` launches
   locally without an Apple Developer team; no team ID or secret may be written
   into `project.yml` or `Mariner.xcodeproj`. App Sandbox stays enabled with the
   outbound network client entitlement for self-hosted servers.
4. **Self-hosted HTTP and privacy resources.** `MarinerMac/Resources` carries
   `Info.plist` with ATS arbitrary loads, `PrivacyInfo.xcprivacy` (no tracking,
   no collection, UserDefaults `CA92.1`) and six localized `InfoPlist.strings`
   with `NSLocalNetworkUsageDescription`.
5. **Shared identity assets.** The macOS asset catalog reuses the shipped
   `PortLight` image unchanged and ships a complete macOS `AppIcon` set derived
   from the existing app icon asset.
6. **Hosted Swift Testing and gates.** `MarinerMacTests` is a hosted unit-test
   target (Swift Testing) with packaged-resource verification. New standalone
   gates `macos-build` and `macos-test` build, verify ad hoc signature and
   entitlements, and run the hosted tests with warnings as failures. They run
   for macOS or project changes and under `--all`.

## Enforcement

- `scripts/adr/guards/adr-017.sh` -- checks the target, signing/sandbox,
  resources, bundle identity, asset/icon slots and gate wiring.
- `scripts/verify/macos-build.sh` and `scripts/verify/macos-test.sh` -- prove
  the locally runnable ad hoc signed app and hosted Swift Testing suite.
- `MarinerMacTests/MacResourceTests.swift` -- verifies packaged Info.plist,
  localized prompts, privacy manifest, Port Light and app icon in the host app.
- Hosted `MarinerMacTests` model, store, network-stub, rendering and journey
  suites cover the RC surfaces; the manual validation boundary is documented in
  `docs/testing.md`.

## Consequences

- Contributors can build and run the macOS development app locally without a
  team or provisioning profile; distribution signing remains a later decision.
- Shared auth, API and stores stay in `MarinerKit`; macOS shell screens are
  additive and native to macOS, and must not claim validation or distribution
  signing that has not been performed.

## Amendments

- 2026-12-21 -- rule 2 amended from the original M1 four-surface scope
  (sign-in, Home, library browse and account) to the full v1-RC development
  scope above; rules 1 and 3-6 are unchanged and enforcement stays genuine.
