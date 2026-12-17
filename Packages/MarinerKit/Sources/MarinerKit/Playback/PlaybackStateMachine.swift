import Foundation

/// Lifecycle phase shared by solo, offline and party playback sessions.
public enum PlaybackPhase: Equatable, Sendable {
    case idle
    case loading
    case ready
    case ended
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var failureMessage: String? {
        if case let .failed(message) = self { return message }
        return nil
    }
}

/// Events that drive the explicit playback state machine.
public enum PlaybackPhaseEvent: Equatable, Sendable {
    case reset
    case beginLoading
    case loading
    case itemReady
    case end
    case fail(String)
    case unauthorized(String)
    case authExpired
}

/// Pure state machine for playback lifecycle transitions and auth expiry.
/// Invalid transitions (for example becoming ready after a failure) are
/// ignored until a new load begins.
public struct PlaybackStateMachine: Equatable, Sendable {
    public private(set) var phase: PlaybackPhase = .idle
    public private(set) var authExpired = false

    public init() {}

    public mutating func apply(_ event: PlaybackPhaseEvent) {
        switch event {
        case .reset:
            phase = .idle
            authExpired = false
        case .beginLoading:
            phase = .loading
            authExpired = false
        case .loading:
            phase = .loading
        case .itemReady:
            switch phase {
            case .loading, .ready:
                phase = .ready
            case .idle, .ended, .failed:
                break
            }
        case .end:
            phase = .ended
        case let .fail(message):
            phase = .failed(message)
        case let .unauthorized(message):
            authExpired = true
            phase = .failed(message)
        case .authExpired:
            authExpired = true
        }
    }
}
