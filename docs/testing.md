# Testing and verification harness

`mariner-ios` mirrors the server repo's engineering harness: ADRs in
`.agents/decisions/` with real executable guards, and a scoped verification
orchestrator in `scripts/verify.sh` with standalone gates in `scripts/verify/`.

## Run verification

```sh
bash scripts/verify.sh          # scoped to changed paths vs HEAD
bash scripts/verify.sh --all    # everything (release gate)
bash scripts/verify.sh --list --scope=app
bash scripts/verify.sh --only=kit-test
bash scripts/verify.sh --skip=ios-build
bash scripts/verify.sh --base=origin/main
```

Scopes are detected from changed paths (staged + unstaged + untracked):

| Changed path | Gates |
|---|---|
| `.agents/**`, `docs/**`, `AGENTS.md`, `README.md`, `scripts/**` | `guards` (always) |
| `Packages/MarinerKit/**` | `guards`, `kit-test` |
| `Mariner/**` | `guards`, `ios-build` |
| `project.yml`, `Mariner.xcodeproj/**` | `guards`, `ios-build`, `project-drift` |

`--scope=kit|app|docs|all` forces a scope. `--only=` / `--skip=` override
selection by gate name. Logs land in `.build/verify-logs/` (gitignored).

## Gates

| Gate | Script | What it proves |
|---|---|---|
| `guards` | `scripts/verify/guards.sh` | ADR front-matter/index/enforcement clean (`adr.py check`) + every declared guard passes (`scripts/adr/run-guards.sh`) |
| `kit-test` | `scripts/verify/kit-test.sh` | Swift Testing suite in `Packages/MarinerKit/Tests` passes with Xcode's Swift toolchain |
| `ios-build` | `scripts/verify/ios-build.sh` | `xcodebuild` builds the `Mariner` scheme Debug for `generic/platform=iOS Simulator` with `CODE_SIGNING_ALLOWED=NO`; compiler warnings fail the gate |
| `ios-test` | `scripts/verify/ios-test.sh` | runs the `MarinerTests` Swift Testing bundle (artwork pipeline and SwiftUI rendering smoke tests) on an available iPhone simulator with warnings as failures |
| `coverage` | `scripts/verify/coverage.sh` | runs `swift test --enable-code-coverage` and enforces at least 65% MarinerKit line coverage via `llvm-cov` |
| `release-build` | `scripts/verify/release-build.sh` | `xcodebuild` compiles the `Mariner` scheme in Release for a generic iOS device with signing disabled; compiler warnings fail the gate |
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
| 000 | `adr-000.sh` | Swift 6 / strict concurrency settings, platform floors, no committed user state |
| 001 | `adr-001.sh` | local MarinerKit package for iOS/macOS/tvOS, app depends on it, kit stays free of UIKit/AppKit |
| 002 | `adr-002.sh` | URLSession/URLRequest/auth headers only in `MarinerKit/API`; credential host scoping; contextual 401 mapping; TLS hint |
| 003 | `adr-003.sh` | Keychain device-only persistence, no secrets in UserDefaults/@AppStorage, no persisted password, single SessionStore authority |
| 004 | `adr-004.sh` | test target exists, Swift Testing only, no skipped/focused tests, key symbols exercised |
| 005 | `adr-005.sh` | no raw colour literals outside `MarinerPalette`; palette parity test; Port Light mark; required tokens |
| 006 | `adr-006.sh` | PascalCase source names, no Utils/Helpers/Common, no `try!`/`as!`/`fatalError`/`print`, 800-line budget |
| 007 | `adr-007.sh` | no remote Swift packages or suppressed warnings |
| 008 | `adr-008.sh` | verify.sh + all gates exist, executable and wired with required flags |
| 009 | `adr-009.sh` | ADR index current, required docs present, README/AGENTS link the decision record, no em dash character (U+2014) or entity forms anywhere |

ADR-010 (accessibility and platform idioms) is `status: policy`:
reviewed, not machine-enforced.

## Unit tests (`MarinerKit`)

- Framework: **Swift Testing** (`import Testing`, `@Suite`, `@Test`,
  `#expect`, `#require`). No XCTest unless an ADR allows it.
- Run: `swift test --package-path Packages/MarinerKit` (or
  `bash scripts/verify/kit-test.sh`).
- Network stubbing: `MockURLProtocol` + `makeStubURLSession()` +
  `RequestBox`. The stub handler is process-global, so **all** network/session
  tests live inside one `@Suite("Network", .serialized)` container, split across
  `NetworkClientTests.swift`, `NetworkStoreTests.swift` and
  `NetworkSessionStoreTests.swift` extensions; reset the handler with
  `defer { MockURLProtocol.setHandler(nil) }`.
- Suites today:
  - `ServerAddressTests` -- scheme defaulting, path prefix, query/fragment trimming, rejection.
  - `ModelDecodingTests` -- real-shaped auth + home fixtures, `LibraryEntry` discrimination, progress invariants.
  - `NetworkTests/ClientTests` -- login request/body/device-cookie extraction, bearer + device headers, base-path resolution, 401 (session vs login credentials), 429 Retry-After, 422 server message, TLS mismatch hint, external image credential isolation.
  - `NetworkTests/SessionStoreTests` -- sign-in/persist/sign-out, invalid address rejection, restore, validation refresh, expiry clearing, offline retention.
  - `MarinerPaletteTests` -- hex parity of every baseline token with `themes/mariner-dark.json`.
  - `BrowseAndDetailModelTests` -- browse pages, TV entry subtrees, item/show/season detail decoding, browse request encoding, formatting helpers.
  - `NetworkTests/StoreTests` -- `BrowseStore` cursor/offset pagination, dedupe, sort reset; `ItemDetailStore` favorite rollback/auth expiry; `SeasonDetailStore` episode paging.
  - `PlaybackPlannerTests` -- direct-play container/codec/high-bit-depth rules, probe fallback, resume-position rules.
  - Playback network tests -- technical info, playback-state GET/PUT/404/204, HLS session start/playlist/end, stream URL and media headers.
  - `PlayerExtrasModelsTests` -- WebVTT cue parsing/entities, marker skip windows and chapter sorting, trickplay frame lookup, subtitle labels.
  - Player extras network test -- subtitles list/VTT, markers, trickplay manifest 200/404 and next-up 200/204.
  - `DiscoveryModelsTests` -- search responses with people/suggestion, genres and paginated people decoding.
  - Discovery network and store tests -- search/genres/people/person/browse-favorites endpoints and query encoding; `SearchStore` pagination/suggestion, `PeopleStore` loading and `FavoritesStore` loading.
  - `ThemeModelsTests` -- boot script JSON extraction, malformed script rejection, hex/rgb/rgba/var token resolution and default-token fallback.
  - Theme network tests -- boot payload fetch, catalog listing, profile theme set/clear (including null `theme_id`) and `SessionStore.updateProfile` cache refresh.
  - `LocaleTests` -- regional tag matching, weighted Accept-Language parsing, profile/device/server/fallback precedence, locale boot script parsing.
  - Locale network test -- `GET /api/v1/locale/boot.js` fetch and parse.
  - AppStrings completeness test -- every field of all six locale catalogues is non-empty and interpolation methods produce output.
  - Preferences network test -- list, set and delete `interface.language` through `/api/v1/me/preferences`.
  - `PreferencesTests` -- typed preference values with bounds, derived `PlaybackPreferences`.
  - `PlaybackTimebaseTests` -- HLS/party timebase mapping, unknown-duration clamping and drift tolerance.
  - Locale placeholder parity test -- `%@`/`%d` placeholder sequences match English in all six catalogues.
  - `HomeStore`/`AccountStore`/`SmartPlaylistsStore` tests -- caching, refresh failure, profile/password/PIN flows, list CRUD and detail paging.
  - `ActivityStore`/`OnboardingStore`/`ShowDetailStore` and supporting store tests -- pagination, tour persistence, show detail, devices, download options, genres, person detail.
  - `ServerAddressTests` and `RetryPolicy` tests -- cleartext warning classification, credential scoping and GET-only retries.
  - Artwork loading is off-main-actor with downsampling, cost-bounded cache and in-flight deduplication.
  - `PlaybackTimebaseTests` and `PlaybackProgressRecorder`/poller extraction keep playback helpers independent of SwiftUI views.
  - `MarinerTests` (simulator) -- off-main artwork decode/cache/dedupe/invalid-data tests and `ImageRenderer` smoke tests for Login and shared message states.
  - `CollectionsAndActivityTests` -- collection summaries with membership probe and activity feed decoding.
  - `CollectionTargetTests` -- item/show collection targets and snake_case request encoding.
  - `DownloadsTests` -- download records/progress, options tiers/codecs/original, offline folder mapping.
  - `BrowseFilterTests` -- clause/group filter encoding and browse request filter inclusion.
  - `PartyAndPlaylistTests` -- room SSE event parsing, party detail merging/chat dedupe, saved filter decoding, smart playlist request encoding.
  - Viewer management network test -- profile update, password change, stats, devices/revoke, PIN override 401 mapping.
  - Collections/activity/smart playlist network test -- collection CRUD + item/show membership, activity feed, smart playlist CRUD and items.
  - Party network test -- list/create/join/ready/start/chat/control/leave and SSE event stream parsing.
  - Store tests for `PreferencesStore`, `DownloadsStore` (local file materialize/delete) and `PartiesStore` (lobby actions).

When adding a client method: add a fixture decode test + a request/response
test in the `Network` suite. When adding a pure view-model rule: put it in
`MarinerKit` or a testable app `lib` file and test it without SwiftUI.

## App / simulator checks

`ios-build` proves compilation only. Before declaring a UI feature done, smoke
test it. AVPlayer direct/HLS playback, header propagation, background audio,
AirPlay, Picture in Picture and lock-screen commands need a physical device,
a real Mariner server with playable media and (for AirPlay) a receiver, so
they remain manual release checks until a test fixture is available:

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
```

Local server: run the [Mariner server](https://github.com/mariner-hq/mariner)
from its repository, using its Docker container (`mariner` on `:7797`, plain
HTTP) or `cargo run`. The login screen default server is
`http://localhost:7797`; the simulator shares the Mac's `localhost`. Physical
devices need the Mac's LAN IP and a signing team in Xcode.
