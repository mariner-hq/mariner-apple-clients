import Foundation

public struct PartySummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let itemId: String
    public let itemTitle: String
    public let posterUrl: String
    public let state: String
    public let seatCount: Int
    public let createdByName: String
    public let createdByAvatarKey: String?

    public var isLive: Bool { state == "live" }
}

public struct PartyMember: Decodable, Sendable, Hashable {
    public let userId: String
    public let displayName: String
    public let avatarKey: String?
}

public struct PartySeat: Decodable, Sendable, Hashable, Identifiable {
    public let userId: String
    public let displayName: String
    public let ready: Bool
    public let connected: Bool
    public let avatarKey: String?

    public var id: String { userId }
}

public struct PartyChatMessage: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let kind: String
    public let userId: String
    public let displayName: String
    public let body: String
    public let avatarKey: String?
}

public struct PartySessionInfo: Decodable, Sendable, Hashable {
    public let sessionId: String
    public let sessionStartSeconds: Double
    public let tierNames: [String]
    public let subtitleTrackId: String?
}

public struct PartyTransport: Decodable, Sendable, Hashable {
    public let playing: Bool
    public let positionSeconds: Double
    public let pausedBy: PartyMember?
    public let session: PartySessionInfo?
}

public struct PartyDetail: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let itemId: String
    public let itemTitle: String
    public let posterUrl: String
    public let state: String
    public let createdBy: PartyMember
    public let seats: [PartySeat]
    public let durationSeconds: Double
    public let recentChat: [PartyChatMessage]
    public let transport: PartyTransport?

    public var isLive: Bool { state == "live" }

    public func seat(for userId: String) -> PartySeat? {
        seats.first { $0.userId == userId }
    }
}

public enum PartyChatKind: String, Encodable, Sendable {
    case text
    case reaction
}

public enum PartyControlAction: Encodable, Sendable, Hashable {
    case play
    case pause
    case seek(position: Double)
    case setSubtitle(trackId: String?)

    private enum CodingKeys: String, CodingKey {
        case action
        case position
        case trackId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .play:
            try container.encode("play", forKey: .action)
        case .pause:
            try container.encode("pause", forKey: .action)
        case let .seek(position):
            try container.encode("seek", forKey: .action)
            try container.encode(position, forKey: .position)
        case let .setSubtitle(trackId):
            try container.encode("set_subtitle", forKey: .action)
            try container.encode(trackId, forKey: .trackId)
        }
    }
}
