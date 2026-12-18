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
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = seen
        while value.hasPrefix("var(--theme-"), value.hasSuffix(")") {
            let token = String(value.dropFirst("var(--theme-".count).dropLast())
            guard !seen.contains(token), let referenced = tokens[token] else { return nil }
            seen.insert(token)
            value = referenced.trimmingCharacters(in: .whitespacesAndNewlines)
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
            guard value.hasSuffix(")") else { return nil }
            let isRGBA = value.hasPrefix("rgba(")
            let openIndex = value.index(value.startIndex, offsetBy: isRGBA ? 4 : 3)
            guard value[openIndex] == "(" else { return nil }
            let innerStart = value.index(after: openIndex)
            let innerEnd = value.index(before: value.endIndex)
            guard innerStart < innerEnd else { return nil }
            let inner = value[innerStart..<innerEnd]
            let parts = inner
                .split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.allSatisfy({ !$0.isEmpty }),
                  parts.count == 3 || parts.count == 4,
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

/// Resolves the concrete palette tokens for a snapshot with one iterative,
/// memoized alias walk. Explicit, parseable tokens win; missing, malformed or
/// cyclic tokens fall back to the embedded baseline for the declared colour
/// scheme. Cycle members each fall back to their own baseline entry; keys that
/// alias a cycle resolve through that member's fallback. Baseline values are
/// the server's `mariner-dark` and `mariner-light` palette entries.
private enum ThemeTokenResolver {
    private enum Source {
        case literal(String)
        case alias(String)
        case invalid
    }

    private enum Resolution {
        case color(String)
        case unavailable
    }

    static func resolve(
        scheme: String,
        raw: [String: String],
        baseline: [String: String]
    ) -> [String: String] {
        var resolved = baseline
        resolved["color-scheme"] = scheme

        var base: [String: String] = [:]
        for (key, value) in baseline where key != "color-scheme" {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if ThemeColor.parse(trimmed, tokens: [:]) != nil {
                base[key] = trimmed
            }
        }

        var sources: [String: Source] = [:]
        for (key, value) in raw where key != "color-scheme" {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let referenced = referencedToken(trimmed) {
                sources[key] = .alias(referenced)
            } else if ThemeColor.parse(trimmed, tokens: [:]) != nil {
                sources[key] = .literal(trimmed)
            } else {
                sources[key] = .invalid
            }
        }

        func fallback(for key: String) -> Resolution {
            if let value = base[key] { return .color(value) }
            return .unavailable
        }

        var cache: [String: Resolution] = [:]
        for start in sources.keys.sorted() where cache[start] == nil {
            var path: [String] = []
            var positions: [String: Int] = [:]
            var current = start
            var terminal: Resolution = .unavailable

            walk: while true {
                if let cached = cache[current] {
                    terminal = cached
                    break walk
                }
                if let cycleStart = positions[current] {
                    // Every member of a cycle falls back to its own baseline.
                    for member in path[cycleStart...] {
                        cache[member] = fallback(for: member)
                    }
                    path.removeSubrange(cycleStart...)
                    terminal = cache[current] ?? .unavailable
                    break walk
                }
                positions[current] = path.count
                path.append(current)
                guard let source = sources[current] else {
                    terminal = fallback(for: current)
                    path.removeLast()
                    break walk
                }
                switch source {
                case .literal(let value):
                    let result = Resolution.color(value)
                    cache[current] = result
                    path.removeLast()
                    terminal = result
                    break walk
                case .invalid:
                    let result = fallback(for: current)
                    cache[current] = result
                    path.removeLast()
                    terminal = result
                    break walk
                case .alias(let referenced):
                    if sources[referenced] != nil {
                        current = referenced
                    } else if let value = base[referenced] {
                        let result = Resolution.color(value)
                        cache[current] = result
                        path.removeLast()
                        terminal = result
                        break walk
                    } else {
                        let result = fallback(for: current)
                        cache[current] = result
                        path.removeLast()
                        terminal = result
                        break walk
                    }
                }
            }

            for key in path.reversed() {
                let result: Resolution
                switch terminal {
                case .color(let value):
                    result = .color(value)
                case .unavailable:
                    result = fallback(for: key)
                }
                cache[key] = result
                terminal = result
            }
        }

        for (key, result) in cache {
            if case .color(let value) = result {
                resolved[key] = value
            }
        }
        return resolved
    }

    private static func referencedToken(_ value: String) -> String? {
        guard value.hasPrefix("var(--theme-"), value.hasSuffix(")") else { return nil }
        return String(value.dropFirst("var(--theme-".count).dropLast())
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
