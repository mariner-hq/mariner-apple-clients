import Foundation

/// Connection state of the shared viewer-scoped event stream. `unavailable`
/// means the bounded reconnect budget was spent; existing REST refreshes and
/// polling remain the fallback until a new lifecycle starts.
public enum ViewerStreamStatus: Sendable, Equatable {
    case idle
    case connecting
    case connected
    case reconnecting
    case unavailable
    case unauthorized
}

/// One message from a viewer event source. `.opened` confirms the HTTP stream
/// accepted the subscription so the loop can distinguish the initial open
/// from a reconnect that must refetch authoritative snapshots.
public enum ViewerStreamMessage: Sendable, Equatable {
    case opened
    case event(ViewerEvent)
}

/// Realtime event source used by `ViewerEventStream`. Production wraps
/// `MarinerClient.viewerEventStream()`; tests inject a deterministic fake.
@MainActor
public protocol ViewerEventSource: AnyObject {
    func stream() -> AsyncThrowingStream<ViewerStreamMessage, Error>
}

@MainActor
public final class ClientViewerEventSource: ViewerEventSource {
    private let client: MarinerClient

    public init(client: MarinerClient) {
        self.client = client
    }

    public func stream() -> AsyncThrowingStream<ViewerStreamMessage, Error> {
        client.viewerEventStream()
    }
}

/// Bounded exponential reconnect policy with jitter. Retry-After delays from a
/// 503 subscriber cap are honored as a floor on the computed delay.
public struct ViewerReconnectPolicy: Sendable, Equatable {
    public let initialDelay: Double
    public let maxDelay: Double
    public let maxAttempts: Int
    public let maxJitter: Double

    public init(
        initialDelay: Double = 1,
        maxDelay: Double = 30,
        maxAttempts: Int = 6,
        maxJitter: Double = 0.25
    ) {
        self.initialDelay = max(0, initialDelay)
        self.maxDelay = max(0, maxDelay)
        self.maxAttempts = max(0, maxAttempts)
        self.maxJitter = max(0, maxJitter)
    }

    public static let standard = ViewerReconnectPolicy()

    /// Delay before the next reconnect attempt. `attempt` is zero-based.
    public func delay(attempt: Int, retryAfter: Int? = nil, jitter: Double) -> Double {
        let exponent = pow(2.0, Double(min(max(0, attempt), 30)))
        let base = min(maxDelay, initialDelay * exponent)
        let boundedJitter = min(max(0, jitter), maxJitter)
        let jittered = base + boundedJitter
        if let retryAfter, retryAfter > 0 {
            return max(jittered, Double(retryAfter))
        }
        return jittered
    }
}

/// Owns the viewer SSE reconnect loop, bounded backoff and authorization
/// handling. Tests drive `run()` with a fake source, sleeper and jitter source
/// so no real timing occurs.
@MainActor
public final class ViewerEventStream {
    public typealias Sleeper = @MainActor (Double) async throws -> Void

    private let source: any ViewerEventSource
    private let policy: ViewerReconnectPolicy
    private let sleep: Sleeper
    private let jitter: @MainActor () -> Double
    private let onOpen: @MainActor () -> Void
    private let onEvent: @MainActor (ViewerEvent) -> Void
    private let onStatusChange: @MainActor (ViewerStreamStatus) -> Void
    private let onUnauthorized: @MainActor () -> Void
    private let onUnavailable: @MainActor () -> Void

    public private(set) var status: ViewerStreamStatus = .idle
    public var isUnavailable: Bool { status == .unavailable }

    private var running = false
    private var stopped = false
    private var didReportUnauthorized = false
    private var runID: UInt64 = 0
    private var currentAttemptOpened = false
    private var activeConsumer: Task<Error?, Never>?
    private var sleepTask: Task<Void, Error>?

    public init(
        source: any ViewerEventSource,
        policy: ViewerReconnectPolicy = .standard,
        sleep: @escaping Sleeper = { delay in
            try await Task.sleep(for: .seconds(delay))
        },
        jitter: @escaping @MainActor () -> Double = { Double.random(in: 0..<0.25) },
        onOpen: @escaping @MainActor () -> Void = {},
        onEvent: @escaping @MainActor (ViewerEvent) -> Void = { _ in },
        onStatusChange: @escaping @MainActor (ViewerStreamStatus) -> Void = { _ in },
        onUnauthorized: @escaping @MainActor () -> Void = {},
        onUnavailable: @escaping @MainActor () -> Void = {}
    ) {
        self.source = source
        self.policy = policy
        self.sleep = sleep
        self.jitter = jitter
        self.onOpen = onOpen
        self.onEvent = onEvent
        self.onStatusChange = onStatusChange
        self.onUnauthorized = onUnauthorized
        self.onUnavailable = onUnavailable
    }

    /// Stops the current loop and cancels any in-flight connection or backoff
    /// sleep. The stream can be started again by calling `run()`.
    public func stop() {
        stop(runID: runID)
    }

    private func stop(runID: UInt64) {
        guard runID == self.runID else { return }
        stopped = true
        activeConsumer?.cancel()
        sleepTask?.cancel()
        if status != .unavailable && status != .unauthorized {
            setStatus(.idle)
        }
    }

    public func run() async {
        guard !running else { return }
        running = true
        stopped = false
        didReportUnauthorized = false
        runID &+= 1
        let id = runID
        defer {
            if runID == id {
                running = false
                activeConsumer = nil
                sleepTask = nil
            }
        }
        setStatus(.connecting)
        await withTaskCancellationHandler {
            await loop(runID: id)
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.stop(runID: id)
            }
        }
        if runID == id, status != .unavailable && status != .unauthorized {
            setStatus(.idle)
        }
    }

    private func loop(runID: UInt64) async {
        var attempt = 0
        while !stopped, !Task.isCancelled, runID == self.runID {
            let failure = await consumeOnce(runID: runID)
            guard !stopped, !Task.isCancelled, runID == self.runID else { return }
            if currentAttemptOpened {
                attempt = 0
            }
            if let failure, let mariner = failure as? MarinerError, mariner.isUnauthorized {
                stopped = true
                setStatus(.unauthorized)
                reportUnauthorizedOnce()
                return
            }
            if failure is CancellationError { return }
            if attempt >= policy.maxAttempts {
                stopped = true
                setStatus(.unavailable)
                onUnavailable()
                return
            }
            let retryAfter = Self.retryAfterSeconds(from: failure)
            let delay = policy.delay(attempt: attempt, retryAfter: retryAfter, jitter: jitter())
            attempt += 1
            setStatus(.reconnecting)
            let sleeper = Task { @MainActor in
                try await sleep(delay)
            }
            sleepTask = sleeper
            do {
                try await sleeper.value
                sleepTask = nil
            } catch {
                sleepTask = nil
                return
            }
            guard !stopped, !Task.isCancelled, runID == self.runID else { return }
            setStatus(.connecting)
        }
    }

    private func consumeOnce(runID: UInt64) async -> Error? {
        currentAttemptOpened = false
        let consumer = Task<Error?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            do {
                for try await message in self.source.stream() {
                    guard !self.stopped, !Task.isCancelled, self.runID == runID else {
                        return nil
                    }
                    switch message {
                    case .opened:
                        self.currentAttemptOpened = true
                        self.setStatus(.connected)
                        self.onOpen()
                    case let .event(event):
                        self.onEvent(event)
                    }
                    guard !self.stopped, !Task.isCancelled, self.runID == runID else {
                        return nil
                    }
                }
                return nil
            } catch {
                return error
            }
        }
        activeConsumer = consumer
        let failure = await consumer.value
        activeConsumer = nil
        return failure
    }

    private func reportUnauthorizedOnce() {
        guard !didReportUnauthorized else { return }
        didReportUnauthorized = true
        onUnauthorized()
    }

    private func setStatus(_ next: ViewerStreamStatus) {
        guard status != next else { return }
        status = next
        onStatusChange(next)
    }

    static func retryAfterSeconds(from error: Error?) -> Int? {
        guard let mariner = error as? MarinerError else { return nil }
        switch mariner {
        case let .unavailable(retryAfterSeconds):
            return retryAfterSeconds
        case let .rateLimited(retryAfterSeconds):
            return retryAfterSeconds
        default:
            return nil
        }
    }
}
