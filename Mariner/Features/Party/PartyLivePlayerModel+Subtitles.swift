import Foundation
import MarinerKit

/// Sidecar text subtitles and shared image burn-in controls for the live party
/// player. Text tracks are personal to this device; burned-in image tracks are
/// the server-owned shared room control.
extension PartyLivePlayerModel {
    func startSubtitleDiscovery(itemId: String) {
        subtitleTask?.cancel()
        subtitleDiscoveryPhase = .loading
        burnableSubtitleTracks = []
        subtitleSession.reset(itemID: itemId)
        let generation = generation
        subtitleTask = Task { [weak self] in
            guard let self else { return }
            async let preferencesResult: PreferencesResponse? = try? await self.client.preferences()
            async let technicalResult: TechnicalInfo? = try? await self.client.technicalInfo(itemId: itemId)
            let (preferences, technical) = await (preferencesResult, technicalResult)
            guard !Task.isCancelled,
                  self.generation == generation,
                  self.detail?.itemId == itemId,
                  !self.leftParty
            else { return }
            if let preferences {
                let loaded = PlaybackPreferences(response: preferences)
                self.settings = loaded
                if !self.volumeTouched {
                    self.volumePercent = Double(loaded.defaultVolume)
                    self.applyVolume()
                }
            }
            self.primaryAudioLanguage = technical?.primaryAudioLanguage
            let preference = SubtitleSelectionPreference(
                settings: self.settings,
                audioLanguage: self.primaryAudioLanguage
            )
            let outcome = await self.subtitleSession.loadTracks(
                itemId: itemId,
                using: self.client,
                preference: preference
            )
            guard !Task.isCancelled,
                  self.generation == generation,
                  self.detail?.itemId == itemId,
                  !self.leftParty
            else { return }
            switch outcome {
            case .loaded:
                self.burnableSubtitleTracks = PartySharedSubtitles.burnableTracks(
                    from: self.subtitleSession.tracks,
                    itemID: itemId
                )
                self.subtitleDiscoveryPhase = .loaded
                if self.effectiveSharedBurnTrackId != nil {
                    self.subtitleSession.setTextOverlaySuppressed(true)
                    if self.subtitleSession.selectedSubtitleId != nil {
                        _ = await self.subtitleSession.selectSubtitle(nil, using: self.client)
                    }
                }
            case .failed, .unauthorized, .stale:
                self.subtitleDiscoveryPhase = .failed
            }
        }
    }

    func retrySubtitles() {
        guard let itemId = detail?.itemId, !itemId.isEmpty else { return }
        if subtitleDiscoveryPhase == .failed || subtitleSession.discoveryState == .failed {
            startSubtitleDiscovery(itemId: itemId)
            return
        }
        let preference = SubtitleSelectionPreference(
            settings: settings,
            audioLanguage: primaryAudioLanguage
        )
        Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await self.subtitleSession.retry(using: self.client, preference: preference)
        }
    }

    func selectSidecarSubtitle(_ id: String?) async {
        guard detail?.itemId != nil, !Task.isCancelled, !leftParty else { return }
        if id != nil || effectiveSharedBurnTrackId == nil {
            subtitleSession.setTextOverlaySuppressed(false)
        }
        _ = await subtitleSession.selectSubtitle(id, using: client)
    }

    @discardableResult
    func adjustSubtitleSyncOffset(by delta: Double) -> Double {
        subtitleSession.adjustSyncOffset(by: delta)
        return subtitleSession.syncOffset
    }

    func resetSubtitleSyncOffset() {
        subtitleSession.setSyncOffset(0)
    }

    func setSubtitleStyle(_ style: SubtitleStyle) {
        subtitleSession.setStyle(style)
    }

    // MARK: - Shared burn-in

    func selectSharedBurnTrack(_ trackID: String) async {
        guard let itemId = detail?.itemId,
              PartySharedSubtitles.contains(
                  trackID: trackID,
                  in: burnableSubtitleTracks,
                  itemID: itemId
              ),
              burnTracker.shouldSendSelect(trackID, currentSharedTrackId: sharedBurnTrackId)
        else { return }
        subtitleSession.setTextOverlaySuppressed(true)
        if subtitleSession.selectedSubtitleId != nil {
            _ = await subtitleSession.selectSubtitle(nil, using: client)
        }
        await requestSharedBurn(trackId: trackID)
    }

    func clearSharedBurn() async {
        guard burnTracker.shouldSendClear(currentSharedTrackId: sharedBurnTrackId) else { return }
        await requestSharedBurn(trackId: nil)
    }

    private func requestSharedBurn(trackId: String?) async {
        let target = trackId?.trimmedNonEmpty
        var next = burnTracker
        next.begin(select: target)
        guard let pending = next.pending else { return }
        burnTracker = next
        burnRequestFailed = false
        scheduleBurnTimeout(for: pending)
        let sent = await sendControl(.setSubtitle(trackId: target))
        guard !sent else { return }
        var current = burnTracker
        if current.pending == pending {
            current.fail()
            burnTracker = current
            burnTimeoutTask?.cancel()
            burnTimeoutTask = nil
            if effectiveSharedBurnTrackId == nil {
                subtitleSession.setTextOverlaySuppressed(false)
            }
            if !leftParty && !engine.isTornDown {
                burnRequestFailed = true
            }
        }
    }

    func scheduleBurnTimeout(for pending: PartyBurnRequestTracker.Pending) {
        burnTimeoutTask?.cancel()
        burnTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.burnTracker.pending == pending else { return }
            var next = self.burnTracker
            next.expire(pending)
            self.burnTracker = next
            self.burnTimeoutTask = nil
            if self.effectiveSharedBurnTrackId == nil {
                self.subtitleSession.setTextOverlaySuppressed(false)
            }
        }
    }

    func observeSharedBurn(_ sharedTrackId: String?) {
        var next = burnTracker
        if next.observe(sharedTrackId: sharedTrackId) {
            burnTracker = next
            burnTimeoutTask?.cancel()
            burnTimeoutTask = nil
            burnRequestFailed = false
        }
        let roomBurnChanged: Bool
        if !hasSeenRoomSharedBurn {
            hasSeenRoomSharedBurn = true
            previousRoomSharedBurnTrackId = sharedTrackId
            roomBurnChanged = sharedTrackId != nil
        } else {
            roomBurnChanged = sharedTrackId != previousRoomSharedBurnTrackId
            previousRoomSharedBurnTrackId = sharedTrackId
        }
        guard roomBurnChanged else { return }
        guard sharedTrackId != nil else {
            subtitleSession.setTextOverlaySuppressed(false)
            return
        }
        subtitleSession.setTextOverlaySuppressed(true)
        guard subtitleSession.selectedSubtitleId != nil else { return }
        let generation = generation
        let itemId = detail?.itemId
        Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard self.generation == generation,
                  self.detail?.itemId == itemId,
                  !self.leftParty
            else { return }
            _ = await self.subtitleSession.selectSubtitle(nil, using: self.client)
        }
    }
}
