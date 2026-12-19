import Foundation
import Testing
@testable import MarinerKit

@Suite("Shared SSE framing")
struct SSEFrameParserTests {
    private func feed(_ text: String, into parser: inout SSEFrameParser) -> [SSEFrame] {
        feed(Array(text.utf8), into: &parser)
    }

    private func feed(_ bytes: some Sequence<UInt8>, into parser: inout SSEFrameParser) -> [SSEFrame] {
        var frames: [SSEFrame] = []
        for byte in bytes {
            if let frame = parser.consume(byte) {
                frames.append(frame)
            }
        }
        return frames
    }

    @Test("parses event and data fields with LF, CRLF and lone CR line endings")
    func lineEndings() throws {
        for (lineEnding, terminator) in [("\n", "\n\n"), ("\r\n", "\r\n\r\n"), ("\r", "\r\r")] {
            var parser = SSEFrameParser()
            let text = "event: download.updated\(lineEnding)data: {\"event\":\"download.updated\"}\(terminator)"
            let frames = feed(text, into: &parser)
            #expect(frames.count == 1, "line ending \(lineEnding.debugDescription)")
            let frame = try #require(frames.first)
            #expect(frame.event == "download.updated")
            #expect(String(data: frame.data, encoding: .utf8) == #"{"event":"download.updated"}"#)
        }
    }

    @Test("multiline data joins with newlines while comments and keepalives are ignored")
    func multilineAndComments() throws {
        var parser = SSEFrameParser()
        let text = ":\n\n: keepalive\n\n"
            + "event: enrichment.progress\n"
            + "data: {\"event\":\"enrichment.progress\",\n"
            + ": inline comment\n"
            + "data: \"run_complete\":true}\n\n"
            + "event: settings.updated\ndata: {\"event\":\"settings.updated\"}\n\n"
        let frames = feed(text, into: &parser)
        #expect(frames.count == 2)
        #expect(frames[0].event == "enrichment.progress")
        #expect(
            String(data: frames[0].data, encoding: .utf8)
                == "{\"event\":\"enrichment.progress\",\n\"run_complete\":true}"
        )
        #expect(frames[1].event == "settings.updated")
    }

    @Test("split UTF-8 and arbitrary chunk boundaries survive incremental parsing")
    func chunking() throws {
        let payload = #"{"event":"download.updated","download_id":"d1","status":"ready","error":"café 🔥"}"#
        let text = "event: download.updated\r\ndata: \(payload)\r\n\r\n"
        let bytes = Array(text.utf8)
        var parser = SSEFrameParser()
        var frames: [SSEFrame] = []
        var index = 0
        let sizes = [1, 2, 5, 1, 9, 3]
        var step = 0
        while index < bytes.count {
            let end = min(index + sizes[step % sizes.count], bytes.count)
            frames += feed(bytes[index..<end], into: &parser)
            index = end
            step += 1
        }
        let frame = try #require(frames.first)
        #expect(frames.count == 1)
        #expect(String(data: frame.data, encoding: .utf8) == payload)
    }

    @Test("oversized lines and events are dropped and later frames still dispatch")
    func oversizedFrames() throws {
        let valid = "event: settings.updated\ndata: {\"event\":\"settings.updated\"}\n\n"

        var lineParser = SSEFrameParser(limits: .init(maxLineBytes: 64, maxEventBytes: 512))
        let longLine = String(repeating: "x", count: 200) + "\n\n" + valid
        let lineFrames = feed(longLine, into: &lineParser)
        #expect(lineFrames.count == 1)
        #expect(lineFrames.first?.event == "settings.updated")

        var eventParser = SSEFrameParser(limits: .init(maxLineBytes: 256, maxEventBytes: 90))
        let bigEvent = "event: download.updated\n"
            + "data: " + String(repeating: "a", count: 60) + "\n"
            + "data: " + String(repeating: "b", count: 60) + "\n\n"
            + valid
        let eventFrames = feed(bigEvent, into: &eventParser)
        #expect(eventFrames.count == 1)
        #expect(eventFrames.first?.event == "settings.updated")

        var nameParser = SSEFrameParser(limits: .init(maxLineBytes: 256, maxEventBytes: 55))
        let longName = "event: " + String(repeating: "e", count: 120) + "\ndata: {}\n\n" + valid
        let nameFrames = feed(longName, into: &nameParser)
        #expect(nameFrames.count == 1)
        #expect(nameFrames.first?.event == "settings.updated")
    }

    @Test("invalid UTF-8 and unterminated frames are discarded and recovery stays clean")
    func malformedRecovery() throws {
        var parser = SSEFrameParser()
        var bytes: [UInt8] = Array("event: download.updated\ndata: ".utf8) + [0xFF, 0xFE]
        bytes += Array("\n\n".utf8)
        bytes += Array("event: settings.updated\ndata: {\"event\":\"settings.updated\"}".utf8)
        #expect(feed(bytes, into: &parser).isEmpty)
        parser.finish()
        let frames = feed("event: settings.updated\ndata: {\"event\":\"settings.updated\"}\n\n", into: &parser)
        #expect(frames.count == 1)
        #expect(frames.first?.event == "settings.updated")
    }
}

@Suite("Viewer event parsing")
struct ViewerEventParsingTests {
    @Test("decodes download.updated hints with progress and lifecycle fields")
    func downloadUpdated() throws {
        let json = """
        {"event":"download.updated","download_id":"d1","status":"preparing",
         "progress":{"done":50,"total":100,"unit":"percent","rate":2.5,"percent":50.0},
         "waiting_reason":"playback_active","file_size":2048,"error":null}
        """
        let event = try #require(ViewerEvent.parse(data: Data(json.utf8), event: "download.updated"))
        guard case let .downloadUpdated(payload) = event else {
            Issue.record("expected download.updated")
            return
        }
        #expect(event.name == "download.updated")
        #expect(payload.downloadId == "d1")
        #expect(payload.status == "preparing")
        #expect(payload.progress?.percent == 50)
        #expect(payload.progress?.unit == "percent")
        #expect(payload.waitingReason == "playback_active")
        #expect(payload.fileSize == 2048)
        #expect(payload.error == nil)

        let minimal = #"{"event":"download.updated","download_id":"d2","status":"ready"}"#
        let minimalEvent = try #require(ViewerEvent.parse(data: Data(minimal.utf8)))
        if case let .downloadUpdated(payload) = minimalEvent {
            #expect(payload.downloadId == "d2")
            #expect(payload.status == "ready")
            #expect(payload.progress == nil)
        } else {
            Issue.record("expected minimal download.updated")
        }
    }

    @Test("decodes presence party events and enrichment finalization flag")
    func partyAndEnrichment() throws {
        let created = try #require(ViewerEvent.parse(
            data: Data(#"{"event":"party.created","party_id":"p1","state":"lobby"}"#.utf8),
            event: "party.created"
        ))
        #expect(created == .partyCreated(PartyCreatedEvent(partyId: "p1", state: "lobby")))

        let ended = try #require(ViewerEvent.parse(
            data: Data(#"{"event":"party.ended","party_id":"p1","state":"ended","reason":"party_ended"}"#.utf8),
            event: "party.ended"
        ))
        #expect(ended == .partyEnded(PartyEndedEvent(
            partyId: "p1",
            state: "ended",
            reason: "party_ended"
        )))

        let presenceEnded = try #require(ViewerEvent.parse(
            data: Data(#"{"event":"party.ended","party_id":"p2","state":"ended"}"#.utf8),
            event: "party.ended"
        ))
        #expect(presenceEnded == .partyEnded(PartyEndedEvent(partyId: "p2", state: "ended")))

        let incomplete = try #require(ViewerEvent.parse(
            data: Data(#"{"event":"enrichment.progress","library_id":"lib","run_complete":false}"#.utf8),
            event: "enrichment.progress"
        ))
        #expect(incomplete == .enrichmentProgress(EnrichmentProgressEvent(runComplete: false)))
        let complete = try #require(ViewerEvent.parse(
            data: Data(#"{"event":"enrichment.progress","run_complete":true}"#.utf8),
            event: "enrichment.progress"
        ))
        #expect(complete == .enrichmentProgress(EnrichmentProgressEvent(runComplete: true)))
    }

    @Test("routes other valid events by name and treats the lagged error frame as stream error")
    func serverAndErrorEvents() throws {
        let activity = try #require(ViewerEvent.parse(
            data: Data(#"{"event":"session.revoked"}"#.utf8),
            event: "session.revoked"
        ))
        #expect(activity == .server("session.revoked"))
        #expect(activity.name == "session.revoked")

        let error = try #require(ViewerEvent.parse(
            data: Data("lagged behind by 4 events; reconnect".utf8),
            event: "error"
        ))
        #expect(error == .streamError)
        #expect(error.name == "error")
        #expect(ViewerEvent.activityRefreshNames.contains("stream.started"))
        #expect(!ViewerEvent.activityRefreshNames.contains("enrichment.progress"))
        #expect(!ViewerEvent.activityRefreshNames.contains("download.updated"))
    }

    @Test("drops malformed JSON, mismatched names and incomplete known payloads")
    func malformedPayloads() {
        #expect(ViewerEvent.parse(data: Data("{broken".utf8), event: "download.updated") == nil)
        #expect(ViewerEvent.parse(data: Data("{}".utf8)) == nil)
        #expect(ViewerEvent.parse(data: Data("{}".utf8), event: nil) == nil)
        #expect(ViewerEvent.parse(
            data: Data(#"{"event":"party.created","party_id":"p1"}"#.utf8),
            event: "download.updated"
        ) == nil)
        #expect(ViewerEvent.parse(
            data: Data(#"{"event":"download.updated","status":"ready"}"#.utf8),
            event: "download.updated"
        ) == nil)
        #expect(ViewerEvent.parse(
            data: Data(#"{"event":"party.created"}"#.utf8),
            event: "party.created"
        ) == nil)
        #expect(ViewerEvent.parse(
            data: Data(#"{"event":"enrichment.progress"}"#.utf8),
            event: "enrichment.progress"
        ) == nil)
        #expect(ViewerEvent.parse(data: Data("[1,2]".utf8), event: "settings.updated") == nil)
        #expect(ViewerEvent.parse(
            data: Data(#"{"event":42}"#.utf8),
            event: "settings.updated"
        ) == nil)
    }
}

@Suite("Viewer event client stream")
struct ViewerEventClientStreamTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    @Test("requests the viewer stream with bearer auth and parses valid frames")
    func streamFramingAndRequest() async throws {
        var body = ": keepalive\r\n\r\n"
        body += "event: download.updated\r\ndata: {\"event\":\"download.updated\",\"download_id\":\"d1\",\"status\":\"preparing\"}\r\n\r\n"
        body += "event: settings.updated\r\ndata: {broken}\r\n\r\n"
        body += "event: download.updated\r\ndata: {\"event\":\"download.updated\"}\r\n\r\n"
        body += "event: settings.updated\r\ndata: {\"event\":\"settings.updated\"}\r\n\r\n"
        body += "event: error\r\ndata: lagged behind by 2 events; reconnect\r\n\r\n"
        let bodyData = Data(body.utf8)
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "text/event-stream"],
                body: bodyData,
                chunkSize: 7
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "session-token",
            deviceToken: "dev-123",
            session: stub.session
        )

        var messages: [ViewerStreamMessage] = []
        for try await message in client.viewerEventStream() {
            messages.append(message)
        }

        let request = try #require(box.request)
        #expect(request.url?.path == "/api/v1/events")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        #expect(request.value(forHTTPHeaderField: "X-Mariner-Device") == "dev-123")
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")

        #expect(messages.count == 4)
        #expect(messages[0] == .opened)
        guard case let .event(download) = messages[1],
              case let .downloadUpdated(payload) = download
        else {
            Issue.record("expected download event after opening")
            return
        }
        #expect(payload.downloadId == "d1")
        #expect(messages[2] == .event(.server("settings.updated")))
        #expect(messages[3] == .event(.streamError))
    }

    @Test("maps 401 to unauthorized and 503 to unavailable with Retry-After")
    func streamErrors() async throws {
        let unauthorizedStub = StubSession { _ in
            .init(status: 401, json: viewerUnauthorizedJSON)
        }
        defer { unauthorizedStub.invalidate() }
        let unauthorizedClient = MarinerClient(baseURL: baseURL, token: "token", session: unauthorizedStub.session)
        var unauthorizedError: Error?
        do {
            for try await _ in unauthorizedClient.viewerEventStream() {}
        } catch {
            unauthorizedError = error
        }
        #expect(unauthorizedError as? MarinerError == .unauthorized)

        let limitedStub = StubSession { _ in
            .init(
                status: 503,
                headers: ["Retry-After": "5"],
                json: #"{"code":"subscriber_limit_reached","message":"too many streams"}"#
            )
        }
        defer { limitedStub.invalidate() }
        let limitedClient = MarinerClient(baseURL: baseURL, token: "token", session: limitedStub.session)
        var limitedError: Error?
        do {
            for try await _ in limitedClient.viewerEventStream() {}
        } catch {
            limitedError = error
        }
        #expect(limitedError as? MarinerError == .unavailable(retryAfterSeconds: 5))

        let noHeaderStub = StubSession { _ in
            .init(status: 503, json: #"{"code":"subscriber_limit_reached","message":"too many streams"}"#)
        }
        defer { noHeaderStub.invalidate() }
        let noHeaderClient = MarinerClient(baseURL: baseURL, token: "token", session: noHeaderStub.session)
        var noHeaderError: Error?
        do {
            for try await _ in noHeaderClient.viewerEventStream() {}
        } catch {
            noHeaderError = error
        }
        #expect(noHeaderError as? MarinerError == .unavailable(retryAfterSeconds: nil))
        #expect(MarinerError.unavailable(retryAfterSeconds: 5).localizedDescription.isEmpty == false)
    }
}
