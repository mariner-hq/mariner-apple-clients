import Foundation
import MarinerKit

/// Pure row adapter for the macOS downloads manager. Shared `DownloadRowState`
/// owns server/device phases, playability validation and action policy; this
/// adapter only binds the Mac handler presence and view-friendly derived flags.
/// Views render the state and send intents to the shared account-scoped store.
struct MacDownloadRowModel: Equatable, Sendable {
    let download: DownloadItem
    let state: DownloadRowState
    let metadata: LocalItemMetadata?
    let hasPlayHandler: Bool
    let isBusy: Bool

    init(
        download: DownloadItem,
        isSaved: Bool,
        isBusy: Bool = false,
        hasLocalFile: Bool = true,
        localTransfer: DownloadLocalTransfer? = nil,
        playbackValidation: DownloadPlaybackValidation = .notChecked,
        hasPlayHandler: Bool = true,
        metadata: LocalItemMetadata? = nil
    ) {
        self.download = download
        self.isBusy = isBusy
        self.metadata = metadata
        self.hasPlayHandler = hasPlayHandler
        state = DownloadRowState(
            download: download,
            isSaved: isSaved,
            hasLocalFile: hasLocalFile,
            isBusy: isBusy,
            localTransfer: localTransfer,
            playbackValidation: playbackValidation
        )
    }

    var artPath: String? {
        metadata?.cardArtworkPath
    }

    var device: DownloadDevicePhase { state.device }
    var playbackValidation: DownloadPlaybackValidation { state.playbackValidation }
    var isSaved: Bool {
        if case .saved = state.device { return true }
        return false
    }
    var isSaving: Bool {
        if case .saving = state.device { return true }
        return false
    }
    var canPlayOffline: Bool { state.canPlayOffline && hasPlayHandler }
    var canSaveLocally: Bool { state.canSaveToDevice }
    var canCancel: Bool { state.canCancelServerPreparation }
    var canRetry: Bool { state.canRetryServerPreparation }
    var canCancelLocalTransfer: Bool { state.canCancelLocalTransfer }
    var canRetryLocalTransfer: Bool { state.canRetryLocalTransfer }
    var canRetryPlaybackValidation: Bool { state.canRetryPlaybackValidation }
    var canDelete: Bool { state.canDelete }
    var showsPlaybackGuidance: Bool { state.showsPlaybackGuidance }
    var showsServerProgress: Bool {
        download.isActive && !download.isAwaitingPlayback
    }
    var showsSaveProgress: Bool { isSaving }
}

/// Pure formatting and status derivations shared by the downloads view and
/// tests.
enum MacDownloadsPresentation {
    static func serverStatusText(
        for download: DownloadItem,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        MacMediaFormatting.metadataLine(
            [strings.login.server, strings.downloadStatus(download.status)],
            locale: locale
        )
    }

    static func metadataText(
        for download: DownloadItem,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        var parts: [String] = []
        let tier = download.tierName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tier.isEmpty { parts.append(tier.uppercased()) }
        if !download.formatLabel.isEmpty { parts.append(download.formatLabel) }
        parts.append(
            download.hasFinalSize
                ? download.byteCountText
                : strings.downloadEstimatedSize(download.byteCountText)
        )
        if let device = download.deviceLabel?.trimmedNonEmpty {
            parts.append(device)
        }
        if download.isReady {
            if let expiry = download.readyExpiryDate {
                parts.append(strings.downloadExpiresOn(expiryText(expiry, locale: locale)))
            } else {
                parts.append(strings.downloads.noExpiry)
            }
        }
        return MacMediaFormatting.metadataLine(parts, locale: locale)
    }

    static func expiryText(_ date: Date, locale: Locale) -> String {
        date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)
        )
    }

    static func progressFraction(_ download: DownloadItem) -> Double? {
        if let percent = download.progress?.percent {
            return max(0, min(1, percent / 100))
        }
        if let done = download.progress?.done,
           let total = download.progress?.total,
           total > 0 {
            return max(0, min(1, Double(done) / Double(total)))
        }
        return nil
    }

    static func symbol(for model: MacDownloadRowModel) -> String {
        switch model.state.device {
        case .saved:
            switch model.playbackValidation {
            case .unsupported, .failed: return "exclamationmark.triangle.fill"
            case .checking: return "hourglass"
            case .notChecked, .playable: return "checkmark.circle.fill"
            }
        case .saving: return "arrow.down.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        case .notOnDevice:
            switch model.download.status {
            case "ready": return "arrow.down.circle.fill"
            case "failed": return "exclamationmark.triangle.fill"
            case "cancelled": return "xmark.circle.fill"
            case "waiting": return "clock.fill"
            default: return "arrow.down.circle"
            }
        }
    }

    static func statusTint(for download: DownloadItem) -> MacDownloadStatusTint {
        if download.isFailed { return .error }
        if download.isAwaitingPlayback { return .warning }
        return .accent
    }

    static func actionAccessibilityLabel(_ action: String, title: String) -> String {
        "\(action), \(title)"
    }
}

/// Semantic palette role resolved by the view so this pure model remains free
/// of SwiftUI colour values.
enum MacDownloadStatusTint: String, Equatable, Sendable {
    case accent
    case warning
    case error
}
