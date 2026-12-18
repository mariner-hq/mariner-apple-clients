import MarinerKit
import SwiftUI

/// A night sea drawn in the active theme. The beacon aligns with the window
/// at (31, 42) in the Port Light mark's 100-unit view box.
struct PortLightHorizon: View {
    var markSize: CGFloat = 88
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height * 0.53)
                let light = CGPoint(x: center.x - markSize * 0.19, y: center.y - markSize * 0.08)
                let sea = MarinerPalette.accent
                let sky = MarinerPalette.maritimeInner
                let bounds = Path(CGRect(origin: .zero, size: size))
                context.fill(bounds, with: .radialGradient(
                    Gradient(colors: [sea.opacity(0.52), sea.opacity(0.16), sky.opacity(0)]),
                    center: light, startRadius: 0, endRadius: markSize * 2.8
                ))
                if !solid {
                    for i in 1...78 {
                        let point = CGPoint(x: CGFloat(i * 83 % 157) / 157 * size.width,
                                            y: CGFloat(i * i * 13 % 179) / 179 * size.height * 0.7)
                        let diameter = i.isMultiple(of: 7) ? 1.8 : 1.0
                        let star = CGRect(origin: point, size: CGSize(width: diameter, height: diameter))
                        context.fill(Path(ellipseIn: star), with: .color(MarinerPalette.onMedia.opacity(0.38)))
                    }
                    var beam = Path()
                    beam.move(to: light)
                    beam.addLine(to: CGPoint(x: size.width, y: light.y - size.width * 0.17))
                    beam.addLine(to: CGPoint(x: size.width, y: light.y + size.width * 0.08))
                    beam.closeSubpath()
                    context.fill(beam, with: .linearGradient(
                        Gradient(colors: [MarinerPalette.onMedia.opacity(0.24), sea.opacity(0)]),
                        startPoint: light, endPoint: CGPoint(x: size.width, y: light.y)
                    ))
                }
                for layer in 0..<4 {
                    let y = center.y + markSize * (0.32 + CGFloat(layer) * 0.12)
                    let amplitude = markSize * (layer.isMultiple(of: 2) ? 0.52 : -0.46)
                    var wave = Path()
                    wave.move(to: CGPoint(x: 0, y: y - amplitude * 0.65))
                    wave.addCurve(to: CGPoint(x: size.width, y: y + amplitude * 0.4),
                                  control1: CGPoint(x: size.width * 0.33, y: y + amplitude * 1.55),
                                  control2: CGPoint(x: size.width * 0.68, y: y - amplitude * 1.3))
                    context.stroke(wave, with: .color(sea.opacity(0.35)), lineWidth: 0.75)
                    wave.addLine(to: CGPoint(x: size.width, y: size.height))
                    wave.addLine(to: CGPoint(x: 0, y: size.height))
                    wave.closeSubpath()
                    context.fill(wave, with: .linearGradient(
                        Gradient(colors: [sea.opacity(0.24), sky.opacity(0.85), MarinerPalette.background]),
                        startPoint: CGPoint(x: 0, y: y - markSize * 0.25),
                        endPoint: CGPoint(x: 0, y: size.height)
                    ))
                }
            }
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: MarinerPalette.background, location: 0.22),
                .init(color: MarinerPalette.background, location: 0.78),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            Image("PortLight")
                .resizable().scaledToFit()
                .frame(width: markSize, height: markSize)
                .shadow(color: MarinerPalette.accent.opacity(0.38), radius: 22)
                .offset(y: markSize * 0.08)
        }
        .frame(height: markSize * 2.65)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
