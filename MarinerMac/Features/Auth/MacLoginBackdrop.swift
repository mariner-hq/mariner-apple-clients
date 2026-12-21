import MarinerKit
import SwiftUI

/// Calm maritime night scene behind sign-in: the theme's sea-glass glow over
/// the maritime gradient with static horizon swells. No motion is animated
/// here, so reduced motion needs no special branch.
struct MacLoginBackdrop: View {
    var body: some View {
        ZStack {
            MarinerPalette.maritimeGradient
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    MarinerPalette.accent.opacity(0.20),
                    MarinerPalette.accent.opacity(0),
                ],
                center: UnitPoint(x: 0.5, y: 0.12),
                startRadius: 0,
                endRadius: 560
            )
            .ignoresSafeArea()

            Canvas { context, size in
                let sea = MarinerPalette.accent
                let deep = MarinerPalette.background
                for layer in 0..<3 {
                    let fraction = CGFloat(layer)
                    let y = size.height * (0.76 + fraction * 0.075)
                    let amplitude = size.height * (layer.isMultiple(of: 2) ? 0.028 : -0.022)
                    var wave = Path()
                    wave.move(to: CGPoint(x: 0, y: y - amplitude))
                    wave.addCurve(
                        to: CGPoint(x: size.width, y: y + amplitude),
                        control1: CGPoint(x: size.width * 0.33, y: y + amplitude * 2.1),
                        control2: CGPoint(x: size.width * 0.68, y: y - amplitude * 2.1)
                    )
                    wave.addLine(to: CGPoint(x: size.width, y: size.height))
                    wave.addLine(to: CGPoint(x: 0, y: size.height))
                    wave.closeSubpath()
                    context.fill(
                        wave,
                        with: .linearGradient(
                            Gradient(colors: [
                                sea.opacity(layer == 0 ? 0.20 : 0.12),
                                deep.opacity(0.85),
                            ]),
                            startPoint: CGPoint(x: 0, y: y - amplitude),
                            endPoint: CGPoint(x: 0, y: size.height)
                        )
                    )
                }
            }
            .ignoresSafeArea()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
