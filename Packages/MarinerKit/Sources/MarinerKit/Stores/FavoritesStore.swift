import Foundation
import Observation

/// Paginated flat favorites listing with sort changes.
@MainActor
@Observable
public final class FavoritesStore {
    public private(set) var items: [MediaItem] = []
    public private(set) var total = 0
    public private(set) var sorts: [BrowseSort]
    public private(set) var filter: BrowseFilter
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private let defaultSort: BrowseSort
    private var pagination = StorePagination()

    public var sort: BrowseSort { sorts.first ?? .addedDesc }

    public var appliedFilterCount: Int { filter.clauseCount }

    public init(
        sort: BrowseSort = .addedDesc,
        filter: BrowseFilter = BrowseFilter(),
        pageSize: Int = 40
    ) {
        self.sorts = [sort]
        self.filter = filter
        self.defaultSort = .addedDesc
        self.pageSize = pageSize
    }

    public convenience init(
        sorts: [BrowseSort],
        filter: BrowseFilter = BrowseFilter(),
        pageSize: Int = 40
    ) {
        let normalized = BrowseSort.normalized(sorts, fallback: .addedDesc)
        self.init(sort: normalized[0], filter: filter, pageSize: pageSize)
        self.sorts = normalized
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.browseFavorites(
                BrowseRequest(
                    scope: .favorites,
                    sorts: sorts,
                    limit: pageSize,
                    filter: filter.node
                )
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
        guard !Task.isCancelled else { return }
        let updated = BrowseSort.normalized([option] + sorts.dropFirst(), fallback: defaultSort)
        guard updated != sorts else { return }
        sorts = updated
        resetListing()
        await load(client: client)
    }

    public func setSorts(_ newSorts: [BrowseSort], client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let updated = BrowseSort.normalized(newSorts, fallback: defaultSort)
        guard updated != sorts else { return }
        sorts = updated
        resetListing()
        await load(client: client)
    }

    public func setFilter(_ newFilter: BrowseFilter, client: MarinerClient) async {
        guard newFilter != filter, !Task.isCancelled else { return }
        filter = newFilter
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
                BrowseRequest(
                    scope: .favorites,
                    sorts: sorts,
                    offset: pagination.offset,
                    limit: pageSize,
                    filter: filter.node
                )
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.items, to: &items) { $0.id }
            pagination.advance(count: page.items.count, total: page.total)
            total = page.items.isEmpty ? items.count : page.total
        }
    }
}
