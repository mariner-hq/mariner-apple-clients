import Foundation

/// One merged card in the Collections overview: a manual collection with its
/// server count, or a smart playlist whose set is evaluated at read time.
public struct CollectionOverviewItem: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case collection
        case smartPlaylist

        public var isSmart: Bool { self == .smartPlaylist }
    }

    public let id: String
    public let rawId: String
    public let name: String
    public let itemCount: Int?
    public let kind: Kind

    public init(
        rawId: String,
        name: String,
        itemCount: Int?,
        kind: Kind
    ) {
        self.rawId = rawId
        self.name = name
        self.itemCount = itemCount
        self.kind = kind
        self.id = "\(kind == .smartPlaylist ? "smart" : "collection"):\(rawId)"
    }
}

public enum CollectionOverviewSortField: String, Sendable, Hashable, CaseIterable, Identifiable {
    case name
    case count

    public var id: String { rawValue }
}

public enum CollectionOverviewSortDirection: String, Sendable, Hashable, CaseIterable, Identifiable {
    case asc
    case desc

    public var id: String { rawValue }

    public var flipped: CollectionOverviewSortDirection {
        self == .asc ? .desc : .asc
    }
}

public struct CollectionOverviewSort: Sendable, Hashable {
    public var field: CollectionOverviewSortField
    public var direction: CollectionOverviewSortDirection

    public static let defaultSort = CollectionOverviewSort(field: .name, direction: .asc)

    public init(field: CollectionOverviewSortField, direction: CollectionOverviewSortDirection) {
        self.field = field
        self.direction = direction
    }

    public var token: String {
        "\(field.rawValue)_\(direction.rawValue)"
    }
}

public enum CollectionOverview {
    public static func items(
        collections: [CollectionSummary],
        playlists: [SmartPlaylist]
    ) -> [CollectionOverviewItem] {
        let collectionItems = collections.map {
            CollectionOverviewItem(
                rawId: $0.id,
                name: $0.name,
                itemCount: $0.itemCount,
                kind: .collection
            )
        }
        let playlistItems = playlists.map {
            CollectionOverviewItem(
                rawId: $0.id,
                name: $0.name,
                itemCount: nil,
                kind: .smartPlaylist
            )
        }
        return collectionItems + playlistItems
    }

    /// Client-side ordering for the overview: collections have no backend
    /// query. Smart playlists have no stored count and order as zero, matching
    /// the Web page.
    public static func sorted(
        _ items: [CollectionOverviewItem],
        by sort: CollectionOverviewSort
    ) -> [CollectionOverviewItem] {
        items.sorted { lhs, rhs in
            let result = compare(lhs, rhs, field: sort.field)
            switch result {
            case .orderedAscending:
                return sort.direction == .asc
            case .orderedDescending:
                return sort.direction == .desc
            case .orderedSame:
                return lhs.id < rhs.id
            }
        }
    }

    private static func compare(
        _ lhs: CollectionOverviewItem,
        _ rhs: CollectionOverviewItem,
        field: CollectionOverviewSortField
    ) -> ComparisonResult {
        switch field {
        case .count:
            let left = lhs.itemCount ?? 0
            let right = rhs.itemCount ?? 0
            if left != right { return left < right ? .orderedAscending : .orderedDescending }
            return compareNames(lhs, rhs)
        case .name:
            return compareNames(lhs, rhs)
        }
    }

    private static func compareNames(
        _ lhs: CollectionOverviewItem,
        _ rhs: CollectionOverviewItem
    ) -> ComparisonResult {
        let result = lhs.name.localizedStandardCompare(rhs.name)
        if result != .orderedSame { return result }
        return lhs.rawId < rhs.rawId ? .orderedAscending : (lhs.rawId > rhs.rawId ? .orderedDescending : .orderedSame)
    }
}
