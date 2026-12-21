import MarinerKit

/// Destinations opened from the macOS shell's content surfaces: Home,
/// Libraries, search, browse grids and the discovery directories. Values
/// carry server IDs plus display-name fallbacks for genre and person routes,
/// so the shell keeps one homogeneous path type across every surface.
enum MacMediaTarget: Hashable, Sendable {
    case item(String)
    case show(String)
    case season(String)
    case library(String)
    case genre(id: String, name: String)
    case person(id: String, name: String)
}

extension MacMediaTarget {
    init(item: MediaItem) {
        self = .item(item.id)
    }

    init(genre: Genre, name: String) {
        self = .genre(id: genre.id, name: name)
    }

    init(person: Person) {
        self = .person(id: person.id, name: person.name)
    }

    init(show: Show) {
        self = .show(show.id)
    }

    init(season: Season) {
        self = .season(season.id)
    }

    init(library: MediaLibrary) {
        self = .library(library.id)
    }

    init(entry: LibraryEntry) {
        switch entry {
        case let .movie(item), let .music(item):
            self = .item(item.id)
        case let .tv(show, _):
            self = .show(show.id)
        }
    }
}
