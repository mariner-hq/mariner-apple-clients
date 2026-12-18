import Foundation

// Models mirror the generated OpenAPI shapes for the endpoints this client
// consumes. Fields the client does not read yet are intentionally omitted:
// synthesized Codable ignores unknown JSON keys, so the server can add fields
// without breaking the client.

/// A library the signed-in viewer can access.
public struct MediaLibrary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let type: String
    public let path: String
    public let scanStatus: String
    public let itemCount: Int
    public let lastScanAt: Int?

    public init(
        id: String,
        name: String,
        type: String,
        path: String = "",
        scanStatus: String = "idle",
        itemCount: Int = 0,
        lastScanAt: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.path = path
        self.scanStatus = scanStatus
        self.itemCount = itemCount
        self.lastScanAt = lastScanAt
    }

    public var kindLabel: String {
        let types = AppLanguage.strings.libraryTypes
        switch type {
        case "movie": return types.movie
        case "tv": return types.tv
        case "music": return types.music
        case "other": return types.other
        default: return type.capitalized
        }
    }
}

public struct GenreSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct CompanySummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let slug: String?

    public init(id: String, name: String, slug: String? = nil) {
        self.id = id
        self.name = name
        self.slug = slug
    }
}

public struct CastSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let personId: String
    public let name: String
    public let characterName: String?
    public let billingOrder: Int?
    public let headshotUrl: String?

    public init(
        id: String,
        personId: String,
        name: String,
        characterName: String? = nil,
        billingOrder: Int? = nil,
        headshotUrl: String? = nil
    ) {
        self.id = id
        self.personId = personId
        self.name = name
        self.characterName = characterName
        self.billingOrder = billingOrder
        self.headshotUrl = headshotUrl
    }
}

public struct CrewSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let personId: String
    public let name: String
    public let job: String
    public let headshotUrl: String?

    public init(
        id: String,
        personId: String,
        name: String,
        job: String,
        headshotUrl: String? = nil
    ) {
        self.id = id
        self.personId = personId
        self.name = name
        self.job = job
        self.headshotUrl = headshotUrl
    }
}

public struct TrailerSummary: Decodable, Sendable, Hashable {
    public let isOfficial: Bool
    public let kind: String?
    public let name: String?
    public let site: String?
    public let url: String?

    public init(
        isOfficial: Bool,
        kind: String? = nil,
        name: String? = nil,
        site: String? = nil,
        url: String? = nil
    ) {
        self.isOfficial = isOfficial
        self.kind = kind
        self.name = name
        self.site = site
        self.url = url
    }
}

/// A playback item (movie, episode, or music track) with its effective
/// metadata merged in.
public struct MediaItem: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let libraryId: String
    public let title: String?
    public let year: Int?
    public let overview: String?
    public let posterUrl: String?
    public let backdropUrl: String?
    public let positionSeconds: Double?
    public let durationSeconds: Double?
    public let episodeNumber: Int?
    public let seasonNumber: Int?
    public let showTitle: String?
    public let seasonId: String?
    public let albumId: String?
    public let contentRating: String?
    public let runtime: Int?
    public let missingSince: Int?
    public let favorited: Bool
    public let genres: [GenreSummary]?
    public let cast: [CastSummary]?
    public let crew: [CrewSummary]?
    public let tagline: String?
    public let releaseDate: String?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let marinerScore: Double?
    public let marinerPopularity: Double?
    public let originalLanguage: String?
    public let originalCountry: String?
    public let status: String?
    public let budget: Int?
    public let revenue: Int?
    public let companies: [CompanySummary]?
    public let trailers: [TrailerSummary]?

    public init(
        id: String,
        libraryId: String,
        title: String? = nil,
        year: Int? = nil,
        overview: String? = nil,
        posterUrl: String? = nil,
        backdropUrl: String? = nil,
        positionSeconds: Double? = nil,
        durationSeconds: Double? = nil,
        episodeNumber: Int? = nil,
        seasonNumber: Int? = nil,
        showTitle: String? = nil,
        seasonId: String? = nil,
        albumId: String? = nil,
        contentRating: String? = nil,
        runtime: Int? = nil,
        missingSince: Int? = nil,
        favorited: Bool = false,
        genres: [GenreSummary]? = nil,
        cast: [CastSummary]? = nil,
        crew: [CrewSummary]? = nil,
        tagline: String? = nil,
        releaseDate: String? = nil,
        voteAverage: Double? = nil,
        voteCount: Int? = nil,
        marinerScore: Double? = nil,
        marinerPopularity: Double? = nil,
        originalLanguage: String? = nil,
        originalCountry: String? = nil,
        status: String? = nil,
        budget: Int? = nil,
        revenue: Int? = nil,
        companies: [CompanySummary]? = nil,
        trailers: [TrailerSummary]? = nil
    ) {
        self.id = id
        self.libraryId = libraryId
        self.title = title
        self.year = year
        self.overview = overview
        self.posterUrl = posterUrl
        self.backdropUrl = backdropUrl
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.episodeNumber = episodeNumber
        self.seasonNumber = seasonNumber
        self.showTitle = showTitle
        self.seasonId = seasonId
        self.albumId = albumId
        self.contentRating = contentRating
        self.runtime = runtime
        self.missingSince = missingSince
        self.favorited = favorited
        self.genres = genres
        self.cast = cast
        self.crew = crew
        self.tagline = tagline
        self.releaseDate = releaseDate
        self.voteAverage = voteAverage
        self.voteCount = voteCount
        self.marinerScore = marinerScore
        self.marinerPopularity = marinerPopularity
        self.originalLanguage = originalLanguage
        self.originalCountry = originalCountry
        self.status = status
        self.budget = budget
        self.revenue = revenue
        self.companies = companies
        self.trailers = trailers
    }

    public var displayTitle: String {
        if let title = title?.trimmedNonEmpty { return title }
        if let showTitle = showTitle?.trimmedNonEmpty { return showTitle }
        return AppLanguage.strings.common.untitled
    }

    /// "S1 E4 · Show" for episodes, year for movies, nil when unknown.
    public var contextLabel: String? {
        contextLabel(locale: AppLanguage.locale.foundationLocale)
    }

    public func contextLabel(locale: Locale) -> String? {
        var parts: [String] = []
        if let code = MediaFormatting.episodeCode(
            season: seasonNumber,
            episode: episodeNumber,
            locale: locale
        ) {
            parts.append(code)
        }
        if seasonNumber != nil || episodeNumber != nil,
           let showTitle = showTitle?.trimmedNonEmpty {
            parts.append(showTitle)
        } else if let year {
            parts.append(year.formatted(.number.grouping(.never).locale(locale)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Fraction [0, 1] of a valid in-progress position, nil when unusable.
    public var progressFraction: Double? {
        guard let position = positionSeconds, position.isFinite, position > 0,
              let duration = durationSeconds, duration.isFinite, duration > position
        else { return nil }
        return min(max(position / duration, 0), 1)
    }

    public var remainingSeconds: Double? {
        guard let position = positionSeconds, position.isFinite, position > 0,
              let duration = durationSeconds, duration.isFinite, duration > position
        else { return nil }
        return duration - position
    }

    /// Human-facing metadata chips for the detail hero (year, rating, runtime).
    public var detailMetadata: [String] {
        detailMetadata(showingRating: true)
    }

    public func detailMetadata(showingRating: Bool) -> [String] {
        detailMetadata(
            showingRating: showingRating,
            locale: AppLanguage.locale.foundationLocale
        )
    }

    public func detailMetadata(showingRating: Bool, locale: Locale) -> [String] {
        MediaFormatting.metadata(
            year: year,
            contentRating: showingRating ? contentRating : nil,
            runtimeMinutes: runtime,
            locale: locale
        )
    }
}

/// A TV show as exposed by the API.
public struct Show: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let libraryId: String
    public let title: String
    public let year: Int?
    public let overview: String?
    public let posterUrl: String?
    public let backdropUrl: String?
    public let contentRating: String?
    public let status: String?
    public let originalLanguage: String?
    public let originalCountry: String?
    public let originalNetwork: String?
    public let averageRuntime: Int?
    public let firstAired: Int?
    public let lastAired: Int?
    public let nextAired: Int?
    public let marinerScore: Double?
    public let marinerPopularity: Double?

    public init(
        id: String,
        libraryId: String,
        title: String,
        year: Int? = nil,
        overview: String? = nil,
        posterUrl: String? = nil,
        backdropUrl: String? = nil,
        contentRating: String? = nil,
        status: String? = nil,
        originalLanguage: String? = nil,
        originalCountry: String? = nil,
        originalNetwork: String? = nil,
        averageRuntime: Int? = nil,
        firstAired: Int? = nil,
        lastAired: Int? = nil,
        nextAired: Int? = nil,
        marinerScore: Double? = nil,
        marinerPopularity: Double? = nil
    ) {
        self.id = id
        self.libraryId = libraryId
        self.title = title
        self.year = year
        self.overview = overview
        self.posterUrl = posterUrl
        self.backdropUrl = backdropUrl
        self.contentRating = contentRating
        self.status = status
        self.originalLanguage = originalLanguage
        self.originalCountry = originalCountry
        self.originalNetwork = originalNetwork
        self.averageRuntime = averageRuntime
        self.firstAired = firstAired
        self.lastAired = lastAired
        self.nextAired = nextAired
        self.marinerScore = marinerScore
        self.marinerPopularity = marinerPopularity
    }

    public var displayTitle: String {
        title.trimmedNonEmpty ?? AppLanguage.strings.common.untitled
    }

    /// Human-facing metadata chips for the detail hero.
    public var detailMetadata: [String] {
        detailMetadata(showingRating: true)
    }

    public func detailMetadata(showingRating: Bool) -> [String] {
        detailMetadata(
            showingRating: showingRating,
            locale: AppLanguage.locale.foundationLocale
        )
    }

    public func detailMetadata(showingRating: Bool, locale: Locale) -> [String] {
        var parts: [String] = []
        if let year {
            parts.append(year.formatted(.number.grouping(.never).locale(locale)))
        }
        if showingRating, let contentRating = contentRating?.trimmedNonEmpty { parts.append(contentRating) }
        if let status = status?.trimmedNonEmpty { parts.append(status) }
        if let runtime = MediaFormatting.runtimeText(minutes: averageRuntime, locale: locale) {
            parts.append(runtime)
        }
        if let network = originalNetwork?.trimmedNonEmpty { parts.append(network) }
        return parts
    }
}

/// A structured, type-tagged library entry: `movie`, `music`, or `tv`.
public enum LibraryEntry: Decodable, Sendable, Hashable, Identifiable {
    case movie(MediaItem)
    case music(MediaItem)
    case tv(show: Show, seasons: [SeasonEntry])

    private enum CodingKeys: String, CodingKey {
        case kind
        case item
        case show
        case seasons
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "movie":
            self = .movie(try container.decode(MediaItem.self, forKey: .item))
        case "music":
            self = .music(try container.decode(MediaItem.self, forKey: .item))
        case "tv":
            self = .tv(
                show: try container.decode(Show.self, forKey: .show),
                seasons: try container.decode([SeasonEntry].self, forKey: .seasons)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unknown library entry kind: \(kind)"
            )
        }
    }

    public var id: String {
        switch self {
        case let .movie(item), let .music(item): item.id
        case let .tv(show, _): show.id
        }
    }

    public var displayTitle: String {
        switch self {
        case let .movie(item), let .music(item): item.displayTitle
        case let .tv(show, _): show.displayTitle
        }
    }

    public var year: Int? {
        switch self {
        case let .movie(item), let .music(item): item.year
        case let .tv(show, _): show.year
        }
    }

    public var posterUrl: String? {
        switch self {
        case let .movie(item), let .music(item): item.posterUrl
        case let .tv(show, _): show.posterUrl
        }
    }

    public var backdropUrl: String? {
        switch self {
        case let .movie(item), let .music(item): item.backdropUrl
        case let .tv(show, _): show.backdropUrl
        }
    }

    public var overview: String? {
        switch self {
        case let .movie(item), let .music(item): item.overview
        case let .tv(show, _): show.overview
        }
    }
}

/// One library's "recently added" home row.
public struct HomeLibraryRow: Decodable, Sendable, Hashable, Identifiable {
    public let library: MediaLibrary
    public let recentlyAdded: [LibraryEntry]

    public init(library: MediaLibrary, recentlyAdded: [LibraryEntry]) {
        self.library = library
        self.recentlyAdded = recentlyAdded
    }

    public var id: String { library.id }
}

/// The complete home feed returned by `GET /api/v1/home` in one request.
public struct HomeResponse: Decodable, Sendable, Hashable {
    public let libraries: [MediaLibrary]
    public let featured: [LibraryEntry]
    public let continueWatching: [MediaItem]
    public let upNext: [MediaItem]
    public let favorites: [MediaItem]
    public let recentlyAdded: [HomeLibraryRow]

    public init(
        libraries: [MediaLibrary] = [],
        featured: [LibraryEntry] = [],
        continueWatching: [MediaItem] = [],
        upNext: [MediaItem] = [],
        favorites: [MediaItem] = [],
        recentlyAdded: [HomeLibraryRow] = []
    ) {
        self.libraries = libraries
        self.featured = featured
        self.continueWatching = continueWatching
        self.upNext = upNext
        self.favorites = favorites
        self.recentlyAdded = recentlyAdded
    }

    public var hasLibraries: Bool { !libraries.isEmpty }
    public var hasItems: Bool { libraries.contains { $0.itemCount > 0 } }

    /// First playable in-progress video with a usable position.
    public var spotlightItem: MediaItem? {
        spotlight(at: Date()).resume
    }

    /// The selected featured show for the current UTC day, when one is shown.
    public var spotlightShow: Show? {
        guard let featured = spotlight(at: Date()).featured,
              case let .tv(show, _) = featured else { return nil }
        return show
    }

    /// The selected featured movie for the current UTC day, when one is shown.
    public var spotlightFeaturedItem: MediaItem? {
        guard let featured = spotlight(at: Date()).featured,
              case let .movie(item) = featured else { return nil }
        return item
    }
}
