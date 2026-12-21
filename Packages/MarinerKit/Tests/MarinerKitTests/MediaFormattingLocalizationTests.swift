import Foundation
import Testing
@testable import MarinerKit

@Suite("Localized media formatting")
struct MediaFormattingLocalizationTests {
    private func runtime(_ minutes: Int?, _ locale: AppLocale) -> String? {
        MediaFormatting.runtimeText(minutes: minutes, locale: locale.foundationLocale)
    }

    private func episodeCode(_ season: Int?, _ episode: Int?, _ locale: AppLocale) -> String? {
        MediaFormatting.episodeCode(
            season: season,
            episode: episode,
            locale: locale.foundationLocale
        )
    }

    private func stats(_ seconds: Int) -> UserStats {
        UserStats(
            totalCompletedItems: 0,
            totalPlays: 0,
            totalWatchedSeconds: seconds
        )
    }

    @Test("runtime formats minutes and hours in every shipped locale")
    func runtimeLocalized() throws {
        let cases: [Int] = [1, 45, 60, 61, 102]
        let expected: [AppLocale: [String]] = [
            .en: ["1m", "45m", "1h", "1h 1m", "1h 42m"],
            .fr: ["1min", "45min", "1h", "1h 1min", "1h 42min"],
            .de: ["1min", "45min", "1h", "1h 1min", "1h 42min"],
            .ar: ["1د", "45د", "1س", "1س 1د", "1س 42د"],
            .es: ["1 min", "45 min", "1 h", "1 h 1 min", "1 h 42 min"],
            .pt: ["1min", "45min", "1h", "1h 1min", "1h 42min"],
        ]
        for locale in AppLocale.allCases {
            let values = try #require(expected[locale])
            for (minutes, value) in zip(cases, values) {
                #expect(runtime(minutes, locale) == value, "\(locale.rawValue) \(minutes)")
            }
            #expect(runtime(nil, locale) == nil)
            #expect(runtime(0, locale) == nil)
            #expect(runtime(-5, locale) == nil)
            #expect(runtime(Int.max, locale) != nil)
        }
        #expect(runtime(100_000, .en) == "1,666h 40m")
        #expect(runtime(100_000, .de) == "1.666h 40min")
    }

    @Test("episode codes localize markers and numbers for every locale")
    func episodeCodesLocalized() throws {
        let expected: [AppLocale: (Int, Int) -> String] = [
            .en: { "S\($0) E\($1)" },
            .fr: { "S\($0) E\($1)" },
            .de: { "S\($0) E\($1)" },
            .ar: { "م\($0) ح\($1)" },
            .es: { "T\($0) E\($1)" },
            .pt: { "T\($0) E\($1)" },
        ]
        let pairs = [(2, 5), (0, 1), (12, 103)]
        for locale in AppLocale.allCases {
            let format = try #require(expected[locale])
            for (season, episode) in pairs {
                #expect(
                    episodeCode(season, episode, locale) == format(season, episode),
                    "\(locale.rawValue) S\(season) E\(episode)"
                )
            }
            #expect(episodeCode(nil, 5, locale) == nil)
            #expect(episodeCode(2, nil, locale) == nil)
            #expect(episodeCode(nil, nil, locale) == nil)
        }
        let arabicDigits = Locale(identifier: "ar_SA")
        #expect(MediaFormatting.episodeCode(season: 2, episode: 5, locale: arabicDigits) == "م٢ ح٥")
        #expect(AppStrings.arabic.episodeNumber(5, locale: arabicDigits) == "ح٥")
    }

    @Test("chapter fallback titles and speed labels localize across six locales")
    func chaptersAndSpeedLocalized() throws {
        let chapterExpected: [AppLocale: String] = [
            .en: "Chapter 3",
            .fr: "Chapitre 3",
            .de: "Kapitel 3",
            .ar: "الفصل 3",
            .es: "Capítulo 3",
            .pt: "Capítulo 3",
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(strings.chapterNumber(3) == chapterExpected[locale], "\(locale.rawValue)")
            #expect(!strings.player.chapters.isEmpty)
            #expect(!strings.player.playbackSpeed.isEmpty)
            #expect(!strings.player.settings.isEmpty)
            #expect(!strings.player.currentChapter.isEmpty)
        }
        #expect(AppStrings.arabic.chapterNumber(5, locale: Locale(identifier: "ar_SA")) == "الفصل ٥")
        #expect(AppStrings.french.chapterNumber(3, locale: AppLocale.fr.foundationLocale) == "Chapitre 3")
        #expect(MediaFormatting.playbackSpeedText(1.5, locale: AppLocale.en.foundationLocale) == "1.5×")
        #expect(MediaFormatting.playbackSpeedText(1.5, locale: AppLocale.fr.foundationLocale) == "1,5×")
        #expect(MediaFormatting.playbackSpeedText(0.75, locale: AppLocale.es.foundationLocale) == "0,75×")
        #expect(MediaFormatting.playbackSpeedText(1, locale: AppLocale.de.foundationLocale) == "1×")
        #expect(MediaFormatting.playbackSpeedText(2, locale: AppLocale.pt.foundationLocale) == "2×")
    }

    @Test("quality preference labels use plain-language preferred limits in six locales")
    func qualityCapLabelsLocalized() throws {
        let cap = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["720p"]).first
        )
        #expect(
            MediaFormatting.qualityCapTitle(cap, locale: AppLocale.en.foundationLocale)
                == "Prefer up to 720p"
        )
        #expect(
            MediaFormatting.qualityCapDetail(cap, locale: AppLocale.en.foundationLocale)
                == "Prefer up to 3.3 Mbps"
        )
        #expect(
            MediaFormatting.qualityCapTitle(cap, locale: AppLocale.fr.foundationLocale)
                == "Préférer jusqu'à 720p"
        )
        #expect(
            MediaFormatting.qualityCapDetail(cap, locale: AppLocale.fr.foundationLocale)
                == "Préférer jusqu'à 3,3 Mbps"
        )
        #expect(
            !AppStrings.english.player.qualityPreferredBitrateFormat.localizedLowercase
                .contains("maximum")
        )
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.player.quality.isEmpty)
            #expect(!strings.player.qualityDirectNote.isEmpty)
            #expect(!strings.player.qualityAdaptiveNote.isEmpty)
            #expect(!strings.player.qualityFallbackNote.isEmpty)
            #expect(!strings.player.qualityOfflineNote.isEmpty)
            #expect(!strings.player.qualityUnavailableNote.isEmpty)
            #expect(!strings.player.qualityAutomatic.isEmpty)
            #expect(!strings.player.qualityAutomaticDescription.isEmpty)
            #expect(
                MediaFormatting.qualityCapTitle(cap, locale: locale.foundationLocale)
                    .contains("720p")
            )
            #expect(
                !MediaFormatting.qualityCapDetail(cap, locale: locale.foundationLocale).isEmpty
            )
        }
    }

    @Test("watched hours localize decimals and hour units across six locales")
    func watchedHoursLocalized() throws {
        let cases = [0, 5400, 34200, 36000, 39600]
        let expected: [AppLocale: [String]] = [
            .en: ["0.0h", "1.5h", "9.5h", "10h", "11h"],
            .fr: ["0,0h", "1,5h", "9,5h", "10h", "11h"],
            .de: ["0,0h", "1,5h", "9,5h", "10h", "11h"],
            .ar: ["0.0س", "1.5س", "9.5س", "10س", "11س"],
            .es: ["0,0 h", "1,5 h", "9,5 h", "10 h", "11 h"],
            .pt: ["0,0h", "1,5h", "9,5h", "10h", "11h"],
        ]
        for locale in AppLocale.allCases {
            let values = try #require(expected[locale])
            for (seconds, value) in zip(cases, values) {
                #expect(
                    stats(seconds).watchedHoursText(locale: locale.foundationLocale) == value,
                    "\(locale.rawValue) \(seconds)"
                )
            }
            #expect(!stats(Int.max).watchedHoursText(locale: locale.foundationLocale).isEmpty)
        }
        #expect(stats(5400).watchedHoursText == "1.5h")
        #expect(stats(35999).watchedHoursText(locale: AppLocale.en.foundationLocale) == "10.0h")
        #expect(stats(36000).watchedHoursText(locale: AppLocale.en.foundationLocale) == "10h")
    }

    @Test("canonical genre keys localize across six locales with server-name fallback")
    func genreNamesLocalized() {
        let canonicalKeys = [
            "action", "adventure", "animation", "comedy", "crime", "documentary",
            "drama", "family", "fantasy", "history", "horror", "music", "mystery",
            "romance", "science_fiction", "tv_movie", "thriller", "war", "western",
            "action_adventure", "kids", "news", "reality", "sci_fi_fantasy", "soap",
            "talk", "war_politics", "suspense", "mini_series", "anime", "children",
            "game_show",
        ]
        let expectedScienceFiction: [AppLocale: String] = [
            .en: "Science Fiction",
            .fr: "Science-Fiction",
            .de: "Science-Fiction",
            .ar: "خيال علمي",
            .es: "Ciencia ficción",
            .pt: "Ficção científica",
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let scienceFiction = Genre(
                id: "g1",
                name: "Science Fiction",
                itemCount: 1,
                key: "science_fiction"
            )
            #expect(
                strings.genreName(scienceFiction) == expectedScienceFiction[locale],
                "\(locale.rawValue) science_fiction"
            )
            for key in canonicalKeys {
                let summary = GenreSummary(id: "g", name: "FALLBACK", key: key)
                let label = strings.genreName(summary)
                #expect(label != "FALLBACK", "\(locale.rawValue) missing \(key)")
                #expect(!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        #expect(
            AppStrings.english.genreName(
                Genre(id: "g", name: "neo-noir", itemCount: 1, key: "open_neo_noir")
            ) == "Neo-noir"
        )
        #expect(
            AppStrings.french.genreName(
                GenreSummary(id: "g", name: "Shoegaze", key: "open_shoegaze")
            ) == "Shoegaze"
        )
        #expect(
            AppStrings.english.genreName(
                Genre(id: "g", name: "tv", itemCount: 1, key: "open_tv")
            ) == "TV"
        )
        #expect(
            AppStrings.english.genreName(
                GenreSummary(id: "g", name: "Drama")
            ) == "Drama"
        )
    }

    @Test("model labels and metadata use the supplied locale")
    func modelFormattingLocalized() {
        let item = MediaItem(
            id: "e1",
            libraryId: "lib",
            title: "Pilot",
            year: 2024,
            episodeNumber: 5,
            seasonNumber: 2,
            showTitle: "Harbor Lights",
            contentRating: "PG-13",
            runtime: 102,
            favorited: false
        )
        #expect(item.contextLabel(locale: AppLocale.fr.foundationLocale) == "S2 E5 · Harbor Lights")
        #expect(item.contextLabel(locale: AppLocale.ar.foundationLocale) == "م2 ح5 · Harbor Lights")
        #expect(
            item.detailMetadata(showingRating: true, locale: AppLocale.fr.foundationLocale)
                == ["2024", "PG-13", "1h 42min"]
        )
        #expect(
            item.detailMetadata(showingRating: true, locale: AppLocale.es.foundationLocale)
                == ["2024", "PG-13", "1 h 42 min"]
        )
        #expect(
            item.detailMetadata(showingRating: false, locale: AppLocale.de.foundationLocale)
                == ["2024", "1h 42min"]
        )

        let show = Show(
            id: "s1",
            libraryId: "lib",
            title: "Harbor Lights",
            year: 2023,
            averageRuntime: 45
        )
        #expect(
            show.detailMetadata(showingRating: true, locale: AppLocale.fr.foundationLocale)
                == ["2023", "45min"]
        )
        #expect(
            show.detailMetadata(showingRating: true, locale: AppLocale.es.foundationLocale)
                == ["2023", "45 min"]
        )
        #expect(MediaFormatting.metadata(year: 2024, contentRating: nil, runtimeMinutes: 60,
                                         locale: AppLocale.ar.foundationLocale) == ["2024", "1س"])
    }
}
