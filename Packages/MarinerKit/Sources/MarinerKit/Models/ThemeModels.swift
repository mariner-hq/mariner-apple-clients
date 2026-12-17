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

    /// Extracts the JSON manifest embedded in the server's boot script:
    /// `(function(){var t=<json>;var r=document.documentElement;...`.
    public static func parseBootScript(_ script: String) throws -> ResolvedTheme {
        guard let start = script.range(of: "var t="),
              let end = script.range(of: ";var r=", range: start.upperBound..<script.endIndex)
        else {
            throw MarinerError.decoding("theme boot script shape")
        }
        let json = String(script[start.upperBound..<end.lowerBound])
        do {
            return try JSONDecoder().decode(ResolvedTheme.self, from: Data(json.utf8))
        } catch {
            throw MarinerError.decoding(String(describing: error))
        }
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
}

public struct ThemeCapabilities: Decodable, Sendable, Equatable {
    public let showRatingText: Bool

    public init(showRatingText: Bool = true) {
        self.showRatingText = showRatingText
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
