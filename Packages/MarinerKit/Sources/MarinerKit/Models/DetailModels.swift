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

    public init(
        id: String,
        showId: String,
        seasonNumber: Int,
        name: String? = nil,
        overview: String? = nil,
        posterUrl: String? = nil,
        backdropUrl: String? = nil,
        year: Int? = nil,
        airDate: Int? = nil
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
    }

    public var displayTitle: String {
        MediaFormatting.seasonTitle(seasonNumber: seasonNumber, name: name)
    }

    public var detailMetadata: [String] {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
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

/// Pure presentation helpers shared by every screen and testable without UI.
public enum MediaFormatting {
    /// "1h 42m", "45m", or "2h" for positive minute counts.
    public static func runtimeText(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let hours = minutes / 60
        let remaining = minutes % 60
        if hours > 0 && remaining > 0 { return "\(hours)h \(remaining)m" }
        if hours > 0 { return "\(hours)h" }
        return "\(minutes)m"
    }

    /// "S1 E2" for a valid season/episode pair.
    public static func episodeCode(season: Int?, episode: Int?) -> String? {
        guard let season, let episode else { return nil }
        return "S\(season) E\(episode)"
    }

    /// Season name when the provider supplied one, else "Season N".
    public static func seasonTitle(seasonNumber: Int, name: String?) -> String {
        if let name = name?.trimmedNonEmpty { return name }
        return AppLanguage.strings.seasonNumber(seasonNumber)
    }

    /// Ordered metadata chips for a detail hero, omitting unknown values.
    public static func metadata(
        year: Int?,
        contentRating: String?,
        runtimeMinutes: Int?
    ) -> [String] {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let rating = contentRating?.trimmedNonEmpty { parts.append(rating) }
        if let runtime = runtimeText(minutes: runtimeMinutes) { parts.append(runtime) }
        return parts
    }

    /// Compact clock label: "12:34" under an hour, "1:02:03" otherwise.
    public static func clockText(seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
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
}
