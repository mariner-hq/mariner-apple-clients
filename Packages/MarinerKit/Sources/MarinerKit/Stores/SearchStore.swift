import Foundation
import Observation

/// Debounced-content search state with pagination, suggestion and people hits.
@MainActor
@Observable
public final class SearchStore {
    public private(set) var results: SearchResponse?
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var errorMessage: String?
    public private(set) var loadMoreError: String?
    public private(set) var authExpired = false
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
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        loadMoreError = nil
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
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
        defer {
            if searchGeneration == generation {
                isLoading = false
            }
        }
        do {
            let response = try await client.search(query: trimmed, type: type, offset: 0, limit: 20)
            guard searchGeneration == generation, activeQuery == trimmed else { return }
            results = response
            authExpired = false
        } catch MarinerError.unauthorized {
            guard searchGeneration == generation else { return }
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            guard searchGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func loadMore(type: String?, client: MarinerClient) async {
        let generation = searchGeneration
        guard let results, hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }
        do {
            let page = try await client.search(
                query: activeQuery,
                type: type,
                offset: results.items.count,
                limit: 20
            )
            guard generation == searchGeneration else { return }
            var seen = Set(results.items.map(\.id))
            var appended = results.items
            for entry in page.items where !seen.contains(entry.id) {
                appended.append(entry)
                seen.insert(entry.id)
            }
            var people = results.people
            var seenPeople = Set(people.map(\.id))
            for person in page.people where !seenPeople.contains(person.id) {
                people.append(person)
                seenPeople.insert(person.id)
            }
            self.results = SearchResponse(
                items: appended,
                people: people,
                suggestion: page.suggestion ?? results.suggestion,
                total: page.total,
                offset: 0,
                limit: results.limit
            )
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            loadMoreError = error.localizedDescription
        }
    }
}
