import Foundation

/// A TV season as exposed by `GET /api/v1/shows/{id}` and season endpoints.
public struct Season: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let showId: String
    public let seasonNumber: Int
    public let name: String?
    public let overview: String?
    public let posterUrl: String?
    public let backdropUrl: String?
    public let year: Int?
    public let airDate: Int?
    public let needsReview: Bool

    private enum CodingKeys: String, CodingKey {
        case id, showId, seasonNumber, name, overview
        case posterUrl, backdropUrl, year, airDate, needsReview
    }

    public init(
        id: String,
        showId: String,
        seasonNumber: Int,
        name: String? = nil,
        overview: String? = nil,
        posterUrl: String? = nil,
        backdropUrl: String? = nil,
        year: Int? = nil,
        airDate: Int? = nil,
        needsReview: Bool = false
    ) {
        self.id = id
        self.showId = showId
        self.seasonNumber = seasonNumber
        self.name = name
        self.overview = overview
        self.posterUrl = posterUrl
        self.backdropUrl = backdropUrl
        self.year = year
        self.airDate = airDate
        self.needsReview = needsReview
    }

    /// Older server payloads predate `needs_review`; keep decoding them as
    /// not needing review instead of rejecting the season.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        showId = try container.decode(String.self, forKey: .showId)
        seasonNumber = try container.decode(Int.self, forKey: .seasonNumber)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        posterUrl = try container.decodeIfPresent(String.self, forKey: .posterUrl)
        backdropUrl = try container.decodeIfPresent(String.self, forKey: .backdropUrl)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        airDate = try container.decodeIfPresent(Int.self, forKey: .airDate)
        needsReview = try container.decodeIfPresent(Bool.self, forKey: .needsReview) ?? false
    }

    public var displayTitle: String {
        MediaFormatting.seasonTitle(seasonNumber: seasonNumber, name: name)
    }

    public var detailMetadata: [String] {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        return parts
    }

    public func detailMetadata(episodeCount: Int?, locale: Locale) -> [String] {
        var parts: [String] = []
        if let year {
            parts.append(year.formatted(.number.grouping(.never).locale(locale)))
        }
        if let episodeCount {
            let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
            parts.append(AppStrings.forLocale(appLocale).episodesCount(episodeCount))
        }
        return parts
    }
}

/// A TV season with its episode subtree, as carried by browse TV entries.
public struct SeasonEntry: Decodable, Sendable, Hashable, Identifiable {
    public let season: Season
    public let episodes: [MediaItem]

    public var id: String { season.id }

    public init(season: Season, episodes: [MediaItem]) {
        self.season = season
        self.episodes = episodes
    }
}

/// Lightweight show reference embedded in season detail.
public struct ShowSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public var displayTitle: String {
        title.trimmedNonEmpty ?? AppLanguage.strings.common.untitled
    }
}

/// `GET /api/v1/shows/{id}` -- a show with seasons and aggregated credits.
public struct ShowDetail: Decodable, Sendable, Hashable {
    public let show: Show
    public let seasons: [Season]
    public let cast: [CastSummary]
    public let crew: [CrewSummary]
    public let trailers: [TrailerSummary]
    public let companies: [CompanySummary]
    public let genres: [GenreSummary]

    public init(
        show: Show,
        seasons: [Season] = [],
        cast: [CastSummary] = [],
        crew: [CrewSummary] = [],
        trailers: [TrailerSummary] = [],
        companies: [CompanySummary] = [],
        genres: [GenreSummary] = []
    ) {
        self.show = show
        self.seasons = seasons
        self.cast = cast
        self.crew = crew
        self.trailers = trailers
        self.companies = companies
        self.genres = genres
    }
}

/// `GET /api/v1/seasons/{id}` -- a season with its parent show and credits.
public struct SeasonDetail: Decodable, Sendable, Hashable {
    public let season: Season
    public let show: ShowSummary
    public let cast: [CastSummary]
    public let crew: [CrewSummary]
    public let trailers: [TrailerSummary]
    public let genres: [GenreSummary]

    public init(
        season: Season,
        show: ShowSummary,
        cast: [CastSummary] = [],
        crew: [CrewSummary] = [],
        trailers: [TrailerSummary] = [],
        genres: [GenreSummary] = []
    ) {
        self.season = season
        self.show = show
        self.cast = cast
        self.crew = crew
        self.trailers = trailers
        self.genres = genres
    }
}

/// One entry in a detail screen's related-titles row.
public struct RelatedTitle: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case movie
        case show
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let year: Int?
    public let posterUrl: String?

    public init(
        id: String,
        kind: Kind,
        title: String,
        year: Int? = nil,
        posterUrl: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.year = year
        self.posterUrl = posterUrl
    }
}

/// Pure presentation helpers shared by every screen and testable without UI.
public enum MediaFormatting {
    /// Localized compact runtime: "1h 42m", "45m", "1 h 42 min" for positive
    /// minute counts. The legacy signature follows the selected app language.
    public static func runtimeText(minutes: Int?) -> String? {
        runtimeText(minutes: minutes, locale: AppLanguage.locale.foundationLocale)
    }

    public static func runtimeText(minutes: Int?, locale: Locale) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let hours = minutes / 60
        let remaining = minutes % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append(durationComponent(hours, unit: .hours, locale: locale))
        }
        if remaining > 0 {
            parts.append(durationComponent(remaining, unit: .minutes, locale: locale))
        }
        return parts.joined(separator: " ")
    }

    /// Localized episode code ("S1 E2", "T1 E2", "م1 ح2") for a valid pair.
    /// The legacy signature follows the selected app language.
    public static func episodeCode(season: Int?, episode: Int?) -> String? {
        episodeCode(season: season, episode: episode, locale: AppLanguage.locale.foundationLocale)
    }

    public static func episodeCode(season: Int?, episode: Int?, locale: Locale) -> String? {
        guard let season, let episode else { return nil }
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        return AppStrings.forLocale(appLocale).episodeCode(
            season: season,
            episode: episode,
            locale: locale
        )
    }

    /// Season name when the provider supplied one, else "Season N".
    public static func seasonTitle(seasonNumber: Int, name: String?) -> String {
        if let name = name?.trimmedNonEmpty { return name }
        return AppLanguage.strings.seasonNumber(seasonNumber)
    }

    /// Localized speed label such as "1.5×" (or "1,5×" in comma locales).
    public static func playbackSpeedText(_ rate: Double, locale: Locale) -> String {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        let value = rate.formatted(
            .number
                .precision(.fractionLength(0...2))
                .locale(locale)
        )
        return AppStrings.forLocale(appLocale).playbackSpeedValue(value)
    }

    /// Localized subtitle sync offset label such as "0.0s", "+0.5s" or
    /// "−1.0 s" with the locale's decimal separator and unit. Positive values
    /// shift cues earlier.
    public static func subtitleOffsetText(_ seconds: Double, locale: Locale) -> String {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        let clamped = SubtitleTiming.clamp(seconds)
        let magnitude = abs(clamped).formatted(
            .number
                .precision(.fractionLength(1))
                .locale(locale)
        )
        let value = AppStrings.forLocale(appLocale).subtitleOffset(magnitude)
        if clamped > 0 { return "+" + value }
        if clamped < 0 { return "−" + value }
        return value
    }

    /// Localized preferred resolution label such as "Prefer up to 720p".
    public static func qualityCapTitle(_ cap: PlaybackQualityCap, locale: Locale) -> String {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        return AppStrings.forLocale(appLocale).qualityUpTo(cap.tierName)
    }

    /// Localized preferred bitrate for a quality cap, using the verified server
    /// bandwidth in Mbps with one fractional digit. AVPlayer treats
    /// `preferredPeakBitRate` as a preference, not a guaranteed transfer rate.
    public static func qualityCapDetail(_ cap: PlaybackQualityCap, locale: Locale) -> String {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        let value = (cap.peakBitRate / 1_000_000).formatted(
            .number
                .precision(.fractionLength(1))
                .locale(locale)
        )
        return AppStrings.forLocale(appLocale).qualityPreferredBitrate(value)
    }

    /// Ordered metadata chips for a detail hero, omitting unknown values.
    public static func metadata(
        year: Int?,
        contentRating: String?,
        runtimeMinutes: Int?
    ) -> [String] {
        metadata(
            year: year,
            contentRating: contentRating,
            runtimeMinutes: runtimeMinutes,
            locale: AppLanguage.locale.foundationLocale
        )
    }

    public static func metadata(
        year: Int?,
        contentRating: String?,
        runtimeMinutes: Int?,
        locale: Locale
    ) -> [String] {
        var parts: [String] = []
        if let year {
            parts.append(year.formatted(.number.grouping(.never).locale(locale)))
        }
        if let rating = contentRating?.trimmedNonEmpty { parts.append(rating) }
        if let runtime = runtimeText(minutes: runtimeMinutes, locale: locale) { parts.append(runtime) }
        return parts
    }

    private static func durationComponent(
        _ value: Int,
        unit: UnitDuration,
        locale: Locale
    ) -> String {
        Measurement(value: Double(value), unit: unit)
            .formatted(
                .measurement(
                    width: .narrow,
                    usage: .asProvided,
                    numberFormatStyle: .number.precision(.fractionLength(0))
                )
                .locale(locale)
            )
    }

    /// Compact clock label: "12:34" under an hour, "1:02:03" otherwise.
    public static func clockText(seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        guard let total = Int(exactly: seconds.rounded(.down)),
              total <= Int(Int32.max)
        else { return "0:00" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remaining = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remaining)
        }
        return String(format: "%d:%02d", minutes, remaining)
    }

    /// One or two uppercase initials for a person's name, or "?".
    public static func initials(for name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let letters = words.prefix(2).compactMap { $0.first.map(String.init) }
        let result = letters.joined().uppercased()
        return result.isEmpty ? "?" : result
    }

    /// Probe duration rounded to minutes like the WebUI sidebar. Returns nil
    /// for missing, non-positive or non-finite durations.
    public static func probeRuntimeMinutes(seconds: Double?) -> Int? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let minutes = (seconds / 60).rounded()
        guard let value = Int(exactly: minutes), value > 0 else { return nil }
        return value
    }

    /// Upper-cased media container extension derived from the item path, or
    /// nil when the path has no usable extension.
    public static func containerLabel(path: String?) -> String? {
        guard let path = path?.trimmedNonEmpty else { return nil }
        let components = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard let last = components.last,
              let dot = last.lastIndex(of: "."),
              dot != last.startIndex
        else { return nil }
        let extensionText = String(last[last.index(after: dot)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return extensionText.isEmpty ? nil : extensionText.uppercased()
    }

    /// Localized rating with optional vote count, for example
    /// "8.1 / 10 (1,200 votes)".
    public static func ratingVotesText(
        rating: Double?,
        voteCount: Int?,
        locale: Locale
    ) -> String? {
        guard let rating, rating.isFinite else { return nil }
        let strings = strings(for: locale)
        let value = strings.ratingValue(rating, locale: locale)
        guard let voteCount, voteCount >= 0 else { return value }
        return "\(value) (\(strings.voteCount(voteCount, locale: locale)))"
    }

    /// Localized 0...100 Mariner score rounded to a whole number.
    public static func marinerScoreText(_ score: Double?, locale: Locale) -> String? {
        guard let score, score.isFinite else { return nil }
        guard let rounded = Int(exactly: score.rounded()) else { return nil }
        return strings(for: locale).marinerScoreValue(rounded, locale: locale)
    }

    /// Localized USD amount matching the WebUI: compact above one million,
    /// standard below. Null stays absent.
    public static func currencyText(_ value: Int?, locale: Locale) -> String? {
        guard let value else { return nil }
        if value.magnitude >= 1_000_000 {
            return value.formatted(
                .currency(code: "USD")
                    .notation(.compactName)
                    .precision(.fractionLength(0...1))
                    .locale(locale)
            )
        }
        return value.formatted(
            .currency(code: "USD")
                .precision(.fractionLength(0...2))
                .locale(locale)
        )
    }

    /// Viewer-locale language name for a BCP 47-ish code, falling back to the
    /// server value when the locale has no display name.
    public static func languageName(_ code: String?, locale: Locale) -> String? {
        guard let code = code?.trimmedNonEmpty else { return nil }
        return locale.localizedString(forLanguageCode: code)?.trimmedNonEmpty ?? code
    }

    /// Viewer-locale region name for an uppercase country/region code,
    /// falling back to the normalized code.
    public static func regionName(_ code: String?, locale: Locale) -> String? {
        guard let code = code?.trimmedNonEmpty else { return nil }
        let normalized = code.uppercased()
        return locale.localizedString(forRegionCode: normalized)?.trimmedNonEmpty ?? normalized
    }

    /// Metadata provider display name matching the WebUI's known provider map
    /// and title-cased fallback.
    public static func providerName(_ provider: String?) -> String? {
        guard let provider = provider?.trimmedNonEmpty else { return nil }
        if let known = providerLabels[provider.lowercased()] { return known }
        return provider
            .split(whereSeparator: \.isWhitespace)
            .map { word -> String in
                let lower = word.lowercased()
                if lower == "tv" { return "TV" }
                guard let first = word.first else { return String(word) }
                return String(first).uppercased() + word.dropFirst().lowercased()
            }
            .joined(separator: " ")
    }

    private static func strings(for locale: Locale) -> AppStrings {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        return AppStrings.forLocale(appLocale)
    }

    private static let providerLabels: [String: String] = [
        "tmdb": "TMDb",
        "itunes": "iTunes",
        "tvmaze": "TVmaze",
        "tvdb": "TVDB",
        "musicbrainz": "MusicBrainz",
    ]
}
