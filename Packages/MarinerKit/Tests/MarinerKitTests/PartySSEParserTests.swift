import Foundation
import Testing
@testable import MarinerKit

@Suite("Party SSE framing")
struct PartySSEParserTests {
    private let chatJSON = #"{"event":"party.chat","message":{"id":1,"kind":"text","user_id":"u1","display_name":"Nour","body":"Hi","avatar_key":null}}"#
    private let transportJSON = #"{"event":"party.transport","transport":{"playing":true,"position_seconds":12,"session":null}}"#

    private func frame(_ data: String, event: String) -> String {
        "data: \(data)\nevent: \(event)\n\n"
    }

    private func feed(_ bytes: some Sequence<UInt8>, into parser: inout PartySSEParser) -> [PartyRoomEvent] {
        var events: [PartyRoomEvent] = []
        for byte in bytes {
            if let event = parser.consume(byte) {
                events.append(event)
            }
        }
        return events
    }

    private func feed(_ text: String, into parser: inout PartySSEParser) -> [PartyRoomEvent] {
        feed(Array(text.utf8), into: &parser)
    }

    private func event(_ json: String) throws -> PartyRoomEvent {
        try #require(PartyRoomEvent.parse(Data(json.utf8)))
    }

    @Test("a malformed frame cannot poison the next valid frame")
    func malformedFollowedByValid() throws {
        var parser = PartySSEParser()
        let text = "data: {\"event\":\"party.chat\",\"message\":{broken}}\nevent: party.chat\n\n"
            + frame(transportJSON, event: "party.transport")
        let events = feed(text, into: &parser)
        #expect(events == [try event(transportJSON)])
    }

    @Test("an invalid UTF-8 data line is discarded with its frame")
    func invalidUTF8Line() throws {
        var parser = PartySSEParser()
        var bytes: [UInt8] = Array("data: ".utf8) + [0xFF, 0xFE]
        bytes += Array("\nevent: party.chat\n\n".utf8)
        bytes += Array(frame(chatJSON, event: "party.chat").utf8)
        let events = feed(bytes, into: &parser)
        #expect(events == [try event(chatJSON)])
    }

    @Test("multiline data fields join with newlines")
    func multilineData() throws {
        var parser = PartySSEParser()
        let multiline = "data: {\"event\":\"party.chat\",\n"
            + "data: \"message\":{\"id\":2,\"kind\":\"text\",\"user_id\":\"u2\",\"display_name\":\"Sam\",\"body\":\"Hi\",\"avatar_key\":null}}\n"
            + "event: party.chat\n\n"
        let events = feed(multiline, into: &parser)
        guard case let .chat(message)? = events.first else {
            Issue.record("expected one multiline chat event, got \(events)")
            return
        }
        #expect(events.count == 1)
        #expect(message.id == 2)
        #expect(message.displayName == "Sam")
    }

    @Test("comments and keep-alives are ignored without breaking framing")
    func commentsAndKeepAlives() throws {
        var parser = PartySSEParser()
        let text = ":\n\n: keepalive\n\n"
            + "data: {\"event\":\"party.chat\",\n: inline note\ndata: \"message\":{\"id\":1,\"kind\":\"text\",\"user_id\":\"u1\",\"display_name\":\"Nour\",\"body\":\"Hi\",\"avatar_key\":null}}\n\n"
            + frame(transportJSON, event: "party.transport")
        let events = feed(text, into: &parser)
        #expect(events == [try event(chatJSON), try event(transportJSON)])
    }

    @Test("CRLF, lone CR and split UTF-8 bytes survive arbitrary chunking")
    func lineEndingsAndChunking() throws {
        let emoji = String(repeating: "Hi ", count: 1) + "café 🔥"
        let payload = #"{"event":"party.chat","message":{"id":3,"kind":"text","user_id":"u1","display_name":"Nour","body":"\#(emoji)","avatar_key":null}}"#
        for (lineEnding, terminator) in [("\r\n", "\r\n\r\n"), ("\r", "\r\r"), ("\n", "\n\n")] {
            let text = "data: \(payload)\(lineEnding)event: party.chat\(terminator)"
            let bytes = Array(text.utf8)
            var parser = PartySSEParser()
            var events: [PartyRoomEvent] = []
            var index = 0
            let sizes = [1, 2, 6, 3, 1, 10]
            var step = 0
            while index < bytes.count {
                let end = min(index + sizes[step % sizes.count], bytes.count)
                events += feed(bytes[index..<end], into: &parser)
                index = end
                step += 1
            }
            #expect(events == [try event(payload)], "line ending \(lineEnding.debugDescription)")
        }
    }

    @Test("oversized lines and events are dropped and later frames still dispatch")
    func oversizedFrames() throws {
        let valid = frame(transportJSON, event: "party.transport")

        var lineParser = PartySSEParser(
            limits: .init(maxLineBytes: 128, maxEventBytes: 512)
        )
        let longLine = String(repeating: "x", count: 500)
            + "\n\n" + valid
        let lineEvents = feed(longLine, into: &lineParser)
        #expect(lineEvents == [try event(transportJSON)])

        var eventParser = PartySSEParser(
            limits: .init(maxLineBytes: 256, maxEventBytes: 160)
        )
        let bigEvent = "data: \(String(repeating: "a", count: 80))\n"
            + "data: \(String(repeating: "b", count: 80))\n\n"
            + valid
        let eventEvents = feed(bigEvent, into: &eventParser)
        #expect(eventEvents == [try event(transportJSON)])
    }

    @Test("the standard line bound rejects a single long line")
    func standardLineBound() throws {
        var parser = PartySSEParser()
        let text = String(repeating: "x", count: 64 * 1024 + 1)
            + "\n\n" + frame(chatJSON, event: "party.chat")
        let events = feed(text, into: &parser)
        #expect(events == [try event(chatJSON)])
    }

    @Test("an unterminated frame at EOF is dropped and does not poison the next stream")
    func incompleteFrameAtEOF() throws {
        var parser = PartySSEParser()
        let incomplete = "data: \(chatJSON)\nevent: party.chat\n"
        #expect(feed(incomplete, into: &parser).isEmpty)
        parser.finish()

        let partialLine = "data: {\"event\":\"party.ended\""
        #expect(feed(partialLine, into: &parser).isEmpty)
        parser.finish()

        let events = feed(frame(transportJSON, event: "party.transport"), into: &parser)
        #expect(events == [try event(transportJSON)])
    }

    @Test("client stream skips malformed, invalid and oversized frames before valid events")
    func clientStreamFraming() async throws {
        var body = ": keepalive\r\n\r\n"
        body += "data: {\"event\":\"party.chat\",\"message\":{broken}}\r\nevent: party.chat\r\n\r\n"
        body += "data: " + String(repeating: "x", count: 70_000) + "\r\n\r\n"
        body += "data: {\"event\":\"party.chat\",\r\n"
            + "data: \"message\":{\"id\":4,\"kind\":\"text\",\"user_id\":\"u2\",\"display_name\":\"Sam\",\"body\":\"Hello 🔥\",\"avatar_key\":null}}\r\n"
            + "event: party.chat\r\n\r\n"
        body += "data: \(transportJSON)\r\nevent: party.transport\r\n\r\n"

        let bodyData = Data(body.utf8)
        let stub = StubSession { _ in
            .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: bodyData)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session
        )

        var events: [PartyRoomEvent] = []
        for try await event in client.partyEventStream(id: "p1") {
            events.append(event)
        }
        let expectedTransport = try event(transportJSON)
        #expect(events.count == 2)
        guard case let .chat(message) = events.first else {
            Issue.record("expected chat event first")
            return
        }
        #expect(message.body == "Hello 🔥")
        #expect(events.last == expectedTransport)
    }
}
