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
    if let showTitle { fields.append(#""show_title":"\#(showTitle)""#) }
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

        let first = Task { await store.enrich(itemID: "m-1", client: client) }
        let second = Task { await store.enrich(itemID: "m-1", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-1"] }
        await gate.releaseAll()
        _ = await first.value
        _ = await second.value

        #expect(log.requests.count == 1)
        let request = try #require(log.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/items/m-1")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(store.items.count == 1)
        let item = try #require(store.item(for: "m-1"))
        #expect(item.id == "m-1")
        #expect(item.displayTitle == "Harbor")
        #expect(item.cardArtworkPath == "/api/v1/items/m-1/images/poster")
        #expect(item.wideArtworkPath == "/api/v1/items/m-1/images/backdrop")
        #expect(store.item(for: "m-other") == nil)

        await store.enrich(itemID: "m-1", client: client)
        #expect(log.requests.count == 1)
    }

    @Test("concurrency is bounded and queued requests complete as slots free")
    func boundedConcurrency() async throws {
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
        let ids = (1...6).map { "m-\($0)" }

        let tasks = ids.map { id in
            Task { await store.enrich(itemID: id, client: client) }
        }
        try await enrichmentWaitUntil { await gate.startedIDs.count == 3 }
        #expect(await gate.maxActiveCount == LocalItemEnrichmentStore.maxConcurrentFetches)
        let initial = await gate.startedIDs
        #expect(Set(initial).count == 3)

        await gate.releaseAll()
        for task in tasks { _ = await task.value }
        #expect(log.requests.count == 6)
        #expect(Set(store.items.keys) == Set(ids))
        #expect(await gate.maxActiveCount <= LocalItemEnrichmentStore.maxConcurrentFetches)
        #expect(Set(await gate.startedIDs) == Set(ids))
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

        let first = Task { await store.enrich(itemID: "m-shared", client: client) }
        let second = Task { await store.enrich(itemID: "m-shared", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-shared"] }
        first.cancel()
        _ = await first.value
        #expect(log.requests.count == 1)
        await gate.release("m-shared")
        _ = await second.value
        #expect(store.item(for: "m-shared")?.id == "m-shared")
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

        let task = Task { await store.enrich(itemID: "m-cancel", client: client) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["m-cancel"] }
        task.cancel()
        _ = await task.value
        await gate.releaseAll()
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.items.isEmpty)
        #expect(log.requests.count == 1)

        await store.enrich(itemID: "m-cancel", client: client)
        #expect(store.item(for: "m-cancel")?.id == "m-cancel")
        #expect(log.requests.count == 2)
    }

    @Test("deleted, restricted and malformed items use a short negative cache then recover")
    func permanentFailuresAndRecovery() async throws {
        for status in [400, 403, 404, 422] {
            let stub = StubSession { _ in
                MockURLProtocol.Stub(
                    status: status,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
            defer { stub.invalidate() }
            let client = enrichmentClient(stub)
            var now = ContinuousClock.now
            let store = LocalItemEnrichmentStore(
                namespace: nil,
                negativeTTL: .seconds(30),
                clock: { now }
            )
            await store.enrich(itemID: "m-gone", client: client)
            #expect(store.items.isEmpty)
            #expect(store.isMetadataUnavailable(for: "m-gone"))
            await store.enrich(itemID: "m-gone", client: client)
            #expect(store.items.isEmpty)

            now = now.advanced(by: .seconds(31))
            #expect(!store.isMetadataUnavailable(for: "m-gone"))
        }

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        var now = ContinuousClock.now
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            negativeTTL: .seconds(30),
            clock: { now }
        )
        await store.enrich(itemID: "m-gone", client: client)
        await store.enrich(itemID: "m-gone", client: client)
        #expect(log.requests.count == 1)
        #expect(store.item(for: "m-gone") == nil)

        now = now.advanced(by: .seconds(31))
        stub.setHandler { request in
            log.append(request)
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-gone", title: "Back"))
        }
        await store.enrich(itemID: "m-gone", client: client)
        #expect(log.requests.count == 2)
        #expect(store.item(for: "m-gone")?.displayTitle == "Back")
    }

    @Test("a mismatched response identity is never published or reused")
    func mismatchedIdentityRejected() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-other", title: "Wrong"))
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        await store.enrich(itemID: "m-requested", client: client)
        #expect(store.items.isEmpty)
        #expect(store.item(for: "m-requested") == nil)
        #expect(store.item(for: "m-other") == nil)
        #expect(store.isMetadataUnavailable(for: "m-requested"))
        await store.enrich(itemID: "m-requested", client: client)
        #expect(log.requests.count == 1)
    }

    @Test("transient failures are not cached and retry on the next demand")
    func transientRetry() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return MockURLProtocol.Stub(
                    status: 503,
                    json: #"{"code":"unavailable","message":"busy"}"#
                )
            }
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-retry", title: "Recovered"))
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        await store.enrich(itemID: "m-retry", client: client)
        #expect(store.item(for: "m-retry") == nil)
        #expect(!store.isMetadataUnavailable(for: "m-retry"))
        await store.enrich(itemID: "m-retry", client: client)
        #expect(log.requests.count == 2)
        #expect(store.item(for: "m-retry")?.displayTitle == "Recovered")
    }

    @Test("a current 401 marks session expiry without caching metadata")
    func unauthorizedMarksExpiry() async throws {
        let stub = StubSession { _ in
            MockURLProtocol.Stub(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let store = LocalItemEnrichmentStore()
        await store.enrich(itemID: "m-1", client: client)
        #expect(store.authExpired)
        #expect(store.items.isEmpty)
        #expect(!store.isMetadataUnavailable(for: "m-1"))
        store.invalidate()
        #expect(store.isInvalidated)
        #expect(!store.authExpired)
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
        await store.enrich(itemID: "m-1", client: client)
        #expect(store.item(for: "m-1")?.displayTitle == "Original")
        let revision = store.refreshRevision

        store.refresh(client: client)
        #expect(store.refreshRevision == revision + 1)
        await store.enrich(itemID: "m-1", client: client)
        #expect(log.requests.count == 2)
        #expect(store.item(for: "m-1")?.displayTitle == "Updated")

        store.refresh(client: client)
        stub.setHandler { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 503,
                json: #"{"code":"unavailable","message":"busy"}"#
            )
        }
        await store.enrich(itemID: "m-1", client: client)
        #expect(log.requests.count == 3)
        #expect(store.item(for: "m-1")?.displayTitle == "Updated")
        #expect(!store.isMetadataUnavailable(for: "m-1"))

        store.refresh(client: client)
        stub.setHandler { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        await store.enrich(itemID: "m-1", client: client)
        #expect(log.requests.count == 4)
        #expect(store.item(for: "m-1") == nil)
        #expect(store.isMetadataUnavailable(for: "m-1"))
    }

    @Test("explicit item refresh bypasses a negative entry")
    func explicitItemRefresh() async throws {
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
        let store = LocalItemEnrichmentStore()
        await store.enrich(itemID: "m-restored", client: client)
        #expect(store.item(for: "m-restored") == nil)
        await store.refresh(itemID: "m-restored", client: client)
        #expect(log.requests.count == 2)
        #expect(store.item(for: "m-restored")?.displayTitle == "Restored")
    }

    @Test("switching accounts clears metadata and fences late results and stale 401s")
    func accountIsolation() async throws {
        let gate = EnrichmentGate()
        let logA = RequestLog()
        let stubA = StubSession { request in
            logA.append(request)
            var response = MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-1", title: "Alpha"))
            response.beforeDelivery = { await gate.wait("alpha") }
            return response
        }
        let stubB = StubSession { request in
            MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-1", title: "Beta"))
        }
        defer {
            stubA.invalidate()
            stubB.invalidate()
        }
        let clientA = enrichmentClient(stubA)
        let clientB = enrichmentClient(stubB)
        let store = LocalItemEnrichmentStore()
        let stale = Task { await store.enrich(itemID: "m-1", client: clientA) }
        try await enrichmentWaitUntil { await gate.startedIDs == ["alpha"] }
        await store.enrich(itemID: "m-1", client: clientB)
        #expect(store.item(for: "m-1")?.displayTitle == "Beta")
        await gate.releaseAll()
        _ = await stale.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.item(for: "m-1")?.displayTitle == "Beta")
        #expect(logA.requests.count == 1)
        #expect(!store.authExpired)

        let gate401 = EnrichmentGate()
        let stub401 = StubSession { _ in
            var response = MockURLProtocol.Stub(
                status: 401,
                json: #"{"code":"unauthorized","message":"expired"}"#
            )
            response.beforeDelivery = { await gate401.wait("unauthorized") }
            return response
        }
        let stubFresh = StubSession { _ in
            MockURLProtocol.Stub(json: enrichmentItemJSON(id: "m-2", title: "Fresh"))
        }
        defer {
            stub401.invalidate()
            stubFresh.invalidate()
        }
        let stale401 = Task {
            await store.enrich(itemID: "m-2", client: enrichmentClient(stub401))
        }
        try await enrichmentWaitUntil { await gate401.startedIDs == ["unauthorized"] }
        await store.enrich(itemID: "m-2", client: enrichmentClient(stubFresh))
        await gate401.releaseAll()
        _ = await stale401.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.item(for: "m-2")?.displayTitle == "Fresh")
        #expect(!store.authExpired)
    }

    @Test("session store owns one enrichment cache per login and retires it on replacement and expiry")
    func sessionOwnedLifecycle() async throws {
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
        #expect(first.item(for: "m1")?.displayTitle == "First Account")

        try await store.signIn(
            serverAddress: "server.test",
            username: "viewer",
            password: "pass"
        )
        let second = try #require(store.itemEnrichment)
        #expect(first.isInvalidated)
        #expect(second !== first)
        #expect(first.item(for: "m1") == nil)
        #expect(second.item(for: "m1") == nil)
        let secondSession = try #require(store.currentSession)
        store.handleUnauthorized(for: firstSession.client)
        #expect(!second.isInvalidated)
        #expect(store.currentSession?.id == secondSession.id)
        store.handleUnauthorized(for: secondSession.client)
        #expect(second.isInvalidated)
        #expect(store.itemEnrichment == nil)
    }

    @Test("seed reuses matching current-session metadata without bulk retention or network")
    func seedReuseAndBoundedRetention() async throws {
        let stub = StubSession { _ in
            Issue.record("Seeded metadata must not issue a network request")
            return MockURLProtocol.Stub(status: 500)
        }
        defer { stub.invalidate() }
        let client = enrichmentClient(stub)
        let film = MediaItem(
            id: "m-seed",
            libraryId: "movies",
            title: "Seeded Film",
            posterUrl: "/poster.jpg"
        )
        let other = MediaItem(id: "m-other", libraryId: "movies", title: "Other")
        let feed = HomeResponse(favorites: [film, other])
        let store = LocalItemEnrichmentStore()
        store.seed(feed: feed, matching: ["m-seed"], client: client)
        #expect(store.item(for: "m-seed")?.displayTitle == "Seeded Film")
        #expect(store.item(for: "m-other") == nil)
        #expect(feed.mediaItem(id: "m-seed")?.id == "m-seed")
        #expect(feed.mediaItem(id: "missing") == nil)
        await store.enrich(itemID: "m-seed", client: client)
        #expect(store.item(for: "m-seed")?.displayTitle == "Seeded Film")

        let boundedLog = RequestLog()
        let boundedStub = StubSession { request in
            boundedLog.append(request)
            let id = request.url?.lastPathComponent ?? "unknown"
            return MockURLProtocol.Stub(json: enrichmentItemJSON(id: id, title: id))
        }
        defer { boundedStub.invalidate() }
        let boundedClient = enrichmentClient(boundedStub)
        let bounded = LocalItemEnrichmentStore(namespace: nil, maxRetainedItems: 2)
        for id in ["m-1", "m-2", "m-3"] {
            await bounded.enrich(itemID: id, client: boundedClient)
        }
        #expect(bounded.items.count == 2)
        #expect(bounded.item(for: "m-1") == nil)
        #expect(bounded.item(for: "m-2")?.id == "m-2")
        await bounded.enrich(itemID: "m-1", client: boundedClient)
        #expect(boundedLog.requests.count == 4)
        #expect(bounded.items.count == 2)
        #expect(bounded.item(for: "m-1")?.id == "m-1")
        #expect(bounded.item(for: "m-2")?.id == "m-2")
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

        let missingMetadata = LocalItemMetadata(id: "m1", posterUrl: "/poster.jpg")
        let missingEntry = HomeContinueWatchingEntry(
            localResume: resume,
            libraryItem: missingMetadata
        )
        #expect(missingEntry.canOpenDetails)
        #expect(missingEntry.posterUrlForLocalCard == "/poster.jpg")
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

    @Test("original and prepared downloads share exact media identity lookup")
    func originalAndPreparedIdentity() throws {
        let original = try #require(
            DownloadItem.localOriginal(
                itemId: "m-original",
                title: "Local Original",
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
            {"id":"d-prepared","user_id":"u1","media_item_id":"m-prepared","title":"Prepared",
             "status":"preparing","tier_name":"720p","container":"mp4","video_codec":"h264",
             "audio_codec":"aac","estimated_bytes":100,"created_at":100}
            """.utf8)
        )
        #expect(original.isOriginalLocalCopy)
        #expect(!prepared.isOriginalLocalCopy)
        let originalMetadata = LocalItemMetadata(
            id: original.mediaItemId,
            title: "Original Film",
            posterUrl: "/original.jpg"
        )
        let preparedMetadata = LocalItemMetadata(
            id: prepared.mediaItemId,
            title: "Prepared Film",
            posterUrl: "/prepared.jpg"
        )
        #expect(originalMetadata.id == original.mediaItemId)
        #expect(preparedMetadata.id == prepared.mediaItemId)
        #expect(originalMetadata.cardArtworkPath == "/original.jpg")
        #expect(preparedMetadata.cardArtworkPath == "/prepared.jpg")
    }
}

private extension HomeContinueWatchingEntry {
    /// Test-only convenience mirroring the card artwork fallback for an
    /// untitled exact metadata match.
    var posterUrlForLocalCard: String? {
        libraryItem?.cardArtworkPath
    }
}
