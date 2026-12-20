import Foundation

/// Probed technical summary returned by `GET /api/v1/items/{id}/technical-info`.
public struct TechnicalSummary: Decodable, Sendable, Hashable {
    public let container: String?
    public let videoCodec: String?
    public let audioCodec: String?
    public let videoPixFmt: String?
    public let videoProfile: String?
    public let resolutionWidth: Int?
    public let resolutionHeight: Int?
    public let durationSeconds: Double?
    /// Average frame rate of the primary video stream, used to rank provider
    /// subtitle candidates by timing proximity.
    public let videoFrameRate: Double?

    public init(
        container: String? = nil,
        videoCodec: String? = nil,
        audioCodec: String? = nil,
        videoPixFmt: String? = nil,
        videoProfile: String? = nil,
        resolutionWidth: Int? = nil,
        resolutionHeight: Int? = nil,
        durationSeconds: Double? = nil,
        videoFrameRate: Double? = nil
    ) {
        self.container = container
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.videoPixFmt = videoPixFmt
        self.videoProfile = videoProfile
        self.resolutionWidth = resolutionWidth
        self.resolutionHeight = resolutionHeight
        self.durationSeconds = durationSeconds
        self.videoFrameRate = videoFrameRate
    }
}

/// One probed audio stream as exposed over the API.
public struct AudioTrack: Decodable, Sendable, Hashable, Identifiable {
    public let trackIndex: Int
    public let codec: String?
    public let language: String?
    public let channels: Int?

    public var id: Int { trackIndex }

    public init(
        trackIndex: Int,
        codec: String? = nil,
        language: String? = nil,
        channels: Int? = nil
    ) {
        self.trackIndex = trackIndex
        self.codec = codec
        self.language = language
        self.channels = channels
    }
}

/// Technical probe verdict plus the summary when probing succeeded.
public struct TechnicalInfo: Decodable, Sendable, Hashable {
    public let probeState: String
    public let summary: TechnicalSummary?
    public let audioTracks: [AudioTrack]
    /// Whether the primary video stream is HDR (PQ/HLG or Dolby Vision).
    public let sourceHdr: Bool
    /// Whether the primary video stream is higher than 8-bit depth.
    public let highBitDepth: Bool
    /// Whether the server has a passing HDR/10-bit output path.
    public let hdrOutputAvailable: Bool
    /// Best available HDR output codec (`hevc`/`av1`), when available.
    public let hdrOutputCodec: String?

    private enum CodingKeys: String, CodingKey {
        case probeState
        case summary
        case audioTracks
        case sourceHdr
        case highBitDepth
        case hdrOutputAvailable
        case hdrOutputCodec
    }

    public init(
        probeState: String = "pending",
        summary: TechnicalSummary? = nil,
        audioTracks: [AudioTrack] = [],
        sourceHdr: Bool = false,
        highBitDepth: Bool = false,
        hdrOutputAvailable: Bool = false,
        hdrOutputCodec: String? = nil
    ) {
        self.probeState = probeState
        self.summary = summary
        self.audioTracks = audioTracks
        self.sourceHdr = sourceHdr
        self.highBitDepth = highBitDepth
        self.hdrOutputAvailable = hdrOutputAvailable
        self.hdrOutputCodec = hdrOutputCodec
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        probeState = try container.decode(String.self, forKey: .probeState)
        summary = try container.decodeIfPresent(TechnicalSummary.self, forKey: .summary)
        // Older server responses did not include audio_tracks or the HDR
        // capability fields; keep them additive and default safely to SDR.
        audioTracks = try container.decodeIfPresent([AudioTrack].self, forKey: .audioTracks) ?? []
        sourceHdr = try container.decodeIfPresent(Bool.self, forKey: .sourceHdr) ?? false
        highBitDepth = try container.decodeIfPresent(Bool.self, forKey: .highBitDepth) ?? false
        hdrOutputAvailable = try container.decodeIfPresent(Bool.self, forKey: .hdrOutputAvailable) ?? false
        hdrOutputCodec = try container.decodeIfPresent(String.self, forKey: .hdrOutputCodec)
    }

    /// Lowercased language of the primary (first) technical audio stream, used
    /// by `foreign_audio` subtitle selection, or nil when unknown.
    public var primaryAudioLanguage: String? {
        guard let language = audioTracks.first?.language?.trimmedNonEmpty else { return nil }
        return language.lowercased()
    }
}

/// A viewer's saved resume state for one item.
public struct PlaybackState: Decodable, Sendable, Hashable {
    public let mediaItemId: String
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let completed: Bool
    public let updatedAt: Int

    public init(
        mediaItemId: String,
        positionSeconds: Double,
        durationSeconds: Double,
        completed: Bool,
        updatedAt: Int
    ) {
        self.mediaItemId = mediaItemId
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.completed = completed
        self.updatedAt = updatedAt
    }
}

/// Request body for `PUT /api/v1/items/{id}/playback-state`.
public struct PlaybackUpdateRequest: Encodable, Sendable, Hashable {
    public let positionSeconds: Double
    public let durationSeconds: Double

    public init(positionSeconds: Double, durationSeconds: Double) {
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
    }
}

/// Response body of `GET /api/v1/items/{id}/hls`.
public struct HlsSession: Decodable, Sendable, Hashable {
    public let sessionId: String
    public let masterPlaylistUrl: String
    public let activeTiers: [String]
    public let durationSeconds: Double
    public let startSeconds: Double
    /// Dynamic range actually delivered by the server (`sdr`, `sdr_tone_mapped`,
    /// `hdr10`, `hlg`, `sdr10`). Optional for servers before 0.4.0.
    public let deliveredMode: String?

    public init(
        sessionId: String,
        masterPlaylistUrl: String,
        activeTiers: [String] = [],
        durationSeconds: Double,
        startSeconds: Double,
        deliveredMode: String? = nil
    ) {
        self.sessionId = sessionId
        self.masterPlaylistUrl = masterPlaylistUrl
        self.activeTiers = activeTiers
        self.durationSeconds = durationSeconds
        self.startSeconds = startSeconds
        self.deliveredMode = deliveredMode
    }
}

/// How a media item plays on the Apple client. AVPlayer handles direct play
/// for its native containers and codecs; everything else uses the server's
/// adaptive HLS transcode session.
public enum PlaybackMode: String, Sendable, Equatable {
    case direct
    case hls
}

public enum PlaybackReason: String, Sendable, Equatable {
    case directSupported = "direct_supported"
    case probeUnavailable = "probe_unavailable"
    case containerUnsupported = "container_unsupported"
    case codecUnsupported = "codec_unsupported"
    case highBitDepth = "high_bit_depth"
    case playbackError = "playback_error"
}

public struct PlaybackPlan: Sendable, Equatable {
    public let mode: PlaybackMode
    public let reason: PlaybackReason

    public init(mode: PlaybackMode, reason: PlaybackReason) {
        self.mode = mode
        self.reason = reason
    }
}

/// Pure playback-mode decision for the Apple client. Mirrors the server's
/// direct-play capability checks for AVPlayer's native supports: MP4/MOV/M4V
/// with H.264/HEVC and common audio codecs; everything else uses HLS.
public enum PlaybackPlanner {
    private static let directContainers: Set<String> = ["mp4", "m4v", "mov"]
    private static let audioContainers: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "mp4", "m4v", "mov"]
    private static let directVideoCodecs: Set<String> = ["h264", "hevc"]
    private static let directAudioCodecs: Set<String> = ["aac", "mp3", "ac3", "eac3", "alac"]

    /// Detail screens must not present the player's safe fallback as a probe result.
    public static func expectedMode(for info: TechnicalInfo) -> PlaybackMode? {
        guard info.probeState == "ok", let summary = info.summary,
              summary.videoCodec?.trimmedNonEmpty != nil || summary.audioCodec?.trimmedNonEmpty != nil
        else { return nil }
        let plan = plan(for: info)
        return plan.reason == .probeUnavailable ? nil : plan.mode
    }

    public static func plan(for technicalInfo: TechnicalInfo?) -> PlaybackPlan {
        guard let summary = technicalInfo?.summary,
              let container = summary.container?.trimmedNonEmpty
        else {
            return PlaybackPlan(mode: .hls, reason: .probeUnavailable)
        }
        let tokens = container
            .lowercased()
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let video = summary.videoCodec?.lowercased().trimmedNonEmpty
        let audio = summary.audioCodec?.lowercased().trimmedNonEmpty

        if video == nil, audio != nil {
            if tokens.contains(where: audioContainers.contains) {
                return PlaybackPlan(mode: .direct, reason: .directSupported)
            }
            return PlaybackPlan(mode: .hls, reason: .containerUnsupported)
        }
        guard let video else {
            return PlaybackPlan(mode: .hls, reason: .codecUnsupported)
        }
        guard tokens.contains(where: directContainers.contains) else {
            return PlaybackPlan(mode: .hls, reason: .containerUnsupported)
        }
        guard directVideoCodecs.contains(video) else {
            return PlaybackPlan(mode: .hls, reason: .codecUnsupported)
        }
        if let audio, !directAudioCodecs.contains(audio) {
            return PlaybackPlan(mode: .hls, reason: .codecUnsupported)
        }
        if video == "h264", isHighBitDepth(summary.videoPixFmt) {
            return PlaybackPlan(mode: .hls, reason: .highBitDepth)
        }
        return PlaybackPlan(mode: .direct, reason: .directSupported)
    }

    /// Saved resume position worth resuming; completed or zero positions
    /// start from the beginning.
    public static func resumePosition(from state: PlaybackState?, knownDuration: Double? = nil) -> Double {
        guard let state, !state.completed,
              state.positionSeconds.isFinite, state.positionSeconds > 0
        else { return 0 }
        if let duration = knownDuration, duration.isFinite, duration > 0 {
            return min(state.positionSeconds, duration)
        }
        return state.positionSeconds
    }

    private static func isHighBitDepth(_ pixFmt: String?) -> Bool {
        guard let fmt = pixFmt?.lowercased() else { return false }
        let markers = ["10le", "12le", "10be", "12be", "p010", "p012", "p016"]
        return markers.contains { fmt.contains($0) }
    }
}
