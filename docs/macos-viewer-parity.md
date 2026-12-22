# macOS viewer parity audit: web v0.4.3 vs MarinerMac

Audit base: this repository at `bdd8908`. Reference: the read-only `web/`
checkout of `mariner-hq/mariner` at tag `v0.4.3`
(`cca80f3af470c48a763b068711e67c75cb594c92`), plus that reference's `docs/architecture.md` and
`openapi/spec.json`.

Scope: static source comparison of the web viewer routes, actions and client
behaviour against the actual `MarinerMac` target and shared `MarinerKit`
stores/client. No app, server, network, real data, hardware or VoiceOver run
was performed. Statuses below describe source-level coverage, not runtime
parity.

## Changes since the audit

The tables below record the baseline. This section tracks subsequent fixes
by the gap IDs in section 11.

- **G1, implemented:** `MacLibraryShell` now connects `ViewerEventCoordinator`
  to the session's downloads, Home, Activity, party discovery and account
  devices. Hosted tests cover foreground transitions, reconnects, unsupported
  servers, profile gates and session expiry. Live server delivery remains a
  manual check. The separate Activity toolbar differences in G12 still apply.
- **G2, implemented:** `MacSubtitleManagementSheet` supports provider search,
  language filtering, cue preview, download and confirmed deletion of
  downloaded tracks on eligible video items.
- **G3, implemented:** `MacRelatedTitlesSection` adds keyboard-focusable
  recommendations to eligible item, show and season details. Hosted tests
  exercise navigation, empty results, retry, authenticated artwork and expiry.
- **G4, implemented:** `MacGenreBrowseView` and `MacPersonDetailView` share
  recursive filters, active chips and compound sorting. Hosted tests cover
  scope preservation, pagination, reset and session expiry.
- **G5, prepared downloads only:** `MacDownloadOptionsDraft` and
  `MacDownloadOptionsView` offer HDR or 10-bit when the server, source and
  selected codec qualify. The default is off. This does not add an HDR
  switch to the streaming player or verify a display's HDR capabilities.
- **G6, implemented:** `MacPartyLivePlayerView` and `MacPartySettingsView`
  share the solo player's volume/mute, full-screen, Picture in Picture,
  AirPlay, keyboard shortcuts, skip-marker pill, trickplay previews, chapters
  and settings components while preserving room-controlled transport.
  Native full-screen, PiP and AirPlay routing remain hardware checks.
- **G7, solo and party player chrome:** compact leading speaker/volume panel
  replaces the expanded capsule; controls auto-hide in both solo and party,
  one Port Light loading mark covers preparation and buffering, and one
  timeline bar carries plain time labels. M toggles mute, P toggles available
  Picture in Picture and S skips an active marker; Escape leaves full screen
  before closing, and double-click on the playing surface toggles native full
  screen. Hardware PiP/AirPlay/full-screen Spaces remain manual checks.
- **RTL shell:** `MacToolbarLayoutPolicy` mirrors navigation and primary
  toolbar groups for Arabic, with the sidebar toggle and Back beside the
  trailing sidebar and search/filter/refresh actions opposite. Hosted geometry
  tests cover LTR, RTL, compact widths and the single-back-control contract.
  Native iOS navigation bars already mirror in simulator probes.
- **Mini-player:** `MacPlayerSession` keeps one model, AVPlayer, PiP and
  window-controller session alive across full/minimized transitions. The
  in-window `MacMiniPlayerView` bar shows title, times, one progress bar,
  transport, optional skip controls, expand and close; Next Up pauses while
  minimized and closing/sign-out/auth expiry/termination tear down once.
- **Player polish:** solo and party share a compact leading volume panel,
  four-second auto-hiding chrome, Port Light loading mark, single seek bar
  with plain times and native full screen with double-click toggling on the
  playing surface. Hardware PiP/AirPlay/full-screen Spaces remain manual checks.

## Status vocabulary

| Status | Meaning |
|---|---|
| Supported | Mac has a matching route/action over shared `MarinerKit` or an equivalent native view. |
| Partial | Mac has the surface, but actions, states, controls or settings are narrower or behave differently at source level. |
| Missing | No Mac surface or Kit call was found. |
| Substituted | Deliberate native/platform replacement (for example native sidebar, menus, sheet or AVKit PiP for browser chrome). |
| Web-hidden | Route exists in web source but is gated off in v0.4.3 (`web/src/lib/surfaces.ts`). Not a Mac parity target. |
| Unverified | Source alone cannot settle behaviour; needs runtime or product confirmation. |
| Admin-only | Web admin surface intentionally outside the Mac viewer target. |

Paths under `web/` are in the reference checkout. Other paths are in this
repository.

## 1. Viewer route inventory

| Web route(s) | Web surface | Mac surface | Status | Evidence / notes |
|---|---|---|---|---|
| `/` | Home, Hearth spotlight, rails, tour | `MacHomeView` | Supported | `web/src/pages/shell/HomePage.tsx`; `web/src/features/home/components/*`; `MarinerMac/Features/Home/MacHomeView.swift`, `MacHomeFeedModel.swift`. Both use video-only feed; web hides Listen/music through `surfaces.music = false`. Failed Home keeps Retry and offers Downloads for playable local copies when allowed by sidebar policy. |
| `/library` (`library`, `section`, `sort`, `view`, filter params) | Library browse with switcher, filters, sort, view | Libraries overview plus Movies/TV destinations and pushed library browse | Partial / Substituted | Web browses directly at `/library` with URL-state (`pages/browse/LibraryPage.tsx`, `components/browse/BrowseToolbar.tsx`). Mac uses sidebar destinations and native stacks (`MacLibraryShell.swift`, `MacLibraryNavigation.swift`, `MacLibrariesView.swift`, `MacLibraryBrowseScreen.swift`, `MacBrowseStoreView.swift`). Core filters, compound sorts, view toggle and paging are present on Mac browse. |
| `/item/$id` | Item detail | `MacItemDetailView` | Partial | Core details, hero, credits, trailers, play, favorite, download, watch-together and add-to-collection exist. Missing subtitle management and related titles; admin edit tools are admin-only. See section 2 and G2/G3. |
| `/show/$id` | Show detail | `MacShowDetailView` | Partial | Seasons, credits, trailers, genres and first-episode Play exist. Missing related shows; admin resolve is admin-only. `pages/browse/ShowDetailPage.tsx` vs `MarinerMac/Features/Library/MacShowDetailView.swift`. |
| `/season/$id` | Season detail | `MacSeasonDetailView` | Partial | Episodes, credits, trailers, genres and first-episode Play exist. Missing related shows; admin resolve is admin-only. `pages/browse/SeasonPage.tsx` vs `MarinerMac/Features/Detail/MacSeasonDetailView.swift`. |
| `/person/$id` | Person header and credits browse | `MacPersonDetailView` | Partial | Person, credits, sort presets, view toggle and paging exist. Web adds recursive filters and compound multi-key sort; Mac has one sort menu and no filter sheet. See G4. |
| `/genre/$id` | Genre browse | `MacGenreBrowseView` | Partial | Genre header/cards and browse with sort presets, view toggle and paging exist. Web adds filter sheet and compound multi-key sort; Mac lacks both. See G4. |
| `/genres` | Genres directory | `MacGenresView` | Supported | `pages/browse/GenresListPage.tsx` vs `MarinerMac/Features/Discovery/MacGenresView.swift`; localized canonical names and fallback. |
| `/people` (`sort`, `roles`, `view`) | People directory | `MacPeopleView` | Supported | Role chips (actor/director/writer), sort, grid/list, paging and empty states align. `pages/browse/PeopleListPage.tsx` vs `MarinerMac/Features/Discovery/MacPeopleView.swift`. |
| `/search` (`q`, `filter`) | Search palette (All/Movies/TV/People) | `MacSearchView` sheet + Cmd-K | Supported / Substituted | Debounced `SearchStore`, suggestions, scopes, pagination and People rows match. Web uses a route-level modal palette; Mac uses a native sheet with allowed scopes per navigation set (`MacSearchView.swift`, `MacDiscoveryPolicy.swift`). Music scope is web-hidden on both. |
| `/favorites` (`sort`, `view`, filters) | Favorites listing | `MacFavoritesView` | Supported | Filters, compound sorts, paging and empty Browse action exist. Web uses one fixed grid; Mac additionally offers list mode (`MacFavoritesView.swift`). |
| `/collections` | Collections + smart playlist overview | `MacCollectionsOverviewView` | Supported | Merged cards, sort name/count, grid/list, create collection, new playlist and delete/rename menu. Mac adds collection rename (web only has an unused `useUpdateCollection` hook; no rename UI was found). `pages/collections/CollectionsPage.tsx` vs `MarinerMac/Features/Collections/MacCollectionsOverviewView.swift`. |
| `/collections/$id` | Collection detail | `MacCollectionDetailView` | Supported | Filters, compound sorts, view toggle, paging, per-card remove, delete confirmation and add-to-collection picker. |
| `/collections/new`, `/smart-playlists/$id`, `/smart-playlists/$id/edit` | Smart playlist builder/detail/edit | `MacSmartPlaylistDetailView`, `MacSmartPlaylistEditorView` | Supported | Recursive AND/OR rules, multi-key sort, debounced preview, unknown-node preservation (`SmartPlaylistDraft`), edit/delete. Web editor blocks deeper than two-level trees (`pages/collections/SmartPlaylistEditPage.tsx`, `smart-playlist-rules.ts`); Mac is the more permissive editor in source. |
| `/activity` | Activity feed | `MacActivityView` sidebar destination | Partial | Feed, paging and mark-all-read exist. Web exposes a top-bar bell popover and route for every navigation set; Mac has no bell/unread indicator and hides the destination for simple/kid profiles. Web mapping `toActivityEntry` omits `unread`, so live web unread state is limited too (`web/src/hooks/use-activity.ts`). See G1 and G12. |
| `/downloads` | Downloads manager | `MacDownloadsView` | Partial / Substituted | Server preparation states, progress, expiry, device, cancel/retry/delete confirmation are present. Mac separates server preparation from local device availability and saves copies into the app offline library with offline Play; web Ready Save is a browser file download (`pages/downloads/DownloadsPage.tsx` vs `MacDownloadsView.swift`, `MacDownloadRowModel.swift`). Missing original export and HDR option. |
| `/party/$id` and `/player/$id?party=` | Party lobby and live player | Sidebar Parties hub, `MacPartyLobbyView`, `MacPartyLivePlayerView` | Partial / Substituted | Lobby join/ready gate/start/leave/ended/membership-loss and live server timeline, chat, reactions, shared burn-in, Now Playing exist. Web has no `/parties` list route and reaches the lobby from top-bar indicator/Home/detail; Mac adds a sidebar destination for full navigation only (`MacPartiesView.swift`, `MacPartyHubView.swift`, `MacPartyLivePlayerView.swift`). Live controls are narrower: see G6. |
| `/player/$id` | Full-bleed solo player | `MacPlayerView` full-window overlay | Partial / Substituted | Direct/HLS fallback, resume, markers, trickplay, subtitles, chapters, Next Up, speed, native audio, PiP/AirPlay and Now Playing exist. Missing HDR toggle, mute control, several shortcuts, remux path and preference write-backs; web has a persistent mini-player instead of a window overlay. See section 3. |
| `/profile` | Profile, appearance, stats, preferences, password, devices | `MacAccountView` + Preferences sheet + native Settings scene | Supported / Substituted | Profile/avatar/name, theme, stats, preferences, Easy Reading from `AppStorage`, password, devices, sign-out exist. Mac adds PIN unlock and a native Settings scene (`Cmd-,`); Mac name save is explicit vs web debounced auto-save. Appearance is hidden when theme engine is disabled instead of showing web's warning banner. See section 6. |
| `/login` | Sign-in | `MacLoginView` | Supported / Substituted | Server address field, cleartext warning, credentials, session expiry notice and Keychain persistence. Web preserves a deep-link `redirect` and probes registration; Mac has no redirect-back or first-run registration. |
| `/register` | First-run admin registration | None found | Missing | Web probes `POST /api/v1/auth/register` to detect open registration and creates the first admin (`pages/auth/RegisterPage.tsx`, `hooks/use-auth.ts`). `MarinerEndpoint` has no register call; `MacLoginView` has no registration path. |
| `/setup` | First-run admin wizard | None | Admin-only / Missing | Admin-gated welcome, providers, folders, scan wizard (`pages/setup/SetupWizardPage.tsx`). Listed under admin-only below; also unreachable from Mac first-run. |
| `/about` | Public attribution and license page | None found | Missing | Linked from web profile menu, login footer and guest footer (`ShellTopBar.tsx`, `AuthLayout.tsx`, `GuestFrame.tsx`, `pages/meta/AboutPage.tsx`). iOS has `Mariner/Features/Meta/AboutView.swift`; Mac has no route/menu item. See G10. |
| `/roadmap` | Roadmap page | None found | Missing | `pages/meta/RoadmapPage.tsx`; content is currently mock-backed (`hooks/use-meta.ts`, `useRoadmapReleases`). iOS has `RoadmapView.swift`. Low priority. |
| `/donate` | Support cards | None found | Missing | `pages/meta/DonatePage.tsx`; informational cards with no live donation URLs; iOS has `DonateView.swift`. Low priority. |
| `/share/$token`, `/share/$token/library/$libraryId`, `/share/$token/show/$showId`, `/share/$token/season/$seasonId`, `/share/$token/watch/$id` | Public token-scoped guest browse/play | None found | Missing | Active public routes (`routes/guest.routes.ts`, `features/guest/*`); OpenAPI has 15 `/api/v1/share/{token}` paths. `MarinerKit` has no share endpoints or guest client. Larger addition, not a Kit reuse. |
| `/music`, `/artist/$id`, `/album/$id` | Music pages | None | Web-hidden | `surfaces.music = false`; hidden from nav, Home video feed and search. Mac omits music consistently. Direct URL rendering is not a product surface in v0.4.3. |
| `/remote` | Cast gesture remote | None | Web-hidden | `surfaces.remote = false`; remote now-playing is mock-backed (`pages/party/use-remote-now-playing.ts`). Not a parity target. |
| `/403`, `/500`, `/offline`, `/demos/errors`, `/demos/language`, catch-all 404 | Error and demo pages | Native loading/error/empty states | Substituted | Mac uses in-place message/retry states instead of routes (`MacLibraryMessageView`, store error states). Demo routes are web diagnostics, not linked product surfaces. |

## 2. Viewer actions and content gaps

### Detail, discovery, collections

| Capability | Web source | Mac state | Status |
|---|---|---|---|
| Item detail subtitle management: available tracks, provider search, readable preview, download, delete downloaded track, OpenSubtitles credit | `pages/browse/ItemDetailPage.tsx` opens `features/subtitles/components/SubtitlePickerDialog.tsx` + `hooks/use-subtitles.ts` | No subtitles button or management sheet in `MacItemDetailView`; player settings only select/burn tracks (`MacPlayerSubtitleSettingsView.swift`) | Missing (G2) |
| Related titles rail on item/show/season detail | `pages/browse/components/RelatedItems.tsx`, `useRelatedItems`/`useRelatedShows` in `hooks/use-items.ts` | No related section in `MacItemDetailView`, `MacShowDetailView` or `MacSeasonDetailView` | Missing (G3) |
| Genre and person-credit filters plus compound multi-key sort | `components/browse/BrowseToolbar.tsx` (`FilterSheet`, `SortMenu`, `ViewToggle`) on `GenrePage.tsx` and `PersonPage.tsx` | `MacGenreBrowseView.swift`, `MacPersonDetailView.swift` have single sort menu + grid/list only | Partial (G4) |
| Library card quick actions: hover Play, overflow Play / Add to collection / Download | `pages/browse/LibraryPage.tsx`, `LibraryGrid.tsx`, `components/media/PosterCard.tsx`, `ItemActionMenu.tsx`; eligibility from server flags | `MacBrowseResultsView.swift` and `MacLibraryPosterCard.swift` only open details (context menu has Open Details only). Hero/detail actions exist | Partial (G8) |
| Detail actions: Play/Resume, favorite, add-to-collection, watch together, download, trailers | `ItemDetailPage.tsx`, `ShowDetailPage.tsx`, `SeasonPage.tsx` | Present in `MacItemDetailView.swift`, `MacShowDetailView.swift`, `MacSeasonDetailView.swift`, `MacLibraryDetailComponents.swift`, `MacDetailComponents.swift`; trailers render as links list on Mac vs single primary Trailer button on web | Supported |
| Trailer/credits/metadata/sidebar fields | `DetailHero.tsx`, `CreditsSection.tsx`, `ItemDetailSidebar.tsx`; ratings hidden for kid profiles and theme capability; cast collapses after 16 and crew after 8 with expand toggle (`ItemDetailShared.tsx`) | `ItemDetailMetadata.rows`, `MacDetailPolicy.swift`, `MacLibraryCreditsSection`; ratings gated the same way, but Mac renders full credit grids with no collapse toggle. Kit `CreditSectionPolicy` exists but Mac detail views do not use it | Partial (low impact) |
| Collection picker membership probe, remove member, delete collection | `CollectionPickerDialog.tsx`, `CollectionDetailPage.tsx`, `use-collections.ts` | `MacAddToCollectionView.swift`, `MacCollectionDetailView.swift`, `CollectionsStore` | Supported |
| Smart playlist recursive editing, preserved opaque nodes, live preview | `SmartPlaylistBuilderPage.tsx`, `RuleEditor.tsx`; web refuses non-two-level trees | `MacSmartPlaylistEditorView.swift`, `SmartPlaylistDraft`, `SmartPlaylistPreviewStore` | Supported (Mac more permissive) |
| Library empty-state admin scan action, admin CTAs | `LibraryPage.tsx` `useStartScan`, `HomeEmptyState.tsx` | Absent; admin-only | Admin-only |

### Global shell, auth, meta

| Capability | Web source | Mac state | Status |
|---|---|---|---|
| Sidebar / navigation and shell chrome | `AppShell.tsx`, `ShellNav.tsx`, `ShellRail.tsx`, `ShellNavStrip.tsx`, `ShellBottomNav.tsx`; theme `layout.nav` roles top/tiles/rail/bottom | Native macOS sidebar + toolbar + menu commands (`MacLibraryShell.swift`, `MacLibrarySidebar.swift`, `MacAppCommands.swift`); always a collapsible sidebar, width adjustable, not persisted; web persists collapsed rail in localStorage | Substituted |
| Search from any shell page | Top-bar form + Cmd/Ctrl-K (`AppShell.tsx`, `ShellTopBar.tsx`) | Toolbar button + Cmd-K opens `MacSearchView` sheet; shell state keeps query/results (`MacLibraryShell.swift`, `MacSearchView.swift`) | Supported / Substituted |
| Refresh | Web invalidates/refetches queries via actions; no explicit toolbar refresh | Toolbar refresh + Cmd-R refreshes active root/detail/home (`MacLibraryShell.refreshActiveSurface`, `MacAppCommands`) | Supported (Mac extra) |
| Activity bell popover, unread dot/count, mark all read | `ShellTopBar.tsx`, `ActivityList.tsx`, `use-activity.ts` | No bell or unread badge in shell; Activity destination only in full navigation (`MacActivityView.swift`, `MacLibraryNavigationPolicy`); session-local unread baseline starts after first page | Partial / Substituted (G1, G12) |
| Active party indicator popover | `features/party/components/PartyNavIndicator.tsx` in `ShellTopBar` | Parties sidebar destination (full navigation only) + Home Together card; no toolbar popover; live party disabled outside full navigation (`allowsLiveParty`) | Partial / Substituted (G12) |
| Profile menu: Open profile, About, Help tour, Easy Reading, Sign out | `ShellTopBar.tsx` | Account footer/destination, Help menu tour replay (`MacAppCommands` replacing `.help`), View menu Easy Reading toggle (`MacAppCommands`), Account Easy Reading toggle and confirmed sign-out; About missing | Partial / Substituted (G10) |
| Help tour replay without changing completion preference | `WelcomeTour.tsx` `TourReplay`; `use-welcome-tour.ts` | `MacOnboardingModel.presentReplay`, `MacWelcomeTourView`; same five steps, RTL arrows, Escape, retryable first-run save | Supported |
| Login and session validation | `LoginPage.tsx`, `AuthGuard.tsx` | `MacLoginView.swift`, `SessionStore`; saved server address, all HTTP connections identified and TLS trust failures explained | Supported / Substituted |
| First-run admin registration | `RegisterPage.tsx`, `useRegistrationOpen` | None; no register endpoint in `MarinerEndpoint` | Missing (G13) |
| Public About / attribution | `AboutPage.tsx` | None in MarinerMac; iOS `Mariner/Features/Meta/AboutView.swift` exists | Missing (G10) |
| Roadmap / Donate | `RoadmapPage.tsx`, `DonatePage.tsx` | None; iOS views exist | Missing (low priority) |

### Realtime refresh (stores and shell)

| Capability | Web source | Mac state | Status |
|---|---|---|---|
| Viewer SSE invalidation hints (`/api/v1/events`) including reconnect refetch | Ref-counted `EventSource` in `hooks/use-event-source.ts`; Home reacts to scan/enrichment (`use-items.ts` `useHomeFeed`); downloads `download.updated` (`use-downloads.ts`); party presence (`use-party-presence.ts`); recent activity low-frequency events (`use-activity.ts`); settings/backups/health admin hooks | No `ViewerEventCoordinator` or `viewerEventStream` reference in `MarinerMac`; shell starts `DownloadsStore.startMonitoring` polling and Home/detail use `PartyDiscoveryStore` polling; iOS wires `ViewerEventCoordinator` in `Mariner/App/RootView.swift`; Kit implementation is `Packages/MarinerKit/Sources/MarinerKit/Stores/ViewerEventCoordinator.swift` | Missing (G1) |

## 3. Playback settings, controls and shortcuts

| Capability | Web v0.4.3 | Mac (source) | Status |
|---|---|---|---|
| Direct play and adaptive HLS | `features/player/lib/direct-play.ts`: direct, remux (stream-copy fMP4 for MKV/WebM/AVI/FLV compatible pairs) or HLS by `canPlayType`; direct/remux failure falls back to HLS | `PlaybackPlanner` in `Packages/MarinerKit/Sources/MarinerKit/Models/PlaybackModels.swift` chooses direct or HLS only; `ClientPlaybackService`/`PlaybackEngine` anchored HLS fallback and fresh-HLS retry; no remux mode (`MarinerMac/Features/Player/MacPlayerModel.swift`) | Partial (G11) |
| Resume prompt and progress writes | `PlayerProvider.tsx` position persistence, `ResumeDialog.tsx` | `PlaybackResumePlanner`, `MacPlayerView.swift` resume panel, `PlaybackProgressRecorder`; offline uses durable per-copy resume | Supported |
| Skip markers, chapters, trickplay preview | `SkipMarkerPill.tsx`, `SettingsChaptersSection.tsx`, `use-trickplay-status.ts`, `trickplay.ts` | `activeSkipMarker`, `selectChapter`, `MacPlayerSettingsView.chaptersSection`, `MacTrickplayPreviewView` | Supported (solo) |
| Next Up, autoplay, countdown wait | `NextUpCard.tsx`, `use-player-preferences.ts`, `PlayerShell.tsx`; zero wait advances immediately | `NextUpOffer`, `MacPlayerModelNextUp.swift`, `MacPlayerNextUpView.swift`; zero wait advances immediately; autoplay write failure keeps manual control | Supported |
| Subtitle discovery, selection, forced, burn-in request/retry, sync, style | `SettingsSubtitlesSection.tsx`, `subtitle-preference.ts`, `use-subtitle-state.ts`, `PlayerProvider.tsx`; style persisted in localStorage `mariner.player.subtitle-style`; sync resets per item | `PlayerSubtitleSession`, `PlaybackEngine+BurnIn.swift`, `MacPlayerSubtitleSettingsView.swift`; sync/style are in-memory only, style resets when a new player opens; offline makes no requests | Partial (G9) |
| Quality selection | `use-player-quality.ts`, `SettingsQualitySection.tsx` driven by parsed hls.js levels; party shared ladder levels; HDR toggle available solo HLS when server+client capable | `PlaybackQualityCap` from verified server active tiers passed to AVPlayer preferred max resolution/peak bitrate; no HDR toggle; `ClientPlaybackService.startHlsSession` has no `hdr` overload, although `MarinerClient.startHlsSession(..., hdr:)` and `HlsSession.deliveredMode` exist in Kit | Partial (G5) |
| Native audio track options | Web Audio tab is empty by design (`SettingsPanel` receives `NO_AUDIO_TRACKS`; HLS muxes one audio stream) | Mac shows AVFoundation audible options for direct/offline when multiple playable options exist (`PlaybackEngine+Audio.swift`, `MacPlayerSettingsView.audioSection`) | Mac extra |
| Playback speed | Web player settings has no speed control; `PlayerProvider` has no playbackRate use in player settings | Mac exposes 0.5x to 2x (`PlaybackSpeed.choices`, `MacPlayerSettingsView.speedSection`, preserved across HLS restarts, hidden in party) | Mac extra |
| Playback preferences: volume, resume behaviour, autoplay, next-up wait, on_finish, subtitles | Shared `use-player-preferences.ts`; volume slider writes `playback.default_volume` back (600 ms debounce); `on_finish=home|details` navigates Home or item detail (`finish-routing.ts`, `PlayerProvider.tsx` `handleFinished`) | `PlaybackPreferences` reads all keys. Mac reads `default_volume` once per load and never writes it back; `on_finish` only closes the overlay for `home` or `details`, returning to whichever shell surface was underneath (`MacPlayerModelNextUp.swift` `finishShouldDismiss`, `MacRootView.swift`) | Partial (G9) |
| Mute and volume | `PlayerControls.tsx` mute button, volume popup; `use-player-volume.ts` toggleMute | `MacPlayerControlsView.swift` volume slider only; no mute state/control found in `MarinerMac` | Missing (G7) |
| Keyboard shortcuts | `use-player-shortcuts.ts`: Space/K play, Left/Right seek 10 s, Up/Down volume 5, M mute, F fullscreen, P mini-player/PiP, S skip marker, Escape exits fullscreen/closes overlays; skips interactive controls | `MacPlayerKeyboardMap.swift`: Space/K, Left/Right, Up/Down, F, Escape = close player; `MacPlayerView.configureWindowController` handles those; no M, P or S. `MacPlayerWindowController.handleKeyEvent` ignores sheets/text views but not arbitrary focused controls | Partial (G7) |
| Mini-player / browse while playing | `PlayerProvider` sits above routes; `enterMini` sets floating card, keeps `<video>`/HLS session across navigation; closing mini ends session | `MacPlayerView` full-window shell overlay; closing ends the session (`finishPlayback`/`finishSession`). Native AVKit PiP button exists when available (`MacPictureInPictureController`, `MacPlayerSurfaceView`), and AirPlay route picker exists (`MacAirPlayRouteButton`) | Substituted; shortcut missing (G7) |
| System integration | Web browser `<video>` only | Now Playing metadata/remote commands, native full screen, PiP, AirPlay (`MacPlayerSystemIntegration.swift`, `MacPlayerWindowController.swift`) | Mac extra/substitution |
| Offline playback isolation | Web has no local offline-copy feature; player shows offline overlay from browser online/offline events | `MacPlayerModel.loadOffline`, `OfflineRepository`, local-only resume history, no server progress/media requests; missing-copy error never falls back online | Mac extra |

### Shortcut summary

| Key | Web v0.4.3 | Mac |
|---|---|---|
| Space / K | Play/pause | Play/pause |
| Left / Right | Seek -/+10 s | Seek -/+10 s |
| Up / Down | Volume +/-5 | Volume +/-5 |
| F | Fullscreen | Native window full screen |
| M | Mute | Missing (and no mute button) |
| P | Minimize to mini-player (labelled PiP) | Missing; native PiP only via button |
| S | Skip active marker | Missing; skip pill button exists |
| Escape | Exit fullscreen / close overlays | Close player session (when no sheet is attached) |

## 4. Watch parties

| Capability | Web source | Mac state | Status |
|---|---|---|---|
| Entry points | Home Together spotlight, detail Watch together button, top-bar PartyNavIndicator popover | Home Together card, item detail Watch together, dedicated Parties sidebar destination (full navigation only) | Supported / Substituted |
| Lobby: seats, presence, ready gate (2 present seats, all present ready), Start, Leave, live hub poll without SSE arming, ended/membership-lost, join-live confirmation | `PartyLobbyPage.tsx`, `lib/party-presence.ts`, `use-party-actions.ts`, `use-party-room.ts` | `MacPartyLobbyView.swift`, `PartiesStore`, `PartyPresence` shared defaults; preserves action error, live hub polls without SSE, join-live sheet with retryable error | Supported |
| Live transport, authoritative timeline, seek hold, reconnect/backoff, pause card, live member actions, leave confirmation | `PlayerProvider.tsx`, `use-party-mode.ts`, `PartyPauseCard.tsx`, `use-player-session.ts` | `MacPartyLivePlayerModel.swift`, `MacPartyLivePlayerView.swift`; server transport control, seek hold, pause card, room SSE, leave confirmation, Now Playing integration | Supported |
| Chat: 500-scalar cap, paced outbox, unread, toasts, history ring, reactions whitelist/fly-over/reduced motion | `PartyChatPanel.tsx`, `PartyChatTrigger.tsx`, `PartyReactionsLayer.tsx`, `party-constants.ts`, `hooks/use-party-chat.ts` | `MacPartyChatView.swift`, `PartyChatOutbox`, `PartyChatActivity`, `MacPartyReactionFlyOver`; sheet drawer instead of side player drawer, numeric unread badge instead of dot, same caps/timers/pacing | Supported / Substituted |
| Shared subtitle burn-in picker with clear, verified burnable tracks, pending/failure | `SettingsPanel.tsx`, `SettingsSubtitlesSection.tsx`, `PlayerProvider.tsx` | `MacPartySettingsView.swift`, `PartyBurnRequestTracker`, `MacPartyLivePlayerModel` | Supported |
| Live player chrome: volume/mute, fullscreen, PiP/mini, captions/menu, keyboard shortcuts, skip marker pill, trickplay, chapters, settings depth | `PlayerShell.tsx` reuses `PlayerTopBar`/`PlayerControls`/`SettingsPanel`/`SkipMarkerPill` for party; quality/Ladder controls when controllable, chapters tab, subtitle sync/style; HDR hidden in party | `MacPartyLivePlayerView.topBar`/`bottomControls` has Leave, status, participants, chat, settings, seek, -10/play/+10 only; `MacPartySettingsView` has read-only quality/speed notes and shared burn picker, no chapters/sync/style; no volume, fullscreen, PiP, AirPlay or keyboard shortcut handling in party view | Partial (G6) |
| Party list polling/SSE refresh | Shared `useActiveParties` polling 30 s/5 s; viewer SSE party.created/ended invalidation | `PartyDiscoveryStore.monitor` polls 30 s/5 s from Home; no viewer SSE invalidation | Partial / covered by G1 |

## 5. Downloads and offline copies

| Capability | Web source | Mac state | Status |
|---|---|---|---|
| Prepared copy options: tier, codec, burn-in subtitle, hardware/codec warning, recommended mode, HDR opt-in | `components/downloads/DownloadDialog.tsx`, `hooks/use-downloads.ts`; HDR enabled when `options.hdr_available` and source HDR/high-bit-depth and HEVC/AV1 | `MacDownloadOptionsView.swift`, `MacDownloadOptionsDraft.swift` have tier, codec, subtitle burn-in, hardware note, codec warning and recommendation; no HDR toggle and `startDownload` called without `hdr`. Kit already exposes `DownloadOptions.supportsHDR`, `TechnicalInfo.sourceHdr/highBitDepth/hdrOutputAvailable`, `DownloadsStore.startDownload(...hdr:)` | Partial (G5) |
| Original source save | `DownloadDialog` original mode streams `/api/v1/items/{id}/download/original` in the browser | Explicitly excluded from the Mac surface (`MacDownloadOptionsView` comment; `docs/architecture.md` says original share/save staging is not part of Mac surface). Kit has `DownloadOptionsStore.prepareOriginal` and `MarinerClient.stageOriginalDownload`; iOS `Mariner/Features/Downloads/DownloadOptionsView.swift` uses them | Substituted (intentional) (G14) |
| Manager: statuses, progress, waiting-for-playback, expiry, device, size, cancel/retry/delete confirmation, live updates | `DownloadsPage.tsx`; `download.updated` SSE plus 2 s/5 s poll fallback | `MacDownloadsView.swift`, `MacDownloadRowModel.swift/View.swift`; server preparation separated from device saved/saving/ready-to-save; cancel/retry/delete confirmation; `DownloadsStore.startMonitoring` 2 s poll while active; no viewer SSE | Supported / Partial (G1) |
| Local save and offline playback | Browser Save downloads the ready artifact; no offline library | Mac Save stages via authenticated `GET /downloads/{id}/file` into account-scoped protected `OfflineRepository`, shows Play offline, durable resume, purge on sign-out, retry cleanup on sign-in | Mac extra / Substituted |
| Downloads manager visibility per navigation set | Web full/simple nav includes Downloads; kid nav excludes it | Mac full includes Downloads; simple/kid include it only after validated local copies exist | Substituted (safety-oriented) |

## 6. Account, preferences, appearance and profile gates

| Area | Web v0.4.3 | Mac | Status |
|---|---|---|---|
| Profile identity | `ProfilePage.tsx`: avatar picker, debounced auto-save name, persona badge/kind label, managed kind and rating read-only | `MacAccountView.swift`, `MacAccountProfileCard.swift`, `MacAccountProfileEditor.swift`, `MacAccountAvatarPicker.swift`: avatar, explicit Save name, server/persona/content limit/role, admin badge | Supported / Substituted |
| Watch stats | `ActivityCard.tsx` + `WatchBarChart.tsx` (watched hours, completed count, 6-month chart, no retry on error) | `MacAccountStatsCard.swift`: completed, plays, watch time, 6-month chart, loading/error/retry/empty preserving data | Supported (Mac retry extra) |
| Registry preferences | `ProfilePage.tsx`: sections in server order, skips hidden, skips `accessibility` section and renders fixed Easy Reading row; optimistic writes/rollback, dependent next-up wait disabled, debounced slider, reset; interface language handled in-page | `MacPreferencesView.swift`, `MacPreferenceRow.swift`, `PreferencesStore`: server order, excludes hidden/onboarding, optimistic overlay/rollback, coalescing writes, dependent disabling, debounced slider committed on editing end, reset, all visible sections rendered; `interface.language` also has an Account language section | Supported / Partial (minor divergence: `accessibility` section filtering) |
| Theme picker | Click-to-apply, engine-disabled warning banner in Appearance with current theme name; catalog error retry | `MacAccountView.appearanceSection` loaded only when boot settled and engine enabled; hidden when disabled (no warning banner); server default + catalog, busy/error/retry states | Partial (G12) |
| Easy Reading | localStorage `mariner.easy-reading` ("on"/"off") via shell/account; CSS `data-reading` | `@AppStorage("mariner.easyReading")` toggle in Account, View menu, shell; `MacAppearancePolicy` applies upward-only floor and macOS layout scale fallback for system font sizing | Supported / Substituted |
| Language | `interface.language` preference row with "Match my device" + shipped locales; document reload on change | Account language section + preference row; live Locale/RTL update via `LanguageStore` | Supported / Substituted |
| Security: password, devices, PIN | Password change dialog; own devices rename/sign out/merge (immediate); client has `/auth/pin-override` but no web profile PIN UI found | Inline password form with session-probe 401 handling; device menu rename/merge confirmation/revoke and authoritative refresh; PIN unlock card with retryable wrong-PIN handling | Supported (Mac PIN extra) |
| Sign out | Profile menu sign out; clears browser session | Account confirmed destructive sign-out; local copies purged with retry-if-failed notice on sign-in | Supported |
| Theme/layout navigation set | `navFor(theme.layout.navSet)`: full = Home/Library/Music(hidden)/Genres/Collections/Favorites/People/Downloads; simple = Home/Library/Favorites/Downloads (Music hidden); kid = Home/Library/Favorites; profile fallback kid else full | `MacLibraryNavigationPolicy` + `ThemeStore.navigationSet`: full = Home/Libraries/Movies/TV/Favorites/Collections/Downloads/Genres/People/Activity/Parties; simple/kid = Home/Libraries/Favorites + Downloads only with validated local copies; Account footer always present; grandparent maps to simple when theme navSet is full | Substituted / stricter |
| Discovery and feature route gates | Web filters nav links only; discovery/person/genre/collection/activity/party routes and item-detail Add-to-collection remain reachable depending on links/search/URL; party top-bar indicator and bell render regardless of navSet | `MacDiscoveryPolicy.isDiscoveryAvailable(for:)` limits Genres/People destinations and People search scope; strips genre/person targets for simple/kid; `MacCollectionActionPolicy` hides add-to-collection outside full; Activity/Parties are full-nav only; `allowsLiveParty` blocks live party outside full | Stricter than web (intentional documented gates; verify product intent) |
| Rating visibility | `use-show-rating.ts`: kid profiles never show rating text; theme `capabilities.showRatingText` (default true); unknown profile fails closed | `ThemeStore.shouldShowRatingText` + `MacDetailActionPolicy.showsRating` (kid false, otherwise theme capability); hero/card metadata and detail hide rating accordingly | Supported |
| Profile kind display | `ProfileHeader.tsx`, `kind-label.ts`: Standard/Kid/Grandparent labels with raw fallback; profile page shows managed kind and max content rating | Account profile card shows localized persona, content limit, role, server, admin badge; raw unknown kind fallback via shared strings | Supported |

## 7. Accessibility

| Area | Web source | Mac source / boundary | Status |
|---|---|---|---|
| Labels, focus rings, keyboard traversal | ARIA labels, focus-visible rings, modal focus trap (`hooks/use-modal-focus.ts`, dialog/search), skip-to-content link (`AppShell.tsx`), arrow navigation on Home (`use-home-directional-focus.ts`) | Localized labels/help, focus rings (`MacHomeControls.swift`, `MacLibraryFocusableNavigationLink`, `MacBrowseToolbarButton`), grid/list arrow and Return key navigation (`MacBrowseFocusNavigator`, `MacBrowseResultsView`), native modal sheets, native menu shortcuts | Supported at source; runtime focus/traversal Unverified |
| Typography and scaling | CSS tokens, Easy Reading `data-reading`, wrapping text, `focus-visible` | ADR-011 guard enforces semantic typography tokens and no fixed font sizes; `MacAppearancePolicy.swift` raises floor for Easy Reading and theme type scale via layout scale because SwiftUI macOS does not scale system fonts; 44 pt minimum targets | Supported at source; visual review Unverified |
| Motion / transparency | `prefers-reduced-motion` CSS/animations, reaction fly-over disabled under reduced motion | `accessibilityReduceMotion` gates buttons, overlays, sidebar animation, reaction fly-over; `accessibilityReduceTransparency` switches chrome/backing to opaque media tokens (`MacPlayerView.swift`, `MacPlayerControlsView.swift`, `MacPartyComponents.swift`) | Supported at source |
| RTL and locale | Logical CSS properties, RTL-aware arrows in tour and player icons, six web i18n bundles | Six locales from generated `AppStrings`, `layoutDirection` driven by `LanguageStore`, mirrored tour arrows (`MacWelcomeTourArrow`), RTL-aware sidebar/split drag and focus navigation, player icon flips | Supported at source |
| Screen reader / runtime validation | Web ARIA attributes and tests | Mac has no macOS XCUITest target; `MacHostedTests` render SwiftUI snapshots and check labels/stores, not real VoiceOver/pointer/keyboard behavior. `docs/testing.md` and `docs/release.md` list VoiceOver traversal, contrast, keyboard focus, minimum window, real full-screen/PiP/AirPlay and visual review as manual/hardware checks | Unverified; do not claim runtime parity |

## 8. Platform-specific substitutions (intentional or native)

- **Navigation:** web URL routes with deep-linkable query state, `nav` layout roles (top/tiles/rail/bottom) and responsive mobile bottom nav vs native macOS resizable sidebar, per-destination `NavigationStack` paths, toolbar and menu commands (`Cmd-1/2/3`, `Cmd-K`, `Cmd-R`, sidebar toggle). This is ADR-010 native idiom, not route-by-route parity.
- **Playback surface:** web persistent mini-player above routes vs native full-window overlay with real AVKit Picture in Picture, AirPlay, native window full screen and macOS Now Playing/remote commands.
- **Downloads:** web browser file download vs Mac account-scoped offline repository, offline Play and sign-out purge. Original-file export is explicitly excluded from Mac in `docs/architecture.md`.
- **Auth/session:** web httpOnly cookie same-origin client vs Mac Keychain bearer + `X-Mariner-Device` header with configurable server URL and cleartext warning.
- **Themes/locale:** web document reload for theme/language boot vs live `ThemeStore`/`LanguageStore` updates on Mac.
- **Appearance:** web CSS `data-reading` vs Mac `MacScaledContentModifier` fallback scale; native macOS Settings scene for preferences/shortcuts.
- **Activity/parties entry:** web top-bar popovers vs Mac sidebar destinations and menu commands; Mac adds a Parties list destination and renames collections.

## 9. Mac capabilities with no web v0.4.3 equivalent

Do not count these as gaps when prioritizing web parity: solo playback
speed (0.5x to 2x), native AVFoundation audible-track selection for
direct/offline items, durable per-copy offline playback, PIN unlock on
Account, collection rename UI, session-local unread baseline on Activity,
native Settings scene, native PiP/AirPlay/Now Playing/full-screen
integration, six-locale RTL mirroring and macOS layout-scale accessibility
fallback.

## 10. Admin-only web features (out of viewer parity scope)

These are backend-gated admin surfaces in `web/src/routes/admin.routes.ts`,
`web/src/pages/admin/**`, `web/src/components/admin/**` and `/api/v1/admin/*`
in the reference OpenAPI. `MarinerMac` has no admin surface (the Account
card only displays the administrator role badge).

- Routes: `/admin` (overview), `/admin/users`, `/admin/users/$id` (access,
  parental, screen time, stats tabs), `/admin/libraries`,
  `/admin/libraries/new`, `/admin/scan`, `/admin/storage`, `/admin/backups`,
  `/admin/duplicates`, `/admin/import`, `/admin/settings`,
  `/admin/settings/simple`, `/admin/webhooks`, `/admin/devices`,
  `/admin/tasks`, `/admin/queue`, `/admin/health`, `/admin/sync`,
  `/admin/shares`, `/admin/requests`, `/admin/appearance`.
- Admin-only actions embedded in viewer pages: item detail Resolve
  metadata / Edit metadata / Art picker (`ItemDetailPage.tsx`,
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
| 1 | G1 | Viewer SSE invalidations are not wired on Mac | Web `hooks/use-event-source.ts`, `useHomeFeed` (`hooks/use-items.ts`), `use-downloads.ts`, `use-party-presence.ts`, `use-activity.ts`; Mac has no `ViewerEventCoordinator` call, only polling (`DownloadsStore.startMonitoring`, `PartyDiscoveryStore.monitor`); iOS `Mariner/App/RootView.swift` wires it; Kit has `ViewerEventCoordinator` | Wire shared coordinator in the Mac shell (may require shell-owned `DevicesStore`); existing typed Kit covers transport, backoff and coalescing. |
| 2 | G2 | Item detail subtitle management absent | Web `SubtitlePickerDialog.tsx` + `use-subtitles.ts`; Mac `MacItemDetailView` has no subtitles entry; Kit `SubtitleManagerStore.swift`, `MarinerClient+Subtitles.swift`; iOS `SubtitleManagementSheet.swift` | Add a native Mac sheet/view over `SubtitleManagerStore`; typed Kit and iOS UI already cover search, preview, download, quota and delete. |
| 3 | G3 | Related titles absent on item, show and season detail | Web `RelatedItems.tsx`, `useRelatedItems`/`useRelatedShows`; Mac detail views end at credits; Kit `RelatedTitlesStore.swift`; iOS `RelatedTitlesSectionView` in `Mariner/Features/Shared/DetailComponents.swift` | Add a native related rail using existing `RelatedTitlesStore`; easy Kit-backed win. |
| 4 | G4 | Genre and person-credit pages lack filters and compound multi-key sort | Web `BrowseToolbar.tsx` on `GenrePage.tsx`/`PersonPage.tsx`; Mac `MacGenreBrowseView.swift`/`MacPersonDetailView.swift` only single sort menu + view toggle; Mac browse/favorites already have `MacBrowseFilterDraft`/`MacBrowseFilterSheet`/`MacBrowseSortSheet` | Reuse the existing Mac filter/sort sheets with `BrowseStore` genre/person scopes; moderate UI wiring, Kit paging supported. |
| 5 | G5 | HDR/10-bit opt-in missing for playback and prepared downloads | Web `SettingsQualitySection.tsx` HDR switch + `PlayerProvider` re-mint `hdr=true`; `DownloadDialog.tsx` HDR checkbox + `use-downloads.ts` `hdr`; Mac `MacPlayerSettingsView`/`ClientPlaybackService` never send `hdr`; `MacDownloadOptionsView` ignores `options.supportsHDR`; Kit has `TechnicalInfo.sourceHdr/highBitDepth/hdrOutputAvailable`, `DownloadOptions.supportsHDR`, `DownloadsStore.startDownload(...,hdr:)`, `MarinerClient.startHlsSession(...,hdr:)` | Download HDR is an easy Kit-covered win in `MacDownloadOptionsView/Draft`. Player HDR needs `PlaybackService`/engine plumbing and macOS display/AVPlayer capability checks; treat as separate moderate change. |
| 6 | G6 | Party live overlay lacks full player controls | Web `PlayerShell.tsx` shares `PlayerControls`, `SettingsPanel`, `SkipMarkerPill` and shortcuts with party; Mac `MacPartyLivePlayerView.swift` has only seek, -10/play/+10, chat, settings, leave; `MacPartySettingsView.swift` omits chapters/sync/style and read-only quality/speed | Add volume/mute, fullscreen, PiP/AirPlay, keyboard handling, skip markers/chapters/trickplay where server-owned; use existing playback/party models where possible. |
| 7 | G7 | Solo shortcut and mute gaps | Web `use-player-shortcuts.ts` has M/P/S and Escape closes overlays; Mac `MacPlayerKeyboardMap.swift` omits them, Escape closes the player, and `MacPlayerControlsView.swift` has no mute control | Easy local wins: add `S` (existing `activeSkipMarker`/`skipMarker`), `P` (existing `MacPictureInPictureController.toggle`), and mute state/button (`volume`/restore). Align Escape with fullscreen/overlay close if desired; update `MarinerMacTests/MacPlayerLocalPlaybackTests.swift` keyboard test. |
| 8 | G8 | Library cards have no quick actions | Web `LibraryPage.tsx`/`LibraryGrid.tsx`/`PosterCard.tsx`/`ItemActionMenu.tsx`; Mac `MacBrowseResultsView.swift`/`MacLibraryPosterCard.swift` only open details | Surface Play / Add to collection / Download on card hover/menu with shell handlers; Kit `MediaCardActionEligibility` already encodes eligibility. |
| 9 | G9 | Playback preference side effects are partial | Web writes `playback.default_volume` back and persists subtitle style in localStorage; `on_finish=home|details` navigates explicitly (`finish-routing.ts`). Mac `MacPlayerModel.setVolumePercent` never writes preference, subtitle style is session-only, and `finishShouldDismiss` only closes the overlay to the underlying surface | Easy local fixes for `on_finish` routing callback and debounced default-volume write via `MarinerClient.setPreference`; decide whether Mac should persist subtitle style locally (web does) rather than only in memory. |
| 10 | G10 | About, Roadmap and Donate routes missing | Web `ShellTopBar.tsx` About, `AuthLayout.tsx`/`GuestFrame.tsx` footer links, `pages/meta/*`; iOS `Mariner/Features/Meta/AboutView.swift`, `RoadmapView.swift`, `DonateView.swift`; shared `AppStrings.meta` and catalog entries exist | About is the higher priority (provider attribution/license). Port iOS views as Mac destinations; bundle provider logo assets in `MarinerMac/Resources` (currently absent) or use text notices. Roadmap is mock-backed on web and low priority. |
| 11 | G11 | No Direct Stream remux path on Mac | Web `direct-play.ts` tries direct, then remux fMP4 for compatible MKV/WebM/AVI/FLV pairs, then HLS; Mac `PlaybackPlanner` chooses direct or HLS and server `/stream` remux parameters are unused; OpenAPI `/api/v1/items/{id}/stream` accepts `container`, `video_codec`, `audio_codec`, `start_seconds` | Feature still plays via HLS but spends a transcode for remuxable files. Add remux planning plus stream URL parameters/AVPlayer range handling; larger shared Kit change, not a quick UI edit. |
| 12 | G12 | Shell chrome, activity/party entry and appearance edge states differ | Web bell/party popovers + About/Help/Easy Reading menu in `ShellTopBar.tsx`; engine-disabled banner in `ProfilePage.tsx`; Mac has no bell/party popovers, hides Activity/Parties outside full nav, hides Appearance when engine disabled; Mac sidebar collapse not persisted (`use-rail-collapsed.ts` uses localStorage) | Keep native sidebar/menu substitution, but consider a sidebar Activity unread badge and engines-disabled Appearance notice. Also verify whether `accessibility`-section preferences should be filtered like web; no shipped accessibility preference key was verified in the reference fixtures (`PreferencesStore.visiblePreferences` currently includes all non-hidden/non-onboarding sections). |
| 13 | G13 | Guest share routes and first-run registration absent | Web `routes/guest.routes.ts` + `features/guest/*` over 15 OpenAPI `/share/{token}` paths; `RegisterPage.tsx` + `useRegistrationOpen`; Mac has neither; `MarinerEndpoint` has no register/share cases | Larger additions requiring typed client endpoints; not covered by existing Kit stores. Guest playback would need token-scoped service/media headers and player state separate from session progress. |
| 14 | G14 | Original-file download export omitted on Mac (intentional) | Web `DownloadDialog.tsx` original mode; Mac `MacDownloadOptionsView` comment says original export intentionally excluded; `docs/architecture.md` documents staging out of Mac scope; Kit `DownloadOptionsStore.prepareOriginal`/`stageOriginalDownload` and iOS `DownloadOptionsView.swift` exist | Platform substitution per existing architecture. If product wants parity, Kit and iOS cover staging plus validation; add a native save-panel presentation, or keep the documented exclusion. |

## 12. Easy-win checklist (existing typed Kit coverage)

1. **Subtitle management UI on item detail:** `SubtitleManagerStore`,
   `MarinerClient+Subtitles` (`searchSubtitles`, `previewSubtitle`,
   `downloadSubtitle`, `deleteSubtitle`), `SubtitleManagementSheet.swift`
   reference. No new API surface.
2. **Related titles rail on item/show/season detail:** `RelatedTitlesStore`
   (`RelatedTitlesSource`, cached loading, retry, expiry),
   `RelatedTitlesSectionView` reference.
3. **Download HDR checkbox:** `DownloadOptions.supportsHDR`,
   `DownloadOptionsStore.options`/`technicalInfo`/`tracks`,
   `MacDownloadOptionsDraft`, `DownloadsStore.startDownload(...hdr:)`;
   capability rule from web: `supportsHDR && (sourceHdr || highBitDepth)
   && codec is HEVC/AV1`.
4. **Solo shortcut S/P and mute control:** `MacPlayerModel.activeSkipMarker`
   and `skipMarker(_:)`, `MacPictureInPictureController.toggle()`,
   `MacPlayerModel.setVolumePercent`; local Mac changes plus existing keyboard
   test update.
5. **Playback preference effects:** `on_finish` routing callback in the
   shell/player close path; debounced `client.setPreference("playback.default_volume", ...)`
   using existing API; local subtitle-style persistence if desired.
6. **Viewer SSE coordinator wiring:** `ViewerEventCoordinator`,
   `DownloadsStore.refreshIfActive`, `HomeStore.refreshIfLoaded`,
   `ActivityStore.refreshIfLoaded`, `PartyDiscoveryStore.refreshIfLoaded`,
   `DevicesStore`; iOS `RootView.swift` is the reference wiring. This is a
   shell-level integration, not just view code.
7. **Genre/person browse controls and library card menus:** shared
   `BrowseStore` filter/sort and `MediaCardActionEligibility` already exist;
   work is Mac UI wiring to existing shell callbacks.

## 13. Unverified and non-claims

- No runtime parity is claimed. Real-server contract behavior, HLS/HDR
  output, direct/remux fallback, PiP, AirPlay, full-screen Spaces, media
  progress thresholds, VoiceOver traversal, keyboard focus, contrast, six
  locales and Arabic RTL, and hardware display capability remain manual
  validation items (`docs/testing.md`, `docs/release.md`).
- Web Activity unread state is only partially wired in the reference:
  `hooks/use-activity.ts` `toActivityEntry` deliberately omits `detail` and
  `unread`, so the bell dot/mark-all-read path has no server read tracking;
  Mac's session-local unread baseline is a different design and should not be
  judged as equivalent or broken without an explicit decision.
- Server preference registry contents for the `accessibility` section were
  not verified from fixtures; the web filters that section out and renders
  Easy Reading separately, while Mac renders whatever visible sections the
  registry returns.
- Web Roadmap is mock-backed and Donate is informational, so their missing
  Mac routes are lower priority than About attribution.
- Web music and remote routes are registered but gated off by
  `surfaces.music = false` and `surfaces.remote = false`; they are not
  evidence of Mac parity gaps.

## Maintenance

When the web viewer version or Mac surface changes, update the affected
route/action rows and citations, then run the documentation guards:

```sh
bash scripts/verify.sh --scope=docs
```

The scope runs ADR format/index/enforcement checks, documentation presence
and the no-em-dash scan (ADR-009).
