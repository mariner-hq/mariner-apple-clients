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
        #expect(snapshot.tokens["focus-color"] == "#0af")

        #expect(ThemeColor.parse("not-a-colour", tokens: snapshot.tokens) == nil)
    }

    @Test("rgb parsing rejects empty components and trailing junk")
    func rgbValidation() {
        let valid = ThemeColor.parse("rgb(1, 2, 3)", tokens: [:])
        #expect(valid?.red == 1.0 / 255.0)
        #expect(valid?.alpha == 1)
        #expect(ThemeColor.parse("rgba(1, 2, 3, 0.5)", tokens: [:])?.alpha == 0.5)
        for malformed in [
            "rgb(, 0, 0)",
            "rgb(0, , 0)",
            "rgb(0, 0, )",
            "rgb(0, 0, 0,)",
            "rgba(0, 0, 0, )",
            "rgb(0, 0, 0) trailing",
            "rgb(0, 0, 0)x",
            "rgb(0, 0, 0, 1, 2)",
            "rgb(0, 0)",
            "rgb(0, 0, 0, 2)",
        ] {
            #expect(ThemeColor.parse(malformed, tokens: [:]) == nil, "\(malformed)")
        }
    }

    @Test("long alias chains resolve iteratively with deterministic per-key cycle fallback")
    func longAliasChains() {
        let depth = 2048
        var tokens: [String: String] = [
            "color-scheme": "light",
            "accent-sea-glass": "var(--theme-alias-0)",
        ]
        for index in 0..<(depth - 1) {
            tokens["alias-\(index)"] = "var(--theme-alias-\(index + 1))"
        }
        tokens["alias-\(depth - 1)"] = "#123456"
        let snapshot = ThemeSnapshot(
            resolvedTheme: ResolvedTheme(id: "long-chain", name: "Long Chain", tokens: tokens)
        )
        #expect(snapshot.tokens["accent-sea-glass"] == "#123456")
        #expect(snapshot.tokens["alias-0"] == "#123456")
        #expect(snapshot.tokens["alias-\(depth - 1)"] == "#123456")

        var cycleTokens: [String: String] = [
            "color-scheme": "light",
            "text-foam": "var(--theme-text-muted)",
            "text-muted": "var(--theme-text-foam)",
            "accent-sea-glass": "var(--theme-text-foam)",
        ]
        for index in 0..<depth {
            cycleTokens["cycle-\(index)"] = "var(--theme-cycle-\((index + 1) % depth))"
        }
        let cyclic = ThemeSnapshot(
            resolvedTheme: ResolvedTheme(id: "long-cycle", name: "Long Cycle", tokens: cycleTokens)
        )
        #expect(cyclic.tokens["text-foam"] == ThemeSnapshot.lightTokens["text-foam"])
        #expect(cyclic.tokens["text-muted"] == ThemeSnapshot.lightTokens["text-muted"])
        #expect(cyclic.tokens["accent-sea-glass"] == ThemeSnapshot.lightTokens["text-foam"])
        #expect(cyclic.tokens["cycle-0"] == nil)

        var parserTokens: [String: String] = [:]
        for index in 0..<(depth - 1) {
            parserTokens["node-\(index)"] = "var(--theme-node-\(index + 1))"
        }
        parserTokens["node-\(depth - 1)"] = "#0af"
        #expect(ThemeColor.parse("var(--theme-node-0)", tokens: parserTokens)?.blue == 1)
    }

    @Test("A delimiter and engine flag in the theme name are only display text")
    func embeddedScriptText() throws {
        let name = "Paper;var r=window.__MARINER_THEME_ENGINE__=true"
        let script = """
        (function(){var t={"id":"paper","name":"\(name)"};var r=document.documentElement;window.__MARINER_THEME_ENGINE__=false;})();
        """
        let payload = try ThemeBootPayload.parse(script)
        #expect(payload.theme.name == name)
        #expect(!payload.engineEnabled)
        #expect(try ResolvedTheme.parseBootScript(script) == payload.theme)
    }

    @Test("boot script engine flag defaults on and honors false")
    func engineFlag() throws {
        let enabled = try ThemeBootPayload.parse(bootScript)
        #expect(enabled.theme.id == "mariner-light")
        #expect(enabled.engineEnabled)
        let disabled = "(function(){var t={\"schema\":1,\"id\":\"mariner-dark\",\"name\":\"Mariner Dark\",\"tokens\":{\"background\":\"#131314\",\"color-scheme\":\"dark\"},\"layout\":{},\"capabilities\":{}};var r=document.documentElement;window.__MARINER_THEME_ENGINE__=false;window.__MARINER_THEME__=t;})();"
        let off = try ThemeBootPayload.parse(disabled)
        #expect(off.theme.id == "mariner-dark")
        #expect(!off.engineEnabled)
    }

    @Test("light baseline mirrors the server mariner-light palette entries")
    func lightBaselineParity() {
        #expect(Set(ThemeSnapshot.lightTokens.keys) == Set(ThemeSnapshot.defaultTokens.keys))
        #expect(ThemeSnapshot.lightTokens["background"] == "#f8fafc")
        #expect(ThemeSnapshot.lightTokens["text-foam"] == "#0f172a")
        #expect(ThemeSnapshot.lightTokens["text-muted"] == "#475569")
        #expect(ThemeSnapshot.lightTokens["accent-sea-glass"] == "#115e59")
        #expect(ThemeSnapshot.lightTokens["on-primary"] == "#ffffff")
        #expect(ThemeSnapshot.lightTokens["on-surface"] == "#0f172a")
        #expect(ThemeSnapshot.lightTokens["on-surface-variant"] == "#475569")
        #expect(ThemeSnapshot.lightTokens["surface-container"] == "#f1f5f9")
        #expect(ThemeSnapshot.lightTokens["surface-container-high"] == "#e2e8f0")
        #expect(ThemeSnapshot.lightTokens["error"] == "#b91c1c")
        #expect(ThemeSnapshot.lightTokens["warning"] == "#b45309")
        #expect(ThemeSnapshot.lightTokens["overlay-scrim"] == "rgba(15, 23, 42, 0.65)")
        #expect(ThemeSnapshot.lightTokens["color-scheme"] == "light")
    }

    @Test("incomplete light themes fall back to the light baseline, keeping layout and capabilities")
    func partialLightFallback() {
        let layout = ThemeLayout(
            nav: "rail",
            navSet: "simple",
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
        let resolved = ResolvedTheme(
            id: "custom-light",
            name: "Custom Light",
            tokens: [
                "color-scheme": "light",
                "background": "#ffffff",
                "accent-sea-glass": "#0f766e",
            ],
            layout: layout,
            capabilities: ThemeCapabilities(showRatingText: false)
        )
        let snapshot = ThemeSnapshot(resolvedTheme: resolved)
        #expect(snapshot.id == "custom-light")
        #expect(snapshot.name == "Custom Light")
        #expect(snapshot.colorScheme == "light")
        #expect(snapshot.layout == layout)
        #expect(!snapshot.capabilities.showRatingText)
        #expect(snapshot.tokens["background"] == "#ffffff")
        #expect(snapshot.tokens["accent-sea-glass"] == "#0f766e")
        #expect(snapshot.tokens["text-foam"] == ThemeSnapshot.lightTokens["text-foam"])
        #expect(snapshot.tokens["on-surface"] == ThemeSnapshot.lightTokens["on-surface"])
        #expect(snapshot.tokens["on-primary"] == ThemeSnapshot.lightTokens["on-primary"])
        #expect(snapshot.tokens["surface-container"] == ThemeSnapshot.lightTokens["surface-container"])
        #expect(contrast(snapshot, "text-foam", "background") >= 4.5)
        #expect(contrast(snapshot, "text-muted", "surface-container") >= 4.5)
        #expect(contrast(snapshot, "accent-sea-glass", "on-primary") >= 4.5)
    }

    @Test("complete custom palettes keep every explicit token")
    func completeCustomPalette() {
        var tokens = ThemeSnapshot.lightTokens
        tokens["background"] = "#faf7f2"
        tokens["text-foam"] = "#2b241d"
        tokens["accent-sea-glass"] = "#b45309"
        tokens["on-primary"] = "#fff7ed"
        tokens["color-scheme"] = "light"
        let resolved = ResolvedTheme(id: "paper-custom", name: "Paper Custom", tokens: tokens)
        let snapshot = ThemeSnapshot(resolvedTheme: resolved)
        for (key, value) in tokens {
            #expect(snapshot.tokens[key] == value, "\(key)")
        }
        #expect(snapshot.id == "paper-custom")
        #expect(contrast(snapshot, "text-foam", "background") >= 4.5)
        #expect(contrast(snapshot, "accent-sea-glass", "on-primary") >= 4.5)
    }

    @Test("malformed and cyclic tokens fall back to the scheme baseline")
    func invalidTokensFallback() {
        let malformed = ResolvedTheme(
            id: "broken-light",
            name: "Broken Light",
            tokens: [
                "color-scheme": "light",
                "background": "not-a-colour",
                "text-foam": "rgb(999, 0, 0)",
                "text-muted": "rgba(0, 0, 0, 2)",
                "surface-container": "rgb(1, 2, 3) trailing",
                "accent-sea-glass": "var(--theme-missing)",
                "outline": "var(--theme-accent-sea-glass)",
                "outline-variant": "var(--theme-outline)",
            ]
        )
        let snapshot = ThemeSnapshot(resolvedTheme: malformed)
        #expect(snapshot.colorScheme == "light")
        #expect(snapshot.tokens["background"] == ThemeSnapshot.lightTokens["background"])
        #expect(snapshot.tokens["text-foam"] == ThemeSnapshot.lightTokens["text-foam"])
        #expect(snapshot.tokens["text-muted"] == ThemeSnapshot.lightTokens["text-muted"])
        #expect(snapshot.tokens["surface-container"] == ThemeSnapshot.lightTokens["surface-container"])
        #expect(snapshot.tokens["accent-sea-glass"] == ThemeSnapshot.lightTokens["accent-sea-glass"])
        #expect(snapshot.tokens["outline"] == ThemeSnapshot.lightTokens["accent-sea-glass"])
        #expect(snapshot.tokens["outline-variant"] == ThemeSnapshot.lightTokens["accent-sea-glass"])
        #expect(contrast(snapshot, "text-foam", "background") >= 4.5)

        let cyclic = ResolvedTheme(
            id: "cyclic-light",
            name: "Cyclic Light",
            tokens: [
                "color-scheme": "light",
                "text-foam": "var(--theme-text-foam)",
                "accent-sea-glass": "var(--theme-outline)",
                "outline": "var(--theme-accent-sea-glass)",
            ]
        )
        let cyclicSnapshot = ThemeSnapshot(resolvedTheme: cyclic)
        #expect(cyclicSnapshot.tokens["text-foam"] == ThemeSnapshot.lightTokens["text-foam"])
        #expect(cyclicSnapshot.tokens["accent-sea-glass"] == ThemeSnapshot.lightTokens["accent-sea-glass"])
        #expect(cyclicSnapshot.tokens["outline"] == ThemeSnapshot.lightTokens["outline"])
        #expect(contrast(cyclicSnapshot, "text-foam", "background") >= 4.5)
    }

    @Test("missing or invalid colour schemes default dark like the boot script")
    func invalidColorScheme() {
        let missing = ThemeSnapshot(
            resolvedTheme: ResolvedTheme(
                id: "bare",
                name: "Bare",
                tokens: ["background": "#101010"]
            )
        )
        #expect(missing.colorScheme == "dark")
        #expect(missing.tokens["color-scheme"] == "dark")
        #expect(missing.tokens["text-foam"] == ThemeSnapshot.defaultTokens["text-foam"])
        #expect(missing.tokens["background"] == "#101010")
        #expect(contrast(missing, "text-foam", "background") >= 4.5)

        let invalid = ThemeSnapshot(
            resolvedTheme: ResolvedTheme(
                id: "sepia",
                name: "Sepia",
                tokens: ["color-scheme": "sepia", "background": "#101010"]
            )
        )
        #expect(invalid.colorScheme == "dark")
        #expect(invalid.tokens["color-scheme"] == "dark")
        #expect(contrast(invalid, "text-foam", "background") >= 4.5)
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

private func contrast(_ snapshot: ThemeSnapshot, _ foreground: String, _ background: String) -> Double {
    guard let fg = ThemeColor.parse(snapshot.tokens[foreground] ?? "", tokens: snapshot.tokens),
          let bg = ThemeColor.parse(snapshot.tokens[background] ?? "", tokens: snapshot.tokens)
    else {
        return 0
    }
    func luminance(_ color: ThemeColor) -> Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
    }
    let ordered = [luminance(fg), luminance(bg)].sorted(by: >)
    return (ordered[0] + 0.05) / (ordered[1] + 0.05)
}
