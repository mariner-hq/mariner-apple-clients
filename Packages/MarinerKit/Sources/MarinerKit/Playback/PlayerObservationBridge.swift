import AVFoundation
import Foundation

/// Owns the AVPlayer/AVPlayerItem KVO and notification wiring shared by solo
/// and party playback models. Callbacks hop to the main actor.
@MainActor
public final class PlayerObservationBridge {
    public init() {}
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private weak var observedPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?

    public func observeItem(
        _ item: AVPlayerItem,
        onStatus: @escaping @MainActor (AVPlayerItem.Status, String?) -> Void,
        onEnd: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor (String?) -> Void
    ) {
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.initial, .new]) { playerItem, _ in
            let status = playerItem.status
            let message = playerItem.error?.localizedDescription
            Task { @MainActor in
                onStatus(status, message)
            }
        }
        removeItemNotifications()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            Task { @MainActor in onEnd() }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in onFailure(message) }
        }
    }

    public func observePlayer(
        _ player: AVPlayer,
        onTimeControl: @escaping @MainActor (AVPlayer.TimeControlStatus) -> Void,
        onTime: @escaping @MainActor (Double) -> Void
    ) {
        observedPlayer = player
        timeControlObservation?.invalidate()
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in onTimeControl(status) }
        }
        if let token = timeObserver {
            player.removeTimeObserver(token)
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            let seconds = time.seconds
            Task { @MainActor in onTime(seconds) }
        }
    }

    public func invalidate() {
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let timeObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        removeItemNotifications()
    }

    private func removeItemNotifications() {
        let center = NotificationCenter.default
        if let endObserver {
            center.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            center.removeObserver(failObserver)
            self.failObserver = nil
        }
    }
}
