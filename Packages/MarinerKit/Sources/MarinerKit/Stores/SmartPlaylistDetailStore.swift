import Foundation
import Observation

/// Paginated smart playlist results plus the playlist metadata needed by the
/// detail screen's edit/delete actions.
@MainActor
@Observable
public final class SmartPlaylistDetailStore {
    public let playlistId: String
    public private(set) var playlist: SmartPlaylist?
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init(playlistId: String) {
        self.playlistId = playlistId
    }

    public var hasMore: Bool { items.count < total }

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        async let pageOutcome = StoreOperation.run {
            try await client.smartPlaylistItems(id: playlistId, offset: 0, limit: 40)
        }
        async let playlistsOutcome = StoreOperation.run {
            try await client.smartPlaylists()
        }
        let pageResult = await pageOutcome
        let playlistsResult = await playlistsOutcome
        guard let page = pageResult.value else {
            _ = pageResult.applyPrimary(to: &loadState)
            return
        }
        guard let allPlaylists = playlistsResult.applyPrimary(to: &loadState) else {
            return
        }
        items = page.items
        total = page.total
        playlist = allPlaylists.first { $0.id == playlistId }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !loadState.isLoading, !loadState.isLoadingMore else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }
        let outcome = await StoreOperation.run {
            try await client.smartPlaylistItems(
                id: playlistId,
                offset: items.count,
                limit: 40
            )
        }
        if let page = outcome.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.items, to: &items) { $0.id }
            total = page.total
        }
    }

    @discardableResult
    public func delete(client: MarinerClient) async -> Bool {
        let outcome = await StoreOperation.run {
            try await client.deleteSmartPlaylist(id: playlistId)
        }
        if let _ = outcome.applyMutation(to: &loadState) { return true }
        return false
    }
}
