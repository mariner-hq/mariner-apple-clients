import MarinerKit
import SwiftUI

/// Original file save, export and local playability guidance inside download
/// options. The presenting view owns store calls and temporary-file cleanup.
struct DownloadOriginalSectionView: View {
    @MarinerStrings private var strings
    @Environment(\.locale) private var locale
    let original: DownloadOriginal
    let storedItem: DownloadItem?
    let savedItem: DownloadItem?
    let savedURL: URL?
    let transfer: DownloadLocalTransfer?
    let playbackValidation: DownloadPlaybackValidation
    let isStagingExport: Bool
    let exportErrorMessage: String?
    let title: String
    let onSave: () -> Void
    let onCancelSave: (DownloadItem) -> Void
    let onExport: () -> Void
    let onCancelExport: () -> Void
    let onViewDownloads: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            Text(strings.downloads.deviceStageLabel)
                .font(MarinerTypography.captionSemibold)
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
            if let savedItem, savedURL != nil {
                originalSavedCard(savedItem)
            } else if let transfer, transfer.phase == .saving {
                originalProgressCard(transfer, item: storedItem)
            } else if let transfer, transfer.phase == .failed {
                originalFailureCard(
                    message: transfer.message ?? strings.downloads.transferFailed
                )
            } else if let transfer, transfer.phase == .cancelled {
                originalCancelledCard()
            } else {
                Button(action: onSave) {
                    Label(strings.downloads.saveOriginal, systemImage: "arrow.down.circle.fill")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityLabel(strings.downloads.saveOriginal)
            }
            if savedItem == nil || savedURL == nil {
                Divider()
                    .overlay(MarinerPalette.outlineVariant.opacity(0.35))
                originalExportControls
            }
        }
        .padding(MarinerSpacing.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private func originalSavedCard(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.originalSaved)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
            }
            originalSavedValidationStatus()
            Text(strings.downloads.findInDownloads)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            originalExportControls
            Button(strings.downloads.viewDownloads, action: onViewDownloads)
                .buttonStyle(PrimaryButtonStyle())
            Button(strings.common.close, action: onClose)
                .buttonStyle(SecondaryButtonStyle())
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func originalSavedValidationStatus() -> some View {
        switch playbackValidation {
        case .checking:
            HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.checkingPlayback)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .unsupported:
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MarinerPalette.warning)
                        .accessibilityHidden(true)
                    Text(strings.downloads.playbackUnsupported)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(strings.downloads.originalUnsupportedGuidance)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failed:
            Text(strings.downloads.playbackCheckFailed)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
        case .notChecked, .playable:
            EmptyView()
        }
    }

    @ViewBuilder
    private var originalExportControls: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            if isStagingExport {
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                        .accessibilityHidden(true)
                    Text(strings.downloads.preparingOriginal)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(strings.downloads.cancel, action: onCancelExport)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .frame(minHeight: 44)
                        .accessibilityLabel("\(strings.downloads.cancel), \(title)")
                }
            } else {
                Button(action: onExport) {
                    Label(strings.downloads.exportOriginal, systemImage: "square.and.arrow.up")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel(strings.downloads.exportOriginal)
                Text(strings.downloads.exportOriginalNote)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let exportErrorMessage {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.downloads.originalFailed)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.error)
                    Text(exportErrorMessage)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func originalProgressCard(
        _ transfer: DownloadLocalTransfer,
        item: DownloadItem?
    ) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.savingOriginal)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
            }
            transferProgress(transfer)
            if let item {
                Button {
                    onCancelSave(item)
                } label: {
                    Label(strings.downloads.cancelSave, systemImage: "xmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel("\(strings.downloads.cancelSave), \(title)")
            }
        }
    }

    private func originalFailureCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.downloads.originalFailed)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.error)
                Text(message)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: onSave) {
                Label(strings.downloads.retrySave, systemImage: "arrow.clockwise")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityLabel("\(strings.downloads.retrySave), \(title)")
        }
    }

    private func originalCancelledCard() -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.downloads.saveCancelled)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onSave) {
                Label(strings.downloads.saveOriginal, systemImage: "arrow.down.circle.fill")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityLabel(strings.downloads.saveOriginal)
        }
    }

    @ViewBuilder
    private func transferProgress(_ transfer: DownloadLocalTransfer) -> some View {
        if let fraction = transfer.fraction, let expected = transfer.expectedBytes {
            let progressText = strings.downloadBytesProgress(
                received: byteText(transfer.receivedBytes),
                expected: byteText(expected)
            )
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: fraction)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.localProgressLabel)
                    .accessibilityValue(percentText(fraction))
                Text(progressText)
                    .font(MarinerTypography.caption.monospacedDigit())
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.downloads.localProgressLabel)
                Text(strings.downloadBytesReceived(byteText(transfer.receivedBytes)))
                    .font(MarinerTypography.caption.monospacedDigit())
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    private func percentText(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}
