import MarinerKit
import SwiftUI

/// Library-scoped wrapper around the shared browse grid.
struct LibraryBrowseView: View {
    let libraryId: String
    let name: String
    let type: String
    let client: MarinerClient

    var body: some View {
        BrowseGridView(
            scope: .library(id: libraryId),
            title: name,
            initialSort: Self.defaultSort(for: type),
            client: client
        )
    }

    private static func defaultSort(for type: String) -> BrowseSort {
        switch type {
        case "movie", "tv", "music": .addedDesc
        default: .titleAsc
        }
    }
}
