import Foundation
import Testing
@testable import MarinerKit

@Suite("Party events and smart playlist models")
struct PartyAndPlaylistTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("parses party room SSE payloads")
    func parsesPartyEvents() throws {
        let chat = #"{"event":"party.chat","message":{"id":7,"kind":"text","user_id":"u1","display_name":"Nour","body":"Hi","avatar_key":null}}"#
        guard case let .chat(message)? = PartyRoomEvent.parse(Data(chat.utf8)) else {
            Issue.record("expected chat event")
            return
        }
        #expect(message.id == 7)
        #expect(message.body == "Hi")

        let updated = #"{"event":"party.updated","state":"live","seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true}],"transport":{"playing":true,"position_seconds":42.5,"session":{"session_id":"s1","session_start_seconds":10,"tier_names":["1080p"],"subtitle_track_id":null}}}"#
        guard case let .updated(state, seats, transport)? = PartyRoomEvent.parse(Data(updated.utf8)) else {
            Issue.record("expected updated event")
            return
        }
        #expect(state == "live")
        #expect(seats.first?.connected == true)
        #expect(transport?.session?.sessionId == "s1")

        let ended = #"{"event":"party.ended","reason":"stream_failed"}"#
        guard case let .ended(reason)? = PartyRoomEvent.parse(Data(ended.utf8)) else {
            Issue.record("expected ended event")
            return
        }
        #expect(reason == "stream_failed")
        #expect(PartyRoomEvent.parse(Data("not json".utf8)) == nil)
    }

    @Test("decodes party details and merges room updates")
    func partyDetailMerging() throws {
        let json = """
        {"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/art.jpg","state":"lobby",
         "created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},
         "seats":[{"user_id":"u1","display_name":"Nour","ready":false,"connected":true,"avatar_key":null}],
         "duration_seconds":6960,"recent_chat":[],"transport":null}
        """
        var detail = try decoder.decode(PartyDetail.self, from: Data(json.utf8))
        #expect(!detail.isLive)
        #expect(detail.seat(for: "u1")?.connected == true)
        detail = detail.merging(state: "live", transport: PartyTransport(playing: true, positionSeconds: 3, pausedBy: nil, session: nil))
        #expect(detail.isLive)
        #expect(detail.transport?.playing == true)
        let message = try decoder.decode(
            PartyChatMessage.self,
            from: Data(#"{"id":1,"kind":"reaction","user_id":"u2","display_name":"Sam","body":"🔥"}"#.utf8)
        )
        detail = detail.appendingChat(message)
        detail = detail.appendingChat(message)
        #expect(detail.recentChat.count == 1)
    }

    @Test("browse filter decodes saved clauses and ignores unknown ones")
    func filterFromJSON() {
        let json = """
        {"kind":"group","conjunction":"and","children":[
          {"kind":"clause","field":"kind","operator":"eq","value":{"type":"text","value":"movie"}},
          {"kind":"clause","field":"rating","operator":"gte","value":{"type":"number","value":8}},
          {"kind":"clause","field":"network","operator":"contains","value":{"type":"text","value":"HBO"}}
        ]}
        """
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let filter = BrowseFilter(json: value)
        #expect(filter.kind == "movie")
        #expect(filter.minimumRating == 8)
        #expect(filter.minimumYear == nil)
        #expect(BrowseFilter(json: nil).isEmpty)
    }

    @Test("smart playlist request encodes rules and sorts in snake case")
    func smartPlaylistEncoding() throws {
        let body = SmartPlaylistProbe(name: "Recent", rules: BrowseFilter(kind: "tv").node?.jsonValue, sorts: ["added_desc"])
        let data = try JSONEncoder().encode(body)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["name"] as? String == "Recent")
        #expect(json["sorts"] as? [String] == ["added_desc"])
        let rules = try #require(json["rules"] as? [String: Any])
        #expect(rules["kind"] as? String == "clause")
        #expect(rules["field"] as? String == "kind")
    }
}

private struct SmartPlaylistProbe: Encodable {
    let name: String
    let rules: JSONValue?
    let sorts: [String]?
}
