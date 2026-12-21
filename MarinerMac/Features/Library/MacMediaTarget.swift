import MarinerKit

/// Destinations opened from the macOS shell's content surfaces: Home,
/// Libraries, search and the browse grids. Values carry only server IDs, so
/// navigation state survives theme, locale and layout changes.
enum MacMediaTarget: Hashable, Sendable {
    case item(String)
    case show(String)
    case season(String)
    case library(String)
}

extension MacMediaTarget {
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
