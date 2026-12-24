import Foundation
import Testing
@testable import MarinerKit

private func srEntry(_ id: String) -> String {
    #"{"kind":"movie","item":{"id":"\#(id)","library_id":"lib","title":"Film","favorited":false}}"#
}

private func srMedia(_ id: String) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"Film","favorited":true}"#
}

private func srPerson(_ id: String, name: String) -> String {
    #"{"id":"\#(id)","name":"\#(name)","credit_count":2}"#
}

private func srEntryPage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 1,
    cursor: String? = nil
) -> String {
    let items = ids.map(srEntry).joined(separator: ",")
    let next = cursor.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":\#(next)}"#
}

private func srMediaPage(_ ids: [String], total: Int, offset: Int = 0, limit: Int = 1) -> String {
    let items = ids.map(srMedia).joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

private func srPeoplePage(_ ids: [String], total: Int, offset: Int = 0, limit: Int = 1) -> String {
    let people = ids.map { srPerson($0, name: "Person \($0)") }.joined(separator: ",")
    return #"{"people":[\#(people)],"total":\#(total),"offset":\#(offset),"limit":\#(limit)}"#
}

private func srActivityPage(_ ids: [String], total: Int, newestAt: Int = 2_000) -> String {
    let items = ids.enumerated().map { index, id in
        #"{"id":"\#(id)","event_name":"library.scanned","event_data":{},"created_at":\#(newestAt - index)}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total)}"#
}

private func srPlaylistList(_ name: String) -> String {
    #"[{"id":"sp1","name":"\#(name)","rules":null,"sorts":null,"created_at":1,"updated_at":2}]"#
}

private func srSeasonDetail(_ id: String, name: String) -> String {
    #"{"season":{"id":"\#(id)","show_id":"s1","season_number":1,"name":"\#(name)"},"show":{"id":"s1","title":"Show"},"cast":[],"crew":[],"trailers":[],"genres":[]}"#
}

private func srEpisodesPage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 2
) -> String {
    let items = ids.map { id in
        #"{"id":"\#(id)","library_id":"lib","title":"Episode","episode_number":1,"favorited":false}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

private func srQuery(_ request: URLRequest, _ name: String) -> String? {
    guard let url = request.url,
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
        return nil
    }
    return items.first(where: { $0.name == name })?.value
}

private func srBody(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]) ?? [:]
}

private func srRequestOffset(_ request: URLRequest) -> Int {
    if let query = srQuery(request, "offset") {
        return Int(query) ?? 0
    }
    return srBody(request)["offset"] as? Int ?? 0
}

private final class ReentryFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    func set() { lock.withLock { stored = true } }
    var isSet: Bool { lock.withLock { stored } }
}

@MainActor
private func srWaitFlag(_ flag: ReentryFlag, turns: Int = 200) async {
    for _ in 0..<turns where !flag.isSet {
        await Task.yield()
    }
}

@Suite("Store reentry", .timeLimit(.minutes(1)))
@MainActor
struct StoreReentryTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    @Test("FavoritesStore loadIfNeeded reuses pages and empty results, while explicit load and inputs reload")
    func favoritesReentry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = srBody(request)
            let sorts = body["sorts"] as? [String] ?? []
            let offset = body["offset"] as? Int ?? 0
            if sorts == ["title_asc"] {
                return .init(json: srMediaPage(["sorted"], total: 1, limit: 1))
            }
            if offset == 1 {
                return .init(json: srMediaPage(["f2"], total: 2, offset: 1, limit: 1))
            }
            return .init(json: srMediaPage(["f1"], total: 2, limit: 1))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = FavoritesStore(pageSize: 1)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.hasMore && store.hasLoaded)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.items.map(\.id) == ["f1"])

        await store.loadMore(client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.items.map(\.id) == ["f1", "f2"])
        #expect(!store.hasMore)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.items.map(\.id) == ["f1", "f2"])

        await store.load(client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.items.map(\.id) == ["f1"])
        #expect(store.hasMore && store.hasLoaded)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.items.map(\.id) == ["f1"])

        await store.setSort(.titleAsc, client: mariner)
        #expect(log.requests.count == 4)
        #expect(store.items.map(\.id) == ["sorted"])
        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 4)

        let emptyLog = RequestLog()
        let emptyStub = StubSession { request in
            emptyLog.append(request)
            return .init(json: srMediaPage([], total: 0, limit: 1))
        }
        defer { emptyStub.invalidate() }
        let emptyStore = FavoritesStore(pageSize: 1)
        await emptyStore.loadIfNeeded(client: client(emptyStub))
        await emptyStore.loadIfNeeded(client: client(emptyStub))
        #expect(emptyLog.requests.count == 1)
        #expect(emptyStore.hasLoaded && emptyStore.items.isEmpty && emptyStore.errorMessage == nil)
    }

    @Test("FavoritesStore loadIfNeeded retries failures but not auth expiry")
    func favoritesFailureAndAuth() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return .init(status: 503, json: #"{"code":"unavailable","message":"busy"}"#)
            }
            return .init(json: srMediaPage(["f1"], total: 1, limit: 1))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = FavoritesStore(pageSize: 1)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 1)
        #expect(!store.hasLoaded && !store.isLoading)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.hasLoaded && store.items.map(\.id) == ["f1"])
        #expect(store.errorMessage == nil)

        let authLog = RequestLog()
        let authStub = StubSession { request in
            authLog.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { authStub.invalidate() }
        let authStore = FavoritesStore(pageSize: 1)
        let authClient = client(authStub)
        await authStore.loadIfNeeded(client: authClient)
        #expect(authLog.requests.count == 1)
        #expect(authStore.authExpired && !authStore.hasLoaded)
        await authStore.loadIfNeeded(client: authClient)
        #expect(authLog.requests.count == 1)
        #expect(authStore.authExpired && !authStore.hasLoaded)
    }

    @Test("FavoritesStore loadIfNeeded coalesces, cancels waiters promptly and recovers cancelled initiators")
    func favoritesWaiters() async {
        let response = srMediaPage(["f1"], total: 2, limit: 1)
        let held = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return held.hold(.init(json: response))
        }
        defer {
            held.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = FavoritesStore(pageSize: 1)
        let initiator = Task { await store.loadIfNeeded(client: mariner) }
        await held.waitForRequest()

        let registered = AsyncStream<Void>.makeStream()
        store.onLoadWaiterRegistered = { registered.continuation.finish() }
        let waiterDone = ReentryFlag()
        let waiter = Task {
            await store.loadIfNeeded(client: mariner)
            waiterDone.set()
        }
        var iterator = registered.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(store.waitingLoadCount == 1)
        waiter.cancel()
        await srWaitFlag(waiterDone)
        #expect(waiterDone.isSet && store.waitingLoadCount == 0)
        #expect(store.isLoading && log.requests.count == 1)
        held.release()
        await initiator.value
        await waiter.value
        #expect(store.hasLoaded && store.items.map(\.id) == ["f1"])
        #expect(log.requests.count == 1 && store.waitingLoadCount == 0)

        let recovery = ResponseBarrier()
        let recoveryLog = RequestLog()
        let recoveryStub = StubSession { request in
            recoveryLog.append(request)
            if recoveryLog.requests.count == 1 {
                return recovery.hold(.init(json: response))
            }
            return .init(json: response)
        }
        defer {
            recovery.release()
            recoveryStub.invalidate()
        }
        let recoveryClient = client(recoveryStub)
        let recoveryStore = FavoritesStore(pageSize: 1)
        let first = Task { await recoveryStore.loadIfNeeded(client: recoveryClient) }
        await recovery.waitForRequest()
        let recoveryRegistered = AsyncStream<Void>.makeStream()
        recoveryStore.onLoadWaiterRegistered = { recoveryRegistered.continuation.finish() }
        let second = Task { await recoveryStore.loadIfNeeded(client: recoveryClient) }
        var recoveryIterator = recoveryRegistered.stream.makeAsyncIterator()
        _ = await recoveryIterator.next()
        #expect(recoveryStore.waitingLoadCount == 1)
        first.cancel()
        recovery.release()
        await first.value
        await second.value
        #expect(recoveryLog.requests.count == 2)
        #expect(recoveryStore.hasLoaded && recoveryStore.items.map(\.id) == ["f1"])
        #expect(recoveryStore.errorMessage == nil && !recoveryStore.authExpired)
        #expect(recoveryStore.waitingLoadCount == 0)
    }

    @Test("PeopleStore loadIfNeeded preserves pages, applies input changes and fences old waiters")
    func peopleReentryAndInputFence() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let role = srQuery(request, "role")
            let sort = srQuery(request, "sort")
            let offset = Int(srQuery(request, "offset") ?? "0") ?? 0
            if role == "actor" {
                return .init(json: srPeoplePage(["p-actor"], total: 1, limit: 1))
            }
            if sort == "name" {
                return .init(json: srPeoplePage(["p-name"], total: 1, limit: 1))
            }
            if offset == 1 {
                return .init(json: srPeoplePage(["p2"], total: 2, offset: 1, limit: 1))
            }
            return .init(json: srPeoplePage(["p1"], total: 2, limit: 1))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PeopleStore(pageSize: 1)

        await store.loadIfNeeded(client: mariner)
        await store.loadMore(client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.people.map(\.id) == ["p1", "p2"])
        #expect(!store.hasMore)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.people.map(\.id) == ["p1", "p2"])

        await store.setSort(.name, client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.people.map(\.id) == ["p-name"])
        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 3)

        await store.setRoles([.actor], client: mariner)
        #expect(log.requests.count == 4)
        #expect(store.people.map(\.id) == ["p-actor"])
        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 4)

        await store.setRoles([], client: mariner)
        await store.setSort(.credits, client: mariner)
        let beforeExplicit = log.requests.count
        await store.load(client: mariner)
        #expect(log.requests.count == beforeExplicit + 1)
        #expect(store.hasLoaded && store.people.map(\.id) == ["p1"])

        let fenceBarrier = ResponseBarrier()
        let fenceLog = RequestLog()
        let fenceStub = StubSession { request in
            fenceLog.append(request)
            if srQuery(request, "sort") == "name" {
                return .init(json: srPeoplePage(["p-name"], total: 1, limit: 1))
            }
            return fenceBarrier.hold(.init(json: srPeoplePage(["p-old"], total: 2, limit: 1)))
        }
        defer {
            fenceBarrier.release()
            fenceStub.invalidate()
        }
        let fenceClient = client(fenceStub)
        let fenceStore = PeopleStore(pageSize: 1)
        let initial = Task { await fenceStore.loadIfNeeded(client: fenceClient) }
        await fenceBarrier.waitForRequest()
        let registered = AsyncStream<Void>.makeStream()
        fenceStore.onLoadWaiterRegistered = { registered.continuation.finish() }
        let waiter = Task { await fenceStore.loadIfNeeded(client: fenceClient) }
        var iterator = registered.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(fenceStore.waitingLoadCount == 1)

        await fenceStore.setSort(.name, client: fenceClient)
        fenceBarrier.release()
        await initial.value
        await waiter.value
        #expect(fenceStore.sort == .name)
        #expect(fenceStore.people.map(\.id) == ["p-name"])
        #expect(fenceStore.hasLoaded && fenceStore.errorMessage == nil)
        #expect(fenceLog.requests.count == 2)
        #expect(fenceStore.waitingLoadCount == 0)
    }

    @Test("ActivityStore loadIfNeeded waiters are cancelable, recover and respect failures and auth")
    func activityWaitersAndRecovery() async {
        let response = srActivityPage(["a1"], total: 1)
        let held = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return held.hold(.init(json: response))
        }
        defer {
            held.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = ActivityStore(perPage: 1)
        let initiator = Task { await store.loadIfNeeded(client: mariner) }
        await held.waitForRequest()
        let registered = AsyncStream<Void>.makeStream()
        store.onLoadWaiterRegistered = { registered.continuation.finish() }
        let waiterDone = ReentryFlag()
        let waiter = Task {
            await store.loadIfNeeded(client: mariner)
            waiterDone.set()
        }
        var iterator = registered.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(store.waitingLoadCount == 1)
        waiter.cancel()
        await srWaitFlag(waiterDone)
        #expect(waiterDone.isSet && store.waitingLoadCount == 0)
        #expect(store.isLoading && log.requests.count == 1)
        held.release()
        await initiator.value
        await waiter.value
        #expect(store.hasLoaded && store.entries.map(\.id) == ["a1"])
        #expect(log.requests.count == 1 && store.waitingLoadCount == 0)

        let recoveryBarrier = ResponseBarrier()
        let recoveryLog = RequestLog()
        let recoveryStub = StubSession { request in
            recoveryLog.append(request)
            if recoveryLog.requests.count == 1 {
                return recoveryBarrier.hold(.init(json: response))
            }
            return .init(json: response)
        }
        defer {
            recoveryBarrier.release()
            recoveryStub.invalidate()
        }
        let recoveryClient = client(recoveryStub)
        let recoveryStore = ActivityStore(perPage: 1)
        let first = Task { await recoveryStore.loadIfNeeded(client: recoveryClient) }
        await recoveryBarrier.waitForRequest()
        let recoveryRegistered = AsyncStream<Void>.makeStream()
        recoveryStore.onLoadWaiterRegistered = { recoveryRegistered.continuation.finish() }
        let second = Task { await recoveryStore.loadIfNeeded(client: recoveryClient) }
        var recoveryIterator = recoveryRegistered.stream.makeAsyncIterator()
        _ = await recoveryIterator.next()
        first.cancel()
        recoveryBarrier.release()
        await first.value
        await second.value
        #expect(recoveryLog.requests.count == 2)
        #expect(recoveryStore.hasLoaded && recoveryStore.entries.map(\.id) == ["a1"])
        #expect(recoveryStore.errorMessage == nil && !recoveryStore.authExpired)

        let failureBarrier = ResponseBarrier()
        let failureLog = RequestLog()
        let failureStub = StubSession { request in
            failureLog.append(request)
            if failureLog.requests.count == 1 {
                return failureBarrier.hold(
                    .init(status: 422, json: #"{"code":"invalid","message":"rejected"}"#)
                )
            }
            return .init(json: response)
        }
        defer {
            failureBarrier.release()
            failureStub.invalidate()
        }
        let failureClient = client(failureStub)
        let failureStore = ActivityStore(perPage: 1)
        let failureFirst = Task { await failureStore.loadIfNeeded(client: failureClient) }
        await failureBarrier.waitForRequest()
        let failureRegistered = AsyncStream<Void>.makeStream()
        failureStore.onLoadWaiterRegistered = { failureRegistered.continuation.finish() }
        let failureWaiter = Task { await failureStore.loadIfNeeded(client: failureClient) }
        var failureIterator = failureRegistered.stream.makeAsyncIterator()
        _ = await failureIterator.next()
        failureBarrier.release()
        await failureFirst.value
        await failureWaiter.value
        #expect(failureLog.requests.count == 1)
        #expect(!failureStore.hasLoaded && failureStore.entries.isEmpty)
        #expect(failureStore.errorMessage == AppLanguage.strings.errors.requestRejected)
        await failureStore.loadIfNeeded(client: failureClient)
        #expect(failureLog.requests.count == 2)
        #expect(failureStore.hasLoaded && failureStore.entries.map(\.id) == ["a1"])

        let authLog = RequestLog()
        let authStub = StubSession { request in
            authLog.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { authStub.invalidate() }
        let authStore = ActivityStore(perPage: 1)
        let authClient = client(authStub)
        await authStore.loadIfNeeded(client: authClient)
        #expect(authLog.requests.count == 1)
        #expect(authStore.authExpired && !authStore.hasLoaded)
        await authStore.loadIfNeeded(client: authClient)
        #expect(authLog.requests.count == 1)
        #expect(authStore.authExpired && !authStore.hasLoaded)
    }

    @Test("SmartPlaylistDetailStore loadIfNeeded reuses pages and empty results while explicit reload refreshes")
    func smartPlaylistReentryAndEmpty() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/smart-playlists" {
                return .init(json: srPlaylistList("Recent"))
            }
            let offset = srRequestOffset(request)
            if offset == 1 {
                return .init(json: srEntryPage(["m2"], total: 2, offset: 1, limit: 40))
            }
            return .init(json: srEntryPage(["m1"], total: 2, offset: 0, limit: 40))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistDetailStore(playlistId: "sp1")

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.hasLoaded && store.items.map(\.id) == ["m1"])
        #expect(store.playlist?.name == "Recent" && store.hasMore)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 2)

        await store.loadMore(client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)

        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.items.map(\.id) == ["m1", "m2"])

        await store.load(client: mariner)
        #expect(log.requests.count == 5)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore && store.hasLoaded)
        await store.loadIfNeeded(client: mariner)
        #expect(log.requests.count == 5)

        let emptyLog = RequestLog()
        let emptyStub = StubSession { request in
            emptyLog.append(request)
            if request.url?.path == "/api/v1/smart-playlists" {
                return .init(json: srPlaylistList("Empty"))
            }
            return .init(json: srEntryPage([], total: 0, limit: 40))
        }
        defer { emptyStub.invalidate() }
        let emptyStore = SmartPlaylistDetailStore(playlistId: "sp1")
        let emptyClient = client(emptyStub)
        await emptyStore.loadIfNeeded(client: emptyClient)
        await emptyStore.loadIfNeeded(client: emptyClient)
        #expect(emptyLog.requests.count == 2)
        #expect(emptyStore.hasLoaded && emptyStore.items.isEmpty)
        #expect(emptyStore.loadError == nil && emptyStore.playlist?.name == "Empty")
    }

    @Test("SmartPlaylistDetailStore retries failures, respects auth and never disturbs a delete mutation")
    func smartPlaylistFailureAuthAndDelete() async {
        let failureLog = RequestLog()
        let failureStub = StubSession { request in
            failureLog.append(request)
            if failureLog.requests.count <= 2 {
                return .init(status: 422, json: #"{"code":"invalid","message":"rejected"}"#)
            }
            if request.url?.path == "/api/v1/smart-playlists" {
                return .init(json: srPlaylistList("Recent"))
            }
            return .init(json: srEntryPage(["m1"], total: 2, limit: 40))
        }
        defer { failureStub.invalidate() }
        let failureStore = SmartPlaylistDetailStore(playlistId: "sp1")
        let failureClient = client(failureStub)
        await failureStore.loadIfNeeded(client: failureClient)
        #expect(failureLog.requests.count == 2)
        #expect(!failureStore.hasLoaded && failureStore.loadError == AppLanguage.strings.errors.requestRejected)
        await failureStore.loadIfNeeded(client: failureClient)
        #expect(failureLog.requests.count == 4)
        #expect(failureStore.hasLoaded && failureStore.items.map(\.id) == ["m1"])

        let authLog = RequestLog()
        let authStub = StubSession { request in
            authLog.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { authStub.invalidate() }
        let authStore = SmartPlaylistDetailStore(playlistId: "sp1")
        let authClient = client(authStub)
        await authStore.loadIfNeeded(client: authClient)
        #expect(authLog.requests.count == 2)
        #expect(authStore.authExpired && !authStore.hasLoaded)
        await authStore.loadIfNeeded(client: authClient)
        #expect(authLog.requests.count == 2)

        let deleteBarrier = ResponseBarrier()
        let deleteLog = RequestLog()
        let deleteStub = StubSession { request in
            deleteLog.append(request)
            let path = request.url?.path ?? ""
            if request.httpMethod == "DELETE" && path == "/api/v1/smart-playlists/sp1" {
                return deleteBarrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            if path == "/api/v1/smart-playlists" {
                return .init(json: srPlaylistList("Recent"))
            }
            return .init(json: srEntryPage(["m1"], total: 2, limit: 40))
        }
        defer {
            deleteBarrier.release()
            deleteStub.invalidate()
        }
        let deleteClient = client(deleteStub)
        let deleteStore = SmartPlaylistDetailStore(playlistId: "sp1")
        await deleteStore.loadIfNeeded(client: deleteClient)
        #expect(deleteStore.hasLoaded && deleteLog.requests.count == 2)
        let deleteTask = Task { await deleteStore.delete(client: deleteClient) }
        await deleteBarrier.waitForRequest()
        #expect(deleteLog.requests.count == 3)
        #expect(deleteStore.hasLoaded)
        await deleteStore.loadIfNeeded(client: deleteClient)
        #expect(deleteLog.requests.count == 3)
        #expect(deleteStore.hasLoaded)
        deleteBarrier.release()
        let deleted = await deleteTask.value
        #expect(deleted && deleteLog.requests.count == 3)
        #expect(!deleteStore.hasLoaded && !deleteStore.isLoading)
        await deleteStore.loadIfNeeded(client: deleteClient)
        #expect(deleteLog.requests.count == 5)
        #expect(deleteStore.hasLoaded && deleteStore.items.map(\.id) == ["m1"])

        let loadBarrier = ResponseBarrier()
        let fenceLog = RequestLog()
        let fenceStub = StubSession { request in
            fenceLog.append(request)
            let path = request.url?.path ?? ""
            if request.httpMethod == "DELETE" && path == "/api/v1/smart-playlists/sp1" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/smart-playlists" {
                return .init(json: srPlaylistList("Recent"))
            }
            return loadBarrier.hold(.init(json: srEntryPage(["m1"], total: 2, limit: 40)))
        }
        defer {
            loadBarrier.release()
            fenceStub.invalidate()
        }
        let fenceClient = client(fenceStub)
        let fenceStore = SmartPlaylistDetailStore(playlistId: "sp1")
        let initial = Task { await fenceStore.loadIfNeeded(client: fenceClient) }
        await loadBarrier.waitForRequest()
        let registered = AsyncStream<Void>.makeStream()
        fenceStore.onLoadWaiterRegistered = { registered.continuation.finish() }
        let waiter = Task { await fenceStore.loadIfNeeded(client: fenceClient) }
        var iterator = registered.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(fenceStore.waitingLoadCount == 1)
        let deletedDuringLoad = await fenceStore.delete(client: fenceClient)
        #expect(deletedDuringLoad)
        await waiter.value
        let requestsAfterDelete = fenceLog.requests.count
        loadBarrier.release()
        await initial.value
        #expect(fenceLog.requests.count == requestsAfterDelete)
        #expect(fenceStore.waitingLoadCount == 0)
        #expect(!fenceStore.hasLoaded && fenceStore.items.isEmpty)
    }

    @Test("PersonDetailStore metadata loadIfNeeded reuses, reloads explicitly and respects failure and auth")
    func personDetailMetadataReentry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/people/p1":
                return .init(json: srPerson("p1", name: "Ada"))
            case "/api/v1/people/p2":
                return .init(json: srPerson("p2", name: "Grace"))
            case "/api/v1/people/p3":
                return .init(json: srPerson("p3", name: "Linus"))
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore()

        await store.loadIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.person?.name == "Ada")
        #expect(!store.creditsHasLoaded && store.credits.isEmpty)

        await store.loadIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 1)

        await store.load(personId: "p1", client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.person?.name == "Ada")

        await store.loadIfNeeded(personId: "p2", client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.person?.name == "Grace")

        await store.loadIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 4)
        #expect(store.person?.name == "Ada")

        let failureBarrier = RequestLog()
        let failureStub = StubSession { request in
            failureBarrier.append(request)
            if failureBarrier.requests.count == 1 {
                return .init(status: 422, json: #"{"code":"invalid","message":"rejected"}"#)
            }
            return .init(json: srPerson("p3", name: "Linus"))
        }
        defer { failureStub.invalidate() }
        let failureStore = PersonDetailStore()
        let failureClient = client(failureStub)
        await failureStore.loadIfNeeded(personId: "p3", client: failureClient)
        #expect(failureBarrier.requests.count == 1)
        #expect(failureStore.person == nil && failureStore.errorMessage == AppLanguage.strings.errors.requestRejected)
        await failureStore.loadIfNeeded(personId: "p3", client: failureClient)
        #expect(failureBarrier.requests.count == 2)
        #expect(failureStore.person?.name == "Linus" && failureStore.errorMessage == nil)

        let authLog = RequestLog()
        let authStub = StubSession { request in
            authLog.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { authStub.invalidate() }
        let authStore = PersonDetailStore()
        let authClient = client(authStub)
        await authStore.loadIfNeeded(personId: "p4", client: authClient)
        #expect(authLog.requests.count == 1 && authStore.authExpired)
        await authStore.loadIfNeeded(personId: "p4", client: authClient)
        #expect(authLog.requests.count == 1 && authStore.authExpired)
    }

    @Test("PersonDetailStore loadPageIfNeeded reuses metadata and credits independently including empty credits")
    func personDetailPageReentry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(json: srPerson("p1", name: "Ada"))
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"credits rejected"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore(creditPageSize: 1)

        await store.loadPageIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.person?.name == "Ada")
        #expect(!store.creditsHasLoaded && store.creditsErrorMessage == AppLanguage.strings.errors.requestRejected)

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(json: srPerson("p1", name: "Ada"))
            }
            return .init(json: srEntryPage([], total: 0, limit: 1))
        }
        await store.loadPageIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 3)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/people/p1" }.count == 1)
        #expect(store.creditsHasLoaded && store.credits.isEmpty)
        #expect(store.creditsErrorMessage == nil && store.person?.name == "Ada")

        await store.loadPageIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 3)

        let converseLog = RequestLog()
        let converseStub = StubSession { request in
            converseLog.append(request)
            if request.url?.path == "/api/v1/people/p2" {
                return .init(status: 422, json: #"{"code":"invalid","message":"rejected"}"#)
            }
            return .init(json: srEntryPage([], total: 0, limit: 1))
        }
        defer { converseStub.invalidate() }
        let converseStore = PersonDetailStore(creditPageSize: 1)
        let converseClient = client(converseStub)
        await converseStore.loadPageIfNeeded(personId: "p2", client: converseClient)
        #expect(converseLog.requests.count == 2)
        #expect(converseStore.person == nil && converseStore.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(converseStore.creditsHasLoaded && converseStore.credits.isEmpty)

        converseStub.setHandler { request in
            converseLog.append(request)
            if request.url?.path == "/api/v1/people/p2" {
                return .init(json: srPerson("p2", name: "Grace"))
            }
            return .init(json: srEntryPage([], total: 0, limit: 1))
        }
        await converseStore.loadPageIfNeeded(personId: "p2", client: converseClient)
        #expect(converseLog.requests.count == 3)
        #expect(converseLog.requests.filter { $0.url?.path == "/api/v1/browse" }.count == 1)
        #expect(converseStore.person?.name == "Grace" && converseStore.errorMessage == nil)
        #expect(converseStore.creditsHasLoaded && converseStore.credits.isEmpty)

        await converseStore.loadPageIfNeeded(personId: "p2", client: converseClient)
        #expect(converseLog.requests.count == 3)

        await converseStore.loadPage(personId: "p2", client: converseClient)
        #expect(converseLog.requests.count == 5)
        #expect(converseStore.person?.name == "Grace" && converseStore.creditsHasLoaded)

        stub.setHandler { request in
            log.append(request)
            if request.url?.path == "/api/v1/people/p3" {
                return .init(json: srPerson("p3", name: "Linus"))
            }
            return .init(json: srEntryPage(["m3"], total: 1, limit: 40))
        }
        await store.loadPageIfNeeded(personId: "p3", client: mariner)
        let p3Start = log.requests.count
        #expect(p3Start >= 5)
        #expect(store.person?.name == "Linus")
        #expect(store.credits.map(\.id) == ["m3"])
        await store.loadPageIfNeeded(personId: "p3", client: mariner)
        #expect(log.requests.count == p3Start)
    }

    @Test("PersonDetailStore metadata waiters cancel promptly and recover while loadPageIfNeeded coalesces both halves")
    func personDetailWaitersAndPageCoalescing() async {
        let response = srPerson("p1", name: "Ada")
        let held = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return held.hold(.init(json: response))
        }
        defer {
            held.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = PersonDetailStore()
        let initiator = Task { await store.loadIfNeeded(personId: "p1", client: mariner) }
        await held.waitForRequest()
        let registered = AsyncStream<Void>.makeStream()
        store.onLoadWaiterRegistered = { registered.continuation.finish() }
        let waiterDone = ReentryFlag()
        let waiter = Task {
            await store.loadIfNeeded(personId: "p1", client: mariner)
            waiterDone.set()
        }
        var iterator = registered.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(store.waitingLoadCount == 1)
        waiter.cancel()
        await srWaitFlag(waiterDone)
        #expect(waiterDone.isSet && store.waitingLoadCount == 0)
        #expect(store.isLoading && log.requests.count == 1)
        held.release()
        await initiator.value
        await waiter.value
        #expect(store.person?.name == "Ada" && log.requests.count == 1)

        let recoveryBarrier = ResponseBarrier()
        let recoveryLog = RequestLog()
        let recoveryStub = StubSession { request in
            recoveryLog.append(request)
            if recoveryLog.requests.count == 1 {
                return recoveryBarrier.hold(.init(json: response))
            }
            return .init(json: response)
        }
        defer {
            recoveryBarrier.release()
            recoveryStub.invalidate()
        }
        let recoveryClient = client(recoveryStub)
        let recoveryStore = PersonDetailStore()
        let first = Task { await recoveryStore.loadIfNeeded(personId: "p1", client: recoveryClient) }
        await recoveryBarrier.waitForRequest()
        let recoveryRegistered = AsyncStream<Void>.makeStream()
        recoveryStore.onLoadWaiterRegistered = { recoveryRegistered.continuation.finish() }
        let second = Task { await recoveryStore.loadIfNeeded(personId: "p1", client: recoveryClient) }
        var recoveryIterator = recoveryRegistered.stream.makeAsyncIterator()
        _ = await recoveryIterator.next()
        first.cancel()
        recoveryBarrier.release()
        await first.value
        await second.value
        #expect(recoveryLog.requests.count == 2)
        #expect(recoveryStore.person?.name == "Ada" && recoveryStore.errorMessage == nil)
        #expect(recoveryStore.waitingLoadCount == 0)

        let peopleBarrier = ResponseBarrier()
        let creditsBarrier = ResponseBarrier()
        let pageLog = RequestLog()
        let pageStub = StubSession { request in
            pageLog.append(request)
            if request.url?.path == "/api/v1/people/p1" {
                return peopleBarrier.hold(.init(json: response))
            }
            return creditsBarrier.hold(.init(json: srEntryPage(["m1"], total: 1, limit: 1)))
        }
        defer {
            peopleBarrier.release()
            creditsBarrier.release()
            pageStub.invalidate()
        }
        let pageClient = client(pageStub)
        let pageStore = PersonDetailStore(creditPageSize: 1)
        let firstPage = Task { await pageStore.loadPageIfNeeded(personId: "p1", client: pageClient) }
        await peopleBarrier.waitForRequest()
        await creditsBarrier.waitForRequest()
        let pageRegistered = AsyncStream<Void>.makeStream()
        pageStore.onLoadWaiterRegistered = { pageRegistered.continuation.finish() }
        let secondPage = Task { await pageStore.loadPageIfNeeded(personId: "p1", client: pageClient) }
        var pageIterator = pageRegistered.stream.makeAsyncIterator()
        _ = await pageIterator.next()
        #expect(pageStore.waitingLoadCount == 1)
        peopleBarrier.release()
        creditsBarrier.release()
        await firstPage.value
        await secondPage.value
        #expect(pageLog.requests.filter { $0.url?.path == "/api/v1/people/p1" }.count == 1)
        #expect(pageLog.requests.filter { $0.url?.path == "/api/v1/browse" }.count == 1)
        #expect(pageStore.person?.name == "Ada")
        #expect(pageStore.credits.map(\.id) == ["m1"] && pageStore.creditsHasLoaded)
        #expect(pageStore.waitingLoadCount == 0)
    }

    @Test("PersonDetailStore loadPageIfNeeded supersedes in-flight metadata for a changed person and keeps credits paired")
    func personDetailChangedIdSupersedes() async {
        let p1Barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return p1Barrier.hold(.init(json: srPerson("p1", name: "Ada")))
            }
            if path == "/api/v1/people/p2" {
                return .init(json: srPerson("p2", name: "Grace"))
            }
            if path == "/api/v1/browse" {
                let scope = srBody(request)["scope"] as? [String: Any]
                let id = scope?["id"] as? String ?? ""
                return .init(json: srEntryPage(["credit-\(id)"], total: 1, limit: 1))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer {
            p1Barrier.release()
            stub.invalidate()
        }
        let store = PersonDetailStore(creditPageSize: 1)
        let mariner = client(stub)
        let p1Task = Task { await store.loadIfNeeded(personId: "p1", client: mariner) }
        await p1Barrier.waitForRequest()

        await store.loadPageIfNeeded(personId: "p2", client: mariner)
        #expect(log.requests.contains { $0.url?.path == "/api/v1/people/p2" })
        #expect(store.person?.name == "Grace")
        #expect(store.credits.map(\.id) == ["credit-p2"])

        p1Barrier.release()
        await p1Task.value
        #expect(store.person?.name == "Grace")
        #expect(store.credits.map(\.id) == ["credit-p2"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("PersonDetailStore fences stale metadata and credits in both response orders")
    func personDetailStaleOrderingsAreFenced() async {
        let p1MetaBarrier = ResponseBarrier()
        let p1CreditsBarrier = ResponseBarrier()
        let p2MetaBarrier = ResponseBarrier()
        let p2CreditsBarrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return p1MetaBarrier.hold(.init(json: srPerson("p1", name: "Ada")))
            }
            if path == "/api/v1/people/p2" {
                return p2MetaBarrier.hold(.init(json: srPerson("p2", name: "Grace")))
            }
            let scope = srBody(request)["scope"] as? [String: Any]
            let id = scope?["id"] as? String ?? ""
            let response = srEntryPage(["credit-\(id)"], total: 1, limit: 1)
            if id == "p1" {
                return p1CreditsBarrier.hold(.init(json: response))
            }
            return p2CreditsBarrier.hold(.init(json: response))
        }
        defer {
            p1MetaBarrier.release()
            p1CreditsBarrier.release()
            p2MetaBarrier.release()
            p2CreditsBarrier.release()
            stub.invalidate()
        }
        let store = PersonDetailStore(creditPageSize: 1)
        let mariner = client(stub)
        let p1Task = Task { await store.loadPageIfNeeded(personId: "p1", client: mariner) }
        await p1MetaBarrier.waitForRequest()
        await p1CreditsBarrier.waitForRequest()

        let p2Task = Task { await store.loadPageIfNeeded(personId: "p2", client: mariner) }
        await p2MetaBarrier.waitForRequest()
        await p2CreditsBarrier.waitForRequest()

        // Stale p1 metadata resolves first; it cannot publish or expire p2.
        p1MetaBarrier.release()
        await Task.yield()
        #expect(store.person == nil && store.credits.isEmpty && store.isLoading)
        #expect(store.errorMessage == nil && !store.authExpired)

        p2MetaBarrier.release()
        p2CreditsBarrier.release()
        await p2Task.value
        #expect(store.person?.name == "Grace")
        #expect(store.credits.map(\.id) == ["credit-p2"])
        #expect(store.errorMessage == nil && !store.authExpired)

        // Stale p1 credits resolve after p2 has already published.
        p1CreditsBarrier.release()
        await p1Task.value
        #expect(store.person?.name == "Grace")
        #expect(store.credits.map(\.id) == ["credit-p2"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/people/p2" }.count == 1)
    }

    @Test("PersonDetailStore loadPageIfNeeded does not fetch credits after metadata auth expiry")
    func personDetailMetadataExpiryBlocksCredits() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(json: srEntryPage(["m1"], total: 1, limit: 1))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore(creditPageSize: 1)

        await store.loadIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.authExpired)
        await store.loadPageIfNeeded(personId: "p1", client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.person == nil && !store.creditsHasLoaded)

        stub.setHandler { request in
            log.append(request)
            if request.url?.path == "/api/v1/people/p1" {
                return .init(json: srPerson("p1", name: "Ada"))
            }
            return .init(json: srEntryPage(["m1"], total: 1, limit: 1))
        }
        await store.load(personId: "p1", client: mariner)
        #expect(store.person?.name == "Ada" && !store.authExpired)
        await store.loadPageIfNeeded(personId: "p1", client: mariner)
        #expect(store.credits.map(\.id) == ["m1"] && store.creditsHasLoaded)
        #expect(!store.authExpired && !store.creditsAuthExpired)
    }

    @Test("PersonDetailStore loadPageIfNeeded does not fetch metadata after credits auth expiry")
    func personDetailCreditsExpiryBlocksMetadata() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p2" {
                return .init(status: 422, json: #"{"code":"invalid","message":"rejected"}"#)
            }
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore(creditPageSize: 1)

        await store.loadPageIfNeeded(personId: "p2", client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.person == nil && store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(store.creditsAuthExpired && !store.creditsHasLoaded)
        let beforeReentry = log.requests.count

        stub.setHandler { request in
            log.append(request)
            if request.url?.path == "/api/v1/people/p2" {
                return .init(json: srPerson("p2", name: "Grace"))
            }
            return .init(json: srEntryPage([], total: 0, limit: 1))
        }
        await store.loadPageIfNeeded(personId: "p2", client: mariner)
        #expect(log.requests.count == beforeReentry)
        #expect(store.person == nil && store.creditsAuthExpired)

        await store.loadCredits(personId: "p2", client: mariner)
        #expect(!store.creditsAuthExpired && store.creditsHasLoaded)
        let afterCreditsRecovery = log.requests.count
        await store.loadPageIfNeeded(personId: "p2", client: mariner)
        #expect(log.requests.count == afterCreditsRecovery + 1)
        #expect(store.person?.name == "Grace" && store.errorMessage == nil)
        #expect(!store.authExpired && !store.creditsAuthExpired)
    }

    @Test("SeasonDetailStore loadIfNeeded reuses pages and empty seasons, reloads explicitly and retries failed or cancelled episode pages")
    func seasonDetailReentry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: srSeasonDetail("sea1", name: "Season One"))
            }
            if path == "/api/v1/seasons/sea2" {
                return .init(json: srSeasonDetail("sea2", name: "Season Two"))
            }
            if path.hasSuffix("/sea1/items") {
                if srRequestOffset(request) == 2 {
                    return .init(json: srEpisodesPage(["e3"], total: 3, offset: 2, limit: 2))
                }
                return .init(json: srEpisodesPage(["e1", "e2"], total: 3, offset: 0, limit: 2))
            }
            if path.hasSuffix("/sea2/items") {
                return .init(json: srEpisodesPage(["x1"], total: 1, offset: 0, limit: 2))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SeasonDetailStore(pageSize: 2)

        await store.loadIfNeeded(seasonId: "sea1", client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1", "e2"] && store.hasMore && store.hasLoadedEpisodes)

        await store.loadIfNeeded(seasonId: "sea1", client: mariner)
        #expect(log.requests.count == 2)

        await store.loadMore(client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])
        #expect(!store.hasMore)

        await store.loadIfNeeded(seasonId: "sea1", client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])

        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(log.requests.count == 5)
        #expect(store.episodes.map(\.id) == ["e1", "e2"] && store.hasMore)
        await store.loadIfNeeded(seasonId: "sea1", client: mariner)
        #expect(log.requests.count == 5)

        await store.loadIfNeeded(seasonId: "sea2", client: mariner)
        #expect(log.requests.count == 7)
        #expect(store.state.value?.season.name == "Season Two")
        #expect(store.episodes.map(\.id) == ["x1"] && store.hasLoadedEpisodes)
        await store.loadIfNeeded(seasonId: "sea2", client: mariner)
        #expect(log.requests.count == 7)

        await store.loadIfNeeded(seasonId: "sea1", client: mariner)
        #expect(log.requests.count == 9)
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])

        let emptyLog = RequestLog()
        let emptyStub = StubSession { request in
            emptyLog.append(request)
            if request.url?.path == "/api/v1/seasons/empty" {
                return .init(json: srSeasonDetail("empty", name: "Empty"))
            }
            return .init(json: srEpisodesPage([], total: 0, limit: 2))
        }
        defer { emptyStub.invalidate() }
        let emptyStore = SeasonDetailStore(pageSize: 2)
        let emptyClient = client(emptyStub)
        await emptyStore.loadIfNeeded(seasonId: "empty", client: emptyClient)
        await emptyStore.loadIfNeeded(seasonId: "empty", client: emptyClient)
        #expect(emptyLog.requests.count == 2)
        #expect(emptyStore.state.value?.season.id == "empty")
        #expect(emptyStore.episodes.isEmpty && emptyStore.hasLoadedEpisodes)
        #expect(emptyStore.episodesError == nil && emptyStore.errorMessage == nil)

        let partialLog = RequestLog()
        let partialStub = StubSession { request in
            partialLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: srSeasonDetail("sea1", name: "Season One"))
            }
            let itemRequests = partialLog.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count
            if itemRequests == 1 {
                return .init(status: 422, json: #"{"code":"invalid","message":"episodes rejected"}"#)
            }
            return .init(json: srEpisodesPage(["e1"], total: 1, offset: 0, limit: 2))
        }
        defer { partialStub.invalidate() }
        let partialStore = SeasonDetailStore(pageSize: 2)
        let partialClient = client(partialStub)
        await partialStore.loadIfNeeded(seasonId: "sea1", client: partialClient)
        #expect(partialLog.requests.count == 2)
        #expect(partialStore.state.value?.season.id == "sea1")
        #expect(partialStore.episodesError == AppLanguage.strings.errors.requestRejected)
        #expect(!partialStore.hasLoadedEpisodes && partialStore.episodes.isEmpty)
        await partialStore.loadIfNeeded(seasonId: "sea1", client: partialClient)
        #expect(partialLog.requests.count == 3)
        #expect(partialLog.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == 1)
        #expect(partialStore.episodes.map(\.id) == ["e1"] && partialStore.hasLoadedEpisodes)
        #expect(partialStore.episodesError == nil)
        await partialStore.loadIfNeeded(seasonId: "sea1", client: partialClient)
        #expect(partialLog.requests.count == 3)

        let failureLog = RequestLog()
        let failureStub = StubSession { request in
            failureLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                if failureLog.requests.count == 1 {
                    return .init(status: 422, json: #"{"code":"invalid","message":"season rejected"}"#)
                }
                return .init(json: srSeasonDetail("sea1", name: "Season One"))
            }
            return .init(json: srEpisodesPage(["e1"], total: 1, offset: 0, limit: 2))
        }
        defer { failureStub.invalidate() }
        let failureStore = SeasonDetailStore(pageSize: 2)
        let failureClient = client(failureStub)
        await failureStore.loadIfNeeded(seasonId: "sea1", client: failureClient)
        #expect(failureLog.requests.count == 1)
        guard case let .failed(message) = failureStore.state else {
            Issue.record("Expected failed season state")
            return
        }
        #expect(message == AppLanguage.strings.errors.requestRejected)
        await failureStore.loadIfNeeded(seasonId: "sea1", client: failureClient)
        #expect(failureLog.requests.count == 3)
        #expect(failureStore.state.value?.season.id == "sea1")
        #expect(failureStore.episodes.map(\.id) == ["e1"] && failureStore.hasLoadedEpisodes)

        let authLog = RequestLog()
        let authStub = StubSession { request in
            authLog.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { authStub.invalidate() }
        let authStore = SeasonDetailStore(pageSize: 2)
        let authClient = client(authStub)
        await authStore.loadIfNeeded(seasonId: "sea1", client: authClient)
        #expect(authLog.requests.count == 1 && authStore.authExpired)
        await authStore.loadIfNeeded(seasonId: "sea1", client: authClient)
        #expect(authLog.requests.count == 1 && authStore.authExpired)
    }

    @Test("SeasonDetailStore loadIfNeeded waiters cancel promptly, recover cancelled loads and fence season changes")
    func seasonDetailWaiters() async {
        let detail = srSeasonDetail("sea1", name: "Season One")
        let episodes = srEpisodesPage(["e1"], total: 1, offset: 0, limit: 2)
        let held = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/seasons/sea1" {
                return held.hold(.init(json: detail))
            }
            return .init(json: episodes)
        }
        defer {
            held.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = SeasonDetailStore(pageSize: 2)
        let initiator = Task { await store.loadIfNeeded(seasonId: "sea1", client: mariner) }
        await held.waitForRequest()
        let registered = AsyncStream<Void>.makeStream()
        store.onLoadWaiterRegistered = { registered.continuation.finish() }
        let waiterDone = ReentryFlag()
        let waiter = Task {
            await store.loadIfNeeded(seasonId: "sea1", client: mariner)
            waiterDone.set()
        }
        var iterator = registered.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(store.waitingLoadCount == 1)
        waiter.cancel()
        await srWaitFlag(waiterDone)
        #expect(waiterDone.isSet && store.waitingLoadCount == 0)
        #expect(store.isLoading && log.requests.count == 1)
        held.release()
        await initiator.value
        await waiter.value
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.map(\.id) == ["e1"] && store.hasLoadedEpisodes)
        #expect(log.requests.count == 2 && store.waitingLoadCount == 0)

        let recoveryBarrier = ResponseBarrier()
        let recoveryLog = RequestLog()
        let recoveryStub = StubSession { request in
            recoveryLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                if recoveryLog.requests.count == 1 {
                    return recoveryBarrier.hold(.init(json: detail))
                }
                return .init(json: detail)
            }
            return .init(json: episodes)
        }
        defer {
            recoveryBarrier.release()
            recoveryStub.invalidate()
        }
        let recoveryClient = client(recoveryStub)
        let recoveryStore = SeasonDetailStore(pageSize: 2)
        let first = Task { await recoveryStore.loadIfNeeded(seasonId: "sea1", client: recoveryClient) }
        await recoveryBarrier.waitForRequest()
        let recoveryRegistered = AsyncStream<Void>.makeStream()
        recoveryStore.onLoadWaiterRegistered = { recoveryRegistered.continuation.finish() }
        let second = Task { await recoveryStore.loadIfNeeded(seasonId: "sea1", client: recoveryClient) }
        var recoveryIterator = recoveryRegistered.stream.makeAsyncIterator()
        _ = await recoveryIterator.next()
        first.cancel()
        recoveryBarrier.release()
        await first.value
        await second.value
        #expect(recoveryLog.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == 2)
        #expect(recoveryLog.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count == 1)
        #expect(recoveryStore.state.value?.season.id == "sea1")
        #expect(recoveryStore.episodes.map(\.id) == ["e1"] && recoveryStore.hasLoadedEpisodes)
        #expect(recoveryStore.waitingLoadCount == 0)

        let retryBarrier = ResponseBarrier()
        let retryLog = RequestLog()
        let retryStub = StubSession { request in
            retryLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: detail)
            }
            let itemRequests = retryLog.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count
            switch itemRequests {
            case 1:
                return .init(status: 422, json: #"{"code":"invalid","message":"episodes rejected"}"#)
            case 2:
                return retryBarrier.hold(.init(json: episodes))
            default:
                return .init(json: episodes)
            }
        }
        defer {
            retryBarrier.release()
            retryStub.invalidate()
        }
        let retryClient = client(retryStub)
        let retryStore = SeasonDetailStore(pageSize: 2)
        await retryStore.loadIfNeeded(seasonId: "sea1", client: retryClient)
        #expect(retryStore.episodesError == AppLanguage.strings.errors.requestRejected)
        #expect(!retryStore.hasLoadedEpisodes)
        let retry = Task { await retryStore.retryEpisodes(client: retryClient) }
        await retryBarrier.waitForRequest()
        let retryRegistered = AsyncStream<Void>.makeStream()
        retryStore.onLoadWaiterRegistered = { retryRegistered.continuation.finish() }
        let retryWaiterDone = ReentryFlag()
        let retryWaiter = Task {
            await retryStore.loadIfNeeded(seasonId: "sea1", client: retryClient)
            retryWaiterDone.set()
        }
        var retryIterator = retryRegistered.stream.makeAsyncIterator()
        _ = await retryIterator.next()
        #expect(retryStore.waitingLoadCount == 1)
        retry.cancel()
        retryBarrier.release()
        await retry.value
        await retryWaiter.value
        #expect(retryWaiterDone.isSet)
        #expect(retryLog.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == 1)
        #expect(retryLog.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count == 3)
        #expect(retryStore.episodes.map(\.id) == ["e1"] && retryStore.hasLoadedEpisodes)
        #expect(retryStore.episodesError == nil && retryStore.waitingLoadCount == 0)

        let fenceBarrier = ResponseBarrier()
        let fenceLog = RequestLog()
        let fenceStub = StubSession { request in
            fenceLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return fenceBarrier.hold(.init(json: detail))
            }
            if path == "/api/v1/seasons/sea2" {
                return .init(json: srSeasonDetail("sea2", name: "Season Two"))
            }
            return .init(json: srEpisodesPage(["x1"], total: 1, offset: 0, limit: 2))
        }
        defer {
            fenceBarrier.release()
            fenceStub.invalidate()
        }
        let fenceClient = client(fenceStub)
        let fenceStore = SeasonDetailStore(pageSize: 2)
        let oldLoad = Task { await fenceStore.loadIfNeeded(seasonId: "sea1", client: fenceClient) }
        await fenceBarrier.waitForRequest()
        let fenceRegistered = AsyncStream<Void>.makeStream()
        fenceStore.onLoadWaiterRegistered = { fenceRegistered.continuation.finish() }
        let oldWaiter = Task { await fenceStore.loadIfNeeded(seasonId: "sea1", client: fenceClient) }
        var fenceIterator = fenceRegistered.stream.makeAsyncIterator()
        _ = await fenceIterator.next()
        #expect(fenceStore.waitingLoadCount == 1)
        await fenceStore.loadIfNeeded(seasonId: "sea2", client: fenceClient)
        await oldWaiter.value
        fenceBarrier.release()
        await oldLoad.value
        #expect(fenceStore.state.value?.season.id == "sea2")
        #expect(fenceStore.episodes.map(\.id) == ["x1"])
        #expect(fenceLog.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == 1)
        #expect(fenceLog.requests.filter { $0.url?.path == "/api/v1/seasons/sea2" }.count == 1)
        #expect(fenceStore.waitingLoadCount == 0)
    }
}
