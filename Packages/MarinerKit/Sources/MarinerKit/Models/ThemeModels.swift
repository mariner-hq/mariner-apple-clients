import Foundation

/// Resolved theme package from `/api/v1/theme/boot.js`. Keys inside `tokens`
/// stay the server contract's kebab-case palette names.
public struct ResolvedTheme: Decodable, Sendable, Equatable {
    public let schema: Int
    public let id: String
    public let name: String
    public let description: String?
    public let tokens: [String: String]
    public let layout: ThemeLayout
    public let capabilities: ThemeCapabilities

    private enum CodingKeys: String, CodingKey {
        case schema
        case id
        case name
        case description
        case tokens
        case layout
        case capabilities
    }

    public init(
        schema: Int = 1,
        id: String,
        name: String,
        description: String? = nil,
        tokens: [String: String],
        layout: ThemeLayout = ThemeLayout(),
        capabilities: ThemeCapabilities = ThemeCapabilities()
    ) {
        self.schema = schema
        self.id = id
        self.name = name
        self.description = description
        self.tokens = tokens
        self.layout = layout
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        tokens = try container.decodeIfPresent([String: String].self, forKey: .tokens) ?? [:]
        layout = try container.decodeIfPresent(ThemeLayout.self, forKey: .layout) ?? ThemeLayout()
        capabilities = try container.decodeIfPresent(ThemeCapabilities.self, forKey: .capabilities)
            ?? ThemeCapabilities()
    }

    /// Extracts the JSON manifest embedded in the server's boot script:
    /// `(function(){var t=<json>;var r=document.documentElement;...`.
    public static func parseBootScript(_ script: String) throws -> ResolvedTheme {
        try ThemeBootPayload.parse(script).theme
    }
}

/// Client-only boot metadata: the resolved package plus the server's theming
/// engine kill switch. `window.__MARINER_THEME_ENGINE__` is script metadata,
/// not part of the server's `ResolvedTheme` schema, so it stays separate from
/// the wire DTO.
public struct ThemeBootPayload: Sendable, Equatable {
    public let theme: ResolvedTheme
    public let engineEnabled: Bool

    public init(theme: ResolvedTheme, engineEnabled: Bool = true) {
        self.theme = theme
        self.engineEnabled = engineEnabled
    }

    /// Parses both the embedded theme JSON and the engine flag from the boot
    /// script. An absent flag means enabled, matching the web client.
    public static func parse(_ script: String) throws -> ThemeBootPayload {
        // The server serializes arbitrary JSON strings before its fixed script
        // suffix. A theme name can itself contain a delimiter or flag.
        guard let start = script.range(of: "var t="),
              let end = script.range(of: ";var r=", options: .backwards, range: start.upperBound..<script.endIndex)
        else {
            throw MarinerError.decoding("theme boot script shape")
        }
        let theme: ResolvedTheme
        do {
            let json = script[start.upperBound..<end.lowerBound]
            theme = try JSONDecoder().decode(ResolvedTheme.self, from: Data(json.utf8))
        } catch {
            throw MarinerError.decoding(String(describing: error))
        }
        let suffix = script[end.upperBound...]
        guard let marker = suffix.range(of: "window.__MARINER_THEME_ENGINE__=") else {
            return ThemeBootPayload(theme: theme)
        }
        let value = suffix[marker.upperBound...].prefix { $0.isLetter }
        return ThemeBootPayload(theme: theme, engineEnabled: value != "false")
    }
}

public struct ThemeLayout: Decodable, Sendable, Equatable {
    public let nav: String
    public let navSet: String
    public let targets: String
    public let density: String
    public let content: String
    public let hero: String
    public let cards: String
    public let motion: String
    public let chrome: String
    public let focus: String
    public let typeScale: String

    private enum CodingKeys: String, CodingKey {
        case nav
        case navSet
        case targets
        case density
        case content
        case hero
        case cards
        case motion
        case chrome
        case focus
        case typeScale
    }

    public init(
        nav: String = "top",
        navSet: String = "full",
        targets: String = "standard",
        density: String = "comfortable",
        content: String = "wide",
        hero: String = "cinema",
        cards: String = "poster",
        motion: String = "full",
        chrome: String = "glass",
        focus: String = "subtle",
        typeScale: String = "standard"
    ) {
        self.nav = nav
        self.navSet = navSet
        self.targets = targets
        self.density = density
        self.content = content
        self.hero = hero
        self.cards = cards
        self.motion = motion
        self.chrome = chrome
        self.focus = focus
        self.typeScale = typeScale
    }

    public init(from decoder: Decoder) throws {
        let defaults = ThemeLayout()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nav = try container.decodeIfPresent(String.self, forKey: .nav) ?? defaults.nav
        navSet = try container.decodeIfPresent(String.self, forKey: .navSet) ?? defaults.navSet
        targets = try container.decodeIfPresent(String.self, forKey: .targets) ?? defaults.targets
        density = try container.decodeIfPresent(String.self, forKey: .density) ?? defaults.density
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? defaults.content
        hero = try container.decodeIfPresent(String.self, forKey: .hero) ?? defaults.hero
        cards = try container.decodeIfPresent(String.self, forKey: .cards) ?? defaults.cards
        motion = try container.decodeIfPresent(String.self, forKey: .motion) ?? defaults.motion
        chrome = try container.decodeIfPresent(String.self, forKey: .chrome) ?? defaults.chrome
        focus = try container.decodeIfPresent(String.self, forKey: .focus) ?? defaults.focus
        typeScale = try container.decodeIfPresent(String.self, forKey: .typeScale) ?? defaults.typeScale
    }
}

public struct ThemeCapabilities: Decodable, Sendable, Equatable {
    public let showRatingText: Bool

    private enum CodingKeys: String, CodingKey {
        case showRatingText
    }

    public init(showRatingText: Bool = true) {
        self.showRatingText = showRatingText
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showRatingText = try container.decodeIfPresent(Bool.self, forKey: .showRatingText) ?? true
    }
}

/// One catalog entry from `GET /api/v1/themes`.
public struct ThemeSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let source: String
    public let active: Bool

    public init(id: String, name: String, description: String? = nil, source: String, active: Bool) {
        self.id = id
        self.name = name
        self.description = description
        self.source = source
        self.active = active
    }
}

/// The Account appearance picker's saved-choice selection. This is separate
/// from the inherited effective theme in `ThemeStore.current`: a profile with
/// no override (or a saved theme no longer in the catalog) selects Server
/// default even when another theme paints the UI.
public enum ThemeSelection: Equatable, Sendable {
    case serverDefault
    case profileOverride(id: String)
}

/// Request body for `PUT /api/v1/me/theme`; `themeId == nil` clears the
/// profile override and falls back to the persona/server default.
public struct UpdateThemeRequest: Encodable, Sendable, Hashable {
    public let themeId: String?

    public init(themeId: String?) {
        self.themeId = themeId
    }

    private enum CodingKeys: String, CodingKey {
        case themeId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let themeId {
            try container.encode(themeId, forKey: .themeId)
        } else {
            try container.encodeNil(forKey: .themeId)
        }
    }
}
