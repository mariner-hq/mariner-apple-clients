import AVFoundation
import AVKit
import Observation

/// Owns one AVPictureInPictureController for the player's AVPlayerLayer.
/// The same AVPlayer can be re-hosted in a new layer after the full player is
/// minimized and expanded; an active PiP window keeps its existing layer until
/// the viewer stops it, then adopts the latest inline layer.
@MainActor
@Observable
final class PictureInPictureController: NSObject, AVPictureInPictureControllerDelegate {
    private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    private(set) var isActive = false

    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var pendingLayer: AVPlayerLayer?

    override init() {
        super.init()
    }

    func attach(layer: AVPlayerLayer) {
        guard isSupported else { return }
        if let controller {
            if controller.playerLayer === layer { return }
            if controller.isPictureInPictureActive {
                // Keep the active PiP window on its current layer (same
                // AVPlayer) and adopt the new inline layer when it closes.
                pendingLayer = layer
                return
            }
        }
        install(layer)
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    /// Stops any active PiP window and detaches from the current layer. Used
    /// when the session ends, the player is replaced or the shell disappears.
    func stop() {
        pendingLayer = nil
        guard let controller else { return }
        controller.delegate = nil
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        }
        self.controller = nil
        isActive = false
    }

    private func install(_ layer: AVPlayerLayer) {
        let controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        pendingLayer = nil
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.isActive = true
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isActive = false
            if let pending = self.pendingLayer {
                self.install(pending)
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.isActive = false
        }
    }
}
