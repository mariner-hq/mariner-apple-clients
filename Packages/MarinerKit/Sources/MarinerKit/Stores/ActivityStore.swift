import Foundation
import Observation

@MainActor
@Observable
public final class ActivityStore {
    public private(set) var entries: [ActivityEntry] = []
    public private(set) var total = 0
    public private(set) var hasLoaded = false
    /// Session-local unread IDs. The first successful feed is the read
    /// baseline; only entries that arrive on a later refresh become unread.
    /// Nothing is persisted and the server has no read tracking.
    public private(set) var unreadIDs: Set<String> = []

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage ?? loadState.loadMoreError }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private struct NewestBoundary: Sendable {
        var createdAt: Int
        var ids: Set<String>
    }

    private let perPage: Int
    private var page = 0
    private var pagination = StorePagination()
    @ObservationIgnored private var entryMembership = StoreMembership()
    @ObservationIgnored private var boundary: NewestBoundary?
    @ObservationIgnored private var loadWaiters = StoreLoadWaiters()
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }

    public init(perPage: Int = 50) {
        self.perPage = perPage
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public var unreadCount: Int {
        unreadIDs.count
    }

    public func isUnread(_ entry: ActivityEntry) -> Bool {
        unreadIDs.contains(entry.id)
    }

    /// Loads the first page when the shared store has no completed load yet.
    /// Re-entering the screen after a successful load never repeats requests.
    /// Overlapping entries share the active load and its failure or expiry
    /// outcome; a cancelled waiter returns promptly, and a still-current
    /// waiter recovers when the initiating request was cancelled. Auth expiry
    /// is never retried automatically.
    public func loadIfNeeded(client: MarinerClient) async {
        guard !hasLoaded, !authExpired, !Task.isCancelled else { return }
        while isLoading {
            await waitForActiveLoad()
            guard !Task.isCancelled, !hasLoaded, !authExpired else { return }
            if errorMessage != nil, !isLoading { return }
        }
        guard !hasLoaded, !isLoading, !authExpired, !Task.isCancelled else { return }
        await load(client: client)
    }

    /// Replaces the first page with a fresh server read. Existing entries stay
    /// visible on failure; new arrivals after the baseline become unread.
    public func refresh(client: MarinerClient) async {
        await load(client: client)
    }

    /// Refreshes only after the first successful load baseline exists. Live
    /// hints never load Activity before the viewer opens it for the first time.
    public func refreshIfLoaded(client: MarinerClient) async {
        guard hasLoaded, !authExpired, !Task.isCancelled else { return }
        await refresh(client: client)
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.activityFeed(page: 0, perPage: perPage)
        }
        if loadState.finishRequest(id) {
            if let response = outcome?.applyPrimary(to: &loadState) {
                if hasLoaded {
                    unreadIDs.formUnion(arrivals(in: response.items).map(\.id))
                } else {
                    unreadIDs.removeAll()
                }
                updateBoundary(with: response.items)
                var unique: [ActivityEntry] = []
                StorePagination.appendUnique(response.items, to: &unique) { $0.id }
                entryMembership.replace(with: unique) { $0.id }
                page = 0
                entries = unique
                total = response.total
                hasLoaded = true
                pagination.replace(count: response.items.count, total: response.total)
            }
            notifyLoadFinished()
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard !Task.isCancelled, hasMore else { return }
        if pagination.requiresExplicitRetry(state: loadState, hasMore: hasMore) {
            pagination.beginExplicitRetry()
        }
        guard let id = loadState.startRequest(more: true) else { return }
        let authRevision = loadState.authRevision
        let nextPage = page + 1
        let outcome = await StoreOperation.cancellable {
            try await client.activityFeed(page: nextPage, perPage: perPage)
        }
        if loadState.finishRequest(id) {
            if let outcome {
                guard let response = outcome.applyLoadMore(to: &loadState) else { return }
                updateBoundary(with: response.items)
                page = nextPage
                let previousCount = entries.count
                entryMembership.appendUnique(response.items, to: &entries) { $0.id }
                pagination.advance(
                    count: response.items.count,
                    total: response.total,
                    grew: entries.count > previousCount
                )
                total = response.total
            } else {
                pagination.cancelPage(
                    unexpected: loadState.cancellationIsUnexpected(since: authRevision)
                )
            }
        }
    }

    public func markAllRead() {
        guard !unreadIDs.isEmpty else { return }
        unreadIDs.removeAll()
    }

    private func arrivals(in items: [ActivityEntry]) -> [ActivityEntry] {
        guard let boundary else { return items }
        return items.filter { item in
            if item.createdAt > boundary.createdAt { return true }
            if item.createdAt == boundary.createdAt { return !boundary.ids.contains(item.id) }
            return false
        }
    }

    private func updateBoundary(with items: [ActivityEntry]) {
        guard let newest = items.map(\.createdAt).max() else { return }
        let newestIDs = Set(items.filter { $0.createdAt == newest }.map(\.id))
        guard var current = boundary else {
            boundary = NewestBoundary(createdAt: newest, ids: newestIDs)
            return
        }
        if newest > current.createdAt {
            boundary = NewestBoundary(createdAt: newest, ids: newestIDs)
        } else if newest == current.createdAt {
            current.ids.formUnion(newestIDs)
            boundary = current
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
