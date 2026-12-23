import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback engine")
@MainActor
struct PlaybackEngineTests {
    private func makeEngine(
        recordsProgress: Bool = true
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: recordsProgress,
            clientSessionId: "client-1"
        )
        return (engine, player, service)
    }

    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    @Test("direct source installs stream headers and becomes ready")
    func directLoadReady() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.headers = ["Authorization": "Bearer token"]

        await engine.prepareForLoad(itemId: "m1")
        #expect(engine.phase == .loading)
        #expect(engine.isBuffering)

        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: 0.7
        )
        #expect(engine.sourceKind == .direct)
        #expect(engine.windowStart == 0)
        #expect(engine.duration == 100)
        #expect(player.installed.count == 1)
        #expect(player.installed.first?.url == directURL)
        #expect(player.installed.first?.headers == ["Authorization": "Bearer token"])
        #expect(player.volumeCalls == [0.7])

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(!engine.isBuffering)
        #expect(player.playCalls == 1)
        #expect(player.seekCalls.isEmpty)
    }

    @Test("direct resume seeks before playing")
    func directResumeSeek() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL

        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 120,
            knownDuration: 600,
            volume: 0.5
        )
        #expect(engine.position == 120)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls == [120])
        #expect(player.playCalls == 1)
        #expect(engine.phase == .ready)
    }

    @Test("missing direct stream URL fails without installing an item")
    func missingDirectURL() async {
        let (engine, player, _) = makeEngine()
        await engine.prepareForLoad(itemId: "m1")
        await #expect(throws: MarinerError.invalidServerAddress) {
            try await engine.startDirect(
                itemId: "m1",
                resume: 0,
                knownDuration: 100,
                volume: nil
            )
        }
        #expect(player.installed.isEmpty)
    }

    @Test("item failures and playback failures become terminal failed phases")
    func failures() async throws {
        let (engine, _, service) = makeEngine()
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )

        await engine.handle(.itemStatus(.failed, message: "decode failed"))
        #expect(engine.phase == .failed("decode failed"))
        #expect(!engine.isBuffering)
        #expect(!engine.isPlaying)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .failed("decode failed"))

        let (otherEngine, _, otherService) = makeEngine()
        otherService.streamURLResult = directURL
        await otherEngine.prepareForLoad(itemId: "m1")
        try await otherEngine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await otherEngine.handle(.playbackFailed(message: nil))
        #expect(otherEngine.phase == .failed(strings.player.playbackFailed))
        #expect(!otherEngine.isBuffering)
        #expect(!otherEngine.isPlaying)
    }

    @Test("time control and time updates drive playback state")
    func timeControlAndTimeMoved() async throws {
        let (engine, _, service) = makeEngine()
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )

        await engine.handle(.timeMoved(12))
        #expect(engine.phase == .ready)
        #expect(!engine.isBuffering)
        #expect(engine.position == 12)

        await engine.handle(.timeControl(.waitingToPlay))
        #expect(engine.isPlaying)
        #expect(engine.isBuffering)

        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)
        #expect(!engine.isBuffering)
        #expect(engine.phase == .ready)

        await engine.handle(.timeControl(.paused))
        #expect(!engine.isPlaying)
        #expect(!engine.isBuffering)
    }

    @Test("toggle pauses and replays from the end")
    func togglePlayback() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)

        engine.togglePlayback()
        #expect(player.pauseCalls == 1)

        await engine.handle(.timeControl(.paused))
        #expect(!engine.isPlaying)
        await engine.handle(.timeMoved(100))
        engine.togglePlayback()
        #expect(player.seekNowCalls == [0])
        #expect(engine.position == 0)
        #expect(player.playCalls == 2)
    }

    @Test("HLS source starts a session, maps the window and owns cleanup")
    func hlsLoadAndOwnership() async throws {
        let (engine, player, service) = makeEngine()
        let session = HlsSession(
            sessionId: "hls-1",
            masterPlaylistUrl: "/api/v1/hls/hls-1/master.m3u8",
            activeTiers: ["720p"],
            durationSeconds: 600,
            startSeconds: 100
        )
        service.startResults = [.success(session)]

        await engine.prepareForLoad(itemId: "m1")
        try await engine.start(
            plan: fakePlaybackPlan(.hls),
            itemId: "m1",
            resume: 100,
            knownDuration: 500,
            volume: 0.5
        )

        #expect(service.startCalls.count == 1)
        #expect(service.startCalls.first?.itemId == "m1")
        #expect(service.startCalls.first?.startSeconds == 100)
        #expect(service.startCalls.first?.clientSessionId == "client-1")
        #expect(service.waitPaths == ["/api/v1/hls/hls-1/master.m3u8"])
        #expect(engine.sourceKind == .hls)
        #expect(engine.windowStart == 100)
        #expect(engine.duration == 600)
        #expect(engine.currentSessionId == "hls-1")
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-1/master.m3u8"
        )

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(engine.position == 100)
        #expect(player.seekCalls.isEmpty)
        #expect(player.playCalls == 1)

        await engine.cleanup(endSession: true)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-1")
        #expect(service.endCalls.first?.clientSessionId == "client-1")

        await engine.cleanup(endSession: true)
        #expect(service.endCalls.count == 1)
    }

    @Test("HLS tearDown returns cleanup task and ends the owned session")
    func hlsTearDownEndsSession() async throws {
        let (engine, _, service) = makeEngine(recordsProgress: false)
        let session = HlsSession(
            sessionId: "hls-teardown",
            masterPlaylistUrl: "/api/v1/hls/hls-teardown/master.m3u8",
            durationSeconds: 300,
            startSeconds: 0
        )
        service.startResults = [.success(session)]
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(
            itemId: "m1",
            resume: 0,
            knownDuration: 300,
            volume: nil
        )

        let teardown = engine.tearDown()
        #expect(teardown != nil)
        await teardown?.value
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-teardown")
        #expect(engine.isTornDown)
        #expect(engine.tearDown() == nil)
    }

    @Test("HLS session started before a playlist failure stays owned for cleanup")
    func hlsPlaylistFailureOwnership() async throws {
        let (engine, _, service) = makeEngine()
        let session = HlsSession(
            sessionId: "hls-pending",
            masterPlaylistUrl: "/api/v1/hls/hls-pending/master.m3u8",
            durationSeconds: 300,
            startSeconds: 0
        )
        service.startResults = [.success(session)]
        service.waitError = MarinerError.server(status: 503, code: nil, message: "warming")
        await engine.prepareForLoad(itemId: "m1")
        var thrown = false
        do {
            try await engine.startHls(
                itemId: "m1",
                resume: 0,
                knownDuration: 300,
                volume: nil
            )
        } catch {
            thrown = true
        }
        #expect(thrown)

        await engine.cleanup(endSession: true)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-pending")
    }

    @Test("HLS seek maps through the window and restarts below it")
    func hlsSeekMappingAndRestart() async throws {
        let (engine, player, service) = makeEngine()
        let first = HlsSession(
            sessionId: "hls-1",
            masterPlaylistUrl: "/api/v1/hls/hls-1/master.m3u8",
            durationSeconds: 600,
            startSeconds: 60
        )
        let second = HlsSession(
            sessionId: "hls-2",
            masterPlaylistUrl: "/api/v1/hls/hls-2/master.m3u8",
            durationSeconds: 600,
            startSeconds: 30
        )
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(
            itemId: "m1",
            resume: 60,
            knownDuration: 600,
            volume: 0.5
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        await engine.seek(toContentSeconds: 150)
        #expect(player.seekCalls == [90])
        #expect(engine.position == 150)

        await engine.seek(toContentSeconds: 9999)
        #expect(player.seekCalls == [90, 540])
        #expect(engine.position == 600)

        await engine.seek(toContentSeconds: 60)
        #expect(player.seekCalls == [90, 540, 0])
        #expect(service.startCalls.count == 1)

        await engine.seek(toContentSeconds: 59.9)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-1")
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 59.9)
        #expect(service.waitPaths.last == "/api/v1/hls/hls-2/master.m3u8")
        #expect(engine.windowStart == 30)
        #expect(engine.currentSessionId == "hls-2")
        // The returned start is the effective anchor of media time zero.
        #expect(engine.position == 30)
        #expect(engine.phase == .loading)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-2/master.m3u8"
        )
    }

    @Test("offline source plays local file with no headers and no server session")
    func offlineSource() async throws {
        let (engine, player, service) = makeEngine()
        let localURL = URL(fileURLWithPath: "/tmp/offline.m4v")
        player.assetDuration = 321

        await engine.prepareForLoad(itemId: "offline-1")
        await engine.startOffline(url: localURL, volume: 0.4)

        #expect(engine.sourceKind == .offline)
        #expect(engine.duration == 321)
        #expect(engine.windowStart == 0)
        #expect(player.assetDurationRequests == [localURL])
        #expect(player.installed.count == 1)
        #expect(player.installed.first?.url == localURL)
        #expect(player.installed.first?.headers.isEmpty == true)
        #expect(player.volumeCalls == [0.4])
        #expect(service.startCalls.isEmpty)
        #expect(service.waitPaths.isEmpty)
        #expect(service.endCalls.isEmpty)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == 1)

        await engine.seek(toContentSeconds: 400)
        #expect(player.seekCalls == [321])
        #expect(engine.position == 321)
    }

    @Test("offline playback never sends progress or media requests and cannot invalidate the account")
    func offlineNetworkIsolation() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        service.saveError = MarinerError.unauthorized
        let localURL = URL(fileURLWithPath: "/tmp/offline.m4v")
        player.assetDuration = 321

        await engine.prepareForLoad(itemId: "offline-1")
        await engine.startOffline(url: localURL, volume: 0.4)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(12))
        await engine.handle(.timeMoved(40))
        await engine.seek(toContentSeconds: 120)
        await engine.handle(.timeMoved(125))
        await engine.handle(.reachedEnd)

        #expect(service.savedStates.isEmpty)
        #expect(service.streamRequests.isEmpty)
        #expect(service.mediaRequestURLs.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.waitPaths.isEmpty)
        #expect(service.endCalls.isEmpty)
        #expect(!engine.authExpired)

        await engine.prepareForLoad(itemId: "offline-2")
        await engine.startOffline(url: localURL, volume: 0.4)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(30))
        let teardown = engine.tearDown()
        await teardown?.value

        #expect(service.savedStates.isEmpty)
        #expect(!engine.authExpired)
        #expect(player.installed.allSatisfy { $0.url == localURL && $0.headers.isEmpty })
    }

    @Test("leaving local playback never leaks its position and online progress still reports")
    func offlineToOnlineProgress() async throws {
        let (engine, _, service) = makeEngine(recordsProgress: true)
        service.streamURLResult = directURL
        let localURL = URL(fileURLWithPath: "/tmp/offline.m4v")

        await engine.prepareForLoad(itemId: "offline-1")
        await engine.startOffline(url: localURL, volume: nil)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(50))
        #expect(service.savedStates.isEmpty)

        await engine.prepareForLoad(itemId: "online-1")
        #expect(service.savedStates.isEmpty)
        try await engine.startDirect(
            itemId: "online-1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(10))
        await engine.handle(.timeMoved(16))
        await engine.handle(.reachedEnd)
        await engine.tearDown()?.value

        #expect(service.savedStates.map(\.itemId) == ["online-1", "online-1", "online-1"])
        #expect(service.savedStates.map(\.position) == [10, 16, 100])
        #expect(service.streamRequests.contains("online-1"))
        #expect(service.mediaRequestURLs == [directURL])
    }

    @Test("party source attaches to shared HLS without ending it on cleanup")
    func partySourceAndOwnership() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: false)
        let session = fakePartySession(id: "party-s", startSeconds: 60)
        let transport = fakePartyTransport(
            playing: true,
            positionSeconds: 180,
            session: session
        )

        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: session,
            transport: transport,
            duration: 600,
            volume: nil
        )

        #expect(service.waitPaths == ["/api/v1/hls/party-s/master.m3u8"])
        #expect(engine.sourceKind == .party)
        #expect(engine.windowStart == 60)
        #expect(engine.currentSessionId == "party-s")
        #expect(engine.position == 180)
        #expect(engine.duration == 600)
        #expect(player.volumeCalls.isEmpty)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/party-s/master.m3u8"
        )

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.seekCalls == [120])
        #expect(player.playCalls == 1)
        #expect(engine.position == 180)

        await engine.cleanup(endSession: true)
        #expect(service.endCalls.isEmpty)
        if let teardown = engine.tearDown() {
            await teardown.value
        }
        #expect(service.endCalls.isEmpty)
    }

    @Test("party paused attach does not autoplay")
    func partyPausedAttach() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: false)
        let session = fakePartySession(id: "party-paused", startSeconds: 60)
        let transport = fakePartyTransport(
            playing: false,
            positionSeconds: 60,
            session: session
        )
        _ = service

        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: session,
            transport: transport,
            duration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(!engine.isBuffering)
        #expect(player.seekCalls.isEmpty)
        #expect(player.playCalls == 0)
    }

    @Test("progress recording throttles periodic ticks and persists on end")
    func progressRecording() async throws {
        let (engine, _, service) = makeEngine(recordsProgress: true)
        var endedCallbacks = 0
        engine.onPlaybackEnded = { endedCallbacks += 1 }
        service.streamURLResult = directURL

        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        await engine.handle(.timeMoved(10))
        #expect(service.savedStates.count == 1)
        #expect(service.savedStates.first?.itemId == "m1")
        #expect(service.savedStates.first?.position == 10)
        #expect(service.savedStates.first?.duration == 100)

        await engine.handle(.timeMoved(12))
        #expect(service.savedStates.count == 1)

        await engine.handle(.timeMoved(16))
        #expect(service.savedStates.count == 2)
        #expect(service.savedStates.last?.position == 16)

        await engine.handle(.reachedEnd)
        #expect(engine.position == 100)
        #expect(!engine.isPlaying)
        #expect(!engine.isBuffering)
        #expect(endedCallbacks == 1)
        #expect(service.savedStates.count == 3)
        #expect(service.savedStates.last?.position == 100)
    }

    @Test("progress save unauthorized marks auth expiry without failing phase")
    func progressUnauthorized() async throws {
        let (engine, _, service) = makeEngine(recordsProgress: true)
        service.streamURLResult = directURL
        service.saveError = MarinerError.unauthorized

        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(10))

        #expect(engine.authExpired)
        #expect(engine.phase == .ready)
    }

    @Test("unauthorized load failures set auth expiry and failed phase")
    func unauthorizedFailures() async throws {
        let (engine, _, service) = makeEngine()
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        engine.fail(MarinerError.unauthorized)
        #expect(engine.authExpired)
        #expect(engine.phase.failureMessage == MarinerError.unauthorized.localizedDescription)
        #expect(!engine.isBuffering)
        #expect(!engine.isPlaying)

        let (hlsEngine, _, hlsService) = makeEngine()
        hlsService.startResults = [.failure(MarinerError.unauthorized)]
        await hlsEngine.prepareForLoad(itemId: "m2")
        do {
            try await hlsEngine.startHls(
                itemId: "m2",
                resume: 0,
                knownDuration: 100,
                volume: nil
            )
            Issue.record("expected startHls to throw")
        } catch {
            hlsEngine.fail(error)
        }
        #expect(hlsEngine.authExpired)
        #expect(hlsEngine.phase.failureMessage == MarinerError.unauthorized.localizedDescription)

        hlsEngine.markAuthExpired()
        #expect(hlsEngine.authExpired)
    }

    @Test("resume prompt keeps loading state without buffering")
    func resumePromptPresentation() async {
        let (engine, _, _) = makeEngine()
        await engine.prepareForLoad(itemId: "m1")
        engine.presentResumePrompt(position: 120, duration: 600)
        #expect(engine.phase == .loading)
        #expect(!engine.isBuffering)
        #expect(engine.position == 120)
        #expect(engine.duration == 600)
    }

    @Test("offline resume seeks locally, throttles saves and persists final progress without network")
    func offlineResumeAndLocalProgress() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        service.saveError = MarinerError.unauthorized
        let localURL = URL(fileURLWithPath: "/tmp/offline-resume.m4v")
        player.assetDuration = 100
        var saved: [(position: Double, duration: Double)] = []

        await engine.prepareForLoad(itemId: "offline-resume")
        await engine.startOffline(
            url: localURL,
            volume: nil,
            resume: 40,
            knownDuration: 100
        ) { position, duration in
            saved.append((position, duration))
        }
        #expect(engine.sourceKind == .offline)
        #expect(engine.position == 40)
        #expect(engine.duration == 100)
        #expect(player.installed.first?.url == localURL)
        #expect(player.installed.first?.headers.isEmpty == true)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls == [40])
        #expect(player.playCalls == 1)
        #expect(engine.phase == .ready)

        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(45))
        #expect(saved.map(\.position) == [45])
        #expect(saved.first?.duration == 100)
        await engine.handle(.timeMoved(48))
        #expect(saved.count == 1)
        await engine.handle(.timeMoved(50))
        #expect(saved.map(\.position) == [45, 50])

        await engine.seek(toContentSeconds: 70)
        let teardown = engine.tearDown()
        await teardown?.value
        #expect(saved.map(\.position) == [45, 50, 70])
        #expect(service.savedStates.isEmpty)
        #expect(service.streamRequests.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.endCalls.isEmpty)
        #expect(!engine.authExpired)
    }

    @Test("dismissing a resume prompt issues no server or local progress write")
    func resumePromptDismissalNoWrite() async throws {
        let (engine, _, service) = makeEngine(recordsProgress: true)
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        engine.presentResumePrompt(position: 120, duration: 600)
        let teardown = engine.tearDown()
        await teardown?.value
        #expect(service.savedStates.isEmpty)
        #expect(engine.position == 120)

        let (replacement, _, replacementService) = makeEngine(recordsProgress: true)
        await replacement.prepareForLoad(itemId: "m1")
        replacement.presentResumePrompt(position: 120, duration: 600)
        await replacement.prepareForLoad(itemId: "m2")
        #expect(replacementService.savedStates.isEmpty)
        #expect(replacement.position == 0)
    }

    @Test("offline start falls back to the saved known duration and skips seeking at zero")
    func offlineKnownDurationFallback() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        let localURL = URL(fileURLWithPath: "/tmp/offline-known.m4v")
        player.assetDuration = nil
        var saved: [(position: Double, duration: Double)] = []

        await engine.prepareForLoad(itemId: "offline-known")
        await engine.startOffline(
            url: localURL,
            volume: nil,
            resume: 0,
            knownDuration: 200
        ) { position, duration in
            saved.append((position, duration))
        }
        #expect(engine.duration == 200)
        #expect(engine.position == 0)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls.isEmpty)
        await engine.handle(.timeMoved(20))
        #expect(saved.map(\.position) == [20])
        #expect(service.savedStates.isEmpty)
        #expect(!engine.authExpired)
    }
}
