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
        let playableItem = presentation.playableItem
        let showsPlay = playableItem != nil && macPlay != nil
        let stack: AnyLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.sm))
        stack {
            if let item = playableItem, let macPlay {
                MacHomeFocusableButton(
                    accessibilityLabel: strings.playNamed(presentation.title),
                    action: { macPlay(item) }
                ) {
                    MacHomeButtonLabel(
                        title: presentation.kind == .resume
                            ? strings.home.resume
                            : strings.common.play,
                        symbol: "play.fill",
                        primary: true
                    )
                }
                .help(strings.playNamed(presentation.title))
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
        }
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

/// Scrim over the cinematic backdrop. It darkens the bottom and leading edge
/// using the theme's overlay token so on-media text stays readable in dark and
/// light themes alike.
struct MacHomeStageScrim: View {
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
                colors: [
                    MarinerPalette.overlayScrim.opacity(0.82),
                    MarinerPalette.overlayScrim.opacity(0.25),
                    .clear,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
