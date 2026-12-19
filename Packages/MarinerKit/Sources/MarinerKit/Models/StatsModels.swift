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

    /// The viewer has nothing to chart yet.
    public var isEmpty: Bool {
        totalCompletedItems == 0 && totalWatchedSeconds == 0
    }

    /// Localized watched-hours summary ("1.5h", "1,5h", "10 h").
    /// The legacy property follows the selected app language.
    public var watchedHoursText: String {
        watchedHoursText(locale: AppLanguage.locale.foundationLocale)
    }

    public func watchedHoursText(locale: Locale) -> String {
        let hours = Double(totalWatchedSeconds) / 3600
        let fractionDigits = hours >= 10 ? 0 : 1
        return Measurement(value: hours, unit: UnitDuration.hours)
            .formatted(
                .measurement(
                    width: .narrow,
                    usage: .asProvided,
                    numberFormatStyle: .number.precision(.fractionLength(fractionDigits))
                )
                .locale(locale)
            )
    }
}
