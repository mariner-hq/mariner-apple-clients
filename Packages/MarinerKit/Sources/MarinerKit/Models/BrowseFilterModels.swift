import Foundation

/// Encodable mirror of the server's recursive browse filter tree.
public indirect enum BrowseFilterNode: Encodable, Sendable, Hashable {
    case clause(field: String, op: String, value: BrowseFilterValue)
    case group(conjunction: String, children: [BrowseFilterNode])

    private enum CodingKeys: String, CodingKey {
        case kind
        case field
        case op = "operator"
        case value
        case conjunction
        case children
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .clause(field, op, value):
            try container.encode("clause", forKey: .kind)
            try container.encode(field, forKey: .field)
            try container.encode(op, forKey: .op)
            try container.encode(value, forKey: .value)
        case let .group(conjunction, children):
            try container.encode("group", forKey: .kind)
            try container.encode(conjunction, forKey: .conjunction)
            try container.encode(children, forKey: .children)
        }
    }
}

public enum BrowseFilterValue: Encodable, Sendable, Hashable {
    case text(String)
    case number(Int)
    case bool(Bool)

    private enum CodingKeys: String, CodingKey {
        case type
        case value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .text(value):
            try container.encode("text", forKey: .type)
            try container.encode(value, forKey: .value)
        case let .number(value):
            try container.encode("number", forKey: .type)
            try container.encode(value, forKey: .value)
        case let .bool(value):
            try container.encode("bool", forKey: .type)
            try container.encode(value, forKey: .value)
        }
    }
}

/// High-level browse filter controls rendered as chips; maps to the server's
/// clause vocabulary without exposing the full rule builder yet.
public struct BrowseFilter: Sendable, Hashable {
    public var kind: String?
    public var watched: Bool?
    public var addedWithinDays: Int?
    public var minimumRating: Int?
    public var minimumYear: Int?

    public init(
        kind: String? = nil,
        watched: Bool? = nil,
        addedWithinDays: Int? = nil,
        minimumRating: Int? = nil,
        minimumYear: Int? = nil
    ) {
        self.kind = kind
        self.watched = watched
        self.addedWithinDays = addedWithinDays
        self.minimumRating = minimumRating
        self.minimumYear = minimumYear
    }

    public var isEmpty: Bool {
        kind == nil && watched == nil && addedWithinDays == nil && minimumRating == nil && minimumYear == nil
    }

    public var node: BrowseFilterNode? {
        var clauses: [BrowseFilterNode] = []
        if let kind, !kind.isEmpty {
            clauses.append(.clause(field: "kind", op: "eq", value: .text(kind)))
        }
        if let watched {
            clauses.append(.clause(field: "watched", op: "eq", value: .bool(watched)))
        }
        if let addedWithinDays, addedWithinDays > 0 {
            clauses.append(.clause(field: "added_within_days", op: "eq", value: .number(addedWithinDays)))
        }
        if let minimumRating {
            clauses.append(.clause(field: "rating", op: "gte", value: .number(minimumRating)))
        }
        if let minimumYear {
            clauses.append(.clause(field: "year", op: "gte", value: .number(minimumYear)))
        }
        switch clauses.count {
        case 0: return nil
        case 1: return clauses[0]
        default: return .group(conjunction: "and", children: clauses)
        }
    }
}
