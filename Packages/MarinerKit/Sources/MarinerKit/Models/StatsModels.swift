import Foundation

public struct UserStats: Decodable, Sendable, Hashable {
    public let totalCompletedItems: Int
    public let totalPlays: Int
    public let totalWatchedSeconds: Int

    public init(totalCompletedItems: Int, totalPlays: Int, totalWatchedSeconds: Int) {
        self.totalCompletedItems = totalCompletedItems
        self.totalPlays = totalPlays
        self.totalWatchedSeconds = totalWatchedSeconds
    }

    public var watchedHoursText: String {
        let hours = Double(totalWatchedSeconds) / 3600
        if hours >= 10 { return String(format: "%.0fh", hours) }
        return String(format: "%.1fh", hours)
    }
}
