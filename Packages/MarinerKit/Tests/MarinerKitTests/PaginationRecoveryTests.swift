import Foundation
import Testing
@testable import MarinerKit

enum PagerKind: String, CaseIterable, Sendable {
    case browse
    case favorites
    case people
    case activity
    case smartPlaylist
    case season
    case search
    case personCredits
}

private final class PagerControl: @unchecked Sendable {
    enum PageMode {
        case normal
        case hold(ResponseBarrier)
        case cancelError
    }

    private let lock = NSLock()
    private var mode: PageMode = .normal

    func setPageMode(_ mode: PageMode) {
        lock.withLock { self.mode = mode }
    }

    func pageMode() -> PageMode {
        lock.withLock { mode }
    }
}

private func pagerEntry(_ id: String) -> String {
    #"{"kind":"movie","item":{"id":"\#(id)","library_id":"lib","title":"Film","favorited":false}}"#
}

private func pagerMedia(_ id: String) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"Film","favorited":true}"#
}

private func pagerPerson(_ id: String) -> String {
    #"{"id":"\#(id)","name":"Person \#(id)","credit_count":2}"#
}

private func pagerActivity(_ id: String, createdAt: Int) -> String {
    #"{"id":"\#(id)","event_name":"library.scanned","event_data":{},"created_at":\#(createdAt)}"#
}

private func pagerEpisode(_ id: String) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"Episode","episode_number":1,"favorited":false}"#
}

private func pagerBody(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]) ?? [:]
}

private func pagerQuery(_ request: URLRequest, _ name: String) -> String? {
    guard let url = request.url,
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
        return nil
    }
    return items.first(where: { $0.name == name })?.value
}

private func pagerIsPageRequest(_ request: URLRequest, kind: PagerKind) -> Bool {
    let path = request.url?.path ?? ""
    switch kind {
    case .browse, .personCredits:
        return path == "/api/v1/browse" && pagerBody(request)["offset"] != nil
    case .favorites:
        return path == "/api/v1/browse/favorites" && pagerBody(request)["offset"] != nil
    case .people:
        return path == "/api/v1/people" && (pagerQuery(request, "offset") ?? "0") != "0"
    case .activity:
        return path == "/api/v1/activity-feed" && (pagerQuery(request, "page") ?? "0") != "0"
    case .smartPlaylist:
        return path.hasSuffix("/smart-playlists/sp1/items")
            && (pagerQuery(request, "offset") ?? "0") != "0"
    case .season:
        return path.hasSuffix("/seasons/sea1/items")
            && (pagerQuery(request, "offset") ?? "0") != "0"
    case .search:
        return path == "/api/v1/search" && (pagerQuery(request, "offset") ?? "0") != "0"
    }
}

private func pagerInitialResponse(_ request: URLRequest, kind: PagerKind) -> MockURLProtocol.Stub {
    switch kind {
    case .browse, .personCredits:
        let items = [pagerEntry("m1"), pagerEntry("m2")].joined(separator: ",")
        return .init(json: #"{"items":[\#(items)],"total":3,"offset":0,"limit":2,"next_cursor":null}"#)
    case .favorites:
        let items = [pagerMedia("f1"), pagerMedia("f2")].joined(separator: ",")
        return .init(json: #"{"items":[\#(items)],"total":3,"offset":0,"limit":2,"next_cursor":null}"#)
    case .people:
        let people = [pagerPerson("p1"), pagerPerson("p2")].joined(separator: ",")
        return .init(json: #"{"people":[\#(people)],"total":3,"offset":0,"limit":2}"#)
    case .activity:
        let items = [pagerActivity("a1", createdAt: 300), pagerActivity("a2", createdAt: 200)]
            .joined(separator: ",")
        return .init(json: #"{"items":[\#(items)],"total":3}"#)
    case .smartPlaylist:
        if request.url?.path == "/api/v1/smart-playlists" {
            return .init(
                json: #"[{"id":"sp1","name":"Recent","rules":null,"sorts":null,"created_at":1,"updated_at":2}]"#
            )
        }
        return .init(
            json: #"{"items":[\#(pagerEntry("m1"))],"total":2,"offset":0,"limit":40,"next_cursor":null}"#
        )
    case .season:
        if request.url?.path == "/api/v1/seasons/sea1" {
            return .init(json: pagerSeasonDetail)
        }
        let items = [pagerEpisode("e1"), pagerEpisode("e2")].joined(separator: ",")
        return .init(json: #"{"items":[\#(items)],"total":3,"offset":0,"limit":2,"next_cursor":null}"#)
    case .search:
        return .init(
            json: #"{"items":[\#(pagerEntry("m1"))],"people":[],"suggestion":null,"total":2,"offset":0,"limit":20}"#
        )
    }
}

private let pagerSeasonDetail = #"{"season":{"id":"sea1","show_id":"s1","season_number":1,"name":"Season One"},"show":{"id":"s1","title":"Show"},"cast":[],"crew":[],"trailers":[],"genres":[]}"#

private func pagerPageResponse(_ request: URLRequest, kind: PagerKind) -> MockURLProtocol.Stub {
    switch kind {
    case .browse, .personCredits:
        return .init(
            json: #"{"items":[\#(pagerEntry("m3"))],"total":3,"offset":2,"limit":2,"next_cursor":null}"#
        )
    case .favorites:
        return .init(
            json: #"{"items":[\#(pagerMedia("f3"))],"total":3,"offset":2,"limit":2,"next_cursor":null}"#
        )
    case .people:
        return .init(json: #"{"people":[\#(pagerPerson("p3"))],"total":3,"offset":2,"limit":2}"#)
    case .activity:
        return .init(json: #"{"items":[\#(pagerActivity("a3", createdAt: 100))],"total":3}"#)
    case .smartPlaylist:
        return .init(
            json: #"{"items":[\#(pagerEntry("m2"))],"total":2,"offset":1,"limit":40,"next_cursor":null}"#
        )
    case .season:
        return .init(
            json: #"{"items":[\#(pagerEpisode("e3"))],"total":3,"offset":2,"limit":2,"next_cursor":null}"#
        )
    case .search:
        return .init(
            json: #"{"items":[\#(pagerEntry("m2"))],"people":[],"suggestion":null,"total":2,"offset":1,"limit":20}"#
        )
    }
}

private func pagerResponse(_ request: URLRequest, kind: PagerKind) -> MockURLProtocol.Stub {
    if pagerIsPageRequest(request, kind: kind) {
        return pagerPageResponse(request, kind: kind)
    }
    return pagerInitialResponse(request, kind: kind)
}

private func pagerInitialIDs(_ kind: PagerKind) -> [String] {
    switch kind {
    case .browse, .personCredits: ["m1", "m2"]
    case .favorites: ["f1", "f2"]
    case .people: ["p1", "p2"]
    case .activity: ["a1", "a2"]
    case .smartPlaylist: ["m1"]
    case .season: ["e1", "e2"]
    case .search: ["m1"]
    }
}

private func pagerFinalIDs(_ kind: PagerKind) -> [String] {
    switch kind {
    case .browse, .personCredits: ["m1", "m2", "m3"]
    case .favorites: ["f1", "f2", "f3"]
    case .people: ["p1", "p2", "p3"]
    case .activity: ["a1", "a2", "a3"]
    case .smartPlaylist: ["m1", "m2"]
    case .season: ["e1", "e2", "e3"]
    case .search: ["m1", "m2"]
    }
}

@MainActor
private struct PagerHarness {
    let loadInitial: @MainActor () async -> Void
    let loadMore: @MainActor () async -> Void
    let footer: @MainActor () -> PageFooter
    let itemIDs: @MainActor () -> [String]
    let hasLoaded: @MainActor () -> Bool
    let hasMore: @MainActor () -> Bool
    let isLoadingMore: @MainActor () -> Bool
    let errorMessage: @MainActor () -> String?
    let loadMoreError: @MainActor () -> String?
    let authExpired: @MainActor () -> Bool
}

@MainActor
private func makePagerHarness(kind: PagerKind, client: MarinerClient) -> PagerHarness {
    switch kind {
    case .browse:
        let store = BrowseStore(scope: .all, pageSize: 2)
        return PagerHarness(
            loadInitial: { await store.load(client: client) },
            loadMore: { await store.loadMore(client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.items.map(\.id) },
            hasLoaded: { store.hasLoaded },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .favorites:
        let store = FavoritesStore(pageSize: 2)
        return PagerHarness(
            loadInitial: { await store.load(client: client) },
            loadMore: { await store.loadMore(client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.items.map(\.id) },
            hasLoaded: { store.hasLoaded },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .people:
        let store = PeopleStore(pageSize: 2)
        return PagerHarness(
            loadInitial: { await store.load(client: client) },
            loadMore: { await store.loadMore(client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.people.map(\.id) },
            hasLoaded: { store.hasLoaded },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .activity:
        let store = ActivityStore(perPage: 2)
        return PagerHarness(
            loadInitial: { await store.load(client: client) },
            loadMore: { await store.loadMore(client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.entries.map(\.id) },
            hasLoaded: { store.hasLoaded },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .smartPlaylist:
        let store = SmartPlaylistDetailStore(playlistId: "sp1")
        return PagerHarness(
            loadInitial: { await store.load(client: client) },
            loadMore: { await store.loadMore(client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.items.map(\.id) },
            hasLoaded: { store.hasLoaded },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .season:
        let store = SeasonDetailStore(pageSize: 2)
        return PagerHarness(
            loadInitial: { await store.load(seasonId: "sea1", client: client) },
            loadMore: { await store.loadMore(client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.episodes.map(\.id) },
            hasLoaded: { store.hasLoadedEpisodes },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .search:
        let store = SearchStore()
        return PagerHarness(
            loadInitial: { await store.search(query: "film", scope: .all, client: client) },
            loadMore: { await store.loadMore(scope: .all, client: client) },
            footer: { store.pageFooter },
            itemIDs: { store.results?.items.map(\.id) ?? [] },
            hasLoaded: { store.results != nil },
            hasMore: { store.hasMore },
            isLoadingMore: { store.isLoadingMore },
            errorMessage: { store.errorMessage },
            loadMoreError: { store.loadMoreError },
            authExpired: { store.authExpired }
        )
    case .personCredits:
        let store = PersonDetailStore(creditPageSize: 2)
        return PagerHarness(
            loadInitial: { await store.loadCredits(personId: "p1", client: client) },
            loadMore: { await store.loadMoreCredits(personId: "p1", client: client) },
            footer: { store.creditsPageFooter },
            itemIDs: { store.credits.map(\.id) },
            hasLoaded: { store.creditsHasLoaded },
            hasMore: { store.creditsHasMore },
            isLoadingMore: { store.creditsIsLoadingMore },
            errorMessage: { store.creditsErrorMessage },
            loadMoreError: { store.creditsLoadMoreError },
            authExpired: { store.creditsAuthExpired }
        )
    }
}

@Suite("Pagination recovery", .timeLimit(.minutes(1)))
@MainActor
struct PaginationRecoveryTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func makeStub(
        kind: PagerKind,
        log: RequestLog,
        control: PagerControl
    ) -> StubSession {
        StubSession { request in
            log.append(request)
            guard pagerIsPageRequest(request, kind: kind) else {
                return pagerResponse(request, kind: kind)
            }
            switch control.pageMode() {
            case .normal:
                return pagerResponse(request, kind: kind)
            case let .hold(barrier):
                return barrier.hold(pagerResponse(request, kind: kind))
            case .cancelError:
                throw URLError(.cancelled)
            }
        }
    }

    @Test("intentional task cancellation rearms every pager without errors or retries",
          arguments: PagerKind.allCases)
    func intentionalCancellationRearms(kind: PagerKind) async throws {
        let log = RequestLog()
        let control = PagerControl()
        let stub = makeStub(kind: kind, log: log, control: control)
        defer { stub.invalidate() }
        let mariner = client(stub)
        let harness = makePagerHarness(kind: kind, client: mariner)

        await harness.loadInitial()
        let initialIDs = pagerInitialIDs(kind)
        #expect(harness.hasLoaded())
        #expect(harness.itemIDs() == initialIDs)
        #expect(harness.hasMore())
        guard case let .automatic(initialBoundary, false) = harness.footer() else {
            Issue.record("\(kind) expected an automatic footer after its first page")
            return
        }
        let baseline = log.requests.count

        for attempt in 0..<2 {
            let barrier = ResponseBarrier()
            control.setPageMode(.hold(barrier))
            guard case let .automatic(previousBoundary, false) = harness.footer() else {
                Issue.record("\(kind) footer was not automatic before cancellation")
                return
            }
            let paging = Task { await harness.loadMore() }
            await barrier.waitForRequest()
            if case let .automatic(activeBoundary, true) = harness.footer() {
                #expect(activeBoundary == previousBoundary)
            } else {
                Issue.record("\(kind) expected a loading automatic footer")
            }

            paging.cancel()
            barrier.release()
            await paging.value

            #expect(harness.itemIDs() == initialIDs)
            #expect(harness.hasMore())
            #expect(!harness.isLoadingMore())
            #expect(harness.errorMessage() == nil)
            #expect(harness.loadMoreError() == nil)
            #expect(!harness.authExpired())
            #expect(log.requests.count == baseline + attempt + 1)
            guard case let .automatic(rearmed, false) = harness.footer() else {
                Issue.record("\(kind) cancelled page left a non-automatic footer")
                return
            }
            #expect(rearmed != previousBoundary)
            if attempt == 0 {
                #expect(rearmed != initialBoundary)
            }
        }

        control.setPageMode(.normal)
        let successBaseline = log.requests.count
        await harness.loadMore()
        #expect(harness.itemIDs() == pagerFinalIDs(kind))
        #expect(!harness.hasMore())
        #expect(!harness.isLoadingMore())
        #expect(harness.errorMessage() == nil && harness.loadMoreError() == nil)
        #expect(harness.footer() == .hidden)
        #expect(log.requests.count == successBaseline + 1)
    }

    @Test("unexpected transport cancellations rearm once then fall back until explicit retry",
          arguments: PagerKind.allCases)
    func unexpectedCancellationFallback(kind: PagerKind) async throws {
        let log = RequestLog()
        let control = PagerControl()
        let stub = makeStub(kind: kind, log: log, control: control)
        defer { stub.invalidate() }
        let mariner = client(stub)
        let harness = makePagerHarness(kind: kind, client: mariner)

        await harness.loadInitial()
        let initialIDs = pagerInitialIDs(kind)
        guard case let .automatic(initialBoundary, false) = harness.footer() else {
            Issue.record("\(kind) expected an automatic footer after its first page")
            return
        }
        let baseline = log.requests.count

        control.setPageMode(.cancelError)
        await harness.loadMore()
        #expect(log.requests.count == baseline + 1)
        #expect(harness.itemIDs() == initialIDs)
        #expect(harness.hasMore())
        #expect(!harness.isLoadingMore())
        #expect(harness.errorMessage() == nil && harness.loadMoreError() == nil)
        #expect(!harness.authExpired())
        guard case let .automatic(rearmed, false) = harness.footer() else {
            Issue.record("\(kind) first unexpected cancellation did not rearm")
            return
        }
        #expect(rearmed != initialBoundary)

        await harness.loadMore()
        #expect(log.requests.count == baseline + 2)
        #expect(harness.footer() == .stalled)
        #expect(harness.itemIDs() == initialIDs)
        #expect(harness.hasMore())
        #expect(harness.errorMessage() == nil && harness.loadMoreError() == nil)
        #expect(!harness.isLoadingMore())

        control.setPageMode(.normal)
        await harness.loadMore()
        #expect(log.requests.count == baseline + 3)
        #expect(harness.itemIDs() == pagerFinalIDs(kind))
        #expect(!harness.hasMore())
        #expect(harness.footer() == .hidden)
        #expect(harness.errorMessage() == nil && harness.loadMoreError() == nil)
        #expect(!harness.authExpired())
    }

    @Test("duplicate no-growth and cancellation counters stay separate and explicit retry resets them")
    func separateCountersAndExplicitRetry() async {
        let log = RequestLog()
        let duplicateMode = PagerControl()
        let stub = StubSession { request in
            log.append(request)
            let body = pagerBody(request)
            let offset = body["offset"] as? Int ?? 0
            switch duplicateMode.pageMode() {
            case .cancelError:
                throw URLError(.cancelled)
            case .hold, .normal:
                break
            }
            if offset == 0 {
                return .init(json: #"{"items":[\#(pagerEntry("m1"))],"total":5,"offset":0,"limit":1,"next_cursor":null}"#)
            }
            return .init(json: #"{"items":[\#(pagerEntry("m1"))],"total":5,"offset":\#(offset),"limit":1,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }
        let store = BrowseStore(scope: .all, pageSize: 1)
        let mariner = client(stub)

        await store.load(client: mariner)
        guard case let .automatic(first, false) = store.pageFooter else {
            Issue.record("Expected automatic footer after first page")
            return
        }
        #expect(store.hasMore)

        // One no-growth batch alone is allowed and re-arms with a new boundary.
        await store.loadMore(client: mariner)
        guard case let .automatic(second, false) = store.pageFooter else {
            Issue.record("A single duplicate batch must remain automatic")
            return
        }
        #expect(second != first)
        #expect(store.hasMore && store.items.map(\.id) == ["m1"])

        // One no-growth batch plus one unexpected cancellation is not a stall.
        duplicateMode.setPageMode(.cancelError)
        await store.loadMore(client: mariner)
        #expect(store.loadMoreError == nil && store.errorMessage == nil)
        guard case let .automatic(third, false) = store.pageFooter else {
            Issue.record("Cancellation must not be mixed with the no-growth counter")
            return
        }
        #expect(third != second)
        #expect(store.hasMore && store.items.map(\.id) == ["m1"])

        // A second consecutive unexpected cancellation reaches the fallback.
        await store.loadMore(client: mariner)
        #expect(store.pageFooter == .stalled)
        #expect(store.hasMore && store.items.map(\.id) == ["m1"])
        #expect(store.loadMoreError == nil && store.errorMessage == nil)

        // Explicit retry resets both counters: one no-growth batch is allowed again.
        duplicateMode.setPageMode(.normal)
        await store.loadMore(client: mariner)
        guard case .automatic = store.pageFooter else {
            Issue.record("Explicit retry did not reset counters")
            return
        }
        #expect(store.hasMore && store.items.map(\.id) == ["m1"])
        #expect(store.loadMoreError == nil && store.errorMessage == nil)

        let countAfterRetry = log.requests.count
        await store.loadMore(client: mariner)
        #expect(store.pageFooter == .stalled)
        #expect(log.requests.count == countAfterRetry + 1)
    }

    @Test("search stays settled during an in-flight page and a new query resets cancellation history")
    func searchSettledDuringPagingAndNewQueryReset() async throws {
        let log = RequestLog()
        let control = PagerControl()
        let stub = makeStub(kind: .search, log: log, control: control)
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "film", scope: .all, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.hasMore)
        #expect(store.isSettled(query: "film", scope: .all))

        let barrier = ResponseBarrier()
        control.setPageMode(.hold(barrier))
        let paging = Task { await store.loadMore(scope: .all, client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isLoadingMore)
        #expect(store.isSettled(query: "film", scope: .all))
        #expect(store.matches(query: "film", scope: .all))
        #expect(!store.isSettled(query: "film", scope: .movie))
        #expect(!store.isSettled(query: "other", scope: .all))
        barrier.release()
        await paging.value
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)
        #expect(store.isSettled(query: "film", scope: .all))

        let fresh = SearchStore()
        await fresh.search(query: "film", scope: .all, client: mariner)
        #expect(fresh.hasMore)
        control.setPageMode(.cancelError)
        await fresh.loadMore(scope: .all, client: mariner)
        guard case .automatic = fresh.pageFooter else {
            Issue.record("Expected first search cancellation to rearm")
            return
        }
        await fresh.loadMore(scope: .all, client: mariner)
        #expect(fresh.pageFooter == .stalled)

        let newQuery = #"{"items":[\#(pagerEntry("x1"))],"people":[],"suggestion":null,"total":2,"offset":0,"limit":20}"#
        let page = #"{"items":[\#(pagerEntry("x2"))],"people":[],"suggestion":null,"total":2,"offset":1,"limit":20}"#
        stub.setHandler { request in
            log.append(request)
            let query = pagerQuery(request, "q")
            let offset = pagerQuery(request, "offset") ?? "0"
            if query == "other" {
                if offset == "0" {
                    return .init(json: newQuery)
                }
                if case .cancelError = control.pageMode() {
                    throw URLError(.cancelled)
                }
                return .init(json: page)
            }
            return .init(json: offset == "0"
                ? #"{"items":[\#(pagerEntry("m1"))],"people":[],"suggestion":null,"total":2,"offset":0,"limit":20}"#
                : #"{"items":[\#(pagerEntry("m2"))],"people":[],"suggestion":null,"total":2,"offset":1,"limit":20}"#)
        }
        await fresh.search(query: "other", scope: .all, client: mariner)
        #expect(fresh.results?.items.map(\.id) == ["x1"])
        #expect(fresh.hasMore)
        #expect(fresh.pageFooter != .stalled)

        control.setPageMode(.cancelError)
        await fresh.loadMore(scope: .all, client: mariner)
        guard case .automatic = fresh.pageFooter else {
            Issue.record("A new query must reset cancellation history")
            return
        }
        control.setPageMode(.normal)
        await fresh.loadMore(scope: .all, client: mariner)
        #expect(fresh.results?.items.map(\.id) == ["x1", "x2"])
        #expect(!fresh.hasMore)
        #expect(fresh.pageFooter == .hidden)
        #expect(fresh.errorMessage == nil && fresh.loadMoreError == nil)
    }
}
