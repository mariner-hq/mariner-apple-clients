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

    public init() {}

    public var hasMore: Bool {
        results?.hasMore ?? false
    }

    public func clear() {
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
        activeQuery = trimmed
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
        results = nil
        do {
            let response = try await client.search(query: trimmed, type: type, offset: 0, limit: 20)
            guard activeQuery == trimmed else { return }
            results = response
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    public func loadMore(type: String?, client: MarinerClient) async {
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
