import MarinerKit
import SwiftUI

/// Builds the screen for an `AppRoute`. Registered once per NavigationStack
/// through `.marinerDestinations(client:)`.
struct AppRouteView: View {
    let route: AppRoute
    let client: MarinerClient

    var body: some View {
        switch route {
        case let .item(id):
            ItemDetailView(itemId: id, client: client)
        case let .show(id):
            ShowDetailView(showId: id, client: client)
        case let .season(id):
            SeasonDetailView(seasonId: id, client: client)
        case let .library(id, name, type):
            LibraryBrowseView(libraryId: id, name: name, type: type, client: client)
        case let .librarySection(section):
            LibraryBrowseView(section: section, client: client)
        case let .player(id):
            PlayerRouteLauncher(itemId: id, client: client)
        case let .onlinePlayer(id):
            PlayerRouteLauncher(itemId: id, client: client, preferLocalCopy: false)
        case let .offlinePlayer(itemId, downloadID):
            PlayerRouteLauncher(itemId: itemId, client: client, downloadID: downloadID)
        case .search:
            SearchView(client: client)
        case .genres:
            GenresView(client: client)
        case let .genre(id, name):
            BrowseGridView(
                scope: .genre(id: id),
                title: name,
                initialSort: .titleAsc,
                client: client
            )
        case .people:
            PeopleView(client: client)
        case let .person(id, name):
            PersonDetailView(personId: id, name: name, client: client)
        case .favorites:
            FavoritesView(client: client)
        case .collections:
            CollectionsView(client: client)
        case let .collection(id, name):
            CollectionDetailView(collectionId: id, name: name, client: client)
        case .activity:
            ActivityView(client: client)
        case .smartPlaylists:
            SmartPlaylistsView(client: client)
        case let .smartPlaylist(id, name):
            SmartPlaylistDetailView(playlistId: id, name: name, client: client)
        case .downloads:
            DownloadsView(client: client)
        case .parties:
            PartiesView(client: client)
        case let .party(id):
            PartyLobbyView(partyId: id, client: client)
        case let .partyPlayer(id):
            PartyLivePlayerView(partyId: id, client: client)
        case .about:
            AboutView()
        case .roadmap:
            RoadmapView()
        case .donate:
            DonateView()
        }
    }
}

extension View {
    /// Registers every in-app destination on this navigation stack.
    func marinerDestinations(client: MarinerClient) -> some View {
        self
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteView(route: route, client: client)
            }
            .navigationDestination(for: ArtworkDestination.self) { destination in
                AppRouteView(route: destination.route, client: client)
                    .navigationTransition(.zoom(sourceID: destination.route, in: destination.source))
            }
    }
}

/// A title may appear in several rails. Give each visible link its own
/// source so interactive dismissal returns to the exact card that was tapped.
struct ArtworkDestination: Hashable {
    let route: AppRoute
    let source: Namespace.ID
}

struct ArtworkLink<Label: View>: View {
    let value: AppRoute
    var enclosingSource: Namespace.ID?
    @ViewBuilder let label: () -> Label
    @Namespace private var source
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        if reduceMotion || !layout.motion.allowsMotion {
            NavigationLink(value: value, label: label)
        } else if let enclosingSource {
            NavigationLink(value: ArtworkDestination(route: value, source: enclosingSource), label: label)
        } else {
            NavigationLink(value: ArtworkDestination(route: value, source: source)) {
                label().matchedTransitionSource(id: value, in: source)
            }
        }
    }
}
