import Foundation
import Testing
@testable import MarinerKit

@MainActor
final class ViewerTestSource: ViewerEventSource {
    enum Script {
        case open
        case messages([ViewerStreamMessage], Error?)
    }

    var scripts: [Script] = []
    private(set) var streamCount = 0
    private(set) var terminationCount = 0
    private var continuations: [AsyncThrowingStream<ViewerStreamMessage, Error>.Continuation] = []

    func stream() -> AsyncThrowingStream<ViewerStreamMessage, Error> {
        streamCount += 1
        let script = scripts.isEmpty ? .open : scripts.removeFirst()
        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            continuations.append(continuation)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.terminationCount += 1 }
            }
            switch script {
            case .open:
                break
            case let .messages(messages, error):
                for message in messages {
                    _ = continuation.yield(message)
                }
                continuation.finish(throwing: error)
            }
        }
    }

    func open() {
        continuations.last?.yield(.opened)
    }

    func send(_ event: ViewerEvent) {
        continuations.last?.yield(.event(event))
    }

    func fail(_ error: Error) {
        continuations.last?.finish(throwing: error)
    }

    func finish() {
        continuations.last?.finish()
    }

    func waitForStreams(_ count: Int) async {
        for _ in 0..<2_000 where streamCount < count {
            await Task.yield()
        }
    }
}

@MainActor
func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<2_000 where !condition() {
        await Task.yield()
    }
}

@Suite("Viewer event stream", .timeLimit(.minutes(1)))
@MainActor
struct ViewerEventStreamTests {
    @Test("reconnects with exponential backoff, jitter and Retry-After then becomes unavailable")
    func backoffAndUnavailable() async {
        let source = ViewerTestSource()
        let retry = MarinerError.unavailable(retryAfterSeconds: 7)
        let drop = MarinerError.transport("dropped")
        source.scripts = [
            .messages([], retry),
            .messages([], drop),
            .messages([], drop),
            .messages([], drop),
        ]
        var sleeps: [Double] = []
        var statuses: [ViewerStreamStatus] = []
        var unavailable = 0
        var opens = 0
        var events = 0
        let policy = ViewerReconnectPolicy(initialDelay: 1, maxDelay: 8, maxAttempts: 3, maxJitter: 0.25)
        let stream = ViewerEventStream(
            source: source,
            policy: policy,
            sleep: { sleeps.append($0) },
            jitter: { 0.25 },
            onOpen: { opens += 1 },
            onEvent: { _ in events += 1 },
            onStatusChange: { statuses.append($0) },
            onUnauthorized: {},
            onUnavailable: { unavailable += 1 }
        )

        await stream.run()

        #expect(sleeps == [7, 2.25, 4.25])
        #expect(source.streamCount == 4)
        #expect(stream.status == .unavailable)
        #expect(stream.isUnavailable)
        #expect(unavailable == 1)
        #expect(opens == 0)
        #expect(events == 0)
        #expect(statuses.contains(.reconnecting))
        #expect(statuses.last == .unavailable)
    }

    @Test("reconnect policy bounds exponential delay and clamps jitter")
    func reconnectPolicy() {
        let policy = ViewerReconnectPolicy(initialDelay: 1, maxDelay: 30, maxAttempts: 6, maxJitter: 0.25)
        #expect(policy.delay(attempt: 0, jitter: 0.1) == 1.1)
        #expect(policy.delay(attempt: 1, jitter: 0.2) == 2.2)
        #expect(policy.delay(attempt: 5, jitter: 0.1) == 30.1)
        #expect(policy.delay(attempt: 40, jitter: 0.1) == 30.1)
        #expect(policy.delay(attempt: 0, retryAfter: 5, jitter: 0.1) == 5)
        #expect(policy.delay(attempt: 3, retryAfter: 5, jitter: 0.1) == 8.1)
        #expect(policy.delay(attempt: 0, jitter: -4) == 1)
        #expect(policy.delay(attempt: 0, jitter: 4) == 1.25)
    }

    @Test("an open resets the reconnect budget and reports opens for reconnect routing")
    func openResetsBackoff() async {
        let source = ViewerTestSource()
        let drop = MarinerError.transport("dropped")
        source.scripts = [
            .messages([], drop),
            .messages([], drop),
            .messages([.opened, .event(.server("settings.updated"))], drop),
            .messages([], drop),
            .messages([], drop),
        ]
        var sleeps: [Double] = []
        var opens = 0
        var events: [ViewerEvent] = []
        var unavailable = 0
        let stream = ViewerEventStream(
            source: source,
            policy: ViewerReconnectPolicy(initialDelay: 1, maxDelay: 30, maxAttempts: 2, maxJitter: 0),
            sleep: { sleeps.append($0) },
            jitter: { 0 },
            onOpen: { opens += 1 },
            onEvent: { events.append($0) },
            onUnavailable: { unavailable += 1 }
        )

        await stream.run()

        #expect(opens == 1)
        #expect(events == [.server("settings.updated")])
        #expect(sleeps == [1, 2, 1, 2])
        #expect(source.streamCount == 5)
        #expect(unavailable == 1)
        #expect(stream.status == .unavailable)
    }

    @Test("401 closes the stream and reports unauthorized once per run")
    func unauthorizedStops() async {
        let source = ViewerTestSource()
        source.scripts = [.messages([], MarinerError.unauthorized)]
        var sleeps: [Double] = []
        var unauthorized = 0
        let stream = ViewerEventStream(
            source: source,
            policy: ViewerReconnectPolicy(initialDelay: 1, maxDelay: 30, maxAttempts: 6, maxJitter: 0),
            sleep: { sleeps.append($0) },
            jitter: { 0 },
            onUnauthorized: { unauthorized += 1 }
        )

        await stream.run()

        #expect(unauthorized == 1)
        #expect(sleeps.isEmpty)
        #expect(source.streamCount == 1)
        #expect(stream.status == .unauthorized)
        stream.stop()
        #expect(unauthorized == 1)
    }

    @Test("one stream instance never opens duplicate concurrent connections")
    func singleConnection() async {
        let source = ViewerTestSource()
        let stream = ViewerEventStream(source: source)
        let task = Task { await stream.run() }
        await source.waitForStreams(1)
        let duplicate = Task { await stream.run() }
        await duplicate.value
        #expect(source.streamCount == 1)
        #expect(stream.status == .connecting)
        stream.stop()
        task.cancel()
        await task.value
        #expect(stream.status == .idle)
    }

    @Test("stopping during a reconnect sleep prevents another connection")
    func stopDuringBackoff() async {
        let source = ViewerTestSource()
        source.scripts = [.messages([], MarinerError.transport("dropped"))]
        let suspension = PlaybackSuspension()
        var unauthorized = 0
        let stream = ViewerEventStream(
            source: source,
            policy: ViewerReconnectPolicy(initialDelay: 1, maxDelay: 30, maxAttempts: 3, maxJitter: 0),
            sleep: { _ in await suspension.suspend() },
            jitter: { 0 },
            onUnauthorized: { unauthorized += 1 }
        )
        let task = Task { await stream.run() }
        await suspension.waitUntilSuspended()
        stream.stop()
        suspension.resume()
        await task.value
        #expect(source.streamCount == 1)
        #expect(stream.status == .idle)
        #expect(unauthorized == 0)
    }

    @Test("cancelling the consuming task closes an idle connection")
    func cancellationClosesConnection() async {
        let source = ViewerTestSource()
        let stream = ViewerEventStream(source: source)
        let task = Task { await stream.run() }
        await source.waitForStreams(1)
        source.open()
        await waitUntil { stream.status == .connected }
        task.cancel()
        await task.value
        #expect(stream.status == .idle)
        #expect(source.streamCount == 1)
    }
}
