import Foundation

/// Register cleanup before a new account store can restore its catalogue.
/// Only an opaque deletion intent survives process termination. Paths are
/// always derived from an authenticated identity, never from defaults.
@MainActor
final class SessionDownloads {
    private let root: URL
    private let defaults: UserDefaults

    init(root: URL = OfflineDownloads.root, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
    }

    /// iOS starts device saves only from an explicit tap, so a ready copy on
    /// the server never triggers an unrequested automatic transfer. macOS
    /// keeps its existing automatic ready-copy behavior.
    private static var automaticallySavesReadyCopies: Bool {
        #if os(iOS)
        false
        #else
        true
        #endif
    }

    func open(_ session: SessionStore.Session) -> DownloadsStore {
        func makeStore() -> DownloadsStore {
            DownloadsStore(serverURL: session.serverURL, userID: session.user.id, base: root, automaticallySavesReadyCopies: Self.automaticallySavesReadyCopies)
        }
        let downloads = makeStore()
        guard defaults.string(forKey: key(downloads)) != nil else { return downloads }
        // clearLocalCopies registers a per-directory barrier synchronously.
        // A failed barrier blocks restore and writes in the fresh store.
        _ = purge(downloads)
        return makeStore()
    }

    func purge(_ downloads: DownloadsStore) -> Task<Bool, Never> {
        let key = key(downloads)
        let intent = UUID().uuidString
        defaults.set(intent, forKey: key)
        let removal = downloads.clearLocalCopies()
        return Task {
            let removed = await removal.value
            if !removed {
                MarinerLog.downloads.error("Offline removal incomplete; retry required before account restore")
            } else if defaults.string(forKey: key) == intent {
                defaults.removeObject(forKey: key)
            }
            return removed
        }
    }

    private func key(_ downloads: DownloadsStore) -> String {
        "mariner.pendingOfflineRemoval." + downloads.directory.lastPathComponent
    }
}
