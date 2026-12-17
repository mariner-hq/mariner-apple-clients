import Foundation

/// Retry policy for idempotent GET requests on transient transport or server
/// failures. Mutations are never retried automatically.
public struct RetryPolicy: Sendable, Equatable {
    public let maxAttempts: Int
    public let baseDelayMilliseconds: Int

    public init(maxAttempts: Int = 2, baseDelayMilliseconds: Int = 250) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelayMilliseconds = max(0, baseDelayMilliseconds)
    }

    public static let none = RetryPolicy(maxAttempts: 1, baseDelayMilliseconds: 0)
}
