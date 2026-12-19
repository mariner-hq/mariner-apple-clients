import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback source selection and resume planning")
struct PlaybackSourceAndResumeTests {
    private let mediaURL = URL(string: "http://mariner.test/media.m3u8")!

    @Test("direct and offline sources have no server session or window")
    func directAndOfflineSources() {
        let direct = PlaybackSource.direct(url: mediaURL, contentDuration: 120)
        #expect(direct.kind == .direct)
        #expect(direct.windowStart == 0)
        #expect(direct.contentDuration == 120)
        #expect(direct.sessionId == nil)
        #expect(!direct.ownsServerSession)
        #expect(!direct.usesWindowMapping)

        let offline = PlaybackSource.offline(
            url: URL(fileURLWithPath: "/tmp/local.m4v"),
            contentDuration: 90
        )
        #expect(offline.kind == .offline)
        #expect(offline.windowStart == 0)
        #expect(offline.contentDuration == 90)
        #expect(offline.sessionId == nil)
        #expect(!offline.ownsServerSession)
        #expect(!offline.usesWindowMapping)
    }

    @Test("HLS sources own the local session and prefer the session window")
    func hlsSource() {
        let session = HlsSession(
            sessionId: "hls-1",
            masterPlaylistUrl: "/api/v1/hls/hls-1/master.m3u8",
            durationSeconds: 600,
            startSeconds: 45
        )
        let source = PlaybackSource.hls(
            url: mediaURL,
            session: session,
            knownDuration: 500
        )
        #expect(source.kind == .hls)
        #expect(source.windowStart == 45)
        #expect(source.contentDuration == 600)
        #expect(source.sessionId == "hls-1")
        #expect(source.ownsServerSession)
        #expect(source.usesWindowMapping)

        let unknownDuration = HlsSession(
            sessionId: "hls-2",
            masterPlaylistUrl: "/hls/2/master.m3u8",
            durationSeconds: 0,
            startSeconds: 10
        )
        let fallback = PlaybackSource.hls(
            url: mediaURL,
            session: unknownDuration,
            knownDuration: 480
        )
        #expect(fallback.contentDuration == 480)
        #expect(fallback.ownsServerSession)
    }

    @Test("party sources attach to a shared session without ownership")
    func partySource() {
        let session = fakePartySession(id: "shared", startSeconds: 75)
        let source = PlaybackSource.party(
            url: mediaURL,
            session: session,
            contentDuration: 600
        )
        #expect(source.kind == .party)
        #expect(source.windowStart == 75)
        #expect(source.contentDuration == 600)
        #expect(source.sessionId == "shared")
        #expect(!source.ownsServerSession)
        #expect(source.usesWindowMapping)
    }

    @Test("playback speed choices reject invalid rates")
    func playbackSpeedChoices() {
        #expect(PlaybackSpeed.choices == [0.5, 0.75, 1, 1.25, 1.5, 2])
        for choice in PlaybackSpeed.choices {
            #expect(PlaybackSpeed.isValid(choice))
        }
        for invalid in [0, -1, 0.49, 2.01, .nan, .infinity, -.infinity] {
            #expect(!PlaybackSpeed.isValid(invalid))
        }
    }

    @Test("resume preferences decide start position and prompt threshold")
    func resumeDecisions() {
        let saved = PlaybackState(
            mediaItemId: "m1",
            positionSeconds: 120,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )

        let ask = PlaybackResumePlanner.decide(
            savedState: saved,
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(ask.startPosition == 120)
        #expect(ask.promptPosition == 120)

        let restart = PlaybackResumePlanner.decide(
            savedState: saved,
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "restart")
        )
        #expect(restart.startPosition == 0)
        #expect(restart.promptPosition == nil)

        let immediate = PlaybackResumePlanner.decide(
            savedState: saved,
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "always")
        )
        #expect(immediate.startPosition == 120)
        #expect(immediate.promptPosition == nil)

        let short = PlaybackState(
            mediaItemId: "m1",
            positionSeconds: 25,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        let shortDecision = PlaybackResumePlanner.decide(
            savedState: short,
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(shortDecision.startPosition == 25)
        #expect(shortDecision.promptPosition == nil)

        let nearEnd = PlaybackState(
            mediaItemId: "m1",
            positionSeconds: 585,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        let nearEndDecision = PlaybackResumePlanner.decide(
            savedState: nearEnd,
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(nearEndDecision.startPosition == 585)
        #expect(nearEndDecision.promptPosition == nil)

        let completed = PlaybackState(
            mediaItemId: "m1",
            positionSeconds: 590,
            durationSeconds: 600,
            completed: true,
            updatedAt: 1
        )
        let completedDecision = PlaybackResumePlanner.decide(
            savedState: completed,
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(completedDecision.startPosition == 0)
        #expect(completedDecision.promptPosition == nil)
    }

    @Test("resume decisions ignore saved state for another media item")
    func resumeIgnoresMismatchedMediaItem() {
        let saved = PlaybackState(
            mediaItemId: "other",
            positionSeconds: 120,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        let mismatched = PlaybackResumePlanner.decide(
            savedState: saved,
            mediaItemId: "m1",
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(mismatched.startPosition == 0)
        #expect(mismatched.promptPosition == nil)
        let matched = PlaybackResumePlanner.decide(
            savedState: saved,
            mediaItemId: "other",
            knownDuration: 600,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(matched.startPosition == 120)
        #expect(matched.promptPosition == 120)
    }
}
