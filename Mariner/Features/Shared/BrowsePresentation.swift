import MarinerKit

extension BrowseSort {
    func displayLabel(in strings: AppStrings) -> String {
        switch self {
        case .titleAsc: strings.browse.titleAsc
        case .titleDesc: strings.browse.titleDesc
        case .addedDesc: strings.browse.recentlyAdded
        case .addedAsc: strings.browse.oldestAdded
        case .ratingDesc: strings.browse.highestRated
        case .yearDesc: strings.browse.newestYear
        case .marinerScoreDesc: strings.browse.marinerScore
        case .releaseDateDesc: strings.browse.newestRelease
        }
    }
}

/// Screen-level presentation for list surfaces that switch between loading,
/// empty, failure and populated content. Populated content always wins so a
/// refresh or pagination failure never replaces what is already on screen.
enum ListStatePresentation: Equatable {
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
