import AVFoundation
import Foundation
import MediaPlayer
import MarinerKit

/// Serializes blocking AVAudioSession category and activation calls away from
/// the main thread. Ordering is preserved, so teardown cannot be overtaken by
/// an earlier activation.
private final class PlayerAudioSession {
    private static let queue = DispatchQueue(label: "com.mariner.audio-session")

    func activate() {
        Self.queue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(
                    .playback,
                    mode: .moviePlayback,
                    options: [.allowAirPlay, .allowBluetoothA2DP]
                )
                try session.setActive(true)
            } catch {
                // Playback still works without the session configuration.
            }
        }
    }

    func deactivate() {
        Self.queue.async {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: [.notifyOthersOnDeactivation]
            )
        }
    }
}

/// Owns AVFoundation system integration for playback: audio session category
/// and interruptions, lock-screen remote commands and Now Playing metadata.
@MainActor
final class PlayerSystemIntegration {
    private let audioSession = PlayerAudioSession()
    private weak var engine: PlaybackEngine?
    private var generation = 0
    private var interruptionObserver: NSObjectProtocol?
    private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var onPlay: () async -> Void = {}
    private var onPause: () async -> Void = {}
    private var onToggle: () async -> Void = {}
    private var onSeek: (Double) async -> Void = { _ in }

    func start(
        player: AVPlayer,
        engine: PlaybackEngine,
        onPlay: @escaping () async -> Void,
        onPause: @escaping () async -> Void,
        onToggle: @escaping () async -> Void,
        onSeek: @escaping (Double) async -> Void
    ) {
        generation += 1
        self.engine = engine
        self.onPlay = onPlay
        self.onPause = onPause
        self.onToggle = onToggle
        self.onSeek = onSeek

        audioSession.activate()
        player.allowsExternalPlayback = true
        configureRemoteCommands()
        observeInterruptions()
    }

    func stop() {
        guard engine != nil else { return }
        generation += 1
        engine = nil
        removeRemoteCommands()
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        audioSession.deactivate()
    }

    func updateNowPlaying(
        title: String?,
        subtitle: String?,
        position: Double,
        duration: Double,
        isPlaying: Bool,
        playbackRate: Double = 1.0
    ) {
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

    private func observeInterruptions() {
        let generation = generation
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard self?.generation == generation else { return }
                self?.handleInterruption(rawType: rawType, rawOptions: rawOptions)
            }
        }
    }

    private func handleInterruption(rawType: UInt?, rawOptions: UInt) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }
        switch type {
        case .began:
            engine?.beginInterruption()
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            engine?.endInterruption(shouldResume: options.contains(.shouldResume))
        @unknown default:
            break
        }
    }

    private func configureRemoteCommands() {
        removeRemoteCommands()
        let generation = generation
        let center = MPRemoteCommandCenter.shared()
        let playToken = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.generation == generation else { return }
                await self?.onPlay()
            }
            return .success
        }
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.generation == generation else { return }
                await self?.onPause()
            }
            return .success
        }
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.generation == generation else { return }
                await self?.onToggle()
            }
            return .success
        }
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = positionEvent.positionTime
            Task { @MainActor [weak self] in
                guard self?.generation == generation else { return }
                await self?.onSeek(target)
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
