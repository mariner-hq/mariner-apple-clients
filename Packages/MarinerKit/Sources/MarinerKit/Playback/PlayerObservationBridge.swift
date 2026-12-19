import AVFoundation
import Foundation

/// Owns the AVPlayer/AVPlayerItem KVO and notification wiring shared by solo
/// and party playback models. Callbacks hop to the main actor.
@MainActor
public final class PlayerObservationBridge {
    public init() {}
    isolated deinit { invalidate() }

    // Removing KVO and notification tokens cannot recall a queued actor hop.
    // Item and player subscriptions can be replaced independently.
    private var itemGeneration = 0
    private var playerGeneration = 0
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private weak var observedPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var mediaSelectionObserver: NSObjectProtocol?

    public func observeItem(
        _ item: AVPlayerItem,
        onStatus: @escaping @MainActor (AVPlayerItem.Status, String?) -> Void,
        onEnd: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor (String?) -> Void,
        onMediaSelectionChange: @escaping @MainActor () -> Void = {}
    ) {
        invalidateItem()
        let generation = itemGeneration
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] playerItem, _ in
            let status = playerItem.status
            let message = playerItem.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard self?.itemGeneration == generation else { return }
                onStatus(status, message)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.itemGeneration == generation else { return }
                onEnd()
            }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor [weak self] in
                guard self?.itemGeneration == generation else { return }
                onFailure(message)
            }
        }
        mediaSelectionObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.itemGeneration == generation else { return }
                onMediaSelectionChange()
            }
        }
    }

    public func observePlayer(
        _ player: AVPlayer,
        onTimeControl: @escaping @MainActor (AVPlayer.TimeControlStatus) -> Void,
        onTime: @escaping @MainActor (Double) -> Void
    ) {
        invalidatePlayer()
        observedPlayer = player
        let generation = playerGeneration
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                guard self?.playerGeneration == generation else { return }
                onTimeControl(status)
            }
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                guard self?.playerGeneration == generation else { return }
                onTime(seconds)
            }
        }
    }

    public func invalidate() {
        invalidateItem()
        invalidatePlayer()
    }

    private func invalidatePlayer() {
        playerGeneration += 1
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let timeObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        observedPlayer = nil
    }

    private func invalidateItem() {
        itemGeneration += 1
        statusObservation?.invalidate()
        statusObservation = nil
        let center = NotificationCenter.default
        if let endObserver {
            center.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            center.removeObserver(failObserver)
            self.failObserver = nil
        }
        if let mediaSelectionObserver {
            center.removeObserver(mediaSelectionObserver)
            self.mediaSelectionObserver = nil
        }
    }
}
