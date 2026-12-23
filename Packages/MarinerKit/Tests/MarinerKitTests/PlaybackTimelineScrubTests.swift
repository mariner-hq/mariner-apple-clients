import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback timeline scrub input")
struct PlaybackTimelineScrubTests {
    @Test("a tap that reports its value before editing begins commits the tapped target")
    func tapValueBeforeBegin() {
        var scrub = PlayerTimelineScrub()
        scrub.update(240)
        scrub.begin(at: 30)
        #expect(scrub.value == 240)
        #expect(scrub.isScrubbing)
        #expect(scrub.end(at: 30) == 240)
        #expect(scrub.value == nil)
    }

    @Test("a tap that begins editing first still commits the tapped target")
    func tapBeginBeforeValue() {
        var scrub = PlayerTimelineScrub()
        scrub.begin(at: 30)
        #expect(scrub.value == 30)
        scrub.update(240)
        #expect(scrub.end(at: 30) == 240)
        #expect(!scrub.isScrubbing)
    }

    @Test("a drag commits only its final value and ignores playback ticks while drafting")
    func dragCommitsFinalValue() {
        var scrub = PlayerTimelineScrub()
        scrub.begin(at: 60)
        scrub.update(90)
        scrub.update(150)
        #expect(scrub.displayedValue(playbackPosition: 62.5) == 150)
        #expect(scrub.displayedValue(playbackPosition: 61) == 150)
        #expect(scrub.end(at: 61) == 150)
        #expect(scrub.displayedValue(playbackPosition: 61) == 61)
    }

    @Test("ending without a reported value falls back to playback and reset clears the draft")
    func fallbacksAndReset() {
        var scrub = PlayerTimelineScrub()
        scrub.begin(at: .nan)
        #expect(scrub.value == 0)
        scrub.reset()
        #expect(scrub.value == nil)
        #expect(scrub.end(at: 42) == 42)
        #expect(scrub.end(at: .nan) == 0)
        scrub.update(.infinity)
        #expect(scrub.value == nil)
    }

    @Test("optional binding helpers preserve an early value and resolve the commit target")
    func bindingHelpers() {
        #expect(PlayerTimelineScrub.beginning(current: 30, existing: nil) == 30)
        #expect(PlayerTimelineScrub.beginning(current: 30, existing: 240) == 240)
        #expect(PlayerTimelineScrub.ending(existing: 240, current: 30) == 240)
        #expect(PlayerTimelineScrub.ending(existing: nil, current: 30) == 30)
    }
}
