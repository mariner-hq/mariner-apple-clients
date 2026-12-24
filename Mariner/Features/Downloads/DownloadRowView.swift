import MarinerKit
import SwiftUI

/// One server preparation or saved offline row. It owns its metadata lookup
/// so late exact-ID enrichment updates artwork and management actions inside
/// the row's own observation scope.
struct DownloadRowView: View {
    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var session
    @Environment(HomeStore.self) private var homeStore: HomeStore?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    let download: DownloadItem
    let client: MarinerClient
    let store: DownloadsStore
    let singleColumn: Bool
    let isDeleting: Bool
    let allowsExport: Bool
    let export: SavedOriginalExport
    let onRequestDelete: (DownloadItem) -> Void

    private var localURL: URL? {
        store.localURL(for: download.mediaItemId, downloadID: download.id)
    }

    private var existingMetadata: LocalItemMetadata? {
        let fallback = homeStore?.localItemMetadata(for: download.mediaItemId)
        if let enrichment = session.itemEnrichment {
            return enrichment.metadata(for: download.mediaItemId, fallback: fallback)
        }
        return fallback
    }

    private var rowState: DownloadRowState {
        DownloadRowState(
            download: download,
            isSaved: store.isSaved(download),
            hasLocalFile: localURL != nil,
            isBusy: busy,
            localTransfer: store.localTransfers[download.id],
            playbackValidation: store.playbackValidationState(for: download)
        )
    }

    private var busy: Bool {
        store.busyIds.contains(download.id) || isDeleting
    }

    var body: some View {
        let state = rowState
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            HStack(alignment: singleColumn ? .center : .top, spacing: MarinerSpacing.md) {
                DownloadRowArtworkView(
                    state: state,
                    artPath: existingMetadata?.cardArtworkPath,
                    client: client,
                    compact: singleColumn
                )
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(download.title)
                        .font(MarinerTypography.heading)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !singleColumn {
                        stagesAndMetadata(download, state: state)
                    }
                }
            }
            if singleColumn {
                stagesAndMetadata(download, state: state)
            }
            actions(download: download, state: state)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    MarinerPalette.accent.opacity(state.canPlayOffline ? 0.12 : 0),
                    .clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .modifier(ArtworkFrame())
        .contextMenu {
            if state.canExportOriginal, let token = store.localCopyToken(for: download) {
                exportButton(download, generation: token)
            }
        }
        .task(id: store.localCopyToken(for: download)) {
            await store.validatePlaybackIfNeeded(for: download)
        }
        .localItemMetadataDemand(itemID: download.mediaItemId, client: client)
    }

    private func stagesAndMetadata(
        _ download: DownloadItem,
        state: DownloadRowState
    ) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            serverStage(download: download, state: state)
            deviceStage(download: download, state: state)
            Text(DownloadRowMetadata.text(for: download, strings: strings, locale: locale))
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func serverStage(download: DownloadItem, state: DownloadRowState) -> some View {
        if !download.isOriginalLocalCopy {
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.downloads.serverStageLabel)
                    .font(MarinerTypography.captionSemibold)
                    .tracking(0.6)
                    .textCase(.uppercase)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                    if state.server == .preparing && state.serverProgress == nil {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.downloads.serverProgressLabel)
                    } else {
                        Image(systemName: state.server.preparationSymbol)
                            .foregroundStyle(state.server.preparationTint)
                            .accessibilityHidden(true)
                    }
                    Text(state.server.statusText(strings: strings))
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(state.server.preparationTint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress = state.serverProgress,
                   state.server == .preparing || state.server == .queued {
                    progressRow(
                        fraction: progress,
                        label: strings.downloads.serverProgressLabel
                    )
                }
                if let detail = state.server.failureDetail(strings: strings) {
                    Text(detail)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func progressRow(fraction: Double, label: String) -> some View {
        HStack(spacing: MarinerSpacing.sm) {
            ProgressView(value: fraction)
                .tint(MarinerPalette.accent)
                .accessibilityLabel(label)
                .accessibilityValue(DownloadRowMetadata.percentText(fraction, locale: locale))
            Text(DownloadRowMetadata.percentText(fraction, locale: locale))
                .font(MarinerTypography.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.textMuted)
        }
    }

    @ViewBuilder
    private func deviceStage(download: DownloadItem, state: DownloadRowState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(strings.downloads.deviceStageLabel)
                .font(MarinerTypography.captionSemibold)
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            switch state.device {
            case .saved:
                statusLine(
                    symbol: "checkmark.circle.fill",
                    text: strings.downloads.savedOnDevice,
                    tint: MarinerPalette.accent
                )
                playbackStatus(download: download, state: state)
            case let .saving(transfer):
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(MarinerPalette.accent)
                        .accessibilityHidden(true)
                    Text(strings.downloads.savingToDevice)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let fraction = transfer.fraction, let expected = transfer.expectedBytes {
                    let progressText = strings.downloadBytesProgress(
                        received: DownloadRowMetadata.byteText(transfer.receivedBytes, locale: locale),
                        expected: DownloadRowMetadata.byteText(expected, locale: locale)
                    )
                    HStack(spacing: MarinerSpacing.sm) {
                        ProgressView(value: fraction)
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.downloads.localProgressLabel)
                            .accessibilityValue(DownloadRowMetadata.percentText(fraction, locale: locale))
                        Text(progressText)
                            .font(MarinerTypography.caption.monospacedDigit())
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: MarinerSpacing.sm) {
                        ProgressView()
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.downloads.localProgressLabel)
                        Text(
                            strings.downloadBytesReceived(DownloadRowMetadata.byteText(transfer.receivedBytes, locale: locale))
                        )
                        .font(MarinerTypography.caption.monospacedDigit())
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case let .failed(transfer):
                statusLine(
                    symbol: "exclamationmark.triangle.fill",
                    text: strings.downloads.transferFailed,
                    tint: MarinerPalette.error
                )
                if let message = transfer.message, message != strings.downloads.transferFailed {
                    Text(message)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case let .cancelled(transfer):
                statusLine(
                    symbol: "xmark.circle.fill",
                    text: strings.downloads.saveCancelled,
                    tint: MarinerPalette.textMuted
                )
                if let message = transfer.message, message != strings.downloads.saveCancelled {
                    Text(message)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .notOnDevice:
                statusLine(
                    symbol: "iphone",
                    text: strings.downloads.notOnDevice,
                    tint: MarinerPalette.textMuted
                )
            }
        }
    }

    @ViewBuilder
    private func playbackStatus(download: DownloadItem, state: DownloadRowState) -> some View {
        switch state.playbackValidation {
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
                statusLine(
                    symbol: "exclamationmark.triangle.fill",
                    text: strings.downloads.playbackUnsupported,
                    tint: MarinerPalette.warning
                )
                Text(
                    download.isOriginalLocalCopy
                        ? strings.downloads.originalUnsupportedGuidance
                        : strings.downloads.copyUnsupportedGuidance
                )
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .failed:
            statusLine(
                symbol: "exclamationmark.triangle.fill",
                text: strings.downloads.playbackCheckFailed,
                tint: MarinerPalette.error
            )
        case .notChecked, .playable:
            EmptyView()
        }
    }

    private func statusLine(symbol: String, text: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(MarinerTypography.footnote)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func actions(
        download: DownloadItem,
        state: DownloadRowState
    ) -> some View {
        if isDeleting {
            HStack(spacing: 8) {
                ProgressView().tint(MarinerPalette.accent)
                Text(strings.downloads.deleting)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .frame(minHeight: 44)
        } else {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                if state.canPlayOffline {
                    NavigationLink {
                        PlayerRouteLauncher(
                            itemId: download.mediaItemId,
                            client: client,
                            downloadID: download.id
                        )
                    } label: {
                        MediaActionLabel(
                            title: strings.downloads.playOffline,
                            symbol: "play.fill"
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(strings.downloads.playOffline), \(download.title)")
                } else if state.canRetryPlaybackValidation {
                    primaryAction(
                        title: strings.downloads.retryPlaybackCheck,
                        symbol: "arrow.clockwise",
                        accessibilityLabel: "\(strings.downloads.retryPlaybackCheck), \(download.title)"
                    ) {
                        Task { await store.retryPlaybackValidation(for: download) }
                    }
                    .disabled(busy)
                } else if state.canRetryLocalTransfer {
                    primaryAction(
                        title: strings.downloads.retrySave,
                        symbol: "arrow.clockwise",
                        accessibilityLabel: "\(strings.downloads.retrySave), \(download.title)"
                    ) {
                        Task { await store.save(download, client: client) }
                    }
                    .disabled(busy)
                } else if state.canSaveToDevice {
                    primaryAction(
                        title: strings.downloads.saveToDevice,
                        symbol: "arrow.down.circle.fill",
                        accessibilityLabel: "\(strings.downloads.saveToDevice), \(download.title)"
                    ) {
                        Task { await store.save(download, client: client) }
                    }
                    .disabled(busy)
                } else if state.canRetryServerPreparation {
                    primaryAction(
                        title: strings.downloads.retry,
                        symbol: "arrow.clockwise",
                        accessibilityLabel: "\(strings.downloads.retry), \(download.title)"
                    ) {
                        Task { await store.retry(download, client: client) }
                    }
                    .disabled(busy)
                }
                if state.canExportOriginal, let token = store.localCopyToken(for: download) {
                    exportStatus(download, generation: token)
                    if state.showsPlaybackGuidance {
                        exportButton(download, generation: token)
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
                secondaryActions(download: download, state: state)
            }
        }
    }

    private func primaryAction(
        title: String,
        symbol: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    private func secondaryActions(
        download: DownloadItem,
        state: DownloadRowState
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MarinerSpacing.md) {
                secondaryActionButtons(download: download, state: state)
            }
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                secondaryActionButtons(download: download, state: state)
            }
        }
    }

    @ViewBuilder
    private func secondaryActionButtons(
        download: DownloadItem,
        state: DownloadRowState
    ) -> some View {
        if state.canCancelLocalTransfer {
            Button {
                store.cancelSave(download)
            } label: {
                Label(strings.downloads.cancelSave, systemImage: "xmark.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(busy)
            .accessibilityLabel("\(strings.downloads.cancelSave), \(download.title)")
        }
        if state.canExportOriginal, !state.showsPlaybackGuidance,
           let token = store.localCopyToken(for: download) {
            exportButton(download, generation: token)
                .buttonStyle(SecondaryButtonStyle())
        }
        if state.canCancelServerPreparation {
            Button {
                Task { await store.cancel(download, client: client) }
            } label: {
                Label(strings.downloads.cancelPreparation, systemImage: "xmark.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(busy)
            .accessibilityLabel("\(strings.downloads.cancelPreparation), \(download.title)")
        }
        if state.canDelete {
            Button(strings.downloads.delete) {
                onRequestDelete(download)
            }
            .font(MarinerTypography.footnoteSemibold)
            .foregroundStyle(MarinerPalette.error)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .disabled(busy || exporting(download))
            .accessibilityLabel("\(strings.downloads.delete), \(download.title)")
        }
    }

    private func exporting(_ download: DownloadItem) -> Bool {
        guard let token = store.localCopyToken(for: download) else { return false }
        return export.preparing(token)
    }

    @ViewBuilder
    private func exportStatus(_ download: DownloadItem, generation: String) -> some View {
        if export.preparing(generation) {
            let status = strings.downloads.copyingExport
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView().tint(MarinerPalette.accent).accessibilityHidden(true)
                Text(status)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(status), \(download.title)")
            }
            .onAppear { AccessibilityNotification.Announcement("\(status), \(download.title)").post() }
        } else if let failure = export.failure(generation) {
            let message = "\(strings.downloads.exportFailed) \(failure)"
            Text(message)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(message), \(download.title)")
                .onAppear { AccessibilityNotification.Announcement("\(message), \(download.title)").post() }
        } else {
            Text(strings.downloads.exportOriginalNote)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func exportButton(_ download: DownloadItem, generation: String) -> some View {
        let preparing = export.preparing(generation)
        let action = export.failure(generation) == nil ? strings.downloads.exportOriginal : strings.downloads.retryExport
        let label = preparing ? strings.downloads.cancelExport : action
        return Button {
            guard allowsExport, !isDeleting else { return }
            if preparing {
                export.cancel(generation)
            } else {
                export.start(download, generation: generation, in: store)
            }
        } label: {
            Label(label, systemImage: preparing ? "xmark.circle" : "square.and.arrow.up")
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!allowsExport || (export.busy && !preparing))
        .accessibilityLabel("\(label), \(download.title)")
        .accessibilityHint(preparing ? "" : strings.downloads.exportOriginalNote)
    }
}
