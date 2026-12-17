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
        tolerance: Double = 2.5
    ) -> PartyTransportDirective {
        guard let session = transport.session else { return .ignore }
        if session.sessionId != attachedSessionId {
            return .attach(session: session, transport: transport)
        }
        let canResync = isReady && hasItem
        var seekPlayerSeconds: Double?
        if canResync,
           let playerSeconds,
           playerSeconds.isFinite,
           timebase.needsResync(
               playerSeconds: playerSeconds,
               authoritativeSeconds: transport.positionSeconds,
               tolerance: tolerance
           ) {
            seekPlayerSeconds = timebase.playerTime(
                forContentSeconds: transport.positionSeconds
            )
        }
        let localPlaybackChange: Bool? = canResync && transport.playing != isPlaying
            ? transport.playing
            : nil
        return .update(
            PartyTransportUpdate(
                positionSeconds: transport.positionSeconds,
                playing: transport.playing,
                seekPlayerSeconds: seekPlayerSeconds,
                localPlaybackChange: localPlaybackChange
            )
        )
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
