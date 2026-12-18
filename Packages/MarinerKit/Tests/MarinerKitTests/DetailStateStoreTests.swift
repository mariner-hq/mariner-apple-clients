import Foundation
import Testing
@testable import MarinerKit

private struct DetailResponseBarrier: Sendable {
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

    func release() {
        released.continuation.finish()
    }
}

private func itemJSON(_ id: String, title: String = "Film", favorited: Bool = false) -> String {
    #"{"id":"\#(id)","library_id":"lib","title":"\#(title)","favorited":\#(favorited)}"#
}

private let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"created_at":1,"updated_at":2}}"#

private func showJSON(_ id: String, title: String = "Show") -> String {
    #"{"show":{"id":"\#(id)","library_id":"lib","title":"\#(title)"},"seasons":[],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[]}"#
}

private func seasonDetailJSON(_ id: String, name: String = "Season One") -> String {
    #"{"season":{"id":"\#(id)","show_id":"s1","season_number":1,"name":"\#(name)"},"show":{"id":"s1","title":"Show"},"cast":[],"crew":[],"trailers":[],"genres":[]}"#
}

private func episodesJSON(_ ids: [String], total: Int) -> String {
    let items = ids.map { id in
        #"{"id":"\#(id)","library_id":"lib","title":"Episode","episode_number":1,"favorited":false}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":0,"limit":20,"next_cursor":null}"#
}

private let unavailableJSON = #"{"code":"unavailable","message":"item busy"}"#
private let unauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
private let invalidJSON = #"{"code":"invalid","message":"rejected"}"#

private func errorJSON(for status: Int, message: String) -> String {
    switch status {
    case 401:
        return unauthorizedJSON
    default:
        return #"{"code":"invalid","message":"\#(message)"}"#
    }
}

@Suite("Detail state stores", .timeLimit(.minutes(1)))
@MainActor
struct DetailStateStoreTests {
    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(
            baseURL: URL(string: "http://mariner.test")!,
            token: "token",
            session: stub.session
        )
    }

    @Test("ItemDetailStore retries initial failure and supplemental technical info")
    func itemInitialFailureAndTechnicalRetry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(status: 503, json: #"{"code":"unavailable","message":"probe busy"}"#)
            }
            return .init(status: 503, json: unavailableJSON)
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)

        await store.load(itemId: "m1", client: mariner)
        guard case let .failed(message) = store.state else {
            Issue.record("Expected initial item failure")
            return
        }
        #expect(message == "item busy")
        #expect(store.errorMessage == "item busy")
        #expect(store.technicalInfoError == nil)
        #expect(!store.authExpired && !store.isLoading)

        stub.setHandler { request in
            log.append(request)
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(status: 503, json: #"{"code":"unavailable","message":"probe busy"}"#)
            }
            return .init(json: itemJSON("m1", title: "Blue Hour", favorited: true))
        }
        await store.load(itemId: "m1", client: mariner, force: true)
        guard case let .loaded(item) = store.state else {
            Issue.record("Expected loaded item after retry")
            return
        }
        #expect(item.title == "Blue Hour")
        #expect(store.isFavorite)
        #expect(store.errorMessage == nil)
        #expect(store.technicalInfo == nil)
        #expect(store.technicalInfoError == "probe busy")
        #expect(!store.authExpired && !store.isLoading)

        let beforeRetry = log.requests.count
        stub.setHandler { request in
            log.append(request)
            return .init(json: technicalJSON)
        }
        await store.reloadTechnicalInfo(client: mariner)
        #expect(store.technicalInfo?.probeState == "ok")
        #expect(store.technicalInfoError == nil)
        #expect(store.state.value?.title == "Blue Hour")
        #expect(log.requests.count == beforeRetry + 1)
        #expect(log.requests.last?.url?.path.hasSuffix("/technical-info") == true)
    }

    @Test("ItemDetailStore preserves the item when technical info is unauthorized")
    func itemPartialUnauthorized() async {
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(json: itemJSON("m1"))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        await store.load(itemId: "m1", client: client(stub))
        #expect(store.state.value?.id == "m1")
        #expect(store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.technicalInfo == nil)
        #expect(store.technicalInfoError == nil)
        #expect(!store.isLoading)
    }

    @Test("ItemDetailStore flags an initial unauthorized load")
    func itemInitialUnauthorized() async {
        let stub = StubSession { _ in .init(status: 401, json: unauthorizedJSON) }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        await store.load(itemId: "m1", client: client(stub))
        guard case let .failed(message) = store.state else {
            Issue.record("Expected unauthorized item failure")
            return
        }
        #expect(message == MarinerError.unauthorized.localizedDescription)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(store.authExpired && !store.isLoading)
    }

    @Test("ItemDetailStore preserves loaded content across refresh failures and retries")
    func itemRefreshPreservesContent() async {
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(json: technicalJSON)
            }
            return .init(json: itemJSON("m1", title: "Cached", favorited: true))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        await store.load(itemId: "m1", client: mariner)
        #expect(store.state.value?.title == "Cached")
        #expect(store.isFavorite)
        #expect(store.technicalInfo?.probeState == "ok")

        stub.setHandler { request in
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(json: #"{"probe_state":"changed"}"#)
            }
            return .init(status: 503, json: unavailableJSON)
        }
        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(store.state.value?.title == "Cached")
        #expect(store.technicalInfo?.probeState == "ok")
        #expect(store.isFavorite)
        #expect(store.errorMessage == "item busy")
        #expect(!store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(store.state.value?.title == "Cached")
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)

        stub.setHandler { request in
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(json: technicalJSON)
            }
            return .init(json: itemJSON("m1", title: "Fresh", favorited: false))
        }
        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(store.state.value?.title == "Fresh")
        #expect(!store.isFavorite)
        #expect(store.technicalInfo?.probeState == "ok")
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }

    @Test("ItemDetailStore ignores a superseded item load", arguments: [200, 401, 422])
    func itemStaleRequest(status: Int) async {
        let barrier = DetailResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                let probe = path.contains("/items/old/") ? "old" : "new"
                return .init(json: #"{"probe_state":"\#(probe)"}"#)
            }
            if path == "/api/v1/items/old" {
                let json = status == 200 ? itemJSON("old") : errorJSON(for: status, message: "stale")
                return barrier.hold(.init(status: status, json: json))
            }
            return .init(json: itemJSON("new"))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)

        let oldTask = Task { await store.load(itemId: "old", client: mariner) }
        await barrier.waitForRequest()
        await store.load(itemId: "new", client: mariner)
        #expect(store.state.value?.id == "new")
        #expect(store.technicalInfo?.probeState == "new")
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)

        barrier.release()
        await oldTask.value
        #expect(store.state.value?.id == "new")
        #expect(store.technicalInfo?.probeState == "new")
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }

    @Test("ItemDetailStore ignores a late 401 from a superseded refresh")
    func itemStaleRefresh() async {
        let log = RequestLog()
        let barrier = DetailResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: technicalJSON)
            }
            let count = log.requests.filter { $0.url?.path == path }.count
            if count == 2 {
                return barrier.hold(.init(status: 401, json: unauthorizedJSON))
            }
            return .init(json: itemJSON("m1", title: count == 1 ? "Cached" : "Fresh"))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        await store.load(itemId: "m1", client: mariner)
        #expect(store.state.value?.title == "Cached")

        let staleTask = Task { await store.load(itemId: "m1", client: mariner, force: true) }
        await barrier.waitForRequest()
        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(store.state.value?.title == "Fresh")
        #expect(!store.authExpired)

        barrier.release()
        await staleTask.value
        #expect(store.state.value?.title == "Fresh")
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }

    @Test("ItemDetailStore ignores a stale favorite mutation after switching items")
    func itemStaleFavorite() async {
        let barrier = DetailResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: technicalJSON)
            }
            if path == "/api/v1/favorites/m1" && request.httpMethod == "PUT" {
                return barrier.hold(.init(status: 401, json: unauthorizedJSON))
            }
            if path == "/api/v1/items/m2" {
                return .init(json: itemJSON("m2", favorited: true))
            }
            return .init(json: itemJSON("m1", favorited: false))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        await store.load(itemId: "m1", client: mariner)
        #expect(!store.isFavorite)

        let toggle = Task { await store.toggleFavorite(client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isUpdatingFavorite)
        await store.load(itemId: "m2", client: mariner)
        #expect(store.state.value?.id == "m2")
        #expect(store.isFavorite)
        #expect(!store.isUpdatingFavorite)

        barrier.release()
        await toggle.value
        #expect(store.state.value?.id == "m2")
        #expect(store.isFavorite)
        #expect(!store.isUpdatingFavorite)
        #expect(!store.authExpired)
        #expect(store.favoriteError == nil)
    }

    @Test("ShowDetailStore retries failures and preserves loaded content on refresh")
    func showFailureAndRefresh() async {
        let stub = StubSession { _ in .init(status: 503, json: unavailableJSON) }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)

        await store.load(showId: "s1", client: mariner)
        guard case let .failed(message) = store.state else {
            Issue.record("Expected initial show failure")
            return
        }
        #expect(message == "item busy")
        #expect(store.errorMessage == "item busy")
        #expect(!store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(json: showJSON("s1", title: "Harbor Lights")) }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)

        stub.setHandler { _ in .init(status: 503, json: unavailableJSON) }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.errorMessage == "item busy")
        #expect(!store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)

        stub.setHandler { _ in .init(json: showJSON("s1", title: "Harbor Fresh")) }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Harbor Fresh")
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)
    }

    @Test("ShowDetailStore flags an initial unauthorized load")
    func showInitialUnauthorized() async {
        let stub = StubSession { _ in .init(status: 401, json: unauthorizedJSON) }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        await store.load(showId: "s1", client: client(stub))
        guard case let .failed(message) = store.state else {
            Issue.record("Expected unauthorized show failure")
            return
        }
        #expect(message == MarinerError.unauthorized.localizedDescription)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(store.authExpired && !store.isLoading)
    }

    @Test("ShowDetailStore ignores a superseded show load", arguments: [200, 401, 422])
    func showStaleRequest(status: Int) async {
        let barrier = DetailResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/old" {
                let json = status == 200 ? showJSON("old") : errorJSON(for: status, message: "stale")
                return barrier.hold(.init(status: status, json: json))
            }
            return .init(json: showJSON("new", title: "Fresh"))
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)

        let oldTask = Task { await store.load(showId: "old", client: mariner) }
        await barrier.waitForRequest()
        await store.load(showId: "new", client: mariner)
        #expect(store.state.value?.show.id == "new")
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)

        barrier.release()
        await oldTask.value
        #expect(store.state.value?.show.id == "new")
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }

    @Test("SeasonDetailStore keeps detail when episodes fail and retries only episodes")
    func seasonPartialEpisodesFailure() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            if path == "/api/v1/seasons/sea1/items" {
                return .init(status: 422, json: #"{"code":"invalid","message":"episodes busy"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)

        await store.load(seasonId: "sea1", client: mariner)
        guard case let .loaded(detail) = store.state else {
            Issue.record("Expected season detail to survive an episode failure")
            return
        }
        #expect(detail.season.id == "sea1")
        #expect(store.episodes.isEmpty)
        #expect(store.episodesError == "episodes busy")
        #expect(store.errorMessage == nil)
        #expect(store.loadMoreError == nil)
        #expect(!store.authExpired && !store.isLoading)
        #expect(log.requests.count == 2)

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 500, json: invalidJSON)
            }
            return .init(json: episodesJSON(["e1", "e2"], total: 3))
        }
        await store.retryEpisodes(client: mariner)
        guard case .loaded = store.state else {
            Issue.record("Expected loaded season after episode retry")
            return
        }
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.total == 3)
        #expect(store.hasMore)
        #expect(store.episodesError == nil)
        #expect(store.errorMessage == nil)
        #expect(log.requests.count == 3)
        #expect(log.requests.last?.url?.path == "/api/v1/seasons/sea1/items")
        #expect(log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == 1)
    }

    @Test("SeasonDetailStore preserves loaded detail and episodes on refresh failure")
    func seasonRefreshPreservesContent() async {
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1", name: "Season One"))
            }
            return .init(json: episodesJSON(["e1", "e2"], total: 2))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 503, json: #"{"code":"unavailable","message":"season busy"}"#)
            }
            return .init(json: episodesJSON(["stale"], total: 1))
        }
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.errorMessage == "season busy")
        #expect(store.episodesError == nil)
        #expect(!store.authExpired && !store.isLoading)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1", name: "Season Fresh"))
            }
            return .init(json: episodesJSON(["e3"], total: 1))
        }
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.state.value?.season.name == "Season Fresh")
        #expect(store.episodes.map(\.id) == ["e3"])
        #expect(store.errorMessage == nil)
        #expect(store.episodesError == nil)
        #expect(!store.hasMore)
    }

    @Test("SeasonDetailStore keeps episodes when a refresh page fails")
    func seasonPageRefreshFailure() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(json: episodesJSON(["e1", "e2"], total: 3))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasMore)

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(status: 503, json: #"{"code":"unavailable","message":"episodes busy"}"#)
        }
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasMore)
        #expect(store.episodesError == "episodes busy")
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired && !store.isLoading)

        let detailRequests = log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count
        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 500, json: invalidJSON)
            }
            return .init(json: episodesJSON(["e1", "e2", "e3"], total: 3))
        }
        await store.retryEpisodes(client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])
        #expect(store.episodesError == nil)
        #expect(!store.hasMore)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == detailRequests)
    }

    @Test("SeasonDetailStore preserves episodes and retries a failed page inline")
    func seasonLoadMoreFailure() async {
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(json: episodesJSON(["e1", "e2"], total: 3))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore(pageSize: 2)
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasMore)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 500, json: invalidJSON)
            }
            return .init(status: 503, json: #"{"code":"unavailable","message":"page busy"}"#)
        }
        await store.loadMore(client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasMore)
        #expect(store.loadMoreError == "page busy")
        #expect(store.errorMessage == nil)
        #expect(!store.isLoadingMore && !store.isLoading)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 500, json: invalidJSON)
            }
            return .init(json: episodesJSON(["e3"], total: 3))
        }
        await store.loadMore(client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])
        #expect(store.loadMoreError == nil)
        #expect(!store.hasMore)
        #expect(!store.isLoadingMore && !store.isLoading)
    }

    @Test("SeasonDetailStore flags unauthorized detail and episode requests")
    func seasonUnauthorized() async {
        let detailStub = StubSession { _ in .init(status: 401, json: unauthorizedJSON) }
        let episodesStub = StubSession { request in
            if request.url?.path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(status: 401, json: unauthorizedJSON)
        }
        defer {
            detailStub.invalidate()
            episodesStub.invalidate()
        }

        let detailStore = SeasonDetailStore()
        await detailStore.load(seasonId: "sea1", client: client(detailStub))
        guard case let .failed(message) = detailStore.state else {
            Issue.record("Expected unauthorized season failure")
            return
        }
        #expect(message == MarinerError.unauthorized.localizedDescription)
        #expect(detailStore.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(detailStore.authExpired && !detailStore.isLoading)

        let episodeStore = SeasonDetailStore()
        await episodeStore.load(seasonId: "sea1", client: client(episodesStub))
        #expect(episodeStore.state.value?.season.id == "sea1")
        #expect(episodeStore.episodes.isEmpty)
        #expect(episodeStore.episodesError == MarinerError.unauthorized.localizedDescription)
        #expect(episodeStore.authExpired)
        #expect(episodeStore.errorMessage == nil)
        #expect(!episodeStore.isLoading)
    }

    @Test("SeasonDetailStore ignores a superseded refresh", arguments: [200, 401, 422])
    func seasonStaleRefresh(status: Int) async {
        let log = RequestLog()
        let barrier = DetailResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                let count = log.requests.filter { $0.url?.path == path }.count
                if count == 2 {
                    let json = status == 200
                        ? seasonDetailJSON("sea1", name: "Stale")
                        : errorJSON(for: status, message: "stale")
                    return barrier.hold(.init(status: status, json: json))
                }
                let name = count == 1 ? "Season One" : "Season Fresh"
                return .init(json: seasonDetailJSON("sea1", name: name))
            }
            if path == "/api/v1/seasons/sea1/items" {
                let count = log.requests.filter { $0.url?.path == path }.count
                return .init(json: episodesJSON([count == 1 ? "e1" : "e2"], total: 1))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1"])

        let staleTask = Task { await store.load(seasonId: "sea1", client: mariner, force: true) }
        await barrier.waitForRequest()
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.state.value?.season.name == "Season Fresh")
        #expect(store.episodes.map(\.id) == ["e2"])
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)

        barrier.release()
        await staleTask.value
        #expect(store.state.value?.season.name == "Season Fresh")
        #expect(store.episodes.map(\.id) == ["e2"])
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.episodesError == nil)
    }

    @Test("SeasonDetailStore ignores a superseded episode refresh", arguments: [200, 401, 422])
    func seasonStaleEpisodes(status: Int) async {
        let log = RequestLog()
        let barrier = DetailResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            if path == "/api/v1/seasons/sea1/items" {
                let count = log.requests.filter { $0.url?.path == path }.count
                if count == 2 {
                    let json = status == 200
                        ? episodesJSON(["stale"], total: 1)
                        : errorJSON(for: status, message: "stale")
                    return barrier.hold(.init(status: status, json: json))
                }
                return .init(json: episodesJSON([count == 1 ? "initial" : "fresh"], total: 1))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodes.map(\.id) == ["initial"])

        let staleTask = Task { await store.load(seasonId: "sea1", client: mariner, force: true) }
        await barrier.waitForRequest()
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.episodes.map(\.id) == ["fresh"])
        #expect(!store.authExpired)
        #expect(store.episodesError == nil)

        barrier.release()
        await staleTask.value
        #expect(store.episodes.map(\.id) == ["fresh"])
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.episodesError == nil)
    }
}
