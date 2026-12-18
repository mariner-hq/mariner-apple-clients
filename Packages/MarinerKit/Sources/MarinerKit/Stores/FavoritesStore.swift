import Foundation
import Observation

/// Paginated flat favorites listing with sort changes.
@MainActor
@Observable
public final class FavoritesStore {
    public private(set) var items: [MediaItem] = []
    public private(set) var total = 0
    public private(set) var sort: BrowseSort
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private var pagination = StorePagination()

    public init(sort: BrowseSort = .addedDesc, pageSize: Int = 40) {
        self.sort = sort
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [sort], limit: pageSize)
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyPrimary(to: &loadState) {
            items = page.items
            total = page.total
            hasLoaded = true
            pagination.replace(count: page.items.count, total: total)
        }
    }

    public func setSort(_ option: BrowseSort, client: MarinerClient) async {
        guard option != sort, !Task.isCancelled else { return }
        sort = option
        resetListing()
        await load(client: client)
    }

    private func resetListing() {
        items = []
        total = 0
        hasLoaded = false
        pagination = StorePagination()
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let id = loadState.startRequest(more: true) else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [sort], offset: pagination.offset, limit: pageSize)
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.items, to: &items) { $0.id }
            pagination.advance(count: page.items.count, total: page.total)
            total = page.items.isEmpty ? items.count : page.total
        }
    }
}
