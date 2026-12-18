import Foundation
import Testing
@testable import MarinerKit

@Suite("Solo playback rate")
@MainActor
struct PlaybackRateTests {
    private func makeEngine(
        recordsProgress: Bool = true
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: recordsProgress,
            clientSessionId: "client-rate"
        )
        return (engine, player, service)
    }

    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    @Test("solo playback rate applies to direct playback and survives pause, play and seek")
    func directPlaybackRateLifecycle() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
        #expect(engine.supportsPlaybackRate)
        #expect(engine.setPlaybackRate(1.5))
        #expect(engine.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        #expect(player.setRateCalls.last == 1.5)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playedRates.last == 1.5)

        var presentationChanges = 0
        engine.onPresentationChanged = { presentationChanges += 1 }
        #expect(engine.setPlaybackRate(1.25))
        #expect(presentationChanges == 1)
        #expect(engine.setPlaybackRate(1.25))
        #expect(presentationChanges == 1)
        for invalid in [0, -1, 0.49, 2.01, .nan, .infinity] {
            #expect(!engine.setPlaybackRate(invalid))
        }
        #expect(engine.playbackRate == 1.25)

        await engine.handle(.timeControl(.playing))
        engine.pause()
        await engine.handle(.timeControl(.paused))
        #expect(!engine.isPlaying)
        engine.play()
        #expect(player.playedRates.last == 1.25)

        await engine.seek(toContentSeconds: 120)
        #expect(player.seekCalls == [120])
        #expect(engine.playbackRate == 1.25)
        #expect(player.preferredRate == 1.25)
        let beforeRateChange = presentationChanges
        #expect(engine.setPlaybackRate(0.75))
        #expect(engine.playbackRate == 0.75)
        #expect(player.preferredRate == 0.75)
        #expect(presentationChanges == beforeRateChange + 1)

        let teardown = engine.tearDown()
        await teardown?.value
        #expect(!engine.supportsPlaybackRate)
    }

    @Test("HLS chapter seek restart preserves the selected solo rate and window mapping")
    func hlsPlaybackRateWindowRestart() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: false)
        let first = HlsSession(
            sessionId: "hls-rate-1",
            masterPlaylistUrl: "/api/v1/hls/hls-rate-1/master.m3u8",
            durationSeconds: 600,
            startSeconds: 60
        )
        let second = HlsSession(
            sessionId: "hls-rate-2",
            masterPlaylistUrl: "/api/v1/hls/hls-rate-2/master.m3u8",
            durationSeconds: 600,
            startSeconds: 45
        )
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(itemId: "m1", resume: 60, knownDuration: 600, volume: nil)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.setPlaybackRate(1.5))

        await engine.seek(toContentSeconds: 150)
        #expect(player.seekCalls == [90])
        #expect(engine.position == 150)
        #expect(engine.playbackRate == 1.5)

        await engine.seek(toContentSeconds: 45)
        #expect(service.endCalls.map(\.sessionId) == ["hls-rate-1"])
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 45)
        #expect(engine.windowStart == 45)
        #expect(engine.currentSessionId == "hls-rate-2")
        #expect(engine.position == 45)
        #expect(engine.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playedRates == [1, 1.5])
        #expect(engine.position == 45)
        #expect(engine.timebase.contentTime(fromPlayerSeconds: 0) == 45)
    }

    @Test("offline speed changes stay local and survive reload without server work")
    func offlinePlaybackRate() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: true)
        let localURL = URL(fileURLWithPath: "/tmp/offline.m4v")
        player.assetDuration = 120

        await engine.prepareForLoad(itemId: "offline-rate-1")
        await engine.startOffline(url: localURL, volume: nil)
        #expect(engine.supportsPlaybackRate)
        #expect(engine.setPlaybackRate(0.75))
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playedRates.last == 0.75)

        await engine.handle(.timeMoved(10))
        await engine.seek(toContentSeconds: 30)
        #expect(player.seekCalls == [30])
        #expect(engine.playbackRate == 0.75)

        await engine.prepareForLoad(itemId: "offline-rate-2")
        await engine.startOffline(url: localURL, volume: nil)
        #expect(engine.playbackRate == 0.75)
        #expect(player.preferredRate == 0.75)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playedRates.last == 0.75)

        await engine.tearDown()?.value
        #expect(service.savedStates.isEmpty)
        #expect(service.streamRequests.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.waitPaths.isEmpty)
        #expect(service.endCalls.isEmpty)
        #expect(service.mediaRequestURLs.isEmpty)
    }

    @Test("party playback rejects solo speed choices and stays at normal rate")
    func partyPlaybackRate() async throws {
        let (engine, player, _) = makeEngine(recordsProgress: false)
        let session = fakePartySession(id: "party-rate", startSeconds: 60)
        let transport = fakePartyTransport(playing: true, positionSeconds: 180, session: session)
        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: session,
            transport: transport,
            duration: 600,
            volume: nil
        )
        #expect(engine.sourceKind == .party)
        #expect(!engine.supportsPlaybackRate)
        #expect(!engine.setPlaybackRate(2))
        #expect(engine.playbackRate == 1)
        #expect(player.preferredRate == 1)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playedRates.last == 1)
        await engine.handle(.timeMoved(120))
        #expect(engine.position == 180)
        #expect(engine.timebase.contentTime(fromPlayerSeconds: 120) == 180)
        #expect(engine.playbackRate == 1)
    }

    @Test("attaching a party resets any prior solo playback rate")
    func partyAttachResetsSoloRate() async throws {
        let (engine, player, service) = makeEngine(recordsProgress: false)
        service.streamURLResult = directURL
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        #expect(engine.setPlaybackRate(1.5))
        #expect(player.preferredRate == 1.5)

        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: fakePartySession(id: "party-reset", startSeconds: 60),
            transport: fakePartyTransport(
                playing: true,
                positionSeconds: 120,
                session: fakePartySession(id: "party-reset", startSeconds: 60)
            ),
            duration: 600,
            volume: nil
        )
        #expect(engine.playbackRate == 1)
        #expect(player.preferredRate == 1)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playedRates.last == 1)
    }

    @Test("players without native rate support do not advertise speed")
    func unsupportedPlayerDoesNotAdvertiseSpeed() async throws {
        let player = UnsupportedRatePlayer()
        let service = FakePlaybackService()
        service.streamURLResult = directURL
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "legacy-player"
        )
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        #expect(!engine.supportsPlaybackRate)
        #expect(!engine.setPlaybackRate(1.5))
        #expect(engine.playbackRate == 1)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.playCalls == 1)
        #expect(player.setRateCalls == 0)
        #expect(engine.position == 0)
    }
}

@MainActor
private final class UnsupportedRatePlayer: PlaybackPlayer {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var currentTimeSeconds: Double = 0
    var itemDurationSeconds: Double = 0
    var hasItem = false
    var isExternalPlaybackAllowed = false
    var playCalls = 0
    var setRateCalls = 0

    func install(url: URL, headers: [String: String]) {
        hasItem = true
    }

    func clearItem() {
        hasItem = false
    }

    func play() {
        playCalls += 1
    }

    func pause() {}

    func seek(toSeconds seconds: Double) async {
        currentTimeSeconds = seconds
    }

    func seekNow(toSeconds seconds: Double) {
        currentTimeSeconds = seconds
    }

    func setVolume(_ volume: Float) {}

    func setPlaybackRate(_ rate: Double) {
        setRateCalls += 1
    }

    func assetDurationSeconds(for url: URL) async -> Double? { nil }
}
