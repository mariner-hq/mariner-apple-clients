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
        knownDuration: Double,
        preferences: PlaybackPreferences
    ) -> PlaybackResumeDecision {
        let saved = PlaybackPlanner.resumePosition(from: savedState, knownDuration: knownDuration)
        let start = preferences.resumeBehaviour == "restart" ? 0 : saved
        let shouldAsk = preferences.resumeBehaviour == "ask"
            && saved > 30
            && (knownDuration <= 0 || saved < knownDuration - 30)
        return PlaybackResumeDecision(
            startPosition: start,
            promptPosition: shouldAsk ? saved : nil
        )
    }
}
