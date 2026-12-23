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
        let pendingRestart = cancelHlsRestart()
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
        let lease = captureSourceLease()
        isBuffering = true
        await release?.value
        await pendingRestart.release?.value
        guard isActiveBurnSwitch(token: token, lease: lease) else {
            return token == burnSwitchGeneration ? .cancelled : .superseded
        }
        do {
            let installedGeneration = try await loadHls(
                itemId: snapshot,
                resume: anchor,
                knownDuration: durationSnapshot,
                volume: volumeSnapshot,
                subtitleTrackId: target
            )
            guard token == burnSwitchGeneration, !Task.isCancelled else { return .superseded }
            guard !tornDown, itemId == snapshot,
                  hlsRestartToken == lease.restartToken,
                  let installedGeneration,
                  installedGeneration == sourceGeneration,
                  source?.kind == .hls,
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
                  itemId == snapshot,
                  hlsRestartToken == lease.restartToken
            else { return .superseded }
            if let mariner = error as? MarinerError, mariner.isUnauthorized {
                fail(error)
                return .unauthorized
            }
            let recoveryLease = SourceLease(
                itemId: snapshot,
                generation: sourceGeneration,
                restartToken: lease.restartToken
            )
            return await recoverBurnSwitch(
                previous: previous,
                anchor: anchor,
                duration: durationSnapshot,
                volume: volumeSnapshot,
                itemId: snapshot,
                token: token,
                lease: recoveryLease,
                message: error.localizedDescription
            )
        }
    }

    /// Starts a fresh solo HLS reader anchored at `contentPosition` through
    /// the existing detach/release/re-mint path. The old reader is detached
    /// and released before a replacement is minted with a fresh client session
    /// id; rate, volume, duration, quality selection and an active burn
    /// request are preserved. Returns the owned restart task so synchronous
    /// transport callers can fence repeated play, close and replacement.
    @discardableResult
    func beginHlsRestart(
        at contentPosition: Double,
        previousContent: Double? = nil,
        playerBeforeContent: Double? = nil
    ) -> Task<Void, Never>? {
        guard source?.kind == .hls || hlsRestartTask != nil else { return nil }
        let activeBurnTrackId = requestedBurnSubtitleTrackId
        let itemSnapshot = itemId
        let durationSnapshot = duration
        let volumeSnapshot = currentVolume
        let previousPosition = previousContent ?? position
        let playerBefore = playerBeforeContent ?? (
            player.hasItem
                ? timebase.contentTime(fromPlayerSeconds: player.currentTimeSeconds)
                : nil
        )
        let previousRestart = hlsRestartTask
        previousRestart?.cancel()
        hlsRestartToken += 1
        let token = hlsRestartToken
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        let release = detach()
        let lease = SourceLease(
            itemId: itemSnapshot,
            generation: sourceGeneration,
            restartToken: token
        )
        position = clampedPosition(contentPosition)
        beginSeekLandingFence(
            target: position,
            previousContent: previousPosition,
            playerBeforeContent: playerBefore
        )
        isBuffering = true
        transition(.loading)
        hlsRestartReleaseTask = release
        let task = Task { [weak self] in
            defer {
                if let self, token == self.hlsRestartToken {
                    self.hlsRestartReleaseTask = nil
                    self.hlsRestartTask = nil
                }
            }
            // A superseded restart may already own a fresh reader. Wait for it
            // to cancel and release that registration before minting another
            // session for the same account.
            await previousRestart?.value
            await release?.value
            guard let self, !Task.isCancelled, self.isCurrentLease(lease) else { return }
            await self.completeHlsRestart(
                itemId: itemSnapshot,
                resume: contentPosition,
                duration: durationSnapshot,
                volume: volumeSnapshot,
                subtitleTrackId: activeBurnTrackId,
                lease: lease
            )
        }
        hlsRestartTask = task
        return task
    }

    /// Backward seeks outside the current HLS window keep an active burn
    /// request on the replacement reader. The engine owns the restart task;
    /// only teardown, cleanup, replacement or a newer restart cancels it.
    func restartHls(at contentPosition: Double) async {
        guard let task = beginHlsRestart(at: contentPosition) else { return }
        await task.value
    }

    private func completeHlsRestart(
        itemId: String,
        resume: Double,
        duration: Double,
        volume: Float?,
        subtitleTrackId: String?,
        lease: SourceLease
    ) async {
        guard isCurrentLease(lease) else { return }
        do {
            try await performHlsStart(
                itemId: itemId,
                resume: resume,
                knownDuration: duration,
                volume: volume,
                subtitleTrackId: subtitleTrackId,
                lease: lease
            )
        } catch is CancellationError {
            // The view went away mid-restart.
        } catch {
            guard !tornDown, !Task.isCancelled,
                  hlsRestartToken == lease.restartToken,
                  itemId == lease.itemId,
                  itemId == self.itemId
            else { return }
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
        lease: SourceLease,
        message: String
    ) async -> PlaybackBurnInOutcome {
        guard token == burnSwitchGeneration, isCurrentLease(lease) else {
            return .superseded
        }
        isBuffering = true
        transition(.loading)
        do {
            let installedGeneration = try await loadHls(
                itemId: itemId,
                resume: anchor,
                knownDuration: duration,
                volume: volume,
                subtitleTrackId: previous
            )
            guard token == burnSwitchGeneration, !Task.isCancelled, !tornDown,
                  self.itemId == itemId,
                  hlsRestartToken == lease.restartToken,
                  let installedGeneration,
                  installedGeneration == sourceGeneration,
                  source?.kind == .hls,
                  requestedBurnSubtitleTrackId == previous
            else { return token == burnSwitchGeneration ? .cancelled : .superseded }
            return .failedRecovered(message: message)
        } catch is CancellationError {
            return token == burnSwitchGeneration && !Task.isCancelled ? .cancelled : .superseded
        } catch {
            guard token == burnSwitchGeneration, !Task.isCancelled, !tornDown,
                  self.itemId == itemId,
                  hlsRestartToken == lease.restartToken
            else { return .superseded }
            if let mariner = error as? MarinerError, mariner.isUnauthorized {
                fail(error)
                return .unauthorized
            }
            fail(error)
            return .failed(message: error.localizedDescription)
        }
    }

    private func isActiveBurnSwitch(token: Int, lease: SourceLease) -> Bool {
        token == burnSwitchGeneration && isCurrentLease(lease)
    }

    private func burnAnchorPosition() -> Double {
        let current = max(0, position.isFinite ? position : 0)
        guard duration > 0 else { return current }
        return min(current, max(0, duration - 1))
    }
}
