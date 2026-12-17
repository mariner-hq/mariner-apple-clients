import Foundation
import Observation

/// Paginated flat favorites listing with sort changes.
@MainActor
@Observable
public final class FavoritesStore {
    public private(set) var items: [MediaItem] = []
    public private(set) var total = 0
    public private(set) var sort: BrowseSort

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int

    public init(sort: BrowseSort = .addedDesc, pageSize: Int = 40) {
        self.sort = sort
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        items.count < total
    }

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        items = []
        total = 0
        let outcome = await StoreOperation.run {
            try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [sort], limit: pageSize)
            )
        }
        if let page = outcome.applyPrimary(to: &loadState) {
            items = page.items
            total = page.total
        }
    }

    public func setSort(_ option: BrowseSort, client: MarinerClient) async {
        guard option != sort, !loadState.isLoading else { return }
        sort = option
        await load(client: client)
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !loadState.isLoading, !loadState.isLoadingMore else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }
        let outcome = await StoreOperation.run {
            try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [sort], offset: items.count, limit: pageSize)
            )
        }
        if let page = outcome.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.items, to: &items) { $0.id }
            total = page.items.isEmpty ? items.count : page.total
        }
    }
}
