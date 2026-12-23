import Foundation

enum OfflineDirectoryOperation: Sendable {
    case serialized
    case resumeWrite
    case mutation
}

/// Process-wide fencing for account-local resume writes and destructive local
/// mutations. Admission and tail publication happen in one lock section so
/// operations execute in strict per-directory FIFO order without holding the
/// lock across awaits. Epochs and open checkpoint tokens fence stale retiring
/// writes; idle directory state is pruned while a global monotonic counter
/// prevents epoch reuse.
final class OfflineDirectoryLedger: @unchecked Sendable {
    static let shared = OfflineDirectoryLedger()

    private final class DirectoryState {
        var epoch: UInt64 = 0
        var tail: Task<Void, Never>?
        var tailID: UUID?
        var openCheckpoints: Set<UUID> = []
        var pendingOperations = 0
    }

    typealias CleanupHook = @Sendable (_ isTail: Bool, _ cleanup: @Sendable () -> Void) async -> Void

    private let lock = NSLock()
    private let onAdmit: (@Sendable () -> Void)?
    private let cleanupHook: CleanupHook?
    private var states: [URL: DirectoryState] = [:]
    private var nextEpoch: UInt64 = 0

    init(
        onAdmit: (@Sendable () -> Void)? = nil,
        cleanupHook: CleanupHook? = nil
    ) {
        self.onAdmit = onAdmit
        self.cleanupHook = cleanupHook
    }

    private func normalized(_ directory: URL) -> URL {
        directory.standardizedFileURL
    }

    private func stateLocked(for key: URL) -> DirectoryState {
        if let state = states[key] { return state }
        let state = DirectoryState()
        states[key] = state
        return state
    }

    private func advanceEpochLocked(_ state: DirectoryState) -> UInt64 {
        nextEpoch &+= 1
        if nextEpoch == 0 {
            nextEpoch = 1
        }
        state.epoch = nextEpoch
        return nextEpoch
    }

    /// Admits one directory operation in FIFO order. A `.resumeWrite` bumps
    /// the epoch at admission; a `.mutation` also bumps it when execution
    /// starts so pre-admitted retiring writers stay fenced. The operation body
    /// runs after unlocking.
    func enqueue<T: Sendable>(
        in directory: URL,
        kind: OfflineDirectoryOperation = .serialized,
        operation: @escaping @Sendable () async throws -> T
    ) async -> Result<T, Error> {
        let key = normalized(directory)
        let admission: (task: Task<Result<T, Error>, Never>, id: UUID) = lock.withLock {
            let state = stateLocked(for: key)
            switch kind {
            case .mutation, .resumeWrite:
                _ = advanceEpochLocked(state)
            case .serialized:
                break
            }
            let previous = state.tail
            let id = UUID()
            let task = Task<Result<T, Error>, Never> {
                await previous?.value
                if kind == .mutation {
                    self.advanceEpochForExecution(of: key)
                }
                do {
                    return .success(try await operation())
                } catch {
                    return .failure(error)
                }
            }
            let tail = Task<Void, Never> {
                _ = await task.value
            }
            state.tail = tail
            state.tailID = id
            state.pendingOperations += 1
            return (task, id)
        }
        onAdmit?()
        let result = await withTaskCancellationHandler {
            await admission.task.value
        } onCancel: {
            admission.task.cancel()
        }
        let cleanup: @Sendable () -> Void = { [weak self] in
            self?.finish(key: key, admissionID: admission.id)
        }
        if let cleanupHook {
            let isTail = lock.withLock { states[key]?.tailID == admission.id }
            await cleanupHook(isTail, cleanup)
        } else {
            cleanup()
        }
        return result
    }

    private func finish(key: URL, admissionID: UUID) {
        lock.withLock {
            guard let state = states[key] else { return }
            if state.pendingOperations > 0 {
                state.pendingOperations -= 1
            }
            if state.tailID == admissionID {
                state.tail = nil
                state.tailID = nil
            }
            if state.pendingOperations == 0,
               state.tail == nil,
               state.openCheckpoints.isEmpty {
                states[key] = nil
            }
        }
    }

    private func advanceEpochForExecution(of key: URL) {
        lock.withLock {
            guard let state = states[key] else { return }
            _ = advanceEpochLocked(state)
        }
    }

    func beginOutgoingCheckpoint(in directory: URL) -> (epoch: UInt64, token: UUID) {
        let key = normalized(directory)
        return lock.withLock {
            let state = stateLocked(for: key)
            if state.epoch == 0 {
                _ = advanceEpochLocked(state)
            }
            let token = UUID()
            state.openCheckpoints.insert(token)
            return (state.epoch, token)
        }
    }

    func validateOutgoingCheckpoint(
        in directory: URL,
        token: UUID,
        epoch: UInt64
    ) -> Bool {
        let key = normalized(directory)
        return lock.withLock {
            guard let state = states[key],
                  state.openCheckpoints.contains(token),
                  state.epoch == epoch
            else { return false }
            return true
        }
    }

    func endOutgoingCheckpoint(in directory: URL, token: UUID) {
        let key = normalized(directory)
        lock.withLock {
            guard let state = states[key],
                  state.openCheckpoints.remove(token) != nil
            else { return }
            _ = advanceEpochLocked(state)
            if state.tail == nil, state.pendingOperations == 0 {
                states[key] = nil
            }
        }
    }

    func pendingOperationCount(in directory: URL) -> Int {
        let key = normalized(directory)
        return lock.withLock { states[key]?.pendingOperations ?? 0 }
    }

    var retainedDirectoryCount: Int {
        lock.withLock { states.count }
    }
}
