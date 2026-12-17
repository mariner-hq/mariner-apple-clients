import Foundation

/// Retry policy for idempotent GET requests on transient transport or server
/// failures. Mutations are never retried automatically. Limit each operation
/// to eight attempts and each backoff to 30 seconds, including custom policies.
public struct RetryPolicy: Sendable, Equatable {
    private static let attemptLimit = 8
    private static let delayLimit = 30_000
    public let maxAttempts: Int
    public let baseDelayMilliseconds: Int

    public init(maxAttempts: Int = 2, baseDelayMilliseconds: Int = 250) {
        self.maxAttempts = min(Self.attemptLimit, max(1, maxAttempts))
        self.baseDelayMilliseconds = min(Self.delayLimit, max(0, baseDelayMilliseconds))
    }

    func delay(after attempt: Int) -> Duration {
        // Clamp before subtraction and multiplication, even for extreme inputs.
        let exponent = min(Self.attemptLimit, max(1, attempt)) - 1
        return .milliseconds(min(Self.delayLimit, baseDelayMilliseconds << exponent))
    }

    func allowsRetry(of request: URLRequest, attempt: Int) -> Bool {
        attempt < maxAttempts && request.httpMethod == "GET"
            && request.httpBody == nil && request.httpBodyStream == nil
    }

    static func isTransient(_ error: URLError) -> Bool {
        error.code == .timedOut || error.code == .networkConnectionLost
    }

    static func isTransient(status: Int) -> Bool {
        [408, 500, 502, 503, 504].contains(status)
    }

    public static let none = RetryPolicy(maxAttempts: 1, baseDelayMilliseconds: 0)
}
