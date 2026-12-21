import Foundation
import MarinerKit

/// Track options for one solo playback session: native AVFoundation audio
/// selection and subtitle discovery, burn-in requests and stale-state fencing.
extension MacPlayerModel {
    @discardableResult
    func selectAudioOption(
        _ id: String,
        state: PlaybackAudioState
    ) -> PlaybackAudioSelectionResult {
        engine.selectAudioOption(id, state: state)
    }

    func selectSubtitle(
        _ id: String?,
        client: MarinerClient,
        state: SubtitleState? = nil
    ) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.selectSubtitle(id, itemID: itemId, using: client)
    }

    var canBurnInImageSubtitles: Bool {
        engine.sourceKind == .hls && !isOfflinePlayback
    }

    var requestedBurnSubtitleTrackId: String? {
        engine.requestedBurnSubtitleTrackId
    }

    var isSubtitleBurnInPending: Bool { burnInController.isPending }

    var pendingBurnSubtitleTrackId: String? { burnInController.pendingBurnTrackId }

    var subtitleBurnFailure: SubtitleBurnInFailure? { burnInController.failure }

    func canSelectSubtitleTrack(_ track: SubtitleTrack) -> Bool {
        if track.servable { return true }
        guard subtitleSession.allowsImageBurnInSelection,
              canBurnInImageSubtitles
        else { return false }
        return SubtitleSelection.isVerifiedBurnableImageTrack(track, itemID: itemId)
    }

    func retrySubtitleBurn(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.retry(itemID: itemId, using: client)
    }

    func revertSubtitleBurn(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.revert(itemID: itemId, using: client)
    }

    /// Retries track discovery or the current subtitle track after its failure.
    func retrySubtitles(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await subtitleSession.retry(
            using: client,
            preference: subtitlePreference
        )
    }

    func isCurrentSubtitleState(_ state: SubtitleState?) -> Bool {
        guard let state else { return true }
        return state == subtitleState
    }

    var subtitlePreference: SubtitleSelectionPreference {
        SubtitleSelectionPreference(
            settings: settings,
            audioLanguage: activeAudioLanguage
        )
    }

    /// Prefer the effective AVFoundation option for direct/offline playback.
    /// An effective option with an unknown language stays unknown rather than
    /// falling back to technical track zero; technical metadata only fills in
    /// when AVFoundation exposes no effective option.
    private var activeAudioLanguage: String? {
        PlaybackAudioLanguage.subtitleAudioLanguage(
            effectiveOption: engine.selectedAudioOption,
            technicalPrimary: primaryAudioLanguage
        )
    }

    func cancelAudioPreferenceTask() {
        audioPreferenceRevision += 1
        audioPreferenceTask?.cancel()
        audioPreferenceTask = nil
    }

    /// Loads the seek preview manifest once playback is ready and polls while
    /// generation is pending, matching the shared player extras contract.
    func loadTrickplay(itemId: String, client: MarinerClient, generation: Int) async {
        guard isCurrent(generation), !Task.isCancelled else { return }
        do {
            if let manifest = try await client.trickplayManifest(itemId: itemId) {
                guard isCurrent(generation) else { return }
                updateTrickplay(manifest)
            } else if isCurrent(generation) {
                extrasPoller.startTrickplayPolling(
                    itemId: itemId,
                    client: client,
                    onManifest: { [weak self] manifest in
                        guard let self, self.isCurrent(generation) else { return }
                        self.updateTrickplay(manifest)
                    },
                    onUnauthorized: { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        self.engine.markAuthExpired()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
        } catch {
            // Trickplay is optional.
        }
    }

    func audioSelectionChanged() {
        guard !isOfflinePlayback, let client, !engine.isTornDown else { return }
        let language = activeAudioLanguage
        guard !hasPublishedSubtitleAudioLanguage || language != lastSubtitleAudioLanguage else {
            return
        }
        hasPublishedSubtitleAudioLanguage = true
        lastSubtitleAudioLanguage = language
        cancelAudioPreferenceTask()
        let revision = audioPreferenceRevision
        let generation = loadGeneration
        let preference = subtitlePreference
        audioPreferenceTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.isCurrent(generation),
                  self.audioPreferenceRevision == revision,
                  !self.isOfflinePlayback,
                  self.activeAudioLanguage == language
            else { return }
            _ = await self.subtitleSession.updatePreference(preference, using: client)
        }
    }
}
