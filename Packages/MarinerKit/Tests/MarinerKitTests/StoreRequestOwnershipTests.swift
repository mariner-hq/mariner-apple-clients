import Foundation
import Testing
@testable import MarinerKit

/// One response barrier per request. Finishing the streams also works when
/// the signal precedes the waiter; no scheduling assumptions or sleeps.
struct ResponseBarrier: Sendable {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    func hold(_ response: MockURLProtocol.Stub) -> MockURLProtocol.Stub {
        var stub = response
        stub.beforeDelivery = {
            started.continuation.finish()
            for await _ in released.stream {}
        }
        return stub
    }

    func waitForRequest() async {
        for await _ in started.stream {}
    }

    func release() { released.continuation.finish() }
}

private func media(_ id: String) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"Film","favorited":true}"#
}

private func entries(_ id: String) -> String {
    #"{"items":[{"kind":"movie","item":\#(media(id))}],"people":[],"total":3,"limit":1,"offset":0}"#
}

private func emptyEntries() -> String {
    #"{"items":[],"people":[],"total":0,"limit":1,"offset":0}"#
}

private func feed(_ id: String) -> String {
    #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[\#(media(id))],"recently_added":[]}"#
}

@Suite("Store request ownership", .timeLimit(.minutes(1)))
@MainActor
struct StoreRequestOwnershipTests {
    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: URL(string: "http://mariner.test")!, token: "token", session: stub.session)
    }

    @Test("confirmed language writes replace cached Home even when locale boot fails")
    func localizedHome() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/home" {
                log.append(request)
                return .init(json: feed(log.requests.count == 1 ? "original" : "localized"))
            }
            return .init(json: #"{"key":"interface.language","value":"ar","source":"profile","applied":true}"#)
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let language = LanguageStore(
            deviceLanguage: "en", fetchLocale: { _ in throw URLError(.timedOut) }, publish: { _ in }
        )
        let home = HomeStore()
        await home.load(client: client, metadataRevision: language.metadataRevision)
        try await language.setLanguage(.ar, client: client)
        await home.load(client: client, metadataRevision: language.metadataRevision)
        await home.load(client: client, metadataRevision: language.metadataRevision)
        #expect(log.requests.count == 2)
        guard case let .loaded(response) = home.state else {
            Issue.record("Expected refreshed Home")
            return
        }
        #expect(response.favorites.first?.id == "localized")
        #expect(home.feedRevision == 2)
        stub.setHandler { _ in .init(status: 403, json: viewerMissingJSON) }
        await #expect(throws: MarinerError.self) { try await language.setLanguage(.fr, client: client) }
        #expect(language.metadataRevision == 1)
    }

    @Test("an older home refresh cannot restore a previous feed or expire the session",
          arguments: [200, 401, 422])
    func homeRefresh(status: Int) async throws {
        let store = HomeStore()
        let stub = StubSession { _ in .init(json: feed("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: feed("old"))) }
        let task = Task { await store.refresh(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: feed("new")) }
        await store.refresh(client: client)
        old.release()
        await task.value
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected a loaded feed")
            return
        }
        #expect(response.favorites.first?.id == "new")
        #expect(!store.authExpired)
        #expect(store.refreshError == nil)
    }

    @Test("failed refresh keeps loaded rows and exposes a retryable refresh error")
    func homeRefreshErrorChannel() async {
        let store = HomeStore()
        let stub = StubSession { _ in .init(json: feed("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        #expect(store.refreshError == nil)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
        }
        await store.refresh(client: client)
        guard case let .loaded(cached) = store.state else {
            Issue.record("Expected the cached feed to remain loaded after refresh failure")
            return
        }
        #expect(cached.favorites.first?.id == "cached")
        #expect(store.refreshError == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired)

        stub.setHandler { _ in .init(json: feed("fresh")) }
        await store.refresh(client: client)
        guard case let .loaded(fresh) = store.state else {
            Issue.record("Expected the successful refresh to replace the cached feed")
            return
        }
        #expect(fresh.favorites.first?.id == "fresh")
        #expect(store.refreshError == nil)
    }

    @Test("manual retry clears the refresh error while the request is in flight")
    func homeRefreshErrorClearsOnRetry() async {
        let store = HomeStore()
        let stub = StubSession { _ in .init(json: feed("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
        }
        await store.refresh(client: client)
        #expect(store.refreshError == AppLanguage.strings.errors.requestRejected)

        let retryBarrier = ResponseBarrier()
        stub.setHandler { _ in retryBarrier.hold(.init(json: feed("retrying"))) }
        let retry = Task { await store.refresh(client: client) }
        await retryBarrier.waitForRequest()
        #expect(store.refreshError == nil)
        if case let .loaded(cached) = store.state {
            #expect(cached.favorites.first?.id == "cached")
        } else {
            Issue.record("Expected rows to stay visible while retrying")
        }
        retryBarrier.release()
        await retry.value
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected the retry to settle loaded")
            return
        }
        #expect(response.favorites.first?.id == "retrying")
        #expect(store.refreshError == nil)
    }

    @Test("superseded search page cannot publish errors or clear the current page flag",
          arguments: [200, 401, 422])
    func searchPages(status: Int) async {
        let store = SearchStore()
        let stub = StubSession { _ in .init(json: entries("old")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.search(query: "old", type: nil, client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: entries("stale"))) }
        let stale = Task { await store.loadMore(type: nil, client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: entries("new")) }
        await store.search(query: "new", type: "movie", client: client)
        #expect(!store.isLoadingMore)
        await store.loadMore(type: nil, client: client)
        #expect(store.results?.items.count == 1)
        let current = ResponseBarrier()
        stub.setHandler { _ in current.hold(.init(json: entries("next"))) }
        let page = Task { await store.loadMore(type: "movie", client: client) }
        await current.waitForRequest()
        old.release()
        await stale.value
        #expect(store.isLoadingMore)
        #expect(!store.authExpired)
        #expect(store.loadMoreError == nil)
        #expect(store.results?.items.map(\.id) == ["new"])
        current.release()
        await page.value
        #expect(store.results?.items.map(\.id) == ["new", "next"])
        #expect(!store.isLoadingMore)
    }

    @Test("a cancelled page and URL cancellation leave cached data retryable")
    func cancellation() async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: entries("cancelled"))) }
        let page = Task { await store.loadMore(client: client) }
        await barrier.waitForRequest()
        page.cancel()
        barrier.release()
        await page.value
        #expect(store.items.map(\.id) == ["cached"])
        #expect(!store.isLoadingMore && store.loadMoreError == nil)
        stub.setHandler { _ in throw URLError(.cancelled) }
        await #expect(throws: CancellationError.self) { try await client.home() }
        await store.load(client: client)
        await store.loadMore(client: client)
        #expect(!store.isLoading && !store.isLoadingMore)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(store.items.map(\.id) == ["cached"])
        #expect(store.hasMore)
        let home = HomeStore()
        await home.load(client: client)
        guard case .idle = home.state else {
            Issue.record("Cancelled initial load should return to idle")
            return
        }
        let direct = await StoreOperation.cancellable { throw CancellationError() }
        #expect(direct == nil)
    }

    @Test("cancelling an in-flight URLProtocol request throws typed cancellation")
    func inFlightCancellation() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: feed("cancelled"))) }
        defer { stub.invalidate() }
        let client = client(stub)
        let request = Task { try await client.home() }
        await barrier.waitForRequest()
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        barrier.release()
    }

    @Test("transport errors with cancellation wording remain failures")
    func cancellationText() async {
        for message in [AppLanguage.strings.errors.cancelled, URLError(.cancelled).localizedDescription] {
            let result = await StoreOperation.cancellable { throw MarinerError.transport(message) }
            guard case let .failure(text) = result else {
                Issue.record("A transport error was mistaken for cancellation")
                continue
            }
            #expect(text == message)
        }
    }

    @Test("cancellation wins over a late success or unauthorized response", arguments: [false, true])
    func cancelledOutcome(unauthorized: Bool) async {
        let task = Task {
            await StoreOperation.cancellable {
                withUnsafeCurrentTask { $0?.cancel() }
                if unauthorized { throw MarinerError.unauthorized }
                return 42
            }
        }
        let outcome = await task.value
        #expect(outcome == nil)
    }

    @Test("clearing a search revokes its pending request even for an identical later query")
    func clearSearch() async {
        let store = SearchStore()
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: 401)) }
        defer { stub.invalidate() }
        let client = client(stub)
        let task = Task { await store.search(query: "film", type: nil, client: client) }
        await old.waitForRequest()
        store.clear()
        #expect(store.results == nil && !store.isLoading)
        stub.setHandler { _ in .init(json: entries("fresh")) }
        await store.search(query: "film", type: nil, client: client)
        old.release()
        await task.value
        #expect(!store.authExpired && store.errorMessage == nil)
        #expect(store.results?.items.map(\.id) == ["fresh"])
    }

    @Test("BrowseStore leaves a superseded sort load unable to publish any outcome",
          arguments: [200, 401, 422])
    func browseSortOwnership(status: Int) async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: entries("stale"))) }
        let stale = Task { await store.setSort(.addedDesc, client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: entries("new")) }
        await store.setSort(.titleDesc, client: client)
        old.release()
        await stale.value
        #expect(store.sort == .titleDesc)
        #expect(store.items.map(\.id) == ["new"])
        #expect(store.total == 3)
        #expect(store.hasLoaded && store.hasMore)
        #expect(!store.isLoading && !store.isLoadingMore)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
    }

    @Test("BrowseStore filter replacement fences the in-flight sort page",
          arguments: [200, 401, 422])
    func browseFilterOwnership(status: Int) async {
        let store = BrowseStore(scope: .all)
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: status, json: entries("stale"))) }
        defer { stub.invalidate() }
        let client = client(stub)
        let stale = Task { await store.setSort(.addedDesc, client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: entries("filtered")) }
        await store.setFilter(BrowseFilter(watched: true), client: client)
        old.release()
        await stale.value
        #expect(store.sort == .addedDesc)
        #expect(store.filter.watched == true)
        #expect(store.items.map(\.id) == ["filtered"])
        #expect(store.hasLoaded && store.hasMore)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
    }

    @Test("a failed sort replacement clears the listing and fences the old page",
          arguments: [200, 401, 422])
    func browseSortFailure(status: Int) async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: entries("stale"))) }
        let stale = Task { await store.load(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"sort failed"}"#)
        }
        await store.setSort(.addedDesc, client: client)
        #expect(store.sort == .addedDesc)
        #expect(store.items.isEmpty && store.total == 0)
        #expect(!store.hasLoaded && !store.hasMore)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
        old.release()
        await stale.value
        #expect(store.items.isEmpty && !store.hasMore)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
    }

    @Test("a failed refresh keeps the current page and fences the replaced response",
          arguments: [200, 401, 422])
    func browseRefreshFailureOwnership(status: Int) async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: entries("stale"))) }
        let stale = Task { await store.load(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
        }
        await store.load(client: client)
        old.release()
        await stale.value
        #expect(store.items.map(\.id) == ["cached"])
        #expect(store.total == 3 && store.hasLoaded && store.hasMore)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(store.loadMoreError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
    }

    @Test("a refresh supersedes an in-flight browse page", arguments: [200, 401, 422])
    func browseRefreshOwnership(status: Int) async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("first")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: entries("stale"))) }
        let page = Task { await store.loadMore(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: entries("refreshed")) }
        await store.load(client: client)
        #expect(!store.isLoadingMore)
        old.release()
        await page.value
        #expect(store.items.map(\.id) == ["refreshed"])
        #expect(store.total == 3 && store.hasLoaded && store.hasMore)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
    }

    @Test("a cancelled browse refresh keeps the populated page and clears no data")
    func browseRefreshCancellation() async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: entries("cancelled"))) }
        let refresh = Task { await store.load(client: client) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.items.map(\.id) == ["cached"])
        #expect(store.total == 3 && store.hasLoaded && store.hasMore)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
    }

    @Test("overlapping non-forced home loads share one request")
    func homeLoadCoalescing() async {
        let store = HomeStore()
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return barrier.hold(.init(json: feed("cached")))
        }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let client = client(stub)
        let first = Task { await store.load(client: client) }
        await barrier.waitForRequest()
        let second = Task { await store.load(client: client) }
        await Task.yield()
        barrier.release()
        await first.value
        await second.value
        #expect(log.requests.count == 1)
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected the shared initial load to settle loaded")
            return
        }
        #expect(response.favorites.first?.id == "cached")
    }

    @Test("an initial home load cannot publish after a newer refresh",
          arguments: [200, 401, 422])
    func homeInitialLoadOwnership(status: Int) async {
        let store = HomeStore()
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: status, json: feed("old"))) }
        defer { stub.invalidate() }
        let client = client(stub)
        let initial = Task { await store.load(client: client) }
        await old.waitForRequest()
        if case .loading = store.state {} else {
            Issue.record("Expected the initial home load to be loading")
        }
        stub.setHandler { _ in .init(json: feed("new")) }
        await store.refresh(client: client)
        old.release()
        await initial.value
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected the newer refresh to stay loaded")
            return
        }
        #expect(response.favorites.first?.id == "new")
        #expect(!store.authExpired)
    }

    @Test("a newer home unauthorized stays flagged after a stale success arrives")
    func homeUnauthorizedOwnership() async {
        let store = HomeStore()
        let stub = StubSession { _ in .init(json: feed("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(json: feed("stale"))) }
        let stale = Task { await store.refresh(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.refresh(client: client)
        #expect(store.authExpired)
        old.release()
        await stale.value
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected the cached feed to remain loaded")
            return
        }
        #expect(response.favorites.first?.id == "cached")
        #expect(store.authExpired)
        #expect(store.refreshError == StoreOutcome<HomeResponse>.unauthorizedMessage)
    }

    @Test("a cancelled home refresh keeps the loaded feed")
    func homeRefreshCancellation() async {
        let store = HomeStore()
        let stub = StubSession { _ in .init(json: feed("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: feed("cancelled"))) }
        let refresh = Task { await store.refresh(client: client) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected the loaded feed to survive cancellation")
            return
        }
        #expect(response.favorites.first?.id == "cached")
        #expect(!store.authExpired)
        #expect(store.refreshError == nil)
    }

    @Test("a browse empty page fences a superseded failure", arguments: [401, 422])
    func browseEmptySuccessOwnership(status: Int) async {
        let store = BrowseStore(scope: .all)
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: status, json: entries("stale"))) }
        defer { stub.invalidate() }
        let client = client(stub)
        let stale = Task { await store.load(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: emptyEntries()) }
        await store.load(client: client)
        old.release()
        await stale.value
        #expect(store.items.isEmpty && store.total == 0)
        #expect(store.hasLoaded && !store.hasMore)
        #expect(store.errorMessage == nil && store.loadMoreError == nil)
        #expect(!store.authExpired && !store.isLoading && !store.isLoadingMore)
    }

    @Test("a newer home failure stays failed when a stale load succeeds",
          arguments: [200, 401, 422])
    func homeFailureOwnership(status: Int) async {
        let store = HomeStore()
        let old = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: status, json: feed("old"))) }
        defer { stub.invalidate() }
        let client = client(stub)
        let initial = Task { await store.load(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"new failure"}"#)
        }
        await store.refresh(client: client)
        old.release()
        await initial.value
        guard case let .failed(message) = store.state else {
            Issue.record("Expected the newer failure to stay failed")
            return
        }
        #expect(message == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired)
        #expect(store.refreshError == nil)
    }

    @Test("a loaded home keeps its feed after a failed refresh and a stale reply",
          arguments: [200, 401])
    func homeLoadedRefreshFailureOwnership(status: Int) async {
        let store = HomeStore()
        let stub = StubSession { _ in .init(json: feed("cached")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: status, json: feed("stale"))) }
        let stale = Task { await store.refresh(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
        }
        await store.refresh(client: client)
        old.release()
        await stale.value
        guard case let .loaded(response) = store.state else {
            Issue.record("Expected the cached feed to remain loaded")
            return
        }
        #expect(response.favorites.first?.id == "cached")
        #expect(!store.authExpired)
        #expect(store.refreshError == AppLanguage.strings.errors.requestRejected)
    }

    @Test("a failed filter replacement cannot page into the previous listing")
    func browseFilter() async {
        let store = BrowseStore(scope: .all)
        let stub = StubSession { _ in .init(json: entries("old")) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(json: entries("stale"))) }
        let page = Task { await store.loadMore(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(status: 422, json: #"{"code":"invalid","message":"bad filter"}"#) }
        await store.setFilter(BrowseFilter(watched: true), client: client)
        old.release()
        await page.value
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.isLoadingMore && !store.hasMore)
        #expect(store.items.isEmpty && store.nextCursor == nil)
    }

    @Test("changing the people role during a sort leaves the newest first page in charge")
    func peopleRole() async {
        let store = PeopleStore()
        let old = ResponseBarrier()
        let current = ResponseBarrier()
        let stub = StubSession { _ in old.hold(.init(status: 401)) }
        defer { stub.invalidate() }
        let client = client(stub)
        let first = Task { await store.setSort(.name, client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in
            current.hold(.init(json: #"{"people":[{"id":"p","name":"Actor","credit_count":1}],"total":1,"offset":0,"limit":40}"#))
        }
        let second = Task { await store.setRole(.actor, client: client) }
        await current.waitForRequest()
        old.release()
        await first.value
        #expect(store.isLoading && !store.authExpired)
        current.release()
        await second.value
        #expect(store.people.map(\.id) == ["p"])
        #expect(store.role == .actor && store.sort == .name)
        #expect(!store.isLoading)
    }

    @Test("favorites change sort during an append, then advance past an all-duplicate offset")
    func favoritesProgress() async throws {
        let store = FavoritesStore(pageSize: 1)
        let stub = StubSession { _ in .init(json: #"{"items":[\#(media("old"))],"total":3,"limit":1,"offset":0}"#) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(json: #"{"items":[\#(media("stale"))],"total":3,"limit":1,"offset":1}"#)) }
        let page = Task { await store.loadMore(client: client) }
        await old.waitForRequest()
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            let body = try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]
            let offset = body?["offset"] as? Int ?? 0
            let id = offset == 2 ? "last" : "new"
            return .init(json: #"{"items":[\#(media(id))],"total":3,"limit":1,"offset":\#(offset)}"#)
        }
        await store.setSort(.titleAsc, client: client)
        old.release()
        await page.value
        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["new"])
        #expect(store.hasMore)
        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["new", "last"])
        #expect(!store.hasMore && log.requests.count == 3)
    }

    @Test("switching seasons supersedes either stage of the old load", arguments: [false, true])
    func seasonChange(waitForEpisodes: Bool) async {
        let store = SeasonDetailStore()
        let old = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let id = path.contains("/old") ? "old" : "new"
            let episodes = path.hasSuffix("/items")
            let json = episodes
                ? #"{"items":[\#(media(id))],"total":1,"offset":0,"limit":20}"#
                : #"{"season":{"id":"\#(id)","show_id":"s","season_number":1},"show":{"id":"s","title":"Show"},"cast":[],"crew":[],"trailers":[],"genres":[]}"#
            if id == "old", episodes == waitForEpisodes {
                return old.hold(.init(json: json))
            }
            return .init(json: json)
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let task = Task { await store.load(seasonId: "old", client: client) }
        await old.waitForRequest()
        await store.load(seasonId: "new", client: client)
        old.release()
        await task.value
        #expect(store.state.value?.season.id == "new")
        #expect(store.episodes.map(\.id) == ["new"])
        #expect(log.requests.count == (waitForEpisodes ? 4 : 3))
    }

    @Test("playlist refresh commits metadata and results only as a current pair")
    func playlistRefresh() async {
        let store = SmartPlaylistDetailStore(playlistId: "p")
        let old = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/items") == true { return .init(json: entries("old")) }
            return old.hold(.init(status: 401))
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let task = Task { await store.load(client: client) }
        await old.waitForRequest()
        stub.setHandler { request in
            if request.url?.path.hasSuffix("/items") == true { return .init(json: entries("new")) }
            return .init(json: #"[{"id":"p","name":"New","rules":null,"sorts":null}]"#)
        }
        await store.load(client: client)
        old.release()
        await task.value
        #expect(store.playlist?.name == "New")
        #expect(store.items.map(\.id) == ["new"])
        #expect(!store.authExpired && !store.isLoading)
    }

    @Test("activity refresh invalidates old pages and empty pages stop pagination")
    func activityRefresh() async {
        let store = ActivityStore(perPage: 1)
        let response = #"{"items":[{"id":"a","event_name":"playback.finished","event_data":{},"created_at":1}],"total":3}"#
        let stub = StubSession { _ in .init(json: response) }
        defer { stub.invalidate() }
        let client = client(stub)
        await store.load(client: client)
        let old = ResponseBarrier()
        stub.setHandler { _ in old.hold(.init(status: 422)) }
        let task = Task { await store.loadMore(client: client) }
        await old.waitForRequest()
        stub.setHandler { _ in .init(json: response) }
        await store.load(client: client)
        old.release()
        await task.value
        #expect(store.errorMessage == nil && !store.isLoadingMore)
        stub.setHandler { _ in .init(json: #"{"items":[],"total":3}"#) }
        await store.loadMore(client: client)
        #expect(!store.hasMore)
        #expect(store.entries.map(\.id) == ["a"])
    }

    @Test("a late poll response cannot resurrect detail after leave")
    func partyLatePollAfterLeave() async {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }
        let client = client(stub)
        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client)
        let old = ResponseBarrier()
        stub.setHandler { request in
            if request.url?.path.hasSuffix("/leave") == true {
                return .init(status: 204)
            }
            return old.hold(.init(json: lobby))
        }
        let poll = Task { await store.refreshDetail(id: "p1", client: client) }
        await old.waitForRequest()
        await store.leave(id: "p1", client: client)
        old.release()
        await poll.value
        #expect(store.detail == nil)
        #expect(store.endedReason == nil)
        #expect(!store.isActing && !store.isStreaming)
    }

    @Test("a late leave response cannot clear a newer detail load")
    func partyLateLeaveAfterReload() async {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let fresh = #"{"id":"p1","item_id":"m1","item_title":"Fresh","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }
        let client = client(stub)
        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client)
        let old = ResponseBarrier()
        stub.setHandler { request in
            if request.url?.path.hasSuffix("/leave") == true {
                return old.hold(.init(status: 204))
            }
            return .init(json: fresh)
        }
        let leave = Task { await store.leave(id: "p1", client: client) }
        await old.waitForRequest()
        await store.loadDetail(id: "p1", client: client)
        old.release()
        await leave.value
        #expect(store.detail?.itemTitle == "Fresh")
        #expect(store.endedReason == nil)
        #expect(!store.isActing)
    }
}
