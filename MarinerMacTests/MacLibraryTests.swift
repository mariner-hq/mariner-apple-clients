import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Sidebar policy and navigation state

@Suite("Mac library sidebar policy")
struct MacLibraryNavigationPolicyTests {
    @Test("full, simple and kid navigation sets expose the expected destinations")
    func destinationSets() {
        #expect(
            MacLibraryNavigationPolicy.primaryDestinations(for: .full)
                == [
                    .home, .libraries, .movies, .tv, .favorites, .collections, .downloads,
                    .genres, .people, .activity, .parties,
                ]
        )
        #expect(
            MacLibraryNavigationPolicy.primaryDestinations(for: .simple)
                == [.home, .libraries, .favorites]
        )
        #expect(
            MacLibraryNavigationPolicy.primaryDestinations(for: .kid)
                == [.home, .libraries, .favorites]
        )
        #expect(
            MacLibraryNavigationPolicy.primaryDestinations(
                for: .simple,
                hasLocalDownloads: true
            ) == [.home, .libraries, .favorites, .downloads]
        )
        #expect(
            MacLibraryNavigationPolicy.primaryDestinations(
                for: .kid,
                hasLocalDownloads: true
            ) == [.home, .libraries, .favorites, .downloads]
        )
        #expect(
            MacLibraryNavigationPolicy.allowedDestinations(for: .full)
                == [
                    .home, .libraries, .movies, .tv, .favorites, .collections, .downloads,
                    .genres, .people, .activity, .parties, .account,
                ]
        )
        #expect(
            MacLibraryNavigationPolicy.allowedDestinations(for: .kid)
                == [.home, .libraries, .favorites, .account]
        )
        #expect(
            MacLibraryNavigationPolicy.allowedDestinations(
                for: .kid,
                hasLocalDownloads: true
            ) == [.home, .libraries, .favorites, .downloads, .account]
        )
    }

    @Test("destination titles and symbols resolve in all six locales")
    func localizedTitles() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let expected: [MacLibraryDestination: String] = [
                .home: strings.tabs.home,
                .libraries: strings.libraries.title,
                .movies: strings.libraryTypes.movie,
                .tv: strings.libraryTypes.tv,
                .favorites: strings.favorites.title,
                .downloads: strings.downloads.title,
                .collections: strings.collections.title,
                .genres: strings.more.genres,
                .people: strings.more.people,
                .activity: strings.more.activity,
                .parties: strings.party.title,
                .account: strings.tabs.account,
            ]
            for destination in MacLibraryDestination.allCases {
                let title = MacLibraryNavigationPolicy.title(destination, in: strings)
                #expect(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale.rawValue)")
                #expect(title == expected[destination], "\(locale.rawValue) \(destination.rawValue)")
                #expect(!MacLibraryNavigationPolicy.symbol(destination).isEmpty)
            }
        }
    }

    @Test("navigation state keeps per-destination paths and falls back when hidden")
    func navigationState() {
        var state = MacLibraryNavigationState()
        #expect(state.selection == .home)
        #expect(state.path.isEmpty)
        #expect(state.topTarget == nil)

        state.open(.item("film-1"))
        state.open(.show("show-1"))
        #expect(state.path == [.item("film-1"), .show("show-1")])
        #expect(state.topTarget == .show("show-1"))

        state.select(.libraries)
        #expect(state.path.isEmpty)
        state.open(.library("films"))
        #expect(state.path(for: .home) == [.item("film-1"), .show("show-1")])
        #expect(state.path(for: .libraries) == [.library("films")])

        state.replaceTop(with: .library("shows"))
        #expect(state.path == [.library("shows")])
        #expect(state.path(for: .libraries) == [.library("shows")])

        state.setPath([])
        #expect(state.path.isEmpty)
        #expect(state.topTarget == nil)

        state.select(.movies)
        state.open(.item("film-2"))
        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .full))
        #expect(state.selection == .movies)
        #expect(state.path == [.item("film-2")])

        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .kid))
        #expect(state.selection == .home)
        #expect(state.path(for: .movies) == [.item("film-2")])
        #expect(state.path == [.item("film-1"), .show("show-1")])

        state.select(.account)
        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .kid))
        #expect(state.selection == .account)

        state.select(.downloads)
        #expect(state.path.isEmpty)
        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .kid))
        #expect(state.selection == .home)

        state.select(.downloads)
        state.normalize(
            for: MacLibraryNavigationPolicy.allowedDestinations(
                for: .kid,
                hasLocalDownloads: true
            )
        )
        #expect(state.selection == .downloads)
        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .full))
        #expect(state.selection == .downloads)

        state.select(.parties)
        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .kid))
        #expect(state.selection == .home)
        state.select(.parties)
        state.normalize(for: MacLibraryNavigationPolicy.allowedDestinations(for: .full))
        #expect(state.selection == .parties)
    }

    @Test("root selection clears only its own path and party lobby policy matches sidebar navigation")
    func rootSelectionAndPartyLobbyPolicy() {
        #expect(!MacLibraryNavigationPolicy.closesPartyLobby(selecting: .parties))
        for destination in MacLibraryDestination.allCases where destination != .parties {
            #expect(MacLibraryNavigationPolicy.closesPartyLobby(selecting: destination))
        }
        #expect(MacLibraryNavigationPolicy.allowsLiveParty(for: .full))
        #expect(!MacLibraryNavigationPolicy.allowsLiveParty(for: .simple))
        #expect(!MacLibraryNavigationPolicy.allowsLiveParty(for: .kid))

        var state = MacLibraryNavigationState()
        state.select(.parties)
        state.open(.item("stale-room-detail"))
        state.select(.home)
        state.open(.item("home-film"))
        state.selectRoot(.parties)
        #expect(state.selection == .parties)
        #expect(state.path.isEmpty)
        #expect(state.path(for: .home) == [.item("home-film")])

        state.selectRoot(.home)
        #expect(state.selection == .home)
        #expect(state.path(for: .home).isEmpty)
        #expect(state.path(for: .parties).isEmpty)
    }

    @Test("refresh revisions advance only the active surface and stay stable across path changes")
    func refreshRevisions() {
        var revisions = MacLibraryRefreshRevisions()
        #expect(revisions.root == 0)
        #expect(revisions.detail == 0)

        revisions.refresh(pathIsEmpty: true)
        #expect(revisions.root == 1)
        #expect(revisions.detail == 0)

        revisions.refresh(pathIsEmpty: false)
        #expect(revisions.root == 1)
        #expect(revisions.detail == 1)

        revisions.refresh(pathIsEmpty: true)
        #expect(revisions.root == 2)
        #expect(revisions.detail == 1)
    }

    @Test("media targets convert from entries, items, shows and libraries")
    func targetConversion() throws {
        let item = MediaItem(id: "m1", libraryId: "films", title: "Arrival")
        let show = Show(id: "s1", libraryId: "shows", title: "Harbor Lights")
        let library = MediaLibrary(id: "films", name: "Films", type: "movie")
        let seasonEntry = LibraryEntryDecoder.decode(#"{"kind":"tv","show":{"id":"s1","library_id":"shows","title":"Harbor Lights"},"seasons":[]}"#)
        let directMovie = LibraryEntryDecoder.decode(#"{"kind":"movie","item":{"id":"m1","library_id":"films","title":"Arrival","favorited":false}}"#)
        let directMusic = LibraryEntryDecoder.decode(#"{"kind":"music","item":{"id":"mu1","library_id":"music","title":"Blue","favorited":false}}"#)

        let genre = Genre(id: "g1", name: "Science Fiction", itemCount: 2, key: "science_fiction")
        let person = Person(id: "p1", name: "Ada Actor", creditCount: 3)
        #expect(MacMediaTarget(item: item) == .item("m1"))
        #expect(MacMediaTarget(show: show) == .show("s1"))
        #expect(MacMediaTarget(library: library) == .library("films"))
        #expect(MacMediaTarget(genre: genre, name: "Science Fiction") == .genre(id: "g1", name: "Science Fiction"))
        #expect(MacMediaTarget(person: person) == .person(id: "p1", name: "Ada Actor"))
        #expect(MacMediaTarget(entry: directMovie) == .item("m1"))
        #expect(MacMediaTarget(entry: directMusic) == .item("mu1"))
        #expect(MacMediaTarget(entry: seasonEntry) == .show("s1"))
        #expect(
            Set([
                MacMediaTarget.item("m1"),
                .item("m1"),
                .show("s1"),
                .library("films"),
                .genre(id: "g1", name: "Drama"),
                .person(id: "p1", name: "Ada"),
            ]).count == 5
        )
    }
}

private enum LibraryEntryDecoder {
    static func decode(_ json: String) -> LibraryEntry {
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(LibraryEntry.self, from: Data(json.utf8))
        } catch {
            Issue.record("Unexpected decode failure: \(error)")
            return .movie(MediaItem(id: "fallback", libraryId: "fallback"))
        }
    }
}

// MARK: - Layout and presentation rules

@Suite("Mac library layout and presentation")
struct MacLibraryLayoutAndPresentationTests {
    @Test("sidebar width role is resizable between 180 and 320 with 220 ideal")
    func sidebarWidths() {
        #expect(MacLibraryLayout.sidebarMinimumWidth == 180)
        #expect(MacLibraryLayout.sidebarIdealWidth == 220)
        #expect(MacLibraryLayout.sidebarMaximumWidth == 320)
        #expect(
            MacLibraryLayout.sidebarMinimumWidth
                < MacLibraryLayout.sidebarIdealWidth
                && MacLibraryLayout.sidebarIdealWidth < MacLibraryLayout.sidebarMaximumWidth
        )
    }

    @Test("sidebar resize respects RTL pointer direction, clamp and collapse threshold")
    func sidebarResizePolicy() {
        #expect(MacLibraryLayout.sidebarDividerWidth == 9)
        #expect(MacLibraryLayout.sidebarResizeStep == 20)
        #expect(MacLibraryLayout.clampedSidebarWidth(100) == 180)
        #expect(MacLibraryLayout.clampedSidebarWidth(500) == 320)
        #expect(MacLibraryLayout.clampedSidebarWidth(.nan) == 220)
        #expect(
            MacLibraryLayout.sidebarWidth(
                startingAt: 220,
                dragTranslation: 40,
                layoutDirection: .leftToRight
            ) == 260
        )
        #expect(
            MacLibraryLayout.sidebarWidth(
                startingAt: 220,
                dragTranslation: 40,
                layoutDirection: .rightToLeft
            ) == 180
        )
        #expect(
            MacLibraryLayout.sidebarWidth(
                startingAt: 220,
                dragTranslation: -100,
                layoutDirection: .rightToLeft
            ) == 320
        )
        #expect(
            MacLibraryLayout.sidebarWidth(
                startingAt: 220,
                dragTranslation: -100,
                layoutDirection: .leftToRight
            ) == 180
        )
        #expect(
            MacLibraryLayout.shouldCollapseSidebar(
                startingAt: 220,
                dragTranslation: -130,
                layoutDirection: .leftToRight
            )
        )
        #expect(
            !MacLibraryLayout.shouldCollapseSidebar(
                startingAt: 220,
                dragTranslation: -100,
                layoutDirection: .leftToRight
            )
        )
        #expect(
            MacLibraryLayout.shouldCollapseSidebar(
                startingAt: 220,
                dragTranslation: 130,
                layoutDirection: .rightToLeft
            )
        )
        #expect(MacLibraryLayout.adjustedSidebarWidth(220, delta: 20) == 240)
        #expect(MacLibraryLayout.adjustedSidebarWidth(320, delta: 20) == 320)
        #expect(MacLibraryLayout.adjustedSidebarWidth(180, delta: -20) == 180)
    }

    @Test("sidebar chrome copy resolves from the generated catalog in every shipped locale")
    func sidebarCopy() {
        let expected: [AppLocale: (hide: String, show: String, width: String)] = [
            .en: ("Hide Sidebar", "Show Sidebar", "Sidebar width"),
            .fr: (
                "Masquer la barre latérale",
                "Afficher la barre latérale",
                "Largeur de la barre latérale"
            ),
            .de: (
                "Seitenleiste ausblenden",
                "Seitenleiste einblenden",
                "Breite der Seitenleiste"
            ),
            .ar: (
                "إخفاء الشريط الجانبي",
                "إظهار الشريط الجانبي",
                "عرض الشريط الجانبي"
            ),
            .es: (
                "Ocultar barra lateral",
                "Mostrar barra lateral",
                "Ancho de la barra lateral"
            ),
            .pt: (
                "Ocultar Barra Lateral",
                "Mostrar Barra Lateral",
                "Largura da barra lateral"
            ),
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let hide = strings.tabs.hideSidebar
            let show = strings.tabs.showSidebar
            let divider = strings.tabs.sidebarWidth
            #expect(!hide.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!show.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!divider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(hide != show)
            #expect(hide == expected[locale]?.hide, "\(locale.rawValue) hide")
            #expect(show == expected[locale]?.show, "\(locale.rawValue) show")
            #expect(divider == expected[locale]?.width, "\(locale.rawValue) divider")
        }
    }

    @Test("poster grid columns adapt to text size and theme card role")
    func posterColumns() {
        let standard = MarinerThemeLayout.marinerDark
        #expect(MacLibraryLayout.posterMinimumWidth(layout: standard, typeSize: .large) == 100)
        #expect(MacLibraryLayout.posterMinimumWidth(layout: standard, typeSize: .xLarge) == 144)
        #expect(MacLibraryLayout.posterMinimumWidth(layout: standard, typeSize: .accessibility2) == nil)

        let landscape = MarinerThemeLayout(cards: .landscape)
        #expect(
            MacLibraryLayout.posterMinimumWidth(layout: landscape, typeSize: .large)
                == landscape.cards.gridMinimumWidth
        )
        let spacious = MarinerThemeLayout(density: .spacious)
        #expect(
            MacLibraryLayout.posterMinimumWidth(layout: spacious, typeSize: .large)
                == spacious.cards.gridMinimumWidth
        )
        #expect(MacLibraryLayout.posterColumns(layout: standard, typeSize: .large).count == 1)
        #expect(MacLibraryLayout.posterColumns(layout: standard, typeSize: .accessibility5).count == 1)
        #expect(MacLibraryLayout.libraryColumns(typeSize: .large, density: .comfortable).count == 1)
    }

    @Test("library covers prefer recent backdrops and fall back to posters")
    func coverArtwork() throws {
        let library = MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)
        let other = MediaLibrary(id: "shows", name: "Shows", type: "tv", itemCount: 1)
        let entries = [
            LibraryEntryDecoder.decode(#"{"kind":"movie","item":{"id":"m1","library_id":"films","title":"One","poster_url":"/p1.jpg","favorited":false}}"#),
            LibraryEntryDecoder.decode(#"{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Two","poster_url":"/p2.jpg","backdrop_url":"","favorited":false}}"#),
        ]
        let feedWithBackdrop = HomeResponse(
            libraries: [library, other],
            recentlyAdded: [HomeLibraryRow(library: library, recentlyAdded: entries)]
        )
        #expect(MacLibraryCoverArtwork.path(for: library, in: feedWithBackdrop) == "/p1.jpg")

        let noBackdropEntries = [
            entries[1],
            LibraryEntryDecoder.decode(#"{"kind":"movie","item":{"id":"m3","library_id":"films","title":"Three","backdrop_url":"  /b3.jpg  ","poster_url":"/p3.jpg","favorited":false}}"#),
        ]
        let feedWithBackdropLater = HomeResponse(
            libraries: [library],
            recentlyAdded: [HomeLibraryRow(library: library, recentlyAdded: noBackdropEntries)]
        )
        #expect(MacLibraryCoverArtwork.path(for: library, in: feedWithBackdropLater) == "/b3.jpg")

        let postersOnlyEntries = [
            entries[1],
            LibraryEntryDecoder.decode(#"{"kind":"movie","item":{"id":"m4","library_id":"films","title":"Four","poster_url":"/p4.jpg","favorited":false}}"#),
        ]
        let feedWithPoster = HomeResponse(
            libraries: [library],
            recentlyAdded: [HomeLibraryRow(library: library, recentlyAdded: postersOnlyEntries)]
        )
        #expect(MacLibraryCoverArtwork.path(for: library, in: feedWithPoster) == "/p2.jpg")
        #expect(MacLibraryCoverArtwork.path(for: other, in: feedWithPoster) == nil)
        #expect(MacLibraryCoverArtwork.path(for: library, in: HomeResponse()) == nil)
    }

    @Test("list presentation keeps populated rows across refresh errors")
    func listPresentation() {
        #expect(
            MacLibraryListPresentation(
                hasItems: false,
                hasLoaded: false,
                isLoading: true,
                errorMessage: nil
            ) == .loading
        )
        #expect(
            MacLibraryListPresentation(
                hasItems: false,
                hasLoaded: false,
                isLoading: false,
                errorMessage: "Offline"
            ) == .failed("Offline")
        )
        #expect(
            MacLibraryListPresentation(
                hasItems: false,
                hasLoaded: true,
                isLoading: false,
                errorMessage: nil
            ) == .empty
        )
        #expect(
            MacLibraryListPresentation(
                hasItems: true,
                hasLoaded: true,
                isLoading: false,
                errorMessage: "Refresh failed"
            ) == .populated
        )
        #expect(!MacLibraryListPresentation.populated.isStandaloneState)
        #expect(MacLibraryListPresentation.empty.isStandaloneState)
        #expect(MacLibraryListPresentation.failed("x").isStandaloneState)
        #expect(MacLibraryListPresentation.loading.isStandaloneState)
    }

    @Test("sort presets localize every option in all six locales")
    func sortPresets() {
        let options = MacLibrarySortPresets.options
        #expect(!options.isEmpty)
        #expect(Set(options).count == options.count)
        for option in options {
            #expect(BrowseSort.allCases.contains(option))
        }
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for option in options {
                let title = MacLibrarySortPresets.title(for: option, in: strings)
                #expect(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale.rawValue)")
            }
            #expect(MacLibrarySortPresets.title(for: .titleAsc, in: strings) == strings.browse.titleAsc)
            #expect(MacLibrarySortPresets.title(for: .addedDesc, in: strings) == strings.browse.recentlyAdded)
        }
        let fallback = MacLibrarySortPresets.title(for: .runtimeDesc, in: .english)
        #expect(fallback.contains(BrowseSortField.runtime.label(in: .english)))
        #expect(fallback.contains(BrowseSortDirection.desc.label(in: .english)))
    }
}

// MARK: - Browse surfaces

@Suite("Mac browse surfaces")
struct MacBrowseSurfaceTests {
    @Test("Movies and TV sections pin the all scope and kind filter")
    func sections() {
        let movie = MacBrowseSurface.section(.movie)
        #expect(movie.scope == .all)
        #expect(movie.section == .movie)
        #expect(movie.initialSort == .addedDesc)
        #expect(movie.countStyle == .items)
        #expect(movie.title(in: .english) == AppStrings.english.libraryTypes.movie)
        #expect(
            movie.baseFilter == .clause(field: "kind", op: "in", value: .textList(["movie"]))
        )

        let tv = MacBrowseSurface.section(.tv)
        #expect(tv.scope == .all)
        #expect(tv.section == .tv)
        #expect(tv.countStyle == .shows)
        #expect(tv.title(in: .english) == AppStrings.english.libraryTypes.tv)
        #expect(tv.baseFilter == .clause(field: "kind", op: "in", value: .textList(["tv"])))
    }

    @Test("library surfaces keep the library scope and default sort by type")
    func libraries() {
        let filmLibrary = MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)
        let tvLibrary = MediaLibrary(id: "shows", name: "Shows", type: "tv", itemCount: 3)
        let musicLibrary = MediaLibrary(id: "music", name: "Music", type: "music", itemCount: 4)
        let archiveLibrary = MediaLibrary(id: "archive", name: "Archive", type: "other", itemCount: 1)

        let film = MacBrowseSurface.library(filmLibrary)
        #expect(film.scope == .library(id: "films"))
        #expect(film.section == nil)
        #expect(film.baseFilter == nil)
        #expect(film.initialSort == .addedDesc)
        #expect(film.countStyle == .items)
        #expect(film.title(in: .english) == "Films")

        let tv = MacBrowseSurface.library(tvLibrary)
        #expect(tv.scope == .library(id: "shows"))
        #expect(tv.initialSort == .addedDesc)
        #expect(tv.countStyle == .shows)

        let music = MacBrowseSurface.library(musicLibrary)
        #expect(music.scope == .library(id: "music"))
        #expect(music.initialSort == .addedDesc)
        #expect(music.countStyle == .items)

        let archive = MacBrowseSurface.library(archiveLibrary)
        #expect(archive.scope == .library(id: "archive"))
        #expect(archive.initialSort == .titleAsc)
        #expect(archive.countStyle == .items)
    }
}

// MARK: - Formatting and poster data

@Suite("Mac media formatting and poster data")
struct MacMediaFormattingTests {
    @Test("metadata lines use direction isolates only for right-to-left text")
    func metadataLine() {
        let ltr = Locale(identifier: "en")
        #expect(MacMediaFormatting.metadataLine(["2024", "PG-13", "1h 42m"], locale: ltr) == "2024 · PG-13 · 1h 42m")
        #expect(MacMediaFormatting.metadataLine([], locale: ltr) == "")
        #expect(MacMediaFormatting.metadataLine(["2024"], locale: ltr) == "2024")

        let rtl = Locale(identifier: "ar")
        let single = MacMediaFormatting.metadataLine(["2024"], locale: rtl)
        #expect(single == "2024")
        let combined = MacMediaFormatting.metadataLine(["2024", "PG-13"], locale: rtl)
        #expect(combined.hasPrefix("\u{200F}"))
        #expect(combined.contains("\u{2068}2024\u{2069} · \u{2068}PG-13\u{2069}"))
    }

    @Test("poster data derives localized titles, subtitles and progress from models")
    func posterData() {
        let movie = MediaItem(
            id: "m1",
            libraryId: "films",
            title: "Arrival",
            year: 2016,
            posterUrl: "/p1.jpg",
            positionSeconds: 600,
            durationSeconds: 1200
        )
        let music = MediaItem(id: "mu1", libraryId: "music", title: "Blue", posterUrl: "/m.jpg")
        let movieEntry = LibraryEntry.movie(movie)
        let movieData = movieEntry.macPosterData(in: .english, locale: Locale(identifier: "en"))
        #expect(movieData.id == "m1")
        #expect(movieData.title == "Arrival")
        #expect(movieData.subtitle == "2016")
        #expect(movieData.artPath == "/p1.jpg")
        #expect(abs(Double(movieData.aspect) - 2.0 / 3.0) < 0.000_001)
        #expect(movieData.progress == 0.5)
        #expect(movieData.accessibilityLabel == "Arrival, 2016")

        let musicData = LibraryEntry.music(music).macPosterData(in: .english, locale: Locale(identifier: "en"))
        #expect(musicData.subtitle == AppStrings.english.common.music)
        #expect(musicData.aspect == 1)
        #expect(musicData.progress == nil)
        #expect(musicData.accessibilityLabel == "Blue, \(AppStrings.english.common.music)")

        let tvEntry = LibraryEntryDecoder.decode(#"{"kind":"tv","show":{"id":"s1","library_id":"shows","title":"Harbor Lights","year":2020},"seasons":[],"episode_count":12}"#)
        let tvData = tvEntry.macPosterData(in: .english, locale: Locale(identifier: "en"))
        #expect(tvData.id == "s1")
        #expect(tvData.title == "Harbor Lights")
        #expect(tvData.subtitle == "TV · 2020 · 12 episodes")
        #expect(abs(Double(tvData.aspect) - 2.0 / 3.0) < 0.000_001)

        let itemData = movie.macPosterData(locale: Locale(identifier: "en"))
        #expect(itemData.id == "m1")
        #expect(itemData.subtitle == "2016")
        #expect(itemData.progress == 0.5)
    }
}

// MARK: - Home feed ownership and store requests

@Suite("Mac shell Home feed ownership", .timeLimit(.minutes(1)))
@MainActor
struct MacLibraryHomeFeedTests {
    private func baseURL() throws -> URL {
        try #require(URL(string: "http://mariner.test:7797"))
    }

    private func testUser(kind: String = "standard") -> User {
        User(
            id: "u1",
            username: "ada",
            displayName: "Ada",
            isAdmin: false,
            profile: UserProfile(id: "p1", displayName: "Ada", kind: kind)
        )
    }

    @Test("Home loads once, refreshes on revision changes and explicit refresh")
    func loadOnceAndRevisionRefresh() async throws {
        let log = MacLibraryTestLog()
        let stub = MacLibraryTestStubSession { request in
            log.append(request)
            return .init(json: macLibraryTestHomeJSON(favoriteId: "one"))
        }
        defer { await stub.invalidate() }
        let baseURL = try baseURL()
        let persistence = InMemorySessionPersistence(initial: PersistedSession(
            serverURL: baseURL,
            token: "token-1",
            deviceToken: nil,
            user: testUser()
        ))
        let sessionStore = MacSyntheticSessionFactory.makeStore(
            persistence: persistence,
            session: stub.session
        )
        let session = try #require(sessionStore.currentSession)
        let home = HomeStore()

        await MacLibraryHomeFeed.load(
            home: home,
            sessionStore: sessionStore,
            client: session.client,
            metadataRevision: 0
        )
        #expect(log.requests.count == 1)
        #expect(log.requests.first?.url?.path == "/api/v1/home")
        #expect(log.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        guard case let .loaded(first) = home.state else {
            Issue.record("Expected a loaded Home feed")
            return
        }
        #expect(first.favorites.first?.id == "one")

        await MacLibraryHomeFeed.load(
            home: home,
            sessionStore: sessionStore,
            client: session.client,
            metadataRevision: 0
        )
        #expect(log.requests.count == 1)
        #expect(home.feedRevision == 1)

        await MacLibraryHomeFeed.load(
            home: home,
            sessionStore: sessionStore,
            client: session.client,
            metadataRevision: 1
        )
        #expect(log.requests.count == 2)
        #expect(home.feedRevision == 2)

        await MacLibraryHomeFeed.load(
            home: home,
            sessionStore: sessionStore,
            client: session.client,
            metadataRevision: 1
        )
        #expect(log.requests.count == 2)

        await MacLibraryHomeFeed.refresh(
            home: home,
            sessionStore: sessionStore,
            client: session.client
        )
        #expect(log.requests.count == 3)
        #expect(home.feedRevision == 3)
    }

    @Test("retired clients can no longer load or refresh the shell Home feed")
    func staleSessionFence() async throws {
        let log = MacLibraryTestLog()
        let stub = MacLibraryTestStubSession { request in
            log.append(request)
            return .init(json: macLibraryTestHomeJSON(favoriteId: "one"))
        }
        defer { await stub.invalidate() }
        let baseURL = try baseURL()
        let persistence = InMemorySessionPersistence(initial: PersistedSession(
            serverURL: baseURL,
            token: "token-1",
            deviceToken: nil,
            user: testUser()
        ))
        let sessionStore = MacSyntheticSessionFactory.makeStore(
            persistence: persistence,
            session: stub.session
        )
        let session = try #require(sessionStore.currentSession)
        let home = HomeStore()

        sessionStore.signOut()
        #expect(!sessionStore.isCurrent(session.client))

        await MacLibraryHomeFeed.load(
            home: home,
            sessionStore: sessionStore,
            client: session.client,
            metadataRevision: 0
        )
        await MacLibraryHomeFeed.refresh(
            home: home,
            sessionStore: sessionStore,
            client: session.client
        )
        let homeRequests = log.requests.filter { $0.url?.path == "/api/v1/home" }
        #expect(homeRequests.isEmpty)
        #expect(home.feedRevision == 0)
    }

    @Test("browse surfaces send their pinned scope, kind filter and sort")
    func browseRequests() async throws {
        let log = MacLibraryTestLog()
        let stub = MacLibraryTestStubSession { request in
            log.append(request)
            return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"Arrival","favorited":false}}],"total":1,"offset":0,"limit":40,"next_cursor":null}"#)
        }
        defer { await stub.invalidate() }
        let mariner = MarinerClient(baseURL: try baseURL(), token: "token", session: stub.session)

        let movieStore = MacBrowseSurface.section(.movie).makeStore()
        await movieStore.load(client: mariner)
        #expect(movieStore.items.map(\.id) == ["m1"])
        let movieRequest = try #require(log.requests.first)
        #expect(movieRequest.httpMethod == "POST")
        #expect(movieRequest.url?.path == "/api/v1/browse")
        let movieBody = try #require(
            JSONSerialization.jsonObject(with: macLibraryTestRequestBody(movieRequest)) as? [String: Any]
        )
        let movieScope = try #require(movieBody["scope"] as? [String: Any])
        #expect(movieScope["kind"] as? String == "all")
        #expect(movieScope["id"] == nil)
        #expect(movieBody["sorts"] as? [String] == ["added_desc"])
        let movieFilter = try #require(movieBody["filter"] as? [String: Any])
        #expect(movieFilter["field"] as? String == "kind")
        #expect(movieFilter["operator"] as? String == "in")
        let movieValue = try #require(movieFilter["value"] as? [String: Any])
        #expect(movieValue["type"] as? String == "text_list")
        #expect(movieValue["value"] as? [String] == ["movie"])

        let tvStore = MacBrowseSurface.section(.tv).makeStore()
        await tvStore.load(client: mariner)
        let tvRequest = try #require(log.requests.last)
        let tvBody = try #require(
            JSONSerialization.jsonObject(with: macLibraryTestRequestBody(tvRequest)) as? [String: Any]
        )
        let tvFilter = try #require(tvBody["filter"] as? [String: Any])
        let tvValue = try #require(tvFilter["value"] as? [String: Any])
        #expect(tvValue["value"] as? [String] == ["tv"])

        let tvLibrary = MediaLibrary(id: "shows", name: "Shows", type: "tv", itemCount: 1)
        let libraryStore = MacBrowseSurface.library(tvLibrary).makeStore()
        await libraryStore.load(client: mariner)
        let libraryRequest = try #require(log.requests.last)
        let libraryBody = try #require(
            JSONSerialization.jsonObject(with: macLibraryTestRequestBody(libraryRequest)) as? [String: Any]
        )
        let libraryScope = try #require(libraryBody["scope"] as? [String: Any])
        #expect(libraryScope["kind"] as? String == "library")
        #expect(libraryScope["id"] as? String == "shows")
        #expect(libraryBody["filter"] == nil)
        #expect(libraryBody["sorts"] as? [String] == ["added_desc"])
    }
}

// MARK: - Rendering smoke

@Suite("Mac library rendering smoke")
@MainActor
struct MacLibraryRenderingTests {
    @Test("poster card renders in left-to-right, right-to-left and accessibility sizes")
    func posterCardRendering() throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let data = MacLibraryPosterData(
            id: "m1",
            title: "Arrival",
            subtitle: "2016",
            artPath: nil,
            aspect: 2.0 / 3.0,
            progress: 0.4
        )

        func render(locale: AppLocale, size: DynamicTypeSize) throws -> CGImage {
            let view = MacLibraryPosterCard(data: data, client: client)
                .environment(\.locale, Locale(identifier: locale.rawValue))
                .environment(
                    \.layoutDirection,
                    locale.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(\.dynamicTypeSize, size)
                .marinerThemeContext(.marinerDark)
                .frame(width: 180)
                .background(MarinerPalette.background)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }

        let standard = try render(locale: .en, size: .large)
        let rtl = try render(locale: .ar, size: .large)
        let accessible = try render(locale: .en, size: .accessibility3)

        #expect(standard.width == 180)
        #expect(rtl.width == 180)
        #expect(accessible.width == 180)
        #expect(standard.height > 200)
        #expect(accessible.height >= standard.height)
        #expect(rtl.height == standard.height)
    }

    @Test("poster cards use poster renditions at standard sizes and card at large or landscape sizes")
    func posterCardArtworkRenditions() async throws {
        let imageData = try macLibraryTestPosterData()
        let stub = MacPartyStubSession { request in
            if request.url?.path.hasPrefix("/api/v1/items/") == true {
                return .init(headers: ["Content-Type": "image/png"], body: imageData)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (_, session) = try macPartyMakeSession(stub: stub)
        let cases: [(name: String, size: DynamicTypeSize, layout: MarinerThemeLayout, expected: MacArtworkRendition)] = [
            ("standard", .large, MarinerThemeLayout(), .poster),
            ("accessibility", .accessibility3, MarinerThemeLayout(), .card),
            ("landscape", .large, MarinerThemeLayout(cards: .landscape), .card),
        ]
        for testCase in cases {
            let probe = MacLibraryArtworkProbe()
            let loader = MacArtworkLoader(
                namespace: session.client.cacheNamespace,
                decoder: MacLibraryProbeDecoder(
                    probe: probe,
                    inner: MacArtworkDecoder(
                        maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels
                    )
                ),
                waitForRetry: { _ in }
            )
            let data = MacLibraryPosterData(
                id: "poster-\(testCase.name)",
                title: "Arrival",
                subtitle: "2016",
                artPath: "/api/v1/items/poster-\(testCase.name)/images/poster",
                aspect: 2.0 / 3.0,
                progress: nil
            )
            let root = MacLibraryPosterCard(data: data, client: session.client)
                .environment(\.macArtworkLoader, loader)
                .environment(\.dynamicTypeSize, testCase.size)
                .environment(\.marinerLayout, testCase.layout)
                .marinerThemeContext(.marinerDark)
                .frame(width: 180)
                .background(MarinerPalette.background)
                .frame(width: 240, height: 520)
            let host = MacPartyHost(root: root, size: CGSize(width: 240, height: 520))
            defer { host.tearDown() }
            try await macPartyWait("\(testCase.name) poster artwork decoded", timeout: .seconds(6)) {
                probe.decodeCount >= 1
            }
            try await host.settle()
            try await macPartyWait("\(testCase.name) poster artwork settled", timeout: .seconds(3)) {
                loader.activeLoadCount == 0 && loader.queuedLoadCount == 0
            }
            #expect(probe.decodedRenditions == [testCase.expected])
            #expect(probe.maximumDecodedDimension == testCase.expected.maxPixel)
        }
    }

    @Test("empty state renders with Port Light and an action")
    func messageViewRendering() throws {
        let view = MacLibraryMessageView(
            title: AppStrings.english.libraries.noLibrariesTitle,
            message: AppStrings.english.libraries.noLibrariesMessage,
            actionTitle: AppStrings.english.common.tryAgain,
            action: {}
        )
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
        let renderer = ImageRenderer(content: view.frame(width: 420))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 420)
        #expect(image.height > 120)
    }

    @Test("fit artwork shows the full centered wide image while fill keeps cover cropping")
    func artworkFitVisibility() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let loader = MacArtworkLoader(namespace: client.cacheNamespace, waitForRetry: { _ in })
        let path = "/fit/wide.png"
        let data = try macLibraryTestWideImageData()
        let key = MacArtworkKey(namespace: client.cacheNamespace, path: path, rendition: .card)
        _ = try #require(await loader.image(for: key) { data })
        let size = CGSize(width: 200, height: 200)

        func render(_ mode: MacArtworkContentMode) throws -> NSBitmapImageRep {
            let view = MacArtwork(client: client, path: path, contentMode: mode, loader: loader)
                .frame(width: size.width, height: size.height)
                .background(MarinerPalette.surfaceContainer)
                .marinerThemeContext(.marinerDark)
            return NSBitmapImageRep(cgImage: try macTestRenderImage(view))
        }

        let fit = try render(.fit)
        let fill = try render(.fill)
        #expect(fit.pixelsWide == 200)
        #expect(fit.pixelsHigh == 200)

        #expect(macLibraryIsRed(fit, x: 3, y: 100))
        #expect(macLibraryIsBlue(fit, x: 196, y: 100))
        #expect(macLibraryIsGreen(fit, x: 100, y: 100))
        #expect(!macLibraryIsGreen(fit, x: 100, y: 4))
        #expect(!macLibraryIsGreen(fit, x: 100, y: 195))

        let greenRows = (0..<fit.pixelsHigh).filter { macLibraryIsGreen(fit, x: 100, y: $0) }
        let first = try #require(greenRows.first)
        let last = try #require(greenRows.last)
        #expect(abs((last - first + 1) - 112) <= 2)
        #expect(abs(first - (fit.pixelsHigh - 1 - last)) <= 2)

        #expect(macLibraryIsGreen(fill, x: 3, y: 100))
        #expect(macLibraryIsGreen(fill, x: 196, y: 100))
        #expect(macLibraryIsGreen(fill, x: 100, y: 2))
        #expect(macLibraryIsGreen(fill, x: 100, y: 197))

        #expect(MacArtwork(client: client, path: "/poster.jpg").contentMode == .fill)
        #expect(MacArtwork(
            client: client,
            path: "/backdrop.jpg",
            contentMode: .fit
        ).contentMode == .fit)
        #expect(MacArtwork(
            client: client,
            path: "/backdrop.jpg",
            rendition: .backdrop,
            contentMode: .fit
        ).contentMode == .fit)
    }

    @Test("detail hero renders with localized summary in Arabic, English and accessibility sizes")
    func detailHeroRendering() throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))

        func render(locale: AppLocale, size: DynamicTypeSize, width: CGFloat) throws -> CGImage {
            let strings = AppStrings.forLocale(locale)
            let view = MacLibraryDetailHeroView(
                title: locale == .ar ? "الوصول" : "Arrival",
                eyebrow: locale == .ar ? "فيلم" : "Film",
                warningBadge: strings.detail.needsReviewBadge,
                metadata: ["2016", "PG-13", "1h 56m"],
                overview: "A linguist meets visitors and learns to listen across time.",
                backdropPath: nil,
                posterPath: nil,
                client: client,
                genres: [strings.genres.drama, strings.genres.scienceFiction],
                playbackMode: strings.player.directPlay
            ) {
                Text(strings.common.play)
            }
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: width)
            .background(MarinerPalette.background)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }

        let wideEnglish = try render(locale: .en, size: .large, width: 900)
        let wideArabic = try render(locale: .ar, size: .large, width: 900)
        let narrowEnglish = try render(locale: .en, size: .large, width: 460)
        let accessibleArabic = try render(locale: .ar, size: .accessibility3, width: 460)

        #expect(wideEnglish.width == 900)
        #expect(wideArabic.width == 900)
        #expect(narrowEnglish.width == 460)
        #expect(accessibleArabic.width == 460)
        #expect(wideEnglish.height > 300)
        #expect(wideArabic.height > 300)
        #expect(narrowEnglish.height > 300)
        #expect(accessibleArabic.height > narrowEnglish.height)
    }
}

private final class MacLibraryArtworkProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var decoded = 0
    private var renditions: Set<MacArtworkRendition> = []
    private var maximumDimension = 0

    func record(_ result: MacDecodedArtwork?, rendition: MacArtworkRendition) {
        lock.withLock {
            decoded += 1
            renditions.insert(rendition)
            if let result {
                maximumDimension = max(
                    maximumDimension,
                    max(result.image.width, result.image.height)
                )
            }
        }
    }

    var decodeCount: Int { lock.withLock { decoded } }
    var decodedRenditions: Set<MacArtworkRendition> { lock.withLock { renditions } }
    var maximumDecodedDimension: Int { lock.withLock { maximumDimension } }
}

private struct MacLibraryProbeDecoder: MacArtworkDecoding {
    let probe: MacLibraryArtworkProbe
    let inner: MacArtworkDecoder

    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork? {
        let result = await inner.decode(data, rendition: rendition)
        probe.record(result, rendition: rendition)
        return result
    }
}

private func macLibraryTestPosterData() throws -> Data {
    let width = 1200
    let height = 1800
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.09, green: 0.55, blue: 0.52, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 0.95, green: 0.82, blue: 0.35, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 120, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func macLibraryTestWideImageData() throws -> Data {
    let image = macLibraryTestWideImage()
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func macLibraryTestWideImage() -> CGImage {
    let width = 160
    let height = 90
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1))
    context.fill(bounds)
    context.setFillColor(CGColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 16, height: height))
    context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.95, alpha: 1))
    context.fill(CGRect(x: width - 16, y: 0, width: 16, height: height))
    return context.makeImage()!
}

private func macLibraryPixel(_ rep: NSBitmapImageRep, x: Int, y: Int) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
        return (0, 0, 0)
    }
    return (color.redComponent, color.greenComponent, color.blueComponent)
}

private func macLibraryIsRed(_ rep: NSBitmapImageRep, x: Int, y: Int) -> Bool {
    let pixel = macLibraryPixel(rep, x: x, y: y)
    return pixel.red > 0.7 && pixel.green < 0.35 && pixel.blue < 0.35
}

private func macLibraryIsGreen(_ rep: NSBitmapImageRep, x: Int, y: Int) -> Bool {
    let pixel = macLibraryPixel(rep, x: x, y: y)
    return pixel.green > 0.6 && pixel.red < 0.4 && pixel.blue < 0.4
}

private func macLibraryIsBlue(_ rep: NSBitmapImageRep, x: Int, y: Int) -> Bool {
    let pixel = macLibraryPixel(rep, x: x, y: y)
    return pixel.blue > 0.7 && pixel.red < 0.35 && pixel.green < 0.55
}

// MARK: - Test support

private func macLibraryTestHomeJSON(favoriteId: String) -> String {
    #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"\#(favoriteId)","library_id":"films","title":"Film","favorited":true}],"recently_added":[]}"#
}

private final class MacLibraryTestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }
}

private final class MacLibraryTestURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(status: Int = 200, json: String = "{}") {
            self.status = status
            headers = ["Content-Type": "application/json"]
            body = Data(json.utf8)
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func register(_ handler: @escaping Handler, for token: String) {
            lock.withLock { handlers[token] = handler }
        }

        func handler(for token: String?) -> Handler? {
            guard let token else { return nil }
            return lock.withLock { handlers[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { handlers[token] = nil }
        }
    }

    private static let registry = Registry()
    static let header = "X-Mac-Library-Test-Stub"

    fileprivate static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.registry.handler(
            for: request.value(forHTTPHeaderField: Self.header)
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            var handlerRequest = request
            handlerRequest.setValue(nil, forHTTPHeaderField: Self.header)
            let stub = try handler(handlerRequest)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: stub.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class MacLibraryTestStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    private static let defaultHandler: MacLibraryTestURLProtocol.Handler = { _ in
        .init(status: 500, json: #"{"code":"unexpected_request","message":"no stub handler installed"}"#)
    }

    init(handler: @escaping MacLibraryTestURLProtocol.Handler = MacLibraryTestStubSession.defaultHandler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacLibraryTestURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = [MacLibraryTestURLProtocol.header: token]
        session = URLSession(configuration: configuration)
        MacLibraryTestURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacLibraryTestURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacLibraryTestURLProtocol.unregister(token)
    }
}

private func macLibraryTestRequestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufferSize = 4096
    var buffer = [UInt8](repeating: 0, count: bufferSize)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: bufferSize)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}
