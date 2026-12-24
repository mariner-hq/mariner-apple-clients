import Foundation
import Observation

/// Paginated smart playlist results plus the playlist metadata needed by the
/// detail screen's edit/delete actions. Failed refreshes and page loads keep
/// the current results and metadata visible.
@MainActor
@Observable
public final class SmartPlaylistDetailStore {
    public let playlistId: String
    public private(set) var playlist: SmartPlaylist?
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    private var pagination = StorePagination()
    @ObservationIgnored private var itemMembership = StoreMembership()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage ?? loadState.loadMoreError }
    public var loadError: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    public init(playlistId: String) {
        self.playlistId = playlistId
    }

    public var hasMore: Bool { pagination.hasMore }

    public func load(client: MarinerClient) async {
        guard !loadState.isMutating, let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            async let page = client.smartPlaylistItems(id: playlistId, offset: 0, limit: 40)
            async let playlists = client.smartPlaylists()
            return try await (page, playlists)
        }
        guard loadState.finishRequest(id),
              let (page, allPlaylists) = outcome?.applyPrimary(to: &loadState) else { return }
        itemMembership.replace(with: page.items) { $0.id }
        items = page.items
        total = page.total
        pagination.replace(count: items.count, total: total)
        playlist = allPlaylists.first { $0.id == playlistId }
        hasLoaded = true
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let id = loadState.startRequest(more: true) else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.smartPlaylistItems(
                id: playlistId,
                offset: pagination.offset,
                limit: 40
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            let previousCount = items.count
            itemMembership.appendUnique(page.items, to: &items) { $0.id }
            pagination.advance(count: page.items.count, total: page.total, grew: items.count > previousCount)
            total = page.total
        }
    }

    @discardableResult
    public func delete(client: MarinerClient) async -> Bool {
        guard !loadState.isMutating, let id = loadState.startRequest() else { return false }
        loadState.beginMutation()
        let outcome = await StoreOperation.cancellable {
            try await client.deleteSmartPlaylist(id: playlistId)
        }
        loadState.finishMutation()
        guard loadState.finishRequest(id) else { return false }
        return outcome?.applyMutation(to: &loadState) != nil
    }
}
