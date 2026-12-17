import Foundation
import Testing
@testable import MarinerKit

@Suite("Browse filters")
struct BrowseFilterTests {
    private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("empty filter emits no node")
    func emptyFilter() {
        #expect(BrowseFilter().node == nil)
        #expect(BrowseFilter().isEmpty)
    }

    @Test("single clause encodes the server clause shape")
    func singleClause() throws {
        let node = try #require(BrowseFilter(kind: "movie").node)
        let json = try encode(node)
        #expect(json["kind"] as? String == "clause")
        #expect(json["field"] as? String == "kind")
        #expect(json["operator"] as? String == "eq")
        let value = try #require(json["value"] as? [String: Any])
        #expect(value["type"] as? String == "text")
        #expect(value["value"] as? String == "movie")
    }

    @Test("multiple clauses wrap in an AND group")
    func groupedClauses() throws {
        let filter = BrowseFilter(kind: "tv", watched: false, addedWithinDays: 30, minimumRating: 8, minimumYear: 2010)
        let node = try #require(filter.node)
        let json = try encode(node)
        #expect(json["kind"] as? String == "group")
        #expect(json["conjunction"] as? String == "and")
        let children = try #require(json["children"] as? [[String: Any]])
        #expect(children.count == 5)
        #expect(children[1]["field"] as? String == "watched")
        let watchedValue = try #require(children[1]["value"] as? [String: Any])
        #expect(watchedValue["type"] as? String == "bool")
        #expect(watchedValue["value"] as? Bool == false)
        #expect(children[2]["field"] as? String == "added_within_days")
        #expect(children[3]["field"] as? String == "rating")
        #expect(children[3]["operator"] as? String == "gte")
        #expect(children[4]["field"] as? String == "year")
    }

    @Test("browse request omits filter when nil and includes it when set")
    func requestEncoding() throws {
        let plain = try encode(BrowseRequest(scope: .library(id: "lib"), sorts: [.titleAsc]))
        #expect(plain["filter"] == nil)
        let filtered = try encode(BrowseRequest(
            scope: .library(id: "lib"),
            sorts: [.titleAsc],
            filter: BrowseFilter(watched: true).node
        ))
        let filter = try #require(filtered["filter"] as? [String: Any])
        #expect(filter["field"] as? String == "watched")
    }
}
