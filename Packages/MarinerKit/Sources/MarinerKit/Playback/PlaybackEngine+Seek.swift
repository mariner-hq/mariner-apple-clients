import Foundation

/// Seek planning for solo, offline and party playback. HLS streams only seek
/// natively inside the currently seekable transcoded window; targets outside
/// it re-mint a reader anchored at the target with a new client session id.
extension PlaybackEngine {
    static let hlsEndRunwaySeconds: Double = 1
    static let speculativeProgressAdvanceThreshold: Double = 0.25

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
        let pendingConfirmed = pendingSpeculativeSeek != nil
            ? seekPreviousContentSeconds
            : nil
        let previousContent = pendingConfirmed ?? position
        let playerBeforeContent = pendingConfirmed
            ?? timebase.contentTime(fromPlayerSeconds: player.currentTimeSeconds)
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
        retirePendingSpeculativeSeek(.cancelled)
        cancelSpeculativePlaybackConfirmation(clearTarget: true)
        seekGeneration &+= 1
        activeNativeSeekToken = nil
        return seekGeneration
    }

    func retirePendingSpeculativeSeek(
        _ outcome: SpeculativeNativeSeekOutcome = .cancelled
    ) {
        let pending = pendingSpeculativeSeek
        pendingSpeculativeSeek = nil
        pending?.finish(outcome)
    }

    func reconcileSpeculativeStateBeforeFailure() {
        reconcilePendingSpeculativeSeekForProgress()
        cancelSpeculativePlaybackConfirmation(clearTarget: true)
    }

    func cancelSpeculativePlaybackConfirmation(clearTarget: Bool) {
        speculativePlaybackConfirmationToken &+= 1
        speculativePlaybackConfirmationTask?.cancel()
        speculativePlaybackConfirmationTask = nil
        if clearTarget {
            speculativePlaybackTarget = nil
            speculativePlaybackBaseline = nil
        }
    }

    func noteSpeculativePlaybackProgress(_ contentSeconds: Double) {
        guard let baseline = speculativePlaybackBaseline else { return }
        if contentSeconds > baseline + Self.speculativeProgressAdvanceThreshold {
            cancelSpeculativePlaybackConfirmation(clearTarget: true)
        }
    }

    func scheduleSpeculativePlaybackConfirmationIfNeeded() {
        guard let target = speculativePlaybackTarget,
              speculativePlaybackBaseline != nil,
              speculativePlaybackConfirmationTask == nil
        else { return }
        guard !tornDown, source?.kind == .hls, phase == .ready, player.hasItem,
              shouldPlayWhenReady, !interrupted, !localPlaybackHold, !didReachEnd
        else { return }
        cancelSpeculativePlaybackConfirmation(clearTarget: false)
        let token = speculativePlaybackConfirmationToken
        let lease = captureSourceLease()
        let seekGenerationSnapshot = seekGeneration
        let sleep = speculativeProgressSleep
        let timeout = speculativeProgressTimeout
        speculativePlaybackConfirmationTask = Task { @MainActor [weak self] in
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.confirmSpeculativePlaybackProgress(
                token: token,
                lease: lease,
                seekGeneration: seekGenerationSnapshot,
                target: target
            )
        }
    }

    private func confirmSpeculativePlaybackProgress(
        token: Int,
        lease: SourceLease,
        seekGeneration: Int,
        target: Double
    ) async {
        guard token == speculativePlaybackConfirmationToken else { return }
        speculativePlaybackConfirmationTask = nil
        guard speculativePlaybackTarget == target,
              let baseline = speculativePlaybackBaseline
        else { return }
        let actualPlayerSeconds = player.currentTimeSeconds
        if actualPlayerSeconds.isFinite {
            let content = clampedPosition(
                timebase.contentTime(fromPlayerSeconds: actualPlayerSeconds)
            )
            if content > baseline + Self.speculativeProgressAdvanceThreshold {
                cancelSpeculativePlaybackConfirmation(clearTarget: true)
                return
            }
        }
        guard !tornDown, !Task.isCancelled, isCurrentLease(lease),
              self.seekGeneration == seekGeneration,
              source?.kind == .hls, phase == .ready, player.hasItem,
              shouldPlayWhenReady, !interrupted, !localPlaybackHold, !didReachEnd
        else { return }
        cancelSpeculativePlaybackConfirmation(clearTarget: true)
        let anchor = hlsRestartAnchor(for: baseline)
        await waitForHlsRestart(
            at: anchor,
            previousContent: baseline,
            playerBeforeContent: nil
        )
    }

    /// A teardown or item replacement must record the media position the
    /// viewer actually had before an unresolved speculative seek, never the
    /// speculative target AVPlayer may report while the seek is unfinished.
    func reconcilePendingSpeculativeSeekForProgress() {
        guard pendingSpeculativeSeek != nil else { return }
        let previous = seekPreviousContentSeconds
        retirePendingSpeculativeSeek(.cancelled)
        activeNativeSeekToken = nil
        clearSeekLandingFence()
        if let previous, previous.isFinite {
            position = clampedPosition(previous)
            return
        }
        let seconds = player.currentTimeSeconds
        if seconds.isFinite {
            position = clampedPosition(
                timebase.contentTime(fromPlayerSeconds: seconds)
            )
        }
    }

    private func speculativeNativeSeek(
        toPlayerSeconds seconds: Double
    ) async -> SpeculativeNativeSeekOutcome {
        guard !Task.isCancelled else { return .cancelled }
        let waiter = SpeculativeSeekWaiter()
        let previous = pendingSpeculativeSeek
        pendingSpeculativeSeek = waiter
        previous?.finish(.cancelled)
        let seekTask = Task { @MainActor [weak self] in
            guard let self else {
                waiter.finish(.cancelled)
                return
            }
            let landed = await self.player.seekAndReportCompletion(
                toSeconds: max(0, seconds)
            )
            waiter.finish(landed ? .landed : .rejected)
        }
        let sleep = speculativeSeekSleep
        let timeout = speculativeSeekTimeout
        let timeoutTask = Task { @MainActor in
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            waiter.finish(.timedOut)
        }
        waiter.attach(seekTask: seekTask, timeoutTask: timeoutTask)
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.install(continuation)
            }
        } onCancel: {
            waiter.finish(.cancelled)
        }
        if pendingSpeculativeSeek === waiter {
            pendingSpeculativeSeek = nil
        }
        return outcome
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

    private func reconcileCancelledNativeSeek(
        speculative: Bool,
        previousContent: Double
    ) {
        if speculative {
            clearSeekLandingFence()
            position = clampedPosition(previousContent)
            onPresentationChanged?()
        } else {
            reconcileNativeSeekPosition()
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
        let seekability = player.nativeSeekability(for: mediaTarget)
        let canSeekNatively = clamped >= windowStart && seekability != .none
        if canSeekNatively {
            let speculative = seekability == .speculative
            position = clamped
            beginSeekLandingFence(
                target: clamped,
                previousContent: previousContent,
                playerBeforeContent: playerBeforeContent
            )
            onPresentationChanged?()
            activeNativeSeekToken = token
            let outcome: SpeculativeNativeSeekOutcome
            if speculative {
                outcome = await speculativeNativeSeek(toPlayerSeconds: mediaTarget)
            } else {
                let landed = await player.seekAndReportCompletion(toSeconds: mediaTarget)
                outcome = landed ? .landed : .rejected
            }
            guard claimNativeSeekCompletion(token: token) else { return }
            guard !tornDown else { return }
            if Task.isCancelled {
                reconcileCancelledNativeSeek(
                    speculative: speculative,
                    previousContent: previousContent
                )
                return
            }
            switch outcome {
            case .landed:
                guard source?.kind == .hls else {
                    reconcileNativeSeekPosition()
                    return
                }
                if speculative {
                    let actualPlayerSeconds = player.currentTimeSeconds
                    let landedBaseline: Double
                    if actualPlayerSeconds.isFinite {
                        if abs(actualPlayerSeconds - mediaTarget) > seekLandingTolerance {
                            let anchor = hlsRestartAnchor(for: clamped)
                            await waitForHlsRestart(
                                at: anchor,
                                previousContent: previousContent,
                                playerBeforeContent: playerBeforeContent
                            )
                            return
                        }
                        landedBaseline = clampedPosition(
                            timebase.contentTime(
                                fromPlayerSeconds: actualPlayerSeconds
                            )
                        )
                    } else {
                        landedBaseline = clamped
                    }
                    speculativePlaybackTarget = clamped
                    speculativePlaybackBaseline = landedBaseline
                    scheduleSpeculativePlaybackConfirmationIfNeeded()
                }
                return
            case .timedOut, .rejected:
                guard source?.kind == .hls else {
                    reconcileNativeSeekPosition()
                    return
                }
                guard phase == .loading || phase == .ready else { return }
                // The transcoded window may have changed, or a speculative
                // buffered seek did not land. Re-anchor once through the
                // existing fresh-reader path instead of leaving the bar ahead
                // of the media.
                let anchor = hlsRestartAnchor(for: clamped)
                await waitForHlsRestart(
                    at: anchor,
                    previousContent: previousContent,
                    playerBeforeContent: playerBeforeContent
                )
                return
            case .cancelled:
                guard source?.kind == .hls else {
                    reconcileNativeSeekPosition()
                    return
                }
                reconcileCancelledNativeSeek(
                    speculative: speculative,
                    previousContent: previousContent
                )
                return
            }
        }
        let anchor = hlsRestartAnchor(for: clamped)
        await waitForHlsRestart(
            at: anchor,
            previousContent: previousContent,
            playerBeforeContent: playerBeforeContent
        )
    }
}
