import Foundation

/// One `download.updated` hint. Owner-scoped on the server: the payload never
/// carries the recipient identity. Statuses mirror the server vocabulary:
/// `queued`, `waiting`, `preparing`, `ready`, `failed`, `cancelled`.
public struct DownloadUpdatedEvent: Sendable, Equatable {
    public let downloadId: String
    public let status: String
    public let progress: DownloadProgress?
    public let waitingReason: String?
    public let fileSize: Int?
    public let error: String?

    public init(
        downloadId: String,
        status: String,
        progress: DownloadProgress? = nil,
        waitingReason: String? = nil,
        fileSize: Int? = nil,
        error: String? = nil
    ) {
        self.downloadId = downloadId
        self.status = status
        self.progress = progress
        self.waitingReason = waitingReason
        self.fileSize = fileSize
        self.error = error
    }
}

/// Presence-only `party.created` hint. Deliberately omits item id because
/// non-members may not hold a grant.
public struct PartyCreatedEvent: Sendable, Equatable {
    public let partyId: String
    public let state: String?

    public init(partyId: String, state: String? = nil) {
        self.partyId = partyId
        self.state = state
    }
}

/// Presence-only `party.ended` hint. The presence payload carries the party id
/// and state; the room channel's `reason` is decoded when a server includes it.
public struct PartyEndedEvent: Sendable, Equatable {
    public let partyId: String
    public let state: String?
    public let reason: String?

    public init(partyId: String, state: String? = nil, reason: String? = nil) {
        self.partyId = partyId
        self.state = state
        self.reason = reason
    }
}

/// Low-frequency enrichment progress; only `run_complete == true` marks the
/// finalizing tick that should refresh the Home feed.
public struct EnrichmentProgressEvent: Sendable, Equatable {
    public let runComplete: Bool

    public init(runComplete: Bool) {
        self.runComplete = runComplete
    }
}

/// One parsed event from the viewer-scoped `GET /api/v1/events` stream.
/// Events are invalidation hints, not a durable log: subscribers refresh the
/// authoritative REST snapshots they own.
public enum ViewerEvent: Sendable, Equatable {
    case downloadUpdated(DownloadUpdatedEvent)
    case partyCreated(PartyCreatedEvent)
    case partyEnded(PartyEndedEvent)
    case enrichmentProgress(EnrichmentProgressEvent)
    /// The server's lagged-broadcast `event: error` frame; the stream closes
    /// immediately afterwards and the client reconnects with a fresh receiver.
    case streamError
    /// Any other valid event, routed by name when it is a known hint.
    case server(String)

    /// Low-frequency events that add or change an Activity feed entry. The
    /// high-frequency progress ticks are deliberately excluded so a tick never
    /// turns the Activity page into a request storm.
    public static let activityRefreshNames: Set<String> = [
        "library.scanned",
        "scan.completed",
        "item.metadata_updated",
        "settings.updated",
        "session.revoked",
        "backup.created",
        "backup.restored",
        "scheduled_task.updated",
        "stream.started",
    ]

    public var name: String {
        switch self {
        case .downloadUpdated:
            return "download.updated"
        case .partyCreated:
            return "party.created"
        case .partyEnded:
            return "party.ended"
        case .enrichmentProgress:
            return "enrichment.progress"
        case .streamError:
            return "error"
        case let .server(name):
            return name
        }
    }

    /// Parses one SSE frame into a viewer event. Malformed JSON, mismatched
    /// event names and missing required fields return nil and are dropped.
    public static func parse(data: Data, event: String? = nil) -> ViewerEvent? {
        parseFrame(SSEFrame(event: event, data: data))
    }

    static func parseFrame(_ frame: SSEFrame) -> ViewerEvent? {
        let normalizedEvent = frame.event?.trimmedNonEmpty
        if normalizedEvent == "error" {
            return .streamError
        }
        guard let object = try? JSONSerialization.jsonObject(with: frame.data),
              let dictionary = object as? [String: Any]
        else { return nil }

        let payloadEvent: String?
        if let rawEvent = dictionary["event"] {
            guard let value = rawEvent as? String, let trimmed = value.trimmedNonEmpty else {
                return nil
            }
            payloadEvent = trimmed
        } else {
            payloadEvent = nil
        }
        if let normalizedEvent, let payloadEvent, normalizedEvent != payloadEvent {
            return nil
        }
        guard let name = payloadEvent ?? normalizedEvent else { return nil }
        if name == "error" { return .streamError }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func decode<T: Decodable>(_ type: T.Type) -> T? {
            try? decoder.decode(type, from: frame.data)
        }

        switch name {
        case "download.updated":
            guard let payload = decode(DownloadUpdatedDTO.self),
                  payload.downloadId.trimmedNonEmpty != nil,
                  payload.status.trimmedNonEmpty != nil
            else { return nil }
            return .downloadUpdated(
                DownloadUpdatedEvent(
                    downloadId: payload.downloadId,
                    status: payload.status,
                    progress: payload.progress,
                    waitingReason: payload.waitingReason,
                    fileSize: payload.fileSize,
                    error: payload.error
                )
            )
        case "party.created":
            guard let payload = decode(PartyPresenceDTO.self),
                  payload.partyId.trimmedNonEmpty != nil
            else { return nil }
            return .partyCreated(
                PartyCreatedEvent(partyId: payload.partyId, state: payload.state)
            )
        case "party.ended":
            guard let payload = decode(PartyPresenceDTO.self),
                  payload.partyId.trimmedNonEmpty != nil
            else { return nil }
            return .partyEnded(
                PartyEndedEvent(
                    partyId: payload.partyId,
                    state: payload.state,
                    reason: payload.reason
                )
            )
        case "enrichment.progress":
            guard let payload = decode(EnrichmentProgressDTO.self) else { return nil }
            return .enrichmentProgress(
                EnrichmentProgressEvent(runComplete: payload.runComplete)
            )
        default:
            return .server(name)
        }
    }
}

private struct DownloadUpdatedDTO: Decodable {
    let downloadId: String
    let status: String
    let progress: DownloadProgress?
    let waitingReason: String?
    let fileSize: Int?
    let error: String?
}

private struct PartyPresenceDTO: Decodable {
    let partyId: String
    let state: String?
    let reason: String?
}

private struct EnrichmentProgressDTO: Decodable {
    let runComplete: Bool
}
