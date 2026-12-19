import Foundation

/// Display category for an activity event, mirroring the Web feed's event
/// catalog with useful prefix fallbacks for unknown names and a neutral
/// fallback so future server events never lose their icon.
public enum ActivityKind: String, Sendable, Hashable {
    case playback
    case scan
    case download
    case party
    case enrich
    case unknown

    public init(eventName: String) {
        switch eventName {
        case "stream.started":
            self = .playback
        case "library.scanned", "scan.started", "scan.walk_progress", "scan.completed":
            self = .scan
        case "item.metadata_updated", "enrichment.progress", "probe.batch_progress",
             "trickplay.generated", "trickplay.failed", "trickplay.batch_progress":
            self = .enrich
        default:
            if eventName.hasPrefix("party") {
                self = .party
            } else if eventName.hasPrefix("download") {
                self = .download
            } else if eventName.hasPrefix("playback") || eventName.hasPrefix("stream") {
                self = .playback
            } else if eventName.hasPrefix("library") || eventName.hasPrefix("scan") {
                self = .scan
            } else if eventName.hasPrefix("metadata") || eventName.hasPrefix("enrich") {
                self = .enrich
            } else {
                self = .unknown
            }
        }
    }
}

public struct ActivityEntry: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let eventName: String
    public let eventData: JSONValue
    public let createdAt: Int

    public var createdDate: Date {
        Date(timeIntervalSince1970: TimeInterval(createdAt))
    }

    public var readableName: String {
        Self.humanReadableEventName(eventName)
    }

    public var kind: ActivityKind {
        ActivityKind(eventName: eventName)
    }

    public static func humanReadableEventName(_ eventName: String) -> String {
        eventName
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}

public extension AppStrings {
    /// Localized label for a real server event name, or the preserved humanized
    /// fallback for unknown and fixture event names.
    func activityEventLabel(_ eventName: String) -> String {
        switch eventName {
        case "library.scanned": activityEvents.libraryScanned
        case "settings.updated": activityEvents.settingsUpdated
        case "session.revoked": activityEvents.sessionRevoked
        case "backup.created": activityEvents.backupCreated
        case "backup.restored": activityEvents.backupRestored
        case "scan_schedule.updated": activityEvents.scanScheduleUpdated
        case "scheduled_task.updated": activityEvents.scheduledTaskUpdated
        case "job.updated": activityEvents.jobUpdated
        case "item.metadata_updated": activityEvents.itemMetadataUpdated
        case "download.updated": activityEvents.downloadUpdated
        case "enrichment.progress": activityEvents.enrichmentProgress
        case "probe.batch_progress": activityEvents.probeBatchProgress
        case "stream.started": activityEvents.streamStarted
        case "scan.started": activityEvents.scanStarted
        case "scan.walk_progress": activityEvents.scanWalkProgress
        case "scan.completed": activityEvents.scanCompleted
        case "trickplay.generated": activityEvents.trickplayGenerated
        case "trickplay.failed": activityEvents.trickplayFailed
        case "trickplay.batch_progress": activityEvents.trickplayBatchProgress
        default: ActivityEntry.humanReadableEventName(eventName)
        }
    }

    func activityLabel(for entry: ActivityEntry) -> String {
        activityEventLabel(entry.eventName)
    }

    func activityUnreadCount(_ count: Int) -> String {
        let format = count == 1 ? activity.unreadCountOneFormat : activity.unreadCountFormat
        return String(format: format, count)
    }
}

public struct ActivityFeedResponse: Decodable, Sendable, Hashable {
    public let items: [ActivityEntry]
    public let total: Int
}
