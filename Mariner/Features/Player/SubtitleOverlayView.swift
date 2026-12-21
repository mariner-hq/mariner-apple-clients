import MarinerKit
import SwiftUI

/// Styled subtitle cue overlay shared by solo and party playback. Content-time
/// resolution and sync offset stay in the owning model; this view fits the cue
/// inside the stage bounds with semantic Dynamic Type sizes and media tokens.
struct SubtitleOverlayView: View {
    let text: String
    let style: SubtitleStyle
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .body) private var subtitleLowClearance: CGFloat = 140

    var body: some View {
        GeometryReader { proxy in
            let geometry = SubtitleOverlayGeometry(
                containerWidth: Double(proxy.size.width),
                containerHeight: Double(proxy.size.height),
                position: style.position,
                preferredLowClearance: Double(subtitleLowClearance),
                horizontalMargin: Double(layout.density.detailSpacing),
                topMargin: Double(max(layout.density.rowSpacing, 12))
            )
            let maxWidth = CGFloat(geometry.maxTextWidth)
            let maxHeight = CGFloat(geometry.availableTextHeight)
            // Measure each candidate at its natural height before applying
            // the stage budget. Capping candidates makes every size "fit".
            ViewThatFits(in: .vertical) {
                cueText(text, style: style, step: 0)
                cueText(text, style: style, step: 1)
                cueText(text, style: style, step: 2)
            }
            .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .bottom)
            .clipped()
            .padding(.bottom, CGFloat(geometry.bottomInset))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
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
            .fixedSize(horizontal: false, vertical: step < 2)
            .minimumScaleFactor(step == 2 ? 0.75 : 1)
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
