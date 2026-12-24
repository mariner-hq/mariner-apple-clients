import Foundation

enum SpeculativeNativeSeekOutcome: Equatable, Sendable {
    case landed
    case rejected
    case timedOut
    case cancelled
}

/// Owns one speculative native seek race. The timeout, cancellation and
/// completion paths all finish through the same single-shot gate, and
/// retiring the waiter cancels only the seek and timer tasks it owns.
final class SpeculativeSeekWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SpeculativeNativeSeekOutcome, Never>?
    private var completed = false
    private var result: SpeculativeNativeSeekOutcome = .cancelled
    private var seekTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    func install(_ continuation: CheckedContinuation<SpeculativeNativeSeekOutcome, Never>) {
        let early: SpeculativeNativeSeekOutcome?
        lock.lock()
        if completed {
            early = result
        } else {
            self.continuation = continuation
            early = nil
        }
        lock.unlock()
        if let early {
            continuation.resume(returning: early)
        }
    }

    func attach(seekTask: Task<Void, Never>, timeoutTask: Task<Void, Never>) {
        let cancelNow: Bool
        lock.lock()
        if completed {
            cancelNow = true
        } else {
            self.seekTask = seekTask
            self.timeoutTask = timeoutTask
            cancelNow = false
        }
        lock.unlock()
        if cancelNow {
            seekTask.cancel()
            timeoutTask.cancel()
        }
    }

    func finish(_ outcome: SpeculativeNativeSeekOutcome) {
        let resume: CheckedContinuation<SpeculativeNativeSeekOutcome, Never>?
        let seek: Task<Void, Never>?
        let timeout: Task<Void, Never>?
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        result = outcome
        resume = continuation
        continuation = nil
        seek = seekTask
        timeout = timeoutTask
        seekTask = nil
        timeoutTask = nil
        lock.unlock()
        seek?.cancel()
        timeout?.cancel()
        resume?.resume(returning: outcome)
    }
}
