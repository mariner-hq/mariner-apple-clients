import Foundation
import Testing
@testable import MarinerKit

private func nodeTestBrowseJSON(_ ids: [String], total: Int, cursor: String? = nil) -> String {
    let items = ids.map {
        #"{"kind":"movie","item":{"id":"\#($0)","library_id":"films","title":"Title \#($0)","favorited":false}}"#
    }.joined(separator: ",")
    let nextCursor = cursor.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(items)],"total":\#(total),"offset":0,"limit":1,"next_cursor":\#(nextCursor)}"#
}

private func nodeTestFavoritesJSON(_ ids: [String], total: Int, offset: Int) -> String {
    let items = ids.map {
        #"{"id":"\#($0)","library_id":"films","title":"Favorite \#($0)","favorited":true}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":1}"#
}

private func nodeTestUserFilter() -> BrowseFilterNode {
    .group(conjunction: "or", children: [
        .clause(field: .genre, op: .inList, value: .textList(["drama"])),
        .clause(field: .year, op: .gte, value: .number(2020)),
    ])
}

private func nodeTestInvalidFilter() -> BrowseFilterNode {
    .group(conjunction: "or", children: [])
}

@Suite("BrowseStore arbitrary filter node")
@MainActor
struct BrowseFilterNodeBrowseStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
    }

    private func pinnedMovieFilter(_ filter: [String: Any]) throws {
        #expect(filter["kind"] as? String == "group")
        #expect(filter["conjunction"] as? String == "and")
        let children = try #require(filter["children"] as? [[String: Any]])
        #expect(children.count == 2)
        #expect(children[0]["field"] as? String == "kind")
        #expect(children[0]["operator"] as? String == "in")
        let value = try #require(children[0]["value"] as? [String: Any])
        #expect(value["value"] as? [String] == ["movie"])
    }

    @Test("node filters keep pinned scope, switch with typed filters and reset with nil")
    func nodeFilterSwitchingAndPinnedScope() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let object = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let cursor = object?["cursor"] as? String
            if cursor != nil {
                return .init(json: nodeTestBrowseJSON(["m2"], total: 2, cursor: nil))
            }
            return .init(json: nodeTestBrowseJSON(["m1"], total: 2, cursor: "c2"))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let userNode = nodeTestUserFilter()
        #expect(userNode.validationIssue() == nil)
        let store = BrowseStore(
            scope: .all,
            sorts: [.ratingDesc, .yearAsc],
            baseFilter: LibrarySection.movie.filterNode,
            pageSize: 1
        )

        await store.setFilterNode(userNode, client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.filter.isEmpty)
        #expect(store.appliedFilterCount == 2)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.total == 2)
        #expect(store.hasMore)
        #expect(store.baseFilter == LibrarySection.movie.filterNode)
        #expect(store.scope == .all)
        #expect(log.requests.count == 1)
        let first = try body(of: try #require(log.requests.first))
        #expect(first["sorts"] as? [String] == ["rating_desc", "year_asc"])
        let firstScope = try #require(first["scope"] as? [String: Any])
        #expect(firstScope["kind"] as? String == "all")
        let firstFilter = try #require(first["filter"] as? [String: Any])
        try pinnedMovieFilter(firstFilter)
        let firstChildren = try #require(firstFilter["children"] as? [[String: Any]])
        #expect(firstChildren[1]["kind"] as? String == "group")
        #expect(firstChildren[1]["conjunction"] as? String == "or")
        #expect((firstChildren[1]["children"] as? [[String: Any]])?.count == 2)

        await store.setFilterNode(userNode, client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.filterNode == userNode)

        await store.setFilterNode(nodeTestInvalidFilter(), client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.filterNode == userNode)
        #expect(store.items.map(\.id) == ["m1"])

        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)
        #expect(log.requests.count == 2)
        let page = try body(of: try #require(log.requests.last))
        #expect(page["cursor"] as? String == "c2")
        let pageFilter = try #require(page["filter"] as? [String: Any])
        try pinnedMovieFilter(pageFilter)
        #expect((pageFilter["children"] as? [[String: Any]])?.count == 2)

        await store.setSort(.titleAsc, client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.sorts.map(\.rawValue) == ["title_asc", "year_asc"])
        #expect(store.filterNode == userNode)
        let sorted = try body(of: try #require(log.requests.last))
        #expect(sorted["sorts"] as? [String] == ["title_asc", "year_asc"])
        let sortedFilter = try #require(sorted["filter"] as? [String: Any])
        try pinnedMovieFilter(sortedFilter)

        await store.setFilter(BrowseFilter(watched: true), client: mariner)
        #expect(log.requests.count == 4)
        #expect(store.filterNode == nil)
        #expect(store.filter == BrowseFilter(watched: true))
        #expect(store.appliedFilterCount == 1)
        let typedBody = try body(of: try #require(log.requests.last))
        let typedFilter = try #require(typedBody["filter"] as? [String: Any])
        try pinnedMovieFilter(typedFilter)
        let typedChildren = try #require(typedFilter["children"] as? [[String: Any]])
        #expect(typedChildren[1]["field"] as? String == "watched")
        #expect(typedBody["sorts"] as? [String] == ["title_asc", "year_asc"])

        await store.setFilterNode(nil, client: mariner)
        #expect(log.requests.count == 5)
        #expect(store.filterNode == nil)
        #expect(store.filter.isEmpty)
        #expect(store.appliedFilterCount == 0)
        let resetBody = try body(of: try #require(log.requests.last))
        let resetFilter = try #require(resetBody["filter"] as? [String: Any])
        #expect(resetFilter["kind"] as? String == "clause")
        #expect(resetFilter["field"] as? String == "kind")
        #expect(resetFilter["operator"] as? String == "in")
        #expect(resetFilter["children"] == nil)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.baseFilter == LibrarySection.movie.filterNode)

        await store.setFilterNode(nil, client: mariner)
        #expect(log.requests.count == 5)

        await store.setFilterNode(userNode, client: mariner)
        #expect(log.requests.count == 6)
        #expect(store.filterNode == userNode)
        await store.setFilter(BrowseFilter(), client: mariner)
        #expect(log.requests.count == 7)
        #expect(store.filterNode == nil)
        #expect(store.filter.isEmpty)
        let cleared = try body(of: try #require(log.requests.last))
        #expect((cleared["filter"] as? [String: Any])?["field"] as? String == "kind")
    }

    @Test("node filter failures keep tree state and retry, and refresh errors preserve rows")
    func nodeFilterFailureRecovery() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: nodeTestBrowseJSON(["m1"], total: 2, cursor: "c2"))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let userNode = nodeTestUserFilter()
        let store = BrowseStore(scope: .library(id: "films"), pageSize: 1)
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])

        stub.setHandler { request in
            log.append(request)
            return .init(status: 422, json: #"{"code":"invalid","message":"bad filter"}"#)
        }
        await store.setFilterNode(userNode, client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired)
        let failedBody = try body(of: try #require(log.requests.last))
        let failedFilter = try #require(failedBody["filter"] as? [String: Any])
        #expect(failedFilter["conjunction"] as? String == "or")

        stub.setHandler { request in
            log.append(request)
            return .init(json: nodeTestBrowseJSON(["m1"], total: 2, cursor: "c2"))
        }
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage == nil)
        #expect(store.filterNode == userNode)
        let retryBody = try body(of: try #require(log.requests.last))
        let retryFilter = try #require(retryBody["filter"] as? [String: Any])
        #expect(retryFilter["conjunction"] as? String == "or")

        stub.setHandler { request in
            log.append(request)
            return .init(status: 503, json: #"{"code":"unavailable","message":"refresh failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.filterNode == userNode)

        stub.setHandler { request in
            log.append(request)
            return .init(status: 422, json: #"{"code":"invalid","message":"page failed"}"#)
        }
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasMore)
        #expect(store.filterNode == userNode)
        let moreBody = try body(of: try #require(log.requests.last))
        #expect((moreBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")
        #expect(moreBody["offset"] == nil)
        #expect(moreBody["cursor"] as? String == "c2")
    }
}

@Suite("FavoritesStore arbitrary filter node")
@MainActor
struct BrowseFilterNodeFavoritesStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
    }

    @Test("favorites switches filter modes, resets with nil and pages by offset")
    func favoritesNodeFilterSwitchingAndPaging() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let object = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let offset = object?["offset"] as? Int ?? 0
            if offset >= 1 {
                return .init(json: nodeTestFavoritesJSON(["f2"], total: 2, offset: 1))
            }
            return .init(json: nodeTestFavoritesJSON(["f1"], total: 2, offset: 0))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let userNode = nodeTestUserFilter()
        let store = FavoritesStore(sorts: [.ratingDesc, .yearAsc], pageSize: 1)

        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.hasMore)
        #expect(log.requests.count == 1)
        let initialBody = try body(of: try #require(log.requests.first))
        #expect(initialBody["filter"] == nil)
        #expect(initialBody["sorts"] as? [String] == ["rating_desc", "year_asc"])

        await store.setFilterNode(userNode, client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.filterNode == userNode)
        #expect(store.filter.isEmpty)
        #expect(store.appliedFilterCount == 2)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.hasMore)
        #expect(store.sorts.map(\.rawValue) == ["rating_desc", "year_asc"])
        let filteredBody = try body(of: try #require(log.requests.last))
        #expect(filteredBody["offset"] == nil)
        #expect(filteredBody["sorts"] as? [String] == ["rating_desc", "year_asc"])
        let filtered = try #require(filteredBody["filter"] as? [String: Any])
        #expect(filtered["kind"] as? String == "group")
        #expect(filtered["conjunction"] as? String == "or")
        #expect((filtered["children"] as? [[String: Any]])?.count == 2)

        await store.loadMore(client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.items.map(\.id) == ["f1", "f2"])
        #expect(!store.hasMore)
        let pageBody = try body(of: try #require(log.requests.last))
        #expect(pageBody["offset"] as? Int == 1)
        #expect((pageBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")

        await store.setFilterNode(userNode, client: mariner)
        #expect(log.requests.count == 3)
        await store.setFilterNode(nodeTestInvalidFilter(), client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.filterNode == userNode)

        await store.setFilterNode(nil, client: mariner)
        #expect(log.requests.count == 4)
        #expect(store.filterNode == nil)
        #expect(store.filter.isEmpty)
        #expect(store.appliedFilterCount == 0)
        let resetBody = try body(of: try #require(log.requests.last))
        #expect(resetBody["filter"] == nil)
        #expect(resetBody["offset"] == nil)
        #expect(store.items.map(\.id) == ["f1"])
        await store.setFilterNode(nil, client: mariner)
        #expect(log.requests.count == 4)

        await store.setFilter(BrowseFilter(watched: true), client: mariner)
        #expect(log.requests.count == 5)
        #expect(store.filterNode == nil)
        #expect(store.filter == BrowseFilter(watched: true))
        #expect(store.appliedFilterCount == 1)
        let typedBody = try body(of: try #require(log.requests.last))
        let typedFilter = try #require(typedBody["filter"] as? [String: Any])
        #expect(typedFilter["field"] as? String == "watched")
        #expect(typedBody["sorts"] as? [String] == ["rating_desc", "year_asc"])

        await store.setFilterNode(userNode, client: mariner)
        #expect(log.requests.count == 6)
        #expect(store.filterNode == userNode)
        #expect(store.filter.isEmpty)
        let switchedBody = try body(of: try #require(log.requests.last))
        #expect((switchedBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")

        await store.setFilterNode(nil, client: mariner)
        #expect(log.requests.count == 7)
        #expect(store.filterNode == nil)
        #expect(store.filter.isEmpty)
        #expect(try body(of: try #require(log.requests.last))["filter"] == nil)

        await store.setFilterNode(userNode, client: mariner)
        #expect(log.requests.count == 8)
        await store.setFilter(BrowseFilter(), client: mariner)
        #expect(log.requests.count == 9)
        #expect(store.filterNode == nil)
        #expect(store.filter.isEmpty)
        #expect(try body(of: try #require(log.requests.last))["filter"] == nil)

        #expect(store.sorts.map(\.rawValue) == ["rating_desc", "year_asc"])
    }

    @Test("favorites node filter keeps state across failures, retries and unauthorized expiry")
    func favoritesNodeFilterFailureRecovery() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: nodeTestFavoritesJSON(["f1"], total: 2, offset: 0))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let userNode = nodeTestUserFilter()
        let store = FavoritesStore(pageSize: 1)
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.hasMore)

        stub.setHandler { request in
            log.append(request)
            return .init(status: 503, json: #"{"code":"unavailable","message":"filter down"}"#)
        }
        await store.setFilterNode(userNode, client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.authExpired)
        let failedBody = try body(of: try #require(log.requests.last))
        #expect((failedBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")

        stub.setHandler { request in
            log.append(request)
            return .init(json: nodeTestFavoritesJSON(["f1"], total: 2, offset: 0))
        }
        await store.load(client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage == nil)
        let retryBody = try body(of: try #require(log.requests.last))
        #expect((retryBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")

        stub.setHandler { request in
            log.append(request)
            return .init(status: 503, json: #"{"code":"unavailable","message":"refresh failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.authExpired)

        stub.setHandler { request in
            log.append(request)
            return .init(status: 422, json: #"{"code":"invalid","message":"page failed"}"#)
        }
        await store.loadMore(client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasMore)
        let pageBody = try body(of: try #require(log.requests.last))
        #expect((pageBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")
        #expect(pageBody["offset"] as? Int == 1)

        stub.setHandler { request in
            log.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.load(client: mariner)
        #expect(store.filterNode == userNode)
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)

        stub.setHandler { request in
            log.append(request)
            return .init(json: nodeTestFavoritesJSON(["f1"], total: 2, offset: 0))
        }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        #expect(store.filterNode == userNode)
        #expect(store.items.map(\.id) == ["f1"])
        let recoveredBody = try body(of: try #require(log.requests.last))
        #expect((recoveredBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")
    }
}
