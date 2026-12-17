import Foundation
import Observation

/// Owns one paginated browse listing: first page, sort changes and keyset or
/// offset page loads. Reusable for any `BrowseScope` (library, genre, person,
/// collection, favorites) and shareable across platforms.
@MainActor
@Observable
public final class BrowseStore {
    public let scope: BrowseScope
    public private(set) var sort: BrowseSort
    public private(set) var filter: BrowseFilter
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0
    public private(set) var nextCursor: String?
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var errorMessage: String?
    public private(set) var loadMoreError: String?
    public private(set) var authExpired = false

    private let pageSize: Int
    @ObservationIgnored private var loadGeneration = 0

    public init(
        scope: BrowseScope,
        sort: BrowseSort = .titleAsc,
        filter: BrowseFilter = BrowseFilter(),
        pageSize: Int = 40
    ) {
        self.scope = scope
        self.sort = sort
        self.filter = filter
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        if let nextCursor = nextCursor?.trimmedNonEmpty { return !nextCursor.isEmpty }
        return items.count < total
    }

    public var itemCountLabel: String {
        total == 1 ? "1 title" : "\(total) titles"
    }

    public func load(client: MarinerClient) async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }
        do {
            let page = try await client.browse(
                BrowseRequest(scope: scope, sorts: [sort], limit: pageSize, filter: filter.node)
            )
            guard loadGeneration == generation else { return }
            items = page.items
            total = page.total
            nextCursor = page.nextCursor
            authExpired = false
        } catch MarinerError.unauthorized {
            guard loadGeneration == generation else { return }
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            guard loadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func setSort(_ newSort: BrowseSort, client: MarinerClient) async {
        guard newSort != sort else { return }
        sort = newSort
        await load(client: client)
    }

    public func setFilter(_ newFilter: BrowseFilter, client: MarinerClient) async {
        guard newFilter != filter else { return }
        filter = newFilter
        await load(client: client)
    }

    public func loadMore(client: MarinerClient) async {
        let generation = loadGeneration
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }

        let request = BrowseRequest(
            scope: scope,
            sorts: [sort],
            cursor: nextCursor?.trimmedNonEmpty,
            offset: nextCursor?.trimmedNonEmpty == nil ? items.count : nil,
            limit: pageSize,
            filter: filter.node
        )
        do {
            let page = try await client.browse(request)
            guard generation == loadGeneration else { return }
            append(page.items)
            total = page.total
            if page.items.isEmpty {
                nextCursor = nil
                total = min(total, items.count)
            } else {
                nextCursor = page.nextCursor
            }
            authExpired = false
        } catch MarinerError.unauthorized {
            guard generation == loadGeneration else { return }
            authExpired = true
        } catch {
            guard generation == loadGeneration else { return }
            loadMoreError = error.localizedDescription
        }
    }

    private func append(_ incoming: [LibraryEntry]) {
        var seen = Set(items.map(\.id))
        for entry in incoming where !seen.contains(entry.id) {
            items.append(entry)
            seen.insert(entry.id)
        }
    }
}
