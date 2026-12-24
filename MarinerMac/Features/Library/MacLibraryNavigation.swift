import MarinerKit
import SwiftUI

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

/// Test seam for the signed-in shell's viewer event stream. Production uses
/// the real authenticated source and bounded reconnect policy; hosted tests
/// inject a synthetic source and deterministic sleeper/jitter so no real
/// timers or network bytes are involved.
struct MacViewerEventConfiguration {
    let source: (any ViewerEventSource)?
    let policy: ViewerReconnectPolicy
    let sleep: ViewerEventStream.Sleeper
    let jitter: @MainActor () -> Double

    init(
        source: (any ViewerEventSource)? = nil,
        policy: ViewerReconnectPolicy = .standard,
        sleep: @escaping ViewerEventStream.Sleeper = { delay in
            try await Task.sleep(for: .seconds(delay))
        },
        jitter: @escaping @MainActor () -> Double = { Double.random(in: 0..<0.25) }
    ) {
        self.source = source
        self.policy = policy
        self.sleep = sleep
        self.jitter = jitter
    }
}

/// Builds the shell's single viewer event coordinator from the actual shared
/// shell stores. The closures capture only the store/client references they
/// need, never the SwiftUI shell, and re-check the active session and
/// navigation/profile gates before mutating state.
@MainActor
enum MacViewerEvents {
    static func makeCoordinator(
        client: MarinerClient,
        downloads: DownloadsStore,
        home: HomeStore,
        activity: ActivityStore,
        partyDiscovery: PartyDiscoveryStore,
        devices: DevicesStore,
        theme: ThemeStore,
        profileKind: String,
        sessionStore: SessionStore,
        configuration: MacViewerEventConfiguration = MacViewerEventConfiguration()
    ) -> ViewerEventCoordinator {
        ViewerEventCoordinator(
            client: client,
            downloads: downloads,
            home: home,
            activity: activity,
            partyDiscovery: partyDiscovery,
            devices: devices,
            itemEnrichment: sessionStore.itemEnrichment,
            source: configuration.source,
            policy: configuration.policy,
            sleep: configuration.sleep,
            jitter: configuration.jitter,
            isPartyEligible: { [weak theme] in
                guard let theme else { return false }
                let navSet = theme.navigationSet(profileKind: profileKind)
                return MacLibraryNavigationPolicy.allowsLiveParty(for: navSet)
            },
            refreshesPartyOnLifecycleResume: false,
            onUnauthorized: { [weak sessionStore] in
                guard let sessionStore, sessionStore.isCurrent(client) else { return }
                sessionStore.handleUnauthorized(for: client)
            }
        )
    }
}

/// Keeps the toolbar title stable while the Home feed loads.
struct MacLibraryHomeDestination: View {
    @MarinerStrings private var strings
    let home: HomeStore
    let session: SessionStore.Session
    let isVisible: Bool
    let fullNavigation: Bool
    let navigationSet: MarinerNavSet
    let onOpen: (MacMediaTarget) -> Void
    let onOpenDownloads: (() -> Void)?

    var body: some View {
        MacHomeView(
            store: home,
            session: session,
            isVisible: isVisible,
            fullNavigation: fullNavigation,
            onOpen: onOpen,
            navigationSet: navigationSet,
            onOpenDownloads: onOpenDownloads
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
        .navigationTitle(strings.tabs.home)
    }
}

/// Hosts the account surface and recreates it on explicit refresh so its
/// own stores reload and observe the shell-owned account devices store.
struct MacLibraryAccountDestination: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64

    var body: some View {
        MacAccountView(session: session)
            .id(refreshRevision)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MarinerPalette.background)
            .navigationTitle(strings.account.title)
    }
}

/// Resolves pushed library, item and show targets from the detail stack.
struct MacLibraryRouteView: View {
    let target: MacMediaTarget
    let home: HomeStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onReplaceTop: (MacMediaTarget) -> Void

    var body: some View {
        switch target {
        case let .item(id):
            MacItemDetailView(
                itemId: id,
                session: session,
                refreshRevision: refreshRevision
            )
        case let .show(id):
            MacShowDetailView(
                showId: id,
                session: session,
                refreshRevision: refreshRevision
            )
        case let .season(id):
            MacSeasonDetailView(
                seasonId: id,
                session: session,
                refreshRevision: refreshRevision
            )
        case let .library(id):
            MacLibraryBrowseScreen(
                libraryId: id,
                home: home,
                session: session,
                refreshRevision: refreshRevision,
                onOpen: onOpen,
                onSwitchLibrary: { newId in
                    onReplaceTop(.library(newId))
                }
            )
        case let .genre(id, name):
            MacGenreBrowseView(
                genreId: id,
                title: name,
                session: session,
                refreshRevision: refreshRevision,
                onOpen: onOpen
            )
        case let .person(id, name):
            MacPersonDetailView(
                personId: id,
                name: name,
                session: session,
                refreshRevision: refreshRevision,
                onOpen: onOpen
            )
        }
    }
}
