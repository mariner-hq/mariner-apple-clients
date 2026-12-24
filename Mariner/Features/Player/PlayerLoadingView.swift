import MarinerKit
import SwiftUI

/// A fixed Port Light and an orbiting bearing, as in the web player. Derive
/// the angle from time so rebuilding the overlay never restarts the orbit.
struct PlayerLoadingView: View {
    let label: String
    let accessibilityLabel: String
    var compact = false

    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var diameter: CGFloat { compact ? 64 : 104 }
    private var backing: Color {
        MarinerPalette.mediaControlBacking.opacity(reduceTransparency ? 1 : 0.78)
    }

    var body: some View {
        let moving = Self.moves(reduceMotion: reduceMotion, allowsMotion: layout.motion.allowsMotion)
        VStack(spacing: MarinerSpacing.sm) {
            ZStack {
                Circle().stroke(MarinerPalette.accent.opacity(0.24), lineWidth: diameter * 0.04)
                if moving {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        let time = context.date.timeIntervalSinceReferenceDate
                        bearing.rotationEffect(.degrees(Self.angle(at: time)))
                    }
                } else {
                    bearing.rotationEffect(.degrees(-180))
                }
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(width: diameter * 0.53, height: diameter * 0.53)
            }
            .frame(width: diameter, height: diameter)
            .padding(diameter * 0.15)
            .background(backing, in: Circle())
            .environment(\.layoutDirection, .leftToRight)
            .marinerThemeContext(.marinerDark)

            if !moving {
                Text(label)
                    .font(compact ? MarinerTypography.captionSemibold : MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, MarinerSpacing.sm)
                    .padding(.vertical, MarinerSpacing.xs)
                    .background(backing, in: RoundedRectangle(cornerRadius: MarinerRadius.medium))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .allowsHitTesting(false)
    }

    private var bearing: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.31)
                .stroke(style: StrokeStyle(lineWidth: diameter * 0.045, lineCap: .round))
            Circle()
                .frame(width: diameter * 0.075, height: diameter * 0.075)
                .offset(x: diameter / 2)
                .rotationEffect(.degrees(130))
        }
        .foregroundStyle(MarinerPalette.accent)
    }

    static func moves(reduceMotion: Bool, allowsMotion: Bool) -> Bool {
        allowsMotion && !reduceMotion
    }

    static func angle(at seconds: TimeInterval) -> Double {
        seconds.truncatingRemainder(dividingBy: 1.35) / 1.35 * 360
    }
}
