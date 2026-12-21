import MarinerKit
import SwiftUI

/// Calm press feedback shared by Home actions. Theme reduced motion and the
/// system Reduce Motion setting both disable the scale transition.
struct MacHomePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        let allowsMotion = layout.motion.allowsMotion && !reduceMotion
        configuration.label
            .scaleEffect(configuration.isPressed && allowsMotion ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(
                layout.motion.animation(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

/// Native keyboard-focusable button with a visible theme focus ring and a
/// localized accessibility label naming the action or item.
struct MacHomeFocusableButton<Label: View>: View {
    let accessibilityLabel: String
    var cornerRadius: CGFloat = MarinerRadius.medium
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @FocusState private var isFocused: Bool
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            label()
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(MacHomePressButtonStyle())
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                        lineWidth: layout.focus.ringWidth
                    )
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

struct MacHomeButtonLabel: View {
    let title: String
    var symbol: String?
    var primary = true
    var busy = false
    @Environment(\.marinerLayout) private var layout

    init(
        title: String,
        symbol: String? = nil,
        primary: Bool = true,
        busy: Bool = false
    ) {
        self.title = title
        self.symbol = symbol
        self.primary = primary
        self.busy = busy
    }

    var body: some View {
        HStack(spacing: MarinerSpacing.sm) {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(primary ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                    .accessibilityHidden(true)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(MarinerTypography.iconBody)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(MarinerTypography.bodySemibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(primary ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
        .padding(.horizontal, layout.density.cardPadding + MarinerSpacing.sm)
        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
        .background {
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(primary ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh)
        }
        .overlay {
            if !primary {
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .strokeBorder(
                        MarinerPalette.outlineVariant.opacity(0.8),
                        lineWidth: layout.focus.borderWidth
                    )
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
    }
}

struct MacHomeProgressLine: View {
    let value: Double
    let track: Color
    let fill: Color

    init(
        value: Double,
        track: Color = MarinerPalette.outlineVariant,
        fill: Color = MarinerPalette.accent
    ) {
        self.value = value
        self.track = track
        self.fill = fill
    }

    private var fraction: CGFloat {
        let clamped = value.isFinite ? min(max(value, 0), 1) : 0
        return CGFloat(clamped)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle()
                    .fill(fill)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 4)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// Progress and clock treatment shared by the spotlight and resume cards.
struct MacHomeWatchTimeline: View {
    let fraction: Double
    let duration: Double?
    let label: String
    var overArt = false
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    private var clamped: Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    private var clockDuration: Double? {
        guard let duration, duration.isFinite, duration > 0,
              duration < Double(Int.max), (0...1).contains(fraction),
              !typeSize.isAccessibilitySize
        else { return nil }
        return duration
    }

    var body: some View {
        HStack(spacing: MarinerSpacing.md) {
            if let clockDuration {
                Text(MediaFormatting.clockText(seconds: (clockDuration * clamped).rounded()))
            }
            MacHomeProgressLine(
                value: clamped,
                track: overArt ? MarinerPalette.onMedia.opacity(0.28) : MarinerPalette.outlineVariant,
                fill: overArt ? MarinerPalette.onMedia : MarinerPalette.accent
            )
            if let clockDuration {
                Text(MediaFormatting.clockText(seconds: clockDuration))
            }
        }
        .font(MarinerTypography.captionSemibold.monospacedDigit())
        .foregroundStyle(overArt ? MarinerPalette.onMedia.opacity(0.86) : MarinerPalette.onSurfaceVariant)
        .frame(maxWidth: 460)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(MacHomeFormatting.percentText(clamped, locale: locale)))
    }
}

extension View {
    @ViewBuilder
    func macAccessibilityValue(_ value: String?) -> some View {
        if let value, !value.isEmpty {
            accessibilityValue(Text(value))
        } else {
            self
        }
    }
}
