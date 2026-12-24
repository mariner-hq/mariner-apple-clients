import MarinerKit

/// Player and detail refresh notifications carry the originating account
/// scope; nil stays unscoped for local detail mutations.
enum MacHomeFeedRefreshScope {
    static func matches(_ object: Any?, client: MarinerClient) -> Bool {
        guard let scope = object as? String else { return object == nil }
        return scope == client.cacheNamespace.uuidString
    }
}

/// Session-fenced entry points for the shell-owned Home feed. The shell loads
/// the feed once on sign-in, refreshes on explicit refresh and metadata
/// revision changes, and ignores work for retired clients.
@MainActor
enum MacLibraryHomeFeed {
    static func load(
        home: HomeStore,
        sessionStore: SessionStore,
        client: MarinerClient,
        metadataRevision: UInt64
    ) async {
        guard sessionStore.isCurrent(client) else { return }
        sessionStore.itemEnrichment?.invalidateCache(for: client)
        await home.load(client: client, metadataRevision: metadataRevision)
    }

    static func refresh(
        home: HomeStore,
        sessionStore: SessionStore,
        client: MarinerClient
    ) async {
        guard sessionStore.isCurrent(client) else { return }
        await home.refresh(client: client)
    }
}
