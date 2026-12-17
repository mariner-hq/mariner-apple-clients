import MarinerKit
import SwiftUI

/// Sea-glass primary action in Mariner's dark palette.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    private var buttonBackground: Color {
        guard isEnabled else { return MarinerPalette.surfaceContainerHigh }
        return MarinerPalette.accent
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(isEnabled ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(buttonBackground)
            )
            .scaleEffect(configuration.isPressed && isEnabled ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Outline secondary action on dark surfaces.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer.opacity(configuration.isPressed ? 0.7 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.8), lineWidth: 1)
            )
    }
}

/// Labelled field with the dark recessed surface and sea-glass focus ring.
struct MarinerField<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
            content()
                .font(.system(size: 16))
                .foregroundStyle(MarinerPalette.textFoam)
                .tint(MarinerPalette.accent)
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.7), lineWidth: 1)
                )
        }
    }
}

/// Port Light artwork placeholder on a maritime gradient.
struct MissingArtworkView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [MarinerPalette.maritimeInner, MarinerPalette.surfaceContainerLowest],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 40)
                .opacity(0.45)
        }
    }
}

/// Illustrated empty/error state with one action.
struct MarinerMessageView: View {
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(SecondaryButtonStyle())
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

/// Thin sea-glass progress indicator used on cards and the spotlight.
struct ProgressLine: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(MarinerPalette.outlineVariant)
                Rectangle()
                    .fill(MarinerPalette.accent)
                    .frame(width: max(0, min(1, value)) * proxy.size.width)
            }
        }
        .frame(height: 3)
        .clipShape(Capsule())
    }
}
