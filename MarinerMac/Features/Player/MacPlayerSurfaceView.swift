import AVFoundation
import SwiftUI

/// AVPlayerLayer host for macOS. The backing layer is an AVPlayerLayer so
/// resizing the window or entering native full screen never reinstalls the
/// player item or reloads the stream.
final class MacPlayerSurfaceNSView: NSView {
    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    override func makeBackingLayer() -> CALayer {
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspect
        return layer
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        playerLayer?.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setPlayer(_ player: AVPlayer) {
        guard playerLayer?.player !== player else { return }
        playerLayer?.player = player
    }
}

struct MacPlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    let pictureInPicture: MacPictureInPictureController?

    init(player: AVPlayer, pictureInPicture: MacPictureInPictureController? = nil) {
        self.player = player
        self.pictureInPicture = pictureInPicture
    }

    func makeNSView(context: Context) -> MacPlayerSurfaceNSView {
        let view = MacPlayerSurfaceNSView()
        view.setPlayer(player)
        if let layer = view.playerLayer {
            pictureInPicture?.attach(layer: layer)
        }
        return view
    }

    func updateNSView(_ nsView: MacPlayerSurfaceNSView, context: Context) {
        nsView.setPlayer(player)
        if let layer = nsView.playerLayer {
            pictureInPicture?.attach(layer: layer)
        }
    }
}
