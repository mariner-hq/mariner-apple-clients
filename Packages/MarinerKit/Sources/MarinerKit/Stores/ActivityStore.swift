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
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage ?? loadState.loadMoreError }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let perPage: Int
    private var page = 0
    private var pagination = StorePagination()
    @ObservationIgnored private var seenIDs: Set<String> = []

    public init(perPage: Int = 50) {
        self.perPage = perPage
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public var unreadCount: Int {
        entries.reduce(0) { $0 + (unreadIDs.contains($1.id) ? 1 : 0) }
    }

    public func isUnread(_ entry: ActivityEntry) -> Bool {
        unreadIDs.contains(entry.id)
    }

    /// Loads the first page when the shared store has no completed load yet.
    /// Re-entering the screen after a successful load never repeats requests.
    public func loadIfNeeded(client: MarinerClient) async {
        guard !hasLoaded, !isLoading else { return }
        await load(client: client)
    }

    /// Replaces the first page with a fresh server read. Existing entries stay
    /// visible on failure; newly seen IDs after the baseline become unread.
    public func refresh(client: MarinerClient) async {
        await load(client: client)
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.activityFeed(page: 0, perPage: perPage)
        }
        if loadState.finishRequest(id), let response = outcome?.applyPrimary(to: &loadState) {
            let responseIDs = Set(response.items.map(\.id))
            if hasLoaded {
                let arriving = responseIDs.subtracting(seenIDs)
                unreadIDs.formIntersection(responseIDs)
                unreadIDs.formUnion(arriving)
            } else {
                unreadIDs.removeAll()
            }
            seenIDs.formUnion(responseIDs)
            page = 0
            entries = response.items
            total = response.total
            hasLoaded = true
            pagination.replace(count: entries.count, total: total)
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let id = loadState.startRequest(more: true) else { return }
        let nextPage = page + 1
        let outcome = await StoreOperation.cancellable {
            try await client.activityFeed(page: nextPage, perPage: perPage)
        }
        if loadState.finishRequest(id), let response = outcome?.applyLoadMore(to: &loadState) {
            page = nextPage
            StorePagination.appendUnique(response.items, to: &entries) { $0.id }
            seenIDs.formUnion(response.items.map(\.id))
            pagination.advance(count: response.items.count, total: response.total)
            total = response.items.isEmpty ? entries.count : response.total
        }
    }

    public func markAllRead() {
        guard !unreadIDs.isEmpty else { return }
        unreadIDs.removeAll()
    }
}
