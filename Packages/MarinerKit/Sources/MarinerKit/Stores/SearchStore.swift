import Foundation
import Observation

/// Search tabs. Movie and TV scopes use the server media type filter and keep
/// server pagination; All and People request the unfiltered response, because
/// people are matched independently of media type and capped at twenty by the
/// server. Music is not a searchable surface and is filtered client-side.
public enum SearchScope: String, Sendable, CaseIterable, Hashable, Identifiable {
    case all
    case movie
    case tv
    case people

    public var id: String { rawValue }

    /// The `type` query the server accepts for this scope. People is a viewer
    /// scope, not a server media type, so it never sends an unsupported value.
    public var serverType: String? {
        switch self {
        case .movie: "movie"
        case .tv: "tv"
        case .all, .people: nil
        }
    }

    init(serverType: String?) {
        switch serverType?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "movie": self = .movie
        case "tv": self = .tv
        default: self = .all
        }
    }

    /// Whether a discovery entry belongs to this tab. Music is hidden from
    /// every surface, and the People tab never shows media cards.
    public func includes(_ entry: LibraryEntry) -> Bool {
        switch self {
        case .all:
            if case .music = entry { return false }
            return true
        case .movie:
            if case .movie = entry { return true }
            return false
        case .tv:
            if case .tv = entry { return true }
            return false
        case .people:
            return false
        }
    }
}

/// The settled or pending presentation for a search screen. Derived from the
/// store's public state so every loading, empty, filtered, people-only and
/// pagination state is deterministic without a view.
public enum SearchPresentation: Equatable, Sendable {
    case discovery
    case loading
    case failed(String)
    case empty(SearchResponse)
    case tabEmpty(SearchResponse, scope: SearchScope)
    case filteredEmptyYet(SearchResponse)
    case peopleOnly(SearchResponse)
    case results(SearchResponse)

    public init(
        hasQuery: Bool,
        scope: SearchScope,
        isCurrent: Bool,
        results: SearchResponse?,
        errorMessage: String?,
        hasMore: Bool
    ) {
        if !hasQuery {
            self = .discovery
            return
        }
        if !isCurrent {
            self = .loading
            return
        }
        guard let results else {
            if let errorMessage {
                self = .failed(errorMessage)
            } else {
                self = .loading
            }
            return
        }
        let hasItems = !results.items.isEmpty
        let hasPeople = !results.people.isEmpty
        if hasItems || hasPeople {
            switch scope {
            case .people:
                self = hasPeople ? .results(results) : .tabEmpty(results, scope: .people)
            case .movie, .tv:
                if hasItems {
                    self = .results(results)
                } else if hasMore {
                    self = .filteredEmptyYet(results)
                } else {
                    self = .tabEmpty(results, scope: scope)
                }
            case .all:
                if hasItems {
                    self = .results(results)
                } else if hasMore {
                    self = .filteredEmptyYet(results)
                } else {
                    self = .peopleOnly(results)
                }
            }
            return
        }
        if let errorMessage {
            self = .failed(errorMessage)
            return
        }
        switch scope {
        case .people:
            self = .empty(results)
        case .all:
            self = hasMore ? .filteredEmptyYet(results) : .empty(results)
        case .movie, .tv:
            self = hasMore ? .filteredEmptyYet(results) : .tabEmpty(results, scope: scope)
        }
    }

    /// Standalone states center in the viewport instead of top-aligning.
    public var isStandaloneState: Bool {
        switch self {
        case .discovery, .results: false
        case .loading, .failed, .empty, .tabEmpty, .filteredEmptyYet, .peopleOnly: true
        }
    }

    /// Settled response used for suggestions and the accessible count.
    public var settledResults: SearchResponse? {
        switch self {
        case let .empty(results),
             let .tabEmpty(results, _),
             let .filteredEmptyYet(results),
             let .peopleOnly(results),
             let .results(results):
            results
        case .discovery, .loading, .failed:
            nil
        }
    }

    /// Accessible result count for a settled response, or nil while pending.
    public func resultCount(in scope: SearchScope) -> Int? {
        guard let results = settledResults else { return nil }
        return scope == .people ? results.people.count : results.items.count
    }
}

/// Debounced-content search state with pagination, suggestion, people hits and
/// client-side music filtering that preserves raw server paging offsets.
@MainActor
@Observable
public final class SearchStore {
    public private(set) var results: SearchResponse?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private var activeQuery = ""
    private var activeScope: SearchScope = .all
    private var pagination = StorePagination()
    @ObservationIgnored private var itemMembership = StoreMembership()
    @ObservationIgnored private var peopleMembership = StoreMembership()

    public init() {}

    /// People are capped and unpaginated by the server, so only media scopes
    /// offer another page.
    public var hasMore: Bool {
        activeScope != .people && pagination.hasMore
    }

    public func clear() {
        activeQuery = ""
        activeScope = .all
        results = nil
        pagination = StorePagination()
        itemMembership.reset()
        peopleMembership.reset()
        loadState = StoreLoadState()
    }

    /// True when the store's latest committed search belongs to this query and
    /// scope. Views use it to show a pending state instead of stale hits.
    public func matches(query: String, scope: SearchScope) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && activeQuery == trimmed && activeScope == scope
    }

    public func matches(query: String, type: String?) -> Bool {
        matches(query: query, scope: SearchScope(serverType: type))
    }

    /// True when this exact query and scope already has a settled response.
    /// Reappearing from a pushed detail can skip its debounce task without
    /// clearing results, loaded pages or scroll position, including while an
    /// in-flight page is being appended to those settled results. An expired
    /// authorization is settled as well so reentry does not repeat the 401.
    public func isSettled(query: String, scope: SearchScope) -> Bool {
        matches(query: query, scope: scope)
            && !isLoading
            && (results != nil || authExpired)
    }

    public func search(query: String, scope: SearchScope, client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        guard !authExpired else { return }
        guard let id = loadState.startRequest() else { return }
        if activeQuery != trimmed || activeScope != scope {
            results = nil
            pagination = StorePagination()
            itemMembership.reset()
            peopleMembership.reset()
        }
        activeQuery = trimmed
        activeScope = scope
        let outcome = await StoreOperation.cancellable {
            try await client.search(query: trimmed, type: scope.serverType, offset: 0, limit: 20)
        }
        if loadState.finishRequest(id), let response = outcome?.applyPrimary(to: &loadState) {
            let normalizedResponse = normalized(
                response,
                items: visibleItems(response.items, scope: scope)
            )
            itemMembership.replace(with: normalizedResponse.items) { $0.id }
            peopleMembership.replace(with: normalizedResponse.people) { $0.id }
            results = normalizedResponse
            pagination.replace(count: response.items.count, total: response.total)
        }
    }

    public func search(query: String, type: String?, client: MarinerClient) async {
        await search(query: query, scope: SearchScope(serverType: type), client: client)
    }

    public func loadMore(scope: SearchScope, client: MarinerClient) async {
        guard !Task.isCancelled, !authExpired, let results, hasMore,
              scope == activeScope else { return }
        if pagination.requiresExplicitRetry(state: loadState, hasMore: hasMore) {
            pagination.beginExplicitRetry()
        }
        guard let id = loadState.startRequest(more: true) else { return }
        let authRevision = loadState.authRevision
        let query = activeQuery
        let offset = pagination.offset
        let outcome = await StoreOperation.cancellable {
            try await client.search(
                query: query,
                type: scope.serverType,
                offset: offset,
                limit: 20
            )
        }
        if loadState.finishRequest(id) {
            if let outcome {
                guard let page = outcome.applyLoadMore(to: &loadState) else { return }
                var appended = results.items
                let visible = visibleItems(page.items, scope: scope)
                itemMembership.appendUnique(visible, to: &appended) { $0.id }
                pagination.advance(count: page.items.count, total: page.total, grew: appended.count > results.items.count)
                var people = results.people
                peopleMembership.appendUnique(page.people, to: &people) { $0.id }
                self.results = SearchResponse(
                    items: appended,
                    people: people,
                    suggestion: page.suggestion ?? results.suggestion,
                    total: page.total,
                    offset: 0,
                    limit: results.limit
                )
            } else {
                pagination.cancelPage(
                    unexpected: loadState.cancellationIsUnexpected(since: authRevision)
                )
            }
        }
    }

    public func loadMore(type: String?, client: MarinerClient) async {
        await loadMore(scope: SearchScope(serverType: type), client: client)
    }

    private func normalized(_ response: SearchResponse, items: [LibraryEntry]) -> SearchResponse {
        var unique: [LibraryEntry] = []
        StorePagination.appendUnique(items, to: &unique) { $0.id }
        return SearchResponse(
            items: unique,
            people: response.people,
            suggestion: response.suggestion,
            total: response.total,
            offset: response.offset,
            limit: response.limit
        )
    }

    private func visibleItems(_ items: [LibraryEntry], scope: SearchScope) -> [LibraryEntry] {
        items.filter { entry in
            if case .music = entry { return false }
            switch scope {
            case .movie, .tv, .all:
                return scope.includes(entry)
            case .people:
                // People scope ignores media cards but keeps whether media
                // exists to distinguish a tab-empty state from no results.
                return true
            }
        }
    }
}
