import Foundation

public struct MonthlyStat: Decodable, Sendable, Hashable, Identifiable {
    public let month: String
    public let watchedSeconds: Int

    public var id: String { month }
}

public struct UserStats: Decodable, Sendable, Hashable {
    public let totalCompletedItems: Int
    public let totalPlays: Int
    public let totalWatchedSeconds: Int
    public let monthly: [MonthlyStat]

    public init(
        totalCompletedItems: Int,
        totalPlays: Int,
        totalWatchedSeconds: Int,
        monthly: [MonthlyStat] = []
    ) {
        self.totalCompletedItems = totalCompletedItems
        self.totalPlays = totalPlays
        self.totalWatchedSeconds = totalWatchedSeconds
        self.monthly = monthly
    }

    public var watchedHoursText: String {
        let hours = Double(totalWatchedSeconds) / 3600
        if hours >= 10 { return String(format: "%.0fh", hours) }
        return String(format: "%.1fh", hours)
    }
}
