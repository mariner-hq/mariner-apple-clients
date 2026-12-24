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
    /// Validated arbitrary viewer filter tree, mutually exclusive with the
    /// typed `filter` convenience.
    public private(set) var filterNode: BrowseFilterNode?
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private let defaultSort: BrowseSort
    private var pagination = StorePagination()
    private var listingGeneration: UInt64 = 0
    @ObservationIgnored private var itemMembership = StoreMembership()
    @ObservationIgnored private var loadWaiters = StoreLoadWaiters()
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }

    public var sort: BrowseSort { sorts.first ?? .addedDesc }

    public var appliedFilterCount: Int { effectiveFilter?.clauseCount ?? 0 }

    private var effectiveFilter: BrowseFilterNode? {
        filterNode ?? filter.node
    }

    public init(
        sort: BrowseSort = .addedDesc,
        filter: BrowseFilter = BrowseFilter(),
        pageSize: Int = 40
    ) {
        self.sorts = [sort]
        self.filter = filter
        self.filterNode = nil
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

    /// Loads the first page only when this listing has no completed load yet.
    /// Re-entering the screen reuses loaded rows, including an empty listing,
    /// without another request; overlapping entries share the active request
    /// and its failure, expiry or cancellation outcome. A waiter released by
    /// cancel returns promptly, and a still-current waiter recovers when the
    /// initiating request was cancelled. Authentication expiry is never
    /// retried automatically. Explicit `load` remains a replacement reload.
    public func loadIfNeeded(client: MarinerClient) async {
        guard !hasLoaded, !authExpired, !Task.isCancelled else { return }
        let generation = listingGeneration
        while isLoading {
            await waitForActiveLoad()
            guard !Task.isCancelled, !hasLoaded, !authExpired,
                  generation == listingGeneration else { return }
            if errorMessage != nil, !isLoading { return }
        }
        guard !hasLoaded, !isLoading, !authExpired, !Task.isCancelled,
              generation == listingGeneration else { return }
        await load(client: client)
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.browseFavorites(
                BrowseRequest(
                    scope: .favorites,
                    sorts: sorts,
                    limit: pageSize,
                    filter: effectiveFilter
                )
            )
        }
        if loadState.finishRequest(id) {
            if let page = outcome?.applyPrimary(to: &loadState) {
                itemMembership.replace(with: page.items) { $0.id }
                items = page.items
                total = page.total
                hasLoaded = true
                pagination.replace(count: page.items.count, total: total)
            }
            notifyLoadFinished()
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
        guard !Task.isCancelled, newFilter != filter || filterNode != nil else { return }
        filter = newFilter
        filterNode = nil
        resetListing()
        await load(client: client)
    }

    /// Applies a validated arbitrary viewer filter tree, or clears all viewer
    /// filters when `newFilter` is nil. Invalid trees are ignored without
    /// resetting the listing.
    public func setFilterNode(_ newFilter: BrowseFilterNode?, client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        if let newFilter, newFilter.validationIssue() != nil { return }
        let hadTypedFilter = filter.node != nil
        if let newFilter {
            guard filterNode != newFilter || hadTypedFilter else { return }
        } else {
            guard filterNode != nil || hadTypedFilter else { return }
        }
        filterNode = newFilter
        if hadTypedFilter {
            filter = BrowseFilter()
        }
        resetListing()
        await load(client: client)
    }

    private func resetListing() {
        listingGeneration &+= 1
        itemMembership.reset()
        items = []
        total = 0
        hasLoaded = false
        pagination = StorePagination()
    }

    public func loadMore(client: MarinerClient) async {
        guard !Task.isCancelled, hasMore else { return }
        if pagination.requiresExplicitRetry(state: loadState, hasMore: hasMore) {
            pagination.beginExplicitRetry()
        }
        guard let id = loadState.startRequest(more: true) else { return }
        let authRevision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.browseFavorites(
                BrowseRequest(
                    scope: .favorites,
                    sorts: sorts,
                    offset: pagination.offset,
                    limit: pageSize,
                    filter: effectiveFilter
                )
            )
        }
        if loadState.finishRequest(id) {
            if let outcome {
                guard let page = outcome.applyLoadMore(to: &loadState) else { return }
                let previousCount = items.count
                itemMembership.appendUnique(page.items, to: &items) { $0.id }
                pagination.advance(count: page.items.count, total: page.total, grew: items.count > previousCount)
                total = page.items.isEmpty ? items.count : page.total
            } else {
                pagination.cancelPage(
                    unexpected: loadState.cancellationIsUnexpected(since: authRevision)
                )
            }
        }
    }

    private func waitForActiveLoad() async {
        guard isLoading, !Task.isCancelled else { return }
        await loadWaiters.wait(
            whileActive: { [weak self] in self?.isLoading ?? false },
            onRegister: { [weak self] in self?.onLoadWaiterRegistered?() }
        )
    }

    private func notifyLoadFinished() {
        loadWaiters.notifyFinished()
    }
}
