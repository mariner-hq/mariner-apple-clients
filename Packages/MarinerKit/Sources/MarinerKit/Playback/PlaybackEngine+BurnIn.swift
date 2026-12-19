import Foundation

extension PlaybackEngine {
    /// Re-mints the solo HLS reader with a new burn-in request (or clears it
    /// with `nil`) anchored at the current content position. A fresh client
    /// session id, playback intent, rate, quality preference and duration are
    /// retained. If the burn request fails, playback recovers with the
    /// previous burn setting so the player keeps working; the failure is
    /// returned to the caller for honest retry/revert UI.
    @discardableResult
    public func switchBurnSubtitle(to trackId: String?) async -> PlaybackBurnInOutcome {
        guard !tornDown, !Task.isCancelled, service != nil,
              source?.kind == .hls || isBurnSwitchInFlight,
              phase == .loading || phase == .ready
        else { return .unsupported }
        let target = trackId?.trimmedNonEmpty
        let previous = requestedBurnSubtitleTrackId
        guard isBurnSwitchInFlight || target != previous else { return .applied }
        let snapshot = itemId
        let anchor = burnAnchorPosition()
        let durationSnapshot = duration
        let volumeSnapshot = currentVolume
        burnSwitchGeneration += 1
        let token = burnSwitchGeneration
        isBurnSwitchInFlight = true
        defer {
            if token == burnSwitchGeneration { isBurnSwitchInFlight = false }
        }
        didReachEnd = false
        transition(.loading)
        let release = detach()
        isBuffering = true
        await release?.value
        guard isActiveBurnSwitch(token: token, itemId: snapshot) else {
            return token == burnSwitchGeneration ? .cancelled : .superseded
        }
        do {
            try await loadHls(
                itemId: snapshot,
                resume: anchor,
                knownDuration: durationSnapshot,
                volume: volumeSnapshot,
                subtitleTrackId: target
            )
            guard token == burnSwitchGeneration, !Task.isCancelled else { return .superseded }
            guard !tornDown, itemId == snapshot, source?.kind == .hls,
                  requestedBurnSubtitleTrackId == target
            else {
                if Task.isCancelled { return .cancelled }
                return token == burnSwitchGeneration ? .cancelled : .superseded
            }
            return .applied
        } catch is CancellationError {
            return token == burnSwitchGeneration && !Task.isCancelled ? .cancelled : .superseded
        } catch {
            guard token == burnSwitchGeneration, !Task.isCancelled, !tornDown,
                  itemId == snapshot
            else { return .superseded }
            if let mariner = error as? MarinerError, mariner.isUnauthorized {
                fail(error)
                return .unauthorized
            }
            return await recoverBurnSwitch(
                previous: previous,
                anchor: anchor,
                duration: durationSnapshot,
                volume: volumeSnapshot,
                itemId: snapshot,
                token: token,
                message: error.localizedDescription
            )
        }
    }

    /// Backward seeks outside the current HLS window keep an active burn
    /// request on the replacement reader.
    func restartHls(at contentPosition: Double) async {
        guard source?.kind == .hls else { return }
        let activeBurnTrackId = requestedBurnSubtitleTrackId
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        let release = detach()
        let generation = sourceGeneration
        isBuffering = true
        transition(.loading)
        await release?.value
        guard isCurrent(generation) else { return }
        do {
            try await startHls(
                itemId: itemId,
                resume: contentPosition,
                knownDuration: duration,
                volume: currentVolume,
                subtitleTrackId: activeBurnTrackId
            )
        } catch is CancellationError {
            // The view went away mid-restart.
        } catch {
            guard !tornDown, !Task.isCancelled else { return }
            fail(error)
        }
    }

    private func recoverBurnSwitch(
        previous: String?,
        anchor: Double,
        duration: Double,
        volume: Float?,
        itemId: String,
        token: Int,
        message: String
    ) async -> PlaybackBurnInOutcome {
        guard token == burnSwitchGeneration, !Task.isCancelled, !tornDown,
              self.itemId == itemId
        else { return .superseded }
        isBuffering = true
        transition(.loading)
        do {
            try await loadHls(
                itemId: itemId,
                resume: anchor,
                knownDuration: duration,
                volume: volume,
                subtitleTrackId: previous
            )
            guard token == burnSwitchGeneration, !Task.isCancelled, !tornDown,
                  self.itemId == itemId
            else { return .superseded }
            guard source?.kind == .hls, requestedBurnSubtitleTrackId == previous else {
                return token == burnSwitchGeneration ? .cancelled : .superseded
            }
            return .failedRecovered(message: message)
        } catch is CancellationError {
            return token == burnSwitchGeneration && !Task.isCancelled ? .cancelled : .superseded
        } catch {
            guard token == burnSwitchGeneration, !Task.isCancelled, !tornDown,
                  self.itemId == itemId
            else { return .superseded }
            if let mariner = error as? MarinerError, mariner.isUnauthorized {
                fail(error)
                return .unauthorized
            }
            fail(error)
            return .failed(message: error.localizedDescription)
        }
    }

    private func isActiveBurnSwitch(token: Int, itemId: String) -> Bool {
        token == burnSwitchGeneration && !tornDown && !Task.isCancelled && self.itemId == itemId
    }

    private func burnAnchorPosition() -> Double {
        let current = max(0, position.isFinite ? position : 0)
        guard duration > 0 else { return current }
        return min(current, max(0, duration - 1))
    }
}
