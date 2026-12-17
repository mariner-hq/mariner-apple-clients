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
        case let .player(id):
            PlayerView(itemId: id, client: client)
        }
    }
}

extension View {
    /// Registers every in-app destination on this navigation stack.
    func marinerDestinations(client: MarinerClient) -> some View {
        navigationDestination(for: AppRoute.self) { route in
            AppRouteView(route: route, client: client)
        }
    }
}
