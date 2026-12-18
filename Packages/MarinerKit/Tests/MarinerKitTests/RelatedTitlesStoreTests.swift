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

    @Test("movies filter same-genre movie entries, exclude the current title and preserve server order")
    func movieRelatedItems() async throws {
        let log = RequestLog()
        let entries = [
            relatedEntry(kind: "music", id: "song-1"),
            relatedEntry(kind: "movie", id: "m1"),
            relatedEntry(kind: "tv", id: "show-1"),
        ] + (1...25).map { index in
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
        await store.load(item: movieItem(), client: client(stub))

        #expect(store.hasLoaded)
        #expect(!store.isLoading && !store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.items.map(\.id) == (1...20).map { "m\($0 + 1)" })
        #expect(store.items.allSatisfy { $0.kind == .movie })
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

    @Test("music albums recommend only same-genre music tracks in server order")
    func musicRelatedItems() async throws {
        let log = RequestLog()
        let entries = [
            relatedEntry(kind: "music", id: "track-self"),
            relatedEntry(kind: "movie", id: "film-1"),
            relatedEntry(kind: "music", id: "track-2"),
            relatedEntry(kind: "tv", id: "show-1"),
            relatedEntry(kind: "music", id: "track-1"),
        ]
        let stub = StubSession { request in
            log.append(request)
            return .init(json: relatedPage(entries))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        await store.load(
            item: movieItem(
                id: "track-self",
                genres: [GenreSummary(id: "g2", name: "Jazz")],
                albumId: "album-1"
            ),
            client: client(stub)
        )

        #expect(store.items.map(\.id) == ["track-2", "track-1"])
        #expect(store.items.map(\.kind) == [RelatedTitle.Kind.music, .music])
        let request = try #require(log.requests.first)
        let body = try #require(
            JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]
        )
        let scope = try #require(body["scope"] as? [String: Any])
        #expect(scope["id"] as? String == "g2")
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
        await store.load(item: movieItem(genres: []), client: client(stub))

        #expect(log.requests.isEmpty)
        #expect(store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.authExpired)
    }

    @Test("mixed genre pages can settle empty when no entry matches the item kind")
    func mixedKindsHideEmpty() async {
        let stub = StubSession { _ in
            .init(json: relatedPage([
                relatedEntry(kind: "tv", id: "show-1"),
                relatedEntry(kind: "music", id: "track-1"),
            ]))
        }
        defer { stub.invalidate() }

        let store = RelatedTitlesStore()
        await store.load(item: movieItem(), client: client(stub))

        #expect(store.hasLoaded)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)
    }

    @Test("episodes resolve the containing show and recommend other library shows")
    func episodeRelatedShows() async throws {
        let log = RequestLog()
        let shows = [relatedShowJSON("s1", title: "Current Show")] +
            (2...22).map { relatedShowJSON("s\($0)", title: "Show \($0)", year: 2010 + $0) }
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
        await store.load(
            item: movieItem(id: "ep1", libraryId: "lib-tv", seasonId: "sea1"),
            client: client(stub)
        )

        #expect(store.items.map(\.id) == (2...21).map { "s\($0)" })
        #expect(store.items.allSatisfy { $0.kind == .show })
        #expect(store.items.first?.title == "Show 2")
        #expect(store.items.first?.year == 2012)
        #expect(store.items.first?.posterUrl == "/api/v1/shows/s2/images/poster")

        #expect(log.requests.count == 2)
        #expect(log.requests.map { $0.url?.path } == ["/api/v1/seasons/sea1", "/api/v1/shows"])
        let showsRequest = try #require(log.requests.last)
        let components = try #require(URLComponents(url: showsRequest.url!, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first(where: { $0.name == "library_id" })?.value == "lib-tv")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "21")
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
        let show = Show(id: "s1", libraryId: "lib-tv", title: "Current Show")
        await store.load(show: show, client: client(stub))

        #expect(store.items.map(\.id) == (2...21).map { "s\($0)" })
        #expect(log.requests.count == 1)
        let request = try #require(log.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/shows")
        let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first(where: { $0.name == "library_id" })?.value == "lib-tv")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "21")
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
        let season = SeasonDetail(
            season: Season(id: "sea1", showId: "s1", seasonNumber: 1),
            show: ShowSummary(id: "s1", title: "Current Show")
        )
        await store.load(season: season, client: client(stub))

        #expect(store.items.map(\.id) == (2...21).map { "s\($0)" })
        #expect(log.requests.count == 2)
        #expect(log.requests.map { $0.url?.path } == ["/api/v1/shows/s1", "/api/v1/shows"])
        let showsRequest = try #require(log.requests.last)
        let components = try #require(URLComponents(url: showsRequest.url!, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first(where: { $0.name == "library_id" })?.value == "lib-tv")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "21")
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
        await store.load(item: movieItem(), client: mariner)
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded)
        #expect(store.errorMessage == "related busy")
        #expect(!store.isLoading && !store.authExpired)

        await store.load(item: movieItem(), client: mariner)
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
        await store.load(show: Show(id: "s1", libraryId: "lib-tv", title: "Current"), client: mariner)
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(store.items.isEmpty)
        #expect(!store.hasLoaded && !store.isLoading)

        stub.setHandler { _ in
            .init(json: relatedShowsArray([relatedShowJSON("s2")]))
        }
        await store.load(show: Show(id: "s1", libraryId: "lib-tv", title: "Current"), client: mariner)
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
        await store.load(item: movieItem(), client: mariner)
        #expect(store.items.map(\.id) == ["m2"])

        let refresh = Task { await store.load(item: movieItem(), client: mariner, force: true) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value

        #expect(store.items.map(\.id) == ["m2"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading && !store.authExpired)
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
                item: movieItem(id: "old", genres: [GenreSummary(id: "old-genre", name: "Old")]),
                client: mariner
            )
        }
        await barrier.waitForRequest()
        await store.load(
            item: movieItem(id: "new", genres: [GenreSummary(id: "new-genre", name: "New")]),
            client: mariner
        )
        #expect(store.items.map(\.id) == ["new-result"])
        #expect(!store.authExpired && store.errorMessage == nil)

        barrier.release()
        await oldTask.value
        #expect(store.items.map(\.id) == ["new-result"])
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading)
    }
}
