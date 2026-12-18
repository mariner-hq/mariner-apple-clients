import Foundation
import Testing
@testable import MarinerKit

@Suite("Solo HLS quality controls")
@MainActor
struct PlaybackQualityTests {
    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    private func makeEngine(
        supportsQualityConstraint: Bool = true
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        player.supportsPlaybackQualityConstraint = supportsQualityConstraint
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-quality"
        )
        return (engine, player, service)
    }

    private func hlsSession(
        id: String,
        tiers: [String],
        startSeconds: Double = 0
    ) -> HlsSession {
        HlsSession(
            sessionId: id,
            masterPlaylistUrl: "/api/v1/hls/\(id)/master.m3u8",
            activeTiers: tiers,
            durationSeconds: 600,
            startSeconds: startSeconds
        )
    }

    private func startHls(
        _ engine: PlaybackEngine,
        itemId: String = "m1",
        resume: Double = 0
    ) async throws {
        try await engine.startHls(
            itemId: itemId,
            resume: resume,
            knownDuration: 600,
            volume: nil
        )
    }

    @Test("verified ladder maps only known server active tiers")
    func verifiedLadderMetadata() {
        let all = PlaybackQualityCap.verifiedCaps(forActiveTiers: ["1080p", "720p", "480p"])
        #expect(all.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(all.map(\.maxWidth) == [1920, 1280, 854])
        #expect(all.map(\.maxHeight) == [1080, 720, 480])
        #expect(all.map(\.peakBitRate) == [5_800_000, 3_300_000, 1_700_000])
        #expect(
            all[1].constraint == PlaybackQualityConstraint(
                maxWidth: 1280,
                maxHeight: 720,
                peakBitRate: 3_300_000
            )
        )

        #expect(PlaybackQualityCap.verifiedCaps(forActiveTiers: []).isEmpty)
        #expect(PlaybackQualityCap.verifiedCaps(forActiveTiers: ["source"]).isEmpty)
        #expect(
            PlaybackQualityCap.verifiedCaps(
                forActiveTiers: ["2160p", "720p", "720p", "source", "unknown"]
            ).map(\.tierName) == ["720p"]
        )
    }

    @Test("solo HLS exposes verified caps and applies native constraints only by preference")
    func hlsQualitySelection() async throws {
        let (engine, player, service) = makeEngine()
        let session = hlsSession(id: "hls-quality", tiers: ["1080p", "720p", "480p"])
        service.startResults = [.success(session)]

        await engine.prepareForLoad(itemId: "m1")
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(!engine.supportsQualityControls)
        try await startHls(engine)

        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(engine.supportsQualityControls)
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityConstraint == nil)

        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        var presentationChanges = 0
        engine.onPresentationChanged = { presentationChanges += 1 }
        #expect(engine.setQualityCap(cap720))
        #expect(engine.selectedQualityCap == cap720)
        #expect(player.lastQualityConstraint == cap720.constraint)
        #expect(player.lastQualityConstraint?.maxWidth == 1280)
        #expect(player.lastQualityConstraint?.maxHeight == 720)
        #expect(player.lastQualityConstraint?.peakBitRate == 3_300_000)
        #expect(presentationChanges == 1)

        #expect(engine.setQualityCap(cap720))
        #expect(presentationChanges == 1)

        let unverified = PlaybackQualityCap(
            tierName: "2160p",
            maxWidth: 3840,
            maxHeight: 2160,
            peakBitRate: 12_000_000
        )
        #expect(!engine.setQualityCap(unverified))
        #expect(engine.selectedQualityCap == cap720)

        #expect(engine.setQualityCap(nil))
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityConstraint == nil)
        #expect(presentationChanges == 2)
    }

    @Test("chosen cap survives HLS seek restart for the same media")
    func preservesCapAcrossSeekRestart() async throws {
        let (engine, player, service) = makeEngine()
        let first = hlsSession(id: "hls-first", tiers: ["1080p", "720p", "480p"], startSeconds: 60)
        let second = hlsSession(id: "hls-second", tiers: ["1080p", "720p", "480p"], startSeconds: 10)
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine, resume: 60)
        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        #expect(engine.setQualityCap(cap720))
        #expect(player.lastQualityConstraint == cap720.constraint)

        await engine.seek(toContentSeconds: 10)

        #expect(service.endCalls.map(\.sessionId) == ["hls-first"])
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 10)
        #expect(engine.currentSessionId == "hls-second")
        #expect(engine.selectedQualityCap == cap720)
        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(player.lastQualityConstraint == cap720.constraint)
        #expect(engine.supportsQualityControls)
    }

    @Test("a tier unavailable after HLS restart resets the cap to automatic")
    func resetsUnavailableCapOnRestart() async throws {
        let (engine, player, service) = makeEngine()
        let first = hlsSession(id: "hls-high", tiers: ["1080p", "720p"], startSeconds: 60)
        let second = hlsSession(id: "hls-low", tiers: ["480p"], startSeconds: 10)
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine, resume: 60)
        let cap1080 = try #require(engine.availableQualityCaps.first { $0.tierName == "1080p" })
        #expect(engine.setQualityCap(cap1080))
        #expect(player.lastQualityConstraint == cap1080.constraint)

        await engine.seek(toContentSeconds: 10)

        #expect(engine.currentSessionId == "hls-low")
        #expect(engine.availableQualityCaps.map(\.tierName) == ["480p"])
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityConstraint == nil)
        #expect(engine.supportsQualityControls)
    }

    @Test("a new item resets the quality preference")
    func resetsCapOnNewItem() async throws {
        let (engine, player, service) = makeEngine()
        let first = hlsSession(id: "hls-one", tiers: ["1080p", "720p", "480p"])
        let second = hlsSession(id: "hls-two", tiers: ["1080p", "720p", "480p"])
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine)
        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        #expect(engine.setQualityCap(cap720))
        #expect(player.lastQualityConstraint == cap720.constraint)

        await engine.prepareForLoad(itemId: "m2")
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(engine.selectedQualityCap == nil)
        #expect(!engine.supportsQualityControls)

        try await startHls(engine, itemId: "m2")
        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityConstraint == nil)
    }

    @Test("solo quality preferences never apply to direct, offline or party playback")
    func excludesNonSoloHlsSources() async throws {
        let (engine, player, service) = makeEngine()
        service.streamURLResult = directURL
        let cap720 = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["720p"]).first
        )

        let first = hlsSession(id: "hls-selected", tiers: ["1080p", "720p"])
        service.startResults = [.success(first)]
        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine)
        let cap1080 = try #require(engine.availableQualityCaps.first { $0.tierName == "1080p" })
        #expect(engine.setQualityCap(cap1080))
        #expect(player.lastQualityConstraint == cap1080.constraint)

        await engine.prepareForLoad(itemId: "m2")
        try await engine.startDirect(
            itemId: "m2",
            resume: 0,
            knownDuration: 300,
            volume: nil
        )
        #expect(engine.sourceKind == .direct)
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(engine.selectedQualityCap == nil)
        #expect(!engine.supportsQualityControls)
        #expect(!engine.setQualityCap(cap1080))
        #expect(!engine.setQualityCap(cap720))
        #expect(player.lastQualityConstraint == nil)

        service.startResults = [.success(hlsSession(id: "hls-offline-prior", tiers: ["720p"]))]
        await engine.prepareForLoad(itemId: "m3")
        try await startHls(engine, itemId: "m3")
        #expect(engine.setQualityCap(cap720))
        await engine.prepareForLoad(itemId: "offline")
        player.assetDuration = 60
        await engine.startOffline(url: URL(fileURLWithPath: "/tmp/offline.m4v"), volume: nil)
        #expect(engine.sourceKind == .offline)
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(engine.selectedQualityCap == nil)
        #expect(!engine.supportsQualityControls)
        #expect(!engine.setQualityCap(cap720))
        #expect(player.lastQualityConstraint == nil)

        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: fakePartySession(id: "party-quality", startSeconds: 30),
            transport: fakePartyTransport(playing: true, positionSeconds: 60),
            duration: 600,
            volume: nil
        )
        #expect(engine.sourceKind == .party)
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(engine.selectedQualityCap == nil)
        #expect(!engine.supportsQualityControls)
        #expect(!engine.setQualityCap(cap720))
        #expect(player.lastQualityConstraint == nil)
    }

    @Test("sessions with only the unverified source tier expose no quality limits")
    func sourceTierOnlyExposesNoCaps() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [.success(hlsSession(id: "hls-source", tiers: ["source"]))]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine)

        #expect(engine.availableQualityCaps.isEmpty)
        #expect(!engine.supportsQualityControls)
        #expect(player.lastQualityConstraint == nil)
        let cap720 = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["720p"]).first
        )
        #expect(!engine.setQualityCap(cap720))
        #expect(engine.selectedQualityCap == nil)
    }

    @Test("players without native constraint support do not expose quality controls")
    func unsupportedPlayerDoesNotAdvertiseQuality() async throws {
        let (engine, player, service) = makeEngine(supportsQualityConstraint: false)
        service.startResults = [.success(hlsSession(id: "hls-legacy", tiers: ["1080p", "720p"]))]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine)

        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p"])
        #expect(!engine.supportsQualityControls)
        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        #expect(!engine.setQualityCap(cap720))
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityConstraint == nil)
    }
}
