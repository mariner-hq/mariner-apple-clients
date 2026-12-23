import MarinerKit

/// Navigation destinations inside the signed-in shell. Value-based so every
/// push works with SwiftUI's `NavigationLink(value:)` and the same destination
/// map serves Home and Libraries.
enum AppRoute: Hashable, Sendable {
    case item(String)
    case show(String)
    case season(String)
    case library(id: String, name: String, type: String)
    case librarySection(LibrarySection)
    case player(String)
    case onlinePlayer(String)
    case offlinePlayer(itemId: String, downloadID: String)
    case search
    case genres
    case genre(id: String, name: String)
    case people
    case person(id: String, name: String)
    case favorites
    case collections
    case collection(id: String, name: String)
    case activity
    case smartPlaylists
    case smartPlaylist(id: String, name: String)
    case downloads
    case parties
    case party(id: String)
    case partyPlayer(id: String)
    case about
    case roadmap
    case donate
}

extension AppRoute {
    init(item: MediaItem) {
        self = .item(item.id)
    }

    init(show: Show) {
        self = .show(show.id)
    }

    init(season: Season) {
        self = .season(season.id)
    }

    init(library: MediaLibrary) {
        self = .library(id: library.id, name: library.name, type: library.type)
    }

    init(entry: LibraryEntry) {
        switch entry {
        case let .movie(item), let .music(item):
            self = .item(item.id)
        case let .tv(show, _):
            self = .show(show.id)
        }
    }

    init(related title: RelatedTitle) {
        switch title.kind {
        case .movie:
            self = .item(title.id)
        case .show:
            self = .show(title.id)
        }
    }
}
