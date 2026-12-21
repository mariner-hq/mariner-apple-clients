import Foundation
import Testing
@testable import MarinerKit

@Suite("Item detail metadata and credits")
struct ItemDetailMetadataTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes additive detail fields and defaults older payloads")
    func decodesAdditiveFields() throws {
        let json = """
        {
          "id": "m1", "library_id": "lib", "title": "Blue Hour", "favorited": false,
          "needs_review": true, "has_overrides": true,
          "path": "/media/Blue Hour (2024).mkv", "provider": "tmdb"
        }
        """
        let item = try decoder.decode(MediaItem.self, from: Data(json.utf8))
        #expect(item.needsReview)
        #expect(item.hasOverrides)
        #expect(item.path == "/media/Blue Hour (2024).mkv")
        #expect(item.provider == "tmdb")

        let legacy = try decoder.decode(
            MediaItem.self,
            from: Data(#"{"id":"legacy","library_id":"lib","title":"Old","favorited":false}"#.utf8)
        )
        #expect(!legacy.needsReview)
        #expect(!legacy.hasOverrides)
        #expect(legacy.path == nil)
        #expect(legacy.provider == nil)
    }

    @Test("builds verified detail rows from metadata and the probe summary")
    func buildsRows() {
        let item = MediaItem(
            id: "m1",
            libraryId: "lib",
            title: "Blue Hour",
            tagline: "Before the light fades",
            releaseDate: "2024-03-01",
            voteAverage: 7.8,
            voteCount: 1_200,
            marinerScore: 84.5,
            originalLanguage: "en",
            originalCountry: "us",
            status: "Released",
            budget: 15_000_000,
            revenue: 123_456,
            companies: [CompanySummary(id: "co1", name: "Lighthouse Pictures")],
            path: "/media/Blue Hour (2024).mkv",
            provider: "tmdb"
        )
        let rows = ItemDetailMetadata.rows(
            item: item,
            technicalSummary: TechnicalSummary(
                videoCodec: "h264", audioCodec: "aac",
                resolutionWidth: 1280, resolutionHeight: 538, durationSeconds: 5_400
            ),
            strings: .english,
            locale: AppLocale.en.foundationLocale
        )
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        #expect(byID["tagline"]?.value == "Before the light fades")
        #expect(byID["released"]?.value == "2024-03-01")
        #expect(byID["runtime"]?.label == "Runtime")
        #expect(byID["runtime"]?.value == "1h 30m")
        #expect(byID["rating"]?.value == "7.8 / 10 (1,200 votes)")
        #expect(byID["marinerScore"]?.value == "85 / 100")
        #expect(byID["status"]?.value == "Released")
        #expect(byID["container"]?.label == "Container")
        #expect(byID["container"]?.value == "MKV")
        #expect(byID["video"]?.value == "H264 · 1280 × 538")
        #expect(byID["audio"]?.value == "AAC")
        #expect(byID["budget"]?.value == "$15.0M")
        #expect(byID["revenue"]?.value == "$123,456")
        #expect(byID["originalLanguage"]?.value == "English")
        #expect(byID["originalCountry"]?.value == "United States")
        #expect(byID["studio"]?.value == "Lighthouse Pictures")
        #expect(byID["metadataProvider"]?.value == "TMDb")
        #expect(rows.map(\.id) == [
            "tagline", "released", "runtime", "rating", "marinerScore", "status",
            "container", "video", "audio", "budget", "revenue", "originalLanguage", "originalCountry",
            "studio", "metadataProvider",
        ])
    }

    @Test("omits rows for absent or older-server fields")
    func omitsAbsentRows() {
        let legacy = MediaItem(id: "legacy", libraryId: "lib", title: "Old", favorited: false)
        let legacyRows = ItemDetailMetadata.rows(
            item: legacy,
            technicalSummary: nil,
            strings: .english,
            locale: AppLocale.en.foundationLocale
        )
        #expect(legacyRows.isEmpty)

        let pathOnly = MediaItem(
            id: "m2",
            libraryId: "lib",
            favorited: false,
            voteCount: 20,
            path: "/media/file.mkv"
        )
        let unprobedRows = ItemDetailMetadata.rows(
            item: pathOnly,
            technicalSummary: nil,
            strings: .english,
            locale: AppLocale.en.foundationLocale
        )
        #expect(unprobedRows.isEmpty)
    }

    @Test("rating, votes and Mariner score localize across shipped locales")
    func localizedScores() {
        let en = AppLocale.en.foundationLocale
        #expect(MediaFormatting.ratingVotesText(rating: 8.1, voteCount: 1_200, locale: en)
            == "8.1 / 10 (1,200 votes)")
        #expect(MediaFormatting.ratingVotesText(rating: 8.1, voteCount: 1, locale: en)
            == "8.1 / 10 (1 vote)")
        #expect(MediaFormatting.ratingVotesText(rating: 8.1, voteCount: nil, locale: en)
            == "8.1 / 10")
        #expect(MediaFormatting.ratingVotesText(rating: nil, voteCount: 1_200, locale: en) == nil)
        #expect(MediaFormatting.ratingVotesText(rating: .nan, voteCount: nil, locale: en) == nil)
        #expect(MediaFormatting.marinerScoreText(84.5, locale: en) == "85 / 100")
        #expect(MediaFormatting.marinerScoreText(.nan, locale: en) == nil)
        #expect(MediaFormatting.marinerScoreText(1e30, locale: en) == nil)

        for locale in AppLocale.allCases {
            let foundation = locale.foundationLocale
            let rating = MediaFormatting.ratingVotesText(rating: 8.1, voteCount: 1_200, locale: foundation)
            #expect(rating != nil, "\(locale.rawValue)")
            #expect(!(rating ?? "").isEmpty, "\(locale.rawValue)")
            let score = MediaFormatting.marinerScoreText(84.5, locale: foundation)
            #expect(score?.contains("100") == true, "\(locale.rawValue)")
            let strings = AppStrings.forLocale(locale)
            #expect(strings.ratingValue(8.1, locale: foundation).contains("/ 10"))
            #expect(strings.voteCount(1, locale: foundation) == strings.detail.voteCountOne)
            #expect(!strings.voteCount(2, locale: foundation).isEmpty)
            #expect(!strings.openPerson("Ada").isEmpty)
            #expect(strings.openPerson("Ada").contains("Ada"))
        }
    }

    @Test("formats probe runtime, containers, currency, languages and providers")
    func formattingHelpers() {
        let en = AppLocale.en.foundationLocale
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: 5_400) == 90)
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: 30) == 1)
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: 20) == nil)
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: -60) == nil)
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: .infinity) == nil)
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: nil) == nil)
        #expect(MediaFormatting.probeRuntimeMinutes(seconds: 1e30) == nil)

        #expect(MediaFormatting.containerLabel(path: "/media/Blue Hour.2024.mkv") == "MKV")
        #expect(MediaFormatting.containerLabel(path: "C:\\media\\clip.mp4") == "MP4")
        #expect(MediaFormatting.containerLabel(path: "/media/no-extension") == nil)
        #expect(MediaFormatting.containerLabel(path: "/media/.hidden") == nil)
        #expect(MediaFormatting.containerLabel(path: "/media/file.") == nil)
        #expect(MediaFormatting.containerLabel(path: nil) == nil)

        #expect(MediaFormatting.currencyText(15_000_000, locale: en) == "$15.0M")
        #expect(MediaFormatting.currencyText(2_500, locale: en) == "$2,500")
        #expect(MediaFormatting.currencyText(123_456, locale: en) == "$123,456")
        #expect(MediaFormatting.currencyText(nil, locale: en) == nil)

        #expect(MediaFormatting.languageName("en", locale: en) == "English")
        #expect(MediaFormatting.languageName("xx", locale: en) == "xx")
        #expect(MediaFormatting.languageName(" ", locale: en) == nil)
        #expect(MediaFormatting.regionName("us", locale: en) == "United States")
        #expect(MediaFormatting.regionName(" ", locale: en) == nil)
        #expect(MediaFormatting.providerName("tmdb") == "TMDb")
        #expect(MediaFormatting.providerName("TVMAZE") == "TVmaze")
        #expect(MediaFormatting.providerName("tvdb") == "TVDB")
        #expect(MediaFormatting.providerName("custom provider") == "Custom Provider")
        #expect(MediaFormatting.providerName("  ") == nil)

        for locale in AppLocale.allCases {
            let foundation = locale.foundationLocale
            #expect(MediaFormatting.currencyText(1_500_000, locale: foundation) != nil)
            #expect(MediaFormatting.languageName("en", locale: foundation) != nil)
            #expect(MediaFormatting.regionName("US", locale: foundation) != nil)
        }
    }

    @Test("credit limits collapse cast beyond 16 and crew beyond 8")
    func creditLimits() {
        let cast = (0..<17).map { index in
            CastSummary(id: "c\(index)", personId: "p\(index)", name: "Actor \(index)")
        }
        let crew = (0..<9).map { index in
            CrewSummary(id: "cr\(index)", personId: "p\(index)", name: "Crew \(index)", job: "Job")
        }
        #expect(CreditSectionPolicy.visibleCast(cast, expanded: false).count == 16)
        #expect(CreditSectionPolicy.visibleCast(cast, expanded: true).count == 17)
        #expect(CreditSectionPolicy.visibleCrew(crew, expanded: false).count == 8)
        #expect(CreditSectionPolicy.visibleCrew(crew, expanded: true).count == 9)
        #expect(!CreditSectionPolicy.showsCastToggle(count: 16))
        #expect(CreditSectionPolicy.showsCastToggle(count: 17))
        #expect(!CreditSectionPolicy.showsCrewToggle(count: 8))
        #expect(CreditSectionPolicy.showsCrewToggle(count: 9))
    }

    @Test("detail metadata labels are complete in all six catalogues")
    func labelsComplete() {
        for locale in AppLocale.allCases {
            let detail = AppStrings.forLocale(locale).detail
            let labels = [
                detail.runtimeLabel, detail.rating, detail.ratingValueFormat,
                detail.voteCountOne, detail.voteCountMany, detail.marinerScore,
                detail.marinerScoreValueFormat, detail.container, detail.budget,
                detail.revenue, detail.originalLanguage, detail.originalCountry,
                detail.metadataProvider, detail.customized, detail.showMore,
                detail.showLess, detail.openPersonFormat,
            ]
            for label in labels {
                #expect(!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "\(locale.rawValue)")
            }
            #expect(detail.ratingValueFormat.contains("%@"))
            #expect(detail.voteCountMany.contains("%@"))
            #expect(detail.marinerScoreValueFormat.contains("%@"))
            #expect(detail.openPersonFormat.contains("%@"))
        }
    }
}
