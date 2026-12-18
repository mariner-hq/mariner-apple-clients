import Foundation
import Testing
@testable import MarinerKit

@Suite("Solo HLS quality controls")
@MainActor
struct PlaybackQualityTests {
    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    private func makeEngine(
        supportsQualityPreference: Bool = true
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        player.supportsPlaybackQualityPreference = supportsQualityPreference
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
    func verifiedLadderMetadata() throws {
        let all = PlaybackQualityCap.verifiedCaps(forActiveTiers: ["1080p", "720p", "480p"])
        #expect(all.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(all.map(\.maxWidth) == [1920, 1280, 854])
        #expect(all.map(\.maxHeight) == [1080, 720, 480])
        #expect(all.map(\.peakBitRate) == [5_800_000, 3_300_000, 1_700_000])
        let cap720 = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["720p"]).first
        )
        #expect(all[1] == cap720)

        #expect(PlaybackQualityCap.verifiedCaps(forActiveTiers: []).isEmpty)
        #expect(PlaybackQualityCap.verifiedCaps(forActiveTiers: ["source"]).isEmpty)
        #expect(
            PlaybackQualityCap.verifiedCaps(
                forActiveTiers: ["2160p", "720p", "720p", "source", "unknown"]
            ).map(\.tierName) == ["720p"]
        )
    }

    @Test("solo HLS exposes verified options and applies native preferences only by choice")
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
        #expect(player.lastQualityPreference == nil)

        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        var presentationChanges = 0
        engine.onPresentationChanged = { presentationChanges += 1 }
        #expect(engine.setQualityCap(cap720))
        #expect(engine.selectedQualityCap == cap720)
        #expect(player.lastQualityPreference == cap720)
        #expect(player.lastQualityPreference?.maxWidth == 1280)
        #expect(player.lastQualityPreference?.maxHeight == 720)
        #expect(player.lastQualityPreference?.peakBitRate == 3_300_000)
        #expect(presentationChanges == 1)

        #expect(engine.setQualityCap(cap720))
        #expect(presentationChanges == 1)

        let unavailable = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["480p"]).first
        )
        let (narrowEngine, narrowPlayer, narrowService) = makeEngine()
        narrowService.startResults = [.success(hlsSession(id: "hls-narrow", tiers: ["1080p", "720p"]))]
        await narrowEngine.prepareForLoad(itemId: "m1")
        try await startHls(narrowEngine)
        #expect(!narrowEngine.setQualityCap(unavailable))
        #expect(narrowEngine.selectedQualityCap == nil)
        #expect(narrowPlayer.lastQualityPreference == nil)

        #expect(engine.setQualityCap(nil))
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityPreference == nil)
        #expect(presentationChanges == 2)
    }

    @Test("chosen preference survives HLS seek restart for the same media")
    func preservesCapAcrossSeekRestart() async throws {
        let (engine, player, service) = makeEngine()
        let first = hlsSession(id: "hls-first", tiers: ["1080p", "720p", "480p"], startSeconds: 60)
        let second = hlsSession(id: "hls-second", tiers: ["1080p", "720p", "480p"], startSeconds: 10)
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine, resume: 60)
        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        #expect(engine.setQualityCap(cap720))
        #expect(player.lastQualityPreference == cap720)

        await engine.seek(toContentSeconds: 10)

        #expect(service.endCalls.map(\.sessionId) == ["hls-first"])
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 10)
        #expect(engine.currentSessionId == "hls-second")
        #expect(engine.selectedQualityCap == cap720)
        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(player.lastQualityPreference == cap720)
        #expect(engine.supportsQualityControls)
    }

    @Test("an unavailable tier after HLS restart resets the preference to automatic")
    func resetsUnavailableCapOnRestart() async throws {
        let (engine, player, service) = makeEngine()
        let first = hlsSession(id: "hls-high", tiers: ["1080p", "720p"], startSeconds: 60)
        let second = hlsSession(id: "hls-low", tiers: ["720p", "480p"], startSeconds: 10)
        service.startResults = [.success(first), .success(second)]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine, resume: 60)
        let cap1080 = try #require(engine.availableQualityCaps.first { $0.tierName == "1080p" })
        #expect(engine.setQualityCap(cap1080))
        #expect(player.lastQualityPreference == cap1080)

        await engine.seek(toContentSeconds: 10)

        #expect(engine.currentSessionId == "hls-low")
        #expect(engine.availableQualityCaps.map(\.tierName) == ["720p", "480p"])
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityPreference == nil)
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
        #expect(player.lastQualityPreference == cap720)

        await engine.prepareForLoad(itemId: "m2")
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(engine.selectedQualityCap == nil)
        #expect(!engine.supportsQualityControls)

        try await startHls(engine, itemId: "m2")
        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p", "480p"])
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityPreference == nil)
    }

    @Test("single-tier and unverified sessions hide controls and reset any preference")
    func hidesSelectorWithoutMeaningfulChoice() async throws {
        let (engine, player, service) = makeEngine()
        service.startResults = [
            .success(hlsSession(id: "hls-source", tiers: ["source"])),
            .success(hlsSession(id: "hls-single", tiers: ["480p"])),
        ]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine)
        #expect(engine.availableQualityCaps.isEmpty)
        #expect(!engine.supportsQualityControls)
        #expect(player.lastQualityPreference == nil)
        #expect(!engine.setQualityCap(PlaybackQualityCap.verifiedCaps(forActiveTiers: ["720p"]).first))
        #expect(engine.selectedQualityCap == nil)

        let first = hlsSession(id: "hls-choice", tiers: ["720p", "480p"], startSeconds: 60)
        let second = hlsSession(id: "hls-only", tiers: ["720p"], startSeconds: 10)
        service.startResults = [.success(first), .success(second)]
        await engine.prepareForLoad(itemId: "m2")
        try await startHls(engine, itemId: "m2", resume: 60)
        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        #expect(engine.setQualityCap(cap720))
        #expect(player.lastQualityPreference == cap720)

        await engine.seek(toContentSeconds: 10)

        #expect(engine.currentSessionId == "hls-only")
        #expect(engine.availableQualityCaps.map(\.tierName) == ["720p"])
        #expect(!engine.supportsQualityControls)
        #expect(engine.selectedQualityCap == nil)
        #expect(player.lastQualityPreference == nil)
        #expect(!engine.setQualityCap(cap720))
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
        #expect(player.lastQualityPreference == cap1080)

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
        #expect(player.lastQualityPreference == nil)

        service.startResults = [.success(hlsSession(id: "hls-offline-prior", tiers: ["720p", "480p"]))]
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
        #expect(player.lastQualityPreference == nil)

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
        #expect(player.lastQualityPreference == nil)
    }

    @Test("players without native preference support receive no quality callbacks")
    func unsupportedPlayerDoesNotAdvertiseQuality() async throws {
        let (engine, player, service) = makeEngine(supportsQualityPreference: false)
        service.startResults = [.success(hlsSession(id: "hls-legacy", tiers: ["1080p", "720p"]))]

        await engine.prepareForLoad(itemId: "m1")
        try await startHls(engine)

        #expect(engine.availableQualityCaps.map(\.tierName) == ["1080p", "720p"])
        #expect(!engine.supportsQualityControls)
        let cap720 = try #require(engine.availableQualityCaps.first { $0.tierName == "720p" })
        #expect(!engine.setQualityCap(cap720))
        #expect(engine.selectedQualityCap == nil)
        #expect(player.qualityPreferences.isEmpty)
    }
}
