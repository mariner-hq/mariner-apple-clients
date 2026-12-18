import MarinerKit
import SwiftUI

extension EnvironmentValues {
    @Entry var cinemaTopInset: CGFloat = 0
    @Entry var cinemaViewportHeight: CGFloat = 844
}

extension View {
    /// Bleed only the stage artwork behind native chrome. Text and controls
    /// remain in the scroll view's normal safe area.
    func cinemaScrollSurface() -> some View {
        GeometryReader { proxy in
            self.environment(\.cinemaTopInset, proxy.safeAreaInsets.top)
                .environment(\.cinemaViewportHeight, proxy.size.height)
        }
    }
}

/// Keep the photo independent of text height. Long titles extend the solid
/// reading surface rather than stretching the backdrop or cropping the copy.
struct CinemaStage<Content: View>: View {
    let path: String?
    let client: MarinerClient
    @ViewBuilder let content: () -> Content
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.cinemaTopInset) private var topInset
    @Environment(\.cinemaViewportHeight) private var viewportHeight
    @Environment(\.marinerLayout) private var layout

    private var artHeight: CGFloat {
        if vertical == .compact { return 208 }
        return min(sizeClass == .regular ? 448 : 316, max(220, viewportHeight * 0.41))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RemoteImage(path: path, client: client, rendition: .backdrop)
                .frame(height: artHeight + topInset)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: MarinerPalette.overlayScrim, location: 0),
                        .init(color: MarinerPalette.overlayScrim.opacity(0.8), location: 0.22),
                        .init(color: .clear, location: 0.36),
                        .init(color: .clear, location: 0.43),
                        .init(color: MarinerPalette.background.opacity(0.88), location: 0.78),
                        .init(color: MarinerPalette.background, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .accessibilityHidden(true)
                .padding(.top, -topInset)
                .padding(.bottom, -artHeight * 0.22)
            content()
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, layout.density.screenMargin)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Artwork has one quiet edge across grids, rails and detail pages.
struct ArtworkFrame: ViewModifier {
    @Environment(\.marinerLayout) private var layout

    func body(content: Content) -> some View {
        let frame = RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
        content
            .background(MarinerPalette.surfaceContainer)
            .clipShape(frame)
            .overlay(frame.strokeBorder(
                MarinerPalette.onSurface.opacity(layout.chrome.usesSolidChrome ? 0.22 : 0.09),
                lineWidth: layout.focus.borderWidth
            ))
    }
}

struct MediaActionLabel: View {
    let title: String
    let symbol: String
    var primary = true
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Label(title, systemImage: symbol)
            .font(MarinerTypography.bodySemibold)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(primary ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, MarinerSpacing.md)
            .padding(.vertical, MarinerSpacing.sm)
            .frame(maxWidth: .infinity, minHeight: max(48, layout.targets.minimumTargetHeight))
            .background(primary ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh, in: Capsule())
            .contentShape(Capsule())
    }
}
