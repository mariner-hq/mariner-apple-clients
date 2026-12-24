import Foundation

/// One-shot async gate for transfer tests. It never buffers values; waiters
/// resume in order once the gate opens.
final class DownloadTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        let resuming: [CheckedContinuation<Void, Never>]
        resuming = lock.withLock {
            opened = true
            let current = waiters
            waiters.removeAll()
            return current
        }
        for continuation in resuming {
            continuation.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow: Bool = lock.withLock {
                if opened { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }
}

/// Streaming URLProtocol used by download transfer tests. It delivers a
/// response and controllable chunks on the loading run loop, can pause or
/// stall mid-body, and records stop/cancellation callbacks so tests prove the
/// underlying URLSession task was cancelled.
final class DownloadTestURLProtocol: URLProtocol {
    struct Plan: Sendable {
        var status: Int = 200
        var headers: [String: String]? = nil
        var body = Data()
        var chunkSize: Int? = nil
        var chunkDelay: Duration = .zero
        var startDelay: Duration = .zero
        var beforeResponse: DownloadTestGate? = nil
        var gateBeforeChunk: Int? = nil
        var gate: DownloadTestGate? = nil
        var chunkGates: [Int: DownloadTestGate] = [:]
        var stallAfterChunks: Int? = nil
        var error: Error? = nil
        var onStop: (@Sendable () -> Void)? = nil
        var onResponseDelivered: (@Sendable () -> Void)? = nil

        init(
            status: Int = 200,
            headers: [String: String]? = nil,
            body: Data = Data(),
            chunkSize: Int? = nil,
            chunkDelay: Duration = .zero,
            startDelay: Duration = .zero,
            beforeResponse: DownloadTestGate? = nil,
            gateBeforeChunk: Int? = nil,
            gate: DownloadTestGate? = nil,
            chunkGates: [Int: DownloadTestGate] = [:],
            stallAfterChunks: Int? = nil,
            error: Error? = nil,
            onStop: (@Sendable () -> Void)? = nil,
            onResponseDelivered: (@Sendable () -> Void)? = nil
        ) {
            self.status = status
            self.headers = headers
            self.body = body
            self.chunkSize = chunkSize
            self.chunkDelay = chunkDelay
            self.startDelay = startDelay
            self.beforeResponse = beforeResponse
            self.gateBeforeChunk = gateBeforeChunk
            self.gate = gate
            self.chunkGates = chunkGates
            self.stallAfterChunks = stallAfterChunks
            self.error = error
            self.onStop = onStop
            self.onResponseDelivered = onResponseDelivered
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Plan

    static let sessionHeader = "X-Mariner-Download-Test"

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

    private static let registry = Registry()

    // URLProtocol callbacks belong on the original loading run loop. The
    // background driver only hands Sendable delivery actions to this
    // run-loop-confined wrapper, which owns the non-Sendable protocol object.
    fileprivate final class PendingStep: @unchecked Sendable {
        enum Action: Sendable {
            case response(DownloadTestURLProtocol.Plan, bodyCount: Int)
            case chunk(Data)
            case complete
        }

        let runLoop = RunLoop.current
        let owner: DownloadTestURLProtocol

        init(_ owner: DownloadTestURLProtocol) {
            self.owner = owner
        }

        func schedule(_ action: Action, ownerID: ObjectIdentifier) {
            runLoop.perform { [self] in
                let owner = self.owner
                guard ObjectIdentifier(owner) == ownerID else { return }
                switch action {
                case .response(let plan, let bodyCount):
                    owner.deliverResponse(plan, bodyCount: bodyCount)
                case .chunk(let chunk):
                    owner.deliverChunk(chunk)
                case .complete:
                    owner.completeDelivery()
                }
            }
        }
    }

    private let lock = NSLock()
    private var delivery: Task<Void, Never>?
    private var stopped = false
    private var finished = false
    private var plan: Plan?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    override func startLoading() {
        guard let handler = Self.registry.handler(
            for: request.value(forHTTPHeaderField: Self.sessionHeader)
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let resolved: Plan
        do {
            resolved = try handler(request)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let error = resolved.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let pending = PendingStep(self)
        plan = resolved
        let body = resolved.body
        let chunks: [Data]
        if let chunkSize = resolved.chunkSize, chunkSize > 0 {
            var built: [Data] = []
            var offset = 0
            while offset < body.count {
                let end = min(offset + chunkSize, body.count)
                built.append(body.subdata(in: offset..<end))
                offset = end
            }
            chunks = built
        } else {
            chunks = body.isEmpty ? [] : [body]
        }
        let driver = DeliveryDriver(
            ownerID: ObjectIdentifier(self),
            pending: pending,
            plan: resolved,
            chunks: chunks,
            bodyCount: body.count
        )
        delivery = Task { await driver.run() }
    }

    fileprivate func deliverResponse(_ resolved: Plan, bodyCount: Int) {
        guard !isStopped else { return }
        let headers = resolved.headers ?? [
            "Content-Type": "video/mp4",
            "Content-Length": String(bodyCount)
        ]
        guard let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://localhost")!,
            statusCode: resolved.status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        resolved.onResponseDelivered?()
    }

    fileprivate func deliverChunk(_ chunk: Data) {
        guard !isStopped else { return }
        client?.urlProtocol(self, didLoad: chunk)
    }

    fileprivate func completeDelivery() {
        guard !isStopped else { return }
        finishLoading()
    }

    private var isStopped: Bool { withLock { stopped } }

    private func finishLoading() {
        let shouldFinish: Bool = withLock {
            guard !finished, !stopped else { return false }
            finished = true
            return true
        }
        if shouldFinish {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        let stop: (Plan?, Task<Void, Never>?) = withLock {
            guard !stopped else { return (nil, nil) }
            stopped = true
            let current = delivery
            delivery = nil
            return (plan, current)
        }
        stop.1?.cancel()
        stop.0?.onStop?()
    }
}

private struct DeliveryDriver: Sendable {
    let ownerID: ObjectIdentifier
    let pending: DownloadTestURLProtocol.PendingStep
    let plan: DownloadTestURLProtocol.Plan
    let chunks: [Data]
    let bodyCount: Int

    init(
        ownerID: ObjectIdentifier,
        pending: DownloadTestURLProtocol.PendingStep,
        plan: DownloadTestURLProtocol.Plan,
        chunks: [Data],
        bodyCount: Int
    ) {
        self.ownerID = ownerID
        self.pending = pending
        self.plan = plan
        self.chunks = chunks
        self.bodyCount = bodyCount
    }

    func run() async {
        let currentPlan = plan
        let currentChunks = chunks
        let count = bodyCount
        if let beforeResponse = currentPlan.beforeResponse {
            await beforeResponse.wait()
        }
        guard !Task.isCancelled else { return }
        if currentPlan.startDelay > .zero {
            do { try await Task.sleep(for: currentPlan.startDelay) } catch { return }
        }
        guard !Task.isCancelled else { return }
        pending.schedule(.response(currentPlan, bodyCount: count), ownerID: ownerID)
        for (index, chunk) in currentChunks.enumerated() {
            if let chunkGate = currentPlan.chunkGates[index] {
                await chunkGate.wait()
            }
            if currentPlan.gateBeforeChunk == index, let gate = currentPlan.gate {
                await gate.wait()
            }
            guard !Task.isCancelled else { return }
            if currentPlan.stallAfterChunks == index {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                return
            }
            if currentPlan.chunkDelay > .zero {
                do { try await Task.sleep(for: currentPlan.chunkDelay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            pending.schedule(.chunk(chunk), ownerID: ownerID)
        }
        if currentPlan.stallAfterChunks == currentChunks.count {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            return
        }
        guard !Task.isCancelled else { return }
        pending.schedule(.complete, ownerID: ownerID)
    }
}

final class DownloadTestSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping DownloadTestURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadTestURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = [DownloadTestURLProtocol.sessionHeader: token]
        session = URLSession(configuration: configuration)
        DownloadTestURLProtocol.register(handler, for: token)
    }

    func setHandler(_ handler: @escaping DownloadTestURLProtocol.Handler) {
        DownloadTestURLProtocol.register(handler, for: token)
    }

    func transferConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadTestURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = [DownloadTestURLProtocol.sessionHeader: token]
        return configuration
    }

    func invalidate() {
        DownloadTestURLProtocol.unregister(token)
    }

    deinit {
        DownloadTestURLProtocol.unregister(token)
    }
}

extension DownloadTestURLProtocol {
    fileprivate static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }
}
