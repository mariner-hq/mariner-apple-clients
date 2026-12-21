import Foundation
import MarinerKit
import Observation

/// Paginated favorites listing for the macOS browse controls. It mirrors the
/// shared `FavoritesStore` request, ordering, dedupe, pagination and expiry
/// behavior while accepting an arbitrary validated `BrowseFilterNode` tree so
/// recursive AND/OR filters work identically on Favorites.
@MainActor
@Observable
final class MacBrowseFavoritesStore {
    private(set) var items: [MediaItem] = []
    private(set) var total = 0
    private(set) var sorts: [BrowseSort]
    private(set) var filterNode: BrowseFilterNode?
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var errorMessage: String?
    private(set) var loadMoreError: String?
    private(set) var authExpired = false

    private let pageSize: Int
    private let defaultSort: BrowseSort = .addedDesc
    private var offset = 0
    private var hasMoreValue = false
    @ObservationIgnored private var requestID: UUID?

    var sort: BrowseSort { sorts.first ?? defaultSort }
    var hasMore: Bool { hasMoreValue }

    init(
        sort: BrowseSort = .addedDesc,
        filterNode: BrowseFilterNode? = nil,
        pageSize: Int = 40
    ) {
        sorts = [sort]
        self.filterNode = filterNode
        self.pageSize = pageSize
    }

    convenience init(
        sorts: [BrowseSort],
        filterNode: BrowseFilterNode? = nil,
        pageSize: Int = 40
    ) {
        let normalized = BrowseSort.normalized(sorts, fallback: .addedDesc)
        self.init(sort: normalized[0], filterNode: filterNode, pageSize: pageSize)
        self.sorts = normalized
    }

    func load(client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        loadMoreError = nil
        do {
            let page = try await client.browseFavorites(
                BrowseRequest(
                    scope: .favorites,
                    sorts: sorts,
                    limit: pageSize,
                    filter: filterNode
                )
            )
            guard requestID == id else { return }
            requestID = nil
            isLoading = false
            guard !Task.isCancelled else { return }
            items = page.items
            total = page.total
            hasLoaded = true
            offset = page.items.count
            hasMoreValue = !page.items.isEmpty && offset < total
            authExpired = false
        } catch {
            guard requestID == id else { return }
            requestID = nil
            isLoading = false
            guard !isCancelled(error) else { return }
            applyPrimaryFailure(error)
        }
    }

    func setSort(_ option: BrowseSort, client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let updated = BrowseSort.normalized([option] + sorts.dropFirst(), fallback: defaultSort)
        guard updated != sorts else { return }
        sorts = updated
        resetListing()
        await load(client: client)
    }

    func setSorts(_ newSorts: [BrowseSort], client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let updated = BrowseSort.normalized(newSorts, fallback: defaultSort)
        guard updated != sorts else { return }
        sorts = updated
        resetListing()
        await load(client: client)
    }

    func setFilterNode(_ newFilter: BrowseFilterNode?, client: MarinerClient) async {
        guard newFilter != filterNode, !Task.isCancelled else { return }
        filterNode = newFilter
        resetListing()
        await load(client: client)
    }

    func loadMore(client: MarinerClient) async {
        guard hasMoreValue, requestID == nil, !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        isLoadingMore = true
        loadMoreError = nil
        do {
            let page = try await client.browseFavorites(
                BrowseRequest(
                    scope: .favorites,
                    sorts: sorts,
                    offset: offset,
                    limit: pageSize,
                    filter: filterNode
                )
            )
            guard requestID == id else { return }
            requestID = nil
            isLoadingMore = false
            guard !Task.isCancelled else { return }
            appendUnique(page.items)
            if page.items.isEmpty {
                hasMoreValue = false
                total = items.count
            } else {
                offset += page.items.count
                total = page.total
                hasMoreValue = offset < total
            }
            authExpired = false
        } catch {
            guard requestID == id else { return }
            requestID = nil
            isLoadingMore = false
            guard !isCancelled(error) else { return }
            if case MarinerError.unauthorized = error {
                authExpired = true
            } else {
                loadMoreError = error.localizedDescription
            }
        }
    }

    private func appendUnique(_ incoming: [MediaItem]) {
        var seen = Set(items.map(\.id))
        for item in incoming where seen.insert(item.id).inserted {
            items.append(item)
        }
    }

    private func resetListing() {
        items = []
        total = 0
        hasLoaded = false
        offset = 0
        hasMoreValue = false
    }

    private func isCancelled(_ error: Error) -> Bool {
        Task.isCancelled
            || error is CancellationError
            || (error as? URLError)?.code == .cancelled
    }

    private func applyPrimaryFailure(_ error: Error) {
        if case MarinerError.unauthorized = error {
            authExpired = true
            errorMessage = MarinerError.unauthorized.localizedDescription
        } else {
            errorMessage = error.localizedDescription
        }
    }
}
