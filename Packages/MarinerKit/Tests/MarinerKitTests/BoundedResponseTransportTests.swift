import Foundation
import Testing
@testable import MarinerKit

final class Signal: @unchecked Sendable {
    private let lock = NSLock()
    private var isFired = false
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    func fire() {
        let pending: [CheckedContinuation<Bool, Never>] = lock.withLock {
            guard !isFired else { return [] }
            isFired = true
            let continuations = Array(waiters.values)
            waiters.removeAll()
            return continuations
        }
        for continuation in pending {
            continuation.resume(returning: true)
        }
    }

    func wait(timeout: TimeInterval = 3) async -> Bool {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let alreadyFired: Bool = lock.withLock {
                if isFired { return true }
                waiters[id] = continuation
                return false
            }
            if alreadyFired {
                continuation.resume(returning: true)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.expire(id)
            }
        }
    }

    private func expire(_ id: UUID) {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            waiters.removeValue(forKey: id)
        }
        continuation?.resume(returning: false)
    }
}

final class StreamingResponseProbe: @unchecked Sendable {
    let started = Signal()
    let stopped = Signal()
    private let lock = NSLock()
    private var delivered = 0

    func recordDelivered(_ count: Int) {
        lock.withLock { delivered += count }
    }

    var deliveredBytes: Int {
        lock.withLock { delivered }
    }
}

/// Test-only URLProtocol that delivers a response and chunks, then holds the
/// stream open. Tests can therefore prove cancellation happens while the body
/// is still streaming rather than after an unbounded buffer completes.
final class StreamingResponseProtocol: URLProtocol {
    struct Plan: Sendable {
        let status: Int
        let headers: [String: String]
        let chunks: [Data]
        let probe: StreamingResponseProbe
    }

    typealias Handler = @Sendable (URLRequest) throws -> Plan

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func register(_ handler: @escaping Handler, for token: String) {
            lock.withLock { handlers[token] = handler }
        }

        func handler(for token: String?) -> Handler? {
            guard let token else { return nil }
            return lock.withLock { handlers[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { handlers[token] = nil }
        }
    }

    static let sessionHeader = "X-Mariner-Streaming-Stub"
    private static let registry = Registry()
    private var plan: Plan?

    static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.sessionHeader),
              let handler = Self.registry.handler(for: token)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            var cleaned = request
            cleaned.setValue(nil, forHTTPHeaderField: Self.sessionHeader)
            let plan = try handler(cleaned)
            self.plan = plan
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: plan.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: plan.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in plan.chunks {
                plan.probe.recordDelivered(chunk.count)
                client?.urlProtocol(self, didLoad: chunk)
            }
            plan.probe.started.fire()
            // Intentionally never call urlProtocolDidFinishLoading: the client
            // must cancel the open stream when the delivered bytes cross its
            // ceiling, and the test observes stopLoading instead of completion.
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        plan?.probe.stopped.fire()
    }
}

final class StreamingStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping StreamingResponseProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingResponseProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = [StreamingResponseProtocol.sessionHeader: token]
        session = URLSession(configuration: configuration)
        StreamingResponseProtocol.register(handler, for: token)
    }

    func invalidate() {
        StreamingResponseProtocol.unregister(token)
    }

    deinit {
        StreamingResponseProtocol.unregister(token)
    }
}

@Suite("Bounded ordinary response transport", .timeLimit(.minutes(2)))
struct BoundedResponseTransportTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(
        _ stub: StubSession,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: "secret",
            deviceToken: "device",
            session: stub.session,
            retryPolicy: retryPolicy
        )
    }

    private func client(
        _ stub: StreamingStubSession,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: "secret",
            deviceToken: "device",
            session: stub.session,
            retryPolicy: retryPolicy
        )
    }

    private func request(_ client: MarinerClient) throws -> URLRequest {
        try client.makeRequest(path: "/api/v1/bounded")
    }

    @Test("response limit policy keeps each ceiling explicit")
    func policyCeilings() {
        #expect(MarinerResponseLimitPolicy.ordinaryBytes == 16 * 1024 * 1024)
        #expect(MarinerResponseLimitPolicy.legacyDetailBytes == 128 * 1024 * 1024)
        #expect(MarinerResponseLimitPolicy.errorBodyBytes == 64 * 1024)
        #expect(MarinerClient.maxArtworkBytes == 10 * 1024 * 1024)
        #expect(MarinerClient.maxSpriteBytes == 32 * 1024 * 1024)
    }

    @Test("accepts an ordinary response exactly at the ceiling and rejects one byte over")
    func ordinaryBoundaryAndOverLimit() async throws {
        let limit = MarinerResponseLimitPolicy.ordinaryBytes
        let boundary = Data(repeating: 0x5A, count: limit)
        let boundaryStub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: boundary,
                chunkSize: 1024 * 1024
            )
        }
        defer { boundaryStub.invalidate() }
        let boundaryData = try await client(boundaryStub).fetchData(path: "/api/v1/bounded")
        #expect(boundaryData.count == limit)
        #expect(boundaryData.first == 0x5A && boundaryData.last == 0x5A)

        let over = boundary + Data([0x5A])
        let overStub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: over,
                chunkSize: 1024 * 1024
            )
        }
        defer { overStub.invalidate() }
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client(overStub).fetchData(path: "/api/v1/bounded")
        }
    }

    @Test("rejects chunked oversize without Content-Length and never retries deterministic size failures")
    func chunkedMissingLengthOversize() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: Data(repeating: 0x20, count: 4096),
                chunkSize: 512
            )
        }
        defer { stub.invalidate() }
        let client = client(
            stub,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        do {
            _ = try await client.perform(try request(client), maxBytes: 1024)
            Issue.record("expected oversized response failure")
        } catch let error as MarinerError {
            #expect(error == .invalidResponse)
            #expect(error.errorDescription == AppLanguage.strings.errors.invalidResponse)
        }
        #expect(log.requests.count == 1)
    }

    @Test("rejects an oversized stream whose declared Content-Length lies small")
    func lyingSmallContentLength() async throws {
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": "16",
                ],
                body: Data(repeating: 0x20, count: 4096),
                chunkSize: 512
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.perform(try request(client), maxBytes: 1024)
        }
    }

    @Test("a malformed Content-Length does not bypass delivered-byte accounting")
    func malformedContentLength() async throws {
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": "not-a-number",
                ],
                body: Data(repeating: 0x20, count: 4096),
                chunkSize: 512
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.perform(try request(client), maxBytes: 1024)
        }
    }

    @Test("accepts a representative large chunked body without truncation")
    func validLargeChunkedBody() async throws {
        let body = Data(repeating: 0x41, count: 4 * 1024 * 1024)
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: body,
                chunkSize: 64 * 1024
            )
        }
        defer { stub.invalidate() }
        let data = try await client(stub).fetchData(path: "/api/v1/bounded")
        #expect(data == body)
    }

    @Test("full-tree library endpoints use the targeted legacy ceiling while ordinary paths stay at 16 MiB")
    func legacyDetailTargeting() async throws {
        let padding = Data(repeating: 0x20, count: MarinerResponseLimitPolicy.ordinaryBytes + 1)
        let homeJSON = Data(#"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}"#.utf8)
        let browseJSON = Data(#"{"items":[],"total":0,"offset":0,"limit":0,"next_cursor":null}"#.utf8)
        let searchJSON = Data(#"{"items":[],"people":[],"total":0,"offset":0,"limit":0}"#.utf8)
        let stub = StubSession { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/home"):
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: homeJSON + padding)
            case ("POST", "/api/v1/browse"):
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: browseJSON + padding)
            case ("GET", "/api/v1/search"):
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: searchJSON + padding)
            case ("GET", "/api/v1/smart-playlists/p1/items"):
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: browseJSON + padding)
            default:
                return .init(status: 200, headers: ["Content-Type": "application/json"], body: padding)
            }
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let home = try await client.home()
        #expect(home.libraries.isEmpty)
        let browse = try await client.browse(BrowseRequest(scope: .all))
        #expect(browse.items.isEmpty)
        let search = try await client.search(query: "x")
        #expect(search.items.isEmpty)
        let playlist = try await client.smartPlaylistItems(id: "p1")
        #expect(playlist.items.isEmpty)
        let preview = try await client.smartPlaylistPreview(rules: nil, sorts: [])
        #expect(preview == 0)
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.fetchData(path: "/api/v1/ordinary-oversize")
        }
    }

    @Test("legacy full-tree endpoints reject bodies declared over the 128 MiB ceiling")
    func legacyDetailOverLimit() async {
        let declared = String(MarinerResponseLimitPolicy.legacyDetailBytes + 1)
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": declared,
                ],
                body: Data("{}".utf8)
            )
        }
        defer { stub.invalidate() }
        let client = client(
            stub,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.home()
        }
        #expect(log.requests.count == 1)
    }

    @Test("session 401 and oversized login 401 stay distinct and bounded")
    func unauthorizedContextsWithOversizedBodies() async throws {
        let oversized = Data(repeating: 0x20, count: 70 * 1024)
        let sessionStub = StubSession { _ in
            .init(status: 401, headers: ["Content-Type": "application/json"], body: Data(#"{"code":"unauthorized","message":"authentication required"}"#.utf8) + oversized)
        }
        defer { sessionStub.invalidate() }
        await #expect(throws: MarinerError.unauthorized) {
            _ = try await client(sessionStub).me()
        }

        let secret = "raw server diagnostic that must not reach the UI"
        let loginBody = Data(#"{"code":"unauthorized","message":"\#(secret)"}"#.utf8) + oversized
        let loginStub = StubSession { _ in
            .init(status: 401, headers: ["Content-Type": "application/json"], body: loginBody)
        }
        defer { loginStub.invalidate() }
        let loginClient = client(loginStub)
        do {
            _ = try await loginClient.login(username: "nour", password: "wrong")
            Issue.record("expected login credentials failure")
        } catch let error as MarinerError {
            #expect(error == .server(
                status: 401,
                code: nil,
                message: AppLanguage.strings.errors.invalidCredentialsFallback
            ))
            #expect(error.errorDescription == AppLanguage.strings.errors.invalidCredentialsFallback)
            #expect(error.errorDescription?.contains(secret) == false)
        }
    }

    @Test("429 and bounded oversized error bodies keep status semantics and retry rules")
    func errorBodiesAndRetrySemantics() async throws {
        let oversized = Data(repeating: 0x20, count: 70 * 1024)

        let rateStub = StubSession { _ in
            .init(
                status: 429,
                headers: ["Content-Type": "application/json", "Retry-After": "42"],
                body: oversized
            )
        }
        defer { rateStub.invalidate() }
        do {
            _ = try await client(rateStub).me()
            Issue.record("expected rate limit")
        } catch let error as MarinerError {
            #expect(error == .rateLimited(retryAfterSeconds: 42))
        }

        let log = RequestLog()
        let retryStub = StubSession { request in
            log.append(request)
            return log.requests.count == 1
                ? .init(status: 503, headers: ["Content-Type": "application/json"], body: oversized)
                : .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ok".utf8))
        }
        defer { retryStub.invalidate() }
        let retryClient = client(
            retryStub,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        let data = try await retryClient.fetchData(path: "/api/v1/bounded")
        #expect(data == Data("ok".utf8))
        #expect(log.requests.count == 2)

        let mutationLog = RequestLog()
        let mutationStub = StubSession { request in
            mutationLog.append(request)
            return .init(status: 503, headers: ["Content-Type": "application/json"], body: oversized)
        }
        defer { mutationStub.invalidate() }
        let mutationClient = client(
            mutationStub,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.server(
            status: 503,
            code: nil,
            message: AppLanguage.strings.requestFailed(status: 503)
        )) {
            try await mutationClient.logout()
        }
        #expect(mutationLog.requests.count == 1)
    }

    @Test("a 5xx response is retried only within the GET attempt budget with a localized fallback")
    func finalOversizedServerError() async throws {
        let log = RequestLog()
        let oversized = Data(repeating: 0x20, count: 70 * 1024)
        let stub = StubSession { request in
            log.append(request)
            return .init(status: 500, headers: ["Content-Type": "application/json"], body: oversized)
        }
        defer { stub.invalidate() }
        let client = client(
            stub,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        do {
            _ = try await client.me()
            Issue.record("expected server failure")
        } catch let error as MarinerError {
            #expect(error == .server(
                status: 500,
                code: nil,
                message: AppLanguage.strings.requestFailed(status: 500)
            ))
            #expect(error.errorDescription == AppLanguage.strings.requestFailed(status: 500))
        }
        #expect(log.requests.count == 2)
    }

    @Test("oversized success is cancelled while the chunked stream is still open without a length")
    func earlyStopMissingLength() async throws {
        let probe = StreamingResponseProbe()
        let stub = StreamingStubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [
                    Data(repeating: 0x20, count: 512),
                    Data(repeating: 0x20, count: 512),
                    Data(repeating: 0x20, count: 1),
                ],
                probe: probe
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let task = Task {
            try await client.perform(try request(client), maxBytes: 1024)
        }
        let stopped = await probe.stopped.wait()
        if stopped {
            do {
                _ = try await task.value
                Issue.record("expected oversized response failure")
            } catch let error as MarinerError {
                #expect(error == .invalidResponse)
            } catch {
                Issue.record("unexpected error \(error)")
            }
        } else {
            task.cancel()
            _ = try? await task.value
            Issue.record("oversized stream was not cancelled before completion")
        }
        #expect(stopped)
        #expect(probe.deliveredBytes == 1025)
    }

    @Test("oversized success is cancelled early even when Content-Length lies small")
    func earlyStopLyingLength() async throws {
        let probe = StreamingResponseProbe()
        let stub = StreamingStubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/json", "Content-Length": "16"],
                chunks: [
                    Data(repeating: 0x20, count: 512),
                    Data(repeating: 0x20, count: 512),
                    Data(repeating: 0x20, count: 1),
                ],
                probe: probe
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let task = Task {
            try await client.perform(try request(client), maxBytes: 1024)
        }
        let stopped = await probe.stopped.wait()
        if stopped {
            do {
                _ = try await task.value
                Issue.record("expected oversized response failure")
            } catch let error as MarinerError {
                #expect(error == .invalidResponse)
            } catch {
                Issue.record("unexpected error \(error)")
            }
        } else {
            task.cancel()
            _ = try? await task.value
            Issue.record("oversized stream was not cancelled before completion")
        }
        #expect(stopped)
    }

    @Test("cancelling an ordinary stream throws CancellationError without retry")
    func midStreamCancellation() async throws {
        let probe = StreamingResponseProbe()
        let log = RequestLog()
        let stub = StreamingStubSession { request in
            log.append(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [Data(repeating: 0x20, count: 128)],
                probe: probe
            )
        }
        defer { stub.invalidate() }
        let client = client(
            stub,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        let task = Task {
            try await client.perform(try request(client), maxBytes: 1024)
        }
        #expect(await probe.started.wait())
        task.cancel()
        #expect(await probe.stopped.wait())
        do {
            _ = try await task.value
            Issue.record("expected cancellation")
        } catch is CancellationError {
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(probe.deliveredBytes == 128)
        #expect(log.requests.count == 1)
    }
}
