import MarinerKit
import SwiftUI

/// Localized phases shown by the shared branded player loading mark.
enum MacPlayerLoadingPhase: Equatable, Sendable {
    case preparing
    case starting
    case buffering
}

/// Shared branded loading mark for solo and party players. The bundled Port
/// Light mark sits on a semantic dark maritime surface with a subtle pulse
/// that stays still under Reduce Motion, paired with one localized label.
struct MacPlayerLoadingMark: View {
    @MarinerStrings private var strings
    let phase: MacPlayerLoadingPhase
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout
    @State private var pulsing = false

    private var label: String {
        switch phase {
        case .preparing: strings.player.preparing
        case .starting: strings.player.starting
        case .buffering: strings.player.bufferingAccessibility
        }
    }

    private var accessibilityText: String {
        switch phase {
        case .preparing, .starting: strings.player.preparingAccessibility
        case .buffering: strings.player.bufferingAccessibility
        }
    }

    private var allowsPulse: Bool {
        reduceMotion == false && layout.motion.allowsMotion
    }

    private var markSize: CGFloat {
        compact ? 42 : 72
    }

    private var cornerRadius: CGFloat {
        compact ? MarinerRadius.medium : MarinerRadius.large
    }

    static func pulseAnimation(reduceMotion: Bool, allowsMotion: Bool) -> Animation? {
        guard allowsMotion, !reduceMotion else { return nil }
        return .easeInOut(duration: 1.3).repeatForever(autoreverses: true)
    }

    var body: some View {
        VStack(spacing: compact ? MarinerSpacing.xs : MarinerSpacing.md) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: markSize, height: markSize)
                .scaleEffect(allowsPulse ? (pulsing ? 1.04 : 0.96) : 1)
                .opacity(allowsPulse ? (pulsing ? 1 : 0.82) : 1)
                .animation(
                    Self.pulseAnimation(
                        reduceMotion: reduceMotion,
                        allowsMotion: layout.motion.allowsMotion
                    ),
                    value: pulsing
                )
                .accessibilityHidden(true)
            Text(label)
                .font(compact ? MarinerTypography.captionSemibold : MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.onMedia)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, compact ? MarinerSpacing.md : MarinerSpacing.xl)
        .padding(.vertical, compact ? MarinerSpacing.sm : MarinerSpacing.lg)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(MarinerPalette.maritimeGradient)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(MarinerPalette.mediaControlBacking.opacity(0.42))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(MarinerPalette.onMedia.opacity(0.24), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .onAppear {
            startPulseIfAllowed()
        }
        .onChange(of: reduceMotion) { _, _ in
            startPulseIfAllowed()
        }
        .onChange(of: layout.motion.allowsMotion) { _, _ in
            startPulseIfAllowed()
        }
    }

    private func startPulseIfAllowed() {
        guard allowsPulse else {
            pulsing = false
            return
        }
        pulsing = true
    }
}
