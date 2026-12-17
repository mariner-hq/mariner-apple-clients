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

**Pick up where you left off.** Sign in to your server and Home shows what you were watching, what comes next, and what is new in your libraries.

**One product, every screen.** The app shares its core with future Mac and Apple TV clients, so your server, account and library work the same wherever you watch.

**Share one film, not the keys to your server.** The Mariner server supports expiring guest links so a friend can watch one title without an account. The iOS app is being built to join in.

## Run Mariner

This repository is the iOS app, and it needs a Mariner server to talk to.

| What you want | Where to start |
| :--- | :--- |
| Run the app on the iPhone simulator | Open `Mariner.xcodeproj` in Xcode, pick the **Mariner** scheme and an iPhone simulator, then press **Run** |
| Run the app on your own iPhone | Choose your signing team in Xcode, then run on a connected device |
| A Mariner server to connect to | [Docker quick start](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/quick-start.md) or [binary installation](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/binary.md) |
| Read the user guide | [First run](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/first-run.md) · [Library setup](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/libraries.md) · [Remote access](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/remote-access.md) |

Open `Mariner.xcodeproj` in Xcode 27 or newer and press **Run** (⌘R). On first launch, enter your server address (for example `http://localhost:7797` on the simulator), your username, and your password. Your server address and session stay on your device; your password is never stored.

**What works today:** sign-in and encrypted Keychain session restore, the server-ordered Home feed (Continue Watching spotlight, Up Next, Featured, Favorites, per-library Recently Added), authenticated artwork, the Libraries list with paginated browse grids and sorting, item/show/season detail pages with credits, genres and favorite toggling, basic video playback (AVPlayer direct play with adaptive HLS fallback, play/pause, seek, +/-10s and resume-position saving), server palette themes with an Appearance picker in Account, six interface locales (English, French, German, Arabic with RTL layout, Spanish, Portuguese) with a Language picker, and sign-out. Subtitles (WebVTT overlay with track picker), trickplay scrub previews, skip intro/credits markers, next-up overrides, background audio with lock-screen controls, AirPlay routing, Picture in Picture, and the mini-player, music playback, watch-together rooms and downloads are next. Discovery now includes Search (titles, people and fuzzy suggestions), Genres, People with credits, a dedicated Favorites page and a More tab gathering them. Item, show and season pages also list trailers and item pages show the probed playback mode and technical summary. Collections support create, rename, delete, browse, per-entry remove/delete from collection detail, and add/remove from item and show detail. Smart playlists support create, edit, delete and results viewing with the shared filter chips and sort picker. Activity feed shows recent library, playback and account events. Meta pages cover About & Credits, Roadmap and Donate, and Easy Reading scales text through Dynamic Type. Account supports editing display name and avatar, changing password, watch stats, device listing with rename/merge/revoke, full playback/subtitle/discovery/accessibility preferences, theme and language pickers. Playback honours default volume, subtitle preferences, resume/restart behaviour, next-up delay and autoplay next. Library browse has grid/list toggle, sort and filter chips (kind, watched, added-within, minimum rating and decade) encoded as the server filter tree. Downloads support options (quality/codec), background preparation polling, cancel/retry/delete and offline playback from the local copy when available. Watch parties support listing, creation from item detail, join/leave, ready/start gating, SSE room events, live party playback synced to the server timeline with transport controls and room chat/reactions. Theme/persona navigation sets switch between full tabs and a simpler Home/Libraries/Favorites/Account tab bar for kid and simple themes, and restricted profiles can unlock content for the session with a parental PIN.

<details>
<summary><strong>Explore the rest of Mariner</strong></summary>

- **At the controls:** [Subtitles](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/subtitles.md), [intro and credits detection](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/markers.md), [seek previews](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/trickplay.md), and [downloads](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/downloads.md).
- **Around the house:** [Accounts and profiles](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/users.md), [parental controls](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/parental-controls.md), and [color themes](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/themes.md).
- **On the server:** [Administration](https://github.com/mariner-hq/mariner-docs/blob/main/docs/features/admin.md), [configuration](https://github.com/mariner-hq/mariner-docs/blob/main/docs/reference/configuration.md), [backups](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/backups.md), and the [API reference](https://github.com/mariner-hq/mariner-docs/blob/main/docs/reference/api.md).

</details>

## What happens when you press Play?

When playback lands in the app, Mariner will check what the device can handle before asking your server to do extra work.

| Playback mode | When Mariner uses it |
| :--- | :--- |
| **Direct play** | The device can play the original file. Mariner sends just the bytes the player requests. |
| **Remux** | The device supports the audio and video but needs a different container. Mariner repackages the tracks without re-encoding them. |
| **Transcode** | The tracks need conversion. FFmpeg produces an adaptive HLS stream, using hardware acceleration when available. |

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
