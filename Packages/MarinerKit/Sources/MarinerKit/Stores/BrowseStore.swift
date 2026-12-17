import Foundation
import Observation

/// Owns one paginated browse listing: first page, sort changes and keyset or
/// offset page loads. Reusable for any `BrowseScope` (library, genre, person,
/// collection, favorites) and shareable across platforms.
@MainActor
@Observable
public final class BrowseStore {
    public let scope: BrowseScope
    public private(set) var sort: BrowseSort
    public private(set) var filter: BrowseFilter
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0
    public private(set) var nextCursor: String?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    @ObservationIgnored private var loadGeneration = 0

    public init(
        scope: BrowseScope,
        sort: BrowseSort = .titleAsc,
        filter: BrowseFilter = BrowseFilter(),
        pageSize: Int = 40
    ) {
        self.scope = scope
        self.sort = sort
        self.filter = filter
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        if let nextCursor = nextCursor?.trimmedNonEmpty { return !nextCursor.isEmpty }
        return items.count < total
    }

    public var itemCountLabel: String {
        total == 1 ? "1 title" : "\(total) titles"
    }

    public func load(client: MarinerClient) async {
        loadGeneration += 1
        let generation = loadGeneration
        loadState.beginLoad()
        defer {
            if loadGeneration == generation {
                loadState.finishLoad()
            }
        }
        let outcome = await StoreOperation.run {
            try await client.browse(
                BrowseRequest(scope: scope, sorts: [sort], limit: pageSize, filter: filter.node)
            )
        }
        guard loadGeneration == generation else { return }
        if let page = outcome.applyPrimary(to: &loadState) {
            items = page.items
            total = page.total
            nextCursor = page.nextCursor
        }
    }

    public func setSort(_ newSort: BrowseSort, client: MarinerClient) async {
        guard newSort != sort else { return }
        sort = newSort
        await load(client: client)
    }

    public func setFilter(_ newFilter: BrowseFilter, client: MarinerClient) async {
        guard newFilter != filter else { return }
        filter = newFilter
        await load(client: client)
    }

    public func loadMore(client: MarinerClient) async {
        let generation = loadGeneration
        guard hasMore, !loadState.isLoading, !loadState.isLoadingMore else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }

        let request = BrowseRequest(
            scope: scope,
            sorts: [sort],
            cursor: nextCursor?.trimmedNonEmpty,
            offset: nextCursor?.trimmedNonEmpty == nil ? items.count : nil,
            limit: pageSize,
            filter: filter.node
        )
        let outcome = await StoreOperation.run { try await client.browse(request) }
        guard generation == loadGeneration else { return }
        if let page = outcome.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.items, to: &items) { $0.id }
            total = page.total
            if page.items.isEmpty {
                nextCursor = nil
                total = min(total, items.count)
            } else {
                nextCursor = page.nextCursor
            }
        }
    }
}
