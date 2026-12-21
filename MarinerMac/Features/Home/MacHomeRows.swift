import MarinerKit
import SwiftUI

/// Titled horizontal rail preserving server order. macOS keyboard focus moves
/// through each card button; arrow keys move within the focus section.
struct MacHomeRow<Item: Identifiable, Content: View>: View {
    let title: String
    let items: [Item]
    let metrics: MacHomeLayoutMetrics
    @ViewBuilder let content: (Item) -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
            Text(title)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.cardSpacing) {
                    ForEach(items) { item in
                        content(item)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 4)
            }
            .scrollTargetBehavior(.viewAligned)
            .focusSection()
        }
    }
}

struct MacHomeWideCard: View {
    @MarinerStrings private var strings
    let data: MacHomeWideCardData
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.macPlay) private var macPlay

    private var artHeight: CGFloat {
        metrics.wideCardWidth * 9.0 / 16.0
    }

    private var playDiameter: CGFloat {
        max(44, layout.targets.minimumTargetHeight)
    }

    private var accessibilityLabel: String {
        [data.title, data.subtitle?.trimmedNonEmpty]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var progressValue: String? {
        data.progress.map { MacHomeFormatting.percentText($0, locale: locale) }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MacHomeFocusableButton(
                accessibilityLabel: accessibilityLabel,
                cornerRadius: MarinerRadius.medium,
                action: { onOpen(data.target) }
            ) {
                VStack(alignment: .leading, spacing: layout.density.textSpacing) {
                    MacArtwork(client: client, path: data.artPath, rendition: .card)
                        .frame(width: metrics.wideCardWidth, height: artHeight)
                        .overlay(alignment: .bottom) {
                            if let progress = data.progress {
                                progressOverlay(progress)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .strokeBorder(
                                    MarinerPalette.onSurface.opacity(
                                        layout.chrome.usesSolidChrome ? 0.22 : 0.1
                                    ),
                                    lineWidth: layout.focus.borderWidth
                                )
                        )
                        .accessibilityHidden(true)
                    Text(data.title)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = data.subtitle?.trimmedNonEmpty {
                        Text(subtitle)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: metrics.wideCardWidth, alignment: .leading)
            }
            if let item = data.playableItem, let macPlay {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.playNamed(item.displayTitle),
                    cornerRadius: playDiameter / 2,
                    action: { macPlay(item) }
                ) {
                    Image(systemName: "play.fill")
                        .font(MarinerTypography.iconBody)
                        .foregroundStyle(MarinerPalette.onPrimary)
                        .frame(width: playDiameter, height: playDiameter)
                        .background(MarinerPalette.accent, in: Circle())
                        .contentShape(Circle())
                }
                .padding(MarinerSpacing.sm)
                .help(strings.playNamed(item.displayTitle))
            }
        }
        .macAccessibilityValue(progressValue)
    }

    private func progressOverlay(_ progress: Double) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, MarinerPalette.overlayScrim.opacity(0.85)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 40)
            .frame(maxWidth: .infinity)
            MacHomeProgressLine(
                value: progress,
                track: MarinerPalette.onMedia.opacity(0.35),
                fill: MarinerPalette.accent
            )
            .padding(.horizontal, MarinerSpacing.ten)
            .padding(.bottom, MarinerSpacing.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}

struct MacHomePosterCard: View {
    let data: MacHomePosterCardData
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    private var artHeight: CGFloat {
        guard metrics.cardAspectRatio > 0 else { return metrics.cardWidth }
        return metrics.cardWidth / metrics.cardAspectRatio
    }

    private var accessibilityLabel: String {
        [data.title, data.subtitle?.trimmedNonEmpty]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    private var progressValue: String? {
        data.progress.map { MacHomeFormatting.percentText($0, locale: locale) }
    }

    var body: some View {
        MacHomeFocusableButton(
            accessibilityLabel: accessibilityLabel,
            cornerRadius: MarinerRadius.medium,
            action: { onOpen(data.target) }
        ) {
            VStack(alignment: .leading, spacing: layout.density.textSpacing) {
                MacArtwork(client: client, path: data.artPath, rendition: .card)
                    .frame(width: metrics.cardWidth, height: artHeight)
                    .overlay(alignment: .bottom) {
                        if let progress = data.progress {
                            progressOverlay(progress)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                            .strokeBorder(
                                MarinerPalette.onSurface.opacity(
                                    layout.chrome.usesSolidChrome ? 0.22 : 0.1
                                ),
                                lineWidth: layout.focus.borderWidth
                            )
                    )
                    .accessibilityHidden(true)
                Text(data.title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                if let subtitle = data.subtitle?.trimmedNonEmpty {
                    Text(subtitle)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: metrics.cardWidth, alignment: .leading)
        }
        .macAccessibilityValue(progressValue)
    }

    private func progressOverlay(_ progress: Double) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, MarinerPalette.overlayScrim.opacity(0.85)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            MacHomeProgressLine(
                value: progress,
                track: MarinerPalette.onMedia.opacity(0.35),
                fill: MarinerPalette.accent
            )
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.bottom, MarinerSpacing.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}
