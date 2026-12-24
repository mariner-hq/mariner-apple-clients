import Foundation
import Observation
import Testing
@testable import MarinerKit

private func regressionClient(_ stub: StubSession) -> MarinerClient {
    MarinerClient(
        baseURL: URL(string: "http://mariner.test:7797")!,
        token: "token",
        session: stub.session,
        retryPolicy: .none
    )
}

private func regressionItemJSON(id: String, title: String = "Harbor") -> String {
    #"{"id":"\#(id)","library_id":"movies","title":"\#(title)","favorited":false}"#
}

@MainActor
private func regressionWaitUntil(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await !condition() {
        if clock.now >= deadline {
            Issue.record("Timed out waiting for enrichment regression state")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private final class RegressionResponse: @unchecked Sendable {
    enum Mode: Sendable {
        case status(Int)
        case success(id: String, title: String)
        case wrongIdentity(id: String)
    }

    private let lock = NSLock()
    private var storage: Mode
    private let log: RequestLog

    init(_ initial: Mode, log: RequestLog) {
        storage = initial
        self.log = log
    }

    func set(_ mode: Mode) {
        lock.withLock { storage = mode }
    }

    func stub(for request: URLRequest) -> MockURLProtocol.Stub {
        log.append(request)
        let mode = lock.withLock { storage }
        switch mode {
        case let .status(status):
            return MockURLProtocol.Stub(
                status: status,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        case let .success(id, title):
            return MockURLProtocol.Stub(json: regressionItemJSON(id: id, title: title))
        case let .wrongIdentity(id):
            return MockURLProtocol.Stub(json: regressionItemJSON(id: id, title: "Wrong"))
        }
    }
}

private actor RegressionDelayRecorder {
    private var storage: [Duration] = []

    func record(_ duration: Duration) {
        storage.append(duration)
    }

    var delays: [Duration] { storage }
}

private final class RegressionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.withLock { storage += 1 }
    }

    var value: Int {
        lock.withLock { storage }
    }
}

private actor RegressionSleepGate {
    private var started = 0
    private var finished = 0

    func startedSleep() {
        started += 1
    }

    func finishedSleep() {
        finished += 1
    }

    var startedCount: Int { started }
    var finishedCount: Int { finished }
}

private actor NoncooperativeGate {
    private var started: [String] = []
    private var active = 0
    private var maxActive = 0
    private var continuations: [String: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<String> = []

    func wait(_ id: String) async {
        started.append(id)
        active += 1
        maxActive = max(maxActive, active)
        if !released.contains(id) {
            await withCheckedContinuation { continuation in
                if released.contains(id) {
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
        let ids = Array(continuations.keys)
        for id in ids { release(id) }
    }

    var startedIDs: [String] { started }
    var startedCount: Int { started.count }
    var maxActiveCount: Int { maxActive }
}

@Suite("Local item enrichment regressions", .timeLimit(.minutes(1)))
@MainActor
struct LocalItemEnrichmentRegressionTests {
    @Test("fixed namespace store rejects mismatched client operations without rebinding")
    func fixedNamespaceRejectsMismatchedClient() async throws {
        let logA = RequestLog()
        let stubA = StubSession { request in
            logA.append(request)
            return MockURLProtocol.Stub(json: regressionItemJSON(id: "m-a", title: "Original"))
        }
        let logB = RequestLog()
        let stubB = StubSession { request in
            logB.append(request)
            return MockURLProtocol.Stub(json: regressionItemJSON(id: "m-b", title: "Other"))
        }
        defer {
            stubA.invalidate()
            stubB.invalidate()
        }
        let clientA = regressionClient(stubA)
        let clientB = regressionClient(stubB)
        #expect(clientA.cacheNamespace != clientB.cacheNamespace)
        let store = LocalItemEnrichmentStore(namespace: clientA.cacheNamespace)
        defer { store.invalidate() }

        let first = await store.demand(itemID: "m-a", client: clientA)
        #expect(first?.displayTitle == "Original")
        #expect(logA.requests.count == 1)
        let revision = store.demandRevision

        let mismatch = await store.demand(itemID: "m-b", client: clientB)
        #expect(mismatch == nil)
        store.seed(LocalItemMetadata(id: "m-b", title: "Seeded"), client: clientB)
        store.refresh(client: clientB)
        store.invalidateCache(for: clientB)

        #expect(logB.requests.isEmpty)
        #expect(store.demandRevision == revision)
        #expect(store.cachedItemCount == 1)
        #expect(store.metadata(for: "m-a")?.displayTitle == "Original")
        #expect(store.metadata(for: "m-b") == nil)
        let cached = await store.demand(itemID: "m-a", client: clientA)
        #expect(cached?.displayTitle == "Original")
        #expect(logA.requests.count == 1)

        let lazyStore = LocalItemEnrichmentStore()
        defer { lazyStore.invalidate() }
        lazyStore.seed(LocalItemMetadata(id: "lazy-a", title: "Lazy"), client: clientA)
        let lazyRevision = lazyStore.demandRevision
        lazyStore.seed(LocalItemMetadata(id: "lazy-b", title: "Other"), client: clientB)
        let lazyMismatch = await lazyStore.demand(itemID: "lazy-b", client: clientB)
        lazyStore.refresh(client: clientB)
        lazyStore.invalidateCache(for: clientB)
        #expect(lazyMismatch == nil)
        #expect(logB.requests.isEmpty)
        #expect(lazyStore.demandRevision == lazyRevision)
        #expect(lazyStore.metadata(for: "lazy-a")?.displayTitle == "Lazy")
        #expect(lazyStore.metadata(for: "lazy-b") == nil)
    }

    @Test("denied item remains fail closed across refresh, expiry, 503 and seed until exact success")
    func deniedItemFailClosedUntilExactSuccess() async throws {
        let log = RequestLog()
        let response = RegressionResponse(.status(404), log: log)
        let stub = StubSession { request in
            response.stub(for: request)
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            policy: .init(negativeTTL: .milliseconds(40)),
            sleep: { duration in
                if duration < .milliseconds(100) {
                    try await Task.sleep(for: duration)
                }
            }
        )
        defer { store.invalidate() }
        let fallback = LocalItemMetadata(id: "m-denied", title: "Feed Title")

        await store.demand(itemID: "m-denied", client: client)
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)
        #expect(store.unavailableIDs.contains("m-denied"))

        store.seed(LocalItemMetadata(id: "m-denied", title: "Stale Seed"), client: client)
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)
        #expect(store.cachedItemCount == 0)
        #expect(store.unavailableIDs.contains("m-denied"))

        let expiryRevision = store.demandRevision
        try await regressionWaitUntil {
            store.demandRevision > expiryRevision
        }
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)
        #expect(store.unavailableIDs.contains("m-denied"))

        response.set(.status(503))
        await store.demand(itemID: "m-denied", client: client)
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)
        #expect(store.unavailableIDs.contains("m-denied"))

        let revision = store.demandRevision
        store.refresh(client: client)
        #expect(store.demandRevision > revision)
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)
        await store.demand(itemID: "m-denied", client: client)
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)

        store.invalidateCache(for: client)
        #expect(store.metadata(for: "m-denied", fallback: fallback) == nil)
        #expect(store.unavailableIDs.contains("m-denied"))

        response.set(.success(id: "m-denied", title: "Verified Title"))
        let verified = await store.demand(itemID: "m-denied", client: client)
        #expect(verified?.displayTitle == "Verified Title")
        #expect(store.metadata(for: "m-denied", fallback: fallback)?.displayTitle == "Verified Title")
        #expect(!store.unavailableIDs.contains("m-denied"))
    }

    @Test("mismatched identity remains fail closed across refresh, seed and expiry until exact success")
    func mismatchedIdentityFailClosedUntilExactSuccess() async throws {
        let log = RequestLog()
        let response = RegressionResponse(.wrongIdentity(id: "m-other"), log: log)
        let stub = StubSession { request in
            response.stub(for: request)
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            policy: .init(negativeTTL: .milliseconds(40)),
            sleep: { duration in
                if duration < .milliseconds(100) {
                    try await Task.sleep(for: duration)
                }
            }
        )
        defer { store.invalidate() }
        let fallback = LocalItemMetadata(id: "m-mismatch", title: "Feed Title")

        await store.demand(itemID: "m-mismatch", client: client)
        #expect(store.metadata(for: "m-mismatch", fallback: fallback) == nil)
        #expect(store.metadata(for: "m-other") == nil)
        store.seed(LocalItemMetadata(id: "m-mismatch", title: "Stale Seed"), client: client)
        let revision = store.demandRevision
        try await regressionWaitUntil {
            store.demandRevision > revision
        }
        #expect(store.metadata(for: "m-mismatch", fallback: fallback) == nil)
        store.refresh(client: client)
        #expect(store.metadata(for: "m-mismatch", fallback: fallback) == nil)
        response.set(.status(503))
        await store.demand(itemID: "m-mismatch", client: client)
        #expect(store.metadata(for: "m-mismatch", fallback: fallback) == nil)

        response.set(.success(id: "m-mismatch", title: "Exact Title"))
        let verified = await store.demand(itemID: "m-mismatch", client: client)
        #expect(verified?.displayTitle == "Exact Title")
        #expect(store.metadata(for: "m-mismatch", fallback: fallback)?.displayTitle == "Exact Title")
    }

    @Test("denial suppression stays bounded and fail closed after cache eviction")
    func denialSuppressionBoundedAndFailClosedOnEviction() async throws {
        let log = RequestLog()
        let response = RegressionResponse(.status(404), log: log)
        let stub = StubSession { request in
            response.stub(for: request)
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            policy: .init(maxRetainedItems: 2, negativeTTL: .milliseconds(40)),
            sleep: { duration in
                if duration < .milliseconds(100) {
                    try await Task.sleep(for: duration)
                }
            }
        )
        defer { store.invalidate() }
        let fallbacks = Dictionary(uniqueKeysWithValues: ["m-1", "m-2", "m-3"].map {
            ($0, LocalItemMetadata(id: $0, title: "Feed \($0)"))
        })

        for id in ["m-1", "m-2", "m-3"] {
            await store.demand(itemID: id, client: client)
        }
        for id in ["m-1", "m-2", "m-3"] {
            #expect(store.metadata(for: id, fallback: fallbacks[id]) == nil)
        }
        #expect(store.unavailableIDs.count <= 2)
        store.seed(LocalItemMetadata(id: "m-1", title: "Stale Seed"), client: client)
        #expect(store.metadata(for: "m-1", fallback: fallbacks["m-1"]) == nil)

        response.set(.success(id: "m-1", title: "Verified"))
        let verified = await store.demand(itemID: "m-1", client: client)
        #expect(verified?.displayTitle == "Verified")
        #expect(store.metadata(for: "m-1", fallback: fallbacks["m-1"])?.displayTitle == "Verified")
    }

    @Test("transient visible demand backs off, retries bounded and does not churn global revisions")
    func transientBackoffBounded() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let count = log.requests.filter { $0.url?.path == "/api/v1/items/m-retry" }.count
            if count < 3 {
                return MockURLProtocol.Stub(
                    status: 503,
                    json: #"{"code":"unavailable","message":"busy"}"#
                )
            }
            return MockURLProtocol.Stub(json: regressionItemJSON(id: "m-retry", title: "Recovered"))
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let recorder = RegressionDelayRecorder()
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            sleep: { duration in await recorder.record(duration) }
        )
        defer { store.invalidate() }
        store.seed(LocalItemMetadata(id: "m-other", title: "Other"), client: client)
        let revision = store.demandRevision

        let result = await store.demand(itemID: "m-retry", client: client)
        #expect(result?.displayTitle == "Recovered")
        #expect(log.requests.filter { $0.url?.path == "/api/v1/items/m-retry" }.count == 3)
        let delays = await recorder.delays
        #expect(delays.count == 2)
        if delays.count == 2 {
            #expect(delays[0] > .zero)
            #expect(delays[1] >= delays[0])
        }
        #expect(store.demandRevision == revision)
        #expect(store.metadata(for: "m-other")?.displayTitle == "Other")
        #expect(store.activeRequestCount == 0)
        #expect(store.queuedRequestCount == 0)

        let alwaysFailLog = RequestLog()
        let failingStub = StubSession { request in
            alwaysFailLog.append(request)
            return MockURLProtocol.Stub(
                status: 503,
                json: #"{"code":"unavailable","message":"busy"}"#
            )
        }
        defer { failingStub.invalidate() }
        let failingClient = regressionClient(failingStub)
        let failingRecorder = RegressionDelayRecorder()
        let failingStore = LocalItemEnrichmentStore(
            namespace: nil,
            sleep: { duration in await failingRecorder.record(duration) }
        )
        defer { failingStore.invalidate() }
        failingStore.seed(LocalItemMetadata(id: "m-other", title: "Other"), client: failingClient)
        let failRevision = failingStore.demandRevision
        let failedResult = await failingStore.demand(itemID: "m-fail", client: failingClient)
        #expect(failedResult == nil)
        let attempts = alwaysFailLog.requests.filter { $0.url?.path == "/api/v1/items/m-fail" }.count
        #expect((2...4).contains(attempts))
        #expect(failingStore.demandRevision == failRevision)
        #expect(failingStore.metadata(for: "m-other")?.displayTitle == "Other")
        #expect(failingStore.cachedItemCount == 1)
        #expect(failingStore.activeRequestCount == 0)
        #expect(failingStore.queuedRequestCount == 0)
    }

    @Test("production default client and store allow exactly three HTTP attempts with recorded backoff")
    func productionDefaultExactRetryAttempts() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 503,
                json: #"{"code":"unavailable","message":"busy"}"#
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session
        )
        #expect(client.retryPolicy == RetryPolicy())
        let recorder = RegressionDelayRecorder()
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            sleep: { duration in await recorder.record(duration) }
        )
        defer { store.invalidate() }

        let result = await store.demand(itemID: "m-default-retry", client: client)
        #expect(result == nil)
        let attempts = log.requests.filter { $0.url?.path == "/api/v1/items/m-default-retry" }.count
        #expect(attempts == 3)
        #expect(await recorder.delays == [.seconds(1), .seconds(2)])
        #expect(store.activeRequestCount == 0)
        #expect(store.queuedRequestCount == 0)
        #expect(client.retryPolicy == RetryPolicy())
    }

    @Test("cancelling visible demand during transient backoff stops its timer and retry")
    func transientBackoffCancellation() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return MockURLProtocol.Stub(
                status: 503,
                json: #"{"code":"unavailable","message":"busy"}"#
            )
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let gate = RegressionSleepGate()
        let store = LocalItemEnrichmentStore(
            namespace: nil,
            sleep: { _ in
                await gate.startedSleep()
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    await gate.finishedSleep()
                    throw error
                }
                await gate.finishedSleep()
            }
        )
        defer { store.invalidate() }

        let task = Task { await store.demand(itemID: "m-cancel", client: client) }
        try await regressionWaitUntil {
            let started = await gate.startedCount
            return log.requests.contains { $0.url?.path == "/api/v1/items/m-cancel" }
                && started == 1
        }
        #expect(log.requests.count == 1)
        task.cancel()
        _ = await task.value
        try await regressionWaitUntil { await gate.finishedCount == 1 }
        #expect(log.requests.count == 1)
        #expect(store.activeRequestCount == 0)
        #expect(store.queuedRequestCount == 0)
    }

    @Test("last waiter cancellation cancels cooperative HTTP transport promptly")
    func cooperativeLastWaiterCancellation() async throws {
        let log = RequestLog()
        let stops = RegressionCounter()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(json: regressionItemJSON(id: "m-coop"))
            response.beforeDelivery = {
                try? await Task.sleep(for: .seconds(60))
            }
            response.onStop = { stops.increment() }
            return response
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }

        let task = Task { await store.demand(itemID: "m-coop", client: client) }
        try await regressionWaitUntil {
            log.requests.contains { $0.url?.path == "/api/v1/items/m-coop" }
        }
        task.cancel()
        let result = await task.value
        #expect(result == nil)
        try await regressionWaitUntil {
            stops.value == 1 && store.activeRequestCount == 0
        }
        #expect(store.activeRequestCount == 0)
        #expect(store.cachedItemCount == 0)
        #expect(store.metadata(for: "m-coop") == nil)
    }

    @Test("cache invalidation cancels cooperative HTTP transport promptly")
    func cacheInvalidationCancelsCooperativeHTTP() async throws {
        let log = RequestLog()
        let stops = RegressionCounter()
        let stub = StubSession { request in
            log.append(request)
            var response = MockURLProtocol.Stub(json: regressionItemJSON(id: "m-invalidate"))
            response.beforeDelivery = {
                try? await Task.sleep(for: .seconds(60))
            }
            response.onStop = { stops.increment() }
            return response
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }

        let task = Task { await store.demand(itemID: "m-invalidate", client: client) }
        try await regressionWaitUntil {
            log.requests.contains { $0.url?.path == "/api/v1/items/m-invalidate" }
        }
        let revision = store.demandRevision
        store.invalidateCache(for: client)
        let result = await task.value
        #expect(result == nil)
        try await regressionWaitUntil {
            stops.value == 1 && store.activeRequestCount == 0
        }
        #expect(store.demandRevision > revision)
        #expect(store.activeRequestCount == 0)
        #expect(store.cachedItemCount == 0)
        #expect(store.metadata(for: "m-invalidate") == nil)
    }

    @Test("session teardown cancels cooperative HTTP transport promptly")
    func sessionTeardownCancelsCooperativeHTTP() async throws {
        let log = RequestLog()
        let stops = RegressionCounter()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/auth/logout" {
                return MockURLProtocol.Stub(status: 204)
            }
            if path == "/api/v1/items/m-teardown" {
                log.append(request)
                var response = MockURLProtocol.Stub(json: regressionItemJSON(id: "m-teardown"))
                response.beforeDelivery = {
                    try? await Task.sleep(for: .seconds(60))
                }
                response.onStop = { stops.increment() }
                return response
            }
            return MockURLProtocol.Stub(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let user = User(
            id: "u1",
            username: "viewer",
            isAdmin: false,
            profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
        )
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: URL(string: "http://mariner.test:7797")!,
                token: "token",
                deviceToken: nil,
                user: user
            )
        )
        let sessionStore = SessionStore(persistence: persistence, session: stub.session)
        let active = try #require(sessionStore.currentSession)
        let enrichment = try #require(sessionStore.itemEnrichment)

        let task = Task { await enrichment.demand(itemID: "m-teardown", client: active.client) }
        try await regressionWaitUntil {
            log.requests.contains { $0.url?.path == "/api/v1/items/m-teardown" }
        }
        sessionStore.signOut()
        let result = await task.value
        #expect(result == nil)
        try await regressionWaitUntil {
            stops.value == 1 && enrichment.activeRequestCount == 0
        }
        #expect(enrichment.isInvalidated)
        #expect(enrichment.activeRequestCount == 0)
        #expect(enrichment.cachedItemCount == 0)
    }

    @Test("URLProtocol handler ignoring stopLoading does not keep canceled client transport live")
    func lingeringHandlerDoesNotBlockCanceledTransport() async throws {
        let gate = NoncooperativeGate()
        let stops = RegressionCounter()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let id = request.url?.lastPathComponent ?? "unknown"
            var response = MockURLProtocol.Stub(json: regressionItemJSON(id: id))
            response.beforeDelivery = { await gate.wait(id) }
            response.onStop = { stops.increment() }
            return response
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let store = LocalItemEnrichmentStore()
        defer { store.invalidate() }
        let ids = ["m-1", "m-2", "m-3"]
        let tasks = ids.map { id in
            Task { await store.demand(itemID: id, client: client) }
        }
        try await regressionWaitUntil { await gate.startedCount == 3 }
        let queued = Task { await store.demand(itemID: "m-queued", client: client) }
        try await regressionWaitUntil { store.queuedRequestCount == 1 }

        tasks[0].cancel()
        _ = await tasks[0].value
        try await regressionWaitUntil {
            let started = await gate.startedIDs
            return stops.value == 1 && started.contains("m-queued")
        }
        #expect(store.activeRequestCount == LocalItemEnrichmentStore.maxConcurrentFetches)
        #expect(store.queuedRequestCount == 0)
        #expect(await gate.startedCount == 4)

        await gate.releaseAll()
        for task in tasks.dropFirst() { _ = await task.value }
        _ = await queued.value
        #expect(store.metadata(for: "m-1") == nil)
        #expect(store.metadata(for: "m-queued")?.id == "m-queued")
        #expect(store.activeRequestCount == 0)
    }

    @Test("real noncooperative fetch operations stay counted and bounded until fetch exits")
    func noncooperativeFetchOperationsStayBounded() async throws {
        let gate = NoncooperativeGate()
        let stub = StubSession { _ in
            Issue.record("Injected fetch must not use the network")
            return MockURLProtocol.Stub(status: 500)
        }
        defer { stub.invalidate() }
        let client = regressionClient(stub)
        let cancels = RegressionCounter()
        let fetcher: @Sendable (String, MarinerClient) async -> LocalItemEnrichmentStore.FetchOutcome = { id, _ in
            await withTaskCancellationHandler {
                await gate.wait(id)
            } onCancel: {
                cancels.increment()
            }
            return .success(LocalItemMetadata(id: id, title: id))
        }
        let store = LocalItemEnrichmentStore(namespace: nil, fetch: fetcher)
        defer { store.invalidate() }
        let ids = ["m-1", "m-2", "m-3"]
        let tasks = ids.map { id in
            Task { await store.demand(itemID: id, client: client) }
        }
        try await regressionWaitUntil { await gate.startedCount == 3 }
        let queued = Task { await store.demand(itemID: "m-queued", client: client) }
        try await regressionWaitUntil { store.queuedRequestCount == 1 }

        tasks[0].cancel()
        _ = await tasks[0].value
        try await regressionWaitUntil { cancels.value == 1 }
        try await Task.sleep(for: .milliseconds(120))
        #expect(await gate.startedCount == 3)
        #expect(await gate.maxActiveCount <= LocalItemEnrichmentStore.maxConcurrentFetches)
        #expect(store.activeRequestCount == LocalItemEnrichmentStore.maxConcurrentFetches)
        #expect(store.queuedRequestCount == 1)

        await gate.release("m-1")
        try await regressionWaitUntil { await gate.startedIDs.contains("m-queued") }
        #expect(await gate.maxActiveCount <= LocalItemEnrichmentStore.maxConcurrentFetches)

        await gate.releaseAll()
        for task in tasks.dropFirst() { _ = await task.value }
        _ = await queued.value
        #expect(store.metadata(for: "m-1") == nil)
        #expect(store.metadata(for: "m-queued")?.id == "m-queued")
        #expect(store.activeRequestCount == 0)
    }
}

@Suite("Session access invalidation", .timeLimit(.minutes(1)))
@MainActor
struct SessionAccessInvalidationTests {
    private func user(kind: String = "standard", maxRating: String? = nil) -> User {
        User(
            id: "u1",
            username: "viewer",
            isAdmin: false,
            profile: UserProfile(
                id: "p1",
                displayName: "Viewer",
                kind: kind,
                maxContentRating: maxRating
            )
        )
    }

    @Test("restored profile access changes invalidate local enrichment and stale Home index")
    func restoredAccessChangeInvalidatesCaches() async throws {
        let original = user()
        let stub = StubSession { request in
            switch request.url?.path {
            case "/api/v1/auth/me":
                return MockURLProtocol.Stub(
                    json: #"{"id":"u1","username":"viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"kid","max_content_rating":"PG-13"}}"#
                )
            case "/api/v1/home":
                return MockURLProtocol.Stub(
                    json: #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"m1","library_id":"movies","title":"Home Fallback","favorited":true}],"recently_added":[]}"#
                )
            default:
                return MockURLProtocol.Stub(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: URL(string: "http://mariner.test:7797")!,
                token: "token",
                deviceToken: nil,
                user: original
            )
        )
        let session = SessionStore(persistence: persistence, session: stub.session)
        let active = try #require(session.currentSession)
        let enrichment = try #require(session.itemEnrichment)
        enrichment.seed(
            LocalItemMetadata(id: "m1", title: "Cached"),
            client: active.client
        )
        let home = HomeStore()
        await home.load(client: active.client)
        #expect(home.localItemMetadata(for: "m1")?.displayTitle == "Home Fallback")
        #expect(enrichment.cachedItemCount == 1)
        let revision = enrichment.demandRevision

        await session.validateRestoredSession()
        #expect(session.currentSession?.user.profile.kind == "kid")
        #expect(enrichment.cachedItemCount == 0)
        #expect(enrichment.demandRevision > revision)
        #expect(home.localItemMetadata(for: "m1") == nil)
    }

    @Test("saved profile access changes invalidate local enrichment and stale Home index")
    func savedProfileAccessChangeInvalidatesCaches() async throws {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/home" {
                return MockURLProtocol.Stub(
                    json: #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"m1","library_id":"movies","title":"Home Fallback","favorited":true}],"recently_added":[]}"#
                )
            }
            return MockURLProtocol.Stub(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: URL(string: "http://mariner.test:7797")!,
                token: "token",
                deviceToken: nil,
                user: user()
            )
        )
        let session = SessionStore(persistence: persistence, session: stub.session)
        let active = try #require(session.currentSession)
        let enrichment = try #require(session.itemEnrichment)
        enrichment.seed(LocalItemMetadata(id: "m1", title: "Cached"), client: active.client)
        let home = HomeStore()
        await home.load(client: active.client)
        #expect(home.localItemMetadata(for: "m1")?.displayTitle == "Home Fallback")
        #expect(enrichment.cachedItemCount == 1)

        let updated = UserProfile(
            id: active.user.profile.id,
            displayName: active.user.profile.displayName,
            kind: "kid",
            avatarKey: active.user.profile.avatarKey,
            maxContentRating: "PG-13",
            themeId: active.user.profile.themeId
        )
        #expect(session.updateProfile(updated, for: active.client))
        #expect(session.currentSession?.user.profile.kind == "kid")
        #expect(enrichment.cachedItemCount == 0)
        #expect(home.localItemMetadata(for: "m1") == nil)
    }

    @Test("Home local metadata reads observable revision through withObservationTracking")
    func homeLocalItemMetadataObservation() async throws {
        let stub = StubSession { _ in
            MockURLProtocol.Stub(
                json: #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"m1","library_id":"movies","title":"Observed","favorited":true}],"recently_added":[]}"#
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session,
            retryPolicy: .none
        )
        let home = HomeStore()
        await home.load(client: client)
        #expect(home.localItemMetadata(for: "m1")?.displayTitle == "Observed")
        let changes = RegressionCounter()
        withObservationTracking {
            _ = home.localItemMetadata(for: "m1")
        } onChange: {
            changes.increment()
        }
        #expect(changes.value == 0)
        home.invalidateLocalItemMetadata()
        #expect(changes.value == 1)
        #expect(home.localItemMetadata(for: "m1") == nil)
    }

    @Test("Home metadata invalidation fences a stale in-flight feed index")
    func homeInvalidationFencesInFlightIndex() async throws {
        let stub = StubSession { _ in
            MockURLProtocol.Stub(
                json: #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"stale","library_id":"movies","title":"Stale","favorited":true}],"recently_added":[]}"#
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session,
            retryPolicy: .none
        )
        let home = HomeStore()
        let barrier = ResponseBarrier()
        stub.setHandler { _ in
            barrier.hold(
                MockURLProtocol.Stub(
                    json: #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"stale","library_id":"movies","title":"Stale","favorited":true}],"recently_added":[]}"#
                )
            )
        }
        let task = Task { await home.load(client: client) }
        await barrier.waitForRequest()
        home.invalidateLocalItemMetadata()
        barrier.release()
        await task.value
        #expect(home.localItemMetadata(for: "stale") == nil)

        stub.setHandler { _ in
            MockURLProtocol.Stub(
                json: #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"fresh","library_id":"movies","title":"Fresh","favorited":true}],"recently_added":[]}"#
            )
        }
        await home.refresh(client: client)
        #expect(home.localItemMetadata(for: "stale") == nil)
        #expect(home.localItemMetadata(for: "fresh")?.displayTitle == "Fresh")
    }
}
