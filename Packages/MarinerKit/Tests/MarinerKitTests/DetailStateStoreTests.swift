import Foundation
import Observation
import Testing
@testable import MarinerKit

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

private func showWithSeasonsJSON(
    _ id: String,
    title: String = "Show",
    seasonIds: [String]
) -> String {
    let seasons = seasonIds.enumerated().map { index, seasonId in
        #"{"id":"\#(seasonId)","show_id":"\#(id)","season_number":\#(index + 1)}"#
    }.joined(separator: ",")
    return #"{"show":{"id":"\#(id)","library_id":"lib","title":"\#(title)"},"seasons":[\#(seasons)],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[]}"#
}

private func episodeItemsJSON(_ episodes: [(id: String, missing: Bool)], total: Int) -> String {
    episodePageJSON(offset: 0, total: total, episodes: episodes)
}

private func episodePageJSON(
    offset: Int,
    total: Int,
    episodes: [(id: String, missing: Bool)],
    limit: Int = 100
) -> String {
    let items = episodes.map { episode in
        let missing = episode.missing ? #","missing_since":1700000000"# : ""
        return #"{"id":"\#(episode.id)","library_id":"lib","title":"\#(episode.id)","episode_number":1,"favorited":false\#(missing)}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

private func queryOffset(_ request: URLRequest) -> Int {
    guard let url = request.url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let raw = components.queryItems?.first(where: { $0.name == "offset" })?.value
    else { return -1 }
    return Int(raw) ?? -1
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
        #expect(message == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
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
        #expect(store.technicalInfoError == AppLanguage.strings.errors.serviceUnavailable)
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
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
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
        let barrier = ResponseBarrier()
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
        let barrier = ResponseBarrier()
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
        let barrier = ResponseBarrier()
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

    @Test("ItemDetailStore shows the item before optional technical info finishes")
    func itemShowsBeforeTechnicalInfo() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/technical-info") == true {
                return barrier.hold(.init(json: technicalJSON))
            }
            return .init(json: itemJSON("m1", title: "Blue Hour"))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        let task = Task { await store.load(itemId: "m1", client: mariner) }
        await barrier.waitForRequest()
        let changed = AsyncStream<Void>.makeStream()
        let alreadyLoaded = withObservationTracking {
            store.state.value != nil
        } onChange: {
            changed.continuation.finish()
        }
        if !alreadyLoaded {
            for await _ in changed.stream {}
        }
        #expect(store.state.value?.title == "Blue Hour")
        #expect(store.technicalInfo == nil)
        barrier.release()
        await task.value
        #expect(store.state.value?.title == "Blue Hour")
        #expect(store.technicalInfo?.probeState == "ok")
    }

    @Test("ItemDetailStore honors technical 401 when the primary item fails")
    func itemTechnicalUnauthorizedWhenPrimaryFails() async {
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/technical-info") == true {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"item invalid"}"#)
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        await store.load(itemId: "m1", client: client(stub))
        guard case let .failed(message) = store.state else {
            Issue.record("Expected primary item failure")
            return
        }
        #expect(message == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(store.authExpired)
        #expect(!store.isLoading)
    }

    @Test("ItemDetailStore ignores a stale technical 401 after switching items")
    func itemStaleTechnicalUnauthorized() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                if path.contains("/items/old/") {
                    return .init(status: 401, json: unauthorizedJSON)
                }
                return .init(json: technicalJSON)
            }
            if path == "/api/v1/items/old" {
                return barrier.hold(.init(json: itemJSON("old")))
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
        #expect(store.technicalInfo?.probeState == "ok")
        #expect(!store.authExpired)
        barrier.release()
        await oldTask.value
        #expect(store.state.value?.id == "new")
        #expect(!store.authExpired)
    }

    @Test("ItemDetailStore same-item refresh preserves an in-flight favorite mutation")
    func itemRefreshPreservesInFlightFavorite() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") { return .init(json: technicalJSON) }
            if path == "/api/v1/favorites/m1" && request.httpMethod == "PUT" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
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
        #expect(store.isUpdatingFavorite && store.isFavorite)
        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(store.isFavorite)
        #expect(store.isUpdatingFavorite)
        #expect(store.favoriteError == nil)
        #expect(store.state.value?.id == "m1")

        barrier.release()
        await toggle.value
        #expect(store.isFavorite)
        #expect(!store.isUpdatingFavorite)
        #expect(store.favoriteError == nil)

        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(!store.isFavorite, "A later independent refresh reflects changes from another device")
        #expect(store.favoriteError == nil)
    }

    @Test("An older refresh cannot undo a favorite write that completed during the read")
    func favoriteCompletesDuringRefresh() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/technical-info") == true { return .init(json: technicalJSON) }
            return .init(json: itemJSON("m1"))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        await store.load(itemId: "m1", client: mariner)
        stub.setHandler { request in
            if request.url?.path.hasSuffix("/technical-info") == true { return .init(json: technicalJSON) }
            if request.httpMethod == "PUT" { return .init(status: 204, headers: [:], body: Data()) }
            return barrier.hold(.init(json: itemJSON("m1")))
        }
        let refresh = Task { await store.load(itemId: "m1", client: mariner, force: true) }
        await barrier.waitForRequest()
        await store.toggleFavorite(client: mariner)
        barrier.release()
        await refresh.value
        #expect(store.isFavorite)
        #expect(!store.isUpdatingFavorite)
    }

    @Test("A late refresh success cannot clear a favorite mutation's 401")
    func favoriteUnauthorizedSurvivesRefreshSuccess() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/technical-info") == true { return .init(json: technicalJSON) }
            return .init(json: itemJSON("m1"))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        await store.load(itemId: "m1", client: mariner)
        #expect(!store.authExpired)

        stub.setHandler { request in
            if request.url?.path.hasSuffix("/technical-info") == true { return .init(json: technicalJSON) }
            if request.httpMethod == "PUT" {
                return .init(status: 401, json: unauthorizedJSON)
            }
            return barrier.hold(.init(json: itemJSON("m1")))
        }
        let refresh = Task { await store.load(itemId: "m1", client: mariner, force: true) }
        await barrier.waitForRequest()
        await store.toggleFavorite(client: mariner)
        #expect(store.authExpired)
        #expect(!store.isFavorite)

        barrier.release()
        await refresh.value
        #expect(store.authExpired)
        #expect(store.state.value?.id == "m1")
    }

    @Test("ItemDetailStore same-item refresh preserves a failed favorite mutation and error")
    func itemRefreshPreservesFavoriteError() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") { return .init(json: technicalJSON) }
            if path == "/api/v1/favorites/m1" && request.httpMethod == "PUT" {
                return barrier.hold(
                    .init(status: 422, json: #"{"code":"invalid","message":"favorite rejected"}"#)
                )
            }
            return .init(json: itemJSON("m1", favorited: false))
        }
        defer { stub.invalidate() }
        let store = ItemDetailStore()
        let mariner = client(stub)
        await store.load(itemId: "m1", client: mariner)
        let toggle = Task { await store.toggleFavorite(client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isFavorite && store.isUpdatingFavorite)
        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(store.isFavorite)
        #expect(store.isUpdatingFavorite)
        #expect(store.favoriteError == nil)

        barrier.release()
        await toggle.value
        #expect(!store.isFavorite)
        #expect(!store.isUpdatingFavorite)
        #expect(store.favoriteError == AppLanguage.strings.errors.requestRejected)

        await store.load(itemId: "m1", client: mariner, force: true)
        #expect(!store.isFavorite)
        #expect(store.favoriteError == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)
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
        #expect(message == AppLanguage.strings.errors.serviceUnavailable)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(json: showJSON("s1", title: "Harbor Lights")) }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)

        stub.setHandler { _ in .init(status: 503, json: unavailableJSON) }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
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
        let barrier = ResponseBarrier()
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
        #expect(store.episodesError == AppLanguage.strings.errors.requestRejected)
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
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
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
        #expect(store.episodesError == AppLanguage.strings.errors.serviceUnavailable)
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
        #expect(store.loadMoreError == AppLanguage.strings.errors.serviceUnavailable)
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
        let barrier = ResponseBarrier()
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
        let barrier = ResponseBarrier()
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

    @Test("SeasonDetailStore retains successful metadata when the first episodes fetch is cancelled")
    func seasonRetainsMetadataAfterCancelledFirstEpisodes() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1", name: "Season One"))
            }
            let itemRequests = log.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count
            if itemRequests == 1 {
                return barrier.hold(.init(json: episodesJSON(["e1"], total: 1)))
            }
            return .init(json: episodesJSON(["e1", "e2"], total: 2))
        }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        let loadTask = Task { await store.load(seasonId: "sea1", client: mariner) }
        await barrier.waitForRequest()
        loadTask.cancel()
        barrier.release()
        await loadTask.value

        #expect(store.state.value?.season.id == "sea1")
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.isEmpty && !store.hasLoadedEpisodes)
        #expect(store.episodesError == nil && !store.isLoading && !store.authExpired)
        let detailRequests = log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count
        let itemRequests = log.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count

        await store.loadIfNeeded(seasonId: "sea1", client: mariner)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1" }.count == detailRequests)
        #expect(log.requests.filter { $0.url?.path.hasSuffix("/items") == true }.count == itemRequests + 1)
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.map(\.id) == ["e1", "e2"] && store.hasLoadedEpisodes)
        #expect(store.episodesError == nil && !store.isLoading && !store.authExpired)
    }

    @Test("SeasonDetailStore fences a cancelled first episodes response after switching seasons")
    func seasonCancelledFirstEpisodesFencesOldSeason() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/seasons/sea1":
                return .init(json: seasonDetailJSON("sea1", name: "Season One"))
            case "/api/v1/seasons/sea2":
                return .init(json: seasonDetailJSON("sea2", name: "Season Two"))
            case "/api/v1/seasons/sea1/items":
                return barrier.hold(.init(json: episodesJSON(["old"], total: 1)))
            default:
                return .init(json: episodesJSON(["fresh"], total: 1))
            }
        }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        let oldLoad = Task { await store.load(seasonId: "sea1", client: mariner) }
        await barrier.waitForRequest()
        await store.load(seasonId: "sea2", client: mariner)
        barrier.release()
        oldLoad.cancel()
        await oldLoad.value

        #expect(store.state.value?.season.id == "sea2")
        #expect(store.state.value?.season.name == "Season Two")
        #expect(store.episodes.map(\.id) == ["fresh"] && store.hasLoadedEpisodes)
        #expect(store.episodesError == nil && !store.isLoading && !store.authExpired)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1/items" }.count == 1)
    }

    @Test("SeasonDetailStore retains metadata after a cancelled first episode fetch and reloads explicitly")
    func seasonCancelledFirstEpisodeFetch() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return barrier.hold(.init(json: episodesJSON(["e1"], total: 1)))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        let loadTask = Task { await store.load(seasonId: "sea1", client: mariner) }
        await barrier.waitForRequest()
        loadTask.cancel()
        barrier.release()
        await loadTask.value
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.isEmpty && !store.hasLoadedEpisodes)
        #expect(store.episodesError == nil)
        #expect(!store.isLoading && !store.authExpired)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(json: episodesJSON(["e1", "e2"], total: 2))
        }
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasLoadedEpisodes)
        #expect(store.episodesError == nil)
        #expect(!store.isLoading)
    }

    @Test("SeasonDetailStore preserves loaded content when a refresh fetch is cancelled")
    func seasonCancelledRefreshEpisodes() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                let count = log.requests.filter { $0.url?.path == path }.count
                return .init(json: seasonDetailJSON("sea1", name: count == 1 ? "Season One" : "Season Two"))
            }
            let count = log.requests.filter { $0.url?.path == path }.count
            if count == 1 {
                return .init(json: episodesJSON(["e1"], total: 1))
            }
            return barrier.hold(.init(json: episodesJSON(["e2"], total: 1)))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1"])

        let refresh = Task { await store.load(seasonId: "sea1", client: mariner, force: true) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.state.value?.season.name == "Season One")
        #expect(store.episodes.map(\.id) == ["e1"])
        #expect(store.episodesError == nil)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("SeasonDetailStore retains an episode error when a metadata refresh fails")
    func seasonMetadataRefreshFailureRetainsEpisodeError() async {
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"episodes busy"}"#)
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.isEmpty)
        #expect(store.episodesError == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == nil)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 422, json: #"{"code":"invalid","message":"season busy"}"#)
            }
            return .init(status: 500, json: invalidJSON)
        }
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.isEmpty)
        #expect(store.episodesError == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("SeasonDetailStore retains a pagination error when a metadata refresh fails")
    func seasonMetadataRefreshFailureRetainsPaginationError() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            let count = log.requests.filter { $0.url?.path == path }.count
            if count == 1 {
                return .init(json: episodesJSON(["e1", "e2"], total: 3))
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"page busy"}"#)
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore(pageSize: 2)
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasMore)
        await store.loadMore(client: mariner)
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(status: 422, json: #"{"code":"invalid","message":"season busy"}"#)
            }
            return .init(status: 500, json: invalidJSON)
        }
        await store.load(seasonId: "sea1", client: mariner, force: true)
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.loadMoreError == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("SeasonDetailStore keeps an episode error when an episode retry is cancelled")
    func seasonCancelledEpisodeRetryRetainsError() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            let count = log.requests.filter { $0.url?.path == path }.count
            if count == 1 {
                return .init(status: 422, json: #"{"code":"invalid","message":"episodes busy"}"#)
            }
            return barrier.hold(.init(json: episodesJSON(["e1"], total: 1)))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodesError == AppLanguage.strings.errors.requestRejected)
        #expect(store.episodes.isEmpty)

        let retry = Task { await store.retryEpisodes(client: mariner) }
        await barrier.waitForRequest()
        retry.cancel()
        barrier.release()
        await retry.value
        #expect(store.episodes.isEmpty)
        #expect(store.episodesError == AppLanguage.strings.errors.requestRejected)
        #expect(!store.isLoading)
    }

    @Test("ShowDetailStore resolves the first playable episode and skips missing sources")
    func showFirstPlayableEpisode() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/shows/s1":
                return .init(json: showWithSeasonsJSON("s1", seasonIds: ["sea1", "sea2"]))
            case "/api/v1/seasons/sea1/items":
                return .init(json: episodeItemsJSON([(id: "e0", missing: true)], total: 1))
            case "/api/v1/seasons/sea2/items":
                return .init(json: episodeItemsJSON(
                    [(id: "e1", missing: false), (id: "e2", missing: false)],
                    total: 2
                ))
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        await store.load(showId: "s1", client: client(stub))

        #expect(store.state.value?.show.id == "s1")
        #expect(store.firstPlayableEpisode?.id == "e1")
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
        #expect(log.requests.map { $0.url?.path } == [
            "/api/v1/shows/s1",
            "/api/v1/seasons/sea1/items",
            "/api/v1/seasons/sea2/items",
        ])
        let itemRequestURL = try #require(log.requests.dropFirst().first?.url)
        let itemURL = URLComponents(url: itemRequestURL, resolvingAgainstBaseURL: false)
        #expect(itemURL?.queryItems?.first(where: { $0.name == "limit" })?.value == "100")
    }

    @Test("ShowDetailStore keeps show detail and retries a failed first play lookup")
    func showFirstPlayLookupFailure() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", title: "Harbor Lights", seasonIds: ["sea1"]))
            }
            if path == "/api/v1/seasons/sea1/items" {
                return .init(status: 422, json: #"{"code":"invalid","message":"episodes busy"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)
        await store.load(showId: "s1", client: mariner)

        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.state.value?.seasons.map(\.id) == ["sea1"])
        #expect(store.firstPlayableEpisode == nil)
        #expect(store.episodeLookupFailed)
        #expect(store.errorMessage == nil && !store.authExpired)

        stub.setHandler { request in
            log.append(request)
            if request.url?.path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", title: "Harbor Lights", seasonIds: ["sea1"]))
            }
            return .init(json: episodeItemsJSON([(id: "e1", missing: false)], total: 1))
        }
        await store.load(showId: "s1", client: mariner)
        #expect(store.firstPlayableEpisode?.id == "e1")
        #expect(!store.episodeLookupFailed)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/shows/s1" }.count == 1)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/seasons/sea1/items" }.count == 2)
    }

    @Test("ShowDetailStore preserves the play target on refresh failure and flags lookup expiry")
    func showFirstPlayRefreshAndExpiry() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", title: "Season One", seasonIds: ["sea1"]))
            }
            return .init(json: episodeItemsJSON([(id: "e1", missing: false)], total: 1))
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)
        await store.load(showId: "s1", client: mariner)
        #expect(store.firstPlayableEpisode?.id == "e1")

        stub.setHandler { request in
            if request.url?.path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", title: "Season Fresh", seasonIds: ["sea1"]))
            }
            return .init(status: 503, json: #"{"code":"unavailable","message":"episodes busy"}"#)
        }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Season Fresh")
        #expect(store.firstPlayableEpisode?.id == "e1")
        #expect(store.episodeLookupFailed)
        #expect(store.errorMessage == nil && !store.authExpired)

        stub.setHandler { request in
            if request.url?.path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", title: "Season Fresh", seasonIds: ["sea1"]))
            }
            return .init(status: 401, json: unauthorizedJSON)
        }
        await store.load(showId: "s1", client: mariner, force: true)
        #expect(store.state.value?.show.displayTitle == "Season Fresh")
        #expect(store.firstPlayableEpisode?.id == "e1")
        #expect(store.authExpired)
        #expect(!store.episodeLookupFailed)
        #expect(store.errorMessage == nil)
    }

    @Test("ShowDetailStore pages past missing episodes in a long season")
    func showFirstPlayablePagesLongSeason() async {
        let log = RequestLog()
        let itemPath = "/api/v1/seasons/sea1/items"
        let missing = (1...100).map { (id: "missing-\($0)", missing: true) }
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", seasonIds: ["sea1"]))
            }
            if path == itemPath {
                switch queryOffset(request) {
                case 0:
                    return .init(json: episodePageJSON(
                        offset: 0,
                        total: 101,
                        episodes: missing
                    ))
                case 100:
                    return .init(json: episodePageJSON(
                        offset: 100,
                        total: 101,
                        episodes: [(id: "e101", missing: false)]
                    ))
                default:
                    return .init(status: 422, json: invalidJSON)
                }
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        await store.load(showId: "s1", client: client(stub))

        #expect(store.state.value?.show.id == "s1")
        #expect(store.state.value?.seasons.map(\.id) == ["sea1"])
        #expect(store.firstPlayableEpisode?.id == "e101")
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
        let itemRequests = log.requests.filter { $0.url?.path == itemPath }
        #expect(itemRequests.map(queryOffset) == [0, 100])
        #expect(itemRequests.allSatisfy { request in
            guard let url = request.url,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { return false }
            return components.queryItems?.first(where: { $0.name == "limit" })?.value == "100"
        })
    }

    @Test("ShowDetailStore keeps detail and retries a failed later episode page")
    func showFirstPlayableLaterPageFailure() async {
        let log = RequestLog()
        let itemPath = "/api/v1/seasons/sea1/items"
        let missing = (1...100).map { (id: "missing-\($0)", missing: true) }
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", title: "Harbor Lights", seasonIds: ["sea1"]))
            }
            if path == itemPath {
                let offset = queryOffset(request)
                if offset == 0 {
                    return .init(json: episodePageJSON(
                        offset: 0,
                        total: 101,
                        episodes: missing
                    ))
                }
                if offset == 100 {
                    let attempt = log.requests.filter {
                        $0.url?.path == itemPath && queryOffset($0) == 100
                    }.count
                    if attempt == 1 {
                        return .init(status: 422, json: #"{"code":"invalid","message":"episodes busy"}"#)
                    }
                    return .init(json: episodePageJSON(
                        offset: 100,
                        total: 101,
                        episodes: [(id: "e101", missing: false)]
                    ))
                }
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)
        await store.load(showId: "s1", client: mariner)

        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.state.value?.seasons.map(\.id) == ["sea1"])
        #expect(store.firstPlayableEpisode == nil)
        #expect(store.episodeLookupFailed)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
        #expect(log.requests.filter { $0.url?.path == itemPath }.map(queryOffset) == [0, 100])

        await store.load(showId: "s1", client: mariner)
        #expect(store.state.value?.show.displayTitle == "Harbor Lights")
        #expect(store.firstPlayableEpisode?.id == "e101")
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(log.requests.filter { $0.url?.path == "/api/v1/shows/s1" }.count == 1)
        #expect(log.requests.filter { $0.url?.path == itemPath }.map(queryOffset) == [0, 100, 0, 100])

        let itemRequests = log.requests.filter { $0.url?.path == itemPath }.count
        await store.load(showId: "s1", client: mariner)
        #expect(log.requests.filter { $0.url?.path == itemPath }.count == itemRequests)
        #expect(store.firstPlayableEpisode?.id == "e101")
    }

    @Test("ShowDetailStore dedupes repeated loads while the episode lookup is in flight")
    func showRepeatedLoadWhileLookupInFlight() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let itemPath = "/api/v1/seasons/sea1/items"
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", seasonIds: ["sea1"]))
            }
            if path == itemPath {
                let count = log.requests.filter { $0.url?.path == itemPath }.count
                if count == 1 {
                    return barrier.hold(.init(json: episodePageJSON(
                        offset: 0,
                        total: 1,
                        episodes: [(id: "e1", missing: false)]
                    )))
                }
                return .init(json: episodePageJSON(
                    offset: 0,
                    total: 1,
                    episodes: [(id: "e2", missing: false)]
                ))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)
        let firstLoad = Task { await store.load(showId: "s1", client: mariner) }
        await barrier.waitForRequest()
        #expect(store.state.value?.show.id == "s1")
        #expect(store.firstPlayableEpisode == nil)
        #expect(log.requests.filter { $0.url?.path == itemPath }.count == 1)

        await store.load(showId: "s1", client: mariner)
        #expect(log.requests.filter { $0.url?.path == itemPath }.count == 1)
        #expect(store.firstPlayableEpisode == nil)

        barrier.release()
        await firstLoad.value
        #expect(store.state.value?.show.id == "s1")
        #expect(store.firstPlayableEpisode?.id == "e1")
        #expect(log.requests.filter { $0.url?.path == itemPath }.count == 1)
        #expect(store.errorMessage == nil && !store.authExpired)
    }

    @Test("Cancelled episode lookup can retry and successful exhaustion stays settled")
    func showEpisodeCancellationAndExhaustion() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/shows/s1" {
                return .init(json: showWithSeasonsJSON("s1", seasonIds: ["sea1"]))
            }
            if log.requests.count == 2 {
                return barrier.hold(.init(status: 422, json: "{}"))
            }
            return .init(json: episodeItemsJSON([(id: "gone", missing: true)], total: 1))
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)
        let task = Task { await store.load(showId: "s1", client: mariner) }
        await barrier.waitForRequest()
        task.cancel()
        barrier.release()
        await task.value
        #expect(!store.episodeLookupFailed)
        await store.load(showId: "s1", client: mariner)
        await store.load(showId: "s1", client: mariner)
        #expect(!store.episodeLookupFailed && store.firstPlayableEpisode == nil)
        #expect(log.requests.count == 3)
    }

    @Test("ShowDetailStore ignores a superseded first play lookup", arguments: [false, true])
    func showStaleFirstPlayLookup(fails: Bool) async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/old" {
                return .init(json: showWithSeasonsJSON("old", seasonIds: ["sea-old"]))
            }
            if path == "/api/v1/shows/new" {
                return .init(json: showWithSeasonsJSON("new", seasonIds: ["sea-new"]))
            }
            if path == "/api/v1/seasons/sea-old/items" {
                if fails { return barrier.hold(.init(status: 422, json: "{}")) }
                return barrier.hold(.init(json: episodeItemsJSON([(id: "e-old", missing: false)], total: 1)))
            }
            if path == "/api/v1/seasons/sea-new/items" {
                return .init(json: episodeItemsJSON([(id: "e-new", missing: false)], total: 1))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = ShowDetailStore()
        let mariner = client(stub)
        let oldLoad = Task { await store.load(showId: "old", client: mariner) }
        await barrier.waitForRequest()
        await store.load(showId: "new", client: mariner)
        #expect(store.state.value?.show.id == "new")
        #expect(store.firstPlayableEpisode?.id == "e-new")

        barrier.release()
        await oldLoad.value
        #expect(store.state.value?.show.id == "new")
        #expect(!store.episodeLookupFailed)
        #expect(store.firstPlayableEpisode?.id == "e-new")
        #expect(!store.authExpired && store.errorMessage == nil)
    }

    @Test("SeasonDetailStore exposes the first playable episode and loaded episode count")
    func seasonPlayableEpisodeAndCount() async {
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            if path == "/api/v1/seasons/sea2" {
                return .init(json: seasonDetailJSON("sea2", name: "Season Two"))
            }
            return .init(json: episodeItemsJSON(
                [(id: "e1", missing: true), (id: "e2", missing: false)],
                total: 5
            ))
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        let mariner = client(stub)
        #expect(store.episodeCount == nil)
        #expect(store.firstPlayableEpisode == nil)

        await store.load(seasonId: "sea1", client: mariner)
        #expect(store.episodeCount == 5)
        #expect(store.firstPlayableEpisode?.id == "e2")

        await store.load(seasonId: "sea2", client: mariner)
        #expect(store.episodeCount == 5)
        #expect(store.firstPlayableEpisode?.id == "e2")
    }

    @Test("SeasonDetailStore hides the episode count when the first page fails")
    func seasonEpisodeCountFailure() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/seasons/sea1" {
                return .init(json: seasonDetailJSON("sea1"))
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"episodes busy"}"#)
        }
        defer { stub.invalidate() }
        let store = SeasonDetailStore()
        await store.load(seasonId: "sea1", client: client(stub))
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodeCount == nil)
        #expect(store.firstPlayableEpisode == nil)
        #expect(store.episodesError == AppLanguage.strings.errors.requestRejected)
    }
}
