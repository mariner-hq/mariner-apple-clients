import Foundation
import Testing
@testable import MarinerKit

private final class GateFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    var value: Bool {
        lock.withLock { storage }
    }

    func set() {
        lock.withLock { storage = true }
    }
}

@Suite("Legacy decode gate")
struct MarinerLegacyDecodeGateTests {
    private func waitForWaiters(
        _ gate: MarinerLegacyDecodeGate,
        count: Int
    ) async {
        for _ in 0..<200 {
            if await gate.pendingWaiterCount == count { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test("serializes permits and hands off only after release")
    func serializesPermits() async throws {
        let gate = MarinerLegacyDecodeGate(limit: 1)
        try await gate.acquire()
        let flag = GateFlag()
        let second = Task {
            try await gate.acquire()
            flag.set()
            await gate.release()
        }
        await waitForWaiters(gate, count: 1)
        #expect(await gate.pendingWaiterCount == 1)
        #expect(!flag.value)

        await gate.release()
        try await second.value
        #expect(flag.value)
        #expect(await gate.pendingWaiterCount == 0)
    }

    @Test("cancelling a waiter releases its place without leaking a permit")
    func cancelsWaiter() async throws {
        let gate = MarinerLegacyDecodeGate(limit: 1)
        try await gate.acquire()
        let waiting = Task {
            try await gate.acquire()
            await gate.release()
        }
        await waitForWaiters(gate, count: 1)
        waiting.cancel()
        await #expect(throws: CancellationError.self) {
            try await waiting.value
        }
        #expect(await gate.pendingWaiterCount == 0)

        let flag = GateFlag()
        let next = Task {
            try await gate.acquire()
            flag.set()
            await gate.release()
        }
        await waitForWaiters(gate, count: 1)
        #expect(!flag.value)
        await gate.release()
        try await next.value
        #expect(flag.value)
        #expect(await gate.pendingWaiterCount == 0)
    }
}
