import CoreGraphics
import MarinerKit
import SwiftUI

/// Pure responsive metrics for the macOS Home surface. The viewport keeps a
/// contained reading column, scales the cinematic stage and rail cards with
/// theme density and Dynamic Type, and switches the spotlight and Together
/// card to stacked compositions when large text or a narrow window needs
/// vertical flow.
struct MacHomeLayoutMetrics: Equatable, Sendable {
    static let togetherColumnWidthRange: ClosedRange<CGFloat> = 280...320
    static let togetherSideBySideMinimumContentWidth: CGFloat = 860
    let viewport: CGSize
    let horizontalPadding: CGFloat
    let contentWidth: CGFloat
    let topPadding: CGFloat
    let bottomPadding: CGFloat
    let sectionSpacing: CGFloat
    let rowSpacing: CGFloat
    let cardSpacing: CGFloat
    let cardWidth: CGFloat
    let wideCardWidth: CGFloat
    let cardAspectRatio: CGFloat
    let stageArtHeight: CGFloat
    let stageStackedArtHeight: CGFloat
    let stageInset: CGFloat
    let spotlightTextMaxWidth: CGFloat
    let targetHeight: CGFloat
    let showsSpotlight: Bool
    let usesCinematicStage: Bool
    let stacksSpotlight: Bool
    let togetherColumnWidth: CGFloat
    let stacksTogether: Bool
    let usesSolidChrome: Bool
    let usesLandscapeCards: Bool
    let isAccessibilityType: Bool

    /// Standard poster cards fit comfortably in the poster decode ceiling;
    /// accessibility and landscape cards can span wider columns and keep the
    /// larger card rendition. Wide cards and the spotlight always use card or
    /// backdrop renditions.
    var posterRendition: MacArtworkRendition {
        MacArtworkRendition.posterCard(
            isAccessibilitySize: isAccessibilityType,
            usesLandscapeCards: usesLandscapeCards
        )
    }

    init(viewport: CGSize, layout: MarinerThemeLayout, typeSize: DynamicTypeSize) {
        let width = max(viewport.width, 0)
        let height = max(viewport.height, 0)
        let padding = layout.density.screenMargin
        let maxContentWidth: CGFloat
        switch layout.content {
        case .wide: maxContentWidth = 1240
        case .boxed: maxContentWidth = 760
        }
        let content = min(max(0, width - padding * 2), maxContentWidth)
        let accessibility = typeSize.isAccessibilitySize
        let baseCardWidth: CGFloat
        switch layout.density {
        case .compact: baseCardWidth = 128
        case .comfortable: baseCardWidth = 152
        case .spacious: baseCardWidth = 180
        }
        let posterWidth = baseCardWidth + (accessibility ? 56 : 0)
        let wideWidth = (posterWidth * 1.75).rounded()
        let landscape = layout.cards.usesLandscapeAspect
        let cinematic = layout.hero == .cinema && layout.chrome.showsBackdropArtwork
        let stacked = cinematic && (accessibility || content < 700)
        let togetherStacks = accessibility
            || content < Self.togetherSideBySideMinimumContentWidth
        let togetherWidth = min(
            Self.togetherColumnWidthRange.upperBound,
            max(Self.togetherColumnWidthRange.lowerBound, content * 0.26)
        )
        let idealStage = max(240, min(560, content * (accessibility ? 0.5 : 0.42)))
        let viewportCap = max(180, height * (accessibility ? 0.64 : 0.58))
        let stageHeight = cinematic ? max(200, min(idealStage, viewportCap)) : 0
        let stackedHeight = cinematic ? max(160, min(320, content * 9.0 / 16.0)) : 0
        let inset = max(24, layout.density.cardPadding * 2)

        self.viewport = viewport
        horizontalPadding = padding
        contentWidth = content
        switch layout.density {
        case .compact: topPadding = 20
        case .comfortable: topPadding = 28
        case .spacious: topPadding = 36
        }
        bottomPadding = layout.density.sectionSpacing + MarinerSpacing.xxl
        sectionSpacing = layout.density.sectionSpacing
        rowSpacing = layout.density.rowSpacing
        cardSpacing = layout.density.rowSpacing + 4
        cardWidth = landscape ? wideWidth : posterWidth
        wideCardWidth = wideWidth
        cardAspectRatio = layout.cards.aspectRatio(for: 2.0 / 3.0)
        stageArtHeight = stageHeight
        stageStackedArtHeight = stackedHeight
        stageInset = inset
        spotlightTextMaxWidth = max(160, min(660, content - inset * 2))
        targetHeight = max(44, layout.targets.minimumTargetHeight)
        showsSpotlight = layout.hero.showsSpotlight
        usesCinematicStage = cinematic
        stacksSpotlight = stacked
        togetherColumnWidth = togetherWidth
        stacksTogether = togetherStacks
        usesSolidChrome = layout.chrome.usesSolidChrome
        usesLandscapeCards = landscape
        isAccessibilityType = accessibility
    }
}
