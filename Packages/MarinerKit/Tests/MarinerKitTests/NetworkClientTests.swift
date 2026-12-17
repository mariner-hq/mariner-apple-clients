import Foundation
import Testing
@testable import MarinerKit

extension NetworkTests {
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
}
