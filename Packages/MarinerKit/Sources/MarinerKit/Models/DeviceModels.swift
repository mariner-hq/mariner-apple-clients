import Foundation

public struct UserDevice: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: String
    public let label: String?
    public let name: String?
    public let platform: String?
    public let browser: String?
    public let activeSessionCount: Int
    public let sessionCount: Int
    public let lastSeenAt: Int

    public var displayName: String {
        if let name = name?.trimmedNonEmpty { return name }
        if let label = label?.trimmedNonEmpty { return label }
        if let platform = platform?.trimmedNonEmpty { return platform }
        return kind.capitalized
    }

    /// Platform and browser labels joined for display, or nil when absent.
    public var platformBrowserText: String? {
        let parts = [platform, browser].compactMap { $0?.trimmedNonEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var lastSeenDate: Date {
        Date(timeIntervalSince1970: TimeInterval(lastSeenAt))
    }

    /// Mirrors the Web client's 90-second active window, wider than the
    /// server's 60-second last-seen throttle.
    public func isActiveNow(now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastSeenDate) < 90
    }

    /// Localized "Last active ..." status with an active-now label when the
    /// device was seen inside the active window.
    public func lastActiveText(
        strings: AppStrings,
        now: Date = Date(),
        locale: Locale = .current
    ) -> String {
        let activity: String
        if isActiveNow(now: now) {
            activity = strings.account.activeNow
        } else {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.unitsStyle = .full
            activity = formatter.localizedString(for: lastSeenDate, relativeTo: now)
        }
        return "\(strings.account.lastActive) \(activity)"
    }
}
