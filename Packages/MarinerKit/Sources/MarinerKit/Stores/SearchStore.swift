import Foundation
import Observation

/// Debounced-content search state with pagination, suggestion and people hits.
@MainActor
@Observable
public final class SearchStore {
    public private(set) var results: SearchResponse?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private var activeQuery = ""
    @ObservationIgnored private var searchGeneration = 0

    public init() {}

    public var hasMore: Bool {
        results?.hasMore ?? false
    }

    public func clear() {
        searchGeneration += 1
        activeQuery = ""
        results = nil
        loadState.isLoading = false
        loadState.isLoadingMore = false
        loadState.errorMessage = nil
        loadState.loadMoreError = nil
    }

    public func search(query: String, type: String?, client: MarinerClient) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        searchGeneration += 1
        let generation = searchGeneration
        activeQuery = trimmed
        loadState.beginLoad()
        defer {
            if searchGeneration == generation {
                loadState.finishLoad()
            }
        }
        let outcome = await StoreOperation.run {
            try await client.search(query: trimmed, type: type, offset: 0, limit: 20)
        }
        guard searchGeneration == generation else { return }
        if let response = outcome.value {
            guard activeQuery == trimmed else { return }
            _ = outcome.applyPrimary(to: &loadState)
            results = response
        } else {
            _ = outcome.applyPrimary(to: &loadState)
        }
    }

    public func loadMore(type: String?, client: MarinerClient) async {
        let generation = searchGeneration
        guard let results, hasMore, !loadState.isLoading, !loadState.isLoadingMore else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }
        let outcome = await StoreOperation.run {
            try await client.search(
                query: activeQuery,
                type: type,
                offset: results.items.count,
                limit: 20
            )
        }
        if let page = outcome.value {
            guard generation == searchGeneration else { return }
            _ = outcome.applyLoadMore(to: &loadState)
            var appended = results.items
            StorePagination.appendUnique(page.items, to: &appended) { $0.id }
            var people = results.people
            StorePagination.appendUnique(page.people, to: &people) { $0.id }
            self.results = SearchResponse(
                items: appended,
                people: people,
                suggestion: page.suggestion ?? results.suggestion,
                total: page.total,
                offset: 0,
                limit: results.limit
            )
        } else {
            _ = outcome.applyLoadMore(to: &loadState)
        }
    }
}
