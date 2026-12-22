import Foundation
import Testing
@testable import MarinerKit

private let relatedUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#

private func relatedEntry(
    kind: String,
    id: String,
    title: String? = nil,
    year: Int? = nil,
    posterUrl: String? = nil
) -> String {
    let title = title ?? id
    let yearValue = year.map(String.init) ?? "null"
    let posterValue = posterUrl.map { "\"\($0)\"" } ?? "null"
    if kind == "tv" {
        let show = """
        {"id":"\(id)","library_id":"lib-tv","title":"\(title)","year":\(yearValue),"poster_url":\(posterValue)}
        """
        return #"{"kind":"tv","show":\#(show),"seasons":[]}"#
    }
    let item = """
    {"id":"\(id)","library_id":"lib-movies","title":"\(title)","year":\(yearValue),"poster_url":\(posterValue),"favorited":false}
    """
    return #"{"kind":"\#(kind)","item":\#(item)}"#
}

private func relatedPage(_ entries: [String]) -> String {
    #"{"items":[\#(entries.joined(separator: ","))],"total":\#(entries.count),"offset":0,"limit":24,"next_cursor":null}"#
}

private func relatedShowJSON(_ id: String, title: String? = nil, year: Int? = nil) -> String {
    let title = title ?? id
    let yearValue = year.map(String.init) ?? "null"
    return #"{"id":"\#(id)","library_id":"lib-tv","title":"\#(title)","year":\#(yearValue),"poster_url":"/api/v1/shows/\#(id)/images/poster"}"#
}

private func relatedShowsArray(_ shows: [String]) -> String {
    "[\(shows.joined(separator: ","))]"
}

private func relatedSeasonDetailJSON(seasonId: String, showId: String) -> String {
    #"{"season":{"id":"\#(seasonId)","show_id":"\#(showId)","season_number":1},"show":{"id":"\#(showId)","title":"Current Show"},"cast":[],"crew":[],"trailers":[],"genres":[]}"#
}

private func relatedShowDetailJSON(showId: String, libraryId: String) -> String {
    #"{"show":{"id":"\#(showId)","library_id":"\#(libraryId)","title":"Current Show"},"seasons":[],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[]}"#
}

private func relatedQueryLibraryId(_ request: URLRequest) -> String? {
    guard let url = request.url,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    return components.queryItems?.first(where: { $0.name == "library_id" })?.value
}

@Suite("Related titles store", .timeLimit(.minutes(1)))
@MainActor
struct RelatedTitlesStoreTests {
    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(
            baseURL: URL(string: "http://mariner.test")!,
            token: "token",
            session: stub.session
        )
    }

    private func movieItem(
        id: String = "m1",
        libraryId: String = "lib-movies",
        genres: [GenreSummary]? = [GenreSummary(id: "g1", name: "Drama")],
        seasonId: String? = nil,
        albumId: String? = nil
    ) -> MediaItem {
        MediaItem(
            id: id,
            libraryId: libraryId,
            title: "Current",
            seasonId: seasonId,
            albumId: albumId,
            genres: genres
        )
    }

    @Test("movies filter movie entries, exclude the current id, deduplicate and preserve server order")
    func movieRelatedItems() async throws {
        let log = RequestLog()
        let entries = [
            relatedEntry(kind: "music", id: "song-1"),
            relatedEntry(kind: "movie", id: "m1"),
            relatedEntry(kind: "tv", id: "show-1"),
            relatedEntry(
                kind: "movie",
                id: "m2",
                title: "Related 1",
                year: 2001,
                posterUrl: "/poster-1"
            ),
            relatedEntry(kind: "movie", id: "m2", title: "Duplicate", year: 1999),
        ] + (2...26).map { index in
            relatedEntry(
                kind: "movie",
                id: "m\(index + 1)",
                title: "Related \(index)",
                year: 2000 + index,
                posterUrl: "/poster-\(index)"
            )
        }
        let stub = StubSession { request in
            log.append(request)
            return .init(json: relatedPage(entries))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let source = RelatedTitlesSource.item(movieItem())
        await store.load(source, client: mariner)

        #expect(store.hasLoaded)
        #expect(!store.isLoading && !store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.items.map(\.id) == (2...21).map { "m\($0)" })
        #expect(Set(store.items.map(\.id)).count == store.items.count)
        #expect(!store.items.contains { $0.id == "song-1" })
        #expect(store.items.allSatisfy { $0.kind == .movie })
        #expect(store.matches(source, client: mariner))
        let first = try #require(store.items.first)
        #expect(first.title == "Related 1")
        #expect(first.year == 2001)
        #expect(first.posterUrl == "/poster-1")

        #expect(log.requests.count == 1)
        let request = try #require(log.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/v1/browse")
        let body = try #require(
            JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]
        )
        let scope = try #require(body["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "genre")
        #expect(scope["id"] as? String == "g1")
        #expect(body["limit"] as? Int == 24)
    }

    @Test("music sources never request and settle empty")
    func musicSourcesNeverRequest() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: relatedPage([relatedEntry(kind: "music", id: "track-2")]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let source = RelatedTitlesSource.item(
            movieItem(
                id: "track-1",
                genres: [GenreSummary(id: "g2", name: "Jazz")],
                albumId: "album-1"
            )
        )
        await store.load(source, client: mariner)

        #expect(log.requests.isEmpty)
        #expect(store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.authExpired)
        #expect(store.matches(source, client: mariner))
    }

    @Test("items without a genre skip the network and settle empty")
    func noGenreSkipsFetch() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: relatedPage([]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        await store.load(.item(movieItem(genres: [])), client: mariner)

        #expect(log.requests.isEmpty)
        #expect(store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("musical and TV entries never appear in a movie row")
    func mixedKindsHideEmpty() async {
        let stub = StubSession { _ in
            .init(json: relatedPage([
                relatedEntry(kind: "tv", id: "show-1"),
                relatedEntry(kind: "music", id: "track-1"),
                relatedEntry(kind: "music", id: "track-2"),
            ]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        await store.load(.item(movieItem()), client: client(stub))

        #expect(store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)
    }

    @Test("episodes resolve the containing show and recommend other library shows")
    func episodeRelatedShows() async throws {
        let log = RequestLog()
        let shows = [relatedShowJSON("s1", title: "Current Show")] +
            [relatedShowJSON("s2", title: "Show 2", year: 2012)] +
            [relatedShowJSON("s2", title: "Duplicate", year: 1999)] +
            (3...22).map { relatedShowJSON("s\($0)", title: "Show \($0)", year: 2010 + $0) }
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return .init(json: relatedSeasonDetailJSON(seasonId: "sea1", showId: "s1"))
            }
            if path == "/api/v1/shows" {
                return .init(json: relatedShowsArray(shows))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        await store.load(
            .item(movieItem(id: "ep1", libraryId: "lib-tv", seasonId: "sea1")),
            client: mariner
        )

        #expect(store.items.map(\.id) == (2...21).map { "s\($0)" })
        #expect(Set(store.items.map(\.id)).count == store.items.count)
        #expect(store.items.allSatisfy { $0.kind == .show })
        #expect(store.items.first?.title == "Show 2")
        #expect(store.items.first?.year == 2012)
        #expect(store.items.first?.posterUrl == "/api/v1/shows/s2/images/poster")

        #expect(log.requests.count == 2)
        #expect(log.requests.map { $0.url?.path } == ["/api/v1/seasons/sea1", "/api/v1/shows"])
        let showsRequest = try #require(log.requests.last)
        #expect(relatedQueryLibraryId(showsRequest) == "lib-tv")
        let query = URLComponents(url: try #require(showsRequest.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first(where: { $0.name == "limit" })?.value == "21")
    }

    @Test("shows recommend other shows in the same library with a single request")
    func showRelatedShows() async throws {
        let log = RequestLog()
        let shows = [relatedShowJSON("s1")] + (2...22).map { relatedShowJSON("s\($0)") }
        let stub = StubSession { request in
            log.append(request)
            return .init(json: relatedShowsArray(shows))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let show = Show(id: "s1", libraryId: "lib-tv", title: "Current Show")
        let source = RelatedTitlesSource.show(show)
        await store.load(source, client: mariner)

        #expect(store.items.map(\.id) == (2...21).map { "s\($0)" })
        #expect(store.matches(source, client: mariner))
        #expect(log.requests.count == 1)
        let request = try #require(log.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/shows")
        #expect(relatedQueryLibraryId(request) == "lib-tv")
        let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first(where: { $0.name == "limit" })?.value == "21")
    }

    @Test("seasons resolve their library from the show and exclude the current show")
    func seasonRelatedShows() async throws {
        let log = RequestLog()
        let shows = [relatedShowJSON("s1")] + (2...22).map { relatedShowJSON("s\($0)") }
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/shows/s1" {
                return .init(json: relatedShowDetailJSON(showId: "s1", libraryId: "lib-tv"))
            }
            if path == "/api/v1/shows" {
                return .init(json: relatedShowsArray(shows))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let season = SeasonDetail(
            season: Season(id: "sea1", showId: "s1", seasonNumber: 1),
            show: ShowSummary(id: "s1", title: "Current Show")
        )
        await store.load(.season(season), client: mariner)

        #expect(store.items.map(\.id) == (2...21).map { "s\($0)" })
        #expect(log.requests.count == 2)
        #expect(log.requests.map { $0.url?.path } == ["/api/v1/shows/s1", "/api/v1/shows"])
        let showsRequest = try #require(log.requests.last)
        #expect(relatedQueryLibraryId(showsRequest) == "lib-tv")
        let query = URLComponents(url: try #require(showsRequest.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first(where: { $0.name == "limit" })?.value == "21")
    }

    @Test("item cache key tracks namespace, genre and library changes on the same id")
    func itemCacheIdentity() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let scope = body?["scope"] as? [String: Any]
            let genre = scope?["id"] as? String ?? ""
            let related: String
            switch genre {
            case "g1": related = "m2"
            case "g2": related = "m3"
            default: related = "m4"
            }
            return .init(json: relatedPage([relatedEntry(kind: "movie", id: related)]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let otherClient = client(stub)
        let first = movieItem(
            id: "m1",
            libraryId: "lib-a",
            genres: [GenreSummary(id: "g1", name: "Drama")]
        )
        await store.load(.item(first), client: mariner)
        #expect(store.items.map(\.id) == ["m2"])
        #expect(store.matches(.item(first), client: mariner))
        #expect(!store.matches(.item(first), client: otherClient))

        await store.load(.item(first), client: mariner)
        #expect(log.requests.count == 1)

        let changedGenre = movieItem(
            id: "m1",
            libraryId: "lib-a",
            genres: [GenreSummary(id: "g2", name: "Comedy")]
        )
        await store.load(.item(changedGenre), client: mariner)
        #expect(store.items.map(\.id) == ["m3"])
        #expect(log.requests.count == 2)
        #expect(store.matches(.item(changedGenre), client: mariner))
        #expect(!store.matches(.item(first), client: mariner))

        let changedLibrary = movieItem(
            id: "m1",
            libraryId: "lib-b",
            genres: [GenreSummary(id: "g2", name: "Comedy")]
        )
        await store.load(.item(changedLibrary), client: mariner)
        #expect(log.requests.count == 3)
        #expect(store.matches(.item(changedLibrary), client: mariner))

        await store.load(.item(changedLibrary), client: otherClient)
        #expect(log.requests.count == 4)
        #expect(store.matches(.item(changedLibrary), client: otherClient))
        #expect(!store.matches(.item(changedLibrary), client: mariner))
    }

    @Test("show cache key tracks library changes and client namespace on the same id")
    func showCacheIdentity() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let library = relatedQueryLibraryId(request) ?? ""
            let related = library == "lib-b" ? "sB" : "sA"
            return .init(json: relatedShowsArray([
                relatedShowJSON("s1"),
                relatedShowJSON(related),
            ]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let otherClient = client(stub)
        let showA = Show(id: "s1", libraryId: "lib-a", title: "Current")
        await store.load(.show(showA), client: mariner)
        #expect(store.items.map(\.id) == ["sA"])
        await store.load(.show(showA), client: mariner)
        #expect(log.requests.count == 1)

        let showB = Show(id: "s1", libraryId: "lib-b", title: "Current")
        await store.load(.show(showB), client: mariner)
        #expect(store.items.map(\.id) == ["sB"])
        #expect(log.requests.count == 2)
        #expect(log.requests.last.flatMap(relatedQueryLibraryId) == "lib-b")
        #expect(store.matches(.show(showB), client: mariner))
        #expect(!store.matches(.show(showA), client: mariner))

        await store.load(.show(showB), client: otherClient)
        #expect(log.requests.count == 3)
        #expect(store.matches(.show(showB), client: otherClient))
        #expect(!store.matches(.show(showB), client: mariner))
    }

    @Test("a failed related load stays retryable and clears on success")
    func failureAndRetry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return .init(status: 503, json: #"{"code":"unavailable","message":"related busy"}"#)
            }
            return .init(json: relatedPage([relatedEntry(kind: "movie", id: "m2")]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let source = RelatedTitlesSource.item(movieItem())
        await store.load(source, client: mariner)
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.isLoading && !store.authExpired)
        #expect(store.matches(source, client: mariner))

        await store.load(source, client: mariner)
        #expect(store.items.map(\.id) == ["m2"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading)
        #expect(log.requests.count == 2)
    }

    @Test("unauthorized related loads flag session expiry and a later success clears it")
    func unauthorizedAndRecovery() async {
        let stub = StubSession { _ in .init(status: 401, json: relatedUnauthorizedJSON) }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let show = Show(id: "s1", libraryId: "lib-tv", title: "Current")
        await store.load(.show(show), client: mariner)
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded && !store.isLoading)

        stub.setHandler { _ in
            .init(json: relatedShowsArray([relatedShowJSON("s2")]))
        }
        await store.load(.show(show), client: mariner)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.items.map(\.id) == ["s2"])
        #expect(store.hasLoaded)
    }

    @Test("cancelling a refresh keeps the loaded related row and clears loading")
    func cancelledRefresh() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 {
                return .init(json: relatedPage([relatedEntry(kind: "movie", id: "m2")]))
            }
            return barrier.hold(.init(json: relatedPage([relatedEntry(kind: "movie", id: "m3")])))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let source = RelatedTitlesSource.item(movieItem())
        await store.load(source, client: mariner)
        #expect(store.items.map(\.id) == ["m2"])

        let refresh = Task { await store.load(source, client: mariner, force: true) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value

        #expect(store.items.map(\.id) == ["m2"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("cancelling after the first episode request prevents the second request")
    func cancelledEpisodeDoesNotIssueSecondRequest() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return barrier.hold(.init(json: relatedSeasonDetailJSON(seasonId: "sea1", showId: "s1")))
            }
            return .init(json: relatedShowsArray([relatedShowJSON("s1"), relatedShowJSON("s2")]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let task = Task {
            await store.load(
                .item(movieItem(id: "ep1", libraryId: "lib-tv", seasonId: "sea1")),
                client: mariner
            )
        }
        await barrier.waitForRequest()
        task.cancel()
        barrier.release()
        await task.value

        #expect(log.requests.map { $0.url?.path } == ["/api/v1/seasons/sea1"])
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("superseding an episode load prevents its second request and stale row")
    func supersededEpisodeDoesNotIssueSecondRequest() async {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/seasons/sea1" {
                return barrier.hold(.init(json: relatedSeasonDetailJSON(seasonId: "sea1", showId: "s1")))
            }
            let library = relatedQueryLibraryId(request) ?? ""
            if library == "lib-old" {
                return .init(json: relatedShowsArray([relatedShowJSON("s1"), relatedShowJSON("old-result")]))
            }
            return .init(json: relatedShowsArray([relatedShowJSON("sNew"), relatedShowJSON("new-result")]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let oldTask = Task {
            await store.load(
                .item(movieItem(id: "ep-old", libraryId: "lib-old", seasonId: "sea1")),
                client: mariner
            )
        }
        await barrier.waitForRequest()
        let newSource = RelatedTitlesSource.show(
            Show(id: "sNew", libraryId: "lib-new", title: "New Show")
        )
        await store.load(newSource, client: mariner)
        #expect(store.items.map(\.id) == ["new-result"])
        #expect(store.matches(newSource, client: mariner))

        barrier.release()
        await oldTask.value

        #expect(log.requests.map { $0.url?.path } == ["/api/v1/seasons/sea1", "/api/v1/shows"])
        #expect(log.requests.compactMap(relatedQueryLibraryId) == ["lib-new"])
        #expect(store.items.map(\.id) == ["new-result"])
        #expect(store.matches(newSource, client: mariner))
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading)
    }

    @Test("a stale response from a previous title cannot replace or expire the current row",
          arguments: [200, 401, 422])
    func staleRequestIgnored(status: Int) async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let body = (try? JSONSerialization.jsonObject(with: requestBodyData(request))) as? [String: Any]
            let scope = body?["scope"] as? [String: Any]
            let genre = scope?["id"] as? String
            if genre == "old-genre" {
                let json = status == 200
                    ? relatedPage([relatedEntry(kind: "movie", id: "old-result")])
                    : #"{"code":"invalid","message":"stale"}"#
                return barrier.hold(.init(status: status, json: json))
            }
            return .init(json: relatedPage([relatedEntry(kind: "movie", id: "new-result")]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        let mariner = client(stub)
        let oldTask = Task {
            await store.load(
                .item(movieItem(id: "old", genres: [GenreSummary(id: "old-genre", name: "Old")])),
                client: mariner
            )
        }
        await barrier.waitForRequest()
        let newSource = RelatedTitlesSource.item(
            movieItem(id: "new", genres: [GenreSummary(id: "new-genre", name: "New")])
        )
        await store.load(newSource, client: mariner)
        #expect(store.items.map(\.id) == ["new-result"])
        #expect(!store.authExpired && store.errorMessage == nil)

        barrier.release()
        await oldTask.value
        #expect(store.items.map(\.id) == ["new-result"])
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading)
        #expect(store.matches(newSource, client: mariner))
    }
}
