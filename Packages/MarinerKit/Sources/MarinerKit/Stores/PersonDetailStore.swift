import Foundation
import Observation

/// Owns the person record and the person's paginated credits listing. Credits
/// reuse `BrowseStore` so sorting, filters, paging and stale-response fencing
/// stay identical to every other browse surface.
@MainActor
@Observable
public final class PersonDetailStore {
    public private(set) var person: Person?
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private var activePersonId: String?
    private let creditPageSize: Int
    private var creditsStore: BrowseStore?
    private var identityGeneration: UInt64 = 0
    @ObservationIgnored private var loadWaiters = StoreLoadWaiters()
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }

    public init(creditPageSize: Int = 40) {
        self.creditPageSize = creditPageSize
    }

    public var credits: [LibraryEntry] { creditsStore?.items ?? [] }
    public var creditsTotal: Int { creditsStore?.total ?? 0 }
    public var creditsHasLoaded: Bool { creditsStore?.hasLoaded ?? false }
    public var creditsPageFooter: PageFooter { creditsStore?.pageFooter ?? .hidden }
    public var creditsHasMore: Bool { creditsStore?.hasMore ?? false }
    public var creditsIsLoading: Bool { creditsStore?.isLoading ?? false }
    public var creditsIsLoadingMore: Bool { creditsStore?.isLoadingMore ?? false }
    public var creditsErrorMessage: String? { creditsStore?.errorMessage }
    public var creditsLoadMoreError: String? { creditsStore?.loadMoreError }
    public var creditsAuthExpired: Bool { creditsStore?.authExpired ?? false }
    public var creditSort: BrowseSort { creditsStore?.sort ?? .titleAsc }
    public var creditFilter: BrowseFilter { creditsStore?.filter ?? BrowseFilter() }
    public var hasCreditFilters: Bool { !creditFilter.isEmpty }

    /// Loads the person record only when this store has no successful result
    /// for the same person. Overlapping entries for the same person share the
    /// active request; a changed person supersedes the in-flight request and
    /// fences its stale outcome. Failures retry on the next entry while
    /// authentication expiry does not. Explicit `load` remains a replacement
    /// reload.
    public func loadIfNeeded(personId: String, client: MarinerClient) async {
        guard !Task.isCancelled, !authExpired else { return }
        if activePersonId == personId, person != nil { return }
        let generation = identityGeneration
        while isLoading, activePersonId == personId {
            await waitForActiveLoad()
            guard !Task.isCancelled, !authExpired, generation == identityGeneration else { return }
            guard activePersonId == personId else { return }
            if person != nil { return }
            if errorMessage != nil, !isLoading { return }
        }
        guard !Task.isCancelled, !authExpired, generation == identityGeneration else { return }
        if activePersonId == personId, person != nil { return }
        await load(personId: personId, client: client)
    }

    /// Loads the person record and the first credits page independently,
    /// reusing whichever portion already succeeded for this person and
    /// retrying only the failed or cancelled portion. Auth expiry in either
    /// half blocks starting the other half; explicit reloads remain the way to
    /// recover an expired half.
    public func loadPageIfNeeded(personId: String, client: MarinerClient) async {
        guard !Task.isCancelled, !authExpired else { return }
        let credits = creditsStore(for: personId)
        guard !credits.authExpired else { return }
        async let personTask: Void = loadIfNeeded(personId: personId, client: client)
        async let creditsTask: Void = credits.loadIfNeeded(client: client)
        _ = await (personTask, creditsTask)
    }

    public func load(personId: String, client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        if activePersonId != personId {
            activePersonId = personId
            identityGeneration &+= 1
            person = nil
        }
        let outcome = await StoreOperation.cancellable { try await client.person(id: personId) }
        if loadState.finishRequest(id) {
            if activePersonId == personId,
               let value = outcome?.applyPrimary(to: &loadState) {
                person = value
            }
            notifyLoadFinished()
        }
    }

    /// Load both the person record and the first credits page concurrently as
    /// explicit replacements.
    public func loadPage(personId: String, client: MarinerClient) async {
        async let personTask: Void = load(personId: personId, client: client)
        async let creditsTask: Void = loadCredits(personId: personId, client: client)
        _ = await (personTask, creditsTask)
    }

    public func loadCredits(personId: String, client: MarinerClient) async {
        await creditsStore(for: personId).load(client: client)
    }

    public func loadMoreCredits(personId: String, client: MarinerClient) async {
        guard let store = existingCreditsStore(for: personId) else { return }
        await store.loadMore(client: client)
    }

    public func setCreditSort(
        _ sort: BrowseSort,
        personId: String,
        client: MarinerClient
    ) async {
        await creditsStore(for: personId).setSort(sort, client: client)
    }

    public func setCreditFilter(
        _ filter: BrowseFilter,
        personId: String,
        client: MarinerClient
    ) async {
        await creditsStore(for: personId).setFilter(filter, client: client)
    }

    /// The store for this person, replacing any previous person's listing so a
    /// late page from the old scope cannot mutate the new person's credits.
    private func creditsStore(for personId: String) -> BrowseStore {
        if let existing = existingCreditsStore(for: personId) {
            return existing
        }
        let created = BrowseStore(
            scope: .person(id: personId),
            sort: .titleAsc,
            pageSize: creditPageSize
        )
        creditsStore = created
        return created
    }

    private func existingCreditsStore(for personId: String) -> BrowseStore? {
        guard let creditsStore, creditsStore.scope == .person(id: personId) else { return nil }
        return creditsStore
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
