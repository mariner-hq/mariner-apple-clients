import MarinerKit

/// Top-level sidebar destinations in the signed-in macOS shell.
enum MacLibraryDestination: String, CaseIterable, Hashable, Sendable, Identifiable {
    case home
    case libraries
    case movies
    case tv
    case favorites
    case collections
    case downloads
    case genres
    case people
    case activity
    case parties
    case account

    var id: String { rawValue }
}

/// Pure sidebar policy: which destinations each navigation set exposes and
/// how each one is named. Full navigation mirrors the complete library
/// surfaces including Downloads, discovery and Watch parties; simple and kid
/// profiles keep Home, Libraries, Favorites and the always-present Account
/// footer, exposing Downloads only with validated local copies.
enum MacLibraryNavigationPolicy {
    static func primaryDestinations(
        for navSet: MarinerNavSet,
        hasLocalDownloads: Bool = false
    ) -> [MacLibraryDestination] {
        switch navSet {
        case .full:
            [
                .home, .libraries, .movies, .tv, .favorites, .collections, .downloads,
                .genres, .people, .activity, .parties,
            ]
        case .simple, .kid:
            hasLocalDownloads
                ? [.home, .libraries, .favorites, .downloads]
                : [.home, .libraries, .favorites]
        }
    }

    static func allowedDestinations(
        for navSet: MarinerNavSet,
        hasLocalDownloads: Bool = false
    ) -> [MacLibraryDestination] {
        primaryDestinations(for: navSet, hasLocalDownloads: hasLocalDownloads) + [.account]
    }

    /// Selecting any section other than Parties leaves an open party lobby,
    /// matching the sidebar so menu navigation cannot strand a stale room.
    static func closesPartyLobby(selecting destination: MacLibraryDestination) -> Bool {
        destination != .parties
    }

    /// Live party presentation is available only when full navigation is
    /// active; simplified and kid profiles must never keep a live overlay
    /// or block solo playback after a navigation-set change.
    static func allowsLiveParty(for navSet: MarinerNavSet) -> Bool {
        navSet == .full
    }

    static func title(_ destination: MacLibraryDestination, in strings: AppStrings) -> String {
        switch destination {
        case .home: strings.tabs.home
        case .libraries: strings.libraries.title
        case .movies: strings.libraryTypes.movie
        case .tv: strings.libraryTypes.tv
        case .favorites: strings.favorites.title
        case .downloads: strings.downloads.title
        case .collections: strings.collections.title
        case .genres: strings.more.genres
        case .people: strings.more.people
        case .activity: strings.more.activity
        case .parties: strings.party.title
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
        case .downloads: "arrow.down.circle"
        case .collections: "rectangle.stack.fill"
        case .genres: "tag"
        case .people: "person.2"
        case .activity: "bell"
        case .parties: "party.popper"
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

    /// Selects a destination at its root, discarding any pushed history for
    /// that section. Used by explicit entry points such as opening a party
    /// room or viewing Downloads where a stale detail route must not cover it.
    mutating func selectRoot(_ destination: MacLibraryDestination) {
        selection = destination
        paths[destination] = nil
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

    /// Keeps the selection inside the allowed destinations and, outside full
    /// navigation, strips discovery-only genre and person targets from every
    /// stored path while preserving ordinary media history.
    mutating func normalize(
        for allowed: [MacLibraryDestination],
        navSet: MarinerNavSet = .full
    ) {
        if !allowed.contains(selection) {
            selection = .home
        }
        let allowsDiscovery = MacDiscoveryPolicy.isDiscoveryAvailable(for: navSet)
            && (allowed.contains(.genres) || allowed.contains(.people))
        guard !allowsDiscovery else { return }
        for destination in Array(paths.keys) {
            let filtered = (paths[destination] ?? []).filter {
                MacDiscoveryPolicy.allows($0, for: navSet)
            }
            paths[destination] = filtered.isEmpty ? nil : filtered
        }
    }
}

/// Separate monotonic refresh counters for root surfaces and pushed detail
/// routes. Pushing or popping a detail route must not change the value a
/// mounted root observes, while Refresh only advances the active surface.
struct MacLibraryRefreshRevisions: Equatable, Sendable {
    private(set) var root: UInt64 = 0
    private(set) var detail: UInt64 = 0

    mutating func refresh(pathIsEmpty: Bool) {
        if pathIsEmpty {
            root &+= 1
        } else {
            detail &+= 1
        }
    }
}
