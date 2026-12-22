import Testing
@testable import MarinerKit

/// Deterministic reproductions and guards for party heartbeat handling:
/// completion at the media end and locally declined interruption resume.
@Suite("Party heartbeat guards")
@MainActor
struct PartyHeartbeatGuardTests {
    private let session = fakePartySession(id: "party-s1", startSeconds: 0)

    private func makePartyEngine() async throws -> (
        engine: PlaybackEngine,
        player: FakePlaybackPlayer,
        service: FakePlaybackService
    ) {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "party-client"
        )
        await engine.prepareForLoad(itemId: "")
        try await engine.attachParty(
            session: session,
            transport: fakePartyTransport(playing: true, positionSeconds: 0, session: session),
            duration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        return (engine, player, service)
    }

    private func sync(
        _ engine: PlaybackEngine,
        _ transport: PartyTransport,
        player: FakePlaybackPlayer
    ) async {
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: engine.currentSessionId,
            timebase: engine.timebase,
            playerSeconds: engine.hasPlayerItem ? engine.playerSeconds : nil,
            isReady: engine.phase == .ready,
            hasItem: engine.hasPlayerItem,
            isPlaying: engine.isPlaying,
            localState: engine.partyLocalPlaybackState
        )
        guard case let .update(update) = directive else { return }
        engine.setAuthoritativePosition(update.positionSeconds, playing: update.playing)
        if let target = update.seekPlayerSeconds {
            await engine.seekPlayer(toPlayerSeconds: target)
        }
        if let play = update.localPlaybackChange {
            engine.setLocalPlayback(play)
        }
    }

    @Test("heartbeat after reached end stays clamped at duration and does not play or seek beyond the end")
    func completionHeartbeatIsClampedAndStopped() async throws {
        let (engine, player, _) = try await makePartyEngine()
        await engine.handle(.timeMoved(599.5))
        await engine.handle(.reachedEnd)
        #expect(engine.position == 600)
        #expect(engine.hasReachedEnd)
        #expect(!engine.isPlaying)
        let playCallsAtEnd = player.playCalls
        player.currentTimeSeconds = 600

        let heartbeat = fakePartyTransport(playing: true, positionSeconds: 603, session: session)
        await sync(engine, heartbeat, player: player)

        #expect(engine.position <= engine.duration)
        #expect(engine.position == 600)
        #expect(!engine.isPlaying)
        #expect(engine.hasReachedEnd)
        #expect(!engine.hasLocalPlaybackHold)
        #expect(!engine.isInterrupted)
        #expect(player.playCalls == playCallsAtEnd)
        #expect(player.seekCalls.isEmpty)
        await engine.handle(.timeControl(.playing))
        #expect(!engine.isPlaying)
        _ = await engine.tearDown()?.value
    }

    @Test("heartbeat after a declined interruption does not restart local playback")
    func declinedInterruptionHeartbeatDoesNotRestart() async throws {
        let (engine, player, _) = try await makePartyEngine()
        await engine.handle(.timeMoved(1))
        let playCallsBeforeInterruption = player.playCalls

        engine.beginInterruption()
        await engine.handle(.timeControl(.paused))
        #expect(!engine.isPlaying)
        engine.endInterruption(shouldResume: false)
        #expect(player.playCalls == playCallsBeforeInterruption)
        #expect(engine.hasLocalPlaybackHold)
        #expect(!engine.hasReachedEnd)

        let heartbeat = fakePartyTransport(playing: true, positionSeconds: 1, session: session)
        await sync(engine, heartbeat, player: player)

        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsBeforeInterruption)
        #expect(engine.hasLocalPlaybackHold)
        _ = await engine.tearDown()?.value
    }

    @Test("planner suppresses heartbeat seek and play while completed or locally held but keeps normal drift")
    func plannerSuppressesLocalOverrides() throws {
        let timebase = PlaybackTimebase(windowStart: 0, contentDuration: 600)
        let heartbeat = fakePartyTransport(playing: true, positionSeconds: 603, session: session)

        let completed = PartyTransportSyncPlanner.directive(
            transport: heartbeat,
            attachedSessionId: session.sessionId,
            timebase: timebase,
            playerSeconds: 100,
            isReady: true,
            hasItem: true,
            isPlaying: false,
            localState: PartyLocalPlaybackState(hasReachedEnd: true)
        )
        guard case let .update(completedUpdate) = completed else {
            Issue.record("expected completion update")
            return
        }
        #expect(completedUpdate.positionSeconds == 600)
        #expect(completedUpdate.playing)
        #expect(completedUpdate.seekPlayerSeconds == nil)
        #expect(completedUpdate.localPlaybackChange == nil)

        let heldTransport = fakePartyTransport(playing: true, positionSeconds: 30, session: session)
        for state in [
            PartyLocalPlaybackState(hasLocalPlaybackHold: true),
            PartyLocalPlaybackState(isInterrupted: true),
        ] {
            let held = PartyTransportSyncPlanner.directive(
                transport: heldTransport,
                attachedSessionId: session.sessionId,
                timebase: timebase,
                playerSeconds: 25,
                isReady: true,
                hasItem: true,
                isPlaying: false,
                localState: state
            )
            guard case let .update(heldUpdate) = held else {
                Issue.record("expected held update")
                return
            }
            #expect(heldUpdate.positionSeconds == 30)
            #expect(heldUpdate.seekPlayerSeconds == nil)
            #expect(heldUpdate.localPlaybackChange == nil)
        }

        let normal = PartyTransportSyncPlanner.directive(
            transport: heldTransport,
            attachedSessionId: session.sessionId,
            timebase: timebase,
            playerSeconds: 25,
            isReady: true,
            hasItem: true,
            isPlaying: false
        )
        guard case let .update(normalUpdate) = normal else {
            Issue.record("expected normal update")
            return
        }
        #expect(normalUpdate.seekPlayerSeconds == 30)
        #expect(normalUpdate.localPlaybackChange == true)

        #expect(PartyTransportSyncPlanner.isSynced(transport: heldTransport, localState: .init()))
        #expect(!PartyTransportSyncPlanner.isSynced(
            transport: heldTransport,
            localState: PartyLocalPlaybackState(hasReachedEnd: true)
        ))
        #expect(!PartyTransportSyncPlanner.isSynced(
            transport: heldTransport,
            localState: PartyLocalPlaybackState(hasLocalPlaybackHold: true)
        ))
        #expect(!PartyTransportSyncPlanner.isSynced(
            transport: heldTransport,
            localState: PartyLocalPlaybackState(isInterrupted: true)
        ))
        let paused = fakePartyTransport(playing: false, positionSeconds: 30, session: session)
        #expect(!PartyTransportSyncPlanner.isSynced(transport: paused, localState: .init()))
    }

    @Test("repeated completion heartbeats keep stopped completion across server pause until an explicit seek")
    func completionPersistsUntilAuthoritativeSeek() async throws {
        let (engine, player, _) = try await makePartyEngine()
        await engine.handle(.timeMoved(599.5))
        await engine.handle(.reachedEnd)
        player.currentTimeSeconds = 600
        let playCallsAtEnd = player.playCalls

        for position in [601.0, 603.0, 610.0] {
            await sync(
                engine,
                fakePartyTransport(playing: true, positionSeconds: position, session: session),
                player: player
            )
            #expect(engine.position == 600)
            #expect(engine.hasReachedEnd)
            #expect(!engine.isPlaying)
            #expect(player.playCalls == playCallsAtEnd)
            #expect(player.seekCalls.isEmpty)
        }

        await sync(
            engine,
            fakePartyTransport(playing: false, positionSeconds: 605, session: session),
            player: player
        )
        #expect(engine.position == 600)
        #expect(engine.hasReachedEnd)
        #expect(!engine.isPlaying)
        #expect(!engine.hasLocalPlaybackHold)

        await sync(
            engine,
            fakePartyTransport(playing: true, positionSeconds: 606, session: session),
            player: player
        )
        #expect(engine.position == 600)
        #expect(engine.hasReachedEnd)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == playCallsAtEnd)

        await sync(
            engine,
            fakePartyTransport(playing: true, positionSeconds: 30, session: session),
            player: player
        )
        #expect(engine.position == 30)
        #expect(!engine.hasReachedEnd)
        #expect(engine.isPlaying)
        #expect(player.playCalls == playCallsAtEnd + 1)
        #expect(player.seekCalls == [30])
        _ = await engine.tearDown()?.value
    }

    @Test("toggle and play intents replay completion through the room without pausing and resume local holds locally")
    func controlIntents() async throws {
        let playing = fakePartyTransport(playing: true, positionSeconds: 600, session: session)
        let paused = fakePartyTransport(playing: false, positionSeconds: 600, session: session)
        let completed = PartyLocalPlaybackState(hasReachedEnd: true)
        let held = PartyLocalPlaybackState(hasLocalPlaybackHold: true)
        let interrupted = PartyLocalPlaybackState(isInterrupted: true)

        #expect(
            PartyTransportControlPlanner.toggleIntent(transport: playing, localState: completed)
                == .replay(position: 0, playAfter: false)
        )
        #expect(
            PartyTransportControlPlanner.toggleIntent(transport: paused, localState: completed)
                == .replay(position: 0, playAfter: true)
        )
        #expect(
            PartyTransportControlPlanner.playIntent(transport: paused, localState: completed)
                == .replay(position: 0, playAfter: true)
        )
        #expect(
            PartyTransportControlPlanner.toggleIntent(transport: playing, localState: held)
                == .resumeLocally
        )
        #expect(
            PartyTransportControlPlanner.toggleIntent(transport: playing, localState: interrupted)
                == .resumeLocally
        )
        #expect(
            PartyTransportControlPlanner.playIntent(transport: playing, localState: held)
                == .resumeLocally
        )
        #expect(
            PartyTransportControlPlanner.toggleIntent(transport: playing, localState: .init())
                == .control(.pause)
        )
        #expect(
            PartyTransportControlPlanner.toggleIntent(transport: paused, localState: .init())
                == .control(.play)
        )
        #expect(
            PartyTransportControlPlanner.playIntent(transport: playing, localState: .init())
                == .control(.play)
        )

        let (engine, _, _) = try await makePartyEngine()
        defer { engine.tearDown() }
        var actions: [PartyControlAction] = []
        await PartyTransportControlExecutor.apply(
            .replay(position: 0, playAfter: true),
            engine: engine,
            authoritativeSeconds: 600,
            send: { action in
                actions.append(action)
                return true
            }
        )
        #expect(actions == [.seek(position: 0), .play])

        actions.removeAll()
        await PartyTransportControlExecutor.apply(
            .replay(position: 0, playAfter: true),
            engine: engine,
            authoritativeSeconds: 600,
            send: { action in
                actions.append(action)
                return false
            }
        )
        #expect(actions == [.seek(position: 0)])

        actions.removeAll()
        await PartyTransportControlExecutor.apply(
            .replay(position: 0, playAfter: false),
            engine: engine,
            authoritativeSeconds: 600,
            send: { action in
                actions.append(action)
                return true
            }
        )
        #expect(actions == [.seek(position: 0)])
    }

    @Test("declined interruption hold clears on server pause and an authorized server resume plays again")
    func holdClearsOnServerPauseAndResume() async throws {
        let (engine, player, _) = try await makePartyEngine()
        await engine.handle(.timeMoved(10))
        let basePlayCalls = player.playCalls
        engine.beginInterruption()
        engine.endInterruption(shouldResume: false)
        #expect(engine.hasLocalPlaybackHold)
        #expect(engine.position == 10)

        await sync(
            engine,
            fakePartyTransport(playing: true, positionSeconds: 15, session: session),
            player: player
        )
        #expect(engine.hasLocalPlaybackHold)
        #expect(engine.position == 15)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == basePlayCalls)
        #expect(player.seekCalls.isEmpty)

        await sync(
            engine,
            fakePartyTransport(playing: false, positionSeconds: 15, session: session),
            player: player
        )
        #expect(!engine.hasLocalPlaybackHold)
        #expect(!engine.isPlaying)
        #expect(player.playCalls == basePlayCalls)

        await sync(
            engine,
            fakePartyTransport(playing: true, positionSeconds: 15, session: session),
            player: player
        )
        #expect(!engine.hasLocalPlaybackHold)
        #expect(engine.isPlaying)
        #expect(engine.position == 15)
        #expect(player.playCalls == basePlayCalls + 1)
        #expect(player.seekCalls == [15])
        _ = await engine.tearDown()?.value
    }

    @Test("explicit local resume from a hold seeks to the authoritative time and plays without any room control")
    func explicitLocalResumeResynchronizes() async throws {
        let (engine, player, _) = try await makePartyEngine()
        await engine.handle(.timeMoved(10))
        engine.beginInterruption()
        engine.endInterruption(shouldResume: false)
        let basePlayCalls = player.playCalls

        await sync(
            engine,
            fakePartyTransport(playing: true, positionSeconds: 20, session: session),
            player: player
        )
        #expect(engine.hasLocalPlaybackHold)
        #expect(engine.position == 20)
        #expect(!engine.isPlaying)

        #expect(
            PartyTransportControlPlanner.toggleIntent(
                transport: fakePartyTransport(playing: true, positionSeconds: 20, session: session),
                localState: engine.partyLocalPlaybackState
            ) == .resumeLocally
        )

        var roomActions: [PartyControlAction] = []
        await PartyTransportControlExecutor.apply(
            .resumeLocally,
            engine: engine,
            authoritativeSeconds: engine.position,
            send: { action in
                roomActions.append(action)
                return true
            }
        )
        #expect(roomActions.isEmpty)
        #expect(!engine.hasLocalPlaybackHold)
        #expect(engine.isPlaying)
        #expect(engine.position == 20)
        #expect(player.seekCalls == [20])
        #expect(player.playCalls == basePlayCalls + 1)
        _ = await engine.tearDown()?.value
    }

    @Test("session replacement clears completion and local holds and clamps overflow positions")
    func sessionReplacementAndClamping() async throws {
        let (engine, player, service) = try await makePartyEngine()
        await engine.handle(.timeMoved(599.5))
        await engine.handle(.reachedEnd)
        #expect(engine.hasReachedEnd)

        let nextSession = fakePartySession(id: "party-s2", startSeconds: 0)
        let nextTransport = fakePartyTransport(
            playing: true,
            positionSeconds: 0,
            session: nextSession
        )
        let directive = PartyTransportSyncPlanner.directive(
            transport: nextTransport,
            attachedSessionId: engine.currentSessionId,
            timebase: engine.timebase,
            playerSeconds: player.currentTimeSeconds,
            isReady: engine.phase == .ready,
            hasItem: engine.hasPlayerItem,
            isPlaying: engine.isPlaying,
            localState: engine.partyLocalPlaybackState
        )
        #expect(directive == .attach(session: nextSession, transport: nextTransport))

        try await engine.attachParty(
            session: nextSession,
            transport: nextTransport,
            duration: 600,
            volume: nil
        )
        #expect(!engine.hasReachedEnd)
        #expect(!engine.hasLocalPlaybackHold)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        #expect(engine.isPlaying)
        #expect(engine.currentSessionId == "party-s2")
        #expect(service.waitPaths.last == "/api/v1/hls/party-s2/master.m3u8")

        let heldEngineBox = try await makePartyEngine()
        let heldEngine = heldEngineBox.engine
        heldEngine.beginInterruption()
        heldEngine.endInterruption(shouldResume: false)
        #expect(heldEngine.hasLocalPlaybackHold)
        let third = fakePartySession(id: "party-s3", startSeconds: 60)
        let thirdTransport = fakePartyTransport(playing: true, positionSeconds: 603, session: third)
        try await heldEngine.attachParty(
            session: third,
            transport: thirdTransport,
            duration: 600,
            volume: nil
        )
        #expect(!heldEngine.hasLocalPlaybackHold)
        #expect(!heldEngine.hasReachedEnd)
        #expect(heldEngine.position == 600)
        await heldEngine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(heldEngineBox.player.seekCalls.last == 540)
        heldEngine.setAuthoritativePosition(-10, playing: true)
        #expect(heldEngine.position == 0)
        heldEngine.setAuthoritativePosition(9999, playing: true)
        #expect(heldEngine.position == 600)
        await heldEngine.seekPlayer(toPlayerSeconds: 9999)
        #expect(heldEngineBox.player.seekCalls.last == 540)
        await heldEngine.seekPlayer(toPlayerSeconds: -5)
        #expect(heldEngineBox.player.seekCalls.last == 0)

        _ = await engine.tearDown()?.value
        _ = await heldEngine.tearDown()?.value
    }

    @Test("server pause and resume during normal playback still control the local player")
    func normalServerPauseAndResume() async throws {
        let (engine, player, _) = try await makePartyEngine()
        await engine.handle(.timeMoved(10))
        let basePlayCalls = player.playCalls

        await sync(
            engine,
            fakePartyTransport(playing: false, positionSeconds: 12, session: session),
            player: player
        )
        #expect(!engine.isPlaying)
        #expect(engine.position == 12)
        #expect(player.pauseCalls == 1)

        await sync(
            engine,
            fakePartyTransport(playing: true, positionSeconds: 12, session: session),
            player: player
        )
        #expect(engine.isPlaying)
        #expect(engine.position == 12)
        #expect(player.playCalls == basePlayCalls + 1)
        _ = await engine.tearDown()?.value
    }
}
