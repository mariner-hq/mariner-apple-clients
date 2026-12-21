import MarinerKit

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
