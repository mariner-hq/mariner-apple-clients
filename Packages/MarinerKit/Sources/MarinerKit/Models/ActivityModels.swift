import Foundation

public struct ActivityEntry: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let eventName: String
    public let eventData: JSONValue
    public let createdAt: Int

    public var createdDate: Date {
        Date(timeIntervalSince1970: TimeInterval(createdAt))
    }

    public var readableName: String {
        eventName
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}

public struct ActivityFeedResponse: Decodable, Sendable, Hashable {
    public let items: [ActivityEntry]
    public let total: Int
}
