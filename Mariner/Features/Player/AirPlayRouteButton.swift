import AVKit
import SwiftUI

/// AVRoutePickerView host: lets the system route AVPlayer audio/video to
/// AirPlay devices without custom streaming logic.
struct AirPlayRouteButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
