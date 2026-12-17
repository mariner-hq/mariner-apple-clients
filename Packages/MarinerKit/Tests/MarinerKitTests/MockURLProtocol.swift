import Foundation

/// Test URLProtocol that hands every request to a per-test stub.
final class MockURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(status: Int = 200, headers: [String: String] = ["Content-Type": "application/json"], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
        }

        init(status: Int = 200, headers: [String: String] = ["Content-Type": "application/json"], json: String) {
            self.status = status
            self.headers = headers
            self.body = Data(json.utf8)
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubHandler: (@Sendable (URLRequest) throws -> Stub)?

    static func setHandler(_ handler: (@Sendable (URLRequest) throws -> Stub)?) {
        lock.withLock { stubHandler = handler }
    }

    private static func currentHandler() -> (@Sendable (URLRequest) throws -> Stub)? {
        lock.withLock { stubHandler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try handler(request)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "http://localhost")!,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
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

func makeStubURLSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    return URLSession(configuration: configuration)
}
