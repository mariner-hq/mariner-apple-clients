import Foundation
import Observation

/// Paginated people directory with sort and multi-role filters.
@MainActor
@Observable
public final class PeopleStore {
    public private(set) var people: [Person] = []
    public private(set) var total = 0
    public private(set) var sort: PersonSortOption
    public private(set) var roles: Set<PersonRole>
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private var pagination = StorePagination()
    @ObservationIgnored private var peopleMembership = StoreMembership()

    public init(
        sort: PersonSortOption = .credits,
        role: PersonRoleFilter = .all,
        pageSize: Int = 40
    ) {
        self.sort = sort
        self.roles = role.role.map { Set([$0]) } ?? []
        self.pageSize = pageSize
    }

    public init(
        sort: PersonSortOption = .credits,
        roles: Set<PersonRole>,
        pageSize: Int = 40
    ) {
        self.sort = sort
        self.roles = roles
        self.pageSize = pageSize
    }

    /// Compatibility projection of the single-role API. Multi-role selections
    /// report `.all` here; new views read `roles` and `selectedRoles` instead.
    public var role: PersonRoleFilter {
        guard roles.count == 1, let only = roles.first else { return .all }
        return PersonRoleFilter(role: only)
    }

    /// Selected roles in stable UI and request order.
    public var selectedRoles: [PersonRole] {
        PersonRole.allCases.filter(roles.contains)
    }

    public var isFiltered: Bool {
        !roles.isEmpty
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let requestedSort = sort
        let requestedRoles = roles
        let outcome = await StoreOperation.cancellable {
            try await client.people(
                offset: 0,
                limit: pageSize,
                sort: requestedSort,
                roles: requestedRoles
            )
        }
        guard loadState.finishRequest(id),
              sort == requestedSort,
              roles == requestedRoles,
              let page = outcome?.applyPrimary(to: &loadState) else { return }
        var unique: [Person] = []
        StorePagination.appendUnique(page.people, to: &unique) { $0.id }
        peopleMembership.replace(with: unique) { $0.id }
        people = unique
        total = page.total
        hasLoaded = true
        pagination.replace(count: page.people.count, total: total)
    }

    public func setSort(_ option: PersonSortOption, client: MarinerClient) async {
        guard option != sort, !Task.isCancelled else { return }
        sort = option
        resetListing()
        await load(client: client)
    }

    public func setRoles(_ options: Set<PersonRole>, client: MarinerClient) async {
        guard options != roles, !Task.isCancelled else { return }
        roles = options
        resetListing()
        await load(client: client)
    }

    public func toggleRole(_ option: PersonRole, client: MarinerClient) async {
        var updated = roles
        if updated.contains(option) {
            updated.remove(option)
        } else {
            updated.insert(option)
        }
        await setRoles(updated, client: client)
    }

    /// Compatibility single-role setter. Passing `.all` clears role filters.
    public func setRole(_ option: PersonRoleFilter, client: MarinerClient) async {
        let updated = option.role.map { Set([$0]) } ?? []
        await setRoles(updated, client: client)
    }

    private func resetListing() {
        peopleMembership.reset()
        people = []
        total = 0
        hasLoaded = false
        pagination = StorePagination()
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let id = loadState.startRequest(more: true) else { return }
        let requestedSort = sort
        let requestedRoles = roles
        let outcome = await StoreOperation.cancellable {
            try await client.people(
                offset: pagination.offset,
                limit: pageSize,
                sort: requestedSort,
                roles: requestedRoles
            )
        }
        guard loadState.finishRequest(id),
              sort == requestedSort,
              roles == requestedRoles,
              let page = outcome?.applyLoadMore(to: &loadState) else { return }
        let previousCount = people.count
        peopleMembership.appendUnique(page.people, to: &people) { $0.id }
        pagination.advance(count: page.people.count, total: page.total, grew: people.count > previousCount)
        total = page.people.isEmpty ? people.count : page.total
    }
}
