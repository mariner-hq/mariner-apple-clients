import Foundation
import Testing
@testable import MarinerKit

@Suite("Discovery models")
struct DiscoveryModelsTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes search results with items, people and suggestion")
    func decodesSearch() throws {
        let json = """
        {
          "items": [
            {"kind": "movie", "item": {"id": "m1", "library_id": "lib", "title": "Blue Hour", "favorited": false}},
            {"kind": "tv", "show": {"id": "s1", "library_id": "lib", "title": "Blue Lights"}, "episode_count": 2}
          ],
          "people": [{"id": "p1", "name": "A. Actor", "headshot_url": "/api/v1/people/p1/images/headshot", "credit_count": 3, "created_at": 1, "updated_at": 2}],
          "suggestion": "blue light",
          "total": 5,
          "offset": 0,
          "limit": 2
        }
        """
        let response = try decoder.decode(SearchResponse.self, from: Data(json.utf8))
        #expect(response.items.count == 2)
        #expect(response.items[0].displayTitle == "Blue Hour")
        if case let .tv(show, seasons) = response.items[1] {
            #expect(show.displayTitle == "Blue Lights")
            #expect(show.listingEpisodeCount == 2)
            #expect(seasons.isEmpty)
        } else {
            Issue.record("expected a tv summary")
        }
        #expect(response.people.first?.creditCount == 3)
        #expect(response.suggestion == "blue light")
        #expect(response.hasMore)
    }

    @Test("decodes genres and paginated people")
    func decodesGenresAndPeople() throws {
        let genresJSON = #"[{"id":"g1","key":"drama","name":"Drama","item_count":12,"image_url":null,"created_at":1,"updated_at":2}]"#
        let genres = try decoder.decode([Genre].self, from: Data(genresJSON.utf8))
        #expect(genres.first?.key == "drama")
        #expect(genres.first?.name == "Drama")
        #expect(genres.first?.itemCount == 12)
        let legacyJSON = #"[{"id":"g2","name":"Comedy","item_count":3}]"#
        let legacy = try decoder.decode([Genre].self, from: Data(legacyJSON.utf8))
        #expect(legacy.first?.key == nil)
        #expect(legacy.first?.name == "Comedy")

        let peopleJSON = #"{"people":[{"id":"p1","name":"A. Actor","credit_count":3,"created_at":1,"updated_at":2}],"total":4,"offset":0,"limit":1}"#
        let page = try decoder.decode(PaginatedPeopleResponse.self, from: Data(peopleJSON.utf8))
        #expect(page.people.first?.name == "A. Actor")
        #expect(page.hasMore)
    }
}
