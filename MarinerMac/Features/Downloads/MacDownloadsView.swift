import MarinerKit
import SwiftUI

private struct MacDownloadRowEnrichmentRequest: Equatable {
    let itemID: String
    let namespace: UUID
    let active: Bool
    let refreshRevision: UInt64
}

/// Signed-in macOS downloads manager. It observes the one account-scoped
/// DownloadsStore owned by SessionStore, distinguishes server preparation from
/// validated local availability, and routes offline playback through the
/// environment handler supplied by the player integration.
struct MacDownloadsView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let downloads: DownloadsStore
    let refreshRevision: UInt64
    let home: HomeStore?
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.macPlayOffline) private var playOffline
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var pendingDeletion: DownloadItem?
    @State private var deletingId: String?

    init(
        session: SessionStore.Session,
        downloads: DownloadsStore,
        refreshRevision: UInt64 = 0,
        home: HomeStore? = nil
    ) {
        self.session = session
        self.downloads = downloads
        self.refreshRevision = refreshRevision
        self.home = home
    }

    var body: some View {
        Group {
            if downloads.isLoading && downloads.items.isEmpty {
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            } else if let error = downloads.errorMessage, downloads.items.isEmpty {
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.downloads.couldNotLoad,
                        message: error,
                        actionTitle: strings.common.tryAgain,
                        action: { reload(refresh: false) }
                    )
                }
            } else if downloads.items.isEmpty {
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.downloads.emptyTitle,
                        message: strings.downloads.emptyMessage
                    )
                }
            } else {
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.downloads.title)
        .task {
            guard sessionStore.isCurrent(session.client) else { return }
            downloads.startMonitoring(client: session.client)
            await downloads.load(client: session.client)
        }
        .onChange(of: refreshRevision) { _, _ in
            if sessionStore.isCurrent(session.client) {
                sessionStore.itemEnrichment?.refresh(client: session.client)
            }
            reload(refresh: true)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            if sessionStore.isCurrent(session.client) {
                sessionStore.itemEnrichment?.refresh(client: session.client)
            }
            reload(refresh: true)
        }
        .onChange(of: downloads.authExpired) { _, expired in
            if expired {
                MacDownloadsAuthorization.routeExpiredSession(
                    downloads: downloads,
                    sessionStore: sessionStore,
                    client: session.client
                )
            }
        }
        .onChange(of: sessionStore.itemEnrichment?.authExpired) { _, expired in
            guard expired == true, sessionStore.isCurrent(session.client) else { return }
            sessionStore.handleUnauthorized(for: session.client)
        }
        .alert(
            strings.downloadDeleteTitle(pendingDeletion?.title ?? ""),
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { presented in
                    if !presented, deletingId == nil { pendingDeletion = nil }
                }
            ),
            presenting: pendingDeletion
        ) { download in
            Button(strings.downloads.delete, role: .destructive) {
                delete(download)
            }
            Button(strings.downloads.cancel, role: .cancel) {
                pendingDeletion = nil
            }
        } message: { _ in
            Text(strings.downloads.deleteBody)
        }
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                    Text(strings.downloads.title)
                        .font(MarinerTypography.screenTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if downloads.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.common.loading)
                    }
                }

                if let errorMessage = downloads.errorMessage {
                    MacLibraryInlineErrorView(message: errorMessage) {
                        reload(refresh: true)
                    }
                }

                LazyVStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    ForEach(downloads.items) { download in
                        row(for: download)
                    }
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
    }

    private func row(for download: DownloadItem) -> some View {
        let localFile = downloads.localURL(
            for: download.mediaItemId,
            downloadID: download.id
        )
        let model = MacDownloadRowModel(
            download: download,
            isSaved: downloads.isSaved(download),
            isBusy: downloads.busyIds.contains(download.id) || deletingId == download.id,
            hasLocalFile: localFile != nil,
            localTransfer: downloads.localTransfers[download.id],
            playbackValidation: downloads.playbackValidationState(for: download),
            hasPlayHandler: playOffline != nil,
            metadata: existingMetadata(for: download.mediaItemId)
        )
        return MacDownloadRowView(
            model: model,
            isDeleting: deletingId == download.id,
            onPlay: {
                _ = MacDownloadPlayback.play(
                    download: download,
                    downloads: downloads,
                    handler: playOffline
                )
            },
            onSave: { saveLocally(download) },
            onCancelSave: { downloads.cancelSave(download) },
            onCancel: { cancel(download) },
            onRetry: { retry(download) },
            onCheckAgain: { retryPlaybackCheck(download) },
            onDelete: { pendingDeletion = download },
            client: session.client
        )
        .task(id: downloads.localCopyToken(for: download)) {
            await downloads.validatePlaybackIfNeeded(for: download)
        }
        .task(id: MacDownloadRowEnrichmentRequest(
            itemID: download.mediaItemId,
            namespace: session.client.cacheNamespace,
            active: scenePhase == .active,
            refreshRevision: sessionStore.itemEnrichment?.refreshRevision ?? 0
        )) {
            await enrichMetadata(for: download)
        }
    }

    private func homeFeedItem(for itemID: String) -> MediaItem? {
        guard case let .loaded(feed) = home?.state else { return nil }
        return feed.mediaItem(id: itemID)
    }

    private func existingMetadata(for itemID: String) -> LocalItemMetadata? {
        if let stored = sessionStore.itemEnrichment?.item(for: itemID) { return stored }
        if sessionStore.itemEnrichment?.isMetadataUnavailable(for: itemID) == true { return nil }
        return homeFeedItem(for: itemID).map(LocalItemMetadata.init(item:))
    }

    private func enrichMetadata(for download: DownloadItem) async {
        guard scenePhase == .active,
              sessionStore.isCurrent(session.client),
              let enrichment = sessionStore.itemEnrichment
        else { return }
        if enrichment.item(for: download.mediaItemId) == nil,
           !enrichment.isMetadataUnavailable(for: download.mediaItemId),
           let fallback = homeFeedItem(for: download.mediaItemId) {
            enrichment.seed(fallback, client: session.client)
        }
        await enrichment.enrich(itemID: download.mediaItemId, client: session.client)
        if enrichment.authExpired, sessionStore.isCurrent(session.client) {
            sessionStore.handleUnauthorized(for: session.client)
        }
    }

    private func reload(refresh: Bool) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            if refresh {
                await downloads.refresh(client: session.client)
            } else {
                await downloads.load(client: session.client)
            }
        }
    }

    private func saveLocally(_ download: DownloadItem) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await downloads.save(download, client: session.client)
        }
    }

    private func cancel(_ download: DownloadItem) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await downloads.cancel(download, client: session.client)
        }
    }

    private func retry(_ download: DownloadItem) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await downloads.retry(download, client: session.client)
        }
    }

    private func retryPlaybackCheck(_ download: DownloadItem) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await downloads.retryPlaybackValidation(for: download)
        }
    }

    private func delete(_ download: DownloadItem) {
        guard deletingId == nil, sessionStore.isCurrent(session.client) else { return }
        deletingId = download.id
        pendingDeletion = nil
        Task {
            await downloads.delete(download, client: session.client)
            deletingId = nil
        }
    }
}
