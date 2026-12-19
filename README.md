<p align="center">
  <img src=".github/assets/port-light.jpg" width="100%" alt="Mariner -- Your media. Your server. Your rules, forever.">
</p>

<p align="center">
  <strong>The native Apple client for the movies, shows, and music you own.</strong><br>
  Built in Swift. No vendor account, no subscription, no features behind a paywall.
</p>

<p align="center">
  <a href="#run-mariner"><strong>Get started</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/mariner-hq/mariner-docs">Documentation</a> &nbsp;·&nbsp;
  <a href="https://github.com/mariner-hq/mariner-docs/blob/main/docs/roadmap.md">Roadmap</a> &nbsp;·&nbsp;
  <a href="#behind-the-lighthouse">Our story</a> &nbsp;·&nbsp;
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center">
  <img src=".github/assets/home.jpg" width="100%" alt="Mariner Home with a sample library: resume Blue Hour, start a watch room, or pick up one of four other films.">
</p>

## From a folder to movie night

Point the [Mariner server](https://github.com/mariner-hq/mariner) at the folders you already have. It reads the files where they are, matches titles to artwork and metadata, and keeps your library on your own hardware. This app brings that library to your iPhone: you keep the originals and decide who gets to watch.

**Pick up where you left off.** Play a video directly from the Home spotlight using your resume preferences, or open Details to download it, start a watch party or add it to a collection. Open recent arrivals directly from Libraries, browse featured titles before typing in Search, or tap a cast portrait to explore more of an actor's work.

If filters hide every title in a library, genre or collection, tap **Clear all** to see the full list again.

**One product, every screen.** The app shares its core with future Mac and Apple TV clients, so your server, account and library work the same wherever you watch.

**Share one film, not the keys to your server.** The Mariner server supports expiring guest links so a friend can watch one title without an account. Guest links and OIDC sign-in are deferred from this first client release; the app stays an authenticated viewer for your own account.

## Run Mariner

This repository is the iOS app, and it needs a Mariner server to talk to.

| What you want | Where to start |
| :--- | :--- |
| Run the app on the iPhone simulator | Open `Mariner.xcodeproj` in Xcode, pick the **Mariner** scheme and an iPhone simulator, then press **Run** |
| Run the app on your own iPhone | Choose your signing team in Xcode, then run on a connected device |
| A Mariner server to connect to | [Docker quick start](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/quick-start.md) or [binary installation](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/binary.md) |
| Read the user guide | [First run](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/first-run.md) · [Library setup](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/libraries.md) · [Remote access](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/remote-access.md) |

Open `Mariner.xcodeproj` in Xcode 27 or newer and press **Run** (⌘R). On first launch, enter your server address (for example `http://localhost:7797` on the simulator), your username, and your password. Your server address and session stay on your device; your password is never stored.

**What works today:**

- Sign-in with Keychain session restore. Home spotlights a playable Continue Watching title with minutes-left progress and Resume, then Up Next, then a daily Featured pick. Viewer empty states explain how libraries arrive, retryable refresh banners keep cached rows in place, and Favorites and per-library Recently Added appear alongside authenticated artwork.
- Libraries with covers, recent arrivals, per-library pages and an adaptive switcher, plus all-library Movies and TV sections from the top bar, with paginated grids, compound sorting with directions and tiebreakers, grid/list toggle, adaptive browse filters, active removable chips and card action menus for play, add to collection and download. Favorites share the same compound sorting, filters and card actions, with a Browse the library action when empty. Item, show, season, person and genre pages include credits, trailers, technical info, favorite and collection actions where available. Show and season pages show localized season or episode counts, content ratings for eligible viewers, needs-review badges and a Play action for the first available episode; season episodes open episode detail with a separate accessible Play action, and missing sources offer no playback. Movie and TV item details include subtitle management: available tracks, provider search with language filters, readable previews without saving, explicit downloads with quota feedback and confirmed removal of downloaded tracks. Item details show pending-review and customized badges, localized metadata rows (rating and votes, Mariner score, probe runtime and container, budget and revenue, language and country, metadata provider), and expandable cast and crew with person links.
- Direct play and adaptive HLS with resume, chapters, solo speed controls, markers, trickplay previews, next-up, background audio, lock-screen controls, AirPlay and Picture in Picture. Multi-tier solo HLS offers automatic quality or preferred resolution and bitrate limits. If direct playback fails, the player switches once to a fresh anchored adaptive stream and explains the fallback honestly; retry and close stay available if that also fails.
- Online solo playback supports text subtitles, including forced tracks and foreign-audio preferences. Adjust timing, size, color, background and position for the current session. Direct and local offline files with multiple AVFoundation audible options offer native audio-track selection; adaptive solo playback can request server burn-in for a verified burnable bitmap subtitle track, with honest pending, retry and revert states.
- At the end of an episode, play the next one, stay, close the player or change autoplay. A zero-second autoplay wait advances immediately.
- Close the player during preparation or at the resume prompt. If playback fails after the fallback attempt, retry mints a fresh stream or close without navigating past inactive controls.
- Find related movies by genre and other shows in the same library from title, show and season details.
- Downloads with original-file Share/Save passthrough, copy quality, subtitle burn-in and codec options, technical-summary recommendation, preparation polling, waiting/expiry/details manager states and account-scoped offline playback. Replacing a download preserves other saved versions of the same title, and offline playback keeps a resume position per saved download ID without writing progress to the server.
- Watch parties with lobbies, live playback, room sync, held scrubber seeks, participant avatars and synced status, paced chat with unread counts and preview toasts, fly-over reactions, leave confirmation, shared burn-in subtitle selection and honest in-party settings, plus a Home room/start spotlight and Join or Watch together actions on title details. Collections merge manual collections and smart playlists in one sorted overview with view toggles, full recursive AND/OR rule and multi-key sort editing, live match preview, localized rule summaries and preserved unfamiliar rules, plus search, genres, people, favorites and a localized Activity feed with session unread markers.
- Account avatars, profile editing, registry-driven preferences with localized hints and coalesced optimistic saves, password change, watch stats with loading/error/empty states, device rename/merge/revoke with platform, active status and pending fencing, parental PIN unlock, themes, six locales (English, French, German, Arabic RTL, Spanish, Portuguese), Easy Reading, About & Credits provider logos and notices, and community support cards.
- Viewer-scoped realtime hints over `/api/v1/events` while the app is active: coalesced download, Home, Activity and party refreshes, live devices updates, reconnect refetch and bounded backoff with `Retry-After`, while REST polling stays the fallback.
- Native shell entry points reach Search from every top-level surface in full, simple and kid navigation, with a shared live watch-party indicator, quick Easy Reading toggle and manual Help tour replay. The five-step welcome tour matches the Web copy with Back, localized step counts, keyboard and pointer navigation with RTL arrows, and an honest retryable save error that keeps completion unset until the server confirms it.

Admin tools, music playback, guest links and OIDC are intentionally outside this first client release.

<details>
<summary><strong>Explore the rest of Mariner</strong></summary>

- **At the controls:** [Subtitles](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/subtitles.md), [intro and credits detection](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/markers.md), [seek previews](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/trickplay.md), and [downloads](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/downloads.md).
- **Around the house:** [Accounts and profiles](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/users.md), [parental controls](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/parental-controls.md), and [color themes](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/themes.md).
- **On the server:** [Administration](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/admin.md), [configuration](https://github.com/mariner-hq/mariner-docs/blob/main/docs/reference/configuration.md), [backups](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/backups.md), and the [API reference](https://github.com/mariner-hq/mariner-docs/blob/main/docs/reference/api.md).

</details>

## What happens when you press Play?

The client probes the media first and asks the server to do only the work the device needs.

| Playback mode | When Mariner uses it |
| :--- | :--- |
| **Direct play** | AVPlayer-native MP4/MOV/M4V with H.264/HEVC and supported audio stream from `/stream`. |
| **Adaptive stream** | Everything else uses the server's HLS transcode session, starting at the resume position and polling until the playlist is ready. A failed solo direct attempt also switches once to a fresh adaptive session at the current position. Solo playback settings can keep automatic quality or choose preferred resolution and bitrate limits from the session's verified tiers; these guide the player and do not guarantee a specific quality or transfer rate. |
| **Offline copy** | Downloads reopen from a local catalogue without a network connection. Explicit sign-out removes the account's copies and offers retry if removal fails. |

See the [playback guide](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/playback.md) for how the server decides.
## Behind the lighthouse

I started building Mariner because my girlfriend and I wanted to have movie nights together. We're in a long-distance relationship, and even when we can't share a couch, we still want to laugh at the same moment.

I named Mariner after the woman who raised me and the sea I grew up beside. I'm from Latakia, a port city on Syria's Mediterranean coast. When I went looking for a name for a project meant to *lead a fleet*, I found one with my mother's name tucked inside it.

My girlfriend has helped me every step of the way. When she picked the lighthouse for the logo, she reminded me that my own name, **NourAlhadi**, means *the guiding light* in Arabic.

My mother's name is in the word. Mine is in the picture.

We call the lighthouse **Port Light**. Look at its beam and you'll see a play button.

Years from now, I want us to be able to sit down on the same couch, open a film we own, and press that button without asking anyone's permission. That's why every feature in Mariner will always be free.

-- NourAlhadi

## Build from source

You'll need Xcode 27 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) if you change the project structure. Homebrew's `xcodegen` is only needed to regenerate `Mariner.xcodeproj` from `project.yml`.

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
open Mariner.xcodeproj
```

Select the **Mariner** scheme and an iPhone simulator, then press **Run** (⌘R). The app connects to a Mariner server on `http://localhost:7797` by default in the simulator; you can enter any server address on the login screen.

### Join the project

Found a bug or something that won't work? [Tell us what happened](../../issues/new?template=bug_report.md). Want to change how Mariner works? Start with the [contributing guide](CONTRIBUTING.md) and [code of conduct](CODE_OF_CONDUCT.md). Please [report security issues privately](SECURITY.md).

[Architecture](docs/architecture.md) · [Testing](docs/testing.md) · [Engineering docs](docs/README.md) · [ADRs](.agents/decisions/README.md) · [Agent guide](AGENTS.md) · [OpenAPI](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json)

Mariner is available under your choice of the [MIT](LICENSE-MIT) or [Apache 2.0](LICENSE-APACHE) license. See [NOTICE](NOTICE) and **About & Credits** in the app for the people and services behind the metadata, artwork, and subtitles.

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Mariner/Resources/Assets.xcassets/PortLight.imageset/port-light.svg">
    <img src="Mariner/Resources/Assets.xcassets/PortLight.imageset/port-light.svg" width="48" alt="Port Light">
  </picture>
  <br>
  <em>Built by one mariner, for the rest of us.</em>
</p>
