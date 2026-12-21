import MarinerKit

/// Routes session expiry from the account-scoped downloads stores through the
/// single SessionStore owner. Callbacks carrying a retired client are ignored
/// so an earlier login can never expire the current session.
@MainActor
enum MacDownloadsAuthorization {
    @discardableResult
    static func routeExpiredSession(
        downloads: DownloadsStore,
        sessionStore: SessionStore,
        client: MarinerClient
    ) -> Bool {
        guard downloads.authExpired, sessionStore.isCurrent(client) else { return false }
        sessionStore.handleUnauthorized(for: client)
        return true
    }

    @discardableResult
    static func routeOptionsExpiry(
        authExpired: Bool,
        sessionStore: SessionStore,
        client: MarinerClient
    ) -> Bool {
        guard authExpired, sessionStore.isCurrent(client) else { return false }
        sessionStore.handleUnauthorized(for: client)
        return true
    }
}

/// Explicit local-copy playback through the player-supplied environment
/// handler. A row can only play the exact validated download id that owns a
/// local file in the account-scoped store.
@MainActor
enum MacDownloadPlayback {
    static func canPlay(
        download: DownloadItem,
        downloads: DownloadsStore,
        handler: (@MainActor @Sendable (String, String) -> Void)?
    ) -> Bool {
        handler != nil
            && downloads.isSaved(download)
            && downloads.localURL(
                for: download.mediaItemId,
                downloadID: download.id
            ) != nil
    }

    @discardableResult
    static func play(
        download: DownloadItem,
        downloads: DownloadsStore,
        handler: (@MainActor @Sendable (String, String) -> Void)?
    ) -> Bool {
        guard let handler,
              downloads.isSaved(download),
              downloads.localURL(
                  for: download.mediaItemId,
                  downloadID: download.id
              ) != nil
        else { return false }
        handler(download.mediaItemId, download.id)
        return true
    }
}
