import SwiftUI

/// Design tokens mirrored from `themes/mariner-dark.json` in the server repo
/// (`designs/design-system.md`). Dark is the default Mariner package; sea-glass
/// is the single accent. Palette packages are resolved server-side per profile
/// in a later milestone -- components consume these semantic names so a dynamic
/// theme can replace them without touching feature code.
public enum MarinerPalette {
    public static let background = Color(hex: 0x131314)
    public static let surfaceContainerLowest = Color(hex: 0x0E0E0F)
    public static let surfaceContainerLow = Color(hex: 0x1B1B1D)
    public static let surfaceContainer = Color(hex: 0x201F21)
    public static let surfaceContainerHigh = Color(hex: 0x2A2A2B)
    public static let surfaceContainerHighest = Color(hex: 0x353436)
    public static let surfaceVariant = Color(hex: 0x353436)
    public static let primaryContainer = Color(hex: 0x0B1220)
    public static let maritimeInner = Color(hex: 0x1A2235)
    public static let maritimeOuter = Color(hex: 0x0B1220)

    public static let onSurface = Color(hex: 0xE5E2E3)
    public static let onSurfaceVariant = Color(hex: 0xC6C6CC)
    public static let textFoam = Color(hex: 0xF8FAFC)
    public static let textMuted = Color(hex: 0x94A3B8)
    public static let onMedia = Color(hex: 0xF8FAFC)

    public static let accent = Color(hex: 0x14B8A6)
    public static let onPrimary = Color(hex: 0x2A3040)
    public static let outline = Color(hex: 0x909096)
    public static let outlineVariant = Color(hex: 0x45474C)
    public static let overlayScrim = Color.black.opacity(0.7)
    public static let error = Color(hex: 0xFFB4AB)
    public static let warning = Color(hex: 0xFBBF24)

    /// The maritime backdrop used on auth and empty surfaces.
    public static var maritimeGradient: LinearGradient {
        LinearGradient(
            colors: [maritimeInner, maritimeOuter, background],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

public extension Color {
    /// Builds an sRGB color from a 0xRRGGBB literal.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
