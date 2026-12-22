import Foundation
import Testing
@testable import MarinerKit

@MainActor
private final class ReplaySubtitleSource: SubtitleFetching {
    let tracks: [SubtitleTrack]
    let vtt: String

    init(tracks: [SubtitleTrack], vtt: String) {
        self.tracks = tracks
        self.vtt = vtt
    }

    func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        tracks
    }

    func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        vtt
    }
}

@Suite("Solo HLS replay from content zero")
@MainActor
struct PlaybackHLSReplayTests {
    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    private func makeEngine(
        recordsProgress: Bool = false,
        fallsBackToHLSOnDirectFailure: Bool = false,
        clientSessionId: String = "client-replay"
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: recordsProgress,
            clientSessionId: clientSessionId,
            fallsBackToHLSOnDirectFailure: fallsBackToHLSOnDirectFailure
        )
        return (engine, player, service)
    }

    private func hlsSession(
        id: String,
        startSeconds: Double,
        duration: Double = 600,
        tiers: [String] = ["1080p", "720p", "480p"]
    ) -> HlsSession {
        HlsSession(
            sessionId: id,
            masterPlaylistUrl: "/api/v1/hls/\(id)/master.m3u8",
            activeTiers: tiers,
            durationSeconds: duration,
            startSeconds: startSeconds
        )
    }

    private func startHLS(
        _ engine: PlaybackEngine,
        itemId: String = "m1",
        resume: Double,
        volume: Float? = 0.5,
        subtitleTrackId: String? = nil
    ) async throws {
        await engine.prepareForLoad(itemId: itemId)
        try await engine.startHls(
            itemId: itemId,
            resume: resume,
            knownDuration: 600,
            volume: volume,
            subtitleTrackId: subtitleTrackId
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
    }

    private func reachEnd(_ engine: PlaybackEngine) async {
        await engine.handle(.timeMoved(599.5))
        await engine.handle(.reachedEnd)
    }

    @Test("replaying a nonzero HLS window from the end restarts at content zero")
    func resumeReplayStartsAtContentZero() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await engine.handle(.timeMoved(1))
        #expect(engine.position == 61)
        await engine.handle(.reachedEnd)
        #expect(engine.hasReachedEnd)
        #expect(engine.position == 600)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        #expect(engine.phase == .loading)
        #expect(engine.position == 0)
        #expect(engine.sourceKind == nil)
        #expect(engine.isBuffering)
        #expect(!engine.hasReachedEnd)
        await replay.value

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.itemId == "m1")
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(service.startCalls.last?.clientSessionId != "client-replay")
        #expect(service.startCalls.last?.subtitleTrackId == nil)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-resume")
        #expect(service.endCalls.first?.clientSessionId == "client-replay")
        #expect(engine.sourceKind == .hls)
        #expect(engine.windowStart == 0)
        #expect(engine.currentSessionId == "hls-replay")
        #expect(engine.position == 0)
        #expect(engine.duration == 600)
        #expect(engine.phase == .loading)
        #expect(player.installed.count == 2)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-replay/master.m3u8"
        )
        #expect(player.seekNowCalls.isEmpty)
        #expect(player.seekCalls.isEmpty)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == 2)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
        #expect(engine.timebase.contentTime(fromPlayerSeconds: 0.25) == 0.25)
    }

    @Test("replay preserves quality, rate, volume and an active burn request")
    func replayPreservesStreamPreferences() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-burn-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-burn-replay", startSeconds: 0)),
        ]
        try await startHLS(
            engine,
            resume: 60,
            volume: 0.4,
            subtitleTrackId: "pgs"
        )
        #expect(engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(engine.setPlaybackRate(1.5))
        let cap720 = try #require(
            engine.availableQualityCaps.first { $0.tierName == "720p" }
        )
        #expect(engine.setQualityCap(cap720))
        #expect(player.lastQualityPreference == cap720)
        await engine.handle(.timeMoved(1))
        await engine.handle(.reachedEnd)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        #expect(engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(engine.position == 0)
        await replay.value

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(service.startCalls.last?.subtitleTrackId == "pgs")
        #expect(service.startCalls.last?.clientSessionId != service.startCalls.first?.clientSessionId)
        #expect(engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(engine.selectedQualityCap == cap720)
        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(player.lastQualityPreference == cap720)
        #expect(engine.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        #expect(engine.duration == 600)
        #expect(engine.currentVolume == 0.4)
        #expect(player.volumeCalls.last == 0.4)
        #expect(engine.windowStart == 0)
        #expect(engine.currentSessionId == "hls-burn-replay")
        #expect(service.endCalls.map(\.sessionId) == ["hls-burn-resume"])

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playedRates.last == 1.5)
        #expect(engine.position == 0)
        #expect(engine.supportsQualityControls)
        #expect(engine.supportsPlaybackRate)
    }

    @Test("a paused viewer stays paused across replay restart until playing again")
    func replayPreservesPausedIntent() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-pause-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-pause-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        #expect(engine.phase == .loading)
        #expect(engine.position == 0)

        engine.pause()
        #expect(engine.position == 0)
        #expect(engine.phase == .loading)
        endGate.resume()
        await replay.value
        #expect(engine.currentSessionId == "hls-pause-replay")
        #expect(engine.windowStart == 0)
        let playsBeforeReady = player.playCalls
        #expect(playsBeforeReady == 1)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playsBeforeReady)
        #expect(engine.position == 0)

        engine.play()
        #expect(player.playCalls == playsBeforeReady + 1)
        #expect(service.startCalls.count == 2)
    }

    @Test("sidecar subtitles follow the reset content-zero timebase")
    func replayResetsSubtitleTimebase() async throws {
        let (engine, _, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-sub-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-sub-replay", startSeconds: 0)),
        ]
        let sidecar = ReplaySubtitleSource(
            tracks: [
                SubtitleTrack(
                    id: "en",
                    mediaItemId: "m1",
                    format: "vtt",
                    source: "embedded",
                    servable: true,
                    burnable: false,
                    forced: false,
                    isDefault: true,
                    language: "en",
                    title: nil,
                    trackIndex: nil
                ),
            ],
            vtt: """
            WEBVTT

            00:00.000 --> 00:01.000
            From zero

            01:00.000 --> 01:01.000
            Old window
            """
        )
        let subtitles = PlayerSubtitleSession()
        subtitles.reset(itemID: "m1")
        #expect(
            await subtitles.loadTracks(
                itemId: "m1",
                using: sidecar,
                preference: SubtitleSelectionPreference(preferredLanguage: "en")
            ) == .loaded
        )
        #expect(subtitles.selectedSubtitleId == "en")

        try await startHLS(engine, resume: 60)
        await engine.handle(.timeMoved(0.5))
        #expect(engine.position == 60.5)
        subtitles.updatePosition(engine.position)
        #expect(subtitles.activeSubtitleText == "Old window")
        await engine.handle(.reachedEnd)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value
        #expect(engine.windowStart == 0)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
        subtitles.updatePosition(engine.position)
        #expect(subtitles.activeSubtitleText == "From zero")
    }

    @Test("progress after replay writes content zero instead of the stale window anchor")
    func replayReportsProgressFromZero() async throws {
        let (engine, _, service) = makeEngine(recordsProgress: true)
        service.startResults = [
            .success(hlsSession(id: "hls-progress-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-progress-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await engine.handle(.timeMoved(1))
        await engine.handle(.reachedEnd)
        #expect(service.savedStates.map(\.position) == [61, 600])

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))

        #expect(engine.position == 0.25)
        #expect(service.savedStates.map(\.position) == [61, 600, 0.25])
        #expect(service.savedStates.last?.duration == 600)
        #expect(!service.savedStates.contains { abs($0.position - 60.25) < 0.001 })
    }

    @Test("repeated play while release is delayed mints exactly one replacement session")
    func repeatedPlayMintsOneSession() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-repeat-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-repeat-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-repeat-resume"])

        engine.play()
        engine.togglePlayback()
        engine.play()
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(engine.phase == .loading)
        #expect(engine.position == 0)
        #expect(engine.currentSessionId == nil)
        #expect(engine.sourceKind == nil)

        endGate.resume()
        await replay.value
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.count == 1)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(
            service.startCalls.last?.clientSessionId
                != service.startCalls.first?.clientSessionId
        )
        #expect(engine.currentSessionId == "hls-repeat-replay")
        #expect(engine.windowStart == 0)
        #expect(player.installed.count == 2)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == 2)
        engine.play()
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.count == 1)
    }

    @Test("closing during a delayed old release waits for cleanup and skips the replay session")
    func closeDuringDelayedReleaseSkipsReplacement() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-close-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-close-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        engine.play()
        let teardown = try #require(engine.tearDown())
        #expect(engine.isTornDown)
        #expect(service.startCalls.count == 1)

        endGate.resume()
        await replay.value
        await teardown.value

        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-close-resume")
        #expect(service.endCalls.first?.clientSessionId == "client-replay")
        #expect(engine.currentSessionId == nil)
        #expect(engine.sourceKind == nil)
        #expect(!player.hasItem)
        #expect(player.installed.count == 1)
    }

    @Test("cleanup cancels an in-flight replay without minting a replacement session")
    func cleanupCancelsReplay() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-cleanup-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-cleanup-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        let cleanup = Task { await engine.cleanup(endSession: true) }
        for _ in 0..<10 where engine.hlsRestartTask != nil {
            await Task.yield()
        }
        #expect(engine.hlsRestartTask == nil)
        endGate.resume()
        await cleanup.value
        await replay.value

        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-cleanup-resume"])
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        #expect(!player.hasItem)
        #expect(player.installed.count == 1)
        #expect(!engine.isTornDown)
    }

    @Test("replacing during a delayed old release cancels replay and loads the new item")
    func replacementDuringDelayedReleaseSkipsReplay() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-replace-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-replace-replay", startSeconds: 0)),
        ]
        service.streamURLResult = directURL
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        await engine.prepareForLoad(itemId: "m2")
        #expect(engine.itemId == "m2")
        #expect(engine.hlsRestartTask == nil)
        try await engine.startDirect(
            itemId: "m2",
            resume: 2,
            knownDuration: 50,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)

        endGate.resume()
        await replay.value

        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-replace-resume")
        #expect(engine.itemId == "m2")
        #expect(engine.sourceKind == .direct)
        #expect(engine.phase == .ready)
        #expect(engine.position == 2)
        #expect(player.installed.last?.url == directURL)
    }

    @Test("teardown during a replay session start releases both old and stale registrations")
    func teardownDuringReplayStartReleasesStaleSession() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-stale-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-stale-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let startGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = startGate

        engine.togglePlayback()
        await startGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.map(\.sessionId) == ["hls-stale-resume"])
        let teardown = try #require(engine.tearDown())
        #expect(engine.isTornDown)

        startGate.resume()
        await replay.value
        await teardown.value

        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.count == 2)
        #expect(service.endCalls[0].sessionId == "hls-stale-resume")
        #expect(service.endCalls[0].clientSessionId == "client-replay")
        #expect(service.endCalls[1].sessionId == "hls-stale-replay")
        #expect(
            service.endCalls[1].clientSessionId
                == service.startCalls[1].clientSessionId
        )
        #expect(engine.currentSessionId == nil)
        #expect(engine.sourceKind == nil)
        #expect(!player.hasItem)
        #expect(player.installed.count == 1)
        #expect(player.playCalls == 1)
    }

    @Test("replacement during a replay session start releases the stale reader and keeps the new source")
    func replacementDuringReplayStartReleasesStaleSession() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-stale-replace-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-stale-replace-replay", startSeconds: 0)),
        ]
        service.streamURLResult = directURL
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let startGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = startGate

        engine.togglePlayback()
        await startGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        await engine.prepareForLoad(itemId: "m2")
        try await engine.startDirect(
            itemId: "m2",
            resume: 2,
            knownDuration: 50,
            volume: nil
        )
        #expect(engine.itemId == "m2")
        #expect(engine.sourceKind == .direct)

        startGate.resume()
        await replay.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.itemId == "m2")
        #expect(engine.sourceKind == .direct)
        #expect(engine.phase == .ready)
        #expect(engine.position == 2)
        #expect(!engine.authExpired)
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.count == 2)
        #expect(service.endCalls[0].sessionId == "hls-stale-replace-resume")
        #expect(service.endCalls[1].sessionId == "hls-stale-replace-replay")
        #expect(
            service.endCalls[1].clientSessionId
                == service.startCalls[1].clientSessionId
        )
        #expect(player.installed.last?.url == directURL)
    }

    @Test("a failed replay surfaces the terminal phase and fresh retry starts at content zero")
    func failedReplayRetriesFromContentZero() async throws {
        let (engine, player, service) = makeEngine()
        let failure = MarinerError.server(status: 503, code: nil, message: "busy")
        service.startResults = [
            .success(hlsSession(id: "hls-fail-resume", startSeconds: 60)),
            .failure(failure),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value

        #expect(engine.phase == .failed(failure.localizedDescription))
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        #expect(engine.position == 0)
        #expect(engine.duration == 600)
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(service.endCalls.map(\.sessionId) == ["hls-fail-resume"])
        #expect(player.playCalls == 1)
        #expect(player.installed.count == 1)

        service.startResults = [.success(hlsSession(id: "hls-fail-retry", startSeconds: 0))]
        try await engine.retryWithFreshHLS()
        #expect(service.startCalls.count == 3)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(
            Set(service.startCalls.map(\.clientSessionId)).count == 3
        )
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "hls-fail-retry")
        #expect(engine.phase == .loading)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.phase == .ready)
        #expect(engine.position == 0.25)
        #expect(player.playCalls == 2)
    }

    @Test("an unauthorized replay failure expires the session without fallback")
    func unauthorizedReplayFailureExpiresSession() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-auth-resume", startSeconds: 60)),
            .failure(MarinerError.unauthorized),
        ]
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value

        #expect(engine.authExpired)
        #expect(engine.phase.failureMessage == MarinerError.unauthorized.localizedDescription)
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        #expect(engine.position == 0)
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(service.endCalls.map(\.sessionId) == ["hls-auth-resume"])
        #expect(player.installed.count == 1)
    }

    @Test("a stale replay failure cannot fail a replacement source")
    func staleReplayFailureCannotFailReplacement() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-stale-fail-resume", startSeconds: 60)),
            .failure(MarinerError.unauthorized),
        ]
        service.streamURLResult = directURL
        try await startHLS(engine, resume: 60)
        await reachEnd(engine)
        let startGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = startGate

        engine.togglePlayback()
        await startGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        await engine.prepareForLoad(itemId: "m2")
        try await engine.startDirect(
            itemId: "m2",
            resume: 2,
            knownDuration: 50,
            volume: nil
        )
        startGate.resume()
        await replay.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.itemId == "m2")
        #expect(engine.sourceKind == .direct)
        #expect(engine.phase == .ready)
        #expect(engine.position == 2)
        #expect(!engine.authExpired)
        #expect(engine.phase.failureMessage == nil)
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.map(\.sessionId) == ["hls-stale-fail-resume"])
        #expect(player.installed.last?.url == directURL)
    }

    @Test("stale player events from the old HLS session cannot affect the replay")
    func staleOldEventsAreIgnored() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-events-resume", startSeconds: 60)),
            .success(hlsSession(id: "hls-events-replay", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: 60)
        let oldHandler = try #require(player.eventHandler)
        await reachEnd(engine)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)

        oldHandler(.itemStatus(.readyToPlay, message: nil))
        oldHandler(.timeMoved(590))
        oldHandler(.reachedEnd)
        oldHandler(.playbackFailed(message: "old session"))
        oldHandler(.itemStatus(.failed, message: "old session"))
        for _ in 0..<8 {
            await Task.yield()
        }

        #expect(engine.phase == .ready)
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "hls-events-replay")
        #expect(engine.position == 0.25)
        #expect(!engine.hasReachedEnd)
        #expect(engine.phase.failureMessage == nil)
    }

    @Test("fallback-origin HLS replay also restarts at content zero")
    func fallbackOriginReplayStartsAtContentZero() async throws {
        let (engine, player, service) = makeEngine(fallsBackToHLSOnDirectFailure: true)
        service.streamURLResult = directURL
        service.startResults = [
            .success(hlsSession(id: "hls-fallback-origin", startSeconds: 42)),
            .success(hlsSession(id: "hls-fallback-replay", startSeconds: 0)),
        ]
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 42,
            knownDuration: 600,
            volume: 0.4
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(42))
        #expect(engine.setPlaybackRate(1.5))

        await engine.handle(.playbackFailed(message: "decode failed"))
        let fallback = try #require(engine.fallbackTask)
        await fallback.value
        #expect(engine.sourceKind == .hls)
        #expect(engine.windowStart == 42)
        #expect(engine.didFallBackToHLS)
        #expect(service.startCalls.map(\.startSeconds) == [42])
        let cap720 = try #require(
            engine.availableQualityCaps.first { $0.tierName == "720p" }
        )
        #expect(engine.setQualityCap(cap720))
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(1))
        #expect(engine.position == 43)
        await engine.handle(.reachedEnd)
        #expect(engine.position == 600)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(
            service.startCalls.last?.clientSessionId
                != service.startCalls.first?.clientSessionId
        )
        #expect(service.endCalls.map(\.sessionId) == ["hls-fallback-origin"])
        #expect(service.endCalls.first?.clientSessionId == "client-replay")
        #expect(engine.didFallBackToHLS)
        #expect(engine.selectedQualityCap == cap720)
        #expect(player.lastQualityPreference == cap720)
        #expect(engine.playbackRate == 1.5)
        #expect(player.volumeCalls.last == 0.4)
        #expect(engine.windowStart == 0)
        #expect(engine.currentSessionId == "hls-fallback-replay")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
    }

    @Test("small positive HLS window offsets also replay from content zero", arguments: [0.001, 0.1, 0.25])
    func smallPositiveWindowReplaysFromZero(startSeconds: Double) async throws {
        let (engine, _, service) = makeEngine()
        let tag = String(startSeconds).replacingOccurrences(of: ".", with: "_")
        service.startResults = [
            .success(hlsSession(id: "hls-small-\(tag)", startSeconds: startSeconds)),
            .success(hlsSession(id: "hls-small-replay-\(tag)", startSeconds: 0)),
        ]
        try await startHLS(engine, resume: startSeconds)
        #expect(engine.windowStart == startSeconds)
        await reachEnd(engine)
        #expect(engine.position == 600)

        engine.togglePlayback()
        let replay = try #require(engine.hlsRestartTask)
        await replay.value

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 0)
        #expect(service.endCalls.map(\.sessionId) == ["hls-small-\(tag)"])
        #expect(engine.windowStart == 0)
        #expect(engine.currentSessionId == "hls-small-replay-\(tag)")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
    }

    @Test("zero-anchor HLS replay keeps the existing session and seek path")
    func zeroAnchorReplayKeepsExistingSession() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [.success(hlsSession(id: "hls-zero", startSeconds: 0))]
        try await startHLS(engine, resume: 0)
        await reachEnd(engine)
        #expect(engine.position == 600)

        engine.togglePlayback()

        #expect(engine.hlsRestartTask == nil)
        #expect(player.seekNowCalls == [0])
        #expect(player.playCalls == 2)
        #expect(engine.position == 0)
        #expect(engine.phase == .ready)
        #expect(engine.currentSessionId == "hls-zero")
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
    }

    @Test("direct and offline replay keep the seek path without server sessions")
    func directAndOfflineReplayKeepSeekPath() async throws {
        let (directEngine, directPlayer, directService) = makeEngine()
        directService.streamURLResult = directURL
        await directEngine.prepareForLoad(itemId: "m1")
        try await directEngine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await directEngine.handle(.itemStatus(.readyToPlay, message: nil))
        await directEngine.handle(.timeMoved(50))
        await directEngine.handle(.reachedEnd)
        directEngine.togglePlayback()
        #expect(directEngine.hlsRestartTask == nil)
        #expect(directPlayer.seekNowCalls == [0])
        #expect(directPlayer.playCalls == 2)
        #expect(directEngine.position == 0)
        #expect(directService.startCalls.isEmpty)
        #expect(directService.endCalls.isEmpty)

        let (offlineEngine, offlinePlayer, offlineService) = makeEngine()
        offlinePlayer.assetDuration = 100
        let localURL = URL(fileURLWithPath: "/tmp/offline-replay.m4v")
        await offlineEngine.prepareForLoad(itemId: "offline-1")
        await offlineEngine.startOffline(url: localURL, volume: nil)
        await offlineEngine.handle(.itemStatus(.readyToPlay, message: nil))
        await offlineEngine.handle(.timeMoved(40))
        await offlineEngine.handle(.reachedEnd)
        offlineEngine.togglePlayback()
        #expect(offlineEngine.hlsRestartTask == nil)
        #expect(offlinePlayer.seekNowCalls == [0])
        #expect(offlinePlayer.playCalls == 2)
        #expect(offlineEngine.position == 0)
        #expect(offlineService.startCalls.isEmpty)
        #expect(offlineService.endCalls.isEmpty)
        #expect(offlineService.streamRequests.isEmpty)
    }
}
