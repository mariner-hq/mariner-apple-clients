import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback lifecycle races")
@MainActor
struct PlaybackLifecycleTests {
    private let player = FakePlaybackPlayer()
    private let service = FakePlaybackService()
    private let session = HlsSession(
        sessionId: "shared", masterPlaylistUrl: "/master.m3u8", durationSeconds: 300, startSeconds: 60
    )

    private func prepare() async -> PlaybackEngine {
        service.streamURLResult = URL(string: "https://mariner.test/direct")
        service.startResults = [.success(session)]
        let engine = PlaybackEngine(player: player, service: service, clientSessionId: "reader")
        await engine.prepareForLoad(itemId: "one")
        return engine
    }

    private func startHLS(_ engine: PlaybackEngine) async throws {
        try await engine.startHls(itemId: "one", resume: 60, knownDuration: 300, volume: nil)
    }

    @Test("late HLS creation after close or cancellation releases exactly its own registration",
          arguments: [true, false])
    func lateStart(close: Bool) async throws {
        let engine = await prepare()
        let gate = PlaybackSuspension()
        service.startSuspension = gate
        let start = Task { try await startHLS(engine) }
        await gate.waitUntilSuspended()
        if close { engine.tearDown() } else { start.cancel() }
        gate.resume()
        try await start.value
        await engine.tearDown()?.value
        #expect(service.endCalls.map(\.sessionId) == ["shared"])
        #expect(service.endCalls.map(\.clientSessionId) == ["reader"])
        #expect(service.waitPaths.isEmpty)
        #expect(engine.currentSessionId == nil)
        #expect(engine.position == 0)
        #expect(player.installed.isEmpty)
    }

    @Test("overlapping readers for the same shared session use independent registrations")
    func replacement() async throws {
        let engine = await prepare()
        let gate = PlaybackSuspension()
        service.startSuspension = gate
        let start = Task { try await startHLS(engine) }
        await gate.waitUntilSuspended()
        let replacement = FakePlaybackService()
        replacement.startResults = [.success(session)]
        await engine.prepareForLoad(itemId: "one")
        engine.configure(service: replacement)
        try await startHLS(engine)
        gate.resume()
        try await start.value
        #expect(engine.currentSessionId == "shared")
        #expect(player.installed.count == 1)
        #expect(service.endCalls.map(\.clientSessionId) == ["reader"])
        #expect(replacement.endCalls.isEmpty)
        await engine.tearDown()?.value
        let id = try #require(replacement.startCalls.first?.clientSessionId)
        #expect(id != "reader")
        #expect(replacement.endCalls.map(\.clientSessionId) == [id])
    }

    @Test("late playlist failure cannot fail replacement playback or double release")
    func latePlaylist() async throws {
        let engine = await prepare()
        let gate = PlaybackSuspension()
        service.playlistSuspension = gate
        let start = Task { try await startHLS(engine) }
        await gate.waitUntilSuspended()
        await engine.prepareForLoad(itemId: "two")
        try await engine.startDirect(itemId: "two", resume: 2, knownDuration: 20, volume: nil)
        service.waitError = MarinerError.unauthorized
        gate.resume()
        try await start.value
        #expect(engine.sourceKind == .direct)
        #expect(engine.position == 2)
        #expect(!engine.authExpired)
        #expect(service.endCalls.map(\.sessionId) == ["shared"])
    }

    @Test("replacement while ending a seek window cancels the restart")
    func suspendedRestart() async throws {
        let engine = await prepare()
        try await startHLS(engine)
        let gate = PlaybackSuspension()
        service.endSuspension = gate
        let seek = Task { await engine.seek(toContentSeconds: 20) }
        await gate.waitUntilSuspended()
        await engine.prepareForLoad(itemId: "two")
        try await engine.startDirect(itemId: "two", resume: 0, knownDuration: 50, volume: nil)
        gate.resume()
        await seek.value
        #expect(service.startCalls.count == 1)
        #expect(engine.sourceKind == .direct)
        #expect(engine.phase == .loading)
    }

    @Test("old readiness seek and queued item callbacks cannot play or finish the next item")
    func staleReady() async throws {
        let engine = await prepare()
        try await engine.startDirect(itemId: "one", resume: 30, knownDuration: 100, volume: nil)
        let oldHandler = try #require(player.eventHandler)
        let gate = PlaybackSuspension()
        player.seekSuspension = gate
        let ready = Task { await engine.handle(.itemStatus(.readyToPlay, message: nil)) }
        await gate.waitUntilSuspended()
        await engine.prepareForLoad(itemId: "two")
        try await engine.startDirect(itemId: "two", resume: 0, knownDuration: 200, volume: nil)
        oldHandler(.reachedEnd)
        oldHandler(.playbackFailed(message: "old item"))
        gate.resume()
        await ready.value
        #expect(player.playCalls == 0)
        #expect(engine.phase == .loading)
        #expect(engine.position == 0)
    }

    @Test("a late duration lookup cannot replace the next source")
    func lateOffline() async throws {
        let engine = await prepare()
        let gate = PlaybackSuspension()
        player.durationSuspension = gate
        player.assetDuration = 600
        let offline = Task { await engine.startOffline(url: URL(fileURLWithPath: "/movie"), volume: nil) }
        await gate.waitUntilSuspended()
        await engine.prepareForLoad(itemId: "two")
        try await engine.startDirect(itemId: "two", resume: 0, knownDuration: 50, volume: nil)
        gate.resume()
        await offline.value
        #expect(engine.duration == 50)
        #expect(engine.sourceKind == .direct)
        #expect(player.installed.count == 1)
    }

    @Test("interruption resume requires current play intent and system permission")
    func interruptions() async throws {
        let engine = await prepare()
        try await startHLS(engine)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        engine.pause()
        engine.beginInterruption()
        engine.endInterruption(shouldResume: true)
        #expect(player.playCalls == 1)
        engine.play()
        engine.beginInterruption()
        engine.pause()
        engine.endInterruption(shouldResume: true)
        #expect(player.playCalls == 2)
        engine.play()
        engine.beginInterruption()
        engine.endInterruption(shouldResume: false)
        #expect(player.playCalls == 3)
        engine.play()
        engine.beginInterruption()
        engine.endInterruption(shouldResume: true)
        engine.endInterruption(shouldResume: true)
        #expect(player.playCalls == 5)
    }

    @Test("party snapshots during attach and interruption override earlier intent")
    func partyIntent() async throws {
        let engine = await prepare()
        let gate = PlaybackSuspension()
        service.playlistSuspension = gate
        let attach = Task {
            try await engine.attachParty(
                session: fakePartySession(), transport: fakePartyTransport(), duration: 600, volume: nil
            )
        }
        await gate.waitUntilSuspended()
        engine.setAuthoritativePosition(190, playing: false)
        gate.resume()
        try await attach.value
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls == [130])
        #expect(player.playCalls == 0)
        engine.beginInterruption()
        engine.setLocalPlayback(true)
        #expect(player.playCalls == 0)
        engine.setAuthoritativePosition(200, playing: false)
        engine.endInterruption(shouldResume: true)
        #expect(player.playCalls == 0)
        engine.endRoom()
        #expect(!player.hasItem)
        #expect(service.endCalls.isEmpty)
    }

    @Test("teardown drains progress after the in-flight tick")
    func finalOrdering() async throws {
        let engine = await prepare()
        try await engine.startDirect(itemId: "one", resume: 0, knownDuration: 100, volume: nil)
        let gate = PlaybackSuspension()
        service.saveSuspension = gate
        let tick = Task { await engine.handle(.timeMoved(12)) }
        await gate.waitUntilSuspended()
        service.saveSuspension = nil
        await engine.seek(toContentSeconds: 38)
        let cleanup = try #require(engine.tearDown())
        #expect(service.savedStates.map(\.position) == [12])
        gate.resume()
        await cleanup.value
        await tick.value
        #expect(service.savedStates.map(\.position) == [12, 38])
    }

    @Test("end ignores trailing ticks and close retries only failed completion writes",
          arguments: [true, false])
    func closeAfterEnd(fail: Bool) async throws {
        let engine = await prepare()
        try await engine.startDirect(itemId: "one", resume: 0, knownDuration: 100, volume: nil)
        if fail { service.saveError = MarinerError.transport("offline") }
        await engine.handle(.reachedEnd)
        service.saveError = nil
        await engine.handle(.timeMoved(75))
        await engine.tearDown()?.value
        #expect(service.savedStates.map(\.position) == (fail ? [100, 100] : [100]))
    }

    @Test("a room ending during attachment invalidates the borrowed playlist")
    func roomEndedDuringAttachment() async throws {
        let engine = await prepare()
        let gate = PlaybackSuspension()
        service.playlistSuspension = gate
        let attach = Task {
            try await engine.attachParty(
                session: fakePartySession(), transport: fakePartyTransport(), duration: 600, volume: nil
            )
        }
        await gate.waitUntilSuspended()
        engine.endRoom()
        gate.resume()
        try await attach.value
        #expect(engine.phase == .ended)
        #expect(engine.currentSessionId == nil)
        #expect(player.installed.isEmpty)
        #expect(service.endCalls.isEmpty)
    }
}
