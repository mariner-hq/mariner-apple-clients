import MarinerKit

extension MacPlayerModel {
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
            onPlay: { [weak self] in self?.engine.play() },
            onPause: { [weak self] in self?.engine.pause() },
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
