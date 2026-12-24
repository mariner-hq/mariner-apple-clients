<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/logo.svg">
    <img src=".github/assets/logo-light.svg" width="96" alt="Port Light, the Mariner lighthouse">
  </picture>
</p>
<h1 align="center">Mariner for Apple</h1>

<p align="center"><strong>Your media. Your server. Your rules, forever.</strong></p>
<p align="center"><a href="https://github.com/mariner-hq">Mariner</a> · <a href="https://github.com/mariner-hq/mariner-docs">Documentation</a> · <a href="https://github.com/mariner-hq/mariner/releases">Releases</a> · <a href="https://github.com/mariner-hq/mariner-docs/blob/main/docs/roadmap.md">Roadmap</a></p>

Native Mariner applications for Apple platforms, built with Swift and SwiftUI.

Connect to your own Mariner server, browse your collection, pick up where you left off and take something with you when you're heading offline.

## Availability

| Platform | Status |
|---|---|
| iPhone | v1 release candidate |
| Mac | v1-RC development candidate (locally ad hoc signed, for Nour testing) |
| Apple TV | Planned |

<a name="what-works-today"></a>

## What works today

On iPhone, iPad and Mac, if Home cannot load, you can retry or open Downloads
when the current account has a playable offline copy.

Play prefers a playable copy saved on this device and otherwise streams
from the server. Item details show progress for that same source, so a new or
finished local copy has no resume bar. Play offline uses only the selected copy.
Home Continue Watching honors your server playback preference and says Play
when playback restarts or the preference is unknown. Local resume cards play
the exact validated saved copy shown. When the library item is available,
open its details separately from Resume. Downloads and local cards use
library artwork when available. After a cold offline launch you may see a
placeholder instead. Progress from a saved copy stays on this device.

If a show cannot find its first playable episode because a request failed,
you can retry from the show page or browse its seasons.

In a season list, select an episode's artwork or title to open its details.
Use the separate Play button to start watching.

On iPhone and iPad, sign-in hints follow the selected theme and appear in
a softer shade than the text you enter.

In watch parties, resuming after a local interruption catches you up with
the room without pausing playback for everyone else.
Opening the lobby keeps solo playback available. Joining live playback
stops the solo player, and leaving the party does not restart it.

### On iPhone

On iPhone and iPad, **Prepare copy** asks the server to prepare a playable
version. Once it is ready, open **Downloads** and choose **Save to device**.
For originals, **Save offline in Mariner** keeps the file in Downloads.
**Share or save to Files** prepares a temporary copy and opens the share
sheet. Closing the sheet leaves your existing offline copy untouched.
In **Downloads**, choose **Export original file** on the saved copy or
in its context menu. You can cancel preparation or retry a failed export.
If this device is out of storage or its storage is unavailable, saving or
exporting shows a clear message and leaves saved copies untouched.

- Browse movies, shows, collections and favourites. On iPhone, iPad and Mac,
  scroll to the end of a list to load the next page automatically. If loading
  fails or stops making progress, choose **Load more** to retry.
- On iPhone, iPad and Mac, nearby seeks in adaptive video can reuse buffered
  footage. Larger jumps may still need the server to prepare a new stream.
- Stream with adaptive quality, subtitles, chapters, seek previews, compact leading volume controls and auto-hiding chrome. A rotating ring around Port Light signals loading and buffering, with a static status for Reduce Motion. Minimize to an in-app mini-player above the tab bar and keep browsing without restarting playback.
- Continue watching with Picture in Picture and AirPlay.
- Download movies and episodes as prepared copies or original files for offline use, with real progress, cancel, retry, saved-copy export through the native share sheet, and offline play after on-device playability validation.
- Saved downloads and resume positions stay on this device when you sign out. Sign back in with the same account on the same server to use them again. To free space, delete copies in Downloads.
- A failed welcome tour check no longer blocks offline access. You can skip the tour even while a save is pending. Background refresh keeps the Downloads list steady.
- Join watch parties with synchronised playback, chat, reactions, local volume and mute, captions, chapters, skip markers, seek previews and iPad keyboard shortcuts.
- Personalise your experience with themes, language preferences and accessibility settings.

The first release focuses on watching movies and television. Server administration, music playback, guest links and OIDC sign-in remain available through the web application.

### On Mac (v1-RC development candidate)

A native macOS 15 app is available in the **MarinerMac** scheme. The current v1-RC candidate is a locally ad hoc signed development build for Nour testing, not a distribution-signed or notarized release. It includes:

- Native sidebar and toolbar shell with a resizable split view, per-destination navigation history, native menu commands for navigation, Search, Refresh, Easy Reading and Help tour replay, mirrored Arabic RTL toolbar placement and Command-[ back navigation, and full navigation plus simplified Home, Libraries, Favorites and Account sets for simple and kid profiles.
- Sign-in with Keychain session restore, saved server address and a warning showing the effective address for every unencrypted HTTP connection; Account with profile and avatar edits, watch stats, PIN unlock, password change, device management and explicit sign-out confirmation.
- If Mariner can't save your sign-in, you can keep watching but may need to sign in again after closing the app. If only a profile update failed to save, you may see older details offline. Choose **Retry save** to try again or **Dismiss** to hide the warning.
- Hearth Home with authenticated artwork and Port Light fallback; Movies and TV browsing; search with All, Movies, TV and People scopes; recursive AND/OR filters and compound sorting across libraries, Favorites, genres and person credits; People and Activity.
- Live updates while the window is active for Home, Activity, downloads, watch parties and account devices on servers that support viewer events.
- While a sheet or alert is open, Home and Downloads playback actions wait until it closes, actions inside the sheet stay usable, and Home offline validation and party discovery polling pause for sheets and background scenes before resuming.
- Item, show, season and episode details with related titles, independently expandable cast and crew lists, ratings, pending-review badges, favorite toggling, add-to-collection and download options. On eligible video items, search for subtitles, preview cues, download tracks or remove downloaded tracks.
- Integrated solo playback with resume, direct play plus anchored HLS fallback, trickplay seek previews, subtitles with sync, style and burn-in requests, embedded chapters, speed, audio and adaptive quality settings, skip markers, Next Up, player keyboard shortcuts, native full screen, Picture in Picture and AirPlay controls, Now Playing metadata and remote commands.
  During solo and party playback, controls auto-hide while playing, a compact speaker button on the leading side opens the volume panel, one timeline pairs the seek bar with plain time labels, and Port Light marks preparation and buffering. **M** toggles mute, **P** toggles Picture in Picture when available, **S** skips the active marker, **Escape** exits full screen before closing, and double-clicking the video toggles full screen in solo playback. Focused player buttons and sliders keep Space and arrow keys for their own actions while transport shortcuts apply when the player surface owns focus; minimizing solo playback keeps it in a compact in-window mini-player while the library stays usable; Next Up waits while minimized and resumes on expand, and reopening the same title waits for the previous session's final save before reading resume state.
- Downloads with optional HDR or 10-bit preservation for eligible HEVC or AV1 copies, device-side saved copies, cancel, retry and delete, account-scoped local storage and offline playback with per-copy resume retained across sign-out. Ready server copies save automatically in the background one at a time, so listing refresh, polling and browsing stay responsive while a save runs; failed or cancelled automatic saves stay visible until you retry. Shared API failures, failed macOS download rows, full device storage and local storage errors show localized guidance instead of raw diagnostics.
- Collections and smart playlists with recursive rule editing, multi-key sorts and debounced match counts; watch parties with discovery, lobby, ready gate, synchronized live playback, chat, reactions and shared subtitle burn-in.
- First-run welcome tour, Help tour replay, native Settings window, registry-driven Preferences, server themes, six locales with RTL layouts and Easy Reading.

Automated coverage includes `macos-build` (Debug build, ad hoc signature, sandbox entitlements, warnings as failures) and `macos-test` (hosted Swift Testing for packaged resources, models and stores, rendering and hosted journeys), plus `guards`. It does not replace manual and hardware validation: real-server and real-media smoke checks (including direct and HLS fallback), native full-screen Space transitions, Picture in Picture, AirPlay to a real receiver, VoiceOver and visual review across themes, locales and text sizes, and release signing and notarization remain open before any distribution release.

The Mac build is an ad hoc signed app for local development and testing: it needs no Apple Developer team or provisioning profile, runs in App Sandbox with outbound network access, and connects to self-hosted servers over HTTP or HTTPS. It is not distribution signed, not notarized and not part of iOS TestFlight or App Store distribution.

<a name="run-mariner"></a>

## Run from source

You'll need a Mac with Xcode 27 or later and, for iPhone, an iPhone or simulator running iOS 18 or later. The Mac development build requires macOS 15 or later.

```sh
git clone https://github.com/mariner-hq/mariner-apple-clients.git
cd mariner-apple-clients
open Mariner.xcodeproj
```

Select the **Mariner** scheme, choose your destination and press **⌘R**. For a physical device, [set your local signing team](docs/testing.md#local-device-signing) first.

For the **MarinerMac** v1-RC development candidate, select the MarinerMac scheme and **My Mac**, then press **⌘R**. It signs ad hoc for local testing, not distribution. From the command line:

```sh
xcodebuild -project Mariner.xcodeproj -scheme MarinerMac \
  -destination 'platform=macOS' -derivedDataPath .build/DerivedDataMac build
open .build/DerivedDataMac/Build/Products/Debug/MarinerMac.app
```

The first launch starts with an empty Server field, and Mariner remembers the last successful address after you sign out. [Connect to your server](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/iphone.md) using your Mariner account credentials.

## Development

The applications share a common Swift foundation for networking, authentication and the Mariner API, with native interfaces for each platform.

[Architecture](docs/architecture.md) · [Testing](docs/testing.md) · [Decisions](.agents/decisions/README.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Available under your choice of the [MIT](LICENSE-MIT) or [Apache 2.0](LICENSE-APACHE) license. [Credits](NOTICE)

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/logo.svg">
    <img src=".github/assets/logo-light.svg" width="40" alt="">
  </picture>
</p>
<p align="center"><strong>Built by one Mariner, for the rest of us.</strong></p>
<p align="center"><a href="https://github.com/mariner-hq#behind-the-lighthouse">Behind the Lighthouse</a> · <a href="https://github.com/mariner-hq/.github/blob/main/CONTRIBUTING.md">Contribute</a> · <a href="https://github.com/sponsors/mariner-hq">Support Mariner</a> · <a href="https://github.com/mariner-hq/.github/blob/main/SECURITY.md">Security</a></p>
