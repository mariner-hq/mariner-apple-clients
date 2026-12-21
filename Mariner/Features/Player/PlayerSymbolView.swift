import MarinerKit
import SwiftUI

/// A non-scaling SF Symbol for fixed-target media controls. Button labels
/// still scale with Dynamic Type while glyphs stay inside their 44pt/64pt
/// touch targets instead of overflowing neighbouring controls.
struct PlayerSymbolView: View {
    let systemName: String
    var size: CGFloat = MarinerSpacing.xl

    var body: some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
