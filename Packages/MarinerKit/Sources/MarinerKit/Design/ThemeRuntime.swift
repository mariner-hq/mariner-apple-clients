import Foundation
import SwiftUI

/// Concrete sRGB values parsed from a theme package's token strings.
public struct ThemeColor: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    /// Parses `#rrggbb`, `#rgb`, `rgb(...)`, `rgba(...)` and resolves
    /// `var(--theme-<token>)` references through the same token map.
    public static func parse(_ raw: String, tokens: [String: String], seen: Set<String> = []) -> ThemeColor? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("var(--theme-"), value.hasSuffix(")") {
            let token = String(value.dropFirst("var(--theme-".count).dropLast())
            guard !seen.contains(token), let referenced = tokens[token] else { return nil }
            var nextSeen = seen
            nextSeen.insert(token)
            return parse(referenced, tokens: tokens, seen: nextSeen)
        }
        if value.hasPrefix("#") {
            let hex = String(value.dropFirst())
            if hex.count == 3 {
                guard let components = UInt32(hex, radix: 16) else { return nil }
                let r = Double((components >> 8) & 0xF) / 15
                let g = Double((components >> 4) & 0xF) / 15
                let b = Double(components & 0xF) / 15
                return ThemeColor(red: r, green: g, blue: b, alpha: 1)
            }
            if hex.count == 6 || hex.count == 8 {
                guard let components = UInt32(hex, radix: 16) else { return nil }
                if hex.count == 6 {
                    return ThemeColor(
                        red: Double((components >> 16) & 0xFF) / 255,
                        green: Double((components >> 8) & 0xFF) / 255,
                        blue: Double(components & 0xFF) / 255,
                        alpha: 1
                    )
                }
                return ThemeColor(
                    red: Double((components >> 24) & 0xFF) / 255,
                    green: Double((components >> 16) & 0xFF) / 255,
                    blue: Double((components >> 8) & 0xFF) / 255,
                    alpha: Double(components & 0xFF) / 255
                )
            }
            return nil
        }
        if value.hasPrefix("rgb(") || value.hasPrefix("rgba(") {
            guard let open = value.firstIndex(of: "("),
                  let close = value.lastIndex(of: ")"),
                  close > open
            else { return nil }
            let inner = value[value.index(after: open)..<close]
            let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3 || parts.count == 4,
                  let r = Double(parts[0]),
                  let g = Double(parts[1]),
                  let b = Double(parts[2])
            else { return nil }
            let a = parts.count == 4 ? Double(parts[3]) ?? 1 : 1
            return ThemeColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
        }
        return nil
    }
}

/// Immutable palette snapshot consumed by `MarinerPalette` at render time.
/// Missing tokens fall back to the embedded mariner-dark baseline.
public struct ThemeSnapshot: Sendable, Equatable {
    public let id: String
    public let name: String
    public let colorScheme: String
    public let layout: ThemeLayout
    public let capabilities: ThemeCapabilities
    public let tokens: [String: String]
    private let colors: [String: ThemeColor]

    public static let defaultTokens: [String: String] = [
        "accent-sea-glass": "#14b8a6",
        "background": "#131314",
        "color-scheme": "dark",
        "error": "#ffb4ab",
        "maritime-inner": "#1a2235",
        "maritime-outer": "#0b1220",
        "on-media": "#f8fafc",
        "on-primary": "#2a3040",
        "on-surface": "#e5e2e3",
        "on-surface-variant": "#c6c6cc",
        "outline": "#909096",
        "outline-variant": "#45474c",
        "overlay-scrim": "rgba(0, 0, 0, 0.7)",
        "primary-container": "#0b1220",
        "surface-container": "#201f21",
        "surface-container-high": "#2a2a2b",
        "surface-container-highest": "#353436",
        "surface-container-low": "#1b1b1d",
        "surface-container-lowest": "#0e0e0f",
        "surface-variant": "#353436",
        "text-foam": "#f8fafc",
        "text-muted": "#94a3b8",
        "warning": "#fbbf24",
    ]

    public static let marinerDark = ThemeSnapshot(
        id: "mariner-dark",
        name: "Mariner Dark",
        colorScheme: "dark",
        layout: ThemeLayout(),
        capabilities: ThemeCapabilities(),
        tokens: defaultTokens
    )

    public init(
        id: String,
        name: String,
        colorScheme: String,
        layout: ThemeLayout,
        capabilities: ThemeCapabilities,
        tokens: [String: String]
    ) {
        self.id = id
        self.name = name
        self.colorScheme = colorScheme
        self.layout = layout
        self.capabilities = capabilities
        var merged = Self.defaultTokens
        for (key, value) in tokens {
            merged[key] = value
        }
        self.tokens = merged
        var parsed: [String: ThemeColor] = [:]
        for (key, value) in merged {
            if let color = ThemeColor.parse(value, tokens: merged) {
                parsed[key] = color
            }
        }
        self.colors = parsed
    }

    public init(resolvedTheme: ResolvedTheme) {
        self.init(
            id: resolvedTheme.id,
            name: resolvedTheme.name,
            colorScheme: resolvedTheme.tokens["color-scheme"] ?? "dark",
            layout: resolvedTheme.layout,
            capabilities: resolvedTheme.capabilities,
            tokens: resolvedTheme.tokens
        )
    }

    public func color(named token: String) -> Color? {
        colors[token]?.color
    }
}

/// Process-wide current palette snapshot. Theme changes are applied by the
/// app's root `ThemeStore` and the view tree is refreshed by its theme id.
public enum ThemeRuntime {
    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var snapshot: ThemeSnapshot = .marinerDark

        func read() -> ThemeSnapshot {
            lock.withLock { snapshot }
        }

        func write(_ snapshot: ThemeSnapshot) {
            lock.withLock { self.snapshot = snapshot }
        }
    }

    private static let storage = Storage()

    public static var current: ThemeSnapshot {
        storage.read()
    }

    public static func apply(_ snapshot: ThemeSnapshot) {
        storage.write(snapshot)
    }

    public static func reset() {
        storage.write(.marinerDark)
    }
}
