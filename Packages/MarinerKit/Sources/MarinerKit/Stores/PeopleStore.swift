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
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var errorMessage: String?
    public private(set) var loadMoreError: String?
    public private(set) var authExpired = false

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
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
        people = []
        total = 0
        defer { isLoading = false }
        do {
            let page = try await client.people(offset: 0, limit: pageSize, sort: sort, role: role)
            people = page.people
            total = page.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setSort(_ option: PersonSortOption, client: MarinerClient) async {
        guard option != sort, !isLoading else { return }
        sort = option
        await load(client: client)
    }

    public func setRole(_ option: PersonRoleFilter, client: MarinerClient) async {
        guard option != role, !isLoading else { return }
        role = option
        await load(client: client)
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }
        do {
            let page = try await client.people(
                offset: people.count,
                limit: pageSize,
                sort: sort,
                role: role
            )
            var seen = Set(people.map(\.id))
            for person in page.people where !seen.contains(person.id) {
                people.append(person)
                seen.insert(person.id)
            }
            total = page.people.isEmpty ? people.count : page.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            loadMoreError = error.localizedDescription
        }
    }
}
