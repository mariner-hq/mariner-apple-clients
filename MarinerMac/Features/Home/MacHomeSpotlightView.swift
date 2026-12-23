import MarinerKit
import SwiftUI

/// Contained Hearth watch spotlight. Cinema themes with glass chrome stage the
/// backdrop behind a scrim; flat or simple themes use one solid surface. Long
/// titles, metadata and progress flow with the content height instead of being
/// cropped, and accessibility sizes stack artwork above the reading surface.
struct MacHomeSpotlightView: View {
    @MarinerStrings private var strings
    let presentation: MacHomeSpotlightPresentation
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.macPlay) private var macPlay
    @Environment(\.macPlayOnline) private var macPlayOnline
    @Environment(\.macPlayOffline) private var macPlayOffline

    private var stageShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
    }

    var body: some View {
        Group {
            if metrics.usesCinematicStage {
                if metrics.stacksSpotlight {
                    stackedStage
                } else {
                    overlayStage
                }
            } else {
                simpleCard
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var overlayStage: some View {
        spotlightContent(overArt: true)
            .frame(maxWidth: metrics.spotlightTextMaxWidth, alignment: .leading)
            .padding(metrics.stageInset)
            .frame(
                maxWidth: .infinity,
                minHeight: metrics.stageArtHeight,
                alignment: .bottomLeading
            )
            .background {
                ZStack {
                    MacArtwork(
                        client: client,
                        path: presentation.artPath,
                        rendition: .backdrop
                    )
                    MacHomeStageScrim()
                }
            }
            .clipShape(stageShape)
            .overlay(stageShape.strokeBorder(
                MarinerPalette.onSurface.opacity(layout.chrome.usesSolidChrome ? 0.22 : 0.12),
                lineWidth: layout.focus.borderWidth
            ))
    }

    private var stackedStage: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacArtwork(
                client: client,
                path: presentation.artPath,
                rendition: .backdrop
            )
            .frame(height: metrics.stageStackedArtHeight)
            .frame(maxWidth: .infinity)
            .overlay {
                LinearGradient(
                    colors: [.clear, MarinerPalette.surfaceContainerLow],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .accessibilityHidden(true)
            spotlightContent(overArt: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(metrics.stageInset)
        }
        .background(MarinerPalette.surfaceContainerLow)
        .clipShape(stageShape)
        .overlay(stageShape.strokeBorder(
            MarinerPalette.outlineVariant.opacity(0.55),
            lineWidth: layout.focus.borderWidth
        ))
    }

    private var simpleCard: some View {
        spotlightContent(overArt: false)
            .frame(maxWidth: metrics.spotlightTextMaxWidth, alignment: .leading)
            .padding(metrics.stageInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(stageShape.fill(MarinerPalette.surfaceContainer))
            .overlay(stageShape.strokeBorder(
                MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.45),
                lineWidth: layout.focus.borderWidth
            ))
    }

    private func spotlightContent(overArt: Bool) -> some View {
        let gap = layout.density.textSpacing + 4
        return VStack(alignment: .leading, spacing: gap) {
            eyebrow(overArt: overArt)
            Text(presentation.title)
                .font(MarinerTypography.hero)
                .fontWidth(.expanded)
                .foregroundStyle(overArt ? MarinerPalette.onMedia : MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let metadata = presentation.metadata?.trimmedNonEmpty {
                Text(metadata)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(
                        overArt ? MarinerPalette.onMedia.opacity(0.88) : MarinerPalette.onSurfaceVariant
                    )
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress = presentation.progress {
                MacHomeWatchTimeline(
                    fraction: progress,
                    duration: presentation.duration,
                    label: presentation.label,
                    overArt: overArt
                )
                .padding(.top, MarinerSpacing.xs)
            }
            if let overview = presentation.overview?.trimmedNonEmpty {
                Text(overview)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(overArt ? MarinerPalette.onMedia.opacity(0.82) : MarinerPalette.textMuted)
                    .lineSpacing(3)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            spotlightActions(overArt: overArt)
                .padding(.top, MarinerSpacing.sm)
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func spotlightActions(overArt: Bool) -> some View {
        let localDownloadID = presentation.localDownloadID
        let serverItem = presentation.serverPlayableItem
        let serverAction: MacPlayAction? = presentation.requiresServerPlayback
            ? macPlayOnline
            : (macPlay ?? macPlayOnline)
        let showsLocalPlay = localDownloadID != nil && macPlayOffline != nil
        let showsServerPlay = serverItem != nil && serverAction != nil
        let showsPlay = showsLocalPlay || showsServerPlay
        let stack: AnyLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.sm))
        stack {
            if let localDownloadID, let macPlayOffline {
                playButton(
                    label: MacHomeFormatting.playAccessibilityLabel(
                        kind: presentation.kind,
                        title: presentation.title,
                        strings: strings
                    )
                ) {
                    macPlayOffline(presentation.id, localDownloadID)
                }
            } else if let item = serverItem, let serverAction {
                playButton(
                    label: MacHomeFormatting.playAccessibilityLabel(
                        kind: presentation.kind,
                        title: presentation.title,
                        strings: strings
                    )
                ) {
                    serverAction(item)
                }
            }
            MacHomeFocusableButton(
                accessibilityLabel: strings.openDetails(presentation.title),
                action: { onOpen(presentation.target) }
            ) {
                MacHomeButtonLabel(
                    title: strings.detail.details,
                    symbol: "info.circle",
                    primary: showsPlay ? false : !overArt
                )
            }
            .accessibilityIdentifier("home.spotlight.details")
        }
    }

    private func playButton(
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        MacHomeFocusableButton(
            accessibilityLabel: label,
            action: action
        ) {
            MacHomeButtonLabel(
                title: presentation.kind == .resume
                    ? strings.home.resume
                    : strings.common.play,
                symbol: "play.fill",
                primary: true
            )
        }
        .accessibilityIdentifier("home.spotlight.play")
        .help(label)
    }

    private func eyebrow(overArt: Bool) -> some View {
        HStack(spacing: MarinerSpacing.ten) {
            Capsule()
                .frame(width: 20, height: 1)
                .accessibilityHidden(true)
            Text(presentation.label)
                .font(MarinerTypography.captionSemibold)
                .tracking(1.35)
                .textCase(.uppercase)
                .fixedSize(horizontal: false, vertical: true)
            Capsule()
                .frame(width: 20, height: 1)
                .accessibilityHidden(true)
        }
        .foregroundStyle(overArt ? MarinerPalette.onMedia.opacity(0.9) : MarinerPalette.accent)
    }
}

/// Scrim over the cinematic backdrop. It darkens the bottom and the reading
/// edge using the theme's overlay token so on-media text stays readable in
/// dark and light themes alike. SwiftUI unit points do not mirror gradients
/// for RTL, so the horizontal edge is chosen from the layout direction.
struct MacHomeStageScrim: View {
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: MarinerPalette.overlayScrim.opacity(0.22), location: 0),
                    .init(color: MarinerPalette.overlayScrim.opacity(0.42), location: 0.45),
                    .init(color: MarinerPalette.overlayScrim, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: Self.readingEdgeColors(for: layoutDirection),
                startPoint: UnitPoint(x: 0, y: 0.5),
                endPoint: UnitPoint(x: 1, y: 0.5)
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func readingEdgeColors(for direction: LayoutDirection) -> [Color] {
        let dark = MarinerPalette.overlayScrim.opacity(0.82)
        let mid = MarinerPalette.overlayScrim.opacity(0.25)
        return direction == .rightToLeft
            ? [.clear, mid, dark]
            : [dark, mid, .clear]
    }
}
