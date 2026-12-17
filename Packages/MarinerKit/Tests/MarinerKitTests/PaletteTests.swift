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
}
#endif
