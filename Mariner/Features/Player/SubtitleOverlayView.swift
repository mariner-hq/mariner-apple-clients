import MarinerKit
import SwiftUI

/// Styled subtitle cue overlay shared by solo and party playback. Content-time
/// resolution and sync offset stay in the owning model; this view fits the cue
/// inside the stage bounds with semantic Dynamic Type sizes and media tokens.
struct SubtitleOverlayView: View {
    let text: String
    let style: SubtitleStyle
    /// Height occupied by top chrome (for example the party live header) that
    /// cues must stay clear of.
    var reservedTop: CGFloat = 0
    /// Height occupied by controls or other bottom chrome that cues must stay
    /// clear of. Zero values keep the solo player's full-stage geometry
    /// unchanged.
    var reservedBottom: CGFloat = 0
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .body) private var subtitleLowClearance: CGFloat = 140

    var body: some View {
        GeometryReader { proxy in
            let top = reservedTop.isFinite ? max(0, reservedTop) : 0
            let bottom = reservedBottom.isFinite ? max(0, reservedBottom) : 0
            let usableHeight = max(0, proxy.size.height - top - bottom)
            let geometry = SubtitleOverlayGeometry(
                containerWidth: Double(proxy.size.width),
                containerHeight: Double(usableHeight),
                position: style.position,
                preferredLowClearance: Double(subtitleLowClearance),
                horizontalMargin: Double(layout.density.detailSpacing),
                topMargin: Double(max(layout.density.rowSpacing, 12))
            )
            let maxWidth = CGFloat(geometry.maxTextWidth)
            let maxHeight = CGFloat(geometry.availableTextHeight)
            Group {
                if top == 0, bottom == 0 {
                    cueArea(maxWidth: maxWidth, maxHeight: maxHeight, bottomInset: CGFloat(geometry.bottomInset))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } else {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: top)
                        cueArea(
                            maxWidth: maxWidth,
                            maxHeight: maxHeight,
                            bottomInset: CGFloat(geometry.bottomInset)
                        )
                        .frame(height: usableHeight)
                        Color.clear.frame(height: bottom)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func cueArea(maxWidth: CGFloat, maxHeight: CGFloat, bottomInset: CGFloat) -> some View {
        // Measure each candidate at its natural height before applying the
        // stage budget. Capping candidates makes every size "fit".
        ViewThatFits(in: .vertical) {
            cueText(text, style: style, step: 0)
            cueText(text, style: style, step: 1)
            cueText(text, style: style, step: 2)
        }
        .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .bottom)
        .clipped()
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func cueText(
        _ text: String,
        style: SubtitleStyle,
        step: Int
    ) -> some View {
        let backing = style.background.backing(reduceTransparency: reduceTransparency)
        return Text(text)
            .font(subtitleFont(style.size, step: step))
            .foregroundStyle(subtitleTextColor(style.color))
            .multilineTextAlignment(.center)
            .lineLimit(step == 2 ? 2 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .minimumScaleFactor(step == 2 ? 0.4 : 1)
            .padding(.horizontal, backing == nil ? 0 : layout.density.rowSpacing)
            .padding(.vertical, backing == nil ? 0 : 6)
            .background {
                if let backing {
                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                        .fill(subtitleBacking(backing))
                }
            }
            .shadow(
                color: MarinerPalette.mediaSubtitleBackingOpaque.opacity(0.85),
                radius: backing == nil ? 4 : 2,
                x: 0,
                y: 1
            )
    }

    private func subtitleFont(_ size: SubtitleStyle.Size, step: Int) -> Font {
        switch (size, step) {
        case (.large, 0): return MarinerTypography.sectionTitle
        case (.large, 1): return MarinerTypography.bodySemibold
        case (.large, _): return MarinerTypography.subheadlineSemibold
        case (.medium, 0): return MarinerTypography.bodySemibold
        case (.medium, 1): return MarinerTypography.subheadlineSemibold
        case (.medium, _): return MarinerTypography.footnoteSemibold
        case (.small, 0): return MarinerTypography.subheadlineSemibold
        case (.small, 1): return MarinerTypography.footnoteSemibold
        case (.small, _): return MarinerTypography.captionSemibold
        }
    }

    private func subtitleTextColor(_ color: SubtitleStyle.Color) -> Color {
        switch color {
        case .light:
            return MarinerPalette.mediaSubtitleLight
        case .yellow:
            return MarinerPalette.mediaSubtitleYellow
        }
    }

    private func subtitleBacking(_ backing: SubtitleStyle.Backing) -> Color {
        switch backing {
        case .translucent:
            return MarinerPalette.mediaSubtitleBackingTranslucent
        case .opaque:
            return MarinerPalette.mediaSubtitleBackingOpaque
        }
    }
}
