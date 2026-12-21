import MarinerKit

/// Top-level sidebar destinations in the signed-in macOS shell.
enum MacLibraryDestination: String, CaseIterable, Hashable, Sendable, Identifiable {
    case home
    case libraries
    case movies
    case tv
    case favorites
    case collections
    case account

    var id: String { rawValue }
}

/// Pure sidebar policy: which destinations each navigation set exposes and
/// how each one is named. Full navigation mirrors the complete library
/// surfaces; simple and kid profiles keep Home, Libraries, Favorites and the
/// always-present Account footer.
enum MacLibraryNavigationPolicy {
    static func primaryDestinations(for navSet: MarinerNavSet) -> [MacLibraryDestination] {
        switch navSet {
        case .full:
            [.home, .libraries, .movies, .tv, .favorites, .collections]
        case .simple, .kid:
            [.home, .libraries, .favorites]
        }
    }

    static func allowedDestinations(for navSet: MarinerNavSet) -> [MacLibraryDestination] {
        primaryDestinations(for: navSet) + [.account]
    }

    static func title(_ destination: MacLibraryDestination, in strings: AppStrings) -> String {
        switch destination {
        case .home: strings.tabs.home
        case .libraries: strings.libraries.title
        case .movies: strings.libraryTypes.movie
        case .tv: strings.libraryTypes.tv
        case .favorites: strings.favorites.title
        case .collections: strings.collections.title
        case .account: strings.tabs.account
        }
    }

    static func symbol(_ destination: MacLibraryDestination) -> String {
        switch destination {
        case .home: "house"
        case .libraries: "rectangle.stack"
        case .movies: "film"
        case .tv: "tv"
        case .favorites: "heart"
        case .collections: "rectangle.stack.fill"
        case .account: "person.crop.circle"
        }
    }
}

/// Value navigation state for the detail column. Each sidebar destination
/// keeps its own pushed path so switching sections and appearance changes
/// never drop the viewer's place.
struct MacLibraryNavigationState: Equatable, Sendable {
    private(set) var selection: MacLibraryDestination = .home
    private var paths: [MacLibraryDestination: [MacMediaTarget]] = [:]

    var path: [MacMediaTarget] {
        paths[selection] ?? []
    }

    var topTarget: MacMediaTarget? {
        path.last
    }

    func path(for destination: MacLibraryDestination) -> [MacMediaTarget] {
        paths[destination] ?? []
    }

    mutating func select(_ destination: MacLibraryDestination) {
        selection = destination
    }

    mutating func setPath(_ newPath: [MacMediaTarget]) {
        if newPath.isEmpty {
            paths[selection] = nil
        } else {
            paths[selection] = newPath
        }
    }

    mutating func open(_ target: MacMediaTarget) {
        paths[selection, default: []].append(target)
    }

    /// Replaces the visible target in place, used by the library switcher so
    /// moving between libraries does not grow the back stack.
    mutating func replaceTop(with target: MacMediaTarget) {
        var current = path
        if current.isEmpty {
            current = [target]
        } else {
            current[current.count - 1] = target
        }
        setPath(current)
    }

    mutating func normalize(for allowed: [MacLibraryDestination]) {
        guard allowed.contains(selection) else {
            selection = .home
            return
        }
    }
}
