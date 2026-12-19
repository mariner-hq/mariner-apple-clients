import Foundation

/// Native solo direct-file audio track selection on `PlaybackEngine`.
@MainActor
public extension PlaybackEngine {
    /// Native audible options exposed by AVFoundation for the installed direct
    /// or local offline item. HLS, party and other sources stay hidden.
    var audioOptions: [PlaybackAudioOption] { audioSelection.options }
    var selectedAudioOptionID: String? { audioSelection.selectedOptionID }
    var supportsAudioTrackSelection: Bool {
        guard player.supportsAudioTrackSelection,
              !isTornDown,
              phase == .loading || phase == .ready,
              isDirectOrOfflineAudioSource
        else { return false }
        return audioSelection.hasMeaningfulChoices
    }
    /// Reliable language of the effective AVFoundation audio option for direct
    /// or local playback, used to align `foreign_audio` subtitle selection.
    var selectedAudioLanguage: String? {
        guard isDirectOrOfflineAudioSource else { return nil }
        return audioSelection.selectedLanguageCode
    }
    var audioState: PlaybackAudioState {
        PlaybackAudioState(
            itemID: itemId,
            sourceGeneration: sourceGeneration,
            selectionRevision: audioSelectionRevision
        )
    }

    /// Applies a native audible option to the current direct or local offline
    /// item. A menu action captured for a previous item or option load is
    /// rejected before reaching the player, and the effective option is read
    /// back before state changes.
    @discardableResult
    func selectAudioOption(
        _ id: String,
        state: PlaybackAudioState? = nil
    ) -> Bool {
        if let state, state != audioState { return false }
        guard player.supportsAudioTrackSelection,
              !isTornDown,
              phase == .loading || phase == .ready,
              isDirectOrOfflineAudioSource,
              supportsAudioTrackSelection,
              audioSelection.options.contains(where: { $0.id == id })
        else { return false }
        let outcome = player.selectAudioOption(id)
        guard !isTornDown else { return false }
        switch outcome {
        case .applied(let snapshot):
            audioSelection = snapshot
            onAudioSelectionChanged?()
            onPresentationChanged?()
            return snapshot.selectedOptionID == id
        case .notApplied(let snapshot):
            audioSelection = snapshot
            onAudioSelectionChanged?()
            onPresentationChanged?()
            return false
        case .unavailable:
            return false
        }
    }
}

extension PlaybackEngine {
    func resetAudioSelection() {
        audioLoadAttemptGeneration = nil
        audioSelection = .empty
        audioSelectionRevision += 1
    }

    func loadAudioSelectionIfNeeded(for generation: Int) async {
        guard player.supportsAudioTrackSelection,
              audioLoadAttemptGeneration != generation,
              isDirectOrOfflineAudioSource,
              audioGenerationCurrent(generation),
              phase == .loading || phase == .ready
        else { return }
        audioLoadAttemptGeneration = generation
        let snapshot = await player.loadAudioOptions()
        guard audioGenerationCurrent(generation),
              audioLoadAttemptGeneration == generation,
              isDirectOrOfflineAudioSource
        else { return }
        audioSelection = snapshot ?? .empty
        audioSelectionRevision += 1
        onAudioSelectionChanged?()
        onPresentationChanged?()
    }

    private var isDirectOrOfflineAudioSource: Bool {
        switch sourceKind {
        case .direct, .offline:
            return true
        case .hls, .party, nil:
            return false
        }
    }

    private func audioGenerationCurrent(_ generation: Int) -> Bool {
        generation == sourceGeneration && !isTornDown && !Task.isCancelled
    }
}
