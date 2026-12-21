import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

@MainActor
private func macPartyClient(stub: MacPartyStubSession) throws -> MarinerClient {
    let baseURL = try #require(URL(string: macPartyBaseURLString))
    return MarinerClient(
        baseURL: baseURL,
        token: "party-token",
        deviceToken: "party-device",
        session: stub.session
    )
}

@MainActor
private func macPartyLiveDetailJSON(
    itemTitle: String = "Arrival",
    seats: [[String: Any]] = [
        macPartySeatObject(userId: "u1", displayName: "Ada"),
        macPartySeatObject(userId: "u-host", displayName: "Nora"),
    ],
    recentChat: [[String: Any]] = [],
    transport: [String: Any]? = macPartyTransportObject(
        playing: true,
        positionSeconds: 10,
        session: macPartySessionObject(id: "s1", startSeconds: 0)
    )
) throws -> String {
    try macPartyDetailJSON(
        id: "p1",
        itemId: "m1",
        itemTitle: itemTitle,
        state: "live",
        seats: seats,
        recentChat: recentChat,
        transport: transport
    )
}

private let macPartyBurnableSubtitlesJSON = #"[{"id":"t1","media_item_id":"m1","format":"pgs","source":"embedded","servable":false,"burnable":true,"forced":false,"is_default":false,"hearing_impaired":false,"language":"ar","title":"Arabic"}]"#

private final class MacPartySSEReleaseGate: @unchecked Sendable {
    private let release = DispatchSemaphore(value: 0)

    func waitForRelease() {
        _ = release.wait(timeout: .now() + 3)
    }

    func releaseBlocked() {
        release.signal()
    }
}

@Suite("Mac party live playback model", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacPartyLiveModelTests {
    @Test("loads a live room, attaches shared HLS, syncs controls, sends chat and tears down")
    func liveSessionJourney() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            recentChat: [macPartyChatObject(id: 1, body: "Welcome")]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: macPartyBurnableSubtitlesJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
            case ("POST", "/api/v1/parties/p1/chat"):
                return .init(status: 204)
            case ("POST", "/api/v1/parties/p1/leave"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let service = MacPartyFakeService()
        service.headers = ["Authorization": "Bearer party-token"]
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        #expect(model.detail?.itemTitle == "Arrival")
        #expect(model.detail?.isLive == true)
        #expect(model.phase == .loading)
        #expect(service.waitPaths == ["/api/v1/hls/s1/master.m3u8"])
        #expect(player.installed.count == 1)
        #expect(
            player.installed.first?.url.absoluteString
                == "http://mariner.party.test/api/v1/hls/s1/master.m3u8"
        )
        #expect(player.installed.first?.headers["Authorization"] == "Bearer party-token")
        #expect(model.unreadChatCount == 0)
        #expect(model.toasts.isEmpty)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        #expect(model.duration == 600)
        #expect(model.position == 10)
        #expect(player.seekCalls == [10])
        #expect(player.playCalls == 1)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.isPlaying)
        #expect(model.isSynced)

        await model.togglePlayback()
        let pauseRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
        )
        #expect(pauseRequest.jsonObject?["action"] as? String == "pause")
        #expect(pauseRequest.header("Authorization") == "Bearer party-token")
        #expect(pauseRequest.header("X-Mariner-Device") == "party-device")

        await model.seek(to: 0)
        let backRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
        )
        #expect(backRequest.jsonObject?["action"] as? String == "seek")
        #expect(
            (backRequest.jsonObject?["position"] as? NSNumber)?.doubleValue == 0
        )

        await model.seek(to: 900)
        let seekRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
        )
        #expect(seekRequest.jsonObject?["action"] as? String == "seek")
        #expect(
            (seekRequest.jsonObject?["position"] as? NSNumber)?.doubleValue == 599
        )
        #expect(model.position == 599)

        await model.engine.handle(.timeMoved(10))
        try await macPartyWait("shared burnable subtitles loaded") {
            model.subtitleDiscoveryPhase == .loaded && model.burnableSubtitleTracks.count == 1
        }
        await model.selectSharedBurnTrack("t1")
        #expect(model.burnTracker.isPending)
        #expect(model.effectiveSharedBurnTrackId == "t1")
        let burnRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
        )
        #expect(burnRequest.jsonObject?["action"] as? String == "set_subtitle")
        #expect(burnRequest.jsonObject?["track_id"] as? String == "t1")

        await model.sendReaction("🔥")
        let reactionRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/chat", method: "POST").last
        )
        #expect(reactionRequest.jsonObject?["kind"] as? String == "reaction")
        #expect(reactionRequest.jsonObject?["body"] as? String == "🔥")
        let sent = await model.sendChat("  Hello room  ")
        #expect(sent)
        let chatRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/chat", method: "POST").last
        )
        #expect(chatRequest.jsonObject?["kind"] as? String == "text")
        #expect(chatRequest.jsonObject?["body"] as? String == "Hello room")
        #expect(await model.sendChat("   ") == false)
        #expect(log.count(path: "/api/v1/parties/p1/chat", method: "POST") == 2)

        await model.leaveAndTearDown()
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
        #expect(model.engine.isTornDown)
        #expect(player.clearCalls >= 1)
        await model.leaveAndTearDown()
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
    }

    @Test("room SSE transport and chat events steer playback and chat activity")
    func roomEventsSyncAndChat() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            recentChat: [macPartyChatObject(id: 1, body: "Welcome")]
        )
        let transportEvent = try macPartySSEEvent([
            "event": "party.transport",
            "transport": macPartyTransportObject(
                playing: false,
                positionSeconds: 200,
                pausedBy: macPartyMemberObject(userId: "u-host", displayName: "Nora"),
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            ),
        ])
        let chatEvent = try macPartySSEEvent([
            "event": "party.chat",
            "message": macPartyChatObject(
                id: 2,
                userId: "u-host",
                displayName: "Nora",
                body: "Hello"
            ),
        ])
        let reactionEvent = try macPartySSEEvent([
            "event": "party.chat",
            "message": macPartyChatObject(
                id: 3,
                kind: "reaction",
                userId: "u-host",
                displayName: "Nora",
                body: "🔥"
            ),
        ])
        let secondChatEvent = try macPartySSEEvent([
            "event": "party.chat",
            "message": macPartyChatObject(
                id: 4,
                userId: "u-host",
                displayName: "Nora",
                body: "Again"
            ),
        ])
        let streamBody = transportEvent + chatEvent + reactionEvent + secondChatEvent
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                return .init(text: streamBody)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let service = MacPartyFakeService()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        try await macPartyWait("room events applied") {
            model.detail?.recentChat.count == 4
                && model.detail?.transport?.playing == false
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.detail?.transport?.pausedBy?.displayName == "Nora")
        #expect(model.detail?.transport?.playing == false)
        #expect(model.position == 200)
        #expect(player.seekCalls.contains(200))
        #expect(!model.isPlaying)
        #expect(player.playCalls == 0)
        #expect(model.unreadChatCount == 2)
        #expect(model.toasts.count == 2)
        #expect(model.visibleReactions.count == 1)

        model.setChatOpen(true)
        #expect(model.unreadChatCount == 0)
        #expect(model.toasts.isEmpty)
        #expect(model.detail?.recentChat.last?.body == "Again")
    }

    @Test("failed attach tears down the room stream and system integration")
    func failedAttachCleansUpStream() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let transportEvent = try macPartySSEEvent([
            "event": "party.transport",
            "transport": macPartyTransportObject(
                playing: true,
                positionSeconds: 12,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            ),
        ])
        let gate = MacPartySSEReleaseGate()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: macPartyBurnableSubtitlesJSON)
            case "/api/v1/parties/p1/events":
                gate.waitForRelease()
                return .init(text: transportEvent)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        defer { gate.releaseBlocked() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let service = MacPartyFakeService()
        service.waitError = MarinerError.invalidResponse
        let integration = MacPlayerSystemIntegration()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: service,
            systemIntegration: integration
        )
        defer {
            model.tearDown()
            integration.stop()
        }

        await model.load(viewerId: "u1")
        guard case .failed = model.phase else {
            Issue.record("Expected failed phase after playlist wait failure")
            return
        }
        #expect(service.waitPaths == ["/api/v1/hls/s1/master.m3u8"])
        #expect(!integration.isRunning)
        service.waitError = nil
        gate.releaseBlocked()
        try await Task.sleep(for: .milliseconds(160))
        #expect(service.waitPaths.count == 1)
        #expect(player.installed.isEmpty)
        guard case .failed = model.phase else {
            Issue.record("Expected failed phase to remain terminal")
            return
        }
        #expect(log.count(path: "/api/v1/parties/p1") == 1)
    }

    @Test("torn-down party sessions reject chat, retry and subtitle requests")
    func teardownRejectsLateRequests() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: macPartyBurnableSubtitlesJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/chat"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let service = MacPartyFakeService()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )

        await model.load(viewerId: "u1")
        try await macPartyWait("subtitle discovery loaded") {
            model.subtitleDiscoveryPhase == .loaded
        }
        let partyRequests = log.count(path: "/api/v1/parties/p1")
        let subtitleRequests = log.count(path: "/api/v1/items/m1/subtitles")
        let installed = player.installed.count
        model.tearDown()
        #expect(model.engine.isTornDown)

        #expect(await model.sendChat("late message") == false)
        await model.sendReaction("🔥")
        await model.retry(viewerId: "u1")
        model.retrySharedSubtitleTracks()
        model.loadSharedSubtitleTracks()
        try await Task.sleep(for: .milliseconds(100))

        #expect(log.count(path: "/api/v1/parties/p1") == partyRequests)
        #expect(log.count(path: "/api/v1/items/m1/subtitles") == subtitleRequests)
        #expect(log.count(path: "/api/v1/parties/p1/chat", method: "POST") == 0)
        #expect(player.installed.count == installed)
        #expect(!model.authExpired)
    }

    @Test("failed loads retry with a fresh room snapshot and invalid sessions expire")
    func retryAndAuthExpiry() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/parties/p1" {
                return .init(status: 422, json: #"{"code":"invalid","message":"Party unavailable"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let service = MacPartyFakeService()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        guard case let .failed(message) = model.phase else {
            Issue.record("Expected failed phase after 503")
            return
        }
        #expect(message.contains("Party unavailable"))
        #expect(!model.authExpired)

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                return .init(text: "")
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        await model.retry(viewerId: "u1")
        #expect(log.count(path: "/api/v1/parties/p1") == 2)
        #expect(model.detail?.itemTitle == "Arrival")
        #expect(player.installed.count == 1)
        #expect(service.waitPaths == ["/api/v1/hls/s1/master.m3u8"])
        #expect(model.phase == .loading)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
    }

    @Test("stream 401 marks auth expired and tears down the room stream")
    func streamUnauthorized() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: MacPartyFakePlayer(),
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        try await macPartyWait("stream unauthorized marks auth expired") {
            model.authExpired && model.engine.isTornDown
        }
        #expect(log.count(path: "/api/v1/parties/p1/events") >= 1)
    }

    @Test("presence loss and stream failure surface honest room failure states")
    func accessLostAndStreamFailed() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let lostEvent = try macPartySSEEvent([
            "event": "party.updated",
            "state": "live",
            "seats": [macPartySeatObject(userId: "u-host", displayName: "Nora")],
            "transport": macPartyTransportObject(
                playing: true,
                positionSeconds: 10,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            ),
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                return .init(text: lostEvent)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: MacPartyFakePlayer(),
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("presence loss fails the room") {
            if case let .failed(message) = model.phase {
                return message == strings.party.notAMember
            }
            return false
        }
        #expect(!model.authExpired)
        #expect(model.detail?.seat(for: "u1") == nil)
        #expect(model.detail?.seats.map(\.userId) == ["u-host"])

        let endedLog = MacPartyRequestLog()
        let endedEvent = try macPartySSEEvent([
            "event": "party.ended",
            "reason": "stream_failed",
        ])
        let endedStub = MacPartyStubSession { request in
            endedLog.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                return .init(text: endedEvent)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await endedStub.invalidate() }
        let endedModel = MacPartyLivePlayerModel(
            partyId: "p1",
            client: try macPartyClient(stub: endedStub),
            player: MacPartyFakePlayer(),
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { endedModel.tearDown() }
        await endedModel.load(viewerId: "u1")
        try await macPartyWait("stream failed event fails the room") {
            if case let .failed(message) = endedModel.phase {
                return message == strings.party.streamFailed
            }
            return false
        }
        #expect(!endedModel.authExpired)
    }
}
