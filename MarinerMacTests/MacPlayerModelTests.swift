import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MarinerKit
import Testing
@testable import MarinerMac

// MARK: - Online fixture

private let macPlayerBaseURL = URL(string: "http://mariner.player.test:7797")!

private struct MacPlayerOnlineFixture: Sendable {
    var savedStateJSON: String?
    var preferencesJSON: String = macPlayerPreferencesJSON()
    var nextUpJSON: String?
    var itemDuration: Double = 600
    var trickplayJSON: String?
    var trickplayFailureStatus: Int?
    var spriteData: Data?
}

private func macPlayerPreferencesJSON(
    resumeBehaviour: String = "ask",
    defaultVolume: Int = 55,
    onFinish: String = "stay",
    autoplayNext: Bool = true,
    nextUpWait: Int = 10,
    subtitleMode: String = "always"
) -> String {
    let entries = [
        #"{"key":"playback.resume_behaviour","value":"\#(resumeBehaviour)","source":"profile","kind":"enum","section":"playback","options":[],"hidden":false}"#,
        #"{"key":"playback.default_volume","value":\#(defaultVolume),"source":"profile","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":100}"#,
        #"{"key":"playback.on_finish","value":"\#(onFinish)","source":"profile","kind":"enum","section":"playback","options":[],"hidden":false}"#,
        #"{"key":"playback.autoplay_next","value":\#(autoplayNext),"source":"profile","kind":"bool","section":"playback","options":[],"hidden":false}"#,
        #"{"key":"playback.next_up_wait","value":\#(nextUpWait),"source":"profile","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":30}"#,
        #"{"key":"subtitles.default_mode","value":"\#(subtitleMode)","source":"profile","kind":"enum","section":"subtitles","options":[],"hidden":false}"#,
        #"{"key":"subtitles.preferred_language","value":"","source":"profile","kind":"string","section":"subtitles","options":[],"hidden":false}"#,
        #"{"key":"subtitles.prefer_forced","value":false,"source":"profile","kind":"bool","section":"subtitles","options":[],"hidden":false}"#,
    ]
    return #"{"preferences":[\#(entries.joined(separator: ","))]}"#
}

private func macPlayerItemJSON(id: String, duration: Double) -> String {
    let title: String
    let extra: String
    switch id {
    case "m1":
        title = "Arrival"
        extra = ""
    case "m2":
        title = "Second Film"
        extra = ""
    case "e2":
        title = "Episode 2"
        extra = #","episode_number":2,"season_number":1,"show_title":"Harbor Lights""#
    default:
        title = id
        extra = ""
    }
    return #"{"id":"\#(id)","library_id":"movies","title":"\#(title)","duration_seconds":\#(duration),"favorited":false\#(extra)}"#
}

private let macPlayerTechnicalJSON = #"{"probe_state":"ok","audio_tracks":[{"track_index":0,"language":"eng"}],"summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":600}}"#

private let macPlayerMarkersJSON = #"{"markers":[{"id":"c1","kind":"chapter","start_seconds":0,"title":"Opening","source":"embedded"},{"id":"c2","kind":"chapter","start_seconds":60,"title":"Second Chapter","source":"embedded"},{"id":"i1","kind":"intro","start_seconds":10,"end_seconds":30,"source":"embedded"}],"analysis_status":"completed"}"#

private let macPlayerSubtitlesJSON = #"[{"id":"sub1","media_item_id":"m1","format":"srt","source":"external","servable":true,"burnable":false,"forced":false,"is_default":true,"hearing_impaired":false,"language":"en","title":"English"}]"#

private let macPlayerVTT = "WEBVTT\n\n00:00.000 --> 00:10.000\nHello\n"

private func macPlayerOnlineHandler(
    log: MacPlayerRequestLog,
    fixture: MacPlayerOnlineFixture
) -> MacPlayerStubURLProtocol.Handler {
    { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        if method == "PUT", path == "/api/v1/me/preferences/playback.autoplay_next" {
            let body = macPlayerRequestBody(request)
            let requested = String(data: body, encoding: .utf8)?.contains("false") == true
            return .init(
                json: requested
                    ? #"{"key":"playback.autoplay_next","value":false,"source":"profile","applied":true}"#
                    : #"{"key":"playback.autoplay_next","value":true,"source":"profile","applied":true}"#
            )
        }
        if method == "GET", path == "/api/v1/me/preferences" {
            return .init(json: fixture.preferencesJSON)
        }
        if method == "GET", path.hasPrefix("/api/v1/items/") {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 3, parts[0] == "api", parts[1] == "v1", parts[2] == "items" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            let itemId = parts[3]
            if parts.count == 4 {
                return .init(json: macPlayerItemJSON(id: itemId, duration: fixture.itemDuration))
            }
            switch parts[4] {
            case "technical-info":
                return .init(json: macPlayerTechnicalJSON)
            case "playback-state":
                guard let saved = fixture.savedStateJSON else {
                    return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
                }
                return .init(json: saved)
            case "markers":
                return .init(json: macPlayerMarkersJSON)
            case "next-up":
                guard let next = fixture.nextUpJSON else {
                    return .init(status: 204, headers: [:], json: "")
                }
                return .init(json: next)
            case "subtitles":
                if parts.count == 6 {
                    return .init(text: macPlayerVTT)
                }
                return .init(json: macPlayerSubtitlesJSON)
            case "trickplay":
                if let status = fixture.trickplayFailureStatus {
                    return .init(
                        status: status,
                        json: #"{"code":"unauthorized","message":"Session expired"}"#
                    )
                }
                if parts.count == 6, parts[5] == "sprite.jpg" {
                    guard let spriteData = fixture.spriteData else {
                        return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
                    }
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "image/png"],
                        data: spriteData
                    )
                }
                guard let trickplay = fixture.trickplayJSON else {
                    return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
                }
                return .init(json: trickplay)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
    }
}

private final class MacPlayerNotificationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private final class MacPlayerRequestGate: @unchecked Sendable {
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

// MARK: - Online model suite

@Suite("Mac player online engine adapter", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacPlayerOnlineAdapterTests {
    private let directStreamURL = URL(string: "http://mariner.player.test:7797/api/v1/items/m1/stream")!

    @Test("direct load resolves preferences, resume prompt, transport, speed, volume and final save")
    func directLoadAndTransport() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: #"{"media_item_id":"m1","position_seconds":120,"duration_seconds":600,"completed":false,"updated_at":5}"#,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "ask",
                defaultVolume: 55,
                onFinish: "stay",
                autoplayNext: true,
                nextUpWait: 5
            ),
            nextUpJSON: nil
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        service.headers = ["Authorization": "Bearer viewer-token"]
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        #expect(model.item?.displayTitle == "Arrival")
        #expect(model.plan?.mode == .direct)
        #expect(model.resumePromptPosition == 120)
        #expect(model.position == 120)
        #expect(model.duration == 600)
        #expect(model.phase == .loading)
        #expect(model.engine.sourceKind == nil)
        #expect(!model.isOfflinePlayback)
        #expect(model.usedOnlineService)
        #expect(model.client != nil)
        #expect(model.volumePercent == 55)
        #expect(player.volumeCalls == [0.55])
        #expect(log.count(path: "/api/v1/items/m1") == 1)
        #expect(log.count(path: "/api/v1/items/m1/technical-info") == 1)
        #expect(log.count(path: "/api/v1/items/m1/playback-state") == 1)
        #expect(log.count(path: "/api/v1/me/preferences") == 1)
        #expect(service.startCalls.isEmpty)
        #expect(player.installed.isEmpty)

        await model.resumeFromPrompt()
        #expect(model.resumePromptPosition == nil)
        #expect(model.engine.sourceKind == .direct)
        #expect(player.installed.count == 1)
        #expect(player.installed.first?.url == directStreamURL)
        #expect(player.installed.first?.headers["Authorization"] == "Bearer viewer-token")
        #expect(player.seekCalls.isEmpty)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls == [120])
        #expect(player.playCalls == 1)
        #expect(model.phase == .ready)

        try await macPlayerWait("player extras loaded") {
            model.markers != nil
                && model.subtitleDiscoveryState == .loaded
                && model.subtitleCueLoadState == .loaded
        }
        #expect(model.chapters.map(\.title) == ["Opening", "Second Chapter"])
        #expect(model.subtitleTracks.count == 1)
        #expect(model.selectedSubtitleId == "sub1")
        #expect(model.subtitleState == MacPlayerModel.SubtitleState(itemID: "m1", generation: 1))

        await model.engine.handle(.timeMoved(5))
        #expect(model.position == 5)
        #expect(model.activeSubtitleText == "Hello")

        await model.engine.handle(.timeMoved(15))
        let marker = try #require(model.activeSkipMarker)
        #expect(marker.id == "i1")
        await model.skipMarker(marker)
        #expect(model.position == 30)
        #expect(player.seekCalls.last == 30)

        let chapterState = model.chapterState
        let secondChapter = try #require(chapterState.chapters.last)
        await model.selectChapter(secondChapter, state: chapterState)
        #expect(model.position == 60)
        #expect(player.seekCalls.last == 60)
        #expect(model.chapterState.activeIndex == 1)

        #expect(model.setPlaybackRate(1.5))
        #expect(model.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.isPlaying)
        model.togglePlayback()
        #expect(player.pauseCalls == 1)
        await model.engine.handle(.timeControl(.paused))
        #expect(!model.isPlaying)
        #expect(player.preferredRate == 1.5)
        model.togglePlayback()
        #expect(player.playCalls >= 2)
        #expect(player.playedRates.last == 1.5)

        model.setVolumePercent(25)
        #expect(model.volumePercent == 25)
        #expect(player.volumeCalls.last == 0.25)
        model.adjustVolume(by: 5)
        #expect(model.volumePercent == 30)
        #expect(player.volumeCalls.last == 0.3)
        model.setVolumePercent(150)
        #expect(model.volumePercent == 100)
        model.setVolumePercent(-10)
        #expect(model.volumePercent == 0)

        await model.engine.handle(.timeMoved(70))
        #expect(service.savedStates.contains { state in
            state.itemId == "m1" && abs(state.position - 70) < 0.001 && abs(state.duration - 600) < 0.001
        })
        let savedCount = service.savedStates.count
        let notification = MacPlayerNotificationBox()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in notification.increment() }
        defer { NotificationCenter.default.removeObserver(token) }

        let completion = model.finishSession()
        await completion?.value
        #expect(model.engine.isTornDown)
        #expect(service.savedStates.count > savedCount)
        #expect(service.savedStates.last?.itemId == "m1")
        #expect(abs((service.savedStates.last?.position ?? 0) - 70) < 0.001)
        #expect(notification.value == 1)
        #expect(model.finishSession() == nil)
        #expect(notification.value == 1)
    }

    @Test("resume and restart preferences bypass the prompt and seek as selected")
    func resumeAndRestartPreferences() async throws {
        let saved = #"{"media_item_id":"m1","position_seconds":120,"duration_seconds":600,"completed":false,"updated_at":5}"#
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: saved,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 40,
                onFinish: "stay"
            )
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)

        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let resumeModel = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { resumeModel.tearDown() }

        await resumeModel.load(itemId: "m1", client: client)
        #expect(resumeModel.resumePromptPosition == nil)
        #expect(resumeModel.plan?.mode == .direct)
        #expect(resumeModel.position == 120)
        #expect(resumeModel.volumePercent == 40)
        #expect(player.volumeCalls == [0.4])
        await resumeModel.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls == [120])
        #expect(resumeModel.phase == .ready)
        await resumeModel.finishSession()?.value

        let restartStub = MacPlayerStubSession(handler: macPlayerOnlineHandler(
            log: MacPlayerRequestLog(),
            fixture: MacPlayerOnlineFixture(
                savedStateJSON: saved,
                preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "restart")
            )
        ))
        defer { await restartStub.invalidate() }
        let restartClient = MarinerClient(
            baseURL: macPlayerBaseURL,
            token: "viewer-token",
            session: restartStub.session
        )
        let restartPlayer = MacPlayerFakePlayer()
        let restartService = MacPlayerFakeService()
        restartService.streamURLResult = directStreamURL
        let restartModel = MacPlayerModel(
            player: restartPlayer,
            serviceOverride: restartService,
            systemIntegration: nil
        )
        defer { restartModel.tearDown() }
        await restartModel.load(itemId: "m1", client: restartClient)
        #expect(restartModel.resumePromptPosition == nil)
        #expect(restartModel.position == 0)
        await restartModel.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(restartPlayer.seekCalls.isEmpty)
        #expect(restartModel.phase == .ready)
    }

    @Test("failed direct playback falls back once to anchored HLS and retry mints fresh HLS")
    func directFallbackAndRetry() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 70,
                onFinish: "stay"
            )
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        service.startResults = [
            .success(HlsSession(
                sessionId: "hls-1",
                masterPlaylistUrl: "/api/v1/hls/hls-1/master.m3u8",
                activeTiers: ["1080p", "720p"],
                durationSeconds: 600,
                startSeconds: 45
            )),
            .success(HlsSession(
                sessionId: "hls-2",
                masterPlaylistUrl: "/api/v1/hls/hls-2/master.m3u8",
                activeTiers: ["1080p", "720p"],
                durationSeconds: 600,
                startSeconds: 45
            )),
        ]
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        await model.engine.handle(.timeMoved(45))
        #expect(model.position == 45)
        #expect(model.setPlaybackRate(1.5))
        model.setVolumePercent(30)

        await model.engine.handle(.itemStatus(.failed, message: "decode failed"))
        try await macPlayerWait("direct fallback HLS ready") {
            service.startCalls.count == 1
                && player.installed.count == 2
                && model.engine.sourceKind == .hls
                && model.plan?.mode == .hls
        }
        #expect(service.startCalls[0].itemId == "m1")
        #expect(abs(service.startCalls[0].startSeconds - 45) < 0.001)
        #expect(service.startCalls[0].subtitleTrackId == nil)
        #expect(!service.startCalls[0].clientSessionId.isEmpty)
        #expect(player.installed.last?.url.path == "/api/v1/hls/hls-1/master.m3u8")
        #expect(model.didFallBackToHLS)
        #expect(model.plan?.reason == .playbackError)
        #expect(model.modeLabel == AppLanguage.strings.player.adaptiveStream)
        #expect(model.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        #expect(player.volumeCalls.last == 0.3)
        #expect(log.count(path: "/api/v1/items/m1") == 1)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(0))
        await model.engine.handle(.itemStatus(.failed, message: "hls failed"))
        guard case .failed = model.phase else {
            Issue.record("Expected failed phase after HLS failure")
            return
        }
        #expect(service.startCalls.count == 1)
        #expect(model.engine.sourceKind == .hls)

        await model.retry(client: client)
        try await macPlayerWait("fresh HLS retry") {
            service.startCalls.count == 2
                && player.installed.count == 3
                && model.engine.sourceKind == .hls
                && model.engine.phase == .loading
        }
        #expect(service.startCalls[1].itemId == "m1")
        #expect(abs(service.startCalls[1].startSeconds - 45) < 0.001)
        #expect(service.startCalls[1].clientSessionId != service.startCalls[0].clientSessionId)
        #expect(player.installed.last?.url.path == "/api/v1/hls/hls-2/master.m3u8")
        #expect(model.plan?.mode == .hls)
        #expect(model.plan?.reason == .playbackError)
        #expect(log.count(path: "/api/v1/items/m1") == 1)
        try await macPlayerWait("old HLS released on retry") {
            service.endCalls.contains { $0.sessionId == "hls-1" }
        }
        let completion = model.finishSession()
        await completion?.value
        try await macPlayerWait("current HLS released on close") {
            service.endCalls.contains { $0.sessionId == "hls-2" }
        }
    }

    @Test("unauthorized load expires auth and online finish posts home change once")
    func unauthorizedLoadAndOnlineFinish() async throws {
        let log = MacPlayerRequestLog()
        let stub = MacPlayerStubSession { request in
            log.append(request)
            return .init(
                status: 401,
                json: #"{"code":"unauthorized","message":"Session expired"}"#
            )
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        #expect(model.authExpired)
        #expect(model.usedOnlineService)
        guard case let .failed(message) = model.phase else {
            Issue.record("Expected failed phase after unauthorized load")
            return
        }
        #expect(!message.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.streamRequests.isEmpty)
        #expect(player.installed.isEmpty)

        let notification = MacPlayerNotificationBox()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in notification.increment() }
        defer { NotificationCenter.default.removeObserver(token) }
        let completion = model.finishSession()
        await completion?.value
        #expect(notification.value == 1)
        #expect(model.finishSession() == nil)
        #expect(notification.value == 1)
    }

    @Test("progress save unauthorized marks the session expired")
    func progressSaveUnauthorized() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "resume")
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        service.saveError = MarinerError.unauthorized
        await model.engine.handle(.timeMoved(40))
        #expect(model.authExpired)
    }

    @Test("mute silences and restores volume and manual volume changes unmute")
    func muteToggleAndRestore() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 55
            )
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 55)
        #expect(model.effectiveVolumePercent == 55)
        #expect(player.volumeCalls.last == 0.55)

        model.toggleMute()
        #expect(model.isMuted)
        #expect(model.volumePercent == 55)
        #expect(model.effectiveVolumePercent == 0)
        #expect(player.volumeCalls.last == 0)
        model.toggleMute()
        #expect(!model.isMuted)
        #expect(model.effectiveVolumePercent == 55)
        #expect(player.volumeCalls.last == 0.55)

        model.toggleMute()
        model.adjustVolume(by: 5)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 60)
        #expect(player.volumeCalls.last == 0.6)

        model.toggleMute()
        model.setVolumePercent(25)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 25)
        #expect(player.volumeCalls.last == 0.25)

        model.toggleMute()
        #expect(model.isMuted)
        await model.load(itemId: "m2", client: client)
        #expect(model.item?.id == "m2")
        #expect(!model.isMuted)
        #expect(model.volumePercent == 55)
        #expect(player.volumeCalls.last == 0.55)
    }

    @Test("skip marker shortcut only acts inside the active intro window")
    func activeSkipMarkerWindow() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "resume")
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        try await macPlayerWait("markers loaded for skip shortcut") {
            model.markers != nil
        }
        await model.engine.handle(.timeMoved(5))
        #expect(model.activeSkipMarker == nil)
        await model.engine.handle(.timeMoved(15))
        let marker = try #require(model.activeSkipMarker)
        #expect(marker.kind == "intro")
        #expect(marker.endSeconds == 30)
        await model.skipMarker(marker)
        #expect(model.position == 30)
        #expect(player.seekCalls.last == 30)
        await model.engine.handle(.timeMoved(40))
        #expect(model.activeSkipMarker == nil)
    }

    @Test("end of playback offers next up, writes autoplay and advances to the next item")
    func nextUpOfferAndAdvance() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 70,
                onFinish: "stay",
                autoplayNext: true,
                nextUpWait: 5
            ),
            nextUpJSON: macPlayerItemJSON(id: "e2", duration: 600)
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        try await macPlayerWait("next up lookup") {
            log.count(path: "/api/v1/items/m1/next-up") == 1
                && model.markers != nil
                && model.subtitleDiscoveryState == .loaded
        }
        try await Task.sleep(for: .milliseconds(60))
        await model.engine.handle(.reachedEnd)
        try await macPlayerWait("next up offer") {
            model.nextOffer != nil
        }
        let offer = try #require(model.nextOffer)
        #expect(offer.item.id == "e2")
        #expect(offer.item.displayTitle == "Episode 2")
        #expect(offer.autoplay)
        #expect((offer.remaining ?? 0) <= 5)
        #expect((offer.remaining ?? 0) > 0)
        #expect(!model.finishShouldDismiss)

        model.setAutoplay(false, for: offer)
        try await macPlayerWait("autoplay preference saved") {
            !offer.autoplay && !offer.isSaving && !model.settings.autoplayNext
        }
        #expect(offer.remaining == nil)
        let put = try #require(log.requests.first { request in
            request.httpMethod == "PUT"
                && request.url?.path == "/api/v1/me/preferences/playback.autoplay_next"
        })
        let body = try #require(
            JSONSerialization.jsonObject(with: macPlayerRequestBody(put)) as? [String: Any]
        )
        #expect(body["value"] as? Bool == false)

        await model.playNext(offer)
        #expect(model.nextOffer == nil)
        #expect(model.item?.id == "e2")
        #expect(model.plan?.mode == .direct)
        #expect(log.count(path: "/api/v1/items/e2") == 1)
        #expect(service.savedStates.contains { state in
            state.itemId == "m1" && abs(state.position - 600) < 0.001
        })
    }

    @Test("a late load after finish is ignored and never resurrects the torn-down engine")
    func lateLoadAfterFinishIsIgnored() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "resume")
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.installed.count == 1)
        let completion = model.finishSession()
        await completion?.value
        #expect(model.engine.isTornDown)
        let itemRequests = log.count(path: "/api/v1/items/m1")

        await model.load(itemId: "m1", client: client)
        await model.loadOffline(
            item: MediaItem(id: "m1", libraryId: "downloads", title: "Local", favorited: false),
            localURL: URL(fileURLWithPath: "/dev/null")
        )
        #expect(log.count(path: "/api/v1/items/m1") == itemRequests)
        #expect(player.installed.count == 1)
        #expect(model.engine.isTornDown)
    }

    @Test("trickplay manifest loads through extras and offline playback never requests it")
    func trickplayExtrasAndOfflineIsolation() async throws {
        let spriteData = try macPlayerPNGData(width: 64, height: 18)
        let manifestJSON = #"{"sprite_url":"/api/v1/items/m1/trickplay/sprite.jpg","thumb_width":32,"thumb_height":18,"tile_columns":2,"tile_rows":1,"interval_seconds":10,"frame_count":2,"frames":[{"t":0,"x":0,"y":0},{"t":10,"x":32,"y":0}]}"#
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "resume"),
            trickplayJSON: manifestJSON,
            spriteData: spriteData
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        try await macPlayerWait("trickplay manifest loaded") {
            model.trickplay != nil
        }
        let manifest = try #require(model.trickplay)
        #expect(manifest.thumbWidth == 32)
        #expect(manifest.frame(at: 12)?.x == 32)
        #expect(log.count(path: "/api/v1/items/m1/trickplay") == 1)
        let spriteRequestsBeforePreview = log.requests.filter {
            $0.url?.path.hasSuffix("/sprite.jpg") == true
        }
        #expect(spriteRequestsBeforePreview.isEmpty)

        let key = MacTrickplaySpriteKey(namespace: client.cacheNamespace, path: manifest.spriteUrl)
        let loader = MacTrickplaySpriteLoader()
        let sprite = try #require(try await loader.image(for: key) {
            try await client.trickplaySpriteData(path: manifest.spriteUrl)
        })
        #expect(sprite.width == 64)
        #expect(sprite.height == 18)
        #expect(log.count(path: manifest.spriteUrl) == 1)
        let cropped = try #require(
            MacTrickplayPreviewCrop.croppedImage(from: sprite, manifest: manifest, seconds: 12)
        )
        #expect(cropped.width == 32)
        #expect(cropped.height == 18)
        await model.finishSession()?.value

        let offlineLog = MacPlayerRequestLog()
        let offlineStub = MacPlayerStubSession { request in
            offlineLog.append(request)
            return .init(status: 500, json: #"{"code":"unexpected","message":"no online calls"}"#)
        }
        defer { await offlineStub.invalidate() }
        let offlineClient = MarinerClient(
            baseURL: macPlayerBaseURL,
            token: "viewer-token",
            session: offlineStub.session
        )
        let offlinePlayer = MacPlayerFakePlayer()
        offlinePlayer.assetDuration = 600
        offlinePlayer.itemDurationSeconds = 600
        let offlineModel = MacPlayerModel(
            player: offlinePlayer,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { offlineModel.tearDown() }
        await offlineModel.loadOffline(
            item: MediaItem(id: "m-offline", libraryId: "downloads", title: "Local", favorited: false),
            localURL: URL(fileURLWithPath: "/dev/null")
        )
        await offlineModel.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(offlineModel.isOfflinePlayback)
        #expect(offlineModel.trickplay == nil)
        #expect(!offlineModel.usedOnlineService)
        #expect(offlineLog.requests.isEmpty)
        await offlineModel.finishSession()?.value
        #expect(offlineLog.requests.isEmpty)
        await offlineModel.selectSubtitle(nil, client: offlineClient, state: offlineModel.subtitleState)
        #expect(offlineLog.requests.isEmpty)
    }

    @Test("trickplay unauthorized expires the session")
    func trickplayUnauthorized() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "resume"),
            trickplayFailureStatus: 401
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        try await macPlayerWait("trickplay unauthorized expiry") {
            model.authExpired
        }
        #expect(model.authExpired)
        #expect(model.trickplay == nil)
        #expect(log.count(path: "/api/v1/items/m1/trickplay") == 1)
    }

    @Test("subtitle selection is fenced by item generation and offline selection makes no request")
    func subtitleSelectionAndStaleFence() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(resumeBehaviour: "resume")
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        try await macPlayerWait("subtitle cues") {
            model.markers != nil
                && model.subtitleDiscoveryState == .loaded
                && model.subtitleCueLoadState == .loaded
                && log.count(path: "/api/v1/items/m1/next-up") == 1
        }
        #expect(model.selectedSubtitleId == "sub1")
        let state = model.subtitleState
        let stale = MacPlayerModel.SubtitleState(itemID: "m1", generation: state.generation + 1)
        await model.selectSubtitle(nil, client: client, state: stale)
        #expect(model.selectedSubtitleId == "sub1")

        await model.selectSubtitle(nil, client: client, state: state)
        #expect(model.selectedSubtitleId == nil)
        await model.selectSubtitle("sub1", client: client, state: model.subtitleState)
        #expect(model.selectedSubtitleId == "sub1")
        await model.engine.handle(.timeMoved(5))
        #expect(model.activeSubtitleText == "Hello")

        #expect(model.adjustSubtitleSyncOffset(by: SubtitleTiming.step) == SubtitleTiming.step)
        var style = model.subtitleStyle
        style.color = .yellow
        model.setSubtitleStyle(style)
        #expect(model.subtitleStyle.color == .yellow)
        model.resetSubtitleSyncOffset()
        #expect(model.subtitleSyncOffset == 0)

        let requestCount = log.requests.count
        let offlineService = MacPlayerFakeService()
        let offlinePlayer = MacPlayerFakePlayer()
        let offlineModel = MacPlayerModel(
            player: offlinePlayer,
            serviceOverride: offlineService,
            systemIntegration: nil
        )
        defer { offlineModel.tearDown() }
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempFile) }
        await offlineModel.loadOffline(
            item: MediaItem(id: "offline", libraryId: "downloads", title: "Offline", favorited: false),
            localURL: tempFile
        )
        let offlineState = offlineModel.subtitleState
        await offlineModel.selectSubtitle("remote", client: client, state: offlineState)
        await offlineModel.retrySubtitles(client: client, state: offlineState)
        await offlineModel.retrySubtitleBurn(client: client, state: offlineState)
        await offlineModel.revertSubtitleBurn(client: client, state: offlineState)
        #expect(log.requests.count == requestCount)
        #expect(offlineModel.client == nil)
        #expect(!offlineModel.authExpired)
        #expect(offlineService.startCalls.isEmpty)
        #expect(offlineService.streamRequests.isEmpty)
        #expect(offlineService.savedStates.isEmpty)
        #expect(offlinePlayer.installed.count == 1)
    }

    @Test("sustained online playback throttles progress and releases resources on close")
    func sustainedPlaybackProgressAndCleanup() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 55
            )
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        let clock = ContinuousClock()
        let started = clock.now
        for second in 1...600 {
            await model.engine.handle(.timeMoved(Double(second)))
        }
        let elapsed = started.duration(to: clock.now)
        #expect(model.position == 600)
        #expect(model.phase == .ready)
        #expect(!model.authExpired)
        #expect(!model.isBuffering)
        #expect(service.savedStates.count > 0)
        #expect(service.savedStates.count <= 121)
        #expect(service.savedStates.allSatisfy { $0.itemId == "m1" && $0.duration == 600 })
        let beforeClose = service.savedStates.count
        let completion = model.finishSession()
        await completion?.value
        #expect(model.engine.isTornDown)
        #expect(model.client == nil)
        #expect(!model.engine.hasPlayerItem)
        #expect(!player.hasItem)
        #expect(service.savedStates.count <= beforeClose + 1)
        #expect(service.savedStates.last?.position == 600)
        #expect(elapsed > .zero)
    }

    @Test("closing during a stale load ignores its late responses and posts home change once")
    func closeDuringLoadIgnoresLateResponse() async throws {
        let log = MacPlayerRequestLog()
        let gate = MacPlayerRequestGate()
        let fixture = MacPlayerOnlineFixture(savedStateJSON: nil)
        let baseHandler = macPlayerOnlineHandler(log: log, fixture: fixture)
        let stub = MacPlayerStubSession { request in
            if request.httpMethod == "GET", request.url?.path == "/api/v1/items/m1" {
                gate.markStarted()
                gate.waitForRelease()
            }
            return try baseHandler(request)
        }
        defer { gate.releaseBlocked() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }
        let notification = MacPlayerNotificationBox()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in notification.increment() }
        defer { NotificationCenter.default.removeObserver(token) }

        let loadTask = Task { await model.load(itemId: "m1", client: client) }
        try await macPlayerWait("item request stalled") { gate.hasStarted }
        let completion = model.finishSession()
        gate.releaseBlocked()
        await loadTask.value
        await completion?.value
        #expect(model.engine.isTornDown)
        #expect(model.phase != .ready)
        #expect(model.item == nil)
        #expect(player.installed.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(notification.value == 1)
        #expect(model.finishSession() == nil)
        #expect(notification.value == 1)
        await stub.invalidate()
    }
}

@Suite("Mac next-up suspension lifecycle", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacNextUpSuspensionTests {
    private let directStreamURL = URL(string: "http://mariner.player.test:7797/api/v1/items/m1/stream")!

    @Test("minimized playback holds Next Up, blocks direct advance and resumes once on expand")
    func minimizedHoldsCountdownAndRestoresOnce() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 70,
                onFinish: "stay",
                autoplayNext: true,
                nextUpWait: 1
            ),
            nextUpJSON: macPlayerItemJSON(id: "e2", duration: 600)
        )
        let stub = MacPlayerStubSession(handler: macPlayerOnlineHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        try await macPlayerWait("next up lookup settled") {
            log.count(path: "/api/v1/items/m1/next-up") == 1 && !model.awaitingNextUp
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        model.setNextUpSuspended(true)
        #expect(model.isNextUpSuspended)
        await model.engine.handle(.reachedEnd)
        try await macPlayerWait("next up offer created while minimized") {
            model.nextOffer != nil
        }
        let offer = try #require(model.nextOffer)
        #expect(offer.item.id == "e2")
        #expect(offer.autoplay)
        #expect(offer.remaining == 1)
        #expect(model.item?.id == "m1")
        #expect(log.count(path: "/api/v1/items/e2") == 0)

        try await Task.sleep(for: .milliseconds(1_250))
        #expect(model.item?.id == "m1")
        #expect(model.nextOffer === offer)
        #expect(offer.remaining == 1)
        #expect(log.count(path: "/api/v1/items/e2") == 0)
        await model.playNext(offer)
        #expect(model.item?.id == "m1")
        #expect(log.count(path: "/api/v1/items/e2") == 0)

        model.setNextUpSuspended(false)
        model.setNextUpSuspended(false)
        #expect(!model.isNextUpSuspended)
        #expect(model.item?.id == "m1")
        #expect(model.nextOffer === offer)
        #expect(log.count(path: "/api/v1/items/e2") == 0)
        try await macPlayerWait("next episode advances after expand") {
            model.item?.id == "e2"
        }
        #expect(model.nextOffer == nil)
        #expect(log.count(path: "/api/v1/items/e2") == 1)
        try await macPlayerWait("next episode ready") {
            model.engine.sourceKind == .direct
        }
        #expect(log.count(path: "/api/v1/items/e2") == 1)
    }

    @Test("autoplay preference change while minimized does not start a hidden countdown")
    func autoplayChangeWhileSuspendedDoesNotStartCountdown() async throws {
        let log = MacPlayerRequestLog()
        let fixture = MacPlayerOnlineFixture(
            savedStateJSON: nil,
            preferencesJSON: macPlayerPreferencesJSON(
                resumeBehaviour: "resume",
                defaultVolume: 70,
                onFinish: "stay",
                autoplayNext: false,
                nextUpWait: 1
            ),
            nextUpJSON: macPlayerItemJSON(id: "e2", duration: 600)
        )
        let putGate = MacPlayerRequestGate()
        let baseHandler = macPlayerOnlineHandler(log: log, fixture: fixture)
        let stub = MacPlayerStubSession { request in
            if request.httpMethod == "PUT",
               request.url?.path == "/api/v1/me/preferences/playback.autoplay_next"
            {
                putGate.markStarted()
                putGate.waitForRelease()
            }
            return try baseHandler(request)
        }
        defer { await stub.invalidate() }
        defer { putGate.releaseBlocked() }
        let client = MarinerClient(baseURL: macPlayerBaseURL, token: "viewer-token", session: stub.session)
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = directStreamURL
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        await model.load(itemId: "m1", client: client)
        try await macPlayerWait("next up lookup settled") {
            log.count(path: "/api/v1/items/m1/next-up") == 1 && !model.awaitingNextUp
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        model.setNextUpSuspended(true)
        await model.engine.handle(.reachedEnd)
        try await macPlayerWait("next up offer created while minimized") {
            model.nextOffer != nil
        }
        let offer = try #require(model.nextOffer)
        #expect(!offer.autoplay)
        #expect(offer.remaining == nil)

        model.setAutoplay(true, for: offer)
        try await macPlayerWait("autoplay write gated") { putGate.hasStarted }
        #expect(offer.isSaving)
        putGate.releaseBlocked()
        try await macPlayerWait("autoplay preference confirmed") {
            offer.autoplay && !offer.isSaving && model.settings.autoplayNext
        }
        #expect(offer.remaining == 1)
        #expect(model.item?.id == "m1")
        #expect(log.count(path: "/api/v1/items/e2") == 0)

        try await Task.sleep(for: .milliseconds(1_250))
        #expect(model.item?.id == "m1")
        #expect(model.nextOffer === offer)
        #expect(offer.remaining == 1)
        #expect(log.count(path: "/api/v1/items/e2") == 0)

        model.setNextUpSuspended(false)
        #expect(model.item?.id == "m1")
        #expect(model.nextOffer === offer)
        #expect(log.count(path: "/api/v1/items/e2") == 0)
        try await macPlayerWait("next episode advances after expand") {
            model.item?.id == "e2"
        }
        #expect(model.nextOffer == nil)
        #expect(log.count(path: "/api/v1/items/e2") == 1)
    }
}

// MARK: - Shared test support

// MARK: - Isolated URLProtocol stub

final class MacPlayerStubURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String = "{}"
        ) {
            self.status = status
            self.headers = headers
            body = Data(json.utf8)
        }

        init(status: Int = 200, headers: [String: String] = ["Content-Type": "text/vtt"], text: String) {
            self.status = status
            self.headers = headers
            body = Data(text.utf8)
        }

        init(status: Int = 200, headers: [String: String] = ["Content-Type": "application/octet-stream"], data: Data) {
            self.status = status
            self.headers = headers
            body = data
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub
    static let header = "X-Mariner-Mac-Player-Test-Stub"

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func register(_ handler: @escaping Handler, for token: String) {
            lock.withLock { handlers[token] = handler }
        }

        func handler(for token: String?) -> Handler? {
            guard let token else { return nil }
            return lock.withLock { handlers[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { handlers[token] = nil }
        }
    }

    private static let registry = Registry()

    static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.registry.handler(
            for: request.value(forHTTPHeaderField: Self.header)
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            var request = request
            request.setValue(nil, forHTTPHeaderField: Self.header)
            let stub = try handler(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: stub.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class MacPlayerStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacPlayerStubURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacPlayerStubURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacPlayerStubURLProtocol.header: token]
        session = URLSession(configuration: configuration)
        MacPlayerStubURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacPlayerStubURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacPlayerStubURLProtocol.unregister(token)
    }
}

final class MacPlayerRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }

    func count(path: String, method: String? = nil) -> Int {
        lock.withLock {
            storage.filter { request in
                guard request.url?.path == path else { return false }
                if let method {
                    return request.httpMethod == method
                }
                return true
            }.count
        }
    }

    func count(pathSuffix: String, method: String? = nil) -> Int {
        lock.withLock {
            storage.filter { request in
                guard let path = request.url?.path, path.hasSuffix(pathSuffix) else { return false }
                if let method {
                    return request.httpMethod == method
                }
                return true
            }.count
        }
    }
}

// MARK: - Playback engine doubles

@MainActor
final class MacPlayerFakePlayer: PlaybackPlayer {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var currentTimeSeconds: Double = 0
    var itemDurationSeconds: Double = 0
    var hasItem = false
    var isExternalPlaybackAllowed = false
    var supportsPlaybackRate = true
    var supportsPlaybackQualityPreference = true
    var supportsAudioTrackSelection = true
    var assetDuration: Double?
    var installed: [(url: URL, headers: [String: String])] = []
    var playCalls = 0
    var pauseCalls = 0
    var clearCalls = 0
    var seekCalls: [Double] = []
    var seekNowCalls: [Double] = []
    var volumeCalls: [Float] = []
    var preferredRate: Double = 1
    var setRateCalls: [Double] = []
    var playedRates: [Double] = []
    var qualityPreferences: [PlaybackQualityCap?] = []
    var audioOptionsResult: PlaybackAudioSelection?
    var audioSelectRequests: [String] = []
    var assetDurationRequests: [URL] = []

    func install(url: URL, headers: [String: String]) {
        hasItem = true
        installed.append((url, headers))
    }

    func clearItem() {
        hasItem = false
        clearCalls += 1
    }

    func play() {
        playCalls += 1
        playedRates.append(preferredRate)
    }

    func pause() {
        pauseCalls += 1
    }

    func seek(toSeconds seconds: Double) async {
        seekCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func seekNow(toSeconds seconds: Double) {
        seekNowCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func setVolume(_ volume: Float) {
        volumeCalls.append(volume)
    }

    func setPlaybackRate(_ rate: Double) {
        preferredRate = rate
        setRateCalls.append(rate)
    }

    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?) {
        qualityPreferences.append(cap)
    }

    func loadAudioOptions() async -> PlaybackAudioSelection? {
        audioOptionsResult
    }

    func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome {
        audioSelectRequests.append(id)
        guard let snapshot = audioOptionsResult,
              snapshot.options.contains(where: { $0.id == id })
        else { return .unavailable }
        let applied = PlaybackAudioSelection(options: snapshot.options, selectedOptionID: id)
        audioOptionsResult = applied
        return .applied(applied)
    }

    func assetDurationSeconds(for url: URL) async -> Double? {
        assetDurationRequests.append(url)
        return assetDuration
    }
}

final class MacPlayerSavedStateCursor: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double?

    init(_ value: Double? = nil) {
        self.value = value
    }

    func set(_ position: Double) {
        lock.withLock { value = position }
    }

    func position() -> Double? {
        lock.withLock { value }
    }
}

final class MacPlayerRefreshRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var scopes: [String?] = []

    func record(_ notification: Notification) {
        lock.withLock { scopes.append(notification.object as? String) }
    }

    var count: Int {
        lock.withLock { scopes.count }
    }

    var objects: [String?] {
        lock.withLock { scopes }
    }
}

@MainActor
final class MacPlayerSuspension {
    private var released = false
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var enteredWaiter: CheckedContinuation<Void, Never>?

    func suspend() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        if released { return }
        await withCheckedContinuation { continuation in
            if released {
                continuation.resume()
            } else {
                waiter = continuation
            }
        }
    }

    func waitUntilSuspended() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            if entered {
                continuation.resume()
            } else {
                enteredWaiter = continuation
            }
        }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

@MainActor
final class MacPlayerFakeService: PlaybackService {
    var streamURLResult: URL?
    var headers: [String: String] = [:]
    var startResults: [Result<HlsSession, Error>] = []
    var startCalls: [(itemId: String, startSeconds: Double, clientSessionId: String, subtitleTrackId: String?)] = []
    var waitPaths: [String] = []
    var waitError: Error?
    var resolvedBaseURL: URL? = URL(string: "http://mariner.player.test")
    var endCalls: [(sessionId: String, clientSessionId: String)] = []
    var endSuspension: MacPlayerSuspension?
    var onEndHlsSession: (@MainActor (String, String) -> Void)?
    var endError: Error?
    var savedStates: [(itemId: String, position: Double, duration: Double)] = []
    var saveSuspension: MacPlayerSuspension?
    var onSave: (@MainActor (String, Double) -> Void)?
    var saveError: Error?
    var streamRequests: [String] = []

    func streamURL(itemId: String) -> URL? {
        streamRequests.append(itemId)
        return streamURLResult
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: nil
        )
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        startCalls.append((itemId, startSeconds, clientSessionId, subtitleTrackId))
        guard !startResults.isEmpty else { throw MarinerError.invalidResponse }
        return try startResults.removeFirst().get()
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
        if let waitError { throw waitError }
    }

    func resolvedURL(forPath path: String) -> URL? {
        guard let resolvedBaseURL else { return nil }
        return URL(string: path, relativeTo: resolvedBaseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] {
        headers
    }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        endCalls.append((sessionId, clientSessionId))
        await endSuspension?.suspend()
        onEndHlsSession?(sessionId, clientSessionId)
        if let endError { throw endError }
    }

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {
        savedStates.append((itemId, position, duration))
        await saveSuspension?.suspend()
        if let saveError { throw saveError }
        onSave?(itemId, position)
    }
}

// MARK: - Async wait helper

struct MacPlayerTimeout: Error, CustomStringConvertible {
    let description: String
}

@MainActor
func macPlayerWait(
    _ description: String,
    timeout: Duration = .seconds(3),
    _ condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    throw MacPlayerTimeout(description: "Timed out waiting for \(description)")
}

// MARK: - Synthetic media fixtures

func macPlayerPNGData(
    width: Int,
    height: Int,
    draw: (CGContext) -> Void = { _ in }
) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw MacPlayerTimeout(description: "PNG bitmap context")
    }
    draw(context)
    guard let image = context.makeImage() else {
        throw MacPlayerTimeout(description: "PNG image")
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ) else {
        throw MacPlayerTimeout(description: "PNG destination")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw MacPlayerTimeout(description: "PNG finalize")
    }
    return data as Data
}

// MARK: - Offline copy fixtures

func macPlayerDigest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8))
        .map { String(format: "%02x", $0) }
        .joined()
}

func macPlayerSeedDownload(
    root: URL,
    downloadID: String,
    mediaItemID: String,
    title: String,
    container: String = "mp4",
    data: Data
) throws {
    let folder = root.appendingPathComponent(mediaItemID, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(downloadID)","user_id":"u1","media_item_id":"\(mediaItemID)","title":"\(title)","status":"ready",
     "tier_name":"720p","container":"\(container)","video_codec":"h264","audio_codec":"aac",
     "estimated_bytes":\(data.count),"file_size":\(data.count),"created_at":1700000000}
    """.utf8))
    let diskName = "copy_\(macPlayerDigest(downloadID))"
    try data.write(to: folder.appendingPathComponent("\(diskName).\(item.fileExtension)"))
    struct DiskRecord: Codable {
        let item: DownloadItem
        let bytes: Int
    }
    try JSONEncoder().encode(DiskRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
}

func macPlayerResumeFileURL(root: URL, mediaItemID: String, downloadID: String) -> URL {
    root
        .appendingPathComponent(mediaItemID, isDirectory: true)
        .appendingPathComponent("resume_\(macPlayerDigest(downloadID)).json")
}

func macPlayerRequestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}
