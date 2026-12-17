import AVFoundation
import SwiftUI

/// AVPlayerLayer host for SwiftUI. The view's backing layer is an
/// AVPlayerLayer so video resizes with the view without layout updates, and
/// Picture in Picture can attach to the layer directly.
struct PlayerSurfaceView: UIViewRepresentable {
    let player: AVPlayer
    var onLayerReady: ((AVPlayerLayer) -> Void)?

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.playerLayer?.player = player
        if let layer = view.playerLayer {
            onLayerReady?(layer)
        }
        return view
    }

    func updateUIView(_ uiView: SurfaceView, context: Context) {
        uiView.playerLayer?.player = player
    }

    final class SurfaceView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            playerLayer?.videoGravity = .resizeAspect
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }
    }
}
