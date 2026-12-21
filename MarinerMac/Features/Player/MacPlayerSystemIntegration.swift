import Foundation
import MediaPlayer
import MarinerKit

/// macOS system integration for one solo playback session: Now Playing
/// metadata and remote play/pause/toggle/seek commands. Unlike iOS, macOS has
/// no shared AVAudioSession to configure.
@MainActor
final class MacPlayerSystemIntegration {
    private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var generation = 0
    private var active = false
    private var onPlay: @MainActor () async -> Void = {}
    private var onPause: @MainActor () async -> Void = {}
    private var onToggle: @MainActor () async -> Void = {}
    private var onSeek: @MainActor (Double) async -> Void = { _ in }

    func start(
        onPlay: @escaping @MainActor () async -> Void,
        onPause: @escaping @MainActor () async -> Void,
        onToggle: @escaping @MainActor () async -> Void,
        onSeek: @escaping @MainActor (Double) async -> Void
    ) {
        generation += 1
        active = true
        self.onPlay = onPlay
        self.onPause = onPause
        self.onToggle = onToggle
        self.onSeek = onSeek
        configureRemoteCommands()
    }

    func stop() {
        guard active else { return }
        active = false
        generation += 1
        removeRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func updateNowPlaying(
        title: String?,
        subtitle: String?,
        position: Double,
        duration: Double,
        isPlaying: Bool,
        playbackRate: Double = 1.0
    ) {
        guard active else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = Self.nowPlayingInfo(
            title: title,
            subtitle: subtitle,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            playbackRate: playbackRate
        )
    }

    static func nowPlayingInfo(
        title: String?,
        subtitle: String?,
        position: Double,
        duration: Double,
        isPlaying: Bool,
        playbackRate: Double
    ) -> [String: Any] {
        var info: [String: Any] = [:]
        if let title {
            info[MPMediaItemPropertyTitle] = title
        }
        if let subtitle {
            info[MPMediaItemPropertyArtist] = subtitle
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        let rate = PlaybackSpeed.isValid(playbackRate) ? playbackRate : 1.0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate
        return info
    }

    private func configureRemoteCommands() {
        removeRemoteCommands()
        let generation = generation
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        let playToken = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                await self.onPlay()
            }
            return .success
        }
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                await self.onPause()
            }
            return .success
        }
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                await self.onToggle()
            }
            return .success
        }
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                await self.onSeek(target)
            }
            return .success
        }
        remoteCommandTargets = [
            (center.playCommand, playToken),
            (center.pauseCommand, pauseToken),
            (center.togglePlayPauseCommand, toggleToken),
            (center.changePlaybackPositionCommand, seekToken),
        ]
    }

    private func removeRemoteCommands() {
        for (command, token) in remoteCommandTargets {
            command.removeTarget(token)
        }
        remoteCommandTargets.removeAll()
    }
}
