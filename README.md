<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/logo.svg">
    <img src=".github/assets/logo-light.svg" width="96" alt="Port Light, the Mariner lighthouse">
  </picture>
</p>
<h1 align="center">Mariner for Apple</h1>

<p align="center"><strong>Your library, wherever you are.</strong></p>

Native Mariner applications for Apple platforms, built with Swift and SwiftUI.

Connect to your own Mariner server, browse your collection, pick up where you left off and take something with you when you're heading offline.

[Server](https://github.com/mariner-hq/mariner) · [Documentation](https://github.com/mariner-hq/mariner-docs) · [iPhone guide](https://github.com/mariner-hq/mariner-docs/blob/main/docs/guide/iphone.md)

## Availability

| Platform | Status |
|---|---|
| iPhone | v1 release candidate |
| Mac | Planned |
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

<a name="run-mariner"></a>

## Run from source

You'll need a Mac with Xcode 27 or later and an iPhone or simulator running iOS 18 or later.

```sh
git clone https://github.com/mariner-hq/mariner-apple-clients.git
cd mariner-apple-clients
open Mariner.xcodeproj
```

Select the **Mariner** scheme, choose your destination and press **⌘R**. For a physical device, configure your signing team first.

Sign in using your Mariner server address and account credentials.

## Development

The applications share a common Swift foundation for networking, authentication and the Mariner API, with native interfaces for each platform.

[Architecture](docs/architecture.md) · [Testing](docs/testing.md) · [Decisions](.agents/decisions/README.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Available under your choice of the [MIT](LICENSE-MIT) or [Apache 2.0](LICENSE-APACHE) license. [Credits](NOTICE)

---

*For the train ride home, the weekend away, and the movie nights that happen across time zones.*

[Behind the lighthouse](https://github.com/mariner-hq#behind-the-lighthouse)
