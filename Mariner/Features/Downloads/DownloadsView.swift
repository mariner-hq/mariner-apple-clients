import MarinerKit
import SwiftUI

extension DownloadServerPhase {
    var preparationSymbol: String {
        switch self {
        case .original: "doc.fill"
        case .queued: "clock.fill"
        case .waitingForPlayback: "pause.circle.fill"
        case .preparing: "gearshape.2.fill"
        case .ready: "arrow.down.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }

    var preparationTint: Color {
        switch self {
        case .waitingForPlayback: MarinerPalette.warning
        case .failed: MarinerPalette.error
        case .cancelled: MarinerPalette.textMuted
        default: MarinerPalette.textFoam
        }
    }
}

/// Lists server preparations and installed offline copies as two distinct
/// stages, with real progress, cancel/retry controls, explicit original
/// export, and offline playback only after local playability validation.
struct DownloadsView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var store
    @Environment(PlayerSession.self) private var player: PlayerSession?
    @Environment(\.localItemShellObstructed) private var shellObstructed
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingDeletion: DownloadItem?
    @State private var deletingId: String?
    @State private var export: SavedOriginalExport
    @State private var isVisible = false

    init(client: MarinerClient, export: SavedOriginalExport = SavedOriginalExport()) {
        self.client = client
        _export = State(initialValue: export)
    }

    private var allowsExport: Bool {
        session.isCurrent(client) && session.downloads === store && export.isCurrent(in: store)
    }

    private var savedCount: Int {
        store.items.filter { store.isSaved($0) && localURL(for: $0) != nil }.count
    }

    private var topError: String? {
        guard let error = store.errorMessage else { return nil }
        let localMessages = Set(store.localTransfers.values.compactMap(\.message))
        return localMessages.contains(error) ? store.listingErrorMessage : error
    }

    private var exportSheetPresented: Bool {
        allowsExport && export.shareURL(in: store) != nil
    }

    private var demandAllowed: Bool {
        LocalItemDemandPolicy.allows(
            isCurrentViewer: session.isCurrent(client)
                && !store.isInvalidated
                && !store.authExpired,
            isSurfaceVisible: isVisible,
            isSceneActive: scenePhase == .active,
            isPlayerObstructed: player?.isFullPlayerPresented == true || shellObstructed,
            isSheetObstructed: exportSheetPresented || pendingDeletion != nil
        )
    }

    var body: some View {
        // Capture this presentation's URL for interactive dismissal as well
        // as activity completion. Neither may clean up a later presentation.
        let shareURL = allowsExport ? export.shareURL(in: store) : nil
        return ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .marinerContentWidth()
                .padding(.top, MarinerSpacing.md)
                .padding(.bottom, 32)
        }
        .environment(\.localItemDemandAllowed, demandAllowed)
        .scrollIndicators(.hidden)
        .refreshable {
            await refreshDemandAndListing()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !store.items.isEmpty, let error = topError {
                MarinerInlineErrorView(message: error) {
                    Task { await store.refreshIfActive(client: client) }
                }
                .padding(.horizontal, layout.density.screenMargin)
                .marinerContentWidth()
                .background(MarinerPalette.background)
            }
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.downloads.title)
        .task {
            await store.load(client: client)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await refreshDemandAndListing() }
        }
        .onChange(of: store.listingRecoveryRevision) { _, _ in
            guard session.isCurrent(client), !store.isInvalidated, !store.authExpired else { return }
            session.itemEnrichment?.refresh(client: client)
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
        .sheet(isPresented: Binding(
            get: { shareURL != nil },
            set: { presented in
                if !presented, let shareURL { export.finish(shareURL) }
            }
        )) {
            if let shareURL, allowsExport, export.shareURL(in: store) == shareURL {
                OriginalFileShareView(fileURL: shareURL, onFailure: {
                    export.finish(shareURL, failed: true)
                }) {
                    export.finish(shareURL)
                }
                .ignoresSafeArea()
            }
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            // A full-screen activity can cover its presenter.
            if !allowsExport || export.shareURL(in: store) == nil { export.discard() }
        }
        .onChange(of: allowsExport) { _, allowed in
            if !allowed { export.discard() }
        }
        .onChange(of: export.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.items.isEmpty && store.isLoading {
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
                Text(strings.downloadSummary(saved: savedCount, total: store.items.count))
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                downloadsGrid
            }
        }
    }

    private var singleColumn: Bool { typeSize.isAccessibilitySize || sizeClass == .compact }

    private var downloadsGrid: some View {
        let columns: [GridItem] = singleColumn
            ? [GridItem(.flexible(), spacing: layout.density.rowSpacing)]
            : [GridItem(.adaptive(minimum: 340), spacing: layout.density.rowSpacing)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: layout.density.rowSpacing) {
            ForEach(store.items) { download in
                DownloadRowView(
                    download: download,
                    client: client,
                    store: store,
                    singleColumn: singleColumn,
                    isDeleting: deletingId == download.id,
                    allowsExport: allowsExport,
                    export: export,
                    onRequestDelete: { pendingDeletion = $0 }
                )
            }
        }
    }

    private func refreshDemandAndListing() async {
        guard session.isCurrent(client), !store.isInvalidated, !store.authExpired else { return }
        session.itemEnrichment?.refresh(client: client)
        await store.refreshIfActive(client: client)
    }

    private func localURL(for download: DownloadItem) -> URL? {
        store.localURL(for: download.mediaItemId, downloadID: download.id)
    }

    private func exporting(_ download: DownloadItem) -> Bool {
        guard let token = store.localCopyToken(for: download) else { return false }
        return export.preparing(token)
    }

    private func delete(_ download: DownloadItem) {
        guard deletingId == nil, !exporting(download) else { return }
        deletingId = download.id
        pendingDeletion = nil
        Task {
            await store.delete(download, client: client)
            deletingId = nil
        }
    }
}
