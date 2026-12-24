import AVFoundation
import MarinerKit

extension MacPlayerModel {
    var presentationPhase: Phase {
        phase == .ready && startup.awaitsOutput(for: engine) ? .loading : phase
    }

    var loadingPhase: MacPlayerLoadingPhase {
        plan != nil || engine.hasPlayerItem ? .starting : .preparing
    }

    func observeDisplay(_ layer: AVPlayerLayer) {
        guard !engine.isTornDown, let avPlayer else { return }
        startup.observe(layer, generation: engine.presentationGeneration, on: avPlayer) { [weak self] in
            self?.checkPlaybackOutput()
        }
        checkPlaybackOutput()
    }

    func checkPlaybackOutput() {
        guard let avPlayer else { return }
        startup.checkOutput(for: engine, on: avPlayer)
    }

    func togglePlayback() {
        guard engine.phase == .ready else { return }
        setPlaying(!isPlaying)
    }

    private func setPlaying(_ play: Bool) {
        startup.pausedByViewer = !play
        if play {
            engine.play()
        } else {
            engine.pause()
        }
    }

    var didFallBackToHLS: Bool { engine.didFallBackToHLS }

    var modeLabel: String? {
        guard let plan else { return nil }
        if engine.didFallBackToHLS || engine.sourceKind == .hls {
            return AppLanguage.strings.player.adaptiveStream
        }
        switch plan.mode {
        case .direct: return AppLanguage.strings.player.directPlay
        case .hls: return AppLanguage.strings.player.adaptiveStream
        }
    }

    var activeSkipMarker: MediaMarker? {
        markers?.activeSkipMarker(at: position)
    }

    func configureSystemIntegration() {
        systemIntegration?.start(
            onPlay: { [weak self] in self?.setPlaying(true) },
            onPause: { [weak self] in self?.setPlaying(false) },
            onToggle: { [weak self] in self?.togglePlayback() },
            onSeek: { [weak self] target in await self?.seek(to: target) }
        )
        updateSystemNowPlaying()
    }

    /// Clears Now Playing metadata and remote commands once a session enters
    /// a terminal phase, while loading and ready keep the integration active.
    func phaseDidChange(_ phase: Phase) {
        switch phase {
        case .failed, .unavailable:
            systemIntegration?.stop()
        case .idle, .loading, .ready:
            break
        }
    }

    func updateSystemNowPlaying() {
        systemIntegration?.updateNowPlaying(
            title: item?.displayTitle,
            subtitle: item?.contextLabel,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            playbackRate: playbackRate
        )
    }
}

/// Shared best-effort markers and trickplay loading for solo and party player
/// models. Optional extras never fail playback; unauthorized responses expire
/// the shared session, and pending analysis/generation polls through the
/// model's `PlayerExtrasPoller`.
@MainActor
enum MacPlayerItemExtras {
    /// Returns false when a newer load or teardown superseded this request or
    /// the response expired authentication, so callers can stop later extras.
    @discardableResult
    static func loadMarkers(
        itemId: String,
        client: MarinerClient,
        poller: PlayerExtrasPoller,
        isCurrent: @escaping @MainActor () -> Bool,
        onMarkers: @escaping @MainActor (MarkersResponse) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        do {
            let response = try await client.markers(itemId: itemId)
            guard !Task.isCancelled, isCurrent() else { return false }
            onMarkers(response)
            if response.isAnalysisPending {
                poller.startMarkerPolling(
                    itemId: itemId,
                    client: client,
                    onMarkers: { updated in
                        guard !Task.isCancelled, isCurrent() else { return }
                        onMarkers(updated)
                    },
                    onUnauthorized: {
                        guard !Task.isCancelled, isCurrent() else { return }
                        onUnauthorized()
                    }
                )
            }
            return true
        } catch MarinerError.unauthorized {
            guard !Task.isCancelled, isCurrent() else { return false }
            onUnauthorized()
            return false
        } catch {
            // Markers are optional (503 when not configured).
            return !Task.isCancelled && isCurrent()
        }
    }

    static func loadTrickplay(
        itemId: String,
        client: MarinerClient,
        poller: PlayerExtrasPoller,
        isCurrent: @escaping @MainActor () -> Bool,
        onManifest: @escaping @MainActor (TrickplayManifest) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) async {
        guard !Task.isCancelled, isCurrent() else { return }
        do {
            let manifest = try await client.trickplayManifest(itemId: itemId)
            guard !Task.isCancelled, isCurrent() else { return }
            if let manifest {
                onManifest(manifest)
            } else {
                poller.startTrickplayPolling(
                    itemId: itemId,
                    client: client,
                    onManifest: { manifest in
                        guard !Task.isCancelled, isCurrent() else { return }
                        onManifest(manifest)
                    },
                    onUnauthorized: {
                        guard !Task.isCancelled, isCurrent() else { return }
                        onUnauthorized()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            guard !Task.isCancelled, isCurrent() else { return }
            onUnauthorized()
        } catch {
            // Trickplay is optional.
        }
    }
}
