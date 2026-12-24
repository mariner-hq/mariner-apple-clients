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

    public func load(personId: String, client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        if activePersonId != personId {
            activePersonId = personId
            person = nil
        }
        let outcome = await StoreOperation.cancellable { try await client.person(id: personId) }
        if loadState.finishRequest(id), activePersonId == personId,
           let value = outcome?.applyPrimary(to: &loadState) {
            person = value
        }
    }

    /// Load both the person record and the first credits page concurrently.
    public func loadPage(personId: String, client: MarinerClient) async {
        async let personTask = load(personId: personId, client: client)
        async let creditsTask = loadCredits(personId: personId, client: client)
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
}
