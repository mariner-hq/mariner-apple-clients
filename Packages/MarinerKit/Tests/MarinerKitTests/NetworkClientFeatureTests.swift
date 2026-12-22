import Foundation
import Testing
@testable import MarinerKit

@Suite("MarinerClient features")
struct FeatureClientTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    @Test("theme boot, catalog and theme selection use the theme routes")
    func themes() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/theme/boot.js" {
                let script = "(function(){var t={\"schema\":1,\"id\":\"mariner-light\",\"name\":\"Mariner Light\",\"tokens\":{\"background\":\"#f8fafc\",\"color-scheme\":\"light\"},\"layout\":{\"nav\":\"top\",\"navSet\":\"full\",\"targets\":\"standard\",\"density\":\"comfortable\",\"content\":\"wide\",\"hero\":\"cinema\",\"cards\":\"poster\",\"motion\":\"full\",\"chrome\":\"glass\",\"focus\":\"subtle\",\"typeScale\":\"standard\"},\"capabilities\":{\"showRatingText\":true}};var r=document.documentElement;window.__MARINER_THEME_ENGINE__=true;window.__MARINER_THEME__=t;})();"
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
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let boot = try await client.themeBoot()
        #expect(boot.id == "mariner-light")
        #expect(boot.tokens["color-scheme"] == "light")
        let payload = try await client.themeBootPayload()
        #expect(payload.theme.id == "mariner-light")
        #expect(payload.engineEnabled)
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
        let stub = StubSession { request in
            box.set(request)
            let script = #"window.__MARINER_LOCALE__={"serverDefault":"en","acceptLanguage":"fr-FR,fr;q=0.9","profileLanguage":""};"#
            return .init(status: 200, headers: ["Content-Type": "application/javascript"], body: Data(script.utf8))
        }
        defer { stub.invalidate() }

        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: stub.session,
            acceptLanguage: "fr-FR,fr;q=0.9"
        )
        let payload = try await client.localeBoot()
        #expect(payload.serverDefault == "en")
        #expect(payload.acceptLanguage == "fr-FR,fr;q=0.9")
        #expect(payload.profileLanguage == "")
        let request = try #require(box.request)
        #expect(request.url?.path == "/api/v1/locale/boot.js")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "fr-FR,fr;q=0.9")
    }

    @Test("download request sends hdr only on explicit opt-in and decodes delivered mode")
    func downloadRequestHDR() async throws {
        let log = RequestLog()
        let response = #"{"id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"queued","tier_name":"1080p","container":"mp4","video_codec":"hevc","audio_codec":"aac","hdr":true,"delivered_mode":"hdr10","estimated_bytes":1,"created_at":1}"#
        let stub = StubSession { request in
            log.append(request)
            return .init(json: response)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let requested = try await client.requestDownload(
            itemId: "m1",
            tier: "1080p",
            videoCodec: "hevc",
            subtitleTrackId: nil,
            hdr: true
        )
        #expect(requested.hdr == true)
        #expect(requested.deliveredMode == "hdr10")
        let hdrRequest = try #require(log.requests.first)
        let hdrBody = try #require(
            JSONSerialization.jsonObject(with: requestBodyData(hdrRequest)) as? [String: Any]
        )
        #expect(hdrBody["hdr"] as? Bool == true)

        _ = try await client.requestDownload(itemId: "m1", tier: "1080p", videoCodec: "h264")
        let defaultRequest = try #require(log.requests.last)
        let defaultBody = try #require(
            JSONSerialization.jsonObject(with: requestBodyData(defaultRequest)) as? [String: Any]
        )
        #expect(defaultBody["hdr"] == nil)
    }

    @Test("preferences read, set and reset use the preferences routes")
    func preferences() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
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
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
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
        let stub = StubSession { request in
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
            if path == "/api/v1/items/m4/trickplay" {
                return .init(
                    status: 503,
                    json: #"{"code":"service_unavailable","message":"trickplay not configured"}"#
                )
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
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
        let unavailable = try await client.trickplayManifest(itemId: "m4")
        #expect(unavailable == nil)

        let next = try await client.nextUp(itemId: "m1")
        #expect(next?.displayTitle == "Next Episode")
        let none = try await client.nextUp(itemId: "m2")
        #expect(none == nil)
    }

    @Test("discovery endpoints encode query parameters and decode responses")
    func discoveryEndpoints() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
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
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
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
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/profile" { return .init(json: userJSON) }
            if path == "/api/v1/me/password" { return .init(json: viewerPasswordChangedJSON) }
            if path == "/api/v1/me/stats" {
                return .init(json: #"{"total_watched_seconds":5400,"total_completed_items":3,"total_plays":4,"monthly":[{"month":"2026-11","watched_seconds":3600}]}"#)
            }
            if path == "/api/v1/me/devices" {
                return .init(json: #"[{"id":"d1","kind":"web","name":"Living room TV","platform":"iOS","active_session_count":1,"session_count":2,"last_seen_at":1700000000,"user_id":"u1"}]"#)
            }
            if path == "/api/v1/me/devices/d1/revoke" { return .init(status: 204, headers: [:], body: Data()) }
            if path == "/api/v1/auth/pin-override" {
                return .init(status: 401, json: viewerIncorrectPinJSON)
            }
            if path == "/api/v1/auth/me" { return .init(json: viewerMeJSON) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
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
        #expect(log.requests.filter { $0.url?.path == "/api/v1/auth/pin-override" }.count == 1)
        #expect(log.requests.suffix(2).compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
    }

    @Test("wrong current password stays a credential rejection after session validation")
    func wrongCurrentPassword() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/me/password":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"invalid username or password"}"#)
            case "/api/v1/auth/me":
                return .init(json: viewerMeJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        do {
            try await client.changePassword(currentPassword: "wrong", newPassword: "new-password")
            Issue.record("expected wrong current password to throw")
        } catch let error as MarinerError {
            #expect(error == .server(status: 401, code: "unauthorized", message: "invalid username or password"))
            #expect(!error.isUnauthorized)
        }

        #expect(log.requests.compactMap { $0.url?.path } == ["/api/v1/me/password", "/api/v1/auth/me"])
        let validation = try #require(log.requests.last)
        #expect(validation.httpMethod == "GET")
        #expect(validation.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        #expect(requestBodyData(validation).isEmpty)
    }

    @Test("expired bearer on password change maps to unauthorized after session validation")
    func expiredBearerOnPasswordChange() async throws {
        let log = RequestLog()
        let unauthorized = #"{"code":"unauthorized","message":"authentication required"}"#
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/me/password", "/api/v1/auth/me":
                return .init(status: 401, json: unauthorized)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "expired-token", session: stub.session)
        await #expect(throws: MarinerError.unauthorized) {
            try await client.changePassword(currentPassword: "old", newPassword: "new-password")
        }
        #expect(log.requests.compactMap { $0.url?.path } == ["/api/v1/me/password", "/api/v1/auth/me"])
        let validation = try #require(log.requests.last)
        #expect(validation.httpMethod == "GET")
        #expect(validation.value(forHTTPHeaderField: "Authorization") == "Bearer expired-token")
    }

    @Test("offline validation reports connectivity rather than rejecting credentials or expiring the session")
    func passwordChangeValidationFailure() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/me/password":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"invalid username or password"}"#)
            case "/api/v1/auth/me":
                throw URLError(.notConnectedToInternet)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        await #expect(throws: MarinerError.transport(AppLanguage.strings.errors.transportOffline)) {
            try await client.changePassword(currentPassword: "wrong", newPassword: "new-password")
        }
        #expect(log.requests.compactMap { $0.url?.path } == ["/api/v1/me/password", "/api/v1/auth/me"])
    }

    @Test("non-401 password failures never trigger session validation")
    func passwordChangeNonUnauthorizedFailures() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"new password too short"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        do {
            try await client.changePassword(currentPassword: "old", newPassword: "short")
            Issue.record("expected short password to throw")
        } catch let error as MarinerError {
            #expect(error == .server(
                status: 422,
                code: "unprocessable_entity",
                message: AppLanguage.strings.errors.requestRejected
            ))
        }

        stub.setHandler { request in
            log.append(request)
            return .init(
                status: 429,
                headers: ["Retry-After": "5"],
                json: #"{"code":"rate_limited","message":"slow down"}"#
            )
        }
        await #expect(throws: MarinerError.rateLimited(retryAfterSeconds: 5)) {
            try await client.changePassword(currentPassword: "old", newPassword: "new-password")
        }
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/me/password",
            "/api/v1/me/password",
        ])
    }

    @Test("wrong PIN stays a credential rejection after one session validation without replay")
    func wrongPin() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                return .init(json: viewerMeJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        do {
            try await client.overridePin("9999")
            Issue.record("expected wrong PIN to throw")
        } catch let error as MarinerError {
            #expect(error == .server(status: 401, code: "unauthorized", message: "incorrect PIN"))
            #expect(!error.isUnauthorized)
        }
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
        let pinRequest = try #require(log.requests.first)
        #expect(pinRequest.httpMethod == "POST")
        let pinBody = try #require(
            JSONSerialization.jsonObject(with: requestBodyData(pinRequest)) as? [String: Any]
        )
        #expect(pinBody["pin"] as? String == "9999")
        let validation = try #require(log.requests.last)
        #expect(validation.httpMethod == "GET")
        #expect(validation.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        #expect(requestBodyData(validation).isEmpty)
    }

    @Test("expired bearer on PIN override maps to unauthorized after one session validation")
    func expiredBearerOnPinOverride() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override", "/api/v1/auth/me":
                return .init(status: 401, json: viewerUnauthorizedJSON)
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "expired-token", session: stub.session)
        await #expect(throws: MarinerError.unauthorized) {
            try await client.overridePin("9999")
        }
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
        let validation = try #require(log.requests.last)
        #expect(validation.httpMethod == "GET")
        #expect(validation.value(forHTTPHeaderField: "Authorization") == "Bearer expired-token")
    }

    @Test("PIN override propagates validation errors and connectivity failures")
    func pinOverrideValidationFailures() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                return .init(
                    status: 422,
                    json: #"{"code":"unprocessable_entity","message":"profile validation failed"}"#
                )
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        await #expect(throws: MarinerError.server(
            status: 422,
            code: "unprocessable_entity",
            message: AppLanguage.strings.errors.requestRejected
        )) {
            try await client.overridePin("9999")
        }

        stub.setHandler { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                throw URLError(.notConnectedToInternet)
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        await #expect(throws: MarinerError.transport(AppLanguage.strings.errors.transportOffline)) {
            try await client.overridePin("9999")
        }
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
    }

    @Test("cancelling PIN session validation propagates cancellation without replaying the PIN")
    func pinOverrideValidationCancellation() async throws {
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/pin-override":
                return .init(status: 401, json: viewerIncorrectPinJSON)
            case "/api/v1/auth/me":
                return barrier.hold(.init(json: viewerMeJSON))
            default:
                return .init(status: 404, json: viewerMissingJSON)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        let request = Task { try await client.overridePin("9999") }
        await barrier.waitForRequest()
        request.cancel()
        barrier.release()
        await #expect(throws: CancellationError.self) {
            try await request.value
        }
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/me",
        ])
        #expect(log.requests.filter { $0.url?.path == "/api/v1/auth/pin-override" }.count == 1)
    }

    @Test("non-401 PIN failures never trigger session validation")
    func pinOverrideNonUnauthorizedFailures() async throws {
        let log = RequestLog()
        let message = "this account has no content restriction to lift"
        let stub = StubSession { request in
            log.append(request)
            return .init(
                status: 422,
                json: #"{"code":"unprocessable_entity","message":"\#(message)"}"#
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "session-token", session: stub.session)
        do {
            try await client.overridePin("1234")
            Issue.record("expected unconfigured PIN to throw")
        } catch let error as MarinerError {
            #expect(error == .server(
                status: 422,
                code: "unprocessable_entity",
                message: AppLanguage.strings.errors.requestRejected
            ))
        }

        stub.setHandler { request in
            log.append(request)
            return .init(
                status: 429,
                headers: ["Retry-After": "5"],
                json: #"{"code":"rate_limited","message":"slow down"}"#
            )
        }
        await #expect(throws: MarinerError.rateLimited(retryAfterSeconds: 5)) {
            try await client.overridePin("1234")
        }
        #expect(log.requests.compactMap { $0.url?.path } == [
            "/api/v1/auth/pin-override",
            "/api/v1/auth/pin-override",
        ])
    }

}
