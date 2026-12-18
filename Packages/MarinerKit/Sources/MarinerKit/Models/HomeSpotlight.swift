import Foundation

/// One video spotlight selected from the home feed. Mirrors the server WebUI
/// `selectHomeSpotlight` priority: playable continue watching, then playable
/// up next, then an eligible featured entry rotated by UTC day.
public struct HomeSpotlight: Sendable, Equatable {
    public let resume: MediaItem?
    public let next: MediaItem?
    public let featured: LibraryEntry?

    public init(
        resume: MediaItem? = nil,
        next: MediaItem? = nil,
        featured: LibraryEntry? = nil
    ) {
        self.resume = resume
        self.next = next
        self.featured = featured
    }

    public var isEmpty: Bool {
        resume == nil && next == nil && featured == nil
    }

    /// The item shown with resume progress or as the next episode to play.
    public var item: MediaItem? {
        resume ?? next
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
        return Int64(floor(seconds / spotlightDayLength))
    }

    /// Home feed with music surfaces removed, mirroring WebUI `videoFeed` when
    /// the music surface is disabled. Video row order is preserved.
    var videoFeed: HomeResponse {
        let musicLibraries = Set(libraries.filter { $0.type == "music" }.map(\.id))
        func isVideo(_ item: MediaItem) -> Bool {
            !musicLibraries.contains(item.libraryId)
        }
        return HomeResponse(
            libraries: libraries.filter { $0.type != "music" },
            featured: featured.filter { entry in
                if case .music = entry { return false }
                return true
            },
            continueWatching: continueWatching.filter(isVideo),
            upNext: upNext,
            favorites: favorites.filter(isVideo),
            recentlyAdded: recentlyAdded.filter { $0.library.type != "music" }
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

        let resume = continueWatching.first { isVideo($0) && $0.progressFraction != nil }
        let next = resume == nil ? upNext.first(where: isVideo) : nil
        let eligibleFeatured: [LibraryEntry]
        if resume == nil, next == nil {
            eligibleFeatured = featured.filter { entry in
                switch entry {
                case .tv:
                    return true
                case let .movie(item):
                    return isVideo(item)
                case .music:
                    return false
                }
            }
        } else {
            eligibleFeatured = []
        }
        let selectedFeatured: LibraryEntry?
        if eligibleFeatured.isEmpty {
            selectedFeatured = nil
        } else {
            let index = Self.rotationIndex(day: day, count: eligibleFeatured.count)
            selectedFeatured = eligibleFeatured[index]
        }
        return HomeSpotlight(resume: resume, next: next, featured: selectedFeatured)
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
