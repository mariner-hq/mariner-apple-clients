import MarinerKit

/// How a browse listing names its matched rows.
enum MacBrowseCountStyle: Sendable, Hashable {
    case items
    case shows
}

/// A listing surface backed by one shared `BrowseStore`. Movie and TV
/// sections span every accessible library through the verified `all` scope
/// plus the pinned `kind in [section]` filter; library pages use the library
/// scope and the same default sort rules as the iOS client.
enum MacBrowseSurface: Sendable, Hashable {
    case section(LibrarySection)
    case library(MediaLibrary)

    var scope: BrowseScope {
        switch self {
        case .section: .all
        case let .library(library): .library(id: library.id)
        }
    }

    var section: LibrarySection? {
        switch self {
        case let .section(section): section
        case .library: nil
        }
    }

    var baseFilter: BrowseFilterNode? {
        section?.filterNode
    }

    var initialSort: BrowseSort {
        switch self {
        case .section: .addedDesc
        case let .library(library): Self.defaultSort(for: library.type)
        }
    }

    var countStyle: MacBrowseCountStyle {
        switch self {
        case let .section(section):
            section == .tv ? .shows : .items
        case let .library(library):
            library.type == "tv" ? .shows : .items
        }
    }

    static func defaultSort(for libraryType: String) -> BrowseSort {
        switch libraryType {
        case "movie", "tv", "music": .addedDesc
        default: .titleAsc
        }
    }

    func title(in strings: AppStrings) -> String {
        switch self {
        case let .section(section):
            switch section {
            case .movie: strings.libraryTypes.movie
            case .tv: strings.libraryTypes.tv
            }
        case let .library(library):
            library.name
        }
    }

    @MainActor
    func makeStore() -> BrowseStore {
        BrowseStore(scope: scope, sort: initialSort, baseFilter: baseFilter)
    }
}
