import Testing
@testable import MarinerKit

@Suite("Playback progress recorder with injected save")
@MainActor
struct PlaybackProgressRecorderTests {
    @Test("busy recorder coalesces ticks and preserves final writes across reset")
    func coalesces() async throws {
        let recorder = PlaybackProgressRecorder()
        let gate = PlaybackSuspension()
        var calls: [Int] = []
        let firstTask = recorder.recordIfNeeded(position: 10, duration: 100, save: {
            calls.append(10)
            await gate.suspend()
        }, onUnauthorized: {})
        let first = try #require(firstTask)
        await gate.waitUntilSuspended()
        for value in [20, 30, 40] {
            recorder.recordIfNeeded(position: Double(value), duration: 100, save: {
                calls.append(value)
            }, onUnauthorized: {})
        }
        gate.resume()
        await first.value
        #expect(calls == [10, 40])

        let second = PlaybackSuspension()
        recorder.recordIfNeeded(position: 50, duration: 100, save: {
            calls.append(50)
            await second.suspend()
            throw MarinerError.unauthorized
        }, onUnauthorized: { Issue.record("stale authorization callback") })
        await second.waitUntilSuspended()
        recorder.recordIfNeeded(position: 55, duration: 100, save: { calls.append(55) }, onUnauthorized: {})
        recorder.recordFinal(position: 56, duration: 100, save: { calls.append(56) }, onUnauthorized: {})
        recorder.reset()
        let lastTask = recorder.recordIfNeeded(
            position: 56, duration: 100, save: { calls.append(156) }, onUnauthorized: {}
        )
        let last = try #require(lastTask)
        second.resume()
        await last.value
        #expect(calls == [10, 40, 50, 56, 156])
    }

    @Test("failed progress does not advance the throttle")
    func retries() async throws {
        let recorder = PlaybackProgressRecorder()
        var attempts = 0
        for _ in 0..<2 {
            let attempt = recorder.recordIfNeeded(position: 10, duration: 100, save: {
                attempts += 1
                if attempts == 1 { throw MarinerError.transport("offline") }
            }, onUnauthorized: {})
            let task = try #require(attempt)
            await task.value
        }
        #expect(attempts == 2)
    }

    @Test("throttles periodic saves and always persists final progress")
    func throttlesAndPersistsFinal() async {
        let recorder = PlaybackProgressRecorder()
        var calls: [(position: Double, duration: Double)] = []

        guard let first = recorder.recordIfNeeded(
            position: 10,
            duration: 100,
            save: { calls.append((10, 100)) },
            onUnauthorized: {}
        ) else {
            Issue.record("expected first progress save")
            return
        }
        await first.value
        #expect(calls.count == 1)

        let smallDelta = recorder.recordIfNeeded(
            position: 12,
            duration: 100,
            save: { calls.append((12, 100)) },
            onUnauthorized: {}
        )
        #expect(smallDelta == nil)

        guard let next = recorder.recordIfNeeded(
            position: 16,
            duration: 100,
            save: { calls.append((16, 100)) },
            onUnauthorized: {}
        ) else {
            Issue.record("expected throttled progress save")
            return
        }
        await next.value
        #expect(calls.count == 2)

        guard let final = recorder.recordFinal(
            position: 17,
            duration: 100,
            save: { calls.append((17, 100)) },
            onUnauthorized: {}
        ) else {
            Issue.record("expected final progress save")
            return
        }
        await final.value
        #expect(calls.count == 3)
        #expect(calls.last?.position == 17)

        recorder.reset()
        #expect(
            recorder.recordFinal(
                position: 5,
                duration: 0,
                save: { calls.append((5, 0)) },
                onUnauthorized: {}
            ) == nil
        )
    }

    @Test("unauthorized saves report auth expiry and transient errors are swallowed")
    func unauthorizedAndTransientErrors() async {
        let recorder = PlaybackProgressRecorder()
        var unauthorizedCalls = 0
        guard let unauthorizedTask = recorder.recordFinal(
            position: 5,
            duration: 10,
            save: { throw MarinerError.unauthorized },
            onUnauthorized: { unauthorizedCalls += 1 }
        ) else {
            Issue.record("expected unauthorized progress save")
            return
        }
        await unauthorizedTask.value
        #expect(unauthorizedCalls == 1)

        var transientUnauthorized = 0
        guard let transientTask = recorder.recordIfNeeded(
            position: 11,
            duration: 10,
            save: { throw MarinerError.transport("offline") },
            onUnauthorized: { transientUnauthorized += 1 }
        ) else {
            Issue.record("expected transient progress save")
            return
        }
        await transientTask.value
        #expect(transientUnauthorized == 0)
    }
}
