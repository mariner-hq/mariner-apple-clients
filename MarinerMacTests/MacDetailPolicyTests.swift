import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private func policyMovie(
    _ id: String,
    title: String = "Arrival",
    missing: Int? = nil,
    albumId: String? = nil,
    position: Double? = nil,
    duration: Double? = nil,
    rating: String? = "PG-13",
    runtime: Int? = 116
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: albumId == nil ? "movies" : "music",
        title: title,
        year: 2016,
        overview: "A linguist meets visitors.",
        posterUrl: "/poster.jpg",
        backdropUrl: "/backdrop.jpg",
        positionSeconds: position,
        durationSeconds: duration,
        albumId: albumId,
        contentRating: rating,
        runtime: runtime,
        missingSince: missing
    )
}

private func policyEpisode(
    _ id: String,
    title: String = "Episode 2",
    number: Int = 2,
    missing: Int? = nil,
    rating: String? = "TV-14",
    runtime: Int? = 47
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: "shows",
        title: title,
        overview: "An episode overview.",
        episodeNumber: number,
        seasonNumber: 1,
        showTitle: "Harbor Lights",
        seasonId: "sea1",
        contentRating: rating,
        runtime: runtime,
        missingSince: missing
    )
}

private let policyDayZero = Date(timeIntervalSince1970: 0)
private let policyDayOne = Date(timeIntervalSince1970: 86_400)

private let policyMoviesLibrary = MediaLibrary(
    id: "movies",
    name: "Movies",
    type: "movie",
    itemCount: 3
)
private let policyShowsLibrary = MediaLibrary(
    id: "shows",
    name: "Shows",
    type: "tv",
    itemCount: 2
)

private func policySnapshot(
    _ feed: HomeResponse,
    date: Date = policyDayZero,
    locale: AppLocale = .en,
    showsRating: Bool = true
) -> MacHomeFeedSnapshot {
    MacHomeFeedSnapshot(
        feed: feed,
        date: date,
        strings: AppStrings.forLocale(locale),
        locale: locale.foundationLocale,
        showsRating: showsRating,
        showsSpotlight: true
    )
}

@Suite("Mac detail action policy")
struct MacDetailActionPolicyTests {
    @Test("Play and Download require an installed handler and item eligibility")
    func itemActionEligibility() {
        let movie = policyMovie("m1")
        #expect(MacDetailActionPolicy.canPlay(item: movie, hasPlayHandler: false) == false)
        #expect(MacDetailActionPolicy.canPlay(item: movie, hasPlayHandler: true))
        #expect(MacDetailActionPolicy.canDownload(item: movie, hasDownloadHandler: false) == false)
        #expect(MacDetailActionPolicy.canDownload(item: movie, hasDownloadHandler: true))

        let missing = policyMovie("gone", missing: 1_700_000_000)
        #expect(MacDetailActionPolicy.canPlay(item: missing, hasPlayHandler: true) == false)
        #expect(MacDetailActionPolicy.canDownload(item: missing, hasDownloadHandler: true) == false)
        #expect(MacDetailActionPolicy.itemEligibility(item: missing).isMissing)

        let episode = policyEpisode("e1")
        #expect(MacDetailActionPolicy.canPlay(item: episode, hasPlayHandler: true))
        #expect(MacDetailActionPolicy.canDownload(item: episode, hasDownloadHandler: true))
        #expect(MacDetailActionPolicy.itemEligibility(item: episode).isEpisode)
        #expect(MacDetailActionPolicy.canPlay(
            item: policyEpisode("missing", missing: 1_700_000_000),
            hasPlayHandler: true
        ) == false)

        let music = policyMovie("song", albumId: "album")
        #expect(MacDetailActionPolicy.canPlay(item: music, hasPlayHandler: true))
        #expect(MacDetailActionPolicy.canDownload(item: music, hasDownloadHandler: true) == false)
    }

    @Test("Show and season Play require a present episode and an installed handler")
    func showAndSeasonPlayEligibility() {
        let present = policyEpisode("e2")
        let missing = policyEpisode("gone", missing: 1_700_000_000)

        #expect(MacDetailActionPolicy.playableEpisode(nil, hasPlayHandler: true) == nil)
        #expect(MacDetailActionPolicy.playableEpisode(present, hasPlayHandler: false) == nil)
        #expect(MacDetailActionPolicy.playableEpisode(missing, hasPlayHandler: true) == nil)
        #expect(MacDetailActionPolicy.playableEpisode(present, hasPlayHandler: true)?.id == "e2")

        #expect(MacDetailActionPolicy.episodeCanPlay(present, hasPlayHandler: true))
        #expect(MacDetailActionPolicy.episodeCanPlay(present, hasPlayHandler: false) == false)
        #expect(MacDetailActionPolicy.episodeCanPlay(missing, hasPlayHandler: true) == false)
    }

    @Test("Content ratings hide for kid profiles and disabled theme capabilities")
    func ratingRestrictions() {
        #expect(MacDetailActionPolicy.showsRating(themeAllows: true, profileKind: "standard"))
        #expect(MacDetailActionPolicy.showsRating(themeAllows: false, profileKind: "standard") == false)
        #expect(MacDetailActionPolicy.showsRating(themeAllows: true, profileKind: "kid") == false)
        #expect(MacDetailActionPolicy.showsRating(themeAllows: false, profileKind: "kid") == false)

        let episode = policyEpisode("e2")
        let allowed = MacDetailActionPolicy.episodeMetadata(
            episode,
            showsRating: true,
            locale: AppLocale.en.foundationLocale
        )
        #expect(allowed?.contains("TV-14") == true)
        let restricted = MacDetailActionPolicy.episodeMetadata(
            episode,
            showsRating: false,
            locale: AppLocale.en.foundationLocale
        )
        #expect(restricted?.contains("TV-14") == false)
    }

    @Test("Episode metadata and accessibility labels localize in all six locales with RTL isolation")
    func localizedEpisodeMetadata() {
        let episode = policyEpisode("e2", title: "Harbor", number: 2)
        let missing = policyEpisode("gone", title: "Lost", number: 3, missing: 1_700_000_000)
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let metadata = MacDetailActionPolicy.episodeMetadata(
                episode,
                showsRating: true,
                locale: locale.foundationLocale
            )
            #expect(metadata?.contains("TV-14") == true, "\(locale.rawValue)")
            #expect(metadata?.isEmpty == false, "\(locale.rawValue)")

            let label = MacDetailActionPolicy.episodeAccessibilityLabel(
                episode,
                showsRating: true,
                strings: strings,
                locale: locale.foundationLocale
            )
            #expect(label.contains(strings.episodeNumber(2, locale: locale.foundationLocale)))
            #expect(label.contains("Harbor"))
            #expect(label.contains("TV-14"))

            let kidLabel = MacDetailActionPolicy.episodeAccessibilityLabel(
                episode,
                showsRating: false,
                strings: strings,
                locale: locale.foundationLocale
            )
            #expect(kidLabel.contains("TV-14") == false)

            let missingLabel = MacDetailActionPolicy.episodeAccessibilityLabel(
                missing,
                showsRating: true,
                strings: strings,
                locale: locale.foundationLocale
            )
            #expect(missingLabel.contains(strings.detail.sourceUnavailable))

            let detailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
                episode,
                showsRating: true,
                strings: strings,
                locale: locale.foundationLocale
            )
            #expect(detailLabel.contains(strings.episodeNumber(2, locale: locale.foundationLocale)))
            #expect(detailLabel.contains("Harbor"))
            #expect(detailLabel.contains("TV-14"))

            let kidDetailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
                episode,
                showsRating: false,
                strings: strings,
                locale: locale.foundationLocale
            )
            #expect(kidDetailLabel.contains("TV-14") == false)

            let missingDetailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
                missing,
                showsRating: true,
                strings: strings,
                locale: locale.foundationLocale
            )
            #expect(missingDetailLabel.contains(strings.detail.sourceUnavailable))
        }

        let arabicLocale = AppLocale.ar.foundationLocale
        let arabicMetadata = MacDetailActionPolicy.episodeMetadata(
            episode,
            showsRating: true,
            locale: arabicLocale
        )
        #expect(arabicMetadata?.contains("\u{200F}") == true)
        #expect(arabicMetadata?.contains("\u{2068}") == true)
        let englishMetadata = MacDetailActionPolicy.episodeMetadata(
            episode,
            showsRating: true,
            locale: AppLocale.en.foundationLocale
        )
        #expect(englishMetadata?.contains(" · ") == true)
    }

    @Test("Home spotlight and Continue watching expose Play only for eligible items")
    func homePlayableItems() {
        let resume = policyMovie(
            "voyage",
            title: "The Long Voyage",
            position: 1500,
            duration: 3600
        )
        let gone = policyMovie(
            "gone",
            title: "Gone",
            missing: 1_700_000_000,
            position: 30,
            duration: 120
        )
        let second = policyMovie("second", title: "Second", position: 10, duration: 100)
        let next = policyEpisode("next", title: "Next")
        let missingNext = policyEpisode("next-gone", title: "Next Gone", missing: 1_700_000_000)
        let featuredMovie = policyMovie("beacon", title: "Beacon")
        let featuredShow = LibraryEntry.tv(
            show: Show(id: "harbor", libraryId: "shows", title: "Harbor Lights"),
            seasons: []
        )

        let response = HomeResponse(
            libraries: [policyMoviesLibrary, policyShowsLibrary],
            featured: [.movie(featuredMovie), featuredShow],
            continueWatching: [resume, gone, second],
            upNext: [next, missingNext]
        )

        let snapshot = policySnapshot(response)
        let spotlight = snapshot.spotlight
        #expect(spotlight?.kind == .resume)
        #expect(spotlight?.playableItem?.id == "voyage")
        #expect(spotlight?.target == .item("voyage"))
        #expect(snapshot.continueWatching.map(\.id) == ["voyage", "gone", "second"])
        #expect(snapshot.continueWatching.first?.playableItem?.id == "voyage")
        #expect(snapshot.continueWatching.dropFirst().first?.playableItem == nil)
        #expect(snapshot.continueWatching.last?.playableItem?.id == "second")
        #expect(snapshot.continueWatching.dropFirst().first?.target == .item("gone"))
        #expect(snapshot.upNext.map(\.id) == ["next", "next-gone"])
        #expect(snapshot.upNext.first?.playableItem?.id == "next")
        #expect(snapshot.upNext.last?.playableItem == nil)

        let featuredSnapshot = policySnapshot(
            HomeResponse(libraries: [policyMoviesLibrary, policyShowsLibrary], featured: [.movie(featuredMovie), featuredShow]),
            date: policyDayZero
        )
        #expect(featuredSnapshot.spotlight?.kind == .featured)
        #expect(featuredSnapshot.spotlight?.target == .item("beacon"))
        #expect(featuredSnapshot.spotlight?.playableItem?.id == "beacon")

        let showSnapshot = policySnapshot(
            HomeResponse(libraries: [policyMoviesLibrary, policyShowsLibrary], featured: [.movie(featuredMovie), featuredShow]),
            date: policyDayOne
        )
        #expect(showSnapshot.spotlight?.kind == .featured)
        #expect(showSnapshot.spotlight?.target == .show("harbor"))
        #expect(showSnapshot.spotlight?.playableItem == nil)

        let missingMovieSnapshot = policySnapshot(
            HomeResponse(
                libraries: [policyMoviesLibrary],
                featured: [.movie(policyMovie("gone-featured", missing: 1_700_000_000))]
            )
        )
        #expect(missingMovieSnapshot.spotlight == nil)
    }

    @Test("Season targets are stable hashable values on the shared route path")
    func seasonTarget() {
        let season = Season(id: "sea1", showId: "s1", seasonNumber: 1)
        let first = MacMediaTarget(season: season)
        let second = MacMediaTarget.season("sea1")
        let other = MacMediaTarget.season("sea2")
        #expect(first == second)
        #expect(Set([first, second, other]).count == 2)
        #expect(first != .show("s1"))
        #expect(first != .item("sea1"))
        #expect(first != .library("sea1"))
    }

    @Test("item hero genres localize through the shared helper and omit blank entries")
    func itemHeroGenres() {
        let genres = [
            GenreSummary(id: "g1", name: "Drama", key: "drama"),
            GenreSummary(id: "g2", name: "   ", key: nil),
            GenreSummary(id: "g3", name: "Science Fiction", key: "science_fiction"),
            GenreSummary(id: "g4", name: "space opera", key: nil),
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let names = MacDetailActionPolicy.heroGenres(genres, strings: strings)
            #expect(names.count == 3, "\(locale.rawValue)")
            #expect(names[0] == strings.genres.drama)
            #expect(names[1] == strings.genres.scienceFiction)
            #expect(names[2] == "Space Opera")
            #expect(names.allSatisfy { !$0.isEmpty })
        }
    }

    @Test("item playback mode is truthful across probe results, errors and Play eligibility")
    func itemPlaybackMode() {
        let strings = AppStrings.english
        let direct = TechnicalInfo(
            probeState: "ok",
            summary: TechnicalSummary(
                container: "mp4",
                videoCodec: "h264",
                audioCodec: "aac",
                resolutionWidth: 1920,
                resolutionHeight: 1080
            )
        )
        let adaptive = TechnicalInfo(
            probeState: "ok",
            summary: TechnicalSummary(
                container: "mkv",
                videoCodec: "h264",
                audioCodec: "aac"
            )
        )
        let pending = TechnicalInfo(
            probeState: "pending",
            summary: TechnicalSummary(container: "mp4", videoCodec: "h264")
        )
        let failedProbe = TechnicalInfo(probeState: "error", summary: nil)

        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: direct,
            technicalError: nil,
            showsPlay: true,
            strings: strings
        ) == strings.player.directPlay)
        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: adaptive,
            technicalError: nil,
            showsPlay: true,
            strings: strings
        ) == strings.player.adaptiveStream)
        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: pending,
            technicalError: nil,
            showsPlay: true,
            strings: strings
        ) == nil)
        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: failedProbe,
            technicalError: nil,
            showsPlay: true,
            strings: strings
        ) == nil)
        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: nil,
            technicalError: nil,
            showsPlay: true,
            strings: strings
        ) == nil)
        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: direct,
            technicalError: "probe unavailable",
            showsPlay: true,
            strings: strings
        ) == nil)
        #expect(MacDetailActionPolicy.itemPlaybackMode(
            technicalInfo: direct,
            technicalError: nil,
            showsPlay: false,
            strings: strings
        ) == nil)

        let rows = ItemDetailMetadata.rows(
            item: policyMovie("m1"),
            technicalSummary: direct.summary,
            strings: strings,
            locale: AppLocale.en.foundationLocale
        )
        let values = rows.map(\.value)
        let labels = rows.map(\.label)
        #expect(values.contains("H264 · 1920 × 1080"))
        #expect(values.contains("AAC"))
        #expect(!values.contains(strings.player.directPlay))
        #expect(!values.contains(strings.player.adaptiveStream))
        #expect(!labels.contains(strings.detail.genres))
    }

    @Test("hero backdrop keeps 16:9 fit geometry")
    func heroBackdropComposition() {
        #expect(abs(MacLibraryDetailHeroLayout.backdropAspectRatio - 16.0 / 9.0) < 0.0001)
        #expect(MacLibraryDetailHeroLayout.backdropContentMode == .fit)
    }

    @Test("subtitle management is limited to video libraries")
    func subtitleEligibility() {
        let movie = policyMovie("m1")
        #expect(MacDetailActionPolicy.canHaveSubtitles(item: movie))
        #expect(MacDetailActionPolicy.canHaveSubtitles(item: movie, libraryType: "movie"))
        #expect(MacDetailActionPolicy.canHaveSubtitles(item: movie, libraryType: "tv"))
        #expect(!MacDetailActionPolicy.canHaveSubtitles(item: movie, libraryType: "music"))
        #expect(!MacDetailActionPolicy.canHaveSubtitles(item: movie, libraryType: "other"))

        let episode = policyEpisode("e1")
        #expect(MacDetailActionPolicy.canHaveSubtitles(item: episode))
        #expect(MacDetailActionPolicy.canHaveSubtitles(item: episode, libraryType: "tv"))

        let music = policyMovie("song", albumId: "album")
        #expect(!MacDetailActionPolicy.canHaveSubtitles(item: music))
        #expect(!MacDetailActionPolicy.canHaveSubtitles(item: music, libraryType: "music"))
    }

    @Test("subtitle management text localizes names, metadata and RTL isolation")
    func subtitlePresentation() {
        let track = SubtitleTrack(
            id: "track-1",
            mediaItemId: "m1",
            format: "srt",
            source: "downloaded",
            servable: true,
            language: "fr",
            title: "French track"
        )
        let candidate = SubtitleCandidate(
            provider: "opensubtitles",
            providerFileId: "file-1",
            language: "fr",
            title: "French",
            releaseName: "Blue.Hour.FR.24",
            hearingImpaired: true,
            forced: true,
            downloads: 1200,
            fps: 23.976,
            uploader: "alice",
            year: 2024
        )
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let foundation = locale.foundationLocale
            let header = MacSubtitleManagementText.headerLine(
                itemTitle: "Arrival",
                itemFps: 23.976,
                strings: strings,
                locale: foundation
            )
            let fpsText = MacSubtitleManagementText.formatFps(23.976, locale: foundation)
            #expect(header?.contains("Arrival") == true, "\(locale.rawValue)")
            #expect(header?.contains(fpsText) == true, "\(locale.rawValue)")
            #expect(header?.contains(strings.subtitles.fps) == true, "\(locale.rawValue)")
            #expect(
                MacSubtitleManagementText.trackName(
                    track,
                    strings: strings,
                    locale: foundation
                ) == "French track"
            )
            #expect(
                MacSubtitleManagementText.candidateName(
                    candidate,
                    strings: strings,
                    locale: foundation
                ) == "Blue.Hour.FR.24"
            )
            let metadata = MacSubtitleManagementText.candidateMetadata(
                candidate,
                strings: strings,
                locale: foundation
            )
            #expect(metadata?.contains(strings.subtitles.downloads) == true, "\(locale.rawValue)")
            #expect(metadata?.contains(strings.subtitles.fps) == true, "\(locale.rawValue)")
            #expect(metadata?.contains("2024") == true, "\(locale.rawValue)")
            #expect(metadata?.contains("alice") == true, "\(locale.rawValue)")
        }

        let arabic = AppLocale.ar.foundationLocale
        let arabicHeader = MacSubtitleManagementText.headerLine(
            itemTitle: "الوصول",
            itemFps: 23.976,
            strings: AppStrings.forLocale(.ar),
            locale: arabic
        )
        #expect(arabicHeader?.contains("\u{200F}") == true)
        #expect(arabicHeader?.contains("\u{2068}") == true)
        let arabicMetadata = MacSubtitleManagementText.candidateMetadata(
            candidate,
            strings: AppStrings.forLocale(.ar),
            locale: arabic
        )
        #expect(arabicMetadata?.contains("\u{200F}") == true)
        #expect(arabicMetadata?.contains("\u{2068}") == true)

        #expect(MacSubtitleManagementText.formatFps(23.976, locale: AppLocale.en.foundationLocale) == "23.976")
        #expect(MacSubtitleManagementText.formatCount(1200, locale: AppLocale.en.foundationLocale) == "1.2k")
        #expect(
            MacSubtitleManagementText.candidateName(
                SubtitleCandidate(provider: "opensubtitles", providerFileId: "file-2"),
                strings: AppStrings.english,
                locale: AppLocale.en.foundationLocale
            ) == "opensubtitles"
        )
    }

    @Test("related titles map destinations, localize show metadata and widen accessible cards")
    func relatedTitlesPresentation() {
        let movie = RelatedTitle(
            id: "m1",
            kind: .movie,
            title: "Related Film",
            year: 2022,
            posterUrl: "/related-film.jpg"
        )
        let show = RelatedTitle(
            id: "s1",
            kind: .show,
            title: "Related Show",
            year: 2021,
            posterUrl: "/related-show.jpg"
        )
        #expect(MacRelatedTitlesPresentation.target(for: movie) == .item("m1"))
        #expect(MacRelatedTitlesPresentation.target(for: show) == .show("s1"))

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let foundation = locale.foundationLocale
            let movieData = MacRelatedTitlesPresentation.cardData(
                for: movie,
                strings: strings,
                locale: foundation
            )
            #expect(movieData.title == "Related Film")
            #expect(movieData.artPath == "/related-film.jpg")
            #expect(movieData.subtitle?.contains("2022") == true, "\(locale.rawValue)")
            #expect(movieData.accessibilityLabel.contains("Related Film"))
            let showData = MacRelatedTitlesPresentation.cardData(
                for: show,
                strings: strings,
                locale: foundation
            )
            #expect(showData.subtitle?.contains(strings.common.tv) == true, "\(locale.rawValue)")
            #expect(showData.subtitle?.contains("2021") == true, "\(locale.rawValue)")
            #expect(showData.subtitle?.contains(" · ") == true, "\(locale.rawValue)")
        }

        let arabicShow = MacRelatedTitlesPresentation.cardData(
            for: show,
            strings: AppStrings.forLocale(.ar),
            locale: AppLocale.ar.foundationLocale
        )
        #expect(arabicShow.subtitle?.contains("\u{200F}") == true)
        #expect(arabicShow.subtitle?.contains("\u{2068}") == true)
        let noYear = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(id: "s2", kind: .show, title: "No Year"),
            strings: AppStrings.english,
            locale: AppLocale.en.foundationLocale
        )
        #expect(noYear.subtitle == AppStrings.english.common.tv)
        #expect(noYear.artPath == nil)
        let noMovieYear = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(id: "m2", kind: .movie, title: "No Year Film"),
            strings: AppStrings.english,
            locale: AppLocale.en.foundationLocale
        )
        #expect(noMovieYear.subtitle == nil)

        let layout = MarinerThemeLayout.marinerDark
        #expect(
            MacRelatedTitlesPresentation.cardWidth(layout: layout, typeSize: .large)
                == layout.cards.railCardWidth
        )
        #expect(
            MacRelatedTitlesPresentation.cardWidth(layout: layout, typeSize: .accessibility3)
                == layout.cards.railCardWidth + 56
        )
    }
}
