import Foundation

public extension MediaItem {
    /// Portrait card art: poster first, then landscape backdrop when the
    /// server omitted a poster.
    var cardArtworkPath: String? {
        posterUrl?.trimmedNonEmpty ?? backdropUrl?.trimmedNonEmpty
    }

    /// Wide card art: backdrop first, then poster.
    var wideArtworkPath: String? {
        backdropUrl?.trimmedNonEmpty ?? posterUrl?.trimmedNonEmpty
    }
}

/// Compact, server-derived metadata for an item referenced by a local
/// download or local-only Continue Watching card. It keeps only the fields
/// needed for card identity, art and honest resume metadata instead of
/// retaining the full item-detail response (credits, trailers, companies).
public struct LocalItemMetadata: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let libraryId: String
    public let title: String?
    public let year: Int?
    public let contentRating: String?
    public let runtime: Int?
    public let episodeNumber: Int?
    public let seasonNumber: Int?
    public let showTitle: String?
    public let seasonId: String?
    public let albumId: String?
    public let posterUrl: String?
    public let backdropUrl: String?
    public let missingSince: Int?

    public init(item: MediaItem) {
        id = item.id
        libraryId = item.libraryId
        title = item.title
        year = item.year
        contentRating = item.contentRating
        runtime = item.runtime
        episodeNumber = item.episodeNumber
        seasonNumber = item.seasonNumber
        showTitle = item.showTitle
        seasonId = item.seasonId
        albumId = item.albumId
        posterUrl = item.posterUrl
        backdropUrl = item.backdropUrl
        missingSince = item.missingSince
    }

    public init(
        id: String,
        libraryId: String = "",
        title: String? = nil,
        year: Int? = nil,
        contentRating: String? = nil,
        runtime: Int? = nil,
        episodeNumber: Int? = nil,
        seasonNumber: Int? = nil,
        showTitle: String? = nil,
        seasonId: String? = nil,
        albumId: String? = nil,
        posterUrl: String? = nil,
        backdropUrl: String? = nil,
        missingSince: Int? = nil
    ) {
        self.id = id
        self.libraryId = libraryId
        self.title = title
        self.year = year
        self.contentRating = contentRating
        self.runtime = runtime
        self.episodeNumber = episodeNumber
        self.seasonNumber = seasonNumber
        self.showTitle = showTitle
        self.seasonId = seasonId
        self.albumId = albumId
        self.posterUrl = posterUrl
        self.backdropUrl = backdropUrl
        self.missingSince = missingSince
    }

    /// False when the server response carried neither a title nor a show
    /// context; callers keep the trusted local download title then.
    public var hasDisplayTitle: Bool {
        title?.trimmedNonEmpty != nil || showTitle?.trimmedNonEmpty != nil
    }

    public var displayTitle: String {
        if let title = title?.trimmedNonEmpty { return title }
        if let showTitle = showTitle?.trimmedNonEmpty { return showTitle }
        return AppLanguage.strings.common.untitled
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

    public func detailMetadata(showingRating: Bool, locale: Locale) -> [String] {
        MediaFormatting.metadata(
            year: year,
            contentRating: showingRating ? contentRating : nil,
            runtimeMinutes: runtime,
            locale: locale
        )
    }

    public var cardArtworkPath: String? {
        posterUrl?.trimmedNonEmpty ?? backdropUrl?.trimmedNonEmpty
    }

    public var wideArtworkPath: String? {
        backdropUrl?.trimmedNonEmpty ?? posterUrl?.trimmedNonEmpty
    }
}

public extension HomeResponse {
    /// Finds an existing current-session media item by exact identity across
    /// the already loaded video feed rows. Used to reuse present metadata
    /// without a new request.
    func mediaItem(id: String) -> MediaItem? {
        for item in continueWatching where item.id == id { return item }
        for item in upNext where item.id == id { return item }
        for item in favorites where item.id == id { return item }
        for entry in featured {
            switch entry {
            case let .movie(item), let .music(item):
                if item.id == id { return item }
            case .tv:
                continue
            }
        }
        for row in recentlyAdded {
            for entry in row.recentlyAdded {
                switch entry {
                case let .movie(item), let .music(item):
                    if item.id == id { return item }
                case .tv:
                    continue
                }
            }
        }
        return nil
    }
}
