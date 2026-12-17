import Foundation
import Testing
@testable import MarinerKit

@Suite("Collection targets")
struct CollectionTargetTests {
    @Test("item and show targets map to separate membership probes")
    func targets() {
        let item: CollectionTarget = .item("m1")
        #expect(item.id == "m1")
        #expect(item.containsItemId == "m1")
        #expect(item.containsShowId == nil)
        let show: CollectionTarget = .show("s1")
        #expect(show.id == "s1")
        #expect(show.containsItemId == nil)
        #expect(show.containsShowId == "s1")
    }

    @Test("collection item request omits the unused target key")
    func requestEncoding() throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let itemData = try encoder.encode(CollectionItemRequest(mediaItemId: "m1"))
        let itemJSON = try #require(JSONSerialization.jsonObject(with: itemData) as? [String: Any])
        #expect(itemJSON["media_item_id"] as? String == "m1")
        #expect(itemJSON["show_id"] == nil)
        let showData = try encoder.encode(CollectionItemRequest(showId: "s1"))
        let showJSON = try #require(JSONSerialization.jsonObject(with: showData) as? [String: Any])
        #expect(showJSON["show_id"] as? String == "s1")
        #expect(showJSON["media_item_id"] == nil)
    }
}
