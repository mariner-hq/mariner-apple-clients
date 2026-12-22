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

    /// Real server preparation progress when the server reported either a
    /// bounded percentage or a positive total. Unknown or invalid values stay
    /// nil so the UI shows an honest indeterminate status instead.
    public var fraction: Double? {
        if let percent, percent.isFinite {
            return min(1, max(0, percent / 100))
        }
        if let total, total > 0, done >= 0 {
            return min(1, max(0, Double(done) / Double(total)))
        }
        return nil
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
    /// Whether HDR/10-bit output was requested. Optional for servers before
    /// 0.4.0 and for older offline records.
    public let hdr: Bool?
    /// Dynamic range delivered by the server (`sdr`, `sdr_tone_mapped`,
    /// `hdr10`, `hlg`, `sdr10`). Optional for the same compatibility reason.
    public let deliveredMode: String?

    /// Local-only marker for an unmodified original copy the server does not
    /// track. The marker rides on existing persistence fields (`tier_name`
    /// and a non-UUID `job_id`) so the server DTO gains no invented property.
    static let originalTierName = "original"
    static let originalJobMarker = "local-original"

    public var isOriginalLocalCopy: Bool {
        tierName == Self.originalTierName && jobId == Self.originalJobMarker
    }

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

    /// True once the server reports the measured artifact size instead of the
    /// admission estimate.
    public var hasFinalSize: Bool {
        fileSize != nil
    }

    /// Container and video codec as shown in the manager row, for example
    /// `MP4 · H264`.
    public var formatLabel: String {
        [container, videoCodec]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Waiting preparations are parked behind active playback.
    public var isAwaitingPlayback: Bool {
        status == "waiting"
    }

    /// Expiry timestamp for a ready artifact. Nil means the server returned no
    /// expiry or the copy is not ready yet.
    public var readyExpiryDate: Date? {
        guard isReady, let expiresAt else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(expiresAt))
    }

    /// Stable local download id for the unmodified original of one media
    /// item. A repeat save replaces the same indexed local record instead of
    /// creating a duplicate catalogue entry.
    public static func originalID(for itemId: String) -> String {
        "original-\(itemId)"
    }

    /// Builds the local-only catalogue record for a saved original file. The
    /// caller streams and validates the bytes before repository publication;
    /// this describes the expected metadata and extension.
    public static func localOriginal(
        itemId: String,
        title: String,
        original: DownloadOriginal,
        userID: String,
        createdAt: Date = Date()
    ) -> DownloadItem? {
        guard !itemId.isEmpty else { return nil }
        let rawContainer = original.container?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased() ?? ""
        let filenameExtension = (original.filename as NSString)
            .pathExtension.lowercased()
        let container: String
        if isMediaExtension(rawContainer) {
            container = rawContainer
        } else if isMediaExtension(filenameExtension) {
            container = filenameExtension
        } else {
            container = "mp4"
        }
        let timestamp = Int(createdAt.timeIntervalSince1970)
        let size = original.sizeBytes > 0 ? original.sizeBytes : nil
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return DownloadItem(
            id: originalID(for: itemId),
            userId: userID,
            mediaItemId: itemId,
            title: trimmedTitle.isEmpty
                ? (original.filename.trimmedNonEmpty ?? "download")
                : trimmedTitle,
            status: "ready",
            tierName: Self.originalTierName,
            container: container,
            videoCodec: original.videoCodec?.trimmedNonEmpty ?? "",
            audioCodec: original.audioCodec?.trimmedNonEmpty ?? "",
            estimatedBytes: size ?? 0,
            createdAt: timestamp,
            deviceLabel: nil,
            error: nil,
            expiresAt: nil,
            fileSize: size,
            jobId: Self.originalJobMarker,
            progress: nil,
            readyAt: timestamp,
            subtitleTrackId: nil,
            waitingReason: nil,
            hdr: nil,
            deliveredMode: nil
        )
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

    public var isH264: Bool {
        videoCodec.lowercased() == "h264"
    }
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

    /// Safe single path component for the temporary share/save copy.
    public var safeFilename: String {
        DownloadFileNaming.safeFilename(filename)
    }
}

public struct DownloadOptions: Decodable, Sendable, Hashable {
    public let tiers: [DownloadTier]
    public let codecs: [DownloadCodec]
    public let original: DownloadOriginal?
    /// Whether the server can encode HDR/10-bit prepared copies. Optional for
    /// servers before 0.4.0.
    public let hdrAvailable: Bool?

    public var supportsHDR: Bool { hdrAvailable == true }
}

/// One dialog choice: save the source as-is or prepare a server copy.
public enum DownloadMode: String, Sendable, CaseIterable, Identifiable {
    case original
    case copy

    public var id: String { rawValue }

    /// Recommendation from the verified technical summary and the same native
    /// capability rules used by playback. Missing or pending probes fall back
    /// to the copy because the device cannot be proven to play the source.
    public static func recommended(for technicalInfo: TechnicalInfo?) -> DownloadMode {
        PlaybackPlanner.plan(for: technicalInfo).mode == .direct ? .original : .copy
    }
}

/// A subtitle track offered for burn-in in the download dialog. Tracks that
/// are neither servable nor burnable stay hidden.
public struct DownloadSubtitleChoice: Sendable, Equatable, Identifiable {
    public let id: String
    public let language: String?
    public let title: String?
    public let format: String
    /// True for image tracks that are only usable when burned into the video.
    public let isBurnInOnly: Bool

    public init(
        id: String,
        language: String?,
        title: String?,
        format: String,
        isBurnInOnly: Bool
    ) {
        self.id = id
        self.language = language
        self.title = title
        self.format = format
        self.isBurnInOnly = isBurnInOnly
    }

    public init(track: SubtitleTrack) {
        self.init(
            id: track.id,
            language: track.language,
            title: track.title,
            format: track.format,
            isBurnInOnly: track.burnable && !track.servable
        )
    }

    public static func choices(from tracks: [SubtitleTrack]) -> [DownloadSubtitleChoice] {
        tracks
            .filter { $0.servable || $0.burnable }
            .map { DownloadSubtitleChoice(track: $0) }
    }

    public func label(locale: Locale, burnInLabel: String) -> String {
        let languageName = language?.trimmedNonEmpty.flatMap {
            locale.localizedString(forLanguageCode: $0)?.trimmedNonEmpty
        }
        let base = languageName ?? title?.trimmedNonEmpty ?? format
        return isBurnInOnly ? "\(base) · \(burnInLabel)" : base
    }
}

/// Keeps a server-supplied filename inside one safe temporary directory.
public enum DownloadFileNaming {
    private static let maximumUTF8Bytes = 120

    public static func safeFilename(_ raw: String, fallback: String = "download") -> String {
        let leaf = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ."))
        var sanitized = ""
        for scalar in leaf.unicodeScalars {
            sanitized.unicodeScalars.append(allowed.contains(scalar) ? scalar : "_")
        }
        sanitized = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        while sanitized.hasPrefix(".") {
            sanitized.removeFirst()
        }
        sanitized = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else {
            return fallback
        }
        guard sanitized.utf8.count > maximumUTF8Bytes else { return sanitized }
        let fileURL = URL(fileURLWithPath: sanitized)
        let ext = fileURL.pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var stem = fileURL.deletingPathExtension().lastPathComponent
        while !stem.isEmpty, (stem + suffix).utf8.count > maximumUTF8Bytes {
            stem.removeLast()
        }
        let truncated = stem + suffix
        return truncated.isEmpty || truncated == "." || truncated == ".." ? fallback : truncated
    }
}
