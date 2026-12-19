import Foundation

/// Native solo direct-file audio track selection on `PlaybackEngine`.
@MainActor
public extension PlaybackEngine {
    /// Native audible options exposed by AVFoundation for the installed direct
    /// or local offline item. HLS, party and other sources stay hidden.
    var audioOptions: [PlaybackAudioOption] { audio.selection.options }
    var selectedAudioOptionID: String? { audio.selection.selectedOptionID }
    var selectedAudioOption: PlaybackAudioOption? { audio.selection.selectedOption }
    var supportsAudioTrackSelection: Bool {
        guard audio.supportsNativeSelection,
              !isTornDown,
              isDirectOrOfflineAudioSource,
              phase == .loading || phase == .ready
        else { return false }
        return audio.selection.hasMeaningfulChoices
    }
    /// Reliable language of the effective AVFoundation audio option for direct
    /// or local playback, used to align `foreign_audio` subtitle selection.
    var selectedAudioLanguage: String? {
        guard isDirectOrOfflineAudioSource else { return nil }
        return audio.selection.selectedLanguageCode
    }
    var audioSelectionApplyFailed: Bool { audio.applyFailed }

    /// Applies a native audible option to the current direct or local offline
    /// item. A menu action captured for a previous item or option load is
    /// rejected before reaching the player; pending selections settle through
    /// `mediaSelectionDidChangeNotification`, and failures stay visible.
    @discardableResult
    func selectAudioOption(
        _ id: String,
        state: PlaybackAudioState? = nil
    ) -> PlaybackAudioSelectionResult {
        if let state, state != audioState { return .stale }
        guard supportsAudioTrackSelection, audio.containsOption(id) else {
            return .unavailable
        }
        let previousSelection = audio.selection
        let previousFailure = audio.applyFailed
        let result = audio.apply(audio.select(id), requestedID: id)
        if audio.selection != previousSelection || audio.applyFailed != previousFailure {
            onAudioSelectionChanged?()
            onPresentationChanged?()
        }
        return result
    }
}

extension PlaybackEngine {
    func resetAudioSelection() {
        audio.reset()
    }

    func handleAudioSelectionChanged(_ snapshot: PlaybackAudioSelection) {
        guard isDirectOrOfflineAudioSource, audio.applyChanged(snapshot) else { return }
        onAudioSelectionChanged?()
        onPresentationChanged?()
    }

    func handleAudioSelectionApplyFailed(_ snapshot: PlaybackAudioSelection) {
        guard isDirectOrOfflineAudioSource, audio.applyFailure(snapshot) else { return }
        onAudioSelectionChanged?()
        onPresentationChanged?()
    }

    var isDirectOrOfflineAudioSource: Bool {
        switch sourceKind {
        case .direct, .offline:
            return true
        case .hls, .party, nil:
            return false
        }
    }
}
