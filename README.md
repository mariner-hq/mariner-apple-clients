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
| Mac | Development build (M1) |
| Apple TV | Planned |

<a name="what-works-today"></a>

## On iPhone

- Browse movies, shows, collections and favourites.
- Stream with adaptive quality, subtitles, chapters and seek previews.
- Continue watching with Picture in Picture and AirPlay.
- Download movies and episodes for offline playback.
- Join watch parties with synchronised playback, chat and reactions.
- Personalise your experience with themes, language preferences and accessibility settings.

The first release focuses on watching movies and television. Server administration, music playback, guest links and OIDC sign-in remain available through the web application.

## On Mac (development build)

A native macOS 15 development build is available in the **MarinerMac** scheme. M1 covers sign-in, Home, library browse and account. Playback, downloads and watch parties are not available in the Mac development build yet.

The Mac build is an ad hoc signed app for local development: it needs no Apple Developer team or provisioning profile, runs in App Sandbox with outbound network access, and connects to self-hosted servers over HTTP or HTTPS.

<a name="run-mariner"></a>

## Run from source

You'll need a Mac with Xcode 27 or later and, for iPhone, an iPhone or simulator running iOS 18 or later. The Mac development build requires macOS 15 or later.

```sh
git clone https://github.com/mariner-hq/mariner-apple-clients.git
cd mariner-apple-clients
open Mariner.xcodeproj
```

Select the **Mariner** scheme, choose your destination and press **⌘R**. For a physical device, [set your local signing team](docs/testing.md#local-device-signing) first.

For the **MarinerMac** development build, select the MarinerMac scheme and **My Mac**, then press **⌘R**. It signs ad hoc for local use. From the command line:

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
