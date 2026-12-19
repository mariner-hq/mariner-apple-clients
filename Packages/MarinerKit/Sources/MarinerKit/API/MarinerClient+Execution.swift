import Foundation

extension MarinerClient {
    static let maxErrorBodyBytes = 64 * 1024

    func send<T: Decodable>(
        _ request: URLRequest,
        as type: T.Type,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let (data, response) = try await perform(request, unauthorizedContext: unauthorizedContext)
        let value = try Self.decode(type, from: data)
        return (value, response)
    }

    func perform(
        _ request: URLRequest,
        maxBytes: Int? = nil,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                if let maxBytes {
                    (data, response) = try await boundedResponse(for: request, maxBytes: maxBytes)
                } else {
                    (data, response) = try await session.data(
                        for: request, delegate: MarinerRedirectPolicy(scope: scope)
                    )
                }
            } catch {
                try Task.checkCancellation()
                if let urlError = error as? URLError, RetryPolicy.isTransient(urlError),
                   retryPolicy.allowsRetry(of: request, attempt: attempt) {
                    try await waitBeforeRetry(attempt: attempt)
                    attempt += 1
                    continue
                }
                throw Self.transportError(error)
            }

            guard let http = response as? HTTPURLResponse else {
                throw MarinerError.invalidResponse
            }
            if (200..<300).contains(http.statusCode) {
                return (data, http)
            }
            try Task.checkCancellation()
            if retryPolicy.allowsRetry(of: request, attempt: attempt),
               RetryPolicy.isTransient(status: http.statusCode) {
                try await waitBeforeRetry(attempt: attempt)
                attempt += 1
                continue
            }
            throw Self.mapError(
                data: data,
                response: http,
                unauthorizedContext: unauthorizedContext
            )
        }
    }

    private func boundedResponse(
        for request: URLRequest,
        maxBytes: Int
    ) async throws -> (data: Data, response: URLResponse) {
        let result = try await boundedTransport.fetch(request, maxBytes: maxBytes)
        if result.exceeded {
            if let http = result.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                return (Data(), result.response)
            }
            throw MarinerError.invalidResponse
        }
        return (result.data, result.response)
    }

    func waitBeforeRetry(attempt: Int) async throws {
        try Task.checkCancellation()
        let delay = retryPolicy.delay(after: attempt)
        if delay > .zero { try await Task.sleep(for: delay) }
    }
}

struct MarinerBoundedTransferResult: Sendable {
    let data: Data
    let response: URLResponse
    let exceeded: Bool
}

/// A dedicated streaming session for bounded image bytes. Keeping per-task
/// handlers on a session delegate lets URLSession deliver network-sized chunks
/// instead of iterating every byte in Swift, while the same redirect policy and
/// cache/cookie hardening still apply.
final class MarinerBoundedTransport: @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let delegate: MarinerBoundedSessionDelegate
    private let lock = NSLock()
    private var session: URLSession?

    init(configuration: URLSessionConfiguration, scope: ServerScope?) {
        let copy = configuration.copy() as? URLSessionConfiguration ?? configuration
        copy.urlCredentialStorage = nil
        copy.httpCookieStorage = nil
        copy.httpShouldSetCookies = false
        copy.httpCookieAcceptPolicy = .never
        copy.urlCache = nil
        copy.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.configuration = copy
        delegate = MarinerBoundedSessionDelegate(scope: scope)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func fetch(_ request: URLRequest, maxBytes: Int) async throws -> MarinerBoundedTransferResult {
        let session = urlSession()
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Cancellation can finish a suspended URLSession task before
                // resume(). Publish only a fully initialized handler.
                let handler = MarinerBoundedTaskHandler(
                    maxSuccessBytes: maxBytes,
                    maxErrorBytes: min(maxBytes, MarinerClient.maxErrorBodyBytes),
                    continuation: continuation
                )
                delegate.register(handler, for: task.taskIdentifier)
                guard !Task.isCancelled else {
                    delegate.unregister(task.taskIdentifier)
                    handler.didComplete(error: CancellationError())
                    return
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func urlSession() -> URLSession {
        lock.withLock {
            if let session { return session }
            let created = URLSession(
                configuration: configuration,
                delegate: delegate,
                delegateQueue: nil
            )
            session = created
            return created
        }
    }
}

private final class MarinerBoundedSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let redirectPolicy: MarinerRedirectPolicy
    private let lock = NSLock()
    private var handlers: [Int: MarinerBoundedTaskHandler] = [:]

    init(scope: ServerScope?) {
        redirectPolicy = MarinerRedirectPolicy(scope: scope)
        super.init()
    }

    func register(_ handler: MarinerBoundedTaskHandler, for identifier: Int) {
        lock.withLock { handlers[identifier] = handler }
    }

    func unregister(_ identifier: Int) {
        _ = lock.withLock { handlers.removeValue(forKey: identifier) }
    }

    private func handler(for task: URLSessionTask) -> MarinerBoundedTaskHandler? {
        lock.withLock { handlers[task.taskIdentifier] }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        redirectPolicy.redirect(request, from: response.url, original: task.originalRequest)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let handler = handler(for: dataTask) else {
            completionHandler(.cancel)
            return
        }
        handler.didReceive(response: response, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        handler(for: dataTask)?.didReceive(data: data, task: dataTask)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let handler = lock.withLock { handlers.removeValue(forKey: task.taskIdentifier) }
        handler?.didComplete(error: error)
    }
}

private final class MarinerBoundedTaskHandler: @unchecked Sendable {
    private let maxSuccessBytes: Int
    private let maxErrorBytes: Int
    private let lock = NSLock()
    private var limit: Int
    private var response: URLResponse?
    private var data = Data()
    private var exceeded = false
    private var continuation: CheckedContinuation<MarinerBoundedTransferResult, Error>?

    init(
        maxSuccessBytes: Int,
        maxErrorBytes: Int,
        continuation: CheckedContinuation<MarinerBoundedTransferResult, Error>
    ) {
        self.maxSuccessBytes = maxSuccessBytes
        self.maxErrorBytes = maxErrorBytes
        limit = maxSuccessBytes
        self.continuation = continuation
    }

    func didReceive(
        response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let cancel: Bool = lock.withLock {
            self.response = response
            if let http = response as? HTTPURLResponse {
                let success = (200..<300).contains(http.statusCode)
                limit = success ? maxSuccessBytes : maxErrorBytes
            } else {
                limit = maxSuccessBytes
            }
            if response.expectedContentLength > Int64(limit) {
                exceeded = true
                return true
            }
            let expected = response.expectedContentLength
            if expected > 0, expected <= Int64(limit) {
                data.reserveCapacity(Int(expected))
            }
            return false
        }
        completionHandler(cancel ? .cancel : .allow)
    }

    func didReceive(data chunk: Data, task: URLSessionDataTask) {
        let cancel: Bool = lock.withLock {
            guard !exceeded, !chunk.isEmpty else { return false }
            if chunk.count > limit - data.count {
                exceeded = true
                return true
            }
            data.append(chunk)
            return false
        }
        if cancel { task.cancel() }
    }

    func didComplete(error: Error?) {
        let continuation: CheckedContinuation<MarinerBoundedTransferResult, Error>?
        let result: MarinerBoundedTransferResult?
        let exceeded: Bool
        lock.lock()
        continuation = self.continuation
        self.continuation = nil
        exceeded = self.exceeded
        result = response.map {
            MarinerBoundedTransferResult(data: data, response: $0, exceeded: exceeded)
        }
        lock.unlock()

        guard let continuation else { return }
        if exceeded, let result {
            continuation.resume(returning: result)
        } else if let error {
            continuation.resume(throwing: error)
        } else if let result {
            continuation.resume(returning: result)
        } else {
            continuation.resume(throwing: MarinerError.invalidResponse)
        }
    }
}
