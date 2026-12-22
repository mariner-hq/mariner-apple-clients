import Foundation
import Testing
@testable import MarinerKit

private func mediaJSON(_ id: String) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"Film","favorited":true}"#
}

private func entryJSON(_ id: String) -> String {
    #"{"kind":"movie","item":{"id":"\#(id)","library_id":"lib","title":"Film","favorited":false}}"#
}

private func browsePage(_ ids: [String], total: Int, cursor: String? = nil) -> String {
    let items = ids.map(entryJSON).joined(separator: ",")
    let nextCursor = cursor.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(items)],"total":\#(total),"offset":0,"limit":1,"next_cursor":\#(nextCursor)}"#
}

private func favoritesPage(_ ids: [String], total: Int) -> String {
    let items = ids.map(mediaJSON).joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":0,"limit":1}"#
}

private func peoplePage(_ ids: [String], total: Int) -> String {
    let people = ids.map { #"{"id":"\#($0)","name":"Ada","credit_count":2}"# }.joined(separator: ",")
    return #"{"people":[\#(people)],"total":\#(total),"offset":0,"limit":1}"#
}

private func searchPage(_ ids: [String], total: Int, offset: Int = 0) -> String {
    let items = ids.map(entryJSON).joined(separator: ",")
    return #"{"items":[\#(items)],"people":[],"suggestion":null,"total":\#(total),"offset":\#(offset),"limit":20}"#
}

@Suite("Feed store states")
@MainActor
struct FeedStateStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    @Test("BrowseStore keeps populated pages across refresh and pagination failures")
    func browseStoreRecovery() async {
        let page1 = browsePage(["m1"], total: 2, cursor: "c2")
        let page2 = browsePage(["m2"], total: 2)
        let stub = StubSession { _ in .init(json: page1) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = BrowseStore(scope: .all, pageSize: 1)
        #expect(!store.hasLoaded && !store.isLoading && store.errorMessage == nil)

        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"server busy"}"#)
        }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.loadMoreError == nil)

        stub.setHandler { _ in .init(json: page1) }
        await store.load(client: mariner)
        #expect(store.errorMessage == nil)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"page failed"}"#)
        }
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == nil)
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasMore && !store.isLoadingMore)

        stub.setHandler { _ in .init(json: page2) }
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.loadMoreError == nil)
        #expect(!store.hasMore)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"filter down"}"#)
        }
        await store.setFilter(BrowseFilter(watched: true), client: mariner)
        #expect(store.filter.watched == true)
        #expect(!store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
    }

    @Test("FavoritesStore separates empty from failure and keeps loaded pages")
    func favoritesStoreRecovery() async {
        let empty = favoritesPage([], total: 0)
        let page1 = favoritesPage(["m1"], total: 2)
        let page2 = favoritesPage(["m2"], total: 2)
        let stub = StubSession { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"server busy"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)

        let emptyStore = FavoritesStore(pageSize: 1)
        #expect(!emptyStore.hasLoaded)
        await emptyStore.load(client: mariner)
        #expect(!emptyStore.hasLoaded)
        #expect(emptyStore.items.isEmpty)
        #expect(emptyStore.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        stub.setHandler { _ in .init(json: empty) }
        await emptyStore.load(client: mariner)
        #expect(emptyStore.hasLoaded)
        #expect(emptyStore.items.isEmpty)
        #expect(emptyStore.errorMessage == nil)

        stub.setHandler { _ in .init(json: page1) }
        let store = FavoritesStore(pageSize: 1)
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"page failed"}"#)
        }
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasMore)

        stub.setHandler { _ in .init(json: page2) }
        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.loadMoreError == nil)
        #expect(!store.hasMore)

        stub.setHandler { _ in .init(json: page1) }
        await store.load(client: mariner)
        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"refresh failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.loadMoreError == nil)

        await store.setSort(.titleAsc, client: mariner)
        #expect(store.sort == .titleAsc)
        #expect(!store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
    }

    @Test("PeopleStore keeps people visible and retries pagination failures")
    func peopleStoreRecovery() async {
        let page1 = peoplePage(["p1"], total: 2)
        let page2 = peoplePage(["p2"], total: 2)
        let stub = StubSession { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"server busy"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PeopleStore(pageSize: 1)
        #expect(!store.hasLoaded)

        await store.load(client: mariner)
        #expect(!store.hasLoaded)
        #expect(store.people.isEmpty)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        stub.setHandler { _ in .init(json: page1) }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.people.map(\.id) == ["p1"])
        #expect(store.hasMore)
        #expect(store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"page failed"}"#)
        }
        await store.loadMore(client: mariner)
        #expect(store.people.map(\.id) == ["p1"])
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasMore)

        stub.setHandler { _ in .init(json: page2) }
        await store.loadMore(client: mariner)
        #expect(store.people.map(\.id) == ["p1", "p2"])
        #expect(store.loadMoreError == nil)
        #expect(!store.hasMore)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"refresh failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.people.map(\.id) == ["p1", "p2"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        await store.setRole(.actor, client: mariner)
        #expect(store.role == .actor)
        #expect(!store.hasLoaded)
        #expect(store.people.isEmpty)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
    }

    @Test("GenresStore recovers from failure and flags unauthorized refresh")
    func genresStoreRecovery() async {
        let dramas = #"[{"id":"g1","name":"Drama","item_count":3}]"#
        let comedies = #"[{"id":"g2","name":"Comedy","item_count":2}]"#
        let stub = StubSession { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"server busy"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = GenresStore()
        #expect(!store.hasLoaded)

        await store.load(client: mariner)
        #expect(!store.hasLoaded)
        #expect(store.genres.isEmpty)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        stub.setHandler { _ in .init(json: dramas) }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.genres.map(\.id) == ["g1"])
        #expect(store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"refresh failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.genres.map(\.id) == ["g1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.load(client: mariner)
        #expect(store.authExpired)
        #expect(store.genres.map(\.id) == ["g1"])
        #expect(store.errorMessage != nil)

        stub.setHandler { _ in .init(json: comedies) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        #expect(store.genres.map(\.id) == ["g2"])
        #expect(store.errorMessage == nil)
    }

    @Test("PersonDetailStore surfaces failures, keeps the person and recovers")
    func personDetailStoreRecovery() async {
        let ada = #"{"id":"p1","name":"Ada","credit_count":2}"#
        let grace = #"{"id":"p1","name":"Grace","credit_count":4}"#
        let stub = StubSession { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"server busy"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore()
        #expect(!store.isLoading)
        #expect(store.person == nil && store.errorMessage == nil)

        await store.load(personId: "p1", client: mariner)
        #expect(store.person == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.authExpired)

        stub.setHandler { _ in .init(json: ada) }
        await store.load(personId: "p1", client: mariner)
        #expect(store.person?.name == "Ada")
        #expect(store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"refresh failed"}"#)
        }
        await store.load(personId: "p1", client: mariner)
        #expect(store.person?.name == "Ada")
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.load(personId: "p1", client: mariner)
        #expect(store.authExpired)
        #expect(store.person?.name == "Ada")
        #expect(store.errorMessage != nil)

        stub.setHandler { _ in .init(json: grace) }
        await store.load(personId: "p1", client: mariner)
        #expect(!store.authExpired)
        #expect(store.person?.name == "Grace")
        #expect(store.errorMessage == nil)
    }

    @Test("PersonDetailStore drops the old person when reused for another id")
    func personDetailStoreReplacementFailure() async {
        let ada = #"{"id":"p1","name":"Ada","credit_count":2}"#
        let stub = StubSession { _ in .init(json: ada) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore()

        await store.load(personId: "p1", client: mariner)
        #expect(store.person?.name == "Ada")

        let barrier = ResponseBarrier()
        stub.setHandler { _ in
            barrier.hold(.init(status: 503, json: #"{"code":"unavailable","message":"replacement failed"}"#))
        }
        let replacement = Task { await store.load(personId: "p2", client: mariner) }
        await barrier.waitForRequest()
        #expect(store.person == nil)
        #expect(store.isLoading)
        barrier.release()
        await replacement.value
        #expect(store.person == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("PersonDetailStore fences stale mixed results across person ids")
    func personDetailStoreStaleMixedResults() async {
        let ada = #"{"id":"p1","name":"Ada","credit_count":2}"#
        let grace = #"{"id":"p2","name":"Grace","credit_count":4}"#
        let stub = StubSession { _ in .init(status: 503, json: #"{"code":"unavailable","message":"old failure"}"#) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PersonDetailStore()

        let oldSuccess = ResponseBarrier()
        stub.setHandler { _ in oldSuccess.hold(.init(json: ada)) }
        let oldLoad = Task { await store.load(personId: "p1", client: mariner) }
        await oldSuccess.waitForRequest()
        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"new failure"}"#)
        }
        await store.load(personId: "p2", client: mariner)
        #expect(store.person == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        oldSuccess.release()
        await oldLoad.value
        #expect(store.person == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        let oldFailure = ResponseBarrier()
        stub.setHandler { _ in
            oldFailure.hold(.init(status: 503, json: #"{"code":"unavailable","message":"old failure"}"#))
        }
        let oldFailedLoad = Task { await store.load(personId: "p1", client: mariner) }
        await oldFailure.waitForRequest()
        stub.setHandler { _ in .init(json: grace) }
        await store.load(personId: "p2", client: mariner)
        #expect(store.person?.name == "Grace")
        #expect(store.errorMessage == nil)
        oldFailure.release()
        await oldFailedLoad.value
        #expect(store.person?.name == "Grace")
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)
    }

    @Test("SearchStore keeps populated hits on refresh failures and clears stale queries")
    func searchStoreRecovery() async {
        let page1 = searchPage(["m1"], total: 2)
        let page2 = searchPage(["m2"], total: 2, offset: 1)
        let stub = StubSession { _ in .init(json: page1) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SearchStore()
        #expect(store.results == nil)
        #expect(!store.matches(query: "film", type: nil))

        await store.search(query: " film ", type: nil, client: mariner)
        #expect(store.matches(query: "film", type: nil))
        #expect(!store.matches(query: "film", type: "movie"))
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"search down"}"#)
        }
        await store.search(query: "film", type: nil, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.loadMoreError == nil)

        stub.setHandler { _ in .init(json: page1) }
        await store.search(query: "film", type: nil, client: mariner)
        #expect(store.errorMessage == nil)
        #expect(store.results?.items.map(\.id) == ["m1"])

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"page failed"}"#)
        }
        await store.loadMore(type: nil, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1"])
        #expect(store.errorMessage == nil)
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasMore)

        stub.setHandler { _ in .init(json: page2) }
        await store.loadMore(type: nil, client: mariner)
        #expect(store.results?.items.map(\.id) == ["m1", "m2"])
        #expect(store.loadMoreError == nil)
        #expect(!store.hasMore)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"search down"}"#)
        }
        await store.search(query: "other", type: "movie", client: mariner)
        #expect(store.matches(query: "other", type: "movie"))
        #expect(!store.matches(query: "film", type: nil))
        #expect(store.results == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)

        store.clear()
        #expect(store.results == nil)
        #expect(!store.matches(query: "other", type: "movie"))
    }
}
