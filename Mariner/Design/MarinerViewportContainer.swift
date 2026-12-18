import SwiftUI

extension EnvironmentValues {
    /// Size offered to the screen by the real layout proposal; `.zero` until
    /// the surface has measured.
    @Entry var marinerViewportSize: CGSize = .zero
}

/// Measures the real bounds offered to its content and injects them through
/// the environment. Put this outside the screen's ScrollView so scrolling
/// content grows freely instead of being clipped to a fixed geometry.
struct MarinerViewportContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            content()
                .environment(\.marinerViewportSize, proxy.size)
        }
    }
}
