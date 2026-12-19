import Foundation
import Testing
@testable import MarinerKit

private let discoveryBaseURL = URL(string: "http://mariner.test:7797")!

private func discoveryQuery(_ request: URLRequest, _ name: String) -> String? {
    guard let url = request.url,
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
        return nil
    }
    return items.first(where: { $0.name == name })?.value
}

private func discoveryClient(_ stub: StubSession) -> MarinerClient {
    MarinerClient(baseURL: discoveryBaseURL, token: "token", session: stub.session)
}

private func discoveryPeoplePage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 40
) -> String {
    let people = ids.map { id in
        #"{"id":"\#(id)","name":"Person \#(id)","credit_count":2}"#
    }.joined(separator: ",")
    return #"{"people":[\#(people)],"total":\#(total),"offset":\#(offset),"limit":\#(limit)}"#
}

private func discoveryEntry(_ id: String, title: String = "Film") -> String {
    #"{"kind":"movie","item":{"id":"\#(id)","library_id":"lib","title":"\#(title)","favorited":false}}"#
}

private func discoveryBrowsePage(
    _ ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 2,
    nextCursor: String? = nil
) -> String {
    let items = ids.map { discoveryEntry($0) }.joined(separator: ",")
    let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":\#(cursor)}"#
}

private func discoveryBody(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]) ?? [:]
}

@MainActor
@Suite("Discovery parity")
struct DiscoveryParityTests {
    @Test("genres decode representative art and directory roles serialize in stable order")
    func models() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let genres = try decoder.decode(
            [Genre].self,
            from: Data(#"[{"id":"g1","name":"Drama","item_count":4,"image_url":"/api/v1/items/i1/images/poster","created_at":1,"updated_at":2},{"id":"g2","name":"Comedy","item_count":1,"image_url":null,"created_at":1,"updated_at":2}]"#.utf8)
        )
        #expect(genres.first?.imageUrl == "/api/v1/items/i1/images/poster")
        #expect(genres.last?.imageUrl == nil)

        #expect(PersonRole.serverValue(for: []) == nil)
        #expect(PersonRole.serverValue(for: [.writer, .actor]) == "actor,writer")
        #expect(PersonRole.serverValue(for: [.director, .actor]) == "actor,director")
        #expect(PersonSortOption.credits.serverDirection == "desc")
        #expect(PersonSortOption.name.serverDirection == "asc")
        #expect(PersonSortOption.recent.serverDirection == nil)
        #expect(PersonRoleFilter.all.role == nil)
        #expect(PersonRoleFilter(role: .director).rawValue == "director")
    }

    @Test("credit roles prefer a cast character, fall back to crew job, and omit shows")
    func creditRoles() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let bothJSON = #"{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"Film","favorited":false,"cast":[{"id":"c1","person_id":"p1","name":"Ada","character_name":"Neo"}],"crew":[{"id":"cr1","person_id":"p1","name":"Ada","job":"Producer"}]}}"#
        let both = try decoder.decode(LibraryEntry.self, from: Data(bothJSON.utf8))
        #expect(both.creditRole(forPersonId: "p1") == "Neo")

        let crewFallbackJSON = #"{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Film","favorited":false,"cast":[{"id":"c2","person_id":"p1","name":"Ada","character_name":"   "}],"crew":[{"id":"cr2","person_id":"p1","name":"Ada","job":"Director"}]}}"#
        let crewFallback = try decoder.decode(LibraryEntry.self, from: Data(crewFallbackJSON.utf8))
        #expect(crewFallback.creditRole(forPersonId: " p1 ") == "Director")

        let crewOnlyJSON = #"{"kind":"movie","item":{"id":"m3","library_id":"lib","title":"Film","favorited":false,"crew":[{"id":"cr3","person_id":"p2","name":"Grace","job":"Writer"}]}}"#
        let crewOnly = try decoder.decode(LibraryEntry.self, from: Data(crewOnlyJSON.utf8))
        #expect(crewOnly.creditRole(forPersonId: "p2") == "Writer")
        #expect(crewOnly.creditRole(forPersonId: "p1") == nil)
        #expect(crewOnly.creditRole(forPersonId: "   ") == nil)

        let showJSON = #"{"kind":"tv","show":{"id":"s1","library_id":"lib","title":"Show"},"seasons":[]}"#
        let show = try decoder.decode(LibraryEntry.self, from: Data(showJSON.utf8))
        #expect(show.creditRole(forPersonId: "p1") == nil)
    }

    @Test("people client sends sort direction and comma-separated roles within server rules")
    func peopleClientQueries() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: discoveryPeoplePage(["p1"], total: 1))
        }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)

        _ = try await client.people(offset: 0, limit: 40, sort: .name, role: .actor)
        var request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "sort") == "name")
        #expect(discoveryQuery(request, "direction") == "asc")
        #expect(discoveryQuery(request, "role") == "actor")

        _ = try await client.people(
            offset: 0,
            limit: 24,
            sort: .credits,
            roles: [.actor, .director]
        )
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "sort") == "credits")
        #expect(discoveryQuery(request, "direction") == "desc")
        #expect(discoveryQuery(request, "role") == "actor,director")
        #expect(discoveryQuery(request, "limit") == "24")

        _ = try await client.people(offset: 0, limit: 24, sort: .recent, roles: [])
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "sort") == "recent")
        #expect(discoveryQuery(request, "direction") == nil)
        #expect(discoveryQuery(request, "role") == nil)
    }

    @Test("GenresStore exposes representative art and fences an older refresh")
    func genresStoreStaleRefresh() async {
        let old = ResponseBarrier()
        let stub = StubSession { _ in
            old.hold(.init(json: #"[{"id":"g1","name":"Old","item_count":1,"image_url":null}]"#))
        }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)
        let store = GenresStore()

        let stale = Task { await store.load(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            .init(json: #"[{"id":"g2","name":"New","item_count":3,"image_url":"/api/v1/items/m1/images/poster"}]"#)
        }
        await store.load(client: client)
        old.release()
        await stale.value

        #expect(store.genres.map(\.id) == ["g2"])
        #expect(store.genres.first?.imageUrl == "/api/v1/items/m1/images/poster")
        #expect(store.hasLoaded && !store.isLoading && store.errorMessage == nil)
    }

    @Test("PeopleStore sends multi-role filters, dedupes pages and resets on role changes")
    func peopleStorePagingAndRoles() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let offset = discoveryQuery(request, "offset")
            if offset == "2" {
                return .init(json: discoveryPeoplePage(["p2", "p3"], total: 3, offset: 2, limit: 2))
            }
            if discoveryQuery(request, "role") == "actor" {
                return .init(json: discoveryPeoplePage(["pa"], total: 1))
            }
            return .init(json: discoveryPeoplePage(["p1", "p2"], total: 3, offset: 0, limit: 2))
        }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)
        let store = PeopleStore(pageSize: 2)

        await store.load(client: client)
        var request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "sort") == "credits")
        #expect(discoveryQuery(request, "direction") == "desc")
        #expect(discoveryQuery(request, "role") == nil)
        #expect(store.people.map(\.id) == ["p1", "p2"])
        #expect(store.total == 3 && store.hasMore && store.hasLoaded)

        await store.loadMore(client: client)
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "offset") == "2")
        #expect(store.people.map(\.id) == ["p1", "p2", "p3"])
        #expect(!store.hasMore)

        await store.toggleRole(.actor, client: client)
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "offset") == "0")
        #expect(discoveryQuery(request, "role") == "actor")
        #expect(store.roles == [.actor])
        #expect(store.people.map(\.id) == ["pa"])
        #expect(store.selectedRoles == [.actor])

        await store.toggleRole(.director, client: client)
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "role") == "actor,director")
        #expect(store.roles == [.actor, .director])
        #expect(store.isFiltered)

        await store.toggleRole(.actor, client: client)
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "role") == "director")
        #expect(store.roles == [.director])

        await store.setRoles([], client: client)
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "role") == nil)
        #expect(!store.isFiltered && store.roles.isEmpty)

        await store.setRole(.writer, client: client)
        request = try #require(log.requests.last)
        #expect(discoveryQuery(request, "role") == "writer")
        #expect(store.role == .writer)
    }

    @Test("PeopleStore dedupes overlapping first-page rows")
    func peopleStoreFirstPageDedupe() async {
        let stub = StubSession { _ in
            .init(json: discoveryPeoplePage(["p1", "p1", "p2"], total: 3, limit: 3))
        }
        defer { stub.invalidate() }
        let store = PeopleStore(pageSize: 3)
        await store.load(client: discoveryClient(stub))
        #expect(store.people.map(\.id) == ["p1", "p2"])
        #expect(store.total == 3)
        #expect(!store.hasMore)
    }

    @Test("PeopleStore fences stale sort/role and pagination responses", arguments: [200, 401, 422])
    func peopleStoreStaleResponses(status: Int) async {
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: status)) }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)
        let store = PeopleStore()

        let staleSort = Task { await store.setSort(.name, client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: discoveryPeoplePage(["new"], total: 1)) }
        await store.setRoles([.actor, .writer], client: client)
        old.release()
        await staleSort.value

        #expect(store.people.map(\.id) == ["new"])
        #expect(store.sort == .name && store.roles == [.actor, .writer])
        #expect(!store.authExpired && store.errorMessage == nil && !store.isLoading)

        let oldPage = ResponseBarrier()
        stub.setHandler { _ in .init(json: discoveryPeoplePage(["p1", "p2"], total: 3, limit: 2)) }
        await store.load(client: client)
        #expect(store.hasMore)
        stub.setHandler { _ in oldPage.hold(.init(status: status, json: discoveryPeoplePage(["stale"], total: 3, offset: 2, limit: 2))) }
        let stalePage = Task { await store.loadMore(client: client) }
        await oldPage.waitForRequest()
        stub.setHandler { _ in .init(json: discoveryPeoplePage(["p3"], total: 1)) }
        await store.toggleRole(.director, client: client)
        oldPage.release()
        await stalePage.value

        #expect(store.people.map(\.id) == ["p3"])
        #expect(store.roles == [.actor, .director, .writer])
        #expect(!store.authExpired && store.loadMoreError == nil && !store.isLoadingMore)
    }

    @Test("genre detail browse scope encodes paging, sorting and filters")
    func genreDetailBrowseContract() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = discoveryBody(request)
            let offset = body["offset"] as? Int
            if offset == 2 {
                return .init(json: discoveryBrowsePage(["m2", "m3"], total: 3, offset: 2, limit: 2))
            }
            if body["filter"] != nil {
                return .init(json: discoveryBrowsePage(["filtered"], total: 1))
            }
            if body["sorts"] as? [String] == ["rating_desc"] {
                return .init(json: discoveryBrowsePage(["sorted"], total: 1))
            }
            return .init(json: discoveryBrowsePage(["m1", "m2"], total: 3, offset: 0, limit: 2))
        }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)
        let store = BrowseStore(scope: .genre(id: "g1"), sort: .titleAsc, pageSize: 2)

        await store.load(client: client)
        var request = try #require(log.requests.last)
        var body = discoveryBody(request)
        let scope = try #require(body["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "genre")
        #expect(scope["id"] as? String == "g1")
        #expect(body["sorts"] as? [String] == ["title_asc"])
        #expect(body["filter"] == nil)
        #expect(body["limit"] as? Int == 2)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.hasMore)

        await store.loadMore(client: client)
        request = try #require(log.requests.last)
        body = discoveryBody(request)
        #expect(body["offset"] as? Int == 2)
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(!store.hasMore)

        await store.setSort(.ratingDesc, client: client)
        request = try #require(log.requests.last)
        body = discoveryBody(request)
        #expect(body["sorts"] as? [String] == ["rating_desc"])
        #expect(store.sort == .ratingDesc)
        #expect(store.items.map(\.id) == ["sorted"])

        await store.setFilter(BrowseFilter(kind: "movie", minimumYear: 2000), client: client)
        request = try #require(log.requests.last)
        body = discoveryBody(request)
        let filter = try #require(body["filter"] as? [String: Any])
        #expect(filter["kind"] as? String == "group")
        #expect(filter["conjunction"] as? String == "and")
        let children = try #require(filter["children"] as? [[String: Any]])
        #expect(children.contains { $0["field"] as? String == "kind" && $0["operator"] as? String == "eq" })
        #expect(children.contains { $0["field"] as? String == "year" && $0["operator"] as? String == "gte" })
        #expect(store.items.map(\.id) == ["filtered"])
        #expect(store.filter == BrowseFilter(kind: "movie", minimumYear: 2000))
    }

    @Test("person detail loads credits with sort, filters, paging and filtered-empty state")
    func personCreditsLoadSortFilterPage() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(json: #"{"id":"p1","name":"Ada","credit_count":3}"#)
            }
            let body = discoveryBody(request)
            let offset = body["offset"] as? Int
            if body["filter"] != nil {
                return .init(json: discoveryBrowsePage([], total: 0))
            }
            if body["sorts"] as? [String] == ["rating_desc"] {
                return .init(json: discoveryBrowsePage(["sorted"], total: 1))
            }
            if offset == 2 {
                return .init(json: discoveryBrowsePage(["m2", "m3"], total: 3, offset: 2, limit: 2))
            }
            return .init(json: discoveryBrowsePage(["m1", "m2"], total: 3, offset: 0, limit: 2))
        }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)
        let store = PersonDetailStore(creditPageSize: 2)

        await store.loadPage(personId: "p1", client: client)
        #expect(store.person?.name == "Ada")
        #expect(store.creditsHasLoaded)
        #expect(store.credits.map(\.id) == ["m1", "m2"])
        #expect(store.creditsTotal == 3 && store.creditsHasMore)
        #expect(store.creditSort == .titleAsc)
        #expect(!store.hasCreditFilters)
        let initialBrowse = try #require(log.requests.last(where: { $0.url?.path == "/api/v1/browse" }))
        let initialBody = discoveryBody(initialBrowse)
        let scope = try #require(initialBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "person")
        #expect(scope["id"] as? String == "p1")
        #expect(initialBody["limit"] as? Int == 2)

        await store.loadMoreCredits(personId: "p1", client: client)
        #expect(store.credits.map(\.id) == ["m1", "m2", "m3"])
        #expect(!store.creditsHasMore)

        await store.setCreditSort(.ratingDesc, personId: "p1", client: client)
        var request = try #require(log.requests.last)
        #expect(discoveryBody(request)["sorts"] as? [String] == ["rating_desc"])
        #expect(store.creditSort == .ratingDesc)
        #expect(store.credits.map(\.id) == ["sorted"])

        await store.setCreditFilter(BrowseFilter(minimumYear: 2000), personId: "p1", client: client)
        request = try #require(log.requests.last)
        let filter = try #require(discoveryBody(request)["filter"] as? [String: Any])
        #expect(filter["field"] as? String == "year")
        #expect(store.hasCreditFilters)
        #expect(store.creditFilter.minimumYear == 2000)
        #expect(store.credits.isEmpty && store.creditsHasLoaded)
        #expect(store.creditsErrorMessage == nil && store.creditsLoadMoreError == nil)

        await store.setCreditFilter(BrowseFilter(), personId: "p1", client: client)
        #expect(!store.hasCreditFilters)
        #expect(store.credits.map(\.id) == ["sorted"])
    }

    @Test("person credits drop stale person scopes and stale paged responses", arguments: [200, 401, 422])
    func personCreditsStaleResponses(status: Int) async {
        let oldPerson = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(json: #"{"id":"p1","name":"Ada","credit_count":1}"#)
            }
            return oldPerson.hold(.init(json: discoveryBrowsePage(["old"], total: 1)))
        }
        defer { stub.invalidate() }
        let client = discoveryClient(stub)
        let store = PersonDetailStore()

        let stalePerson = Task { await store.loadCredits(personId: "p1", client: client) }
        await oldPerson.waitForRequest()
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p2" {
                return .init(json: #"{"id":"p2","name":"Grace","credit_count":1}"#)
            }
            return .init(json: discoveryBrowsePage(["new"], total: 1))
        }
        await store.loadPage(personId: "p2", client: client)
        oldPerson.release()
        await stalePerson.value
        #expect(store.person?.name == "Grace")
        #expect(store.credits.map(\.id) == ["new"])
        #expect(store.creditsTotal == 1 && !store.creditsHasMore)

        let oldPage = ResponseBarrier()
        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p2" {
                return .init(json: #"{"id":"p2","name":"Grace","credit_count":2}"#)
            }
            if discoveryBody(request)["filter"] != nil {
                return .init(json: discoveryBrowsePage(["filtered"], total: 1))
            }
            return .init(json: discoveryBrowsePage(["m1", "m2"], total: 4, limit: 2))
        }
        await store.loadCredits(personId: "p2", client: client)
        #expect(store.creditsHasMore)
        stub.setHandler { request in
            let body = discoveryBody(request)
            if body["filter"] != nil {
                return .init(json: discoveryBrowsePage(["filtered"], total: 1))
            }
            return oldPage.hold(.init(status: status, json: discoveryBrowsePage(["stale"], total: 4, offset: 2, limit: 2)))
        }
        let stalePage = Task { await store.loadMoreCredits(personId: "p2", client: client) }
        await oldPage.waitForRequest()
        stub.setHandler { _ in .init(json: discoveryBrowsePage(["filtered"], total: 1)) }
        await store.setCreditFilter(BrowseFilter(minimumRating: 8), personId: "p2", client: client)
        oldPage.release()
        await stalePage.value

        #expect(store.credits.map(\.id) == ["filtered"])
        #expect(store.creditFilter.minimumRating == 8)
        #expect(!store.creditsAuthExpired && store.creditsLoadMoreError == nil && !store.creditsIsLoadingMore)
    }

    @Test("genre, people and person copy stays complete across all six locales")
    func localizedDiscoveryCopy() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.genreCount(1).isEmpty)
            #expect(strings.genreCount(3).contains("3"))
            #expect(!strings.genres.noItemsTitle.isEmpty && !strings.genres.noItemsBody.isEmpty)
            #expect(!strings.genres.noMatchesTitle.isEmpty && !strings.genres.noMatchesBody.isEmpty)
            #expect(!strings.peopleCount(1).isEmpty)
            #expect(strings.peopleCount(4).contains("4"))
            #expect(!strings.people.roleFilter.isEmpty)
            #expect(!strings.people.noMatchesTitle.isEmpty && !strings.people.noMatchesBody.isEmpty)
            #expect(!strings.person.noCreditsTitle.isEmpty && !strings.person.noCreditsBody.isEmpty)
            #expect(!strings.person.noMatchesTitle.isEmpty && !strings.person.noMatchesBody.isEmpty)
        }
    }
}
