import Foundation
import Observation

@MainActor
@Observable
public final class ActivityStore {
    public private(set) var entries: [ActivityEntry] = []
    public private(set) var total = 0
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage ?? loadState.loadMoreError }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let perPage: Int
    private var page = 0
    private var pagination = StorePagination()

    public init(perPage: Int = 50) {
        self.perPage = perPage
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.activityFeed(page: 0, perPage: perPage)
        }
        if loadState.finishRequest(id), let response = outcome?.applyPrimary(to: &loadState) {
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
            pagination.advance(count: response.items.count, total: response.total)
            total = response.items.isEmpty ? entries.count : response.total
        }
    }
}
