import Foundation
import Observation

/// Paginated flat favorites listing with sort changes.
@MainActor
@Observable
public final class FavoritesStore {
    public private(set) var items: [MediaItem] = []
    public private(set) var total = 0
    public private(set) var sort: BrowseSort
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var errorMessage: String?
    public private(set) var loadMoreError: String?
    public private(set) var authExpired = false

    private let pageSize: Int

    public init(sort: BrowseSort = .addedDesc, pageSize: Int = 40) {
        self.sort = sort
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        items.count < total
    }

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
        items = []
        total = 0
        defer { isLoading = false }
        do {
            let page = try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [sort], limit: pageSize)
            )
            items = page.items
            total = page.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setSort(_ option: BrowseSort, client: MarinerClient) async {
        guard option != sort, !isLoading else { return }
        sort = option
        await load(client: client)
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }
        do {
            let page = try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [sort], offset: items.count, limit: pageSize)
            )
            var seen = Set(items.map(\.id))
            for item in page.items where !seen.contains(item.id) {
                items.append(item)
                seen.insert(item.id)
            }
            total = page.items.isEmpty ? items.count : page.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            loadMoreError = error.localizedDescription
        }
    }
}
