import Foundation

/// Internal per-transfer monotonic timing used by the stall watchdog. The
/// continuous default preserves real deadlines, tolerance and cancellation;
/// tests inject a synchronized clock without affecting production behavior.
struct DownloadTransferTiming: Sendable {
    typealias Sleep = @Sendable (ContinuousClock.Instant, Duration) async throws -> Void
    let now: @Sendable () -> ContinuousClock.Instant
    let sleep: Sleep

    static let continuous = DownloadTransferTiming(
        now: { ContinuousClock.now },
        sleep: { deadline, tolerance in
            try await Task.sleep(until: deadline, tolerance: tolerance, clock: .continuous)
        }
    )

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        sleep: @escaping Sleep
    ) {
        self.now = now
        self.sleep = sleep
    }
}

/// Streams one authenticated download response directly to a caller-owned
/// staging file. Bytes are written as chunks arrive without buffering the
/// body, progress is coalesced, an inactivity watchdog cancels stalled
/// transfers while allowing slow progressing ones to continue, and every
/// failure or cancellation closes the handle and removes the partial file.
enum MarinerDownloadTransfer {
    typealias ChunkWrite = @Sendable (FileHandle, Data) throws -> Void

    static func perform(
        request: URLRequest,
        destination: URL,
        configuration: URLSessionConfiguration,
        scope: ServerScope?,
        expectedBytes: Int64?,
        policy: DownloadTransferPolicy,
        timing: DownloadTransferTiming = .continuous,
        progress: (@Sendable (Int64, Int64?) -> Void)?,
        writeChunk: @escaping ChunkWrite = { handle, data in
            try handle.write(contentsOf: data)
        }
    ) async throws -> Int64 {
        let config = configuration.copy() as? URLSessionConfiguration ?? configuration
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 24 * 60 * 60
        let delegate = MarinerDownloadTransferDelegate(
            destination: destination,
            expectedBytes: expectedBytes,
            stallTimeout: policy.stallTimeout,
            progressInterval: policy.progressInterval,
            timing: timing,
            progress: progress,
            writeChunk: writeChunk,
            scope: scope
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        delegate.attach(task: task)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }
}

private final class MarinerDownloadTransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let maxErrorBodyBytes = 64 * 1024

    private let destination: URL
    private let expectedBytes: Int64?
    private let stallTimeout: Duration
    private let progressInterval: Duration
    private let timing: DownloadTransferTiming
    private let progress: (@Sendable (Int64, Int64?) -> Void)?
    private let writeChunk: MarinerDownloadTransfer.ChunkWrite
    private let redirectPolicy: MarinerRedirectPolicy
    private let lock = NSLock()

    private var continuation: CheckedContinuation<Int64, Error>?
    private var task: URLSessionDataTask?
    private var started = false
    private var cancelledBeforeStart = false
    private var cancelledByCaller = false
    private var finished = false
    private var response: HTTPURLResponse?
    private var fileHandle: FileHandle?
    private var received: Int64 = 0
    private var headerExpected: Int64?
    private var expected: Int64?
    private var pendingFailure: Error?
    private var errorBody = Data()
    private var lastProgressAt: ContinuousClock.Instant
    private var lastEmitAt: ContinuousClock.Instant?
    private var lastEmittedBytes: Int64 = 0
    private var watchdog: Task<Void, Never>?

    init(
        destination: URL,
        expectedBytes: Int64?,
        stallTimeout: Duration,
        progressInterval: Duration,
        timing: DownloadTransferTiming,
        progress: (@Sendable (Int64, Int64?) -> Void)?,
        writeChunk: @escaping MarinerDownloadTransfer.ChunkWrite,
        scope: ServerScope?
    ) {
        self.destination = destination
        self.expectedBytes = expectedBytes
        self.stallTimeout = stallTimeout
        self.progressInterval = progressInterval
        self.timing = timing
        self.progress = progress
        self.writeChunk = writeChunk
        lastProgressAt = timing.now()
        redirectPolicy = MarinerRedirectPolicy(scope: scope)
        super.init()
    }

    func attach(task: URLSessionDataTask) {
        lock.withLock { self.task = task }
    }

    func start(continuation: CheckedContinuation<Int64, Error>) {
        var cancelNow = false
        var taskToResume: URLSessionDataTask?
        lock.lock()
        self.continuation = continuation
        if cancelledBeforeStart || finished {
            cancelNow = true
        } else {
            started = true
            lastProgressAt = timing.now()
            watchdog = Task { [weak self] in
                await self?.watchForStall()
            }
            taskToResume = task
        }
        lock.unlock()
        if cancelNow {
            complete(result: .failure(CancellationError()), removeDestination: true)
        } else {
            taskToResume?.resume()
        }
    }

    func cancel() {
        var taskToCancel: URLSessionDataTask?
        lock.lock()
        if !finished {
            if started {
                if pendingFailure == nil {
                    cancelledByCaller = true
                }
                taskToCancel = task
            } else {
                cancelledBeforeStart = true
            }
        }
        lock.unlock()
        taskToCancel?.cancel()
    }

    private func watchForStall() async {
        while !Task.isCancelled {
            let snapshot = lock.withLock { (finished: finished, progressAt: lastProgressAt) }
            if snapshot.finished { return }
            let deadline = snapshot.progressAt.advanced(by: stallTimeout)
            let now = timing.now()
            if now >= deadline {
                let stalled: Bool = lock.withLock {
                    guard !finished, pendingFailure == nil else { return false }
                    let current = lastProgressAt.advanced(by: stallTimeout)
                    guard timing.now() >= current else { return false }
                    pendingFailure = DownloadTransferError.stalled
                    return true
                }
                if stalled {
                    let taskToCancel = lock.withLock { task }
                    taskToCancel?.cancel()
                    return
                }
                continue
            }
            do {
                try await timing.sleep(deadline, .milliseconds(10))
            } catch {
                return
            }
        }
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
        guard let http = response as? HTTPURLResponse else {
            lock.withLock { pendingFailure = MarinerError.invalidResponse }
            completionHandler(.cancel)
            return
        }
        var failure: Error?
        var disposition: URLSession.ResponseDisposition = .allow
        lock.lock()
        self.response = http
        if http.statusCode == 200 {
            let mime = http.mimeType?.lowercased() ?? ""
            if mime == "text/html" || mime == "application/json" {
                failure = MarinerError.invalidResponse
            } else {
                let contentLength = http.expectedContentLength
                if contentLength == 0 {
                    failure = MarinerError.invalidResponse
                } else {
                    let headerValue: Int64? = contentLength > 0 ? contentLength : nil
                    var effective: Int64? = headerValue
                    if let expectedBytes, expectedBytes > 0 {
                        if let headerValue, headerValue != expectedBytes {
                            failure = MarinerError.invalidResponse
                        } else {
                            effective = expectedBytes
                        }
                    }
                    if failure == nil {
                        headerExpected = headerValue
                        expected = effective
                        do {
                            let manager = FileManager.default
                            try manager.createDirectory(
                                at: destination.deletingLastPathComponent(),
                                withIntermediateDirectories: true
                            )
                            if !manager.fileExists(atPath: destination.path) {
                                guard manager.createFile(atPath: destination.path, contents: nil) else {
                                    throw DownloadTransferError.localStorageFailed
                                }
                            }
                            let handle = try FileHandle(forWritingTo: destination)
                            try handle.truncate(atOffset: 0)
                            fileHandle = handle
                        } catch {
                            if error is CancellationError {
                                failure = error
                            } else {
                                failure = LocalStorageFailure.classify(error)
                                    ?? DownloadTransferError.localStorageFailed
                            }
                        }
                    }
                }
            }
        } else {
            errorBody.removeAll(keepingCapacity: true)
        }
        if let failure {
            pendingFailure = failure
            disposition = .cancel
        }
        lock.unlock()
        completionHandler(disposition)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        var emitted: (Int64, Int64?)?
        var shouldCancel = false
        lock.lock()
        if finished || pendingFailure != nil {
            lock.unlock()
            return
        }
        if let response, response.statusCode != 200 {
            let remaining = Self.maxErrorBodyBytes - errorBody.count
            if remaining > 0, !data.isEmpty {
                errorBody.append(data.prefix(remaining))
            }
            if errorBody.count >= Self.maxErrorBodyBytes {
                shouldCancel = true
            }
            lock.unlock()
            if shouldCancel { dataTask.cancel() }
            return
        }
        guard let handle = fileHandle, !data.isEmpty else {
            lock.unlock()
            return
        }
        do {
            let next = received + Int64(data.count)
            if let expected, next > expected {
                throw MarinerError.invalidResponse
            }
            try writeChunk(handle, data)
            received = next
            let now = timing.now()
            lastProgressAt = now
            let complete = expected.map { next >= $0 } ?? false
            let due = lastEmitAt.map { now - $0 >= progressInterval } ?? true
            // Report a known total only after the completed file passes validation.
            if due && !complete {
                lastEmitAt = now
                lastEmittedBytes = received
                emitted = (received, expected)
            }
        } catch {
            if let failure = error as? MarinerError {
                pendingFailure = failure
            } else if error is CancellationError {
                pendingFailure = error
            } else {
                pendingFailure = LocalStorageFailure.classify(error)
                    ?? DownloadTransferError.localStorageFailed
            }
            shouldCancel = true
        }
        lock.unlock()
        if let emitted {
            progress?(emitted.0, emitted.1)
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        let handle = fileHandle
        fileHandle = nil
        let pending = pendingFailure
        let callerCancelled = cancelledByCaller
        let response = self.response
        let expected = self.expected
        let headerExpected = self.headerExpected
        let finalReceived = received
        let needsFinalProgress = finalReceived != lastEmittedBytes
        let errorData = errorBody
        let watchdog = self.watchdog
        self.watchdog = nil
        lock.unlock()
        watchdog?.cancel()
        try? handle?.close()

        var failure: Error?
        if let pending {
            failure = pending
        } else if let response, response.statusCode != 200 {
            failure = MarinerClient.mapError(
                data: errorData,
                response: response,
                unauthorizedContext: .session
            )
        } else if callerCancelled || (error as? URLError)?.code == .cancelled {
            failure = CancellationError()
        } else if let error {
            failure = MarinerClient.transportError(error)
        } else if response == nil || finalReceived <= 0 {
            failure = MarinerError.invalidResponse
        } else if let headerExpected, headerExpected != finalReceived {
            failure = MarinerError.invalidResponse
        } else if let expected, expected > 0, expected != finalReceived {
            failure = MarinerError.invalidResponse
        } else {
            let values = try? destination.resourceValues(forKeys: [.fileSizeKey])
            if let size = values?.fileSize, Int64(size) == finalReceived {
                if needsFinalProgress { progress?(finalReceived, expected) }
                failure = nil
            } else {
                failure = MarinerError.invalidResponse
            }
        }
        complete(
            result: failure.map { .failure($0) } ?? .success(finalReceived),
            removeDestination: failure != nil
        )
    }

    private func complete(result: Result<Int64, Error>, removeDestination: Bool) {
        let continuation: CheckedContinuation<Int64, Error>?
        let watchdog: Task<Void, Never>?
        let handle: FileHandle?
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        continuation = self.continuation
        self.continuation = nil
        watchdog = self.watchdog
        self.watchdog = nil
        handle = fileHandle
        fileHandle = nil
        lock.unlock()
        watchdog?.cancel()
        try? handle?.close()
        if removeDestination {
            try? FileManager.default.removeItem(at: destination)
        }
        continuation?.resume(with: result)
    }
}
