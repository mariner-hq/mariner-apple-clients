import Foundation
import MarinerKit

/// Screen-level loading, failure, empty and populated state for list
/// surfaces. Populated content always wins so refresh and pagination errors
/// never replace loaded rows on screen.
enum MacLibraryListPresentation: Equatable, Sendable {
    case loading
    case failed(String)
    case empty
    case populated

    init(hasItems: Bool, hasLoaded: Bool, isLoading: Bool, errorMessage: String?) {
        if hasItems {
            self = .populated
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else if !hasLoaded || isLoading {
            self = .loading
        } else {
            self = .empty
        }
    }

    var isStandaloneState: Bool {
        switch self {
        case .loading, .failed, .empty: true
        case .populated: false
        }
    }
}

/// Compact sort presets offered in browse and favorites toolbars. The
/// underlying store still accepts any verified `BrowseSort`; labels reuse
/// the existing localized catalogue strings.
enum MacLibrarySortPresets {
    static let options: [BrowseSort] = [
        .titleAsc,
        .titleDesc,
        .addedDesc,
        .addedAsc,
        .ratingDesc,
        .yearDesc,
        .marinerScoreDesc,
        .releaseDateDesc,
    ]

    static func title(for sort: BrowseSort, in strings: AppStrings) -> String {
        switch sort {
        case .titleAsc:
            return strings.browse.titleAsc
        case .titleDesc:
            return strings.browse.titleDesc
        case .addedDesc:
            return strings.browse.recentlyAdded
        case .addedAsc:
            return strings.browse.oldestAdded
        case .ratingDesc:
            return strings.browse.highestRated
        case .yearDesc:
            return strings.browse.newestYear
        case .marinerScoreDesc:
            return strings.browse.marinerScore
        case .releaseDateDesc:
            return strings.browse.newestRelease
        default:
            return String(
                format: strings.browse.filterGenericChipFormat,
                sort.field.label(in: strings),
                sort.direction.label(in: strings)
            )
        }
    }
}
