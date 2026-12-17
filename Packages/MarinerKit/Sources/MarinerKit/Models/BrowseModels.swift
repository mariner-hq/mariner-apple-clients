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

/// Sort tokens the server's browse vocabulary accepts (a curated subset of
/// the documented token set; the server validates unknown values with 422).
public enum BrowseSort: String, Codable, Sendable, CaseIterable, Identifiable {
    case titleAsc = "title_asc"
    case titleDesc = "title_desc"
    case addedDesc = "added_desc"
    case addedAsc = "added_asc"
    case ratingDesc = "rating_desc"
    case yearDesc = "year_desc"
    case marinerScoreDesc = "mariner_score_desc"
    case releaseDateDesc = "release_date_desc"

    public var id: String { rawValue }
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
