import Foundation
import Testing
@testable import MarinerKit

@Suite("Collections and activity models")
struct CollectionsAndActivityTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes collection summaries with membership probe")
    func decodesCollections() throws {
        let json = #"[{"id":"c1","name":"Comfort films","item_count":4,"contains_target":true,"created_at":1,"updated_at":2},{"id":"c2","name":"Watch later","item_count":2,"contains_target":false,"created_at":1,"updated_at":2}]"#
        let collections = try decoder.decode([CollectionSummary].self, from: Data(json.utf8))
        #expect(collections.count == 2)
        #expect(collections[0].name == "Comfort films")
        #expect(collections[0].itemCount == 4)
        #expect(collections[0].containsTarget == true)
        #expect(collections[1].containsTarget == false)
    }

    @Test("decodes activity feed entries and derives readable metadata")
    func decodesActivity() throws {
        let json = """
        {
          "items": [
            {"id": "a1", "event_name": "library.scan_completed", "event_data": {"event": "library.scanned", "items": 12}, "created_at": 1700000000}
          ],
          "total": 21
        }
        """
        let feed = try decoder.decode(ActivityFeedResponse.self, from: Data(json.utf8))
        #expect(feed.total == 21)
        #expect(feed.items.count == 1)
        #expect(feed.items[0].readableName == "Library Scan Completed")
        #expect(feed.items[0].createdDate == Date(timeIntervalSince1970: 1_700_000_000))
        if case let .object(data) = feed.items[0].eventData {
            #expect(data["items"] == .number(12))
        } else {
            Issue.record("expected object event_data")
        }
    }
}
