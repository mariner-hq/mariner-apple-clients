import MarinerKit
import SwiftUI

/// Lists server preparations and installed offline copies as two distinct
/// stages, with real progress, cancel/retry controls, explicit original
/// export, and offline playback only after local playability validation.
struct DownloadsView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var pendingDeletion: DownloadItem?
    @State private var deletingId: String?
    @State private var exportStore = DownloadOptionsStore()

    private var savedCount: Int {
        store.items.filter { store.isSaved($0) && localURL(for: $0) != nil }.count
    }

    private var topError: String? {
        guard let error = store.errorMessage else { return nil }
        let localMessages = Set(store.localTransfers.values.compactMap(\.message))
        return localMessages.contains(error) ? nil : error
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .marinerContentWidth()
                .padding(.top, MarinerSpacing.md)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .refreshable {
            await store.refreshIfActive(client: client)
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.downloads.title)
        .task {
            await store.load(client: client)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await store.refreshIfActive(client: client) }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .confirmationDialog(
            strings.downloadDeleteTitle(pendingDeletion?.title ?? ""),
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { presented in
                    if !presented, deletingId == nil { pendingDeletion = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { download in
            Button(strings.downloads.delete, role: .destructive) {
                delete(download)
            }
            Button(strings.downloads.cancel, role: .cancel) {
                pendingDeletion = nil
            }
        } message: { download in
            Text(
                download.isOriginalLocalCopy
                    ? strings.downloads.deleteOriginalBody
                    : strings.downloads.deleteBody
            )
        }
        .sheet(
            isPresented: Binding(
                get: { exportStore.originalFileURL != nil },
                set: { presented in
                    if !presented { exportStore.discardOriginal() }
                }
            ),
            onDismiss: { exportStore.discardOriginal() }
        ) {
            if let url = exportStore.originalFileURL {
                OriginalFileShareView(fileURL: url) {
                    exportStore.discardOriginal()
                }
                .ignoresSafeArea()
            }
        }
        .alert(
            strings.downloads.originalFailed,
            isPresented: Binding(
                get: { exportStore.originalErrorMessage != nil },
                set: { presented in
                    if !presented { exportStore.clearOriginalError() }
                }
            ),
            presenting: exportStore.originalErrorMessage
        ) { _ in
            Button(strings.common.ok, role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .onDisappear {
            exportStore.discardOriginal()
        }
        .onChange(of: exportStore.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
                exportStore.discardOriginal()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.items.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = topError, store.items.isEmpty {
            MarinerMessageView(
                title: strings.downloads.downloadsFailed,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.items.isEmpty {
            MarinerMessageView(
                title: strings.downloads.emptyTitle,
                message: strings.downloads.emptyMessage
            )
        } else {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                header
                if let error = topError {
                    MarinerInlineErrorView(message: error) {
                        Task { await store.refreshIfActive(client: client) }
                    }
                }
                downloadsGrid
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
            Text(strings.downloadSummary(saved: savedCount, total: store.items.count))
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if store.isLoading || store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.common.loading)
            }
        }
    }

    private var downloadsGrid: some View {
        let singleColumn = typeSize.isAccessibilitySize || sizeClass == .compact
        let columns: [GridItem] = singleColumn
            ? [GridItem(.flexible(), spacing: layout.density.rowSpacing)]
            : [GridItem(.adaptive(minimum: 340), spacing: layout.density.rowSpacing)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: layout.density.rowSpacing) {
            ForEach(store.items) { download in
                downloadRow(download)
            }
        }
    }

    private func downloadRow(_ download: DownloadItem) -> some View {
        let localURL = localURL(for: download)
        let localTransfer = store.localTransfers[download.id]
        let isDeleting = deletingId == download.id
        let busy = store.busyIds.contains(download.id) || isDeleting
        let state = DownloadRowState(
            download: download,
            isSaved: store.isSaved(download),
            hasLocalFile: localURL != nil,
            isBusy: busy,
            localTransfer: localTransfer,
            playbackValidation: store.playbackValidationState(for: download)
        )
        return VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                artworkTile(for: download, state: state)
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(download.title)
                        .font(MarinerTypography.heading)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(metadataText(download))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    serverStage(download: download, state: state)
                    deviceStage(download: download, state: state)
                }
            }
            actions(download: download, state: state, isDeleting: isDeleting, busy: busy)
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
        .task(id: store.localCopyToken(for: download)) {
            await store.validatePlaybackIfNeeded(for: download)
        }
    }

    private func artworkTile(for download: DownloadItem, state: DownloadRowState) -> some View {
        let tint: Color
        switch state.device {
        case .saved:
            switch state.playbackValidation {
            case .playable:
                tint = MarinerPalette.accent
            case .unsupported:
                tint = MarinerPalette.warning
            case .failed:
                tint = MarinerPalette.error
            case .checking, .notChecked:
                tint = MarinerPalette.textMuted
            }
        case .failed, .cancelled:
            tint = MarinerPalette.error
        case .saving, .notOnDevice:
            switch state.server {
            case .failed, .cancelled:
                tint = MarinerPalette.error
            default:
                tint = MarinerPalette.textFoam
            }
        }
        return ZStack(alignment: .bottomLeading) {
            MissingArtworkView()
            Image(systemName: artworkSymbol(for: download, state: state))
                .font(MarinerTypography.iconHeadline)
                .foregroundStyle(tint)
                .padding(MarinerSpacing.sm)
                .background(
                    Circle()
                        .fill(MarinerPalette.surfaceContainerHigh.opacity(0.9))
                )
                .padding(MarinerSpacing.xs)
        }
        .frame(width: 72, height: 108)
        .modifier(ArtworkFrame())
        .accessibilityHidden(true)
    }

    private func artworkSymbol(for download: DownloadItem, state: DownloadRowState) -> String {
        if state.canPlayOffline { return "checkmark.circle.fill" }
        switch state.device {
        case .saving: return "arrow.down.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        case .saved:
            switch state.playbackValidation {
            case .unsupported, .failed: return "exclamationmark.triangle.fill"
            case .checking: return "hourglass"
            case .playable, .notChecked: return "checkmark.circle.fill"
            }
        case .notOnDevice:
            if download.isOriginalLocalCopy { return "doc.fill" }
            switch state.server {
            case .queued: return "clock.fill"
            case .waitingForPlayback: return "pause.circle.fill"
            case .preparing: return "gearshape.2.fill"
            case .ready: return "arrow.down.circle.fill"
            case .failed: return "exclamationmark.triangle.fill"
            case .cancelled: return "xmark.circle.fill"
            case .original: return "doc.fill"
            }
        }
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
                        Image(systemName: serverSymbol(for: state.server))
                            .foregroundStyle(serverTint(for: state.server))
                            .accessibilityHidden(true)
                    }
                    Text(state.server.statusText(strings: strings))
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(serverTint(for: state.server))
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
                .accessibilityValue(percentText(fraction))
            Text(percentText(fraction))
                .font(MarinerTypography.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.textMuted)
        }
    }

    private func serverSymbol(for phase: DownloadServerPhase) -> String {
        switch phase {
        case .original: "doc.fill"
        case .queued: "clock.fill"
        case .waitingForPlayback: "pause.circle.fill"
        case .preparing: "gearshape.2.fill"
        case .ready: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }

    private func serverTint(for phase: DownloadServerPhase) -> Color {
        switch phase {
        case .waitingForPlayback: MarinerPalette.warning
        case .failed: MarinerPalette.error
        case .cancelled: MarinerPalette.textMuted
        default: MarinerPalette.textFoam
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
                        received: byteText(transfer.receivedBytes),
                        expected: byteText(expected)
                    )
                    HStack(spacing: MarinerSpacing.sm) {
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
                    HStack(spacing: MarinerSpacing.sm) {
                        ProgressView()
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.downloads.localProgressLabel)
                        Text(
                            strings.downloadBytesReceived(byteText(transfer.receivedBytes))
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
        state: DownloadRowState,
        isDeleting: Bool,
        busy: Bool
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
                } else if state.canExportOriginal && state.showsPlaybackGuidance {
                    primaryAction(
                        title: strings.downloads.exportOriginal,
                        symbol: "square.and.arrow.up",
                        accessibilityLabel: "\(strings.downloads.exportOriginal), \(download.title)"
                    ) {
                        exportOriginal(download)
                    }
                    .disabled(busy)
                }
                secondaryActions(download: download, state: state, busy: busy)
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
        state: DownloadRowState,
        busy: Bool
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MarinerSpacing.md) {
                secondaryActionButtons(download: download, state: state, busy: busy)
            }
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                secondaryActionButtons(download: download, state: state, busy: busy)
            }
        }
    }

    @ViewBuilder
    private func secondaryActionButtons(
        download: DownloadItem,
        state: DownloadRowState,
        busy: Bool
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
        if state.canExportOriginal, !state.showsPlaybackGuidance {
            Button {
                exportOriginal(download)
            } label: {
                Label(strings.downloads.exportOriginal, systemImage: "square.and.arrow.up")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(busy)
            .accessibilityLabel("\(strings.downloads.exportOriginal), \(download.title)")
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
                pendingDeletion = download
            }
            .font(MarinerTypography.footnoteSemibold)
            .foregroundStyle(MarinerPalette.error)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .disabled(busy)
            .accessibilityLabel("\(strings.downloads.delete), \(download.title)")
        }
    }

    private func localURL(for download: DownloadItem) -> URL? {
        store.localURL(for: download.mediaItemId, downloadID: download.id)
    }

    private func exportOriginal(_ download: DownloadItem) {
        guard let source = store.currentLocalFileURL(for: download) else { return }
        let base = download.title.trimmedNonEmpty ?? strings.downloads.original
        let filename = "\(base).\(download.fileExtension)"
        exportStore.prepareExport(
            from: source,
            filename: filename,
            expectedBytes: download.fileSize.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    private func delete(_ download: DownloadItem) {
        guard deletingId == nil else { return }
        deletingId = download.id
        pendingDeletion = nil
        Task {
            await store.delete(download, client: client)
            deletingId = nil
        }
    }

    private func metadataText(_ download: DownloadItem) -> String {
        var parts: [String] = []
        if download.isOriginalLocalCopy {
            parts.append(strings.downloads.original)
        } else {
            let tier = download.tierName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tier.isEmpty { parts.append(tier.uppercased()) }
        }
        if !download.formatLabel.isEmpty { parts.append(download.formatLabel) }
        if let fileSize = download.fileSize, fileSize > 0 {
            parts.append(byteText(Int64(fileSize)))
        } else if download.estimatedBytes > 0 {
            parts.append(
                strings.downloadEstimatedSize(byteText(Int64(download.estimatedBytes)))
            )
        }
        if let device = download.deviceLabel?.trimmedNonEmpty {
            parts.append(device)
        }
        if download.isReady && !download.isOriginalLocalCopy {
            if let expiry = download.readyExpiryDate {
                parts.append(strings.downloadExpiresOn(expiryText(expiry)))
            } else {
                parts.append(strings.downloads.noExpiry)
            }
        }
        return MediaFormatting.metadataLine(parts, locale: locale)
    }

    private func expiryText(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)
        )
    }

    private func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    private func percentText(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}
