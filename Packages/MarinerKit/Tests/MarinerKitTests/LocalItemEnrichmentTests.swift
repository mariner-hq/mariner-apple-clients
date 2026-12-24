import Foundation
import Testing
@testable import MarinerKit

private func enrichmentClient(_ stub: StubSession) -> MarinerClient {
    MarinerClient(
        baseURL: URL(string: "http://mariner.test:7797")!,
        token: "token",
        session: stub.session,
        retryPolicy: .none
    )
}

private func enrichmentItemJSON(
    id: String,
    title: String? = "Harbor",
    libraryId: String = "movies",
    poster: String? = nil,
    backdrop: String? = nil,
    episodeNumber: Int? = nil,
    seasonNumber: Int? = nil,
    showTitle: String? = nil,
    missingSince: Int? = nil
) -> String {
    var fields = [
        #""id":"\#(id)""#,
        #""library_id":"\#(libraryId)""#,
        #""favorited":false"#,
    ]
    if let title { fields.append(#""title":"\#(title)""#) }
    if let poster { fields.append(#""poster_url":"\#(poster)""#) }
    if let backdrop { fields.append(#""backdrop_url":"\#(backdrop)""#) }
    if let episodeNumber { fields.append(#""episode_number":\#(episodeNumber)"#) }
    if let seasonNumber { fields.append(#""season_number":\#(seasonNumber)"#) }
    if let showTitle { fields.append(#""show_title":"\#(showTitle)"#) }
    if let missingSince { fields.append(#""missing_since":\#(missingSince)"#) }
    return "{" + fields.joined(separator: ",") + "}"
}

private actor EnrichmentGate {
    private var started: [String] = []
    private var active = 0
    private var maxActive = 0
    private var open = false
    private var released: Set<String> = []
    private var continuations: [String: CheckedContinuation<Void, Never>] = [:]

    func wait(_ id: String) async {
        started.append(id)
        active += 1
        maxActive = max(maxActive, active)
        if !open, !released.contains(id) {
            await withCheckedContinuation { continuation in
                if open || released.contains(id) {
                    continuation.resume()
                } else {
                    continuations[id] = continuation
                }
            }
        }
        active -= 1
    }

    func release(_ id: String) {
        released.insert(id)
        continuations.removeValue(forKey: id)?.resume()
    }

    func releaseAll() {
        open = true
        let pending = Array(continuations.values)
        continuations.removeAll()
        for continuation in pending { continuation.resume() }
    }

    var startedIDs: [String] { started }
    var maxActiveCount: Int { maxActive }
}

@MainActor
private func enrichmentWaitUntil(
    timeout: Duration = .seconds(5),
    _ condition: @MainActor () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await !condition() {
        if clock.now >= deadline {
            Issue.record("Timed out waiting for enrichment state")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Suite("Local item enrichment", .timeLimit(.minutes(1)))
@MainActor
struct LocalItemEnrichmentStoreTests {
    @Test("exact item fetch is authenticated, compact and deduped with cached reuse")
    func exactFetchDedupeAndCache() async throws {
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(
                json: enrichmentItemJSON(
                    id: "m-1",
                    title: "Harbor",
                    poster: "/api/v1/items/m-1/images/poster",
                    backdrop: "/api/v1/items/m-1/images/backdrop"
                )
            )
            response.beforeDelivery = { await gate.wait("m-1") }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }

        let first = Task { await store.demand(itemID: "m-1", client: client) }
        let second = Task { await store.demand(itemID: "m-1", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-1"] }
        await gate.releaseAll()
        _ = await first.value
        _ = await second.value

        #expect(log.requests.count == 1)
        let request = try #require(log.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/items/m-1")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(store.cachedItemCount == 1)
        let item = try #require(store.metadata(for: "m-1"))
        #expect(item.id == "m-1")
        #expect(item.displayTitle == "Harbor")
        #expect(item.cardArtworkPath == "/api/v1/items/m-1/images/poster")
        #expect(item.wideArtworkPath == "/api/v1/items/m-1/images/backdrop")
        #expect(store.metadata(for: "m-other") == nil)

        await store.demand(itemID: "m-1", client: client)
        #expect(log.requests.count == 1)
    }

    @Test("real original and prepared downloads share one exact-ID deduped demand")
    func originalAndPreparedDedupe() async throws {
        let original = try #require(
            DownloadItem.localOriginal(
                itemId: "m-shared",
                title: "Original",
                original: DownloadOriginal(
                    filename: "film.mkv",
                    sizeBytes: 100,
                    contentType: "video/x-matroska",
                    audioCodec: nil,
                    container: "mkv",
                    durationSeconds: 3600,
                    videoCodec: "hevc"
                ),
                userID: "u1",
                createdAt: Date(timeIntervalSince1970: 100)
            )
        )
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let prepared = try decoder.decode(
            DownloadItem.self,
            from: Data("""
            {"id":"d-prepared","user_id":"u1","media_item_id":"m-shared","title":"Prepared",
             "status":"preparing","tier_name":"720p","container":"mp4","video_codec":"h264",
             "audio_codec":"aac","estimated_bytes":100,"created_at":100}
            """.utf8)
        )
        #expect(original.mediaItemId == prepared.mediaItemId)
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(
                json: enrichmentItemJSON(
                    id: "m-shared",
                    title: "Shared Title",
                    poster: "/api/v1/items/m-shared/images/poster"
                )
            )
            response.beforeDelivery = { await gate.wait("m-shared") }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }

        let first = Task { await store.demand(itemID: original.mediaItemId, client: client) }
        let second = Task { await store.demand(itemID: prepared.mediaItemId, client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-shared"] }
        await gate.releaseAll()
        _ = await first.value
        _ = await second.value

        #expect(log.requests.count == 1)
        #expect(store.metadata(for: original.mediaItemId)?.displayTitle == "Shared Title")
        #expect(store.metadata(for: prepared.mediaItemId)?.displayTitle == "Shared Title")
    }

    @Test("concurrency is bounded and queued demand cancellation never reaches the network")
    func boundedConcurrencyAndQueuedCancellation() async throws {
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let id = request.url?.lastPathComponent ?? "unknown"
            var response = MockURLProtocol.Stub(json: enrichmentItemJSON(id: id))
            response.beforeDelivery = { await gate.wait(id) }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        let ids = ["m-1", "m-2", "m-3"]

        let tasks = ids.map { id in
            Task { await store.demand(itemID: id, client: client) }
        }
        try await enrichmentWaitUntil { await gate.startedIDs.count == 3 }
        #expect(await gate.maxActiveCount == LocalItemEnrichmentStore.maxConcurrentFetches)
        #expect(Set(await gate.startedIDs) == Set(ids))

        let queued = Task { await store.demand(itemID: "m-queued", client: client) }
        try await enrichmentWaitUntil { store.queuedRequestCount == 1 }
        queued.cancel()
        _ = await queued.value
        #expect(store.queuedRequestCount == 0)

        await gate.releaseAll()
        for task in tasks { _ = await task.value }
        #expect(log.requests.count == 3)
        #expect(!(await gate.startedIDs).contains("m-queued"))
        #expect(store.metadata(for: "m-queued") == nil)
        #expect(store.cachedItemCount == 3)
    }

    @Test("cancelling one waiter keeps the shared fetch for the other waiter")
    func cancellationSharesRequest() async throws {
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-shared"))
            response.beforeDelivery = { await gate.wait("m-shared") }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }

        let first = Task { await store.demand(itemID: "m-shared", client: client) }
        let second = Task { await store.demand(itemID: "m-shared", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-shared"] }
        first.cancel()
        _ = await first.value
        #expect(log.requests.count == 1)
        await gate.release("m-shared")
        _ = await second.value
        #expect(store.metadata(for: "m-shared")?.id == "m-shared")
        #expect(log.requests.count == 1)
    }

    @Test("cancelling the last waiter returns promptly, cancels the request and allows retry")
    func cancellationLastWaiter() async throws {
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-cancel"))
            response.beforeDelivery = { await gate.wait("m-cancel") }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }

        let task = Task { await store.demand(itemID: "m-cancel", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-cancel"] }
        task.cancel()
        _ = await task.value
        await gate.releaseAll()
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.cachedItemCount == 0)
        #expect(log.requests.count == 1)

        await store.demand(itemID: "m-cancel", client: client)
        #expect(store.metadata(for: "m-cancel")?.id == "m-cancel")
        #expect(log.requests.count == 2)
    }

    @Test("cancelling the last waiter frees its slot and pumps queued visible demand")
    func cancellationFreesSlotForQueuedDemand() async throws {
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let id = request.url?.lastPathComponent ?? "unknown"
            var response = MockURLProtocol.Stub(json: enrichmentItemJSON(id: id))
            response.beforeDelivery = { await gate.wait(id) }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        let ids = ["m-1", "m-2", "m-3"]
        let tasks = ids.map { id in
            Task { await store.demand(itemID: id, client: client) }
        }
        try await enrichmentWaitUntil { await gate.startedIDs.count == 3 }
        let queued = Task { await store.demand(itemID: "m-queued", client: client) }
        try await enrichmentWaitUntil { store.queuedRequestCount == 1 }

        tasks[0].cancel()
        _ = await tasks[0].value
        try await enrichmentWaitUntil { await gate.startedIDs.contains("m-queued") }
        #expect(log.requests.count == 4)
        #expect(store.queuedRequestCount == 0)
        #expect(store.activeRequestCount == LocalItemEnrichmentStore.maxConcurrentFetches)

        await gate.releaseAll()
        for task in tasks.dropFirst() { _ = await task.value }
        _ = await queued.value
        #expect(store.metadata(for: "m-1") == nil)
        #expect(store.metadata(for: "m-2")?.id == "m-2")
        #expect(store.metadata(for: "m-3")?.id == "m-3")
        #expect(store.metadata(for: "m-queued")?.id == "m-queued")
        #expect(store.cachedItemCount == 3)
    }

    @Test("denied and deleted responses suppress feed fallback, expire, and rearm visible demand")
    func negativeCacheExpiryAndFallbackSuppression() async throws {
        for status in [400, 403, 404, 422] {
            let stub = StubSession { _ in
                MockURLProtocol.Stub(
                    status: status,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
            defer { stub.invalidate() }
            let client = enrichmentClient(stub)
            let store = LocalItemEnrichmentStore(
                namespace: nil,
                policy: .init(negativeTTL: .milliseconds(40))
            )
            defer { store.invalidate() }
            let fallback = LocalItemMetadata(id: "m-gone", title: "Feed Title")
            await store.demand(itemID: "m-gone", client: client)
            #expect(store.metadata(for: "m-gone", fallback: fallback) == nil)
            #expect(store.unavailableIDs.contains("m-gone"))
            let revision = store.demandRevision
            try await enrichmentWaitUntil {
                store.unavailableIDs.isEmpty && store.demandRevision > revision
            }
            #expect(store.metadata(for: "m-gone", fallback: fallback) == fallback)
        }

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return MockURLProtocol.Stub(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-restored", title: "Restored"))
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            policy: .init(negativeTTL: .milliseconds(40))
        )
        defer { store.invalidate() }
        let fallback = LocalItemMetadata(id: "m-restored", title: "Fallback")
        await store.demand(itemID: "m-restored", client: client)
        #expect(store.metadata(for: "m-restored", fallback: fallback) == nil)
        let expiryRevision = store.demandRevision
        try await enrichmentWaitUntil {
            store.unavailableIDs.isEmpty && store.demandRevision > expiryRevision
        }
        #expect(store.metadata(for: "m-restored", fallback: fallback) == fallback)
        await store.demand(itemID: "m-restored", client: client)
        #expect(log.requests.count == 2)
        #expect(store.metadata(for: "m-restored", fallback: fallback)?.displayTitle == "Restored")
    }

    @Test("mismatched identity and malformed responses never fabricate metadata")
    func mismatchedAndMalformedResponses() async throws {
        let mismatchLog = RequestLog()
        let mismatchStub = StubSession { request in
            mismatchLog.append(request)
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-other", title: "Wrong"))
        }
        defer { mismatchStub.invalidate() }
        let mismatchClient = enrichmentClient(mismatchStub)
        let mismatchStore = LocalItemEnrichmentStore()
        defer { mismatchStore.invalidate() }
        await mismatchStore.demand(itemID: "m-requested", client: mismatchClient)
        #expect(mismatchStore.cachedItemCount == 0)
        #expect(mismatchStore.metadata(for: "m-requested") == nil)
        #expect(mismatchStore.metadata(for: "m-other") == nil)
        #expect(mismatchStore.unavailableIDs.contains("m-requested"))
        await mismatchStore.demand(itemID: "m-requested", client: mismatchClient)
        #expect(mismatchLog.requests.count == 1)

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return MockURLProtocol.Stub(json: "{malformed")
            }
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-retry", title: "Recovered"))
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        let fallback = LocalItemMetadata(id: "m-retry", title: "Fallback")
        await store.demand(itemID: "m-retry", client: client)
        #expect(store.cachedItemCount == 0)
        #expect(!store.unavailableIDs.contains("m-retry"))
        #expect(store.metadata(for: "m-retry", fallback: fallback) == fallback)
        await store.demand(itemID: "m-retry", client: client)
        #expect(log.requests.count == 2)
        #expect(store.metadata(for: "m-retry", fallback: fallback)?.displayTitle == "Recovered")
    }

    @Test("refresh clears stale success on denied refresh and keeps it on transient failure")
    func refreshDeniedAndTransient() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return MockURLProtocol.Stub(
                    json: enrichmentItemJSON(id: "m-1", title: "Original")
                )
            }
            return MockURLProtocol.Stub(
                json: enrichmentItemJSON(id: "m-1", title: "Updated")
            )
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        await store.demand(itemID: "m-1", client: client)
        #expect(store.metadata(for: "m-1")?.displayTitle == "Original")
        let revision = store.demandRevision

        store.refresh(client: client)
        #expect(store.demandRevision == revision + 1)
        #expect(store.staleItemCount == 1)
        await store.demand(itemID: "m-1", client: client)
        #expect(log.requests.count == 2)
        #expect(store.metadata(for: "m-1")?.displayTitle == "Updated")
        #expect(store.staleItemCount == 0)

        store.refresh(client: client)
        stub.setHandler { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 503,
                json: #"{"code":"unavailable","message":"busy"}"#
            )
        }
        await store.demand(itemID: "m-1", client: client)
        #expect(log.requests.count == 3)
        #expect(store.metadata(for: "m-1")?.displayTitle == "Updated")
        #expect(store.staleItemCount == 1)

        store.refresh(client: client)
        stub.setHandler { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        let fallback = LocalItemMetadata(id: "m-1", title: "Feed Stale")
        await store.demand(itemID: "m-1", client: client)
        #expect(log.requests.count == 4)
        #expect(store.cachedItemCount == 0)
        #expect(store.metadata(for: "m-1", fallback: fallback) == nil)
        #expect(store.unavailableIDs.contains("m-1"))
    }

    @Test("stale positive entries are bounded and expire back into demand")
    func stalePositiveBoundsAndExpiry() async throws {
        let stub = StubSession { _ in
            Issue.record("Seeded metadata must not issue a network request")
            return MockURLProtocol.Stub(status: 500)
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            policy: .init(
                maxRetainedItems: 4,
                maxStaleItems: 2,
                staleTTL: .milliseconds(50)
            )
        )
        defer { store.invalidate() }
        for id in ["m-1", "m-2", "m-3", "m-4"] {
            store.seed(
                LocalItemMetadata(id: id, title: id),
                client: client
            )
        }
        #expect(store.cachedItemCount == 4)
        store.refresh(client: client)
        #expect(store.staleItemCount == 2)
        #expect(store.cachedItemCount == 2)
        #expect(store.metadata(for: "m-1") == nil)
        #expect(store.metadata(for: "m-2") == nil)
        #expect(store.metadata(for: "m-3")?.id == "m-3")
        #expect(store.metadata(for: "m-4")?.id == "m-4")
        let revision = store.demandRevision
        try await enrichmentWaitUntil {
            store.cachedItemCount == 0 && store.demandRevision > revision
        }
        #expect(store.staleItemCount == 0)
    }

    @Test("access invalidation clears cached success and fences a late result")
    func invalidationFencesLateSuccess() async throws {
        let gate = EnrichmentGate()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(
                json: enrichmentItemJSON(id: "m-late", title: "Late")
            )
            response.beforeDelivery = { await gate.wait("m-late") }
            return response
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        store.seed(LocalItemMetadata(id: "m-cached", title: "Cached"), client: client)
        #expect(store.metadata(for: "m-cached")?.displayTitle == "Cached")
        let task = Task { await store.demand(itemID: "m-late", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-late"] }
        let revision = store.demandRevision
        store.invalidateCache(for: client)
        #expect(store.demandRevision > revision)
        #expect(store.cachedItemCount == 0)
        #expect(store.metadata(for: "m-cached") == nil)
        await gate.releaseAll()
        _ = await task.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.cachedItemCount == 0)
        #expect(store.metadata(for: "m-late") == nil)
        #expect(log.requests.count == 1)
    }

    @Test("current-session 401 fails closed, clears cached success and routes once through session store")
    func unauthorizedFailClosedAndCentralRoute() async throws {
        let auth = #"{"token":"token","user":{"id":"u1","username":"viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}}"#
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/m-1" {
                return MockURLProtocol.Stub(
                    status: 401,
                    json: #"{"code":"unauthorized","message":"expired"}"#
                )
            }
            return MockURLProtocol.Stub(json: auth)
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: URL(string: "http://mariner.test:7797")!,
                token: "token",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "viewer",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
                )
            )
        )
        let sessionStore = SessionStore(
            persistence: persistence,
            session: stub.session
        )
        let active = try #require(sessionStore.currentSession)
        let enrichment = try #require(sessionStore.itemEnrichment)
        enrichment.seed(LocalItemMetadata(id: "m-1", title: "Cached"), client: active.client)
        #expect(enrichment.metadata(for: "m-1")?.displayTitle == "Cached")
        let fallback = LocalItemMetadata(id: "m-1", title: "Feed")
        enrichment.refresh(client: active.client)
        await enrichment.demand(itemID: "m-1", client: active.client)
        #expect(enrichment.isSessionRejected)
        #expect(enrichment.cachedItemCount == 0)
        #expect(enrichment.metadata(for: "m-1", fallback: fallback) == nil)
        #expect(sessionStore.currentSession == nil)
        #expect(sessionStore.itemEnrichment == nil)
        await enrichment.demand(itemID: "m-1", client: active.client)
        #expect(enrichment.cachedItemCount == 0)
    }

    @Test("late success and late 401 after invalidation are ignored without routing")
    func lateResultsAfterSignOutLikeInvalidation() async throws {
        let successGate = EnrichmentGate()
        let successStub = StubSession { _ in
            var response = MockURLProtocol.Stub(
                json: enrichmentItemJSON(id: "m-late", title: "Late")
            )
            response.beforeDelivery = { await successGate.wait("late") }
            return response
        }
        let unauthorizedGate = EnrichmentGate()
        let unauthorizedStub = StubSession { _ in
            var response = MockURLProtocol.Stub(
                status: 401,
                json: #"{"code":"unauthorized","message":"expired"}"#
            )
            response.beforeDelivery = { await unauthorizedGate.wait("unauthorized") }
            return response
        }
        defer {
            successStub.invalidate()
            unauthorizedStub.invalidate()
        }
        let client = enrichmentClient(successStub)
        let store = LocalItemEnrichmentStore()
        var unauthorizedCalls = 0
        store.onUnauthorized = { _ in unauthorizedCalls += 1 }
        let late = Task { await store.demand(itemID: "m-late", client: client) }
        try await enrichmentWaitUntil { await successGate.startedIDs == ["late"] }
        store.invalidate()
        await successGate.releaseAll()
        _ = await late.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.cachedItemCount == 0)
        #expect(unauthorizedCalls == 0)

        let store2 = LocalItemEnrichmentStore()
        store2.onUnauthorized = { _ in unauthorizedCalls += 1 }
        let late401 = Task {
            await store2.demand(itemID: "m-401", client: enrichmentClient(unauthorizedStub))
        }
        try await enrichmentWaitUntil {
            await unauthorizedGate.startedIDs == ["unauthorized"]
        }
        store2.invalidate()
        await unauthorizedGate.releaseAll()
        _ = await late401.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(unauthorizedCalls == 0)
        #expect(store2.cachedItemCount == 0)
    }

    @Test("session-owned cache retires on replacement/expiry and invalidates on access changes")
    func sessionOwnedLifecycleAndAccessInvalidation() async throws {
        let auth = #"{"token":"token","user":{"id":"u1","username":"viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}}"#
        let stub = StubSession { _ in MockURLProtocol.Stub(json: auth) }
        defer { stub.invalidate() }
        let store = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session
        )
        #expect(store.itemEnrichment == nil)
        try await store.signIn(
            serverAddress: "server.test",
            username: "viewer",
            password: "pass"
        )
        let first = try #require(store.itemEnrichment)
        let firstSession = try #require(store.currentSession)
        first.seed(
            LocalItemMetadata(id: "m1", title: "First Account"),
            client: firstSession.client
        )
        #expect(first.metadata(for: "m1")?.displayTitle == "First Account")

        var profile = firstSession.user.profile
        #expect(
            store.updateProfile(
                UserProfile(
                    id: profile.id,
                    displayName: "Renamed",
                    kind: profile.kind,
                    avatarKey: profile.avatarKey,
                    maxContentRating: profile.maxContentRating,
                    themeId: profile.themeId
                ),
                for: firstSession.client
            )
        )
        #expect(first.metadata(for: "m1")?.displayTitle == "First Account")
        profile = UserProfile(
            id: profile.id,
            displayName: "Renamed",
            kind: profile.kind,
            avatarKey: profile.avatarKey,
            maxContentRating: "PG-13",
            themeId: profile.themeId
        )
        #expect(store.updateProfile(profile, for: firstSession.client))
        #expect(first.cachedItemCount == 0)
        #expect(first.metadata(for: "m1") == nil)
        first.seed(
            LocalItemMetadata(id: "m1", title: "First Account"),
            client: firstSession.client
        )
        profile = UserProfile(
            id: profile.id,
            displayName: "Renamed",
            kind: "kid",
            avatarKey: profile.avatarKey,
            maxContentRating: profile.maxContentRating,
            themeId: profile.themeId
        )
        #expect(store.updateProfile(profile, for: firstSession.client))
        #expect(first.cachedItemCount == 0)
        #expect(first.metadata(for: "m1") == nil)

        let updatedSession = try #require(store.currentSession)
        first.seed(
            LocalItemMetadata(id: "m1", title: "First Account"),
            client: updatedSession.client
        )
        try await store.signIn(
            serverAddress: "server.test",
            username: "viewer",
            password: "pass"
        )
        let second = try #require(store.itemEnrichment)
        #expect(first.isInvalidated)
        #expect(second !== first)
        #expect(first.metadata(for: "m1") == nil)
        #expect(second.metadata(for: "m1") == nil)
        let secondSession = try #require(store.currentSession)
        store.handleUnauthorized(for: firstSession.client)
        #expect(!second.isInvalidated)
        #expect(store.currentSession?.id == secondSession.id)
        store.handleUnauthorized(for: secondSession.client)
        #expect(second.isInvalidated)
        #expect(store.itemEnrichment == nil)
    }

    @Test("seed reuses exact current-session metadata without network and bounded retention evicts old entries")
    func seedReuseAndBoundedRetention() async throws {
        let stub = StubSession { _ in
            Issue.record("Seeded metadata must not issue a network request")
            return MockURLProtocol.Stub(status: 500)
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        let item = MediaItem(
            id: "m-seed",
            libraryId: "movies",
            title: "Seeded Film",
            posterUrl: "/poster.jpg"
        )
        store.seed(item, client: client)
        #expect(store.metadata(for: "m-seed")?.displayTitle == "Seeded Film")
        await store.demand(itemID: "m-seed", client: client)
        #expect(store.metadata(for: "m-seed")?.displayTitle == "Seeded Film")

        let boundedLog = RequestLog()
        let boundedStub = StubSession { request in
            boundedLog.append(request)
            let id = request.url?.lastPathComponent ?? "unknown"
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: id, title: id))
        }
        defer { boundedStub.invalidate() }
        let boundedClient = enrichmentClient(boundedStub)
        let bounded = LocalItemEnrichmentStore(
            namespace: nil,
            policy: .init(maxRetainedItems: 2)
        )
        defer { bounded.invalidate() }
        for id in ["m-1", "m-2", "m-3"] {
            await bounded.demand(itemID: id, client: boundedClient)
        }
        #expect(bounded.cachedItemCount == 2)
        #expect(bounded.metadata(for: "m-1") == nil)
        #expect(bounded.metadata(for: "m-2")?.id == "m-2")
        await bounded.demand(itemID: "m-1", client: boundedClient)
        #expect(boundedLog.requests.count == 4)
        #expect(bounded.cachedItemCount == 2)
        #expect(bounded.metadata(for: "m-1")?.id == "m-1")
        #expect(bounded.metadata(for: "m-2")?.id == "m-2")
    }

    @Test("demand policy gates current viewer, surface visibility, scene, player and sheets")
    func demandPolicy() {
        #expect(
            LocalItemDemandPolicy.allows(
                isCurrentViewer: true,
                isSurfaceVisible: true,
                isSceneActive: true,
                isPlayerObstructed: false,
                isSheetObstructed: false
            )
        )
        #expect(
            !LocalItemDemandPolicy.allows(
                isCurrentViewer: false,
                isSurfaceVisible: true,
                isSceneActive: true,
                isPlayerObstructed: false,
                isSheetObstructed: false
            )
        )
        #expect(
            !LocalItemDemandPolicy.allows(
                isCurrentViewer: true,
                isSurfaceVisible: false,
                isSceneActive: true,
                isPlayerObstructed: false,
                isSheetObstructed: false
            )
        )
        #expect(
            !LocalItemDemandPolicy.allows(
                isCurrentViewer: true,
                isSurfaceVisible: true,
                isSceneActive: false,
                isPlayerObstructed: false,
                isSheetObstructed: false
            )
        )
        #expect(
            !LocalItemDemandPolicy.allows(
                isCurrentViewer: true,
                isSurfaceVisible: true,
                isSceneActive: true,
                isPlayerObstructed: true,
                isSheetObstructed: false
            )
        )
        #expect(
            !LocalItemDemandPolicy.allows(
                isCurrentViewer: true,
                isSurfaceVisible: true,
                isSceneActive: true,
                isPlayerObstructed: false,
                isSheetObstructed: true
            )
        )
    }
}

@Suite("Local item metadata and Continue Watching identity")
struct LocalItemMetadataTests {
    @Test("compact film and episode metadata preserve real fields and hide ratings when restricted")
    func filmAndEpisodeProjection() throws {
        let film = MediaItem(
            id: "film",
            libraryId: "movies",
            title: "  Harbor  ",
            year: 2020,
            posterUrl: " /api/v1/items/film/images/poster ",
            backdropUrl: "   ",
            contentRating: "PG-13",
            runtime: 100,
            missingSince: 1_700_000_000
        )
        let filmMetadata = LocalItemMetadata(item: film)
        #expect(filmMetadata.id == "film")
        #expect(filmMetadata.displayTitle == "Harbor")
        #expect(filmMetadata.hasDisplayTitle)
        #expect(filmMetadata.cardArtworkPath == "/api/v1/items/film/images/poster")
        #expect(filmMetadata.wideArtworkPath == "/api/v1/items/film/images/poster")
        #expect(filmMetadata.missingSince == 1_700_000_000)
        let rated = filmMetadata.detailMetadata(
            showingRating: true,
            locale: Locale(identifier: "en")
        )
        #expect(rated.contains("2020"))
        #expect(rated.contains("PG-13"))
        #expect(rated.contains("1h 40m"))
        let restricted = filmMetadata.detailMetadata(
            showingRating: false,
            locale: Locale(identifier: "en")
        )
        #expect(!restricted.contains("PG-13"))
        #expect(restricted.contains("2020"))

        let episode = MediaItem(
            id: "ep",
            libraryId: "shows",
            title: "Pilot",
            year: 2021,
            backdropUrl: "/api/v1/items/ep/images/backdrop",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "Harbor"
        )
        let episodeMetadata = LocalItemMetadata(item: episode)
        #expect(episodeMetadata.hasDisplayTitle)
        #expect(episodeMetadata.contextLabel(locale: Locale(identifier: "en")) == "S1 E2 · Harbor")
        #expect(episodeMetadata.wideArtworkPath == "/api/v1/items/ep/images/backdrop")
        #expect(episodeMetadata.cardArtworkPath == "/api/v1/items/ep/images/backdrop")

        let untitled = LocalItemMetadata(id: "untitled", posterUrl: "/p.jpg")
        #expect(!untitled.hasDisplayTitle)
        #expect(untitled.displayTitle == AppLanguage.strings.common.untitled)
    }

    @Test("local-only entry uses exact metadata, keeps local resume and rendition, and rejects wrong IDs")
    func localEntryIdentityAndPlayback() {
        let resume = HomeLocalContinueWatching(
            itemID: "m1",
            downloadID: "d-original",
            title: "Local File Title",
            resume: PlaybackState(
                mediaItemId: "m1",
                positionSeconds: 42,
                durationSeconds: 120,
                completed: false,
                updatedAt: 10
            )
        )
        let metadata = LocalItemMetadata(
            id: "m1",
            libraryId: "movies",
            title: "Library Title",
            year: 2020,
            backdropUrl: "/api/v1/items/m1/images/backdrop"
        )
        let entry = HomeContinueWatchingEntry(localResume: resume, libraryItem: metadata)
        #expect(entry.serverItem == nil)
        #expect(entry.isLocalOnly)
        #expect(entry.displayTitle == "Library Title")
        #expect(entry.detailItemID == "m1")
        #expect(entry.canOpenDetails)
        #expect(entry.artworkPath == "/api/v1/items/m1/images/backdrop")
        #expect(entry.playDownloadID == "d-original")
        #expect(entry.usesLocalPlayback)
        #expect(!entry.requiresServerPlayback)
        #expect(entry.playbackTarget == .local(itemID: "m1", downloadID: "d-original"))
        #expect(entry.positionSeconds == 42)
        #expect(entry.durationSeconds == 120)
        #expect(abs((entry.progressFraction ?? 0) - 0.35) < 0.0001)
        #expect(entry.detailMetadata(showingRating: true, locale: Locale(identifier: "en")).contains("2020"))

        let untitledMetadata = LocalItemMetadata(id: "m1", posterUrl: "/poster.jpg")
        let untitledEntry = HomeContinueWatchingEntry(
            localResume: resume,
            libraryItem: untitledMetadata
        )
        #expect(untitledEntry.displayTitle == "Local File Title")
        #expect(untitledEntry.canOpenDetails)
        #expect(untitledEntry.artworkPath == "/poster.jpg")
        #expect(untitledEntry.playbackTarget == .local(itemID: "m1", downloadID: "d-original"))

        let mismatched = LocalItemMetadata(id: "other", title: "Wrong", posterUrl: "/wrong.jpg")
        let rejected = HomeContinueWatchingEntry(localResume: resume, libraryItem: mismatched)
        #expect(rejected.libraryItem == nil)
        #expect(!rejected.canOpenDetails)
        #expect(rejected.displayTitle == "Local File Title")
        #expect(rejected.artworkPath == nil)
        #expect(rejected.playbackTarget == .local(itemID: "m1", downloadID: "d-original"))
    }

    @Test("resolve attaches exact library metadata only to local-only entries")
    func resolveEnrichmentIsolation() {
        let server = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Server Title",
            posterUrl: "/server.jpg",
            positionSeconds: 30,
            durationSeconds: 100
        )
        let local = HomeContinueWatching.resolveLocal([
            HomeLocalContinueWatchingEvent(
                itemID: "m1",
                downloadID: "d-shared",
                title: "Local Title",
                resume: PlaybackState(
                    mediaItemId: "m1",
                    positionSeconds: 60,
                    durationSeconds: 100,
                    completed: false,
                    updatedAt: 20
                ),
                isPlayable: true
            ),
            HomeLocalContinueWatchingEvent(
                itemID: "m2",
                downloadID: "d-local",
                title: "Offline Film",
                resume: PlaybackState(
                    mediaItemId: "m2",
                    positionSeconds: 40,
                    durationSeconds: 100,
                    completed: false,
                    updatedAt: 10
                ),
                isPlayable: true
            ),
        ])
        let libraryItems = [
            "m1": LocalItemMetadata(id: "m1", title: "Wrong Library", posterUrl: "/wrong.jpg"),
            "m2": LocalItemMetadata(
                id: "m2",
                title: "Enriched Film",
                posterUrl: "/api/v1/items/m2/images/poster",
                backdropUrl: "/api/v1/items/m2/images/backdrop"
            ),
            "m3": LocalItemMetadata(id: "different", title: "Mismatch"),
        ]
        let entries = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: server)],
            local: local,
            libraryItems: libraryItems
        )
        #expect(entries.map(\.id) == ["m1", "m2"])
        let merged = entries[0]
        #expect(merged.serverItem?.id == "m1")
        #expect(merged.libraryItem == nil)
        #expect(merged.displayTitle == "Server Title")
        #expect(merged.artworkPath == "/server.jpg")
        #expect(merged.playDownloadID == "d-shared")
        #expect(merged.playbackTarget == .local(itemID: "m1", downloadID: "d-shared"))
        #expect(merged.positionSeconds == 60)

        let localOnly = entries[1]
        #expect(localOnly.serverItem == nil)
        #expect(localOnly.libraryItem?.id == "m2")
        #expect(localOnly.displayTitle == "Enriched Film")
        #expect(localOnly.artworkPath == "/api/v1/items/m2/images/backdrop")
        #expect(localOnly.canOpenDetails)
        #expect(localOnly.playDownloadID == "d-local")
        #expect(localOnly.playbackTarget == .local(itemID: "m2", downloadID: "d-local"))
        #expect(localOnly.positionSeconds == 40)
    }

    @Test("episode metadata and server-evicted local-only copies stay honest")
    func episodeAndEvictedCopy() {
        let episodeResume = HomeLocalContinueWatching(
            itemID: "ep1",
            downloadID: "d-episode",
            title: "Episode File",
            resume: PlaybackState(
                mediaItemId: "ep1",
                positionSeconds: 12,
                durationSeconds: 60,
                completed: false,
                updatedAt: 5
            )
        )
        let episodeMetadata = LocalItemMetadata(
            id: "ep1",
            libraryId: "shows",
            title: "Pilot",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "Harbor",
            posterUrl: "/api/v1/items/ep1/images/poster"
        )
        let episodeEntry = HomeContinueWatchingEntry(
            localResume: episodeResume,
            libraryItem: episodeMetadata
        )
        #expect(episodeEntry.displayTitle == "Pilot")
        #expect(episodeEntry.hasEpisodeContext)
        #expect(episodeEntry.contextLabel(locale: Locale(identifier: "en")) == "S1 E2 · Harbor")
        #expect(episodeEntry.canOpenDetails)
        #expect(episodeEntry.playbackTarget == .local(itemID: "ep1", downloadID: "d-episode"))

        let evicted = HomeContinueWatchingEntry(localResume: episodeResume, libraryItem: nil)
        #expect(!evicted.canOpenDetails)
        #expect(evicted.displayTitle == "Episode File")
        #expect(evicted.artworkPath == nil)
        #expect(evicted.playDownloadID == "d-episode")
        #expect(evicted.playbackTarget == .local(itemID: "ep1", downloadID: "d-episode"))
        #expect(evicted.positionSeconds == 12)
        #expect(evicted.progressFraction == 0.2)
    }

    @Test("feed index resolves exact video metadata in one revision pass")
    func feedMetadataIndex() {
        let continueItem = MediaItem(id: "m-continue", libraryId: "movies", title: "Continue", posterUrl: "/continue.jpg")
        let favorite = MediaItem(id: "m-fav", libraryId: "movies", title: "Favorite", posterUrl: "/fav.jpg")
        let music = MediaItem(id: "m-music", libraryId: "music", title: "Track", posterUrl: "/music.jpg")
        let featured = MediaItem(id: "m-featured", libraryId: "movies", title: "Featured", posterUrl: "/featured.jpg")
        let recent = MediaItem(id: "m-recent", libraryId: "movies", title: "Recent", posterUrl: "/recent.jpg")
        let feed = HomeResponse(
            libraries: [
                MediaLibrary(id: "movies", name: "Movies", type: "movie"),
                MediaLibrary(id: "music", name: "Music", type: "music"),
            ],
            featured: [.movie(featured), .music(music)],
            continueWatching: [continueItem],
            favorites: [favorite],
            recentlyAdded: [
                HomeLibraryRow(library: MediaLibrary(id: "movies", name: "Movies", type: "movie"), recentlyAdded: [.movie(recent)]),
            ]
        )
        let index = feed.localItemMetadataIndex()
        #expect(index["m-continue"]?.displayTitle == "Continue")
        #expect(index["m-fav"]?.displayTitle == "Favorite")
        #expect(index["m-featured"]?.displayTitle == "Featured")
        #expect(index["m-recent"]?.displayTitle == "Recent")
        #expect(index["m-music"] == nil)
        #expect(index["missing"] == nil)
    }
}
