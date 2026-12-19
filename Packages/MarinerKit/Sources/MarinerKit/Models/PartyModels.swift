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

    public init(
        id: String,
        itemId: String,
        itemTitle: String,
        posterUrl: String,
        state: String,
        createdBy: PartyMember,
        seats: [PartySeat],
        durationSeconds: Double,
        recentChat: [PartyChatMessage],
        transport: PartyTransport?
    ) {
        self.id = id
        self.itemId = itemId
        self.itemTitle = itemTitle
        self.posterUrl = posterUrl
        self.state = state
        self.createdBy = createdBy
        self.seats = seats
        self.durationSeconds = durationSeconds
        self.recentChat = recentChat
        self.transport = transport
    }

    public func seat(for userId: String) -> PartySeat? {
        seats.first { $0.userId == userId }
    }

    public func merging(
        state: String? = nil,
        seats: [PartySeat]? = nil,
        transport: PartyTransport? = nil,
        keepTransport: Bool = true
    ) -> PartyDetail {
        PartyDetail(
            id: id,
            itemId: itemId,
            itemTitle: itemTitle,
            posterUrl: posterUrl,
            state: state ?? self.state,
            createdBy: createdBy,
            seats: seats ?? self.seats,
            durationSeconds: durationSeconds,
            recentChat: recentChat,
            transport: transport ?? (keepTransport ? self.transport : nil)
        )
    }

    public func appendingChat(_ message: PartyChatMessage) -> PartyDetail {
        guard !recentChat.contains(where: { $0.id == message.id }) else { return self }
        var next = recentChat
        next.append(message)
        if next.count > PartyChatPolicy.maxHistory {
            next.removeFirst(next.count - PartyChatPolicy.maxHistory)
        }
        return PartyDetail(
            id: id,
            itemId: itemId,
            itemTitle: itemTitle,
            posterUrl: posterUrl,
            state: state,
            createdBy: createdBy,
            seats: seats,
            durationSeconds: durationSeconds,
            recentChat: next,
            transport: transport
        )
    }
}

/// One parsed room-channel SSE event.
public enum PartyRoomEvent: Sendable, Equatable {
    case updated(state: String, seats: [PartySeat], transport: PartyTransport?)
    case transport(PartyTransport)
    case live(PartyTransport)
    case chat(PartyChatMessage)
    case ended(reason: String)

    public static func parse(_ data: Data) -> PartyRoomEvent? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func decode<T: Decodable>(_ type: T.Type) -> T? {
            do {
                return try decoder.decode(type, from: data)
            } catch {
                MarinerLog.party.error("Party room event payload could not be decoded")
                return nil
            }
        }
        struct Envelope: Decodable {
            let event: String
        }
        guard let envelope = decode(Envelope.self) else { return nil }
        switch envelope.event {
        case "party.updated":
            struct Payload: Decodable {
                let state: String
                let seats: [PartySeat]
                let transport: PartyTransport?
            }
            guard let payload = decode(Payload.self) else { return nil }
            return .updated(state: payload.state, seats: payload.seats, transport: payload.transport)
        case "party.transport", "party.live":
            struct Payload: Decodable {
                let transport: PartyTransport
            }
            guard let payload = decode(Payload.self) else { return nil }
            return envelope.event == "party.live" ? .live(payload.transport) : .transport(payload.transport)
        case "party.chat":
            struct Payload: Decodable {
                let message: PartyChatMessage
            }
            guard let payload = decode(Payload.self) else { return nil }
            return .chat(payload.message)
        case "party.ended":
            struct Payload: Decodable {
                let reason: String
            }
            guard let payload = decode(Payload.self) else { return nil }
            return .ended(reason: payload.reason)
        default:
            return nil
        }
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
        case trackId = "track_id"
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
