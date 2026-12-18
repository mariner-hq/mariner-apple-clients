import Foundation

/// One video spotlight selected from the home feed. Mirrors the server WebUI
/// `selectHomeSpotlight` priority: playable continue watching, then playable
/// up next, then an eligible featured entry rotated by UTC day.
public enum HomeSpotlight: Sendable, Equatable {
    case resume(MediaItem)
    case next(MediaItem)
    case featured(LibraryEntry)
    case empty

    public var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }

    /// The item shown with resume progress or as the next episode to play.
    public var item: MediaItem? {
        switch self {
        case let .resume(item), let .next(item):
            return item
        case .featured, .empty:
            return nil
        }
    }
}

public extension HomeResponse {
    /// Seconds in one UTC calendar day used by the daily featured rotation.
    static let spotlightDayLength: Double = 86_400

    /// Whole UTC days since 1970-01-01, matching the WebUI `Date.now()` day
    /// index independently of the device's time zone and daylight saving.
    static func spotlightDay(for date: Date) -> Int64 {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return 0 }
        let day = floor(seconds / spotlightDayLength)
        return Int64(exactly: day) ?? (day < 0 ? Int64.min : Int64.max)
    }

    /// Home feed with music surfaces removed. Video row order is preserved,
    /// and mixed recently-added rows keep only their video entries.
    var videoFeed: HomeResponse {
        let musicLibraries = Set(libraries.filter { $0.type == "music" }.map(\.id))
        func isVideoItem(_ item: MediaItem) -> Bool {
            !musicLibraries.contains(item.libraryId)
        }
        func isVideoEntry(_ entry: LibraryEntry) -> Bool {
            if case .music = entry { return false }
            return true
        }
        let recentRows = recentlyAdded.compactMap { row -> HomeLibraryRow? in
            guard row.library.type != "music" else { return nil }
            return HomeLibraryRow(
                library: row.library,
                recentlyAdded: row.recentlyAdded.filter(isVideoEntry)
            )
        }
        return HomeResponse(
            libraries: libraries.filter { $0.type != "music" },
            featured: featured.filter(isVideoEntry),
            continueWatching: continueWatching.filter(isVideoItem),
            upNext: upNext.filter(isVideoItem),
            favorites: favorites.filter(isVideoItem),
            recentlyAdded: recentRows
        )
    }

    /// Selects the spotlight for a UTC day index. Selection is pure so tests
    /// and platform shells decide the day without global timers.
    func spotlight(day: Int64) -> HomeSpotlight {
        let libraryTypes = libraries.reduce(into: [String: String]()) { types, library in
            types[library.id] = library.type
        }
        func isVideo(_ item: MediaItem) -> Bool {
            guard item.missingSince == nil else { return false }
            let type = libraryTypes[item.libraryId]
            return type == "movie" || type == "tv"
        }

        if let resume = continueWatching.first(where: { isVideo($0) && $0.progressFraction != nil }) {
            return .resume(resume)
        }
        if let next = upNext.first(where: isVideo) {
            return .next(next)
        }
        let eligibleFeatured = featured.filter { entry in
            switch entry {
            case .tv:
                return true
            case let .movie(item):
                return isVideo(item)
            case .music:
                return false
            }
        }
        guard !eligibleFeatured.isEmpty else { return .empty }
        let index = Self.rotationIndex(day: day, count: eligibleFeatured.count)
        return .featured(eligibleFeatured[index])
    }

    /// Selects the spotlight for an instant using its UTC day.
    func spotlight(at date: Date) -> HomeSpotlight {
        spotlight(day: Self.spotlightDay(for: date))
    }

    private static func rotationIndex(day: Int64, count: Int) -> Int {
        let remainder = day % Int64(count)
        let normalized = remainder < 0 ? remainder + Int64(count) : remainder
        return Int(normalized)
    }
}
