import MarinerKit

extension BrowseSort {
    var displayLabel: String {
        switch self {
        case .titleAsc: "Title A-Z"
        case .titleDesc: "Title Z-A"
        case .addedDesc: "Recently added"
        case .addedAsc: "Oldest added"
        case .ratingDesc: "Highest rated"
        case .yearDesc: "Newest year"
        case .marinerScoreDesc: "Mariner score"
        case .releaseDateDesc: "Newest release"
        }
    }
}
