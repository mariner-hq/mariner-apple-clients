import Foundation

/// Pure mapping between AVPlayer time and server content time for HLS windows
/// and party sessions. Keeps both player engines on the same arithmetic.
public struct PlaybackTimebase: Sendable, Equatable {
    public let windowStart: Double
    public let contentDuration: Double

    public init(windowStart: Double = 0, contentDuration: Double = 0) {
        self.windowStart = windowStart
        self.contentDuration = contentDuration
    }

    public func contentTime(fromPlayerSeconds playerSeconds: Double) -> Double {
        let raw = windowStart + playerSeconds
        guard contentDuration > 0 else { return max(0, raw) }
        return min(max(0, raw), contentDuration)
    }

    public func playerTime(forContentSeconds contentSeconds: Double) -> Double {
        max(0, contentSeconds - windowStart)
    }

    public func needsResync(playerSeconds: Double, authoritativeSeconds: Double, tolerance: Double = 2.5) -> Bool {
        let local = windowStart + playerSeconds
        return abs(local - authoritativeSeconds) > tolerance
    }
}
