import Foundation
import Testing
@testable import MarinerKit

/// Every test that installs a `MockURLProtocol` handler lives under this one
/// serialized suite: the protocol stub is process-global, so two concurrent
/// suites would otherwise overwrite each other's handler.
@Suite("Network", .serialized)
struct NetworkTests {
    @Suite("MarinerClient")
    struct ClientTests {
        private let baseURL = URL(string: "http://mariner.test:7797")!

        @Test("login posts credentials and extracts the device token cookie")
        func login() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(
                    status: 200,
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_session=abc; Path=/, mariner_device=dev-123; Path=/"
                    ],
                    json: """
                    {
                      "token": "abc",
                      "user": {
                        "id": "u1",
                        "username": "nour",
                        "is_admin": false,
                        "created_at": 1,
                        "updated_at": 2,
                        "profile": {"id": "p1", "display_name": "Nour", "kind": "standard", "created_at": 1, "updated_at": 2}
                      }
                    }
                    """
                )
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            let result = try await client.login(username: "nour", password: "secret")

            #expect(result.auth.token == "abc")
            #expect(result.auth.user.username == "nour")
            #expect(result.deviceToken == "dev-123")

            let request = try #require(box.request)
            #expect(request.url?.absoluteString == "http://mariner.test:7797/api/v1/auth/login")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

            let body = try JSONDecoder().decode([String: String].self, from: requestBodyData(request))
            #expect(body == ["username": "nour", "password": "secret"])
        }

        @Test("authenticated requests send bearer and device headers")
        func homeSendsAuthHeaders() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(
                    status: 200,
                    json: """
                    {"libraries": [], "featured": [], "continue_watching": [], "up_next": [], "favorites": [], "recently_added": []}
                    """
                )
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(
                baseURL: baseURL,
                token: "session-token",
                deviceToken: "dev-123",
                session: makeStubURLSession()
            )
            let feed = try await client.home()

            #expect(feed.libraries.isEmpty)
            let request = try #require(box.request)
            #expect(request.url?.path == "/api/v1/home")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
            #expect(request.value(forHTTPHeaderField: "X-Mariner-Device") == "dev-123")
        }

        @Test("resolves a base URL path prefix")
        func resolvesPrefix() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(json: #"{"id":"u1","username":"nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(
                baseURL: URL(string: "https://example.com/mariner")!,
                token: "t",
                session: makeStubURLSession()
            )
            let user = try await client.me()

            #expect(user.id == "u1")
            #expect(box.request?.url?.absoluteString == "https://example.com/mariner/api/v1/auth/me")
        }

        @Test("maps 401 to unauthorized")
        func unauthorized() async {
            MockURLProtocol.setHandler { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            await #expect(throws: MarinerError.unauthorized) {
                _ = try await client.home()
            }
        }

        @Test("maps 429 to rate limited with retry-after")
        func rateLimited() async {
            MockURLProtocol.setHandler { _ in
                .init(status: 429, headers: ["Retry-After": "42"], json: #"{"code":"rate_limited","message":"slow down"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            do {
                _ = try await client.login(username: "a", password: "b")
                Issue.record("expected rate limited error")
            } catch let error as MarinerError {
                #expect(error == .rateLimited(retryAfterSeconds: 42))
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }

        @Test("rejected login shows the server's invalid credentials message")
        func loginInvalidCredentials() async throws {
            MockURLProtocol.setHandler { _ in
                .init(status: 401, json: #"{"code":"unauthorized","message":"invalid username or password"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            do {
                _ = try await client.login(username: "nour", password: "wrong")
                Issue.record("expected invalid credentials error")
            } catch let error as MarinerError {
                #expect(error == .server(status: 401, code: "unauthorized", message: "invalid username or password"))
                #expect(error.errorDescription == "invalid username or password")
                #expect(!error.isUnauthorized)
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }

        @Test("TLS mismatch against an HTTP server explains the http:// hint")
        func tlsMismatchMessage() async {
            MockURLProtocol.setHandler { _ in throw URLError(.secureConnectionFailed) }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: URL(string: "https://mariner.test:7797")!, session: makeStubURLSession())
            reject: do {
                _ = try await client.home()
                Issue.record("expected transport error")
            } catch let error as MarinerError {
                guard case let .transport(message) = error else {
                    Issue.record("expected transport error, got \(error)")
                    break reject
                }
                #expect(message.contains("http://"))
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }

        @Test("surfaces the server error message")
        func serverError() async {
            MockURLProtocol.setHandler { _ in
                .init(status: 422, json: #"{"code":"invalid_credentials","message":"invalid username or password"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            do {
                _ = try await client.login(username: "a", password: "b")
                Issue.record("expected server error")
            } catch let error as MarinerError {
                #expect(error == .server(status: 422, code: "invalid_credentials", message: "invalid username or password"))
                #expect(error.errorDescription == "invalid username or password")
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }

        @Test("browse posts the query body and decodes entries")
        func browse() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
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
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(json: #"{"id":"m1","library_id":"lib","title":"Blue Hour","favorited":true}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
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
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let show = try await client.show(id: "s1")
            #expect(show.show.displayTitle == "Harbor Lights")
            #expect(show.seasons.first?.id == "sea1")
            #expect(box.request?.url?.path == "/api/v1/shows/s1")

            let season = try await client.season(id: "sea1")
            #expect(season.season.id == "sea1")
            #expect(season.show.title == "Harbor Lights")
            #expect(box.request?.url?.path == "/api/v1/seasons/sea1")
        }

        @Test("season items sends pagination query parameters")
        func seasonItems() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(json: #"{"items":[{"id":"e2","library_id":"lib","title":"Second","favorited":false}],"total":5,"offset":2,"limit":2,"next_cursor":"c3"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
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
            MockURLProtocol.setHandler { request in
                log.append(request)
                return .init(status: 204, headers: [:], body: Data())
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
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
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(json: #"{"id":"a/b","library_id":"lib","title":"Odd","favorited":false}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            _ = try await client.item(id: "a/b")
            #expect(box.request?.url?.absoluteString == "http://mariner.test:7797/api/v1/items/a%2Fb")
        }

        @Test("technical info and playback state decode; 404 state is nil")
        func technicalInfoAndPlaybackState() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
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
            MockURLProtocol.setHandler { _ in .init(status: 204, headers: [:], body: Data()) }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let state = try await client.updatePlaybackState(itemId: "m1", positionSeconds: 2, durationSeconds: 100)
            #expect(state == nil)
        }

        @Test("HLS session start, playlist fetch and end use expected routes")
        func hlsSessionLifecycle() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/items/m1/hls" {
                    return .init(json: #"{"session_id":"sess1","master_playlist_url":"/api/v1/hls/sess1/master.m3u8","active_tiers":["1080p","720p"],"duration_seconds":3600,"start_seconds":12.5}"#)
                }
                if path == "/api/v1/hls/sess1/master.m3u8" {
                    return .init(status: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data("#EXTM3U".utf8))
                }
                if path == "/api/v1/hls/sess1" {
                    return .init(status: 204, headers: [:], body: Data())
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let session = try await client.startHlsSession(itemId: "m1", startSeconds: 12.5, clientSessionId: "client-1")
            #expect(session.sessionId == "sess1")
            #expect(session.activeTiers == ["1080p", "720p"])
            #expect(session.startSeconds == 12.5)

            let startRequest = try #require(log.requests.first)
            let components = try #require(URLComponents(url: startRequest.url!, resolvingAgainstBaseURL: false))
            #expect(components.path == "/api/v1/items/m1/hls")
            #expect(components.queryItems?.first(where: { $0.name == "start_seconds" })?.value == "12.500")
            #expect(components.queryItems?.first(where: { $0.name == "client_session_id" })?.value == "client-1")

            let data = try await client.fetchData(path: session.masterPlaylistUrl)
            #expect(String(data: data, encoding: .utf8) == "#EXTM3U")

            try await client.endHlsSession(sessionId: "sess1", clientSessionId: "client-1")
            let endRequest = try #require(log.requests.last)
            #expect(endRequest.httpMethod == "DELETE")
            #expect(endRequest.url?.path == "/api/v1/hls/sess1")
            #expect(URLComponents(url: endRequest.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "client_session_id" })?.value == "client-1")
        }

        @Test("stream URL and media headers resolve the server contract")
        func streamURLAndHeaders() {
            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            #expect(client.streamURL(itemId: "m1")?.absoluteString == "http://mariner.test:7797/api/v1/items/m1/stream")
            #expect(client.mediaRequestHeaders() == ["Authorization": "Bearer t"])
            let anonymous = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            #expect(anonymous.mediaRequestHeaders().isEmpty)
            #expect(anonymous.resolvedURL(forPath: "/api/v1/hls/sess1/master.m3u8")?.absoluteString == "http://mariner.test:7797/api/v1/hls/sess1/master.m3u8")
        }

        @Test("theme boot, catalog and theme selection use the theme routes")
        func themes() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/theme/boot.js" {
                    let script = "(function(){var t={\"schema\":1,\"id\":\"mariner-light\",\"name\":\"Mariner Light\",\"tokens\":{\"background\":\"#f8fafc\",\"color-scheme\":\"light\"},\"layout\":{\"nav\":\"top\",\"navSet\":\"full\",\"targets\":\"standard\",\"density\":\"comfortable\",\"content\":\"wide\",\"hero\":\"cinema\",\"cards\":\"poster\",\"motion\":\"full\",\"chrome\":\"glass\",\"focus\":\"subtle\",\"typeScale\":\"standard\"},\"capabilities\":{\"showRatingText\":true}};var r=document.documentElement;})();"
                    return .init(status: 200, headers: ["Content-Type": "application/javascript"], body: Data(script.utf8))
                }
                if path == "/api/v1/themes" {
                    return .init(json: #"[{"id":"mariner-dark","name":"Mariner Dark","description":"Default","source":"builtin","active":true},{"id":"paper","name":"Paper","source":"upload","active":false}]"#)
                }
                if path == "/api/v1/me/theme" {
                    return .init(json: #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"paper","created_at":1,"updated_at":2}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let boot = try await client.themeBoot()
            #expect(boot.id == "mariner-light")
            #expect(boot.tokens["color-scheme"] == "light")
            let bootRequest = try #require(log.requests.first)
            #expect(bootRequest.url?.path == "/api/v1/theme/boot.js")
            #expect(bootRequest.value(forHTTPHeaderField: "Authorization") == "Bearer t")

            let catalog = try await client.themes()
            #expect(catalog.count == 2)
            #expect(catalog[0].active)
            #expect(catalog[1].source == "upload")

            let profile = try await client.setTheme(themeId: "paper")
            #expect(profile.themeId == "paper")
            let put = try #require(log.requests.last)
            #expect(put.httpMethod == "PUT")
            #expect(put.url?.path == "/api/v1/me/theme")
            let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(put)) as? [String: Any])
            #expect(body["theme_id"] as? String == "paper")

            _ = try await client.setTheme(themeId: nil)
            let clearRequest = try #require(log.requests.last)
            let clearBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(clearRequest)) as? [String: Any])
            #expect(clearBody.keys.contains("theme_id"))
            #expect(clearBody["theme_id"] is NSNull)
        }

        @Test("locale boot fetches and parses the locale boot script")
        func localeBoot() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                let script = #"window.__MARINER_LOCALE__={"serverDefault":"en","acceptLanguage":"fr-FR,fr;q=0.9","profileLanguage":""};"#
                return .init(status: 200, headers: ["Content-Type": "application/javascript"], body: Data(script.utf8))
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let payload = try await client.localeBoot()
            #expect(payload.serverDefault == "en")
            #expect(payload.acceptLanguage == "fr-FR,fr;q=0.9")
            #expect(payload.profileLanguage == "")
            let request = try #require(box.request)
            #expect(request.url?.path == "/api/v1/locale/boot.js")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        }

        @Test("preferences read, set and reset use the preferences routes")
        func preferences() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/me/preferences" {
                    return .init(json: #"{"preferences":[{"key":"interface.language","value":"fr","source":"profile","kind":"language","section":"interface","options":[],"hidden":false},{"key":"playback.autoplay_next","value":true,"source":"default","kind":"bool","section":"playback","options":[],"hidden":false}]}"#)
                }
                if path == "/api/v1/me/preferences/interface.language" {
                    if request.httpMethod == "PUT" {
                        return .init(json: #"{"key":"interface.language","value":"de","source":"profile","applied":true}"#)
                    }
                    return .init(status: 204, headers: [:], body: Data())
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let snapshot = try await client.preferences()
            #expect(snapshot.preferences.count == 2)
            #expect(snapshot.preferences[0].key == "interface.language")
            #expect(snapshot.preferences[0].value.stringValue == "fr")
            #expect(snapshot.preferences[1].value == .bool(true))

            let applied = try await client.setPreference(key: "interface.language", value: .string("de"))
            #expect(applied.applied)
            #expect(applied.value.stringValue == "de")
            let put = try #require(log.requests.first(where: { $0.httpMethod == "PUT" }))
            #expect(put.url?.path == "/api/v1/me/preferences/interface.language")
            let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(put)) as? [String: Any])
            #expect(body["value"] as? String == "de")

            try await client.deletePreference(key: "interface.language")
            let delete = try #require(log.requests.first(where: { $0.httpMethod == "DELETE" }))
            #expect(delete.url?.path == "/api/v1/me/preferences/interface.language")
        }

        @Test("player extras endpoints decode subtitles, markers, trickplay and next-up")
        func playerExtrasEndpoints() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/items/m1/subtitles" {
                    return .init(json: #"[{"id":"s1","media_item_id":"m1","format":"srt","source":"external","servable":true,"burnable":false,"forced":false,"is_default":true,"hearing_impaired":false,"language":"en","title":"English","created_at":1,"updated_at":2}]"#)
                }
                if path == "/api/v1/items/m1/subtitles/s1" {
                    return .init(status: 200, headers: ["Content-Type": "text/vtt"], body: Data("WEBVTT\n\n00:00.000 --> 00:01.000\nHello".utf8))
                }
                if path == "/api/v1/items/m1/markers" {
                    return .init(json: #"{"markers":[{"id":"i1","kind":"intro","start_seconds":1,"end_seconds":30,"source":"embedded"}],"analysis_status":"completed"}"#)
                }
                if path == "/api/v1/items/m1/trickplay" {
                    return .init(json: #"{"sprite_url":"/api/v1/items/m1/trickplay/sprite.jpg","thumb_width":320,"thumb_height":180,"tile_columns":10,"tile_rows":1,"interval_seconds":10,"frame_count":1,"frames":[{"t":0,"x":0,"y":0}]}"#)
                }
                if path == "/api/v1/items/m1/next-up" {
                    return .init(json: #"{"id":"e2","library_id":"lib","title":"Next Episode","favorited":false}"#)
                }
                if path == "/api/v1/items/m2/next-up" {
                    return .init(status: 204, headers: [:], body: Data())
                }
                if path == "/api/v1/items/m3/trickplay" {
                    return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let tracks = try await client.subtitles(itemId: "m1")
            #expect(tracks.count == 1)
            #expect(tracks[0].label == "English")
            let vtt = try await client.subtitleVTT(itemId: "m1", trackId: "s1")
            #expect(vtt.contains("Hello"))

            let markers = try await client.markers(itemId: "m1")
            #expect(markers.activeSkipMarker(at: 10)?.id == "i1")

            let manifest = try await client.trickplayManifest(itemId: "m1")
            #expect(manifest?.frame(at: 0)?.x == 0)
            let missing = try await client.trickplayManifest(itemId: "m3")
            #expect(missing == nil)

            let next = try await client.nextUp(itemId: "m1")
            #expect(next?.displayTitle == "Next Episode")
            let none = try await client.nextUp(itemId: "m2")
            #expect(none == nil)
        }

        @Test("discovery endpoints encode query parameters and decode responses")
        func discoveryEndpoints() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                switch path {
                case "/api/v1/search":
                    return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"Blue Hour","favorited":false}}],"people":[{"id":"p1","name":"A. Actor","credit_count":3,"created_at":1,"updated_at":2}],"suggestion":null,"total":1,"offset":0,"limit":20}"#)
                case "/api/v1/genres":
                    return .init(json: #"[{"id":"g1","name":"Drama","item_count":2,"created_at":1,"updated_at":2}]"#)
                case "/api/v1/people":
                    return .init(json: #"{"people":[{"id":"p1","name":"A. Actor","credit_count":3,"created_at":1,"updated_at":2}],"total":1,"offset":0,"limit":40}"#)
                case "/api/v1/people/p1":
                    return .init(json: #"{"id":"p1","name":"A. Actor","credit_count":3,"created_at":1,"updated_at":2}"#)
                case "/api/v1/browse/favorites":
                    return .init(json: #"{"items":[{"id":"m1","library_id":"lib","title":"Blue Hour","favorited":true}],"total":1,"offset":0,"limit":40,"next_cursor":null}"#)
                default:
                    return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
                }
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let search = try await client.search(query: "blue hour", type: "movie", offset: 0, limit: 10)
            #expect(search.items.first?.displayTitle == "Blue Hour")
            #expect(search.people.first?.creditCount == 3)
            let searchRequest = try #require(log.requests.last)
            let searchRequestURL = try #require(searchRequest.url)
            let searchURL = try #require(URLComponents(url: searchRequestURL, resolvingAgainstBaseURL: false))
            #expect(searchURL.queryItems?.first(where: { $0.name == "q" })?.value == "blue hour")
            #expect(searchURL.queryItems?.first(where: { $0.name == "type" })?.value == "movie")

            let genres = try await client.genres()
            #expect(genres.first?.itemCount == 2)

            let people = try await client.people(offset: 0, limit: 40, sort: .name, role: .actor)
            #expect(people.people.first?.id == "p1")
            let peopleRequest = try #require(log.requests.last)
            let peopleRequestURL = try #require(peopleRequest.url)
            let peopleURL = try #require(URLComponents(url: peopleRequestURL, resolvingAgainstBaseURL: false))
            #expect(peopleURL.queryItems?.first(where: { $0.name == "sort" })?.value == "name")
            #expect(peopleURL.queryItems?.first(where: { $0.name == "role" })?.value == "actor")

            let person = try await client.person(id: "p1")
            #expect(person.name == "A. Actor")

            let favorites = try await client.browseFavorites(
                BrowseRequest(scope: .favorites, sorts: [.addedDesc], limit: 40)
            )
            #expect(favorites.items.first?.favorited == true)
            let favRequest = try #require(log.requests.last)
            #expect(favRequest.httpMethod == "POST")
            let favBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(favRequest)) as? [String: Any])
            #expect((favBody["scope"] as? [String: Any])?["kind"] as? String == "favorites")
        }

        @Test("viewer management endpoints update profile, password and PIN")
        func viewerManagementEndpoints() async throws {
            let log = RequestLog()
            let userJSON = #"{"id":"p1","display_name":"Nour Updated","kind":"standard","max_content_rating":"PG-13"}"#
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/me/profile" { return .init(json: userJSON) }
                if path == "/api/v1/me/password" { return .init(json: #"{"status":"password_changed"}"#) }
                if path == "/api/v1/me/stats" {
                    return .init(json: #"{"total_watched_seconds":5400,"total_completed_items":3,"total_plays":4,"monthly":[{"month":"2026-11","watched_seconds":3600}]}"#)
                }
                if path == "/api/v1/me/devices" {
                    return .init(json: #"[{"id":"d1","kind":"web","name":"Living room TV","platform":"iOS","active_session_count":1,"session_count":2,"last_seen_at":1700000000,"user_id":"u1"}]"#)
                }
                if path == "/api/v1/me/devices/d1/revoke" { return .init(status: 204, headers: [:], body: Data()) }
                if path == "/api/v1/auth/pin-override" {
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"incorrect PIN"}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let profile = try await client.updateProfile(displayName: "Nour Updated", avatarKey: "38")
            #expect(profile.displayName == "Nour Updated")
            let profileRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/me/profile" }))
            let profileBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(profileRequest)) as? [String: Any])
            #expect(profileBody["display_name"] as? String == "Nour Updated")
            #expect(profileBody["avatar_key"] as? String == "38")

            try await client.changePassword(currentPassword: "old", newPassword: "new-password")
            let passwordRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/me/password" }))
            let passwordBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(passwordRequest)) as? [String: Any])
            #expect(passwordBody["current_password"] as? String == "old")
            #expect(passwordBody["new_password"] as? String == "new-password")

            let stats = try await client.userStats()
            #expect(stats.totalCompletedItems == 3)
            #expect(stats.monthly.first?.month == "2026-11")

            let devices = try await client.devices()
            #expect(devices.first?.displayName == "Living room TV")
            #expect(devices.first?.activeSessionCount == 1)
            try await client.revokeDevice(id: "d1")
            let revoke = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/me/devices/d1/revoke" }))
            #expect(revoke.httpMethod == "POST")

            do {
                try await client.overridePin("9999")
                Issue.record("expected wrong PIN to throw")
            } catch let error as MarinerError {
                if case let .server(status, _, _) = error {
                    #expect(status == 401)
                } else {
                    Issue.record("expected credential-style server error, got \(error)")
                }
            }
        }

        @Test("collections, activity and smart playlist endpoints use expected routes")
        func collectionsActivityPlaylistsEndpoints() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/collections" {
                    if request.httpMethod == "POST" {
                        return .init(json: #"{"id":"c2","name":"New","item_count":0,"created_at":1,"updated_at":2}"#)
                    }
                    return .init(json: #"[{"id":"c1","name":"Comfort","item_count":2,"contains_target":true,"created_at":1,"updated_at":2}]"#)
                }
                if path == "/api/v1/collections/c1" || path == "/api/v1/collections/c2" {
                    if request.httpMethod == "DELETE" { return .init(status: 204, headers: [:], body: Data()) }
                    return .init(json: #"{"id":"c1","name":"Renamed","item_count":2,"created_at":1,"updated_at":2}"#)
                }
                if path == "/api/v1/collections/c1/items" || path.hasPrefix("/api/v1/collections/c1/items/") {
                    return .init(status: 204, headers: [:], body: Data())
                }
                if path == "/api/v1/activity-feed" {
                    return .init(json: #"{"items":[{"id":"a1","event_name":"library.scan_completed","event_data":{},"created_at":1700000000}],"total":1}"#)
                }
                if path == "/api/v1/smart-playlists" {
                    if request.httpMethod == "POST" {
                        return .init(json: #"{"id":"sp1","name":"Recent","rules":{"kind":"clause","field":"kind","operator":"eq","value":{"type":"text","value":"movie"}},"sorts":["added_desc"],"created_at":1,"updated_at":2}"#)
                    }
                    return .init(json: #"[{"id":"sp1","name":"Recent","rules":null,"sorts":null,"created_at":1,"updated_at":2}]"#)
                }
                if path == "/api/v1/smart-playlists/sp1" {
                    if request.httpMethod == "DELETE" { return .init(status: 204, headers: [:], body: Data()) }
                    return .init(json: #"{"id":"sp1","name":"Renamed","rules":null,"sorts":null,"created_at":1,"updated_at":2}"#)
                }
                if path == "/api/v1/smart-playlists/sp1/items" {
                    return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}}],"total":1,"offset":0,"limit":40,"next_cursor":null}"#)
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let collections = try await client.collections(containsItemId: "m1")
            #expect(collections.first?.containsTarget == true)
            let collectionsRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/collections" }))
            let collectionsURL = try #require(collectionsRequest.url)
            let components = try #require(URLComponents(url: collectionsURL, resolvingAgainstBaseURL: false))
            #expect(components.queryItems?.contains(URLQueryItem(name: "contains_item_id", value: "m1")) == true)
            let created = try await client.createCollection(name: "New")
            #expect(created.name == "New")
            _ = try await client.renameCollection(id: "c1", name: "Renamed")
            try await client.addCollectionItem(collectionId: "c1", itemId: "m1")
            try await client.addCollectionShow(collectionId: "c1", showId: "s1")
            let showAdd = try #require(log.requests.last(where: { $0.url?.path == "/api/v1/collections/c1/items" }))
            let showBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(showAdd)) as? [String: Any])
            #expect(showBody["show_id"] as? String == "s1")
            try await client.removeCollectionItem(collectionId: "c1", itemId: "m1")
            try await client.deleteCollection(id: "c2")

            let feed = try await client.activityFeed(page: 0, perPage: 50)
            #expect(feed.items.first?.eventName == "library.scan_completed")

            let playlists = try await client.smartPlaylists()
            #expect(playlists.first?.rules == .null)
            let newPlaylist = try await client.createSmartPlaylist(
                name: "Recent",
                rules: BrowseFilter(kind: "movie").node?.jsonValue,
                sorts: ["added_desc"]
            )
            #expect(newPlaylist.id == "sp1")
            let createRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/smart-playlists" && $0.httpMethod == "POST" }))
            let createBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(createRequest)) as? [String: Any])
            #expect(createBody["sorts"] as? [String] == ["added_desc"])
            _ = try await client.updateSmartPlaylist(id: "sp1", name: "Renamed", rules: nil, sorts: [])
            let items = try await client.smartPlaylistItems(id: "sp1")
            #expect(items.items.count == 1)
            try await client.deleteSmartPlaylist(id: "sp1")
        }

        @Test("party endpoints and room SSE events decode")
        func partyEndpointsAndStream() async throws {
            let detailJSON = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
            let liveJSON = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":{"playing":true,"position_seconds":12,"session":{"session_id":"hs1","session_start_seconds":0,"tier_names":["1080p"],"subtitle_track_id":null}}}"#
            let sse = "event: party.chat\ndata: {\"event\":\"party.chat\",\"message\":{\"id\":1,\"kind\":\"text\",\"user_id\":\"u1\",\"display_name\":\"Nour\",\"body\":\"Hi\"}}\n\nevent: party.ended\ndata: {\"event\":\"party.ended\",\"reason\":\"stream_failed\"}\n\n"
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/parties" {
                    if request.httpMethod == "POST" { return .init(json: detailJSON) }
                    return .init(json: #"[{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","seat_count":1,"created_by_name":"Nour"}]"#)
                }
                if path == "/api/v1/parties/p1" { return .init(json: detailJSON) }
                if path == "/api/v1/parties/p1/join" || path == "/api/v1/parties/p1/ready" { return .init(json: detailJSON) }
                if path == "/api/v1/parties/p1/start" { return .init(json: liveJSON) }
                if path == "/api/v1/parties/p1/leave" || path == "/api/v1/parties/p1/chat" || path == "/api/v1/parties/p1/control" {
                    return .init(status: 204, headers: [:], body: Data())
                }
                if path == "/api/v1/parties/p1/events" {
                    return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "t", session: makeStubURLSession())
            let parties = try await client.parties()
            #expect(parties.first?.isLive == false)
            let created = try await client.createParty(itemId: "m1")
            #expect(created.id == "p1")
            let joined = try await client.joinParty(id: "p1")
            #expect(joined.seats.first?.ready == false)
            _ = try await client.setPartyReady(id: "p1", ready: true)
            let readyRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/parties/p1/ready" }))
            let readyBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(readyRequest)) as? [String: Any])
            #expect(readyBody["ready"] as? Bool == true)
            let started = try await client.startParty(id: "p1")
            #expect(started.isLive)
            #expect(started.transport?.session?.sessionId == "hs1")
            try await client.sendPartyChat(id: "p1", kind: .text, body: "Hi")
            let chatRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/parties/p1/chat" }))
            let chatBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(chatRequest)) as? [String: Any])
            #expect(chatBody["kind"] as? String == "text")
            #expect(chatBody["body"] as? String == "Hi")
            try await client.controlParty(id: "p1", action: .seek(position: 42.5))
            let controlRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/parties/p1/control" }))
            let controlBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(controlRequest)) as? [String: Any])
            #expect(controlBody["action"] as? String == "seek")
            #expect(controlBody["position"] as? Double == 42.5)
            try await client.controlParty(id: "p1", action: .setSubtitle(trackId: "t1"))
            let subtitleRequest = try #require(log.requests.last(where: { $0.url?.path == "/api/v1/parties/p1/control" }))
            let subtitleBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(subtitleRequest)) as? [String: Any])
            #expect(subtitleBody["track_id"] as? String == "t1")
            try await client.leaveParty(id: "p1")

            var events: [PartyRoomEvent] = []
            for try await event in client.partyEventStream(id: "p1") {
                events.append(event)
            }
            #expect(events.count == 2)
            if case let .chat(message) = events.first {
                #expect(message.body == "Hi")
            } else {
                Issue.record("expected chat event first")
            }
            if case let .ended(reason) = events.last {
                #expect(reason == "stream_failed")
            } else {
                Issue.record("expected ended event last")
            }
        }

        @Test("credentials stay scoped to scheme, host, port and base path")
        func credentialScope() async throws {
            let log = RequestLog()
            MockURLProtocol.setHandler { request in
                log.append(request)
                return .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([0xFF]))
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(
                baseURL: URL(string: "http://mariner.test:7797")!,
                token: "secret",
                deviceToken: "device",
                session: makeStubURLSession()
            )
            _ = try await client.fetchImageData(path: "http://mariner.test:7999/image.jpg")
            _ = try await client.fetchImageData(path: "https://mariner.test:7797/image.jpg")
            _ = try await client.fetchImageData(path: "http://mariner.test:7797/api/v1/image.jpg")

            let requests = log.requests
            #expect(requests.count == 3)
            #expect(requests[0].value(forHTTPHeaderField: "Authorization") == nil)
            #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
            #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer secret")

            let prefixedClient = MarinerClient(
                baseURL: URL(string: "http://mariner.test:7797/mariner")!,
                token: "secret",
                session: makeStubURLSession()
            )
            _ = try await prefixedClient.fetchImageData(path: "http://mariner.test:7797/other/image.jpg")
            _ = try await prefixedClient.fetchImageData(path: "http://mariner.test:7797/mariner/image.jpg")
            let prefixed = log.requests.suffix(2)
            #expect(prefixed.first?.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(prefixed.last?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        }

        @Test("redirect policy strips credentials on cross-origin redirects")
        func redirectPolicy() throws {
            var request = URLRequest(url: URL(string: "https://cdn.example.com/image.jpg")!)
            request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
            request.setValue("device", forHTTPHeaderField: "X-Mariner-Device")
            let origin = URL(string: "https://mariner.example.com/api/v1/image")!

            let crossOrigin = MarinerRedirectPolicy.strippingCredentials(from: request, originURL: origin)
            #expect(crossOrigin.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(crossOrigin.value(forHTTPHeaderField: "X-Mariner-Device") == nil)

            var sameOriginRequest = URLRequest(url: URL(string: "https://mariner.example.com/api/v1/other")!)
            sameOriginRequest.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
            let sameOrigin = MarinerRedirectPolicy.strippingCredentials(from: sameOriginRequest, originURL: origin)
            #expect(sameOrigin.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        }

        @Test("GET requests retry transient failures while POST does not")
        func retryPolicy() async throws {
            let log = RequestLog()
            let homeJSON = #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}"#
            MockURLProtocol.setHandler { request in
                log.append(request)
                if request.url?.path == "/api/v1/home" {
                    return log.requests.count == 1
                        ? .init(status: 503, json: #"{"code":"busy","message":"try later"}"#)
                        : .init(json: homeJSON)
                }
                return .init(status: 503, json: #"{"code":"busy","message":"try later"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(
                baseURL: baseURL,
                token: "t",
                session: makeStubURLSession(),
                retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
            )
            _ = try await client.home()
            #expect(log.requests.count == 2)

            let loginClient = MarinerClient(baseURL: baseURL, session: makeStubURLSession(), retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0))
            do {
                _ = try await loginClient.login(username: "u", password: "p")
                Issue.record("expected POST failure")
            } catch {
                #expect(log.requests.count == 3)
            }
        }

        @Test("does not leak credentials to an absolute third-party image URL")
        func externalImageOmitsAuth() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([0xFF, 0xD8]))
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "secret", session: makeStubURLSession())
            _ = try await client.fetchImageData(path: "https://cdn.example.com/headshot.jpg")

            let request = try #require(box.request)
            #expect(request.url?.host == "cdn.example.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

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

    @Suite("SessionStore")
    @MainActor
    struct SessionStoreTests {
        private let meJSON = #"{"id":"u1","username":"nour","display_name":"Nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#
        private let authJSON = """
        {"token":"token-1","user":{"id":"u1","username":"nour","display_name":"Nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}}
        """

        @Test("signs in, persists the session, and signs out")
        func signInAndSignOut() async throws {
            MockURLProtocol.setHandler { request in
                if request.url?.path.hasSuffix("/auth/login") == true {
                    return .init(
                        headers: [
                            "Content-Type": "application/json",
                            "Set-Cookie": "mariner_device=dev-9; Path=/"
                        ],
                        json: authJSON
                    )
                }
                return .init(json: #"{"status":"ok"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let persistence = InMemorySessionPersistence()
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())
            #expect(store.state.isSignedOut)

            let user = try await store.signIn(serverAddress: "mariner.test:7797/", username: "nour", password: "pw")
            #expect(user.username == "nour")
            #expect(store.notice == nil)

            let session = try #require(store.currentSession)
            #expect(session.serverURL.absoluteString == "http://mariner.test:7797")
            #expect(session.token == "token-1")
            #expect(session.deviceToken == "dev-9")

            let saved = try #require(persistence.load())
            #expect(saved.token == "token-1")
            #expect(saved.deviceToken == "dev-9")
            #expect(saved.user.username == "nour")

            store.signOut()
            #expect(store.state.isSignedOut)
            #expect(persistence.load() == nil)
        }

        @Test("rejects an invalid server address before any request")
        func invalidServerAddress() async {
            let store = SessionStore(persistence: InMemorySessionPersistence(), session: makeStubURLSession())
            await #expect(throws: MarinerError.invalidServerAddress) {
                _ = try await store.signIn(serverAddress: "ftp://nope", username: "a", password: "b")
            }
        }

        @Test("restores a saved session from persistence")
        func restoresSavedSession() {
            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: "dev-9",
                user: User(
                    id: "u1",
                    username: "nour",
                    displayName: "Nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let store = SessionStore(
                persistence: InMemorySessionPersistence(initial: saved),
                session: makeStubURLSession()
            )
            #expect(store.currentSession?.token == "token-1")
        }

        @Test("validation refreshes the user on success")
        func validationRefreshesUser() async {
            MockURLProtocol.setHandler { _ in .init(json: meJSON) }
            defer { MockURLProtocol.setHandler(nil) }

            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    displayName: "Old name",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Old name", kind: "standard")
                )
            )
            let persistence = InMemorySessionPersistence(initial: saved)
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())

            await store.validateRestoredSession()

            #expect(store.currentSession?.user.effectiveDisplayName == "Nour")
            #expect(persistence.load()?.user.displayName == "Nour")
        }

        @Test("validation clears an expired session")
        func validationExpiresSession() async {
            MockURLProtocol.setHandler { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
            defer { MockURLProtocol.setHandler(nil) }

            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "expired",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let persistence = InMemorySessionPersistence(initial: saved)
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())

            await store.validateRestoredSession()

            #expect(store.state.isSignedOut)
            #expect(persistence.load() == nil)
            #expect(store.notice == AppStrings.english.errors.unauthorized)
        }

        @Test("profile updates refresh the cached user and persisted session")
        func updateProfile() {
            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    displayName: "Nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let persistence = InMemorySessionPersistence(initial: saved)
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())
            let updated = UserProfile(id: "p1", displayName: "Nour Updated", kind: "standard", themeId: "paper")
            store.updateProfile(updated)
            #expect(store.currentSession?.user.profile == updated)
            #expect(persistence.load()?.user.profile == updated)
            #expect(store.currentSession?.token == "token-1")
        }

        @Test("offline validation keeps the cached session")
        func validationKeepsSessionOffline() async {
            MockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
            defer { MockURLProtocol.setHandler(nil) }

            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let store = SessionStore(persistence: InMemorySessionPersistence(initial: saved), session: makeStubURLSession())

            await store.validateRestoredSession()

            #expect(store.currentSession?.token == "token-1")
        }
    }
}

private extension SessionStore.State {
    var isSignedOut: Bool {
        if case .signedOut = self { return true }
        return false
    }
}
