import Foundation
import Testing
@testable import MarinerKit

@Suite("MarinerClient catalog")
struct CatalogClientTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    @Test("browse posts the query body and decodes entries")
    func browse() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(
                status: 200,
                json: """
                {
                  "items": [
                    {"kind": "movie", "item": {"id": "m1", "library_id": "lib", "title": "Blue Hour", "favorited": false}}
                  ],
                  "total": 3,
                  "offset": 0,
                  "limit": 40,
                  "next_cursor": "next"
                }
                """
            )
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let page = try await client.browse(
            BrowseRequest(scope: .library(id: "lib-1"), sorts: [.addedDesc], limit: 40)
        )

        #expect(page.items.count == 1)
        #expect(page.total == 3)
        #expect(page.nextCursor == "next")
        #expect(page.hasMore)

        let request = try #require(box.request)
        #expect(request.url?.path == "/api/v1/browse")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
        #expect((body["scope"] as? [String: Any])?["kind"] as? String == "library")
        #expect((body["scope"] as? [String: Any])?["id"] as? String == "lib-1")
        #expect(body["sorts"] as? [String] == ["added_desc"])
        #expect(body["limit"] as? Int == 40)
    }

    @Test("item detail uses the item route")
    func itemDetail() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(json: #"{"id":"m1","library_id":"lib","title":"Blue Hour","favorited":true}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let item = try await client.item(id: "m1")
        #expect(item.favorited)
        #expect(item.displayTitle == "Blue Hour")
        let request = try #require(box.request)
        #expect(request.url?.path == "/api/v1/items/m1")
        #expect(request.httpMethod == "GET")
    }

    @Test("show and season detail use their routes")
    func showAndSeasonDetail() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            if request.url?.path.hasSuffix("/shows/s1") == true {
                return .init(json: """
                {"show":{"id":"s1","library_id":"lib","title":"Harbor Lights"},"seasons":[{"id":"sea1","show_id":"s1","season_number":1}],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[]}
                """)
            }
            return .init(json: """
            {"season":{"id":"sea1","show_id":"s1","season_number":1},"show":{"id":"s1","title":"Harbor Lights"},"cast":[],"crew":[],"trailers":[],"genres":[]}
            """)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let show = try await client.show(id: "s1")
        #expect(show.show.displayTitle == "Harbor Lights")
        #expect(show.seasons.first?.id == "sea1")
        #expect(box.request?.url?.path == "/api/v1/shows/s1")

        let season = try await client.season(id: "sea1")
        #expect(season.season.id == "sea1")
        #expect(season.show.title == "Harbor Lights")
        #expect(box.request?.url?.path == "/api/v1/seasons/sea1")
    }

    @Test("shows list encodes library scope and limit and decodes show summaries")
    func showsList() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: """
            [
              {"id":"s1","library_id":"lib-tv","title":"Harbor Lights","year":2023,"poster_url":"/api/v1/shows/s1/images/poster","needs_review":false},
              {"id":"s2","library_id":"lib-tv","title":"Second Show","year":2024}
            ]
            """)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let shows = try await client.shows(libraryId: "lib-tv", limit: 21)
        #expect(shows.map(\.id) == ["s1", "s2"])
        #expect(shows.first?.displayTitle == "Harbor Lights")
        #expect(shows.first?.posterUrl == "/api/v1/shows/s1/images/poster")

        let request = try #require(log.requests.first)
        #expect(request.httpMethod == "GET")
        let requestURL = try #require(request.url)
        let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        #expect(components.path == "/api/v1/shows")
        #expect(components.queryItems?.first(where: { $0.name == "library_id" })?.value == "lib-tv")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "21")

        _ = try await client.shows()
        let unscoped = try #require(log.requests.last)
        let unscopedURL = try #require(unscoped.url)
        let unscopedComponents = try #require(
            URLComponents(url: unscopedURL, resolvingAgainstBaseURL: false)
        )
        #expect(unscopedComponents.path == "/api/v1/shows")
        #expect(unscopedComponents.queryItems?.isEmpty ?? true)
    }

    @Test("season items sends pagination query parameters")
    func seasonItems() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(json: #"{"items":[{"id":"e2","library_id":"lib","title":"Second","favorited":false}],"total":5,"offset":2,"limit":2,"next_cursor":"c3"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let page = try await client.seasonItems(id: "sea1", offset: 2, limit: 2)
        #expect(page.items.first?.id == "e2")
        #expect(page.hasMore)
        let request = try #require(box.request)
        let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
        #expect(components.path == "/api/v1/seasons/sea1/items")
        #expect(components.queryItems?.first(where: { $0.name == "offset" })?.value == "2")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "2")
    }

    @Test("favorites toggle uses PUT and DELETE")
    func favoritesToggle() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(status: 204, headers: [:], body: Data())
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        try await client.setFavorite(itemId: "m1", isFavorite: true)
        try await client.setFavorite(itemId: "m1", isFavorite: false)

        let requests = log.requests
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "PUT")
        #expect(requests[0].url?.path == "/api/v1/favorites/m1")
        #expect(requests[1].httpMethod == "DELETE")
        #expect(requests[1].url?.path == "/api/v1/favorites/m1")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test("path ids are escaped as one segment")
    func pathComponentEscaping() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(json: #"{"id":"a/b","library_id":"lib","title":"Odd","favorited":false}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        _ = try await client.item(id: "a/b")
        #expect(box.request?.url?.absoluteString == "http://mariner.test:7797/api/v1/items/a%2Fb")
    }

    @Test("technical info and playback state decode; 404 state is nil")
    func technicalInfoAndPlaybackState() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: #"{"probe_state":"ok","probe_attempts":0,"audio_tracks":[],"subtitle_tracks":[],"summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"created_at":1,"updated_at":2}}"#)
            }
            if path.hasSuffix("/playback-state") {
                if request.httpMethod == "PUT" {
                    return .init(json: #"{"media_item_id":"m1","position_seconds":30.5,"duration_seconds":3600,"completed":false,"updated_at":3}"#)
                }
                let stateGets = log.requests.filter {
                    $0.httpMethod == "GET" && ($0.url?.path.hasSuffix("/playback-state") ?? false)
                }.count
                if stateGets == 1 {
                    return .init(status: 404, json: #"{"code":"not_found","message":"no resume state"}"#)
                }
                return .init(json: #"{"media_item_id":"m1","position_seconds":30.5,"duration_seconds":3600,"completed":false,"updated_at":3}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let info = try await client.technicalInfo(itemId: "m1")
        #expect(info.probeState == "ok")
        #expect(info.summary?.container == "mp4")
        #expect(info.summary?.durationSeconds == 3600)

        let missing = try await client.playbackState(itemId: "m1")
        #expect(missing == nil)

        let saved = try await client.updatePlaybackState(itemId: "m1", positionSeconds: 30.5, durationSeconds: 3600)
        #expect(saved?.positionSeconds == 30.5)
        #expect(saved?.completed == false)
        let put = try #require(log.requests.first(where: { $0.httpMethod == "PUT" }))
        #expect(put.url?.path == "/api/v1/items/m1/playback-state")
        let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(put)) as? [String: Any])
        #expect(body["position_seconds"] as? Double == 30.5)
        #expect(body["duration_seconds"] as? Double == 3600)

        let existing = try await client.playbackState(itemId: "m1")
        #expect(existing?.mediaItemId == "m1")
    }

    @Test("update playback state handles 204 below the floor")
    func playbackFloor204() async throws {
        let stub = StubSession { _ in .init(status: 204, headers: [:], body: Data()) }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let state = try await client.updatePlaybackState(itemId: "m1", positionSeconds: 2, durationSeconds: 100)
        #expect(state == nil)
    }

    @Test("HLS session start, playlist fetch and end use expected routes")
    func hlsSessionLifecycle() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1/hls" {
                return .init(json: #"{"session_id":"sess1","master_playlist_url":"/api/v1/hls/sess1/master.m3u8","active_tiers":["1080p","720p"],"duration_seconds":3600,"start_seconds":12.5,"delivered_mode":"sdr_tone_mapped"}"#)
            }
            if path == "/api/v1/hls/sess1/master.m3u8" {
                return .init(status: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data("#EXTM3U".utf8))
            }
            if path == "/api/v1/hls/sess1" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let session = try await client.startHlsSession(itemId: "m1", startSeconds: 12.5, clientSessionId: "client-1")
        #expect(session.sessionId == "sess1")
        #expect(session.activeTiers == ["1080p", "720p"])
        #expect(session.startSeconds == 12.5)
        #expect(session.deliveredMode == "sdr_tone_mapped")

        let startRequest = try #require(log.requests.first)
        let components = try #require(URLComponents(url: startRequest.url!, resolvingAgainstBaseURL: false))
        #expect(components.path == "/api/v1/items/m1/hls")
        #expect(components.queryItems?.first(where: { $0.name == "start_seconds" })?.value == "12.500")
        #expect(components.queryItems?.first(where: { $0.name == "client_session_id" })?.value == "client-1")
        #expect(components.queryItems?.first(where: { $0.name == "subtitle_track_id" }) == nil)
        #expect(components.queryItems?.first(where: { $0.name == "hdr" }) == nil)

        let data = try await client.fetchData(path: session.masterPlaylistUrl)
        #expect(String(data: data, encoding: .utf8) == "#EXTM3U")

        try await client.endHlsSession(sessionId: "sess1", clientSessionId: "client-1")
        let endRequest = try #require(log.requests.last)
        #expect(endRequest.httpMethod == "DELETE")
        #expect(endRequest.url?.path == "/api/v1/hls/sess1")
        #expect(URLComponents(url: endRequest.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "client_session_id" })?.value == "client-1")
    }

    @Test("HLS burn-in overload includes only a verified subtitle_track_id query")
    func hlsSessionBurnInQuery() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: #"{"session_id":"sess-burn","master_playlist_url":"/api/v1/hls/sess-burn/master.m3u8","active_tiers":["720p"],"duration_seconds":600,"start_seconds":42}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        _ = try await client.startHlsSession(
            itemId: "m1",
            startSeconds: 42,
            clientSessionId: "client-burn",
            subtitleTrackId: "pgs-track"
        )
        _ = try await client.startHlsSession(
            itemId: "m1",
            startSeconds: 42,
            clientSessionId: "client-clear",
            subtitleTrackId: "   "
        )

        #expect(log.requests.count == 2)
        let burnComponents = try #require(
            URLComponents(url: log.requests[0].url!, resolvingAgainstBaseURL: false)
        )
        #expect(burnComponents.path == "/api/v1/items/m1/hls")
        #expect(burnComponents.queryItems?.first(where: { $0.name == "start_seconds" })?.value == "42.000")
        #expect(burnComponents.queryItems?.first(where: { $0.name == "client_session_id" })?.value == "client-burn")
        #expect(burnComponents.queryItems?.first(where: { $0.name == "subtitle_track_id" })?.value == "pgs-track")

        let clearComponents = try #require(
            URLComponents(url: log.requests[1].url!, resolvingAgainstBaseURL: false)
        )
        #expect(clearComponents.queryItems?.first(where: { $0.name == "subtitle_track_id" }) == nil)
        #expect(clearComponents.queryItems?.first(where: { $0.name == "client_session_id" })?.value == "client-clear")
    }

    @Test("HLS HDR opt-in sends hdr=true only when requested")
    func hlsSessionHDRQuery() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: #"{"session_id":"sess-hdr","master_playlist_url":"/api/v1/hls/sess-hdr/master.m3u8","active_tiers":["1080p"],"duration_seconds":600,"start_seconds":42,"delivered_mode":"hdr10"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let hdrSession = try await client.startHlsSession(
            itemId: "m1", startSeconds: 42, clientSessionId: "client-hdr",
            subtitleTrackId: "pgs-track", hdr: true
        )
        #expect(hdrSession.deliveredMode == "hdr10")
        let hdrURL = try #require(log.requests.first?.url)
        let hdrComponents = try #require(
            URLComponents(url: hdrURL, resolvingAgainstBaseURL: false)
        )
        #expect(hdrComponents.queryItems?.first(where: { $0.name == "hdr" })?.value == "true")

        _ = try await client.startHlsSession(
            itemId: "m1", startSeconds: 42, clientSessionId: "client-sdr",
            subtitleTrackId: nil, hdr: false
        )
        let sdrURL = try #require(log.requests.last?.url)
        let sdrComponents = try #require(
            URLComponents(url: sdrURL, resolvingAgainstBaseURL: false)
        )
        #expect(sdrComponents.queryItems?.first(where: { $0.name == "hdr" }) == nil)
    }

    @Test("stream URL and media headers resolve the server contract")
    func streamURLAndHeaders() {
        let stub = StubSession()
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        #expect(client.streamURL(itemId: "m1")?.absoluteString == "http://mariner.test:7797/api/v1/items/m1/stream")
        #expect(client.mediaRequestHeaders() == ["Authorization": "Bearer t"])
        let anonymous = MarinerClient(baseURL: baseURL, session: stub.session)
        #expect(anonymous.mediaRequestHeaders().isEmpty)
        #expect(anonymous.resolvedURL(forPath: "/api/v1/hls/sess1/master.m3u8")?.absoluteString == "http://mariner.test:7797/api/v1/hls/sess1/master.m3u8")
    }

}
