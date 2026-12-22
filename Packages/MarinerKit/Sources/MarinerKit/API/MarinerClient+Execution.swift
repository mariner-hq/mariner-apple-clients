import Foundation

extension MarinerClient {
    func send<T: Decodable>(
        _ request: URLRequest,
        as type: T.Type,
        maxBytes: Int = MarinerResponseLimitPolicy.ordinaryBytes,
        spillThreshold: Int? = nil,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let performed = try await performDetailed(
            request,
            maxBytes: maxBytes,
            spillThreshold: spillThreshold,
            unauthorizedContext: unauthorizedContext
        )
        let value: T
        if performed.spilledToDisk {
            value = try await decodeSpilledResult(type, from: performed.data)
        } else {
            value = try Self.decode(type, from: performed.data)
            try Task.checkCancellation()
        }
        return (value, performed.response)
    }

    func perform(
        _ request: URLRequest,
        maxBytes: Int = MarinerResponseLimitPolicy.ordinaryBytes,
        spillThreshold: Int? = nil,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let performed = try await performDetailed(
            request,
            maxBytes: maxBytes,
            spillThreshold: spillThreshold,
            unauthorizedContext: unauthorizedContext
        )
        return (performed.data, performed.response)
    }

    private func performDetailed(
        _ request: URLRequest,
        maxBytes: Int,
        spillThreshold: Int?,
        unauthorizedContext: UnauthorizedContext
    ) async throws -> MarinerPerformedResponse {
        guard maxBytes > 0 else { throw MarinerError.invalidResponse }
        if let spillThreshold {
            guard spillThreshold > 0, spillThreshold <= maxBytes else {
                throw MarinerError.invalidResponse
            }
        }
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            let spilledToDisk: Bool
            do {
                (data, response, spilledToDisk) = try await boundedResponse(
                    for: request,
                    maxBytes: maxBytes,
                    spillThreshold: spillThreshold
                )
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
                return MarinerPerformedResponse(
                    data: data,
                    response: http,
                    spilledToDisk: spilledToDisk
                )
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
        maxBytes: Int,
        spillThreshold: Int?
    ) async throws -> (data: Data, response: URLResponse, spilledToDisk: Bool) {
        let result = try await boundedTransport.fetch(
            request,
            maxBytes: maxBytes,
            spillThreshold: spillThreshold
        )
        if result.rejected {
            if let http = result.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                return (Data(), result.response, false)
            }
            throw MarinerError.invalidResponse
        }
        return (result.data, result.response, result.spilledToDisk)
    }

    private func decodeSpilledResult<T: Decodable>(
        _ type: T.Type,
        from data: Data
    ) async throws -> T {
        try Task.checkCancellation()
        let gate = legacyDecodeGate
        try await gate.acquire()
        let value: T
        do {
            try Task.checkCancellation()
            value = try Self.decode(type, from: data)
        } catch {
            await gate.release()
            throw error
        }
        await gate.release()
        try Task.checkCancellation()
        return value
    }

    func waitBeforeRetry(attempt: Int) async throws {
        try Task.checkCancellation()
        let delay = retryPolicy.delay(after: attempt)
        if delay > .zero { try await Task.sleep(for: delay) }
    }
}

struct MarinerPerformedResponse: Sendable {
    let data: Data
    let response: HTTPURLResponse
    let spilledToDisk: Bool
}

struct MarinerBoundedTransferResult: Sendable {
    let data: Data
    let response: URLResponse
    let rejected: Bool
    let spilledToDisk: Bool
}

/// A dedicated streaming session for bounded response bytes. Keeping per-task
/// handlers on a session delegate lets URLSession deliver network-sized chunks,
/// counts delivered bytes before accumulation or writes, and cancels oversized
/// transfers early. Successful legacy listings above the spill threshold move
/// to a private protected temporary file and map for full-fidelity decoding.
/// The same redirect policy and cache/cookie hardening still apply.
final class MarinerBoundedTransport: @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let delegate: MarinerBoundedSessionDelegate
    private let temporaryDirectory: URL
    private let lock = NSLock()
    private var session: URLSession?

    init(
        configuration: URLSessionConfiguration,
        scope: ServerScope?,
        temporaryDirectory: URL = MarinerResponseSpool.defaultDirectory
    ) {
        let copy = configuration.copy() as? URLSessionConfiguration ?? configuration
        copy.urlCredentialStorage = nil
        copy.httpCookieStorage = nil
        copy.httpShouldSetCookies = false
        copy.httpCookieAcceptPolicy = .never
        copy.urlCache = nil
        copy.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.configuration = copy
        self.temporaryDirectory = temporaryDirectory
        delegate = MarinerBoundedSessionDelegate(scope: scope)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func fetch(
        _ request: URLRequest,
        maxBytes: Int,
        spillThreshold: Int? = nil
    ) async throws -> MarinerBoundedTransferResult {
        let session = urlSession()
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Cancellation can finish a suspended URLSession task before
                // resume(). Publish only a fully initialized handler.
                let handler = MarinerBoundedTaskHandler(
                    maxSuccessBytes: maxBytes,
                    maxErrorBytes: min(maxBytes, MarinerResponseLimitPolicy.errorBodyBytes),
                    spillThreshold: spillThreshold,
                    temporaryDirectory: temporaryDirectory,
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
    private let spillThreshold: Int?
    private let temporaryDirectory: URL
    private let lock = NSLock()
    private var limit: Int
    private var response: URLResponse?
    private var data = Data()
    private var spool: MarinerResponseSpool?
    private var receivedBytes = 0
    private var canSpill = false
    private var rejected = false
    private var continuation: CheckedContinuation<MarinerBoundedTransferResult, Error>?

    init(
        maxSuccessBytes: Int,
        maxErrorBytes: Int,
        spillThreshold: Int?,
        temporaryDirectory: URL,
        continuation: CheckedContinuation<MarinerBoundedTransferResult, Error>
    ) {
        self.maxSuccessBytes = maxSuccessBytes
        self.maxErrorBytes = maxErrorBytes
        self.spillThreshold = spillThreshold
        self.temporaryDirectory = temporaryDirectory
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
                canSpill = success && spillThreshold != nil
            } else {
                limit = maxSuccessBytes
                canSpill = false
            }
            let expected = response.expectedContentLength
            if expected > Int64(limit) {
                rejected = true
                return true
            }
            if canSpill, let spillThreshold, expected > 0,
               expected > Int64(spillThreshold), expected <= Int64(limit) {
                do {
                    spool = try MarinerResponseSpool(directory: temporaryDirectory)
                } catch {
                    rejected = true
                    return true
                }
            }
            if expected > 0, expected <= Int64(limit), spool == nil {
                data.reserveCapacity(Int(expected))
            }
            return false
        }
        completionHandler(cancel ? .cancel : .allow)
    }

    func didReceive(data chunk: Data, task: URLSessionDataTask) {
        let cancel: Bool = lock.withLock {
            guard !rejected, !chunk.isEmpty else { return false }
            guard chunk.count <= limit - receivedBytes else {
                rejected = true
                // Release partial bytes immediately; callers never decode or
                // surface a body that crossed the ceiling.
                data.removeAll(keepingCapacity: false)
                spool?.discard()
                spool = nil
                return true
            }
            if let spool {
                do {
                    try spool.write(chunk)
                } catch {
                    rejected = true
                    spool.discard()
                    self.spool = nil
                    data.removeAll(keepingCapacity: false)
                    return true
                }
            } else if canSpill, let spillThreshold,
                      receivedBytes + chunk.count > spillThreshold {
                do {
                    let created = try MarinerResponseSpool(
                        directory: temporaryDirectory,
                        initialData: data
                    )
                    data.removeAll(keepingCapacity: false)
                    try created.write(chunk)
                    spool = created
                } catch {
                    rejected = true
                    data.removeAll(keepingCapacity: false)
                    spool?.discard()
                    spool = nil
                    return true
                }
            } else {
                data.append(chunk)
            }
            receivedBytes += chunk.count
            return false
        }
        if cancel { task.cancel() }
    }

    func didComplete(error: Error?) {
        let continuation: CheckedContinuation<MarinerBoundedTransferResult, Error>?
        let outcome: Result<MarinerBoundedTransferResult, Error>
        lock.lock()
        continuation = self.continuation
        self.continuation = nil
        if rejected, let response {
            let activeSpool = spool
            spool = nil
            activeSpool?.discard()
            outcome = .success(
                MarinerBoundedTransferResult(
                    data: Data(),
                    response: response,
                    rejected: true,
                    spilledToDisk: false
                )
            )
        } else if let error {
            let activeSpool = spool
            spool = nil
            activeSpool?.discard()
            outcome = .failure(error)
        } else if let response {
            if let activeSpool = spool {
                spool = nil
                do {
                    let mapped = try activeSpool.finishMapping(expectedBytes: receivedBytes)
                    outcome = .success(
                        MarinerBoundedTransferResult(
                            data: mapped,
                            response: response,
                            rejected: false,
                            spilledToDisk: true
                        )
                    )
                } catch {
                    outcome = .success(
                        MarinerBoundedTransferResult(
                            data: Data(),
                            response: response,
                            rejected: true,
                            spilledToDisk: false
                        )
                    )
                }
            } else {
                outcome = .success(
                    MarinerBoundedTransferResult(
                        data: data,
                        response: response,
                        rejected: false,
                        spilledToDisk: false
                    )
                )
            }
        } else {
            let activeSpool = spool
            spool = nil
            activeSpool?.discard()
            outcome = .failure(MarinerError.invalidResponse)
        }
        lock.unlock()

        guard let continuation else { return }
        switch outcome {
        case let .success(result):
            continuation.resume(returning: result)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }
}
