import SwiftUI
import Testing
@testable import MarinerKit

#if os(macOS)
import AppKit

/// Locks the baseline palette to the server's `themes/mariner-dark.json`
/// values (ADR-005). Accidental colour edits fail here before review.
@Suite("MarinerPalette parity")
@MainActor
struct MarinerPaletteTests {
    private func hex(_ color: Color) throws -> UInt32 {
        let nsColor = try #require(NSColor(color).usingColorSpace(.sRGB))
        let red = UInt32((nsColor.redComponent * 255).rounded())
        let green = UInt32((nsColor.greenComponent * 255).rounded())
        let blue = UInt32((nsColor.blueComponent * 255).rounded())
        return (red << 16) | (green << 8) | blue
    }

    private func rgba(_ color: Color) throws -> (red: UInt32, green: UInt32, blue: UInt32, alpha: Double) {
        let nsColor = try #require(NSColor(color).usingColorSpace(.sRGB))
        return (
            UInt32((nsColor.redComponent * 255).rounded()),
            UInt32((nsColor.greenComponent * 255).rounded()),
            UInt32((nsColor.blueComponent * 255).rounded()),
            Double(nsColor.alphaComponent)
        )
    }

    private func relativeLuminance(_ channels: (red: UInt32, green: UInt32, blue: UInt32)) -> Double {
        func linear(_ value: UInt32) -> Double {
            let channel = Double(value) / 255
            return channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(channels.red)
            + 0.7152 * linear(channels.green)
            + 0.0722 * linear(channels.blue)
    }

    private func contrast(_ first: Double, _ second: Double) -> Double {
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }

    @Test("sea-glass accent matches mariner-dark")
    func accent() throws {
        #expect(try hex(MarinerPalette.accent) == 0x14B8A6)
        #expect(try hex(MarinerPalette.onPrimary) == 0x2A3040)
    }

    @Test("surface scale matches mariner-dark")
    func surfaces() throws {
        #expect(try hex(MarinerPalette.background) == 0x131314)
        #expect(try hex(MarinerPalette.surfaceContainerLowest) == 0x0E0E0F)
        #expect(try hex(MarinerPalette.surfaceContainer) == 0x201F21)
        #expect(try hex(MarinerPalette.surfaceContainerHigh) == 0x2A2A2B)
        #expect(try hex(MarinerPalette.primaryContainer) == 0x0B1220)
        #expect(try hex(MarinerPalette.maritimeInner) == 0x1A2235)
        #expect(try hex(MarinerPalette.maritimeOuter) == 0x0B1220)
    }

    @Test("text, outline and semantic tokens match mariner-dark")
    func semantics() throws {
        #expect(try hex(MarinerPalette.textFoam) == 0xF8FAFC)
        #expect(try hex(MarinerPalette.textMuted) == 0x94A3B8)
        #expect(try hex(MarinerPalette.onSurface) == 0xE5E2E3)
        #expect(try hex(MarinerPalette.onSurfaceVariant) == 0xC6C6CC)
        #expect(try hex(MarinerPalette.outline) == 0x909096)
        #expect(try hex(MarinerPalette.outlineVariant) == 0x45474C)
        #expect(try hex(MarinerPalette.error) == 0xFFB4AB)
        #expect(try hex(MarinerPalette.warning) == 0xFBBF24)
        #expect(try hex(MarinerPalette.overlayScrim) == 0x000000)
    }

    @Test("hex initializer produces the expected sRGB value")
    func hexInitializer() throws {
        #expect(try hex(Color(hex: 0x123456)) == 0x123456)
        #expect(try hex(Color(hex: 0xFFFFFF)) == 0xFFFFFF)
    }

    @Test("Solid player controls have an opaque backing with readable on-media text")
    func solidMediaControls() throws {
        let foreground = try rgba(MarinerPalette.onMedia)
        let background = try rgba(MarinerPalette.mediaControlBacking)
        #expect(abs(background.alpha - 1) < 0.001)
        #expect(contrast(
            relativeLuminance((foreground.red, foreground.green, foreground.blue)),
            relativeLuminance((background.red, background.green, background.blue))
        ) >= 7)
    }

    @Test("media subtitle tokens are fixed, opaque-backed and contrast safe across themes")
    func mediaSubtitleTokens() throws {
        let light = try rgba(MarinerPalette.mediaSubtitleLight)
        let yellow = try rgba(MarinerPalette.mediaSubtitleYellow)
        let opaque = try rgba(MarinerPalette.mediaSubtitleBackingOpaque)
        let translucent = try rgba(MarinerPalette.mediaSubtitleBackingTranslucent)

        #expect(light.red == 255 && light.green == 255 && light.blue == 255)
        #expect(abs(light.alpha - 1) < 0.001)
        #expect(yellow.red == 0xFD && yellow.green == 0xE0 && yellow.blue == 0x47)
        #expect(abs(yellow.alpha - 1) < 0.001)
        #expect(opaque.red == 0 && opaque.green == 0 && opaque.blue == 0)
        #expect(abs(opaque.alpha - 1) < 0.001)
        #expect(translucent.red == 0 && translucent.green == 0 && translucent.blue == 0)
        #expect(abs(translucent.alpha - 0.72) < 0.005)
        #expect(translucent.alpha > 0 && translucent.alpha < 1)

        let whiteLuminance = relativeLuminance((255, 255, 255))
        let yellowLuminance = relativeLuminance((yellow.red, yellow.green, yellow.blue))
        let blackLuminance = relativeLuminance((0, 0, 0))
        // Worst case translucent backing over a pure white video frame:
        // 0.72 black alpha leaves 28% sRGB (~71/255) luminance.
        let worstCase = UInt32((255 * (1 - translucent.alpha)).rounded())
        let translucentLuminance = relativeLuminance((worstCase, worstCase, worstCase))

        #expect(contrast(whiteLuminance, blackLuminance) >= 15)
        #expect(contrast(yellowLuminance, blackLuminance) >= 10)
        #expect(contrast(whiteLuminance, translucentLuminance) >= 7)
        #expect(contrast(yellowLuminance, translucentLuminance) >= 4.5)
    }
}
#endif
