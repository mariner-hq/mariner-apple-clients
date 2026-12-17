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

    public var lastSeenDate: Date {
        Date(timeIntervalSince1970: TimeInterval(lastSeenAt))
    }
}
