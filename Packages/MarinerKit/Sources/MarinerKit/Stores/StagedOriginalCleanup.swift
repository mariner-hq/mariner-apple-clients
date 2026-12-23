import Foundation

/// Serializes off-main removal of owned staged-original folders. Failed
/// removals are retried once immediately, then kept for the next request and
/// logged without interpolating the private staging path.
actor StagedOriginalCleanup {
    typealias Removal = @Sendable (URL) throws -> Void

    private let root: URL
    private let removeItem: Removal
    private let logFailure: @Sendable () -> Void
    private var pending: [URL] = []

    init(
        root: URL = OriginalStaging.system.root,
        removeItem: @escaping Removal = { try FileManager.default.removeItem(at: $0) },
        logFailure: @escaping @Sendable () -> Void = {
            MarinerLog.downloads.error("Staged original cleanup failed")
        }
    ) {
        self.root = root
        self.removeItem = removeItem
        self.logFailure = logFailure
    }

    /// Removes one owned staged original and retries earlier failed folders.
    /// Returns true when every requested owned folder is gone.
    @discardableResult
    func discard(_ url: URL) -> Bool {
        var targets = pending
        pending.removeAll()
        if let folder = OriginalStaging.ownedFolder(for: url, root: root),
           !targets.contains(folder) {
            targets.append(folder)
        }
        var failed: [URL] = []
        for folder in targets where !remove(folder) {
            failed.append(folder)
        }
        pending = failed
        return failed.isEmpty
    }

    var pendingCount: Int { pending.count }

    private func remove(_ folder: URL) -> Bool {
        let removed = OriginalStaging.removeOwnedFolder(
            folder,
            attempts: 2,
            remove: removeItem
        )
        if !removed { logFailure() }
        return removed
    }
}
