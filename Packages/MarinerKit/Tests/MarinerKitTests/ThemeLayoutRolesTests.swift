import Foundation
import SwiftUI
import Testing
@testable import MarinerKit

@Suite("Theme layout roles")
struct ThemeLayoutRolesTests {
    @Test("mariner-dark resolves to safe baseline layout roles")
    func marinerDarkBaseline() {
        let layout = MarinerThemeLayout.marinerDark
        #expect(layout.nav == .top)
        #expect(layout.navSet == .full)
        #expect(layout.targets == .standard)
        #expect(layout.targets.minimumTargetHeight == 44)
        #expect(layout.density == .comfortable)
        #expect(layout.density.screenMargin == 20)
        #expect(layout.density.sectionSpacing == 28)
        #expect(layout.density.detailSpacing == 24)
        #expect(layout.density.rowSpacing == 12)
        #expect(layout.density.gridSpacing == 18)
        #expect(layout.density.cardPadding == 14)
        #expect(layout.density.textSpacing == 6)
        #expect(layout.content == .wide)
        #expect(layout.content.maxWidth == nil)
        #expect(!layout.content.isBoxed)
        #expect(layout.hero == .cinema)
        #expect(layout.hero.showsSpotlight)
        #expect(layout.hero.usesBackdropArtwork)
        #expect(layout.hero.spotlightHeight == 340)
        #expect(layout.cards == .poster)
        #expect(!layout.cards.usesLandscapeAspect)
        #expect(layout.cards.railCardWidth == 132)
        #expect(layout.cards.gridMinimumWidth == 132)
        #expect(abs(layout.cards.aspectRatio(for: 2.0 / 3.0) - 2.0 / 3.0) < 0.0001)
        #expect(layout.motion == .full)
        #expect(layout.motion.allowsMotion)
        #expect(layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: false) != nil)
        #expect(layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: true) == nil)
        #expect(layout.chrome == .glass)
        #expect(layout.chrome.showsBackdropArtwork)
        #expect(!layout.chrome.usesSolidChrome)
        #expect(layout.focus == .subtle)
        #expect(layout.focus.borderWidth == 1)
        #expect(layout.focus.ringWidth == 2)
        #expect(layout.focus.ringOpacity == 0.55)
        #expect(layout.typeScale == .standard)
        #expect(layout.typeScale.scaleFactor == 1)
    }

    @Test("server layout roles resolve to semantic metrics")
    func resolvesEveryRole() {
        let raw = ThemeLayout(
            nav: "rail",
            navSet: "kid",
            targets: "large",
            density: "compact",
            content: "boxed",
            hero: "simple",
            cards: "landscape",
            motion: "reduced",
            chrome: "flat",
            focus: "bold",
            typeScale: "large"
        )
        let layout = MarinerThemeLayout(themeLayout: raw)
        #expect(layout.nav == .rail)
        #expect(layout.navSet == .kid)
        #expect(layout.targets == .large)
        #expect(layout.targets.minimumTargetHeight == 52)
        #expect(layout.density == .compact)
        #expect(layout.density.screenMargin == 16)
        #expect(layout.density.sectionSpacing == 20)
        #expect(layout.density.detailSpacing == 18)
        #expect(layout.density.rowSpacing == 8)
        #expect(layout.density.gridSpacing == 10)
        #expect(layout.density.cardPadding == 10)
        #expect(layout.density.textSpacing == 4)
        #expect(layout.content == .boxed)
        #expect(layout.content.maxWidth == 760)
        #expect(layout.content.isBoxed)
        #expect(layout.hero == .simple)
        #expect(layout.hero.showsSpotlight)
        #expect(!layout.hero.usesBackdropArtwork)
        #expect(layout.hero.spotlightHeight == nil)
        #expect(layout.cards == .landscape)
        #expect(layout.cards.usesLandscapeAspect)
        #expect(layout.cards.railCardWidth == 236)
        #expect(layout.cards.gridMinimumWidth == 220)
        #expect(abs(layout.cards.aspectRatio(for: 2.0 / 3.0) - 16.0 / 9.0) < 0.0001)
        #expect(layout.motion == .reduced)
        #expect(!layout.motion.allowsMotion)
        #expect(layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: false) == nil)
        #expect(layout.chrome == .flat)
        #expect(!layout.chrome.showsBackdropArtwork)
        #expect(layout.chrome.usesSolidChrome)
        #expect(layout.focus == .bold)
        #expect(layout.focus.borderWidth == 2)
        #expect(layout.focus.ringWidth == 3)
        #expect(layout.focus.ringOpacity == 0.9)
        #expect(layout.typeScale == .large)
        #expect(layout.typeScale.scaleFactor == 1.15)

        let noneHero = MarinerThemeLayout(themeLayout: ThemeLayout(density: "spacious", hero: "none"))
        #expect(noneHero.hero == .none)
        #expect(!noneHero.hero.showsSpotlight)
        #expect(noneHero.density.screenMargin == 24)
        #expect(noneHero.density.sectionSpacing == 34)
        #expect(noneHero.density.detailSpacing == 30)
        #expect(noneHero.density.rowSpacing == 16)
        #expect(noneHero.density.gridSpacing == 24)
        #expect(noneHero.density.cardPadding == 18)
        #expect(noneHero.density.textSpacing == 8)
    }

    @Test("unknown role values fall back to mariner-dark defaults")
    func unknownRolesFallBack() {
        let raw = ThemeLayout(
            nav: "future-nav",
            navSet: "future-set",
            targets: "huge",
            density: "dense",
            content: "fullbleed",
            hero: "carousel",
            cards: "square",
            motion: "cinematic",
            chrome: "frosted",
            focus: "neon",
            typeScale: "giant"
        )
        #expect(MarinerThemeLayout(themeLayout: raw) == .marinerDark)
    }

    @Test("layout and capability decoding default missing or unknown fields")
    func decodesWithDefaults() throws {
        let partialLayout = Data(#"{"nav":"future","hero":"simple","chrome":"flat"}"#.utf8)
        let layout = try JSONDecoder().decode(ThemeLayout.self, from: partialLayout)
        #expect(layout.nav == "future")
        #expect(layout.hero == "simple")
        #expect(layout.chrome == "flat")
        #expect(layout.navSet == "full")
        #expect(layout.density == "comfortable")
        #expect(layout.content == "wide")
        #expect(layout.cards == "poster")
        #expect(layout.motion == "full")
        #expect(layout.focus == "subtle")
        #expect(layout.typeScale == "standard")
        let resolved = MarinerThemeLayout(themeLayout: layout)
        #expect(resolved.nav == .top)
        #expect(resolved.hero == .simple)
        #expect(resolved.chrome == .flat)

        let bareTheme = Data(#"{"id":"bare","name":"Bare"}"#.utf8)
        let theme = try JSONDecoder().decode(ResolvedTheme.self, from: bareTheme)
        #expect(theme.schema == 1)
        #expect(theme.tokens.isEmpty)
        #expect(theme.layout == ThemeLayout())
        #expect(theme.capabilities == ThemeCapabilities())
        #expect(theme.capabilities.showRatingText)

        let hiddenCapabilities = try JSONDecoder().decode(
            ThemeCapabilities.self,
            from: Data(#"{"showRatingText":false}"#.utf8)
        )
        #expect(!hiddenCapabilities.showRatingText)
        let emptyCapabilities = try JSONDecoder().decode(
            ThemeCapabilities.self,
            from: Data("{}".utf8)
        )
        #expect(emptyCapabilities.showRatingText)
    }

    @Test("large type scale advances Dynamic Type without reducing it")
    func typeScaleMapping() {
        #expect(MarinerTypeScaleMode.standard.scaledDynamicTypeSize(.large) == .large)
        let large = MarinerTypeScaleMode.large
        #expect(large.scaledDynamicTypeSize(.xSmall) == .small)
        #expect(large.scaledDynamicTypeSize(.small) == .medium)
        #expect(large.scaledDynamicTypeSize(.medium) == .large)
        #expect(large.scaledDynamicTypeSize(.large) == .xLarge)
        #expect(large.scaledDynamicTypeSize(.xLarge) == .xxLarge)
        #expect(large.scaledDynamicTypeSize(.xxLarge) == .xxxLarge)
        #expect(large.scaledDynamicTypeSize(.xxxLarge) == .accessibility1)
        #expect(large.scaledDynamicTypeSize(.accessibility1) == .accessibility2)
        #expect(large.scaledDynamicTypeSize(.accessibility2) == .accessibility3)
        #expect(large.scaledDynamicTypeSize(.accessibility3) == .accessibility4)
        #expect(large.scaledDynamicTypeSize(.accessibility4) == .accessibility5)
        #expect(large.scaledDynamicTypeSize(.accessibility5) == .accessibility5)
    }

    @Test("snapshots and environment defaults carry layout and rating capability")
    @MainActor
    func snapshotAndEnvironmentDefaults() {
        let resolved = ResolvedTheme(
            id: "grandparent",
            name: "Grandparent",
            tokens: ["background": "#ffffff"],
            layout: ThemeLayout(
                density: "spacious",
                content: "boxed",
                hero: "none",
                cards: "landscape",
                motion: "reduced",
                chrome: "flat",
                focus: "bold",
                typeScale: "large"
            ),
            capabilities: ThemeCapabilities(showRatingText: false)
        )
        let snapshot = ThemeSnapshot(resolvedTheme: resolved)
        let layout = MarinerThemeLayout(themeLayout: snapshot.layout)
        #expect(layout.density == .spacious)
        #expect(layout.content == .boxed)
        #expect(layout.hero == .none)
        #expect(layout.cards == .landscape)
        #expect(layout.motion == .reduced)
        #expect(layout.chrome == .flat)
        #expect(layout.focus == .bold)
        #expect(layout.typeScale == .large)
        #expect(!snapshot.capabilities.showRatingText)

        let store = ThemeStore()
        #expect(store.layout == .marinerDark)
        #expect(store.shouldShowRatingText(profileKind: "standard") == true)
        #expect(!store.shouldShowRatingText(profileKind: "kid"))
        #expect(store.shouldShowRatingText(profileKind: "standard", snapshot: snapshot) == false)

        let defaults = EnvironmentValues()
        #expect(defaults.marinerTheme == .marinerDark)
        #expect(defaults.marinerLayout == .marinerDark)
        #expect(defaults.marinerShowsRatingText)
    }
}
