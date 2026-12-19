import Foundation
import Testing
@testable import MarinerKit

@Suite("Direct playback failure fallback")
@MainActor
struct PlaybackDirectFallbackTests {
    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    private func makeEngine() -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-fallback",
            fallsBackToHLSOnDirectFailure: true
        )
        return (engine, player, service)
    }

    private func fallbackSession(
        id: String = "fallback-1",
        startSeconds: Double = 42,
        tiers: [String] = ["1080p", "720p"],
        duration: Double = 600
    ) -> HlsSession {
        HlsSession(
            sessionId: id,
            masterPlaylistUrl: "/api/v1/hls/\(id)/master.m3u8",
            activeTiers: tiers,
            durationSeconds: duration,
            startSeconds: startSeconds
        )
    }

    private func startDirect(
        _ engine: PlaybackEngine,
        itemId: String = "m1",
        resume: Double = 10,
        knownDuration: Double = 600,
        volume: Float? = 0.5
    ) async throws {
        await engine.prepareForLoad(itemId: itemId)
        try await engine.startDirect(
            itemId: itemId,
            resume: resume,
            knownDuration: knownDuration,
            volume: volume
        )
    }

    @Test("failed direct playback falls back once to a fresh anchored HLS session")
    func directFailureFallsBackToFreshHLS() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.success(fallbackSession())]
        player.audioOptionsResult = PlaybackAudioSelection(
            options: [
                PlaybackAudioOption(id: "en", displayName: "English", languageCode: "en"),
                PlaybackAudioOption(id: "fr", displayName: "French", languageCode: "fr"),
            ],
            selectedOptionID: "en"
        )
        try await startDirect(engine)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        #expect(engine.setPlaybackRate(1.5))
        #expect(engine.audioOptions.count == 2)
        #expect(engine.selectedAudioOptionID == "en")
        await engine.handle(.timeMoved(42))

        var presentationChanges = 0
        engine.onPresentationChanged = { presentationChanges += 1 }
        await engine.handle(.playbackFailed(message: "decode"))
        #expect(engine.phase == .loading)
        #expect(engine.source == nil)
        let fallback = try #require(engine.fallbackTask)
        await fallback.value

        #expect(service.startCalls.count == 1)
        #expect(service.startCalls.first?.itemId == "m1")
        #expect(service.startCalls.first?.startSeconds == 42)
        #expect(service.startCalls.first?.subtitleTrackId == nil)
        #expect(service.startCalls.first?.clientSessionId == "client-fallback")
        #expect(engine.didFallBackToHLS)
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "fallback-1")
        #expect(engine.windowStart == 42)
        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p"])
        #expect(engine.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        #expect(player.volumeCalls.last == 0.5)
        #expect(player.installed.last?.url.absoluteString == "http://mariner.test/api/v1/hls/fallback-1/master.m3u8")
        #expect(presentationChanges >= 1)
        #expect(engine.audioOptions.isEmpty)
        #expect(!engine.supportsAudioTrackSelection)
        #expect(engine.selectedAudioOptionID == nil)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(engine.position == 42)
        #expect(player.playCalls == 2)
        #expect(player.playedRates.last == 1.5)
    }

    @Test("fallback preserves a paused viewer's intent")
    func fallbackPreservesPausedIntent() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.success(fallbackSession(startSeconds: 30, duration: 600))]
        try await startDirect(engine, resume: 0, volume: 0.3)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playCalls == 1)
        engine.pause()
        await engine.handle(.timeMoved(30))
        await engine.handle(.playbackFailed(message: "decode"))
        let fallback = try #require(engine.fallbackTask)
        await fallback.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.phase == .ready)
        #expect(engine.position == 30)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == 1)
        #expect(player.volumeCalls.last == 0.3)
    }

    @Test("failed fallback stops without looping and retry mints fresh HLS at the capped position")
    func failedFallbackStopsAndRetryUsesFreshHLS() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.failure(MarinerError.server(status: 503, code: nil, message: "busy"))]
        try await startDirect(engine, resume: 0, knownDuration: 100)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(100))

        await engine.handle(.playbackFailed(message: "decode"))
        let fallback = try #require(engine.fallbackTask)
        await fallback.value

        #expect(engine.phase == .failed(MarinerError.server(status: 503, code: nil, message: "busy").localizedDescription))
        #expect(engine.sourceKind == nil)
        #expect(engine.didFallBackToHLS)
        #expect(service.startCalls.count == 1)
        #expect(service.startCalls.first?.startSeconds == 99)
        await engine.handle(.playbackFailed(message: "late"))

        service.startResults = [.success(fallbackSession(id: "retry-1", startSeconds: 99, duration: 100))]
        try await engine.retryWithFreshHLS()

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 99)
        #expect(service.startCalls.last?.subtitleTrackId == nil)
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "retry-1")
        #expect(engine.didFallBackToHLS)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(engine.position == 99)
        #expect(player.playCalls == 2)
    }

    @Test("an HLS failure after fallback never triggers another direct fallback")
    func hlsFailureAfterFallbackDoesNotLoop() async throws {
        let (engine, _, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.success(fallbackSession())]
        try await startDirect(engine)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(42))
        await engine.handle(.itemStatus(.failed, message: "direct decode failed"))
        let fallback = try #require(engine.fallbackTask)
        await fallback.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.sourceKind == .hls)

        await engine.handle(.playbackFailed(message: "hls fragment failed"))
        #expect(engine.phase == .failed("hls fragment failed"))
        #expect(service.startCalls.count == 1)
    }

    @Test("cancelling for a new item releases the late fallback session registration")
    func cancelledFallbackReleasesLateSession() async throws {
        let (engine, _, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.success(fallbackSession(id: "fallback-cancel"))]
        let gate = PlaybackSuspension()
        service.startSuspensionsByCall[0] = gate
        try await startDirect(engine)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(42))
        await engine.handle(.playbackFailed(message: "decode"))
        let fallback = try #require(engine.fallbackTask)
        await gate.waitUntilSuspended()

        await engine.prepareForLoad(itemId: "m2")
        gate.resume()
        await fallback.value

        #expect(engine.itemId == "m2")
        #expect(engine.phase == .loading)
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        #expect(!engine.didFallBackToHLS)
        #expect(!engine.authExpired)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["fallback-cancel"])
        #expect(service.endCalls.map(\.clientSessionId) == ["client-fallback"])
    }

    @Test("a stale fallback failure cannot fail a replacement direct source")
    func staleFallbackFailureCannotFailReplacement() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.failure(MarinerError.server(status: 503, code: nil, message: "stale"))]
        let gate = PlaybackSuspension()
        service.startSuspensionsByCall[0] = gate
        try await startDirect(engine)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(42))
        await engine.handle(.playbackFailed(message: "decode"))
        let fallback = try #require(engine.fallbackTask)
        await gate.waitUntilSuspended()

        await engine.prepareForLoad(itemId: "m2")
        try await engine.startDirect(itemId: "m2", resume: 2, knownDuration: 50, volume: nil)
        gate.resume()
        await fallback.value

        #expect(engine.itemId == "m2")
        #expect(engine.sourceKind == .direct)
        #expect(engine.phase == .loading)
        #expect(engine.position == 2)
        #expect(!engine.authExpired)
        #expect(engine.phase.failureMessage == nil)
        #expect(player.installed.last?.url == directURL)
        #expect(service.startCalls.count == 1)
    }

    @Test("a fresh HLS retry after an initial HLS failure preserves the requested anchor and volume")
    func freshHLSRetryPreservesInitialFailureContext() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [.failure(MarinerError.server(status: 503, code: nil, message: "busy"))]
        await engine.prepareForLoad(itemId: "m1")
        do {
            try await engine.startHls(itemId: "m1", resume: 120, knownDuration: 600, volume: 0.4)
            Issue.record("expected initial HLS start to throw")
        } catch {
            engine.fail(error)
        }
        #expect(engine.phase.failureMessage != nil)
        #expect(engine.position == 120)
        #expect(engine.duration == 600)
        #expect(engine.currentVolume == 0.4)
        #expect(!engine.didFallBackToHLS)

        service.startResults = [.success(fallbackSession(id: "retry-hls", startSeconds: 120, duration: 600))]
        try await engine.retryWithFreshHLS()

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 120)
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "retry-hls")
        #expect(engine.position == 120)
        #expect(!engine.didFallBackToHLS)
        #expect(player.volumeCalls.last == 0.4)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(engine.position == 120)
    }

    @Test("offline and party failures never fall back to HLS")
    func offlineAndPartyNeverFallBack() async throws {
        let (offlineEngine, offlinePlayer, offlineService) = makeEngine()
        offlinePlayer.assetDuration = 120
        let localURL = URL(fileURLWithPath: "/tmp/offline.m4v")
        await offlineEngine.prepareForLoad(itemId: "offline-1")
        await offlineEngine.startOffline(url: localURL, volume: 0.4)
        await offlineEngine.handle(.itemStatus(.readyToPlay, message: nil))
        await offlineEngine.handle(.playbackFailed(message: "corrupt"))

        #expect(offlineEngine.phase == .failed("corrupt"))
        #expect(offlineEngine.fallbackTask == nil)
        #expect(offlineEngine.sourceKind == .offline)
        #expect(!offlineEngine.didFallBackToHLS)
        #expect(offlineService.startCalls.isEmpty)

        let (partyEngine, _, partyService) = makeEngine()
        let session = fakePartySession(id: "party-fallback", startSeconds: 60)
        await partyEngine.prepareForLoad(itemId: "")
        try await partyEngine.attachParty(
            session: session,
            transport: fakePartyTransport(playing: true, positionSeconds: 180, session: session),
            duration: 600,
            volume: nil
        )
        await partyEngine.handle(.itemStatus(.readyToPlay, message: nil))
        await partyEngine.handle(.itemStatus(.failed, message: "party media failed"))

        #expect(partyEngine.phase == .failed("party media failed"))
        #expect(partyEngine.fallbackTask == nil)
        #expect(partyEngine.sourceKind == .party)
        #expect(!partyEngine.didFallBackToHLS)
        #expect(partyService.startCalls.isEmpty)
    }

    @Test("unauthorized direct failures expire the session without falling back")
    func unauthorizedDirectFailureDoesNotFallBack() async throws {
        let (engine, _, service) = makeEngine()
        service.streamURLResult = directURL
        try await startDirect(engine)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        engine.fail(MarinerError.unauthorized)
        #expect(engine.authExpired)
        #expect(engine.fallbackTask == nil)
        #expect(!engine.didFallBackToHLS)
        #expect(service.startCalls.isEmpty)
    }
}
