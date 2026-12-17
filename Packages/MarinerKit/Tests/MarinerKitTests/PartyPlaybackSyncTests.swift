import Testing
@testable import MarinerKit

@Suite("Party transport sync planning")
struct PartyPlaybackSyncTests {
    @Test("missing session snapshots are ignored")
    func ignoresSessionlessTransport() {
        let transport = fakePartyTransport(session: nil)
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "s1",
            timebase: PlaybackTimebase(windowStart: 0, contentDuration: 600),
            playerSeconds: 10,
            isReady: true,
            hasItem: true,
            isPlaying: true
        )
        #expect(directive == .ignore)
    }

    @Test("a new session id requests attach")
    func attachesOnSessionChange() {
        let session = fakePartySession(id: "s2", startSeconds: 30)
        let transport = fakePartyTransport(positionSeconds: 90, session: session)
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "s1",
            timebase: PlaybackTimebase(windowStart: 60, contentDuration: 600),
            playerSeconds: 10,
            isReady: true,
            hasItem: true,
            isPlaying: true
        )
        #expect(directive == .attach(session: session, transport: transport))
    }

    @Test("drift resyncs to the mapped player time and updates position")
    func driftResync() throws {
        let transport = fakePartyTransport(playing: true, positionSeconds: 180)
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "party-session",
            timebase: PlaybackTimebase(windowStart: 60, contentDuration: 600),
            playerSeconds: 110,
            isReady: true,
            hasItem: true,
            isPlaying: true
        )
        guard case let .update(update) = directive else {
            Issue.record("expected update directive")
            return
        }
        #expect(update.positionSeconds == 180)
        #expect(update.playing)
        #expect(update.seekPlayerSeconds == 120)
        #expect(update.localPlaybackChange == nil)
    }

    @Test("within tolerance keeps player time but still applies play state")
    func withinTolerance() throws {
        let transport = fakePartyTransport(playing: false, positionSeconds: 180)
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "party-session",
            timebase: PlaybackTimebase(windowStart: 60, contentDuration: 600),
            playerSeconds: 119,
            isReady: true,
            hasItem: true,
            isPlaying: true
        )
        guard case let .update(update) = directive else {
            Issue.record("expected update directive")
            return
        }
        #expect(update.positionSeconds == 180)
        #expect(!update.playing)
        #expect(update.seekPlayerSeconds == nil)
        #expect(update.localPlaybackChange == false)
    }

    @Test("custom tolerance controls drift detection")
    func customTolerance() throws {
        let transport = fakePartyTransport(playing: true, positionSeconds: 180)
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "party-session",
            timebase: PlaybackTimebase(windowStart: 60, contentDuration: 600),
            playerSeconds: 115,
            isReady: true,
            hasItem: true,
            isPlaying: true,
            tolerance: 10
        )
        guard case let .update(update) = directive else {
            Issue.record("expected update directive")
            return
        }
        #expect(update.seekPlayerSeconds == nil)
    }

    @Test("not-ready or missing-item states update timeline without seeking")
    func notReadyDefersSeekAndPlay() throws {
        let transport = fakePartyTransport(playing: false, positionSeconds: 180)
        let timebase = PlaybackTimebase(windowStart: 60, contentDuration: 600)

        let notReady = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "party-session",
            timebase: timebase,
            playerSeconds: 0,
            isReady: false,
            hasItem: true,
            isPlaying: true
        )
        guard case let .update(notReadyUpdate) = notReady else {
            Issue.record("expected update directive")
            return
        }
        #expect(notReadyUpdate.positionSeconds == 180)
        #expect(!notReadyUpdate.playing)
        #expect(notReadyUpdate.seekPlayerSeconds == nil)
        #expect(notReadyUpdate.localPlaybackChange == nil)

        let missingItem = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: "party-session",
            timebase: timebase,
            playerSeconds: 0,
            isReady: true,
            hasItem: false,
            isPlaying: true
        )
        guard case let .update(missingUpdate) = missingItem else {
            Issue.record("expected update directive")
            return
        }
        #expect(missingUpdate.seekPlayerSeconds == nil)
        #expect(missingUpdate.localPlaybackChange == nil)
    }

    @Test("reconnect backoff doubles and caps")
    func reconnectPolicy() {
        let policy = PartyReconnectPolicy()
        #expect(policy.nextDelay(after: 1) == 2)
        #expect(policy.nextDelay(after: 2) == 4)
        #expect(policy.nextDelay(after: 8) == 10)
        #expect(policy.nextDelay(after: 10) == 10)
    }
}
