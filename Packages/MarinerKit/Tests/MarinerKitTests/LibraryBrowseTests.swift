import Foundation
import Testing
@testable import MarinerKit

private let filmLibrary = MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)
private let tvLibrary = MediaLibrary(id: "shows", name: "Shows", type: "tv", itemCount: 3)
private let musicLibrary = MediaLibrary(id: "music", name: "Music", type: "music", itemCount: 4)
private let archiveLibrary = MediaLibrary(id: "archive", name: "Archive", type: "other", itemCount: 1)

@Suite("Library browse models")
struct LibraryBrowseModelTests {
    @Test("video libraries keep other libraries and exclude music")
    func videoLibraries() {
        let feed = HomeResponse(libraries: [filmLibrary, tvLibrary, musicLibrary, archiveLibrary])
        #expect(feed.videoLibraries.map(\.id) == ["films", "shows", "archive"])
        #expect(feed.libraries(in: nil).map(\.id) == ["films", "shows", "archive"])
    }

    @Test("sections restrict libraries to their media type")
    func sectionLibraries() {
        let feed = HomeResponse(libraries: [filmLibrary, tvLibrary, musicLibrary, archiveLibrary])
        #expect(feed.libraries(in: .movie).map(\.id) == ["films"])
        #expect(feed.libraries(in: .tv).map(\.id) == ["shows"])
        #expect(LibrarySection.movie.kind == "movie")
        #expect(LibrarySection.tv.kind == "tv")
        #expect(HomeResponse(libraries: [musicLibrary]).libraries(in: .movie).isEmpty)
    }

    @Test("resolved library prefers the requested accessible library and falls back to first")
    func resolvedLibrary() {
        let feed = HomeResponse(libraries: [filmLibrary, tvLibrary, musicLibrary])
        #expect(feed.resolvedLibrary(id: "shows")?.id == "shows")
        #expect(feed.resolvedLibrary(id: "missing")?.id == "films")
        #expect(feed.resolvedLibrary(id: nil)?.id == "films")
        #expect(feed.resolvedLibrary(id: "music")?.id == "films")
        #expect(feed.resolvedLibrary(id: nil, in: .tv)?.id == "shows")
        #expect(feed.resolvedLibrary(id: "films", in: .tv)?.id == "shows")
        #expect(HomeResponse(libraries: [musicLibrary]).resolvedLibrary(id: nil) == nil)
    }

    @Test("section filter encodes the verified kind-in text list clause")
    func sectionFilterEncoding() throws {
        let data = try JSONEncoder().encode(LibrarySection.tv.filterNode)
        let node = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(node["kind"] as? String == "clause")
        #expect(node["field"] as? String == "kind")
        #expect(node["operator"] as? String == "in")
        let value = try #require(node["value"] as? [String: Any])
        #expect(value["type"] as? String == "text_list")
        #expect(value["value"] as? [String] == ["tv"])
    }

    @Test("typed text list values encode with the server tag and content")
    func textListEncoding() throws {
        let data = try JSONEncoder().encode(
            BrowseFilterNode.clause(
                field: "library",
                op: "in",
                value: .textList(["films", "shows"])
            )
        )
        let node = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let value = try #require(node["value"] as? [String: Any])
        #expect(value["type"] as? String == "text_list")
        #expect(value["value"] as? [String] == ["films", "shows"])
    }

    @Test("show count copy pluralizes in every shipped locale")
    func showCountCopy() {
        #expect(AppStrings.english.showCount(1) == "1 show")
        #expect(AppStrings.english.showCount(2) == "2 shows")
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(!catalog.showCount(1).isEmpty)
            #expect(catalog.showCount(2).contains("2"))
            #expect(!catalog.libraries.browseAll.isEmpty)
            #expect(!catalog.libraries.switcherLabel.isEmpty)
        }
    }
}

@Suite("Library browse requests")
@MainActor
struct LibraryBrowseRequestTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
    }

    @Test("section scope lists all libraries with pinned kind membership across paging and filters")
    func sectionRequests() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let offset = body?["offset"] as? Int
            if offset == 1 {
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Two","favorited":false}}],"total":2,"offset":1,"limit":1,"next_cursor":null}"#)
            }
            return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"One","favorited":false}}],"total":2,"offset":0,"limit":1,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }

        let store = BrowseStore(
            scope: .all,
            sort: .addedDesc,
            baseFilter: LibrarySection.movie.filterNode,
            pageSize: 1
        )
        await store.load(client: client(stub))
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        let first = try body(of: try #require(log.requests.first))
        let scope = try #require(first["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "all")
        #expect(scope["id"] == nil)
        #expect(first["sorts"] as? [String] == ["added_desc"])
        #expect(first["filter"] as? [String: Any] != nil)

        await store.loadMore(client: client(stub))
        #expect(store.items.map(\.id) == ["m1", "m2"])
        let pageBody = try body(of: try #require(log.requests.last))
        #expect(pageBody["offset"] as? Int == 1)
        #expect(pageBody["filter"] as? [String: Any] != nil)

        await store.setFilter(BrowseFilter(watched: true), client: client(stub))
        let filtered = try body(of: try #require(log.requests.last))
        let group = try #require(filtered["filter"] as? [String: Any])
        #expect(group["kind"] as? String == "group")
        #expect(group["conjunction"] as? String == "and")
        let children = try #require(group["children"] as? [[String: Any]])
        #expect(children.count == 2)
        #expect(children[0]["field"] as? String == "kind")
        #expect(children[0]["operator"] as? String == "in")
        let kindValue = try #require(children[0]["value"] as? [String: Any])
        #expect(kindValue["type"] as? String == "text_list")
        #expect(kindValue["value"] as? [String] == ["movie"])
        #expect(children[1]["field"] as? String == "watched")

        await store.setSort(.ratingDesc, client: client(stub))
        let sorted = try body(of: try #require(log.requests.last))
        #expect(sorted["sorts"] as? [String] == ["rating_desc"])
        #expect(sorted["filter"] as? [String: Any] != nil)

        await store.setFilter(BrowseFilter(), client: client(stub))
        let cleared = try body(of: try #require(log.requests.last))
        let clearedFilter = try #require(cleared["filter"] as? [String: Any])
        #expect(clearedFilter["field"] as? String == "kind")
        #expect(clearedFilter["operator"] as? String == "in")
    }

    @Test("library scope keeps the requested library id and no pinned filter")
    func libraryScopeRequests() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: #"{"items":[],"total":0,"offset":0,"limit":40,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }

        let store = BrowseStore(scope: .library(id: "shows"), sort: .addedDesc)
        await store.load(client: client(stub))
        let body = try body(of: try #require(log.requests.first))
        let scope = try #require(body["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "library")
        #expect(scope["id"] as? String == "shows")
        #expect(body["filter"] == nil)
    }
}
