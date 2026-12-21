import Foundation
import Testing
@testable import MarinerKit

@Suite("Model decoding")
struct ModelDecodingTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes a HomeResponse with every section")
    func decodesHomeResponse() throws {
        let json = """
        {
          "libraries": [
            {"id": "lib-movies", "name": "Movies", "type": "movie", "path": "/media/movies", "scan_status": "idle", "item_count": 4, "enrichment_status": "done", "enrichment_done": 4, "enrichment_total": 4, "enrichment_failed": 0, "enrichment_episodes_written": 0, "probe_status": "done", "probe_done": 4, "probe_total": 4, "probe_failed": 0, "trickplay_enabled": true, "created_at": 1, "updated_at": 2},
            {"id": "lib-tv", "name": "Shows", "type": "tv", "path": "/media/tv", "scan_status": "idle", "item_count": 1, "enrichment_status": "done", "enrichment_done": 1, "enrichment_total": 1, "enrichment_failed": 0, "enrichment_episodes_written": 1, "probe_status": "done", "probe_done": 1, "probe_total": 1, "probe_failed": 0, "trickplay_enabled": true, "created_at": 1, "updated_at": 2}
          ],
          "featured": [
            {"kind": "movie", "item": {"id": "item-1", "library_id": "lib-movies", "title": "Blue Hour", "year": 2024, "poster_url": "/api/v1/items/item-1/images/poster", "backdrop_url": "/api/v1/items/item-1/images/backdrop", "favorited": true}},
            {"kind": "tv", "show": {"id": "show-1", "library_id": "lib-tv", "title": "Harbor Lights", "year": 2023, "poster_url": "/api/v1/shows/show-1/images/poster"}, "seasons": []}
          ],
          "continue_watching": [
            {"id": "item-2", "library_id": "lib-movies", "title": "Blue Hour", "year": 2024, "position_seconds": 900, "duration_seconds": 3600, "poster_url": "/api/v1/items/item-2/images/poster", "favorited": false}
          ],
          "up_next": [
            {"id": "item-3", "library_id": "lib-tv", "title": "Pilot", "episode_number": 1, "season_number": 1, "show_title": "Harbor Lights", "favorited": false}
          ],
          "favorites": [
            {"id": "item-1", "library_id": "lib-movies", "title": "Blue Hour", "year": 2024, "favorited": true}
          ],
          "recently_added": [
            {"library": {"id": "lib-movies", "name": "Movies", "type": "movie", "path": "/media/movies", "scan_status": "idle", "item_count": 4, "enrichment_status": "done", "enrichment_done": 4, "enrichment_total": 4, "enrichment_failed": 0, "enrichment_episodes_written": 0, "probe_status": "done", "probe_done": 4, "probe_total": 4, "probe_failed": 0, "trickplay_enabled": true, "created_at": 1, "updated_at": 2}, "recently_added": [{"kind": "music", "item": {"id": "track-1", "library_id": "lib-movies", "title": "Night Tide", "favorited": false}}]}
          ]
        }
        """

        let feed = try decoder.decode(HomeResponse.self, from: Data(json.utf8))

        #expect(feed.libraries.map(\.name) == ["Movies", "Shows"])
        #expect(feed.libraries[0].kindLabel == "Movies")
        #expect(feed.featured.count == 2)
        if case let .movie(item) = feed.featured[0] {
            #expect(item.displayTitle == "Blue Hour")
            #expect(item.posterUrl == "/api/v1/items/item-1/images/poster")
        } else {
            Issue.record("expected a movie entry")
        }
        if case let .tv(show, seasons) = feed.featured[1] {
            #expect(show.displayTitle == "Harbor Lights")
            #expect(seasons.isEmpty)
        } else {
            Issue.record("expected a tv entry")
        }
        #expect(feed.continueWatching[0].progressFraction == 0.25)
        #expect(feed.continueWatching[0].remainingSeconds == 2700)
        #expect(feed.upNext[0].contextLabel == "S1 E1 · Harbor Lights")
        #expect(feed.recentlyAdded[0].recentlyAdded.first?.displayTitle == "Night Tide")
        #expect(feed.spotlightItem?.id == "item-2")
        #expect(feed.hasItems)
    }

    @Test("decodes 0.4.3 TV listing summaries with episode_count and no season tree")
    func decodesTVSummaryCards() throws {
        let json = """
        {
          "kind": "tv",
          "show": {
            "id": "show-1",
            "library_id": "lib-tv",
            "title": "Harbor Lights",
            "year": 2023,
            "poster_url": "/api/v1/shows/show-1/images/poster"
          },
          "episode_count": 0
        }
        """
        let entry = try decoder.decode(LibraryEntry.self, from: Data(json.utf8))
        guard case let .tv(show, seasons) = entry else {
            Issue.record("expected a tv summary")
            return
        }
        #expect(show.id == "show-1")
        #expect(show.displayTitle == "Harbor Lights")
        #expect(show.listingEpisodeCount == 0)
        #expect(seasons.isEmpty)
    }

    @Test("decodes library responses with and without the additive language field")
    func decodesLibraryLanguageShapes() throws {
        let legacyJSON = """
        {
          "id": "lib-1",
          "name": "Films",
          "type": "movie",
          "path": "/media/films",
          "scan_status": "idle",
          "item_count": 4,
          "last_scan_at": 1700000000
        }
        """
        let languageJSON = """
        {
          "id": "lib-1",
          "name": "Films",
          "type": "movie",
          "path": "/media/films",
          "scan_status": "idle",
          "item_count": 4,
          "last_scan_at": 1700000000,
          "language": "ar"
        }
        """
        let nullLanguageJSON = """
        {
          "id": "lib-1",
          "name": "Films",
          "type": "movie",
          "path": "/media/films",
          "scan_status": "idle",
          "item_count": 4,
          "last_scan_at": 1700000000,
          "language": null
        }
        """

        let legacy = try decoder.decode(MediaLibrary.self, from: Data(legacyJSON.utf8))
        let withLanguage = try decoder.decode(MediaLibrary.self, from: Data(languageJSON.utf8))
        let withNullLanguage = try decoder.decode(MediaLibrary.self, from: Data(nullLanguageJSON.utf8))

        #expect(legacy.name == "Films")
        #expect(legacy.itemCount == 4)
        #expect(legacy.lastScanAt == 1_700_000_000)
        #expect(withLanguage == legacy)
        #expect(withNullLanguage == legacy)
    }

    @Test("invalid progress never produces a resume fraction")
    func invalidProgress() {
        let item = MediaItem(
            id: "x",
            libraryId: "lib",
            positionSeconds: 120,
            durationSeconds: 120
        )
        #expect(item.progressFraction == nil)
        #expect(item.remainingSeconds == nil)
    }

    @Test("decodes auth response")
    func decodesAuth() throws {
        let json = """
        {
          "token": "session-token",
          "user": {
            "id": "user-1",
            "username": "nour",
            "display_name": "Nour",
            "is_admin": true,
            "created_at": 1,
            "updated_at": 2,
            "profile": {
              "id": "profile-1",
              "display_name": "Nour",
              "kind": "standard",
              "created_at": 1,
              "updated_at": 2
            }
          }
        }
        """
        let auth = try decoder.decode(AuthResponse.self, from: Data(json.utf8))
        #expect(auth.token == "session-token")
        #expect(auth.user.isAdmin)
        #expect(auth.user.effectiveDisplayName == "Nour")
    }
}
