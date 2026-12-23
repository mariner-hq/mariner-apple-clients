import Foundation

/// Transfer tuning for device-side downloads. The stall timeout measures time
/// without any received bytes, so a slow but progressing transfer is never
/// treated as stalled. Progress updates are coalesced separately from byte
/// writes.
public struct DownloadTransferPolicy: Sendable, Equatable {
    public var stallTimeout: Duration
    public var progressInterval: Duration

    public init(
        stallTimeout: Duration = .seconds(30),
        progressInterval: Duration = .milliseconds(250)
    ) {
        self.stallTimeout = stallTimeout
        self.progressInterval = progressInterval
    }

    public static let standard = DownloadTransferPolicy()
}

/// Typed transfer failures that are not server responses or transport errors.
public enum DownloadTransferError: Error, Sendable, Equatable, LocalizedError {
    case stalled
    case storageFull
    case localStorageFailed

    public var errorDescription: String? {
        let strings = AppLanguage.strings.downloads
        switch self {
        case .stalled:
            return strings.transferStalled
        case .storageFull:
            return strings.storageFull
        case .localStorageFailed:
            return strings.localStorageFailed
        }
    }
}

/// Observable device-side save state for one download id. It is separate from
/// the server's preparation status so a prepared copy on the server is never
/// presented as installed on this device.
public struct DownloadLocalTransfer: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        case saving
        case failed
        case cancelled
    }

    public let phase: Phase
    public let receivedBytes: Int64
    public let expectedBytes: Int64?
    public let message: String?

    public init(
        phase: Phase,
        receivedBytes: Int64 = 0,
        expectedBytes: Int64? = nil,
        message: String? = nil
    ) {
        self.phase = phase
        self.receivedBytes = max(0, receivedBytes)
        self.expectedBytes = expectedBytes.flatMap { $0 > 0 ? $0 : nil }
        self.message = message
    }

    public var fraction: Double? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(expectedBytes)))
    }

    public var hasKnownLength: Bool { fraction != nil }
}

/// Server-side stage derived from the authoritative download record. Failed
/// preparations never carry the raw server diagnostic into presentation; the
/// localized fallback is the only user-facing failure detail.
public enum DownloadServerPhase: Sendable, Equatable {
    case original
    case queued
    case waitingForPlayback
    case preparing
    case ready
    case failed
    case cancelled

    public init?(status: String) {
        switch status {
        case "queued": self = .queued
        case "waiting": self = .waitingForPlayback
        case "preparing": self = .preparing
        case "ready": self = .ready
        case "failed": self = .failed
        case "cancelled": self = .cancelled
        default: return nil
        }
    }

    /// For clients where the viewer starts the device transfer explicitly.
    public func manualSaveGuidance(strings: AppStrings) -> String {
        switch self {
        case .queued, .waitingForPlayback, .preparing: strings.downloads.saveWhenReady
        case .ready: strings.downloads.saveReadyCopy
        case .failed, .cancelled: strings.downloads.retryPreparation
        case .original: strings.downloads.findInDownloads
        }
    }

    public func statusText(strings: AppStrings) -> String {
        switch self {
        case .original: strings.downloads.original
        case .queued: strings.downloads.serverQueued
        case .waitingForPlayback: strings.downloads.waitingForPlayback
        case .preparing: strings.downloads.serverPreparing
        case .ready: strings.downloads.serverReady
        case .failed: strings.downloads.serverFailed
        case .cancelled: strings.downloads.serverCancelled
        }
    }

    public func failureDetail(strings: AppStrings) -> String? {
        guard self == .failed else { return nil }
        return strings.downloads.serverFailedFallback
    }
}

/// Device-side availability derived from the published catalogue and the
/// in-flight local transfer state.
public enum DownloadDevicePhase: Sendable, Equatable {
    case notOnDevice
    case saving(DownloadLocalTransfer)
    case failed(DownloadLocalTransfer)
    case cancelled(DownloadLocalTransfer)
    case saved
}

/// Local playability verdict for a saved file. Bytes and extension alone never
/// enable offline playback; the shared off-main probe publishes a verdict for
/// one specific copy generation.
public enum DownloadPlaybackValidation: Sendable, Equatable {
    case notChecked
    case checking
    case playable
    case unsupported
    case failed
}

/// Pure row state used by the downloads manager and covered without SwiftUI.
/// Server visibility and local installation stay independent.
public struct DownloadRowState: Sendable, Equatable {
    public let server: DownloadServerPhase
    public let device: DownloadDevicePhase
    public let serverProgress: Double?
    public let canCancelServerPreparation: Bool
    public let canRetryServerPreparation: Bool
    public let canSaveToDevice: Bool
    public let canCancelLocalTransfer: Bool
    public let canRetryLocalTransfer: Bool
    public let playbackValidation: DownloadPlaybackValidation
    public let canPlayOffline: Bool
    public let isCheckingOfflinePlayback: Bool
    public let canRetryPlaybackValidation: Bool
    public let canExportOriginal: Bool
    public let showsPlaybackGuidance: Bool
    public let canDelete: Bool

    public init(
        download: DownloadItem,
        isSaved: Bool,
        hasLocalFile: Bool,
        isBusy: Bool = false,
        localTransfer: DownloadLocalTransfer? = nil,
        playbackValidation: DownloadPlaybackValidation = .notChecked
    ) {
        let saved = isSaved && hasLocalFile
        server = download.isOriginalLocalCopy ? .original : DownloadServerPhase(status: download.status) ?? .queued
        switch server {
        case .queued, .preparing, .ready: serverProgress = download.progress?.fraction
        case .original, .waitingForPlayback, .failed, .cancelled: serverProgress = nil
        }

        if saved {
            device = .saved
        } else if let localTransfer {
            switch localTransfer.phase {
            case .saving:
                device = .saving(localTransfer)
            case .failed:
                device = .failed(localTransfer)
            case .cancelled:
                device = .cancelled(localTransfer)
            }
        } else {
            device = .notOnDevice
        }

        let localSaving: Bool
        if case .saving = device {
            localSaving = true
        } else {
            localSaving = false
        }
        let serverActive = download.isActive && !download.isOriginalLocalCopy
        canCancelServerPreparation = serverActive && !isBusy
        canRetryServerPreparation = download.isFailed && !download.isOriginalLocalCopy && !isBusy
        canSaveToDevice = download.isReady && !saved && !isBusy && !localSaving
        canCancelLocalTransfer = localSaving
        if case .failed = device {
            canRetryLocalTransfer = download.isReady && !saved
        } else if case .cancelled = device {
            canRetryLocalTransfer = download.isReady && !saved
        } else {
            canRetryLocalTransfer = false
        }
        self.playbackValidation = saved ? playbackValidation : .notChecked
        canPlayOffline = saved && playbackValidation == .playable
        isCheckingOfflinePlayback = saved && playbackValidation == .checking
        canRetryPlaybackValidation = saved
            && playbackValidation == .failed
            && !isBusy
        canExportOriginal = download.isOriginalLocalCopy && saved && !isBusy
        showsPlaybackGuidance = saved && playbackValidation == .unsupported
        canDelete = !isBusy
    }
}

/// Transient selections for the download options sheet. Keeps defaults tied
/// to the verified recommendation and normalizes picker values after each
/// load without mutating server data.
public struct DownloadOptionsSelection: Sendable, Equatable {
    public var mode: DownloadMode
    public var tier: String?
    public var videoCodec: String?
    public var subtitleTrackId: String?

    public init(
        mode: DownloadMode = .copy,
        tier: String? = nil,
        videoCodec: String? = nil,
        subtitleTrackId: String? = nil
    ) {
        self.mode = mode
        self.tier = tier
        self.videoCodec = videoCodec
        self.subtitleTrackId = subtitleTrackId
    }

    public static func recommendedMode(
        options: DownloadOptions,
        technicalInfo: TechnicalInfo?
    ) -> DownloadMode {
        if options.original == nil { return .copy }
        if options.tiers.isEmpty { return .original }
        return DownloadMode.recommended(for: technicalInfo)
    }

    public mutating func normalize(
        options: DownloadOptions,
        tracks: [SubtitleTrack],
        technicalInfo: TechnicalInfo?,
        selectsRecommendation: Bool = true
    ) {
        if tier == nil || !options.tiers.contains(where: { $0.name == tier }) {
            tier = options.tiers.first(where: { $0.name.lowercased() == "720p" })?.name
                ?? options.tiers.first?.name
        }
        if videoCodec == nil || !options.codecs.contains(where: { $0.videoCodec == videoCodec }) {
            videoCodec = options.codecs.first(where: { $0.videoCodec.lowercased() == "h264" })?.videoCodec
                ?? options.codecs.first?.videoCodec
        }
        let choices = DownloadSubtitleChoice.choices(from: tracks)
        if let subtitleTrackId, !choices.contains(where: { $0.id == subtitleTrackId }) {
            self.subtitleTrackId = nil
        }
        if options.original == nil {
            mode = .copy
        } else if options.tiers.isEmpty {
            mode = .original
        } else if selectsRecommendation {
            mode = Self.recommendedMode(options: options, technicalInfo: technicalInfo)
        }
    }

    public mutating func selectMode(_ mode: DownloadMode, options: DownloadOptions) {
        switch mode {
        case .original:
            guard options.original != nil else { return }
        case .copy:
            guard !options.tiers.isEmpty else { return }
        }
        self.mode = mode
    }

    public func requestTier(in options: DownloadOptions) -> String? {
        options.tiers.first(where: { $0.name == tier })?.name
            ?? options.tiers.first?.name
    }

    public func requestCodec(in options: DownloadOptions) -> String? {
        options.codecs.first(where: { $0.videoCodec == videoCodec })?.videoCodec
            ?? options.codecs.first?.videoCodec
    }

    public func requestSubtitleTrackId(in tracks: [SubtitleTrack]) -> String? {
        guard let subtitleTrackId,
              DownloadSubtitleChoice.choices(from: tracks).contains(where: {
                  $0.id == subtitleTrackId
              })
        else { return nil }
        return subtitleTrackId
    }
}
