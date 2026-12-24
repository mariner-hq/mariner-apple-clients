# Mariner for Apple platforms architecture

## Layers

```
MarinerMac (macOS 15 native development RC candidate, SwiftUI, ad hoc signed)
  App/          App model, root routing, scene chrome, native menu commands
  Design/       Authenticated artwork loader and macOS presentation helpers
  Features/     Auth, Home, Library, Browse, Detail, Search, Collections,
                Discovery, Downloads, Party, Player, Account, Settings,
                Activity, Onboarding
  Resources/    Info.plist, sandbox entitlements, privacy manifest,
                localized prompts, PortLight and macOS AppIcon assets
        │
        ▼
Mariner (iOS app, SwiftUI)
  App/          MarinerApp, RootView, MainTabView, AppRoute
  Features/     Auth, Home, Libraries, Browse, Detail, Search, Collections,
                Downloads, Party, Player, Account, Activity, More, Meta,
                Onboarding, Shared UI
  Design/       MarinerComponents, MarinerTypography, EasyReadingModifier
        │
        ▼
MarinerKit (shared Swift package -- iOS / macOS / tvOS)
  API/          MarinerClient extensions per resource + redirect policy,
                MarinerError, ServerAddress
  Models/       DTOs mirroring the server OpenAPI shapes + pure derivation rules
  Session/      SessionStore (@Observable @MainActor), KeychainSessionPersistence
  Stores/       HomeStore, BrowseStore, detail stores, PreferencesStore,
                CollectionsStore, SmartPlaylistsStore, DownloadsStore,
                PartiesStore, PartyDiscoveryStore, ActivityStore, ThemeStore,
                LanguageStore, AccountStore and more
  Design/       MarinerPalette + MarinerTypography semantic tokens
  Localization/ Complete typed catalogues generated from catalog.json + locale resolver
  Diagnostics/  Category os.Logger instances (no secrets)
```

Decisions behind this layout are recorded in `.agents/decisions/` (read the
[ADR index](../.agents/decisions/README.md) first). Key rules:

- **ADR-001** -- one repo, shared `MarinerKit` core, per-platform app targets
  (iOS first; macOS/tvOS are additive targets).
- **ADR-002** -- `MarinerClient` is the only networking boundary; bearer auth,
  host-scoped credentials, typed errors, mirrored OpenAPI DTOs.
- **ADR-003** -- `SessionStore` owns session state; secrets live only in the
  device-only Keychain; optimistic restore validated once; contextual 401s.
  `SessionStore` distinguishes an unsaved sign-in from an outdated cached
  profile. Dismissing a warning hides it without changing persistence status.
  Retry saves the current session locally. Both actions check the session
  and warning identities so a retired banner cannot affect a newer login.
- **ADR-005** -- `MarinerPalette` semantic tokens are the only colour source.
- **ADR-006** -- feature folders, views coordinate, `@Observable @MainActor`
  stores own async state, Swift safety rules (including no force unwraps).
- **ADR-008** -- change-scoped verification via `scripts/verify.sh`; see
  [testing.md](testing.md).
- **ADR-011** -- Dynamic Type typography tokens, 44pt targets and reduce-motion
  handling.
- **ADR-012** -- offline copies are account-scoped, path-safe, protected and
  retained across sign-out for the same server and account.
- **ADR-014** -- privacy manifest, six localized InfoPlist strings and a
  Release device build gate wired into verification and CI.
- **ADR-017** -- macOS 15 `MarinerMac` v1-RC development candidate, ad hoc
  local signing, sandboxed networking, shared resources, hosted test gates and
  the local ad hoc validation boundary.

- **Pages/views coordinate.** `HomeView`, `LibrariesView`, the detail pages
  and `AccountView` render from shared stores; cards (`PosterCardView`,
  `WideCardView`, `SpotlightCardView`), `DetailHeroView`, `DetailSectionView`,
  `CastCrewSectionView`, `EpisodeRowView` and `SeasonRowView` are reusable
  presentational views. Navigation is value-based through `AppRoute` and one
  `.marinerDestinations(client:)` registration per tab stack.
- **Shared store mechanics.** `StoreLoadState`, `StoreOutcome`,
  `StoreOperation` and `StorePagination` standardize loading/mutation/error
  channels and ordered dedupe across stores. Incremental listings retain a
  `StoreMembership` index for each visible list instead of scanning previous
  pages on every append. Replacing or clearing the list resets its index.
  Offsets count server rows, including duplicates and filtered entries.
  `BrowseStore.loadIfNeeded` shares an in-flight first page across overlapping
  appearances of the same listing. A cancelled request can be retried by a
  current waiter, but a failed or unauthorized request is not retried by
  waiters. Returning to the same store reuses its loaded pages. Explicit
  refresh, sort and filter changes still request new data.
  Collections and smart playlists
  retain writes completed during the current listing request and replay them
  in order over its response. A replacement read starts a fresh list of
  pending edits. Overlapping reads and writes track the authorization revision
  so late successes cannot clear a newer expiry or revive one after recovery.
- **Show and season detail.** `ShowDetailStore` resolves the first present
  episode across the show's seasons in a token-fenced lookup used by the hero
  Play action, keeping the loaded show, seasons, collection action and
  supporting detail intact when that lookup fails or expires. Only lookup
  failures offer inline retry, reusing the loaded seasons. `SeasonDetailStore`
  exposes the first present episode and a successfully loaded episode count.
  Both screens render localized season/episode counts and `needs_review`
  badges, keep content ratings gated by the viewer's shows-rating capability,
  and send unauthorized lookups through the shared session-expiry handler. Season
  rows open episode detail with a separate accessible Play action; missing
  sources (`missing_since`) offer no playback target. Show/source model
  decoding defaults absent `needs_review` to false for older servers.
- **Item detail metadata and credits.** `ItemDetailMetadata.rows` derives
  localized detail rows from verified `ItemResponse` metadata and the probe
  summary: probe runtime, rating/votes, Mariner score, path-derived container,
  budget, revenue, language, country and metadata provider; absent fields stay
  hidden. `MediaItem` decodes additive `path`, `provider`, `needs_review` and
  `has_overrides` with legacy defaults, and the hero shows pending-review and
  customized badges only when true. `CreditSectionPolicy` collapses cast
  beyond 8 and crew beyond 6 on both platforms. `MacLibraryCreditsSection`
  expands each grid independently and resets on title changes. `CastCrewSectionView`
  provides localized accessible expand/collapse controls and person links for
  cast and crew in full navigation. Both rails use circular portraits with
  initials as fallback. Item genres are tappable chips routing through
  `AppRoute.genre` and the playback mode sits above Play. Episodes link back
  to their season from the detail hero when the item carries a season id.
  Resolution and codecs
  share the Details card with runtime. An incomplete probe never
  predicts adaptive streaming from the startup fallback. The player reads the
  probe again at launch and reports the active mode, including any HLS fallback.
- **Server state lives in a store.** `HomeStore` (in `MarinerKit/Stores`) owns
  the single `GET /api/v1/home` request; Home and Libraries read from it,
  avoiding per-card network fan-out. `HomeContinueWatching` merges server
  resume records with validated local download resumes by media identity:
  server-selected resume cards and the resume spotlight always route to
  explicit server playback so the regular online player cannot prefer a saved
  copy and resume at a different position, while local-selected cards route to
  the exact validated download rendition; ordinary Play keeps its existing
  preference. `ItemWatchProgress` reads that same validated local rendition
  for item detail and uses server progress only when no playable copy exists.
  Home actions share one label decision. Existing onboarding and Settings
  registry reads and confirmed edits publish a session-scoped resume hint;
  Home only promises server Resume for a known ask or resume setting.
  `HomeLocalContinueWatchingStore` retains the previous rail across
  refresh and progress ticks, validates identities newest viewing first with a
  bounded concurrent window using the shared `DownloadsStore` generation-fenced
  probe cache, publishes playable cards incrementally, cancels promptly, and
  discards stale copy, superseded refresh and viewer changes. Refresh-driven
  validation retries transient `.failed` probes once per refresh while
  permanent `.unsupported` copies stay terminal and default store validation
  keeps its explicit retry contract. If Home fails,
  `OfflinePlaybackAvailability` reuses that same shared probe cache by default
  for the account's `OfflineLocalCopiesSnapshot`; injected validator paths
  still exercise `OfflineMediaProbe` off the main actor. Results are scoped to
  copy generations and discarded when the viewer or snapshot changes. Home
  keeps Retry and offers Downloads only for a playable copy allowed by the
  viewer's navigation policy.
  The Libraries overview reads the
  video-filtered feed (music libraries and entries stay excluded), links each
  cover to its library page and exposes top-bar Movies and TV section entries.
  `LibrarySection` derives the all-library browse query (`all` scope plus a
  pinned `kind in [section]` filter) and library helpers resolve the switcher's
  accessible video libraries through `HomeResponse`; `BrowseStore` combines an
  immutable surface `baseFilter` with the viewer's editable filter across first
  pages, paging and sort changes. `BrowseSort` mirrors all 13 verified server
  fields and both directions; ordered tiebreakers encode as a compound `sorts`
  list, with dedupe and server keyset or offset paging preserved. `BrowseFilter`
  and `BrowseFilterNode` mirror every server clause value type (text, number,
  float, bool, text_list, provider_score), all 20 fields, AND/OR groups and the
  server depth, width, list and range limits; `BrowseFilterDraft` and
  `BrowseSortDraft` own deterministic validation, reset, applied count and
  encoding outside views. Saved smart playlist rules absorbed by the native
  filter preserve any unknown, nested OR or malformed JSON verbatim, and
  `PeopleSearchStore` supplies person filter options with stale-result fencing.
  `BrowseFilterSheet`, `BrowseSortSheet` and active chip rows adapt across
  phone, iPad, landscape, RTL and accessibility sizes. Cards in browse and
  favorites use `MediaCardActionEligibility` (shared with the detail screen's
  `ItemActionEligibility`) for named play, add-to-collection and download
  actions; missing sources never offer remote play, episodes omit collection
  membership and music omits downloads. Favorites reuse the same sort, filter
  and action components, including the localized empty Browse the library
  action. Server ordering is never re-ranked client-side. `HomeResponse.spotlight(day:)` is the pure spotlight selection
  mirroring the server WebUI: playable continue watching, then playable up
  next, then an eligible featured entry rotated by UTC day, with music
  surfaces filtered from the Home feed. `RelatedTitlesStore` loads the optional
  related rail independently of primary detail content: movies use the genre
  browse scope filtered to movie entries and capped at 20 unique titles after
  excluding the current title, while episodes, shows and seasons use the
  library-scoped show list (limit 21 before excluding the containing show and
  deduplicating). Music is excluded and never issues a related request, and
  musical entries never appear. The cached key includes the client cache
  namespace plus the relevant item/show/season query identity (including genre
  and library changes on the same id). Related titles load after the detail
  model resolves, never fan out per row item, stop multi-step fetches before a
  second request after cancellation or supersession, fence stale responses by
  request ownership, hide empty results and surface retryable failures with
  session-expiry routing. The shared section view owns its store and typed
  source task, hides a previous source's row immediately and uses localized
  year formatting with RTL-safe metadata lines. Detail, browse, collections, smart playlists, downloads,
  parties, account and preferences state lives in shared
  `@MainActor @Observable` stores in `MarinerKit/Stores` so pagination, stale
  response guards, rollback, account isolation and session-expiry handling are
  tested without UI and reusable on macOS/tvOS. Screens send intents to stores
  and render state; feature views avoid direct client mutations.
- `PageFooter` gives each page boundary a stable identity. Visibility triggers
  the next request, including when a short page leaves the footer onscreen.
  Request errors, two consecutive batches without new rows or two unexpected
  cancellations expose **Load more**. Navigation cancellation does not count
  as a failure. Browse falls back to offsets for cyclic cursors. Reentry
  reuses loaded pages; explicit reloads, changed queries and confirmed
  favorite mutations can refresh them. Cast and crew use disclosure controls.
- `AccountStore`
  exposes stats loading and error channels while preserving loaded stats on
  refresh failures, so the watch stats card renders loading, error, retry and
  empty states instead of disappearing. `PreferencesStore` follows server
  section order (including unknown sections and keys), keeps hidden and
  onboarding preferences out of the visible list, overlays optimistic writes
  that roll back on failure with per-row errors, and disables dependent rows
  such as next-up wait while autoplay is off. Preference sliders hold a local
  drag draft and commit once on editing end, accessibility adjustments without
  an editing-end callback commit immediately, and the store coalesces ordered
  same-key submissions so rapid writes keep the latest intent instead of
  dropping inputs while a request is in flight. `DevicesStore` fences duplicate
  in-flight mutations and refreshes the authoritative server listing after
  rename, merge and revoke. About & Credits lists the verified TMDb, TVmaze
  CC BY-SA 4.0 and provider notices with their approved bundled logos, links
  and the MIT OR Apache-2.0 license statement, and community support shows
  informational cards with only the verified GitHub Sponsors link.
  `ActivityStore` keeps session-local unread state after the first successful
  page acts as the read baseline: new IDs newer than the newest timestamp
  boundary (including equal-second ties) count as unread until mark-all-read,
  remain counted when pagination moves them off the first page, and historical
  rows surfaced by deletions never become new. It has no persistence or
  background polling. One account-bound `PartyDiscoveryStore` is shared by Home
  and item detail. Refreshes coalesce with waiter ref-counting so only the last
  cancelled caller cancels the request; account rebinds retire the old
  namespace, fence late applies/expiry and stop old monitors, while Home and
  detail gate polling on eligibility, visibility, active scene and presentation
  state, including Mac shell sheets, and a settled theme layout. Restricted
  kid/simple profiles, auth-expired sessions and unsettled appearances never
  fetch party discovery. On iOS foreground activation has one refresh owner:
  Home's monitor handles full-navigation Home with a spotlight (including
  launch, foreground, tab return and sheet dismissal), while the shell's
  foreground refresh covers other full-navigation tabs and spotlight-less
  layouts, loading once or refreshing the loaded snapshot. Home shows a live
  room before a lobby room or start invitation and item detail uses exact item
  matches for Join versus Watch together.
  `SearchStore` keeps All/Movies/TV/People scopes separate from the server
  `type` parameter: People reuses unfiltered search because it is capped and
  unpaginated, music is filtered client-side while raw server offsets advance,
  and the presentation enum owns loading, empty, people-only, tab-empty,
  filtered-empty and populated states. Settled query/scope pairs skip the
  debounce task on return from detail, while request ownership fences stale
  search and pagination responses.
- **Collections and smart playlists.** The collections destination merges the
  viewer's manual collections and smart playlists into one client-sorted card
  overview (`CollectionOverview.sorted`, name/item-count, grid/list, count
  header) while smart playlists keep a dedicated route for `More`. Collection
  detail reuses the shared browse listing with filters, sort, view toggle and
  pagination; collection and smart playlist detail both keep rendered results
  and metadata when a refresh or page load fails and retry inline. The add-to-
  collection picker keeps list data plus an inline mutation error while
  populated. Smart playlist detail shows the auto-updating badge, localized
  rule summary (genre, library and person ids resolved to names), count header
  and view toggle. The editor edits the full recursive AND/OR rule tree over
  every server field and value type (text, number, float, bool, text list,
  provider score, plus person search), multi-key sorts, and preserves
  unfamiliar stored rule nodes and sort tokens verbatim. The live match count
  uses the verified `POST /api/v1/browse` preview query (`scope: all`,
  `limit: 1`, reading `total`) with a debounced, request-owned preview store.
- **Session state lives at the session boundary.** `SessionStore` owns
  token/device/user, validates once per launch, and exposes
  `handleUnauthorized(for:)` for 401s from the originating client.
- **Networking is shared and typed.** `MarinerClient` builds authenticated
  requests, attaches `Authorization: Bearer` and `X-Mariner-Device` only to
  the configured scheme, host, port and base path. Separate client extensions
  own requests, responses, execution, downloads and session configuration.
  Cancellation stays typed. The client decodes with `convertFromSnakeCase`.
  `MarinerServerErrorPresentation` maps HTTP failures to localized guidance
  using status and recognized codes. Throttling (429) and unavailability
  (503) remain distinct and preserve `Retry-After`. Only a 401 for login,
  password change or PIN override may display a short, validated server
  credential message. A password-change or PIN override 401 can also mean
  session expiry, so the same client checks `GET /api/v1/auth/me` without
  resending passwords or PINs. Success preserves the credential rejection; a second
  401 indicates expiry. Other validation errors propagate without signing out.
  TLS failures prompt the viewer to check the address and certificate trust.
  Neither app retries over HTTP. Before sign-in, both apps show the normalized
  HTTP address and warn about unencrypted credentials, including when a
  missing scheme implies HTTP on a local network. The app target
  injects its bundle `CFBundleShortVersionString` through
  `MarinerClient.userAgent(version:)` when creating `SessionStore`, so request
  headers follow app releases while the shared package default stays `0.1`.
  Non-streaming response receipts stay bounded by provisional client receipt
  ceilings, not server or publisher maximums. Ordinary JSON, theme/locale boot
  scripts and subtitle text use the 16 MiB in-memory ceiling, and error bodies
  stay at 64 KiB. Four legacy listing endpoints back five client operations:
  `home`, `browse` and `smartPlaylistPreview` (sharing `POST /api/v1/browse`),
  `search`, and `smartPlaylistItems`. They keep common bodies up to 16 MiB in
  memory and spill larger successful bodies to uniquely named, owner-only
  protected temporary files under the private `MarinerResponseSpool` temp
  directory. File names are exact `legacy-response-<lowercase-uuid>.tmp`
  values; creation and orphan sweeps hold a directory-wide exclusive lock, and
  each live file holds a nonblocking exclusive file lock from creation through
  writing, `.alwaysMapped` mapping and unlink, with no process-identifier or
  file-timestamp probes. Delivered bytes are capped at 128 MiB before any
  write for declared, missing or inaccurate lengths; mapping and decoding run
  off the main actor. Success requires unlink to succeed (fail closed);
  failure and cancellation cleanup is best-effort and unlocked leftovers are
  recovered by later locked sweeps. One spilled JSON decode runs at a time to
  bound decode working memory; this does not bound model memory retained by
  callers, so concurrent retained legacy results still multiply memory. Public
  and store results keep embedded legacy seasons intact. Artwork (10 MiB) and
  trickplay sprite (32 MiB) ceilings remain separate.
- **Viewer realtime hints.** `SSEFrameParser` owns the shared bounded SSE
  framing (LF/CRLF/lone CR, multiline data, `event:` fields, comments, bounded
  line and event bytes, malformed/oversized frame discard) used by both
  `PartySSEParser` and `MarinerClient.viewerEventStream()`. The viewer stream
  is bearer-authenticated on `GET /api/v1/events`, maps 401 to session expiry
  and 503 to `.unavailable(retryAfterSeconds:)`, drops malformed payloads and
  reports the server's lagged `error` frame. `ViewerEventStream` reconnects
  with bounded exponential backoff plus jitter, honors `Retry-After`, stops on
  401 and marks unavailable when attempts are spent. `ViewerEventCoordinator`
  runs one connection per signed-in shell only while the scene is active,
  refreshes authoritative snapshots on reconnect (never on the initial open),
  keeps in-run stream reconnect party refresh while the iOS shell owns
  foreground party refresh, and routes invalidation hints through coalesced
  trailing refreshes:
  `download.updated` to `DownloadsStore`, party presence to loaded eligible
  `PartyDiscoveryStore`, scan and completed enrichment to a loaded `HomeStore`,
  low-frequency activity events to a loaded `ActivityStore`, and
  `session.revoked` to loaded devices. Unloaded stores are never fetched by
  hints, and existing REST polling remains the fallback.

## macOS development target (v1-RC candidate)

`MarinerMac` is the native macOS 15 application target, module and scheme in
the same Xcode project (ADR-001, ADR-017). It depends on the local `MarinerKit`
package for `MarinerClient`, `SessionStore`, DTOs, stores, palette tokens,
localization and the shared playback engine, with no duplicate networking, auth
or token storage in the macOS shell. The current v1-RC candidate is a locally
ad hoc signed development build for Nour's testing, not a distribution-signed
or notarized release. It implements the full native development scope.

- **Native shell and navigation.** `MarinerMacApp` hosts one resizable library
  window with a 1280x820 default and 760x520 floor, plus the native Settings
  scene. `MacRootView` routes sign-in and the signed-in shell, validates a
  restored session once, loads server theme and locale per session, and owns
  the integrated player overlay. `MacLibraryShell` owns the shared Home,
  Activity, devices and party-discovery stores, per-destination navigation
  paths and the resizable collapsible sidebar. One foreground
  `ViewerEventCoordinator` refreshes these stores and session downloads from
  server events. It stops on background or shell removal. The download monitor
  also works on servers without events. `MacLibraryNavigationPolicy` exposes full
  navigation destinations for standard profiles and simplified Home, Libraries,
  Favorites and Account sets for simple and kid profiles, adding Downloads only
  when validated local copies exist. The toolbar carries the detail Back
  control and sidebar toggle beside the sidebar edge, with Search, Refresh and
  surface filter/sort/view actions on the opposite edge. Because AppKit's
  unified `NSToolbar` keeps SwiftUI semantic placements physically fixed,
  `MacToolbarLayoutPolicy` maps the groups per layout direction and mirrors
  item order; in Arabic RTL the Back and sidebar controls sit on the right and
  primary actions move left. The Back control hides the native duplicate,
  preserves Cmd-[ and uses the localized label. `MacAppCommands` drives the
  same shell actions from native menu commands and stays disabled while signed
  out, during playback or behind a sheet. One live `MacShellSheetGate`
  combines shell presentation flags, sheet begin/end notifications and a
  visible-window AppKit probe; menu commands and all solo play closures consult
  that reference so stale closures cannot start playback or navigate behind a
  sheet while controls inside the sheet remain active. Search is
  presented from the shell or Cmd-K and keeps its query and results when
  opening a target. `MacArtworkLoader` loads authenticated artwork off the main
  actor, downsamples, caches and retries within the session's account
  namespace, with Port Light as the fallback. `MacArtwork` uses a decorative
  AppKit layer that releases offscreen bitmaps and restores visible ones from
  cache or reloads them. The layer passes clicks through to the card.
- **Home, browse and discovery.** Home renders the welcome masthead, contained
  Hearth spotlight and video-only rails from the shared `HomeStore`, using the
  shared spotlight ordering and server order without client re-ranking. Home
  receives the shell sheet state to pause local Continue Watching validation,
  failed-Home offline validation and party discovery polling while a sheet is
  attached or the scene is inactive, resuming once when both clear. Movies
  and TV destinations pin the shared browse scopes; library, section, genre,
  collection and favorites surfaces reuse the shared `BrowseStore` and
  `FavoritesStore` listings. `MacBrowseFilterSheet` and `MacBrowseFilterDraft` edit
  the full recursive AND/OR filter tree over verified server fields and value
  types with validation, active chips and person lookup; `MacBrowseSortSheet`
  and `BrowseSortDraft` edit compound multi-key sorts. Browse, favorites, genre
  and person rows derive localized card metadata as cells are realized, so
  offscreen rows are not formatted eagerly while refreshes and localization
  changes derive current values. Genres, people, person credits and Activity
  reuse their shared stores. Keyboard navigation maps grid arrows, list
  previous/next and RTL mirroring.
- **Details, collections and smart playlists.** Item, show, season and episode
  screens reuse `ItemDetailStore`, `ShowDetailStore` and `SeasonDetailStore`.
  Play, Download, favorite and add-to-collection actions are gated by shared
  eligibility policies; item and episode detail carry favorite toggle,
  add-to-collection and download options where eligible, and show Play resolves
  the first present episode. Favorite mutations keep optimistic refresh and
  rollback. `MacRelatedTitlesSection` loads recommendations independently
  through `RelatedTitlesStore`. `MacSubtitleManagementSheet` uses
  `SubtitleManagerStore` for provider search, preview and track mutations.
  Collections merge manual
  collections and smart playlists into one client-sorted overview; collection
  detail uses the shared `BrowseStore` collection scope with filters, sorts,
  grid/list modes and pagination, and smart playlists edit through
  `SmartPlaylistDraft` with recursive rules, multi-key sorts, debounced match
  previews and unchanged unknown rule nodes. All mutation flows stay fenced to
  the current session and route 401s through the shared expiry handler.
- **Solo playback.** `MacPlayerModel` is the app-side facade over the shared
  `PlaybackEngine`, `PlaybackPlayer` and `PlaybackService` boundaries. It keeps
  resume prompts and progress writes, direct play with a single anchored HLS
  fallback and fresh-HLS retry, subtitle discovery/sync/style and burn-in
  requests, skip markers, trickplay previews, embedded chapters, speed, native
  audio options and adaptive quality caps, plus Next Up and autoplay. Playback
  runs in a `MacPlayerSession` owned by the library root: the full player is a
  window overlay while the library stays mounted underneath, and minimizing
  swaps to the compact `MacMiniPlayerView` bar without recreating the model,
  AVPlayer or window takeover state. Replacing a session records a route-owned
  pending teardown keyed by account namespace and active item (the advanced
  episode after Next Up), so reopening the same item online waits for final
  progress and HLS reader release before reading resume state; unrelated items,
  offline playback and validated local copies stay non-blocking. Closing a
  replaced session cancels its pending start and stale sessions never load
  late. Player completion Home refreshes carry the originating account scope so
  an old teardown cannot refresh another account. Minimizing suspends Next Up
  so an episode ending behind the mini-player keeps its offer without starting
  the countdown or swapping items; expanding resumes the remaining wait on the
  same offer without a duplicate or immediate advance.
  Player chrome follows `MacPlayerChromePolicy`: controls auto-hide after four
  seconds while playing and reveal on pointer, click, keyboard or accessibility
  activity; `MacPlayerVolumeControl` is a compact leading speaker button with
  an anchored panel clearing the timeline, `MacPlayerTimelineView` renders one
  seek bar with plain time labels, and `MacPlayerLoadingMark` uses Port Light
  for preparation and buffering. Double-clicking the playing surface toggles
  native full screen.
  `MacPlayerWindowController` captures and restores focus, hides and restores
  window chrome, owns the native AppKit full-screen transition and the player
  key map. `MacPlayerSystemIntegration` publishes Now Playing metadata and
  remote play/pause/toggle/seek commands; `MacPictureInPictureController` and
  `MacAirPlayRouteButton` wrap AVKit Picture in Picture and route picking with
  capability gating. Playback stays offline-isolated when using a validated
  local copy.
- **Downloads and offline copies.** `SessionStore` exposes one account-scoped
  `DownloadsStore` shared by the shell and player. Item detail opens the
  prepared-copy options sheet. HDR/10-bit is opt-in and requires advertised
  support, HDR or high-bit-depth source metadata and an HEVC or AV1 selection.
  The Downloads destination separates server preparation from device
  availability and offers save, offline play, cancel, retry and confirmed
  delete. Failed jobs show localized guidance. Local copies use the shared
  validated offline repository, per-copy resume and sign-out isolation; a
  failed local cleanup surfaces a retry action on sign-in. iOS-style
  original-file share/save staging is not part of the Mac surface.
- **Watch parties.** Watch parties appear in full navigation only.
  The shared transport planner distinguishes the room clock from local
  completion and interruption state. Periodic updates cannot advance past
  the media duration or override a local hold. Local Resume seeks to the
  room position without a room command; replay requests a shared seek.
  `PartyDiscoveryStore` drives Home and item-detail entry points; the lobby uses
  the shared party store and SSE stream for join, ready, start, leave, presence
  and lost-membership or ended states. Live playback runs the shared HLS
  transport and timeline through `MacPartyLivePlayerModel`, with server-owned
  controls, fenced seeks, paced chat and reactions, shared subtitle burn-in and
  the same system integration. The Mac lobby can coexist with a minimized solo
  player. The party route dismisses solo playback before showing live video.
- **Account, Settings, onboarding and appearance.** Account uses
  `AccountStore`, `DevicesStore`, `PreferencesStore` and the shared session
  store for profile and avatar edits, watch stats, PIN unlock, password change,
  device rename/merge/revoke and explicit sign-out confirmation. The native
  Settings scene and Account preferences sheet share one session-bound
  `MacSettingsModel` over `PreferencesStore`. `MacOnboardingModel` loads the
  account tour preference once, shows first run only after a settled read,
  records completion only after a confirmed write, and replays the five-step
  tour locally without writing. `MacSceneChrome` applies server theme context,
  scheme, type scale, Easy Reading, locale and RTL layout direction to both the
  library window and Settings.

The target is ad hoc signed (`CODE_SIGN_IDENTITY = "-"`, manual style) so it
builds and launches locally without an Apple Developer team or provisioning
profile. App Sandbox stays enabled with `com.apple.security.network.client` for
outbound requests. `MarinerMac/Resources/Info.plist` allows arbitrary ATS
loads for self-hosted HTTP servers and explains local network access through
six localized `InfoPlist.strings`. The same resource folder carries a matching
`PrivacyInfo.xcprivacy` (no tracking or collection, UserDefaults `CA92.1`), an
asset catalog with the unchanged shipped `PortLight` image and a complete
macOS `AppIcon` set derived from the existing iOS app icon. `MarinerMacTests`
is hosted by the app and runs Swift Testing resource checks plus model, store,
network-stub, rendering and hosted journey coverage.

Automation is not distribution validation. The candidate is locally ad hoc
signed for Nour's testing and is not distribution signed, notarized or part of
iOS TestFlight or App Store distribution. Real-server and real-media smoke
checks (direct play, HLS fallback and playback continuity), native full-screen
Space transitions, real Picture in Picture, AirPlay routing and remote commands,
VoiceOver and visual review, and release signing/notarization remain manual or
future work; see [testing.md](testing.md) and [release.md](release.md).

## Server contract used by the scaffold

| Call | Purpose |
|---|---|
| `POST /api/v1/auth/login` | username + password → `AuthResponse { token, user }` plus `Set-Cookie: mariner_device=…` |
| `GET /api/v1/auth/me` | validate a restored session, refresh cached user |
| `GET /api/v1/home` | `HomeResponse { libraries, featured, continue_watching, up_next, favorites, recently_added }`, with summary cards for viewer rails and TV entries carrying `episode_count` |
| `POST /api/v1/auth/logout` | destroy the session (best-effort on sign-out) |
| `POST /api/v1/browse` | one page of summary `LibraryEntry` rows (`scope`, `sorts`, `cursor`/`offset`, `limit`), preserving server keyset pagination; detail collections stay on item/show/season endpoints |
| `GET /api/v1/items/{id}` | item detail with effective metadata, credits, genres, companies and trailers |
| `GET /api/v1/shows` | library-scoped summary show list ordered by title, used by the related-titles row |
| `GET /api/v1/shows/{id}` | show detail with seasons and aggregated cast/crew/genres/companies |
| `GET /api/v1/seasons/{id}` + `/seasons/{id}/items` | season detail plus offset-paginated episodes |
| `PUT`/`DELETE /api/v1/favorites/{itemId}` | idempotent watchlist toggle from item detail |
| `GET /api/v1/items/{id}/technical-info` | probe verdict + summary used by `PlaybackPlanner` |
| `GET`/`PUT /api/v1/items/{id}/playback-state` | resume position read (404 = none) and throttled save; 204 below the 5% floor |
| `GET /api/v1/items/{id}/stream` | direct-play source (HTTP Range) for natively supported containers/codecs |
| `GET /api/v1/items/{id}/hls` + `DELETE /api/v1/hls/{session_id}` | adaptive transcode session start/poll/end for everything else |
| `GET /api/v1/items/{id}/subtitles` + `/subtitles/{track_id}` | track discovery and WebVTT text for the custom subtitle overlay |
| `GET /subtitles/search` + `POST /subtitles/preview` + `POST /subtitles/download` + `DELETE /subtitles/{track_id}` | provider subtitle candidates, readable preview without saving, explicit download and downloaded-track deletion from detail management |
| `GET /api/v1/items/{id}/markers` | chapters, intro/credits skip windows; polls while analysis is pending |
| `GET /api/v1/items/{id}/trickplay` + sprite | seek preview manifest and sprite sheet (404 triggers generation polling) |
| `GET /api/v1/items/{id}/next-up` | next episode suggestion (204 = none) |
| `GET /api/v1/search` | ranked titles + capped people matches + fuzzy suggestion |
| `GET /api/v1/genres` | visible genres with stable canonical `key`, localized display name and tagged counts (genre items reuse browse scope) |
| `GET /api/v1/people` + `/people/{id}` | paginated people directory, sort/role filters and person detail (credits reuse browse scope) |
| `GET /api/v1/items/{id}/technical-info` | also powers the item detail playback mode/technical summary |
| `POST /api/v1/browse/favorites` | flat paginated favorites listing with compound sorts and filters |
| `POST /api/v1/browse` `filter` | recursive clause/group filter tree with verified value types, AND/OR groups and client-side validation |
| `/api/v1/collections` + `/{id}` + `/{id}/items` | viewer collections CRUD and membership; collection items reuse browse scope |
| `GET /api/v1/activity-feed` | paginated viewer activity entries |
| `GET /api/v1/events` | bearer viewer-scoped SSE invalidation hints (`download.updated`, party presence, scan/enrichment, activity and admin events); 401, 503 with `Retry-After` |
| `PUT /api/v1/me/profile` + `PUT /api/v1/me/password` | display-name update preserving avatar, and self-service password change |
| `POST /api/v1/auth/pin-override` | session-scoped parental PIN unlock; wrong PIN mapped as credential error, never session expiry |
| theme `layout.navSet` / profile kind | full tabs for standard profiles, simplified Home/Libraries/Favorites/Account tabs for kid/simple navigation |
| `GET /api/v1/me/stats` | viewer watch stats summary (completed titles, plays, watch time, monthly bars) |
| `GET/PUT/DELETE /api/v1/me/preferences` | registry-driven preferences screen; `PlaybackPreferences` feeds player defaults |
| `/api/v1/items/{id}/download` + `/download/original` + `/downloads` + `/{id}/cancel|retry|file` | download options, original-file share/save staging, preparation polling, local offline copies and offline playback |
| `/api/v1/parties` + `/{id}` + `join|leave|ready|start|control|chat|events` | watch-party list/lobby, SSE room events, synced live party playback and room chat |
| `/api/v1/smart-playlists` + `/{id}` + `/{id}/items` | smart playlist CRUD with recursive rule editor, multi-key sorts, paginated results and `/browse` live match preview |
| `onboarding.tour_completed` preference | account-scoped first-run welcome tour state |
| `GET /api/v1/me/devices` + `PATCH /{id}` + `POST /{id}/merge` + `POST /{id}/revoke` | device list, rename, merge and per-device session revocation |
| `GET /api/v1/.../images/{kind}` | authenticated artwork bytes; relative paths resolved against the server base URL |
| `GET /api/v1/theme/boot.js` | resolved server theme package for the viewer (parsed from the boot script into `ResolvedTheme`) |
| `GET /api/v1/themes` + `PUT /api/v1/me/theme` | authenticated theme catalog and profile theme override |
| `GET /api/v1/locale/boot.js` | server default, device `Accept-Language`, profile language override for locale resolution |

`MarinerResponsiveLayout` in `MarinerKit/Design` is the pure
platform-neutral metric model for adaptive auth and first-run layouts. The app
side `MarinerViewportContainer` in `Mariner/Design` measures the real proposed
size outside the screen's scroll view and injects `marinerViewportSize`
without subtracting safe areas again; `MarinerAdaptiveComposition` combines
that size with the active theme density and Dynamic Type size. Short landscape
viewports compose a brand column and a content column horizontally only when
the width can give both usable columns (at least 540 points total and a
300-point content column); keyboard-reduced portrait heights, narrow split
windows and accessibility text sizes stay in one bounded column. Wide iPad
widths keep a centered reading column, the Port Light mark scales with the
measured surface, and vertical/horizontal switching uses `AnyLayout` so form
fields, focus and the current tour step keep the same view identity while
resizing or rotating without clipping scrolling content.

`MarinerTypography`, `MarinerSpacing` and `MarinerRadius` are the semantic
typography, spacing and corner design tokens used by shared components and
screens. `ThemeLayoutStyle` resolves every server theme layout role (`nav`,
`navSet`, `targets`, `density`, `content`, `hero`, `cards`, `motion`, `chrome`,
`focus`, `typeScale`) into semantic SwiftUI environment values
(`ThemeEnvironment.swift`) applied across shared components and screens.
`ThemeStore.shouldShowRatingText(profileKind:)` hides rating text for kid
profiles and themes whose rating capability is false. The signed-in shell
persists the selected tab so theme and language changes do not reset the
viewer to Home
(ADR-011). `EasyReadingModifier` may raise the Dynamic Type floor but never
clamps a larger system size. `ArtworkImageLoader` decodes artwork off the main
actor with downsampling, cost-bounded caching and in-flight deduplication.

Shell chrome exposes a native Search entry from every top-level surface in all
navigation sets: Home, Libraries, More and Account in full navigation, plus the
Favorites tab that replaces More for simple and kid profiles, and Account's
destination list. A shared actions menu provides manual Help tour replay and
the Easy Reading quick toggle using the same `mariner.easyReading` app storage
key as Account. A shared party indicator reads the account-bound
`PartyDiscoveryStore`: it stays hidden unless active live or lobby rooms exist,
shows the live room count, refreshes that same store when opened without adding
another polling loop, and pushes rows to the room lobby. Manual tour replay
closes locally without changing the `onboarding.tour_completed` preference;
an unavailable preference does not trigger first run. On iOS the active
scene retries unsettled reads. Skip or Escape defers the tour immediately
for this session without duplicating a pending write. Only a confirmed save
records completion. A failed final action offers retry or Skip. The tour
matches the Web five steps with Back, a localized step count, skip and done,
pointer controls, hardware arrows mirrored for RTL and Escape.

`MediaItem` exposes `progressFraction` / `remainingSeconds` only for finite,
positive durations (invalid positions never render a misleading resume bar).
Featured entries are decoded as a tagged `LibraryEntry` enum (`movie`, `music`,
`tv`), matching the server's structured browse shape. The server contract is
owned by the Mariner repository on GitHub
([openapi/spec.json](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json));
DTOs mirror the shapes used so far and omit unread fields deliberately.

## Playback

Both solo and party models opt out of AVFoundation failure details at the
`AVPlaybackPlayer` boundary. System errors can include private paths and media
URLs; the engine supplies localized playback copy instead. Solo preparation,
resume and failure panels provide an exit and scroll when space is limited.
Audio-session category and activation work runs on a shared serial background
queue so playback setup never blocks the main thread, while teardown and
replacement stay ordered. Solid player chrome and Reduce Transparency controls
use the opaque media backing token so `on-media` foregrounds remain readable
on light themes.

`PlayerSession` coordinates solo and live playback in the iOS shell. Entering
live playback closes the solo player through its normal cleanup path. A
viewer-bound token owns live playback until local audio, PiP and remote
integration stop. Network leave runs separately. Retired tokens cannot take
ownership back or release a successor.

During solo playback, one `PlayerModel`
(`@MainActor @Observable`), AVPlayer, PiP controller and system integration
survive minimizing, while `PlayerView` presents as a full-bleed overlay above
the tab shell and `MiniPlayerView` appears in the bottom safe area above the
tab bar. `PlayerRouteLauncher` starts the session from the existing
`AppRoute.player`/`offlinePlayer` destinations and pops the placeholder route.
Minimizing suspends Next Up so an offer cannot swap the item behind the
viewer; expanding resumes the same session at its current position. Closing,
sign-out, session replacement and auth expiry tear down the one session.
Closing hides the player immediately. After final progress and HLS cleanup
finish, an online session requests one Home refresh for its account. Reopening
the same title online waits for that account's pending cleanup, using the
active episode after Next Up. Other titles and offline playback do not wait.

`LocalItemDemandModifier` gates metadata requests on visible content, the
active viewer and scene, and covering players or sheets. `HomeStore` indexes
the current feed by item ID. `LocalItemEnrichmentStore` uses the library item
ID, never the download ID or title, for lookups. It shares requests across
renditions, runs at most three at once and cancels work when demand ends.
The session keeps up to 128 compact results in memory, with up to 32 stale
entries for 60 seconds and a 30-second negative cache. Expiry and reconnect
let visible rows retry. After denial, stale summaries remain suppressed
until an exact lookup succeeds. A transient lookup makes at most three HTTP
attempts per demand, with one- and two-second delays instead of nested GET
retries. Cancelled work occupies a slot until its fetch exits. Access changes
and library scans invalidate the observable Home metadata index. A mismatched
session cannot rebind the cache; a current-session 401 clears cached successes
and alerts `SessionStore`.
Download rows observe metadata directly and Mac uses thumbnail renditions.
Library details are separate from the exact saved-copy Resume route.
Artwork and navigation enrichment never uploads local progress.

Explicit sign-out revokes the account's `DownloadsStore` before starting the
outgoing player's teardown synchronously on both platforms and clears the
local session immediately. Only explicit sign-out captures the active playback
copy and authorizes its single final local resume checkpoint; expiry,
replacement and standalone invalidation never arm a late-write exception. The
progress recorder marks only final writes, the retiring window closes when
teardown completes or at the sign-out cleanup deadline, and a process-wide
directory ledger admits resume writes and destructive mutations atomically in
FIFO order with an open checkpoint token and monotonic epoch. That rejects a
queued retiring checkpoint after its deadline or after any newer save,
deletion, replacement or purge in a reopened account; idle ledger state is
pruned and epochs are never reused. The checkpoint stays local and never
republishes signed-out state. The outgoing
client waits up to two seconds for cleanup before remote logout so the server
can authenticate the HLS reader release. A timeout does not block a new login.

`MacPlayerSession` owns the equivalent model, controller and PiP
state for the library window, exposing a compact in-window `MacMiniPlayerView`
bar while minimized and preserving the native window controller across
transitions. Playback starts in one of two modes, decided by pure, tested
logic in `PlaybackPlanner`:

- **Direct play** when the probed container is MP4/MOV/M4V with an AVPlayer-
  supported video/audio codec pair (H.264/HEVC + AAC/MP3/AC3/E-AC3/ALAC, with
  10-bit H.264 excluded; audio-only MP3/M4A/AAC/FLAC/WAV direct). AVPlayer
  streams `/api/v1/items/{id}/stream` with HTTP Range.
- **Adaptive HLS** for every other source or when the probe is unavailable.
  The client mints `/api/v1/items/{id}/hls` at the resume position with a
  distinct `client_session_id` for each replacement reader, polls the master playlist until the
  server's lazy transcode answers, plays the playlist, maps content time as
  `player time + session.start_seconds`, and ends the session on close or
  when replacing the reader for a seek.

For each solo HLS seek, the engine classifies the target once. The public
`isPlayerTimeSeekable` predicate still reports only AVPlayer's seekable ranges.
Just ahead of a nonempty seekable window, the engine can also try a native
seek within the first third of the contiguous buffered extension, less a
0.5-second margin. This is a conservative estimate, not a server guarantee.
Gaps and targets outside that window require a new reader.

A buffered-only seek has two seconds to land. When playback is requested,
the clock then has two seconds to advance more than 0.25 seconds from the
actual landing position. A rejected, misplaced or stalled seek can trigger
one fresh reader. External pause suspends the progress check; waiting for
media does not. Cancellation is scoped to the current item and seek.
Supersession, failure and teardown preserve confirmed progress, and a late
callback cannot replace a completed position.

`MarinerClient` scopes the initial media request to the server mount.
The playback engine drops headers for non-HTTP(S) destinations, including
local files. `PlaybackMediaIsolationTests` covers this installation boundary.
AVFoundation controls downstream redirects and subrequests independently
of the API redirect delegate. Initial scope checks do not prove credential
isolation for later requests. The undocumented `AVURLAssetHTTPHeaderFieldsKey`
requires separate transport qualification before distribution.
Source generations reject stale events and late HLS registrations are released.
On iOS and macOS, solo playback shares `PlayerStartup` and `PlayerLoadingView`.
An orbit around Port Light signals startup and buffering. VoiceOver gets a
localized status; Reduce Motion replaces the orbit animation with a static
mark and visible status. The first-frame loading gate is fenced to the engine's
presentation generation, active AVPlayer item and layer observation token.
HLS restarts, burn-in switches, retries, fallback and Next Up require output
from the replacement item. A frame already ready when the current item binds
counts without waiting for another display transition. Replay at a zero
anchor keeps the same reader and its readiness; replay from a later anchor
starts a new reader. Audio-only tracks and active AirPlay have separate
output checks. The mini-player and transport shortcuts respect the same
presentation phase, so startup does not offer an
enabled transport control before output while minimize/restore and later
rebuffering keep a ready playing session.
Failed solo direct playback falls back once per direct source failure to a fresh
HLS session anchored at the current content position (capped one second before
the end), preserving pause/play intent, speed, volume and duration, cancelling
with teardown or item replacement, fencing stale registrations and failures, and
never falling back for offline, party or unauthorized sources. The player
reports the fallback as adaptive mode with a localized fallback explanation; if
the fallback fails, the error panel keeps Retry and Close, and Retry mints a
fresh anchored HLS session instead of looping through direct playback.
`PlaybackPreferences` clamps volume and next-up wait bounds and normalizes
unknown one-of values to the WebUI defaults. Solo and party players share
`PlayerChromeVisibility`, `PlayerTimelineView`, `PlayerVolumeControlView`,
`PlayerLoadingView` (Port Light) and `PlayerKeyboardMap`: chrome auto-hides
after four seconds while playing, the volume control stays compact on the
leading edge with an anchored popover, the single timeline carries plain time
labels, and preparation/buffering use one branded mark. Playback preferences are read when
an item loads; the server viewer-scoped `/api/v1/events` stream has no
preference-change event, so external changes are not pushed live and the player
adds no polling or background refresh.
Resume writes are serialized, coalescing intermediate ticks every 5 seconds while
playing plus on end/close (server enforces the ignore floor and 95% completion
threshold). Player state is owned by `PlayerModel`; `PlayerControlsView` and
`PlayerSurfaceView` are thin presentation layers. Extras load after the
primary stream begins so they never delay playback: a subtitle track list and
WebVTT parser drive a custom overlay for servable text tracks (SRT/ASS/VTT).
Playback and subtitle previews share a serial `SubtitleTextWorker` actor.
It scans lines off the main actor and formats previews one cue at a time
without retaining a second cue list. Long line scans and entity decoding
check cancellation within a cue. Before publishing results, playback rechecks the
item and track selection, and previews recheck the account, item and request.
`PlayerSubtitleSession` mirrors the WebUI selection settings: `off` selects
nothing automatically, `always` prefers an exact profile `preferred_language`
match (a forced match when `prefer_forced` is on, otherwise the first match),
then a forced track when `prefer_forced` is on, then the container default, and
`foreign_audio` adds subtitles only when a non-empty preferred language differs
from the primary technical audio language from `TechnicalInfo.audioTracks`.
The WebUI only lowercases `audio_tracks[0].language` (for example `ENG` becomes
`eng`), matches `track.language` exactly and does not convert ISO 639-2 codes
to ISO 639-1; the session mirrors that normalization. A forced text track
remains visible when subtitles are off only after its WebVTT cues load, so the
settings never claim forced subtitles are visible after a cue failure. A
successful detail-manager download or delete posts `.subtitleTracksDidChange`
with the item id (and calls the manager callback); `PlayerSubtitleSession`
refreshes that item's track list in place, preserving the current selection and
only reloading cues when the effective track changes. `SubtitleManagerStore`
fences track loads, search, preview, download and delete by account namespace,
item generation and per-operation token, maps 404/422 search states and the
download 429 quota, and only deletes tracks whose source is `downloaded`.
Non-servable tracks are categorized as image-only PGS/DVD tracks or unsupported
non-image formats and shown in separate honest settings groups. In solo HLS,
an explicit selection of a track the server marked burnable and is an image
track for the current item requests verified `subtitle_track_id` burn-in on a
fresh reader session anchored at the current content position (capped one
second before the end). The request preserves pause/playing intent, speed,
quality preference and duration; clearing burn-in or choosing text re-mints
without the parameter, backward HLS window seeks preserve an active request,
and direct, offline and party playback never send it. The HLS response has no
burn-in acknowledgement, so the settings copy calls it a request, reports
pending/failure honestly, and offers retry or revert. A failed request recovers
the previous stream mode, unauthorized failures expire the session, overlapping
or interrupted switches are superseded, and sidecar/forced text overlays stay
suppressed until a burn-to-text reader lands. Sync and style controls stay
hidden when no text tracks exist, such as image-only lists. The settings sheet offers session-only sync offset steps of 0.5 seconds
clamped to +/-30 seconds (positive shows cues earlier, buttons disable at the
bounds) and WebUI style options for size, text colour, background and
high/low position using semantic Dynamic Type tokens. Sync and style are held
only in memory for the open player session: sync resets for a new item, nothing
is written to profile preferences or disk, and offline playback makes no
subtitle requests. The sheet distinguishes discovery loading, discovery
failure, empty track lists, cue loading and cue failure, with localized
accessible retry actions for both discovery and cue errors. Subtitle requests
are scoped to an item generation, a per-request discovery token and a selection
token: overlapping same-item track loads let only the newest request publish
tracks, stale track lists and WebVTT responses (including stale 401s) are
ignored, a manual choice or Off during discovery wins over automatic selection,
the same selected track can be retried after a cue failure, and deferred UI
taps carry the item ID and load generation so a tap after item change is
ignored instead of mutating the replacement item. Sidecar cues are resolved
against content time, so offset and cue text stay aligned across HLS window
restarts and seeks. Subtitle text uses dedicated theme-independent media
palette tokens (`mediaSubtitleLight`, `mediaSubtitleYellow`,
`mediaSubtitleBackingOpaque`, `mediaSubtitleBackingTranslucent`) instead of
theme tokens such as `warning`, `onMedia` or `overlayScrim`; solid and Reduce
Transparency backings are fully opaque. `SubtitleOverlayGeometry` caps the
bottom anchor, available text height and width to video bounds, with semantic
font fallbacks and clipping so large Dynamic Type cues cannot leave the video.
Markers feed a skip pill and poll while analysis is pending,
the trickplay manifest drives a cropped sprite preview above the scrubber
(polling when generation is still pending). The solo next-up lookup runs
independently of these extras. Finish routing waits for that lookup. A
`NextUpOffer` starts at the end of playback, counts down the viewer's 0...30
second wait only with autoplay enabled, and stops on Stay, replay, item
replacement or teardown. Changing autoplay pauses the clock until the
preference write is confirmed; a failed write leaves manual control.
The native
player settings sheet lists embedded chapters in start order with the current
chapter highlighted, localized numbered fallback titles and accessible
selection that seeks through the engine's content timeline (including HLS
window restarts); point-like or invalid chapter ends are never inferred. Solo
playback exposes real AVPlayer speed choices (0.5x to 2x) stored on
`PlaybackEngine`, preserved across pause, seek, resume, HLS window restarts,
reloads and offline playback, and reported accurately through Now Playing
(zero while paused). Party playback stays at normal speed and offline speed
changes never touch server progress or media requests. Solo adaptive HLS
playback also offers automatic quality or preferred maximum resolution and
bitrate limits in the player settings sheet. Options come only from verified
server `active_tiers` names (1080p 1920x1080, 720p 1280x720, 480p 854x480;
bitrate preferences use the server ladder's declared average bandwidths of
5.8, 3.3 and 1.7 Mbps); unknown names and the unverified below-floor `source`
tier expose no limits, and a session with only one verified tier hides the
selector and explains that quality preferences are unavailable. A selected
preference passes the verified `PlaybackQualityCap` directly to
`AVPlayerItem` `preferredMaximumResolution` and `preferredPeakBitRate` values
through the `PlaybackPlayer` boundary; AVPlayer treats both as preferences, so
`preferredPeakBitRate` is not a guaranteed maximum transfer rate and the
settings copy says "prefer up to" rather than promising a specific quality or
reporting the current quality. Unsupported player conformers receive no quality callback at
all. Solo direct and local offline items also expose native AVFoundation
audible options when the installed item reports more than one playable option:
options use ephemeral per-load UUID identities mapped to the real
`AVMediaSelectionOption`, labels localize language names and disambiguate
duplicate labels with localized ordinals, and selection state mirrors the
effective option read back from `currentMediaSelection` and
`mediaSelectionDidChangeNotification`. Pending applies settle through the
notification with a bounded timeout, genuine failures remain visible in the
settings sheet, stale menu state is rejected, and unknown effective languages
never fall back to technical track zero for `foreign_audio` subtitles. HLS,
party and unsupported player conformers hide the menu. AVFoundation failure
details are suppressed for viewer-facing engines to keep private paths and
media URLs out of error text. The preference is preserved across an HLS seek window restart for the
same item and tier set, and resets to automatic for a new item, an unavailable
tier, a single-tier session, or any direct, offline or party source. The
settings sheet explains in the active locale why direct playback uses the
original file while adaptive streaming follows quality preferences. No new
endpoints, response fields or playlist URL changes are involved.

System integration: `PlayerModel` configures an `AVAudioSession` playback
category with AirPlay/Bluetooth output on a shared serial background queue
(ordered with teardown so activation never blocks the main thread), handles
interruptions, publishes Now
Playing metadata and elapsed/rate to `MPNowPlayingInfoCenter`, and wires
lock-screen/remote play, pause, toggle and seek commands. The player surface
reports its `AVPlayerLayer` to `PictureInPictureController` for PiP start/stop,
and the controls host `AVRoutePickerView` for AirPlay routing. Party live
playback uses the same system integration plus PiP/AirPlay and reconnects its
room SSE stream with backoff and snapshot resync. The client frames SSE bytes
at blank lines, discarding malformed or oversized frames (64 KiB per line,
256 KiB per payload). If the consumer falls behind by more than 64 queued
events, the stream ends with an error so the room can refresh its snapshot.
Solo HLS replay at the end of a stream with a positive start offset releases
the current reader and requests a new one at content time zero. A seek to
player time zero would return to the old offset. The engine checks item,
source generation and restart identity after asynchronous work so a delayed
restart cannot replace a newer source. Zero-offset replay uses a local seek.

`MarinerKit/Playback` owns the shared solo/offline/party engine:
`PlaybackEngine`, explicit `PlaybackStateMachine`, injectable
`PlaybackPlayer`/`PlaybackService` boundaries, source/resume planners,
`PartyTransportSync`, `PartyRoomStream`, `PlaybackTimebase`,
`PlaybackProgressRecorder`, `PlayerObservationBridge`, `PlaybackAssetFactory`,
`PlayerExtrasPoller` and `PlayerStreamWaiter`. `PlayerModel` and
`PartyLivePlayerModel` are thin app-side facades over that engine.

The party lobby and live player share pure rules in
`Models/PartyViewerModels.swift`. Lobby presence counts present seats
(connected or the caller) for the two-seat ready gate, live-lobby hubs poll
detail without opening the SSE so merely viewing the hub never arms a seat,
and a lost membership (seat dropped while the room remains) is distinguished
from a removed room (404). The lobby auto-enters the live player once when a
member's room flips live (including joining a live room), while a cold
arrival at an already-live room stays on the hub with its explicit button.
The live player sends transport controls to the server; `PartySeekHold` clamps
a seek one second before the content end and pins the scrubber at the target
for up to ten seconds until the authoritative transport lands within one
second or the hold expires. Connected seats drive the participant
avatar/count cluster and the server `playing` flag drives the synced badge.
`PartyChatActivity` absorbs history and reconnect backfill silently, counts
unread text after the baseline, keeps at most four preview toasts for five
seconds, never toasts reactions, and flies over at most four reactions for
2.8 seconds (hidden under reduced motion). `PartyChatOutbox` serializes sends
to the server cooldowns (350 ms text, 1.05 s reaction), retries a 429 up to
five times after the gap, caps text at 500 unicode scalars matching the
server, and rejects terminal failures without losing the draft. The live
player reuses the shared solo playback components: local volume/mute on the
device player, caption overlay and sidecar text subtitle selection with
sync/style, markers driven skip pill, embedded chapters, trickplay scrub
preview and a pure iPad keyboard shortcut map (Space/K, arrows, M, S, P).
The shared subtitle picker only offers verified burnable image tracks for the
party item and sends `set_subtitle` (with a null track to clear); personal
text track picks stay local, selecting a shared burn clears the personal
sidecar, and room burn changes mirror into the local selection. Pending
changes clear when the re-minted transport session reports the matching
`subtitle_track_id` or after five seconds. In-party settings state plainly
that speed stays normal and quality is shared for the room rather than
showing controls that cannot work. Local
playback runs without a configured playback service: lifecycle changes,
dismissal, retries, periodic time ticks and end events never read or write
server progress or issue media requests, and a local session cannot mark the
account expired. Offline playback makes no preferences request and evaluates
the shared resume planner with the default ask behaviour and prompt, applying
it to a durable local position scoped to the exact saved download id; saved
state for another media item is ignored. Progress ticks and final positions
persist locally through the account repository and never reach server progress,
and dismissing a resume prompt before playback starts issues no write. Explicit
download playback with a missing copy shows localized unavailability with a
close exit instead of falling back to online playback or retry. Online playback
keeps serialized throttled reporting and resume state.
Background audio is enabled by `UIBackgroundModes = audio` in `Info.plist`;
PiP/AirPlay/remote behavior requires physical-device checks.

`SessionStore` owns one `DownloadsStore` per login, shared across windows.
Both player sessions resolve ordinary Play against the store's per-item
index after restoration. They check saved renditions on demand, reusing
generation-scoped verdicts, before falling back to streaming. An explicit
offline request stays bound to its download ID and never falls back to the
network. Raw file lookup remains available for management and export.
Retry and cancel replace the matching download in place so buttons stay in
server order between polls. New records appear at the top until the next list.
The store indexes the newest saved rendition by media item ID when publishing
its snapshot. Cards and playback resolve the same copy without scanning the
catalogue; an explicit download ID still selects that exact rendition.
On macOS, where ready server copies save automatically, `DownloadsStore`
schedules them through one bounded serial background drain instead of awaiting
each save inside listing load, refresh or polling. Each ready copy is attempted
once per attempt identity, failures and cancellations stay visible in row state
across refreshes until the viewer retries, and deletion, invalidation, sign-out
and exact generation fences reject late completions. Cancellation-aware sync
waiters let a cancelled `refresh` or `refreshIfActive` caller return without
cancelling the shared listing request. iOS keeps ready copies for explicit
manual saves only.
`OfflineRepository` restores local copies before network refresh and publishes
validated staged files under account-scoped paths. Each publish runs as a
per-item folder transaction replacing only that download id: previous media
(including an older container extension), index and title files move to
backups, new protected files are renamed into place, and a protected commit
marker precedes backup cleanup. Reopening finishes committed cleanup or rolls
an interrupted transaction back to the previous indexed copy; other saved
download ids, unknown files and non-owned temporary entries stay intact, and
malformed transactions with backups block further publishing until resolved.
Each saved copy also owns an independent protected resume entry named by its
download id inside the same account directory. Resume reads ignore missing,
legacy or malformed entries; writes replace atomically, leave the previous
entry intact if interrupted and clean up leftover staging files on reopen.
Deleting one rendition removes only its resume, same-id replacement preserves
it, and sign-out preserves completed copies. A per-copy generation capability
fences resume writers after deletion or resave of the same download id on write
and after the repository await, while a retired store or closed repository
rejects ordinary late resume writes so a delayed player callback cannot
recreate files. The sole exception is explicit sign-out's one-shot final local
checkpoint for the outgoing active playback copy, fenced by final progress
scope, its bounded open-token sign-out window, directory epoch and atomic
per-directory FIFO serialization of admission and disk commit against resume
writes, commits, deletions and purges across repository instances so newer
account writes win.
Files use backup exclusion and, on iOS, protection until first authentication.
Expiry and explicit sign-out invalidate active work without deleting saved
media. A pending removal confirmed in a previous build must finish before
that account reopens. Listing refresh errors persist until a current successful
response, independently of local transfer failures. On iOS a populated list
places retry feedback in a bottom inset. UI callbacks identify the originating
client so an earlier login cannot expire the current session. A pending
Keychain deletion blocks stale restore. The download dialog saves originals
into the same protected offline catalogue. The separate Share or save to
Files action tracks network bytes for the current export attempt only.
Local staging has no estimated percentage. The iOS Downloads manager binds
row and context menu actions to one saved copy generation. `SavedOriginalExport`
keeps staging independent of lazy rows, fences presentation by session and
copy, and matches activity callbacks and dismissal to the staged URL.
Export stages a sanitized
temporary UUID copy under the shared staging root from an existing published
original when present or through the authenticated, server-scoped streaming
transfer otherwise, validates regular nonempty length-matched files, and
presents the native share/save sheet. Dismissal or cancellation removes only
the staging folder and never the published offline file. `OriginalStaging`
owns sanitized UUID folders, protected staging preparation, read-only chunked
copies that observe cancellation between chunks, regular nonempty
length-matched validation, and owned-folder cleanup. `StagedOriginalCleanup`
serializes cleanup off-main, retries transient removals and logs failures
without private paths; network staging failure cleanup also runs off-main.
Local filesystem failures in transfers, staging, export copies and resume
writes are classified by `LocalStorageFailure` into typed, path-free
`DownloadTransferError.storageFull` or `.localStorageFailed` guidance shown in
download rows, the options dialog and exports, without reclassifying
cancellation, server or transport errors. Saved copies are
validated off-main with `OfflineMediaProbe` on demand before Play offline
appears; validation is fenced by copy generation and cancellation, duplicate
probes coalesce, transient errors can be retried, and unsupported originals
remain saved for export with localized guidance. Prepared-copy manager
actions poll over REST while active, refresh on foreground and pull, preserve
populated rows across refresh errors and require delete confirmation.


## Localization

`Packages/MarinerKit/Localization/catalog.json` is the single source of truth
for all six typed catalogues; `scripts/localization/generate.py` generates the
`AppStrings<Locale>` root objects, their `Sections`/`SectionsMore` section
constants, the `AppStrings` root and nested section type declarations, and the
guards gate fails if any generated file drifts. Formatting helpers and feature
extensions stay hand-written in `AppStringsFormatting.swift` and feature
`AppStrings*.swift` extensions so generated files stay within the module-size
budget.

`LocaleModels` mirrors the server's locale boot payload and resolution rules:
profile override, then weighted device `Accept-Language`, then server default,
then English (`en`, `fr`, `de`, `ar` RTL, `es`, `pt`). `AppStrings` is the
compile-checked catalogue shape with complete catalogues for all six locales;
`@MarinerStrings` resolves from the view locale. `AppLanguage` remains a
compatibility fallback outside views. `LanguageStore` starts from the device locale, refreshes
from `/api/v1/locale/boot.js` after sign-in, and Account's Language picker
writes or clears `interface.language` via the preferences endpoints. Confirmed
changes from either Account or Preferences advance the session's metadata
revision. The shell refreshes shared Home and Libraries data even when Home
is offscreen or locale boot fails. Changing
the effective locale updates the root view tree with the locale's layout
direction and SwiftUI locale environment, so leading/trailing layouts and
Arabic RTL mirror without per-view branches. All app strings, accessibility
labels, `MarinerError` descriptions and date/runtime helpers resolve through
the catalogue. The Activity feed maps all 19 verified server event names to
localized labels and event-kind icons, while unknown or fixture names keep
their readable title and a neutral icon.

## Artwork

Home and media details share `CinemaStage`: the image fades into the active
theme background, with a separate flowing text region for large type. Rails
and grids share artwork framing. Library covers reuse recently added artwork
from Home. Spotlight playback uses the player route and the same resume
preferences as playback from detail.
The image cache separates 800-pixel cards, 1920-pixel cinematic backdrops and
original-size trickplay sheets, even when they share an artwork path.
Cinema stages reuse their backdrop for a masked band of diffuse color.
The signed-in shell supplies its existing Home store to Search and More
for discovery artwork. Artwork links scope their native zoom source to
each card, including repeated titles across rails. Reduced motion uses a
standard navigation push and suppresses image fades and pull effects.

The server rewrites artwork URLs to local `/api/v1/...` routes, so
`<img>`-style unauthenticated loading is not sufficient. `RemoteImage` calls
`MarinerClient.fetchImageData(path:)`, which carries the bearer token for
URLs inside the configured scheme, host, port and mount. Third-party artwork
gets no credentials. The app disables the shared HTTP cache and retires
decoded artwork and pending work when the login identity changes.
Visible cards and backdrops get one delayed retry for transport failures or
rate limiting, outside the transfer slots. Failed views try again on foreground
activation or a successful Home refresh, including enrichment refreshes.
Image responses are streamed through a byte ceiling instead of being buffered
unbounded first: 10 MiB for cards and backdrops (matching the server's origin
image cap) and 32 MiB for generated trickplay sheets. Oversized success
responses are cancelled without retry; oversized error bodies still map from
their HTTP status.

`ArtworkImageLoader` bounds in-flight work with a four-slot FIFO window. A
cancelled or superseded load releases its consumers immediately but keeps its
slot until the underlying task exits, so non-cooperative old work cannot widen
the window for the next account. Requests for the same namespace, rendition and
path share one in-flight load; cancelling one consumer leaves the shared load
alive until the last consumer cancels. Switching login identity synchronously
fences old callbacks, resolves old waiters nil, cancels old tasks and clears the
cache while running slots remain occupied until finish. The decoder serializes
decode work, downsamples cards to 800 pixels and backdrops to 1920 pixels, keeps
trickplay sheets at their original dimensions for manifest coordinates, rejects
source images above 64 million pixels, caps payload bytes per rendition and uses
a 64 MiB cost-bounded cache that skips individual entries larger than the total
budget.

## Design system and themes

`MarinerPalette` exposes semantic colour names that resolve through
the view's `ThemeSnapshot`, with `ThemeRuntime` as fallback. The embedded baseline mirrors
`themes/mariner-dark.json`: background `#131314`, card `#201F21`, elevated
`#2A2A2B`, sea-glass accent `#14B8A6` with dark `onPrimary` `#2A3040`, text
foam `#F8FAFC`, muted `#94A3B8`, error `#FFB4AB`, warning `#FBBF24`. Auth
uses the maritime gradient (`#1A2235 -> #0B1220 -> #131314`). The Port Light
mark is the server's `logo.svg` in the asset catalog. Media subtitle overlay
tokens are fixed across server themes so video captions stay legible on light
and dark themes: light `#FFFFFF`, yellow `#FDE047`, opaque backing `#000000`
and translucent backing `rgba(0, 0, 0, 0.72)`; Reduce Transparency promotes
translucent subtitle backings to opaque.

At sign-in the app's `ThemeStore` fetches `/api/v1/theme/boot.js` and parses
the embedded `ResolvedTheme` JSON (`ResolvedTheme.parseBootScript`), including
`extends`-resolved palette tokens, colour scheme, layout roles, capabilities
and the `__MARINER_THEME_ENGINE__` flag. `ThemeSnapshot` resolves
`var(--theme-*)` references and parses hex/rgb/rgba values. Missing,
malformed or cyclic tokens fall back to the embedded baseline for the declared
scheme (`mariner-dark` or the server's `mariner-light` palette values), while
valid explicit tokens, layout roles, capabilities and the theme id are
preserved; missing or invalid `color-scheme` values default to dark like the
server boot script. Alias resolution is one iterative, memoized walk so long
server-supplied chains cannot exhaust the stack, and each cycle member falls
back to its own baseline entry. Theme and language stores bind to the active
client on launch and session transitions. Appearance changes update environment
values without replacing the shell, whose identity is the login ID. A failed
boot fetch never breaks the UI. Account waits for the session's first boot
resolution (or failed-open compatibility state) before loading the catalog or
offering selections; first catalog or selection access starts a missing boot
and concurrent callers join the pending one. Catalog loads and selections wait
on that same boot boundary, cancel cleanly on task cancellation or session
rebind, and a cancelled boot stays unsettled so a later retry resolves the
engine flag. Account
shows an Appearance picker backed by `GET /api/v1/themes` when the engine is
enabled; its checkmark reflects the profile's saved override against the
store's own catalog (falling back to Server default when none is saved or the
saved theme is no longer listed), not the inherited effective theme.
`PUT /api/v1/me/theme` saves the profile override (or null for the server
default), updates the cached session profile through
`SessionStore.updateProfile`, and reloads the boot payload. When the server
theming engine is disabled, Account hides theme actions and the store refuses
selection requests.

## OpenAPI contract

`MarinerEndpoint` is the single typed list of server endpoints/path templates.
`scripts/contracts/refresh_openapi_manifest.py` extracts the used endpoints and
DTO fields from the server OpenAPI spec into
`Packages/MarinerKit/Tests/MarinerKitTests/Fixtures/openapi-used.json`;
`openapi-dto-fixtures.json` holds matching decoding fixtures. `ContractTests`
fail if client endpoint samples or DTO fixtures drift from the manifest.
The pinned schema checks run offline with mutation tests. The scheduled
`upstream-contract.yml` job compares the manifest against server main.
Smart playlist responses carry comma-separated sort keys; writes use arrays.
Editing preserves unsupported rules and secondary sorts on unrelated changes.

On 2026-12-19 the manifest was refreshed against release tag `v0.4.0`
(`437b4107`, `openapi/spec.json` sha256 `38917b74...`, spec version `0.4.0`).
The 0.4.0 wire drift is additive HDR/10-bit support: optional `hdr` query
parameters on HLS start and direct stream, optional `hdr` on the download
request, required `hdr`/`delivered_mode` on download responses,
`hdr_available` on download options, `delivered_mode` on HLS sessions, and
`source_hdr`/`high_bit_depth`/`hdr_output_available`/`hdr_output_codec` plus
color metadata on technical info. Older servers omit these keys; Swift DTOs
decode the HDR flags with SDR defaults, and the client sends `hdr` only on
explicit opt-in so default requests remain SDR tone-mapped and compatible
with servers before 0.4.0. `MediaLibrary.language` remains pinned and unread,
and `TechnicalInfo.audio_tracks` continues to decode additively for
`foreign_audio` subtitle selection. API requests carry the device
`Accept-Language` list for server-side metadata and locale selection; a
saved profile `interface.language` preference still takes precedence.

On 2026-12-21 the manifest was refreshed against release tag `v0.4.3`
(`cca80f3a`, `openapi/spec.json` sha256 `d06b5eef...`, spec version `0.4.3`).
Listing, home and continue-watching responses now use summary card DTOs
without detail collections, and TV listing entries carry a required
`episode_count` instead of the full season/episode `seasons` tree. The client
requires `episode_count` or legacy `seasons` (servers before 0.4.3 still
decode), renders the episode count in TV card metadata, and keeps detail
metadata on item, show and season endpoints. Person credit cards no longer
derive role lines from listing cast/crew arrays, matching the server's
credits semantics. Genres expose an optional canonical `key` alongside the
server display name; all six app locales localize the 32 catalog keys, with
title-cased server-name fallback for open-tail provider labels and servers
before 0.4.3 that omit `key`. The pinned schema keeps the legacy `SeasonEntry`
fixture without a server schema mapping so compatibility decoding stays
covered.

### Server authentication capability evidence

Authentication support is verified from server source at actual release tags,
never from the OpenAPI `info.version`. Release tags through `v0.3.0`
(`v0.1.0` `7993c9df`, `v0.1.1` `11fc7261`, `v0.2.0` `b8eff183`, `v0.2.1`
`6ec13940`, `v0.3.0` `cee4dc57`) only read `mariner_session` from the `Cookie`
header in `crates/api/src/middleware/auth.rs`; none accepts
`Authorization: Bearer`. Release tag `v0.4.0` (`437b4107`, MAR-265) implements
Bearer precedence over cookies for native clients and API consumers. The
client's bearer-only transport therefore requires server `v0.4.0` or newer;
no capability endpoint is assumed and older tags are not compatible.

## Privacy, localization and release

`Mariner/Resources/PrivacyInfo.xcprivacy` and
`MarinerMac/Resources/PrivacyInfo.xcprivacy` declare no tracking, no collected
data and the UserDefaults required-reason API. Every shipped locale in both
resource folders has an `InfoPlist.strings` localizing
`NSLocalNetworkUsageDescription`. CI runs `bash scripts/verify.sh --all`,
including the Release generic iOS device build and `macos-build`/`macos-test`
for the ad hoc signed macOS v1-RC development candidate, all with warnings
treated as failures. See the [release runbook](release.md) for iOS archive
validation, distribution and device checks and the macOS v1-RC validation
boundary; the macOS candidate is not distribution signed, notarized or
distributed through TestFlight.

## Testing and harness

See [testing.md](testing.md) for gates, ADR guards, Swift Testing patterns,
hosted macOS tests, simulator smoke steps and the Mac v1-RC manual validation
boundary. `bash scripts/verify.sh` is the scoped entry point;
`bash scripts/verify.sh --all` is the release gate.
