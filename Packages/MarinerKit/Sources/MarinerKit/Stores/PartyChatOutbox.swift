import Foundation

public enum PartyChatOutboxError: Error, Sendable, Equatable {
    case invalidBody
    case cancelled
}

/// Paced room-chat outbox. Sends are serialized per room and spaced to the
/// server's per-member flooring (text 350 ms, reaction 1.05 s), and a throttled
/// 429 retries after the gap up to a bounded count before surfacing the error.
@MainActor
public final class PartyChatOutbox {
    public struct Configuration: Sendable, Equatable {
        public let textGap: TimeInterval
        public let reactionGap: TimeInterval
        public let maxRetries: Int

        public init(
            textGap: TimeInterval = PartyChatPolicy.textSendGap,
            reactionGap: TimeInterval = PartyChatPolicy.reactionSendGap,
            maxRetries: Int = PartyChatPolicy.maxSendRetries
        ) {
            self.textGap = textGap
            self.reactionGap = reactionGap
            self.maxRetries = maxRetries
        }
    }

    public typealias SendOperation = @MainActor @Sendable (PartyChatKind, String) async throws -> Void
    public typealias SleepOperation = @MainActor @Sendable (TimeInterval) async throws -> Void
    public typealias Clock = @MainActor @Sendable () -> TimeInterval

    private struct Pending {
        let kind: PartyChatKind
        let body: String
        var retries: Int
        let continuation: CheckedContinuation<Void, Error>
    }

    private let configuration: Configuration
    private let send: SendOperation
    private let sleep: SleepOperation
    private let now: Clock
    private var queue: [Pending] = []
    private var drainTask: Task<Void, Never>?
    private var lastSentAt: TimeInterval?
    private var generation = 0

    public init(
        configuration: Configuration = Configuration(),
        send: @escaping SendOperation,
        sleep: @escaping SleepOperation = { delay in
            if delay > 0 {
                try await Task.sleep(for: .seconds(delay))
            }
        },
        now: @escaping Clock = { Date().timeIntervalSinceReferenceDate }
    ) {
        self.configuration = configuration
        self.send = send
        self.sleep = sleep
        self.now = now
    }

    public var pendingCount: Int { queue.count }
    public var isSending: Bool { !queue.isEmpty }

    public func sendText(_ text: String) async throws {
        guard let normalized = PartyChatPolicy.normalizedText(text) else {
            throw PartyChatOutboxError.invalidBody
        }
        try await enqueue(kind: .text, body: normalized)
    }

    public func sendReaction(_ emoji: String) async throws {
        guard PartyChatPolicy.isValidReaction(emoji) else {
            throw PartyChatOutboxError.invalidBody
        }
        try await enqueue(kind: .reaction, body: emoji)
    }

    /// Drops every queued and in-flight send without another request. Callers
    /// awaiting those sends receive `PartyChatOutboxError.cancelled`.
    public func cancelAll() {
        generation += 1
        drainTask?.cancel()
        drainTask = nil
        let pending = queue
        queue.removeAll()
        lastSentAt = nil
        for item in pending {
            item.continuation.resume(throwing: PartyChatOutboxError.cancelled)
        }
    }

    private func enqueue(kind: PartyChatKind, body: String) async throws {
        if Task.isCancelled { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.append(Pending(kind: kind, body: body, retries: 0, continuation: continuation))
            startDrainIfNeeded()
        }
    }

    private func startDrainIfNeeded() {
        guard drainTask == nil, !queue.isEmpty else { return }
        let token = generation
        drainTask = Task { [weak self] in
            await self?.drain(generation: token)
        }
    }

    private func drain(generation token: Int) async {
        defer {
            if generation == token {
                drainTask = nil
                if !queue.isEmpty && !Task.isCancelled {
                    startDrainIfNeeded()
                }
            }
        }
        while !queue.isEmpty, generation == token, !Task.isCancelled {
            let gap = queue[0].kind == .reaction
                ? configuration.reactionGap
                : configuration.textGap
            if let lastSentAt {
                let wait = lastSentAt + gap - now()
                if wait > 0 {
                    do {
                        try await sleep(wait)
                    } catch {
                        return
                    }
                    guard generation == token, !Task.isCancelled else { return }
                }
            }
            let item = queue[0]
            do {
                try await send(item.kind, item.body)
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                guard PartyChatRetryPolicy.isThrottled(error),
                      item.retries < configuration.maxRetries,
                      !queue.isEmpty
                else {
                    guard !queue.isEmpty else { return }
                    let finished = queue.removeFirst()
                    finished.continuation.resume(throwing: error)
                    continue
                }
                queue[0].retries = item.retries + 1
                lastSentAt = now()
                continue
            }
            guard generation == token, !Task.isCancelled else { return }
            lastSentAt = now()
            let finished = queue.removeFirst()
            finished.continuation.resume()
        }
    }
}
