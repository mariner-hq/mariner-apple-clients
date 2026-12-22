# iOS viewer parity audit: web v0.4.3 vs Mariner

Audit base: this repository at `96b6d22`. Reference: the read-only `web/`
checkout of `mariner-hq/mariner` at tag `v0.4.3`
(`cca80f3af470c48a763b068711e67c75cb594c92`), plus that reference's
`docs/architecture.md` and `openapi/spec.json`.

Scope: static source comparison of the web viewer routes, actions and client
behaviour against the actual `Mariner/` target and shared `MarinerKit`
stores/client, with the recent `MarinerMac` implementation
(`docs/macos-viewer-parity.md`) for cross-platform context and the same gap
IDs (G1-G14). No app, server, network, real data, hardware or VoiceOver run
was performed. Statuses below describe source-level coverage, not runtime
parity. Paths under `web/` are in the read-only reference checkout; other
paths are in this repository.

## Relationship to the macOS audit

| Gap | iOS source state | Evidence |
|---|---|---|
| G1 Viewer SSE | Covered | `Mariner/App/RootView.swift` creates one foreground `ViewerEventCoordinator` for downloads, Home, Activity, party discovery and devices; reconnect and coalesced refreshes live in `Packages/MarinerKit/Sources/MarinerKit/Stores/ViewerEventCoordinator.swift`. Recent Mac work wired the same coordinator. |
| G2 Subtitle management | Covered | `Mariner/Features/Detail/ItemDetailView.swift` opens `Mariner/Features/Subtitles/SubtitleManagementSheet.swift`; `SubtitleManagerStore` covers provider search, preview, download, quota and delete. Mac added parity after the baseline audit. |
| G3 Related titles | Covered | `RelatedTitlesSectionView` in `Mariner/Features/Shared/DetailComponents.swift` is mounted on item, show and season detail; `RelatedTitlesStore` owns movie/show/season rules, cancellation and auth expiry. |
| G4 Genre/person filters and compound sort | Partial | Genre browse uses `BrowseGridView` with `BrowseFilterSheet`, `BrowseSortSheet` and `ActiveFilterChipRow`. `Mariner/Features/Search/PersonDetailView.swift` has a filter sheet and view toggle but only a single-key sort menu (`PersonDetailStore.setCreditSort`) and no active chip row. Recent Mac added compound sorting and active chips to both. |
| G5 HDR/10-bit | Missing | Both `DownloadOptionsView` and `PlayerModel` omit HDR. Kit already decodes `DownloadOptions.supportsHDR`, `TechnicalInfo.sourceHdr/highBitDepth/hdrOutputAvailable`, `HlsSession.deliveredMode`, and exposes `DownloadsStore.startDownload(...,hdr:)` and `MarinerClient.startHlsSession(...,hdr:)`. Mac prepared-download HDR is implemented in `MacDownloadOptionsDraft`/`MacDownloadOptionsView`. |
| G6 Party live controls | Partial | `PartyLivePlayerView` has seek, -10/play/+10, chat, reactions, shared burn-in settings, PiP and AirPlay, but not volume/mute, fullscreen, sidecar subtitle selection/sync/style, chapters, trickplay, skip-marker pill or shortcuts. |
| G7 Solo controls and shortcuts | Missing | `PlayerControlsView` has no volume or mute control; `PlayerModel` never exposes volume/mute; no player keyboard shortcut map exists. Native PiP/AirPlay exist and the pushed player is full-bleed, substituting for fullscreen. Recent Mac added volume/mute and M/P/S key handling. |
| G8 Card quick actions | Covered | `ItemActionMenu` and `MediaCardActionEligibility` expose Play, Add to collection and Download from browse and favorites cards; show cards offer collection membership only. |
| G9 Playback preference side effects | Partial | Reads `PlaybackPreferences` at load and flips `playback.autoplay_next` from Next Up; never writes `playback.default_volume`, treats `on_finish=home|details` as dismiss only, and keeps subtitle style in memory (`SubtitleStyle.swift` explicitly session-only) where web persists `mariner.player.subtitle-style` in localStorage. |
| G10 About/Roadmap/Donate | Partial | `AboutView`, `RoadmapView` and `DonateView` exist and About lists bundled provider notices/logos. About is reachable only through More (full navigation), not the shell menu, simple/kid navigation or signed-out login footer; Roadmap is a static text/link page rather than web's mock release list. |
| G11 Direct Stream remux | Missing | `PlaybackPlanner` chooses direct or HLS only; `MarinerClient.streamURL(itemId:)` builds a bare `/stream` URL without remux parameters. `openapi/spec.json` accepts `container`, `video_codec`, `audio_codec`, `start_seconds` and `hdr` on `/stream`; web `direct-play.ts` remuxes compatible MKV/WebM/AVI/FLV pairs. |
| G12 Shell chrome and edge states | Partial | No activity bell/popover; Activity is a full-navigation More row whose badge only populates after the Activity screen has loaded; Activity has no background polling; Appearance is hidden when the theme engine is disabled instead of showing web's warning banner; Preferences does not filter an `accessibility` section like web. |
| G13 Guest share and first-run registration | Missing | No register probe/call or guest routes/endpoints in `MarinerEndpoint`; `/api/v1/auth/register` and 15 `/api/v1/share/{token}` paths exist in OpenAPI. |
| G14 Original-file download | Supported | `Mariner/Features/Downloads/DownloadOptionsView.swift` stages the original through `DownloadOptionsStore.prepareOriginal`/`MarinerClient.stageOriginalDownload` and presents a native share/save sheet. iOS has this while Mac documents an intentional omission. |

iOS-specific gaps are numbered G15-G18 in section 11.

## Status vocabulary

| Status | Meaning |
|---|---|
| Supported | iOS has a matching route/action over shared `MarinerKit` or an equivalent native view. |
| Partial | iOS has the surface, but actions, states, controls or settings are narrower or behave differently at source level. |
| Missing | No iOS surface or Kit call was found. |
| Substituted | Deliberate native/platform replacement (native tabs, sheets, PiP/AirPlay or offline library instead of browser chrome). |
| Web-hidden | Route exists in web source but is gated off in v0.4.3 (`web/src/lib/surfaces.ts`). Not an iOS parity target. |
| Unverified | Source alone cannot settle behaviour; needs runtime or product confirmation. |
| Admin-only | Web admin surface intentionally outside the iOS viewer target. |

## 1. Viewer route inventory

| Web route(s) | Web surface | iOS surface | Status | Evidence / notes |
|---|---|---|---|---|
| `/` | Home, Hearth spotlight, rails, tour | `HomeView` tab | Supported | `web/src/pages/shell/HomePage.tsx`; `Mariner/Features/Home/HomeView.swift`. Video-only feed, spotlight selection, Together room/invite, rails and first-run tour exist. Failed Home offers Retry and Downloads for validated local copies. Minor rail affordance/copy differences are G16. |
| `/library` (`library`, `section`, `sort`, `view`, filter params) | Library browse with switcher, filters, sort, view | Libraries tab plus pushed `LibraryBrowseView` | Supported / Substituted | Web keeps filter/sort/view in URL; iOS uses native tab and stack state (`Mariner/Features/Home/LibrariesView.swift`, `Mariner/Features/Browse/LibraryBrowseView.swift`, `BrowseGridView.swift`). Recursive filters, compound multi-key sort, grid/list and paging are present. |
| `/item/$id` | Item detail | `ItemDetailView` | Partial | Hero, details, credits, trailers, Play, favorite, subtitles, download, watch together, collection and related titles exist (`Mariner/Features/Detail/ItemDetailView.swift`). Missing tappable genre chips, episode back-to-season link; trailers render as a list; credit collapse thresholds differ; admin tools are admin-only. See G15. |
| `/show/$id` | Show detail | `ShowDetailView` | Partial | Seasons, first-episode Play, add-to-collection, trailers, credits, production companies, genre chips and related shows exist (`Mariner/Features/Detail/ShowDetailView.swift`). Genre chips are not links; admin resolve is admin-only. |
| `/season/$id` | Season detail | `SeasonDetailView` | Partial | Hero, episode rows with separate detail/Play, paging, trailers, credits, genres and related shows exist (`Mariner/Features/Detail/SeasonDetailView.swift`). Genre chips are not links; admin resolve is admin-only. |
| `/person/$id` | Person header and credit browse | `PersonDetailView` | Partial | Person header, credits, filter sheet, view toggle, paging and sort menu exist (`Mariner/Features/Search/PersonDetailView.swift`). Sort is single-key and active filter chips are absent; see G4. |
| `/genre/$id` | Genre browse | `BrowseGridView` genre route | Supported | `AppRoute.genre` mounts `BrowseGridView(scope: .genre(id:))`; filters, compound sorts, view toggle, active chips and paging match `web/src/pages/browse/GenrePage.tsx`. |
| `/genres` | Genres directory | `GenresView` | Supported | Artwork cards, canonical localized names and fallback, count and paging align with `web/src/pages/browse/GenresListPage.tsx`. |
| `/people` (`sort`, `roles`, `view`) | People directory | `PeopleView` | Supported | Multi-role chips (actor/director/writer plus an iOS All chip), sort menu, grid/list, paging and empty states exist (`Mariner/Features/Search/PeopleView.swift`). iOS offers the three people sort fields with their natural server directions; low-impact divergence from web's generic sort menu. |
| `/search` (`q`, `filter`) | Search palette (All/Movies/TV/People) | Pushed `SearchView` | Partial / Substituted | Debounced `SearchStore`, suggestions, scopes, People rows and paging exist (`Mariner/Features/Search/SearchView.swift`). Web filters one response client-side across tabs; iOS scopes request server `type` and clear/reload on tab change (G18). Music is filtered client-side and hidden on both. |
| `/favorites` (`sort`, `view`, filters) | Favorites listing | `FavoritesView` | Supported | Filters, compound sorts, paging, empty Browse action and localized states exist (`Mariner/Features/Favorites/FavoritesView.swift`); iOS adds the shared card action menu. |
| `/collections` | Collections and smart playlist overview | `CollectionsView` / `CollectionsOverviewScreen` | Supported / Substituted | Merged cards, client sort name/count, grid/list, create collection, new playlist and delete/rename menu exist (`Mariner/Features/Collections/CollectionsView.swift`). iOS adds collection rename UI; creation uses native alerts rather than dialogs. |
| `/collections/$id` | Collection detail | `CollectionDetailView` | Supported | `BrowseGridView` collection scope with filters, compound sorts, view toggle, per-card remove, delete confirmation and paging (`Mariner/Features/Collections/CollectionDetailView.swift`). Native stack back replaces the web breadcrumb. |
| `/collections/new`, `/smart-playlists/$id`, `/smart-playlists/$id/edit` | Smart playlist builder/detail/edit | `SmartPlaylistsView`, `SmartPlaylistEditorView` sheets | Supported | Recursive AND/OR rules, multi-key sorts, debounced preview, unknown-node preservation, detail summary and confirmed delete exist. iOS has no separate URL for these screens; native presentation is more permissive than web's two-level editor guard. |
| `/activity` | Activity feed | `ActivityView` | Partial | Paginated feed, retry, mark-all-read and session-local unread baseline exist (`Mariner/Features/Activity/ActivityView.swift`, `ActivityStore`). No bell/popover, route lives only under More (full navigation), and the store is not loaded until the screen opens; see G12. |
| `/downloads` | Downloads manager | `DownloadsView` | Partial / Substituted | Server preparation states, progress, expiry, device, size, waiting-for-playback, cancel/retry/delete confirmation and live refresh exist (`Mariner/Features/Downloads/DownloadsView.swift`). The options sheet omits HDR (G5); simple/kid shells expose the manager only after local copies exist. |
| `/party/$id` and `/player/$id?party=` | Party lobby and live player | `PartiesView`, `PartyLobbyView`, `PartyLivePlayerView` | Partial / Substituted | Lobby join/ready/start/leave/ended/membership-loss, live timeline, chat, reactions, pause card, shared burn-in, PiP/AirPlay and seek hold exist. Live controls are narrower (G6) and the lobby does not auto-enter live (G17). iOS adds a `/parties`-equivalent destination; web has no party list route. |
| `/player/$id` | Full-bleed solo player | Pushed `PlayerView` | Partial / Substituted | Direct/HLS fallback, resume, markers, trickplay, subtitles/burn-in, chapters, Next Up, speed, native audio, quality caps, PiP/AirPlay, Now Playing and offline copies exist. Missing HDR (G5), volume/mute and shortcuts (G7), remux (G11), and preference side effects (G9); in-app mini-player is substituted by PiP/full-bleed. |
| `/profile` | Profile, appearance, stats, prefs, password, devices | `AccountView` + `PreferencesView` | Partial / Substituted | Profile/avatar/name, theme, stats, preferences, Easy Reading, password, devices and sign-out exist (`Mariner/Features/Account/*`). Name save is explicit rather than debounced; appearance engine-disabled warning and accessibility-section filtering differ (G12). PIN unlock is an iOS extra. |
| `/login` | Sign-in | `LoginView` | Partial / Substituted | Server address memory, cleartext warning, credentials, session expiry notice and Keychain persistence exist (`Mariner/Features/Auth/LoginView.swift`). No deep-link redirect, no registration-open probe, and no About link in the login footer; see G13 and G10. |
| `/register` | First-run admin registration | None | Missing | Web probes `POST /api/v1/auth/register` and creates the first admin (`web/src/pages/auth/RegisterPage.tsx`, `hooks/use-auth.ts`); `MarinerEndpoint` has no register case and `LoginView` has no registration path. G13. |
| `/setup` | First-run admin wizard | None | Admin-only / Missing | Admin-gated welcome, providers, folders and scan wizard (`web/src/pages/setup/SetupWizardPage.tsx`). Unreachable from iOS first run. |
| `/about` | Public attribution and licenses | `AboutView` | Partial | Provider notices, bundled logos, links, license and version exist (`Mariner/Features/Meta/AboutView.swift`). Reachable only from More in full navigation; absent from shell menu, simple/kid navigation and signed-out login/guest entry (G10). |
| `/roadmap` | Roadmap/releases | `RoadmapView` | Partial | Localized text plus external roadmap-doc link (`Mariner/Features/Meta/RoadmapView.swift`); web renders a mock-backed release/change list (`web/src/pages/meta/RoadmapPage.tsx`, `hooks/use-meta.ts`). Low priority. |
| `/donate` | Support cards | `DonateView` | Supported | Informational cards match web's no-dead-link intent (`Mariner/Features/Meta/DonateView.swift`); iOS adds only the verified GitHub Sponsors link. |
| `/share/$token`, `/share/$token/library/$libraryId`, `/share/$token/show/$showId`, `/share/$token/season/$seasonId`, `/share/$token/watch/$id` | Public token-scoped guest browse and play | None | Missing | Active public routes (`web/src/routes/guest.routes.ts`, `web/src/features/guest/*`); 15 `/api/v1/share/{token}` paths in OpenAPI. No Kit endpoints, guest client or guest player. G13, larger addition. |
| `/music`, `/artist/$id`, `/album/$id` | Music pages | None | Web-hidden | `surfaces.music = false`; hidden from nav, Home video feed and search. iOS consistently filters music from Home, libraries, search and downloads; item route still opens if reached directly. Not a parity target. |
| `/remote` | Cast gesture remote | None | Web-hidden | `surfaces.remote = false`; remote now-playing is mock-backed (`web/src/pages/party/RemotePage.tsx`, `use-remote-now-playing.ts`). Not a parity target. |
| `/403`, `/500`, `/offline`, `/demos/errors`, `/demos/language`, catch-all 404 | Error and demo pages | Native loading/error/empty states | Substituted | iOS uses in-place message/retry states (`MarinerMessageView`, store errors). Demo routes are web diagnostics, not linked product surfaces. |

## 2. Viewer actions and content gaps

### Home, discovery and collections

| Capability | Web source | iOS source state | Status |
|---|---|---|---|
| Home feed, spotlight, rails | `pages/shell/HomePage.tsx`, `features/home/lib/home-spotlight.ts`, `components/media/MediaRow.tsx` | Shared `HomeStore` + `HomeResponse.videoFeed`/`spotlight(at:)`; `HomeView` masthead, `SpotlightCardView`, `MediaRowView`. Server order preserved; daily UTC rotation matches. | Supported |
| Direct Play affordance on Home rails | `MediaRow` passes `onPlay` for continue-watching and up-next; hover Play opens the player | `HomeView` wraps `WideCardView` only in `ArtworkLink(value: .item(id))`, so the card opens detail; spotlight has Play and Details. Featured rail heading stays `strings.home.featured` even when a featured item is promoted, where web shows "More to discover". | Partial (G16) |
| Home watch-together spotlight | `TogetherSpotlight`, `selectHomeRoom`, `canStartRoom`: spotlight + full navigation + loaded party query | `HomeTogether.spotlight` shares the rules; room beats invite, invite only for playable movie/episode; shared `PartyDiscoveryStore`. | Supported |
| Library browse with switcher, filters, compound sort, view toggle, paging | `LibraryPage.tsx`, `BrowseToolbar.tsx`, `FilterSheet.tsx`, `SortMenu.tsx`, `FilterChips.tsx` | `LibraryBrowseView`, `BrowseGridView`, `BrowseFilterSheet`, `BrowseSortSheet`, `ActiveFilterChipRow`; all 13 sort fields, recursive AND/OR filters, validation and chips. URL state replaced by native stack state. | Supported / Substituted |
| Library card quick actions | `LibraryGrid.tsx`, `PosterCard.tsx`, `ItemActionMenu.tsx`: hover Play, overflow Play/Add to collection/Download | `ItemActionMenu` on browse and favorites cards; `MediaCardActionEligibility` reuses detail rules for missing sources, music, episodes and local copies. Menu is always visible instead of hover-only. | Supported |
| Favorites filters, sort, paging | `FavoritesPage.tsx` | `FavoritesView` with `FavoritesStore`, shared filter/sort sheets, chips and paging; empty Browse action. iOS adds card action menu. | Supported |
| Genres directory and genre browse | `GenresListPage.tsx`, `GenrePage.tsx` | `GenresView` cards; `BrowseGridView` genre scope with filters, compound sort, view toggle and chips. | Supported |
| People directory | `PeopleListPage.tsx` | `PeopleView` with multi-role chips, sort, grid/list and paging. | Supported |
| Person credits filters and compound sort | `PersonPage.tsx` + `BrowseToolbar`: compound `SortMenu`, `FilterSheet`, `FilterChips`, view toggle | `PersonDetailView` has filter sheet and view toggle but a single sort menu (`setCreditSort`) and no active filter chip row. Shared `BrowseStore` already supports sorts lists and filters. | Partial (G4) |
| Search palette, scopes, suggestions, people hits, paging | `SearchPage.tsx`, `SearchStore` equivalents | `SearchView` over shared `SearchStore`: debounce, suggestion, All/Movies/TV/People scopes, people-only and filtered-empty states, paging. Tabs refetch per scope rather than filtering one response; pushed screen with `.searchable` replaces modal palette. | Partial / Substituted (G18) |
| Collections overview and smart playlists | `CollectionsPage.tsx`, `SmartPlaylists*` pages | `CollectionsOverviewScreen` merges manual and smart playlists, client sort name/count, grid/list, create/rename/delete, editor sheet with recursive rules and live preview. | Supported |
| Collection detail | `CollectionDetailPage.tsx` | `CollectionDetailView` + `BrowseGridView`: filters, compound sorts, view toggle, per-card remove, delete confirmation, paging. | Supported |
| Collection picker membership probe, remove, delete | `CollectionPickerDialog.tsx`, `use-collections.ts` | `AddToCollectionView`, `CollectionsStore` probes membership and toggles items/shows; create-and-add supported. | Supported |
| Library/Home empty admin scan actions | `LibraryPage.tsx` `useStartScan`, `HomeEmptyState.tsx` | Absent; admin-only. | Admin-only |

### Detail content and actions

| Capability | Web source | iOS source state | Status |
|---|---|---|---|
| Item detail subtitle management (available tracks, provider search, preview, download, delete, OpenSubtitles credit) | `ItemDetailPage.tsx` opens `SubtitlePickerDialog.tsx` + `use-subtitles.ts` | `ItemDetailView` exposes Subtitles for movie/tv (or non-music fallback) and opens `SubtitleManagementSheet` backed by `SubtitleManagerStore`; includes language filter, fps ordering, quota/disabled errors and confirmed delete of downloaded tracks. | Supported |
| Show/season detail subtitle management | Web shows Subtitle button only on item detail (`canHaveSubtitles` for movie/tv items) | Same: item detail owns management; show/season do not offer it. | Supported |
| Related titles on item, show, season | `RelatedItems.tsx`, `useRelatedItems`/`useRelatedShows` | `RelatedTitlesSectionView` on all three, sharing `RelatedTitlesStore`; episodes resolve containing show via season and exclude it; music never requests. | Supported |
| Credits collapse and expand | `ItemDetailShared.tsx` `CAST_COLLAPSED = 8`, `CREW_COLLAPSED = 6`; `CreditsSection.tsx` reuses them | `CreditSectionPolicy` in `ItemDetailMetadata.swift` collapses cast at 16 and crew at 8; `CastCrewSectionView` renders localized Show more/Show less toggles and person links only in full navigation. Source-level thresholds differ from web v0.4.3. | Partial (G15) |
| Tappable genre chips | `GenreChips.tsx` buttons navigate to `/genre/$id` on item/show/season | Item detail shows genres as plain text; show/season `GenreChipRow` renders non-interactive chips (`DetailComponents.swift`). Genre browse exists over `AppRoute.genre`. | Missing (G15) |
| Episode hero context and back-to-season | `ItemDetailPage.tsx` builds show-aware episode title and `backLink` to `/season/$id` | `ItemDetailView` shows `showTitle` as eyebrow and episode title, but no back-to-season link; `DetailHeroView` has no backLink parameter. | Partial (G15) |
| Trailers | `TrailersSection.tsx`: one primary Trailer button (first official, else first playable) | `TrailersSectionView` lists every playable http/https trailer as links; hidden when none. | Partial (presentation, G15) |
| Detail actions: Play/Resume, favorite, add to collection, watch together, download | `ItemDetailPage.tsx`, `ShowDetailPage.tsx`, `SeasonPage.tsx` | Item detail actions and show/season Play, add-to-collection exist (`ItemDetailView`, `ShowDetailView`, `SeasonDetailView`). iOS gates Download and Watch together to full navigation; episodes omit collection; missing sources offer offline-only play when a local copy exists. | Partial / Supported |
| Admin metadata, art and resolve tools | `MetadataEditDialog.tsx`, `ArtPickerDialog.tsx`, `ResolveMetadataDialog.tsx` | Absent. | Admin-only |

### Global shell, auth, meta and profile gates

| Capability | Web source | iOS source state | Status |
|---|---|---|---|
| Navigation shell | `AppShell.tsx`, `ShellNav.tsx`, `ShellRail.tsx`, `ShellNavStrip.tsx`, `ShellBottomNav.tsx`; theme `layout.nav` roles | Native `TabView` + `NavigationStack` over `AppRoute`: Home, Libraries, More (full) or Favorites (simple/kid), Account (`Mariner/App/RootView.swift`, `AppRoute.swift`). Selected tab persists in `@AppStorage`; web persists URL and rail state. | Substituted |
| Search entry from every shell surface | Top-bar search form + Cmd/Ctrl-K (`ShellTopBar.tsx`, `AppShell.tsx`) | `ShellSearchLink` on Home, Libraries, Account, Favorites (simple/kid); Search row in More; Account Search row. No keyboard chord. | Supported / Substituted |
| Activity bell, unread dot, top-3 popover, mark all read | `ShellTopBar.tsx`, `ActivityList.tsx`, `use-activity.ts` | No bell or shell unread indicator. Activity is a More discovery row with numeric badge once `ActivityStore` is loaded; `ActivityView` supports mark-all-read and local unread baseline. `ActivityStore` has no persistence or background polling. Web maps `unread` away in `toActivityEntry`, so its live dot is also limited. | Partial / Substituted (G12) |
| Active party indicator | `PartyNavIndicator.tsx` in `ShellTopBar`: popover of active rooms, refresh on open | `PartyIndicatorView` in Home masthead, Libraries/Account/More/Favorites toolbars: sheet of active rooms, live count badge, refreshes shared store on open. Hidden until rooms load; available in all navigation sets. | Supported / Substituted |
| Profile menu: Open profile, About, Help, Easy Reading, Sign out | `ShellTopBar.tsx` dropdown | Account tab + Account rows; `ShellMenuView` menu has Help tour replay and Easy Reading toggle only. About lives in More (full navigation); sign out is the Account button. | Partial / Substituted (G10, G12) |
| Help tour replay and first-run completion | `WelcomeTour.tsx`, `use-welcome-tour.ts` | Five-step `WelcomeTourView`; first-run saves `onboarding.tour_completed` only after confirmed write with retryable failure; replay closes locally without writing; RTL arrows, Escape/hardware arrows and adaptive composition. | Supported |
| Login/session validation | `LoginPage.tsx`, `AuthGuard.tsx` | `LoginView`, `SessionStore` validate the restored session once, preserve Keychain sessions, show expiry notices, remember the server address, identify all HTTP connections and explain TLS trust failures. | Supported / Substituted |
| First-run admin registration | `RegisterPage.tsx`, `useRegistrationOpen` | None; no register endpoint/probe. | Missing (G13) |
| About/Roadmap/Donate routes | `AboutPage.tsx`, `RoadmapPage.tsx`, `DonatePage.tsx`, shell/profile/login links | Views exist under More (full navigation only). About absent from login footer and shell menu; Roadmap content differs from mock release list; Donate informational cards match. | Partial / Supported (G10) |
| Public guest share routes | `routes/guest.routes.ts`, `features/guest/*` | None; no share endpoints or guest player. | Missing (G13) |
| Profile gates and navigation sets | `navFor(theme.layout.navSet)`; `kid` forces kid navigation; web filters nav links only, leaving routes, bell, party indicator and profile menu available | iOS `ThemeStore.navigationSet(profileKind:)`: kid forces kid; grandparent maps full theme navSet to simple; otherwise theme navSet. MainTabView replaces More with Favorites outside full. Activity/About/Parties/Downloads are in More or gated: Downloads link appears outside full only with local copies; About/Activity disappear outside full; item detail hides Download and Watch together outside full; Home Together polling and item-detail party discovery require full navigation; person links in credits require full navigation. Search discovery still links Genres/People/Collections in every set. | Stricter than web (Substituted; verify product intent) |
| Rating visibility and profile kind | `use-show-rating.ts` (kid false, theme capability, unknown fail closed); `kind-label.ts` | `RootView` injects `theme.shouldShowRatingText(profileKind:)`; kid false, otherwise `ThemeCapabilities.showRatingText`; cards/details/rows honor environment. Account shows localized persona, kind note, content limit and role. | Supported |

### Realtime refresh

| Capability | Web source | iOS source state | Status |
|---|---|---|---|
| Viewer SSE invalidation and reconnect | `hooks/use-event-source.ts`; Home (`use-items.ts`), downloads (`use-downloads.ts`), party presence (`use-party-presence.ts`), activity recent events, devices (`use-devices.ts`) | `ViewerEventCoordinator` started and stopped by `RootView` on active scene/session boundary. Coalesced trailing refresh for `download.updated`, party created/ended, scan/library completion and enrichment run-complete to Home, low-frequency activity events, `session.revoked` to devices; reconnect refreshes loaded stores; 401 maps to session expiry; 503/backoff handled by `ViewerEventStream`. | Supported |
| Downloads live refresh | `download.updated` SSE plus 2 s active/5 s idle poll fallback | SSE refresh plus `DownloadsStore.startMonitoring` 2 s polling only while active; foreground refresh on scene active and Downloads screen appear. No idle 5 s poll. | Supported / Partial |
| Party discovery refresh | Shared `useActiveParties` 30 s/5 s poll + shell presence sync | Account-bound `PartyDiscoveryStore.monitor` 30 s/5 s gated by eligibility/visibility/scene; SSE presence hints refresh only if already loaded; Home and detail gate polling on full navigation, scene, selected tab and presented sheet; shell party indicator refreshes on open. | Supported |
| Activity refresh | Web feed query is not SSE-subscribed; recent activity (admin) uses low-frequency events | `ActivityStore.refreshIfLoaded` on low-frequency viewer events; requires first load; no background polling/persistence. Session-local unread baseline is a different design from web's omitted `unread`. | Supported (extra refresh) |

## 3. Playback settings, controls and shortcuts

| Capability | Web v0.4.3 | iOS (source) | Status |
|---|---|---|---|
| Direct play and adaptive HLS | `features/player/lib/direct-play.ts`: direct, remux (fMP4 stream copy for compatible MKV/WebM/AVI/FLV), or HLS; direct/remux failure falls back to HLS | `PlaybackPlanner` chooses direct or HLS only; `PlaybackEngine` anchors one direct-to-HLS fallback and fresh-HLS retry; no remux mode (`PlaybackModels.swift`, `PlaybackEngine+Sources.swift`, `PlayerModel.swift`). | Partial (G11) |
| HDR/10-bit solo HLS opt-in | `lib/hdr-capability.ts` display/codec gate; `SettingsQualitySection.tsx` switch; `PlayerProvider.tsx` re-mints with `hdr=true` and reflects `delivered_mode` | No toggle or capability check in `PlayerModel`/`PlayerSettingsSheet`; `PlaybackService.startHlsSession` has no `hdr` overload; Kit has `MarinerClient.startHlsSession(...,hdr:)`, `HlsSession.deliveredMode` and `TechnicalInfo` HDR fields unused. | Missing (G5) |
| Resume prompt and progress writes | `PlayerProvider.tsx`, `ResumeDialog.tsx`, `use-position-persistence.ts` | `PlaybackResumePlanner`, `PlaybackProgressRecorder`, `PlayerView` resume/start-over panel, throttled saves, 5% floor and 95% completion semantics; offline durable per-copy resume. | Supported |
| Skip markers, chapters, trickplay preview | `SkipMarkerPill.tsx`, `SettingsChaptersSection.tsx`, `use-trickplay-status.ts` | Solo `activeSkipMarker` pill, chapter list with current highlight and selection, trickplay scrub preview, marker/trickplay polling (`PlayerModel.swift`, `PlayerSettingsSheet.swift`, `PlayerControlsView.swift`). | Supported (solo) |
| Next Up, autoplay, countdown wait | `NextUpCard.tsx`, `use-player-preferences.ts`, `PlayerShell.tsx`; zero wait advances immediately | `NextUpOffer` and Next Up logic in `PlayerModel`/`NextUpCardView`; zero wait advances immediately; autoplay write updates settings and pauses countdown until confirmation. | Supported |
| Subtitle discovery, selection, forced, burn-in request/retry, sync, style | `SettingsSubtitlesSection.tsx`, `subtitle-preference.ts`, `use-subtitle-state.ts`; style persisted in localStorage `mariner.player.subtitle-style`; sync resets per item | `PlayerSubtitleSession`, `PlaybackEngine+BurnIn`, `PlayerSubtitleSettingsSection`; WebUI selection solver and burn request/retry/revert are covered. Sync and style are session-only; sync resets per item, style resets when a new player opens (`SubtitleStyle.swift`). | Partial (G9) |
| Quality selection | hls.js levels parsed from master playlist; Safari native HLS read-only; HDR toggle when eligible | `PlaybackQualityCap` from verified server active tiers passed to AVPlayer `preferredMaximumResolution`/`preferredPeakBitRate`; automatic or preferred max; unsupported/single-tier notes. No HDR toggle (G5). | Partial |
| Native audio track options | Audio settings tab intentionally empty (`NO_AUDIO_TRACKS`) because HLS muxes one audio stream | Settings sheet shows audible options for direct/offline when multiple playable options exist; pending/effective state and failure copy (`PlaybackEngine+Audio.swift`, `PlayerSettingsSheet.swift`). | iOS extra |
| Playback speed | No speed control in player settings | 0.5x to 2x speed buttons for solo direct/HLS/offline; reset/hidden in party; preserved across HLS restarts (`PlaybackSpeed`, `PlayerSettingsSheet.swift`). | iOS extra |
| Playback preferences read/write | `use-player-preferences.ts`: volume slider writes `playback.default_volume` after 600 ms; `on_finish=home|details` navigates Home or item detail (`finish-routing.ts`) | Reads prefs at item load; autoplay writes `playback.autoplay_next`; default volume only initializes AVPlayer; `on_finish` closes the player (`finishShouldDismiss` true for both home and details) returning to whichever screen is underneath; no preference refresh while open. | Partial (G9) |
| Volume and mute | `PlayerControls.tsx` mute button and volume popup; `use-player-volume.ts` +/-5 shortcuts | No volume or mute UI in `PlayerControlsView`; `PlayerModel` only passes `settings.defaultVolume` at start and has no volume/mute state or setter; device hardware volume is the only system control. | Missing (G7) |
| Keyboard shortcuts | `use-player-shortcuts.ts`: Space/K play, Left/Right seek 10 s, Up/Down volume 5, M mute, F fullscreen, P PiP/mini, S skip marker, Escape exit fullscreen/overlays; ignores interactive controls | No player key handler. `WelcomeTourView` has arrow/Escape keys; `PlayerView` only sets `.keyboardShortcut(.cancelAction)` on the error-panel Close button. iPad hardware keyboards get no player shortcut set. | Missing / Substituted (G7) |
| Mini-player and browse while playing | `PlayerProvider` sits above routes; PiP/mini collapses to floating card and keeps session across navigation | `PlayerView` is pushed; `onDisappear` tears down model and posts Home refresh; closing ends playback. Native PiP (`PictureInPictureController`) and AirPlay route picker provide system background/video overlay; `UIBackgroundModes` includes audio. No in-app floating mini-player. | Substituted |
| Fullscreen | `PlayerControls.tsx` fullscreen toggle/exit | Player is already full-bleed (navigation bar, tab bar, status bar hidden), supports rotation; no explicit fullscreen control. | Substituted |
| System integration | Browser `<video>` only | Now Playing metadata/remote play/pause/toggle/seek, audio-session category/interruptions, PiP, AirPlay (`PlayerSystemIntegration.swift`, `PictureInPictureController.swift`, `AirPlayRouteButton.swift`). | iOS extra / Substituted |
| Offline playback isolation | Web has no local offline-copy library | `PlayerModel.loadOffline`, `OfflineRepository`, local-only resume, missing-copy error never falls back online; `PlayerView` prefers a validated local copy when present even from normal Play. | iOS extra |

### Shortcut summary

| Key | Web v0.4.3 | iOS |
|---|---|---|
| Space / K | Play/pause | Missing |
| Left / Right | Seek -/+10 s | Missing |
| Up / Down | Volume +/-5 | Missing |
| M | Mute | Missing (and no mute control) |
| F | Fullscreen | Substituted by full-bleed player |
| P | PiP/mini-player | Missing shortcut; native PiP button exists |
| S | Skip active marker | Missing shortcut; skip pill button exists in solo |
| Escape | Exit fullscreen / close overlays | Only error panel Close (`cancelAction`); no fullscreen overlay state |

## 4. Watch parties

| Capability | Web source | iOS (source) | Status |
|---|---|---|---|
| Entry points | Home Together spotlight, detail Watch together, top-bar party indicator popover | Home Together card, item-detail Watch together (full navigation only), shell `PartyIndicatorView` sheet in all navigation sets, plus More > Parties list and `PartiesView` (iOS extra, no web list route). | Supported / Substituted |
| Lobby: seats, presence, ready gate, Start, Leave, Join, live join confirmation, ended/membership-lost | `PartyLobbyPage.tsx`, `lib/party-presence.ts`, hooks `use-party-actions.ts`, `use-party-room.ts` | `PartyLobbyView`, shared `PartiesStore`, `PartyPresence`; present seats count caller and connected; ready gate requires 2 present and all present ready; live hubs poll without SSE arming seats; membership loss distinguished from removed room; join-live sheet keeps retryable error; ended shows back-to-title. | Supported |
| Live transition from lobby | `PartyLobbyPage.tsx` `goLive` effect navigates to `/player/$id?party=` when a member's lobby flips live | `PartyLobbyView` polls detail and shows a "Back to watching" button; it does not auto-enter the live player. | Partial (G17) |
| Live transport, authoritative timeline, seek hold, reconnect/backoff, pause card, leave confirmation | `PlayerProvider.tsx`, `use-party-mode.ts`, `use-player-session.ts`, `features/player/components/party/PartyPauseCard.tsx` | `PartyLivePlayerModel` over shared `PlaybackEngine`, `PartyTransportSync`, `PartyRoomStream`; server-owned controls, seek hold, pause card with actor, reconnect/backoff, leave confirm (top-left X) and access/room loss overlays. | Supported |
| Chat, reactions, unread, toasts, history ring | `PartyChatPanel.tsx`, `PartyChatToast.tsx`, `PartyReactionsLayer.tsx`, `party-constants.ts`, `use-party-chat.ts` | `PartyChatView` sheet, `PartyChatOutbox`, `PartyChatActivity`; 500-scalar cap, 350 ms/1.05 s pacing, bounded 429 retries, history ring, unread numeric badge, toast cap/timing, reaction whitelist/fly-over/reduced motion. Drawer is a sheet and badge is numeric instead of a dot. | Supported / Substituted |
| Shared subtitle burn-in picker | `SettingsPanel.tsx` shared-burn prop + `SettingsSubtitlesSection.tsx` | Shared burnable track discovery, selection, clearing, pending/failure tracking in `PartySettingsSheet` and `PartyBurnRequestTracker`. | Supported |
| Live player controls and settings depth | `PlayerShell.tsx` reuses `PlayerControls`, `PlayerTopBar`, `SettingsPanel`, `SkipMarkerPill`; provides volume/mute, fullscreen, PiP/mini, captions, chapters, trickplay, sidecar subtitles/sync/style, quality ladder when controllable; HDR hidden in party | `PartyLivePlayerView` has Leave, live/synced status, participant cluster, chat, settings, seek, -10/play/+10, PiP/AirPlay. Missing volume/mute, captions menu, skip-marker pill, trickplay preview, chapters tab, sidecar subtitle selection/overlay/sync/style, keyboard shortcuts. `PartySettingsSheet` has read-only quality/speed notes and shared burn-in only. | Partial (G6) |
| Party list polling/SSE | Shared `useActiveParties` polling 30 s/5 s; viewer SSE presence invalidation | `PartyDiscoveryStore.monitor` 30 s/5 s from Home; RootView foreground refresh; shell indicator refresh on open; `PartyDiscoveryPolicy` gates Home/detail polling; viewer SSE refreshes loaded discovery. | Supported |

## 5. Downloads and offline copies

| Capability | Web source | iOS (source) | Status |
|---|---|---|---|
| Prepared copy options: tier, codec, subtitle burn-in, hardware/codec note, recommendation, HDR opt-in | `components/downloads/DownloadDialog.tsx`, `hooks/use-downloads.ts`; HDR eligible when `options.hdr_available`, source HDR/high bit depth, HEVC/AV1 | `Mariner/Features/Downloads/DownloadOptionsView.swift` has original/copy mode cards, tier/codec pickers, burn-in choices, recommendation from `DownloadMode.recommended(for:)`, hardware note and codec warning. No HDR toggle and `startDownload` omits `hdr` (defaults false). Kit already has `DownloadOptions.supportsHDR`, `TechnicalInfo` HDR fields and `startDownload(...,hdr:)`. | Partial (G5) |
| Original source save | `DownloadDialog` original mode downloads `/api/v1/items/{id}/download/original` in the browser | `DownloadOptionsView` original section stages through `DownloadOptionsStore.prepareOriginal` and `MarinerClient.stageOriginalDownload`, then presents `UIActivityViewController`; temporary file discarded on dismiss. | Supported (iOS ahead of Mac) |
| Downloads manager: states, progress, waiting-for-playback, expiry, device, size, cancel/retry/delete confirmation, live updates | `DownloadsPage.tsx`, `use-downloads.ts`: `download.updated` SSE, 2 s/5 s poll fallback, browser Save link | `DownloadsView`, `DownloadsStore`: queued/waiting/preparing/ready/failed/cancelled metadata, expiry, percent, device, format/size, waiting copy, cancel/retry/delete confirmation, action errors; SSE + 2 s active monitor, foreground refresh. Ready action saves into local offline library instead of browser download link. | Supported / Substituted |
| Local save and offline playback | No web offline library | Account-scoped protected `OfflineRepository`; Save stages authenticated `/downloads/{id}/file`; Play offline on downloads and detail; durable per-copy resume; purge/sign-out cleanup and retry notice. | iOS extra / Substituted |
| Downloads manager visibility per navigation set | Full and simple nav include Downloads; kid nav omits it | More (full) always includes Downloads. Simple/kid Favorites toolbar shows Downloads only when local copies exist. | Substituted / stricter |

## 6. Account, preferences, appearance and profile gates

| Area | Web v0.4.3 | iOS (source) | Status |
|---|---|---|---|
| Profile identity | `ProfilePage.tsx`: debounced auto-save name, avatar grid, persona badge/kind, content limit | `AccountView`, `AccountProfileCard`, `AvatarPickerView`: avatar picker sheet saves immediately; display name has explicit Save; shows username, admin badge, server, persona/kind note, content limit, role. | Supported / Substituted |
| Watch stats | `ActivityCard.tsx` + `WatchBarChart.tsx`: watched hours, completed count, 6-month chart, no retry | `AccountStatsCard`: completed, plays, watch time, 6-month chart, loading/error/retry/empty preserving data. | Supported (iOS extra plays/retry) |
| Registry preferences | `ProfilePage.tsx`: server section order, hidden skipped, `accessibility` section skipped and fixed Easy Reading row, optimistic writes/rollback, dependent next-up wait disabled, debounced slider, reset, interface language in-page | `PreferencesView` + `PreferencesStore`: server section order (including unknown), hidden and onboarding skipped, optimistic overlay/rollback, per-row errors, coalesced writes, dependent disabling, slider local draft committed on editing end (VoiceOver increments commit immediately), reset, language row updates `LanguageStore` live. Does not filter `accessibility` section; Easy Reading is a fixed Account row/toggle outside Preferences. | Supported / Partial (G12) |
| Theme picker | Click-to-apply, engine-disabled warning banner in Appearance with current theme name, catalog retry | `AccountView.appearanceCard` loaded when boot settled and engine enabled; hides entire Appearance section when engine disabled (no warning banner); server default + catalog, busy/error/retry, saved override vs inherited selection. | Partial (G12) |
| Easy Reading | localStorage `mariner.easy-reading`, shell/account switches, CSS `data-reading` | `@AppStorage("mariner.easyReading")` toggle in Account and `ShellMenuView`; `EasyReadingModifier` applies upward-only `.xxLarge` floor and never clamps larger Dynamic Type; rendering tests cover floor. | Supported / Substituted |
| Language | `interface.language` row with Match my device + shipped locales; document reload | Account language card plus registry language row; `LanguageStore` updates locale and RTL live across session; six generated catalogues. | Supported / Substituted |
| Security: password, devices, PIN | Password change dialog; devices rename/sign out/merge with refresh; no web profile PIN UI found | Inline password form with session-probe 401 handling; device menu rename/merge confirmation/revoke with authoritative refresh; PIN unlock card for restricted profiles with retryable wrong-PIN handling (`Auth/pin-override`). PIN is iOS extra. | Supported |
| Sign out | Profile menu sign out | Account destructive button calls `SessionStore.signOut`, clears Keychain session and purges offline copies with retry notice on next sign-in. No confirmation dialog; web menu also signs out directly. | Supported |
| Profile kind, rating and route gates | Theme layout `navSet`; kid forces kid; web hides links only, so discovery/detail Add-to-collection/party indicator/bell/profile routes remain reachable | Kid forces kid; grandparent maps full to simple; simple/kid get Home/Libraries/Favorites/Account tabs; rating text hidden for kid or theme capability false; person links and item detail Download/Watch-together hidden outside full; Home Together and item-detail party discovery require full; Search discovery links remain reachable; About/Activity unavailable outside full, Downloads only with local copies. | Stricter than web (Substituted; verify product intent) |

## 7. Accessibility and RTL

| Area | Web source | iOS source / boundary | Status |
|---|---|---|---|
| Labels, traits, targets, focus | ARIA labels, focus-visible rings, modal focus trap, skip link, arrow navigation on Home | Localized labels/values/hints across shared components; 44 pt minimum targets via `MarinerTypography`/button styles and explicit frames; native focus and sheets; `RootView`/search/empty/loading states expose combined accessibility elements. | Supported at source; runtime focus/traversal unverified |
| Typography and scaling | CSS tokens, `data-reading`, text wrapping | ADR-011 semantic typography; Dynamic Type via `MarinerTypography` and `@ScaledMetric`; `MarinerTypeScaleModifier`; Easy Reading upward floor; rendering tests cover large Dynamic Type, clipping-free growth, Arabic RTL cards, login/tour and message states. | Supported at source; visual review unverified |
| Motion and transparency | `prefers-reduced-motion`, reaction fly-over disabled under reduced motion | `accessibilityReduceMotion` gates matched-transition zoom, player chrome fades, reaction fly-over, countdown transition, onboarding transitions; reduce transparency switches player chrome, subtitle backing and party controls to opaque tokens. | Supported at source |
| RTL and locale | Logical CSS properties, RTL-aware arrows, six web i18n bundles | Six generated locales; `LanguageStore` sets layout direction and locale; `metadataLine` isolates mixed-direction fields; More artwork rotation/sign offsets, Browse filter chip placement and tour arrows mirror for RTL; native SwiftUI layouts mirror. | Supported at source; Arabic full UI/RTL runtime validation manual |
| Automated accessibility coverage | Web component tests and aria attributes | `MarinerUITests/SessionUITests.swift` audits login and localized Libraries screens and runs `performAccessibilityAudit` in the light-theme Accessibility XL and Arabic RTL captures for Home, Libraries, Detail, Account and Preferences; rendering tests assert labels, selected states, provider logo alt text and sizing. These are fixture-scoped, not full VoiceOver/keyboard/contrast validation. | Partial evidence; do not claim runtime parity |

## 8. Platform-specific substitutions (intentional or native)

- **Navigation:** web URL routes with deep-linkable query state, `nav` layout roles (top/tiles/rail/bottom) and responsive bottom nav vs native iOS tab shell, per-tab `NavigationStack` paths over `AppRoute`, sheets and alerts. This is ADR-010/ADR-011 native idiom, not route-by-route URL parity.
- **Playback surface:** web persistent mini-player above routes and browser fullscreen vs pushed full-bleed player with native AVKit Picture in Picture, AirPlay; closing ends playback instead of floating mini-player; background audio enabled in `UIBackgroundModes`.
- **Downloads:** web browser file download (`GET /downloads/{id}/file`) vs iOS account-scoped offline repository, Save/Play offline and sign-out purge. Original export is staged and shared natively; this one is supported on iOS while Mac omits it.
- **Auth/session:** web httpOnly cookie same-origin client and registration probe vs Keychain bearer + `X-Mariner-Device` header, configurable server URL, cleartext warning and no first-run registration.
- **Themes/locale:** web document reload on theme/language change vs live `ThemeStore`/`LanguageStore` updates and native screen persistence.
- **Appearance:** web CSS `data-reading` vs iOS `EasyReadingModifier` Dynamic Type floor; native Account preferences instead of a separate Settings scene.
- **Activity and party entry:** web top-bar bell/party popovers vs iOS More Activity row with badge and party indicator sheet; iOS adds a Parties list destination and item-detail Add-to-collection uses a sheet.
- **Search:** web modal palette route vs pushed iOS search screen with native navigation-bar search field.

## 9. iOS capabilities with no web v0.4.3 equivalent

Do not count these as gaps when prioritizing web parity: solo playback
speed (0.5x to 2x), native AVFoundation audible-track selection for
direct/offline items, durable per-copy offline playback and local-copy
preference, PIN unlock on Account, collection rename UI, session-local unread
baseline on Activity, native PiP/AirPlay/Now Playing/background audio, pull to
refresh on list screens, iOS Parties list destination, original-file native
share sheet (web uses a browser file download), and optional GitHub Sponsors
link on Donate.

## 10. Admin-only web features (out of viewer parity scope)

These are backend-gated admin surfaces in `web/src/routes/admin.routes.ts`,
`web/src/pages/admin/**`, `web/src/components/admin/**` and `/api/v1/admin/*`
in the reference OpenAPI. `Mariner` has no admin surface (Account shows only
an administrator role badge).

- Routes: `/admin`, `/admin/users`, `/admin/users/$id`, `/admin/libraries`,
  `/admin/libraries/new`, `/admin/scan`, `/admin/storage`, `/admin/backups`,
  `/admin/duplicates`, `/admin/import`, `/admin/settings`,
  `/admin/settings/simple`, `/admin/webhooks`, `/admin/devices`,
  `/admin/tasks`, `/admin/queue`, `/admin/health`, `/admin/sync`,
  `/admin/shares`, `/admin/requests`, `/admin/appearance`.
- Admin-only actions embedded in viewer pages: item detail Resolve metadata /
  Edit metadata / Art picker (`ItemDetailPage.tsx`,
  `MetadataEditDialog.tsx`, `ArtPickerDialog.tsx`,
  `ResolveMetadataDialog.tsx`), show and season Resolve metadata, library
  empty-state Start scan (`LibraryPage.tsx`), Home empty-state admin CTAs
  (`HomeEmptyState.tsx`), top-bar admin settings link (`ShellTopBar.tsx`).
- First-run admin setup wizard `/setup` (`pages/setup/SetupWizardPage.tsx`):
  admin-only welcome/providers/folders/scan flow. First-run registration
  `/register` is the public admin bootstrap paired with it; registration is
  listed in the route inventory because it is the unauthenticated entry
  screen, while its admin wizard is admin-only.

## 11. Ranked user-visible gaps

| Rank | ID | Gap | Evidence | Action / easy win |
|---|---|---|---|---|
| 1 | G7 | No in-player volume/mute control or player keyboard shortcuts | Web `PlayerControls.tsx`, `use-player-volume.ts`, `use-player-shortcuts.ts`; iOS `PlayerControlsView.swift` has only transport/subtitles/PiP/AirPlay, `PlayerModel.swift` has no volume/mute state/setter, no key map. Recent Mac added volume/mute and M/P/S shortcuts (`MacPlayerControlsView.swift`, `MacPlayerKeyboardMap.swift`). | Add volume slider + mute toggles to `PlayerModel`/`PlayerControlsView` (expose `PlaybackPlayer.setVolume` or add shared `PlaybackEngine` volume API so party benefits); add iPad hardware-keyboard handler for Space/K/arrows/M/F/P/S/Escape with text/sheet guards. |
| 2 | G5 | HDR/10-bit opt-in missing for prepared downloads and solo HLS playback | Web `DownloadDialog.tsx` HDR checkbox + `use-downloads.ts` `hdr`; `hdr-capability.ts` + `SettingsQualitySection.tsx` + `PlayerProvider.tsx` re-mint. iOS `DownloadOptionsView.startCopy` omits `hdr`; `DownloadOptionsStore.technicalInfo`, `DownloadOptions.supportsHDR`, `DownloadsStore.startDownload(...,hdr:)`, `MarinerClient.startHlsSession(...,hdr:)`, `HlsSession.deliveredMode` exist unused. Mac implemented download HDR (`MacDownloadOptionsDraft`, `MacDownloadOptionsView`). | Download first: reuse the web eligibility rule from `MacDownloadOptionsDraft.allowsHDR` (`supportsHDR && technicalInfo && (sourceHdr || highBitDepth) && codec in hevc/av1`), default off, show localized `player.hdr`/`tenBit` + `downloads.hdrHint`, pass `hdr` to `startDownload`. Player second: add `hdr` through `PlaybackService`/engine re-mints, gate with server capability plus device EDR capability, and display `deliveredMode` honestly. |
| 3 | G6 | Party live player lacks full controls and settings | Web `PlayerShell.tsx` reuses `PlayerControls`, `PlayerTopBar`, `SettingsPanel`, `SkipMarkerPill`, `use-player-shortcuts` for party; item tracks/markers/chapters/trickplay fetched in `use-player-data.ts`. iOS `PartyLivePlayerView`/`PartyLivePlayerModel`/`PartySettingsSheet` have seek, -10/play/+10, chat, reactions, PiP/AirPlay and shared burn only; no volume/mute, captions menu, skip pill, trickplay, chapters, sidecar subtitles/sync/style or shortcuts. | Reuse solo control/settings components and `PlaybackEngine` session data for party: volume/mute, sidecar subtitle picker/overlay with shared-burn state, markers/chapters/trickplay, settings depth and keyboard map where server-owned. Coordinate with Mac (same gap in `MacPartyLivePlayerView`/`MacPartySettingsView`). |
| 4 | G12 | Shell activity/party chrome and appearance edge states differ | Web `ShellTopBar.tsx` bell with unread count/popover and `useActivityEntries` loaded at shell; `ProfilePage.tsx` engine-disabled warning banner and accessibility section skip. iOS has no bell; `ActivityStore` loads only on Activity screen (`ActivityView.task`), More badge depends on it; Activity destination only in More full nav; `AccountView` hides Appearance when disabled; `PreferencesStore.visiblePreferences` does not skip `accessibility`. | Load `ActivityStore` baseline in the shell when signed in and reflect unread on a shell bell/More badge; add the engine-disabled Appearance warning (current theme name) and align preference section filtering. Keep native bell/popover or sheet substitution. |
| 5 | G9 | Playback preference side effects partial | Web `finish-routing.ts` navigates Home or `/item/$id`; `use-player-preferences.ts` writes `playback.default_volume` after 600 ms; `use-subtitle-state.ts` persists subtitle style in localStorage. iOS `PlayerModel.finishShouldDismiss` treats both values as dismiss; `PlayerView.close()` returns to prior screen; no volume write; `SubtitleStyle.swift` session-only. | Pass an explicit finish-routing callback into `PlayerView` (Home tab vs item detail), debounce `setPreference("playback.default_volume", ...)` after adding volume controls, and decide local persistence for subtitle style (web localStorage equivalent in `@AppStorage` or documented divergence/ADR). |
| 6 | G4 | Person credits lack compound multi-key sort and active filter chips | Web `PersonPage.tsx` `BrowseToolbar` has compound `SortMenu`, `FilterSheet` and `FilterChips`; recent Mac `MacPersonDetailView` has filter/sort toolbar and active chips. iOS `PersonDetailView` filters via sheet but sorts single-key with `PersonDetailStore.setCreditSort` and has no `ActiveFilterChipRow`. Shared `BrowseStore` already supports sort lists/filters. | Add `BrowseSortSheet`/`BrowseSortDraft` and `setCreditSort(_ sorts:)` plus `ActiveFilterChipRow` (genre/library/person lookups) to Person detail; mirror Mac's shared filter state pattern. Genre browse already has this. |
| 7 | G10 | About reachability and Roadmap content partial | Web `ShellTopBar.tsx` Open About for every profile/navSet; `AuthLayout.tsx` footer link `/about`; `pages/meta/AboutPage.tsx`. iOS `AboutView` exists but only `MoreView` links it (full navigation), absent from `ShellMenuView`, simple/kid tabs and `LoginView`; `RoadmapView` has static text/external link vs mock release list. | Add About entry to `ShellMenuView` and signed-out login footer; ensure About reachable for simple/kid profiles; decide whether Roadmap should adopt release-list content or remain a link/out-of-scope; Donate is adequate. |
| 8 | G11 | No Direct Stream remux path | Web `direct-play.ts` attempts direct, then remux fMP4 for compatible MKV/WebM/AVI/FLV pairs, then HLS; OpenAPI `/items/{id}/stream` accepts `container`, `video_codec`, `audio_codec`, `start_seconds`. iOS `PlaybackPlanner` direct/HLS only; `MarinerClient.streamURL` constructs bare path with no query parameters. | Add shared Kit remux planning (container/codec pair rules) and query-parameter stream URL/AVPlayer range handling, preserving HLS fallback. Larger shared change than a view edit. |
| 9 | G15 | Detail action and density mismatches | Web `GenreChips.tsx` links to `/genre/$id`; `ItemDetailPage.tsx` episode `backLink` to season; `ItemDetailShared.tsx` cast/crew limits 8/6; `TrailersSection.tsx` single primary Trailer button. iOS `ItemDetailView` genres are plain text and no back link; `DetailComponents.swift` `GenreChipRow` is non-interactive; `CreditSectionPolicy` limits 16/8; `TrailersSectionView` lists all links. | Make `GenreChipRow` link via `AppRoute.genre`; add episode back-to-season link to `DetailHeroView`; reconcile `CreditSectionPolicy` limits with web (8/6) and update Kit tests/docs if chosen; consider one primary Trailer button with official-first order. |
| 10 | G16 | Home rails lack direct Play and promoted-featured copy differs | Web `HomePage.tsx` passes `onPlay` to `MediaRow` for continue-watching/up-next and uses `moreToDiscover` when a featured entry is promoted (`ContinueWatchingCard` hover Play); iOS `HomeView` wraps `WideCardView` only in `ArtworkLink(.item)` and always titles the featured rail `strings.home.featured`. | Add an accessible Play button/control on wide Home cards (navigating to `.player(id)` with resume launch) and switch the featured rail title when `promotedFeaturedID` exists; small local change. |
| 11 | G13 | Guest share routes and first-run admin registration absent | Web `routes/guest.routes.ts` + `features/guest/*` over 15 `/api/v1/share/{token}` OpenAPI paths; `RegisterPage.tsx` + `useRegistrationOpen` probes `POST /api/v1/auth/register`; iOS `MarinerEndpoint` has neither family. | Larger additions requiring typed Kit endpoints, guest token client/media headers and guest player state separate from viewer progress. /register also touches `LoginView` first-run branch. Confirm product priority before implementation. |
| 12 | G17 | Party lobby does not auto-enter live | Web `PartyLobbyPage.tsx` `goLive` effect navigates to the party player when a member's lobby flips live; iOS `PartyLobbyView` keeps the lobby on screen and shows a "Back to watching" button. | When `store.detail?.isLive == true` for a member, trigger navigation to `AppRoute.partyPlayer(id:)` once per live transition (with a navigation guard); small local change. |
| 13 | G18 | Search tab switches refetch; people sort directions narrower | Web `SearchPage.tsx` keeps one response and filters tabs client-side; iOS `SearchView` `.task(id: query|scope)` calls `SearchStore.search` with server `type` and clears results on scope change. Web people sort accepts explicit direction for credits/name; iOS `PersonSortOption` fixes natural directions. | Cache settled responses per query/scope (or request once and filter client-side like web) to avoid tab reloads; consider optional direction toggle for People if product wants exact web vocabulary. Low priority. |

Already-covered IDs (do not re-open as gaps without a product decision): G1
(viewer SSE), G2 (subtitle management), G3 (related titles), G8 (card quick
actions), G14 (original-file export on iOS).

## 12. Easy-win checklist (existing typed Kit coverage)

1. **Prepared-download HDR toggle (G5 portion):** `DownloadOptions.supportsHDR`,
   `DownloadOptionsStore.technicalInfo`/`options`/`tracks`,
   `DownloadsStore.startDownload(...hdr:)`, localized strings already in
   `catalog.json`; mirror `MacDownloadOptionsDraft.allowsHDR` eligibility and
   default off in `DownloadOptionsView`.
2. **Solo volume/mute (G7):** `MacPlayerModel.setVolumePercent/toggleMute`
   and `MacPlayerControlsView` are the reference; iOS can expose volume/mute
   on `PlayerModel` over `AVPlaybackPlayer.setVolume` (or promote a volume API
   into shared `PlaybackEngine` so party can share it) plus controls in
   `PlayerControlsView`.
3. **Playback preference effects (G9):** add finish routing callback from
   `PlayerView`/`PlayerModel` to set tab or push item detail; debounced
   `MarinerClient.setPreference(key: "playback.default_volume", value:)`;
   decide subtitle-style storage (web localStorage vs app `@AppStorage` or
   Kit persistence) and update the session-only comment/ADR if changed.
4. **Player hardware-keyboard map (G7):** mirror `MacPlayerKeyboardMap`
   actions (Space/K, Left/Right, Up/Down, M, F, P, S, Escape) using SwiftUI
   key handling on iPad; guard text fields/sheets and reuse existing
   `activeSkipMarker`, `skipMarker(_:)`, `PictureInPictureController.toggle`,
   `NextUp`/settings sheet state.
5. **Person credits controls (G4):** `BrowseSortSheet`/`BrowseSortDraft`,
   `BrowseStore.setSorts`, `ActiveFilterChipRow`, `SmartPlaylistLookupStore`
   already exist; extend `PersonDetailStore` to set a sort list and wire the
   existing shared views.
6. **Detail navigation links and density (G15):** `AppRoute.genre(id:name:)`
   and `GenresView`/`BrowseGridView` exist; make `GenreChipRow` links;
   `DetailHeroView` can accept an optional back-link; `CreditSectionPolicy`
   is a single pure constant update with tests.
7. **Home rail Play affordance (G16):** `WideCardView` plus an accessible Play
   overlay using existing `.player(id)` route; small view change; reuse
   spotlight `Play`/`Details` layout pattern.
8. **Party lobby live auto-entry (G17):** local `PartyLobbyView` navigation
   state guard using existing `PartyDetail.isLive` and `AppRoute.partyPlayer`.
9. **Shell Activity/preload and profile/meta access (G12/G10):**
   `ActivityStore.load`/`unreadCount`/`markAllRead`, `ShellMenuView`,
   `AccountView` appearance state, and existing localized warnings support a
   shell-level badge/preload, engine-disabled banner, and About entries.
10. **Party live controls/settings (G6):** existing `PlayerModel` track
    patterns, `PlaybackEngine` markers/trickplay/chapter APIs, `PlayerSettingsSheet`
    sections and `PartiesStore`/`PartyRoomStream` support reuse; this is a
    larger multi-view change, not a one-file edit.

## 13. Unverified and non-claims

- No runtime parity is claimed. This audit is static source comparison only;
  no app, simulator/device, real Mariner server, media, network, HDR display,
  AirPlay receiver or VoiceOver session was exercised. Only documentation
  guards were run for this work.
- HDR behavior is unverified and partly device-dependent: iOS has no display/
  codec capability gate implementing web's `clientSupportsHdr`; AVPlayer EDR/
  HDR output, server `delivered_mode`, `hdr=true` fallbacks, affected HDR/10-bit
  playback and prepared-copy output need real server/media/device validation.
- Direct/HLS media delivery, redirect/header propagation, AVPlayer ABR
  preference behavior, background audio, PiP, AirPlay, lock-screen/remote
  commands, interruption handling and rotation remain manual device checks
  (`docs/testing.md`).
- Real viewer SSE delivery/reconnect, party room event sync and live HLS,
  download progress/original staging, preference writes/rollback and real
  server response shapes are covered by source/tests with fixtures, not by
  this audit's runtime evidence.
- Web Activity has no server read tracking; `hooks/use-activity.ts` omits
  `unread` from mapped entries, so the web bell dot/mark-all-read path is
  itself limited. iOS's session-local unread baseline is a different design
  and should be judged by an explicit product decision.
- Server preference registry contents for the `accessibility` section were
  not verified from fixtures; web filters that section out and rendering Easy
  Reading separately, while iOS filters only hidden/onboarding sections and
  shows Easy Reading on Account.
- Web Roadmap is mock-backed and Donate is informational; About attribution
  and license access is the higher-priority meta concern. Music and remote
  routes are registered in web but hidden by `surfaces.music = false` and
  `surfaces.remote = false`; they are not iOS parity gaps.
- Existing automated coverage (MarinerKit Swift Testing suites, `MarinerTests`
  rendering/snapshot tests, and 24 `MarinerUITests` journeys including
  accessibility light/RTL audits and loopback playback) is useful evidence for
  intended behavior and contract shape, but it does not replace real-device,
  real-server, visual, contrast or VoiceOver review.

## Post-audit iOS updates

The v1 iOS scope after this baseline audit keeps party mode and UI polish,
while HDR/10-bit (G5), preference write-back/persistence (G9), guest share and
first-run registration (G13), and direct-stream remux (G11) remain deferred
post-v1.

- G7: solo and party share compact leading volume/mute controls with an
  anchored popover, an iPad hardware-keyboard map (Space/K, arrows, M, F/PiP,
  S, Escape), four-second auto-hiding chrome with tap reveal, one Port Light
  loading mark for preparation/buffering, one timeline bar with plain time
  labels and persistent system overlays hidden on the full-bleed player.
- Mini-player: `PlayerSession` owns the single solo model across the tab shell;
  minimizing hides the full-bleed view and shows `MiniPlayerView` above the
  tab bar with title, progress, play/pause, optional skip controls, expand and
  close. Existing player routes launch through `PlayerRouteLauncher`, Next Up
  pauses while minimized and PiP/system integration stay alive.

- G6: `PartyLivePlayerView`, `PartyLivePlayerModel` and the split
  `PartySettingsSheet` now add local volume/mute, an accessible captions menu
  with sidecar text track selection, WebVTT overlay, sync and style, a skip
  marker pill driven by item markers, embedded chapters, trickplay scrub
  previews, shared settings components extracted from solo playback, and a
  pure iPad hardware-keyboard map for transport, volume, mute, skip and PiP.
  Quality and speed stay honest read-only party notes; shared image burn-in
  still goes only through the server `set_subtitle` control. Fullscreen
  remains substituted by the full-bleed player. Low and high subtitle cues
  reserve measured top and bottom chrome, the skip pill shares the measured
  bottom control band, fixed-size control glyphs stay inside 44pt targets at
  accessibility sizes, and subtitle style options wrap adaptively for
  localized labels.
- G15: item detail genres and show/season genre rows are tappable links to
  `AppRoute.genre`; episode detail carries a back-to-season link via its
  season id and number; `CreditSectionPolicy` collapses cast beyond 8 and crew
  beyond 6 with Kit tests updated. Trailers remain a link list rather than a
  single primary button.
- G16: continue-watching and up-next wide Home cards expose a separate
  accessible Play action while the card still opens detail; the featured rail
  heading switches to "More to discover" when a featured entry is promoted to
  the spotlight.
- G17: `PartyLobbyView` auto-enters the live player once when a member's lobby
  flips live (including joining a live room), guarded against cold live
  arrivals and repeat pushes; the explicit "Back to watching" button remains
  for cold arrivals.

## Maintenance

When the web viewer version or iOS surface changes, update the affected
route/action rows and citations, then run the documentation guards:

```sh
bash scripts/verify.sh --scope=docs
```

The scope runs ADR format/index/enforcement checks, documentation presence
and the no-em-dash scan (ADR-009).
