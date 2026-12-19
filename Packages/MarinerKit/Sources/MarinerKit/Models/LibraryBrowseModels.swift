import Foundation

/// All-library content sections exposed by the Libraries top bar and page
/// heading. Each section spans every accessible library of that media type
/// through the verified browse `all` scope plus a `kind in [section]` filter.
public enum LibrarySection: String, Sendable, Hashable, CaseIterable, Identifiable {
    case movie
    case tv

    public var id: String { rawValue }

    /// Server library and item kind token for this section.
    public var kind: String { rawValue }

    /// Pinned browse filter that keeps an all-library listing within the section.
    public var filterNode: BrowseFilterNode {
        .clause(field: "kind", op: "in", value: .textList([kind]))
    }
}

public extension HomeResponse {
    /// Libraries shown on Libraries surfaces. Music stays excluded like the
    /// Home video feed because the Apple client does not ship a music surface.
    var videoLibraries: [MediaLibrary] {
        libraries.filter { $0.type != "music" }
    }

    /// Libraries available in a section or on the whole Libraries tab. The
    /// whole tab keeps non-music libraries (including `other`); a section
    /// lists only libraries whose type matches it.
    func libraries(in section: LibrarySection?) -> [MediaLibrary] {
        guard let section else { return videoLibraries }
        return libraries.filter { $0.type == section.rawValue }
    }

    /// Resolves the active library page: the requested accessible library,
    /// otherwise the first library available for that surface.
    func resolvedLibrary(id: String?, in section: LibrarySection? = nil) -> MediaLibrary? {
        let available = libraries(in: section)
        if let id, let match = available.first(where: { $0.id == id }) {
            return match
        }
        return available.first
    }
}
