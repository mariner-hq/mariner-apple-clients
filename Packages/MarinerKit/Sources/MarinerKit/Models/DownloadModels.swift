import Foundation

public struct DownloadProgress: Codable, Sendable, Hashable {
    public let done: Int
    public let unit: String
    public let percent: Double?
    public let rate: Double?
    public let total: Int?

    public init(done: Int, unit: String, percent: Double? = nil, rate: Double? = nil, total: Int? = nil) {
        self.done = done
        self.unit = unit
        self.percent = percent
        self.rate = rate
        self.total = total
    }
}

public struct DownloadItem: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let userId: String
    public let mediaItemId: String
    public let title: String
    public let status: String
    public let tierName: String
    public let container: String
    public let videoCodec: String
    public let audioCodec: String
    public let estimatedBytes: Int
    public let createdAt: Int
    public let deviceLabel: String?
    public let error: String?
    public let expiresAt: Int?
    public let fileSize: Int?
    public let jobId: String?
    public let progress: DownloadProgress?
    public let readyAt: Int?
    public let subtitleTrackId: String?
    public let waitingReason: String?

    public var isActive: Bool {
        status == "queued" || status == "waiting" || status == "preparing"
    }

    public var isReady: Bool {
        status == "ready"
    }

    public var isFailed: Bool {
        status == "failed" || status == "cancelled"
    }

    public var createdDate: Date {
        Date(timeIntervalSince1970: TimeInterval(createdAt))
    }

    public var fileExtension: String {
        let value = container.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return Self.isMediaExtension(value) ? value : "mp4"
    }

    static func isMediaExtension(_ value: String) -> Bool {
        ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "mpg", "mpeg",
         "m4a", "aac", "mp3", "flac", "ogg", "wav", "opus"].contains(value.lowercased())
    }

    public var byteCountText: String {
        ByteCountFormatter.string(fromByteCount: Int64(fileSize ?? estimatedBytes), countStyle: .file)
    }
}

public struct DownloadTier: Decodable, Sendable, Hashable, Identifiable {
    public let name: String
    public let width: Int
    public let height: Int
    public let videoBitrateKbps: Int

    public var id: String { name }

    public var resolutionLabel: String {
        "\(width)x\(height)"
    }
}

public struct DownloadCodec: Decodable, Sendable, Hashable, Identifiable {
    public let videoCodec: String
    public let container: String
    public let label: String
    public let hardware: Bool

    public var id: String { videoCodec }
}

public struct DownloadOriginal: Decodable, Sendable, Hashable {
    public let filename: String
    public let sizeBytes: Int
    public let contentType: String
    public let audioCodec: String?
    public let container: String?
    public let durationSeconds: Double?
    public let videoCodec: String?

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
    }
}

public struct DownloadOptions: Decodable, Sendable, Hashable {
    public let tiers: [DownloadTier]
    public let codecs: [DownloadCodec]
    public let original: DownloadOriginal?
}
