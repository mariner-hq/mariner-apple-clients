# Testing and verification harness

`mariner-ios` mirrors the server repo's engineering harness for the iOS and
macOS targets: ADRs in `.agents/decisions/` with real executable guards, and a
scoped verification orchestrator in `scripts/verify.sh` with standalone gates
in `scripts/verify/`.

## Run verification

```sh
bash scripts/verify.sh          # scoped to changed paths vs HEAD
bash scripts/verify.sh --all    # everything (release gate)
bash scripts/verify.sh --list --scope=app
bash scripts/verify.sh --list --scope=mac
bash scripts/verify.sh --only=kit-test
bash scripts/verify.sh --only=macos-build
bash scripts/verify.sh --skip=ios-build
bash scripts/verify.sh --base=origin/main
```

Scopes are detected from changed paths (staged + unstaged + untracked):

| Changed path | Gates |
|---|---|
| `.agents/**`, `docs/**`, `AGENTS.md`, `CONTRIBUTING.md`, `README.md`, `scripts/**` | `guards` (always) |
| `Packages/MarinerKit/**`, `scripts/verify/test_coverage_harness.py` | `guards`, `kit-test`, `coverage` |
| `Mariner/**`, `MarinerTests/**`, `MarinerUITests/**`, `scripts/verify/ui-test.sh`, `scripts/verify/ui_*.py`, `scripts/verify/test_ui_harness.py`, `scripts/ci/ui_partitions.json`, `scripts/verify/PlaybackFixture.swift` | `guards`, `ios-build`, `ios-test`, `ui-test`, `release-build` |
| `MarinerMac/**`, `MarinerMacTests/**`, `scripts/verify/macos-build.sh`, `scripts/verify/macos-test.sh` | `guards`, `macos-build`, `macos-test` |
| `project.yml`, `Mariner.xcodeproj/**`, `scripts/verify/test_build_gates.py` | both app gate sets plus `project-drift` |

`--scope=kit|app|mac|docs|all` forces a scope (`app` covers both the iOS and
macOS targets; `mac` covers only the macOS target). `--only=` / `--skip=`
override local selection by gate name except in full or CI runs.

The scheduler locks the checkout and writes `.build/verify-logs/manifest.json`
with timings, resource estimates and gate log checksums. `--jobs=N` caps
concurrent gates. To reproduce a failure without concurrency, run
`MARINER_UI_LANES=1 bash scripts/verify.sh --all --serial`. Avoid concurrent
standalone scripts sharing logs or DerivedData with the scheduler.
`--benchmark-shared-build` opts into paired Debug build/test reuse with
same-run receipts. Each selected pair must list the build before the test
in serial mode. Both tests still execute. SwiftPM uses distinct scratch
directories under `.build/swiftpm/` for normal and instrumented tests.

The ADR guards scan files in bounded batches to reduce process startup costs.
`python3 -B scripts/verify/test_guard_scan_harness.py` checks matching and
exclusions against fixtures, including violations in the last batch. The
guards gate runs this suite alongside the other harness regression tests.

Parallel scheduling prioritizes `kit-test` and `coverage` before simulator
tests. They run one at a time and never overlap `ios-test` or `ui-test`:
simulator load can cause time-sensitive transport checks to fail. The
hosted iOS tests and UI journeys also run separately so the hosted test
simulator does not compete with UI launches and accessibility audits. The
scheduler budgets up to eight logical CPU shares and 75% of host memory.
On Macs with at least 10 logical CPUs, four performance cores and 24 GiB
of memory, hosted macOS tests can run alongside up to two UI lanes, but
not alongside guards or hosted iOS tests. Unknown hardware falls back to
separate hosted and UI runs.
These estimates control admission, not OS resource limits. `--jobs=N`
can further restrict concurrency. Serial mode preserves the selected order.

The scheduler allows 40 seconds by default for UI teardown after cancellation.
The matching `ui-leases/<run_id>.json` under the log directory must confirm
cleanup with empty `unresolved_children` and `unresolved_simulators` arrays.
After a forced kill, check any unconfirmed processes and simulator IDs against
the current run before manual cleanup. SIGKILL cannot run exit handlers.

Local UI journey selection is validated before any simulator or process starts:
`MARINER_UI_ONLY_TEST=<exact method>` remains the single-journey selector, and
`MARINER_UI_TESTS=<method>,<method>` selects a comma-separated group in order.
Empty selectors or entries, unknown names, duplicates, and using both variables
are rejected. Every selection still builds once and requires the exact live
Xcode enumeration of all 25 journeys; each selected journey runs once with
exact output validation, only the selected journeys' fixture accounts and
postconditions are accepted, unselected accounts are rejected, and playback
assets are generated only for selected journeys that need them. `--all`,
`--scope=all`, and CI (`MARINER_UI_REQUIRE_ALL=1`, `CI`, or `GITHUB_ACTIONS`)
reject narrowing selectors instead of silently running a subset. Each journey
invocation is bounded by `MARINER_UI_JOURNEY_TIMEOUT` seconds (default 240),
prints periodic progress, terminates only its owned process group on timeout,
records the timeout as a failure without retrying, and deletes only the
disposable simulator created for the run. `scripts/verify/test_ui_harness.py`
holds deterministic regression tests for selector errors, zero execution,
scope detection, timeout cleanup, full-run guarding, and grouped fixture
postconditions; the `guards` gate runs them.

`kit-test` streams the full Swift Testing output into its outer log so
diagnostics and counts remain in `.build/verify-logs/kit-test.log`; `kit-test`,
`ios-test` and `macos-test` require a completed nonzero Swift Testing summary
(`Test run with [1-9]... passed`), and the hosted `xcodebuild` gates also
require `** TEST SUCCEEDED **`. The shared `require_swift_testing_summary`
helper lives in `scripts/verify/lib.sh`.

The `coverage` gate keeps a 90% MarinerKit line-coverage floor with no source
exclusions or denominator changes. It compares raw TOTAL line and missed-line
counts against the threshold exactly instead of trusting the rounded
percentage; missing or duplicate TOTAL rows, zero or invalid denominators and
malformed evidence fail closed. `MARINER_MIN_LINE_COVERAGE` may only raise the
floor between 90 and 100; CI uses the 90% default.
`scripts/verify/test_coverage_harness.py` runs in `guards` and deterministically
proves the gate rejects below-floor and rounded-boundary raw counts, invalid
denominators, missing, duplicate or malformed report evidence, missing
binary/profile artifacts, failed test or report tools, and attempts to lower
the floor.

## Gates

| Gate | Script | What it proves |
|---|---|---|
| `guards` | `scripts/verify/guards.sh` | ADR front-matter/index/enforcement clean (`adr.py check`), every declared guard passes (`scripts/adr/run-guards.sh`), and deterministic UI harness regression tests pass (`scripts/verify/test_ui_harness.py`) |
| `kit-test` | `scripts/verify/kit-test.sh` | Swift Testing suite in `Packages/MarinerKit/Tests` passes with Xcode's Swift toolchain; full output is kept in the outer log and a zero-test or failed summary fails the gate |
| `ios-build` | `scripts/verify/ios-build.sh` | `xcodebuild` builds the `Mariner` scheme Debug for `generic/platform=iOS Simulator` with `CODE_SIGNING_ALLOWED=NO`; compiler warnings fail the gate |
| `ios-test` | `scripts/verify/ios-test.sh` | runs `MarinerTests` on its own disposable iPhone simulator with warnings as failures; requires `** TEST SUCCEEDED **` and a nonzero passing Swift Testing summary |
| `ui-test` | `scripts/verify/ui-test.sh` | native XCUITest release journeys (session, recovery, rotation, Activity, playback, themes, viewer management, discovery, collections, playlists, downloads, preferences, devices, party lobby and accessibility light/RTL audits) on a disposable iPhone |
| `coverage` | `scripts/verify/coverage.sh` | runs `swift test --enable-code-coverage` and enforces at least 90% MarinerKit line coverage via `llvm-cov` from raw TOTAL line and missed counts with no source exclusions or denominator changes; `scripts/verify/test_coverage_harness.py` proves below-floor, rounded-boundary, invalid-denominator, missing/duplicate TOTAL, malformed-evidence and lowered-override runs fail |
| `release-build` | `scripts/verify/release-build.sh` | `xcodebuild` compiles the `Mariner` scheme in Release for a generic iOS device with signing disabled; compiler warnings fail the gate |
| `macos-build` | `scripts/verify/macos-build.sh` | `xcodebuild` builds the `MarinerMac` scheme Debug for macOS with ad hoc local signing; verifies the `.app` signature is ad hoc with no team, App Sandbox and network client entitlement; compiler warnings fail the gate |
| `macos-test` | `scripts/verify/macos-test.sh` | runs hosted `MarinerMacTests` Swift Testing on macOS with ad hoc host signing, covering packaged resources, models and stores, rendering and hosted journeys; requires `** TEST SUCCEEDED **` and a nonzero passing Swift Testing summary; compiler warnings fail the gate |
| `project-drift` | `scripts/verify/project-drift.sh` | `xcodegen generate` from `project.yml` reproduces the committed `Mariner.xcodeproj` byte-for-byte |

The verify scripts auto-select `/Applications/Xcode.app/Contents/Developer`
when `xcode-select` still points at CommandLineTools; use
`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` permanently.

## ADR guards

`scripts/adr/adr.py check` validates every ADR's front-matter, H1, required
Rule/Enforcement sections, 90-line budget, generated index and that every
`enforced_by` path exists (scripts executable; test-backed files contain
`@Test`/test markers). `scripts/adr/run-guards.sh` executes every guard script
declared in the index.

Guards in this repo:

| ADR | Guard | Enforces |
|---|---|---|
| premise | `premise.sh` | pre-1.0 + no-breaking-changes posture |
| 000 | `adr-000.sh` | Swift 6 / strict concurrency settings, iOS 18 and macOS 15 platform floors, no committed user state |
| 001 | `adr-001.sh` | local MarinerKit package for iOS/macOS/tvOS, both app targets depend on it, kit stays free of UIKit/AppKit |
| 002 | `adr-002.sh` | URLSession/URLRequest/auth headers only in `MarinerKit/API` for both apps; credential host scoping; contextual 401 mapping; TLS hint |
| 003 | `adr-003.sh` | Keychain device-only persistence, no secrets in UserDefaults/@AppStorage, no persisted password, single SessionStore authority |
| 004 | `adr-004.sh` | Swift Testing for logic, hosted `MarinerMacTests` and iOS tests, XCUITest only for native UI automation, no skipped/focused tests, key symbols exercised |
| 005 | `adr-005.sh` | no raw colour literals outside `MarinerPalette`; palette parity test; Port Light mark and shared macOS asset; required tokens |
| 006 | `adr-006.sh` | PascalCase source names, no Utils/Helpers/Common, no `try!`/`as!`/`fatalError`/`print`, 800-line budget |
| 007 | `adr-007.sh` | no remote Swift packages or suppressed warnings |
| 008 | `adr-008.sh` | verify.sh + all gates including macOS gates exist, executable and wired with required flags |
| 009 | `adr-009.sh` | ADR index current, required docs present, README/AGENTS link the decision record, no em dash character (U+2014) or entity forms anywhere |
| 014 | `adr-014.sh` | privacy manifests, six localized network prompts in both app resource folders, release gate wiring and unsigned CI archive |
| 017 | `adr-017.sh` | macOS 15 `MarinerMac` target, ad hoc signing without teams, sandbox entitlements, Port Light and macOS icon slots, hosted resource tests and gate wiring |

ADR-010 (accessibility and platform idioms) is `status: policy`:
reviewed, not machine-enforced.

## Unit tests (`MarinerKit`)

- Framework: **Swift Testing** (`import Testing`, `@Suite`, `@Test`,
  `#expect`, `#require`). No XCTest unless an ADR allows it.
- Run: `swift test --package-path Packages/MarinerKit` (or
  `bash scripts/verify/kit-test.sh`).
- Network stubbing: each test uses `StubSession`, which registers a handler
  under a per-session header token handled by `MockURLProtocol`; suites run in
  parallel with no process-global handler or serialized parent suite. Record
  requests with `RequestBox`/`RequestLog`; the session unregisters on deinit.
- Network suites are split by responsibility: `NetworkClientTests.swift`,
  `NetworkClientCatalogTests.swift`, `NetworkClientFeatureTests.swift`,
  `NetworkClientSocialTests.swift`, `NetworkStoreTests.swift`,
  `NetworkFeatureStoreTests.swift`, `NetworkSessionStoreTests.swift` and
  `StubSessionTests.swift`.
- Suites today:
  - `PlayerStartupFenceTests` covers a frame arriving before item binding,
    stale display callbacks, playing after a paused out-of-window seek and
    replay on the same zero-anchor reader.
  - `LocalItemEnrichmentTests` checks exact identity, bounded request sharing,
    cancellation, expiry and account isolation. `HomeOfflineDownloadsHostedTests`
    and `MacItemEnrichmentHostedTests` exercise recovery, hidden surfaces,
    denied artwork and shared original/prepared metadata.
  - `OfflineProgressReconciliationTests` verifies device-local resume after
    relaunch, reconnect and server cache eviction. It does not establish
    cross-device synchronization.
  - For a focused iPhone simulator check, run
    `python3 scripts/verify/adaptive_seek_probe.py` (or add `--drag-only`).
    The probe checks advancing playback time, seek offsets and authenticated
    reader releases against a fixed 12-second HLS window. Each reader reuses
    the same media, so visually matching frames still needs real-server testing.
  - The download options journey dismisses a temporary share before saving
    offline, then shares the saved original without fetching it again.
  - `SessionOfflineRetentionTests` covers sign-out and same-account restore,
    isolation and legacy deletion intents. `SessionSignOutOrderingTests` uses
    a controlled deadline to verify logout ordering without wall-clock races.
    `SessionOfflineCheckpointTests` reproduces an offline teardown at 40 and
    42 seconds through actual `SessionStore.signOut()`, proving the active-copy
    final checkpoint, completion threshold, unrelated final-writer rejection,
    non-sign-out and replacement invalidation rejection, hung-teardown deadline
    closure, rapid reopen plus newer save and replacement fencing, same-account
    rapid relogin, account isolation, stale generation and repeated-writer
    rejection, and purge or finish window closure without network playback
    requests. `OfflineDirectoryLedgerTests` deterministically interleaves
    overlapping concurrent submissions, queued pre-deadline retiring writes,
    and retiring writers against deletion and replacement in both admission
    orders, uses a controlled cleanup hook to prove reversed waiter cleanup
    still prunes idle state, verifies queued commit cancellation cleanup, and
    checks idle ledger pruning and token/epoch fencing.
  - `DownloadsListRefreshTests` measures populated list movement during
    polling and error recovery at phone and tablet widths. Its saved-original
    tests gate local copying to check row progress, mini-player inset, cancel
    and duplicate attempts, storage retry, stale share dismissal and invalidation.
  - `DownloadAutoSaveSchedulingTests` proves a blocked automatic ready-copy
    save does not hold listing load, refresh, active polling or cancelled sync
    waiters; automatic saves stay serial and attempt-deduplicated; failures and
    cancellations stay visible without refresh retry storms; deletion,
    invalidation and exact generation fences drop queued or late completions;
    and the iOS policy keeps ready copies for explicit manual saves only.
  - `OnboardingOfflineTests` and `OnboardingShellParityTests` cover unavailable
    preferences, viewer replacement, deferred saves, Skip and Escape.
  - `LibraryOpenFlowTests` checks first-page requests for a 1,250-title
    library, warm re-entry, slow responses, cancelled waiters, failures,
    authorization expiry and superseding sort and filter changes.
  - `PlayerSessionLifecycleTests` and `MacPartyPolicyTests` check solo-to-live
    playback handoff, stale work and cleanup. The iOS tests also exercise
    same-room replacement and stale viewer tokens.
  - `PlaybackHLSReplayTests` and `PlaybackHLSRestartFencingTests` cover
    content-zero replay, subtitle and quality preservation, delayed reader
    cleanup, replacement and cancellation, including same-title restarts.
  - `PaginationMembershipTests` checks ordered page overlap, consumed offsets,
    replacement and reset, and stale or cancelled results across listing stores.
  - Download stall tests advance a per-transfer monotonic clock at controlled
    delivery points. They cover first-byte and mid-transfer stalls, progress
    past the original deadline, cancellation and retry. Ordinary transfers
    retain the system continuous clock.
  - Episode row tests check artwork and large title wrapping on iOS, plus
    separate Details and Play actions and compact and wide layouts on Mac.
  - `OfflinePlaybackEligibilityTests` checks validation across multiple
    renditions, cancellation and invalidation. The iOS and Mac offline player
    tests cover cold local playback without network access, streaming fallback
    and stale probes after closing or changing accounts.
  - `PartyHeartbeatGuardTests` checks completion, declined interruptions,
    local resume, replay and replacement sessions. `PartyLiveHeartbeatGuardTests`
    and `MacPartyLiveModelTests` exercise the platform bindings. Real audio
    interruptions and two-device replay still require hardware checks.
  - `loginHintContrast` measures each rendered native sign-in prompt against
    its field background (minimum 4.5:1) and checks that entered text stands
    out. Cases include dark, light and custom Arabic RTL with Easy Reading
    and increased contrast.
  - `OfflinePlaybackAvailabilityTests` covers delayed restore, invalid files,
    cancellation, viewer changes, and the default shared `DownloadsStore`
    probe cache with slow-probe coalescing and transient retry paths. The iOS
    and Mac Home fallback tests check that saved playback stays available
    during a stalled or failed refresh.
  - `HomeContinueWatchingTests` and `HomeContinueWatchingValidationTests` cover
    exact source selection (explicit server route before and after local
    resolution and across removal, exact local rendition, ordinary server
    metadata), newest-first bounded incremental validation with a controlled
    slow-probe scale case, prompt cancellation, progress ticks without rail
    blanking, stale copy and viewer/account fencing, and transient recovery
    without retrying permanent unsupported copies. `OfflinePlaybackEligibilityTests`
    and `DownloadPlaybackExportTests` pin default validation versus refresh
    retry behavior. Detail progress tests cover switching validated
    renditions and hiding progress for new or finished copies.
  - `PreferencesStoreOwnershipTests` checks Home action hints from the
    existing onboarding read, confirmed edits, reset, failed writes and
    account isolation. The UI fixture supplies an explicit ask preference
    for the download journey and tests unknown preference labels elsewhere.
    `LocaleTests` checks Home and offline action names in all six locales.
  - `ServerAddressTests` -- scheme defaulting, path prefix, query/fragment trimming, rejection.
  - `ModelDecodingTests` -- real-shaped auth + home fixtures, legacy TV seasons and 0.4.3 `episode_count` summary decoding, old and additive library language decoding, `LibraryEntry` discrimination, progress invariants.
  - Client network suites -- login request/body/device-cookie extraction, bearer + device headers, base-path resolution, credential scope/redirects, 401 (session vs login credentials), 429 Retry-After, localized TLS trust guidance without HTTP fallback, external image credential isolation, GET retry policy.
  - `APIErrorPresentationTests` checks localized guidance across six locales, distinct 429 and 503 outcomes, credential-only exceptions, malformed bodies, sensitive diagnostics, bidi controls and excessive combining marks.
  - Session/network store suites -- sign-in/persist/sign-out, invalid address rejection, restore, validation refresh, expiry clearing, offline retention including resume removal and retired write rejection, store load/outcome behavior.
  - `SessionPersistenceWarningTests` checks warning severity, retry, dismissal,
    restore-only validation and account replacement. `SessionWarningBannerTests`
    exercises retry feedback, stale actions and rendering in both hosted suites
    with injected save failures.
  - `SessionPersistenceFailureTests` -- injected save and write failures, locked transient reads, corrupt records and failed deletion into `SessionStore`/`KeychainSessionPersistence` substitutes; asserts the live-session, persisted-record, removal-intent and relaunch outcomes without touching the real Keychain.
  - `MarinerPaletteTests` -- hex parity of every baseline token with `themes/mariner-dark.json` and locked theme-independent media subtitle tokens (white/yellow text, opaque/translucent backings, contrast bounds).
  - `BrowseAndDetailModelTests` -- browse pages, TV entry summaries, item/show/season detail decoding, browse request encoding, formatting helpers.
- `ItemDetailMetadataTests` -- additive `MediaItem` path/provider/needs-review/overrides decoding with legacy defaults, conditional detail rows from verified metadata and probe summaries, six-locale rating/votes/Mariner score labels, probe runtime/container/currency/language/region/provider formatting and cast/crew collapse limits at 8/6.
- `LibraryBrowseTests` -- video library exclusions, section library scoping and fallback resolution, verified `kind in` text-list filter encoding, pinned base-filter composition across paging/filters/sorts, six-locale show-count copy, compound multi-key sort and filter offset paging with dedupe for browse and favorites, favorites filter failure reset, and card action eligibility for movie, episode, music, missing, local-copy and show cards.
  - `NetworkClientCatalogTests` -- shows list query scoping (`library_id`, `limit`), show/season routes and related endpoint request shapes.
  - Store suites -- `BrowseStore` cursor/offset pagination/dedupe/filters, `ItemDetailStore` favorite rollback/auth expiry, `SeasonDetailStore`, preferences, downloads, parties, account, devices and supporting stores.
  - `PlaybackPlannerTests` -- direct-play container/codec/high-bit-depth rules, probe fallback, resume-position rules.
  - `AVPlaybackPlayerTests` -- generated silent WAV and corrupt local media exercise AVFoundation readiness, seeks, playback-rate pause/seek/resume behavior, native quality preference application/reset, time events, failures without exposing private media paths, observation replacement and teardown; a generated two-track AAC MP4 exercises installed audible options, effective selection readback, notification settlement and external media-selection refresh, and observer lifecycle covers item identity and invalidation cleanup.
  - `AVPlaybackPlayerTests` and `PlaybackSeekTests` exercise buffered HLS range boundaries, gaps, cancellation ownership, timeout and fresh-reader recovery, actual landing versus advancing playback, external pause and stale callbacks. Verify live playlist timing, PiP pause, interruptions and AirPlay on hardware; the closed simulator playlist does not establish live seek latency.
  - `PlaybackAudioTests` -- native audio options are limited to direct/offline sources and meaningful choices, effective language/foreign-audio resolution never falls back from an unknown effective option to technical track zero, pending selections settle from media-selection events, apply failures remain observable, stale menu state is rejected, duplicate labels receive localized ordinals, and audio observation drives settings updates; subtitle preference races and manual-choice fencing are covered alongside `SubtitleSessionTests`.
  - `SubtitleBurnInTests` -- verified burnable bitmap rules, explicit HLS-only selection with no sidecar text overlay, fresh-client reader re-mints anchored at content position, preserved pause/rate/quality/duration, backward-seek burn retention, clearing/text failure recovery, fallback to the previous stream mode, retry/revert ownership, suspended burn-clear overlay suppression, overlapping switch supersession, teardown cancellation, and rejection on direct/offline/party sources.
  - `PlayerExtrasPollerTests` and `PlayerStreamWaiterTests` -- per-session stubs exercise retry limits, cancellation, auth expiry, HLS warmup, progress and reader release.
  - Playback network tests -- technical info, playback-state GET/PUT/404/204, HLS session start/playlist/end, stream URL and media headers.
  - `PlayerExtrasModelsTests` -- WebVTT cue parsing/entities, marker skip windows, chapter contract decoding, chapter active-start selection with point-like/invalid ends and invalid starts, trickplay frame lookup, subtitle labels.
  - Subtitle concurrency tests compare synchronous and background results for timing, overlapping cues, markup and RTL text. Blocked processors in the session and management suites exercise cancellation and replacement while parsing or formatting is in flight.
  - `PlayerExtrasModelsTests` also checks cancellation during a multi-megabyte line scan and repeated entity decoding across cancellation boundaries.
  - `SubtitleSessionTests` -- WebUI solver parity (off/always/foreign_audio, exact language priority, prefer_forced, container default, forced fallback while off, non-servable exclusion), web language normalization, additive `TechnicalInfo.audioTracks` decoding and primary audio language, text/image/unsupported track kinds, session-only sync clamp/step and localized offset labels in six locales, style defaults and Reduce Transparency backing resolution, overlay geometry bounds for large text, overlapping same-item discovery and stale 401 isolation, manual selection during discovery, same-track retry, discovery/cue loading-failed-empty state transitions with retry, forced fallback waiting for loaded cues, stale track-list and WebVTT responses ignored across selections/items, current vs stale 401 handling, and sidecar cue timing across HLS window restarts and seeks.
  - `SubtitleManagementTests` -- subtitle search/preview/download/delete request shapes and candidate body, readable preview formatting without saving, candidate fps/language/downloads ordering and language helpers, store track/search/preview/download/delete states with quota and disabled mapping, cancellation, stale response and account-switch fencing, playback notification/callback refresh, and `PlayerSubtitleSession` in-place track refresh preserving selection and cue isolation.
  - `PlaybackRateTests` -- solo speed choices across direct, offline and HLS window restarts, rate preservation across pause/play/seek, party rate rejection/reset and offline network isolation.
  - `PlaybackQualityTests` -- verified server tier metadata, solo HLS automatic and preferred quality limits passed directly to the player boundary, preference preservation across HLS window restarts, reset on new items, unavailable tiers or single-tier sessions, hiding the selector without a meaningful alternative, no callbacks to unsupported player conformers, exclusion of party/offline/direct sources, and rejection of the unverified `source` tier.
  - Player extras network test -- subtitles list/VTT, markers, trickplay manifest 200/404 and next-up 200/204.
  - `NextUpOfferTests` -- deterministic clock ticks, immediate and disabled autoplay, dismissal on the final tick, failed preference writes, retry and stale authorization responses.
  - `DiscoveryModelsTests` -- search responses with people/suggestion, summary TV entries, genre keys with legacy-name fallback and paginated people decoding; `MediaFormattingLocalizationTests` covers all 32 canonical genre keys across six locales plus open-tail provider-label fallback.
  - Discovery network and store tests -- search/genres/people/person/browse-favorites endpoints and query encoding; `SearchStore` pagination/suggestion, `PeopleStore` loading and `FavoritesStore` loading. `SearchStoreTests` cover scope request types, unfiltered unpaginated People, client music filtering with raw offsets, filtered-empty pagination, people-only/tab-empty states, result counts, suggestions and pagination errors, cancelled searches/pages and stale out-of-order 200/401/422 responses.
  - `ThemeModelsTests` -- boot script JSON extraction, malformed script rejection, engine flag parsing, rgb component/trailing-junk validation, hex/rgb/rgba/var token resolution, scheme-aware light and dark fallback contrast, malformed/cyclic token fallback, long alias-chain and per-key cycle fallback, complete custom palette preservation, layout/capability retention and default-token fallback.
  - Theme network tests -- boot payload fetch, catalog listing, profile theme set/clear (including null `theme_id`) and `SessionStore.updateProfile` cache refresh.
  - `AppearanceStoreTests` -- theme/language observation without shell replacement, out-of-order responses, retired selection cancellation, account reset and session binding, picker override versus inherited-theme selection using the store catalog, deleted-override fallback to Server default, disabled-engine catalog/selection isolation, fresh direct catalog/selection boot initiation, concurrent boot coalescing, suspended-boot waiting with deterministic waiter handshakes, waiter and boot cancellation with retry, rebind isolation and failed-boot compatibility.
  - `LocaleTests` -- regional tag matching, weighted Accept-Language parsing, profile/device/server/fallback precedence, locale boot script parsing.
  - Locale network test -- `GET /api/v1/locale/boot.js` fetch and parse.
  - AppStrings completeness test -- every field of all six locale catalogues is non-empty and interpolation methods produce output, including chapter fallback titles, playback speed labels and localized quality limit labels/notes.
  - Preferences network test -- list, set and delete `interface.language` through `/api/v1/me/preferences`.
  - `PreferencesTests` -- typed preference values with bounds, derived `PlaybackPreferences`, numeric bound clamping and unknown one-of value normalization.
  - `PlaybackTimebaseTests` -- HLS/party timebase mapping, unknown-duration clamping and drift tolerance.
  - Locale placeholder parity test -- `%@`/`%d` placeholder sequences match English in all six catalogues.
  - `HomeStore`/`AccountStore`/`SmartPlaylistsStore` tests -- caching, refresh failure, language-driven Home replacement, profile/password/PIN flows, list CRUD and detail paging.
  - `PaginationRecoveryTests` and `StoreReentryTests` cover cancelled page requests, bounded retries, shared load waiters and reuse of loaded pages. Mac hosted checks exercise scroll visibility, short pages, keyboard retry focus and returning to Favorites after successful and rejected changes.
  - `StoreRequestOwnershipTests` and `CollectionPlaylistOwnershipTests` hold responses behind barriers to verify sorting, filtering, pagination, cancellation, overlapping edits, and session expiry and recovery in either response order.
  - `HomeSpotlightTests` -- playable resume ordering, up-next priority, UTC-day featured rotation and calendar boundaries, unplayable/music filtering, `videoFeed` row filtering and legacy accessors. `ContractTests` checks the availability fields.
  - `PartySSEParserTests` -- split UTF-8, line endings, multiline data, incomplete frames and recovery after malformed or oversized payloads.
  - `PartyReconnectRaceTests` and `PartyRoomStreamTests` -- cancellation and sleep-failure stops, callbacks that stop during resync or events, duplicate-room starts, late resync fencing across room switches, and streamed transport, live and chat events updating room detail.
  - `ViewerEventTests`, `ViewerEventStreamTests` and `ViewerEventCoordinatorTests` -- shared SSE event/data framing with CRLF/lone CR, multiline data, comments, byte bounds and malformed recovery; download, party presence, enrichment and server event parsing plus malformed payload drops; viewer stream request headers, 401 and 503 `Retry-After` mapping; exponential backoff with jitter, bounded attempts, unavailable state, open reset, single connection and cancellation; initial-open versus reconnect refetch; lifecycle-resume party ownership with in-run reconnect party refresh preserved; coalesced trailing refresh for downloads, home, activity and party discovery with row/error preservation; activity and devices never loaded before first use; stale auth and unauthorized once; store refresh hooks.
  - `ActivityStore`/`OnboardingStore`/`ShowDetailStore` and supporting store tests -- pagination, tour persistence, show detail, token-fenced first-episode lookup and retry (including paging past long seasons), season playable-episode/count state, devices, download options, genres, person detail. Activity tests cover the first-page read baseline, newest-timestamp with equal-second ID boundary, unread retention across later pages, historical-row non-arrival, first-page dedupe with raw server totals, cancelled initial-load recovery and refresh failure preservation; event catalog tests verify all 19 localized labels and six-locale counts.
  - `OnboardingShellParityTests` -- `OnboardingStore` keeps local completion unset until the preference save succeeds, retries after a failed save with the correct PUT body and leaves completion untouched on unauthorized expiry; `WelcomeTourProgress` covers five steps, clamping, last-step finish, RTL/LTR arrow direction and Escape; localized five-step tour, step-count and shell labels are checked in all six locales; shell party indicator state hides on unloaded, failed or rebound accounts and reports active room and live counts.
  - `PartyDiscoveryTests` -- active room selection (live before lobby), exact item matching, Home spotlight gating and start eligibility, detail eligibility, settled-layout gating, shell eligibility and single foreground refresh ownership, shared refresh coalescing with caller-refcount cancellation, final-caller cancellation and retry, stale refresh/apply fencing across account rebinds, newer auth expiry protection, monitor intervals/stops/rebind cancellation and cover-converting sheet gating.
  - `PartyDiscoveryLaunchTests` -- controlled-fixture launch and foreground ownership: standard Home has one refresh with one party request, shell-owned account and spotlight-less cases load once and refresh once, restricted profiles and unsettled appearances make zero party requests, shell foreground refresh retries failures and stops on auth expiry, and cancelling an in-flight shell refresh cancels the request and retries cleanly.
  - `PartyViewerParityTests` -- party chat scalar length clamping and validation, history/backfill silence, unread and toast transitions, four-toast cap and independent five-second expiry, reaction fly-over cap and 2.8-second expiry, seek hold end-runway clamp/landing/expiry, shared burn request tracking and verified burnable image-track filtering, presence/ready/watching rules, chat history ring bound and null-track `set_subtitle` encoding; paced outbox serializes text/reaction floors, retries throttled 429s with a bounded count, surfaces terminal errors without stalling queued sends, validates before sending and flushes callers on cancellation.
  - `RelatedTitlesStoreTests` -- movie-only genre filtering and 24-fetch/20-row limits with deduplication, music exclusion with zero requests and musical entries never surfacing, current-title/containing-show exclusions, library show-list requests (limit 21), namespace/genre/library cache identity, retry/auth/cancellation handling, no second request after cancellation or supersession, and stale-response fencing across item, show and season details.
  - `ServerAddressTests` and `RetryPolicy` tests -- explicit and inferred HTTP addresses including local hosts, saved server normalization, credential scoping and GET-only retries.
  - Artwork transport tests -- streaming byte ceilings (declared, streamed, exact boundary), oversized status mapping, no retry on oversized success, bounded retry (including oversized transient error bodies), cancellation and a representative chunked 1 MiB transfer.
  - Bounded and legacy response transport tests -- `BoundedResponseTransportTests`, `LegacyResponseTransportTests`, `MarinerResponseSpoolTests` and `MarinerLegacyDecodeGateTests` cover ordinary 16 MiB boundaries, 64 KiB error bodies, the provisional 128 MiB legacy delivered-byte cap for declared, unknown and lying lengths before writes, the 16 MiB memory-to-spill threshold, exact UUID spool names with owner-only protected files, directory and file locks, mapping and success unlink failure, malformed-name preservation, live foreign and in-process lock preservation, unlocked orphan recovery, simultaneous creation, cleanup on failures, overruns and partial cancellation, concurrent spill isolation, public network legacy seasons and summary preservation, card store preservation, serialized spilled decode work with waiter cancellation, and cancellation after synchronous decode releasing its permit exactly once.
  - Artwork loading is off-main-actor with downsampling, source pixel limits, byte ceilings, a four-slot FIFO concurrency window, cost-bounded cache, rendition/account partitioning and in-flight deduplication.
  - `PlaybackTimebaseTests` and `PlaybackProgressRecorder`/poller extraction keep playback helpers independent of SwiftUI views. `PlaybackPresentationGenerationTests` checks the monotonic source generation used to fence presentation readiness across load, source replacement, HLS restart, burn-in switches and retry.
  - `ArtworkPipelineTests` (simulator) -- account switching under saturation with non-cooperative loads, shared and last-consumer cancellation, queued cancellation recovery, transient retry and missing-poster recovery, rendition cache partitioning, byte and pixel budget rejection with recovery, off-main decode, deduplication and invalid data.
  - `MarinerTests` (simulator) -- `PlayerModel` local playback network isolation across ticks, retry, end and dismissal, offline resume prompt/start state with duplicate-tap and removed-copy fencing, current-copy saved-state validation, mismatched saved-state rejection, missing explicit-copy localized unavailability without online fallback, deterministic prompt-dismissal write isolation, offline speed controls, item-scoped subtitle selection state and Now Playing rate reporting, `ImageRenderer` snapshots for English/Arabic RTL, Dynamic Type/Easy Reading, GeometryReader/card components, accessibility labels and shared message states. `PlayerStartupFenceTests` covers solo first-frame readiness across HLS restart, replay, burn-in, retry, fallback and Next Up with real generated video and AVPlayerLayer replacement, stale queued KVO callbacks, intentional pause, later rebuffer, external AirPlay output, minimized startup presentation and new layers after minimize. `PartyLiveParityTests` covers party local volume/mute clamping and player application, the pure iPad party keyboard map, chrome label/symbol localization, subtitle track presentation helpers, lobby live-entry arrival/transition guards, localized genre/back-to-season/More-to-discover/personal-subtitle copy and rendered party controls, chapters, skip pill, subtitle overlay, episode back link, linked genre chips and wide Home cards in English and Arabic RTL. `HostedPartyRenderingTests` and `HostedDetailRenderingTests` mount production components in a real `UIWindow` through `UIHostingController` so UIKit sliders and horizontal rails are captured from the hosted hierarchy: they assert real sliders with no flattened placeholder pixels, subtitle cues outside measured top and bottom chrome at compact sizes and accessibility text, wrapping quality/speed notes, adaptive style option rows across widths and Dynamic Type sizes, populated collapsed and expanded cast/crew rails that size to card content without absorbing extra vertical space, and hosted party settings, detail and Home captures across English, Arabic RTL and Easy Reading. Onboarding snapshots render the save-in-progress and retryable failed-save tour states across all six locales.
  - `PlaybackEngineTests`, `PlaybackStateMachineTests`, `PlaybackSourceAndResumeTests`, `PlaybackProgressRecorderTests`, `PartyPlaybackSyncTests`, `PartyRoomStreamTests` -- fake-driven playback engine, media-item-validated source/resume planning, HLS ownership, offline network isolation, local offline resume seek/throttled/final progress without server writes, prompt-dismissal progress isolation, online progress reporting, party drift/resync/reconnect/end and auth expiry.
  - `PlaybackDirectFallbackTests` -- failed solo direct playback falls back once to a fresh anchored HLS session preserving paused/playing intent, rate, volume, quality caps and audio reset; fallback failure stops without looping and retains retry context; an HLS failure after fallback never loops; cancellation releases late session registrations; stale fallback failures cannot fail replacement sources; offline, party and unauthorized failures never fall back; and fresh HLS retry preserves initial failure anchor and volume.
  - `ResponsiveLayoutTests` -- verify usable column widths and single-column fallback for narrow windows, keyboard-reduced phone heights and accessibility text. `ResponsiveAuthRenderingTests` renders sign-in and onboarding across phone and iPad sizes, Arabic RTL and Easy Reading. `ViewRenderingTests` covers search tab/presentation states, activity and preferences presentation states alongside palette, card and message rendering. Check focus, mirroring and rotation continuity interactively.
  - `ThemeLayoutRolesTests` -- semantic resolution for every server theme layout role and capability; `ThemeLayoutRenderingTests` -- SwiftUI environment layout rendering.
  - `ContractTests` -- checked-in OpenAPI manifest and DTO fixtures including 0.4.3 summary cards, `episode_count`, genre keys, additive `TechnicalInfo.audio_tracks`/`AudioTrack` and unread optional `LibraryResponse.language`; `PerformanceTests` -- deterministic benchmark-style bounds and store state helpers.
  - `CollectionsAndActivityTests` -- collection summaries with membership probe and activity feed decoding.
  - `CollectionTargetTests` -- item/show collection targets and snake_case request encoding.
  - `DownloadsTests` -- download records/progress, options tiers/codecs/original, recommendation rules against verified technical summaries, burnable/servable subtitle choice labels, manager waiting/format/size/expiry metadata, safe temporary filenames, authenticated original-file staging with validation and cleanup, dialog store supplemental loading and cancellation, download manager refresh-error preservation and active polling stop, offline folder mapping, account-isolated per-download resume persistence, thresholds, protected atomic replacement, malformed entry ignoring, copy deletion with resume-destination validation and stale delete/resave generation fencing, rejection of late writes after sign-out and interrupted replacement recovery.
  - `DownloadPlaybackExportTests` -- shared `OfflineMediaProbe` valid synthetic WAV, unsupported MKV, corrupt, empty, missing, directory and non-local classification, cancellation-before-await and typed error classification; off-main on-demand playability validation with duplicate-probe coalescing, Observation updates, transient retry, invalidation cancellation and delete/resave generation fencing; row state requiring a playable verdict; unsupported original retention with localized export and playable-copy guidance in six locales; valid original relaunch validation; saved-copy export staging with zero extra network requests, temp cleanup and published-file preservation; export cancellation cleanup and local staging validation.
  - `DownloadStagingCleanupTests` -- failed local and network staging removes only owned UUID folders, pre-cancelled and invalid local exports preserve sources, replacement exports delete only the previous temporary copy, duplicate staging requests are ignored, unauthorized staging expires the dialog without leftovers, and prepared-copy replacement preserves an existing destination while removing part files on failure.
  - `DownloadStagingLifecycleTests` -- setup failures after folder creation remove owned folders, read-only chunked export copies observe cancellation between chunks and preserve sources, discard keeps staging active until an in-flight copy stops and blocks overlap, stale late attempts cannot replace the active share, and cleanup runs off-main, retries pending failures and logs without paths.
  - `DownloadStorageFailureTests` -- `LocalStorageFailure` classifies Cocoa and POSIX disk-full and local device failures including nested errors without reclassifying server, transport, cancellation or unknown errors; six-locale device guidance exposes no paths; transfer setup, chunk writes, staging allocation, export copy and validation, repository setup, resume writes and download rows map to typed storage guidance while preserving sources and cleaning staging.
  - `BrowseFilterTests` -- all 13 sort fields and both directions, compound token normalization and request encoding, every filter value type and clause matrix validation, AND/OR groups, server depth/width/list/range limits, persisted JSON decoding and unknown-rule preservation, clause removal, deterministic filter and sort drafts with validation/reset/applied count, six-locale labels, and `PeopleSearchStore` debounce, stale-result fencing and auth mapping.
  - `PartyAndPlaylistTests` -- room SSE event parsing, party detail merging/chat dedupe, saved filter decoding, smart playlist request encoding, and preservation of unknown, nested OR, malformed and duplicate saved rules while absorbing extended provider-score and range clauses.
  - `SmartPlaylistRuleTests` -- full server field/operator/value vocabulary encoding and parsing, recursive AND/OR group compilation with empty-clause dropping, nested group removal by group id, opaque rule and root-clause preservation, multi-key sort editing with unfamiliar tokens, id-resolving localized rule summaries, person id extraction, merged overview sorting, preview request encoding and store fencing, lookup person search/name resolution, and smart playlist detail/collection mutation error preservation.
  - Viewer management network tests -- profile update, password change and PIN override (rejection, expired bearer, failed validation and no credential replay), stats and device revocation.
  - Account, device and preference store ownership tests hold replies behind barriers to verify cancellation, overlapping writes, authoritative device refreshes and stale authorization handling.
  - `AccountViewerParityModelTests` and `PreferencesRegistryParityTests` -- avatar manifest keys and localized labels, stats loading/error/empty channels with preserved data, device platform/browser labels and the 90-second active-now window, duplicate-mutation fencing and authoritative revoke refresh superseding stale listings, server-ordered preference sections with raw unknown label/hint/option/source fallbacks, localized hints and language labels in six locales, optimistic write overlay and rollback with per-row errors, dependent-row disabling while autoplay is off, slider drafts that commit the latest drag or accessibility adjustment, and coalesced drag-like and rapid-tap writes that keep the latest value or roll back to the last confirmed snapshot.
  - Collections/activity/smart playlist network test -- collection CRUD + item/show membership, activity feed, smart playlist CRUD and items.
  - Party network test -- list/create/join/ready/start/chat/control/leave and SSE event stream parsing.
  - Store tests for `PreferencesStore`, `DownloadsStore` (local file materialize/delete) and `PartiesStore` (lobby actions, including polling that preserves an action error until the next action).

When adding a client method: add a fixture decode test + a request/response
test in the `Network` suite. When adding a pure view-model rule: put it in
`MarinerKit` or a testable app `lib` file and test it without SwiftUI.

## Native UI automation

`testDirectPlaybackAndRotation` and `testAdaptivePlaybackAndRotation` use
a one-minute moving H.264 pattern made by `scripts/verify/PlaybackFixture.swift`
with AVFoundation on macOS 26+. The loopback server requires each account's
bearer for media reads and its device token for progress writes. The direct
journey first injects a failed item lookup and checks that Retry and Close
are available without an unusable seek slider. Both journeys
pause, seek, rotate in both directions and close the player. The fixture
checks the saved seek and, for HLS, the authenticated master, variant, init
and fragmented MP4 requests plus release of the original reader. This does
not exercise a real server's transcode, redirects or physical-device routing.

Run `bash scripts/verify/ui-test.sh` on a Mac with an installed iOS simulator
runtime. CI runs it for each partition in `scripts/ci/ui_partitions.json`;
the final `verify` job validates the complete union. Fresh runners have no
local timing history. The partition membership balances measured XCTest time
across two lanes per job, with shorter journeys first to absorb cold launches.
When changing the roster, compare the planned lane loads against a full run
and recheck that the longest journeys do not start on cold simulators.
Use the script
rather than launching the `MarinerUITests` scheme directly: the runner checks
its simulator ID and fixture port before launching Mariner. The Python standard
library harness creates a fresh iPhone with private Keychain and defaults
per lane, binds separate ephemeral ports on `127.0.0.1`, and verifies device
deletion on exit. `MARINER_UI_LANES` defaults to two. The harness builds
and enumerates once per job and checks each result bundle with `xcresulttool`.
With multiple lanes the planner starts each simulator with its shortest
estimated case to leave room for cold launch within the normal timeout.
Serial runs keep the requested order. Timing history uses XCTest case
durations, excluding runner startup, and only affects scheduling. The
secondary simulator boots during compilation and discovery by default.
Set `MARINER_UI_PREBOOT=0` to diagnose startup contention. Each journey
still performs its own app and Keychain reset.
UI evidence counts completed XCTest durations for both passes and failures.
`process_overhead_seconds` measures invocation time outside those cases.
`unattributed_seconds` covers invocations without a usable duration, such as
timeouts. These totals sum work across lanes, not elapsed wall time.
Only this gate uses ad hoc simulator signing to exercise Keychain restore
without a developer team or provisioning profile (ADR-000).
No existing simulator is erased. Test-only viewer credentials and per-run
bearer and device tokens never require a Mariner installation.

The harness builds once, verifies Xcode's journey enumeration, then runs each
selected journey separately with a bounded per-journey timeout and streams
progress plus timeout diagnostics. A timed-out child is terminated with its
owned process group, not retried, and recorded as a failure; between journeys
the harness waits for the disposable simulator to finish booting, then removes
the app and resets the Keychain only on the simulator created for this run.
The owned simulator is deleted in `finally`.

First-launch login accepts the actual field placeholder as empty and checks
the typed address. Sign-out tests cancel, reopen and confirm in English and
Arabic, including the anchored iPad presentation.

Each UI journey uses isolated loopback fixture accounts with distinct bearer
and device tokens, event history, home state and Activity feed. Every journey
can run alone or in any order; each signs in through the real form, relaunches
to prove restoration, signs out through Account and relaunches to prove the
signed-out state and preserved server address. Run one journey with
`MARINER_UI_ONLY_TEST=testActivityPaginationFailureAndRetry bash scripts/verify/ui-test.sh`
(replace the suffix with any exact `SessionUITests` method name), or run a
local two-journey group with
`MARINER_UI_TESTS=testSignInRotationPreservesInputAndKeyboard,testSearchFailureAndRetry bash scripts/verify/ui-test.sh`.
Single and grouped selection verify only the accounts exercised by the
selected journeys, including journeys that switch or compare accounts, and
reject any touched unselected account. Full `--all` and CI reject these
selectors so release evidence always covers all 25 journeys. The fixture
independently verifies the ordered authentication events, injected failure and
retry requests, Activity page requests, device-credential mismatches, exact
password-change and follow-up session probe requests, and theme boot, catalog
and selection requests for each exercised account.

`testViewerSession` enters a loopback address in the real login form, checks
rejected credentials and successful sign-in, relaunches, opens Libraries and
Account, then relaunches in Arabic. Only authenticated `/auth/me` returns the
refreshed display name. The test checks selected tab persistence, reversed tab
positions, empty Home before restore, populated Home and movie actions after
restore, Arabic Home, sign-out and a final cold launch. Theme boot uses the
app's embedded fallback. The viewer fixture also exercises offline launch,
Downloads access, manual replay and failed and delayed tour writes. Skip
must dismiss without starting a second write.
`testErrorRecovery` rejects a wrong password while keeping the nonsecret
server and username input, recovers with the right password, then injects one
recoverable authenticated movie-detail failure (`422`) after restore and
proves the inline Try again action replaces the error with the loaded detail
and the fixture's technical summary (Direct play, H264, AAC) without a
supplemental technical-info error.
`testSignInRotationPreservesInputAndKeyboard` types nonsecret server and
username values plus a password, rotates to landscape and back, and asserts
the values, secure field and keyboard survive both rotations before signing
in. `testPopulatedRotationPreservesNavigation` restores a populated account,
pushes a movie from Libraries, and asserts the selected tab, navigation stack
and movie action survive landscape and portrait rotations. `testActivityPaginationFailureAndRetry`
loads the first 50 of 51 Activity entries without a Load more button, scrolls
to trigger a next-page request that returns `422`, checks that the inline
error preserves loaded rows, then taps Load more and checks the final entry appears
and pagination ends cleanly. `testPasswordChangeRejectionRetainsSession`
restores an account, submits a wrong current password in Account, and proves
the fixture's `PUT /api/v1/me/password` `401` is followed by a successful
`GET /api/v1/auth/me` probe, the inline invalid-password message appears,
the session stays signed in, and a relaunch still restores that account.
`testRestoreExpiryAllowsAnotherAccount` enters an account, relaunches so its
`GET /api/v1/auth/me` returns `401`, checks the expired-session notice on the
login screen, signs in a distinct second account with its own credentials,
asserts the second identity, relaunches to restore it, and signs out;
fixture checks reject cross-account device tokens and verify each account's
events and auth requests. `testThemeEngineDisabledAndLightOverride` restores
an account whose boot script disables the engine and asserts Account never
shows the appearance picker or requests `/api/v1/themes` or
`/api/v1/me/theme`; it then signs in an enabled account, selects Mariner
Light from the catalog, asserts the `PUT /api/v1/me/theme` payload and boot
refresh, relaunches, and asserts the profile override selection and light
theme remain. Both theme accounts have exact ordered boot, catalog and
selection request assertions.

The suite contains 25 independent journeys. The original 24 pass together on
iPhone; the library cover slow-response journey is prepared for its first
simulator run. Focused checks also passed on iPad Air 11-inch (M4) (session,
accessibility light/RTL and landscape rotation) and iPhone SE (3rd generation)
(session). The added journey accounts and exact fixture contracts are:

- `discovery` -- `testFavoritesGenresAndPeopleDirectory`: favorites sort,
  genre artwork/card, genre browse, and people multi-role filters, sort and
  list/grid toggles. Checks exact favorite, genre-browse and people request
  sequences.
- `credits` -- `testPersonDetailCreditsToolbarAndFilteredEmpty`: person
  detail header/credits, list toggle, sort, rating filter filtered-empty and
  Clear all, plus exact person and credits browse requests.
- `curator` -- `testCollectionsOverviewCRUDAndPicker`: merged collections
  and smart playlist overview, create and rename, item-detail picker,
  injected first add failure with inline error, picker reload, collection
  detail heading, filtered-empty recovery through Clear all, list toggle,
  remove, delete confirmation and authoritative
  collection/items state.
- `playlist` -- `testSmartPlaylistEditorAndDetail`: recursive editor
  rule/group add/remove, root AND/OR toggle, invalid Mariner score 150
  staying out of preview filters, valid 90, title rule, nested genre group,
  debounced preview counts, sort row, exact create payload, detail summary/
  auto badge/count/list toggle and confirmed delete.
- `downloader` -- `testDownloadsManagerMetadataAndActions`: waiting,
  preparing, ready expiry, failed and device metadata, first background
  refresh `422` preserving rows, distinct server and device progress chains,
  cancel, retry, validated offline playback after relaunch, Arabic RTL large
  text, delete confirmation and authorized local file staging request. The
  loopback fixture's `/control/home` hides a saved title from the downloader's
  feed. `/control/phase` separates permitted library detail and technical reads
  from offline playback and local Resume, which must not request those endpoints.
  The journey checks the title and Pause control before closing the resumed
  player. The fixture resets its controls on exit. Allow for the extra
  navigation when diagnosing runs near the 240-second invocation limit.
- `options` -- `testDownloadOptionsRecommendationAndErrors`: original
  recommendation for direct-play Interstellar, copy recommendation for
  matroska Dune, unsupported original retention with localized guidance and
  no Play offline action, restored export share sheet open/dismiss without a
  second source request or deleted saved copy, quality/subtitle/More options
  codec display, staged original `422` error handling and exact queued
  download payload.
- `prefs` -- `testPreferencesRegistryRollbackAndReset`: ordered sections,
  hints, sources, unknown section fallback, autoplay toggle disabling the
  next-up wait slider, committed slider draft, injected `422` forced
  subtitle write rollback with row error, successful retry and reset.
- `accounting` -- `testAccountProfileAvatarAndStats`: admin/no-limit copy,
  first post-restore stats `422` error, retry loading values and six-month
  chart, avatar picker labels and exact profile update.
- `guardian` -- `testAccountPinRejectionAndUnlock`: restricted profile
  copy, wrong PIN `401` followed by `GET /auth/me` session probe without
  sign-out, accepted PIN unlock and exact auth request order.
- `devices` -- `testDevicesRenameMergeAndRevoke`: device rename, merge
  confirmation, revoke, active-now metadata and authoritative refresh after
  each mutation.
- `a11y` -- `testAccessibilityLightRTLCapturesAndAudits`: populated light
  theme Home/Libraries/Detail/Account/Preferences captures and audits at
  Accessibility XL, followed by Arabic RTL populated captures/audits and a
  restored light-theme check. Verifies boot requests and catalog reads; the
  populated Preferences capture waits for the registry rows before auditing.
- `searcher` -- `testSearchFailureAndRetry`: injected search `422`, inline
  error, Try again and recovered show result.
- `library` -- `testLibraryCoverOpensImmediatelyUnderSlowResponse`: restored
  account opens a 1,250-title Cinema library (first page 40 unique titles,
  total 1250, `next_cursor` page continuation), performs one coordinate tap on
  a non-text area of the Cinema cover while the fixture holds the default
  `added_desc` library browse response until disconnect or timeout, asserts the
  pushed Cinema loading destination appears within 4 seconds, records the
  monotonic tap-through-XCTest-wait elapsed time, and asserts one back clears
  it. The fixture verifies exactly one `films` library browse request with the
  production default sort and limit 40, plus no item requests.
- `partier` -- `testPartyLobbyJoinLivePresenceAndEndedStates`: Home live
  room spotlight, live lobby presence, live join confirmation with injected
  room-full `422`, accepted join, membership retained across a detail poll,
  membership lost on a subsequent poll, ended on `404`, relaunch to the remaining lobby room, ready gate copy and
  disabled Start watching, accepted ready, live Start and Leave. The
  loopback fixture returns a finite empty room SSE stream so the lobby stays
  deterministic; live room event sync remains covered by `MarinerKit`
  (`PartyRoomStream`, `PartyTransportSync`, SSE parser) rather than this UI
  journey.
- `settings` -- `testPlaybackSettingsChaptersSpeedAndQuality`: adaptive HLS
  ladder quality preferences, speed selection, text subtitle selection with
  VTT cue, image-only disabled row, sync offset and reset state, embedded
  chapters/current-chapter selection, pause/seek persistence, close-player
  seek save and authenticated HLS resource/reader release checks.

The library journey's monotonic timing includes tap delivery, XCTest idle
waiting and one-second element polling, so it is an upper bound on tap-to-loading
acknowledgement, not true display latency. Measure first usable rows separately
on device with signposts or visible-frame capture around the tap handler,
navigation appearance, `BrowseStore` row publication and first visible row
layout; keep server preparation and device rendering reported apart.

Every new journey signs in through the form, restores its isolated account
by relaunch where applicable, signs out through Account and relaunches to
check the signed-out state and preserved server address. `verify()` validates
exactly the accounts owned by the selected journeys (all 27 in `--all` full
runs), including exact session lifetimes, auth/theme/activity requests,
credential isolation and each selected account's server-side mutation, read
and failure contracts; it rejects missing selected accounts and any touched
unselected account. Playback assets and grouped postconditions are evaluated
for the selected journey set, not a single global mode.

The journeys save named XCTest screenshot attachments: Sign in, Home, Movie,
Libraries, More, Search, Show, Season, Account, Arabic Home, Sign In Error,
Recovery Signed In, Title Error, Title Recovered, Sign In Landscape, Sign In
Portrait Restored, Libraries Populated, Movie Before Rotation, Movie Landscape,
Movie Portrait Restored, Libraries Restored, Library Loading, Activity Loaded, Activity
Pagination Error, Activity Pagination Recovered, Direct Player Paused, Direct
Player Landscape, Player Preparation Failed, Adaptive Player Paused, Adaptive
Player Landscape, Password Rejected, Password
Session Retained, Expiring Account Signed In, Session Expired, Second Account
Signed In, Second Account Restored, Theme Engine Disabled, Theme Picker, Light
Theme Selected, Light Theme Restored, Favorites, Favorites Sorted, Genres,
Genre Browse, People Grid, People List, Person Credits List, Person Filtered
Empty, Collections Overview, Collections Renamed, Add To Collection Error,
Add To Collection Selected, Collection Detail List, Collection Detail,
Collection Delete Confirmation, Collections After Delete, Smart Playlist
Editor, Smart Playlists Populated, Smart Playlist Detail, Smart Playlist List,
Smart Playlists Empty, Downloads Manager, Downloads Refresh Error, Downloads
Local Saving, Downloads Save Cancelled, Downloads Manager Saved, Downloads
Arabic RTL Large Text, Downloads Arabic RTL Actions, Downloads Offline Playback, Download Delete
Confirmation, Downloads Manager Updated, Download Options Original
Recommended, Download Options Original Unsupported, Downloads Original
Unsupported, Original Export Share Sheet, Download Options Copy Recommended,
Original Download Error, Download Options Copy Details, Download Queued,
Preferences Registry,
Preferences Next Up Disabled, Preference Rolled Back, Preferences Reset,
Account Stats Error, Account Stats Loaded, Avatar Picker, Account Profile
Updated, PIN Rejected, PIN Unlocked, Devices, Devices Updated, Accessibility
Light Home, Accessibility Light Libraries, Accessibility Light Detail,
Accessibility Light Account, Accessibility Light Settings, Accessibility RTL
Home, Accessibility RTL Libraries, Accessibility RTL Detail, Accessibility
RTL Account, Search Error, Search Recovered, Playback Settings, Playback
Subtitles Chapter, Playback Settings Persisted, Party Home Spotlight, Party
Live Lobby, Join Live Confirmation, Join Live Error, Party Live Member, Party
Membership Lost, Party Ended, Party Home Lobby Spotlight, Party Ready Gate,
Party Everyone Ready, Party Started Live. Inspect
`.build/verify-logs/ui-test-xcodebuild.log` and the result bundle under
`.build/verify-logs/ui-evidence/<run-id>/results/` for failures and attachments.
This keeps every journey outside Xcode's rotating test logs. Export
attachments from a result bundle with
`xcrun xcresulttool export attachments --path <bundle.xcresult> --output-path <directory>`.
It opens a recent title directly from Libraries and navigates from a real
search query to the episode list. The login rendering test snapshots the
content inside the scroll view; XCUITest exercises the system text fields and
keyboard. By default artwork requests exercise the missing-art fallback. For a
local visual review set `MARINER_UI_ART` to a directory of JPEGs: `0.jpg`
(backdrop) and `6.jpg`, `7.jpg`, `8.jpg`, `10.jpg`, `11.jpg` (posters in
fixture order). `1.jpg` and `3.jpg` illustrate the test series and `12.jpg` is
a cast portrait. The loopback fixture serves only those files to the
authenticated simulator. `MARINER_UI_MODEL` selects an exact installed
simulator device type by name.

`performAccessibilityAudit` checks descriptions and traits on login and both
localized Libraries screens, plus clipped text on Libraries. The single-line
login fields trigger potential clipping reports for larger text on iOS 27.3.
The final launch checks actual username field height growth at Accessibility XL;
visual clipping still needs manual review. Manual VoiceOver traversal,
contrast, large text and physical-device interaction still need review.

The PIN recovery journey checks the corrected input and waits for the
Unlock button to settle after number-pad animation before tapping it.

## macOS v1-RC development candidate

`MarinerMac` is a native macOS 15 development candidate in the same project.
It implements the full native development scope in ADR-017: native sidebar,
toolbar and menu commands; sign-in, account and Settings; Hearth Home and
authenticated artwork; library browse/search with recursive filters and
sorting; details, seasons, episodes and favorites; integrated solo playback
with resume, direct play, anchored HLS fallback, full screen, trickplay,
Picture in Picture and AirPlay integration, settings and Next Up; downloads
with account-scoped local copies, offline playback and recovery; collections
and smart playlists; watch parties; genres, people and Activity; onboarding,
Help tour replay; themes, six locales with RTL and Easy Reading.

The candidate is a locally ad hoc signed development build for Nour's testing,
not distribution signed or notarized. It runs in App Sandbox with the network
client entitlement, so no Apple Developer team or provisioning profile is
needed.

```sh
bash scripts/verify/macos-build.sh   # Debug build + ad hoc signature/entitlements
bash scripts/verify/macos-test.sh    # hosted Swift Testing suite
open .build/DerivedDataMac/Build/Products/Debug/MarinerMac.app
```

You can also open `Mariner.xcodeproj`, choose the `MarinerMac` scheme and **My
Mac**, then press Run.

### Automated coverage

`macos-build` verifies compiler warnings are absent, the built `MarinerMac.app`
is a valid ad hoc signature with no team identifier and carries
`com.apple.security.app-sandbox` plus `com.apple.security.network.client`.
Local `macos-test` builds use a checkout-specific directory under
`~/Library/Developer/Xcode/DerivedData` so launching the test host does not
require access to a checkout on the Desktop. The gate prints the path; test
results are under `Logs/Test` there. GitHub Actions retains the in-tree
`.build/DerivedDataMacTests` location for artifact collection.

Run `macos-test` in an unlocked GUI session. A reported screen lock fails
preflight. The hosted mini-player tests require an accessible window and
working controls; bitmap captures alone cannot satisfy interaction checks.
To repeat the transport check, run the following and verify 20 repetitions
in the result bundle. The selector includes the method parentheses.

```sh
xcodebuild -project Mariner.xcodeproj -scheme MarinerMac -destination 'platform=macOS' \
  '-only-testing:MarinerMacTests/MacMiniPlayerTests/hostedMiniPlayerControls()' \
  -test-iterations 20 test
```

`macos-test` launches the hosted app and runs `MarinerMacTests` in Swift
Testing with warnings treated as failures. Hosted coverage includes:

- Packaged resources: `MacResourceTests` verifies bundle identity
  (`com.marinerhq.marinermac`), macOS 15 minimum version, ATS self-hosted HTTP
  policy, all six localized `NSLocalNetworkUsageDescription` prompts, the
  privacy manifest (`CA92.1`), the loaded `PortLight` asset, the valid
  multi-representation `AppIcon` and an isolated-service Keychain round trip.
- Shell, session and appearance: restored session validation and expiry,
  foreground viewer events, reconnect refresh, unsupported server fallback,
  profile restrictions and stale-session protection,
  server-address memory, cleartext warning, theme boot gating and selection,
  language preference and RTL resolution, Easy Reading and type-scale metrics,
  single-window minimum/default sizes, sign-in form, native menu command
  availability and hosted root/shell rendering across desktop, minimum,
  Arabic RTL and Easy Reading scenarios. `MacToolbarLayoutPolicyTests` and
  `MacToolbarRTLGeometryTests` check the toolbar slot policy, hosted `NSToolbar`
  item order and geometry for sidebar, Back, Search, Refresh, filter, sort and
  view actions in English LTR and Arabic RTL at desktop and minimum widths,
  single Back control, and Command-[ detail dismissal.
- Shared app surfaces with stub transport: Home spotlight and artwork loader,
  library sidebar policy, browse and favorites stores, recursive filter drafts
  and keyboard navigation, detail watch and season flows, collections and
  smart playlists, genres/people/person credits/Activity, downloads manager
  and offline restore/recovery, party discovery/lobby/live model/chat,
  account profile/avatar/stats/PIN/password/devices/sign-out, registry
  Preferences, and onboarding first-run/replay. `MacDownloadsViewTests` checks
  localized preparation failures in all six locales. Hosted detail tests exercise
  subtitle management, related-title navigation and expiry. Artwork tests
  scroll nested rails and grids, check offscreen image release, and send
  pointer events through artwork to the card. Tests include localized and
  RTL/accessibility-size rendering checks.
- Solo player: model adapters over the shared engine with fake player/service
  boundaries for resume, direct-to-HLS fallback, fresh HLS retry, Next Up,
  trickplay, subtitles and offline network isolation; real local AVPlayer
  tests using generated silent WAV media and durable per-copy resume; window
  focus and full-screen notification handling with test windows; fake-driven
  Picture in Picture capability checks; keyboard mapping; Now Playing
  metadata; and player chrome/settings rendering in dark, light, RTL and Easy
  Reading. `MacPlayerPolishTests` cover compact leading volume placement and
  anchored panel geometry, auto-hide and accessibility guards, single timeline
  layout, localized loading status and fullscreen hide/double-click behavior.
  Hosted startup tests use generated video to check layer replacement during
  minimize, disabled early transport and observer cleanup. `MacDetailJourneyTests`
  exercise independent cast and crew expansion, narrow layouts, focus return
  and localized controls across six locales;
  `MacPlayerSystemAndInputTests` also covers real `NSButton`/`NSSlider`
  activation and arrow handling over transport shortcuts, bridge updates that
  preserve focused controls, and two-controller full-screen replacement with
  late exit callback and fallback-timer fencing;
  iOS `PlayerPolishTests` cover shared chrome visibility, solo/party volume,
  keyboard routing, compact layouts, loading and captures.
  `PlayerSessionLifecycleTests` blocks final writes to verify immediate
  dismissal, account-scoped Home refresh, repeated close, offline isolation
  and same-episode resume ordering after Next Up.
  `MiniPlayerTests` and `MiniPlayerRenderingTests` cover the shell-owned iOS
  session, route-launcher pop, minimize/expand continuity, offline isolation,
  Next Up suspension, PiP handling and hosted English/Arabic/compact captures;
  `MacMiniPlayerTests` cover the equivalent macOS session, window-controller
  suspend/resume, session replacement, auth/close cleanup, mini-player layout
  and hosted captures. Gated Mac lifecycle tests prove same-title online
  replacement waits for final progress and resume freshness, Next Up active
  episode barriers, unrelated, offline and validated local-copy starts remain
  unblocked, HLS teardown drains, closing a waiting replacement cancels its
  pending start without late loads, cross-account teardown and Home refresh
  scopes stay isolated, and minimized Next Up holds its countdown and autoplay
  preference changes before expanding resumes one countdown on the same offer.
  `MacHomeSheetPlaybackAndValidationTests` and
  `MacHomePartyPollingGatingTests` cover stale and active Home and Downloads
  play actions behind real sheets for generic, explicit server and offline
  routes, deliberate sheet actions, and Home offline validation and party
  polling pausing for sheets and inactive scenes before resuming once.
  The direct, adaptive and offline Downloads journeys
  exercise mini-player transitions on iPhone and iPad. Fixture checks include
  authenticated release of the single adaptive reader on minimized sign-out
  and no playback requests for offline media. `SessionSignOutOrderingTests`
  covers delayed cleanup, failure, timeout and replacement.

The Debug test host checks `XCTestBundlePath` before constructing the app
model and opens an inert window. This keeps normal startup from restoring a
saved Keychain session or contacting its server. Synthetic sessions use
temporary download directories and isolated defaults suites. Tests use
stubbed transport and locally generated media; they need no real account.

### Manual and hardware validation still open

Hosted tests do not replace real system or distribution validation. Before
this candidate is treated as distribution ready, complete:

- Real Mariner server and real media smoke: sign-in over HTTP/HTTPS, Hearth
  Home and artwork, browse/search/filters/sorting, detail/favorites/collections/
  smart playlists, direct playback and HLS fallback with resume, subtitles,
  chapters, trickplay, Next Up, downloads save/offline/delete/recovery and watch
  parties across accounts.
- Native full-screen Space transitions: entering and exiting real macOS full
  screen while playback continues, with chrome and focus restored on close,
  including replacing or minimizing a full-screen player while its exit is in
  flight so the successor keeps full-screen capability and the final close
  restores the shell's window behavior and responder.
- Picture in Picture and AirPlay: starting/stopping a real PiP window, routing
  to a real AirPlay receiver, Now Playing/remote commands and audio route
  changes.
- VoiceOver and visual review: traversal, labels, contrast, six locales and
  Arabic RTL, themes, Easy Reading and accessibility text sizes, minimum
  window size, menus and keyboard focus, including Full Keyboard Access focus
  on player buttons and sliders to confirm Space activates and arrows adjust
  the focused control instead of transport shortcuts. There is no macOS
  XCUITest target; hosted view journeys do not prove real pointer, keyboard or
  VoiceOver behavior.
- Release signing and notarization: Developer ID/distribution signing,
  notarization and packaging remain future work. The ad hoc candidate is not a
  distribution release.

Interactive smoke checks use a real local Mariner server with the steps below;
on the Mac enter `http://localhost:7797` for a server on the same Mac.

## Local device signing

1. Sign in with your Apple Account in Xcode > Settings > Accounts.
2. Create `Local.xcconfig` beside `project.yml`. Add one line, replacing
   `YOURTEAMID` with your ten-character Apple team ID:
   ```xcconfig
   MARINER_DEVELOPMENT_TEAM = YOURTEAMID
   ```
3. Open `Mariner.xcodeproj`, choose the Mariner scheme and your connected
   iPhone or iPad, then press Run. Automatic signing handles provisioning.

Git ignores `Local.xcconfig`. The app's `Config/Signing.xcconfig` includes it
optionally for device signing. No project regeneration is needed. Simulator
builds work without a team. Selecting a team in the project editor instead
writes personal settings directly into the tracked project.

The macOS `MarinerMac` v1-RC development candidate needs no local signing
team: it uses ad hoc local signing and sandbox entitlements from
`MarinerMac/Resources` (ADR-017). Distribution signing and notarization are
not part of this development build.

## App / simulator checks

`ios-build` proves compilation only. Before declaring a UI feature done, smoke
test it. Beyond the loopback playback journeys, real-server direct/HLS playback,
actual ABR variant selection under a
preferredMaximumResolution/preferredPeakBitRate preference, header propagation, background audio,
AirPlay, Picture in Picture and lock-screen commands need a physical device,
a real Mariner server with playable media and (for AirPlay) a receiver, so
they remain manual release checks:

```sh
# open the project (choose an iPhone simulator and Run)
open Mariner.xcodeproj

# or from the CLI with a booted simulator:
xcodebuild -project Mariner.xcodeproj -scheme Mariner \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath /tmp/mariner-ios-derived CODE_SIGNING_ALLOWED=NO build
xcrun simctl boot 'iPhone 18 Pro'
xcrun simctl install booted /tmp/mariner-ios-derived/Build/Products/Debug-iphonesimulator/Mariner.app
xcrun simctl launch booted com.marinerhq.mariner
xcrun simctl io booted screenshot /tmp/mariner.png

# macOS v1-RC development candidate (ad hoc signed, no team):
xcodebuild -project Mariner.xcodeproj -scheme MarinerMac \
  -destination 'platform=macOS' -derivedDataPath .build/DerivedDataMac build
open .build/DerivedDataMac/Build/Products/Debug/MarinerMac.app
```

Local server: run the [Mariner server](https://github.com/mariner-hq/mariner)
from its repository, using its Docker container (`mariner` on `:7797`, plain
HTTP) or `cargo run`. The server field starts empty and remembers the last
successful sign-in. Enter `http://localhost:7797` for a server on the Mac
when using the simulator, and for the macOS candidate running on the same
Mac. Physical devices need the Mac's LAN IP and [local device signing](#local-device-signing).
