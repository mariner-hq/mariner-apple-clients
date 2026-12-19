import Foundation

/// One page of entries returned by list endpoints. `nextCursor` is present
/// for keyset-paged sorts; offset-paged sorts use `offset + items.count`.
public struct PaginatedResponse<Element: Decodable & Sendable>: Decodable, Sendable {
    public let items: [Element]
    public let total: Int
    public let offset: Int
    public let limit: Int
    public let nextCursor: String?

    public init(
        items: [Element],
        total: Int,
        offset: Int,
        limit: Int,
        nextCursor: String? = nil
    ) {
        self.items = items
        self.total = total
        self.offset = offset
        self.limit = limit
        self.nextCursor = nextCursor
    }

    /// True when another page is available by cursor or by offset.
    public var hasMore: Bool {
        if let nextCursor = nextCursor?.trimmedNonEmpty { return !nextCursor.isEmpty }
        return offset + items.count < total
    }
}

public typealias PaginatedLibraryEntries = PaginatedResponse<LibraryEntry>
public typealias PaginatedMediaItems = PaginatedResponse<MediaItem>

/// The universe a browse query lists. Mirrors the server's `BrowseScopeRequest`.
public enum BrowseScope: Encodable, Sendable, Hashable {
    case library(id: String)
    case genre(id: String)
    case person(id: String)
    case collection(id: String)
    case favorites
    case all

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    public var kind: String {
        switch self {
        case .library: "library"
        case .genre: "genre"
        case .person: "person"
        case .collection: "collection"
        case .favorites: "favorites"
        case .all: "all"
        }
    }

    public var id: String? {
        switch self {
        case let .library(id), let .genre(id), let .person(id), let .collection(id): id
        case .favorites, .all: nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(id, forKey: .id)
    }
}

/// Every sort field the server's compound browse compiler accepts. The
/// canonical snake_case tokens mirror `SortField` in the server vocabulary.
public enum BrowseSortField: String, Codable, Sendable, CaseIterable, Identifiable {
    case title
    case added
    case updated
    case year
    case releaseDate = "release_date"
    case rating
    case popularity
    case marinerScore = "mariner_score"
    case runtime
    case size
    case episodeCount = "episode_count"
    case seasonCount = "season_count"
    case nextAirDate = "next_air_date"

    public var id: String { rawValue }

    /// Per-show aggregate sorts page with offset because the server does not
    /// mint a keyset cursor for correlated aggregate expressions.
    public var supportsKeyset: Bool {
        switch self {
        case .size, .episodeCount, .seasonCount: false
        default: true
        }
    }
}

public enum BrowseSortDirection: String, Codable, Sendable, CaseIterable, Identifiable {
    case asc
    case desc

    public var id: String { rawValue }
}

/// One ordered sort token (`field_direction`). Browse queries carry an
/// ordered list: the primary key first and tiebreakers after it. The server
/// appends its stable kind/id tiebreak after the requested keys.
public struct BrowseSort: Sendable, Hashable, Identifiable {
    public let field: BrowseSortField
    public let direction: BrowseSortDirection

    public init(field: BrowseSortField, direction: BrowseSortDirection) {
        self.field = field
        self.direction = direction
    }

    public init?(rawValue: String) {
        guard let separator = rawValue.lastIndex(of: "_") else { return nil }
        let fieldToken = String(rawValue[..<separator])
        let directionToken = String(rawValue[rawValue.index(after: separator)...])
        guard let field = BrowseSortField(rawValue: fieldToken),
              let direction = BrowseSortDirection(rawValue: directionToken)
        else { return nil }
        self.field = field
        self.direction = direction
    }

    public var rawValue: String {
        "\(field.rawValue)_\(direction.rawValue)"
    }

    public var token: String { rawValue }

    public var id: String { rawValue }

    public static var allCases: [BrowseSort] {
        BrowseSortField.allCases.flatMap { field in
            BrowseSortDirection.allCases.map { direction in
                BrowseSort(field: field, direction: direction)
            }
        }
    }

    /// Keeps the first level for each field and preserves the caller's order.
    /// An empty list falls back to the surface default.
    public static func normalized(
        _ sorts: [BrowseSort],
        fallback: BrowseSort = .titleAsc
    ) -> [BrowseSort] {
        var seen = Set<BrowseSortField>()
        var result: [BrowseSort] = []
        for sort in sorts where seen.insert(sort.field).inserted {
            result.append(sort)
        }
        return result.isEmpty ? [fallback] : result
    }

    public static let titleAsc = BrowseSort(field: .title, direction: .asc)
    public static let titleDesc = BrowseSort(field: .title, direction: .desc)
    public static let addedAsc = BrowseSort(field: .added, direction: .asc)
    public static let addedDesc = BrowseSort(field: .added, direction: .desc)
    public static let updatedAsc = BrowseSort(field: .updated, direction: .asc)
    public static let updatedDesc = BrowseSort(field: .updated, direction: .desc)
    public static let yearAsc = BrowseSort(field: .year, direction: .asc)
    public static let yearDesc = BrowseSort(field: .year, direction: .desc)
    public static let releaseDateAsc = BrowseSort(field: .releaseDate, direction: .asc)
    public static let releaseDateDesc = BrowseSort(field: .releaseDate, direction: .desc)
    public static let ratingAsc = BrowseSort(field: .rating, direction: .asc)
    public static let ratingDesc = BrowseSort(field: .rating, direction: .desc)
    public static let popularityAsc = BrowseSort(field: .popularity, direction: .asc)
    public static let popularityDesc = BrowseSort(field: .popularity, direction: .desc)
    public static let marinerScoreAsc = BrowseSort(field: .marinerScore, direction: .asc)
    public static let marinerScoreDesc = BrowseSort(field: .marinerScore, direction: .desc)
    public static let runtimeAsc = BrowseSort(field: .runtime, direction: .asc)
    public static let runtimeDesc = BrowseSort(field: .runtime, direction: .desc)
    public static let sizeAsc = BrowseSort(field: .size, direction: .asc)
    public static let sizeDesc = BrowseSort(field: .size, direction: .desc)
    public static let episodeCountAsc = BrowseSort(field: .episodeCount, direction: .asc)
    public static let episodeCountDesc = BrowseSort(field: .episodeCount, direction: .desc)
    public static let seasonCountAsc = BrowseSort(field: .seasonCount, direction: .asc)
    public static let seasonCountDesc = BrowseSort(field: .seasonCount, direction: .desc)
    public static let nextAirDateAsc = BrowseSort(field: .nextAirDate, direction: .asc)
    public static let nextAirDateDesc = BrowseSort(field: .nextAirDate, direction: .desc)
}

/// Request body for `POST /api/v1/browse`.
public struct BrowseRequest: Encodable, Sendable, Hashable {
    public let scope: BrowseScope
    public let sorts: [BrowseSort]
    public let cursor: String?
    public let offset: Int?
    public let limit: Int?
    public let filter: BrowseFilterNode?

    public init(
        scope: BrowseScope,
        sorts: [BrowseSort] = [],
        cursor: String? = nil,
        offset: Int? = nil,
        limit: Int? = nil,
        filter: BrowseFilterNode? = nil
    ) {
        self.scope = scope
        self.sorts = sorts
        self.cursor = cursor
        self.offset = offset
        self.limit = limit
        self.filter = filter
    }

    private enum CodingKeys: String, CodingKey {
        case scope
        case sorts
        case cursor
        case offset
        case limit
        case filter
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scope, forKey: .scope)
        if !sorts.isEmpty {
            try container.encode(sorts, forKey: .sorts)
        }
        try container.encodeIfPresent(cursor, forKey: .cursor)
        try container.encodeIfPresent(offset, forKey: .offset)
        try container.encodeIfPresent(limit, forKey: .limit)
        try container.encodeIfPresent(filter, forKey: .filter)
    }
}

extension BrowseSort: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = BrowseSort(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown browse sort token: \(raw)"
            )
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
