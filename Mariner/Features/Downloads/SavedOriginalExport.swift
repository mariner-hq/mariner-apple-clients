import Foundation
import MarinerKit
import Observation

/// One share presentation for the manager, independent of lazy row lifetimes.
/// A delete and resave can reuse a download ID and path, but not a generation.
@MainActor
@Observable
final class SavedOriginalExport {
    private let store: DownloadOptionsStore
    private var target: (item: DownloadItem, generation: String)?

    init(store: DownloadOptionsStore = DownloadOptionsStore()) {
        self.store = store
    }

    isolated deinit {
        store.discardOriginal()
    }

    var busy: Bool { store.isDownloadingOriginal || store.originalFileURL != nil }
    var authExpired: Bool { store.authExpired }

    func preparing(_ generation: String) -> Bool {
        target?.generation == generation && store.isDownloadingOriginal
    }

    func failure(_ generation: String) -> String? {
        target?.generation == generation ? store.originalErrorMessage : nil
    }

    func isCurrent(in downloads: DownloadsStore) -> Bool {
        guard !downloads.isInvalidated, !downloads.authExpired, !authExpired else { return false }
        guard let target else { return true }
        return downloads.localCopyToken(for: target.item) == target.generation
    }

    func start(_ item: DownloadItem, generation: String, in downloads: DownloadsStore) {
        guard !busy, isCurrent(in: downloads), item.isOriginalLocalCopy,
              !downloads.busyIds.contains(item.id),
              downloads.localCopyToken(for: item) == generation,
              let source = downloads.currentLocalFileURL(for: item) else { return }
        target = (item, generation)
        let base = item.title.trimmedNonEmpty ?? AppLanguage.strings.downloads.original
        store.prepareExport(
            from: source,
            filename: "\(base).\(item.fileExtension)",
            expectedBytes: item.fileSize.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    func cancel(_ generation: String) {
        guard preparing(generation) else { return }
        discard()
    }

    func shareURL(in downloads: DownloadsStore) -> URL? {
        guard target != nil, isCurrent(in: downloads) else { return nil }
        return store.originalFileURL
    }

    func finish(_ url: URL, failed: Bool = false) {
        guard store.originalFileURL == url else { return }
        store.finishSharing(url, failed: failed)
        if !failed { target = nil }
    }

    func discard() {
        target = nil
        store.discardOriginal()
    }
}
