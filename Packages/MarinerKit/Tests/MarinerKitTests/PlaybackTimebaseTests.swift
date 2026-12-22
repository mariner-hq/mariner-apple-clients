import Testing
@testable import MarinerKit

@Suite("Playback timebase")
struct PlaybackTimebaseTests {
    @Test("maps player and content times through the HLS window")
    func mapping() {
        let timebase = PlaybackTimebase(windowStart: 90, contentDuration: 600)
        #expect(timebase.contentTime(fromPlayerSeconds: 15) == 105)
        #expect(timebase.playerTime(forContentSeconds: 105) == 15)
        #expect(timebase.contentTime(fromPlayerSeconds: 900) == 600)
        #expect(timebase.playerTime(forContentSeconds: 20) == 0)
    }

    @Test("clamps unknown durations without inventing a ceiling")
    func unknownDuration() {
        let timebase = PlaybackTimebase(windowStart: 0, contentDuration: 0)
        #expect(timebase.contentTime(fromPlayerSeconds: 42) == 42)
    }

    @Test("drift detection uses the configured tolerance")
    func drift() {
        let timebase = PlaybackTimebase(windowStart: 120, contentDuration: 600)
        #expect(!timebase.needsResync(playerSeconds: 10, authoritativeSeconds: 131))
        #expect(timebase.needsResync(playerSeconds: 10, authoritativeSeconds: 135))
        #expect(!timebase.needsResync(playerSeconds: 10, authoritativeSeconds: 132, tolerance: 3))
    }

    @Test("clamps content and player positions to the media range")
    func clamping() {
        let timebase = PlaybackTimebase(windowStart: 60, contentDuration: 600)
        #expect(timebase.clampedContentSeconds(603) == 600)
        #expect(timebase.clampedContentSeconds(-5) == 0)
        #expect(timebase.clampedContentSeconds(.nan) == 0)
        #expect(timebase.playerTime(forContentSeconds: 603) == 540)
        #expect(timebase.playerTime(forContentSeconds: 20) == 0)
        #expect(timebase.isAtCompletion(600))
        #expect(timebase.isAtCompletion(599.5))
        #expect(!timebase.isAtCompletion(599.4))
        let unknown = PlaybackTimebase(windowStart: 0, contentDuration: 0)
        #expect(unknown.isAtCompletion(600))
        #expect(unknown.clampedContentSeconds(603) == 603)
    }
}
