import SwiftUI

extension View {
    /// Full-bleed player presentation shared by solo and party playback: hide
    /// navigation and tab bars, the status bar and persistent system overlays
    /// (including the home indicator) without faking an in-app fullscreen
    /// mode. The system owns Stage Manager and rotation; layouts stay
    /// responsive inside the full-bleed surface.
    func marinerPlayerFullScreenChrome() -> some View {
        self
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
    }
}
