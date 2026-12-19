import SwiftUI

/// Design tokens shared with the server's theme packages
/// (`themes/mariner-dark.json`, `designs/design-system.md`). Components read
/// these semantic names; the active `ThemeSnapshot` supplies the concrete
/// colours so server palette themes repaint the whole UI without per-view
/// branches.
public enum MarinerPalette {
    /// Delay resolution until SwiftUI has the consuming view's environment.
    /// Even a cached gradient can be used in two differently themed scenes.
    private struct Token: ShapeStyle, Hashable {
        let name: String

        func resolve(in environment: EnvironmentValues) -> Color.Resolved {
            let color = environment.marinerTheme.color(named: name)
                ?? ThemeSnapshot.marinerDark.color(named: name)
                ?? Color(hex: 0x000000)
            return color.resolve(in: environment)
        }
    }

    private static func token(_ name: String) -> Color {
        Color(Token(name: name))
    }

    public static var background: Color { token("background") }
    public static var surfaceContainerLowest: Color { token("surface-container-lowest") }
    public static var surfaceContainerLow: Color { token("surface-container-low") }
    public static var surfaceContainer: Color { token("surface-container") }
    public static var surfaceContainerHigh: Color { token("surface-container-high") }
    public static var surfaceContainerHighest: Color { token("surface-container-highest") }
    public static var surfaceVariant: Color { token("surface-variant") }
    public static var primaryContainer: Color { token("primary-container") }
    public static var maritimeInner: Color { token("maritime-inner") }
    public static var maritimeOuter: Color { token("maritime-outer") }

    public static var onSurface: Color { token("on-surface") }
    public static var onSurfaceVariant: Color { token("on-surface-variant") }
    public static var textFoam: Color { token("text-foam") }
    public static var textMuted: Color { token("text-muted") }
    public static var onMedia: Color { token("on-media") }

    public static var accent: Color { token("accent-sea-glass") }
    public static var onPrimary: Color { token("on-primary") }
    public static var outline: Color { token("outline") }
    public static var outlineVariant: Color { token("outline-variant") }
    public static var overlayScrim: Color { token("overlay-scrim") }
    public static var error: Color { token("error") }
    public static var warning: Color { token("warning") }

    /// Dedicated media-overlay tokens for text subtitles. Unlike theme tokens
    /// (`warning` turns brown on light themes and `overlay-scrim` is neither
    /// fully opaque nor guaranteed dark in light themes), these fixed values
    /// stay readable over video on every theme. Locked by `MarinerPaletteTests`.
    public static var mediaSubtitleLight: Color { Color(hex: 0xFFFFFF) }
    public static var mediaSubtitleYellow: Color { Color(hex: 0xFDE047) }
    public static var mediaSubtitleBackingOpaque: Color { Color(hex: 0x000000) }
    public static var mediaSubtitleBackingTranslucent: Color { Color(hex: 0x000000, opacity: 0.72) }

    /// Solid video chrome still uses on-media foregrounds, including in
    /// light themes. A general-purpose surface can be almost white.
    public static var mediaControlBacking: Color { mediaSubtitleBackingOpaque }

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
