import Foundation
import Testing
@testable import MarinerKit

@Suite("Feature stores")
@MainActor
struct FeatureStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func activityJSON(
        _ items: [(id: String, createdAt: Int)],
        total: Int
    ) -> String {
        let encoded = items.map { item in
            #"{"id":"\#(item.id)","event_name":"library.scanned","event_data":{},"created_at":\#(item.createdAt)}"#
        }.joined(separator: ",")
        return #"{"items":[\#(encoded)],"total":\#(total)}"#
    }

    private func activityJSON(
        _ ids: [String],
        total: Int,
        newestAt: Int = 1_700_000_000
    ) -> String {
        let items = ids.enumerated().map { (id: $0.element, createdAt: newestAt - $0.offset) }
        return activityJSON(items, total: total)
    }

    @Test("PartiesStore creates, joins, starts and leaves a lobby")
    func partiesStore() async throws {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let live = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":{"playing":true,"position_seconds":0,"session":{"session_id":"hs1","session_start_seconds":0,"tier_names":["1080p"],"subtitle_track_id":null}}}"#
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/start") { return .init(json: live) }
            if path == "/api/v1/parties/p1/leave" { return .init(status: 204, headers: [:], body: Data()) }
            return .init(json: lobby)
        }
        defer { stub.invalidate() }

        let store = PartiesStore()
        let created = await store.create(itemId: "m1", client: client(stub))
        #expect(created?.id == "p1")
        #expect(store.summaries.first?.id == "p1")
        await store.setReady(id: "p1", ready: true, client: client(stub))
        #expect(store.detail?.seats.first?.ready == true)
        await store.start(id: "p1", client: client(stub))
        #expect(store.detail?.isLive == true)
        #expect(store.detail?.transport?.session?.sessionId == "hs1")
        await store.leave(id: "p1", client: client(stub))
        #expect(store.detail == nil)
        #expect(store.endedReason == nil)
    }

    @Test("Denied lobby access does not prove a party ended")
    func partyAccessDenied() async {
        let stub = StubSession { _ in
            .init(status: 403, json: #"{"code":"forbidden","message":"Access denied"}"#)
        }
        defer { stub.invalidate() }
        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client(stub))
        #expect(store.endedReason == nil)
        #expect(store.detail == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.forbidden)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("PartiesStore keeps transient detail failures retryable")
    func partyDetailRetry() async {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"temporarily unavailable"}"#)
        }
        defer { stub.invalidate() }
        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client(stub))
        #expect(store.endedReason == nil)
        #expect(store.detail == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        stub.setHandler { _ in .init(json: lobby) }
        await store.loadDetail(id: "p1", client: client(stub))
        #expect(store.endedReason == nil)
        #expect(store.detail?.id == "p1")
        #expect(store.errorMessage == nil)
    }

    @Test("PartiesStore refresh keeps its snapshot on transient errors")
    func partyRefreshSemantics() async {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }
        let store = PartiesStore()
        let mariner = client(stub)
        await store.loadDetail(id: "p1", client: mariner)
        #expect(store.detail?.id == "p1")

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"temporarily unavailable"}"#)
        }
        await store.refreshDetail(id: "p1", client: mariner)
        #expect(store.detail?.id == "p1")
        #expect(store.endedReason == nil)
        #expect(store.errorMessage == nil)

    }

    @Test("Forbidden lobby refresh keeps the snapshot retryable")
    func partyRefreshForbidden() async {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }
        let store = PartiesStore()
        let mariner = client(stub)
        await store.loadDetail(id: "p1", client: mariner)
        stub.setHandler { _ in
            .init(status: 403, json: #"{"code":"forbidden","message":"Access denied"}"#)
        }
        await store.refreshDetail(id: "p1", client: mariner)
        #expect(store.detail?.id == "p1")
        #expect(store.endedReason == nil)
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)
    }

    @Test("ActivityStore keeps entries and retries pagination failures inline")
    func activityPaginationRetry() async {
        let page0 = #"{"items":[{"id":"a1","event_name":"library.scan_completed","event_data":{},"created_at":1700000000}],"total":2}"#
        let page1 = #"{"items":[{"id":"a2","event_name":"playback.finished","event_data":{},"created_at":1700000100}],"total":2}"#
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = query.first(where: { $0.name == "page" })?.value ?? "0"
            return .init(json: page == "0" ? page0 : page1)
        }
        defer { stub.invalidate() }
        let store = ActivityStore(perPage: 1)
        #expect(!store.hasLoaded)
        #expect(store.loadMoreError == nil)
        await store.load(client: client(stub))
        #expect(store.hasLoaded)
        #expect(store.entries.map(\.id) == ["a1"])
        #expect(store.hasMore && store.loadMoreError == nil)

        stub.setHandler { request in
            log.append(request)
            return .init(status: 422, json: #"{"code":"invalid","message":"pagination failed"}"#)
        }
        await store.loadMore(client: client(stub))
        #expect(store.entries.map(\.id) == ["a1"])
        #expect(store.hasMore)
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(!store.isLoadingMore && !store.isLoading)

        stub.setHandler { request in
            log.append(request)
            return .init(json: page1)
        }
        await store.loadMore(client: client(stub))
        #expect(store.entries.map(\.id) == ["a1", "a2"])
        #expect(store.loadMoreError == nil)
        #expect(store.errorMessage == nil)
        #expect(!store.hasMore)
        #expect(log.requests.count == 3)
    }

    @Test("ActivityStore separates idle, failure, retry and empty load results")
    func activityLoadStates() async {
        let stub = StubSession { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"server busy"}"#)
        }
        defer { stub.invalidate() }
        let store = ActivityStore()
        #expect(!store.hasLoaded)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)

        await store.load(client: client(stub))
        #expect(!store.hasLoaded)
        #expect(store.entries.isEmpty)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.loadMoreError == nil)

        stub.setHandler { _ in .init(json: #"{"items":[],"total":0}"#) }
        await store.load(client: client(stub))
        #expect(store.hasLoaded)
        #expect(store.entries.isEmpty)
        #expect(store.errorMessage == nil)
        #expect(!store.hasMore)
    }

    @Test("ActivityStore tracks the newest timestamp boundary and equal-second IDs")
    func activityUnreadBoundary() async {
        let baseline = activityJSON([
            (id: "a2", createdAt: 1000),
            (id: "a1", createdAt: 900),
        ], total: 3)
        let stub = StubSession { _ in .init(json: baseline) }
        defer { stub.invalidate() }
        let store = ActivityStore(perPage: 2)
        await store.load(client: client(stub))
        #expect(store.entries.map(\.id) == ["a2", "a1"])
        #expect(store.unreadCount == 0)
        #expect(store.unreadIDs.isEmpty)

        let equalSecond = activityJSON([
            (id: "b", createdAt: 1000),
            (id: "a2", createdAt: 1000),
            (id: "a1", createdAt: 900),
        ], total: 4)
        stub.setHandler { _ in .init(json: equalSecond) }
        await store.refresh(client: client(stub))
        #expect(store.entries.map(\.id) == ["b", "a2", "a1"])
        #expect(store.unreadCount == 1)
        #expect(store.isUnread(store.entries[0]))
        #expect(!store.isUnread(store.entries[1]))
        #expect(!store.isUnread(store.entries[2]))

        await store.refresh(client: client(stub))
        #expect(store.unreadCount == 1)

        let newer = activityJSON([
            (id: "n2", createdAt: 1200),
            (id: "b", createdAt: 1000),
            (id: "a2", createdAt: 1000),
        ], total: 5)
        stub.setHandler { _ in .init(json: newer) }
        await store.refresh(client: client(stub))
        #expect(store.unreadCount == 2)
        #expect(store.isUnread(store.entries[0]))
        #expect(store.isUnread(store.entries[1]))

        let historical = activityJSON([
            (id: "a2", createdAt: 1000),
            (id: "a3", createdAt: 800),
        ], total: 5)
        stub.setHandler { _ in .init(json: historical) }
        await store.refresh(client: client(stub))
        #expect(store.entries.map(\.id) == ["a2", "a3"])
        #expect(store.unreadCount == 2)
        #expect(!store.isUnread(store.entries[0]))
        #expect(!store.isUnread(store.entries[1]))

        store.markAllRead()
        #expect(store.unreadCount == 0)
        #expect(store.unreadIDs.isEmpty)
    }

    @Test("ActivityStore preserves unread entries pushed onto a later page")
    func activityUnreadSurvivesPagination() async {
        let baseline = activityJSON([
            (id: "a2", createdAt: 1000),
            (id: "a1", createdAt: 900),
        ], total: 4)
        let stub = StubSession { _ in .init(json: baseline) }
        defer { stub.invalidate() }
        let store = ActivityStore(perPage: 2)
        await store.load(client: client(stub))

        let firstArrivals = activityJSON([
            (id: "n2", createdAt: 1100),
            (id: "n1", createdAt: 1050),
        ], total: 6)
        stub.setHandler { _ in .init(json: firstArrivals) }
        await store.refresh(client: client(stub))
        #expect(store.unreadCount == 2)

        let pushed = activityJSON([
            (id: "n3", createdAt: 1200),
            (id: "n2", createdAt: 1100),
        ], total: 7)
        let secondPage = activityJSON([
            (id: "n1", createdAt: 1050),
            (id: "a2", createdAt: 1000),
        ], total: 7)
        stub.setHandler { request in
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = query.first(where: { $0.name == "page" })?.value ?? "0"
            return .init(json: page == "0" ? pushed : secondPage)
        }
        await store.refresh(client: client(stub))
        #expect(store.entries.map(\.id) == ["n3", "n2"])
        #expect(store.unreadCount == 3)

        await store.loadMore(client: client(stub))
        #expect(store.entries.map(\.id) == ["n3", "n2", "n1", "a2"])
        #expect(store.unreadCount == 3)
        #expect(store.isUnread(store.entries[2]))
        #expect(!store.isUnread(store.entries[3]))

        store.markAllRead()
        #expect(store.unreadCount == 0)
        #expect(!store.isUnread(store.entries[2]))
    }

    @Test("ActivityStore deduplicates the first page and counts raw server rows")
    func activityFirstPageDeduplication() async {
        let page0 = activityJSON([
            (id: "a1", createdAt: 1000),
            (id: "a1", createdAt: 1000),
        ], total: 3)
        let page1 = activityJSON([
            (id: "a1", createdAt: 1000),
            (id: "a2", createdAt: 900),
        ], total: 3)
        let stub = StubSession { request in
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = query.first(where: { $0.name == "page" })?.value ?? "0"
            return .init(json: page == "0" ? page0 : page1)
        }
        defer { stub.invalidate() }
        let store = ActivityStore(perPage: 2)
        await store.load(client: client(stub))
        #expect(store.entries.map(\.id) == ["a1"])
        #expect(store.total == 3)
        #expect(store.hasMore)

        await store.loadMore(client: client(stub))
        #expect(store.entries.map(\.id) == ["a1", "a2"])
        #expect(store.total == 3)
        #expect(!store.hasMore)
        #expect(store.unreadCount == 0)

        let complete = activityJSON([
            (id: "b1", createdAt: 1000),
            (id: "b1", createdAt: 1000),
        ], total: 2)
        stub.setHandler { _ in .init(json: complete) }
        let completeStore = ActivityStore(perPage: 2)
        await completeStore.load(client: client(stub))
        #expect(completeStore.entries.map(\.id) == ["b1"])
        #expect(completeStore.total == 2)
        #expect(!completeStore.hasMore)
    }

    @Test("ActivityStore loads once for a shared session and refreshes on demand")
    func activityLoadIfNeeded() async {
        let log = RequestLog()
        let response = activityJSON(["a1"], total: 1)
        let stub = StubSession { request in
            log.append(request)
            return .init(json: response)
        }
        defer { stub.invalidate() }
        let store = ActivityStore()
        await store.loadIfNeeded(client: client(stub))
        await store.loadIfNeeded(client: client(stub))
        #expect(log.requests.count == 1)
        #expect(store.hasLoaded)
        await store.refresh(client: client(stub))
        #expect(log.requests.count == 2)

        let barrier = ResponseBarrier()
        let concurrentLog = RequestLog()
        let concurrentStub = StubSession { request in
            concurrentLog.append(request)
            return barrier.hold(.init(json: response))
        }
        defer { concurrentStub.invalidate() }
        let concurrent = ActivityStore()
        let first = Task { await concurrent.loadIfNeeded(client: client(concurrentStub)) }
        await barrier.waitForRequest()
        let second = Task { await concurrent.loadIfNeeded(client: client(concurrentStub)) }
        await Task.yield()
        barrier.release()
        await first.value
        await second.value
        #expect(concurrentLog.requests.count == 1)
        #expect(concurrent.entries.map(\.id) == ["a1"])
    }

    @Test("cancelled initial ActivityStore load recovers on immediate re-entry")
    func activityCancelledInitialLoadRecovers() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let response = activityJSON(["a1"], total: 1)
        let stub = StubSession { request in
            log.append(request)
            return barrier.hold(.init(json: response))
        }
        defer { stub.invalidate() }
        let store = ActivityStore()
        let first = Task { await store.loadIfNeeded(client: client(stub)) }
        await barrier.waitForRequest()
        #expect(store.isLoading)
        first.cancel()

        stub.setHandler { request in
            log.append(request)
            return .init(json: response)
        }
        let second = Task { await store.loadIfNeeded(client: client(stub)) }
        await Task.yield()
        barrier.release()
        await first.value
        await second.value
        #expect(store.hasLoaded)
        #expect(store.entries.map(\.id) == ["a1"])
        #expect(store.unreadCount == 0)
        #expect(store.errorMessage == nil && !store.isLoading)
        #expect(log.requests.count == 2)
    }

    @Test("ActivityStore refresh failure keeps entries and unread state")
    func activityRefreshFailure() async {
        let baseline = activityJSON([(id: "a1", createdAt: 1000)], total: 1)
        let stub = StubSession { _ in .init(json: baseline) }
        defer { stub.invalidate() }
        let store = ActivityStore()
        await store.load(client: client(stub))
        let arrival = activityJSON([(id: "n1", createdAt: 1100)], total: 2)
        stub.setHandler { _ in .init(json: arrival) }
        await store.refresh(client: client(stub))
        #expect(store.unreadCount == 1)

        stub.setHandler { _ in .init(status: 503, json: #"{"code":"unavailable","message":"busy"}"#) }
        await store.refresh(client: client(stub))
        #expect(store.entries.map(\.id) == ["n1"])
        #expect(store.unreadCount == 1)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
    }

    @Test("ActivityStore keeps stable IDs across overlapping pages")
    func activityOverlappingPages() async {
        let page0 = activityJSON(["a1", "a2"], total: 3)
        let page1 = activityJSON(["a2", "a3"], total: 3)
        let stub = StubSession { request in
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = query.first(where: { $0.name == "page" })?.value ?? "0"
            return .init(json: page == "0" ? page0 : page1)
        }
        defer { stub.invalidate() }
        let store = ActivityStore(perPage: 2)
        await store.load(client: client(stub))
        #expect(store.hasMore)
        await store.loadMore(client: client(stub))
        #expect(store.entries.map(\.id) == ["a1", "a2", "a3"])
        #expect(store.total == 3)
        #expect(!store.hasMore)
    }

    @Test("cancelled ActivityStore paging clears its flag and remains retryable")
    func activityCancelledPaging() async {
        let page0 = activityJSON(["a1"], total: 2)
        let page1 = activityJSON(["a2"], total: 2)
        let stub = StubSession { request in
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = query.first(where: { $0.name == "page" })?.value ?? "0"
            return .init(json: page == "0" ? page0 : page1)
        }
        defer { stub.invalidate() }
        let store = ActivityStore(perPage: 1)
        await store.load(client: client(stub))
        #expect(store.hasMore)
        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: page1)) }
        let paging = Task { await store.loadMore(client: client(stub)) }
        await barrier.waitForRequest()
        paging.cancel()
        barrier.release()
        await paging.value
        #expect(store.entries.map(\.id) == ["a1"])
        #expect(!store.isLoadingMore && !store.isLoading)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(store.hasMore)

        stub.setHandler { _ in .init(json: page1) }
        await store.loadMore(client: client(stub))
        #expect(store.entries.map(\.id) == ["a1", "a2"])
        #expect(store.unreadCount == 0)
        #expect(!store.hasMore)
    }

    @Test("PartiesStore clears stale detail and stops polling after a removed room")
    func partiesStoreRemovedRoomPolling() async throws {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let summary = #"[{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","seat_count":1,"created_by_name":"Nour"}]"#
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/parties" { return .init(json: summary) }
            return .init(json: lobby)
        }
        defer { stub.invalidate() }

        let store = PartiesStore()
        await store.load(client: client(stub))
        await store.loadDetail(id: "p1", client: client(stub))
        #expect(store.detail?.id == "p1")
        #expect(store.summaries.count == 1)

        stub.setHandler { request in
            log.append(request)
            return .init(status: 404, json: #"{"code":"not_found","message":"party not found"}"#)
        }
        await store.refreshDetail(id: "p1", client: client(stub))
        #expect(store.detail == nil)
        #expect(store.endedReason == "room_removed")
        #expect(store.summaries.isEmpty)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)

        let count = log.requests.count
        await store.refreshDetail(id: "p1", client: client(stub))
        #expect(log.requests.count == count)
    }

    @Test("PartiesStore keeps detail on transient refresh failures and flags 401")
    func partiesStoreTransientAndUnauthorizedRefresh() async throws {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let live = #"{"id":"p1","item_id":"m1","item_title":"Arrival Live","poster_url":"/art.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }

        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client(stub))
        #expect(store.detail?.itemTitle == "Arrival")

        stub.setHandler { _ in throw URLError(.notConnectedToInternet) }
        await store.refreshDetail(id: "p1", client: client(stub))
        #expect(store.detail?.id == "p1")
        #expect(store.endedReason == nil)
        #expect(!store.authExpired)

        stub.setHandler { _ in .init(json: live) }
        await store.refreshDetail(id: "p1", client: client(stub))
        #expect(store.detail?.itemTitle == "Arrival Live")

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.refreshDetail(id: "p1", client: client(stub))
        #expect(store.authExpired)
    }

    @Test("PartiesStore polling preserves an action error until the next action")
    func partiesStorePollPreservesActionError() async throws {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }

        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client(stub))
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"Room is full"}"#)
        }
        await store.join(id: "p1", client: client(stub))
        #expect(store.actionError == AppLanguage.strings.errors.requestRejected)

        stub.setHandler { _ in .init(json: lobby) }
        await store.refreshDetail(id: "p1", client: client(stub))
        #expect(store.actionError == AppLanguage.strings.errors.requestRejected)
    }

    @Test("PartiesStore marks an initially missing room ended")
    func partiesStoreLoadMissingRoom() async {
        let stub = StubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"party not found"}"#)
        }
        defer { stub.invalidate() }

        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client(stub))
        #expect(store.detail == nil)
        #expect(store.endedReason == "room_removed")
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)
    }

    @Test("HomeStore loads, keeps the previous feed on refresh failure and flags auth expiry")
    func homeStore() async throws {
        let log = RequestLog()
        let homeJSON = #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}"#
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/home" {
                return .init(json: homeJSON)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = HomeStore()
        await store.load(client: client(stub))
        if case .loaded = store.state {
            #expect(store.authExpired == false)
        } else {
            Issue.record("expected loaded home feed")
        }

        stub.setHandler { _ in throw URLError(.notConnectedToInternet) }
        await store.refresh(client: client(stub))
        if case .loaded = store.state {
            #expect(store.authExpired == false)
        } else {
            Issue.record("expected cached feed to survive a transient refresh failure")
        }

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.refresh(client: client(stub))
        #expect(store.authExpired)
    }

    @Test("AccountStore handles profile, password, PIN and stats flows")
    func accountStore() async throws {
        let profileJSON = #"{"id":"p1","display_name":"Nour Updated","kind":"standard"}"#
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/stats" {
                return .init(json: #"{"total_watched_seconds":60,"total_completed_items":1,"total_plays":2,"monthly":[]}"#)
            }
            if path == "/api/v1/me/profile" { return .init(json: profileJSON) }
            if path == "/api/v1/me/password" { return .init(json: viewerPasswordChangedJSON) }
            if path == "/api/v1/auth/me" { return .init(json: viewerMeJSON) }
            if path == "/api/v1/auth/pin-override" {
                let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
                if body?["pin"] as? String == "1234" {
                    return .init(status: 200, headers: [:], body: Data())
                }
                return .init(status: 401, json: viewerIncorrectPinJSON)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = AccountStore()
        await store.loadStats(client: client(stub))
        #expect(store.stats?.totalPlays == 2)

        let profile = await store.saveProfile(displayName: " Nour Updated ", avatarKey: "38", client: client(stub))
        #expect(profile?.displayName == "Nour Updated")
        #expect(store.profileError == nil)

        let changed = await store.changePassword(currentPassword: "old", newPassword: "new-password", client: client(stub))
        #expect(changed)
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)

        let wrong = await store.unlockRestrictedContent(pin: "9999", client: client(stub))
        #expect(!wrong)
        #expect(store.pinError == AppStrings.english.account.pinError)
        #expect(!store.authExpired)

        let unlocked = await store.unlockRestrictedContent(pin: "1234", client: client(stub))
        #expect(unlocked)
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
    }

    @Test("AccountStore rejects a wrong current password without expiring the session")
    func accountPasswordFailures() async throws {
        let stub = StubSession { request in
            switch request.url?.path {
            case "/api/v1/me/password":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"invalid username or password"}"#)
            case "/api/v1/auth/me":
                return .init(json: viewerMeJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }

        let store = AccountStore()
        let rejected = await store.changePassword(
            currentPassword: "wrong",
            newPassword: "new-password",
            client: client(stub)
        )
        #expect(!rejected)
        #expect(store.passwordError == "invalid username or password")
        #expect(store.passwordNotice == nil)
        #expect(!store.authExpired)

        stub.setHandler { request in
            if request.url?.path == "/api/v1/me/password" {
                return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"new password too short"}"#)
            }
            return .init(status: 500, json: #"{"code":"internal_server_error","message":"unexpected validation"}"#)
        }
        let tooShort = await store.changePassword(
            currentPassword: "old",
            newPassword: "short",
            client: client(stub)
        )
        #expect(!tooShort)
        #expect(store.passwordError == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired)

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#)
        }
        let expired = await store.changePassword(
            currentPassword: "old",
            newPassword: "new-password",
            client: client(stub)
        )
        #expect(!expired)
        #expect(store.authExpired)
        #expect(store.passwordError == nil)
        #expect(store.passwordNotice == nil)
    }

    @Test("CollectionsStore handles membership toggles, creation and deletion")
    func collectionsStoreMutations() async throws {
        let createdJSON = #"{"id":"c2","name":"New","item_count":0,"created_at":1,"updated_at":2}"#
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/collections" && request.httpMethod == "POST" {
                return .init(status: 201, json: createdJSON)
            }
            if path == "/api/v1/collections/c1/items" || path.hasPrefix("/api/v1/collections/c2/items") {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path.hasPrefix("/api/v1/collections/c1/items/") {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/collections/c1" && request.httpMethod == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = CollectionsStore()
        let collection = CollectionSummary(id: "c1", name: "Comfort", itemCount: 1, containsTarget: false)
        let added = await store.toggle(target: .item("m1"), collection: collection, client: client(stub))
        #expect(added)
        #expect(store.errorMessage == nil)
        let removed = await store.toggle(
            target: .show("s1"),
            collection: CollectionSummary(id: "c1", name: "Comfort", itemCount: 1, containsTarget: true),
            client: client(stub)
        )
        #expect(removed)
        let created = await store.createAndAdd(name: "New", target: .show("s1"), client: client(stub))
        #expect(created?.id == "c2")
        let deleted = await store.delete(id: "c1", client: client(stub))
        #expect(deleted)
    }

    @Test("Smart playlist stores list, save, page and delete")
    func smartPlaylistStores() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/smart-playlists" {
                if request.httpMethod == "POST" {
                    return .init(status: 201, json: #"{"id":"sp1","name":"Recent","rules":null,"sorts":"added_desc","created_at":1,"updated_at":2}"#)
                }
                return .init(json: #"[{"id":"sp1","name":"Recent","rules":null,"sorts":null,"created_at":1,"updated_at":2}]"#)
            }
            if path == "/api/v1/smart-playlists/sp1" {
                if request.httpMethod == "DELETE" {
                    return .init(status: 204, headers: [:], body: Data())
                }
                return .init(json: #"{"id":"sp1","name":"Renamed","rules":null,"sorts":null,"created_at":1,"updated_at":2}"#)
            }
            if path == "/api/v1/smart-playlists/sp1/items" {
                let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                let offset = Int(query.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
                if offset == 0 {
                    return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}}],"total":2,"offset":0,"limit":1,"next_cursor":null}"#)
                }
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Two","favorited":false}}],"total":2,"offset":1,"limit":1,"next_cursor":null}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let listStore = SmartPlaylistsStore()
        await listStore.load(client: client(stub))
        #expect(listStore.playlists.map(\.id) == ["sp1"])
        let created = await listStore.save(
            editing: nil,
            name: "Recent",
            rules: nil,
            sorts: ["added_desc"],
            client: client(stub)
        )
        #expect(created?.id == "sp1")
        let renamed = await listStore.save(
            editing: SmartPlaylist(id: "sp1", name: "Recent", rules: .null, sorts: nil),
            name: "Renamed",
            rules: .null,
            sorts: [],
            client: client(stub)
        )
        #expect(renamed?.name == "Renamed")

        let detail = SmartPlaylistDetailStore(playlistId: "sp1")
        await detail.load(client: client(stub))
        #expect(detail.items.map(\.id) == ["m1"])
        #expect(detail.playlist?.name == "Recent")
        #expect(detail.hasMore)
        await detail.loadMore(client: client(stub))
        #expect(detail.items.map(\.id) == ["m1", "m2"])
        #expect(!detail.hasMore)

        let deleted = await listStore.delete(id: "sp1", client: client(stub))
        #expect(deleted)
        #expect(listStore.playlists.isEmpty)
        let detailDeleted = await detail.delete(client: client(stub))
        #expect(detailDeleted)
    }

    @Test("Supporting stores load read-only resources and device actions")
    func supportingStores() async throws {
        let devicesJSON = #"[{"id":"d1","kind":"web","name":"TV","platform":"iOS","active_session_count":1,"session_count":1,"last_seen_at":1700000000,"user_id":"u1"}]"#
        let optionsJSON = #"{"tiers":[{"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}],"codecs":[{"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}],"original":null}"#
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/devices" { return .init(json: devicesJSON) }
            if path.hasPrefix("/api/v1/me/devices/d1") { return .init(status: 204, headers: [:], body: Data()) }
            if path == "/api/v1/items/m1/download/options" { return .init(json: optionsJSON) }
            if path == "/api/v1/genres" {
                return .init(json: #"[{"id":"g1","name":"Drama","item_count":3}]"#)
            }
            if path == "/api/v1/people/p1" {
                return .init(json: #"{"id":"p1","name":"Ada","credit_count":2}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let devices = DevicesStore()
        await devices.load(client: client(stub))
        #expect(devices.devices.first?.displayName == "TV")
        let renamed = await devices.rename(id: "d1", name: "Living room", client: client(stub))
        #expect(renamed)
        let merged = await devices.merge(id: "d1", into: "d2", client: client(stub))
        #expect(merged)
        let revoked = await devices.revoke(id: "d1", client: client(stub))
        #expect(revoked)

        let options = DownloadOptionsStore()
        await options.load(itemId: "m1", client: client(stub))
        #expect(options.options?.tiers.first?.name == "720p")

        let genres = GenresStore()
        await genres.load(client: client(stub))
        #expect(genres.genres.first?.name == "Drama")

        let person = PersonDetailStore()
        await person.load(personId: "p1", client: client(stub))
        #expect(person.person?.name == "Ada")
    }

    @Test("Activity, onboarding and show detail stores handle their contracts")
    func remainingStores() async throws {
        let showJSON = """
        {"show":{"id":"s1","library_id":"lib","title":"Harbor Lights","year":2023,"content_rating":"TV-14","status":"Returning Series","original_network":"Mariner TV","average_runtime":45},
         "seasons":[],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[]}
        """
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/s1" { return .init(json: showJSON) }
            if path == "/api/v1/activity-feed" {
                let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                let page = query.first(where: { $0.name == "page" })?.value ?? "0"
                if page == "1" {
                    return .init(json: #"{"items":[{"id":"a2","event_name":"playback.finished","event_data":{},"created_at":1700000100}],"total":2}"#)
                }
                return .init(json: #"{"items":[{"id":"a1","event_name":"library.scanned","event_data":{},"created_at":1700000000}],"total":2}"#)
            }
            if path == "/api/v1/me/preferences" {
                return .init(json: #"{"preferences":[{"key":"onboarding.tour_completed","value":false,"source":"default","kind":"bool","section":"onboarding","options":[],"hidden":true}]}"#)
            }
            if path == "/api/v1/me/preferences/onboarding.tour_completed" {
                return .init(json: #"{"key":"onboarding.tour_completed","value":true,"source":"profile","applied":true}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let activity = ActivityStore(perPage: 1)
        await activity.load(client: client(stub))
        #expect(activity.entries.map(\.id) == ["a1"])
        #expect(activity.hasMore)
        await activity.loadMore(client: client(stub))
        #expect(activity.entries.map(\.id) == ["a1", "a2"])
        #expect(!activity.hasMore)

        let onboarding = OnboardingStore()
        let onboardingClient = client(stub)
        await onboarding.load(client: onboardingClient)
        #expect(onboarding.shouldShowTour)
        await onboarding.complete(client: onboardingClient)
        #expect(!onboarding.shouldShowTour)

        let show = ShowDetailStore()
        await show.load(showId: "s1", client: client(stub))
        #expect(show.state.value?.show.displayTitle == "Harbor Lights")
    }

    @Test("PlaybackProgressRecorder throttles and persists final progress")
    func progressRecorder() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/items/m1/playback-state" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let recorder = PlaybackProgressRecorder()
        let first = recorder.recordIfNeeded(
            client: client(stub),
            itemId: "m1",
            position: 10,
            duration: 100,
            onUnauthorized: {}
        )
        await first?.value
        #expect(log.requests.count == 1)

        let smallDelta = recorder.recordIfNeeded(
            client: client(stub),
            itemId: "m1",
            position: 12,
            duration: 100,
            onUnauthorized: {}
        )
        #expect(smallDelta == nil)

        let next = recorder.recordIfNeeded(
            client: client(stub),
            itemId: "m1",
            position: 16,
            duration: 100,
            onUnauthorized: {}
        )
        await next?.value
        #expect(log.requests.count == 2)

        let final = recorder.recordFinal(
            client: client(stub),
            itemId: "m1",
            position: 17,
            duration: 100,
            onUnauthorized: {}
        )
        await final?.value
        #expect(log.requests.count == 3)
        let finalRequest = try #require(log.requests.last)
        let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(finalRequest)) as? [String: Any])
        #expect(body["position_seconds"] as? Double == 17)
        #expect(body["duration_seconds"] as? Double == 100)

        recorder.reset()
        #expect(recorder.recordFinal(client: client(stub), itemId: "m1", position: 5, duration: 0, onUnauthorized: {}) == nil)
    }
}
