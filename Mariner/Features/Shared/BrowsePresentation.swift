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
