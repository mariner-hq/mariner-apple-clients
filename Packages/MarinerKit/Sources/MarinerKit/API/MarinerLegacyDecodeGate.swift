import Foundation

/// Serializes spilled legacy-listing decode work so concurrent responses do
/// not multiply JSONDecoder working memory without bound. It does not bound
/// model memory retained by callers after a result is returned.
actor MarinerLegacyDecodeGate {
    static let shared = MarinerLegacyDecodeGate(limit: 1)

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private let limit: Int
    private var active = 0
    private var waiters: [Waiter] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    var pendingWaiterCount: Int {
        waiters.count
    }

    var activePermitCount: Int {
        active
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await waitForPermit(id: id)
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    private func waitForPermit(id: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
                return
            }
            waiters.append(Waiter(id: id, continuation: continuation))
        }
    }

    func release() {
        guard active > 0 else { return }
        active -= 1
        guard !waiters.isEmpty else { return }
        let next = waiters.removeFirst()
        active += 1
        next.continuation.resume(returning: ())
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}
