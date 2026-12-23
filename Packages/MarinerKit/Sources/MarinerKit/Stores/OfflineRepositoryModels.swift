import Foundation

struct OfflineResumeRecord: Codable, Sendable, Equatable {
    static let currentVersion = 1

    let version: Int
    let downloadId: String
    let mediaItemId: String
    let positionSeconds: Double
    let durationSeconds: Double
    let completed: Bool
    let updatedAt: Int

    init(
        downloadId: String,
        mediaItemId: String,
        positionSeconds: Double,
        durationSeconds: Double,
        completed: Bool,
        updatedAt: Int
    ) {
        version = Self.currentVersion
        self.downloadId = downloadId
        self.mediaItemId = mediaItemId
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.completed = completed
        self.updatedAt = updatedAt
    }

    var isValid: Bool {
        version == Self.currentVersion
            && !downloadId.isEmpty
            && !mediaItemId.isEmpty
            && positionSeconds.isFinite
            && durationSeconds.isFinite
            && durationSeconds > 0
            && positionSeconds >= 0
            && positionSeconds <= durationSeconds
            && updatedAt >= 0
    }

    var playbackState: PlaybackState {
        PlaybackState(
            mediaItemId: mediaItemId,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            completed: completed,
            updatedAt: updatedAt
        )
    }
}

struct OfflineCopy: Sendable {
    let item: DownloadItem
    let url: URL
    var resume: OfflineResumeRecord?
    let generation: UUID
}

struct StaleOfflineCopy: Error, Equatable {}

/// Opaque account-local capability for one saved rendition. The generation
/// fences resume writes after deletion or replacement of the same download id.
public struct OfflinePlaybackCopy: Sendable, Equatable {
    public let itemID: String
    public let downloadID: String
    public let url: URL
    public let title: String
    public let resume: PlaybackState?
    let generation: UUID
}
