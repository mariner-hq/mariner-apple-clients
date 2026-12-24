import AVFoundation
import Foundation

/// Single-shot completion for one native seek attempt. Cancellation or
/// timeout may finish the waiter before AVPlayer invokes its callback, and a
/// late callback is ignored so the continuation resumes exactly once.
final class NativeSeekCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var completed = false
    private var result = false

    func install(_ continuation: CheckedContinuation<Bool, Never>) {
        let early: Bool?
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

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }

    func finish(_ landed: Bool) {
        let resume: CheckedContinuation<Bool, Never>?
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        result = landed
        resume = continuation
        continuation = nil
        lock.unlock()
        resume?.resume(returning: landed)
    }
}

final class NativeSeekOperation: @unchecked Sendable {
    let id: Int
    let item: AVPlayerItem?
    let completion: NativeSeekCompletion

    init(id: Int, item: AVPlayerItem?, completion: NativeSeekCompletion) {
        self.id = id
        self.item = item
        self.completion = completion
    }
}
