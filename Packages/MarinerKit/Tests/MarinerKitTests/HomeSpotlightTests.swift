import Foundation
import Testing
@testable import MarinerKit

private let movieLibrary = MediaLibrary(id: "movies", name: "Movies", type: "movie")
private let tvLibrary = MediaLibrary(id: "tv", name: "Shows", type: "tv")
private let musicLibrary = MediaLibrary(id: "music", name: "Music", type: "music")

private func item(
    _ id: String,
    library: String = "movies",
    position: Double? = nil,
    duration: Double? = nil,
    missing: Int? = nil,
    episode: Int? = nil,
    season: Int? = nil,
    show: String? = nil
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: library,
        title: id,
        positionSeconds: position,
        durationSeconds: duration,
        episodeNumber: episode,
        seasonNumber: season,
        showTitle: show,
        missingSince: missing
    )
}

private func movieEntry(
    _ id: String,
    library: String = "movies",
    missing: Int? = nil
) -> LibraryEntry {
    .movie(item(id, library: library, missing: missing))
}

private func musicEntry(_ id: String, library: String = "music") -> LibraryEntry {
    .music(item(id, library: library))
}

private func tvEntry(_ id: String, library: String = "tv") -> LibraryEntry {
    .tv(show: Show(id: id, libraryId: library, title: id), seasons: [])
}

private func feed(
    libraries: [MediaLibrary] = [movieLibrary, tvLibrary, musicLibrary],
    featured: [LibraryEntry] = [],
    continueWatching: [MediaItem] = [],
    upNext: [MediaItem] = [],
    favorites: [MediaItem] = [],
    recentlyAdded: [HomeLibraryRow] = []
) -> HomeResponse {
    HomeResponse(
        libraries: libraries,
        featured: featured,
        continueWatching: continueWatching,
        upNext: upNext,
        favorites: favorites,
        recentlyAdded: recentlyAdded
    )
}

private extension HomeSpotlight {
    var resumeID: String? {
        guard case let .resume(item) = self else { return nil }
        return item.id
    }

    var nextID: String? {
        guard case let .next(item) = self else { return nil }
        return item.id
    }

    var featuredID: String? {
        guard case let .featured(entry) = self else { return nil }
        return entry.id
    }
}

@Suite("Home spotlight selection")
struct HomeSpotlightTests {
    @Test("rotates the default featured pick at UTC midnight")
    func rotatesAtUTCMidnight() {
        let pool = feed(featured: [movieEntry("one"), movieEntry("two")])
        let beforeMidnight = Date(timeIntervalSince1970: 86_399.999)
        let midnight = Date(timeIntervalSince1970: 86_400)

        #expect(HomeResponse.spotlightDay(for: beforeMidnight) == 0)
        #expect(HomeResponse.spotlightDay(for: midnight) == 1)
        #expect(pool.spotlight(at: beforeMidnight).featuredID == "one")
        #expect(pool.spotlight(at: midnight).featuredID == "two")
    }

    @Test("uses one daily pick across the combined featured pool")
    func rotatesCombinedFeaturedPool() {
        let pool = feed(featured: [movieEntry("one"), tvEntry("show"), movieEntry("two")])
        #expect(pool.spotlight(day: 0).featuredID == "one")
        #expect(pool.spotlight(day: 1).featuredID == "show")
        #expect(pool.spotlight(day: 2).featuredID == "two")
        #expect(pool.spotlight(day: 3).featuredID == "one")
        #expect(pool.spotlight(day: -1).featuredID == "two")
    }

    @Test("keeps the UTC day index stable across year and time zone boundaries")
    func UTCYearBoundary() {
        let beforeNewYear = Date(timeIntervalSince1970: 1_735_689_599.999)
        let newYear = Date(timeIntervalSince1970: 1_735_689_600)
        #expect(HomeResponse.spotlightDay(for: beforeNewYear) == 20_088)
        #expect(HomeResponse.spotlightDay(for: newYear) == 20_089)
        #expect(HomeResponse.spotlightDay(for: newYear.addingTimeInterval(86_400)) == 20_090)
        #expect(HomeResponse.spotlightDay(for: Date(timeIntervalSince1970: -0.001)) == -1)
        #expect(HomeResponse.spotlightDay(for: Date(timeIntervalSince1970: .infinity)) == 0)
        #expect(HomeResponse.spotlightDay(for: Date(timeIntervalSince1970: 1e300)) == Int64.max)
        #expect(HomeResponse.spotlightDay(for: Date(timeIntervalSince1970: -1e300)) == Int64.min)

        let pool = feed(featured: [movieEntry("one"), movieEntry("two")])
        #expect(pool.spotlight(day: .max).featuredID == "two")
        #expect(pool.spotlight(day: .min).featuredID == "one")
    }

    @Test("separates music from video and preserves the server resume order")
    func preservesResumeOrderAndExcludesMusic() {
        let cursor = (position: 30.0, duration: 90.0)
        let song = item("song", library: "music", position: cursor.position, duration: cursor.duration)
        let missing = item("missing", position: cursor.position, duration: cursor.duration, missing: 10)
        let first = item("first", position: cursor.position, duration: cursor.duration)
        let second = item("second", position: cursor.position, duration: cursor.duration)
        let pool = feed(
            featured: [movieEntry("featured")],
            continueWatching: [song, missing, first, second],
            upNext: [item("next", library: "tv")]
        )

        let selection = pool.spotlight(day: 0)
        #expect(selection.resumeID == "first")
        #expect(selection.nextID == nil)
        #expect(selection.featuredID == nil)
    }

    @Test("uses playable up next before discovery and skips completed resume positions")
    func prefersPlayableUpNext() {
        let finished = item("finished", position: 90, duration: 90)
        let missing = item("missing", library: "tv", missing: 5)
        let song = item("song", library: "music")
        let next = item("next", library: "tv", episode: 2, season: 1, show: "Show")
        let pool = feed(
            featured: [movieEntry("featured")],
            continueWatching: [finished],
            upNext: [missing, song, next]
        )

        let selection = pool.spotlight(day: 0)
        #expect(selection.resumeID == nil)
        #expect(selection.nextID == "next")
        #expect(selection.featuredID == nil)
        #expect(selection.item?.id == "next")
    }

    @Test("filters unplayable and ineligible featured entries before rotation")
    func filtersIneligibleFeatured() {
        let pool = feed(featured: [
            musicEntry("song"),
            movieEntry("missing", missing: 12),
            movieEntry("orphan", library: "unknown"),
            movieEntry("musicLibrary", library: "music"),
            tvEntry("show"),
        ])

        for day: Int64 in [0, 1, 2, 3, 4, -1] {
            let selection = pool.spotlight(day: day)
            #expect(selection.featuredID == "show")
        }
    }

    @Test("returns an empty selection for empty and unplayable feeds")
    func emptyAndUnplayableFeeds() {
        let empty = feed(libraries: [])
        #expect(empty.spotlight(day: 0) == .empty)
        #expect(empty.videoFeed.libraries.isEmpty)

        let unplayable = feed(
            libraries: [movieLibrary],
            featured: [movieEntry("missing", missing: 1)],
            continueWatching: [item("missing-resume", position: 10, duration: 100, missing: 1)],
            upNext: [item("orphan", library: "unknown")],
            favorites: [item("missing-favorite", missing: 1)]
        )
        let selection = unplayable.spotlight(day: 0)
        #expect(selection == .empty)
        #expect(selection.resumeID == nil)
        #expect(selection.nextID == nil)
        #expect(selection.featuredID == nil)

        let musicOnly = feed(
            libraries: [musicLibrary],
            featured: [musicEntry("song")],
            continueWatching: [item("song", library: "music", position: 10, duration: 100)]
        )
        #expect(musicOnly.spotlight(day: 0) == .empty)
        #expect(musicOnly.videoFeed.libraries.isEmpty)
        #expect(musicOnly.videoFeed.featured.isEmpty)
        #expect(musicOnly.videoFeed.continueWatching.isEmpty)
    }

    @Test("picks resume before up next and featured in mixed lists")
    func mixedListPriority() {
        let pool = feed(
            featured: [tvEntry("featured")],
            continueWatching: [item("resume", position: 10, duration: 100)],
            upNext: [item("next", library: "tv")]
        )
        let selection = pool.spotlight(day: 0)
        #expect(selection.resumeID == "resume")
        #expect(selection.nextID == nil)
        #expect(selection.featuredID == nil)
    }

    @Test("requires strict finite positive progress bounds")
    func progressBounds() {
        let invalid = [
            item("zero", position: 0, duration: 100),
            item("negative", position: -5, duration: 100),
            item("nanPosition", position: .nan, duration: 100),
            item("infinitePosition", position: .infinity, duration: 100),
            item("completed", position: 100, duration: 100),
            item("overDuration", position: 101, duration: 100),
            item("nanDuration", position: 10, duration: .nan),
            item("infiniteDuration", position: 10, duration: .infinity),
            item("zeroDuration", position: 10, duration: 0),
            item("missingDuration", position: 10),
            item("missingPosition", duration: 100),
        ]
        for candidate in invalid {
            #expect(candidate.progressFraction == nil, "\(candidate.id)")
            #expect(candidate.remainingSeconds == nil, "\(candidate.id)")
        }
        let valid = item("valid", position: 25, duration: 100)
        #expect(valid.progressFraction == 0.25)
        #expect(valid.remainingSeconds == 75)
    }

    @Test("videoFeed removes music surfaces including up next and mixed recent rows")
    func videoFeedExcludesMusic() {
        let mixedRow = HomeLibraryRow(
            library: movieLibrary,
            recentlyAdded: [movieEntry("movie"), musicEntry("song-in-movie-library"), movieEntry("second")]
        )
        let musicRow = HomeLibraryRow(library: musicLibrary, recentlyAdded: [musicEntry("song")])
        let pool = feed(
            featured: [musicEntry("song"), movieEntry("movie")],
            continueWatching: [item("resume", position: 10, duration: 100), item("song", library: "music", position: 5, duration: 60)],
            upNext: [item("next", library: "tv"), item("song", library: "music")],
            favorites: [item("song", library: "music"), item("favorite")],
            recentlyAdded: [musicRow, mixedRow]
        )

        let video = pool.videoFeed
        #expect(video.libraries.map(\.id) == ["movies", "tv"])
        #expect(video.featured.map(\.id) == ["movie"])
        #expect(video.continueWatching.map(\.id) == ["resume"])
        #expect(video.upNext.map(\.id) == ["next"])
        #expect(video.favorites.map(\.id) == ["favorite"])
        #expect(video.recentlyAdded.map(\.id) == ["movies"])
        #expect(video.recentlyAdded.first?.recentlyAdded.map(\.id) == ["movie", "second"])
        #expect(pool.libraries.count == 3)
    }

    @Test("legacy spotlight properties keep their original behavior")
    func legacySpotlightProperties() {
        let legacyPool = feed(
            featured: [movieEntry("movie"), tvEntry("show")],
            continueWatching: [
                item("song", library: "music", position: 10, duration: 100),
                item("resume", position: 10, duration: 100),
            ]
        )
        #expect(legacyPool.spotlightItem?.id == "song")
        #expect(legacyPool.spotlightShow == nil)
        #expect(legacyPool.spotlightFeaturedItem == nil)
        #expect(legacyPool.spotlight(day: 0).resumeID == "resume")

        let missingPool = feed(continueWatching: [item("missing", position: 10, duration: 100, missing: 1)])
        #expect(missingPool.spotlightItem?.id == "missing")

        let showPool = feed(featured: [movieEntry("movie"), tvEntry("show")])
        #expect(showPool.spotlightItem == nil)
        #expect(showPool.spotlightShow?.id == "show")
        #expect(showPool.spotlightFeaturedItem == nil)

        let moviePool = feed(featured: [movieEntry("movie")])
        #expect(moviePool.spotlightShow == nil)
        #expect(moviePool.spotlightFeaturedItem?.id == "movie")
    }

    @Test("decodes OpenAPI home availability fields and selects from them")
    func decodesOpenAPIHomeShape() throws {
        let json = """
        {
          "libraries": [
            {"id": "music", "name": "Music", "type": "music", "path": "", "scan_status": "idle", "item_count": 1},
            {"id": "films", "name": "Films", "type": "movie", "path": "", "scan_status": "idle", "item_count": 3},
            {"id": "series", "name": "Series", "type": "tv", "path": "", "scan_status": "idle", "item_count": 1}
          ],
          "featured": [
            {"kind": "music", "item": {"id": "song", "library_id": "music", "favorited": false}},
            {"kind": "movie", "item": {"id": "missing-film", "library_id": "films", "missing_since": 1700000000, "favorited": false}},
            {"kind": "movie", "item": {"id": "film", "library_id": "films", "missing_since": null, "favorited": false}},
            {"kind": "tv", "show": {"id": "series-1", "library_id": "series", "title": "Series"}, "seasons": []}
          ],
          "continue_watching": [
            {"id": "song", "library_id": "music", "position_seconds": 30, "duration_seconds": 90, "favorited": false}
          ],
          "up_next": [
            {"id": "episode-2", "library_id": "series", "title": "Episode 2", "episode_number": 2, "season_number": 1, "show_title": "Series", "favorited": false}
          ],
          "favorites": [],
          "recently_added": []
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(HomeResponse.self, from: Data(json.utf8))

        let selection = decoded.spotlight(day: 0)
        let fraction = try #require(decoded.continueWatching.first?.progressFraction)
        #expect(abs(fraction - 1.0 / 3.0) < 0.000_001)
        #expect(selection.resumeID == nil)
        #expect(selection.nextID == "episode-2")
        #expect(selection.featuredID == nil)
        #expect(decoded.featured[1].id == "missing-film")
        #expect(decoded.videoFeed.libraries.map(\.id) == ["films", "series"])
    }
}
