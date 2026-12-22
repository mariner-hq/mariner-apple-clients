import Foundation
import Testing
@testable import MarinerKit

@Suite("Solo HLS restart fencing")
@MainActor
struct PlaybackHLSRestartFencingTests {
    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    private func makeEngine(
        fallsBackToHLSOnDirectFailure: Bool = false
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-fencing",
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

    private func startSeedHLS(
        _ engine: PlaybackEngine,
        resume: Double = 60,
        volume: Float? = 0.5
    ) async throws {
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(
            itemId: "m1",
            resume: resume,
            knownDuration: 600,
            volume: volume
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
    }

    private func waitForRestartCancellation(_ engine: PlaybackEngine) async {
        for _ in 0..<10 where engine.hlsRestartTask != nil {
            await Task.yield()
        }
        #expect(engine.hlsRestartTask == nil)
    }

    @Test("a stale startHls waiting on release cannot replace a newer same-item HLS start")
    func staleStartHlsLosesToNewerHls() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [.success(hlsSession(id: "hls-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        await engine.handle(.reachedEnd)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        service.startResults = [
            .success(hlsSession(id: "hls-newer", startSeconds: 12)),
            .success(hlsSession(id: "hls-stale-ghost", startSeconds: 5)),
        ]

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        let staleStart = Task {
            try await engine.startHls(
                itemId: "m1",
                resume: 5,
                knownDuration: 600,
                volume: 0.2
            )
        }
        await waitForRestartCancellation(engine)
        try await engine.startHls(
            itemId: "m1",
            resume: 12,
            knownDuration: 600,
            volume: 0.6
        )
        #expect(service.startCalls.count == 2)
        #expect(engine.currentSessionId == "hls-newer")

        endGate.resume()
        await replay.value
        try await staleStart.value

        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 12)
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "hls-newer")
        #expect(engine.windowStart == 12)
        #expect(engine.currentVolume == 0.6)
        #expect(engine.phase == .loading)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-newer/master.m3u8"
        )
    }

    @Test("a stale startHls waiting on release cannot cancel a newer same-item direct fallback")
    func staleStartHlsDoesNotCancelNewerFallback() async throws {
        let (engine, player, service) = makeEngine(fallsBackToHLSOnDirectFailure: true)
        service.streamURLResult = directURL
        service.startResults = [.success(hlsSession(id: "hls-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        await engine.handle(.reachedEnd)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        service.startResults = [
            .success(hlsSession(id: "hls-fallback-new", startSeconds: 20)),
            .success(hlsSession(id: "hls-stale-ghost", startSeconds: 5)),
        ]

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        let staleStart = Task {
            try await engine.startHls(
                itemId: "m1",
                resume: 5,
                knownDuration: 100,
                volume: 0.2
            )
        }
        await waitForRestartCancellation(engine)

        try await engine.startDirect(
            itemId: "m1",
            resume: 20,
            knownDuration: 100,
            volume: 0.5
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        #expect(engine.sourceKind == .direct)
        #expect(engine.position == 20)

        let fallbackGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = fallbackGate
        await engine.handle(.playbackFailed(message: "decode failed"))
        await fallbackGate.waitUntilSuspended()
        let fallback = try #require(engine.fallbackTask)
        #expect(engine.didFallBackToHLS)
        #expect(service.startCalls.count == 2)

        endGate.resume()
        await replay.value
        try await staleStart.value
        #expect(service.startCalls.count == 2)
        #expect(engine.fallbackTask != nil)
        #expect(engine.currentVolume == 0.5)

        fallbackGate.resume()
        await fallback.value
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.map(\.startSeconds) == [60, 20])
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "hls-fallback-new")
        #expect(engine.windowStart == 20)
        #expect(engine.didFallBackToHLS)
        #expect(engine.currentVolume == 0.5)
        #expect(engine.phase == .loading)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-fallback-new/master.m3u8"
        )
    }

    @Test("a stale retry waiting on release cannot replace a newer same-item direct source")
    func staleRetryLosesToNewerSameItemDirectSource() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.success(hlsSession(id: "hls-retry-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        await engine.handle(.reachedEnd)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        service.startResults = [
            .success(hlsSession(id: "hls-stale-retry-ghost", startSeconds: 9)),
        ]

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        let staleRetry = Task { try await engine.retryWithFreshHLS() }
        await waitForRestartCancellation(engine)

        try await engine.startDirect(
            itemId: "m1",
            resume: 9,
            knownDuration: 120,
            volume: 0.8
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.sourceKind == .direct)
        #expect(engine.position == 9)
        #expect(engine.duration == 120)
        #expect(engine.currentVolume == 0.8)

        endGate.resume()
        await replay.value
        try await staleRetry.value

        #expect(service.startCalls.count == 1)
        #expect(service.startCalls.first?.startSeconds == 60)
        #expect(engine.itemId == "m1")
        #expect(engine.sourceKind == .direct)
        #expect(engine.phase == .ready)
        #expect(engine.position == 9)
        #expect(engine.duration == 120)
        #expect(engine.currentVolume == 0.8)
        #expect(player.installed.last?.url == directURL)
    }

    @Test("a stale retry cannot start HLS for a newer item prepared during release")
    func staleRetryCannotStartNewItem() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [.success(hlsSession(id: "hls-item-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        await engine.handle(.reachedEnd)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        service.startResults = [
            .success(hlsSession(id: "hls-stale-m2-ghost", startSeconds: 0)),
        ]

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        let staleRetry = Task { try await engine.retryWithFreshHLS() }
        await waitForRestartCancellation(engine)

        await engine.prepareForLoad(itemId: "m2")
        #expect(engine.itemId == "m2")
        endGate.resume()
        await replay.value
        try await staleRetry.value

        #expect(service.startCalls.count == 1)
        #expect(engine.itemId == "m2")
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        #expect(engine.phase == .loading)
        #expect(player.installed.count == 1)
    }

    @Test("a canceled startHls waiting on release cannot cancel a newer same-item direct fallback")
    func canceledStartHlsDoesNotCancelNewerFallback() async throws {
        let (engine, player, service) = makeEngine(fallsBackToHLSOnDirectFailure: true)
        service.streamURLResult = directURL
        service.startResults = [.success(hlsSession(id: "hls-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        await engine.handle(.reachedEnd)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        service.startResults = [
            .success(hlsSession(id: "hls-fallback-cancel-new", startSeconds: 20)),
            .success(hlsSession(id: "hls-stale-cancel-ghost", startSeconds: 5)),
        ]

        engine.togglePlayback()
        await endGate.waitUntilSuspended()
        let replay = try #require(engine.hlsRestartTask)
        let staleStart = Task {
            try await engine.startHls(
                itemId: "m1",
                resume: 5,
                knownDuration: 100,
                volume: 0.2
            )
        }
        await waitForRestartCancellation(engine)

        try await engine.startDirect(
            itemId: "m1",
            resume: 20,
            knownDuration: 100,
            volume: 0.5
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        let fallbackGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = fallbackGate
        await engine.handle(.playbackFailed(message: "decode failed"))
        await fallbackGate.waitUntilSuspended()
        let fallback = try #require(engine.fallbackTask)

        staleStart.cancel()
        endGate.resume()
        await replay.value
        try await staleStart.value
        #expect(service.startCalls.count == 2)
        #expect(engine.fallbackTask != nil)

        fallbackGate.resume()
        await fallback.value
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.map(\.startSeconds) == [60, 20])
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "hls-fallback-cancel-new")
        #expect(engine.windowStart == 20)
        #expect(engine.didFallBackToHLS)
        #expect(engine.currentVolume == 0.5)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-fallback-cancel-new/master.m3u8"
        )
    }

    @Test("a burn switch waiting on delayed release cannot clobber a same-item load reset")
    func burnSwitchDelayedReleaseDoesNotClobberItemReset() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [.success(hlsSession(id: "hls-burn-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        service.startResults = [
            .success(hlsSession(id: "hls-burn-stale-ghost", startSeconds: 60)),
        ]

        let burn = Task { await engine.switchBurnSubtitle(to: "pgs") }
        await endGate.waitUntilSuspended()
        #expect(engine.sourceKind == nil)
        #expect(engine.isBurnSwitchInFlight)
        await engine.prepareForLoad(itemId: "m1")
        #expect(engine.itemId == "m1")

        endGate.resume()
        let outcome = await burn.value

        #expect(outcome == .cancelled || outcome == .superseded)
        #expect(service.startCalls.count == 1)
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(!engine.isBurnSwitchInFlight)
        #expect(player.installed.count == 1)
    }

    @Test("a burn-in recovery load cannot replace a newer same-item direct source")
    func burnRecoveryLosesToNewerDirectSource() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        service.startResults = [.success(hlsSession(id: "hls-burn-recovery-seed", startSeconds: 60))]
        try await startSeedHLS(engine)
        service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable")),
            .success(hlsSession(id: "hls-burn-recovery-stale", startSeconds: 60)),
        ]
        let recoveryGate = PlaybackSuspension()
        service.startSuspensionsByCall[2] = recoveryGate

        let burn = Task { await engine.switchBurnSubtitle(to: "pgs") }
        await recoveryGate.waitUntilSuspended()
        #expect(service.startCalls.count == 3)
        #expect(engine.isBurnSwitchInFlight)
        #expect(engine.sourceKind == nil)

        try await engine.startDirect(
            itemId: "m1",
            resume: 7,
            knownDuration: 50,
            volume: 0.6
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.sourceKind == .direct)
        #expect(engine.position == 7)

        recoveryGate.resume()
        let outcome = await burn.value

        #expect(outcome == .cancelled || outcome == .superseded)
        #expect(service.startCalls.count == 3)
        #expect(service.endCalls.contains { $0.sessionId == "hls-burn-recovery-stale" })
        #expect(engine.itemId == "m1")
        #expect(engine.sourceKind == .direct)
        #expect(engine.position == 7)
        #expect(engine.currentSessionId == nil)
        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(!engine.isBurnSwitchInFlight)
        #expect(player.installed.last?.url == directURL)
    }
}
