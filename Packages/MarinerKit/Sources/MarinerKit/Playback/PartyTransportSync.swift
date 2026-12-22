import Foundation

public struct PartyTransportUpdate: Equatable, Sendable {
    public let positionSeconds: Double
    public let playing: Bool
    public let seekPlayerSeconds: Double?
    public let localPlaybackChange: Bool?

    public init(
        positionSeconds: Double,
        playing: Bool,
        seekPlayerSeconds: Double?,
        localPlaybackChange: Bool?
    ) {
        self.positionSeconds = positionSeconds
        self.playing = playing
        self.seekPlayerSeconds = seekPlayerSeconds
        self.localPlaybackChange = localPlaybackChange
    }
}

public enum PartyTransportDirective: Equatable, Sendable {
    case ignore
    case attach(session: PartySessionInfo, transport: PartyTransport)
    case update(PartyTransportUpdate)
}

/// Local playback facts that ordinary room heartbeats must not override. A
/// stopped completion and a local interruption hold stay independent until an
/// explicit replay/seek, user resume, server pause, or session replacement.
public struct PartyLocalPlaybackState: Equatable, Sendable {
    public let hasReachedEnd: Bool
    public let isInterrupted: Bool
    public let hasLocalPlaybackHold: Bool

    public init(
        hasReachedEnd: Bool = false,
        isInterrupted: Bool = false,
        hasLocalPlaybackHold: Bool = false
    ) {
        self.hasReachedEnd = hasReachedEnd
        self.isInterrupted = isInterrupted
        self.hasLocalPlaybackHold = hasLocalPlaybackHold
    }

    public var isLocallySuspended: Bool {
        isInterrupted || hasLocalPlaybackHold
    }
}

/// Pure decision for applying an authoritative party transport snapshot to
/// the local player: attach a new HLS session, resync drift, or adjust play.
public enum PartyTransportSyncPlanner {
    public static func directive(
        transport: PartyTransport,
        attachedSessionId: String?,
        timebase: PlaybackTimebase,
        playerSeconds: Double?,
        isReady: Bool,
        hasItem: Bool,
        isPlaying: Bool,
        localState: PartyLocalPlaybackState = PartyLocalPlaybackState(),
        tolerance: Double = 2.5
    ) -> PartyTransportDirective {
        guard let session = transport.session else { return .ignore }
        if session.sessionId != attachedSessionId {
            return .attach(session: session, transport: transport)
        }
        let clampedPosition = timebase.clampedContentSeconds(transport.positionSeconds)
        let completionHold = localState.hasReachedEnd && timebase.isAtCompletion(clampedPosition)
        let suppressLocalPlayback = completionHold || localState.isLocallySuspended
        let canResync = isReady && hasItem
        var seekPlayerSeconds: Double?
        if canResync,
           !suppressLocalPlayback,
           let playerSeconds,
           playerSeconds.isFinite,
           timebase.needsResync(
               playerSeconds: playerSeconds,
               authoritativeSeconds: clampedPosition,
               tolerance: tolerance
           ) {
            seekPlayerSeconds = timebase.playerTime(forContentSeconds: clampedPosition)
        }
        let localPlaybackChange: Bool? = canResync && !suppressLocalPlayback && transport.playing != isPlaying
            ? transport.playing
            : nil
        return .update(
            PartyTransportUpdate(
                positionSeconds: clampedPosition,
                playing: transport.playing,
                seekPlayerSeconds: seekPlayerSeconds,
                localPlaybackChange: localPlaybackChange
            )
        )
    }

    public static func isSynced(
        transport: PartyTransport?,
        localState: PartyLocalPlaybackState
    ) -> Bool {
        guard let transport, transport.playing else { return false }
        return !localState.hasReachedEnd && !localState.isLocallySuspended
    }
}

/// What an explicit play or toggle action should do given the authoritative
/// room snapshot and local completion or interruption state. A local Resume
/// never sends `.pause` to the room.
public enum PartyTransportControlIntent: Equatable, Sendable {
    case resumeLocally
    case replay(position: Double, playAfter: Bool)
    case control(PartyControlAction)
}

public enum PartyTransportControlPlanner {
    public static func toggleIntent(
        transport: PartyTransport?,
        localState: PartyLocalPlaybackState
    ) -> PartyTransportControlIntent {
        if localState.hasReachedEnd {
            return .replay(position: 0, playAfter: transport?.playing != true)
        }
        if localState.isLocallySuspended {
            return .resumeLocally
        }
        return .control(transport?.playing == true ? .pause : .play)
    }

    public static func playIntent(
        transport: PartyTransport?,
        localState: PartyLocalPlaybackState
    ) -> PartyTransportControlIntent {
        if localState.hasReachedEnd {
            return .replay(position: 0, playAfter: transport?.playing != true)
        }
        if localState.isLocallySuspended {
            return .resumeLocally
        }
        return .control(.play)
    }
}

/// Applies a party control intent through the shared engine and room control
/// sender. Local resume stays on the device; completion replay seeks to zero
/// through the room and starts playback when the room was paused.
@MainActor
public enum PartyTransportControlExecutor {
    public static func apply(
        _ intent: PartyTransportControlIntent,
        engine: PlaybackEngine,
        authoritativeSeconds: Double,
        send: (PartyControlAction) async -> Bool
    ) async {
        switch intent {
        case .resumeLocally:
            _ = await engine.resumeLocalPlayback(authoritativeSeconds: authoritativeSeconds)
        case let .replay(position, playAfter):
            let accepted = await send(.seek(position: position))
            if accepted, playAfter {
                _ = await send(.play)
            }
        case let .control(action):
            _ = await send(action)
        }
    }
}

public struct PartyReconnectPolicy: Equatable, Sendable {
    public let initialDelay: Double
    public let maximumDelay: Double

    public init(initialDelay: Double = 1, maximumDelay: Double = 10) {
        self.initialDelay = initialDelay
        self.maximumDelay = maximumDelay
    }

    public func nextDelay(after current: Double) -> Double {
        min(current * 2, maximumDelay)
    }
}
