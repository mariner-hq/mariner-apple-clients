import Foundation
import Testing
@testable import MarinerKit

@MainActor
private final class BurnFakeSubtitleSource: SubtitleFetching {
    var subtitlesResult: Result<[SubtitleTrack], Error> = .success([])
    var vttByTrack: [String: String] = [:]
    var vttErrors: [String: Error] = [:]
    var vttSuspensions: [String: PlaybackSuspension] = [:]
    var subtitlesRequests: [String] = []
    var vttRequests: [String] = []

    func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        subtitlesRequests.append(itemId)
        return try subtitlesResult.get()
    }

    func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        vttRequests.append(trackId)
        await vttSuspensions[trackId]?.suspend()
        if let error = vttErrors[trackId] { throw error }
        return vttByTrack[trackId] ?? ""
    }
}

private func burnSubtitleTrack(
    id: String,
    itemId: String = "m1",
    language: String? = "en",
    format: String = "hdmv_pgs_subtitle",
    servable: Bool = false,
    burnable: Bool = true,
    forced: Bool = false,
    isDefault: Bool = false,
    title: String? = nil
) -> SubtitleTrack {
    SubtitleTrack(
        id: id,
        mediaItemId: itemId,
        format: format,
        source: "embedded",
        servable: servable,
        burnable: burnable,
        forced: forced,
        isDefault: isDefault,
        language: language,
        title: title,
        trackIndex: nil
    )
}

private func burnTextTrack(
    id: String,
    language: String? = "en",
    forced: Bool = false,
    isDefault: Bool = true
) -> SubtitleTrack {
    SubtitleTrack(
        id: id,
        mediaItemId: "m1",
        format: "vtt",
        source: "embedded",
        servable: true,
        burnable: false,
        forced: forced,
        isDefault: isDefault,
        language: language,
        title: nil,
        trackIndex: nil
    )
}

private func burnVTT(_ cues: [(String, String, String)]) -> String {
    var lines = ["WEBVTT", ""]
    for cue in cues {
        lines.append("\(cue.0) --> \(cue.1)")
        lines.append(cue.2)
        lines.append("")
    }
    return lines.joined(separator: "\n")
}

private func burnHlsSession(
    id: String,
    startSeconds: Double,
    tiers: [String] = ["1080p", "720p", "480p"],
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

@MainActor
private final class BurnHarness {
    let player = FakePlaybackPlayer()
    let service = FakePlaybackService()
    let engine: PlaybackEngine
    let session: PlayerSubtitleSession
    let source = BurnFakeSubtitleSource()
    let controller: SubtitleBurnInController

    init(
        tracks: [SubtitleTrack],
        vtt: [String: String] = [:],
        preference: SubtitleSelectionPreference = SubtitleSelectionPreference(),
        initialStartSeconds: Double = 0,
        play: Bool = true
    ) async throws {
        let session = PlayerSubtitleSession()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-initial"
        )
        let controller = SubtitleBurnInController(engine: engine, session: session)
        self.session = session
        self.engine = engine
        self.controller = controller
        source.subtitlesResult = .success(tracks)
        source.vttByTrack = vtt
        service.startResults = [
            .success(burnHlsSession(id: "hls-start", startSeconds: initialStartSeconds)),
        ]
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(
            itemId: "m1",
            resume: initialStartSeconds,
            knownDuration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        if play {
            await engine.handle(.timeControl(.playing))
        }
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: preference
        )
        session.allowsImageBurnInSelection = engine.sourceKind == .hls
    }

    func move(to seconds: Double) async {
        await engine.handle(.timeMoved(seconds))
        session.updatePosition(engine.position)
    }
}

@Suite("Subtitle burn-in verification rules")
@MainActor
struct SubtitleBurnInRuleTests {
    @Test("only an explicit verified burnable bitmap track of the current item is burnable")
    func verifiedBurnableImageTrack() {
        let pgs = burnSubtitleTrack(id: "pgs")
        let text = burnTextTrack(id: "text")
        let nonBurnableImage = burnSubtitleTrack(id: "dvd", burnable: false)
        let otherItem = burnSubtitleTrack(id: "other", itemId: "m2")
        let emptyID = burnSubtitleTrack(id: "   ")
        let servableBurnable = SubtitleTrack(
            id: "mixed",
            mediaItemId: "m1",
            format: "srt",
            source: "embedded",
            servable: true,
            burnable: true
        )
        let tracks = [pgs, text, nonBurnableImage, otherItem, emptyID, servableBurnable]

        #expect(SubtitleSelection.isVerifiedBurnableImageTrack(pgs, itemID: "m1"))
        #expect(!SubtitleSelection.isVerifiedBurnableImageTrack(text, itemID: "m1"))
        #expect(!SubtitleSelection.isVerifiedBurnableImageTrack(nonBurnableImage, itemID: "m1"))
        #expect(!SubtitleSelection.isVerifiedBurnableImageTrack(otherItem, itemID: "m1"))
        #expect(!SubtitleSelection.isVerifiedBurnableImageTrack(emptyID, itemID: "m1"))
        #expect(!SubtitleSelection.isVerifiedBurnableImageTrack(servableBurnable, itemID: "m1"))
        #expect(!SubtitleSelection.isVerifiedBurnableImageTrack(pgs, itemID: " "))

        #expect(SubtitleSelection.verifiedBurnTrackID(selectedID: "pgs", in: tracks, itemID: "m1") == "pgs")
        #expect(SubtitleSelection.verifiedBurnTrackID(selectedID: "text", in: tracks, itemID: "m1") == nil)
        #expect(SubtitleSelection.verifiedBurnTrackID(selectedID: "dvd", in: tracks, itemID: "m1") == nil)
        #expect(SubtitleSelection.verifiedBurnTrackID(selectedID: "other", in: tracks, itemID: "m1") == nil)
        #expect(SubtitleSelection.verifiedBurnTrackID(selectedID: "missing", in: tracks, itemID: "m1") == nil)
        #expect(SubtitleSelection.verifiedBurnTrackID(selectedID: nil, in: tracks, itemID: "m1") == nil)
    }

    @Test("automatic selection never chooses an image track")
    func autoSelectionSkipsBurnableImage() async {
        let session = PlayerSubtitleSession()
        let source = BurnFakeSubtitleSource()
        source.subtitlesResult = .success([
            burnSubtitleTrack(id: "pgs", isDefault: true),
        ])
        session.reset(itemID: "m1")
        session.allowsImageBurnInSelection = true
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(session.selectedSubtitleId == nil)
        #expect(session.activeSubtitleText == nil)
        #expect(source.vttRequests.isEmpty)
    }

    @Test("image selection is explicit, HLS-only and clears text without fetching bounds")
    func explicitImageSelectionAndNoTextOverlay() async {
        let source = BurnFakeSubtitleSource()
        let text = burnTextTrack(id: "en", isDefault: true)
        let forced = burnTextTrack(id: "forced", language: "fr", forced: true, isDefault: false)
        let pgs = burnSubtitleTrack(id: "pgs")
        let wrongItem = burnSubtitleTrack(id: "wrong-item", itemId: "m2")
        source.subtitlesResult = .success([text, forced, pgs, wrongItem])
        source.vttByTrack["en"] = burnVTT([("00:01.000", "00:10.000", "Text")])
        source.vttByTrack["forced"] = burnVTT([("00:01.000", "00:10.000", "Forced")])
        let session = PlayerSubtitleSession()
        session.reset(itemID: "m1")

        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(preferredLanguage: "en")
        )
        session.updatePosition(2)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.activeSubtitleText == "Text")

        #expect(await session.selectSubtitle("pgs", using: source) == .stale)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.activeSubtitleText == "Text")

        session.allowsImageBurnInSelection = true
        #expect(await session.selectSubtitle("wrong-item", using: source) == .stale)
        #expect(await session.selectSubtitle("pgs", using: source) == .loaded)
        #expect(session.selectedSubtitleId == "pgs")
        #expect(session.effectiveSubtitleTrack == nil)
        #expect(session.activeSubtitleText == nil)
        #expect(!session.showsForcedTrackWhileOff)
        #expect(session.cueLoadState == .idle)
        #expect(source.vttRequests == ["en"])
        session.updatePosition(3)
        #expect(session.activeSubtitleText == nil)
        #expect(source.vttRequests == ["en"])

        #expect(await session.selectSubtitle("en", using: source) == .loaded)
        #expect(session.activeSubtitleText == "Text")
        #expect(source.vttRequests == ["en", "en"])

        #expect(await session.selectSubtitle(nil, using: source) == .loaded)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(source.vttRequests.contains("forced"))
    }
}

@Suite("Solo HLS burn-in reader lifecycle")
@MainActor
struct PlaybackBurnInEngineTests {
    private func makeEngine(
        clientSessionId: String = "client-initial"
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: clientSessionId
        )
        return (engine, player, service)
    }

    private func startInitialHls(
        _ engine: PlaybackEngine,
        _ service: FakePlaybackService,
        sessionId: String = "hls-1",
        startSeconds: Double = 0
    ) async throws {
        service.startResults = [
            .success(burnHlsSession(id: sessionId, startSeconds: startSeconds)),
        ]
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startHls(
            itemId: "m1",
            resume: startSeconds,
            knownDuration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
    }

    @Test("burn request remints at the current content position and keeps play state, rate, quality and duration")
    func burnRemintPreservesPlayback() async throws {
        let (engine, player, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        #expect(engine.setPlaybackRate(1.5))
        let cap720 = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["1080p", "720p", "480p"])
                .first { $0.tierName == "720p" }
        )
        #expect(engine.setQualityCap(cap720))
        service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
        ]

        let outcome = await engine.switchBurnSubtitle(to: "pgs")

        #expect(outcome == .applied)
        #expect(engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(service.endCalls.map(\.sessionId) == ["hls-1"])
        #expect(service.endCalls.first?.clientSessionId == "client-initial")
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 42)
        #expect(service.startCalls.last?.subtitleTrackId == "pgs")
        #expect(service.startCalls.last?.clientSessionId != "client-initial")
        #expect(engine.currentSessionId == "hls-burn")
        #expect(engine.windowStart == 42)
        #expect(engine.position == 42)
        #expect(engine.duration == 600)
        #expect(engine.phase == .loading)
        #expect(engine.selectedQualityCap == cap720)
        #expect(player.lastQualityPreference == cap720)
        #expect(engine.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        #expect(
            player.installed.last?.url.absoluteString
                == "http://mariner.test/api/v1/hls/hls-burn/master.m3u8"
        )
        let playsBeforeReady = player.playCalls

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == playsBeforeReady + 1)
        #expect(engine.position == 42)
    }

    @Test("paused playback stays paused across a burn re-mint")
    func burnRemintPreservesPausedState() async throws {
        let (engine, player, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        engine.pause()
        await engine.handle(.timeControl(.paused))
        let playsBefore = player.playCalls
        service.startResults = [
            .success(burnHlsSession(id: "hls-paused", startSeconds: 42)),
        ]

        let outcome = await engine.switchBurnSubtitle(to: "pgs")

        #expect(outcome == .applied)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == playsBefore)
        #expect(engine.position == 42)
    }

    @Test("burn re-mint anchors one second before the end at most")
    func burnAnchorCapsAtEndRunway() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(599.8))
        service.startResults = [
            .success(burnHlsSession(id: "hls-capped", startSeconds: 599)),
        ]

        #expect(await engine.switchBurnSubtitle(to: "pgs") == .applied)

        #expect(service.startCalls.last?.startSeconds == 599)
        #expect(engine.windowStart == 599)
        #expect(engine.position == 599)
    }

    @Test("clearing burn omits subtitle_track_id with a fresh client session")
    func clearingBurnUsesFreshSessionWithoutTrack() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-clear", startSeconds: 42)),
        ]

        #expect(await engine.switchBurnSubtitle(to: "pgs") == .applied)
        let burnClientId = try #require(service.startCalls.last?.clientSessionId)
        #expect(await engine.switchBurnSubtitle(to: nil) == .applied)

        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(engine.currentSessionId == "hls-clear")
        #expect(service.startCalls.count == 3)
        #expect(service.startCalls.last?.subtitleTrackId == nil)
        #expect(service.startCalls.last?.clientSessionId != burnClientId)
        #expect(Set(service.startCalls.map(\.clientSessionId)).count == 3)
        #expect(service.endCalls.map(\.sessionId) == ["hls-1", "hls-burn"])
    }

    @Test("backward HLS seek preserves an active burn request")
    func backwardSeekPreservesBurn() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service, sessionId: "hls-first", startSeconds: 60)
        await engine.handle(.timeMoved(0))
        service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 60)),
            .success(burnHlsSession(id: "hls-seek", startSeconds: 20)),
        ]
        #expect(await engine.switchBurnSubtitle(to: "pgs") == .applied)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.position == 60)

        await engine.seek(toContentSeconds: 20)

        #expect(service.startCalls.count == 3)
        #expect(service.startCalls.last?.startSeconds == 20)
        #expect(service.startCalls.last?.subtitleTrackId == "pgs")
        #expect(engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(engine.currentSessionId == "hls-seek")
        #expect(engine.windowStart == 20)
        #expect(engine.position == 20)
    }

    @Test("failed burn request recovers the previous stream and keeps playback alive")
    func failedBurnRecoversUnburned() async throws {
        let (engine, player, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        #expect(engine.setPlaybackRate(1.5))
        let cap720 = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["1080p", "720p", "480p"])
                .first { $0.tierName == "720p" }
        )
        #expect(engine.setQualityCap(cap720))
        let playsBefore = player.playCalls
        service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .success(burnHlsSession(id: "hls-recovered", startSeconds: 42)),
        ]

        let outcome = await engine.switchBurnSubtitle(to: "pgs")

        guard case let .failedRecovered(message) = outcome else {
            Issue.record("expected recovered burn failure, got \(outcome)")
            return
        }
        #expect(!message.isEmpty)
        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(engine.sourceKind == .hls)
        #expect(engine.currentSessionId == "hls-recovered")
        #expect(engine.phase == .loading)
        #expect(service.startCalls.count == 3)
        #expect(service.startCalls[1].subtitleTrackId == "pgs")
        #expect(service.startCalls[1].startSeconds == 42)
        #expect(service.startCalls[2].subtitleTrackId == nil)
        #expect(service.startCalls[2].startSeconds == 42)
        #expect(Set(service.startCalls.map(\.clientSessionId)).count == 3)
        #expect(service.endCalls.map(\.sessionId) == ["hls-1"])
        #expect(engine.selectedQualityCap == cap720)
        #expect(player.lastQualityPreference == cap720)
        #expect(engine.playbackRate == 1.5)
        #expect(engine.duration == 600)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.phase == .ready)
        #expect(player.playCalls == playsBefore + 1)
        #expect(engine.position == 42)
    }

    @Test("failed burn switch between image tracks recovers the previous burn")
    func failedBurnSwitchRecoversPreviousBurn() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        service.startResults = [
            .success(burnHlsSession(id: "hls-pgs", startSeconds: 42)),
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .success(burnHlsSession(id: "hls-pgs-recovered", startSeconds: 42)),
        ]
        #expect(await engine.switchBurnSubtitle(to: "pgs") == .applied)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        let outcome = await engine.switchBurnSubtitle(to: "dvd")

        guard case .failedRecovered = outcome else {
            Issue.record("expected recovered burn failure, got \(outcome)")
            return
        }
        #expect(engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(engine.currentSessionId == "hls-pgs-recovered")
        #expect(service.startCalls.count == 4)
        #expect(service.startCalls[2].subtitleTrackId == "dvd")
        #expect(service.startCalls[3].subtitleTrackId == "pgs")
    }

    @Test("unauthorized burn failure marks the session expired without recovery")
    func unauthorizedBurnFailure() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        service.startResults = [.failure(MarinerError.unauthorized)]

        let outcome = await engine.switchBurnSubtitle(to: "pgs")

        #expect(outcome == .unauthorized)
        #expect(engine.authExpired)
        #expect(engine.phase.failureMessage == MarinerError.unauthorized.localizedDescription)
        #expect(service.startCalls.count == 2)
        #expect(service.endCalls.map(\.sessionId) == ["hls-1"])
        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(engine.currentSessionId == nil)
    }

    @Test("failed recovery surfaces a terminal playback failure")
    func failedRecoveryFailsPlayback() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .failure(MarinerError.server(status: 503, code: nil, message: "busy")),
        ]

        let outcome = await engine.switchBurnSubtitle(to: "pgs")

        guard case let .failed(message) = outcome else {
            Issue.record("expected terminal failure, got \(outcome)")
            return
        }
        #expect(!message.isEmpty)
        #expect(engine.phase.failureMessage == message)
        #expect(!engine.authExpired)
        #expect(service.startCalls.count == 3)
    }

    @Test("overlapping burn switches let the newest win and release stale readers")
    func overlappingBurnSwitchesSupersede() async throws {
        let (engine, _, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        let gate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = gate
        service.startResults = [
            .success(burnHlsSession(id: "hls-pgs", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-dvd", startSeconds: 42)),
        ]

        let first = Task { await engine.switchBurnSubtitle(to: "pgs") }
        await gate.waitUntilSuspended()
        let second = Task { await engine.switchBurnSubtitle(to: "dvd") }
        let secondOutcome = await second.value
        gate.resume()
        let firstOutcome = await first.value

        #expect(firstOutcome == .superseded)
        #expect(secondOutcome == .applied)
        #expect(engine.requestedBurnSubtitleTrackId == "dvd")
        #expect(engine.currentSessionId == "hls-dvd")
        #expect(service.startCalls.count == 3)
        #expect(service.startCalls[1].subtitleTrackId == "pgs")
        #expect(service.startCalls[2].subtitleTrackId == "dvd")
        let firstClientId = try #require(service.startCalls.dropFirst().first?.clientSessionId)
        let secondClientId = try #require(service.startCalls.last?.clientSessionId)
        #expect(firstClientId != secondClientId)
        #expect(
            service.endCalls.contains {
                $0.sessionId == "hls-pgs" && $0.clientSessionId == firstClientId
            }
        )
        #expect(
            service.endCalls.contains {
                $0.sessionId == "hls-1" && $0.clientSessionId == "client-initial"
            }
        )
    }

    @Test("teardown cancels an in-flight burn switch without installing it")
    func teardownDuringBurnSwitch() async throws {
        let (engine, player, service) = makeEngine()
        try await startInitialHls(engine, service)
        await engine.handle(.timeMoved(42))
        let gate = PlaybackSuspension()
        service.startSuspensionsByCall[1] = gate
        service.startResults = [
            .success(burnHlsSession(id: "hls-late", startSeconds: 42)),
        ]
        let installedBefore = player.installed.count

        let task = Task { await engine.switchBurnSubtitle(to: "pgs") }
        await gate.waitUntilSuspended()
        let teardown = engine.tearDown()
        gate.resume()
        let outcome = await task.value
        await teardown?.value

        #expect(outcome == .superseded || outcome == .cancelled)
        #expect(engine.isTornDown)
        #expect(player.installed.count == installedBefore)
        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(service.endCalls.contains { $0.sessionId == "hls-1" })
        #expect(service.endCalls.contains { $0.sessionId == "hls-late" })
    }

    @Test("direct, offline and party playback never request burn-in")
    func nonHlsSourcesRejectBurnSwitch() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = URL(string: "http://mariner.test/direct/m1")!
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 100,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(await engine.switchBurnSubtitle(to: "pgs") == .unsupported)
        #expect(service.startCalls.isEmpty)
        #expect(engine.requestedBurnSubtitleTrackId == nil)

        await engine.prepareForLoad(itemId: "offline")
        player.assetDuration = 100
        await engine.startOffline(
            url: URL(fileURLWithPath: "/tmp/offline.m4v"),
            volume: nil
        )
        #expect(await engine.switchBurnSubtitle(to: "pgs") == .unsupported)
        #expect(service.startCalls.isEmpty)

        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: fakePartySession(id: "party-burn", startSeconds: 30),
            transport: fakePartyTransport(playing: true, positionSeconds: 60),
            duration: 600,
            volume: nil
        )
        #expect(await engine.switchBurnSubtitle(to: "pgs") == .unsupported)
        #expect(service.startCalls.isEmpty)
        #expect(engine.requestedBurnSubtitleTrackId == nil)
    }
}

@Suite("Subtitle burn-in coordination")
@MainActor
struct SubtitleBurnInCoordinatorTests {
    private let textVTT = burnVTT([("00:40.000", "00:50.000", "Keep")])

    @Test("explicit burn selection remints and reports only requested mode")
    func explicitBurnSelectionRemints() async throws {
        let forced = burnTextTrack(id: "forced", language: "fr", forced: true, isDefault: false)
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                forced,
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: [
                "en": textVTT,
                "forced": burnVTT([("00:40.000", "00:50.000", "Forced")]),
            ]
        )
        await harness.move(to: 42)
        #expect(harness.session.activeSubtitleText == "Keep")
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
        ]

        let outcome = await harness.controller.selectSubtitle(
            "pgs",
            itemID: "m1",
            using: harness.source
        )

        #expect(outcome == .loaded)
        #expect(harness.session.selectedSubtitleId == "pgs")
        #expect(harness.session.effectiveSubtitleTrack == nil)
        #expect(harness.session.activeSubtitleText == nil)
        #expect(harness.session.cueLoadState == .idle)
        #expect(!harness.session.showsForcedTrackWhileOff)
        #expect(harness.source.vttRequests == ["en"])
        #expect(harness.controller.failure == nil)
        #expect(!harness.controller.isPending)
        #expect(harness.engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(harness.engine.currentSessionId == "hls-burn")
        #expect(harness.service.startCalls.count == 2)
        #expect(harness.service.startCalls.last?.subtitleTrackId == "pgs")
        #expect(harness.service.startCalls.last?.startSeconds == 42)
        #expect(harness.service.startCalls.last?.clientSessionId != "client-initial")
        #expect(harness.service.endCalls.map(\.sessionId) == ["hls-start"])
        harness.session.updatePosition(45)
        #expect(harness.session.activeSubtitleText == nil)
        #expect(!harness.source.vttRequests.contains("forced"))
    }

    @Test("text and Off changes without an active burn never re-mint")
    func textAndOffSelectionDoNotRemintWithoutBurn() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnTextTrack(id: "fr", language: "fr", isDefault: false),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: [
                "en": textVTT,
                "fr": burnVTT([("00:40.000", "00:50.000", "Français")]),
            ]
        )
        await harness.move(to: 42)

        #expect(
            await harness.controller.selectSubtitle(
                "fr",
                itemID: "m1",
                using: harness.source
            ) == .loaded
        )
        #expect(harness.session.selectedSubtitleId == "fr")
        #expect(harness.session.activeSubtitleText == "Français")
        #expect(harness.service.startCalls.count == 1)

        #expect(
            await harness.controller.selectSubtitle(
                nil,
                itemID: "m1",
                using: harness.source
            ) == .loaded
        )
        #expect(harness.session.selectedSubtitleId == nil)
        #expect(harness.service.startCalls.count == 1)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
    }

    @Test("changing from burn to text clears the burn request")
    func burnToTextClearsBurn() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-clear", startSeconds: 42)),
        ]

        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        #expect(harness.engine.requestedBurnSubtitleTrackId == "pgs")

        let outcome = await harness.controller.selectSubtitle(
            "en",
            itemID: "m1",
            using: harness.source
        )

        #expect(outcome == .loaded)
        #expect(harness.session.selectedSubtitleId == "en")
        #expect(harness.session.activeSubtitleText == "Keep")
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.engine.currentSessionId == "hls-clear")
        #expect(harness.service.startCalls.count == 3)
        #expect(harness.service.startCalls.last?.subtitleTrackId == nil)
        #expect(harness.controller.failure == nil)
    }

    @Test("changing from burn to Off clears it and a repeated Off does not re-mint")
    func burnToOffClearsBurnOnce() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-clear", startSeconds: 42)),
        ]

        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        _ = await harness.controller.selectSubtitle(nil, itemID: "m1", using: harness.source)
        #expect(harness.session.selectedSubtitleId == nil)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.service.startCalls.count == 3)
        #expect(harness.service.startCalls.last?.subtitleTrackId == nil)

        _ = await harness.controller.selectSubtitle(nil, itemID: "m1", using: harness.source)
        #expect(harness.service.startCalls.count == 3)
    }

    @Test("failed burn recovers playback and retry reapplies the burn")
    func failedBurnRetrySucceeds() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        let playsBefore = harness.player.playCalls
        harness.service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .success(burnHlsSession(id: "hls-recovered", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-retried", startSeconds: 42)),
        ]

        let outcome = await harness.controller.selectSubtitle(
            "pgs",
            itemID: "m1",
            using: harness.source
        )

        #expect(outcome == .loaded)
        let failure = try #require(harness.controller.failure)
        #expect(failure.desiredSelectionId == "pgs")
        #expect(failure.desiredBurnTrackId == "pgs")
        #expect(failure.previousSelectionId == "en")
        #expect(!failure.message.isEmpty)
        #expect(!harness.controller.isPending)
        #expect(harness.session.selectedSubtitleId == "pgs")
        #expect(harness.session.activeSubtitleText == nil)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.engine.sourceKind == .hls)
        #expect(harness.engine.currentSessionId == "hls-recovered")
        #expect(harness.service.startCalls.count == 3)
        #expect(harness.service.startCalls[1].subtitleTrackId == "pgs")
        #expect(harness.service.startCalls[2].subtitleTrackId == nil)
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(harness.engine.phase == .ready)
        #expect(harness.player.playCalls == playsBefore + 1)

        let retryOutcome = await harness.controller.retry(itemID: "m1", using: harness.source)

        #expect(retryOutcome == .loaded)
        #expect(harness.controller.failure == nil)
        #expect(harness.session.selectedSubtitleId == "pgs")
        #expect(harness.engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(harness.engine.currentSessionId == "hls-retried")
        #expect(harness.service.startCalls.count == 4)
        #expect(harness.service.startCalls.last?.subtitleTrackId == "pgs")
        #expect(harness.service.startCalls.last?.startSeconds == 42)
    }

    @Test("revert after a failed burn restores the previous text and cues")
    func failedBurnRevertRestoresText() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .success(burnHlsSession(id: "hls-recovered", startSeconds: 42)),
        ]
        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        #expect(harness.controller.failure?.previousSelectionId == "en")
        #expect(harness.session.activeSubtitleText == nil)
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))
        let startsBeforeRevert = harness.service.startCalls.count

        let outcome = await harness.controller.revert(itemID: "m1", using: harness.source)

        #expect(outcome == .loaded)
        #expect(harness.controller.failure == nil)
        #expect(harness.session.selectedSubtitleId == "en")
        #expect(harness.session.activeSubtitleText == "Keep")
        #expect(harness.session.effectiveSubtitleTrack?.id == "en")
        #expect(harness.service.startCalls.count == startsBeforeRevert)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
    }

    @Test("a retried failure keeps the original revert target")
    func retriedFailureKeepsRevertTarget() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .success(burnHlsSession(id: "hls-recovered-1", startSeconds: 42)),
            .failure(MarinerError.server(status: 422, code: nil, message: "unburnable subtitle")),
            .success(burnHlsSession(id: "hls-recovered-2", startSeconds: 42)),
        ]
        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        #expect(harness.controller.failure?.previousSelectionId == "en")
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))

        _ = await harness.controller.retry(itemID: "m1", using: harness.source)

        let failure = try #require(harness.controller.failure)
        #expect(failure.previousSelectionId == "en")
        #expect(failure.desiredSelectionId == "pgs")
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.engine.currentSessionId == "hls-recovered-2")

        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))
        _ = await harness.controller.revert(itemID: "m1", using: harness.source)
        #expect(harness.session.selectedSubtitleId == "en")
        #expect(harness.session.activeSubtitleText == "Keep")
    }

    @Test("failed clear restores the burn selection and retry clears without text overlap")
    func failedClearRestoresBurnAndRetryClears() async throws {
        let forced = burnTextTrack(id: "forced", language: "fr", forced: true, isDefault: false)
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                forced,
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: [
                "en": textVTT,
                "forced": burnVTT([("00:40.000", "00:50.000", "Forced")]),
            ]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
        ]
        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))
        harness.service.startResults = [
            .failure(MarinerError.server(status: 422, code: nil, message: "clear failed")),
            .success(burnHlsSession(id: "hls-pgs-recovered", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-clear", startSeconds: 42)),
        ]

        let outcome = await harness.controller.selectSubtitle(
            "en",
            itemID: "m1",
            using: harness.source
        )

        #expect(outcome == .loaded)
        let failure = try #require(harness.controller.failure)
        #expect(failure.desiredBurnTrackId == nil)
        #expect(failure.desiredSelectionId == "en")
        #expect(failure.previousSelectionId == "pgs")
        #expect(harness.engine.requestedBurnSubtitleTrackId == "pgs")
        #expect(harness.engine.currentSessionId == "hls-pgs-recovered")
        #expect(harness.session.selectedSubtitleId == "pgs")
        #expect(harness.session.activeSubtitleText == nil)
        #expect(harness.session.cueLoadState == .idle)
        #expect(!harness.source.vttRequests.contains("forced"))
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))

        let retryOutcome = await harness.controller.retry(itemID: "m1", using: harness.source)

        #expect(retryOutcome == .loaded)
        #expect(harness.controller.failure == nil)
        #expect(harness.session.selectedSubtitleId == "en")
        #expect(harness.session.activeSubtitleText == "Keep")
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.engine.currentSessionId == "hls-clear")
        #expect(harness.service.startCalls.last?.subtitleTrackId == nil)
    }

    @Test("overlapping selections keep the newest burn and ignore stale results")
    func overlappingSelectionsLatestWins() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
                burnSubtitleTrack(id: "dvd", format: "dvd_subtitle"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        let gate = PlaybackSuspension()
        harness.service.startSuspensionsByCall[1] = gate
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-pgs", startSeconds: 42)),
            .success(burnHlsSession(id: "hls-dvd", startSeconds: 42)),
        ]

        let oldTask = Task {
            await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        }
        await gate.waitUntilSuspended()
        #expect(harness.controller.isPending)
        #expect(harness.controller.pendingBurnTrackId == "pgs")

        let newOutcome = await harness.controller.selectSubtitle(
            "dvd",
            itemID: "m1",
            using: harness.source
        )
        gate.resume()
        let oldOutcome = await oldTask.value

        #expect(oldOutcome == .stale)
        #expect(newOutcome == .loaded)
        #expect(harness.session.selectedSubtitleId == "dvd")
        #expect(harness.engine.requestedBurnSubtitleTrackId == "dvd")
        #expect(harness.engine.currentSessionId == "hls-dvd")
        #expect(harness.controller.failure == nil)
        #expect(!harness.controller.isPending)
        #expect(harness.controller.pendingBurnTrackId == nil)
    }

    @Test("direct playback rejects image burn selection and leaves text subtitles untouched")
    func directPlaybackRejectsBurn() async throws {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        service.streamURLResult = URL(string: "http://mariner.test/direct/m1")!
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-direct"
        )
        let session = PlayerSubtitleSession()
        let controller = SubtitleBurnInController(engine: engine, session: session)
        let source = BurnFakeSubtitleSource()
        source.subtitlesResult = .success([
            burnTextTrack(id: "en", isDefault: true),
            burnSubtitleTrack(id: "pgs"),
        ])
        source.vttByTrack["en"] = textVTT
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(42))
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        session.allowsImageBurnInSelection = engine.sourceKind == .hls
        session.updatePosition(42)

        let outcome = await controller.selectSubtitle("pgs", itemID: "m1", using: source)

        #expect(outcome == .stale)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.activeSubtitleText == "Keep")
        #expect(engine.sourceKind == .direct)
        #expect(engine.requestedBurnSubtitleTrackId == nil)
        #expect(service.startCalls.isEmpty)
        #expect(controller.failure == nil)
    }

    @Test("suspended burn-clear suppresses text overlay until the unburned reader lands")
    func suspendedBurnClearSuppressesTextOverlay() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
        ]
        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))
        let gate = PlaybackSuspension()
        harness.service.startSuspensionsByCall[2] = gate
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-clear", startSeconds: 42)),
        ]

        let task = Task {
            await harness.controller.selectSubtitle("en", itemID: "m1", using: harness.source)
        }
        await gate.waitUntilSuspended()

        #expect(harness.session.selectedSubtitleId == "en")
        #expect(harness.session.cueLoadState == .loaded)
        #expect(harness.session.activeSubtitleText == nil)
        #expect(harness.session.effectiveSubtitleTrack == nil)
        #expect(!harness.session.showsForcedTrackWhileOff)
        #expect(harness.controller.isPending)
        #expect(harness.controller.pendingBurnTrackId == nil)
        #expect(harness.engine.requestedBurnSubtitleTrackId == "pgs")

        gate.resume()
        let outcome = await task.value

        #expect(outcome == .loaded)
        #expect(!harness.controller.isPending)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.engine.currentSessionId == "hls-clear")
        #expect(harness.session.activeSubtitleText == "Keep")
        #expect(harness.session.effectiveSubtitleTrack?.id == "en")
        #expect(harness.service.startCalls.last?.subtitleTrackId == nil)
    }

    @Test("suspended burn-clear to Off suppresses forced overlay until the unburned reader lands")
    func suspendedBurnClearToOffSuppressesForcedOverlay() async throws {
        let forced = burnTextTrack(id: "forced", language: "fr", forced: true, isDefault: false)
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                forced,
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: [
                "en": textVTT,
                "forced": burnVTT([("00:40.000", "00:50.000", "Forced")]),
            ]
        )
        await harness.move(to: 42)
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-burn", startSeconds: 42)),
        ]
        _ = await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        await harness.engine.handle(.itemStatus(.readyToPlay, message: nil))
        let gate = PlaybackSuspension()
        harness.service.startSuspensionsByCall[2] = gate
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-clear", startSeconds: 42)),
        ]

        let task = Task {
            await harness.controller.selectSubtitle(nil, itemID: "m1", using: harness.source)
        }
        await gate.waitUntilSuspended()

        #expect(harness.session.selectedSubtitleId == nil)
        #expect(harness.session.cueLoadState == .loaded)
        #expect(harness.source.vttRequests.contains("forced"))
        #expect(harness.session.activeSubtitleText == nil)
        #expect(harness.session.effectiveSubtitleTrack == nil)
        #expect(!harness.session.showsForcedTrackWhileOff)
        #expect(harness.controller.isPending)
        #expect(harness.engine.requestedBurnSubtitleTrackId == "pgs")

        gate.resume()
        let outcome = await task.value

        #expect(outcome == .loaded)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
        #expect(harness.engine.currentSessionId == "hls-clear")
        #expect(harness.session.activeSubtitleText == "Forced")
        #expect(harness.session.showsForcedTrackWhileOff)
        #expect(harness.session.effectiveSubtitleTrack?.id == "forced")
    }

    @Test("reset cancels stale burn tasks without publishing failure states")
    func resetDuringPendingBurn() async throws {
        let harness = try await BurnHarness(
            tracks: [
                burnTextTrack(id: "en", isDefault: true),
                burnSubtitleTrack(id: "pgs"),
            ],
            vtt: ["en": textVTT]
        )
        await harness.move(to: 42)
        let gate = PlaybackSuspension()
        harness.service.startSuspensionsByCall[1] = gate
        harness.service.startResults = [
            .success(burnHlsSession(id: "hls-late", startSeconds: 42)),
        ]
        let task = Task {
            await harness.controller.selectSubtitle("pgs", itemID: "m1", using: harness.source)
        }
        await gate.waitUntilSuspended()
        harness.controller.reset()
        harness.session.reset(itemID: "m2")
        await harness.engine.prepareForLoad(itemId: "m2")
        gate.resume()
        let outcome = await task.value

        #expect(outcome == .stale)
        #expect(harness.controller.failure == nil)
        #expect(!harness.controller.isPending)
        #expect(harness.session.selectedSubtitleId == nil)
        #expect(harness.engine.requestedBurnSubtitleTrackId == nil)
    }
}
