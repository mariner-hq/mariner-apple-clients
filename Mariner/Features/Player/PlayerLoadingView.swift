import MarinerKit
import SwiftUI

/// Branded single loading indicator shared by solo and party players for
/// initial preparation and buffering. The Port Light horizon sits on a dark
/// media backing surface with a subtle beacon glow that stays still when
/// Reduce Motion or the active theme suppresses motion. Callers provide the
/// localized visible/accessibility copy.
struct PlayerLoadingView: View {
    let label: String
    let accessibilityLabel: String
    var compact = false

    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var markSize: CGFloat { compact ? 34 : 54 }
    private var allowsMotion: Bool {
        layout.motion.allowsMotion && !reduceMotion
    }

    private var surfaceFill: Color {
        reduceTransparency ? MarinerPalette.mediaControlBacking : MarinerPalette.mediaControlBacking.opacity(0.88)
    }

    var body: some View {
        VStack(spacing: compact ? MarinerSpacing.xs : MarinerSpacing.sm) {
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !allowsMotion)) { context in
                    let seconds = context.date.timeIntervalSinceReferenceDate
                    let pulse = allowsMotion ? (sin(seconds * 1.5) + 1) / 2 : 0.35
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    MarinerPalette.accent.opacity(0.24 + 0.16 * pulse),
                                    MarinerPalette.accent.opacity(0),
                                ],
                                center: .center,
                                startRadius: 0,
                                endRadius: markSize * 1.25
                            )
                        )
                        .frame(width: markSize * 2.6, height: markSize * 2.6)
                        .scaleEffect(0.94 + 0.10 * pulse)
                }
                PortLightHorizon(markSize: markSize)
                    .marinerThemeContext(.marinerDark)
                    .frame(width: markSize * 3.2)
            }
            .frame(width: markSize * 3.3)
            Text(label)
                .font(compact ? MarinerTypography.captionSemibold : MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.onMedia)
                .multilineTextAlignment(.center)
                .lineLimit(compact ? 2 : nil)
                .minimumScaleFactor(compact ? 0.8 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, compact ? MarinerSpacing.sm : MarinerSpacing.lg)
        .padding(.vertical, compact ? MarinerSpacing.xs : MarinerSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(MarinerPalette.onMedia.opacity(0.14), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .allowsHitTesting(false)
    }
}
