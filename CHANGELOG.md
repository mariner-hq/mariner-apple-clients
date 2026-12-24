# Changelog

All notable changes to Mariner for Apple platforms are documented here. The
format is [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Download preparation, Downloads and local Continue Watching cards can show
  library artwork. Local cards offer separate library details and Resume
  actions when the item is accessible. Resume still uses the saved copy.
- Adaptive playback can reuse already buffered video just beyond the normal
  seekable window. If the seek fails or playback stalls, the player requests
  a fresh stream while respecting pause and saved progress.
- Lists on iPhone, iPad and Mac load the next page automatically and keep
  loaded pages when returning from details. **Load more** appears for recovery.
  Mac keyboard navigation can continue across page boundaries.
- iOS and Mac solo players show a rotating Port Light indicator through first
  output and during buffering, with a static status for Reduce Motion. Mac
  mini-player controls and transport shortcuts respect startup readiness.
- Mac details initially show eight cast members and six crew members. Expand
  or collapse either section independently.
- iOS downloads restore explicit original export through the native share
  sheet alongside offline save, stage export copies from any already-saved
  original without a second network download, keep unsupported originals
  saved with localized export and playable-copy guidance, and validate local
  playability off-main with coalescing, retry and generation/cancellation
  fencing before offering Play offline. The Downloads manager uses one page
  title, drops repeated original metadata, and keeps server and device stages
  distinct.
- iOS and macOS gained an in-app mini-player for continuous solo playback
  while browsing. A shell-owned session preserves one model, AVPlayer, Now
  Playing integration and PiP controller across full/minimized transitions;
  minimizing keeps the library interactive, expanding resumes the same
  position without reloading, and a new play replaces the old session cleanly.
  The iOS mini-player sits above the tab bar with compact controls and
  responsive stacked layouts; the macOS mini-player is an in-window bar with
  one progress indicator, leading transport, keyboard-focused Space play/pause
  and optional skip controls at wider widths.
- Solo and party players on iOS and macOS now share compact player chrome:
  controls fade after four seconds while playing and reveal on tap or pointer
  movement, a compact leading speaker button opens an anchored volume panel
  with slider and mute, one timeline bar carries plain time labels, and a
  single branded Port Light mark replaces stacked generic loading spinners for
  preparation and buffering. macOS adds double-click full screen on the
  playing surface; iOS solo gains volume/mute and the shared hardware-keyboard
  shortcut map while both full-bleed iOS players hide persistent system
  overlays.
- iOS watch-party live playback now includes local volume and mute, a
  captions menu with sidecar text subtitles, overlay, sync and style, item
  markers with the skip pill, embedded chapters, trickplay scrub previews and
  iPad hardware-keyboard shortcuts for transport, volume, mute, skip and PiP.
  The lobby auto-enters live playback once on a member's live transition while
  cold live arrivals keep the explicit button.
- iOS detail and Home polish: linked genre chips route to genre browse,
  episodes link back to their season, cast and crew collapse at the WebUI
  limits (8 and 6), Home wide cards offer a separate accessible Play action
  and promoted featured rails read "More to discover".
- iOS party live and settings layout fixes: low and high subtitle cues reserve
  measured top and bottom chrome, the skip pill shares the bottom control band
  instead of overlapping subtitles, fixed-size media glyphs stay inside their
  touch targets at accessibility text sizes, quality and speed notes wrap, and
  subtitle style options adapt to localized labels and compact widths.
  Horizontal detail rails size to their card content instead of reserving
  blank vertical space; hosted UIWindow snapshots replace flattened renderer
  captures for party and detail parity evidence.
- Native macOS 15 `MarinerMac` v1-RC development candidate for Nour testing:
  locally ad hoc signed, sandboxed and not distribution signed or notarized.
  Full native scope spans the resizable sidebar/toolbar shell and native menu
  commands, sign-in and account, Settings/Preferences, Hearth Home and
  authenticated artwork, library browse/search with recursive AND/OR filters
  and compound sorting, favorites, details/seasons/episodes, genres, people
  and Activity, collections and smart playlists, watch parties, and
  onboarding/Help tour replay.
- Foreground server events refresh Mac Home, Activity, downloads, party
  discovery and account devices, with download polling available on older servers.
- Mac detail pages show related titles and let viewers search, preview,
  download and remove subtitles on eligible videos.
- Mac genre and person credit listings now support recursive filters and
  multi-key sorting. Search and filter sheets fit narrower Easy Reading windows.
- Mac window toolbars mirror for Arabic RTL: the detail Back control and
  sidebar toggle sit beside the right-side sidebar while Search, Refresh and
  surface filter, sort and view actions move to the left, with Command-[
  continuing to dismiss detail.
- Mac poster grids release offscreen artwork and use smaller decoded images
  for list thumbnails and standard poster cards.
- Native Mac solo playback integrated over the shared `MarinerKit` engine:
  resume, direct play with anchored HLS fallback, trickplay previews,
  subtitles with sync, style and burn-in requests, chapters, speed, audio and
  adaptive quality settings, skip markers, Next Up, keyboard shortcuts, native
  full screen, capability-gated Picture in Picture, AirPlay routing, Now
  Playing metadata and remote commands.
- Mac solo playback shortcuts for mute, Picture in Picture and skip markers.
  Escape exits full screen first. Trickplay previews now share in-flight
  requests across cancellations and report expired sessions.
- Native Mac downloads with optional HDR or 10-bit preservation for eligible
  prepared copies, device-side saved copies,
  cancel, retry and delete, account-scoped offline copies with per-copy resume
  and recovery across sign-out.
- Mac server themes, six locales with RTL layout direction, Easy Reading and
  a native Settings window sharing session-bound preferences with Account.
- Hosted `MarinerMacTests` Swift Testing coverage for packaged resources,
  session and appearance, shared stores and surface policies, rendering and
  hosted journeys, solo player model adapters, generated local AVPlayer media
  and system integration boundaries, plus scoped `macos-build` and
  `macos-test` gates wired into `scripts/verify.sh` and `--all` with ADR-017
  guard coverage.
- Ad hoc local signing with no development team, App Sandbox and network
  client entitlement, self-hosted HTTP ATS policy, privacy manifest, six
  localized local network prompts, shared `PortLight` asset and complete
  macOS AppIcon set derived from the existing app icon.
- Documented Mac validation boundary: real-server and real-media smoke,
  native full-screen Space, real Picture in Picture and AirPlay,
  VoiceOver/visual review, and distribution signing/notarization remain
  manual or future work.

### Fixed

- On Mac, Home and Downloads play actions stay blocked while a shell sheet or
  alert is attached, including stale handlers captured before the sheet
  appeared, across generic, explicit server and offline routes. Actions inside
  the sheet remain usable, and playback resumes after dismissal.
- Home on Mac pauses local Continue Watching validation, failed-Home offline
  validation and party discovery polling while a shell sheet is attached or
  the scene is inactive, then resumes once when the sheet dismisses and the
  scene is active.
- On Mac, reopening the same title while its previous online session is still
  saving waits for final progress and adaptive reader release before reading
  resume state, while unrelated titles, offline playback and validated local
  copies start immediately. Player completion refreshes stay scoped to the
  originating account, and closing a replacement cancels its pending start so
  retired sessions cannot load late.
- On Mac, minimizing solo playback suspends Next Up countdown and autoplay so
  an episode ending behind the mini-player keeps its offer instead of switching
  items. Expanding resumes the remaining wait on the same offer without a
  duplicate or immediate advance.
- Item details on iPhone, iPad and Mac now show progress and duration for
  the copy Play will use. Show pages offer a retry when the first episode
  lookup fails. On iPhone and iPad, VoiceOver names the title and the
  offline action together.
- Home says Play instead of Resume for server playback when the viewer
  prefers to restart or the preference is unknown.
- On Mac, focused player buttons and sliders now keep Space and arrow keys
  instead of triggering transport shortcuts, and repeated player window bridge
  updates no longer clear focus. Replacing or minimizing a full-screen player
  now fences the old exit callback and fallback timer, keeps the successor's
  full-screen capability and focus, and restores the shell's original window
  behavior and responder on final close.
- iPhone and iPad no longer issue duplicate party discovery requests at launch
  or foregrounding, and restricted profiles, unsettled themes and expired
  sessions no longer fetch party discovery. Home keeps its single monitor-owned
  refresh while the shell covers other full-navigation tabs and spotlight-less
  layouts, and in-run realtime reconnects still refresh loaded party discovery.
- Home Continue Watching on iPhone, iPad and Mac includes validated local
  download resumes next to server progress. Server-selected resume cards and
  the resume spotlight use the server player, local cards play the
  exact validated copy they display, and refresh or removal cannot briefly
  switch the wrong source. Local validation runs newest-first with bounded
  concurrency and incremental cards, keeps the rail steady on progress ticks,
  retries transient probe failures on later refreshes, and skips unsupported
  copies.
- Signing out while an offline copy is playing on iPhone, iPad or Mac now
  persists the final teardown position and completion state. The store still
  revokes before teardown and authorizes only the active playback copy's one
  retiring final local checkpoint for a bounded sign-out window, so expiry,
  replacement, standalone invalidation, unrelated or repeated writers, and the
  delayed old checkpoint after a rapid reopen with a newer save or replacement
  cannot overwrite newer local state or send playback network requests.
- On Mac, automatic ready-copy saves no longer hold Downloads listing load,
  refresh, active polling or cancelled refresh waiters. Saves run one at a time
  in the background, failed or cancelled saves stay visible without refresh
  retry storms, and deletion, invalidation, sign-out and generation fences drop
  late completions. iPhone and iPad still require an explicit save.
- Download and export storage failures on iPhone, iPad and Mac now distinguish
  a full device from other local storage errors with path-free localized
  guidance, preserve saved sources and validate staged copies before sharing,
  and clean up temporary staging folders off the main thread.
- Original downloads on iPhone and iPad now distinguish saving in Mariner
  from sharing a temporary file. Network exports show transfer progress
  and support cancellation and retry. In Downloads, a saved original's
  row and context menu let you cancel preparation or retry after a storage
  or sharing failure.

- Signing out keeps completed downloads and resume positions on the device
  for the same account and server. Older, confirmed removals still finish.
- On iPhone and iPad, the welcome tour stays out of the way when preferences
  are unavailable. Skip remains available while a save is pending or fails.
- Background refresh no longer pushes the Downloads list down. A failed
  refresh keeps its retry message visible until the list updates.

- The full library cover is tappable on iPhone and iPad. Returning to
  an open library reuses its loaded pages instead of fetching them again.

- On iPhone and iPad, the player now shows one loading screen until playback
  is ready. A video that starts quickly no longer plays behind that screen.
- Tapping or dragging the timeline on iPhone and iPad can now seek beyond
  the current adaptive stream window.

- Signing out with a minimized adaptive stream now gives the player time
  to release its server reader before remote logout. Local sign-out remains
  immediate.

- On iPhone, iPad and Mac, a warning now appears if the app can't save
  your sign-in or updated profile. You can retry without signing out.

- Joining a live watch party stops solo playback, including the mini-player.
  Leaving the party stops local playback without waiting for the server.
- Download options on iPhone and iPad explain when a copy is ready on the
  server and how to save it to the device. Large-text layouts give each
  stage its own row.

- Replaying a finished adaptive stream now starts at the beginning instead
  of returning to the earlier resume point.

- Download progress no longer reports the final byte count twice. For known
  file sizes, the last update waits for the saved file's size to be checked.

- Loading more results in large libraries no longer rebuilds the entire
  list of previously seen IDs for each new page.

- Episode artwork now leads to details without a misleading play icon.
  Episode titles wrap at accessibility text sizes on iPhone and iPad.

- On iPhone, iPad and Mac, an unsupported saved original no longer takes
  precedence over a playable copy or prevents ordinary Play from streaming.

- Watch-party updates no longer restart finished playback or override a
  local pause when the system declines to resume after an interruption.

- Improved the contrast of server, username and password hints on iPhone and iPad.

- iPhone and iPad now ask before signing out and removing the current account's
  local downloads. Cancelling preserves both the session and saved copies.

- When Home fails to load, iPhone, iPad and Mac viewers with playable local
  copies can open Downloads directly or retry Home.

- API errors and failed Mac download preparations show localized guidance
  instead of server diagnostics. Throttling and service outages now have
  distinct messages.
- Closing the iOS player dismisses it immediately. Home refreshes after the
  final online progress update finishes, and reopening the same episode waits
  for that update before reading the resume position.
- Large legacy listings use protected temporary storage during loading and
  preserve embedded seasons, with a client limit of 128 MiB per listing.
- Sign-in shows the effective HTTP address, including local hosts. TLS errors
  explain how to check the connection and certificate without suggesting a downgrade.

## [1.0.0] - 2026-12-19

### Added

- Local-first offline catalogue, verified sign-out cleanup and recovery.
- Shared playback engine with isolated HLS readers, ordered progress saves
  and offline AVFoundation tests.
- Session-bound theme, language and artwork with native persona navigation.
- Isolated network tests, pinned OpenAPI schemas, an 85% MarinerKit coverage
  floor, native UI session and RTL audits, and unsigned archive verification.
- Smart playlist response decoding for comma-separated sort keys and
  preservation of complex filters and secondary sorts on rename.
- Sign-in against a Mariner server with bearer-session and device-token
  handling; Keychain session restore validated once via `/api/v1/auth/me`;
  sign-out and expiry handling.
- Home feed with Hearth-style spotlight (Continue Watching, then Featured),
  Continue Watching and Up Next rails with progress, Featured, My Favorites,
  and per-library Recently Added rails, preserving server order.
- Authenticated artwork loading with in-memory caching and the Port Light
  fallback mark.
- Libraries list with a paginated browse grid per library, sort control, and
  keyset/offset pagination.
- Item, show and season detail pages with backdrop/poster artwork, metadata,
  overview, genres, credits, season rows, episode rows and favorite toggling
  (with rollback on failure).
- Basic video playback: AVPlayer direct play for probed native formats,
  adaptive HLS fallback with session lifecycle, play/pause, seek, +/-10s,
  resume-position restore/save and error/retry overlay.
- Server palette themes: theme boot parsing, runtime palette tokens, light/dark
  scheme switching, and an Appearance picker in Account backed by the server
  theme catalog and profile override.
- Full multilingual UI for English, French, German, Arabic (RTL), Spanish and
  Portuguese: typed string catalogues, localized error messages/accessibility
  labels, device locale detection, server boot resolution and a Language
  picker in Account that saves or clears the profile preference.
- Player extras: WebVTT subtitle overlay with a servable-track picker,
  skip intro/credits pill from markers, trickplay scrub thumbnails, and a
  next-up end-of-episode card.
- System playback integration: background audio session, lock-screen Now
  Playing metadata and remote play/pause/seek commands, AirPlay route picker
  and Picture in Picture.
- Discovery: Search with filter, suggestion and people hits, Genres list with
  genre browse, People directory with sort/role filters and person credit
  pages, a dedicated sortable Favorites page, and a More tab entry point.
- Detail completeness pass: external trailer links on item/show/season pages
  and a playback mode plus probed technical summary section on item detail.
- Item detail metadata and credit parity: pending-review and customized
  badges, verified metadata rows (rating/votes, Mariner score, probe runtime,
  container, budget, revenue, language/country, provider), additive
  `MediaItem` decoding, and expandable cast/crew with person links.
- Collections: list, create, rename, delete, browse grid and an add-to-collection
  sheet with membership toggle from item detail.
- Activity feed page with paginated library, playback and account events.
- Viewer-scoped realtime event stream with shared bounded SSE framing,
  reconnect backoff and coalesced live refresh parity for downloads, Home,
  Activity, party discovery and devices.
- Account editing: display-name update, self-service password change, a
  watch-stats summary card, Easy Reading toggle and a device list with revoke.
- Meta pages: About & Credits, Roadmap and Donate.
- Monthly watch-time bar chart in the Account stats card.
- Registry-driven Preferences screen (interface, playback, subtitles,
  accessibility, discovery) with reset-to-default and typed controls.
- Player now honours default volume, preferred/disabled subtitles, restart
  resume behaviour, next-up delay and autoplay next.
- Downloads: options sheet from item detail, active preparation polling,
  cancel/retry/delete and offline playback from locally saved copies.
- Browse filter chips (kind, watched, recently added, minimum rating, decade)
  with removable active chips, backed by the server filter tree.
- Watch parties: list, create from item detail, lobby seats with online/ready
  state, join/leave, ready toggle and start gating with live-state polling.
- Persona/theme navigation sets (kid/simple) and session-scoped parental PIN
  unlock for restricted profiles.
- Live watch-party playback over the shared HLS session with SSE transport
  sync, room chat and reactions.
- Smart playlist create/edit/delete with shared filter chips, sort picker and
  preservation of untouched saved rule trees.
- Add-to-collection on show detail with show-target membership probes.
- Device rename and merge controls alongside revoke.
- Collection detail per-entry remove and delete; smart playlist detail edit/delete.
- Smart playlists read-only listing and paginated results view.
- First-run welcome tour persisted per account via `onboarding.tour_completed`,
  now matching the Web five steps with Back, localized step counts, keyboard
  and pointer navigation including RTL arrow direction, manual Help replay
  without changing completion, and completion recorded locally only after a
  verified save with a retryable error state.
- Shell entry points for every navigation set: native Search entries on every
  top-level surface, a shared party indicator with live count and refresh on
  open, and a shared actions menu with the Easy Reading quick toggle and Help
  tour replay.
- Browse grid/list view toggle with localized labels.
- Account tab (profile, server, role, sign-out).
- Mariner dark palette tokens and Port Light app mark/icons.
- Shared `MarinerKit` package supporting iOS 18, macOS 15 and tvOS 18.
- Harness: ADRs in `.agents/decisions/` with executable guards, scoped
  `scripts/verify.sh` with `guards`, `kit-test`, `ios-build` and
  `project-drift`, `AGENTS.md`, `CONTRIBUTING.md`, `SECURITY.md`,
  `CODE_OF_CONDUCT.md`, `NOTICE`, dual licenses and GitHub templates.

### Fixed

- OpenAPI pin and DTO fixtures now track server 0.4.3 summary card listings,
  compatible with both legacy TV season trees and `episode_count` summaries,
  and localize canonical genre keys across all six app locales with
  server-name fallback for open-tail labels.
- OpenAPI pin and DTO fixtures now track server 0.4.0, including backward
  compatible HDR/10-bit technical, download and HLS delivery fields, optional
  HDR request opt-in, and explicit `Accept-Language` propagation for localized
  metadata.
- Filtered-empty browse and collection screens now explain that filters hid the
  matches and offer a working Clear all action instead of claiming the library
  or collection is empty; collection detail keeps its full title visible above
  the content when the management toolbar is crowded.
- Out-of-range registry numbers and oversized subtitle preview timestamps no
  longer risk integer conversion traps, and a late detail refresh cannot clear
  a newer session-expiry result.
- Offline playback copies are indexed by preferred rendition, avoiding repeated
  catalogue scans for card lookups while preserving explicit download IDs.
- Rejected login now surfaces the server's invalid-credentials message instead
  of the session-expiry notice.
- Smart playlist group removal drops the nested group identified by its group
  id, and numeric rule editors keep one field identity while typing so values
  do not lose focus between keystrokes.
- Watch-party lobby polling preserves a join-live action error until the next
  action or explicit clear instead of erasing it during a detail refresh.
- Preferences shows a localized empty state when no visible settings are
  exposed and centers loading/failure/empty states; subtitle style choices
  stay legible on one line at normal text sizes.

## [0.1.0]: 2026-12-17

Initial scaffold of the native Apple client for Mariner.
