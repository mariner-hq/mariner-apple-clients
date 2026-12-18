import Foundation
import Observation

/// Debounced-content search state with pagination, suggestion and people hits.
@MainActor
@Observable
public final class SearchStore {
    public private(set) var results: SearchResponse?
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private var activeQuery = ""
    private var activeType: String?
    private var pagination = StorePagination()

    public init() {}

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func clear() {
        activeQuery = ""
        activeType = nil
        results = nil
        hasLoaded = false
        pagination = StorePagination()
        loadState = StoreLoadState()
    }

    /// True when the store's latest committed search belongs to this query and
    /// type filter. Views use it to show a pending state instead of stale hits.
    public func matches(query: String, type: String?) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && activeQuery == trimmed && activeType == type
    }

    public func search(query: String, type: String?, client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        guard let id = loadState.startRequest() else { return }
        if activeQuery != trimmed || activeType != type {
            results = nil
            hasLoaded = false
            pagination = StorePagination()
        }
        activeQuery = trimmed
        activeType = type
        let outcome = await StoreOperation.cancellable {
            try await client.search(query: trimmed, type: type, offset: 0, limit: 20)
        }
        if loadState.finishRequest(id), let response = outcome?.applyPrimary(to: &loadState) {
            results = response
            hasLoaded = true
            pagination.replace(count: response.items.count, total: response.total)
        }
    }

    public func loadMore(type: String?, client: MarinerClient) async {
        guard let results, hasMore, type == activeType,
              let id = loadState.startRequest(more: true) else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.search(
                query: activeQuery,
                type: type,
                offset: pagination.offset,
                limit: 20
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            pagination.advance(count: page.items.count, total: page.total)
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
        }
    }
}
