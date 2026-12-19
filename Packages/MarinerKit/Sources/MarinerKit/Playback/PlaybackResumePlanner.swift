import Foundation

/// Result of applying resume preferences to a saved playback state.
public struct PlaybackResumeDecision: Equatable, Sendable {
    public let startPosition: Double
    public let promptPosition: Double?

    public init(startPosition: Double, promptPosition: Double?) {
        self.startPosition = startPosition
        self.promptPosition = promptPosition
    }
}

/// Pure resume-prompt and preference resolution shared across playback loads.
public enum PlaybackResumePlanner {
    public static func decide(
        savedState: PlaybackState?,
        mediaItemId: String? = nil,
        knownDuration: Double,
        preferences: PlaybackPreferences
    ) -> PlaybackResumeDecision {
        let validState: PlaybackState?
        if let mediaItemId, let savedState, savedState.mediaItemId != mediaItemId {
            validState = nil
        } else {
            validState = savedState
        }
        let duration = knownDuration.isFinite && knownDuration > 0 ? knownDuration : 0
        let saved = PlaybackPlanner.resumePosition(from: validState, knownDuration: duration)
        let start = preferences.resumeBehaviour == "restart" ? 0 : saved
        let shouldAsk = preferences.resumeBehaviour == "ask"
            && saved > 30
            && (duration <= 0 || saved < duration - 30)
        return PlaybackResumeDecision(
            startPosition: start,
            promptPosition: shouldAsk ? saved : nil
        )
    }
}
