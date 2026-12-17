import Foundation
import Observation

@MainActor
@Observable
public final class ActivityStore {
    public private(set) var entries: [ActivityEntry] = []
    public private(set) var total = 0
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    private let perPage: Int
    private var page = 0

    public init(perPage: Int = 50) {
        self.perPage = perPage
    }

    public var hasMore: Bool {
        entries.count < total
    }

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        page = 0
        defer { isLoading = false }
        do {
            let response = try await client.activityFeed(page: 0, perPage: perPage)
            entries = response.items
            total = response.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let nextPage = page + 1
            let response = try await client.activityFeed(page: nextPage, perPage: perPage)
            page = nextPage
            var seen = Set(entries.map(\.id))
            for entry in response.items where !seen.contains(entry.id) {
                entries.append(entry)
                seen.insert(entry.id)
            }
            total = response.items.isEmpty ? entries.count : response.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
