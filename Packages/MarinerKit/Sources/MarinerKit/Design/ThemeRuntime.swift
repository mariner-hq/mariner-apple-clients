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
                  let b = Double(parts[2]),
                  r.isFinite, g.isFinite, b.isFinite,
                  (0...255).contains(r), (0...255).contains(g), (0...255).contains(b)
            else { return nil }
            let alpha: Double
            if parts.count == 4 {
                guard let parsed = Double(parts[3]),
                      parsed.isFinite,
                      (0...1).contains(parsed)
                else { return nil }
                alpha = parsed
            } else {
                alpha = 1
            }
            return ThemeColor(red: r / 255, green: g / 255, blue: b / 255, alpha: alpha)
        }
        return nil
    }
}

/// Resolves the concrete palette tokens for a snapshot. Explicit, parseable
/// tokens win; missing, malformed or cyclic tokens fall back to the embedded
/// baseline for the declared colour scheme. Baseline values are the server's
/// `mariner-dark` and `mariner-light` palette entries.
private enum ThemeTokenResolver {
    static func resolve(
        scheme: String,
        raw: [String: String],
        baseline: [String: String]
    ) -> [String: String] {
        var resolved = baseline
        resolved["color-scheme"] = scheme
        var overrides = raw.filter { $0.key != "color-scheme" }
        for key in cyclicKeys(in: overrides) {
            overrides.removeValue(forKey: key)
        }

        var cache: [String: String] = [:]
        var failed: Set<String> = []
        var visiting: Set<String> = []

        func concreteValue(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let referenced = referencedToken(trimmed) {
                return concrete(referenced)
            }
            return ThemeColor.parse(trimmed, tokens: [:]) != nil ? trimmed : nil
        }

        func concrete(_ key: String) -> String? {
            if let cached = cache[key] { return cached }
            if failed.contains(key) { return nil }
            guard visiting.insert(key).inserted else { return nil }
            defer { visiting.remove(key) }
            if let rawValue = overrides[key], let value = concreteValue(rawValue) {
                cache[key] = value
                return value
            }
            if let baseValue = baseline[key], let value = concreteValue(baseValue) {
                cache[key] = value
                return value
            }
            failed.insert(key)
            return nil
        }

        for key in overrides.keys {
            if let value = concrete(key) {
                resolved[key] = value
            }
        }
        return resolved
    }

    private static func referencedToken(_ value: String) -> String? {
        guard value.hasPrefix("var(--theme-"), value.hasSuffix(")") else { return nil }
        return String(value.dropFirst("var(--theme-".count).dropLast())
    }

    private static func cyclicKeys(in raw: [String: String]) -> Set<String> {
        var edges: [String: String] = [:]
        for (key, value) in raw {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let referenced = referencedToken(trimmed), raw[referenced] != nil {
                edges[key] = referenced
            }
        }
        var state: [String: Int] = [:]
        var stack: [String] = []
        var cycles: Set<String> = []
        func visit(_ key: String) {
            state[key] = 1
            stack.append(key)
            if let next = edges[key] {
                if state[next] == 1 {
                    if let start = stack.firstIndex(of: next) {
                        cycles.formUnion(stack[start...])
                    }
                } else if state[next] == nil {
                    visit(next)
                }
            }
            stack.removeLast()
            state[key] = 2
        }
        for key in edges.keys where state[key] == nil {
            visit(key)
        }
        return cycles
    }
}

/// Immutable palette snapshot consumed by `MarinerPalette` at render time.
/// Explicit valid tokens win; missing, malformed or cyclic tokens fall back to
/// the embedded mariner-dark or mariner-light baseline for the active scheme.
public struct ThemeSnapshot: Sendable, Equatable {
    public let id: String
    public let name: String
    public let colorScheme: String
    public let layout: ThemeLayout
    public let capabilities: ThemeCapabilities
    public let tokens: [String: String]
    private let colors: [String: ThemeColor]

    /// Embedded mariner-dark baseline used for dark schemes (ADR-005).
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

    /// Embedded mariner-light baseline for light schemes, mirrored from the
    /// server's `themes/mariner-light.json` so incomplete light themes keep
    /// readable ink and surfaces instead of inheriting dark text.
    public static let lightTokens: [String: String] = [
        "accent-sea-glass": "#115e59",
        "background": "#f8fafc",
        "color-scheme": "light",
        "error": "#b91c1c",
        "maritime-inner": "#e2e8f0",
        "maritime-outer": "#f8fafc",
        "on-media": "#f8fafc",
        "on-primary": "#ffffff",
        "on-surface": "#0f172a",
        "on-surface-variant": "#475569",
        "outline": "#64748b",
        "outline-variant": "#cbd5e1",
        "overlay-scrim": "rgba(15, 23, 42, 0.65)",
        "primary-container": "#ccfbf1",
        "surface-container": "#f1f5f9",
        "surface-container-high": "#e2e8f0",
        "surface-container-highest": "#cbd5e1",
        "surface-container-low": "#f8fafc",
        "surface-container-lowest": "#ffffff",
        "surface-variant": "#e2e8f0",
        "text-foam": "#0f172a",
        "text-muted": "#475569",
        "warning": "#b45309",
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
        self.layout = layout
        self.capabilities = capabilities
        let scheme = Self.normalizedScheme(tokens["color-scheme"])
            ?? Self.normalizedScheme(colorScheme)
            ?? "dark"
        self.colorScheme = scheme
        let baseline = scheme == "light" ? Self.lightTokens : Self.defaultTokens
        let resolved = ThemeTokenResolver.resolve(
            scheme: scheme,
            raw: tokens,
            baseline: baseline
        )
        self.tokens = resolved
        var parsed: [String: ThemeColor] = [:]
        for (key, value) in resolved {
            if let color = ThemeColor.parse(value, tokens: resolved) {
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

    private static func normalizedScheme(_ raw: String?) -> String? {
        guard let raw, raw == "light" || raw == "dark" else { return nil }
        return raw
    }

    public func color(named token: String) -> Color? {
        colors[token]?.color
    }
}

/// Legacy fallback for callers outside a theme context.
public enum ThemeRuntime {
    private static let storage = RuntimeSnapshot(ThemeSnapshot.marinerDark)

    public static var current: ThemeSnapshot {
        storage.value
    }

    public static func apply(_ snapshot: ThemeSnapshot) {
        storage.value = snapshot
    }

    public static func reset() {
        storage.value = .marinerDark
    }
}
