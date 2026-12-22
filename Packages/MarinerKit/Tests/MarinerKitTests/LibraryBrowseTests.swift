import Foundation
import Testing
@testable import MarinerKit

private let filmLibrary = MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)
private let tvLibrary = MediaLibrary(id: "shows", name: "Shows", type: "tv", itemCount: 3)
private let musicLibrary = MediaLibrary(id: "music", name: "Music", type: "music", itemCount: 4)
private let archiveLibrary = MediaLibrary(id: "archive", name: "Archive", type: "other", itemCount: 1)

@Suite("Library browse models")
struct LibraryBrowseModelTests {
    @Test("video libraries keep other libraries and exclude music")
    func videoLibraries() {
        let feed = HomeResponse(libraries: [filmLibrary, tvLibrary, musicLibrary, archiveLibrary])
        #expect(feed.videoLibraries.map(\.id) == ["films", "shows", "archive"])
        #expect(feed.libraries(in: nil).map(\.id) == ["films", "shows", "archive"])
    }

    @Test("sections restrict libraries to their media type")
    func sectionLibraries() {
        let feed = HomeResponse(libraries: [filmLibrary, tvLibrary, musicLibrary, archiveLibrary])
        #expect(feed.libraries(in: .movie).map(\.id) == ["films"])
        #expect(feed.libraries(in: .tv).map(\.id) == ["shows"])
        #expect(LibrarySection.movie.kind == "movie")
        #expect(LibrarySection.tv.kind == "tv")
        #expect(HomeResponse(libraries: [musicLibrary]).libraries(in: .movie).isEmpty)
    }

    @Test("resolved library prefers the requested accessible library and falls back to first")
    func resolvedLibrary() {
        let feed = HomeResponse(libraries: [filmLibrary, tvLibrary, musicLibrary])
        #expect(feed.resolvedLibrary(id: "shows")?.id == "shows")
        #expect(feed.resolvedLibrary(id: "missing")?.id == "films")
        #expect(feed.resolvedLibrary(id: nil)?.id == "films")
        #expect(feed.resolvedLibrary(id: "music")?.id == "films")
        #expect(feed.resolvedLibrary(id: nil, in: .tv)?.id == "shows")
        #expect(feed.resolvedLibrary(id: "films", in: .tv)?.id == "shows")
        #expect(HomeResponse(libraries: [musicLibrary]).resolvedLibrary(id: nil) == nil)
    }

    @Test("section filter encodes the verified kind-in text list clause")
    func sectionFilterEncoding() throws {
        let data = try JSONEncoder().encode(LibrarySection.tv.filterNode)
        let node = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(node["kind"] as? String == "clause")
        #expect(node["field"] as? String == "kind")
        #expect(node["operator"] as? String == "in")
        let value = try #require(node["value"] as? [String: Any])
        #expect(value["type"] as? String == "text_list")
        #expect(value["value"] as? [String] == ["tv"])
    }

    @Test("typed text list values encode with the server tag and content")
    func textListEncoding() throws {
        let data = try JSONEncoder().encode(
            BrowseFilterNode.clause(
                field: "library",
                op: "in",
                value: .textList(["films", "shows"])
            )
        )
        let node = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let value = try #require(node["value"] as? [String: Any])
        #expect(value["type"] as? String == "text_list")
        #expect(value["value"] as? [String] == ["films", "shows"])
    }

    @Test("show count copy pluralizes in every shipped locale")
    func showCountCopy() {
        #expect(AppStrings.english.showCount(1) == "1 show")
        #expect(AppStrings.english.showCount(2) == "2 shows")
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(!catalog.showCount(1).isEmpty)
            #expect(catalog.showCount(2).contains("2"))
            #expect(!catalog.libraries.browseAll.isEmpty)
            #expect(!catalog.libraries.switcherLabel.isEmpty)
        }
    }
}

@Suite("Library browse requests")
@MainActor
struct LibraryBrowseRequestTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
    }

    @Test("section scope lists all libraries with pinned kind membership across paging and filters")
    func sectionRequests() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let offset = body?["offset"] as? Int
            if offset == 1 {
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Two","favorited":false}}],"total":2,"offset":1,"limit":1,"next_cursor":null}"#)
            }
            return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"One","favorited":false}}],"total":2,"offset":0,"limit":1,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }

        let store = BrowseStore(
            scope: .all,
            sort: .addedDesc,
            baseFilter: LibrarySection.movie.filterNode,
            pageSize: 1
        )
        await store.load(client: client(stub))
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        let first = try body(of: try #require(log.requests.first))
        let scope = try #require(first["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "all")
        #expect(scope["id"] == nil)
        #expect(first["sorts"] as? [String] == ["added_desc"])
        #expect(first["filter"] as? [String: Any] != nil)

        await store.loadMore(client: client(stub))
        #expect(store.items.map(\.id) == ["m1", "m2"])
        let pageBody = try body(of: try #require(log.requests.last))
        #expect(pageBody["offset"] as? Int == 1)
        #expect(pageBody["filter"] as? [String: Any] != nil)

        await store.setFilter(BrowseFilter(watched: true), client: client(stub))
        let filtered = try body(of: try #require(log.requests.last))
        let group = try #require(filtered["filter"] as? [String: Any])
        #expect(group["kind"] as? String == "group")
        #expect(group["conjunction"] as? String == "and")
        let children = try #require(group["children"] as? [[String: Any]])
        #expect(children.count == 2)
        #expect(children[0]["field"] as? String == "kind")
        #expect(children[0]["operator"] as? String == "in")
        let kindValue = try #require(children[0]["value"] as? [String: Any])
        #expect(kindValue["type"] as? String == "text_list")
        #expect(kindValue["value"] as? [String] == ["movie"])
        #expect(children[1]["field"] as? String == "watched")

        await store.setSort(.ratingDesc, client: client(stub))
        let sorted = try body(of: try #require(log.requests.last))
        #expect(sorted["sorts"] as? [String] == ["rating_desc"])
        #expect(sorted["filter"] as? [String: Any] != nil)

        await store.setFilter(BrowseFilter(), client: client(stub))
        let cleared = try body(of: try #require(log.requests.last))
        let clearedFilter = try #require(cleared["filter"] as? [String: Any])
        #expect(clearedFilter["field"] as? String == "kind")
        #expect(clearedFilter["operator"] as? String == "in")
    }

    @Test("library scope keeps the requested library id and no pinned filter")
    func libraryScopeRequests() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: #"{"items":[],"total":0,"offset":0,"limit":40,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }

        let store = BrowseStore(scope: .library(id: "shows"), sort: .addedDesc)
        await store.load(client: client(stub))
        let body = try body(of: try #require(log.requests.first))
        let scope = try #require(body["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "library")
        #expect(scope["id"] as? String == "shows")
        #expect(body["filter"] == nil)
    }
}

private func browsePageJSON(_ ids: [String], total: Int, offset: Int) -> String {
    let items = ids.map {
        #"{"kind":"movie","item":{"id":"\#($0)","library_id":"films","title":"Title","favorited":false}}"#
    }.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":2,"next_cursor":null}"#
}

@Suite("Compound browse and favorites requests")
@MainActor
struct CompoundBrowseRequestTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
    }

    @Test("compound sorts and filters persist across offset pages, dedupe and sort changes")
    func compoundBrowsePaging() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let offset = body?["offset"] as? Int ?? 0
            if offset == 2 {
                return .init(json: browsePageJSON(["m2", "m3"], total: 3, offset: 2))
            }
            return .init(json: browsePageJSON(["m1", "m2"], total: 3, offset: 0))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let filter = BrowseFilter(
            conjunction: .or,
            titleContains: "Dune",
            kinds: ["movie", "tv"],
            ratingMin: 7.5,
            providerScore: BrowseProviderScoreFilter(provider: "tmdb", threshold: 80)
        )
        let store = BrowseStore(
            scope: .all,
            sorts: [.ratingDesc, .yearAsc, .titleAsc],
            filter: filter,
            pageSize: 2
        )
        #expect(store.sort == .ratingDesc)
        #expect(store.sorts.map(\.rawValue) == ["rating_desc", "year_asc", "title_asc"])
        #expect(store.appliedFilterCount == filter.clauseCount)
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.hasMore)

        let first = try body(of: try #require(log.requests.first))
        #expect(first["sorts"] as? [String] == ["rating_desc", "year_asc", "title_asc"])
        #expect(first["cursor"] == nil)
        #expect(first["offset"] == nil)
        let filterObject = try #require(first["filter"] as? [String: Any])
        #expect(filterObject["conjunction"] as? String == "or")
        let children = try #require(filterObject["children"] as? [[String: Any]])
        #expect(children.map { $0["field"] as? String } == ["title", "kind", "rating", "provider_score"])
        #expect(children[2]["operator"] as? String == "gte")
        let ratingValue = try #require(children[2]["value"] as? [String: Any])
        #expect(ratingValue["type"] as? String == "float")
        #expect(ratingValue["value"] as? Double == 7.5)
        let providerValue = try #require(children[3]["value"] as? [String: Any])
        #expect(providerValue["type"] as? String == "provider_score")

        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(!store.hasMore)
        let second = try body(of: try #require(log.requests.last))
        #expect(second["offset"] as? Int == 2)
        #expect(second["sorts"] as? [String] == ["rating_desc", "year_asc", "title_asc"])
        #expect(second["filter"] as? [String: Any] != nil)

        await store.setSort(.addedDesc, client: mariner)
        #expect(store.sort == .addedDesc)
        #expect(store.sorts.map(\.rawValue) == ["added_desc", "year_asc", "title_asc"])
        #expect(store.filter == filter)
        let sorted = try body(of: try #require(log.requests.last))
        #expect(sorted["sorts"] as? [String] == ["added_desc", "year_asc", "title_asc"])
        #expect(sorted["filter"] as? [String: Any] != nil)

        await store.setSorts([.sizeDesc], client: mariner)
        #expect(store.sorts == [.sizeDesc])
        let aggregate = try body(of: try #require(log.requests.last))
        #expect(aggregate["sorts"] as? [String] == ["size_desc"])
        #expect(aggregate["cursor"] == nil)
        #expect(aggregate["offset"] == nil)

        await store.setSorts([.sizeDesc, .sizeAsc, .titleAsc], client: mariner)
        #expect(store.sorts.map(\.rawValue) == ["size_desc", "title_asc"])
        await store.setFilter(BrowseFilter(watched: true), client: mariner)
        #expect(store.filter == BrowseFilter(watched: true))
        #expect(store.appliedFilterCount == 1)
    }

    @Test("favorites filters and compound sorts page by offset and reset on change")
    func favoritesFilterPaging() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let offset = body?["offset"] as? Int ?? 0
            let items: String
            if offset == 2 {
                items = #"{"id":"f2","library_id":"lib","title":"Two","favorited":true},{"id":"f3","library_id":"lib","title":"Three","favorited":true}"#
            } else {
                items = #"{"id":"f1","library_id":"lib","title":"One","favorited":true},{"id":"f2","library_id":"lib","title":"Two","favorited":true}"#
            }
            return .init(json: #"{"items":[\#(items)],"total":3,"offset":\#(offset),"limit":2}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = FavoritesStore(sorts: [.ratingDesc, .yearAsc], pageSize: 2)
        #expect(store.sort == .ratingDesc)
        #expect(store.filter.isEmpty)
        #expect(store.appliedFilterCount == 0)
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["f1", "f2"])
        #expect(store.hasMore)
        var first = try body(of: try #require(log.requests.first))
        #expect(first["sorts"] as? [String] == ["rating_desc", "year_asc"])
        #expect(first["offset"] == nil)
        #expect(first["filter"] == nil)

        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["f1", "f2", "f3"])
        #expect(!store.hasMore)
        let second = try body(of: try #require(log.requests.last))
        #expect(second["offset"] as? Int == 2)
        #expect(second["sorts"] as? [String] == ["rating_desc", "year_asc"])

        let genreFilter = BrowseFilter(genres: ["g1", "g2"], ratingMin: 8)
        await store.setFilter(genreFilter, client: mariner)
        #expect(store.filter == genreFilter)
        #expect(store.appliedFilterCount == 2)
        #expect(store.sorts.map(\.rawValue) == ["rating_desc", "year_asc"])
        let filtered = try body(of: try #require(log.requests.last))
        #expect(filtered["offset"] == nil)
        let filterObject = try #require(filtered["filter"] as? [String: Any])
        #expect(filterObject["kind"] as? String == "group")
        let children = try #require(filterObject["children"] as? [[String: Any]])
        #expect(children.map { $0["field"] as? String } == ["genre", "rating"])
        let genreValue = try #require(children[0]["value"] as? [String: Any])
        #expect(genreValue["type"] as? String == "text_list")
        #expect(genreValue["value"] as? [String] == ["g1", "g2"])

        await store.setSorts([.runtimeAsc, .titleDesc], client: mariner)
        #expect(store.sorts.map(\.rawValue) == ["runtime_asc", "title_desc"])
        #expect(store.filter == genreFilter)
        let resorted = try body(of: try #require(log.requests.last))
        #expect(resorted["sorts"] as? [String] == ["runtime_asc", "title_desc"])
        #expect(resorted["filter"] as? [String: Any] != nil)

        await store.setSort(.addedDesc, client: mariner)
        #expect(store.sorts.map(\.rawValue) == ["added_desc", "title_desc"])
        await store.setSorts([], client: mariner)
        #expect(store.sorts.map(\.rawValue) == ["added_desc"])
    }

    @Test("favorites filter failures clear the listing and keep retryable state")
    func favoritesFilterFailure() async {
        let stub = StubSession { _ in .init(json: #"{"items":[{"id":"f1","library_id":"lib","title":"One","favorited":true}],"total":1,"offset":0,"limit":2}"#) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = FavoritesStore(pageSize: 2)
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["f1"])
        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"bad filter"}"#)
        }
        await store.setFilter(BrowseFilter(titleContains: "Dune"), client: mariner)
        #expect(store.filter.titleContains == "Dune")
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.authExpired)
    }
}

@Suite("Card action eligibility")
struct CardActionEligibilityTests {
    private func item(
        _ id: String,
        libraryId: String = "movies",
        albumId: String? = nil,
        seasonId: String? = nil,
        missingSince: Int? = nil
    ) -> MediaItem {
        MediaItem(
            id: id,
            libraryId: libraryId,
            title: id,
            seasonId: seasonId,
            albumId: albumId,
            missingSince: missingSince
        )
    }

    @Test("movie, episode, music, missing and show cards use detail gates")
    func cardGates() {
        let movie = item("movie")
        let movieCard = movie.cardActionEligibility(libraryType: "movie")
        #expect(movieCard.hasActions)
        #expect(!movieCard.isShow)
        #expect(movieCard.canPlay)
        #expect(!movieCard.playsOfflineCopyOnly)
        #expect(movieCard.canDownload)
        #expect(movieCard.canAddToCollection)

        let episode = item("episode", libraryId: "tv", seasonId: "season")
        let episodeCard = episode.cardActionEligibility(libraryType: "tv")
        #expect(episodeCard.canPlay)
        #expect(episodeCard.canDownload)
        #expect(!episodeCard.canAddToCollection)

        let track = item("track", libraryId: "music", albumId: "album")
        let musicCard = track.cardActionEligibility(libraryType: "music")
        #expect(musicCard.canPlay)
        #expect(!musicCard.canDownload)
        #expect(musicCard.canAddToCollection)
        let musicEntry = LibraryEntry.music(track).cardActionEligibility()
        #expect(!musicEntry.canDownload)
        #expect(musicEntry.canAddToCollection)

        let missing = item("missing", missingSince: 1)
        let missingCard = missing.cardActionEligibility(libraryType: "movie")
        #expect(!missingCard.canPlay)
        #expect(!missingCard.canDownload)
        #expect(missingCard.canAddToCollection)
        let localCard = missing.cardActionEligibility(libraryType: "movie", hasLocalCopy: true)
        #expect(localCard.canPlay)
        #expect(localCard.playsOfflineCopyOnly)
        #expect(!localCard.canDownload)

        let missingEpisode = item("missing-episode", libraryId: "tv", seasonId: "season", missingSince: 1)
        let missingEpisodeCard = missingEpisode.cardActionEligibility(libraryType: "tv")
        #expect(!missingEpisodeCard.canPlay)
        #expect(!missingEpisodeCard.canDownload)
        #expect(!missingEpisodeCard.canAddToCollection)
        #expect(!missingEpisodeCard.hasActions)
    }

    @Test("whole-show cards offer collection membership only")
    func showCard() {
        let show = Show(id: "show-1", libraryId: "tv", title: "Harbor Lights")
        let entry = LibraryEntry.tv(show: show, seasons: [])
        let card = entry.cardActionEligibility()
        #expect(card.isShow)
        #expect(card.hasActions)
        #expect(!card.canPlay)
        #expect(!card.playsOfflineCopyOnly)
        #expect(!card.canDownload)
        #expect(card.canAddToCollection)
    }
}
