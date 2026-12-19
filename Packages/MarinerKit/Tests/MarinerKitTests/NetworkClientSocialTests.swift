import Foundation
import Testing
@testable import MarinerKit

@Suite("MarinerClient social")
struct SocialClientTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    @Test("collections, activity and smart playlist endpoints use expected routes")
    func collectionsActivityPlaylistsEndpoints() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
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
                    return .init(status: 201, json: #"{"id":"sp1","name":"Recent","rules":{"kind":"clause","field":"kind","operator":"eq","value":{"type":"text","value":"movie"}},"sorts":"added_desc","created_at":1,"updated_at":2}"#)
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
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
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
        #expect(newPlaylist.sorts == ["added_desc"])
        let createRequest = try #require(log.requests.first(where: { $0.url?.path == "/api/v1/smart-playlists" && $0.httpMethod == "POST" }))
        let createBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(createRequest)) as? [String: Any])
        #expect(createBody["sorts"] as? [String] == ["added_desc"])
        _ = try await client.updateSmartPlaylist(id: "sp1", name: "Renamed", rules: nil, sorts: [])
        let items = try await client.smartPlaylistItems(id: "sp1")
        #expect(items.items.count == 1)
        try await client.deleteSmartPlaylist(id: "sp1")
    }

    @Test("list, rename and PUT round trip saved rules and ordered tokens", arguments: [
        (#","sorts":"runtime_desc,title_asc,size_desc""#, ["runtime_desc", "title_asc", "size_desc"]),
        (#","sorts":"""#, []), (#","sorts":null"#, []), ("", [])
    ])
    @MainActor
    func playlistRoundTrip(field: String, expected: [String]) async throws {
        let rules = """
        {"kind":"group","conjunction":"or","children":[
          {"kind":"clause","field":"watched","operator":"eq","value":{"type":"bool","value":false}},
          {"kind":"clause","field":"year","operator":"gte","value":{"type":"number","value":2020}}
        ]}
        """
        let response = #"{"id":"sp1","name":"Recent","created_at":1,"updated_at":2,"rules":\#(rules)\#(field)}"#
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.httpMethod == "GET" { return .init(json: "[\(response)]") }
            return .init(json: response.replacingOccurrences(of: "Recent", with: "Renamed"))
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = SmartPlaylistsStore()
        await store.load(client: client)
        let existing = try #require(store.playlists.first)
        let draft = SmartPlaylistDraft(existing)
        #expect(draft.sorts == expected)
        let saved = await store.save(editing: existing, name: "Renamed", rules: draft.rules,
                                     sorts: draft.sorts, client: client)
        #expect(saved?.name == "Renamed")
        #expect(saved?.sorts == existing.sorts)
        let request = try #require(log.requests.last)
        #expect(request.httpMethod == "PUT")
        let body = try JSONDecoder().decode([String: JSONValue].self, from: requestBodyData(request))
        #expect(body["sorts"] == .array(expected.map(JSONValue.string)))
        #expect(body["rules"] == existing.rules)
        #expect(body["name"] == .string("Renamed"))
    }

    @Test("party endpoints and room SSE events decode")
    func partyEndpointsAndStream() async throws {
        let detailJSON = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":null}"#
        let liveJSON = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":6960,"recent_chat":[],"transport":{"playing":true,"position_seconds":12,"session":{"session_id":"hs1","session_start_seconds":0,"tier_names":["1080p"],"subtitle_track_id":null}}}"#
        let sse = "event: party.chat\ndata: {\"event\":\"party.chat\",\"message\":{\"id\":1,\"kind\":\"text\",\"user_id\":\"u1\",\"display_name\":\"Nour\",\"body\":\"Hi\"}}\n\nevent: party.ended\ndata: {\"event\":\"party.ended\",\"reason\":\"stream_failed\"}\n\n"
        let log = RequestLog()
        let stub = StubSession { request in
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
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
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
        #expect(subtitleBody["action"] as? String == "set_subtitle")
        #expect(subtitleBody["track_id"] as? String == "t1")
        try await client.controlParty(id: "p1", action: .setSubtitle(trackId: nil))
        let clearRequest = try #require(log.requests.last(where: { $0.url?.path == "/api/v1/parties/p1/control" }))
        let clearBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(clearRequest)) as? [String: Any])
        #expect(clearBody["action"] as? String == "set_subtitle")
        #expect(clearBody.keys.contains("track_id"))
        #expect(clearBody["track_id"] is NSNull)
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

}
