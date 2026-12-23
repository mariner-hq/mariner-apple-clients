import Foundation

/// Seek planning for solo, offline and party playback. HLS streams only seek
/// natively inside the currently seekable transcoded window; targets outside
/// it re-mint a reader anchored at the target with a new client session id.
extension PlaybackEngine {
    static let hlsEndRunwaySeconds: Double = 1

    /// Stale periodic ticks from before a seek can arrive after it lands. Keep
    /// the pre-seek position as a fence: a tick around that old position is
    /// ignored once, while a tick at the target or a real later position
    /// updates playback and clears the fence.
    var seekLandingTolerance: Double {
        max(0.75, playbackRate * 0.35)
    }

    func beginSeekLandingFence(
        target: Double,
        previousContent: Double?,
        playerBeforeContent: Double?
    ) {
        seekLandingContentSeconds = target.isFinite ? target : 0
        seekPreviousContentSeconds = previousContent
        seekPlayerBeforeContentSeconds = playerBeforeContent
    }

    func updateSeekLandingTarget(_ target: Double) {
        guard seekLandingContentSeconds != nil, target.isFinite else { return }
        seekLandingContentSeconds = target
    }

    func clearSeekLandingFence() {
        seekLandingContentSeconds = nil
        seekPreviousContentSeconds = nil
        seekPlayerBeforeContentSeconds = nil
    }

    public func seekPlayer(toPlayerSeconds seconds: Double) async {
        guard !tornDown, !Task.isCancelled, player.hasItem, seconds.isFinite else { return }
        await player.seek(toSeconds: clampedPlayerSeconds(seconds))
    }

    public func seek(toContentSeconds target: Double) async {
        guard target.isFinite, !tornDown, !Task.isCancelled else { return }
        if initialSeekInFlight {
            let clamped = clampedPosition(target)
            pendingSeekContentSeconds = clamped
            position = clamped
            updateSeekLandingTarget(clamped)
            didReachEnd = false
            onPresentationChanged?()
            return
        }
        if hlsRestartTask != nil {
            await seekDuringHlsRestart(to: target)
            return
        }
        guard player.hasItem, let source else { return }
        didReachEnd = false
        let previousContent = position
        let playerBeforeContent = timebase.contentTime(fromPlayerSeconds: player.currentTimeSeconds)
        let token = beginSeek()
        let clamped = clampedPosition(target)
        switch source.kind {
        case .direct, .offline:
            await performNativeSeek(
                toPlayerSeconds: clamped,
                contentTarget: clamped,
                token: token,
                previousContent: previousContent,
                playerBeforeContent: playerBeforeContent
            )
        case .hls:
            await performHlsSeek(
                to: target,
                token: token,
                previousContent: previousContent,
                playerBeforeContent: playerBeforeContent
            )
        case .party:
            let mediaTarget = timebase.playerTime(forContentSeconds: clamped)
            await performNativeSeek(
                toPlayerSeconds: mediaTarget,
                contentTarget: clamped,
                token: token,
                previousContent: previousContent,
                playerBeforeContent: playerBeforeContent
            )
        }
    }

    func clampedPlayerSeconds(_ target: Double) -> Double {
        let nonnegative = max(0, target.isFinite ? target : 0)
        guard duration > 0 else { return nonnegative }
        return min(nonnegative, max(0, duration - windowStart))
    }

    func hlsRestartAnchor(for contentSeconds: Double) -> Double {
        let clamped = clampedPosition(contentSeconds)
        guard duration > 0 else { return clamped }
        return min(clamped, max(0, duration - Self.hlsEndRunwaySeconds))
    }

    private func beginSeek() -> Int {
        seekGeneration &+= 1
        activeNativeSeekToken = nil
        return seekGeneration
    }

    private func seekDuringHlsRestart(to target: Double) async {
        let anchor = hlsRestartAnchor(for: target)
        didReachEnd = false
        let previous = seekPreviousContentSeconds ?? position
        await waitForHlsRestart(
            at: anchor,
            previousContent: previous,
            playerBeforeContent: seekPlayerBeforeContentSeconds
        )
    }

    private func waitForHlsRestart(
        at anchor: Double,
        previousContent: Double?,
        playerBeforeContent: Double?
    ) async {
        guard let task = beginHlsRestart(
            at: anchor,
            previousContent: previousContent,
            playerBeforeContent: playerBeforeContent
        ) else { return }
        onPresentationChanged?()
        // The engine owns the detached reader and its replacement session.
        // Cancelling only the caller must not cancel this task after detach,
        // which would otherwise leave a loading phase with no source or retry.
        await task.value
    }

    private func claimNativeSeekCompletion(token: Int) -> Bool {
        guard token == seekGeneration, activeNativeSeekToken == token else { return false }
        activeNativeSeekToken = nil
        return true
    }

    private func reconcileNativeSeekPosition() {
        clearSeekLandingFence()
        guard !tornDown else { return }
        let seconds = player.currentTimeSeconds
        if seconds.isFinite {
            position = clampedPosition(timebase.contentTime(fromPlayerSeconds: seconds))
        }
        onPresentationChanged?()
    }

    private func performNativeSeek(
        toPlayerSeconds seconds: Double,
        contentTarget: Double,
        token: Int,
        previousContent: Double,
        playerBeforeContent: Double
    ) async {
        position = contentTarget
        beginSeekLandingFence(
            target: contentTarget,
            previousContent: previousContent,
            playerBeforeContent: playerBeforeContent
        )
        onPresentationChanged?()
        activeNativeSeekToken = token
        let landed = await player.seekAndReportCompletion(toSeconds: max(0, seconds))
        guard claimNativeSeekCompletion(token: token) else { return }
        guard !tornDown else { return }
        guard !Task.isCancelled, landed else {
            // A cancelled or rejected native seek must not leave the bar ahead
            // of the media or block future live clock ticks.
            reconcileNativeSeekPosition()
            return
        }
    }

    private func performHlsSeek(
        to target: Double,
        token: Int,
        previousContent: Double,
        playerBeforeContent: Double
    ) async {
        guard source?.kind == .hls else { return }
        let clamped = clampedPosition(target)
        let mediaTarget = max(0, clamped - windowStart)
        let canSeekNatively = clamped >= windowStart
            && player.isPlayerTimeSeekable(mediaTarget)
        if canSeekNatively {
            position = clamped
            beginSeekLandingFence(
                target: clamped,
                previousContent: previousContent,
                playerBeforeContent: playerBeforeContent
            )
            onPresentationChanged?()
            activeNativeSeekToken = token
            let landed = await player.seekAndReportCompletion(toSeconds: mediaTarget)
            guard claimNativeSeekCompletion(token: token) else { return }
            guard !tornDown else { return }
            guard !Task.isCancelled else {
                reconcileNativeSeekPosition()
                return
            }
            guard landed else {
                guard source?.kind == .hls else {
                    reconcileNativeSeekPosition()
                    return
                }
                // The transcoded window may have changed while AVPlayer sought.
                // Re-anchor instead of leaving the progress bar ahead of the media.
                let anchor = hlsRestartAnchor(for: clamped)
                await waitForHlsRestart(
                    at: anchor,
                    previousContent: previousContent,
                    playerBeforeContent: playerBeforeContent
                )
                return
            }
            guard source?.kind == .hls else {
                reconcileNativeSeekPosition()
                return
            }
            return
        }
        let anchor = hlsRestartAnchor(for: clamped)
        await waitForHlsRestart(
            at: anchor,
            previousContent: previousContent,
            playerBeforeContent: playerBeforeContent
        )
    }
}
