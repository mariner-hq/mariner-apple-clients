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
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void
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
                statusIcon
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
                    model.device == .saved
                        ? MarinerPalette.accent.opacity(0.45)
                        : MarinerPalette.outlineVariant.opacity(0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }

    private var statusIcon: some View {
        Image(systemName: MacDownloadsPresentation.symbol(for: model))
            .font(MarinerTypography.iconTitle2)
            .foregroundStyle(tint)
            .frame(width: 42, height: 42)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(tint.opacity(0.12))
            )
            .accessibilityHidden(true)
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
        } else if model.showsSaveProgress {
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityHidden(true)
                Text(strings.downloads.saving)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
