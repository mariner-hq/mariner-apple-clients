import Foundation
import Observation

/// Owns one paginated browse listing: first page, sort changes and keyset or
/// offset page loads. Reusable for any `BrowseScope` (library, genre, person,
/// collection, favorites) and shareable across platforms.
@MainActor
@Observable
public final class BrowseStore {
    public let scope: BrowseScope
    /// Immutable surface constraint (for example a Movies/TV section's pinned
    /// kind membership) combined with the viewer's editable `filter`.
    public let baseFilter: BrowseFilterNode?
    public private(set) var sorts: [BrowseSort]
    public private(set) var filter: BrowseFilter
    /// Validated arbitrary viewer filter tree, mutually exclusive with the
    /// typed `filter` convenience. When set, it replaces the typed chips in the
    /// effective filter; the pinned `baseFilter` still wraps it in an outer AND.
    public private(set) var filterNode: BrowseFilterNode?
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0
    public private(set) var nextCursor: String?
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private var pagination = StorePagination()
    private var listingGeneration: UInt64 = 0
    @ObservationIgnored private var itemMembership = StoreMembership()
    @ObservationIgnored private var consumedCursors: Set<String> = []
    @ObservationIgnored private var loadWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }

    /// Primary sort compatibility view; the full ordered list is `sorts`.
    public var sort: BrowseSort { sorts.first ?? .titleAsc }

    public var appliedFilterCount: Int { viewerFilterNode?.clauseCount ?? 0 }

    private var viewerFilterNode: BrowseFilterNode? {
        filterNode ?? filter.node
    }

    public init(
        scope: BrowseScope,
        sort: BrowseSort = .titleAsc,
        filter: BrowseFilter = BrowseFilter(),
        baseFilter: BrowseFilterNode? = nil,
        pageSize: Int = 40
    ) {
        self.scope = scope
        self.sorts = [sort]
        self.filter = filter
        self.filterNode = nil
        self.baseFilter = baseFilter
        self.pageSize = pageSize
    }

    public convenience init(
        scope: BrowseScope,
        sorts: [BrowseSort],
        filter: BrowseFilter = BrowseFilter(),
        baseFilter: BrowseFilterNode? = nil,
        pageSize: Int = 40
    ) {
        let normalized = BrowseSort.normalized(sorts, fallback: .titleAsc)
        self.init(
            scope: scope,
            sort: normalized[0],
            filter: filter,
            baseFilter: baseFilter,
            pageSize: pageSize
        )
        self.sorts = normalized
    }

    /// The complete server filter tree: the pinned surface clause first, then
    /// the viewer's typed chips or validated arbitrary tree in an AND group
    /// when both exist.
    private var effectiveFilter: BrowseFilterNode? {
        switch (baseFilter, viewerFilterNode) {
        case (nil, nil):
            return nil
        case let (base?, nil):
            return base
        case let (nil, user?):
            return user
        case let (base?, user?):
            return .group(conjunction: "and", children: [base, user])
        }
    }

    public var hasMore: Bool {
        nextCursor != nil || pagination.hasMore
    }

    public var itemCountLabel: String {
        total == 1 ? "1 title" : "\(total) titles"
    }

    /// Loads the first page only when this listing has no completed load yet.
    /// Re-entering the screen reuses loaded rows without another request;
    /// overlapping entries share the active request and its failure, expiry or
    /// cancellation outcome. A waiter released by cancel returns promptly, and
    /// only a still-current waiter recovers when the initiating request was
    /// cancelled. Authentication expiry is never retried automatically.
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
            try await client.browse(
                BrowseRequest(scope: scope, sorts: sorts, limit: pageSize, filter: effectiveFilter)
            )
        }
        if loadState.finishRequest(id) {
            if let page = outcome?.applyPrimary(to: &loadState) {
                consumedCursors.removeAll()
                itemMembership.replace(with: page.items) { $0.id }
                items = page.items
                total = page.total
                nextCursor = page.items.isEmpty ? nil : page.nextCursor?.trimmedNonEmpty
                hasLoaded = true
                pagination.replace(count: page.items.count, total: total)
            }
            notifyLoadFinished()
        }
    }

    public func setSort(_ newSort: BrowseSort, client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let updated = BrowseSort.normalized([newSort] + sorts.dropFirst(), fallback: .titleAsc)
        guard updated != sorts else { return }
        sorts = updated
        resetListing()
        await load(client: client)
    }

    public func setSorts(_ newSorts: [BrowseSort], client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let updated = BrowseSort.normalized(newSorts, fallback: .titleAsc)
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
    /// resetting the listing. `baseFilter`, sorts and pagination semantics stay
    /// unchanged.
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
        consumedCursors.removeAll()
        itemMembership.reset()
        items = []
        total = 0
        nextCursor = nil
        hasLoaded = false
        pagination = StorePagination()
    }

    private func waitForActiveLoad() async {
        guard isLoading, !Task.isCancelled else { return }
        let waiter = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isLoading, !Task.isCancelled {
                    loadWaiters[waiter] = continuation
                    onLoadWaiterRegistered?()
                } else {
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.cancelWaiter(waiter)
            }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let continuation = loadWaiters.removeValue(forKey: id) else { return }
        continuation.resume()
    }

    private func notifyLoadFinished() {
        guard !loadWaiters.isEmpty else { return }
        let waiters = loadWaiters
        loadWaiters.removeAll()
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let id = loadState.startRequest(more: true) else { return }

        let request = BrowseRequest(
            scope: scope,
            sorts: sorts,
            cursor: nextCursor,
            offset: nextCursor == nil ? pagination.offset : nil,
            limit: pageSize,
            filter: effectiveFilter
        )
        let outcome = await StoreOperation.cancellable { try await client.browse(request) }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            let previousCount = items.count
            itemMembership.appendUnique(page.items, to: &items) { $0.id }
            total = page.total
            // Keyset pages can overlap. Fall back to the visible boundary
            // on a cursor cycle, but never consume a cursor on failure.
            if let cursor = request.cursor { consumedCursors.insert(cursor) }
            pagination.advance(
                count: page.items.count,
                total: total,
                grew: items.count > previousCount,
                keysetBoundary: request.cursor == nil ? nil : items.count
            )
            if page.items.isEmpty {
                nextCursor = nil
                total = min(total, items.count)
            } else {
                nextCursor = page.nextCursor?.trimmedNonEmpty.flatMap {
                    consumedCursors.contains($0) ? nil : $0
                }
            }
        }
    }
}
