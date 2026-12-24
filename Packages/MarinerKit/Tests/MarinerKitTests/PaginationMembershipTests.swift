import Foundation
import Testing
@testable import MarinerKit

private func pmEntry(_ id: String) -> String {
    #"{"kind":"movie","item":{"id":"\#(id)","library_id":"lib","title":"Film","favorited":false}}"#
}

private func pmMusic(_ id: String) -> String {
    #"{"kind":"music","item":{"id":"\#(id)","library_id":"lib","title":"Track","favorited":false}}"#
}

private func pmMedia(_ id: String) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"Film","favorited":true}"#
}

private func pmPerson(_ id: String) -> String {
    #"{"id":"\#(id)","name":"Person \#(id)","credit_count":2}"#
}

private func pmBrowsePage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 40,
    cursor: String? = nil
) -> String {
    let items = ids.map(pmEntry).joined(separator: ",")
    let nextCursor = cursor.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":\#(nextCursor)}"#
}

private func pmFavoritesPage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 40
) -> String {
    let items = ids.map(pmMedia).joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

private func pmPeoplePage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 40
) -> String {
    let people = ids.map(pmPerson).joined(separator: ",")
    return #"{"people":[\#(people)],"total":\#(total),"offset":\#(offset),"limit":\#(limit)}"#
}

private func pmSearchPage(
    entries: [String],
    people: [String] = [],
    total: Int,
    offset: Int = 0,
    limit: Int = 20,
    suggestion: String? = nil
) -> String {
    let suggestionJSON = suggestion.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(entries.joined(separator: ","))],"people":[\#(people.map(pmPerson).joined(separator: ","))],"suggestion":\#(suggestionJSON),"total":\#(total),"offset":\#(offset),"limit":\#(limit)}"#
}

private func pmActivityPage(
    _ items: [(id: String, createdAt: Int)],
    total: Int
) -> String {
    let encoded = items.map { item in
        #"{"id":"\#(item.id)","event_name":"library.scanned","event_data":{},"created_at":\#(item.createdAt)}"#
    }.joined(separator: ",")
    return #"{"items":[\#(encoded)],"total":\#(total)}"#
}

private func pmSeasonDetail(_ id: String) -> String {
    #"{"season":{"id":"\#(id)","show_id":"s1","season_number":1,"name":"Season One"},"show":{"id":"s1","title":"Show"},"cast":[],"crew":[],"trailers":[],"genres":[]}"#
}

private func pmEpisodesPage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 20
) -> String {
    let items = ids.map { id in
        #"{"id":"\#(id)","library_id":"lib","title":"Episode","episode_number":1,"favorited":false}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

private func pmQuery(_ request: URLRequest, _ name: String) -> String? {
    guard let url = request.url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return nil
    }
    return components.queryItems?.first(where: { $0.name == name })?.value
}

private func pmBody(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]) ?? [:]
}

@Suite("Pagination membership", .timeLimit(.minutes(1)))
@MainActor
struct PaginationMembershipTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    @Test("store membership keeps order across overlaps, replacements, resets and removals")
    func membershipHelper() {
        var membership = StoreMembership()
        var items: [String] = []
        membership.replace(with: ["b", "a", "b"]) { $0 }
        items = ["b", "a", "b"]
        membership.appendUnique(["a", "c", "d", "c"], to: &items) { $0 }
        #expect(items == ["b", "a", "b", "c", "d"])
        membership.appendUnique([], to: &items) { $0 }
        #expect(items == ["b", "a", "b", "c", "d"])

        membership.replace(with: ["d"]) { $0 }
        items = ["d"]
        membership.appendUnique(["a", "d", "e", "e"], to: &items) { $0 }
        #expect(items == ["d", "a", "e"])

        items.removeAll { $0 == "a" }
        membership.remove("a")
        membership.appendUnique(["a", "e"], to: &items) { $0 }
        #expect(items == ["d", "e", "a"])

        membership.reset()
        items = []
        membership.appendUnique(["b", "a", "b"], to: &items) { $0 }
        #expect(items == ["b", "a"])
    }

    @Test("Cycling cursors fall back to offsets without replaying a consumed cursor")
    func cyclingCursors() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch log.requests.count {
            case 1: return .init(json: pmBrowsePage(["m1"], total: 4, cursor: "a"))
            case 2: return .init(json: pmBrowsePage(["m2"], total: 4, cursor: "b"))
            case 3: return .init(json: pmBrowsePage(["m3"], total: 4, cursor: "a"))
            default: return .init(json: pmBrowsePage(["m4"], total: 4, offset: 3, cursor: "b"))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = BrowseStore(scope: .all, pageSize: 1)
        await store.load(client: mariner)
        for _ in 0..<3 { await store.loadMore(client: mariner) }
        #expect(log.requests.compactMap { pmBody($0)["cursor"] as? String } == ["a", "b"])
        #expect(log.requests.compactMap { pmBody($0)["offset"] as? Int } == [3])
        #expect(!store.hasMore)
    }

    @Test("An overlapping feed stops automatic paging on a stall or error, then resumes after retry")
    func automaticPaging() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch log.requests.count {
            case 1...3: return .init(json: pmBrowsePage(["m1"], total: 5))
            case 4: return .init(status: 422, json: #"{"code":"invalid"}"#)
            case 5: return .init(json: pmBrowsePage(["m2"], total: 5, offset: 3))
            default: return .init(json: pmBrowsePage(["m3"], total: 5, offset: 4))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = BrowseStore(scope: .all, pageSize: 1)
        #expect(store.pageFooter == .hidden)
        await store.load(client: mariner)
        let first = store.pageFooter
        guard case .automatic = first else { Issue.record("Expected a visible-end trigger"); return }
        await store.loadMore(client: mariner)
        #expect(store.pageFooter != first)
        await store.loadMore(client: mariner)
        #expect(store.pageFooter == .stalled)
        await store.loadMore(client: mariner)
        #expect(store.pageFooter == .failed(AppLanguage.strings.errors.requestRejected))
        #expect(store.items.map(\.id) == ["m1"])
        await store.loadMore(client: mariner)
        guard case .automatic = store.pageFooter else { Issue.record("Retry did not resume paging"); return }
        await store.loadMore(client: mariner)
        #expect(store.pageFooter == .hidden)
        #expect(log.requests.compactMap { pmBody($0)["offset"] as? Int } == [1, 2, 3, 3, 4])
    }

    @Test("BrowseStore replaces membership on refresh and sort resets while keeping raw offsets")
    func browseMembership() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let count = log.requests.count
            switch count {
            case 1:
                return .init(json: pmBrowsePage(["m1", "m1", "m2", "m3"], total: 12, limit: 4))
            case 2:
                return .init(json: pmBrowsePage(["m3", "m4", "m4", "m5"], total: 12, offset: 4, limit: 4))
            case 3:
                return .init(json: pmBrowsePage(["m6"], total: 12, offset: 8, limit: 4))
            case 4:
                return .init(json: pmBrowsePage(["m4", "m5"], total: 6, limit: 4))
            case 5:
                return .init(json: pmBrowsePage(["m1", "m4", "m6"], total: 7, offset: 2, limit: 4))
            case 6:
                return .init(status: 422, json: #"{"code":"invalid","message":"bad filter"}"#)
            case 7:
                return .init(json: pmBrowsePage(["m1"], total: 4, limit: 4))
            case 8:
                return .init(json: pmBrowsePage(["m2", "m1", "m3"], total: 4, offset: 1, limit: 4))
            case 9:
                return .init(json: pmBrowsePage(["m3"], total: 4, limit: 4))
            default:
                return .init(json: pmBrowsePage(["m1", "m3", "m4"], total: 4, offset: 1, limit: 4))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = BrowseStore(scope: .all, pageSize: 4)
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m1", "m2", "m3"])
        #expect(store.hasMore)

        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m1", "m2", "m3", "m4", "m5"])
        #expect(pmBody(log.requests[1])["offset"] as? Int == 4)

        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m1", "m2", "m3", "m4", "m5", "m6"])
        #expect(pmBody(log.requests[2])["offset"] as? Int == 8)

        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m4", "m5"])
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m4", "m5", "m1", "m6"])
        #expect(pmBody(log.requests[4])["offset"] as? Int == 2)

        await store.setFilter(BrowseFilter(watched: true), client: mariner)
        #expect(store.items.isEmpty && !store.hasLoaded && !store.hasMore)
        #expect(store.errorMessage != nil)

        await store.setFilter(BrowseFilter(watched: false), client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(pmBody(log.requests[7])["offset"] as? Int == 1)

        await store.setSort(.ratingDesc, client: mariner)
        #expect(store.items.map(\.id) == ["m3"])
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m3", "m1", "m4"])
        #expect(pmBody(log.requests[9])["offset"] as? Int == 1)
        #expect(!store.hasMore)
    }

    @Test("FavoritesStore resets membership on sort changes and preserves raw offsets")
    func favoritesMembership() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch log.requests.count {
            case 1:
                return .init(json: pmFavoritesPage(["f1", "f2"], total: 5, limit: 2))
            case 2:
                return .init(json: pmFavoritesPage(["f2", "f3", "f3"], total: 5, offset: 2, limit: 2))
            case 3:
                return .init(json: pmFavoritesPage(["f2"], total: 3, limit: 2))
            default:
                return .init(json: pmFavoritesPage(["f1", "f2"], total: 3, offset: 1, limit: 2))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = FavoritesStore(pageSize: 2)
        await store.load(client: mariner)
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["f1", "f2", "f3"])
        #expect(pmBody(log.requests[1])["offset"] as? Int == 2)
        #expect(!store.hasMore)

        await store.setSort(.titleAsc, client: mariner)
        #expect(store.items.map(\.id) == ["f2"])
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["f2", "f1"])
        #expect(pmBody(log.requests[3])["offset"] as? Int == 1)
        #expect(!store.hasMore)
    }

    @Test("PeopleStore resets membership on sort and role changes while keeping raw offsets")
    func peopleMembership() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch log.requests.count {
            case 1:
                return .init(json: pmPeoplePage(["p1", "p2", "p1"], total: 6, limit: 2))
            case 2:
                return .init(json: pmPeoplePage(["p2", "p3", "p3"], total: 6, offset: 3, limit: 2))
            case 3:
                return .init(json: pmPeoplePage(["p3"], total: 4, limit: 2))
            case 4:
                return .init(json: pmPeoplePage(["p1", "p3", "p4"], total: 4, offset: 1, limit: 2))
            case 5:
                return .init(json: pmPeoplePage(["p4", "p5"], total: 5, limit: 2))
            default:
                return .init(json: pmPeoplePage(["p1", "p5"], total: 5, offset: 2, limit: 2))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = PeopleStore(pageSize: 2)
        await store.load(client: mariner)
        #expect(store.people.map(\.id) == ["p1", "p2"])
        #expect(pmQuery(log.requests[0], "offset") == "0")
        await store.loadMore(client: mariner)
        #expect(store.people.map(\.id) == ["p1", "p2", "p3"])
        #expect(pmQuery(log.requests[1], "offset") == "3")
        #expect(pmQuery(log.requests[1], "limit") == "2")
        #expect(!store.hasMore)

        await store.setSort(.name, client: mariner)
        #expect(store.people.map(\.id) == ["p3"])
        await store.loadMore(client: mariner)
        #expect(store.people.map(\.id) == ["p3", "p1", "p4"])
        #expect(pmQuery(log.requests[3], "offset") == "1")

        await store.setRoles([.actor], client: mariner)
        #expect(store.people.map(\.id) == ["p4", "p5"])
        await store.loadMore(client: mariner)
        #expect(store.people.map(\.id) == ["p4", "p5", "p1"])
        #expect(pmQuery(log.requests[5], "offset") == "2")
        #expect(pmQuery(log.requests[5], "role") == "actor")
    }

    @Test("ActivityStore rebuilds membership on refresh and pages past overlaps")
    func activityMembership() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch log.requests.count {
            case 1:
                return .init(json: pmActivityPage(
                    [("a1", 500), ("a1", 500), ("a2", 400)],
                    total: 6
                ))
            case 2:
                return .init(json: pmActivityPage(
                    [("a2", 400), ("a3", 300), ("a3", 300)],
                    total: 6
                ))
            case 3:
                return .init(json: pmActivityPage(
                    [("a3", 300), ("a4", 200)],
                    total: 5
                ))
            default:
                return .init(json: pmActivityPage(
                    [("a1", 500), ("a3", 300), ("a5", 100)],
                    total: 5
                ))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = ActivityStore(perPage: 2)
        await store.load(client: mariner)
        #expect(store.entries.map(\.id) == ["a1", "a2"])
        #expect(store.hasMore)
        await store.loadMore(client: mariner)
        #expect(store.entries.map(\.id) == ["a1", "a2", "a3"])
        #expect(!store.hasMore)

        await store.refresh(client: mariner)
        #expect(store.entries.map(\.id) == ["a3", "a4"])
        #expect(store.hasMore)
        await store.loadMore(client: mariner)
        #expect(store.entries.map(\.id) == ["a3", "a4", "a1", "a5"])
        #expect(!store.hasMore)
        let pages = log.requests.compactMap { pmQuery($0, "page") }
        #expect(pages == ["0", "1", "0", "1"])
    }

    @Test("SeasonDetailStore rebuilds membership on refresh and season changes")
    func seasonMembership() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let count = log.requests.count
            if path == "/api/v1/seasons/sea1" {
                return .init(json: pmSeasonDetail("sea1"))
            }
            if path == "/api/v1/seasons/sea2" {
                return .init(json: pmSeasonDetail("sea2"))
            }
            if path.hasSuffix("/sea1/items") {
                switch count {
                case 2: return .init(json: pmEpisodesPage(["e1", "e2"], total: 5, limit: 2))
                case 3: return .init(json: pmEpisodesPage(["e2", "e3"], total: 5, offset: 2, limit: 2))
                case 5: return .init(json: pmEpisodesPage(["e3", "e4"], total: 5, limit: 2))
                default: return .init(json: pmEpisodesPage(["e1", "e3", "e5"], total: 5, offset: 2, limit: 2))
                }
            }
            if count == 8 {
                return .init(json: pmEpisodesPage(["x1"], total: 2, limit: 2))
            }
            return .init(json: pmEpisodesPage(["e1", "x1", "x2"], total: 2, offset: 1, limit: 2))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = SeasonDetailStore(pageSize: 2)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        await store.loadMore(client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])

        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.episodes.map(\.id) == ["e3", "e4"])
        await store.loadMore(client: mariner)
        #expect(store.episodes.map(\.id) == ["e3", "e4", "e1", "e5"])
        #expect(!store.hasMore)

        await store.load(seasonId: "sea2", client: mariner)
        #expect(store.episodes.map(\.id) == ["x1"])
        await store.loadMore(client: mariner)
        #expect(store.episodes.map(\.id) == ["x1", "e1", "x2"])
        #expect(!store.hasMore)

        let itemRequests = log.requests.filter { $0.url?.path.hasSuffix("/items") == true }
        #expect(itemRequests.compactMap { pmQuery($0, "offset") } == ["0", "2", "0", "2", "0", "1"])
    }

    @Test("SmartPlaylistDetailStore rebuilds membership on refresh and keeps raw offsets")
    func smartPlaylistMembership() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/smart-playlists" {
                return .init(json: #"[{"id":"sp1","name":"Recent","rules":null,"sorts":null,"created_at":1,"updated_at":2}]"#)
            }
            let itemsCount = log.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count
            switch itemsCount {
            case 1:
                return .init(json: pmBrowsePage(["m1", "m2"], total: 5, limit: 40))
            case 2:
                return .init(json: pmBrowsePage(["m2", "m3"], total: 5, offset: 2, limit: 40))
            case 3:
                return .init(json: pmBrowsePage(["m3", "m4"], total: 5, limit: 40))
            default:
                return .init(json: pmBrowsePage(["m1", "m3", "m5"], total: 5, offset: 2, limit: 40))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = SmartPlaylistDetailStore(playlistId: "sp1")
        await store.load(client: mariner)
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(store.hasMore)

        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m3", "m4"])
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m3", "m4", "m1", "m5"])
        #expect(!store.hasMore)
        let itemRequests = log.requests.filter { $0.url?.path.hasSuffix("/items") == true }
        #expect(itemRequests.compactMap { pmQuery($0, "offset") } == ["0", "2", "0", "2"])
    }

    @Test("SearchStore keeps separate item and people membership with raw filtered offsets")
    func searchMembership() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch log.requests.count {
            case 1:
                return .init(json: pmSearchPage(
                    entries: [pmEntry("m1"), pmEntry("m1"), pmEntry("m2")],
                    people: ["p1", "p1"],
                    total: 7
                ))
            case 2:
                return .init(json: pmSearchPage(
                    entries: [pmEntry("m2"), pmMusic("mu9"), pmEntry("m3"), pmEntry("m3")],
                    people: ["p1", "p2", "p2"],
                    total: 10,
                    offset: 3
                ))
            case 3:
                return .init(json: pmSearchPage(
                    entries: [pmMusic("mu10"), pmEntry("m4")],
                    people: ["p2", "p3"],
                    total: 11,
                    offset: 7
                ))
            case 4:
                return .init(json: pmSearchPage(
                    entries: [pmEntry("m2"), pmEntry("m4")],
                    people: ["p2"],
                    total: 4
                ))
            default:
                return .init(json: pmSearchPage(
                    entries: [pmEntry("m1"), pmEntry("m2"), pmEntry("m4")],
                    people: ["p1", "p2"],
                    total: 5,
                    offset: 2
                ))
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let store = SearchStore()
        await store.search(query: "film", scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(store.results?.people.map(\.id) == ["p1", "p1"])

        await store.loadMore(scope: .movie, client: mariner)
        #expect(pmQuery(log.requests[1], "offset") == "3")
        #expect(store.results?.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(store.results?.people.map(\.id) == ["p1", "p1", "p2"])

        await store.loadMore(scope: .movie, client: mariner)
        #expect(pmQuery(log.requests[2], "offset") == "7")
        #expect(store.results?.items.map(\.id) == ["m1", "m2", "m3", "m4"])
        #expect(store.results?.people.map(\.id) == ["p1", "p1", "p2", "p3"])

        await store.search(query: "film", scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m2", "m4"])
        #expect(store.results?.people.map(\.id) == ["p2"])
        #expect(store.hasMore)

        await store.loadMore(scope: .movie, client: mariner)
        #expect(pmQuery(log.requests[4], "offset") == "2")
        #expect(store.results?.items.map(\.id) == ["m2", "m4", "m1"])
        #expect(store.results?.people.map(\.id) == ["p2", "p1"])
        #expect(!store.hasMore)
    }

    @Test("stale and cancelled SearchStore pages do not mutate membership")
    func searchStaleAndCancelledMembership() async {
        let store = SearchStore()
        let stub = StubSession { _ in
            .init(json: pmSearchPage(entries: [pmEntry("m1"), pmEntry("m2")], total: 4))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        await store.search(query: "film", scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(store.hasMore)

        let oldBarrier = ResponseBarrier()
        stub.setHandler { _ in
            oldBarrier.hold(.init(json: pmSearchPage(
                entries: [pmEntry("stale1"), pmEntry("stale2")],
                total: 4,
                offset: 2
            )))
        }
        let stale = Task { await store.loadMore(scope: .movie, client: mariner) }
        await oldBarrier.waitForRequest()

        stub.setHandler { request in
            if pmQuery(request, "q") == "other", pmQuery(request, "offset") == "0" {
                return .init(json: pmSearchPage(
                    entries: [pmEntry("m4")],
                    people: ["p4"],
                    total: 4
                ))
            }
            return .init(json: pmSearchPage(
                entries: [pmEntry("m1"), pmEntry("m4"), pmEntry("m5")],
                people: ["p4", "p6"],
                total: 5,
                offset: 1
            ))
        }
        await store.search(query: "other", scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m4"])
        oldBarrier.release()
        await stale.value
        #expect(store.results?.items.map(\.id) == ["m4"])
        #expect(store.results?.people.map(\.id) == ["p4"])

        await store.loadMore(scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m4", "m1", "m5"])
        #expect(store.results?.people.map(\.id) == ["p4", "p6"])
        #expect(store.hasMore)

        let cancelledBarrier = ResponseBarrier()
        stub.setHandler { _ in
            cancelledBarrier.hold(.init(json: pmSearchPage(
                entries: [pmEntry("m2")],
                people: ["p7"],
                total: 6,
                offset: 4
            )))
        }
        let cancelled = Task { await store.loadMore(scope: .movie, client: mariner) }
        await cancelledBarrier.waitForRequest()
        cancelled.cancel()
        cancelledBarrier.release()
        await cancelled.value
        #expect(store.results?.items.map(\.id) == ["m4", "m1", "m5"])
        #expect(store.results?.people.map(\.id) == ["p4", "p6"])
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(json: pmSearchPage(
                entries: [pmEntry("m2"), pmEntry("m5")],
                people: ["p7"],
                total: 6,
                offset: 4
            ))
        }
        await store.loadMore(scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m4", "m1", "m5", "m2"])
        #expect(store.results?.people.map(\.id) == ["p4", "p6", "p7"])
        #expect(!store.hasMore)
    }
}
