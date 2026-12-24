import Foundation
import Testing
@testable import MarinerKit

private func searchMovie(_ id: String) -> String {
    #"{"kind":"movie","item":{"id":"\#(id)","library_id":"lib","title":"Film","favorited":false}}"#
}

private func searchTV(_ id: String) -> String {
    #"{"kind":"tv","show":{"id":"\#(id)","library_id":"lib","title":"Show"},"seasons":[]}"#
}

private func searchMusic(_ id: String) -> String {
    #"{"kind":"music","item":{"id":"\#(id)","library_id":"lib","title":"Track","favorited":false}}"#
}

private func searchPerson(_ id: String) -> String {
    #"{"id":"\#(id)","name":"Ada","credit_count":2}"#
}

private func searchPage(
    items: [String],
    people: [String] = [],
    suggestion: String? = nil,
    total: Int,
    offset: Int = 0,
    limit: Int = 20
) -> String {
    let suggestionJSON = suggestion.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(items.joined(separator: ","))],"people":[\#(people.joined(separator: ","))],"suggestion":\#(suggestionJSON),"total":\#(total),"offset":\#(offset),"limit":\#(limit)}"#
}

private func searchQueryItem(_ name: String, _ request: URLRequest?) -> String? {
    guard let url = request?.url,
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
        return nil
    }
    return items.first(where: { $0.name == name })?.value
}

@MainActor
private func searchPresentation(
    _ store: SearchStore,
    query: String,
    scope: SearchScope
) -> SearchPresentation {
    SearchPresentation(
        hasQuery: !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        scope: scope,
        isCurrent: store.matches(query: query, scope: scope),
        results: store.results,
        errorMessage: store.errorMessage,
        hasMore: store.hasMore
    )
}

@Suite("Search store")
@MainActor
struct SearchStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func decode(_ json: String) throws -> SearchResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SearchResponse.self, from: Data(json.utf8))
    }

    @Test("scopes send server-supported types and people stays unfiltered")
    func scopeRequests() async throws {
        let log = RequestLog()
        let empty = searchPage(items: [], total: 0)
        let stub = StubSession { request in
            log.append(request)
            return .init(json: empty)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "film", scope: .all, client: mariner)
        var request = try #require(log.requests.last)
        #expect(searchQueryItem("q", request) == "film")
        #expect(searchQueryItem("type", request) == nil)
        #expect(searchQueryItem("offset", request) == "0")
        #expect(searchQueryItem("limit", request) == "20")

        await store.search(query: "film", scope: .movie, client: mariner)
        request = try #require(log.requests.last)
        #expect(searchQueryItem("type", request) == "movie")

        await store.search(query: "film", scope: .tv, client: mariner)
        request = try #require(log.requests.last)
        #expect(searchQueryItem("type", request) == "tv")

        await store.search(query: "film", scope: .people, client: mariner)
        request = try #require(log.requests.last)
        #expect(searchQueryItem("type", request) == nil)
        #expect(searchQueryItem("q", request) == "film")
        #expect(!log.requests.contains { searchQueryItem("type", $0) == "people" })
        #expect(!log.requests.contains { searchQueryItem("type", $0) == "music" })
    }

    @Test("movie and tv paging keep raw offsets and dedupe appended pages")
    func serverPagingAndDedupe() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if searchQueryItem("offset", request) == "2" {
                return .init(json: searchPage(items: [searchMovie("m2"), searchMovie("m1")], total: 4, offset: 2))
            }
            return .init(json: searchPage(items: [searchMovie("m1"), searchMovie("m2")], total: 4, offset: 0))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "film", scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(store.hasMore)
        #expect(searchQueryItem("type", log.requests.last) == "movie")

        await store.loadMore(scope: .movie, client: mariner)
        let pageRequest = try #require(log.requests.last)
        #expect(searchQueryItem("offset", pageRequest) == "2")
        #expect(searchQueryItem("type", pageRequest) == "movie")
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)
        #expect(log.requests.count == 2)
    }

    @Test("music is filtered from results without stranding later pages")
    func musicFilteringPagination() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if searchQueryItem("offset", request) == "2" {
                return .init(json: searchPage(items: [searchMusic("mu2"), searchMovie("m2"), searchMovie("m1")], total: 5, offset: 2))
            }
            return .init(json: searchPage(items: [searchMusic("mu1"), searchMovie("m1")], total: 5, offset: 0))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "film", scope: .all, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.hasMore)
        #expect(searchPresentation(store, query: "film", scope: .all) == .results(try #require(store.results)))

        await store.loadMore(scope: .all, client: mariner)
        let pageRequest = try #require(log.requests.last)
        #expect(searchQueryItem("offset", pageRequest) == "2")
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)
        #expect(store.results?.total == 5)
    }

    @Test("a hidden music page stays paginatable instead of claiming no results")
    func filteredEmptyYetContent() async throws {
        let log = RequestLog()
        let held = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            if searchQueryItem("offset", request) == "1" {
                return .init(json: searchPage(items: [searchMovie("m2")], total: 2, offset: 1))
            }
            return held.hold(.init(json: searchPage(items: [searchMusic("mu1")], total: 2, offset: 0)))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        let first = Task { await store.search(query: "film", scope: .all, client: mariner) }
        await held.waitForRequest()
        held.release()
        await first.value

        #expect(store.results?.items.isEmpty == true)
        #expect(store.hasMore)
        let state = searchPresentation(store, query: "film", scope: .all)
        guard case let .filteredEmptyYet(response) = state else {
            Issue.record("Expected filtered empty yet state, got \(state)")
            return
        }
        #expect(response.total == 2)
        #expect(state.isStandaloneState)
        #expect(state.resultCount(in: .all) == 0)

        await store.loadMore(scope: .all, client: mariner)
        let second = try #require(log.requests.last)
        #expect(searchQueryItem("offset", second) == "1")
        #expect(store.results?.items.map(\.id) == ["m2"])
        #expect(!store.hasMore)
        #expect(searchPresentation(store, query: "film", scope: .all) == .results(try #require(store.results)))
    }

    @Test("Filtered pages rearm once per batch, coalesce visibility events and bound invisible work")
    func filteredPageBoundaries() async {
        let held = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let offset = Int(searchQueryItem("offset", request) ?? "") ?? 0
            let item = offset == 3 ? searchMovie("film") : searchMusic("track\(offset)")
            let json = searchPage(items: [item], total: 4, offset: offset)
            if offset == 1 { return held.hold(.init(json: json)) }
            return .init(json: json)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()
        await store.search(query: "film", scope: .all, client: mariner)
        guard case let .automatic(boundary, false) = store.pageFooter else {
            Issue.record("A filtered first page must still trigger pagination")
            return
        }
        let append = Task { await store.loadMore(scope: .all, client: mariner) }
        await held.waitForRequest()
        #expect(store.pageFooter == .automatic(boundary, isLoading: true))
        await store.loadMore(scope: .all, client: mariner)
        held.release()
        await append.value
        guard case let .automatic(next, false) = store.pageFooter else {
            Issue.record("A short page did not rearm")
            return
        }
        #expect(next != boundary)
        await store.loadMore(scope: .all, client: mariner)
        #expect(store.pageFooter == .stalled)
        await store.loadMore(scope: .all, client: mariner)
        #expect(store.results?.items.map(\.id) == ["film"])
        #expect(store.pageFooter == .hidden)
        #expect(log.requests.compactMap { searchQueryItem("offset", $0) } == ["0", "1", "2", "3"])
    }

    @Test("final hidden-only page and music-only results stay honest")
    func hiddenOnlyFinalPage() async throws {
        let stub = StubSession { _ in
            .init(json: searchPage(items: [searchMusic("mu1")], total: 1))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()
        await store.search(query: "track", scope: .all, client: mariner)
        #expect(store.results?.items.isEmpty == true)
        #expect(!store.hasMore)
        let state = searchPresentation(store, query: "track", scope: .all)
        #expect(state == .empty(try #require(store.results)))
        #expect(state.resultCount(in: .all) == 0)
    }

    @Test("discovery hides music everywhere and other kinds per scope")
    func discoveryInclusion() throws {
        let response = try decode(searchPage(items: [searchMovie("m1"), searchTV("s1"), searchMusic("mu1")], total: 3))
        let entries = response.items
        #expect(SearchScope.all.includes(entries[0]))
        #expect(SearchScope.all.includes(entries[1]))
        #expect(!SearchScope.all.includes(entries[2]))
        #expect(SearchScope.movie.includes(entries[0]))
        #expect(!SearchScope.movie.includes(entries[1]))
        #expect(!SearchScope.movie.includes(entries[2]))
        #expect(!SearchScope.tv.includes(entries[0]))
        #expect(SearchScope.tv.includes(entries[1]))
        #expect(!SearchScope.tv.includes(entries[2]))
        #expect(entries.allSatisfy { !SearchScope.people.includes($0) })
    }

    @Test("people scope asks unfiltered search, shows people and never paginates")
    func peopleScope() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: searchPage(items: [searchMovie("m1"), searchMusic("mu1")], people: [searchPerson("p1")], total: 40))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "ada", scope: .people, client: mariner)
        let request = try #require(log.requests.last)
        #expect(searchQueryItem("type", request) == nil)
        #expect(searchQueryItem("q", request) == "ada")
        #expect(store.results?.people.map(\.id) == ["p1"])
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(!store.hasMore)
        let state = searchPresentation(store, query: "ada", scope: .people)
        #expect(state == .results(try #require(store.results)))
        #expect(state.resultCount(in: .people) == 1)
        #expect(!state.isStandaloneState)
        #expect(store.matches(query: "ada", scope: .people))
        #expect(!store.matches(query: "ada", scope: .all))
        #expect(!store.isSettled(query: "ada", scope: .all))

        await store.loadMore(scope: .people, client: mariner)
        #expect(log.requests.count == 1)
    }

    @Test("localized search copy covers tabs, counts and empty states")
    func localizedSearchCopy() {
        let label = "Tab"
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.search.movies.isEmpty)
            #expect(!strings.search.tvShows.isEmpty)
            #expect(!strings.searchResultCount(1).isEmpty)
            #expect(strings.searchResultCount(2).contains("2"))
            #expect(strings.searchTabEmptyTitle(label).contains(label))
            #expect(!strings.search.tabEmptyBody.isEmpty)
            #expect(strings.searchTabEmptyYetTitle(label).contains(label))
            #expect(!strings.search.tabEmptyYetBody.isEmpty)
            #expect(!strings.search.noMediaFoundTitle.isEmpty)
            #expect(!strings.searchPeopleMatched(1).isEmpty)
            #expect(strings.searchPeopleMatched(2).contains("2"))
            #expect(!strings.search.viewPeople.isEmpty)
            #expect(!strings.search.showAllResults.isEmpty)
        }
    }

    @Test("people scope with media only offers the all-results tab action")
    func peopleTabEmpty() async throws {
        let stub = StubSession { _ in
            .init(json: searchPage(items: [searchMovie("m1")], people: [], total: 1))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()
        await store.search(query: "film", scope: .people, client: mariner)
        let state = searchPresentation(store, query: "film", scope: .people)
        #expect(state == .tabEmpty(try #require(store.results), scope: .people))
        #expect(state.isStandaloneState)
        #expect(state.resultCount(in: .people) == 0)

        let emptyStub = StubSession { _ in
            .init(json: searchPage(items: [], people: [], total: 0))
        }
        defer { emptyStub.invalidate() }
        let emptyStore = SearchStore()
        await emptyStore.search(query: "film", scope: .people, client: client(emptyStub))
        #expect(searchPresentation(emptyStore, query: "film", scope: .people) == .empty(try #require(emptyStore.results)))
    }

    @Test("presentation maps people-only, tab-empty, filtered and error states")
    func presentationStates() throws {
        let empty = try decode(#"{"items":[],"people":[],"suggestion":null,"total":0,"offset":0,"limit":20}"#)
        let people = try decode(#"{"items":[],"people":[\#(searchPerson("p1"))],"suggestion":null,"total":1,"offset":0,"limit":20}"#)
        let movieResults = try decode(#"{"items":[\#(searchMovie("m1"))],"people":[],"suggestion":null,"total":1,"offset":0,"limit":20}"#)
        let suggestion = try decode(#"{"items":[],"people":[],"suggestion":"blue light","total":0,"offset":0,"limit":20}"#)

        let discovery = SearchPresentation(hasQuery: false, scope: .all, isCurrent: false, results: nil, errorMessage: nil, hasMore: false)
        #expect(discovery == .discovery)
        #expect(!discovery.isStandaloneState)
        #expect(discovery.resultCount(in: .all) == nil)

        let loading = SearchPresentation(hasQuery: true, scope: .all, isCurrent: false, results: movieResults, errorMessage: "stale", hasMore: false)
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)
        #expect(loading.resultCount(in: .all) == nil)

        let failed = SearchPresentation(hasQuery: true, scope: .all, isCurrent: true, results: nil, errorMessage: "Offline", hasMore: false)
        #expect(failed == .failed("Offline"))
        #expect(failed.resultCount(in: .all) == nil)

        let peopleOnly = SearchPresentation(hasQuery: true, scope: .all, isCurrent: true, results: people, errorMessage: nil, hasMore: false)
        #expect(peopleOnly == .peopleOnly(people))
        #expect(peopleOnly.isStandaloneState)
        #expect(peopleOnly.resultCount(in: .all) == 0)

        let peopleWithMore = SearchPresentation(hasQuery: true, scope: .all, isCurrent: true, results: people, errorMessage: nil, hasMore: true)
        #expect(peopleWithMore == .filteredEmptyYet(people))

        let movieEmpty = SearchPresentation(hasQuery: true, scope: .movie, isCurrent: true, results: empty, errorMessage: nil, hasMore: false)
        #expect(movieEmpty == .tabEmpty(empty, scope: .movie))
        #expect(movieEmpty.isStandaloneState)
        #expect(movieEmpty.resultCount(in: .movie) == 0)

        let moviePeopleOnly = SearchPresentation(hasQuery: true, scope: .movie, isCurrent: true, results: people, errorMessage: nil, hasMore: false)
        #expect(moviePeopleOnly == .tabEmpty(people, scope: .movie))

        let allEmpty = SearchPresentation(hasQuery: true, scope: .all, isCurrent: true, results: empty, errorMessage: nil, hasMore: false)
        #expect(allEmpty == .empty(empty))

        let allEmptyMore = SearchPresentation(hasQuery: true, scope: .all, isCurrent: true, results: empty, errorMessage: nil, hasMore: true)
        #expect(allEmptyMore == .filteredEmptyYet(empty))

        let suggestionEmpty = SearchPresentation(hasQuery: true, scope: .all, isCurrent: true, results: suggestion, errorMessage: nil, hasMore: false)
        #expect(suggestionEmpty == .empty(suggestion))
        #expect(suggestionEmpty.settledResults?.suggestion == "blue light")

        let results = SearchPresentation(hasQuery: true, scope: .movie, isCurrent: true, results: movieResults, errorMessage: "Refresh failed", hasMore: false)
        #expect(results == .results(movieResults))
        #expect(!results.isStandaloneState)
        #expect(results.resultCount(in: .movie) == 1)

        let peopleResults = try decode(#"{"items":[\#(searchMovie("m1"))],"people":[\#(searchPerson("p1")),\#(searchPerson("p2"))],"suggestion":null,"total":1,"offset":0,"limit":20}"#)
        let peopleTab = SearchPresentation(hasQuery: true, scope: .people, isCurrent: true, results: peopleResults, errorMessage: nil, hasMore: false)
        #expect(peopleTab.resultCount(in: .people) == 2)
    }

    @Test("suggestion survives pages and a failed page keeps retryable data")
    func suggestionAndPaginationErrors() async throws {
        let stub = StubSession { request in
            if searchQueryItem("offset", request) == "1" {
                return .init(status: 503, json: #"{"code":"unavailable","message":"page down"}"#)
            }
            return .init(json: searchPage(items: [searchMovie("m1")], suggestion: "blue light", total: 2, offset: 0))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "blu light", scope: .all, client: mariner)
        #expect(store.results?.suggestion == "blue light")
        #expect(store.hasMore)

        await store.loadMore(scope: .all, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.results?.suggestion == "blue light")
        #expect(store.loadMoreError == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.errorMessage == nil)
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(json: searchPage(items: [searchMovie("m2")], total: 2, offset: 1))
        }
        await store.loadMore(scope: .all, client: mariner)
        let retry = try #require(store.results)
        #expect(retry.items.map(\.id) == ["m1", "m2"])
        #expect(retry.suggestion == "blue light")
        #expect(store.loadMoreError == nil)
    }

    @Test("stale out-of-order search responses cannot publish", arguments: [200, 401, 422])
    func staleSearchResponses(status: Int) async throws {
        let store = SearchStore()
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: status, json: searchPage(items: [searchMovie("old")], total: 1))) }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let stale = Task { await store.search(query: "old", scope: .movie, client: mariner) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: searchPage(items: [searchTV("new")], total: 1)) }
        await store.search(query: "old", scope: .tv, client: mariner)
        #expect(store.results?.items.map(\.id) == ["new"])
        #expect(store.matches(query: "old", scope: .tv))
        #expect(!store.matches(query: "old", scope: .movie))
        old.release()
        await stale.value
        #expect(store.results?.items.map(\.id) == ["new"])
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.isLoadingMore)
        let state = searchPresentation(store, query: "old", scope: .tv)
        #expect(state == .results(try #require(store.results)))
    }

    @Test("a stale loadMore cannot append after a scope change", arguments: [200, 401, 422])
    func staleLoadMoreAcrossScope(status: Int) async {
        let store = SearchStore()
        let stub = StubSession { _ in
            .init(json: searchPage(items: [searchMovie("m1")], total: 2))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        await store.search(query: "film", scope: .all, client: mariner)
        #expect(store.hasMore)

        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: searchPage(items: [searchMovie("stale")], total: 2, offset: 1))) }
        let stale = Task { await store.loadMore(scope: .all, client: mariner) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: searchPage(items: [], people: [searchPerson("p1")], total: 40)) }
        await store.search(query: "film", scope: .people, client: mariner)
        old.release()
        await stale.value

        #expect(store.results?.items.isEmpty == true)
        #expect(store.results?.people.map(\.id) == ["p1"])
        #expect(!store.hasMore)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(!store.isLoading && !store.isLoadingMore)
    }

    @Test("cancelled searches release loading and stay retryable")
    func cancelledSearch() async {
        let store = SearchStore()
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: searchPage(items: [searchMovie("m1")], total: 1))) }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let task = Task { await store.search(query: "film", scope: .movie, client: mariner) }
        await barrier.waitForRequest()
        task.cancel()
        barrier.release()
        await task.value

        #expect(store.results == nil)
        #expect(!store.isLoading && !store.isLoadingMore)
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isSettled(query: "film", scope: .movie))

        stub.setHandler { _ in .init(json: searchPage(items: [searchMovie("m1")], total: 1)) }
        await store.search(query: "film", scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.isSettled(query: "film", scope: .movie))
    }

    @Test("cancelled refresh and loadMore preserve settled rows")
    func cancelledRefreshAndPage() async {
        let store = SearchStore()
        let stub = StubSession { _ in .init(json: searchPage(items: [searchMovie("m1")], total: 2)) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        await store.search(query: "film", scope: .all, client: mariner)
        #expect(store.isSettled(query: "film", scope: .all))

        let refresh = ResponseBarrier()
        stub.setHandler { _ in refresh.hold(.init(json: searchPage(items: [searchMovie("m2")], total: 2))) }
        let refreshTask = Task { await store.search(query: "film", scope: .all, client: mariner) }
        await refresh.waitForRequest()
        #expect(store.results?.items.map(\.id) == ["m1"])
        refreshTask.cancel()
        refresh.release()
        await refreshTask.value
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(!store.isLoading && store.hasMore)

        let page = ResponseBarrier()
        stub.setHandler { _ in page.hold(.init(json: searchPage(items: [searchMovie("m2")], total: 2, offset: 1))) }
        let pageTask = Task { await store.loadMore(scope: .all, client: mariner) }
        await page.waitForRequest()
        pageTask.cancel()
        page.release()
        await pageTask.value
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.loadMoreError == nil && !store.isLoadingMore && store.hasMore)

        stub.setHandler { _ in .init(json: searchPage(items: [searchMovie("m2")], total: 2, offset: 1)) }
        await store.loadMore(scope: .all, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)
    }

    @Test("settled state is scoped so returning from detail needs no refresh")
    func isSettledStates() async {
        let store = SearchStore()
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: searchPage(items: [searchMovie("m1")], total: 1))) }
        defer { stub.invalidate() }
        let mariner = client(stub)

        #expect(!store.isSettled(query: "film", scope: .movie))
        let task = Task { await store.search(query: "film", scope: .movie, client: mariner) }
        await barrier.waitForRequest()
        #expect(!store.isSettled(query: "film", scope: .movie))
        barrier.release()
        await task.value
        #expect(store.isSettled(query: "film", scope: .movie))
        #expect(!store.isSettled(query: "other", scope: .movie))
        #expect(!store.isSettled(query: "film", scope: .tv))
        #expect(!store.isSettled(query: "film", scope: .all))
    }

    @Test("scope changes reset pagination and fence previous scope pages")
    func scopeChangeResetsPagination() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if searchQueryItem("type", request) == "tv" {
                return .init(json: searchPage(items: [searchTV("s1")], total: 1))
            }
            if searchQueryItem("offset", request) == "1" {
                return .init(json: searchPage(items: [searchMovie("m2")], total: 2, offset: 1))
            }
            return .init(json: searchPage(items: [searchMovie("m1")], total: 2))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "show", scope: .movie, client: mariner)
        #expect(store.hasMore)
        await store.loadMore(scope: .movie, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(!store.hasMore)

        await store.search(query: "show", scope: .tv, client: mariner)
        let tvRequest = try #require(log.requests.last)
        #expect(searchQueryItem("type", tvRequest) == "tv")
        #expect(searchQueryItem("offset", tvRequest) == "0")
        #expect(store.results?.items.map(\.id) == ["s1"])
        #expect(!store.hasMore)
        #expect(store.matches(query: "show", scope: .tv))
        #expect(!store.matches(query: "show", scope: .movie))

        let count = log.requests.count
        await store.loadMore(scope: .movie, client: mariner)
        #expect(log.requests.count == count)
        #expect(store.results?.items.map(\.id) == ["s1"])
    }

    @Test("current 401 stops reentry, search and loadMore until clear recovers")
    func authExpiredStopsRepeatedSearch() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "film", scope: .all, client: mariner)
        #expect(log.requests.count == 1)
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(store.isSettled(query: "film", scope: .all))
        #expect(!store.isSettled(query: "film", scope: .movie))

        await store.search(query: "film", scope: .all, client: mariner)
        #expect(log.requests.count == 1)
        await store.search(query: "other", scope: .all, client: mariner)
        #expect(log.requests.count == 1)
        await store.loadMore(scope: .all, client: mariner)
        #expect(log.requests.count == 1)

        store.clear()
        stub.setHandler { request in
            log.append(request)
            return .init(json: searchPage(items: [searchMovie("m1")], total: 1))
        }
        await store.search(query: "film", scope: .all, client: mariner)
        #expect(log.requests.count == 2)
        #expect(!store.authExpired && store.errorMessage == nil)
        #expect(store.results?.items.map(\.id) == ["m1"])
    }

    @Test("current page 401 stops repeated paging and search until clear recovers")
    func authExpiredAfterPageStopsLoadMore() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if searchQueryItem("offset", request) == "1" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(json: searchPage(items: [searchMovie("m1")], total: 2))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()

        await store.search(query: "film", scope: .all, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"] && store.hasMore)
        await store.loadMore(scope: .all, client: mariner)
        #expect(log.requests.count == 2)
        #expect(store.authExpired && store.results?.items.map(\.id) == ["m1"])
        #expect(store.pageFooter == .hidden)

        await store.loadMore(scope: .all, client: mariner)
        #expect(log.requests.count == 2)
        await store.search(query: "film", scope: .all, client: mariner)
        #expect(log.requests.count == 2)
        await store.loadMore(type: nil, client: mariner)
        #expect(log.requests.count == 2)

        store.clear()
        stub.setHandler { request in
            log.append(request)
            return .init(json: searchPage(items: [searchMovie("m1")], total: 1))
        }
        await store.search(query: "film", scope: .all, client: mariner)
        #expect(log.requests.count == 3)
        #expect(!store.authExpired && store.results?.items.map(\.id) == ["m1"])
    }
}
