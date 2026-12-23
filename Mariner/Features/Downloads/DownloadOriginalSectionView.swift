import MarinerKit
import SwiftUI

/// Original file save, export and local playability guidance inside download
/// options. The presenting view owns store calls and temporary-file cleanup.
struct DownloadOriginalSectionView: View {
    @MarinerStrings private var strings
    @Environment(\.locale) private var locale
    let storedItem: DownloadItem?
    let savedItem: DownloadItem?
    let savedURL: URL?
    let transfer: DownloadLocalTransfer?
    let playbackValidation: DownloadPlaybackValidation
    let isStagingExport: Bool
    let exportTransfer: DownloadLocalTransfer?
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
            if savedURL == nil, transfer?.phase != .saving {
                explanation(strings.downloads.offlineOriginalNote)
            }
            if let savedItem, savedURL != nil {
                originalSavedCard(savedItem)
            } else if let transfer, transfer.phase == .saving {
                originalProgressCard(transfer, item: storedItem)
            } else if let transfer, transfer.phase == .failed {
                originalFailureCard(
                    message: transfer.message ?? strings.downloads.transferFailed
                )
            } else {
                if transfer?.phase == .cancelled {
                    explanation(strings.downloads.saveCancelled)
                }
                Button(action: onSave) {
                    Label(strings.downloads.saveOriginal, systemImage: "arrow.down.circle.fill")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isStagingExport)
                .accessibilityLabel("\(strings.downloads.saveOriginal), \(title)")
                .accessibilityHint(strings.downloads.offlineOriginalNote)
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
                .disabled(isStagingExport)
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

    private func explanation(_ message: String) -> some View {
        Text(message)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var exportStatus: String {
        guard let exportTransfer else { return strings.downloads.copyingExport }
        return exportTransfer.fraction == 1
            ? strings.downloads.checkingExport : strings.downloads.preparingOriginal
    }

    private var originalExportControls: some View {
        let note = savedURL == nil ? strings.downloads.shareDownloadNote : strings.downloads.exportOriginalNote
        let action = exportErrorMessage == nil ? strings.downloads.shareOriginal : strings.downloads.retryExport
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            if isStagingExport {
                Text(exportStatus)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(exportStatus), \(title)")
                    .onAppear { AccessibilityNotification.Announcement(exportStatus).post() }
                if let exportTransfer, exportTransfer.fraction != 1 {
                    transferProgress(exportTransfer, label: strings.downloads.shareOriginal)
                } else {
                    ProgressView()
                        .tint(MarinerPalette.accent)
                        .accessibilityHidden(true)
                }
                Button(strings.downloads.cancelExport, action: onCancelExport)
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityLabel("\(strings.downloads.cancelExport), \(title)")
            } else {
                explanation(note)
                if let exportErrorMessage {
                    Text("\(strings.downloads.exportFailed) \(exportErrorMessage)")
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .onAppear {
                            AccessibilityNotification.Announcement(strings.downloads.exportFailed).post()
                        }
                }
                Button(action: onExport) {
                    Label(action, systemImage: "square.and.arrow.up")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(transfer?.phase == .saving)
                .accessibilityLabel("\(action), \(title)")
                .accessibilityHint(note)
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
            transferProgress(transfer, label: strings.downloads.localProgressLabel)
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
            .disabled(isStagingExport)
            .accessibilityLabel("\(strings.downloads.retrySave), \(title)")
        }
    }

    @ViewBuilder
    private func transferProgress(_ transfer: DownloadLocalTransfer, label: String) -> some View {
        if let fraction = transfer.fraction, let expected = transfer.expectedBytes {
            let progressText = strings.downloadBytesProgress(
                received: byteText(transfer.receivedBytes),
                expected: byteText(expected)
            )
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: fraction)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel("\(label), \(title)")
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
                    .accessibilityLabel("\(label), \(title)")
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
