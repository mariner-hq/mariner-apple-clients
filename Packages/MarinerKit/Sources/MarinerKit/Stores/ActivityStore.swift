import Foundation
import Observation

@MainActor
@Observable
public final class ActivityStore {
    public private(set) var entries: [ActivityEntry] = []
    public private(set) var total = 0

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private let perPage: Int
    private var page = 0

    public init(perPage: Int = 50) {
        self.perPage = perPage
    }

    public var hasMore: Bool {
        entries.count < total
    }

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        page = 0
        let outcome = await StoreOperation.run {
            try await client.activityFeed(page: 0, perPage: perPage)
        }
        if let response = outcome.applyPrimary(to: &loadState) {
            entries = response.items
            total = response.total
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !loadState.isLoading, !loadState.isLoadingMore else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }
        let nextPage = page + 1
        let outcome = await StoreOperation.run {
            try await client.activityFeed(page: nextPage, perPage: perPage)
        }
        if let response = outcome.applyMutation(to: &loadState) {
            page = nextPage
            StorePagination.appendUnique(response.items, to: &entries) { $0.id }
            total = response.items.isEmpty ? entries.count : response.total
        }
    }
}
