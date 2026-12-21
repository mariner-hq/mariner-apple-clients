import AppKit
import AVFoundation
import AVKit
import Foundation
import MarinerKit
import MediaPlayer
import Observation
import SwiftUI

/// Public AVKit capabilities checked against the installed macOS SDK. Both
/// controls stay off when their public framework contract is unavailable.
enum MacPlayerSystemCapabilities {
    static var supportsPictureInPicture: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// AVKit exposes AVRoutePickerView publicly on macOS 10.15+, below the
    /// macOS 15 deployment floor for this target.
    static let supportsAirPlayRoutes = true
}

@MainActor
protocol MacPictureInPictureControlling: AnyObject {
    var isPictureInPictureActive: Bool { get }
    var delegate: (any AVPictureInPictureControllerDelegate)? { get set }
    func startPictureInPicture()
    func stopPictureInPicture()
}

extension AVPictureInPictureController: MacPictureInPictureControlling {}

/// Capability-gated Picture in Picture controller backed by AVKit's public
/// AVPlayerLayer initializer. Uses no iOS-only automatic-start property and
/// releases its delegate on teardown.
@MainActor
@Observable
final class MacPictureInPictureController: NSObject, AVPictureInPictureControllerDelegate {
    let isSupported: Bool
    private(set) var isAvailable = false
    private(set) var isActive = false
    @ObservationIgnored private let makeController: (AVPlayerLayer) -> (any MacPictureInPictureControlling)?
    @ObservationIgnored private var controller: (any MacPictureInPictureControlling)?
    @ObservationIgnored private weak var attachedLayer: AVPlayerLayer?

    init(
        isSupported: Bool? = nil,
        makeController: @escaping (AVPlayerLayer) -> (any MacPictureInPictureControlling)? = {
            AVPictureInPictureController(playerLayer: $0)
        }
    ) {
        self.isSupported = isSupported ?? MacPlayerSystemCapabilities.supportsPictureInPicture
        self.makeController = makeController
        super.init()
    }

    func attach(layer: AVPlayerLayer) {
        guard isSupported else { return }
        if attachedLayer === layer, controller != nil { return }
        detachController()
        guard let controller = makeController(layer) else {
            isAvailable = false
            return
        }
        controller.delegate = self
        self.controller = controller
        attachedLayer = layer
        isAvailable = true
        isActive = controller.isPictureInPictureActive
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive || isActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    func stop() {
        guard let controller else {
            isActive = false
            return
        }
        if controller.isPictureInPictureActive || isActive {
            controller.stopPictureInPicture()
        }
    }

    func detach() {
        stop()
        detachController()
    }

    private func detachController() {
        controller?.delegate = nil
        controller = nil
        attachedLayer = nil
        isAvailable = false
        isActive = false
    }

    func pictureInPictureDidStart() {
        isActive = true
    }

    func pictureInPictureDidStop() {
        isActive = false
    }

    func pictureInPictureFailed() {
        isActive = false
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.pictureInPictureDidStart()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.pictureInPictureDidStop()
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.pictureInPictureFailed()
        }
    }
}

/// Configures the public macOS AVRoutePickerView without iOS-only properties.
@MainActor
enum MacAirPlayRoutePicker {
    static func configure(_ view: AVRoutePickerView, player: AVPlayer?, label: String) {
        view.player = player
        view.isRoutePickerButtonBordered = false
        let tint = NSColor(MarinerPalette.onMedia)
        for state in [
            AVRoutePickerView.ButtonState.normal,
            .normalHighlighted,
            .active,
            .activeHighlighted,
        ] {
            view.setRoutePickerButtonColor(tint, for: state)
        }
        // AVKit owns AVRoutePickerView's system accessibility label; the
        // SwiftUI host supplies the localized AirPlay label and button trait.
        view.toolTip = label
    }
}

/// NSViewRepresentable host for AVRoutePickerView. The picker routes the
/// active player and stays inside the player's themed 44pt hit target.
struct MacAirPlayRouteButton: NSViewRepresentable {
    let player: AVPlayer?
    let label: String

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        MacAirPlayRoutePicker.configure(view, player: player, label: label)
        return view
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        MacAirPlayRoutePicker.configure(nsView, player: player, label: label)
    }
}

/// macOS system integration for one solo playback session: Now Playing
/// metadata and remote play/pause/toggle/seek commands. Unlike iOS, macOS has
/// no shared AVAudioSession to configure.
@MainActor
final class MacPlayerSystemIntegration {
    private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var generation = 0
    private var active = false
    var isRunning: Bool { active }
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
