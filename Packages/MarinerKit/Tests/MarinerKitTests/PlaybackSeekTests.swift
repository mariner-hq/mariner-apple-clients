import Foundation
import Testing
@testable import MarinerKit

@Suite("Solo adaptive seek")
@MainActor
struct PlaybackSeekTests {
    private func makeEngine(
        recordsProgress: Bool = false
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: recordsProgress,
            clientSessionId: "client-seek"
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
        resume: Double,
        session: HlsSession,
        service: FakePlaybackService,
        player: FakePlaybackPlayer,
        ready: Bool = true
    ) async throws {
        service.startResults = [.success(session)]
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(
            itemId: "m1",
            resume: resume,
            knownDuration: session.durationSeconds,
            volume: 0.5
        )
        if ready {
            await engine.handle(.itemStatus(.readyToPlay, message: nil))
            await engine.handle(.timeControl(.playing))
        }
    }

    @Test("a forward seek past the seekable HLS window restarts the reader at the target")
    func forwardSeekBeyondSeekableWindowRestarts() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-first", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...120
        service.startResults = [.success(hlsSession(id: "hls-forward", startSeconds: 300))]

        await engine.seek(toContentSeconds: 300)

        #expect(player.seekCalls.isEmpty)
        #expect(service.endCalls.map(\.sessionId) == ["hls-first"])
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 300)
        #expect(service.endCalls.first?.clientSessionId == "client-seek")
        #expect(service.startCalls.last?.clientSessionId != "client-seek")
        #expect(engine.currentSessionId == "hls-forward")
        #expect(engine.windowStart == 300)
        #expect(engine.position == 300)
        #expect(player.installed.count == 2)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 300.25)
    }

    @Test("a stale time tick during a seek cannot snap the progress bar back")
    func staleTickDuringSeekDoesNotSnapBack() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-fresh", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...600
        await engine.handle(.timeMoved(59.75))
        #expect(engine.position == 59.75)
        let gate = PlaybackSuspension()
        player.seekSuspension = gate

        let seek = Task { await engine.seek(toContentSeconds: 150) }
        await gate.waitUntilSuspended()
        #expect(engine.position == 150)
        await engine.handle(.timeMoved(60.25))
        #expect(engine.position == 150)
        gate.resume()
        await seek.value

        await engine.handle(.timeMoved(60.5))
        #expect(engine.position == 150)
        await engine.handle(.timeMoved(150.25))
        #expect(engine.position == 150.25)
        #expect(player.seekCalls == [150])
    }

    @Test("inside-window forward and back seeks map through the resumed content clock")
    func resumedStreamInsideWindowSeeksAndTicks() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-resumed", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...540
        await engine.handle(.timeMoved(40))
        #expect(engine.position == 100)

        await engine.seek(toContentSeconds: 150)
        #expect(engine.position == 150)
        #expect(player.seekCalls == [90])
        #expect(service.startCalls.count == 1)
        await engine.handle(.timeMoved(90.25))
        #expect(engine.position == 150.25)

        await engine.seek(toContentSeconds: 75)
        #expect(engine.position == 75)
        #expect(player.seekCalls == [90, 15])
        #expect(service.startCalls.count == 1)
        await engine.handle(.timeMoved(15.25))
        #expect(engine.position == 75.25)
    }

    @Test("fresh stream inside-window seeks forward and back natively")
    func freshStreamInsideWindowSeeks() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-fresh-inside", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...120
        await engine.seek(toContentSeconds: 90)
        #expect(player.seekCalls == [90])
        #expect(engine.position == 90)
        #expect(service.startCalls.count == 1)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(90.25))
        #expect(engine.position == 90.25)

        await engine.seek(toContentSeconds: 20)
        #expect(player.seekCalls == [90, 20])
        #expect(engine.position == 20)
        #expect(service.startCalls.count == 1)
        await engine.handle(.timeMoved(20.25))
        #expect(engine.position == 20.25)
    }

    @Test("speculative HLS seek uses one classification snapshot when ranges change")
    func speculativeSeekUsesSingleClassificationSnapshot() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-snapshot", startSeconds: 60),
            service: service,
            player: player
        )
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls
        player.nativeSeekabilityOverride = .speculative
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        var timeoutStarted = false
        engine.speculativeSeekSleep = { _ in
            timeoutStarted = true
            await timeoutGate.suspend()
        }
        service.startResults = [
            .success(hlsSession(id: "hls-snapshot-next", startSeconds: 135)),
        ]
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        for _ in 0..<50 where !timeoutStarted {
            await Task.yield()
        }
        #expect(timeoutStarted)
        timeoutGate.resume()
        for _ in 0..<100 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(service.endCalls.map(\.sessionId) == ["hls-snapshot"])
        #expect(engine.currentSessionId == "hls-snapshot-next")
        #expect(engine.position == 135)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.isEmpty)

        seekGate.resume()
        await seekTask.value
        timeoutGate.resume()
    }

    @Test("speculative HLS seek timeout retires its token and falls back once while paused")
    func speculativeSeekTimeoutFallsBackWhilePaused() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-speculative-timeout", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        var timeoutStarted = false
        engine.speculativeSeekSleep = { _ in
            timeoutStarted = true
            await timeoutGate.suspend()
        }
        service.startResults = [
            .success(hlsSession(id: "hls-speculative-timeout-next", startSeconds: 135)),
        ]
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.activeNativeSeekToken != nil)
        for _ in 0..<50 where !timeoutStarted {
            await Task.yield()
        }
        #expect(timeoutStarted)
        timeoutGate.resume()
        for _ in 0..<100 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(service.endCalls.map(\.sessionId) == ["hls-speculative-timeout"])
        #expect(engine.currentSessionId == "hls-speculative-timeout-next")
        #expect(engine.windowStart == 135)
        #expect(engine.position == 135)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.isEmpty)

        seekGate.resume()
        await seekTask.value
        timeoutGate.resume()
        #expect(engine.currentSessionId == "hls-speculative-timeout-next")
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.count == 1)
        #expect(engine.position == 135)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 135.25)
        #expect(service.savedStates.last?.position == 135.25)
    }

    @Test("speculative HLS seek timeout resumes playing after one fresh-reader fallback")
    func speculativeSeekTimeoutFallsBackWhilePlaying() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-playing-timeout", startSeconds: 60),
            service: service,
            player: player
        )
        #expect(engine.isPlaying)
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let playCallsBefore = player.playCalls
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        var timeoutStarted = false
        engine.speculativeSeekSleep = { _ in
            timeoutStarted = true
            await timeoutGate.suspend()
        }
        service.startResults = [
            .success(hlsSession(id: "hls-playing-timeout-next", startSeconds: 135)),
        ]
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        for _ in 0..<50 where !timeoutStarted {
            await Task.yield()
        }
        #expect(timeoutStarted)
        timeoutGate.resume()
        for _ in 0..<100 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(service.endCalls.map(\.sessionId) == ["hls-playing-timeout"])
        #expect(engine.currentSessionId == "hls-playing-timeout-next")
        #expect(engine.windowStart == 135)
        #expect(engine.position == 135)
        #expect(engine.phase == .loading)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.isEmpty)

        seekGate.resume()
        await seekTask.value
        timeoutGate.resume()
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == playCallsBefore + 1)
        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 135.25)
        #expect(service.savedStates.last?.position == 135.25)
    }

    @Test("speculative HLS seek rejection falls back once through a fresh reader")
    func speculativeSeekRejectionFallsBackOnce() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-rejected", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls
        player.seekCompletionResults = [false]
        service.startResults = [
            .success(hlsSession(id: "hls-rejected-next", startSeconds: 135)),
        ]

        await engine.seek(toContentSeconds: 135)

        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(service.startCalls.last?.clientSessionId != service.startCalls.first?.clientSessionId)
        #expect(service.endCalls.map(\.sessionId) == ["hls-rejected"])
        #expect(engine.currentSessionId == "hls-rejected-next")
        #expect(engine.windowStart == 135)
        #expect(engine.position == 135)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.isEmpty)
    }

    @Test("superseding a speculative seek fences its stale timeout and late callback")
    func speculativeSeekSupersessionFencesStaleCompletion() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-superseded", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let firstGate = PlaybackSuspension()
        let secondGate = PlaybackSuspension()
        player.seekSuspensionsByCall = [0: firstGate, 1: secondGate]
        let timeoutGates = [PlaybackSuspension(), PlaybackSuspension()]
        var timeoutGateIndex = 0
        engine.speculativeSeekSleep = { _ in
            let index = timeoutGateIndex
            timeoutGateIndex += 1
            await timeoutGates[min(index, timeoutGates.count - 1)].suspend()
        }
        var firstFinished = false
        let first = Task {
            await engine.seek(toContentSeconds: 135)
            firstFinished = true
        }
        await firstGate.waitUntilSuspended()
        for _ in 0..<50 where timeoutGateIndex < 1 {
            await Task.yield()
        }
        #expect(timeoutGateIndex == 1)

        let second = Task { await engine.seek(toContentSeconds: 72) }
        await secondGate.waitUntilSuspended()
        for _ in 0..<50 where !firstFinished {
            await Task.yield()
        }
        #expect(firstFinished)
        #expect(engine.activeNativeSeekToken != nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.position == 72)

        timeoutGates[0].resume()
        firstGate.resume()
        await first.value
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(engine.activeNativeSeekToken != nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.position == 72)
        #expect(engine.currentSessionId == "hls-superseded")

        secondGate.resume()
        await second.value
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-superseded")
        #expect(engine.position == 72)
        #expect(!engine.isPlaying)
    }

    @Test("teardown during a speculative seek retires only its owned pending seek")
    func speculativeSeekTeardownRetiresOwnedPendingSeek() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-teardown-speculative", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        player.currentTimeSeconds = 5
        engine.position = 65
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        engine.speculativeSeekSleep = { _ in await timeoutGate.suspend() }
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.activeNativeSeekToken != nil)
        #expect(engine.position == 135)

        let teardown = engine.tearDown()
        #expect(teardown != nil)
        await teardown?.value

        #expect(engine.isTornDown)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-teardown-speculative"])
        #expect(!player.hasItem)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.map(\.position) == [65])

        seekGate.resume()
        timeoutGate.resume()
        for _ in 0..<50 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        await seekTask.value
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.map(\.position) == [65])
    }

    @Test("replacement during a speculative seek saves actual progress without fallback")
    func speculativeSeekReplacementSavesActualProgress() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-replaced-speculative", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        player.currentTimeSeconds = 5
        engine.position = 65
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        engine.speculativeSeekSleep = { _ in await timeoutGate.suspend() }
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.position == 135)

        await engine.prepareForLoad(itemId: "m2")

        #expect(engine.itemId == "m2")
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-replaced-speculative"])
        #expect(service.savedStates.map(\.position) == [65])
        #expect(engine.position == 0)
        #expect(player.playCalls == playCallsBefore)

        seekGate.resume()
        timeoutGate.resume()
        for _ in 0..<50 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        await seekTask.value
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(service.savedStates.map(\.position) == [65])
        #expect(player.playCalls == playCallsBefore)
    }

    @Test("speculative confirmation requires advancement past the landed baseline")
    func speculativeProgressRequiresAdvancementPastLandedBaseline() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-landed-offset", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        player.seekLandingOffset = 0.5
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        service.startResults = [
            .success(hlsSession(id: "hls-landed-offset-next", startSeconds: 135.5)),
        ]
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)
        #expect(engine.position == 135)

        await engine.handle(.timeMoved(75.5))
        #expect(engine.position == 135.5)
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(engine.speculativePlaybackTarget == 135)
        #expect(service.startCalls.count == 1)

        progressGate.resume()
        for _ in 0..<100 where service.startCalls.count < 2 {
            await Task.yield()
        }
        #expect(service.startCalls.map(\.startSeconds) == [60, 135.5])
        #expect(service.endCalls.map(\.sessionId) == ["hls-landed-offset"])
        #expect(engine.currentSessionId == "hls-landed-offset-next")
        #expect(engine.windowStart == 135.5)
        #expect(engine.position == 135.5)
        #expect(engine.phase == .loading)
    }

    @Test("external pause before speculative landing suspends intent and resume restarts confirmation")
    func speculativeExternalPauseBeforeLanding() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-external-pause-pending", startSeconds: 60),
            service: service,
            player: player
        )
        #expect(engine.isPlaying)
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let seekGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        var seekFinished = false
        _ = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()

        await engine.handle(.timeControl(.paused))
        #expect(!engine.isPlaying)
        #expect(!engine.shouldPlayWhenReady)

        seekGate.resume()
        for _ in 0..<100 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(!progressStarted)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-external-pause-pending")
        #expect(engine.position == 135)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == 1)

        service.startResults = [
            .success(hlsSession(id: "hls-external-pause-pending-next", startSeconds: 135)),
        ]
        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)
        #expect(engine.shouldPlayWhenReady)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)
        progressGate.resume()
        for _ in 0..<100 where service.startCalls.count < 2 {
            await Task.yield()
        }
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(engine.currentSessionId == "hls-external-pause-pending-next")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == 2)
    }

    @Test("external pause after speculative landing suspends confirmation and resume restarts it")
    func speculativeExternalPauseAfterLanding() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-external-pause-landed", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGates = [PlaybackSuspension(), PlaybackSuspension()]
        var progressSleepIndex = 0
        engine.speculativeProgressSleep = { _ in
            let index = progressSleepIndex
            progressSleepIndex += 1
            await progressGates[min(index, progressGates.count - 1)].suspend()
        }
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where progressSleepIndex < 1 {
            await Task.yield()
        }
        #expect(progressSleepIndex == 1)
        #expect(engine.speculativePlaybackTarget == 135)

        await engine.handle(.timeControl(.paused))
        #expect(!engine.isPlaying)
        #expect(!engine.shouldPlayWhenReady)
        #expect(engine.speculativePlaybackConfirmationTask == nil)
        #expect(engine.speculativePlaybackTarget == 135)
        progressGates[0].resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-external-pause-landed")

        service.startResults = [
            .success(hlsSession(id: "hls-external-pause-landed-next", startSeconds: 135)),
        ]
        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)
        #expect(engine.shouldPlayWhenReady)
        for _ in 0..<50 where progressSleepIndex < 2 {
            await Task.yield()
        }
        #expect(progressSleepIndex == 2)
        progressGates[1].resume()
        for _ in 0..<100 where service.startCalls.count < 2 {
            await Task.yield()
        }
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(engine.currentSessionId == "hls-external-pause-landed-next")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == 2)
    }

    @Test("waitingToPlay natural stalls keep speculative confirmation active")
    func speculativeWaitingToPlayDoesNotSuspendConfirmation() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-waiting-stall", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        service.startResults = [
            .success(hlsSession(id: "hls-waiting-stall-next", startSeconds: 135)),
        ]
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)

        await engine.handle(.timeControl(.waitingToPlay))
        #expect(engine.isPlaying)
        #expect(engine.isBuffering)
        #expect(engine.shouldPlayWhenReady)
        #expect(engine.speculativePlaybackTarget == 135)
        #expect(engine.speculativePlaybackConfirmationTask != nil)
        progressGate.resume()
        for _ in 0..<100 where service.startCalls.count < 2 {
            await Task.yield()
        }
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(engine.currentSessionId == "hls-waiting-stall-next")
    }

    @Test("cleanup restores prior confirmed progress and fences a pending speculative seek")
    func cleanupRestoresPendingSpeculativeProgress() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-cleanup-pending", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        player.currentTimeSeconds = 5
        engine.position = 65
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        engine.speculativeSeekSleep = { _ in await timeoutGate.suspend() }
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.position == 135)

        await engine.cleanup(endSession: true)
        #expect(engine.position == 65)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-cleanup-pending"])
        #expect(service.savedStates.isEmpty)

        seekGate.resume()
        timeoutGate.resume()
        for _ in 0..<50 where !seekFinished {
            await Task.yield()
        }
        await seekTask.value
        #expect(engine.position == 65)
        #expect(service.startCalls.count == 1)
        #expect(service.savedStates.isEmpty)
    }

    @Test("cleanup fences a landed speculative progress watchdog")
    func cleanupFencesLandedSpeculativeProgressWatchdog() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-cleanup-landed", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)

        await engine.cleanup(endSession: true)
        #expect(engine.speculativePlaybackTarget == nil)
        #expect(engine.speculativePlaybackBaseline == nil)
        #expect(engine.speculativePlaybackConfirmationTask == nil)
        #expect(service.endCalls.map(\.sessionId) == ["hls-cleanup-landed"])

        progressGate.resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(engine.currentSessionId == nil)
        #expect(engine.sourceKind == nil)
    }

    @Test("replacement fences an old-source speculative progress watchdog")
    func replacementFencesOldSourceProgressWatchdog() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-old-source-watchdog", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)

        await engine.prepareForLoad(itemId: "m2")
        service.startResults = [
            .success(hlsSession(id: "hls-new-source", startSeconds: 0)),
        ]
        try await engine.startHls(
            itemId: "m2",
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
        #expect(engine.currentSessionId == "hls-new-source")
        #expect(engine.speculativePlaybackTarget == nil)
        #expect(engine.speculativePlaybackConfirmationTask == nil)

        progressGate.resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(engine.currentSessionId == "hls-new-source")
        #expect(service.startCalls.map(\.itemId) == ["m1", "m2"])
        #expect(service.endCalls.map(\.sessionId) == ["hls-old-source-watchdog"])
        #expect(engine.position == 0)
    }

    @Test("playing speculative seek without advancing ticks falls back once")
    func speculativePlayingSeekWithoutProgressFallsBackOnce() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-stalled-playing", startSeconds: 60),
            service: service,
            player: player
        )
        #expect(engine.isPlaying)
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        service.startResults = [
            .success(hlsSession(id: "hls-stalled-playing-next", startSeconds: 135)),
        ]
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)
        #expect(service.startCalls.count == 1)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.savedStates.isEmpty)

        progressGate.resume()
        for _ in 0..<100 where service.startCalls.count < 2 {
            await Task.yield()
        }
        #expect(service.startCalls.map(\.startSeconds) == [60, 135])
        #expect(service.endCalls.map(\.sessionId) == ["hls-stalled-playing"])
        #expect(engine.currentSessionId == "hls-stalled-playing-next")
        #expect(engine.windowStart == 135)
        #expect(engine.position == 135)
        #expect(engine.phase == .loading)
        #expect(service.savedStates.isEmpty)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 135.25)
        #expect(service.savedStates.last?.position == 135.25)
    }

    @Test("bounded recovery falls back for partial and irregular buffered targets")
    func speculativePlayingRecoveryCoversPartialAndIrregularBuffers() async throws {
        let cases: [
            (seekable: ClosedRange<Double>, loaded: ClosedRange<Double>, target: Double)
        ] = [
            (0...72, 0...76, 72.8),
            (0...54, 0...89.917, 65),
        ]
        for (index, item) in cases.enumerated() {
            let (engine, player, service) = makeEngine(recordsProgress: true)
            try await startHLS(
                engine,
                resume: 0,
                session: hlsSession(id: "hls-recovery-\(index)", startSeconds: 0),
                service: service,
                player: player
            )
            player.seekablePlayerSeconds = item.seekable
            player.loadedPlayerSeconds = item.loaded
            let progressGate = PlaybackSuspension()
            var progressStarted = false
            engine.speculativeProgressSleep = { _ in
                progressStarted = true
                await progressGate.suspend()
            }
            service.startResults = [
                .success(hlsSession(
                    id: "hls-recovery-next-\(index)",
                    startSeconds: item.target
                )),
            ]
            await engine.seek(toContentSeconds: item.target)
            for _ in 0..<50 where !progressStarted {
                await Task.yield()
            }
            #expect(progressStarted)
            progressGate.resume()
            for _ in 0..<100 where service.startCalls.count < 2 {
                await Task.yield()
            }
            #expect(service.startCalls.map(\.startSeconds) == [0, item.target])
            #expect(service.endCalls.map(\.sessionId) == ["hls-recovery-\(index)"])
            #expect(engine.currentSessionId == "hls-recovery-next-\(index)")
            #expect(engine.position == item.target)
            #expect(engine.phase == .loading)
            #expect(service.savedStates.isEmpty)
            await engine.tearDown()?.value
        }
    }

    @Test("advancing ticks confirm a speculative playing seek without fallback")
    func speculativePlayingSeekAdvancingTicksConfirm() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-advancing-playing", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)

        await engine.handle(.timeMoved(75.5))
        #expect(engine.position == 135.5)
        progressGate.resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-advancing-playing")
        #expect(engine.position == 135.5)
        #expect(service.savedStates.last?.position == 135.5)
    }

    @Test("paused speculative seek recovery waits for play and respects pause and teardown")
    func speculativePausedRecoveryRespectsPauseAndTeardown() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-paused-recovery", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let progressGates = [PlaybackSuspension(), PlaybackSuspension()]
        var progressSleepIndex = 0
        engine.speculativeProgressSleep = { _ in
            let index = progressSleepIndex
            progressSleepIndex += 1
            await progressGates[min(index, progressGates.count - 1)].suspend()
        }
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(progressSleepIndex == 0)

        engine.play()
        for _ in 0..<50 where progressSleepIndex < 1 {
            await Task.yield()
        }
        #expect(progressSleepIndex == 1)
        engine.pause()
        progressGates[0].resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)

        let playCallsBefore = player.playCalls
        engine.play()
        for _ in 0..<50 where progressSleepIndex < 2 {
            await Task.yield()
        }
        #expect(progressSleepIndex == 2)
        let teardown = engine.tearDown()
        await teardown?.value
        progressGates[1].resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-paused-recovery"])
        #expect(player.playCalls == playCallsBefore + 1)
    }

    @Test("interruption and local hold suppress speculative progress fallback")
    func speculativeProgressRecoveryRespectsInterruptionHold() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-interrupted-recovery", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        let progressGate = PlaybackSuspension()
        var progressStarted = false
        engine.speculativeProgressSleep = { _ in
            progressStarted = true
            await progressGate.suspend()
        }
        await engine.seek(toContentSeconds: 135)
        for _ in 0..<50 where !progressStarted {
            await Task.yield()
        }
        #expect(progressStarted)

        engine.beginInterruption()
        progressGate.resume()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        engine.endInterruption(shouldResume: false)
        #expect(engine.hasLocalPlaybackHold)
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(service.startCalls.count == 1)
        #expect(engine.currentSessionId == "hls-interrupted-recovery")
    }

    @Test("ended playback retires a pending speculative seek and preserves completed progress")
    func playbackEndRetiresPendingSpeculativeSeek() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-ended-speculative", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        engine.speculativeSeekSleep = { _ in await timeoutGate.suspend() }
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.activeNativeSeekToken != nil)

        await engine.handle(.reachedEnd)
        #expect(engine.hasReachedEnd)
        #expect(engine.position == 600)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(engine.activeNativeSeekToken == nil)

        let teardown = engine.tearDown()
        await teardown?.value
        #expect(service.savedStates.map(\.position) == [600])
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-ended-speculative"])

        seekGate.resume()
        timeoutGate.resume()
        for _ in 0..<50 where !seekFinished {
            await Task.yield()
        }
        await seekTask.value
        #expect(service.savedStates.map(\.position) == [600])
        #expect(service.startCalls.count == 1)
    }

    @Test("failure during a speculative seek restores the prior actual position")
    func speculativeSeekFailureRestoresPriorPosition() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-failed-speculative", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        player.currentTimeSeconds = 5
        engine.position = 65
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        engine.speculativeSeekSleep = { _ in await timeoutGate.suspend() }
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.position == 135)

        await engine.handle(.itemStatus(.failed, message: "decode failed"))

        #expect(engine.phase == .failed("decode failed"))
        #expect(engine.position == 65)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(service.savedStates.isEmpty)

        seekGate.resume()
        timeoutGate.resume()
        for _ in 0..<50 where !seekFinished {
            await Task.yield()
        }
        await seekTask.value
        #expect(engine.position == 65)
        #expect(service.startCalls.count == 1)
        #expect(service.savedStates.isEmpty)
    }

    @Test("authorization expiry during a speculative seek restores the prior actual position")
    func speculativeSeekAuthExpiryRestoresPriorPosition() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-auth-speculative", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        player.currentTimeSeconds = 5
        engine.position = 65
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let seekGate = PlaybackSuspension()
        let timeoutGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        engine.speculativeSeekSleep = { _ in await timeoutGate.suspend() }
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()

        engine.markAuthExpired()

        #expect(engine.authExpired)
        #expect(engine.position == 65)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)

        seekGate.resume()
        timeoutGate.resume()
        for _ in 0..<50 where !seekFinished {
            await Task.yield()
        }
        await seekTask.value
        #expect(engine.position == 65)
        #expect(service.startCalls.count == 1)
    }

    @Test("speculative supersession preserves the last confirmed progress")
    func speculativeSupersessionPreservesConfirmedProgress() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-superseded-progress", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...300
        player.loadedPlayerSeconds = 0...500
        player.currentTimeSeconds = 65
        engine.position = 65
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let firstGate = PlaybackSuspension()
        let secondGate = PlaybackSuspension()
        player.seekSuspensionsByCall = [0: firstGate, 1: secondGate]
        let timeoutGates = [PlaybackSuspension(), PlaybackSuspension()]
        var timeoutGateIndex = 0
        engine.speculativeSeekSleep = { _ in
            let index = timeoutGateIndex
            timeoutGateIndex += 1
            await timeoutGates[min(index, timeoutGates.count - 1)].suspend()
        }
        var firstFinished = false
        let first = Task {
            await engine.seek(toContentSeconds: 340)
            firstFinished = true
        }
        await firstGate.waitUntilSuspended()
        for _ in 0..<50 where timeoutGateIndex < 1 {
            await Task.yield()
        }
        var secondFinished = false
        let second = Task {
            await engine.seek(toContentSeconds: 350)
            secondFinished = true
        }
        await secondGate.waitUntilSuspended()
        for _ in 0..<50 where !firstFinished {
            await Task.yield()
        }
        #expect(firstFinished)
        #expect(engine.position == 350)

        let teardown = engine.tearDown()
        await teardown?.value
        #expect(service.savedStates.map(\.position) == [65])
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.map(\.sessionId) == ["hls-superseded-progress"])

        firstGate.resume()
        secondGate.resume()
        timeoutGates[0].resume()
        timeoutGates[1].resume()
        await first.value
        for _ in 0..<50 where !secondFinished {
            await Task.yield()
        }
        await second.value
        #expect(service.savedStates.map(\.position) == [65])
        #expect(service.startCalls.count == 1)
    }

    @Test("cancelling a speculative seek reconciles ticks without fallback or unintended play")
    func speculativeSeekCancellationReconcilesWithoutFallback() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-cancelled-speculative", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        await engine.handle(.timeMoved(5))
        #expect(engine.position == 65)
        player.currentTimeSeconds = 5
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls
        let seekGate = PlaybackSuspension()
        player.seekSuspension = seekGate
        var seekFinished = false
        let seekTask = Task {
            await engine.seek(toContentSeconds: 135)
            seekFinished = true
        }
        await seekGate.waitUntilSuspended()
        #expect(engine.activeNativeSeekToken != nil)
        #expect(engine.position == 135)

        seekTask.cancel()
        for _ in 0..<100 where !seekFinished {
            await Task.yield()
        }
        #expect(seekFinished)
        #expect(engine.activeNativeSeekToken == nil)
        #expect(engine.pendingSpeculativeSeek == nil)
        #expect(engine.position == 65)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)
        #expect(service.savedStates.map(\.position) == [65])

        await engine.handle(.timeMoved(10.25))
        #expect(engine.position == 70.25)
        #expect(service.savedStates.map(\.position) == [65, 70.25])

        seekGate.resume()
        await seekTask.value
        #expect(engine.position == 70.25)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(player.playCalls == playCallsBefore)
    }

    @Test("live HLS buffered seeks stay on the reader and keep the content anchor")
    func liveHoldbackBufferedSeekKeepsAnchor() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-resumed-live", startSeconds: 60),
            service: service,
            player: player
        )
        await engine.handle(.timeMoved(5))
        #expect(engine.position == 65)

        player.seekablePlayerSeconds = 0...72
        player.loadedPlayerSeconds = 0...89.917
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playCallsBefore = player.playCalls

        await engine.seek(toContentSeconds: 135)
        #expect(player.seekCalls == [75])
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-resumed-live")
        #expect(engine.windowStart == 60)
        #expect(engine.position == 135)
        #expect(engine.phase == .ready)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)

        await engine.handle(.timeMoved(75.25))
        #expect(engine.position == 135.25)
        #expect(service.savedStates.last?.position == 135.25)

        service.startResults = [
            .success(hlsSession(id: "hls-resumed-live-next", startSeconds: 300)),
        ]
        await engine.seek(toContentSeconds: 300)
        #expect(service.startCalls.map(\.startSeconds) == [60, 300])
        #expect(service.endCalls.map(\.sessionId) == ["hls-resumed-live"])
        #expect(service.startCalls.last?.clientSessionId != service.startCalls.first?.clientSessionId)
        #expect(engine.currentSessionId == "hls-resumed-live-next")
        #expect(engine.windowStart == 300)
        #expect(engine.position == 300)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(engine.position == 300)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBefore)
    }

    @Test("resumed stream outside-window seeks restart forward and backward")
    func resumedStreamOutsideWindowSeeksRestart() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-resumed-outside", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...120
        service.startResults = [
            .success(hlsSession(id: "hls-resumed-back", startSeconds: 30)),
            .success(hlsSession(id: "hls-resumed-forward", startSeconds: 300)),
        ]

        await engine.seek(toContentSeconds: 30)
        #expect(engine.windowStart == 30)
        #expect(engine.position == 30)
        #expect(service.startCalls.last?.startSeconds == 30)
        #expect(player.seekCalls.isEmpty)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 30.25)

        player.seekablePlayerSeconds = 0...60
        await engine.seek(toContentSeconds: 300)
        #expect(engine.windowStart == 300)
        #expect(engine.position == 300)
        #expect(service.startCalls.last?.startSeconds == 300)
        #expect(service.startCalls.count == 3)
        #expect(service.endCalls.map(\.sessionId) == ["hls-resumed-outside", "hls-resumed-back"])
        #expect(player.seekCalls.isEmpty)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 300.25)
    }

    @Test("fresh stream outside-window seeks restart forward and backward with fresh readers")
    func freshStreamOutsideWindowSeeksRestart() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        service.startResults = [
            .success(hlsSession(id: "hls-forward", startSeconds: 300)),
            .success(hlsSession(id: "hls-back", startSeconds: 100)),
        ]

        await engine.seek(toContentSeconds: 300)
        #expect(player.seekCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-forward")
        #expect(engine.windowStart == 300)
        #expect(engine.position == 300)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 300.25)

        await engine.seek(toContentSeconds: 100)
        #expect(engine.currentSessionId == "hls-back")
        #expect(engine.windowStart == 100)
        #expect(engine.position == 100)
        #expect(service.startCalls.map(\.startSeconds) == [0, 300, 100])
        #expect(Set(service.startCalls.map(\.clientSessionId)).count == 3)
        #expect(service.endCalls.map(\.sessionId) == ["hls-seed", "hls-forward"])

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 100.25)
    }

    @Test("paused intent survives forward and backward HLS window restarts")
    func pausedIntentSurvivesWindowRestarts() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-paused-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playsBefore = player.playCalls
        #expect(!engine.isPlaying)
        service.startResults = [
            .success(hlsSession(id: "hls-paused-forward", startSeconds: 300)),
            .success(hlsSession(id: "hls-paused-back", startSeconds: 40)),
        ]

        await engine.seek(toContentSeconds: 300)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playsBefore)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 300.25)

        await engine.seek(toContentSeconds: 40)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playsBefore)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 40.25)

        engine.play()
        #expect(player.playCalls == playsBefore + 1)
    }

    @Test("near-end HLS restart anchors one second before the content end")
    func nearEndSeekCapsAnchor() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-end-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        service.startResults = [.success(hlsSession(id: "hls-end", startSeconds: 599))]

        await engine.seek(toContentSeconds: 600)

        #expect(service.startCalls.last?.startSeconds == 599)
        #expect(engine.position == 599)
        #expect(engine.windowStart == 599)
        #expect(player.seekCalls.isEmpty)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 599.25)
    }

    @Test("server effective HLS anchor below the requested start is the content zero")
    func effectiveAnchorAlignsProgress() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 599.5,
            session: hlsSession(id: "hls-clamped", startSeconds: 594),
            service: service,
            player: player
        )
        #expect(engine.windowStart == 594)
        #expect(engine.position == 594)
        #expect(engine.duration == 600)

        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 594.25)
        #expect(service.savedStates.last?.position == 594.25)
        #expect(service.savedStates.last?.duration == 600)

        player.seekablePlayerSeconds = 0...30
        service.startResults = [.success(hlsSession(id: "hls-backed-off", startSeconds: 290))]
        await engine.seek(toContentSeconds: 300)
        #expect(engine.windowStart == 290)
        #expect(engine.position == 290)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.5))
        #expect(engine.position == 290.5)
        #expect(service.savedStates.last?.position == 290.5)
    }

    @Test("a native HLS seek rejected by AVPlayer re-anchors at the target")
    func rejectedNativeSeekReanchors() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-native-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...600
        player.seekCompletionResults = [false]
        service.startResults = [.success(hlsSession(id: "hls-reanchor", startSeconds: 150))]

        await engine.seek(toContentSeconds: 150)

        #expect(player.seekCalls == [150])
        #expect(service.startCalls.last?.startSeconds == 150)
        #expect(service.endCalls.map(\.sessionId) == ["hls-native-seed"])
        #expect(engine.currentSessionId == "hls-reanchor")
        #expect(engine.windowStart == 150)
        #expect(engine.position == 150)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 150.25)
    }

    @Test("a paused progress save cannot block a seek")
    func slowProgressSaveDoesNotBlockSeek() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-save-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...600
        let saveGate = PlaybackSuspension()
        service.saveSuspension = saveGate
        let tick = Task { await engine.handle(.timeMoved(12)) }
        await saveGate.waitUntilSuspended()
        #expect(service.savedStates.map(\.position) == [12])

        await engine.seek(toContentSeconds: 150)
        #expect(engine.position == 150)
        #expect(player.seekCalls == [150])

        service.saveSuspension = nil
        saveGate.resume()
        await tick.value
        await engine.handle(.timeMoved(150.25))
        #expect(service.savedStates.map(\.position) == [12, 150.25])
    }

    @Test("seeking during a delayed playlist restart converges on the latest target")
    func seekDuringDelayedRestartUsesLatestTarget() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-rapid-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        service.startResults = [
            .success(hlsSession(id: "hls-rapid-first", startSeconds: 200)),
            .success(hlsSession(id: "hls-rapid-last", startSeconds: 450)),
        ]
        let playlistGate = PlaybackSuspension()
        service.playlistSuspension = playlistGate

        let first = Task { await engine.seek(toContentSeconds: 200) }
        await playlistGate.waitUntilSuspended()
        service.playlistSuspension = nil
        let second = Task { await engine.seek(toContentSeconds: 450) }
        for _ in 0..<10 where engine.position != 450 {
            await Task.yield()
        }
        #expect(engine.position == 450)

        playlistGate.resume()
        await first.value
        await second.value

        #expect(service.startCalls.map(\.startSeconds) == [0, 200, 450])
        #expect(service.endCalls.map(\.sessionId) == ["hls-rapid-seed", "hls-rapid-first"])
        #expect(Set(service.startCalls.map(\.clientSessionId)).count == 3)
        #expect(engine.currentSessionId == "hls-rapid-last")
        #expect(engine.windowStart == 450)
        #expect(engine.position == 450)
        #expect(player.installed.last?.url.absoluteString.contains("hls-rapid-last") == true)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 450.25)
    }

    @Test("a forward seek waits for delayed old reader release before starting a replacement")
    func forwardSeekWaitsForOldReaderRelease() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-release-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        service.startResults = [.success(hlsSession(id: "hls-release-next", startSeconds: 300))]
        let endGate = PlaybackSuspension()
        service.endSuspension = endGate
        let seek = Task { await engine.seek(toContentSeconds: 300) }
        await endGate.waitUntilSuspended()
        #expect(service.endCalls.map(\.sessionId) == ["hls-release-seed"])
        #expect(service.startCalls.count == 1)
        #expect(engine.phase == .loading)
        #expect(engine.sourceKind == nil)

        endGate.resume()
        await seek.value

        #expect(service.startCalls.map(\.startSeconds) == [0, 300])
        #expect(service.endCalls.map(\.sessionId) == ["hls-release-seed"])
        #expect(engine.currentSessionId == "hls-release-next")
        #expect(engine.position == 300)
        #expect(engine.phase == .loading)
    }

    @Test("seeking before any media item is installed is a no-op")
    func seekBeforeItemInstalledIsIgnored() async throws {
        let (engine, player, service) = makeEngine()
        await engine.prepareForLoad(itemId: "m1")
        await engine.seek(toContentSeconds: 120)
        #expect(engine.position == 0)
        #expect(engine.phase == .loading)
        #expect(service.startCalls.isEmpty)
        #expect(player.seekCalls.isEmpty)
        #expect(player.installed.isEmpty)
    }

    @Test("a tap during an in-flight initial seek becomes the landing target")
    func seekDuringInitialSeekQueuesLatestTarget() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = URL(string: "http://mariner.test/direct/m1")!
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 60,
            knownDuration: 600,
            volume: nil
        )
        let gate = PlaybackSuspension()
        player.seekSuspension = gate
        let ready = Task { await engine.handle(.itemStatus(.readyToPlay, message: nil)) }
        await gate.waitUntilSuspended()

        await engine.seek(toContentSeconds: 300)
        #expect(engine.position == 300)
        gate.resume()
        await ready.value

        #expect(player.seekCalls == [60])
        #expect(player.seekNowCalls == [300])
        #expect(engine.position == 300)
        #expect(engine.phase == .ready)
        await engine.handle(.timeMoved(60.25))
        #expect(engine.position == 300)
        await engine.handle(.timeMoved(300.25))
        #expect(engine.position == 300.25)
    }

    @Test("teardown during a delayed forward seek start releases both readers")
    func teardownDuringDelayedForwardSeekReleasesReaders() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-close-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        service.startResults = [.success(hlsSession(id: "hls-close-late", startSeconds: 300))]
        let startGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = startGate

        let seek = Task { await engine.seek(toContentSeconds: 300) }
        await startGate.waitUntilSuspended()
        let teardown = engine.tearDown()
        #expect(engine.isTornDown)
        startGate.resume()
        await seek.value
        await teardown?.value

        #expect(service.endCalls.map(\.sessionId) == ["hls-close-seed", "hls-close-late"])
        #expect(service.endCalls.first?.clientSessionId == "client-seek")
        #expect(engine.currentSessionId == nil)
        #expect(engine.sourceKind == nil)
        #expect(!player.hasItem)
        #expect(player.installed.count == 1)
    }

    @Test("direct and offline seeks keep native seeking outside a limited seekable range")
    func directAndOfflineKeepNativeSeeks() async throws {
        let directURL = URL(string: "http://mariner.test/direct/m1")!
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
        directPlayer.seekablePlayerSeconds = 0...10
        await directEngine.seek(toContentSeconds: 80)
        #expect(directPlayer.seekCalls == [80])
        #expect(directEngine.position == 80)
        #expect(directService.startCalls.isEmpty)

        let (offlineEngine, offlinePlayer, offlineService) = makeEngine()
        let localURL = URL(fileURLWithPath: "/tmp/offline-seek.m4v")
        offlinePlayer.assetDuration = 100
        await offlineEngine.prepareForLoad(itemId: "offline-seek")
        await offlineEngine.startOffline(url: localURL, volume: nil)
        await offlineEngine.handle(.itemStatus(.readyToPlay, message: nil))
        offlinePlayer.seekablePlayerSeconds = 0...10
        await offlineEngine.seek(toContentSeconds: 80)
        #expect(offlinePlayer.seekCalls == [80])
        #expect(offlineEngine.position == 80)
        #expect(offlineService.startCalls.isEmpty)
    }

    @Test("a rejected direct seek resyncs progress to the actual player time")
    func rejectedDirectSeekResyncsToPlayer() async throws {
        let directURL = URL(string: "http://mariner.test/direct/m1")!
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
        player.currentTimeSeconds = 40
        player.seekCompletionResults = [false]

        await engine.seek(toContentSeconds: 80)

        #expect(player.seekCalls == [80])
        #expect(engine.position == 40)
        await engine.handle(.timeMoved(40.25))
        #expect(engine.position == 40.25)
    }

    @Test("a cancelled native direct seek releases ownership and reconciles live ticks")
    func cancelledNativeDirectSeekReconciles() async throws {
        let directURL = URL(string: "http://mariner.test/direct/m1")!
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
        let gate = PlaybackSuspension()
        player.seekSuspension = gate
        let seek = Task { await engine.seek(toContentSeconds: 80) }
        await gate.waitUntilSuspended()

        seek.cancel()
        player.currentTimeSeconds = 40
        gate.resume()
        await seek.value

        #expect(engine.position == 40)
        #expect(engine.phase == .ready)
        #expect(player.seekCalls == [80])
        await engine.handle(.timeMoved(40.25))
        #expect(engine.position == 40.25)
        player.seekSuspension = nil
        await engine.seek(toContentSeconds: 60)
        #expect(engine.position == 60)
    }

    @Test("a cancelled native HLS seek releases ownership and never restarts the old reader")
    func cancelledNativeHlsSeekReconcilesWithoutRestart() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-window-cancel", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...540
        let gate = PlaybackSuspension()
        player.seekSuspension = gate
        let seek = Task { await engine.seek(toContentSeconds: 100) }
        await gate.waitUntilSuspended()

        seek.cancel()
        player.currentTimeSeconds = 15
        gate.resume()
        await seek.value

        #expect(engine.position == 75)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-window-cancel")
        await engine.handle(.timeMoved(15.25))
        #expect(engine.position == 75.25)
    }

    @Test("a cancelled failed HLS seek does not restart an obsolete reader")
    func cancelledFailedHlsSeekDoesNotRestart() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-cancel-failed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...600
        player.seekCompletionResults = [false]
        let gate = PlaybackSuspension()
        player.seekSuspensionsByCall[0] = gate
        let seek = Task { await engine.seek(toContentSeconds: 150) }
        await gate.waitUntilSuspended()

        seek.cancel()
        player.currentTimeSeconds = 20
        gate.resume()
        await seek.value

        #expect(player.seekCalls == [150])
        #expect(engine.position == 20)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "hls-cancel-failed")
        await engine.handle(.timeMoved(20.25))
        #expect(engine.position == 20.25)
    }

    @Test("a delayed old seek completion cannot clear or overwrite a newer seek")
    func delayedSeekCompletionPreservesNewerSeek() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-newer-seek", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...540
        let firstGate = PlaybackSuspension()
        let secondGate = PlaybackSuspension()
        player.seekSuspensionsByCall = [0: firstGate, 1: secondGate]
        let first = Task { await engine.seek(toContentSeconds: 100) }
        await firstGate.waitUntilSuspended()
        let second = Task { await engine.seek(toContentSeconds: 180) }
        await secondGate.waitUntilSuspended()

        firstGate.resume()
        await first.value
        #expect(engine.position == 180)
        await engine.handle(.timeMoved(40.25))
        #expect(engine.position == 180)

        secondGate.resume()
        await second.value
        #expect(engine.position == 180)
        await engine.handle(.timeMoved(120.25))
        #expect(engine.position == 180.25)
        #expect(player.seekCalls == [40, 120])
        #expect(service.startCalls.count == 1)
    }

    @Test("an old pending native seek cannot restart after a newer restart supersedes it")
    func supersededNativeSeekCannotRestartObsoleteReader() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-supersede-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...120
        player.seekCompletionResults = [false]
        let oldGate = PlaybackSuspension()
        player.seekSuspensionsByCall[0] = oldGate
        service.startResults = [.success(hlsSession(id: "hls-supersede-next", startSeconds: 300))]

        let oldSeek = Task { await engine.seek(toContentSeconds: 90) }
        await oldGate.waitUntilSuspended()
        await engine.seek(toContentSeconds: 300)
        #expect(engine.currentSessionId == "hls-supersede-next")
        #expect(service.startCalls.map(\.startSeconds) == [0, 300])
        #expect(service.endCalls.map(\.sessionId) == ["hls-supersede-seed"])

        oldGate.resume()
        await oldSeek.value

        #expect(engine.currentSessionId == "hls-supersede-next")
        #expect(engine.windowStart == 300)
        #expect(engine.position == 300)
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.count == 1)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 300.25)
    }

    @Test("cancelling a seek caller during a delayed restart still installs the replacement")
    func cancelledSeekCallerDuringRestartDoesNotOrphanLoading() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-caller-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        service.startResults = [.success(hlsSession(id: "hls-caller-next", startSeconds: 300))]
        let startGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = startGate
        let seek = Task { await engine.seek(toContentSeconds: 300) }
        await startGate.waitUntilSuspended()
        #expect(engine.phase == .loading)
        #expect(engine.sourceKind == nil)

        seek.cancel()
        startGate.resume()
        await seek.value

        #expect(engine.currentSessionId == "hls-caller-next")
        #expect(engine.sourceKind == .hls)
        #expect(engine.position == 300)
        #expect(service.startCalls.map(\.startSeconds) == [0, 300])
        #expect(service.endCalls.map(\.sessionId) == ["hls-caller-seed"])
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 300.25)
    }

    @Test("cancelling a seek caller during a failed restart surfaces retry instead of loading")
    func cancelledSeekCallerDuringFailedRestartSurfacesFailure() async throws {
        let (engine, player, service) = makeEngine()
        try await startHLS(
            engine,
            resume: 0,
            session: hlsSession(id: "hls-fail-caller-seed", startSeconds: 0),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...30
        let failure = MarinerError.server(status: 503, code: nil, message: "busy")
        service.startResults = [.failure(failure)]
        let startGate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = startGate
        let seek = Task { await engine.seek(toContentSeconds: 300) }
        await startGate.waitUntilSuspended()

        seek.cancel()
        startGate.resume()
        await seek.value

        #expect(engine.phase.failureMessage == failure.localizedDescription)
        #expect(engine.sourceKind == nil)
        #expect(engine.currentSessionId == nil)
        service.startResults = [.success(hlsSession(id: "hls-fail-caller-retry", startSeconds: 300))]
        try await engine.retryWithFreshHLS()
        #expect(engine.currentSessionId == "hls-fail-caller-retry")
        #expect(engine.position == 300)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
    }

    @Test("queuing a seek to content zero during an in-flight initial seek lands at zero")
    func initialSeekQueueZeroTarget() async throws {
        let directURL = URL(string: "http://mariner.test/direct/m1")!
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 60,
            knownDuration: 600,
            volume: nil
        )
        let gate = PlaybackSuspension()
        player.seekSuspension = gate
        let ready = Task { await engine.handle(.itemStatus(.readyToPlay, message: nil)) }
        await gate.waitUntilSuspended()

        await engine.seek(toContentSeconds: 0)
        #expect(engine.position == 0)
        gate.resume()
        await ready.value

        #expect(player.seekCalls == [60])
        #expect(player.seekNowCalls == [0])
        #expect(engine.position == 0)
        #expect(engine.phase == .ready)
        await engine.handle(.timeMoved(60.25))
        #expect(engine.position == 0)
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == 0.25)
    }

    @Test(
        "HLS targets just before windowStart re-anchor instead of seeking natively to zero",
        arguments: [59.99, 59.9, 59.75, 59.0]
    )
    func smallBackwardTargetBeforeWindowStartReanchors(target: Double) async throws {
        let (engine, player, service) = makeEngine()
        let tag = String(target).replacingOccurrences(of: ".", with: "_")
        try await startHLS(
            engine,
            resume: 60,
            session: hlsSession(id: "hls-before-seed-\(tag)", startSeconds: 60),
            service: service,
            player: player
        )
        player.seekablePlayerSeconds = 0...540
        service.startResults = [
            .success(hlsSession(id: "hls-before-anchor-\(tag)", startSeconds: target)),
        ]

        await engine.seek(toContentSeconds: target)

        #expect(player.seekCalls.isEmpty)
        #expect(service.startCalls.map(\.startSeconds) == [60, target])
        #expect(service.endCalls.map(\.sessionId) == ["hls-before-seed-\(tag)"])
        #expect(engine.windowStart == target)
        #expect(engine.position == target)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(0.25))
        #expect(engine.position == target + 0.25)
    }

    @Test("party seeks stay local to the room timeline without ending the shared session")
    func partySeekDoesNotRestartSharedSession() async throws {
        let (engine, player, service) = makeEngine()
        let session = fakePartySession(id: "party-seek-session", startSeconds: 60)
        let transport = fakePartyTransport(playing: true, positionSeconds: 180, session: session)
        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: session,
            transport: transport,
            duration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        player.seekablePlayerSeconds = 0...10

        await engine.seek(toContentSeconds: 200)

        #expect(player.seekCalls == [120, 140])
        #expect(engine.position == 200)
        #expect(service.startCalls.isEmpty)
        #expect(service.endCalls.isEmpty)
        #expect(engine.currentSessionId == "party-seek-session")
    }
}
