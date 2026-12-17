import Foundation

/// Where an installed media source came from. Only a locally started HLS
/// session is owned by the playback engine and must be ended on cleanup.
public enum PlaybackSourceKind: String, Equatable, Sendable {
    case direct
    case hls
    case offline
    case party
}

public struct PlaybackSource: Equatable, Sendable {
    public let kind: PlaybackSourceKind
    public let url: URL
    public let windowStart: Double
    public let contentDuration: Double
    public let sessionId: String?
    public let ownsServerSession: Bool

    public init(
        kind: PlaybackSourceKind,
        url: URL,
        windowStart: Double,
        contentDuration: Double,
        sessionId: String? = nil,
        ownsServerSession: Bool = false
    ) {
        self.kind = kind
        self.url = url
        self.windowStart = windowStart
        self.contentDuration = contentDuration
        self.sessionId = sessionId
        self.ownsServerSession = ownsServerSession
    }

    public static func direct(url: URL, contentDuration: Double) -> PlaybackSource {
        PlaybackSource(
            kind: .direct,
            url: url,
            windowStart: 0,
            contentDuration: max(contentDuration, 0)
        )
    }

    public static func hls(
        url: URL,
        session: HlsSession,
        knownDuration: Double
    ) -> PlaybackSource {
        let duration = session.durationSeconds > 0 ? session.durationSeconds : knownDuration
        return PlaybackSource(
            kind: .hls,
            url: url,
            windowStart: session.startSeconds,
            contentDuration: max(duration, 0),
            sessionId: session.sessionId,
            ownsServerSession: true
        )
    }

    public static func offline(url: URL, contentDuration: Double) -> PlaybackSource {
        PlaybackSource(
            kind: .offline,
            url: url,
            windowStart: 0,
            contentDuration: max(contentDuration, 0)
        )
    }

    public static func party(
        url: URL,
        session: PartySessionInfo,
        contentDuration: Double
    ) -> PlaybackSource {
        PlaybackSource(
            kind: .party,
            url: url,
            windowStart: session.sessionStartSeconds,
            contentDuration: max(contentDuration, 0),
            sessionId: session.sessionId,
            ownsServerSession: false
        )
    }

    public var usesWindowMapping: Bool {
        kind == .hls || kind == .party
    }
}
