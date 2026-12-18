import Foundation
import Observation

/// Paginated people directory with sort and role filters.
@MainActor
@Observable
public final class PeopleStore {
    public private(set) var people: [Person] = []
    public private(set) var total = 0
    public private(set) var sort: PersonSortOption
    public private(set) var role: PersonRoleFilter
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private var pagination = StorePagination()

    public init(sort: PersonSortOption = .credits, role: PersonRoleFilter = .all, pageSize: Int = 40) {
        self.sort = sort
        self.role = role
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.people(offset: 0, limit: pageSize, sort: sort, role: role)
        }
        if loadState.finishRequest(id), let page = outcome?.applyPrimary(to: &loadState) {
            people = page.people
            total = page.total
            hasLoaded = true
            pagination.replace(count: page.people.count, total: total)
        }
    }

    public func setSort(_ option: PersonSortOption, client: MarinerClient) async {
        guard option != sort, !Task.isCancelled else { return }
        sort = option
        resetListing()
        await load(client: client)
    }

    public func setRole(_ option: PersonRoleFilter, client: MarinerClient) async {
        guard option != role, !Task.isCancelled else { return }
        role = option
        resetListing()
        await load(client: client)
    }

    private func resetListing() {
        people = []
        total = 0
        hasLoaded = false
        pagination = StorePagination()
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let id = loadState.startRequest(more: true) else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.people(
                offset: pagination.offset,
                limit: pageSize,
                sort: sort,
                role: role
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.people, to: &people) { $0.id }
            pagination.advance(count: page.people.count, total: page.total)
            total = page.people.isEmpty ? people.count : page.total
        }
    }
}
