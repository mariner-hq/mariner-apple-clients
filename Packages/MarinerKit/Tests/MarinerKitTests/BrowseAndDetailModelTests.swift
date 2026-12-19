import Foundation
import Testing
@testable import MarinerKit

@Suite("Browse and detail models")
struct BrowseAndDetailModelTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    @Test("decodes a paginated browse page with a TV subtree")
    func decodesBrowsePage() throws {
        let json = """
        {
          "items": [
            {"kind": "movie", "item": {"id": "m1", "library_id": "lib", "title": "Blue Hour", "year": 2024, "favorited": false}},
            {"kind": "tv", "show": {"id": "s1", "library_id": "lib", "title": "Harbor Lights", "year": 2023}, "seasons": [
              {"season": {"id": "sea1", "show_id": "s1", "season_number": 1, "name": "Arrival", "year": 2023}, "episodes": [
                {"id": "e1", "library_id": "lib", "title": "Pilot", "season_number": 1, "episode_number": 1, "show_title": "Harbor Lights", "favorited": false}
              ]}
            ]}
          ],
          "total": 12,
          "offset": 0,
          "limit": 2,
          "next_cursor": "cursor-2"
        }
        """
        let page = try decoder.decode(PaginatedLibraryEntries.self, from: Data(json.utf8))
        #expect(page.items.count == 2)
        #expect(page.total == 12)
        #expect(page.nextCursor == "cursor-2")
        #expect(page.hasMore)

        guard page.items.count == 2 else { return }
        if case let .movie(item) = page.items[0] {
            #expect(item.displayTitle == "Blue Hour")
        } else {
            Issue.record("expected a movie entry")
        }
        if case let .tv(show, seasons) = page.items[1] {
            #expect(show.id == "s1")
            #expect(seasons.count == 1)
            #expect(seasons[0].season.displayTitle == "Arrival")
            #expect(seasons[0].episodes.first?.displayTitle == "Pilot")
            #expect(seasons[0].episodes.first?.contextLabel == "S1 E1 · Harbor Lights")
        } else {
            Issue.record("expected a tv entry")
        }
    }

    @Test("hasMore falls back to offset when no cursor is returned")
    func offsetPaginationFallback() throws {
        let json = #"{"items": [], "total": 10, "offset": 0, "limit": 4, "next_cursor": null}"#
        let page = try decoder.decode(PaginatedMediaItems.self, from: Data(json.utf8))
        #expect(page.hasMore)
        #expect(page.nextCursor == nil)

        let lastJson = #"{"items": [], "total": 10, "offset": 10, "limit": 4}"#
        let last = try decoder.decode(PaginatedMediaItems.self, from: Data(lastJson.utf8))
        #expect(!last.hasMore)
    }

    @Test("decodes item detail with credits, companies, trailers and metadata")
    func decodesItemDetail() throws {
        let json = """
        {
          "id": "m1",
          "library_id": "lib",
          "title": "Blue Hour",
          "overview": "A quiet harbor story.",
          "year": 2024,
          "content_rating": "PG-13",
          "runtime": 102,
          "favorited": true,
          "tagline": "Before the light fades",
          "release_date": "2024-03-01",
          "vote_average": 7.8,
          "vote_count": 1200,
          "mariner_score": 84.5,
          "genres": [{"id": "g1", "name": "Drama"}],
          "cast": [{"id": "c1", "person_id": "p1", "name": "A. Actor", "character_name": "Mariner", "billing_order": 1, "headshot_url": "/api/v1/people/p1/images/headshot"}],
          "crew": [{"id": "cr1", "person_id": "p2", "name": "D. Director", "job": "Director"}],
          "companies": [{"id": "co1", "name": "Lighthouse Pictures", "slug": "lighthouse"}],
          "trailers": [{"is_official": true, "name": "Official Trailer", "url": "https://example.com/trailer", "site": "YouTube", "kind": "Trailer"}]
        }
        """
        let item = try decoder.decode(MediaItem.self, from: Data(json.utf8))
        #expect(item.displayTitle == "Blue Hour")
        #expect(item.tagline == "Before the light fades")
        #expect(item.marinerScore == 84.5)
        #expect(item.detailMetadata == ["2024", "PG-13", "1h 42m"])
        #expect(item.genres?.first?.name == "Drama")
        #expect(item.cast?.first?.characterName == "Mariner")
        #expect(item.cast?.first?.billingOrder == 1)
        #expect(item.crew?.first?.job == "Director")
        #expect(item.companies?.first?.name == "Lighthouse Pictures")
        #expect(item.trailers?.first?.isOfficial == true)
    }

    @Test("decodes show detail with seasons and credits")
    func decodesShowDetail() throws {
        let json = """
        {
          "show": {
            "id": "s1", "library_id": "lib", "title": "Harbor Lights", "year": 2023,
            "content_rating": "TV-14", "status": "Returning Series",
            "original_network": "Mariner TV", "average_runtime": 45,
            "poster_url": "/api/v1/shows/s1/images/poster",
            "backdrop_url": "/api/v1/shows/s1/images/backdrop"
          },
          "seasons": [
            {"id": "sea1", "show_id": "s1", "season_number": 1, "name": null, "year": 2023}
          ],
          "cast": [{"id": "c1", "person_id": "p1", "name": "A. Actor"}],
          "crew": [{"id": "cr1", "person_id": "p2", "name": "D. Director", "job": "Director"}],
          "trailers": [],
          "companies": [{"id": "co1", "name": "Lighthouse Pictures"}],
          "genres": [{"id": "g1", "name": "Drama"}]
        }
        """
        let detail = try decoder.decode(ShowDetail.self, from: Data(json.utf8))
        #expect(detail.show.displayTitle == "Harbor Lights")
        #expect(detail.show.detailMetadata == ["2023", "TV-14", "Returning Series", "45m", "Mariner TV"])
        #expect(detail.seasons.first?.displayTitle == "Season 1")
        #expect(detail.seasons.first?.needsReview == false)
        #expect(detail.cast.first?.name == "A. Actor")
        #expect(detail.crew.first?.job == "Director")
        #expect(detail.companies.first?.name == "Lighthouse Pictures")
        #expect(detail.genres.first?.name == "Drama")
    }

    @Test("decodes needs-review flags and localizes season counts and ratings")
    func showSeasonMetadata() throws {
        let legacyShow = #"{"id":"s1","library_id":"lib","title":"Legacy"}"#
        #expect(try decoder.decode(Show.self, from: Data(legacyShow.utf8)).needsReview == false)
        let legacySeason = #"{"id":"sea1","show_id":"s1","season_number":1}"#
        #expect(try decoder.decode(Season.self, from: Data(legacySeason.utf8)).needsReview == false)

        let reviewJSON = """
        {
          "id": "s2", "library_id": "lib", "title": "Review", "year": 2023,
          "content_rating": "TV-14", "needs_review": true
        }
        """
        let show = try decoder.decode(Show.self, from: Data(reviewJSON.utf8))
        #expect(show.needsReview)
        #expect(
            show.detailMetadata(
                showingRating: true,
                locale: AppLocale.en.foundationLocale,
                seasonCount: 2
            ) == ["2023", "TV-14", "2 seasons"]
        )
        #expect(
            show.detailMetadata(
                showingRating: false,
                locale: AppLocale.fr.foundationLocale,
                seasonCount: 2
            ) == ["2023", "2 saisons"]
        )

        let seasonJSON = """
        {"id":"sea1","show_id":"s2","season_number":1,"year":2023,"needs_review":true}
        """
        let season = try decoder.decode(Season.self, from: Data(seasonJSON.utf8))
        #expect(season.needsReview)
        #expect(season.detailMetadata == ["2023"])
        #expect(
            season.detailMetadata(episodeCount: 5, locale: AppLocale.en.foundationLocale)
                == ["2023", "5 episodes"]
        )
        #expect(
            season.detailMetadata(episodeCount: 1, locale: AppLocale.de.foundationLocale)
                == ["2023", "1 Folge"]
        )
        #expect(
            season.detailMetadata(episodeCount: nil, locale: AppLocale.es.foundationLocale) == ["2023"]
        )
    }

    @Test("decodes season detail with parent show")
    func decodesSeasonDetail() throws {
        let json = """
        {
          "season": {"id": "sea1", "show_id": "s1", "season_number": 2, "name": "Tides", "overview": "New waters."},
          "show": {"id": "s1", "title": "Harbor Lights"},
          "cast": [],
          "crew": [],
          "trailers": [],
          "genres": []
        }
        """
        let detail = try decoder.decode(SeasonDetail.self, from: Data(json.utf8))
        #expect(detail.season.displayTitle == "Tides")
        #expect(detail.season.seasonNumber == 2)
        #expect(detail.show.id == "s1")
        #expect(detail.show.displayTitle == "Harbor Lights")
    }

    @Test("encodes browse requests with snake_case keys and optional fields omitted")
    func encodesBrowseRequest() throws {
        let request = BrowseRequest(
            scope: .library(id: "lib-1"),
            sorts: [.addedDesc, .ratingDesc],
            cursor: "abc",
            limit: 40
        )
        let data = try encoder.encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["cursor"] as? String == "abc")
        #expect(object["limit"] as? Int == 40)
        #expect(object["offset"] == nil)
        #expect(object["sorts"] as? [String] == ["added_desc", "rating_desc"])
        let scope = try #require(object["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "library")
        #expect(scope["id"] as? String == "lib-1")

        let favorites = BrowseRequest(scope: .favorites)
        let favObject = try #require(JSONSerialization.jsonObject(with: encoder.encode(favorites)) as? [String: Any])
        #expect((favObject["scope"] as? [String: Any])?["kind"] as? String == "favorites")
        #expect((favObject["scope"] as? [String: Any])?["id"] == nil)
        #expect(favObject["sorts"] == nil)
    }

    @Test("formatting helpers omit unknown values")
    func formatting() {
        #expect(MediaFormatting.runtimeText(minutes: nil) == nil)
        #expect(MediaFormatting.runtimeText(minutes: 0) == nil)
        #expect(MediaFormatting.runtimeText(minutes: 45) == "45m")
        #expect(MediaFormatting.runtimeText(minutes: 60) == "1h")
        #expect(MediaFormatting.runtimeText(minutes: 102) == "1h 42m")
        #expect(MediaFormatting.episodeCode(season: 2, episode: 5) == "S2 E5")
        #expect(MediaFormatting.episodeCode(season: nil, episode: 5) == nil)
        #expect(MediaFormatting.seasonTitle(seasonNumber: 3, name: "  ") == "Season 3")
        #expect(MediaFormatting.seasonTitle(seasonNumber: 3, name: "Tides") == "Tides")
        #expect(MediaFormatting.metadata(year: nil, contentRating: " ", runtimeMinutes: nil).isEmpty)
        #expect(MediaFormatting.initials(for: "A. Actor") == "AA")
        #expect(MediaFormatting.initials(for: "NourAlhadi") == "N")
        #expect(MediaFormatting.initials(for: "   ") == "?")
        #expect(MediaFormatting.clockText(seconds: -4) == "0:00")
        #expect(MediaFormatting.clockText(seconds: .nan) == "0:00")
        #expect(MediaFormatting.clockText(seconds: 65) == "1:05")
        #expect(MediaFormatting.clockText(seconds: 3723) == "1:02:03")
        #expect(MediaFormatting.clockText(seconds: .greatestFiniteMagnitude) == "0:00")
        #expect(MediaFormatting.clockText(seconds: 1e30) == "0:00")
        #expect(MediaFormatting.clockText(seconds: Double(Int.max)) == "0:00")
        #expect(MediaFormatting.clockText(seconds: Double(Int32.max) + 1) == "0:00")
        #expect(MediaFormatting.clockText(seconds: 3_600) == "1:00:00")
    }
}
