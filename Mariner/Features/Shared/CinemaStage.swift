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
                .environment(\.marinerViewportSize, proxy.size)
        }
    }
}

/// Keep the photo independent of text height. Long titles extend the solid
/// reading surface rather than stretching the backdrop or cropping the copy.
struct CinemaStage<Content: View>: View {
    let path: String?
    let client: MarinerClient
    var spotlight: ArtworkDestination?
    @ViewBuilder let content: () -> Content
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.cinemaTopInset) private var topInset
    @Environment(\.cinemaViewportHeight) private var viewportHeight
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var artHeight: CGFloat {
        HomeCinemaStageMetrics.artHeight(
            viewportHeight: viewportHeight,
            isCompactHeight: vertical == .compact,
            usesRegularWidth: sizeClass == .regular
        )
    }

    var body: some View {
        let isLead = spotlight != nil
        let overlap = artHeight * (isLead ? 0.31 : 0.38)
        let motion = layout.motion.allowsMotion && !reduceMotion
        VStack(alignment: isLead ? .center : .leading, spacing: 0) {
            RemoteImage(path: path, client: client, rendition: .backdrop)
                .frame(height: artHeight + topInset)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: MarinerPalette.overlayScrim, location: 0),
                        .init(color: MarinerPalette.overlayScrim.opacity(0.8), location: 0.22),
                        .init(color: .clear, location: 0.36),
                        .init(color: .clear, location: 0.43),
                        .init(color: MarinerPalette.background.opacity(0.79), location: 0.73),
                        .init(color: MarinerPalette.background, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .mask(LinearGradient(colors: [MarinerPalette.background, .clear],
                                     startPoint: UnitPoint(x: 0.5, y: 0.58), endPoint: .bottom))
                .visualEffect { image, proxy in
                    let y = proxy.frame(in: .scrollView(axis: .vertical)).minY
                    let pull = motion ? max(0, y) : 0
                    return image.scaleEffect(1 + pull / max(proxy.size.height, 1), anchor: .bottom)
                }
                .accessibilityHidden(true)
                .padding(.top, -topInset)
                .padding(.bottom, -overlap)
                .overlay {
                    if let spotlight {
                        ArtworkLink(value: spotlight.route, enclosingSource: spotlight.source) {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true) // The visible title and Details links share this action.
                    }
                }
            content()
                .frame(maxWidth: isLead ? 560 : 720, alignment: isLead ? .center : .leading)
                .padding(.horizontal, layout.density.screenMargin)
        }
        .frame(maxWidth: .infinity, alignment: isLead ? .center : .leading)
        .background(alignment: .bottom) {
            if !reduceTransparency, let path {
                // Reuse the cached stage rendition. Only the transition band
                // needs diffuse color, not a second full-screen blur.
                RemoteImage(path: path, client: client, rendition: .backdrop)
                    .frame(height: 300)
                    .saturation(1.7)
                    .blur(radius: 42, opaque: true)
                    .opacity(0.26)
                    .mask(LinearGradient(colors: [.clear, MarinerPalette.background, .clear],
                                         startPoint: .top, endPoint: .bottom))
                    .padding(.bottom, -68)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// One progress treatment for the two places a viewer can start the movie.
struct WatchTimeline: View {
    let fraction: Double
    let duration: Double?
    let label: String
    @Environment(\.dynamicTypeSize) private var typeSize

    private var clockDuration: Double? {
        guard let duration, duration > 0, duration < Double(Int.max), (0...1).contains(fraction),
              !typeSize.isAccessibilitySize else { return nil }
        return duration
    }

    var body: some View {
        HStack(spacing: MarinerSpacing.md) {
            if let clockDuration {
                Text(MediaFormatting.clockText(seconds: (clockDuration * fraction).rounded()))
            }
            ProgressLine(value: fraction)
            if let clockDuration {
                Text(MediaFormatting.clockText(seconds: clockDuration))
            }
        }
        .font(MarinerTypography.captionSemibold.monospacedDigit())
        .foregroundStyle(MarinerPalette.onSurfaceVariant)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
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
            .background {
                if primary {
                    Capsule().fill(MarinerPalette.accent)
                        .overlay {
                            Capsule().fill(LinearGradient(colors: [MarinerPalette.onMedia.opacity(0.15), .clear],
                                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                        .shadow(color: MarinerPalette.accent.opacity(0.18), radius: 14, y: 5)
                } else {
                    Capsule().fill(MarinerPalette.surfaceContainerHigh.opacity(layout.chrome.usesSolidChrome ? 1 : 0.8))
                        .overlay(Capsule().strokeBorder(MarinerPalette.textFoam.opacity(0.14)))
                }
            }
            .contentShape(Capsule())
    }
}
