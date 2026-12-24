import MarinerKit
import SwiftUI

/// Observes the account enrichment store inside its own body so a late
/// metadata success updates the row artwork without rescanning the feed or
/// relying on a parent `ForEach` closure re-evaluation.
struct MacDownloadRowContainer: View {
    @Environment(SessionStore.self) private var sessionStore
    let session: SessionStore.Session
    let downloads: DownloadsStore
    let download: DownloadItem
    let home: HomeStore?
    let isDeleting: Bool
    let hasPlayHandler: Bool
    let onPlay: () -> Void
    let onSave: () -> Void
    let onCancelSave: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onCheckAgain: () -> Void
    let onDelete: () -> Void

    private func existingMetadata(for itemID: String) -> LocalItemMetadata? {
        let fallback = home?.localItemMetadata(for: itemID)
        if let enrichment = sessionStore.itemEnrichment {
            return enrichment.metadata(for: itemID, fallback: fallback)
        }
        return fallback
    }

    var body: some View {
        let localFile = downloads.localURL(
            for: download.mediaItemId,
            downloadID: download.id
        )
        let model = MacDownloadRowModel(
            download: download,
            isSaved: downloads.isSaved(download),
            isBusy: downloads.busyIds.contains(download.id) || isDeleting,
            hasLocalFile: localFile != nil,
            localTransfer: downloads.localTransfers[download.id],
            playbackValidation: downloads.playbackValidationState(for: download),
            hasPlayHandler: hasPlayHandler,
            metadata: existingMetadata(for: download.mediaItemId)
        )
        MacDownloadRowView(
            model: model,
            isDeleting: isDeleting,
            onPlay: onPlay,
            onSave: onSave,
            onCancelSave: onCancelSave,
            onCancel: onCancel,
            onRetry: onRetry,
            onCheckAgain: onCheckAgain,
            onDelete: onDelete,
            client: session.client
        )
        .task(id: downloads.localCopyToken(for: download)) {
            await downloads.validatePlaybackIfNeeded(for: download)
        }
        .localItemMetadataDemand(itemID: download.mediaItemId, client: session.client)
    }
}
