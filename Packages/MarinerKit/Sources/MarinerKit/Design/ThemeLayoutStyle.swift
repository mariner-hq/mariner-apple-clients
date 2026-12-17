import SwiftUI

/// Semantic navigation placement resolved from `layout.nav`.
public enum MarinerNavRole: String, Sendable, Hashable, CaseIterable {
    case rail
    case top
    case tiles
    case bottom

    public static let fallback: MarinerNavRole = .top
}

/// Semantic destination set resolved from `layout.navSet`.
public enum MarinerNavSet: String, Sendable, Hashable, CaseIterable {
    case full
    case simple
    case kid

    public static let fallback: MarinerNavSet = .full
}

/// Semantic touch target tier resolved from `layout.targets`.
public enum MarinerTargetSize: String, Sendable, Hashable, CaseIterable {
    case standard
    case large

    public static let fallback: MarinerTargetSize = .standard

    /// Minimum interactive height in points. The standard tier keeps the
    /// 44pt accessibility floor; large themes raise it for one-handed use.
    public var minimumTargetHeight: CGFloat {
        switch self {
        case .standard: 44
        case .large: 52
        }
    }
}

/// Semantic spacing rhythm resolved from `layout.density`. Comfortable
/// matches the existing mariner-dark spacing scale exactly.
public enum MarinerDensity: String, Sendable, Hashable, CaseIterable {
    case compact
    case comfortable
    case spacious

    public static let fallback: MarinerDensity = .comfortable

    /// Horizontal screen gutter for scrolling surfaces.
    public var screenMargin: CGFloat {
        switch self {
        case .compact: 16
        case .comfortable: 20
        case .spacious: 24
        }
    }

    /// Gap between major home sections and stacked cards.
    public var sectionSpacing: CGFloat {
        switch self {
        case .compact: 20
        case .comfortable: 28
        case .spacious: 34
        }
    }

    /// Gap between detail sections.
    public var detailSpacing: CGFloat {
        switch self {
        case .compact: 18
        case .comfortable: 24
        case .spacious: 30
        }
    }

    /// Gap between items in a row or list.
    public var rowSpacing: CGFloat {
        switch self {
        case .compact: 8
        case .comfortable: 12
        case .spacious: 16
        }
    }

    /// Gap between grid cells.
    public var gridSpacing: CGFloat {
        switch self {
        case .compact: 10
        case .comfortable: 18
        case .spacious: 24
        }
    }

    /// Padding inside recessed cards and rows.
    public var cardPadding: CGFloat {
        switch self {
        case .compact: 10
        case .comfortable: 14
        case .spacious: 18
        }
    }

    /// Tight spacing between a card's artwork and labels.
    public var textSpacing: CGFloat {
        switch self {
        case .compact: 4
        case .comfortable: 6
        case .spacious: 8
        }
    }
}

/// Content column width resolved from `layout.content`.
public enum MarinerContentWidth: String, Sendable, Hashable, CaseIterable {
    case wide
    case boxed

    public static let fallback: MarinerContentWidth = .wide

    /// `wide` uses the available viewport; `boxed` centers a readable column.
    public var maxWidth: CGFloat? {
        switch self {
        case .wide: nil
        case .boxed: 760
        }
    }

    public var isBoxed: Bool { self == .boxed }
}

/// Home hero composition resolved from `layout.hero`.
public enum MarinerHeroMode: String, Sendable, Hashable, CaseIterable {
    case cinema
    case simple
    case none

    public static let fallback: MarinerHeroMode = .cinema

    public var showsSpotlight: Bool { self != .none }

    public var usesBackdropArtwork: Bool { self == .cinema }

    /// Fixed spotlight height for the cinematic composition; simple and none
    /// let the card or rows size themselves.
    public var spotlightHeight: CGFloat? {
        switch self {
        case .cinema: 340
        case .simple, .none: nil
        }
    }
}

/// Card shape role resolved from `layout.cards`.
public enum MarinerCardStyle: String, Sendable, Hashable, CaseIterable {
    case poster
    case landscape

    public static let fallback: MarinerCardStyle = .poster

    public var usesLandscapeAspect: Bool { self == .landscape }

    /// Width of a card in a horizontal rail.
    public var railCardWidth: CGFloat {
        switch self {
        case .poster: 132
        case .landscape: 236
        }
    }

    /// Minimum adaptive column width for poster grids.
    public var gridMinimumWidth: CGFloat {
        switch self {
        case .poster: 132
        case .landscape: 220
        }
    }

    /// Overrides a card's natural aspect with 16:9 when landscape is selected.
    public func aspectRatio(for defaultAspect: CGFloat) -> CGFloat {
        switch self {
        case .poster: defaultAspect
        case .landscape: 16.0 / 9.0
        }
    }
}

/// Motion policy resolved from `layout.motion`; the system Reduce Motion
/// setting always wins when combined through `animation(_:reduceMotion:)`.
public enum MarinerMotionMode: String, Sendable, Hashable, CaseIterable {
    case full
    case reduced

    public static let fallback: MarinerMotionMode = .full

    public var allowsMotion: Bool { self == .full }

    public func animation(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        allowsMotion && !reduceMotion ? animation : nil
    }
}

/// Chrome treatment resolved from `layout.chrome`.
public enum MarinerChromeMode: String, Sendable, Hashable, CaseIterable {
    case glass
    case flat

    public static let fallback: MarinerChromeMode = .glass

    /// Glass themes keep artwork-backed detail and player chrome; flat themes
    /// suppress the backdrop and use solid surfaces.
    public var showsBackdropArtwork: Bool { self == .glass }

    public var usesSolidChrome: Bool { self == .flat }
}

/// Focus and outline treatment resolved from `layout.focus`.
public enum MarinerFocusMode: String, Sendable, Hashable, CaseIterable {
    case subtle
    case bold

    public static let fallback: MarinerFocusMode = .subtle

    /// Outline width for interactive controls.
    public var borderWidth: CGFloat {
        switch self {
        case .subtle: 1
        case .bold: 2
        }
    }

    /// Visible focus ring width for focused fields.
    public var ringWidth: CGFloat {
        switch self {
        case .subtle: 2
        case .bold: 3
        }
    }

    public var ringOpacity: Double {
        switch self {
        case .subtle: 0.55
        case .bold: 0.9
        }
    }
}

/// Type scale resolved from `layout.typeScale`.
public enum MarinerTypeScaleMode: String, Sendable, Hashable, CaseIterable {
    case standard
    case large

    public static let fallback: MarinerTypeScaleMode = .standard

    public var scaleFactor: Double {
        switch self {
        case .standard: 1
        case .large: 1.15
        }
    }

    /// Advances the viewer's Dynamic Type setting one step for large themes.
    /// It never reduces the system size and leaves accessibility sizes at
    /// their already-enlarged maximum.
    public func scaledDynamicTypeSize(_ size: DynamicTypeSize) -> DynamicTypeSize {
        guard self == .large else { return size }
        switch size {
        case .xSmall: return .small
        case .small: return .medium
        case .medium: return .large
        case .large: return .xLarge
        case .xLarge: return .xxLarge
        case .xxLarge: return .xxxLarge
        case .xxxLarge: return .accessibility1
        case .accessibility1: return .accessibility2
        case .accessibility2: return .accessibility3
        case .accessibility3: return .accessibility4
        case .accessibility4: return .accessibility5
        case .accessibility5: return .accessibility5
        @unknown default: return size
        }
    }
}

/// Server layout roles resolved to semantic SwiftUI layout values. Unknown
/// or missing values fall back to the embedded mariner-dark defaults.
public struct MarinerThemeLayout: Sendable, Equatable {
    public let nav: MarinerNavRole
    public let navSet: MarinerNavSet
    public let targets: MarinerTargetSize
    public let density: MarinerDensity
    public let content: MarinerContentWidth
    public let hero: MarinerHeroMode
    public let cards: MarinerCardStyle
    public let motion: MarinerMotionMode
    public let chrome: MarinerChromeMode
    public let focus: MarinerFocusMode
    public let typeScale: MarinerTypeScaleMode

    public init(
        nav: MarinerNavRole = .top,
        navSet: MarinerNavSet = .full,
        targets: MarinerTargetSize = .standard,
        density: MarinerDensity = .comfortable,
        content: MarinerContentWidth = .wide,
        hero: MarinerHeroMode = .cinema,
        cards: MarinerCardStyle = .poster,
        motion: MarinerMotionMode = .full,
        chrome: MarinerChromeMode = .glass,
        focus: MarinerFocusMode = .subtle,
        typeScale: MarinerTypeScaleMode = .standard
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

    /// Resolves the server's string-backed layout contract without ever
    /// failing a render on an unknown future role value.
    public init(themeLayout: ThemeLayout) {
        self.init(
            nav: MarinerNavRole(rawValue: themeLayout.nav) ?? .fallback,
            navSet: MarinerNavSet(rawValue: themeLayout.navSet) ?? .fallback,
            targets: MarinerTargetSize(rawValue: themeLayout.targets) ?? .fallback,
            density: MarinerDensity(rawValue: themeLayout.density) ?? .fallback,
            content: MarinerContentWidth(rawValue: themeLayout.content) ?? .fallback,
            hero: MarinerHeroMode(rawValue: themeLayout.hero) ?? .fallback,
            cards: MarinerCardStyle(rawValue: themeLayout.cards) ?? .fallback,
            motion: MarinerMotionMode(rawValue: themeLayout.motion) ?? .fallback,
            chrome: MarinerChromeMode(rawValue: themeLayout.chrome) ?? .fallback,
            focus: MarinerFocusMode(rawValue: themeLayout.focus) ?? .fallback,
            typeScale: MarinerTypeScaleMode(rawValue: themeLayout.typeScale) ?? .fallback
        )
    }

    public static let marinerDark = MarinerThemeLayout()
}
