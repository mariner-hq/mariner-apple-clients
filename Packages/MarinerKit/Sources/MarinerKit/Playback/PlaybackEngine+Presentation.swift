import Foundation

extension PlaybackEngine {
    /// Monotonic identity of the installed playback source. It advances on
    /// every detach and item installation so presentation readiness can be
    /// fenced to the current item across HLS restarts, replays and switches.
    public var presentationGeneration: Int { sourceGeneration }
}
