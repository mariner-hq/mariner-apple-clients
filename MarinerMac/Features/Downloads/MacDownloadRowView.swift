import MarinerKit
import SwiftUI

/// One prepared-copy or saved-copy row in the macOS downloads manager. Server
/// preparation status and device availability are presented separately so the
/// row never claims a copy is local before the store validated and saved it.
struct MacDownloadRowView: View {
    @MarinerStrings private var strings
    let model: MacDownloadRowModel
    let isDeleting: Bool
    let onPlay: () -> Void
    let onSave: () -> Void
    let onCancelSave: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onCheckAgain: () -> Void
    let onDelete: () -> Void
    var client: MarinerClient? = nil
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    private var download: DownloadItem { model.download }

    /// Server job diagnostics are untrusted preparation text. A failed server
    /// copy gets typed localized guidance instead of echoing that raw text.
    static func failureGuidance(for download: DownloadItem, strings: AppStrings) -> String? {
        guard download.status == "failed" else { return nil }
        return strings.errors.downloadPreparationFailed
    }

    private var tint: Color {
        switch MacDownloadsPresentation.statusTint(for: download) {
        case .accent: MarinerPalette.accent
        case .warning: MarinerPalette.warning
        case .error: MarinerPalette.error
        }
    }

    private var iconTint: Color {
        if model.isSaved {
            switch model.playbackValidation {
            case .unsupported: return MarinerPalette.warning
            case .failed: return MarinerPalette.error
            case .checking, .notChecked, .playable: break
            }
        }
        return tint
    }

    private var isSaved: Bool { model.isSaved }

    private var serverStatus: String {
        MacDownloadsPresentation.serverStatusText(
            for: download,
            strings: strings,
            locale: locale
        )
    }

    private var metadata: String {
        MacDownloadsPresentation.metadataText(
            for: download,
            strings: strings,
            locale: locale
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.ten) {
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                leadingArtwork
                VStack(alignment: .leading, spacing: 3) {
                    Text(download.title)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !serverStatus.isEmpty {
                        Text(serverStatus)
                            .font(MarinerTypography.captionSemibold)
                            .foregroundStyle(tint)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !metadata.isEmpty {
                        Text(metadata)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if download.isAwaitingPlayback {
                        Text(strings.downloads.waitingForPlayback)
                            .font(MarinerTypography.captionSemibold)
                            .foregroundStyle(MarinerPalette.warning)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let failureGuidance = Self.failureGuidance(for: download, strings: strings) {
                        Text(failureGuidance)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.error)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    playbackValidationGuidance
                    localTransferGuidance
                }
                Spacer(minLength: 0)
            }

            progressSection
            actionSection
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    isSaved
                        ? MarinerPalette.accent.opacity(0.45)
                        : MarinerPalette.outlineVariant.opacity(0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }

    @ViewBuilder
    private var leadingArtwork: some View {
        if let client, let artPath = model.artPath {
            ZStack(alignment: .bottomLeading) {
                MacArtwork(client: client, path: artPath, rendition: .thumbnail)
                    .frame(width: 52, height: 78)
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: MarinerRadius.small,
                            style: .continuous
                        )
                    )
                Image(systemName: MacDownloadsPresentation.symbol(for: model))
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(iconTint)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(MarinerPalette.surfaceContainerHigh.opacity(0.92))
                    )
                    .padding(4)
                    .accessibilityHidden(true)
            }
            .frame(width: 52, height: 78)
            .accessibilityHidden(true)
        } else {
            statusIcon
        }
    }

    private var statusIcon: some View {
        Image(systemName: MacDownloadsPresentation.symbol(for: model))
            .font(MarinerTypography.iconTitle2)
            .foregroundStyle(iconTint)
            .frame(width: 42, height: 42)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(iconTint.opacity(0.12))
            )
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var playbackValidationGuidance: some View {
        switch model.playbackValidation {
        case .checking:
            HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.checkingPlayback)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .unsupported:
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: MarinerSpacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MarinerPalette.warning)
                        .accessibilityHidden(true)
                    Text(strings.downloads.playbackUnsupported)
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.warning)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(
                    download.isOriginalLocalCopy
                        ? strings.downloads.originalUnsupportedGuidance
                        : strings.downloads.copyUnsupportedGuidance
                )
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .failed:
            Text(strings.downloads.playbackCheckFailed)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.error)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        case .notChecked, .playable:
            EmptyView()
        }
    }

    @ViewBuilder
    private var localTransferGuidance: some View {
        switch model.device {
        case let .failed(transfer):
            VStack(alignment: .leading, spacing: 3) {
                Text(strings.downloads.transferFailed)
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = transfer.message, message != strings.downloads.transferFailed {
                    Text(message)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .cancelled:
            Text(strings.downloads.saveCancelled)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        case .saved, .saving, .notOnDevice:
            EmptyView()
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        if isDeleting {
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.deleting)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44, alignment: .leading)
        } else if model.showsServerProgress {
            if let fraction = MacDownloadsPresentation.progressFraction(download) {
                ProgressView(value: fraction)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.progressLabel)
            } else {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.progressLabel)
            }
        } else if case let .saving(transfer) = model.device {
            localTransferProgress(transfer)
        }
    }

    private func localTransferProgress(_ transfer: DownloadLocalTransfer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction = transfer.fraction {
                ProgressView(value: fraction)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.localProgressLabel)
                    .accessibilityValue(percentText(fraction))
            } else {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.localProgressLabel)
            }
            Text(transferText(transfer))
                .font(MarinerTypography.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func transferText(_ transfer: DownloadLocalTransfer) -> String {
        if let expected = transfer.expectedBytes {
            return strings.downloadBytesProgress(
                received: byteText(transfer.receivedBytes),
                expected: byteText(expected)
            )
        }
        return strings.downloadBytesReceived(byteText(transfer.receivedBytes))
    }

    private func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    private func percentText(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    @ViewBuilder
    private var actionSection: some View {
        if !isDeleting {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    primaryAction
                    secondaryActions
                }
            } else {
                HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                    primaryAction
                    Spacer(minLength: 0)
                    secondaryActions
                }
            }
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if model.canPlayOffline {
            Button(action: onPlay) {
                Label(strings.downloads.playOffline, systemImage: "play.fill")
            }
            .buttonStyle(MacDownloadsPrimaryButtonStyle())
            .disabled(model.isBusy)
            .accessibilityLabel(actionLabel(strings.downloads.playOffline))
            .help(actionLabel(strings.downloads.playOffline))
        } else if model.canRetryPlaybackValidation {
            Button(action: onCheckAgain) {
                Label(strings.downloads.retryPlaybackCheck, systemImage: "arrow.clockwise")
            }
            .buttonStyle(MacDownloadsPrimaryButtonStyle())
            .disabled(model.isBusy)
            .accessibilityLabel(actionLabel(strings.downloads.retryPlaybackCheck))
            .help(actionLabel(strings.downloads.retryPlaybackCheck))
        } else if model.canRetryLocalTransfer {
            Button(action: onSave) {
                Label(strings.downloads.retrySave, systemImage: "arrow.clockwise")
            }
            .buttonStyle(MacDownloadsPrimaryButtonStyle())
            .disabled(model.isBusy)
            .accessibilityLabel(actionLabel(strings.downloads.retrySave))
            .help(actionLabel(strings.downloads.retrySave))
        } else if model.canSaveLocally {
            Button(action: onSave) {
                Label(strings.downloads.download, systemImage: "arrow.down.circle")
            }
            .buttonStyle(MacDownloadsPrimaryButtonStyle())
            .disabled(model.isBusy)
            .accessibilityLabel(actionLabel(strings.downloads.download))
            .help(actionLabel(strings.downloads.download))
        }
    }

    @ViewBuilder
    private var secondaryActions: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                secondaryActionButtons
            }
        } else {
            HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                secondaryActionButtons
            }
        }
    }

    @ViewBuilder
    private var secondaryActionButtons: some View {
        if model.canCancel {
            Button(strings.downloads.cancel, action: onCancel)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(model.isBusy)
                .accessibilityLabel(actionLabel(strings.downloads.cancel))
                .help(actionLabel(strings.downloads.cancel))
        }
        if model.canCancelLocalTransfer {
            Button(strings.downloads.cancelSave, action: onCancelSave)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .accessibilityLabel(actionLabel(strings.downloads.cancelSave))
                .help(actionLabel(strings.downloads.cancelSave))
        }
        if model.canRetry {
            Button(strings.downloads.retry, action: onRetry)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(model.isBusy)
                .accessibilityLabel(actionLabel(strings.downloads.retry))
                .help(actionLabel(strings.downloads.retry))
        }
        if model.canDelete {
            Button(strings.downloads.delete, action: onDelete)
                .buttonStyle(MacDownloadsDestructiveButtonStyle())
                .disabled(model.isBusy)
                .accessibilityLabel(actionLabel(strings.downloads.delete))
                .help(actionLabel(strings.downloads.delete))
        }
    }

    private func actionLabel(_ action: String) -> String {
        MacDownloadsPresentation.actionAccessibilityLabel(action, title: download.title)
    }
}
