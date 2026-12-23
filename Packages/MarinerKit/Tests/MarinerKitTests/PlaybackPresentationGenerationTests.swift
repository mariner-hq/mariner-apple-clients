import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback presentation generation")
@MainActor
struct PlaybackPresentationGenerationTests {
    @Test("source generation advances on load, replacement and retry while steady events hold it")
    func generationAdvances() async throws {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false
        )
        let initial = engine.presentationGeneration
        await engine.prepareForLoad(itemId: "m1")
        let prepared = engine.presentationGeneration
        #expect(prepared > initial)
        service.streamURLResult = URL(string: "http://mariner.test/m1.mp4")
        try await engine.startDirect(
            itemId: "m1",
            resume: 0,
            knownDuration: 60,
            volume: nil
        )
        let direct = engine.presentationGeneration
        #expect(direct > prepared)
        service.startResults = [
            .success(HlsSession(
                sessionId: "hls-1",
                masterPlaylistUrl: "/api/v1/hls/hls-1/master.m3u8",
                durationSeconds: 60,
                startSeconds: 0
            )),
        ]
        try await engine.startHls(
            itemId: "m1",
            resume: 0,
            knownDuration: 60,
            volume: nil
        )
        let hls = engine.presentationGeneration
        #expect(hls > direct)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        let steady = engine.presentationGeneration
        #expect(steady == hls)
        service.startResults = [
            .success(HlsSession(
                sessionId: "hls-2",
                masterPlaylistUrl: "/api/v1/hls/hls-2/master.m3u8",
                durationSeconds: 60,
                startSeconds: 0
            )),
        ]
        let outcome = await engine.switchBurnSubtitle(to: "track-1")
        #expect(outcome == .applied)
        #expect(engine.presentationGeneration > steady)
        let retryBefore = engine.presentationGeneration
        service.startResults = [
            .success(HlsSession(
                sessionId: "hls-3",
                masterPlaylistUrl: "/api/v1/hls/hls-3/master.m3u8",
                durationSeconds: 60,
                startSeconds: 0
            )),
        ]
        try await engine.retryWithFreshHLS()
        #expect(engine.presentationGeneration > retryBefore)
    }
}
