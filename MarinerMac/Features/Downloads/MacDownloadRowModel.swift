import Foundation
import MarinerKit

/// Device-side availability of one download row. Kept separate from the
/// server preparation status so a prepared server copy is never shown as
/// already saved on this Mac.
enum MacDownloadDeviceAvailability: String, Equatable, Sendable {
    case saved
    case saving
    case readyToSave
    case unavailable
}

/// Pure row policy for the macOS downloads manager. Views render the state
/// and send intents to the shared account-scoped DownloadsStore.
struct MacDownloadRowModel: Equatable, Sendable {
    let download: DownloadItem
    let device: MacDownloadDeviceAvailability
    let isSaved: Bool
    let isSaving: Bool
    let isBusy: Bool
    let canPlayOffline: Bool
    let canSaveLocally: Bool
    let canCancel: Bool
    let canRetry: Bool
    let canDelete: Bool
    let showsServerProgress: Bool
    let showsSaveProgress: Bool

    init(
        download: DownloadItem,
        isSaved: Bool,
        isSaving: Bool,
        isBusy: Bool,
        hasLocalFile: Bool = true,
        canPlayOfflineHandler: Bool = true
    ) {
        self.download = download
        self.isSaved = isSaved
        self.isSaving = isSaving
        self.isBusy = isBusy
        if isSaved {
            device = .saved
        } else if isSaving {
            device = .saving
        } else if download.isReady {
            device = .readyToSave
        } else {
            device = .unavailable
        }
        canPlayOffline = isSaved && hasLocalFile && canPlayOfflineHandler
        canSaveLocally = download.isReady && !isSaved && !isSaving
        canCancel = download.isActive
        canRetry = download.isFailed
        canDelete = true
        showsServerProgress = download.isActive && !download.isAwaitingPlayback
        showsSaveProgress = isSaving
    }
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
        if model.device == .saved {
            return "checkmark.circle.fill"
        }
        switch model.download.status {
        case "ready": return "arrow.down.circle.fill"
        case "failed": return "exclamationmark.triangle.fill"
        case "cancelled": return "xmark.circle.fill"
        case "waiting": return "clock.fill"
        default: return "arrow.down.circle"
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
