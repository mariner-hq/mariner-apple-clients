import Foundation
import Testing
@testable import MarinerKit

@Suite("Stores")
@MainActor
struct StoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    @Test("BrowseStore applies filters and encodes the filter tree")
    func browseStoreFilter() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}}],"total":1,"offset":0,"limit":40,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }

        let store = BrowseStore(scope: .library(id: "lib"))
        await store.load(client: client(stub))
        #expect(store.filter.isEmpty)
        await store.setFilter(BrowseFilter(kind: "movie", watched: true), client: client(stub))
        #expect(store.filter.kind == "movie")
        #expect(store.items.map(\.id) == ["m1"])

        let last = try #require(log.requests.last)
        let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(last)) as? [String: Any])
        let filter = try #require(body["filter"] as? [String: Any])
        #expect(filter["kind"] as? String == "group")
        let children = try #require(filter["children"] as? [[String: Any]])
        #expect(children.count == 2)

        await store.setFilter(BrowseFilter(), client: client(stub))
        let cleared = try #require(log.requests.last)
        let clearedBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(cleared)) as? [String: Any])
        #expect(clearedBody["filter"] == nil)
    }

    @Test("BrowseStore paginates, dedupes and resets on sort change")
    func browseStorePagination() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let sorts = body?["sorts"] as? [String] ?? []
            let cursor = body?["cursor"] as? String
            let offset = body?["offset"] as? Int

            if sorts == ["rating_desc"] {
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m9","library_id":"lib","title":"Rated","favorited":false}}],"total":1,"offset":0,"limit":2,"next_cursor":null}"#)
            }
            if cursor == "c2" {
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Two","favorited":false}},{"kind":"movie","item":{"id":"m3","library_id":"lib","title":"Three","favorited":false}}],"total":4,"offset":0,"limit":2,"next_cursor":null}"#)
            }
            if offset == 3 {
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m4","library_id":"lib","title":"Four","favorited":false}}],"total":4,"offset":3,"limit":2,"next_cursor":null}"#)
            }
            return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}},{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Two","favorited":false}}],"total":4,"offset":0,"limit":2,"next_cursor":"c2"}"#)
        }
        defer { stub.invalidate() }

        let store = BrowseStore(scope: .library(id: "lib"), sort: .titleAsc, pageSize: 2)
        await store.load(client: client(stub))
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.total == 4)
        #expect(store.nextCursor == "c2")
        #expect(store.hasMore)
        #expect(store.itemCountLabel == "4 titles")

        await store.loadMore(client: client(stub))
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(store.nextCursor == nil)
        #expect(store.hasMore)

        await store.loadMore(client: client(stub))
        #expect(store.items.map(\.id) == ["m1", "m2", "m3", "m4"])
        #expect(!store.hasMore)

        await store.setSort(.ratingDesc, client: client(stub))
        #expect(store.sort == .ratingDesc)
        #expect(store.items.map(\.id) == ["m9"])
        #expect(store.total == 1)
        #expect(!store.hasMore)

        let requests = log.requests
        #expect(requests.count == 4)
        let secondBody = (try JSONSerialization.jsonObject(with: requestBodyData(requests[1]))) as? [String: Any]
        #expect(secondBody?["cursor"] as? String == "c2")
        let thirdBody = (try JSONSerialization.jsonObject(with: requestBodyData(requests[2]))) as? [String: Any]
        #expect(thirdBody?["offset"] as? Int == 3)
        let fourthBody = (try JSONSerialization.jsonObject(with: requestBodyData(requests[3]))) as? [String: Any]
        #expect(fourthBody?["sorts"] as? [String] == ["rating_desc"])
    }

    @Test("ItemDetailStore toggles favorites and rolls back on failure")
    func itemDetailFavorite() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.httpMethod {
            case "GET":
                return .init(json: #"{"id":"m1","library_id":"lib","title":"Blue Hour","favorited":false}"#)
            case "PUT":
                let putCount = log.requests.filter { $0.httpMethod == "PUT" }.count
                if putCount == 1 {
                    return .init(status: 500, json: #"{"code":"internal_error","message":"server exploded"}"#)
                }
                return .init(status: 204, headers: [:], body: Data())
            default:
                return .init(status: 204, headers: [:], body: Data())
            }
        }
        defer { stub.invalidate() }

        let store = ItemDetailStore()
        await store.load(itemId: "m1", client: client(stub))
        #expect(store.state.value?.id == "m1")
        #expect(!store.isFavorite)

        await store.toggleFavorite(client: client(stub))
        #expect(!store.isFavorite)
        #expect(store.favoriteError == AppLanguage.strings.errors.serverFailure)
        #expect(!store.isUpdatingFavorite)

        store.clearFavoriteError()
        #expect(store.favoriteError == nil)
        await store.toggleFavorite(client: client(stub))
        #expect(store.isFavorite)
        #expect(store.favoriteError == nil)

        await store.toggleFavorite(client: client(stub))
        #expect(!store.isFavorite)
        #expect(log.requests.compactMap(\.httpMethod) == ["GET", "GET", "PUT", "PUT", "DELETE"])
    }

    @Test("ItemDetailStore flags expired sessions")
    func itemDetailAuthExpiry() async {
        let stub = StubSession { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#)
        }
        defer { stub.invalidate() }

        let store = ItemDetailStore()
        await store.load(itemId: "m1", client: client(stub))
        #expect(store.authExpired)
        #expect(store.state.value == nil)
    }

    @Test("SeasonDetailStore pages episodes by offset")
    func seasonDetailPagination() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: """
                {"season":{"id":"sea1","show_id":"s1","season_number":1,"name":"Arrival"},"show":{"id":"s1","title":"Harbor Lights"},"cast":[],"crew":[],"trailers":[],"genres":[]}
                """)
            }
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let offset = components?.queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                return .init(json: #"{"items":[{"id":"e1","library_id":"lib","title":"One","episode_number":1,"favorited":false},{"id":"e2","library_id":"lib","title":"Two","episode_number":2,"favorited":false}],"total":3,"offset":0,"limit":2,"next_cursor":null}"#)
            }
            return .init(json: #"{"items":[{"id":"e3","library_id":"lib","title":"Three","episode_number":3,"favorited":false}],"total":3,"offset":2,"limit":2,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }

        let store = SeasonDetailStore(pageSize: 2)
        await store.load(seasonId: "sea1", client: client(stub))
        #expect(store.state.value?.season.id == "sea1")
        #expect(store.episodes.map(\.id) == ["e1", "e2"])
        #expect(store.hasMore)

        await store.loadMore(client: client(stub))
        #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])
        #expect(!store.hasMore)
        #expect(log.requests.count == 3)
    }

    @Test("SearchStore, PeopleStore and FavoritesStore load and paginate")
    func discoveryStores() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/search" {
                let offset = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
                if offset == "1" {
                    return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Second","favorited":false}}],"people":[],"suggestion":null,"total":2,"offset":1,"limit":20}"#)
                }
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"First","favorited":false}}],"people":[],"suggestion":"first","total":2,"offset":0,"limit":20}"#)
            }
            if path == "/api/v1/people" {
                return .init(json: #"{"people":[{"id":"p1","name":"A. Actor","credit_count":3,"created_at":1,"updated_at":2}],"total":1,"offset":0,"limit":40}"#)
            }
            if path == "/api/v1/browse/favorites" {
                return .init(json: #"{"items":[{"id":"m1","library_id":"lib","title":"Blue Hour","favorited":true}],"total":1,"offset":0,"limit":40,"next_cursor":null}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let search = SearchStore()
        await search.search(query: "first", type: nil, client: client(stub))
        #expect(search.results?.items.map(\.id) == ["m1"])
        #expect(search.results?.suggestion == "first")
        #expect(search.hasMore)
        await search.loadMore(type: nil, client: client(stub))
        #expect(search.results?.items.map(\.id) == ["m1", "m2"])
        #expect(!search.hasMore)

        let people = PeopleStore()
        await people.load(client: client(stub))
        #expect(people.people.map(\.id) == ["p1"])
        #expect(!people.hasMore)

        let favorites = FavoritesStore()
        await favorites.load(client: client(stub))
        #expect(favorites.items.map(\.id) == ["m1"])
        #expect(!favorites.hasMore)
    }

    @Test("PreferencesStore loads, updates and resets profile preferences")
    func preferencesStore() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/preferences" {
                return .init(json: #"{"preferences":[{"key":"playback.next_up_wait","value":10,"source":"default","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":30},{"key":"onboarding.tour_completed","value":false,"source":"default","kind":"bool","section":"onboarding","options":[],"hidden":true}]}"#)
            }
            if path == "/api/v1/me/preferences/playback.next_up_wait" {
                if request.httpMethod == "PUT" {
                    return .init(json: #"{"key":"playback.next_up_wait","value":20,"source":"profile","applied":true}"#)
                }
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = PreferencesStore()
        await store.load(client: client(stub))
        #expect(store.visiblePreferences.map(\.key) == ["playback.next_up_wait"])
        let pref = try #require(store.visiblePreferences.first)
        #expect(pref.min == 0)
        #expect(pref.max == 30)
        #expect(pref.intValue == 10)

        await store.set(pref, value: .number(20), client: client(stub))
        #expect(store.visiblePreferences.first?.intValue == 20)
        #expect(store.visiblePreferences.first?.source == "profile")

        await store.reset(pref, client: client(stub))
        let delete = try #require(log.requests.first(where: { $0.httpMethod == "DELETE" }))
        #expect(delete.url?.path == "/api/v1/me/preferences/playback.next_up_wait")
        #expect(store.visiblePreferences.first?.intValue == 10)
    }

    @Test("DownloadsStore lists, saves and deletes prepared copies")
    func downloadsStore() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-downloads-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/downloads" {
                return .init(json: #"[{"id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"ready","tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac","estimated_bytes":10,"file_size":5,"created_at":1700000000}]"#)
            }
            if path == "/api/v1/downloads/d1/file" {
                return .init(status: 200, headers: ["Content-Type": "video/mp4"], body: Data("video".utf8))
            }
            if path == "/api/v1/downloads/d1", request.httpMethod == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/items/m2/download" {
                return .init(status: 202, json: #"{"id":"d2","user_id":"u1","media_item_id":"m2","title":"Dune","status":"queued","tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac","estimated_bytes":10,"created_at":1700000100}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = DownloadsStore(directory: directory)
        await store.load(client: client(stub))
        #expect(store.items.map(\.id) == ["d1"])
        for _ in 0..<200 where store.localURL(for: "m1") == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let local = try #require(store.localURL(for: "m1"))
        #expect(try String(contentsOf: local, encoding: .utf8) == "video")
        #expect(OfflineDownloads.localTitle(forItemId: "m1", in: directory) == "Arrival")
        #expect(store.hasActiveDownloads == false)

        let created = await store.startDownload(
            itemId: "m2",
            title: "Dune",
            tier: "720p",
            videoCodec: "h264",
            client: client(stub)
        )
        #expect(created?.id == "d2")
        #expect(store.items.first?.id == "d2")
        #expect(store.hasActiveDownloads)

        let ready = try #require(store.items.first { $0.id == "d1" })
        await store.delete(ready, client: client(stub))
        #expect(store.items.contains { $0.id == "d1" } == false)
        #expect(store.localURL(for: "m1") == nil)
        let delete = try #require(log.requests.first(where: { $0.httpMethod == "DELETE" }))
        #expect(delete.url?.path == "/api/v1/downloads/d1")

        #expect(await store.clearLocalCopies().value)
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

}
