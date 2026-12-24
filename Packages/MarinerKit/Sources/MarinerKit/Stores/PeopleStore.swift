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
    private var listingGeneration: UInt64 = 0
    @ObservationIgnored private var peopleMembership = StoreMembership()
    @ObservationIgnored private var loadWaiters = StoreLoadWaiters()
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }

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

    /// Loads the first page only when this listing has no completed load yet.
    /// Re-entering the screen reuses loaded rows, including an empty directory,
    /// without another request; overlapping entries share the active request
    /// and its failure, expiry or cancellation outcome. A waiter released by
    /// cancel returns promptly, and a still-current waiter recovers when the
    /// initiating request was cancelled. Authentication expiry is never
    /// retried automatically. Explicit `load` remains a replacement reload.
    public func loadIfNeeded(client: MarinerClient) async {
        guard !hasLoaded, !authExpired, !Task.isCancelled else { return }
        let generation = listingGeneration
        while isLoading {
            await waitForActiveLoad()
            guard !Task.isCancelled, !hasLoaded, !authExpired,
                  generation == listingGeneration else { return }
            if errorMessage != nil, !isLoading { return }
        }
        guard !hasLoaded, !isLoading, !authExpired, !Task.isCancelled,
              generation == listingGeneration else { return }
        await load(client: client)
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
        guard loadState.finishRequest(id) else { return }
        defer { notifyLoadFinished() }
        guard sort == requestedSort,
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
        listingGeneration &+= 1
        peopleMembership.reset()
        people = []
        total = 0
        hasLoaded = false
        pagination = StorePagination()
    }

    public func loadMore(client: MarinerClient) async {
        guard !Task.isCancelled, hasMore else { return }
        if pagination.requiresExplicitRetry(state: loadState, hasMore: hasMore) {
            pagination.beginExplicitRetry()
        }
        guard let id = loadState.startRequest(more: true) else { return }
        let authRevision = loadState.authRevision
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
        guard loadState.finishRequest(id) else { return }
        guard sort == requestedSort, roles == requestedRoles else { return }
        if let outcome {
            guard let page = outcome.applyLoadMore(to: &loadState) else { return }
            let previousCount = people.count
            peopleMembership.appendUnique(page.people, to: &people) { $0.id }
            pagination.advance(count: page.people.count, total: page.total, grew: people.count > previousCount)
            total = page.people.isEmpty ? people.count : page.total
        } else {
            pagination.cancelPage(
                unexpected: loadState.cancellationIsUnexpected(since: authRevision)
            )
        }
    }

    private func waitForActiveLoad() async {
        guard isLoading, !Task.isCancelled else { return }
        await loadWaiters.wait(
            whileActive: { [weak self] in self?.isLoading ?? false },
            onRegister: { [weak self] in self?.onLoadWaiterRegistered?() }
        )
    }

    private func notifyLoadFinished() {
        loadWaiters.notifyFinished()
    }
}
