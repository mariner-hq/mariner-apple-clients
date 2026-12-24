import AppKit
import Foundation
import MarinerKit
import SwiftUI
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

private let macPartyLiveExtrasMarkersJSON = #"{"markers":[{"id":"c1","kind":"chapter","start_seconds":0,"end_seconds":300,"title":"Opening","source":"embedded"},{"id":"i1","kind":"intro","start_seconds":10,"end_seconds":30,"source":"embedded"},{"id":"c2","kind":"chapter","start_seconds":300,"end_seconds":600,"title":"Arrival","source":"embedded"}],"analysis_status":"completed"}"#

private let macPartyLiveExtrasTrickplayJSON = #"{"sprite_url":"/api/v1/items/m1/trickplay/sprite.jpg","thumb_width":32,"thumb_height":18,"tile_columns":2,"tile_rows":1,"interval_seconds":10,"frame_count":2,"frames":[{"t":0,"x":0,"y":0},{"t":10,"x":32,"y":0}]}"#

@MainActor
private func macPartyHostedLiveFixture(
    detail: String,
    log: MacPartyRequestLog = MacPartyRequestLog()
) throws -> (
    stub: MacPartyStubSession,
    sessionStore: SessionStore,
    session: SessionStore.Session,
    player: MacPartyFakePlayer,
    model: MacPartyLivePlayerModel
) {
    let stub = MacPartyStubSession { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/api/v1/parties/p1"):
            return .init(json: detail)
        case ("GET", "/api/v1/items/m1/subtitles"):
            return .init(json: macPartyBurnableSubtitlesJSON)
        case ("GET", "/api/v1/items/m1/markers"):
            return .init(json: macPartyLiveExtrasMarkersJSON)
        case ("GET", "/api/v1/items/m1/trickplay"):
            return .init(json: macPartyLiveExtrasTrickplayJSON)
        case ("GET", "/api/v1/parties/p1/events"):
            return .init(text: "")
        case ("POST", "/api/v1/parties/p1/control"), ("POST", "/api/v1/parties/p1/leave"):
            return .init(status: 204)
        default:
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
    }
    let (sessionStore, session) = try macPartyMakeSession(stub: stub)
    let player = MacPartyFakePlayer()
    let model = MacPartyLivePlayerModel(
        partyId: "p1",
        client: session.client,
        player: player,
        serviceOverride: MacPartyFakeService(),
        systemIntegration: nil
    )
    return (stub, sessionStore, session, player, model)
}

private final class MacPartySSEReleaseGate: @unchecked Sendable {
    private let release = DispatchSemaphore(value: 0)

    func waitForRelease() {
        _ = release.wait(timeout: .now() + 3)
    }

    func releaseBlocked() {
        release.signal()
    }
}

private final class MacPartyAttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

private final class MacPartyLeaveRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var started = false

    func markStarted() {
        lock.withLock { started = true }
    }

    var hasStarted: Bool {
        lock.withLock { started }
    }

    func waitForRelease() {
        _ = release.wait(timeout: .now() + 3)
    }

    func releaseBlocked() {
        release.signal()
    }
}

private final class MacPartyBlockingRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var started = false

    func wait() {
        lock.withLock { started = true }
        _ = release.wait(timeout: .now() + 3)
    }

    var hasStarted: Bool {
        lock.withLock { started }
    }

    func open() {
        release.signal()
    }
}

@MainActor
private final class MacPartyLiveCloseRecorder {
    var activeLiveRoom: String? = "p1"
    private(set) var closeDeliveries = 0
    private(set) var tornDownAtClose = false

    func close(model: MacPartyLivePlayerModel) {
        closeDeliveries += 1
        tornDownAtClose = model.engine.isTornDown
        activeLiveRoom = nil
    }

    func openLaterRoom() {
        activeLiveRoom = "p2"
    }
}

@MainActor
private func macPartyLivePlayerRoot(
    session: SessionStore.Session,
    sessionStore: SessionStore,
    model: MacPartyLivePlayerModel,
    windowController: MacPlayerWindowController? = nil,
    chrome: MacPlayerChromeVisibility? = nil,
    locale: AppLocale = .en,
    easyReading: Bool = false,
    typeSize: DynamicTypeSize = .large,
    onClose: @escaping () -> Void
) -> some View {
    MacPartyLivePlayerView(
        partyId: model.partyId,
        session: session,
        model: model,
        windowController: windowController,
        chrome: chrome,
        onClose: onClose
    )
    .environment(sessionStore)
    .environment(\.locale, locale.foundationLocale)
    .environment(\.layoutDirection, locale.direction == .rtl ? .rightToLeft : .leftToRight)
    .modifier(MacEasyReadingModifier(enabled: easyReading))
    .marinerThemeContext(.marinerDark)
    .environment(\.dynamicTypeSize, typeSize)
    .environment(\.scenePhase, .active)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
}

@MainActor
private func macPartyKeyEvent(
    window: NSWindow,
    keyCode: UInt16,
    characters: String
) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
    ))
}

@MainActor
private final class MacPartySuspendingWaitService: PlaybackService {
    var waitPaths: [String] = []
    var waitStarted = false
    private let baseURL = URL(string: "http://mariner.party.test")

    func streamURL(itemId: String) -> URL? { nil }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        throw MarinerError.invalidResponse
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
        waitStarted = true
        try await Task.sleep(for: .seconds(5))
    }

    func resolvedURL(forPath path: String) -> URL? {
        guard let baseURL else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] { [:] }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {}

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {}
}

@MainActor
private final class MacPartyControlledWaitService: PlaybackService {
    var waitPaths: [String] = []
    var waitStarted = false
    var waitCancelled = false
    private var continuation: CheckedContinuation<Void, Error>?
    private let baseURL = URL(string: "http://mariner.party.test")

    func streamURL(itemId: String) -> URL? { nil }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        throw MarinerError.invalidResponse
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
        waitStarted = true
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    waitCancelled = true
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWait()
            }
        }
    }

    private func cancelWait() {
        guard !waitCancelled else { return }
        waitCancelled = true
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    func releaseWait() {
        continuation?.resume()
        continuation = nil
    }

    func resolvedURL(forPath path: String) -> URL? {
        guard let baseURL else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] { [:] }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {}

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {}
}

private func macPartyDecodedTransport(
    playing: Bool,
    positionSeconds: Double,
    sessionId: String = "s1",
    startSeconds: Double = 0
) throws -> PartyTransport {
    let object = macPartyTransportObject(
        playing: playing,
        positionSeconds: positionSeconds,
        session: macPartySessionObject(id: sessionId, startSeconds: startSeconds)
    )
    let data = try JSONSerialization.data(withJSONObject: object)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(PartyTransport.self, from: data)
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
        #expect(model.beginLeaveAndTearDown() == nil)
        try await Task.sleep(for: .milliseconds(100))

        #expect(log.count(path: "/api/v1/parties/p1") == partyRequests)
        #expect(log.count(path: "/api/v1/items/m1/subtitles") == subtitleRequests)
        #expect(log.count(path: "/api/v1/parties/p1/chat", method: "POST") == 0)
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 0)
        #expect(player.installed.count == installed)
        #expect(!model.authExpired)
    }

    @Test("leave tears down synchronously and sends one best-effort leave on the originating client")
    func delayedLeaveIsSingleAndBestEffort() async throws {
        let log = MacPartyRequestLog()
        let gate = MacPartyLeaveRequestGate()
        let detail = try macPartyLiveDetailJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/leave"):
                gate.markStarted()
                gate.waitForRelease()
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        defer { gate.releaseBlocked() }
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
        #expect(!model.engine.isTornDown)
        let leave = try #require(model.beginLeaveAndTearDown())
        #expect(model.engine.isTornDown)
        #expect(!model.authExpired)
        try await macPartyWait("delayed leave request started") {
            gate.hasStarted
        }
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
        #expect(model.beginLeaveAndTearDown() == nil)
        await model.leaveAndTearDown()
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
        gate.releaseBlocked()
        await leave.value
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
        let request = try #require(log.requests(path: "/api/v1/parties/p1/leave", method: "POST").first)
        #expect(request.header("Authorization") == "Bearer party-token")
        #expect(request.header("X-Mariner-Device") == "party-device")
    }

    @Test("cancelled retry stops the room stream and system integration")
    func cancelledLoadCleansUpLocalSession() async throws {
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
                return .init(text: "")
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let service = MacPartySuspendingWaitService()
        let integration = MacPlayerSystemIntegration()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: MacPartyFakePlayer(),
            serviceOverride: service,
            systemIntegration: integration
        )
        defer {
            model.tearDown()
            integration.stop()
        }

        let loadTask = Task {
            await model.load(viewerId: "u1")
        }
        try await macPartyWait("retry attach wait started") {
            service.waitStarted
        }
        #expect(integration.isRunning)
        loadTask.cancel()
        await loadTask.value
        #expect(service.waitPaths == ["/api/v1/hls/s1/master.m3u8"])
        #expect(!integration.isRunning)
        #expect(!model.authExpired)
    }

    @Test("delayed leave closes immediately once and cannot dismiss a later room")
    func delayedLeaveViewClosesImmediately() async throws {
        let log = MacPartyRequestLog()
        let gate = MacPartyLeaveRequestGate()
        let detail = try macPartyLiveDetailJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/leave"):
                gate.markStarted()
                gate.waitForRelease()
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        defer { gate.releaseBlocked() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        let recorder = MacPartyLiveCloseRecorder()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                onClose: { recorder.close(model: model) }
            ),
            size: CGSize(width: 900, height: 700)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("live player attached") {
            model.detail?.itemTitle == "Arrival" && player.installed.count == 1
        }
        try await host.settle()
        #expect(host.press(label: strings.common.close))
        try await macPartyWait("delayed leave started after immediate close") {
            recorder.closeDeliveries == 1 && gate.hasStarted
        }
        #expect(recorder.tornDownAtClose)
        #expect(recorder.activeLiveRoom == nil)
        #expect(model.engine.isTornDown)
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)

        recorder.openLaterRoom()
        gate.releaseBlocked()
        try await Task.sleep(for: .milliseconds(160))
        #expect(recorder.closeDeliveries == 1)
        #expect(recorder.activeLiveRoom == "p2")
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
    }

    @Test("leave confirmation closes immediately while the leave request is delayed")
    func leaveConfirmationClosesImmediately() async throws {
        let log = MacPartyRequestLog()
        let gate = MacPartyLeaveRequestGate()
        let detail = try macPartyLiveDetailJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/leave"):
                gate.markStarted()
                gate.waitForRelease()
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        defer { gate.releaseBlocked() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        let recorder = MacPartyLiveCloseRecorder()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                onClose: { recorder.close(model: model) }
            ),
            size: CGSize(width: 900, height: 700)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("live player attached") {
            model.detail?.itemTitle == "Arrival" && player.installed.count == 1
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        try await host.settle()
        #expect(host.press(label: strings.party.leaveParty))
        try await macPartyWait("leave confirmation presented") {
            host.accessibilitySnapshotIncludingSheets()
                .contains(strings.party.leaveConfirmTitle)
        }
        try await host.settle()
        #expect(host.pressInConfirmation(label: strings.party.leave))
        try await macPartyWait("leave confirmation dismissed before network resolve") {
            recorder.closeDeliveries == 1 && gate.hasStarted
        }
        #expect(recorder.tornDownAtClose)
        #expect(model.engine.isTornDown)
        recorder.openLaterRoom()
        gate.releaseBlocked()
        try await Task.sleep(for: .milliseconds(160))
        #expect(recorder.closeDeliveries == 1)
        #expect(recorder.activeLiveRoom == "p2")
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
    }

    @Test("closing while retry is delayed dismisses immediately and ignores the stale response")
    func closeDuringRetryClosesImmediately() async throws {
        let log = MacPartyRequestLog()
        let leaveGate = MacPartyLeaveRequestGate()
        let retryGate = MacPartySSEReleaseGate()
        let detail = try macPartyLiveDetailJSON()
        let attempts = MacPartyAttemptCounter()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                if attempts.next() == 1 {
                    return .init(status: 422, json: #"{"code":"invalid","message":"Party unavailable"}"#)
                }
                retryGate.waitForRelease()
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/leave"):
                leaveGate.markStarted()
                leaveGate.waitForRelease()
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        defer {
            retryGate.releaseBlocked()
            leaveGate.releaseBlocked()
        }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        let recorder = MacPartyLiveCloseRecorder()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                onClose: { recorder.close(model: model) }
            ),
            size: CGSize(width: 900, height: 700)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("first load failed with retry") {
            log.count(path: "/api/v1/parties/p1") == 1
                && host.accessibilitySnapshot().contains(strings.common.tryAgain)
        }
        try await host.settle()
        #expect(host.press(label: strings.common.tryAgain))
        try await macPartyWait("retry request in flight") {
            log.count(path: "/api/v1/parties/p1") == 2
        }
        try await host.settle()
        #expect(host.press(label: strings.common.close))
        try await macPartyWait("close dismissed while retry response is delayed") {
            recorder.closeDeliveries == 1
        }
        #expect(recorder.tornDownAtClose)
        #expect(model.engine.isTornDown)

        recorder.openLaterRoom()
        retryGate.releaseBlocked()
        try await macPartyWait("leave request started after close") {
            leaveGate.hasStarted
        }
        #expect(recorder.closeDeliveries == 1)
        #expect(recorder.activeLiveRoom == "p2")
        leaveGate.releaseBlocked()
        try await Task.sleep(for: .milliseconds(160))
        #expect(recorder.closeDeliveries == 1)
        #expect(recorder.activeLiveRoom == "p2")
        #expect(log.count(path: "/api/v1/parties/p1") == 2)
        #expect(player.installed.isEmpty)
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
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
        #expect(message == AppStrings.english.errors.requestRejected)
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

    @Test("ended room cancels a pending initial attach wait")
    func endedRoomCancelsPendingAttach() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let endedEvent = try macPartySSEEvent([
            "event": "party.ended",
            "reason": "item_completed",
        ])
        let gate = MacPartySSEReleaseGate()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                gate.waitForRelease()
                return .init(text: endedEvent)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        let client = try macPartyClient(stub: stub)
        let service = MacPartyControlledWaitService()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: MacPartyFakePlayer(),
            serviceOverride: service,
            systemIntegration: nil
        )
        defer {
            gate.releaseBlocked()
            service.releaseWait()
            model.tearDown()
        }
        defer { await stub.invalidate() }

        let loadTask = Task {
            await model.load(viewerId: "u1")
        }
        try await macPartyWait("initial attach is waiting for the playlist") {
            service.waitStarted
        }
        gate.releaseBlocked()
        do {
            try await macPartyWait(
                "ended room cancels the pending attach wait",
                timeout: .seconds(1)
            ) {
                service.waitCancelled && model.phase == .ended
            }
        } catch {
            Issue.record("Pending initial attach wait was not cancelled after the room ended")
            service.releaseWait()
            await loadTask.value
            return
        }
        await loadTask.value
        #expect(service.waitCancelled)
        #expect(model.phase == .ended)
        #expect(!model.authExpired)
    }

    @Test("closing after a stream 401 dismisses the torn-down room and sends no leave")
    func closeAfterStreamUnauthorizedDismisses() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON()
        let gate = MacPartySSEReleaseGate()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                gate.waitForRelease()
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let service = MacPartyControlledWaitService()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: MacPartyFakePlayer(),
            serviceOverride: service,
            systemIntegration: nil
        )
        let recorder = MacPartyLiveCloseRecorder()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                onClose: { recorder.close(model: model) }
            ),
            size: CGSize(width: 900, height: 700)
        )
        defer {
            gate.releaseBlocked()
            service.releaseWait()
            host.tearDown()
            model.tearDown()
        }
        defer { await stub.invalidate() }
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("attach waiting for 401 stream") { service.waitStarted }
        gate.releaseBlocked()
        try await macPartyWait("stream 401 tears down pending room") {
            model.authExpired && model.engine.isTornDown
        }
        try await host.settle()
        #expect(host.press(label: strings.common.close))
        try await macPartyWait("torn-down room closes immediately") {
            recorder.closeDeliveries == 1
        }
        #expect(recorder.tornDownAtClose)
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 0)
        try await macPartyWait("pending attach wait cancelled on stream 401") {
            service.waitCancelled
        }
    }

    @Test("interrupted room SSE resyncs fresh state and reconnect 401 expires auth")
    func reconnectsResyncsAndExpires() async throws {
        let log = MacPartyRequestLog()
        let initialDetail = try macPartyLiveDetailJSON(
            recentChat: [macPartyChatObject(id: 1, body: "Welcome")]
        )
        let freshDetail = try macPartyLiveDetailJSON(
            recentChat: [
                macPartyChatObject(id: 1, body: "Welcome"),
                macPartyChatObject(id: 2, userId: "u-host", displayName: "Nora", body: "Resynced"),
            ],
            transport: macPartyTransportObject(
                playing: false,
                positionSeconds: 120,
                pausedBy: macPartyMemberObject(userId: "u-host", displayName: "Nora"),
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
        )
        let detailAttempts = MacPartyAttemptCounter()
        let eventAttempts = MacPartyAttemptCounter()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/parties/p1":
                return .init(json: detailAttempts.next() == 1 ? initialDetail : freshDetail)
            case "/api/v1/items/m1/subtitles":
                return .init(json: "[]")
            case "/api/v1/parties/p1/events":
                if eventAttempts.next() == 1 {
                    return .init(text: "")
                }
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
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
        try await macPartyWait(
            "reconnect resyncs the room then expires on 401",
            timeout: .seconds(4)
        ) {
            model.authExpired
                && model.engine.isTornDown
                && model.detail?.recentChat.map(\.body) == ["Welcome", "Resynced"]
        }
        #expect(log.count(path: "/api/v1/parties/p1") == 2)
        #expect(log.count(path: "/api/v1/parties/p1/events") == 2)
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 0)
        #expect(player.installed.count == 1)
    }

    @Test("party extras load markers and trickplay, keep volume local and seek skip markers and chapters through room controls")
    func partyControlsExtrasAndLocalVolume() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(
                    id: "s1",
                    startSeconds: 0,
                    tierNames: ["720p", "1080p"]
                )
            )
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
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        try await macPartyWait("party extras and subtitles loaded") {
            model.markers != nil && model.trickplay != nil
                && model.subtitleDiscoveryPhase == .loaded
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(15))
        #expect(model.sharedTierNames == ["720p", "1080p"])
        #expect(model.chapters.count == 2)
        #expect(model.activeChapterIndex == 0)
        let marker = try #require(model.activeSkipMarker)
        #expect(marker.kind == "intro")
        #expect(model.trickplay?.frames.count == 2)

        #expect(model.volumePercent == 70)
        #expect(model.effectiveVolumePercent == 70)
        model.setVolumePercent(42)
        #expect(model.volumePercent == 42)
        #expect(player.volumeCalls.last == 0.42)
        model.toggleMute()
        #expect(model.isMuted)
        #expect(model.effectiveVolumePercent == 0)
        #expect(player.volumeCalls.last == 0)
        model.adjustVolume(by: MacPlayerKeyboardMap.volumeStepPercent)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 47)
        #expect(player.volumeCalls.last == 0.47)

        await model.skipMarker(marker)
        let skipRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
        )
        #expect(skipRequest.jsonObject?["action"] as? String == "seek")
        #expect((skipRequest.jsonObject?["position"] as? NSNumber)?.doubleValue == 30)
        #expect(model.position == 30)
        #expect(model.activeSkipMarker == nil)

        let secondChapter = try #require(model.chapters.last)
        await model.selectChapter(secondChapter)
        let chapterRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
        )
        #expect(chapterRequest.jsonObject?["action"] as? String == "seek")
        #expect((chapterRequest.jsonObject?["position"] as? NSNumber)?.doubleValue == 300)
        #expect(model.position == 300)
        #expect(model.activeChapterIndex == 1)
        #expect(log.count(path: "/api/v1/parties/p1/control", method: "POST") == 2)
    }

    @Test("party extras 401 expires the shared session without failing playback controls")
    func partyExtrasUnauthorized() async throws {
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
            case "/api/v1/items/m1/markers":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            case "/api/v1/parties/p1/events":
                return .init(text: "")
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
        try await macPartyWait("party markers 401 marks auth expired") {
            model.authExpired
        }
        #expect(model.markers == nil)
        #expect(model.trickplay == nil)
        #expect(log.count(path: "/api/v1/items/m1/markers") == 1)
        #expect(log.count(path: "/api/v1/items/m1/trickplay") == 0)
    }

    @Test("hosted party live chrome exposes volume, mute, full screen, AirPlay and skip marker actions")
    func hostedPartyLiveChromeControls() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            seats: [
                macPartySeatObject(userId: "u1", displayName: "Ada"),
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
            ],
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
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
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
            case ("POST", "/api/v1/parties/p1/leave"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let recorder = MacPartyLiveCloseRecorder()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                onClose: { recorder.close(model: model) }
            ),
            size: CGSize(width: 1100, height: 760)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("hosted live chrome loaded extras") {
            model.detail?.itemTitle == "Arrival" && player.installed.count == 1
                && model.markers != nil && model.trickplay != nil
                && model.subtitleDiscoveryPhase == .loaded
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(15))
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(!snapshot.contains(strings.player.volume))
        #expect(snapshot.contains(strings.player.mute))
        #expect(snapshot.contains(strings.player.skipIntro))
        #expect(snapshot.contains(strings.player.airPlay))
        #expect(snapshot.contains(strings.player.enterFullScreen))
        #expect(!snapshot.contains(strings.player.pictureInPicture))

        #expect(host.press(label: strings.player.mute))
        try await macPartyWait("party mute toggles") {
            model.isMuted && host.accessibilitySnapshot().contains(strings.player.unmute)
        }
        #expect(player.volumeCalls.last == 0)

        #expect(host.press(label: strings.player.skipIntro))
        try await macPartyWait("skip marker posts a room seek") {
            let request = log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
            return request?.jsonObject?["action"] as? String == "seek"
                && (request?.jsonObject?["position"] as? NSNumber)?.doubleValue == 30
        }
        #expect(model.position == 30)

        #expect(host.press(label: strings.party.leaveParty))
        try await macPartyWait("leave confirmation shown from live chrome") {
            host.accessibilitySnapshotIncludingSheets()
                .contains(strings.party.leaveConfirmTitle)
        }
        try await host.settle()
        #expect(host.pressInConfirmation(label: strings.party.leave))
        try await macPartyWait("confirmed leave closes the player") {
            recorder.closeDeliveries == 1
        }
        #expect(recorder.tornDownAtClose)
    }

    @Test("hosted party settings show shared tiers, chapters and authoritative burn-in tracks")
    func hostedPartySettingsChaptersAndTiers() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(
                    id: "s1",
                    startSeconds: 0,
                    tierNames: ["720p", "1080p"]
                )
            )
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
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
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
        try await macPartyWait("party settings extras loaded") {
            model.markers != nil && model.subtitleDiscoveryPhase == .loaded
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(15))
        let strings = AppStrings.forLocale(.en)
        let host = MacPartyHost(
            root: MacPartySettingsView(model: model)
                .environment(\.locale, Locale(identifier: "en"))
                .marinerThemeContext(.marinerDark)
                .frame(width: 560, height: 700),
            size: CGSize(width: 600, height: 720)
        )
        defer { host.tearDown() }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.player.chapters))
        #expect(snapshot.contains("720p"))
        #expect(snapshot.contains("1080p"))
        #expect(snapshot.contains("Arabic"))
        let chapterLabel = "Arrival, \(MediaFormatting.clockText(seconds: 300))"
        #expect(host.press(label: chapterLabel))
        try await macPartyWait("party chapter selection posts a room seek") {
            let request = log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
            return request?.jsonObject?["action"] as? String == "seek"
                && (request?.jsonObject?["position"] as? NSNumber)?.doubleValue == 300
        }
        #expect(model.position == 300)
        #expect(model.activeChapterIndex == 1)
    }

    @Test("hosted party live player routes solo keyboard shortcuts to room controls and local volume")
    func hostedPartyLiveKeyboardShortcuts() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
            case ("POST", "/api/v1/parties/p1/leave"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let controller = MacPlayerWindowController()
        let recorder = MacPartyLiveCloseRecorder()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                windowController: controller,
                onClose: { recorder.close(model: model) }
            ),
            size: CGSize(width: 1000, height: 720)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("keyboard party player loaded extras") {
            model.detail?.itemTitle == "Arrival" && player.installed.count == 1
                && model.markers != nil && model.subtitleDiscoveryPhase == .loaded
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(15))
        try await host.settle()
        let window = try #require(controller.window)

        let mute = try macPartyKeyEvent(window: window, keyCode: 46, characters: "m")
        #expect(controller.handleKeyEvent(mute) == nil)
        #expect(model.isMuted)
        #expect(player.volumeCalls.last == 0)

        let skip = try macPartyKeyEvent(window: window, keyCode: 1, characters: "s")
        #expect(controller.handleKeyEvent(skip) == nil)
        try await macPartyWait("shortcut s posts the active skip marker seek") {
            let request = log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
            return request?.jsonObject?["action"] as? String == "seek"
                && (request?.jsonObject?["position"] as? NSNumber)?.doubleValue == 30
        }
        #expect(model.position == 30)

        let pause = try macPartyKeyEvent(window: window, keyCode: 49, characters: " ")
        #expect(controller.handleKeyEvent(pause) == nil)
        try await macPartyWait("space toggles the room playback control") {
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last?
                .jsonObject?["action"] as? String == "pause"
        }

        #expect(host.press(label: strings.party.leaveParty))
        try await macPartyWait("keyboard test leave confirmation") {
            host.accessibilitySnapshotIncludingSheets()
                .contains(strings.party.leaveConfirmTitle)
        }
        try await host.settle()
        #expect(host.pressInConfirmation(label: strings.party.leave))
        try await macPartyWait("keyboard test closed") {
            recorder.closeDeliveries == 1
        }
    }

    @Test("hosted party compact volume leads transport in English and Arabic RTL")
    func hostedPartyVolumeLeadsAndPanelAnchors() async throws {
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
        )
        let englishFixture = try macPartyHostedLiveFixture(detail: detail)
        defer { await englishFixture.stub.invalidate() }
        defer { englishFixture.model.tearDown() }
        let englishStrings = AppStrings.forLocale(.en)
        let english = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: englishFixture.session,
                sessionStore: englishFixture.sessionStore,
                model: englishFixture.model,
                locale: .en,
                onClose: {}
            ),
            size: CGSize(width: 1100, height: 760)
        )
        defer { english.tearDown() }
        try await macPartyWait("english party volume loaded") {
            englishFixture.model.detail?.itemTitle == "Arrival"
                && englishFixture.player.installed.count == 1
                && englishFixture.model.markers != nil
                && englishFixture.model.subtitleDiscoveryPhase == .loaded
        }
        await englishFixture.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await englishFixture.model.engine.handle(.timeControl(.playing))
        await englishFixture.model.engine.handle(.timeMoved(15))
        try await english.settle()
        try await english.settle()
        let initialEnglish = english.accessibilitySnapshot()
        #expect(initialEnglish.contains(englishStrings.player.mute))
        #expect(!initialEnglish.contains(englishStrings.player.volume))
        #expect(initialEnglish.strings.filter { $0 == englishStrings.player.seek }.count == 1)
        let englishMute = try #require(english.frame(label: englishStrings.player.mute))
        let englishPause = try #require(english.frame(label: englishStrings.common.pause))
        let englishSkip = try #require(english.frame(label: englishStrings.player.goBack10))
        #expect(englishMute.midX < englishPause.midX)
        #expect(englishMute.midX < englishSkip.midX)
        if let airPlay = english.frame(label: englishStrings.player.airPlay) {
            #expect(englishMute.midX < airPlay.midX)
        }
        #expect(english.press(label: englishStrings.player.mute))
        try await macPartyWait("party mute activation reveals anchored panel") {
            let snapshot = english.accessibilitySnapshot()
            return englishFixture.model.isMuted
                && snapshot.contains(englishStrings.player.unmute)
                && snapshot.contains(englishStrings.player.volume)
        }
        try await english.settle()
        let sliderFrame = try #require(english.frame(label: englishStrings.player.volume))
        #expect(sliderFrame.maxY <= englishMute.minY)
        try macAssertVolumePanelGeometry(
            host: english,
            strings: englishStrings,
            locale: .en,
            elapsedText: MediaFormatting.clockText(seconds: 15),
            totalText: MediaFormatting.clockText(seconds: 600),
            transportLabels: [
                englishStrings.common.pause,
                englishStrings.player.goBack10,
                englishStrings.player.goForward10,
            ],
            volumeButtonFrame: englishMute,
            configuration: "party-en"
        )
        #expect(english.press(label: englishStrings.player.unmute))
        try await macPartyWait("party unmute restores label") {
            !englishFixture.model.isMuted
                && english.accessibilitySnapshot().contains(englishStrings.player.mute)
        }

        let arabicFixture = try macPartyHostedLiveFixture(detail: detail)
        defer { await arabicFixture.stub.invalidate() }
        defer { arabicFixture.model.tearDown() }
        let arabicStrings = AppStrings.forLocale(.ar)
        let arabic = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: arabicFixture.session,
                sessionStore: arabicFixture.sessionStore,
                model: arabicFixture.model,
                locale: .ar,
                easyReading: true,
                typeSize: .accessibility2,
                onClose: {}
            ),
            size: CGSize(width: 1100, height: 860)
        )
        defer { arabic.tearDown() }
        try await macPartyWait("arabic party volume loaded") {
            arabicFixture.model.detail?.itemTitle == "Arrival"
                && arabicFixture.player.installed.count == 1
                && arabicFixture.model.markers != nil
                && arabicFixture.model.subtitleDiscoveryPhase == .loaded
        }
        await arabicFixture.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await arabicFixture.model.engine.handle(.timeControl(.playing))
        await arabicFixture.model.engine.handle(.timeMoved(15))
        try await arabic.settle()
        try await arabic.settle()
        try await macPartyWait("arabic party volume visible") {
            arabic.accessibilitySnapshot().contains(arabicStrings.player.mute)
        }
        let arabicMute = try #require(arabic.frame(label: arabicStrings.player.mute))
        let arabicPause = try #require(arabic.frame(label: arabicStrings.common.pause))
        let arabicSkip = try #require(arabic.frame(label: arabicStrings.player.goBack10))
        #expect(arabicMute.midX > arabicPause.midX)
        #expect(arabicMute.midX > arabicSkip.midX)
        if let airPlay = arabic.frame(label: arabicStrings.player.airPlay) {
            #expect(arabicMute.midX > airPlay.midX)
        }
        #expect(arabic.press(label: arabicStrings.player.mute))
        try await macPartyWait("arabic party volume panel visible") {
            let snapshot = arabic.accessibilitySnapshot()
            return arabicFixture.model.isMuted
                && snapshot.contains(arabicStrings.player.unmute)
                && snapshot.contains(arabicStrings.player.volume)
        }
        try await arabic.settle()
        try macAssertVolumePanelGeometry(
            host: arabic,
            strings: arabicStrings,
            locale: .ar,
            elapsedText: MediaFormatting.clockText(seconds: 15),
            totalText: MediaFormatting.clockText(seconds: 600),
            transportLabels: [
                arabicStrings.common.pause,
                arabicStrings.player.goBack10,
                arabicStrings.player.goForward10,
            ],
            volumeButtonFrame: arabicMute,
            configuration: "party-ar-rtl-easy-accessibility"
        )
    }

    @Test("hosted party volume panel clears chrome on compact windows and accessibility sizes")
    func hostedPartyVolumePanelCompactGeometry() async throws {
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
        )
        let cases: [(name: String, locale: AppLocale, easyReading: Bool, typeSize: DynamicTypeSize, size: CGSize)] = [
            ("party-en-compact", .en, false, .large, CGSize(width: 760, height: 560)),
            ("party-ar-rtl-compact-accessibility", .ar, true, .accessibility2, CGSize(width: 760, height: 660)),
        ]
        for config in cases {
            try await assertPartyCompactVolumePanel(config, detail: detail)
        }
    }

    private func assertPartyCompactVolumePanel(
        _ config: (name: String, locale: AppLocale, easyReading: Bool, typeSize: DynamicTypeSize, size: CGSize),
        detail: String
    ) async throws {
        let fixture = try macPartyHostedLiveFixture(detail: detail)
        defer { await fixture.stub.invalidate() }
        defer { fixture.model.tearDown() }
        let strings = AppStrings.forLocale(config.locale)
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: fixture.session,
                sessionStore: fixture.sessionStore,
                model: fixture.model,
                locale: config.locale,
                easyReading: config.easyReading,
                typeSize: config.typeSize,
                onClose: {}
            ),
            size: config.size
        )
        defer { host.tearDown() }
        try await macPartyWait("\(config.name) loaded") {
            fixture.model.detail?.itemTitle == "Arrival"
                && fixture.player.installed.count == 1
                && fixture.model.markers != nil
                && fixture.model.subtitleDiscoveryPhase == .loaded
        }
        await fixture.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await fixture.model.engine.handle(.timeControl(.playing))
        await fixture.model.engine.handle(.timeMoved(15))
        try await host.settle()
        try await host.settle()
        try await macPartyWait("\(config.name) controls visible") {
            host.accessibilitySnapshot().contains(strings.player.mute)
        }
        let volumeButtonFrame = try #require(
            host.frame(label: strings.player.mute),
            "\(config.name): missing volume button frame"
        )
        #expect(host.press(label: strings.player.mute), "\(config.name): mute activation failed")
        try await macPartyWait("\(config.name) panel visible") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.player.unmute)
                && snapshot.contains(strings.player.volume)
        }
        try await host.settle()
        try macAssertVolumePanelGeometry(
            host: host,
            strings: strings,
            locale: config.locale,
            elapsedText: MediaFormatting.clockText(seconds: 15),
            totalText: MediaFormatting.clockText(seconds: 600),
            transportLabels: [
                strings.common.pause,
                strings.player.goBack10,
                strings.player.goForward10,
            ],
            volumeButtonFrame: volumeButtonFrame,
            configuration: config.name
        )
    }

    @Test("hosted party chrome auto-hides while playing, reveals on tap and keyboard controls still work")
    func hostedPartyChromeAutoHide() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 15,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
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
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"), ("POST", "/api/v1/parties/p1/leave"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let chrome = MacPlayerChromeVisibility(autoHideDelay: .milliseconds(700))
        let controller = MacPlayerWindowController()
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                windowController: controller,
                chrome: chrome,
                onClose: {}
            ),
            size: CGSize(width: 1100, height: 760)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("party auto-hide loaded") {
            model.detail?.itemTitle == "Arrival" && player.installed.count == 1
                && model.markers != nil && model.subtitleDiscoveryPhase == .loaded
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(15))
        try await host.settle()
        try await macPartyWait("party chrome starts visible") {
            host.accessibilitySnapshot().contains(strings.party.leaveParty)
                && host.accessibilitySnapshot().contains(strings.player.mute)
        }
        try await macPartyWait("party chrome hidden while playing") {
            chrome.isHidden
                && !host.accessibilitySnapshot().contains(strings.party.leaveParty)
                && !host.accessibilitySnapshot().contains(strings.player.mute)
        }
        #expect(chrome.isHidden)
        #expect(!host.press(label: strings.party.leaveParty))
        #expect(host.isEnabled(label: strings.player.mute) != true)

        host.click(at: NSPoint(x: 550, y: 380))
        try await macPartyWait("party tap reveals chrome") {
            !chrome.isHidden
                && host.accessibilitySnapshot().contains(strings.party.leaveParty)
                && host.accessibilitySnapshot().contains(strings.player.mute)
        }
        #expect(!chrome.isHidden)
        try await macPartyWait("party chrome hides again") {
            chrome.isHidden
                && !host.accessibilitySnapshot().contains(strings.party.leaveParty)
        }

        let window = try #require(controller.window)
        let mute = try macPartyKeyEvent(window: window, keyCode: 46, characters: "m")
        #expect(controller.handleKeyEvent(mute) == nil)
        #expect(model.isMuted)
        try await macPartyWait("party keyboard mute reveals chrome") {
            !chrome.isHidden
                && host.accessibilitySnapshot().contains(strings.player.unmute)
        }
        try await macPartyWait("party chrome hides after keyboard interaction") {
            chrome.isHidden
                && !host.accessibilitySnapshot().contains(strings.party.leaveParty)
        }
        let seek = try macPartyKeyEvent(window: window, keyCode: 124, characters: "")
        #expect(controller.handleKeyEvent(seek) == nil)
        try await macPartyWait("party keyboard seek works while hidden") {
            let request = log.requests(path: "/api/v1/parties/p1/control", method: "POST").last
            return request?.jsonObject?["action"] as? String == "seek"
        }
        try await macPartyWait("party keyboard seek reveals chrome") {
            !chrome.isHidden
                && host.accessibilitySnapshot().contains(strings.party.leaveParty)
        }
        let pause = try macPartyKeyEvent(window: window, keyCode: 49, characters: " ")
        #expect(controller.handleKeyEvent(pause) == nil)
        try await macPartyWait("party keyboard pause posts control") {
            log.requests(path: "/api/v1/parties/p1/control", method: "POST").last?
                .jsonObject?["action"] as? String == "pause"
        }
        await model.engine.handle(.timeControl(.paused))
        try await macPartyWait("pause keeps party chrome visible") {
            host.accessibilitySnapshot().contains(strings.party.leaveParty)
        }
        try await Task.sleep(for: .milliseconds(850))
        #expect(!chrome.isHidden)
        #expect(host.accessibilitySnapshot().contains(strings.party.leaveParty))
    }

    @Test("hosted party initial loading shows only one branded PortLight loading mark")
    func hostedPartyLoadingMark() async throws {
        let gate = MacPartyBlockingRequestGate()
        let stub = MacPartyStubSession { request in
            gate.wait()
            return .init(status: 503, json: #"{"code":"unavailable","message":"blocked"}"#)
        }
        defer { await stub.invalidate() }
        defer { gate.open() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: session.client,
            player: MacPartyFakePlayer(),
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let host = MacPartyHost(
            root: macPartyLivePlayerRoot(
                session: session,
                sessionStore: sessionStore,
                model: model,
                onClose: {}
            ),
            size: CGSize(width: 1000, height: 640)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("party load request started") {
            gate.hasStarted
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.player.starting))
        #expect(snapshot.contains(strings.common.close))
        #expect(!snapshot.contains(strings.player.mute))
        #expect(!snapshot.contains(strings.player.volume))
        #expect(!snapshot.contains(strings.party.leaveParty))
        let bitmap = try host.bitmap()
        #expect(bitmap.pixelWidth >= 1000)
        #expect(bitmap.distinctColors >= 6)
    }

    @Test("completion heartbeat stays clamped and replay seeks through the room without pausing")
    func completionHeartbeatGuard() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 0,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(599.5))
        await model.engine.handle(.reachedEnd)
        #expect(model.position == 600)
        #expect(model.engine.hasReachedEnd)
        #expect(!model.isPlaying)
        #expect(!model.isSynced)
        let playCallsAtEnd = player.playCalls
        let seekCountAtEnd = player.seekCalls.count
        player.currentTimeSeconds = 600

        model.sync(try macPartyDecodedTransport(playing: true, positionSeconds: 603))
        #expect(model.position <= model.duration)
        #expect(model.position == 600)
        #expect(!model.isPlaying)
        #expect(model.engine.hasReachedEnd)
        #expect(!model.isSynced)
        #expect(player.playCalls == playCallsAtEnd)
        #expect(player.seekCalls.count == seekCountAtEnd)
        #expect(log.count(path: "/api/v1/parties/p1/control", method: "POST") == 0)

        await model.togglePlayback()
        let controls = log.requests(path: "/api/v1/parties/p1/control", method: "POST")
        #expect(controls.count == 1)
        #expect(controls.last?.jsonObject?["action"] as? String == "seek")
        #expect((controls.last?.jsonObject?["position"] as? NSNumber)?.doubleValue == 0)
        #expect(controls.allSatisfy { $0.jsonObject?["action"] as? String != "pause" })

        model.sync(try macPartyDecodedTransport(playing: true, positionSeconds: 0))
        try await macPartyWait("replay seek lands") { player.seekCalls.last == 0 }
        #expect(model.position == 0)
        #expect(!model.engine.hasReachedEnd)
        #expect(model.isPlaying)
        #expect(player.playCalls == playCallsAtEnd + 1)
        #expect(player.seekCalls.last == 0)
        #expect(model.isSynced)
    }

    @Test("declined interruption heartbeat stays paused and local resume plays without posting room pause")
    func declinedInterruptionModelGuard() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyLiveDetailJSON(
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 10,
                session: macPartySessionObject(id: "s1", startSeconds: 0)
            )
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: macPartyLiveExtrasMarkersJSON)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(json: macPartyLiveExtrasTrickplayJSON)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let client = try macPartyClient(stub: stub)
        let player = MacPartyFakePlayer()
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: player,
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }

        await model.load(viewerId: "u1")
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(10))
        #expect(model.isSynced)
        let playCallsBeforeInterruption = player.playCalls
        let seekCountBeforeInterruption = player.seekCalls.count

        model.engine.beginInterruption()
        await model.engine.handle(.timeControl(.paused))
        model.engine.endInterruption(shouldResume: false)
        #expect(model.engine.hasLocalPlaybackHold)
        #expect(!model.isPlaying)
        #expect(!model.isSynced)

        model.sync(try macPartyDecodedTransport(playing: true, positionSeconds: 12))
        #expect(model.position == 12)
        #expect(!model.isPlaying)
        #expect(model.engine.hasLocalPlaybackHold)
        #expect(!model.isSynced)
        #expect(player.playCalls == playCallsBeforeInterruption)
        #expect(player.seekCalls.count == seekCountBeforeInterruption)
        #expect(log.count(path: "/api/v1/parties/p1/control", method: "POST") == 0)

        await model.togglePlayback()
        #expect(log.count(path: "/api/v1/parties/p1/control", method: "POST") == 0)
        #expect(!model.engine.hasLocalPlaybackHold)
        #expect(model.isPlaying)
        #expect(model.isSynced)
        #expect(model.position == 12)
        #expect(player.playCalls == playCallsBeforeInterruption + 1)
        #expect(player.seekCalls.last == 12)
    }
}
