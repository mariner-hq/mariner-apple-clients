import Foundation

/// Test URLProtocol that hands every request to the handler registered for
/// the session that issued it. Handlers are keyed by a per-session header, so
/// independent tests and suites can run in parallel without overwriting a
/// process-global handler.
final class MockURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
        let chunkSize: Int?
        var beforeDelivery: (@Sendable () async -> Void)?
        var onStop: (@Sendable () -> Void)?

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data = Data(),
            chunkSize: Int? = nil
        ) {
            self.status = status
            self.headers = headers
            self.body = body
            self.chunkSize = chunkSize
        }

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String
        ) {
            self.status = status
            self.headers = headers
            self.body = Data(json.utf8)
            chunkSize = nil
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub

    static let sessionHeader = "X-Mariner-Test-Stub"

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
    // URLProtocol callbacks belong on the original loading thread. The
    // background task only schedules work on its run loop.
    private final class PendingResponse: @unchecked Sendable {
        let runLoop = RunLoop.current
        weak var owner: MockURLProtocol?

        init(_ owner: MockURLProtocol) {
            self.owner = owner
        }

        func schedule(_ stub: Stub) {
            runLoop.perform {
                guard let owner = self.owner, owner.delivery?.isCancelled == false else { return }
                owner.deliver(stub)
            }
        }
    }

    private var delivery: Task<Void, Never>?
    private var stopHandler: (@Sendable () -> Void)?

    fileprivate static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }

    private static func currentHandler(for request: URLRequest) -> Handler? {
        registry.handler(for: request.value(forHTTPHeaderField: sessionHeader))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.currentHandler(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            var handlerRequest = request
            handlerRequest.setValue(nil, forHTTPHeaderField: Self.sessionHeader)
            let stub = try handler(handlerRequest)
            stopHandler = stub.onStop
            if let beforeDelivery = stub.beforeDelivery {
                let pending = PendingResponse(self)
                delivery = Task {
                    await beforeDelivery()
                    guard !Task.isCancelled else { return }
                    pending.schedule(stub)
                }
            } else {
                deliver(stub)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func deliver(_ stub: Stub) {
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://localhost")!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let chunkSize = stub.chunkSize, chunkSize > 0 {
            var offset = 0
            while offset < stub.body.count {
                let end = min(offset + chunkSize, stub.body.count)
                client?.urlProtocol(self, didLoad: stub.body.subdata(in: offset..<end))
                offset = end
            }
        } else {
            client?.urlProtocol(self, didLoad: stub.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        let handler = stopHandler
        stopHandler = nil
        handler?()
        delivery?.cancel()
    }
}

/// An isolated stub session: one `StubSession` owns one handler registration
/// and the `URLSession` whose requests route to it. Call `invalidate()` when
/// the test finishes, or let the instance deinit and unregister itself.
final class StubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    private static let defaultHandler: MockURLProtocol.Handler = { _ in
        .init(status: 500, json: #"{"code":"unexpected_request","message":"no stub handler installed"}"#)
    }

    init(handler: @escaping MockURLProtocol.Handler = StubSession.defaultHandler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = [MockURLProtocol.sessionHeader: token]
        session = URLSession(configuration: configuration)
        MockURLProtocol.register(handler, for: token)
    }

    /// Replaces the handler for this session only, for multi-phase tests that
    /// change the server's response without resetting shared state.
    func setHandler(_ handler: @escaping MockURLProtocol.Handler) {
        MockURLProtocol.register(handler, for: token)
    }

    /// Unregisters this session's handler. The session itself is left to
    /// deallocate: fire-and-forget tasks such as `SessionStore.signOut` can
    /// still call into it after a test returns, and invalidating a session
    /// underneath such a task raises an Objective-C exception.
    func invalidate() {
        MockURLProtocol.unregister(token)
    }

    deinit {
        MockURLProtocol.unregister(token)
    }
}

/// Thread-safe box for inspecting the last request inside a stub handler.
final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: URLRequest?

    var request: URLRequest? {
        lock.withLock { storage }
    }

    func set(_ request: URLRequest) {
        lock.withLock { storage = request }
    }
}

/// Thread-safe recorder for tests that issue more than one request.
final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }
}

/// Reads the body of a URLRequest whether URLSession delivered it as
/// `httpBody` or a stream.
func requestBodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufferSize = 4096
    var buffer = [UInt8](repeating: 0, count: bufferSize)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: bufferSize)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}
