import Foundation
import Testing
@testable import MarinerKit

extension NetworkTests {
    @Suite("Stores")
    @MainActor
    struct StoreTests {
        private let baseURL = URL(string: "http://mariner.test:7797")!

        private func client() -> MarinerClient {
            MarinerClient(baseURL: baseURL, token: "token", session: makeStubURLSession())
        }

        @Test("BrowseStore applies filters and encodes the filter tree")
        func browseStoreFilter() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}}],"total":1,"offset":0,"limit":40,"next_cursor":null}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let store = BrowseStore(scope: .library(id: "lib"))
            await store.load(client: client())
            #expect(store.filter.isEmpty)
            await store.setFilter(BrowseFilter(kind: "movie", watched: true), client: client())
            #expect(store.filter.kind == "movie")
            #expect(store.items.map(\.id) == ["m1"])

            let last = try #require(log.requests.last)
            let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(last)) as? [String: Any])
            let filter = try #require(body["filter"] as? [String: Any])
            #expect(filter["kind"] as? String == "group")
            let children = try #require(filter["children"] as? [[String: Any]])
            #expect(children.count == 2)

            await store.setFilter(BrowseFilter(), client: client())
            let cleared = try #require(log.requests.last)
            let clearedBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(cleared)) as? [String: Any])
            #expect(clearedBody["filter"] == nil)
        }

        @Test("BrowseStore paginates, dedupes and resets on sort change")
        func browseStorePagination() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let store = BrowseStore(scope: .library(id: "lib"), sort: .titleAsc, pageSize: 2)
            await store.load(client: client())
            #expect(store.items.map(\.id) == ["m1", "m2"])
            #expect(store.total == 4)
            #expect(store.nextCursor == "c2")
            #expect(store.hasMore)
            #expect(store.itemCountLabel == "4 titles")

            await store.loadMore(client: client())
            #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
            #expect(store.nextCursor == nil)
            #expect(store.hasMore)

            await store.loadMore(client: client())
            #expect(store.items.map(\.id) == ["m1", "m2", "m3", "m4"])
            #expect(!store.hasMore)

            await store.setSort(.ratingDesc, client: client())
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
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let store = ItemDetailStore()
            await store.load(itemId: "m1", client: client())
            #expect(store.state.value?.id == "m1")
            #expect(!store.isFavorite)

            await store.toggleFavorite(client: client())
            #expect(!store.isFavorite)
            #expect(store.favoriteError == "server exploded")
            #expect(!store.isUpdatingFavorite)

            store.clearFavoriteError()
            #expect(store.favoriteError == nil)
            await store.toggleFavorite(client: client())
            #expect(store.isFavorite)
            #expect(store.favoriteError == nil)

            await store.toggleFavorite(client: client())
            #expect(!store.isFavorite)
            #expect(log.requests.compactMap(\.httpMethod) == ["GET", "GET", "PUT", "PUT", "DELETE"])
        }

        @Test("ItemDetailStore flags expired sessions")
        func itemDetailAuthExpiry() async {
            MockURLProtocol.setHandler { _ in
                .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let store = ItemDetailStore()
            await store.load(itemId: "m1", client: client())
            #expect(store.authExpired)
            #expect(store.state.value == nil)
        }

        @Test("SeasonDetailStore pages episodes by offset")
        func seasonDetailPagination() async {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let store = SeasonDetailStore(pageSize: 2)
            await store.load(seasonId: "sea1", client: client())
            #expect(store.state.value?.season.id == "sea1")
            #expect(store.episodes.map(\.id) == ["e1", "e2"])
            #expect(store.hasMore)

            await store.loadMore(client: client())
            #expect(store.episodes.map(\.id) == ["e1", "e2", "e3"])
            #expect(!store.hasMore)
            #expect(log.requests.count == 3)
        }

        @Test("SearchStore, PeopleStore and FavoritesStore load and paginate")
        func discoveryStores() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let search = SearchStore()
            await search.search(query: "first", type: nil, client: client())
            #expect(search.results?.items.map(\.id) == ["m1"])
            #expect(search.results?.suggestion == "first")
            #expect(search.hasMore)
            await search.loadMore(type: nil, client: client())
            #expect(search.results?.items.map(\.id) == ["m1", "m2"])
            #expect(!search.hasMore)

            let people = PeopleStore()
            await people.load(client: client())
            #expect(people.people.map(\.id) == ["p1"])
            #expect(!people.hasMore)

            let favorites = FavoritesStore()
            await favorites.load(client: client())
            #expect(favorites.items.map(\.id) == ["m1"])
            #expect(!favorites.hasMore)
        }

        @Test("PreferencesStore loads, updates and resets profile preferences")
        func preferencesStore() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let store = PreferencesStore()
            await store.load(client: client())
            #expect(store.visiblePreferences.map(\.key) == ["playback.next_up_wait"])
            let pref = try #require(store.visiblePreferences.first)
            #expect(pref.min == 0)
            #expect(pref.max == 30)
            #expect(pref.intValue == 10)

            await store.set(pref, value: .number(20), client: client())
            #expect(store.visiblePreferences.first?.intValue == 20)
            #expect(store.visiblePreferences.first?.source == "profile")

            await store.reset(pref, client: client())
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
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let store = DownloadsStore(directory: directory)
            await store.load(client: client())
            #expect(store.items.map(\.id) == ["d1"])
            let local = try #require(store.localURL(for: "m1"))
            #expect(try String(contentsOf: local, encoding: .utf8) == "video")
            #expect(OfflineDownloads.localTitle(forItemId: "m1", in: directory) == "Arrival")
            #expect(store.hasActiveDownloads == false)

            let created = await store.startDownload(
                itemId: "m2",
                title: "Dune",
                tier: "720p",
                videoCodec: "h264",
                client: client()
            )
            #expect(created?.id == "d2")
            #expect(store.items.first?.id == "d2")
            #expect(store.hasActiveDownloads)

            let ready = try #require(store.items.first { $0.id == "d1" })
            await store.delete(ready, client: client())
            #expect(store.items.contains { $0.id == "d1" } == false)
            #expect(store.localURL(for: "m1") == nil)
            let delete = try #require(log.requests.first(where: { $0.httpMethod == "DELETE" }))
            #expect(delete.url?.path == "/api/v1/downloads/d1")

            store.clearLocalCopies()
            #expect(store.items.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }

        @Test("PartiesStore creates, joins, starts and leaves a lobby")
        func partiesStore() async throws {
            let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
            let live = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":{"playing":true,"position_seconds":0,"session":{"session_id":"hs1","session_start_seconds":0,"tier_names":["1080p"],"subtitle_track_id":null}}}"#
            MockURLProtocol.setHandler { request in
                let path = request.url?.path ?? ""
                if path.hasSuffix("/start") { return .init(json: live) }
                if path == "/api/v1/parties/p1/leave" { return .init(status: 204, headers: [:], body: Data()) }
                return .init(json: lobby)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let store = PartiesStore()
            let created = await store.create(itemId: "m1", client: client())
            #expect(created?.id == "p1")
            #expect(store.summaries.first?.id == "p1")
            await store.setReady(id: "p1", ready: true, client: client())
            #expect(store.detail?.seats.first?.ready == true)
            await store.start(id: "p1", client: client())
            #expect(store.detail?.isLive == true)
            #expect(store.detail?.transport?.session?.sessionId == "hs1")
            await store.leave(id: "p1", client: client())
            #expect(store.detail == nil)
        }

        @Test("HomeStore loads, keeps the previous feed on refresh failure and flags auth expiry")
        func homeStore() async throws {
            let log = RequestLog()
            let homeJSON = #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}"#
            MockURLProtocol.setHandler { request in
                log.append(request)
                if request.url?.path == "/api/v1/home" {
                    return .init(json: homeJSON)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let store = HomeStore()
            await store.load(client: client())
            if case .loaded = store.state {
                #expect(store.authExpired == false)
            } else {
                Issue.record("expected loaded home feed")
            }

            MockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
            await store.refresh(client: client())
            if case .loaded = store.state {
                #expect(store.authExpired == false)
            } else {
                Issue.record("expected cached feed to survive a transient refresh failure")
            }

            MockURLProtocol.setHandler { _ in
                .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            await store.refresh(client: client())
            #expect(store.authExpired)
        }

        @Test("AccountStore handles profile, password, PIN and stats flows")
        func accountStore() async throws {
            let profileJSON = #"{"id":"p1","display_name":"Nour Updated","kind":"standard"}"#
            MockURLProtocol.setHandler { request in
                let path = request.url?.path ?? ""
                if path == "/api/v1/me/stats" {
                    return .init(json: #"{"total_watched_seconds":60,"total_completed_items":1,"total_plays":2,"monthly":[]}"#)
                }
                if path == "/api/v1/me/profile" { return .init(json: profileJSON) }
                if path == "/api/v1/me/password" { return .init(json: #"{"status":"password_changed"}"#) }
                if path == "/api/v1/auth/pin-override" {
                    let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
                    if body?["pin"] as? String == "1234" {
                        return .init(status: 200, headers: [:], body: Data())
                    }
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"incorrect PIN"}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let store = AccountStore()
            await store.loadStats(client: client())
            #expect(store.stats?.totalPlays == 2)

            let profile = await store.saveProfile(displayName: " Nour Updated ", avatarKey: "38", client: client())
            #expect(profile?.displayName == "Nour Updated")
            #expect(store.profileError == nil)

            let changed = await store.changePassword(currentPassword: "old", newPassword: "new-password", client: client())
            #expect(changed)
            #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)

            let wrong = await store.unlockRestrictedContent(pin: "9999", client: client())
            #expect(!wrong)
            #expect(store.pinError == AppStrings.english.account.pinError)
            #expect(!store.authExpired)

            let unlocked = await store.unlockRestrictedContent(pin: "1234", client: client())
            #expect(unlocked)
            #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
        }

        @Test("CollectionsStore handles membership toggles, creation and deletion")
        func collectionsStoreMutations() async throws {
            let createdJSON = #"{"id":"c2","name":"New","item_count":0,"created_at":1,"updated_at":2}"#
            MockURLProtocol.setHandler { request in
                let path = request.url?.path ?? ""
                if path == "/api/v1/collections" && request.httpMethod == "POST" {
                    return .init(status: 201, json: createdJSON)
                }
                if path == "/api/v1/collections/c1/items" || path.hasPrefix("/api/v1/collections/c2/items") {
                    return .init(status: 204, headers: [:], body: Data())
                }
                if path.hasPrefix("/api/v1/collections/c1/items/") {
                    return .init(status: 204, headers: [:], body: Data())
                }
                if path == "/api/v1/collections/c1" && request.httpMethod == "DELETE" {
                    return .init(status: 204, headers: [:], body: Data())
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let store = CollectionsStore()
            let collection = CollectionSummary(id: "c1", name: "Comfort", itemCount: 1, containsTarget: false)
            let added = await store.toggle(target: .item("m1"), collection: collection, client: client())
            #expect(added)
            #expect(store.errorMessage == nil)
            let removed = await store.toggle(
                target: .show("s1"),
                collection: CollectionSummary(id: "c1", name: "Comfort", itemCount: 1, containsTarget: true),
                client: client()
            )
            #expect(removed)
            let created = await store.createAndAdd(name: "New", target: .show("s1"), client: client())
            #expect(created?.id == "c2")
            let deleted = await store.delete(id: "c1", client: client())
            #expect(deleted)
        }

        @Test("Smart playlist stores list, save, page and delete")
        func smartPlaylistStores() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/smart-playlists" {
                    if request.httpMethod == "POST" {
                        return .init(status: 201, json: #"{"id":"sp1","name":"Recent","rules":null,"sorts":null,"created_at":1,"updated_at":2}"#)
                    }
                    return .init(json: #"[{"id":"sp1","name":"Recent","rules":null,"sorts":null,"created_at":1,"updated_at":2}]"#)
                }
                if path == "/api/v1/smart-playlists/sp1" {
                    if request.httpMethod == "DELETE" {
                        return .init(status: 204, headers: [:], body: Data())
                    }
                    return .init(json: #"{"id":"sp1","name":"Renamed","rules":null,"sorts":null,"created_at":1,"updated_at":2}"#)
                }
                if path == "/api/v1/smart-playlists/sp1/items" {
                    let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let offset = Int(query.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
                    if offset == 0 {
                        return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}}],"total":2,"offset":0,"limit":1,"next_cursor":null}"#)
                    }
                    return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Two","favorited":false}}],"total":2,"offset":1,"limit":1,"next_cursor":null}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let listStore = SmartPlaylistsStore()
            await listStore.load(client: client())
            #expect(listStore.playlists.map(\.id) == ["sp1"])
            let created = await listStore.save(
                editing: nil,
                name: "Recent",
                rules: nil,
                sorts: ["added_desc"],
                client: client()
            )
            #expect(created?.id == "sp1")
            let renamed = await listStore.save(
                editing: SmartPlaylist(id: "sp1", name: "Recent", rules: .null, sorts: nil),
                name: "Renamed",
                rules: .null,
                sorts: [],
                client: client()
            )
            #expect(renamed?.name == "Renamed")

            let detail = SmartPlaylistDetailStore(playlistId: "sp1")
            await detail.load(client: client())
            #expect(detail.items.map(\.id) == ["m1"])
            #expect(detail.playlist?.name == "Recent")
            #expect(detail.hasMore)
            await detail.loadMore(client: client())
            #expect(detail.items.map(\.id) == ["m1", "m2"])
            #expect(!detail.hasMore)

            let deleted = await listStore.delete(id: "sp1", client: client())
            #expect(deleted)
            #expect(listStore.playlists.isEmpty)
            let detailDeleted = await detail.delete(client: client())
            #expect(detailDeleted)
        }

        @Test("Supporting stores load read-only resources and device actions")
        func supportingStores() async throws {
            let devicesJSON = #"[{"id":"d1","kind":"web","name":"TV","platform":"iOS","active_session_count":1,"session_count":1,"last_seen_at":1700000000,"user_id":"u1"}]"#
            let optionsJSON = #"{"tiers":[{"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}],"codecs":[{"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}],"original":null}"#
            MockURLProtocol.setHandler { request in
                let path = request.url?.path ?? ""
                if path == "/api/v1/me/devices" { return .init(json: devicesJSON) }
                if path.hasPrefix("/api/v1/me/devices/d1") { return .init(status: 204, headers: [:], body: Data()) }
                if path == "/api/v1/items/m1/download/options" { return .init(json: optionsJSON) }
                if path == "/api/v1/genres" {
                    return .init(json: #"[{"id":"g1","name":"Drama","item_count":3}]"#)
                }
                if path == "/api/v1/people/p1" {
                    return .init(json: #"{"id":"p1","name":"Ada","credit_count":2}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let devices = DevicesStore()
            await devices.load(client: client())
            #expect(devices.devices.first?.displayName == "TV")
            let renamed = await devices.rename(id: "d1", name: "Living room", client: client())
            #expect(renamed)
            let merged = await devices.merge(id: "d1", into: "d2", client: client())
            #expect(merged)
            let revoked = await devices.revoke(id: "d1", client: client())
            #expect(revoked)

            let options = DownloadOptionsStore()
            await options.load(itemId: "m1", client: client())
            #expect(options.options?.tiers.first?.name == "720p")

            let genres = GenresStore()
            await genres.load(client: client())
            #expect(genres.genres.first?.name == "Drama")

            let person = PersonDetailStore()
            await person.load(personId: "p1", client: client())
            #expect(person.person?.name == "Ada")
        }

        @Test("Activity, onboarding and show detail stores handle their contracts")
        func remainingStores() async throws {
            let showJSON = """
            {"show":{"id":"s1","library_id":"lib","title":"Harbor Lights","year":2023,"content_rating":"TV-14","status":"Returning Series","original_network":"Mariner TV","average_runtime":45},
             "seasons":[],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[]}
            """
            MockURLProtocol.setHandler { request in
                let path = request.url?.path ?? ""
                if path == "/api/v1/shows/s1" { return .init(json: showJSON) }
                if path == "/api/v1/activity-feed" {
                    let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let page = query.first(where: { $0.name == "page" })?.value ?? "0"
                    if page == "1" {
                        return .init(json: #"{"items":[{"id":"a2","event_name":"playback.finished","event_data":{},"created_at":1700000100}],"total":2}"#)
                    }
                    return .init(json: #"{"items":[{"id":"a1","event_name":"library.scanned","event_data":{},"created_at":1700000000}],"total":2}"#)
                }
                if path == "/api/v1/me/preferences" {
                    return .init(json: #"{"preferences":[{"key":"onboarding.tour_completed","value":false,"source":"default","kind":"bool","section":"onboarding","options":[],"hidden":true}]}"#)
                }
                if path == "/api/v1/me/preferences/onboarding.tour_completed" {
                    return .init(json: #"{"key":"onboarding.tour_completed","value":true,"source":"profile","applied":true}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let activity = ActivityStore(perPage: 1)
            await activity.load(client: client())
            #expect(activity.entries.map(\.id) == ["a1"])
            #expect(activity.hasMore)
            await activity.loadMore(client: client())
            #expect(activity.entries.map(\.id) == ["a1", "a2"])
            #expect(!activity.hasMore)

            let onboarding = OnboardingStore()
            await onboarding.load(client: client())
            #expect(onboarding.shouldShowTour)
            await onboarding.complete(client: client())
            #expect(!onboarding.shouldShowTour)

            let show = ShowDetailStore()
            await show.load(showId: "s1", client: client())
            #expect(show.state.value?.show.displayTitle == "Harbor Lights")
        }

        @Test("PlaybackProgressRecorder throttles and persists final progress")
        func progressRecorder() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                if request.url?.path == "/api/v1/items/m1/playback-state" {
                    return .init(status: 204, headers: [:], body: Data())
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let recorder = PlaybackProgressRecorder()
            let first = recorder.recordIfNeeded(
                client: client(),
                itemId: "m1",
                position: 10,
                duration: 100,
                onUnauthorized: {}
            )
            await first?.value
            #expect(log.requests.count == 1)

            let smallDelta = recorder.recordIfNeeded(
                client: client(),
                itemId: "m1",
                position: 12,
                duration: 100,
                onUnauthorized: {}
            )
            #expect(smallDelta == nil)

            let next = recorder.recordIfNeeded(
                client: client(),
                itemId: "m1",
                position: 16,
                duration: 100,
                onUnauthorized: {}
            )
            await next?.value
            #expect(log.requests.count == 2)

            let final = recorder.recordFinal(
                client: client(),
                itemId: "m1",
                position: 17,
                duration: 100,
                onUnauthorized: {}
            )
            await final?.value
            #expect(log.requests.count == 3)
            let finalRequest = try #require(log.requests.last)
            let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(finalRequest)) as? [String: Any])
            #expect(body["position_seconds"] as? Double == 17)
            #expect(body["duration_seconds"] as? Double == 100)

            recorder.reset()
            #expect(recorder.recordFinal(client: client(), itemId: "m1", position: 5, duration: 0, onUnauthorized: {}) == nil)
        }

    }
}
