import Foundation
import Testing
@testable import MarinerKit

@Suite("Themes")
struct ThemeModelsTests {
    private let bootScript = """
    (function(){var t={"schema":1,"id":"mariner-light","name":"Mariner Light","description":"Light canvas","tokens":{"background":"#f8fafc","foreground":"#0f172a","accent-sea-glass":"#115e59","on-primary":"#ffffff","color-scheme":"light","surface-container":"#f1f5f9","focus-color":"var(--theme-accent-sea-glass)","overlay-scrim":"rgba(15, 23, 42, 0.65)"},"layout":{"nav":"top","navSet":"full","targets":"standard","density":"comfortable","content":"wide","hero":"cinema","cards":"poster","motion":"full","chrome":"glass","focus":"subtle","typeScale":"standard"},"capabilities":{"showRatingText":true}};var r=document.documentElement;window.__MARINER_THEME__=t;})();
    """

    @Test("parses the resolved theme JSON from the boot script")
    func parsesBootScript() throws {
        let theme = try ResolvedTheme.parseBootScript(bootScript)
        #expect(theme.id == "mariner-light")
        #expect(theme.name == "Mariner Light")
        #expect(theme.tokens["accent-sea-glass"] == "#115e59")
        #expect(theme.tokens["color-scheme"] == "light")
        #expect(theme.layout.nav == "top")
        #expect(theme.capabilities.showRatingText)
    }

    @Test("rejects malformed boot scripts")
    func rejectsMalformedScript() {
        #expect(throws: MarinerError.self) {
            _ = try ResolvedTheme.parseBootScript("window.__MARINER_THEME__={};")
        }
    }

    @Test("snapshot resolves inherit fallbacks and colour formats")
    func snapshotColors() {
        let resolved = ResolvedTheme(
            id: "custom",
            name: "Custom",
            tokens: [
                "background": "#112233",
                "accent-sea-glass": "#0af",
                "on-primary": "rgba(255, 0, 0, 0.5)",
                "color-scheme": "dark",
                "focus-color": "var(--theme-accent-sea-glass)",
            ]
        )
        let snapshot = ThemeSnapshot(resolvedTheme: resolved)
        #expect(snapshot.id == "custom")
        #expect(snapshot.colorScheme == "dark")
        #expect(snapshot.tokens["text-foam"] == ThemeSnapshot.defaultTokens["text-foam"])

        let accent = ThemeColor.parse("#0af", tokens: snapshot.tokens)
        #expect(accent?.red == 0)
        #expect(accent?.green == Double(10) / 15)
        #expect(accent?.blue == 1)
        #expect(accent?.alpha == 1)

        let red = ThemeColor.parse("rgba(255, 0, 0, 0.5)", tokens: snapshot.tokens)
        #expect(red?.red == 1)
        #expect(red?.alpha == 0.5)

        let viaVar = ThemeColor.parse("var(--theme-accent-sea-glass)", tokens: snapshot.tokens)
        #expect(viaVar == accent)

        #expect(ThemeColor.parse("not-a-colour", tokens: snapshot.tokens) == nil)
    }

    @Test("theme rating visibility respects kid profiles and theme capability")
    @MainActor
    func ratingVisibility() {
        let store = ThemeStore()
        #expect(store.shouldShowRatingText(profileKind: "standard"))
        #expect(!store.shouldShowRatingText(profileKind: "kid"))
        let hidden = ThemeSnapshot(
            id: "quiet",
            name: "Quiet",
            colorScheme: "dark",
            layout: ThemeLayout(),
            capabilities: ThemeCapabilities(showRatingText: false),
            tokens: [:]
        )
        #expect(!store.shouldShowRatingText(profileKind: "standard", snapshot: hidden))
    }
}
