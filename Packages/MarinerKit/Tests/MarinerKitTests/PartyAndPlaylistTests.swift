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

    @Test("a loaded draft preserves existing nested rules and ordered sorts")
    func editedPlaylist() throws {
        let json = """
        {"id":"p","name":"Films","sorts":"rating_desc,runtime_asc,title_asc",
         "rules":{"kind":"group","conjunction":"and","children":[
           {"kind":"clause","field":"year","operator":"eq","value":{"type":"number","value":2020}},
           {"kind":"group","conjunction":"or","children":[
             {"kind":"clause","field":"rating","operator":"gte","value":{"type":"float","value":8.5}},
             {"kind":"clause","field":"watched","operator":"eq","value":{"type":"bool","value":true}}
           ]},
           {"kind":"clause","field":"kind","operator":"eq","value":{"type":"text","value":"movie"}}
         ]}}
        """
        let playlist = try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
        let draft = SmartPlaylistDraft(playlist)
        #expect(draft.filter == BrowseFilter(kind: "movie"))
        #expect(draft.rules == playlist.rules)
        #expect(draft.sorts == ["rating_desc", "runtime_asc", "title_asc"])
    }

    @Test("legacy arrays decode but malformed sorts fail")
    func compatibleSorts() throws {
        let legacy = #"{"id":"p","name":"List","rules":null,"sorts":["added_desc"]}"#
        #expect(try decoder.decode(SmartPlaylist.self, from: Data(legacy.utf8)).sorts == ["added_desc"])
        let invalid = #"{"id":"p","name":"List","rules":null,"sorts":42}"#
        #expect(throws: DecodingError.self) {
            try decoder.decode(SmartPlaylist.self, from: Data(invalid.utf8))
        }
    }
}

@Suite("Saved rule preservation")
struct SavedRulePreservationTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("editing a known clause preserves unknown, OR, extended and unfamiliar sort rules")
    func preservesUnknownRules() throws {
        let json = """
        {"id":"p","name":"Films","sorts":"provider_score_desc,runtime_asc,title_asc",
         "rules":{"kind":"group","conjunction":"and","children":[
           {"kind":"clause","field":"provider_score","operator":"lte","value":{"type":"provider_score","value":{"provider":"tvdb","metric":"popularity","threshold":70}}},
           {"kind":"clause","field":"kind","operator":"eq","value":{"type":"text","value":"movie"}},
           {"kind":"clause","field":"rating","operator":"lte","value":{"type":"number","value":9}},
           {"kind":"clause","field":"future_field","operator":"eq","value":{"type":"text","value":"keep"}},
           {"kind":"group","conjunction":"or","children":[
             {"kind":"clause","field":"rating","operator":"gte","value":{"type":"float","value":8.5}},
             {"kind":"clause","field":"watched","operator":"eq","value":{"type":"bool","value":true}}
           ]},
           {"kind":"clause","field":"provider_score","operator":"gte","value":{"type":"provider_score","value":{"provider":"tmdb","metric":"unknown_metric","threshold":80}}},
           {"kind":"clause","field":"kind","operator":"in","value":{"type":"text_list","value":["movie","tv"]}}
         ]}}
        """
        let playlist = try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
        var draft = SmartPlaylistDraft(playlist)
        #expect(draft.rules == playlist.rules)
        #expect(draft.sorts == ["provider_score_desc", "runtime_asc", "title_asc"])
        #expect(draft.sortRows.first?.isUnfamiliar == true)

        func firstClauseID(_ node: SmartPlaylistRuleNode) -> UUID? {
            switch node.kind {
            case .clause:
                return node.id
            case let .group(group):
                for child in group.children {
                    if let id = firstClauseID(child) { return id }
                }
                return nil
            case .opaque:
                return nil
            }
        }
        let clauseID = try #require(firstClauseID(draft.root))
        draft.updateClause(
            id: clauseID,
            clause: SmartPlaylistRuleClause(
                field: .watched,
                filterOperator: .eq,
                value: .bool(false)
            )
        )
        let compiled = try #require(draft.rules.objectValue)
        let children = try #require(compiled["children"]?.arrayValue)
        #expect(children.count == 7)
        let originalChildren = try #require(BrowseFilter.conjuncts(playlist.rules).map(\.self) as [JSONValue]?)
        #expect(children[3] == originalChildren[3])
        #expect(children[4] == originalChildren[4])
        #expect(children[6] == originalChildren[6])
        #expect(draft.rules != playlist.rules)
        #expect(draft.sorts == ["provider_score_desc", "runtime_asc", "title_asc"])
    }
}
