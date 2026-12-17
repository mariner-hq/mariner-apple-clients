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

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int

    public init(sort: PersonSortOption = .credits, role: PersonRoleFilter = .all, pageSize: Int = 40) {
        self.sort = sort
        self.role = role
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        people.count < total
    }

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        people = []
        total = 0
        let outcome = await StoreOperation.run {
            try await client.people(offset: 0, limit: pageSize, sort: sort, role: role)
        }
        if let page = outcome.applyPrimary(to: &loadState) {
            people = page.people
            total = page.total
        }
    }

    public func setSort(_ option: PersonSortOption, client: MarinerClient) async {
        guard option != sort, !loadState.isLoading else { return }
        sort = option
        await load(client: client)
    }

    public func setRole(_ option: PersonRoleFilter, client: MarinerClient) async {
        guard option != role, !loadState.isLoading else { return }
        role = option
        await load(client: client)
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !loadState.isLoading, !loadState.isLoadingMore else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }
        let outcome = await StoreOperation.run {
            try await client.people(
                offset: people.count,
                limit: pageSize,
                sort: sort,
                role: role
            )
        }
        if let page = outcome.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.people, to: &people) { $0.id }
            total = page.people.isEmpty ? people.count : page.total
        }
    }
}
