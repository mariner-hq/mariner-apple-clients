import Foundation
import Observation

/// Owns native solo audio-selection state for one `PlaybackEngine`. The
/// controller never reads technical track metadata; it only mirrors what the
/// installed `AVPlayerItem` reports and records genuine apply failures.
@MainActor
@Observable
final class PlaybackAudioController {
    private let player: any PlaybackPlayer
    private(set) var selection: PlaybackAudioSelection = .empty
    private(set) var revision = 0
    private(set) var applyFailed = false
    @ObservationIgnored private var attemptedGeneration: Int?

    init(player: any PlaybackPlayer) {
        self.player = player
    }

    var supportsNativeSelection: Bool {
        player.supportsAudioTrackSelection
    }

    func containsOption(_ id: String) -> Bool {
        selection.options.contains { $0.id == id }
    }

    func reset() {
        attemptedGeneration = nil
        selection = .empty
        revision += 1
        applyFailed = false
    }

    func loadIfNeeded(
        generation: Int,
        isEligible: Bool,
        stillCurrent: @escaping @MainActor () -> Bool
    ) async -> Bool {
        guard player.supportsAudioTrackSelection,
              isEligible,
              attemptedGeneration != generation,
              stillCurrent()
        else { return false }
        attemptedGeneration = generation
        let snapshot = await player.loadAudioOptions()
        guard attemptedGeneration == generation, stillCurrent() else { return false }
        selection = snapshot ?? .empty
        revision += 1
        applyFailed = false
        return true
    }

    func select(_ id: String) -> PlaybackAudioApplyOutcome {
        player.selectAudioOption(id)
    }

    func apply(
        _ outcome: PlaybackAudioApplyOutcome,
        requestedID: String
    ) -> PlaybackAudioSelectionResult {
        switch outcome {
        case .applied(let snapshot):
            selection = snapshot
            guard snapshot.selectedOptionID == requestedID else {
                applyFailed = true
                return .failed
            }
            applyFailed = false
            return .applied
        case .pending(let snapshot):
            selection = snapshot
            applyFailed = false
            return .settling
        case .notApplied(let snapshot):
            selection = snapshot
            applyFailed = true
            return .failed
        case .unavailable:
            applyFailed = true
            return .failed
        }
    }

    /// Returns true when the observable snapshot or failure state changed.
    func applyChanged(_ snapshot: PlaybackAudioSelection) -> Bool {
        guard snapshot != selection || applyFailed else { return false }
        selection = snapshot
        applyFailed = false
        return true
    }

    /// Returns true when the observable snapshot or failure state changed.
    func applyFailure(_ snapshot: PlaybackAudioSelection) -> Bool {
        guard snapshot != selection || !applyFailed else { return false }
        selection = snapshot
        applyFailed = true
        return true
    }
}
